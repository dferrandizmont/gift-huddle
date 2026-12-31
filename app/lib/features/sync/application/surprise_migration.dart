import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:clock/clock.dart';

import '../../../core/platform/task_runner.dart';
import '../../../core/sync/access_policy.dart';
import '../../../core/sync/common_envelope_v4.dart';
import '../../../core/sync/device_keys.dart';
import '../../../core/sync/device_registry.dart';
import '../../../core/sync/envelope.dart';
import '../../../core/sync/family_candidate.dart';
import '../../../core/sync/family_doc.dart';
import '../../../core/sync/family_envelope.dart';
import '../../../core/sync/hlc.dart';
import '../../../core/sync/legacy_contribution.dart';
import '../../../core/sync/legacy_surprise_conversion.dart';
import '../../../core/sync/model.dart';
import '../../../core/sync/pairing_v2.dart' show SyncIdentityV2;
import '../../../core/sync/person_view.dart';
import '../../../core/sync/protected_doc.dart';
import '../../../core/sync/protected_envelope.dart';
import '../../../core/sync/wish_boundary.dart';
import '../../family/data/family_store.dart' show FamilyStoreException;
import '../../family/data/surprise_migration_journal.dart';
import '../data/sync_transport.dart';
import '../data/sync_transport_v2.dart';
import '../domain/sync_clock.dart';
import 'common_v2.dart';
import 'common_v2_cutover.dart';
import 'legacy_surprise_sources.dart';
import 'sync_v2_engine.dart';
import 'v2_health.dart';

abstract interface class SurpriseMigrationLocal implements SyncV2Local {
  Future<SurpriseMigrationJournal> readMigrationJournal();
  Future<void> updateMigrationJournal(
    void Function(SurpriseMigrationJournal) edit,
  );
  Future<Map<String, ({FamilyDoc? scope, FamilyDoc? overflow})>>
  readMigrationScopes();

  /// Releases the exact local overflow only after its RG 4 coverage is durable.
  Future<void> clearConfirmedMigrationOverflow(
    String person,
    FamilyDoc original,
  );

  /// Merge the converted union using only the authenticated remote clock.
  Future<void> mergeFullCommon(
    FamilyDoc doc, {
    required FamilyDoc authenticatedRemote,
    required String fromNode,
  });

  /// Installs the result of conversion without merging original legacy rows
  /// back into the ordinary gifts collection.
  Future<bool> installFullCommon(
    FamilyDoc doc, {
    required FamilyDoc replacing,
    required FamilyDoc authenticatedRemote,
    required String fromNode,
    required Future<void> Function() beforeInstall,
  });

  Future<void> saveCommonKeyMode(CommonKeyMode mode);
}

abstract interface class SurpriseMigrationProjectionLocal {
  Future<PersonView> migrationPersonView(FamilyDoc doc);
  Future<bool> hasPendingMigrationUndo();
}

abstract interface class RecoveryMigrationLocal {
  Future<SlotSet> readRecoveryMigrationSlots();
  List<LegacyOpenedSource> get recoveryOpenedSlots;
}

enum SurpriseMigrationStatus {
  idle,
  noticeRequired,
  waiting,
  waitingForCapabilities,
  waitingForEvidence,
  capacity;

  bool get isWaiting =>
      this == waiting ||
      this == waitingForCapabilities ||
      this == waitingForEvidence;
}

/// Successful conservation in this session, keyed by the retained slot rows.
/// A reopened engine checks the manifest again, including staged operations
/// whose response the previous session might have lost.
class SurpriseMigrationConservation {
  Set<(String, int)>? _retiredSlots;
  ({int version, Set<String> writers, bool assignedRequest})? _manifest;
  final _sinceWrite = Stopwatch();

  bool get completed => _retiredSlots != null;

  bool get pacingPending =>
      _sinceWrite.isRunning &&
      _sinceWrite.elapsed < const Duration(milliseconds: 4500);

  void invalidate() {
    _retiredSlots = null;
    _manifest = null;
  }

  void _checkPacing() {
    if (pacingPending) throw const SurpriseMigrationRetry(pace: true);
  }

  Future<T> _write<T>(Future<T> Function() send) async {
    _checkPacing();
    try {
      return await send();
    } finally {
      _sinceWrite
        ..reset()
        ..start();
    }
  }

  void finishPacing() => _sinceWrite.stop();
}

Iterable<V2Device> pendingCommonFormatDevices(V2Snapshot snapshot) =>
    snapshot.devices.where(
      (d) =>
          snapshot.minCommonFormat < kCommonEnvelopeV4Version &&
          !d.revoked &&
          d.commonFormat < kCommonEnvelopeV4Version,
    );

class _PendingCommonWriter extends EnvelopeAuthException {
  const _PendingCommonWriter(this.deviceId) : super('Common writer is pending');

  /// The phone that wrote the common and is waiting for approval.
  final String deviceId;
}

class SurpriseMigrationNoticeRequired implements Exception {
  const SurpriseMigrationNoticeRequired();
}

class SurpriseMigrationRetry implements Exception {
  const SurpriseMigrationRetry({
    this.progress = false,
    this.pace = false,
    this.staleWrite = false,
  });
  final bool progress;
  final bool pace;
  final bool staleWrite;
}

const kV2MaxPutBodyBytes = 5 * 1024 * 1024;
const kV2MaxCreateBodyBytes = 400 * 1024;

/// A phone linked by the signed register can still be present when the relay
/// omits its credential. Only a signed revocation rules it out here.
bool hasKnownRemainingMobile(RegistryView view) => view.registry.records.any(
  (record) =>
      record.kind == DeviceKind.mobile &&
      record.deviceId != view.me &&
      view.everMembers.contains(record.deviceId) &&
      !view.explicitlyRevoked.contains(record.deviceId),
);

/// The departing mobile cuts its own webs. Leave a common that the
/// remaining mobiles can open even if they missed the web's admission.
bool needsWebCommonHandoff(
  V2Snapshot snapshot, {
  required RegistryView view,
  required String writer,
}) {
  final registry = view.registry;
  final pairedHere =
      snapshot.devices.any(
        (d) =>
            d.deviceId == writer && d.role == 'web' && d.approvedBy == view.me,
      ) ||
      registry.vouches.any((vouch) {
        final signingKey = registry
            .recordByDigest(vouch.byRecord)
            ?.keys
            .signing;
        return vouch.deviceId == writer &&
            vouch.by == view.me &&
            registry.recordByDigest(vouch.recordDigest)?.kind ==
                DeviceKind.web &&
            signingKey != null &&
            constantTimeEquals(signingKey, view.self.signingKey);
      });
  return pairedHere &&
      (snapshot.devices.any(
            (d) => d.deviceId != view.me && d.role == 'device' && !d.revoked,
          ) ||
          hasKnownRemainingMobile(view));
}

Uint8List migrationWireBytes(V2SnapshotUpload body, {String? deviceId}) =>
    utf8.encode(jsonEncode(body.toJson(deviceId: deviceId)));

void checkFullCreateSize(List<int> bytes) {
  // Mobile transports emit this compact JSON verbatim. Check the sent body
  // and the JSON value checked again by the Worker.
  if (bytes.length > kV2MaxCreateBodyBytes ||
      utf8.encode(jsonEncode(jsonDecode(utf8.decode(bytes)))).length >
          kV2MaxCreateBytes) {
    throw const SyncTransportException(SyncFailure.tooLarge, 'too_large');
  }
}

Uint8List _docBytes(FamilyDoc doc) => utf8.encode(doc.canonicalJson());

String _docHash(FamilyDoc doc) => sha256Hex(_docBytes(doc));

FamilyDoc _decodeDoc(List<int> bytes) =>
    FamilyDoc.fromJson(_jsonMap(_bytesToJson.convert(bytes)));

MigrationSourceKey _key(V2MigrationSourceRef source) => (
  sourceId: source.sourceId,
  revision: source.revision,
  sha256: source.sha256,
);

Map<String, Object?> _jsonMap(Object? value) {
  if (value is! Map) throw const FormatException('Invalid migration object');
  return Map<String, Object?>.from(value);
}

Map<String, Object?> _marks(Map<String, SlotVersion> marks) => {
  for (final entry in marks.entries)
    entry.key: [entry.value.epoch, entry.value.revision],
};

Map<String, SlotVersion> _readMarks(Object? raw) {
  return _jsonMap(raw).map((writer, value) {
    if (value case [final int epoch, final int revision]
        when isJsonInt(epoch) && isJsonInt(revision)) {
      return MapEntry(writer, SlotVersion(epoch, revision));
    }
    throw const FormatException('Invalid migration slot marks');
  });
}

bool _capacityError(Object error) =>
    error is EnvelopeTooLargeException ||
    (error is V2MigrationException && error.status == 413) ||
    (error is SyncTransportException && error.failure == SyncFailure.tooLarge);

Future<T> _readMigrationSource<T>(Future<T> Function() read) async {
  try {
    return await read();
  } on EnvelopeTooLargeException {
    rethrow;
  } on Exception {
    throw const FormatException('Unreadable local migration source');
  }
}

typedef _Observation = ({
  MigrationSourceKey key,
  String person,
  String writer,
  int rowVersion,
  int receivedAt,
  _ObservationWriter origin,
  String docHash,
  bool hasInlineSlot,
  List<(String, String)> tombstones,
});

typedef _ObservationWriter = (
  Object?,
  Object?,
  Object?,
  Object?,
  Object?,
  Object?,
  Object?,
);

_ObservationWriter _observationWriter(Map<String, Object?> source) => (
  source['listId'],
  source['syncId'],
  source['personId'],
  source['writer'],
  source['writerRecord'],
  source['epoch'],
  source['kid'],
);

final _observationPrefix = utf8.encode('{"active":');
final _bytesToJson = utf8.decoder.fuse(json.decoder);

bool _isObservation(Uint8List bytes) =>
    bytes.length >= _observationPrefix.length &&
    constantTimeEquals(
      Uint8List.sublistView(bytes, 0, _observationPrefix.length),
      _observationPrefix,
    );

class _Observations {
  final byKey = <MigrationSourceKey, _Observation>{};
  final bySource = <String, _Observation>{};
  final byDoc = <(String, String), List<_Observation>>{};

  static Future<_Observations> read(
    SurpriseMigrationJournal journal,
    Future<_Observations> Function(Future<_Observations> Function()) run,
  ) async {
    final originals = journal.originals;
    return originals.isEmpty
        ? _Observations()
        : run(taskWith(originals, _index));
  }

  static _Observations _index(Map<MigrationSourceKey, Uint8List> originals) {
    final index = _Observations();
    for (final entry in originals.entries) {
      final bytes = entry.value;
      // Both versions of our canonical receipt start with "active".
      // Ordinary scope, overflow and common documents have no receipt.
      if (!_isObservation(bytes)) continue;
      final json = _jsonMap(_bytesToJson.convert(bytes));
      final ref = V2MigrationSourceRef.fromDescriptor(
        _jsonMap(json['descriptor']),
      );
      if (_key(ref) != entry.key ||
          ref.descriptor['kind'] != 'slot' ||
          ref.descriptor['personId'] is! String ||
          ref.descriptor['writer'] is! String ||
          json['at'] is! int ||
          json['rowVersion'] is! int ||
          json['observerRecord'] is! String) {
        throw const FormatException('Invalid migration observation');
      }
      final person = ref.descriptor['personId'] as String;
      final rawDoc = _jsonMap(json['doc']);
      final doc = FamilyDoc.fromJson(rawDoc);
      final observation = (
        key: entry.key,
        person: person,
        writer: ref.descriptor['writer'] as String,
        rowVersion: json['rowVersion'] as int,
        receivedAt: json['at'] as int,
        origin: _observationWriter(ref.descriptor),
        docHash: legacyMigrationDigest(rawDoc),
        hasInlineSlot: json['slot'] is String,
        tombstones: [
          for (final collection in doc.collections.entries)
            for (final record in collection.value.values)
              if (record.isDeleted) (collection.key, record.id),
        ],
      );
      index.byKey[entry.key] = observation;
      index.bySource.putIfAbsent(entry.key.sourceId, () => observation);
      index.byDoc
          .putIfAbsent((person, observation.docHash), () => [])
          .add(observation);
    }
    return index;
  }
}

/// Runs inside the family lock. Every incompatible ETag starts the
/// computation afresh, including the registry and local changes.
class SurpriseMigration {
  SurpriseMigration({
    required this.local,
    required this.transport,
    required this.auth,
    required this.snapshot,
    required this.registry,
    required this.view,
    this.run = runTask,
  });

  final SurpriseMigrationLocal local;
  final SyncV2Transport transport;
  final V2Auth auth;
  final V2Snapshot snapshot;
  final DeviceRegistry registry;
  final RegistryView view;
  final Future<T> Function<T>(Future<T> Function()) run;

  String get _listId => local.identity.listId;
  String get _me => local.identity.deviceId;
  String get _etag => '"${snapshot.version}"';
  int get _now => clock.now().millisecondsSinceEpoch;
  late final Set<String> _active = {
    for (final d in snapshot.devices)
      if (!d.revoked) d.deviceId,
  };
  LegacySnapshotAnchor get _anchor => LegacySnapshotAnchor(
    listId: _listId,
    syncId: auth.syncId,
    etag: _etag,
    version: snapshot.version,
    activeDevices: _active,
  );

  bool get _hasMobileCredential =>
      view.self.kind == DeviceKind.mobile &&
      !view.revokedByOthers &&
      activeCredential(snapshot.devices, _me)?.role == 'device';

  bool get approved => _hasMobileCredential && view.selfApproved;

  static bool accepted(
    SurpriseMigrationLocal local,
    SurpriseMigrationJournal journal,
  ) => journal.privacyAccepted(sha256Hex(local.keys.serviceCredential));

  static Future<void> accept(SurpriseMigrationLocal local) =>
      local.updateMigrationJournal(
        (journal) =>
            journal.acceptPrivacy(sha256Hex(local.keys.serviceCredential)),
      );

  static Future<Uint8List> sealSimple(
    SyncV2Local local,
    FamilyDoc doc, {
    required int revision,
  }) => sealCommonEnvelopeV4Simple(
    doc: doc,
    syncId: local.identity.syncId,
    writer: local.identity.deviceId,
    revision: revision,
    familyKey: local.familyKey,
    purpose: FamilyDocPurpose.sync,
  );

  Future<OpenedCommonEnvelopeV4> openConfirmed({
    CommonKeyMode? expected,
  }) async {
    final declared = snapshot.commonMode;
    if (declared != null && declared != 0 && declared != 1) {
      throw const EnvelopeFormatException('Invalid snapshot common mode');
    }
    final mode =
        expected ??
        await local.commonKeyMode() ??
        (await local.commonFormatFloor() == kFamilyEnvelopeVersion ||
                (await local.readState()).commonFormatV2
            ? CommonKeyMode.epoch
            : (declared == 1 ? CommonKeyMode.epoch : CommonKeyMode.simple));
    if (declared != null && declared != mode.wireValue) {
      throw const EnvelopeAuthException(
        'Common mode conflicts with the generation',
      );
    }
    final header = peekCommonEnvelopeV4(snapshot.common, expectedMode: mode);
    // The service can retire a credential while its last write remains the
    // committed snapshot. Keep the registry and signature checks for that
    // snapshot, even if this reader never downloaded those exact bytes.
    final retiredMobileOrLinkedWriter =
        snapshot.devices.any(
          (d) => d.deviceId == header.writer && d.revoked && d.role == 'device',
        ) &&
        view.everMembers.contains(header.writer) &&
        view.linkedSigningKey(header.writer) != null &&
        (view.member(header.writer) != null ||
            view.explicitlyRevoked.contains(header.writer));
    // A web can be the last writer when its pairing mobile is removed.
    // Recover only the bytes and key captured before the relay revocation.
    final pinned = (await local.readState()).retiredWebCommon;
    final detachedWeb =
        pinned != null &&
        pinned.hash == await _work(snapshot.common, sha256Hex);
    final retired = retiredMobileOrLinkedWriter || detachedWeb;
    final writer = activeCredential(snapshot.devices, header.writer);
    if (!retired && (writer == null || view.member(header.writer) == null)) {
      if (writer != null &&
          view.pending.any((d) => d.deviceId == header.writer)) {
        throw _PendingCommonWriter(header.writer);
      }
      throw const EnvelopeAuthException('Common writer has no live approval');
    }
    return CommonV2Cycle(local).openFull(
      snapshot.common,
      allowRetiredWriter: retiredMobileOrLinkedWriter,
      retiredWebSigningKey: detachedWeb
          ? decodeBase64Url(pinned.signingKey)
          : null,
      mode: mode,
      packages: snapshot.keyPackages,
      registry: registry,
      view: view,
    );
  }

  Future<T> _work<A, T>(A input, FutureOr<T> Function(A) work) =>
      run(taskWith(input, work));

  Future<Map<String, LegacySourceRead>> _collect({
    required RegistryView view,
    required String actorId,
    required SurpriseKeyring keyring,
    LegacyCommonRow? common,
    FamilyKey? familyKey,
    FamilyKeyring? familyKeyring,
    Iterable<LegacySlotRow> rows = const [],
    Iterable<LegacyLocalSource> local = const [],
  }) => _work(
    (
      _anchor,
      view,
      actorId,
      keyring,
      _now,
      common,
      familyKey,
      familyKeyring,
      rows.toList(),
      local.toList(),
    ),
    (input) => collectLegacySurpriseSources(
      anchor: input.$1,
      view: input.$2,
      actorId: input.$3,
      keyring: input.$4,
      nowMillis: input.$5,
      common: input.$6,
      familyKey: input.$7,
      familyKeyring: input.$8,
      rows: input.$9,
      local: input.$10,
    ),
  );

  T _read<T>(V2MigrationResult<T> result) => switch (result) {
    V2MigrationOk(:final version, :final value)
        when version == snapshot.version =>
      value,
    V2MigrationMissing() => throw const V2ListGoneException(),
    _ => throw const SurpriseMigrationRetry(),
  };

  Never _progress<T>(V2MigrationResult<T> result) => switch (result) {
    V2MigrationOk(:final version) when version > snapshot.version =>
      throw const SurpriseMigrationRetry(progress: true),
    V2MigrationStale() => throw const SurpriseMigrationRetry(staleWrite: true),
    V2MigrationMissing() => throw const V2ListGoneException(),
    _ => throw const SurpriseMigrationRetry(),
  };

  /// Preparing or reopening a contribution can outlast the version it was
  /// prepared for. A conditional read avoids sending it again after other
  /// mobiles have moved the shared ETag.
  Future<void> _checkContributionVersion() async {
    final latest = await transport.getList(auth, ifNoneMatch: snapshot.version);
    if (latest is V2GetNotFound) throw const V2ListGoneException();
    if (latest is V2GetOk && latest.snapshot.version != snapshot.version) {
      throw const SurpriseMigrationRetry();
    }
  }

  DeviceRecord? _record(String device, String digest) {
    final member = view.member(device);
    if (member?.recordDigest != digest || !_active.contains(device)) {
      return null;
    }
    return registry.recordByDigest(digest);
  }

  Future<SurpriseMigrationStatus> prepare(
    FamilyDoc common, {
    Iterable<SealedSlot>? legacySlots,
    SurpriseMigrationConservation? conservation,
    bool deferConservation = false,
  }) async {
    final otherPending = pendingCommonFormatDevices(snapshot)
        .any((d) => d.deviceId != _me);
    var waiting = SurpriseMigrationStatus.waiting;
    try {
      final mine = activeCredential(snapshot.devices, _me);
      final announced = (mine?.commonFormat ?? 1) >= kCommonEnvelopeV4Version;
      if (!approved) conservation?.invalidate();
      if (!approved && !(otherPending && announced)) return waiting;
      var journal = await _readMigrationSource(local.readMigrationJournal);
      final privacyAccepted = accepted(local, journal);
      if (otherPending && announced && privacyAccepted) {
        waiting = SurpriseMigrationStatus.waitingForCapabilities;
      }
      if (!approved) return waiting;
      journal = await _recoverObservationSpace(journal);
      var observationFull = false;
      if (legacySlots != null) {
        try {
          if (await _observeLegacySlots(legacySlots, journal)) {
            journal = await _readMigrationSource(local.readMigrationJournal);
          }
        } on EnvelopeTooLargeException {
          observationFull = true;
        }
      }
      if (!privacyAccepted) {
        return SurpriseMigrationStatus.noticeRequired;
      }
      if (!announced) {
        await _planMetadata('capability', {
          'commonFormat': kCommonEnvelopeV4Version,
        });
        await transport.announceCommonFormat(auth, kCommonEnvelopeV4Version);
        throw const SurpriseMigrationRetry(progress: true);
      }
      final conserveOnly =
          waiting == SurpriseMigrationStatus.waitingForCapabilities;
      if (conserveOnly && deferConservation && !observationFull) return waiting;
      conservation?.invalidate();
      final result = await _prepare(
        common,
        journal,
        conserveOnly: conserveOnly,
        conservation: conserveOnly ? conservation : null,
        confirmedSlots: {
          for (final slot in legacySlots ?? const <SealedSlot>[])
            (slot.header.personId, slot.header.writer): slot,
        },
      );
      if (result == SurpriseMigrationStatus.waitingForCapabilities) {
        conservation?._retiredSlots = _retiredSlots;
      }
      return result == SurpriseMigrationStatus.waiting ? waiting : result;
    } on V2MigrationResponseLost {
      // Read the committed inventory, request, contribution or cut before
      // sending another write after an unconfirmed response.
      throw const SurpriseMigrationRetry();
    } on V2MigrationException catch (error) {
      if (const {
        'migration_coverage_pending',
        'checkpoint_pending',
        'renewal_in_progress',
        'common_format_entry_disabled',
        'common_format_unannounced',
      }.contains(error.code)) {
        return waiting;
      }
      if (error.status == 409) throw const SurpriseMigrationRetry();
      if (!_capacityError(error)) rethrow;
      return SurpriseMigrationStatus.capacity;
    } on Object catch (error) {
      if (_capacityError(error)) return SurpriseMigrationStatus.capacity;
      if (!_recoverableSourceError(error)) rethrow;
      return waiting;
    }
  }

  bool _recoverableSourceError(Object error) =>
      error is FormatException ||
      error is TypeError ||
      error is RegistryException ||
      error is ProtectedEnvelopeException ||
      error is EnvelopeException ||
      error is FamilyStoreException;

  Set<(String, int)> get _retiredSlots => {
    for (final slot in snapshot.slots)
      if (!_active.contains(slot.deviceId)) (slot.key, slot.version),
  };

  Set<String> get _migrationWriters => {
    for (final device in snapshot.devices)
      if (view.member(device.deviceId) case final member?
          when device.deviceId != _me &&
              !device.revoked &&
              device.role == 'device' &&
              device.commonFormat >= kCommonEnvelopeV4Version)
        member.recordDigest,
  };

  Future<bool> needsConservation(SurpriseMigrationConservation session) async {
    if (!approved) return false;
    final previous = session._retiredSlots;
    final retired = _retiredSlots;
    if (previous == null ||
        previous.length != retired.length ||
        !previous.containsAll(retired)) {
      return true;
    }
    // The list snapshot has no requests. Recheck known unanswered assignments
    // or a newly eligible writer on a later version, once per manifest.
    final manifest = session._manifest;
    if (manifest != null &&
        snapshot.version > manifest.version &&
        (manifest.assignedRequest ||
            !manifest.writers.containsAll(_migrationWriters))) {
      return true;
    }
    try {
      final journal = await _readMigrationSource(local.readMigrationJournal);
      final observations = await _Observations.read(journal, run);
      final sources = await _localSources(journal, observations);
      return !_sameInventory(
        journal.inventory,
        await _inventoryEntries(sources),
      );
    } on Object catch (error) {
      if (!_recoverableSourceError(error) && !_capacityError(error)) rethrow;
      return true;
    }
  }

  Future<SurpriseMigrationStatus> _prepare(
    FamilyDoc common,
    SurpriseMigrationJournal journal, {
    required bool conserveOnly,
    required SurpriseMigrationConservation? conservation,
    required Map<(String, String), SealedSlot> confirmedSlots,
  }) async {
    final manifest = _read(
      await transport.getMigration(auth, version: snapshot.version),
    );
    if (manifest.closed) throw const SurpriseMigrationRetry();
    final projected = local;
    if (projected is SurpriseMigrationProjectionLocal &&
        await (projected as SurpriseMigrationProjectionLocal)
            .hasPendingMigrationUndo()) {
      return SurpriseMigrationStatus.waiting;
    }
    final manifested = {
      for (final row in manifest.slots)
        if (row.available)
          (
            '${row.source.descriptor['personId']}/${row.source.descriptor['writer']}',
            row.version,
          ),
    };
    if (snapshot.slots.any(
      (slot) => !manifested.contains((slot.key, slot.version)),
    )) {
      return SurpriseMigrationStatus.waiting;
    }
    final requestIds = {
      for (final request in manifest.requests)
        if (request.assignedTo == _me) request.requestId,
    };
    final obsoleteContributions = {
      for (final attempt in journal.attempts.values)
        if (attempt.kind == MigrationAttemptKind.contribution &&
            !requestIds.any((id) => attempt.id.startsWith('contribution/$id/')))
          attempt.id,
    };
    if (obsoleteContributions.isNotEmpty ||
        journal.attempts.values.any(
          (attempt) =>
              attempt.kind == MigrationAttemptKind.cutover &&
              attempt.version < snapshot.version,
        )) {
      await local.updateMigrationJournal((j) {
        j.discardObsoleteContributions(obsoleteContributions);
        j.discardOlderCuts(snapshot.version);
      });
      journal = await _readMigrationSource(local.readMigrationJournal);
    }
    final ownRemote = manifest.inventories
        .where((row) => row.signed.inventory.owner == _me)
        .firstOrNull;
    final inventories = <String, SignedLegacyInventory>{};
    for (final row in manifest.inventories) {
      final signed = row.signed;
      final inventory = signed.inventory;
      final record = _record(inventory.owner, inventory.ownerRecord);
      if (!row.stale && record != null && await signed.verify(record)) {
        inventories[inventory.owner] = signed;
      }
    }
    final observations = await _Observations.read(journal, run);
    final localSources = await _localSources(journal, observations);
    final inventory = await _inventory(
      localSources,
      journal,
      ownRemote,
      verified: inventories.containsKey(_me),
    );
    final publishInventory =
        inventories[_me] == null ||
        legacyMigrationDigest(inventories[_me]!.toJson()) !=
            legacyMigrationDigest(inventory.toJson());
    if (publishInventory ||
        inventory.inventory.revision >
            (journal.inventory?.inventory.revision ?? 0)) {
      final originals = await _work(
        (_anchor, localSources, journal.originals.keys.toSet()),
        (input) => {
          for (final source in input.$2)
            if (_key(
                  V2MigrationSourceRef.fromDescriptor(
                    source.descriptor(input.$1),
                  ),
                )
                case final key when !input.$3.contains(key))
              key: _docBytes(source.doc),
        },
      );
      await local.updateMigrationJournal((j) {
        j.stageInventory(inventory);
        originals.forEach(j.retainEncodedOriginal);
      });
    }
    if (publishInventory) {
      Future<V2MigrationResult<V2MigrationReceipt>> publish() =>
          transport.putMigrationInventory(
            auth,
            version: snapshot.version,
            inventory: inventory,
          );
      _progress(await (conservation?._write(publish) ?? publish()));
    }
    final required = <String, V2MigrationSourceRef>{};
    void requireSource(V2MigrationSourceRef source) {
      if (source.descriptor['listId'] != _listId ||
          source.descriptor['syncId'] != auth.syncId) {
        throw const FormatException('Migration source outside the generation');
      }
      required[source.sourceId] = source;
    }

    final commonRef = manifest.common!.source;
    requireSource(commonRef);
    final rowsById = {
      for (final row in manifest.slots) row.source.sourceId: row,
    };
    for (final row in manifest.slots) {
      requireSource(row.source);
    }
    for (final signed in inventories.values) {
      for (final entry in signed.inventory.entries) {
        requireSource(
          V2MigrationSourceRef.fromDescriptor(
            signed.inventory.descriptor(entry),
          ),
        );
      }
    }

    final rows = <LegacySlotRow>[];
    final rawSlots = <String, Uint8List>{};
    final unpublishedCache = <MigrationSourceKey, Uint8List>{};
    for (final row in manifest.slots) {
      final d = row.source.descriptor;
      if (d['writerRecord'] is! String || row.version == null) continue;
      final key = _key(row.source);
      // The digest identifies the exact slot across successive manifests.
      // Reuse a verified local copy when only the list version has changed.
      Uint8List? bytes = journal.sealedSource(key);
      final confirmed = confirmedSlots[(d['personId'], d['writer'])];
      if (bytes == null &&
          confirmed != null &&
          confirmed.header.revision == row.source.revision) {
        final candidate = confirmed.bytes;
        if (await _work(candidate, sha256Hex) == row.source.sha256) {
          bytes = candidate;
        }
      }
      if (bytes == null && row.available) {
        final got = await transport.getSlot(
          auth,
          version: snapshot.version,
          personId: d['personId'] as String,
          deviceId: d['writer'] as String,
        );
        if (got is V2SlotStale) throw const SurpriseMigrationRetry();
        if (got is V2SlotOk &&
            got.version == snapshot.version &&
            got.slotVersion == row.version &&
            await _work(got.data, sha256Hex) == row.source.sha256) {
          bytes = got.data;
        }
      }
      if (bytes != null) {
        rawSlots[row.source.sourceId] = bytes;
        // A retired row can still be the only sealed copy without a receipt.
        if (journal.sealedSource(key) == null &&
            observations.byKey[key]?.hasInlineSlot != true &&
            !journal.hasAcknowledgement(key)) {
          unpublishedCache[key] = bytes;
        }
      }
      rows.add(_slotRow(row, bytes: bytes));
    }
    final ring = await local.readKeyring();
    final commonRing = (await local.readCommonKeys())?.keyring;
    final collected = await _collect(
      view: view,
      actorId: _me,
      keyring: ring,
      common: LegacyCommonRow(
        format: commonRef.descriptor['format'] as int,
        revision: commonRef.revision,
        sha256: commonRef.sha256,
        bytes: snapshot.common,
      ),
      familyKey: local.familyKey,
      familyKeyring: commonRing,
      rows: rows,
      local: localSources,
    );
    final opened = <String, LegacyOpenedSource>{
      for (final entry in collected.entries) entry.key: ?entry.value.source,
    };
    for (final row in rows.where((row) => row.isInbox)) {
      final ref = V2MigrationSourceRef.fromDescriptor(row.descriptor(_anchor));
      if (opened.containsKey(ref.sourceId)) continue;
      final tuple = row.identity;
      final web = _record(tuple.writer, tuple.writerRecord);
      if (web == null ||
          web.kind != DeviceKind.web ||
          web.personId == null ||
          web.personId == tuple.personId ||
          await _sponsorView(web) == null) {
        continue;
      }
      final bytes = rawSlots[ref.sourceId];
      if (bytes == null ||
          !await _work((
            bytes,
            web.keys.signing,
          ), (input) => SealedSlot.parse(input.$1).verifySignature(input.$2))) {
        continue;
      }
      opened[ref.sourceId] = LegacyOpenedSource(
        sourceId: ref.sourceId,
        syncId: auth.syncId,
        kind: LegacySourceKind.inbox,
        doc: FamilyDoc.empty(_listId),
        personId: tuple.personId,
        slot: tuple,
        rowVersion: row.version,
        proven: false,
        web: LegacyWebSource(
          webId: web.deviceId,
          webPersonId: web.personId!,
          nowMillis: _now,
          requiredScopeSources: _requiredScopeRows(rows, tuple.personId),
          tombstoneBudget: kMaxWebTombstonesPerDay,
        ),
      );
    }
    final received = <(V2MigrationRow, LegacyOpenedSource, Uint8List)>[];
    for (final row in manifest.slots) {
      final id = row.source.sourceId;
      final read = opened[id];
      if (read != null &&
          read.proven &&
          rawSlots[id] != null &&
          row.source.descriptor['kind'] == 'slot') {
        received.add((row, read, rawSlots[id]!));
      } else if (observations.byKey[_key(row.source)] case final observation?) {
        final adopted = await _fromObservation(
          row,
          await _observationJson(journal, observation),
          rawSlot: journal.sealedSource(observation.key),
        );
        if (adopted != null) opened[id] = adopted;
      }
    }
    await _saveObservations(journal, received, sealedSources: unpublishedCache);

    final requests = <String, V2MigrationRequest>{};
    var assignedRequest = false;
    for (final request in manifest.requests) {
      final id = request.source.sourceId;
      if (!required.containsKey(id) ||
          _record(request.requestedBy, request.requestedByRecord)?.kind !=
              DeviceKind.mobile ||
          !await _assignable(
            request.source,
            request.assignedTo,
            request.assignedRecord,
            inventories,
          )) {
        continue;
      }
      requests[id] = request;
      if (request.contributionSha256 == null && request.assignedTo == _me) {
        assignedRequest = true;
        final source = opened[id];
        if (source != null &&
            (source.proven ||
                request.source.descriptor['kind'] == 'scopeCopy')) {
          final origin = request.source.descriptor['originSourceId'];
          final observation = observations.bySource[origin ?? id];
          final proof = observation == null
              ? null
              : await _observationJson(journal, observation);
          final sealed = observation == null
              ? null
              : journal.sealedSource(observation.key);
          final payload = await _work(
            (request.source, source, rawSlots[id], rowsById[id], proof, sealed),
            (input) => _payload(
              input.$1,
              input.$2,
              input.$3,
              input.$4,
              observation: input.$5 == null || input.$6 == null
                  ? input.$5
                  : {...input.$5!, 'slot': encodeBase64Url(input.$6!)},
            ),
          );
          if (payload != null) {
            await _contribute(
              request,
              payload,
              journal,
              conservation: conservation,
            );
          }
        }
      }
      if (!conserveOnly &&
          request.contributionSha256 != null &&
          (opened[id] == null || !opened[id]!.proven)) {
        final source = await _readContribution(request, rowsById[id], rows);
        if (source != null) opened[id] = source;
      }
    }

    if (conserveOnly) {
      conservation?._manifest = (
        version: snapshot.version,
        writers: _migrationWriters,
        assignedRequest: assignedRequest,
      );
      return SurpriseMigrationStatus.waitingForCapabilities;
    }

    final localCommonRef = await _commonRef(common);
    opened[localCommonRef.sourceId] = _commonSource(
      common,
      localCommonRef.sourceId,
    );
    required[localCommonRef.sourceId] = localCommonRef;
    final conversion = await _convert(opened.values, required.values);
    final covered = await _covered(conversion, conversion.doc, required.keys);
    var awaitingEvidence = true;
    var complete = true;
    for (final source in required.values) {
      final existing = requests[source.sourceId];
      if (covered.contains(source.sourceId)) {
        if (existing != null && existing.contributionSha256 == null) {
          // A contributor that cannot send yet must leave the request
          // available for the next round. Other finalizers can resolve it.
          if (existing.assignedTo == _me) {
            complete = false;
            continue;
          }
          await _planMetadata('cancelRequest', {'sourceId': source.sourceId});
          _progress(
            await transport.deleteMigrationRequest(
              auth,
              version: snapshot.version,
              sourceId: source.sourceId,
            ),
          );
        }
        continue;
      }
      complete = false;
      awaitingEvidence &=
          opened[source.sourceId]?.proven == true &&
          opened[source.sourceId]?.web == null &&
          conversion.decisions[source.sourceId]?.any(
                (decision) => decision.outcome == LegacyRecordOutcome.ambiguous,
              ) ==
              true;
      final d = source.descriptor;
      final writer = d['owner'] ?? d['writer'];
      // Prefer the original owner. An unanswered request to that owner
      // can move to a device attesting the exact source. Keep a substitute
      // once assigned so repeated rounds cannot swap the request back.
      if (existing != null &&
          (existing.contributionSha256 != null ||
              existing.assignedTo != writer)) {
        continue;
      }
      for (final candidate in {
        if (existing == null && writer is String) writer,
        ...(inventories.keys.toList()..sort()),
      }) {
        if (existing != null &&
            (candidate == existing.assignedTo ||
                !inventories[candidate]!.inventory.entries.any(
                  (entry) => entry.originSourceId == source.sourceId,
                ))) {
          continue;
        }
        final record = view.member(candidate)?.recordDigest;
        if (record == null ||
            candidate == _me ||
            !await _assignable(source, candidate, record, inventories)) {
          continue;
        }
        await _planMetadata('request', {
          'descriptor': source.descriptor,
          'assignedTo': candidate,
          'assignedRecord': record,
        });
        _progress(
          await transport.putMigrationRequest(
            auth,
            version: snapshot.version,
            source: source,
            assignedTo: candidate,
            assignedRecord: record,
          ),
        );
      }
    }
    if (projected is SurpriseMigrationProjectionLocal &&
        await (projected as SurpriseMigrationProjectionLocal)
            .hasPendingMigrationUndo()) {
      return SurpriseMigrationStatus.waiting;
    }
    if (!_active.every(inventories.containsKey) ||
        snapshot.devices.any(
          (d) => !d.revoked && d.commonFormat < kCommonEnvelopeV4Version,
        ) ||
        view.pending.isNotEmpty ||
        view.members.any((id) => !_active.contains(id))) {
      return SurpriseMigrationStatus.waiting;
    }
    if (!complete) {
      return awaitingEvidence && !assignedRequest
          ? SurpriseMigrationStatus.waitingForEvidence
          : SurpriseMigrationStatus.waiting;
    }
    try {
      await _cut(journal, required, opened, conversion);
    } on Object catch (error) {
      if (!_capacityError(error)) rethrow;
      return error is SyncTransportException ||
              await _visibleTooLarge(conversion.doc)
          ? SurpriseMigrationStatus.capacity
          : SurpriseMigrationStatus.waiting;
    }
    return SurpriseMigrationStatus.waiting;
  }

  Future<PersonView> _personView(FamilyDoc doc) async {
    final projection = local;
    return projection is SurpriseMigrationProjectionLocal
        ? await (projection as SurpriseMigrationProjectionLocal)
              .migrationPersonView(doc)
        : PersonView.fromDoc(
            doc,
            PersonViewIdentity.mobile(
              registry: view,
              localPersonId: view.myPerson,
            ),
          );
  }

  Future<bool> _visibleTooLarge(FamilyDoc doc) async {
    final visible = await _personView(doc);
    if (!visible.hasApprovedIdentity) return false;
    try {
      // A failure has to be reproducible with this actor's projection before
      // it becomes a product signal. This candidate stays on the device.
      await sealSimple(local, visible.doc, revision: snapshot.version);
      return false;
    } on EnvelopeTooLargeException {
      return true;
    } on EnvelopeException {
      return false;
    }
  }

  /// The newest stamp this phone wrote in [doc], or null.
  static Hlc? _newestOwnStamp(FamilyDoc doc, String node) {
    Hlc? newest;
    for (final collection in doc.collections.values) {
      for (final record in collection.values) {
        for (final field in record.fields.values) {
          final stamp = field.stamp;
          if (stamp.node == node && (newest == null || stamp > newest)) {
            newest = stamp;
          }
        }
      }
    }
    return newest;
  }

  Future<bool?> _recordBlockedFull(
    V2SyncState state,
    FamilyDoc current, {
    String? pendingWriter,
  }) async {
    final baseline = state.health?.sharedOwnStamp;
    final visible = await _personView(current);
    final newest = await _work((current, visible, local.node), (input) {
      final (current, visible, node) = input;
      var newest = _newestOwnStamp(visible.doc, node);
      if (visible.canWrite) {
        // Local deletions are authorized before writing the tombstone. Its
        // fields are scrubbed, so only its deletion stamp is evidence here.
        for (final collection in visible.doc.collections.keys) {
          for (final record in current.recordsIn(collection)) {
            final deleted = record.field(kDeletedField);
            if (record.isDeleted &&
                deleted != null &&
                deleted.stamp.node == node &&
                (newest == null || deleted.stamp > newest)) {
              newest = deleted.stamp;
            }
          }
        }
      }
      return newest;
    });
    final unshared =
        newest != null && (baseline == null || newest > Hlc.parse(baseline));
    await local.saveState(
      state.copyWith(
        health: _fullHealth(
          blocked: true,
          pendingWriter: pendingWriter,
          unshared: unshared,
          sharedOwnStamp: baseline,
        ),
      ),
    );
    return baseline == null ? null : !unshared;
  }

  Future<bool> _visibleEditsConfirmed(
    FamilyDoc installed,
    FamilyDoc confirmed,
  ) async {
    final visible = await _personView(installed);
    if (!visible.canWrite) return true;
    final previous = await _personView(confirmed);
    return _work(
      (installed, confirmed, visible.doc, previous.doc, local.node),
      (input) => _visibleEditsCovered(
        input.$1,
        input.$2,
        input.$3,
        input.$4,
        input.$5,
      ),
    );
  }

  static bool _visibleEditsCovered(
    FamilyDoc installed,
    FamilyDoc confirmed,
    FamilyDoc visible,
    FamilyDoc previous,
    String node,
  ) {
    final changes = <String, Map<String, SyncRecord>>{};
    for (final collection in visible.collections.keys) {
      for (final record in installed.recordsIn(collection)) {
        final fields = <String, FieldValue>{};
        if (record.isDeleted) {
          // A deletion matters if it took a visible record off this device.
          final deleted = record.field(kDeletedField);
          if (deleted != null &&
              deleted.stamp.node == node &&
              previous.record(collection, record.id)?.isDeleted == false) {
            fields[kDeletedField] = deleted;
          }
        } else if (visible.record(collection, record.id) case final row?) {
          for (final field in row.fields.entries) {
            if (field.value.stamp.node == node) {
              fields[field.key] = field.value;
            }
          }
        }
        if (fields.isNotEmpty) {
          changes.putIfAbsent(collection, () => {})[record.id] = SyncRecord(
            id: record.id,
            fields: fields,
          );
        }
      }
    }
    return confirmed.covers(
      FamilyDoc(listId: installed.listId, collections: changes),
    );
  }

  Future<void> _planMetadata(String operation, Map<String, Object?> data) =>
      local.updateMigrationJournal(
        (j) => j.planMetadata({
          'operation': operation,
          'version': snapshot.version,
          ...data,
        }),
      );

  LegacySlotRow _slotRow(V2MigrationRow row, {Uint8List? bytes}) {
    final d = row.source.descriptor;
    return LegacySlotRow(
      identity: (
        personId: d['personId'] as String,
        writer: d['writer'] as String,
        writerRecord: d['writerRecord'] as String,
        epoch: d['epoch'] as int,
        kid: d['kid'] as String,
        revision: row.source.revision,
        sha256: row.source.sha256,
      ),
      version: row.version!,
      isInbox: d['kind'] == 'inbox',
      bytes: bytes,
      downloadEtag: bytes == null ? null : _etag,
      retirementVersion: row.retirementVersion,
    );
  }

  final _observedLegacySlots = <SealedSlot>{};

  /// Whether this round preserved the exact published slot for the cut.
  bool observedLegacySlot(SealedSlot slot) =>
      _observedLegacySlots.contains(slot);

  /// Save receipts for exact snapshot rows, including before acceptance.
  Future<void> observeLegacySlots(Iterable<SealedSlot> confirmed) async {
    if (!approved) return;
    final journal = await _recoverObservationSpace(
      await local.readMigrationJournal(),
    );
    await _observeLegacySlots(confirmed, journal);
  }

  /// Older journals can be full after the current row has dropped a tombstone.
  Future<SurpriseMigrationJournal> _recoverObservationSpace(
    SurpriseMigrationJournal journal,
  ) async {
    if (journal.remainingPendingBytes >= 2 * kSlotPlainBytes) return journal;
    final index = await _Observations.read(journal, run);
    final groups = <(_ObservationWriter, String), List<_Observation>>{};
    for (final observation in index.byKey.values) {
      if (!view.selfEntitled(observation.person)) continue;
      groups
          .putIfAbsent((observation.origin, observation.docHash), () => [])
          .add(observation);
    }
    final current = {
      for (final row in snapshot.slots)
        (row.personId, row.deviceId, row.version),
    };
    final pinned = journal.pinnedSources;
    final discard = <MigrationSourceKey>{};
    for (final group in groups.values) {
      if (group.length < 2) continue;
      group.sort((a, b) => b.rowVersion.compareTo(a.rowVersion));
      final newest = group.first;
      final older = group
          .skip(1)
          .where(
            (observation) =>
                observation.rowVersion < newest.rowVersion &&
                observation.receivedAt < newest.receivedAt &&
                observation.key.revision < newest.key.revision &&
                !pinned.contains(observation.key) &&
                !current.contains((
                  observation.person,
                  observation.writer,
                  observation.rowVersion,
                )),
          );
      if (older.isEmpty) continue;
      final receipt = await _observationJson(journal, newest);
      final raw = journal.sealedSource(newest.key);
      if (raw == null && receipt['slot'] is! String) continue;
      final row = V2MigrationRow(
        source: V2MigrationSourceRef.fromDescriptor(
          _jsonMap(receipt['descriptor']),
        ),
        version: newest.rowVersion,
        available: false,
      );
      if (await _fromObservation(row, receipt, rawSlot: raw) != null) {
        discard.addAll(older.map((observation) => observation.key));
      }
    }
    if (discard.isEmpty) return journal;
    await local.updateMigrationJournal(
      (j) => j.discardSupersededObservations(discard),
    );
    return _readMigrationSource(local.readMigrationJournal);
  }

  Future<bool> _observeLegacySlots(
    Iterable<SealedSlot> confirmed,
    SurpriseMigrationJournal journal,
  ) async {
    final parsed = {
      for (final slot in confirmed)
        '${slot.header.personId}/${slot.header.writer}': slot,
    };
    final state = await local.readState();
    final byId = <String, (V2MigrationRow, SealedSlot)>{};
    for (final ref in snapshot.slots) {
      final writer = view.entitled(ref.deviceId, ref.personId);
      if (writer == null || !_active.contains(ref.deviceId)) continue;
      final slot = parsed[ref.key];
      if (slot == null) continue;
      final h = slot.header;
      final floor = state.minSlotRevisions[ref.key];
      if (floor != null && h.revision < floor) continue;
      final descriptor = V2MigrationSourceRef.fromDescriptor({
        'listId': _listId,
        'syncId': auth.syncId,
        'kind': 'slot',
        'personId': ref.personId,
        'writer': ref.deviceId,
        'writerRecord': writer.recordDigest,
        'epoch': h.epoch,
        'kid': h.kid,
        'revision': h.revision,
        'sha256': await _work(slot.bytes, sha256Hex),
      });
      final key = _key(descriptor);
      final original = journal.original(key);
      if (journal.hasAcknowledgement(key) ||
          (original != null &&
              _isObservation(original) &&
              journal.remainingPendingBytes >= 2 * slot.bytes.length)) {
        _observedLegacySlots.add(slot);
        continue;
      }
      if (original != null && !_isObservation(original)) continue;
      byId[descriptor.sourceId] = (
        V2MigrationRow(
          source: descriptor,
          version: ref.version,
          available: true,
        ),
        slot,
      );
    }
    if (byId.isEmpty) return false;
    final opened = await _collect(
      view: view,
      actorId: _me,
      keyring: await local.readKeyring(),
      rows: byId.values.map(
        (entry) => _slotRow(entry.$1, bytes: entry.$2.bytes),
      ),
    );
    final observed = [
      for (final entry in byId.entries)
        if (opened[entry.key]?.source case final result? when result.proven)
          (entry.value.$1, result, entry.value.$2),
    ];
    final saved = await _saveObservations(journal, [
      for (final (row, source, slot) in observed) (row, source, slot.bytes),
    ]);
    _observedLegacySlots.addAll(observed.map((entry) => entry.$3));
    return saved;
  }

  Future<bool> _saveObservations(
    SurpriseMigrationJournal journal,
    List<(V2MigrationRow, LegacyOpenedSource, Uint8List)> observed, {
    Map<MigrationSourceKey, Uint8List>? sealedSources,
  }) async {
    final pending =
        <MigrationSourceKey, (V2MigrationRow, LegacyOpenedSource)>{};
    final sealed = sealedSources ?? <MigrationSourceKey, Uint8List>{};
    final replacements = <(V2MigrationRow, FamilyDoc)>[];
    for (final (row, read, bytes) in observed) {
      final key = _key(row.source);
      final original = journal.original(key);
      if (original != null && !_isObservation(original)) continue;
      if (journal.hasAcknowledgement(key)) continue;
      if (row.available &&
          (original == null ||
              journal.remainingPendingBytes < 2 * bytes.length)) {
        replacements.add((row, read.doc));
      }
      if (original != null) continue;
      pending[key] = (row, read);
      if (journal.sealedSource(key) == null) sealed[key] = bytes;
    }
    if (pending.isEmpty && sealed.isEmpty && replacements.isEmpty) return false;
    final old = journal.originals;
    // The receipt behind the published inventory stays while there is room:
    // swapping it for a newer one publishes the inventory after every upload.
    final kept = journal.remainingPendingBytes >= 2 * kSlotPlainBytes
        ? _inventoryOrigins(journal)
        : const <String?>{};
    final pinned = {
      ...journal.pinnedSources,
      ...old.keys.where((key) => kept.contains(key.sourceId)),
    };
    final (originals, superseded) = await _work(
      (
        pending,
        sealed,
        journal.remainingPendingBytes,
        registry.toJson(),
        snapshot.version,
        _etag,
        _active.toList()..sort(),
        view.self.recordDigest,
        replacements,
        {
          for (final entry in old.entries)
            if (replacements.isNotEmpty &&
                !pinned.contains(entry.key) &&
                _isObservation(entry.value))
              entry.key: (
                entry.value,
                journal.sealedSource(entry.key)?.length ?? 0,
              ),
        },
      ),
      (input) {
        var budget = input.$3;
        final latest = {
          for (final (row, doc) in input.$9)
            _observationWriter(row.source.descriptor): (row, doc),
        };
        final superseded = <MigrationSourceKey>{};
        for (final entry in input.$10.entries) {
          final (bytes, sealedLength) = entry.value;
          final receipt = _jsonMap(_bytesToJson.convert(bytes));
          final descriptor = _jsonMap(receipt['descriptor']);
          final replacement = latest[_observationWriter(descriptor)];
          if (replacement == null ||
              receipt['at'] is! int ||
              (receipt['at'] as int) >= input.$5 ||
              receipt['rowVersion'] is! int ||
              (receipt['rowVersion'] as int) >= replacement.$1.version! ||
              entry.key.revision >= replacement.$1.source.revision ||
              !replacement.$2.covers(
                FamilyDoc.fromJson(_jsonMap(receipt['doc'])),
              )) {
            continue;
          }
          superseded.add(entry.key);
          budget += bytes.length + sealedLength;
        }
        void charge(int bytes) {
          budget -= bytes;
          if (budget < 0) {
            throw const EnvelopeTooLargeException('Migration journal is full');
          }
        }

        for (final entry in input.$2.entries) {
          charge(entry.value.length);
          if (sha256Hex(entry.value) != entry.key.sha256) {
            throw const FormatException(
              'Sealed source does not match the manifest',
            );
          }
        }
        final originals = <MigrationSourceKey, Uint8List>{};
        for (final entry in input.$1.entries) {
          final (row, read) = entry.value;
          final bytes = utf8.encode(
            canonicalJsonOf({
              'at': input.$5,
              'etag': input.$6,
              'active': input.$7,
              'registry': input.$4,
              'observerRecord': input.$8,
              'descriptor': row.source.descriptor,
              'rowVersion': row.version,
              'doc': read.doc.toJson(),
              'seen': _marks(read.seen),
              'ps': _marks(read.planInboxSeen),
              'x': _marks(read.rejectedInboxes),
            }),
          );
          charge(bytes.length);
          originals[entry.key] = bytes;
        }
        return (originals, superseded);
      },
    );
    if (originals.isEmpty && sealed.isEmpty && superseded.isEmpty) return false;
    await local.updateMigrationJournal((j) {
      j.discardSupersededObservations(superseded);
      sealed.forEach(j.retainVerifiedSealedSource);
      originals.forEach(j.retainEncodedOriginal);
    });
    return true;
  }

  Future<LegacyOpenedSource?> _fromObservation(
    V2MigrationRow row,
    Map<String, Object?> json, {
    DeviceRecord? contributor,
    Uint8List? rawSlot,
  }) async {
    final observer = contributor?.deviceId ?? _me;
    final signing = contributor?.keys.signing ?? view.self.signingKey;
    final at = json['at'];
    final observedVersion = json['rowVersion'];
    final descriptor = row.source.descriptor;
    if (at is! int ||
        json['etag'] != '"$at"' ||
        observedVersion is! int ||
        row.version == null ||
        descriptor['kind'] != 'slot' ||
        descriptor['listId'] != _listId ||
        descriptor['syncId'] != auth.syncId ||
        json['observerRecord'] == null ||
        json['active'] is! List) {
      return null;
    }
    final slot = _slotRow(row);
    if (!legacyReceiptChronology(
      current: _anchor,
      view: view,
      writer: slot.identity.writer,
      receivedAt: at,
      observedVersion: observedVersion,
      currentRowVersion: slot.version,
      retirementVersion: row.retirementVersion,
    )) {
      return null;
    }
    final currentView = contributor == null
        ? view
        : await registry.viewFor(
            me: observer,
            mySigningKey: signing,
            livePeople: view.livePeople,
          );
    if (!currentView.selfEntitled(slot.identity.personId)) return null;
    if (json['descriptor'] != null &&
        legacyMigrationDigest(_jsonMap(json['descriptor'])) !=
            row.source.sourceId) {
      return null;
    }
    final history = await DeviceRegistry.fromJsonVerified(
      json['registry'],
      anchor: RegistryAnchor(deviceId: observer, signingKey: signing),
    );
    final before = await history.viewFor(
      me: observer,
      mySigningKey: signing,
      livePeople: view.livePeople,
    );
    final writer = before.entitled(
      slot.identity.writer,
      slot.identity.personId,
    );
    final active = (json['active'] as List).cast<String>();
    if (!before.selfApproved ||
        before.revokedByOthers ||
        before.self.recordDigest != json['observerRecord'] ||
        !active.contains(observer) ||
        !active.contains(slot.identity.writer) ||
        !before.selfEntitled(slot.identity.personId) ||
        slot.identity.epoch > before.epoch ||
        writer?.recordDigest != slot.identity.writerRecord) {
      return null;
    }
    final proof = await _work(
      (
        rawSlot,
        json['slot'],
        row.source.sha256,
        writer!.signingKey,
        json['doc'],
        slot.identity,
        _listId,
      ),
      (input) async {
        final bytes = input.$1 ?? decodeBase64Url(input.$2 as String);
        if (sha256Hex(bytes) != input.$3) return null;
        final sealed = SealedSlot.parse(bytes);
        final h = sealed.header;
        final expected = input.$6;
        if (h.listId != input.$7 ||
            h.personId != expected.personId ||
            h.writer != expected.writer ||
            h.epoch != expected.epoch ||
            h.kid != expected.kid ||
            h.revision != expected.revision) {
          return null;
        }
        if (!await sealed.verifySignature(input.$4)) return null;
        return (sealed.header.policy, FamilyDoc.fromJson(_jsonMap(input.$5)));
      },
    );
    if (proof == null ||
        !legacyScopeContentsMatch(proof.$2, slot.identity.personId)) {
      return null;
    }
    return LegacyOpenedSource(
      sourceId: row.source.sourceId,
      syncId: auth.syncId,
      kind: LegacySourceKind.adopted,
      doc: proof.$2,
      slot: slot.identity,
      personId: slot.identity.personId,
      policy: proof.$1,
      rowVersion: observedVersion,
      seen: _readMarks(json['seen']),
      writerPersonId: writer.personId,
      planInboxSeen: _readMarks(json['ps']),
      rejectedInboxes: _readMarks(json['x']),
    );
  }

  Future<RegistryView?> _sponsorView(DeviceRecord web, {String? mobile}) async {
    for (final id in mobile == null ? view.members : [mobile]) {
      final member = view.member(id);
      if (member == null ||
          member.kind != DeviceKind.mobile ||
          member.personId != web.personId ||
          !_active.contains(id)) {
        continue;
      }
      final sponsor = id == _me
          ? view
          : await registry.viewFor(
              me: id,
              mySigningKey: member.signingKey,
              livePeople: view.livePeople,
            );
      if (sponsor.ownWebs().any(
        (device) =>
            device.deviceId == web.deviceId &&
            device.recordDigest == web.digest,
      )) {
        return sponsor;
      }
    }
    return null;
  }

  Future<bool> _assignable(
    V2MigrationSourceRef source,
    String device,
    String record,
    Map<String, SignedLegacyInventory> inventories,
  ) async {
    final credential = activeCredential(snapshot.devices, device);
    final actor = _record(device, record);
    final d = source.descriptor;
    if (actor == null ||
        (credential?.commonFormat ?? 0) < kCommonEnvelopeV4Version) {
      return false;
    }
    final person = d['personId'];
    if (person is String &&
        (actor.personId == null || actor.personId == person)) {
      return false;
    }
    if (d['kind'] == 'inbox') {
      if (d['writer'] is! String || d['writerRecord'] is! String) return false;
      final web = _record(d['writer'] as String, d['writerRecord'] as String);
      if (web == null || web.kind != DeviceKind.web || web.personId == person) {
        return false;
      }
      return _sponsorView(
        web,
        mobile: device == web.deviceId ? null : device,
      ).then((sponsor) => sponsor != null);
    }
    if (d['owner'] == device ||
        (d['writer'] == device && d['writerRecord'] == record)) {
      return true;
    }
    return inventories[device]?.inventory.entries.any(
          (entry) => entry.originSourceId == source.sourceId,
        ) ??
        false;
  }

  Future<({List<int> bytes, CommonKeyMode mode, String? kid})?> _secret({
    String? kid,
    bool forSending = false,
  }) async {
    if (snapshot.minCommonFormat == 1) {
      return kid == null
          ? (
              bytes: local.familyKey.bytes,
              mode: CommonKeyMode.simple,
              kid: null,
            )
          : null;
    }
    final head = peekFamilyEnvelope(snapshot.common);
    final use = kid ?? head.kid;
    final ring = (await local.readCommonKeys())?.keyring;
    final active = _active;
    final candidate = forSending
        ? ring?.forSealingIn(
            view,
            syncId: auth.syncId,
            extra: (c) =>
                c.kid == use &&
                c.audience.every((m) => active.contains(m.deviceId)),
          )
        : ring?.entry(use)?.candidate;
    if (candidate == null ||
        candidate.listId != _listId ||
        candidate.syncId != auth.syncId) {
      return null;
    }
    return (bytes: candidate.secret, mode: CommonKeyMode.epoch, kid: use);
  }

  LegacyContributionHeader _contributionHeader(
    V2MigrationRequest request,
    CommonKeyMode mode,
    String? kid,
  ) => LegacyContributionHeader(
    listId: _listId,
    syncId: auth.syncId,
    requestId: request.requestId,
    sourceId: request.source.sourceId,
    sourceRevision: request.source.revision,
    sourceSha256: request.source.sha256,
    from: request.assignedTo,
    fromRecord: request.assignedRecord,
    mode: mode,
    kid: kid,
  );

  static LegacyContributionPayload? _payload(
    V2MigrationSourceRef ref,
    LegacyOpenedSource source,
    Uint8List? rawSlot,
    V2MigrationRow? row, {
    Map<String, Object?>? observation,
  }) {
    final kind = ref.descriptor['kind'];
    if (kind == 'slot' && rawSlot == null && observation == null) return null;
    if (kind == 'inbox' && rawSlot == null) return null;
    if (!const {
      'slot',
      'edit',
      'overflow',
      'scopeCopy',
      'inbox',
    }.contains(kind)) {
      return null;
    }
    final inbox = source.web?.slot;
    return LegacyContributionPayload(
      descriptor: ref.descriptor,
      records: source.doc.toJson(),
      provenance: [
        if (observation != null && (kind == 'scopeCopy' || rawSlot == null))
          {'observation': observation}
        else if (rawSlot != null)
          {
            'slot': encodeBase64Url(rawSlot),
            'rowVersion': row?.version,
            'ps': _marks(source.planInboxSeen),
            'x': _marks(source.rejectedInboxes),
            if (inbox != null) ...{
              'foreignRecords': inbox.foreignRecords,
              'planRecords': inbox.planRecords,
              'wishPlans': inbox.wishPlans,
            },
          },
      ],
      seen: _marks(source.seen),
    );
  }

  Future<void> _contribute(
    V2MigrationRequest request,
    LegacyContributionPayload payload,
    SurpriseMigrationJournal journal, {
    SurpriseMigrationConservation? conservation,
  }) async {
    final secret = await _secret(forSending: true);
    if (secret == null) return;
    conservation?._checkPacing();
    final seen = SyncUploadClockException.seenStamp(
      await local.common(),
      local.node,
    );
    final key = _key(request.source);
    final id = 'contribution/${request.requestId}/${secret.kid ?? 'simple'}';
    final previous = journal.attempts[id];
    final LegacyContributionEnvelope envelope;
    final Hlc? stamp;
    if (previous != null) {
      (envelope, stamp) = await _work(
        (
          previous.bytes,
          _contributionHeader(request, secret.mode, secret.kid),
          registry.recordByDigest(view.self.recordDigest)!,
          secret.bytes,
        ),
        (input) async {
          final saved = LegacyContributionEnvelope.fromJson(
            _bytesToJson.convert(input.$1),
          );
          final opened = await saved.open(
            expected: input.$2,
            record: input.$3,
            commonSecret: input.$4,
          );
          return (saved, FamilyDoc.fromJson(opened.records).maxStamp);
        },
      );
    } else {
      stamp = await _work(
        payload.records,
        (records) => FamilyDoc.fromJson(records).maxStamp,
      );
      SyncUploadClockException.check(stamp, seen: seen);
      final serialized = await _work(
        (
          _contributionHeader(request, secret.mode, secret.kid),
          payload,
          secret.bytes,
          registry.recordByDigest(view.self.recordDigest)!,
          local.keys,
          !journal.hasOriginal(key),
        ),
        (input) async {
          final envelope = await LegacyContributionEnvelope.seal(
            header: input.$1,
            payload: input.$2,
            commonSecret: input.$3,
            record: input.$4,
            signer: input.$5,
          );
          return (
            envelope,
            utf8.encode(jsonEncode(envelope.toJson())),
            input.$6 ? utf8.encode(canonicalJsonOf(input.$2.toJson())) : null,
          );
        },
      );
      envelope = serialized.$1;
      await local.updateMigrationJournal((j) {
        if (serialized.$3 case final original?) {
          j.retainEncodedOriginal(key, original);
        }
        j.prepareAttempt(
          SurpriseMigrationAttempt.encoded(
            id: id,
            kind: MigrationAttemptKind.contribution,
            version: snapshot.version,
            bytes: serialized.$2,
            sources: {key: null},
          ),
        );
      });
    }
    await _checkContributionVersion();
    Future<V2MigrationResult<V2MigrationReceipt>> publish() {
      transport.checkPhoneUploadStamp(stamp, seen: seen);
      return transport.putMigrationSource(
        auth,
        version: snapshot.version,
        request: request,
        envelope: envelope,
      );
    }

    final result = await (conservation?._write(publish) ?? publish());
    if (result is V2MigrationOk<V2MigrationReceipt>) {
      await local.updateMigrationJournal(
        (j) => j.recordAttemptResult(id, MigrationAttemptResult.uploaded),
      );
    }
    _progress(result);
  }

  Set<String> _requiredScopeRows(List<LegacySlotRow> rows, String person) => {
    for (final row in rows)
      if (!row.isInbox && row.identity.personId == person)
        legacySourceId(row.descriptor(_anchor)),
  };

  Future<LegacyOpenedSource?> _readQueueContribution(
    V2MigrationSourceRef ref,
    DeviceRecord web,
    FamilyDoc doc,
    LegacyContributionPayload payload,
    List<LegacySlotRow> rows,
  ) async {
    final d = ref.descriptor;
    if (web.kind != DeviceKind.web ||
        d['owner'] != web.deviceId ||
        d['ownerRecord'] != web.digest ||
        payload.provenance.length != 1) {
      return null;
    }
    final sponsor = await _sponsorView(web);
    if (sponsor == null) return null;
    final queue = _jsonMap(payload.provenance.single['queue']);
    final deliveryId = queue['deliverySourceId'];
    final delivery = rows
        .where(
          (row) =>
              row.isInbox &&
              legacySourceId(row.descriptor(_anchor)) == deliveryId,
        )
        .firstOrNull;
    if (deliveryId != null && delivery == null) return null;
    final source = LegacyLocalSource(
      kind: LegacyLocalKind.webQueue,
      owner: web.deviceId,
      ownerRecord: web.digest,
      personId: d['personId'] as String,
      id: d['id'] as String,
      revision: ref.revision,
      doc: doc,
      delivery: delivery,
      queue: WebInboxEntry(
        id: queue['id'] as String,
        delta: doc,
        newGifts: (queue['newGifts'] as List).cast<String>().toSet(),
        newPlans: (queue['newPlans'] as List).cast<String>().toSet(),
      ),
    );
    if (await _work((
          source,
          _anchor,
        ), (input) => legacySourceId(input.$1.descriptor(input.$2))) !=
        ref.sourceId) {
      return null;
    }
    return (await _collect(
      view: sponsor,
      actorId: web.deviceId,
      keyring: SurpriseKeyring.empty,
      rows: rows,
      local: [source],
    ))[ref.sourceId]?.source;
  }

  Future<LegacyOpenedSource?> _readContribution(
    V2MigrationRequest request,
    V2MigrationRow? row,
    List<LegacySlotRow> rows,
  ) async {
    final got = await transport.getMigrationSource(
      auth,
      version: snapshot.version,
      request: request,
    );
    if (got is V2MigrationMissing) return null;
    final envelope = _read(got);
    if (await _work(envelope, (value) => value.sha256) !=
        request.contributionSha256) {
      return null;
    }
    final record = _record(request.assignedTo, request.assignedRecord);
    final secret = await _secret(kid: envelope.header.kid);
    if (record == null || secret == null) return null;
    final ref = request.source;
    final d = ref.descriptor;
    try {
      final (payload, doc) = await _work(
        (
          envelope,
          _contributionHeader(request, secret.mode, secret.kid),
          record,
          secret.bytes,
        ),
        (input) async {
          final payload = await input.$1.open(
            expected: input.$2,
            record: input.$3,
            commonSecret: input.$4,
          );
          return (payload, FamilyDoc.fromJson(payload.records));
        },
      );
      final person = d['personId'];
      if (doc.listId != _listId || person is! String) return null;
      if (d['kind'] == 'webQueue') {
        return await _readQueueContribution(ref, record, doc, payload, rows);
      }
      if (const {'edit', 'overflow', 'scopeCopy'}.contains(d['kind'])) {
        if (d['owner'] != record.deviceId ||
            d['ownerRecord'] != record.digest) {
          return null;
        }
        final entry = LegacyLocalSource(
          kind: LegacyLocalKind.values.byName(d['kind'] as String),
          owner: record.deviceId,
          ownerRecord: record.digest,
          personId: person,
          id: d['id'] as String,
          revision: ref.revision,
          doc: doc,
        );
        if (await _work(
              (entry, _anchor, d['originSourceId']),
              (input) => legacySourceId({
                ...input.$1.descriptor(input.$2),
                if (input.$3 case final String origin) 'originSourceId': origin,
              }),
            ) !=
            ref.sourceId) {
          return null;
        }
        final authorView = await registry.viewFor(
          me: record.deviceId,
          mySigningKey: record.keys.signing,
          livePeople: view.livePeople,
        );
        final observation = payload.provenance.firstOrNull?['observation'];
        final origin = d['originSourceId'];
        if (entry.kind == LegacyLocalKind.scopeCopy &&
            origin is String &&
            observation is Map) {
          var original = rows
              .where((row) => legacySourceId(row.descriptor(_anchor)) == origin)
              .firstOrNull;
          final observed = _jsonMap(observation);
          if (original == null) {
            final originRef = V2MigrationSourceRef.fromDescriptor(
              _jsonMap(observed['descriptor']),
            );
            final rowVersion = observed['rowVersion'];
            if (originRef.sourceId == origin &&
                originRef.descriptor['kind'] == 'slot' &&
                rowVersion is int) {
              original = _slotRow(
                V2MigrationRow(
                  source: originRef,
                  version: rowVersion,
                  available: false,
                ),
              );
            }
          }
          if (original != null) {
            final originalRef = V2MigrationSourceRef.fromDescriptor(
              original.descriptor(_anchor),
            );
            final adopted = await _fromObservation(
              V2MigrationRow(
                source: originalRef,
                version: original.version,
                available: original.bytes != null,
                retirementVersion: original.retirementVersion,
              ),
              _jsonMap(observation),
              contributor: record,
            );
            if (adopted != null && adopted.doc.sameContents(doc)) {
              return LegacyOpenedSource(
                sourceId: ref.sourceId,
                syncId: auth.syncId,
                kind: LegacySourceKind.adopted,
                doc: doc,
                personId: person,
                slot: adopted.slot,
                rowVersion: adopted.rowVersion,
                policy: adopted.policy,
                seen: adopted.seen,
                writerPersonId: adopted.writerPersonId,
              );
            }
          }
        }
        return (await _collect(
          view: authorView,
          actorId: record.deviceId,
          keyring: SurpriseKeyring.empty,
          local: [entry],
        ))[ref.sourceId]?.source;
      }
      if (row == null ||
          payload.provenance.length != 1 ||
          !const {'slot', 'inbox'}.contains(d['kind'])) {
        return null;
      }
      final observation = payload.provenance.single['observation'];
      if (d['kind'] == 'slot' && observation is Map) {
        final adopted = await _fromObservation(
          row,
          _jsonMap(observation),
          contributor: record,
        );
        return adopted != null && adopted.doc.sameContents(doc)
            ? adopted
            : null;
      }
      if (row.retirementVersion != null) return null;
      final writer = _record(
        d['writer'] as String,
        d['writerRecord'] as String,
      );
      if (writer == null ||
          writer.personId == null ||
          writer.personId == person) {
        return null;
      }
      final isInbox = d['kind'] == 'inbox';
      if (isInbox) {
        if (writer.kind != DeviceKind.web ||
            await _sponsorView(
                  writer,
                  mobile: record.deviceId == writer.deviceId
                      ? null
                      : record.deviceId,
                ) ==
                null) {
          return null;
        }
      } else if (record.deviceId != writer.deviceId ||
          view.entitled(writer.deviceId, person) == null) {
        return null;
      }
      final proof = payload.provenance.single;
      final encoded = proof['slot'];
      if (encoded is! String) return null;
      if (proof['rowVersion'] != row.version) return null;
      final sealed = await _work((encoded, ref.sha256), (input) {
        final raw = decodeBase64Url(input.$1);
        return sha256Hex(raw) == input.$2 ? SealedSlot.parse(raw) : null;
      });
      if (sealed == null) return null;
      final slot = _slotRow(row);
      final h = sealed.header;
      if (h.listId != _listId ||
          h.writer != slot.identity.writer ||
          h.personId != person ||
          h.epoch != slot.identity.epoch ||
          h.kid != slot.identity.kid ||
          h.revision != slot.identity.revision ||
          h.epoch > view.epoch ||
          h.revision > _now + kMaxSlotClockSkew.inMilliseconds ||
          !await _work((
            sealed,
            writer.keys.signing,
          ), (input) => input.$1.verifySignature(input.$2)) ||
          !legacyScopeContentsMatch(doc, person)) {
        return null;
      }
      final seen = _readMarks(payload.seen);
      LegacyWebSource? web;
      if (isInbox) {
        final foreign = proof['foreignRecords'];
        final plans = proof['planRecords'];
        final wishPlans = proof['wishPlans'];
        if (!isJsonInt(foreign) || !isJsonInt(plans) || !isJsonInt(wishPlans)) {
          return null;
        }
        web = LegacyWebSource(
          webId: writer.deviceId,
          webPersonId: writer.personId!,
          nowMillis: _now,
          requiredScopeSources: _requiredScopeRows(rows, person),
          tombstoneBudget: kMaxWebTombstonesPerDay,
          slot: OpenedSlot(
            header: h,
            doc: doc,
            seen: seen,
            foreignRecords: foreign as int,
            planRecords: plans as int,
            wishPlans: wishPlans as int,
          ),
        );
      }
      return LegacyOpenedSource(
        sourceId: ref.sourceId,
        syncId: auth.syncId,
        kind: isInbox ? LegacySourceKind.inbox : LegacySourceKind.slot,
        doc: doc,
        slot: slot.identity,
        personId: person,
        rowVersion: row.version,
        seen: seen,
        policy: isInbox ? null : h.policy,
        writerPersonId: writer.personId,
        planInboxSeen: _readMarks(proof['ps']),
        rejectedInboxes: _readMarks(proof['x']),
        web: web,
      );
    } on EnvelopeException {
      return null;
    } on ProtectedEnvelopeException {
      return null;
    } on RegistryException {
      return null;
    } on TypeError {
      return null;
    } on FormatException {
      return null;
    }
  }

  static V2MigrationSourceRef _commonRefFor(
    FamilyDoc common,
    String syncId,
    String hash,
  ) => V2MigrationSourceRef.fromDescriptor({
    'listId': common.listId,
    'syncId': syncId,
    'kind': 'localCommon',
    'revision': common.maxStamp?.millis ?? 0,
    'sha256': hash,
  });

  Future<V2MigrationSourceRef> _commonRef(FamilyDoc common) => _work((
    common,
    auth.syncId,
  ), (input) => _commonRefFor(input.$1, input.$2, _docHash(input.$1)));

  static Future<
    ({MigrationSourceKey key, Map<String, Object?> descriptor, Uint8List bytes})
  >
  encodeLegacyCommon(
    FamilyDoc common, {
    required SyncIdentityV2 identity,
    Future<T> Function<T>(Future<T> Function()) run = runTask,
  }) {
    if (common.listId != identity.listId) {
      throw const FormatException('Late common outside the generation');
    }
    return run(
      taskWith((common, identity.syncId), (input) {
        final bytes = _docBytes(input.$1);
        final ref = _commonRefFor(input.$1, input.$2, sha256Hex(bytes));
        return (key: _key(ref), descriptor: ref.descriptor, bytes: bytes);
      }),
    );
  }

  LegacyOpenedSource _commonSource(FamilyDoc common, String sourceId) =>
      LegacyOpenedSource(
        sourceId: sourceId,
        syncId: auth.syncId,
        kind: LegacySourceKind.common,
        doc: common,
      );

  Future<LegacySurpriseConversion> _convert(
    Iterable<LegacyOpenedSource> sources,
    Iterable<V2MigrationSourceRef> refs, {
    FamilyDoc? confirmed,
  }) => _work(
    (
      _listId,
      auth.syncId,
      sources.toList(),
      confirmed,
      refs.map((r) => r.descriptor['personId']).whereType<String>().toSet(),
    ),
    (input) => convertLegacySurprises(
      listId: input.$1,
      syncId: input.$2,
      sources: input.$3,
      confirmed: input.$4,
      inventoriedScopes: input.$5,
    ),
  );

  Future<Set<String>> _covered(
    LegacySurpriseConversion conversion,
    FamilyDoc reopened,
    Iterable<String> ids,
  ) => _work(
    (conversion, reopened, ids.toList()),
    (input) => {
      for (final id in input.$3)
        if (input.$1.coversSource(id, reopened: input.$2)) id,
    },
  );

  Future<Map<String, Object?>> _observationJson(
    SurpriseMigrationJournal journal,
    _Observation observation, {
    bool metadataOnly = false,
  }) => _work((journal.original(observation.key)!, metadataOnly), (input) {
    final json = _jsonMap(_bytesToJson.convert(input.$1));
    if (input.$2) {
      json.remove('doc');
      json.remove('slot');
    }
    return json;
  });

  Future<LegacyAdoptionReceipt?> _receiptFor(
    FamilyDoc doc,
    String person,
    _Observations observations,
    SurpriseMigrationJournal journal,
  ) async {
    final hash = await _work(doc, _docHash);
    final observation = _preferObservations(
      observations.byDoc[(person, hash)] ?? const [],
      journal,
    ).firstOrNull;
    return observation == null
        ? null
        : _receiptFromObservation(journal, observation);
  }

  static Set<String?> _inventoryOrigins(SurpriseMigrationJournal journal) => {
    for (final entry
        in journal.inventory?.inventory.entries ??
            const <LegacyInventoryEntry>[])
      entry.originSourceId,
  };

  List<_Observation> _preferObservations(
    Iterable<_Observation> candidates,
    SurpriseMigrationJournal journal,
  ) {
    final previous = _inventoryOrigins(journal);
    final versions = {for (final row in snapshot.slots) row.key: row.version};
    int rank(_Observation observation) {
      if (!_active.contains(observation.writer) ||
          view.revoked.contains(observation.writer)) {
        return view.explicitlyRevoked.contains(observation.writer) ? 3 : 4;
      }
      if (previous.contains(observation.key.sourceId)) return 0;
      return versions['${observation.person}/${observation.writer}'] ==
              observation.rowVersion
          ? 1
          : 2;
    }

    return candidates.toList()..sort((a, b) {
      final order = rank(a).compareTo(rank(b));
      return order != 0 ? order : a.key.sourceId.compareTo(b.key.sourceId);
    });
  }

  final _receipts = <MigrationSourceKey, Future<LegacyAdoptionReceipt>>{};

  Future<LegacyAdoptionReceipt> _receiptFromObservation(
    SurpriseMigrationJournal journal,
    _Observation observation,
  ) => _receipts.putIfAbsent(observation.key, () async {
    final original = await _observationJson(
      journal,
      observation,
      metadataOnly: true,
    );
    final ref = V2MigrationSourceRef.fromDescriptor(
      _jsonMap(original['descriptor']),
    );
    final row = _slotRow(
      V2MigrationRow(
        source: ref,
        version: original['rowVersion'] as int,
        available: false,
      ),
    );
    final before = await _work(
      (
        original['registry'],
        view.anchor,
        _me,
        view.self.signingKey,
        view.livePeople,
      ),
      (input) async {
        final historical = await DeviceRegistry.fromJsonVerified(
          input.$1,
          anchor: input.$2,
        );
        return historical.viewFor(
          me: input.$3,
          mySigningKey: input.$4,
          livePeople: input.$5,
        );
      },
    );
    return LegacyAdoptionReceipt(
      anchor: LegacySnapshotAnchor(
        listId: _listId,
        syncId: auth.syncId,
        etag: original['etag'] as String,
        version: original['at'] as int,
        activeDevices: (original['active'] as List).cast<String>().toSet(),
      ),
      row: row,
      observer: _me,
      observerRecord: original['observerRecord'] as String,
      historicalView: before,
      seen: _readMarks(original['seen']),
      copySha256: observation.docHash,
    );
  });

  Future<List<LegacyLocalSource>> _localSources(
    SurpriseMigrationJournal journal,
    _Observations observations, {
    FamilyDoc? confirmed,
  }) async {
    final stored = await _readMigrationSource(local.readMigrationScopes);
    final previous = {
      for (final entry
          in journal.inventory?.inventory.entries ??
              const <LegacyInventoryEntry>[])
        entry.id: entry,
    };
    final slots = confirmed == null
        ? null
        : switch (local) {
            final RecoveryMigrationLocal recovery =>
              await recovery.readRecoveryMigrationSlots(),
            _ => await local.slots(),
          };
    final ring = confirmed == null ? null : await local.readKeyring();
    final result = <LegacyLocalSource>[];
    for (final person in stored.keys.toList()..sort()) {
      if (!view.selfEntitled(person)) continue;
      final data = stored[person]!;
      if (data.scope case final scope? when scope.collections.isNotEmpty) {
        OpenedSlot? published;
        final ownSlot = slots?.slotOf(person, _me);
        if (ownSlot != null) {
          final h = ownSlot.header;
          final candidate = ring!.keyFor(person, h.epoch, h.kid);
          if (candidate != null) {
            try {
              published = await _work(
                (ownSlot, _listId, candidate, view.self.signingKey),
                (input) => input.$1.open(
                  expectedListId: input.$2,
                  key: input.$3,
                  signingKey: input.$4,
                ),
              );
            } on ProtectedEnvelopeException {
              // Keep the unresolved original scope below.
            }
          }
        }
        final edits = await _work((
          scope,
          confirmed,
          published,
          _me,
        ), (input) => _authoredFields(input.$1, input.$2, input.$3, input.$4));
        if (edits.collections.isNotEmpty) {
          result.add(
            await _localSource(person, LegacyLocalKind.edit, edits, previous),
          );
        }
        if (!scope.sameContents(edits)) {
          result.add(
            await _localSource(
              person,
              LegacyLocalKind.scopeCopy,
              scope,
              previous,
              receipt: await _receiptFor(scope, person, observations, journal),
            ),
          );
        }
      }
      if (data.overflow case final overflow?
          when overflow.collections.isNotEmpty) {
        result.add(
          await _localSource(
            person,
            LegacyLocalKind.overflow,
            overflow,
            previous,
          ),
        );
      }
    }
    if (confirmed == null) {
      final coveredTombstones = <(String, String, String)>{};
      final coveredDocs = <String, FamilyDoc>{};
      for (final observation in _preferObservations(
        observations.byKey.values,
        journal,
      )) {
        final person = observation.person;
        if (!view.selfEntitled(person)) continue;
        final current = stored[person]?.scope;
        final lostTombstones = observation.tombstones.where(
          (entry) => current?.record(entry.$1, entry.$2)?.isDeleted != true,
        );
        if (lostTombstones.isEmpty) continue;
        final (doc, live) = await _work(journal.original(observation.key)!, (
          bytes,
        ) {
          final doc = FamilyDoc.fromJson(
            _jsonMap(_jsonMap(_bytesToJson.convert(bytes))['doc']),
          );
          final live = FamilyDoc(
            listId: doc.listId,
            collections: {
              for (final collection in doc.collections.entries)
                if (collection.value.values.any((record) => !record.isDeleted))
                  collection.key: {
                    for (final record in collection.value.values)
                      if (!record.isDeleted) record.id: record,
                  },
            },
          );
          return (doc, live);
        });
        final covered =
            coveredDocs[person] ?? current ?? FamilyDoc.empty(doc.listId);
        final tombstones = lostTombstones.map(
          (entry) => (person, entry.$1, entry.$2),
        );
        if (tombstones.every(coveredTombstones.contains) &&
            covered.covers(live)) {
          continue;
        }
        coveredTombstones.addAll(tombstones);
        coveredDocs[person] = covered.merge(doc);
        result.add(
          await _localSource(
            person,
            LegacyLocalKind.scopeCopy,
            doc,
            previous,
            receipt: await _receiptFromObservation(journal, observation),
            identity: observation.key.sourceId,
          ),
        );
      }
    }
    return result;
  }

  static FamilyDoc _authoredFields(
    FamilyDoc scope,
    FamilyDoc? confirmed,
    OpenedSlot? published,
    String actor,
  ) {
    final collections = <String, Map<String, SyncRecord>>{};
    for (final collection in scope.collections.entries) {
      for (final record in collection.value.values) {
        final fields = <String, FieldValue>{
          for (final entry in record.fields.entries)
            if (entry.value.stamp.node == actor) entry.key: entry.value,
        };
        if (fields.isEmpty) continue;
        final name = collection.key == Collections.gifts
            ? Collections.surprises
            : collection.key;
        if (confirmed != null &&
            confirmed.record(name, record.id) == null &&
            (fields.length != record.fields.length ||
                published?.doc.record(collection.key, record.id) != null ||
                (published != null &&
                    fields.values.every(
                      (field) =>
                          field.stamp.millis <= published.header.revision,
                    )))) {
          // A copy or an edit to a previously published record is not a
          // creation. A compacted record must not reappear after the cut.
          continue;
        }
        collections.putIfAbsent(collection.key, () => {})[record.id] =
            SyncRecord(id: record.id, fields: fields);
      }
    }
    return FamilyDoc(listId: scope.listId, collections: collections);
  }

  Future<LegacyLocalSource> _localSource(
    String person,
    LegacyLocalKind kind,
    FamilyDoc doc,
    Map<String, LegacyInventoryEntry> previous, {
    LegacyAdoptionReceipt? receipt,
    String? identity,
  }) => _work(
    (
      _anchor,
      _me,
      view.self.recordDigest,
      person,
      kind,
      doc,
      previous,
      receipt,
      identity,
    ),
    (input) => _buildLocalSource(
      input.$1,
      input.$2,
      input.$3,
      input.$4,
      input.$5,
      input.$6,
      input.$7,
      receipt: input.$8,
      identity: input.$9,
    ),
  );

  static LegacyLocalSource _buildLocalSource(
    LegacySnapshotAnchor anchor,
    String actor,
    String record,
    String person,
    LegacyLocalKind kind,
    FamilyDoc doc,
    Map<String, LegacyInventoryEntry> previous, {
    LegacyAdoptionReceipt? receipt,
    String? identity,
  }) {
    final id =
        'm-${legacyMigrationDigest({'person': person, 'kind': kind.name, 'origin': ?identity}).substring(0, 40)}';
    final old = previous[id];
    LegacyLocalSource make(int rev) => LegacyLocalSource(
      kind: kind,
      owner: actor,
      ownerRecord: record,
      personId: person,
      id: id,
      revision: rev,
      doc: doc,
      receipt: receipt,
    );
    final next = make(old?.revision ?? 1);
    final descriptor = next.descriptor(anchor);
    return old == null ||
            (old.sha256 == descriptor['sha256'] &&
                old.originSourceId == descriptor['originSourceId'])
        ? next
        : make(old.revision + 1);
  }

  Future<List<LegacyInventoryEntry>> _inventoryEntries(
    List<LegacyLocalSource> sources,
  ) => _work(
    (_anchor, sources),
    (input) => [
      for (final descriptor in input.$2.map(
        (source) => source.descriptor(input.$1),
      ))
        LegacyInventoryEntry.fromJson({
          for (final key in [
            'id',
            'kind',
            'personId',
            'revision',
            'sha256',
            'originSourceId',
          ])
            key: ?descriptor[key],
        }),
    ],
  );
  bool _sameInventory(
    SignedLegacyInventory? value,
    List<LegacyInventoryEntry> entries,
  ) =>
      value?.inventory.ownerRecord == view.self.recordDigest &&
      canonicalJsonOf(
            value!.inventory.entries.map((e) => e.toJson()).toList(),
          ) ==
          canonicalJsonOf(entries.map((e) => e.toJson()).toList());

  Future<SignedLegacyInventory> _inventory(
    List<LegacyLocalSource> sources,
    SurpriseMigrationJournal journal,
    V2MigrationInventoryStatus? current, {
    required bool verified,
  }) async {
    final entries = await _inventoryEntries(sources);
    final old = journal.inventory;
    final serverRev = current?.signed.inventory.revision ?? 0;
    final localRev = old?.inventory.revision ?? 0;
    if (current != null &&
        verified &&
        _sameInventory(current.signed, entries) &&
        (localRev < serverRev ||
            (localRev == serverRev && _sameInventory(old, entries)))) {
      return current.signed;
    }
    if (localRev > serverRev && _sameInventory(old, entries)) return old!;
    return SignedLegacyInventory.sign(
      LegacyInventory(
        listId: _listId,
        syncId: auth.syncId,
        owner: _me,
        ownerRecord: view.self.recordDigest,
        revision: 1 + (localRev > serverRev ? localRev : serverRev),
        entries: entries,
      ),
      record: registry.recordByDigest(view.self.recordDigest)!,
      signer: local.keys,
    );
  }

  Future<void> _cut(
    SurpriseMigrationJournal journal,
    Map<String, V2MigrationSourceRef> required,
    Map<String, LegacyOpenedSource> sources,
    LegacySurpriseConversion conversion,
  ) async {
    final mode = snapshot.minCommonFormat == kFamilyEnvelopeVersion
        ? CommonKeyMode.epoch
        : CommonKeyMode.simple;
    final id =
        'cut/${snapshot.version}/${legacyMigrationDigest(required.keys.toList()..sort())}';
    final previous = journal.attempts[id];
    final upload = previous == null
        ? await fullUpload(
            conversion.doc,
            mode: mode,
            coverage: snapshot.version,
          )
        : await _work(previous.bytes, _readUpload);
    final reopened = await CommonV2Cycle(local).openFull(
      upload.common,
      packages: upload.keyPackages,
      registry: registry,
      view: view,
      remember: false,
      mode: mode,
    );
    SyncUploadClockException.checkDoc(reopened.doc, local.node);
    if ((await _covered(conversion, reopened.doc, required.keys)).length !=
        required.length) {
      throw const EnvelopeAuthException(
        'Cutover candidate does not cover its sources',
      );
    }
    if (previous == null) {
      final originals = await _work({
        for (final entry in required.entries)
          if (!journal.hasOriginal(_key(entry.value)))
            _key(entry.value): sources[entry.key]!.doc,
      }, (docs) => docs.map((key, doc) => MapEntry(key, _docBytes(doc))));
      final bytes = await _work(upload, migrationWireBytes);
      await local.updateMigrationJournal((j) {
        j.discardOlderCuts(snapshot.version);
        originals.forEach(j.retainEncodedOriginal);
        j.prepareAttempt(
          SurpriseMigrationAttempt.encoded(
            id: id,
            kind: MigrationAttemptKind.cutover,
            version: snapshot.version,
            bytes: bytes,
            sources: {
              for (final ref in required.values)
                _key(ref): conversion.rejectedSourceIds.contains(ref.sourceId)
                    ? MigrationCoverage.rejectedInbox
                    : MigrationCoverage.included,
            },
          ),
        );
      });
    }
    _checkServiceStamp(reopened.doc);
    final result = await transport.putList(
      auth,
      version: snapshot.version,
      body: upload,
    );
    if (result is V2WriteOk) {
      await local.updateMigrationJournal(
        (j) => j.recordAttemptResult(id, MigrationAttemptResult.uploaded),
      );
      throw const SurpriseMigrationRetry(progress: true);
    }
    if (result is V2WriteNotFound) throw const V2ListGoneException();
    throw const SurpriseMigrationRetry();
  }

  void _checkServiceStamp(FamilyDoc doc) => transport.checkPhoneUploadStamp(
    doc.maxStamp,
    seen: SyncUploadClockException.seenStamp(doc, local.node),
  );

  static V2SnapshotUpload _readUpload(List<int> bytes) {
    final json = _jsonMap(_bytesToJson.convert(bytes));
    return V2SnapshotUpload(
      common: decodeBase64Url(json['common'] as String),
      registry: _jsonMap(json['registry']),
      keyPackages: (json['keyPackages'] as List).map(_jsonMap).toList(),
      minCommonFormat: json['minCommonFormat'] as int?,
      migrationCoverageVersion: SyncV2Client.etagVersion(
        json['migrationCoverage'] as String?,
      ),
    );
  }

  Future<V2SnapshotUpload> fullUpload(
    FamilyDoc doc, {
    required CommonKeyMode mode,
    OpenedCommonEnvelopeV4? remote,
    int? coverage,
    bool forceReseal = false,
  }) async {
    SyncUploadClockException.checkDoc(doc, local.node);
    final Uint8List bytes;
    final List<Map<String, Object?>> packages;
    if (mode == CommonKeyMode.simple) {
      bytes =
          !forceReseal &&
              remote != null &&
              _active.contains(remote.header.writer) &&
              view.member(remote.header.writer) != null &&
              doc.sameContents(remote.doc)
          ? snapshot.common
          : await sealSimple(local, doc, revision: snapshot.version + 1);
      packages = snapshot.keyPackages;
    } else {
      final plan = await CommonV2Cycle(local).prepare(
        remote == null
            ? const CommonReceived(status: RemoteCommonStatus.legacy)
            : CommonReceived(
                status: RemoteCommonStatus.opened,
                doc: remote.doc,
                kid: remote.header.epoch!.kid,
              ),
        serverCommon: snapshot.common,
        serverPackages: snapshot.keyPackages,
        common: doc,
        view: view,
        registry: registry,
        fullFormat: true,
        forceReseal: forceReseal,
      );
      if (!plan.resealed &&
          (forceReseal || remote == null || !doc.sameContents(remote.doc))) {
        throw const EnvelopeMissingKeyException('Common candidate unavailable');
      }
      final required = [
        ...snapshot.keyPackages.where((p) => p['v'] != 4),
        ...plan.mandatory,
      ];
      if (!familyPackagesFit(required)) {
        throw const EnvelopeTooLargeException('Common key packages do not fit');
      }
      packages = [...required];
      for (final package in [...plan.preferred, ...plan.optional]) {
        if (familyPackagesFit([...packages, package])) packages.add(package);
      }
      bytes = plan.common;
    }
    final upload = V2SnapshotUpload(
      common: bytes,
      registry: registry.toJson(),
      keyPackages: packages,
      minCommonFormat: coverage == null ? null : kCommonEnvelopeV4Version,
      migrationCoverageVersion: coverage,
    );
    final size = await _work(
      upload,
      (body) =>
          utf8.encode(jsonEncode(body.toJson(encodedCommon: ''))).length +
          (body.common.length * 4 + 2) ~/ 3,
    );
    if (size > kV2MaxPutBodyBytes) {
      throw const EnvelopeTooLargeException('Common upload does not fit');
    }
    return upload;
  }

  V2Health _fullHealth({
    bool blocked = false,
    String? pendingWriter,
    bool unshared = false,
    String? sharedOwnStamp,
  }) {
    final backed = {
      ...view.members,
      for (final p in view.pending) p.deviceId,
      for (final web in view.inactiveWebs) web.deviceId,
    };
    return V2Health(
      commonBlocked: blocked,
      commonPendingWriter: pendingWriter,
      commonUnshared: unshared,
      sharedOwnStamp: sharedOwnStamp,
      activePhones: [
        for (final device in snapshot.devices)
          if (!device.revoked && device.role == 'device') device.deviceId,
      ],
      unbackedCredentials: [
        for (final device in snapshot.devices)
          if (!device.revoked && !backed.contains(device.deviceId))
            device.deviceId,
      ],
      departedDevices: [
        for (final device in snapshot.devices)
          if (device.revoked &&
              device.deviceId != _me &&
              view.member(device.deviceId) != null)
            device.deviceId,
      ],
    );
  }

  /// Call under the family lock. The result sends the prepared upload, if
  /// there is one, and belongs outside it: an edit must not wait for the
  /// network. [withinLock] takes the lock again to settle the response.
  Future<Future<V2SyncOutcome> Function()> synchronizeFull(
    V2SyncState state,
    FamilyDoc current, {
    required DeviceRegistry remoteRegistry,
    required bool readOnly,
    required Future<T> Function<T>(Future<T> Function()) withinLock,
    bool handoffWebCommon = false,
  }) async {
    if (!readOnly && _hasMobileCredential) {
      Map<String, Object?> declarations;
      if (!approved) {
        // A pending phone can add only the record that requests its change.
        final digest = view.self.recordDigest;
        if (remoteRegistry.recordByDigest(digest) != null) {
          return _settled(
            _fullOutcome(status: RemoteCommonStatus.unknownWriter),
          );
        }
        final original = (snapshot.registry as Map).cast<String, Object?>();
        declarations = {
          ...original,
          'records': [
            ...original['records'] as List,
            registry.recordByDigest(digest)!.toJson(),
          ],
        };
      } else {
        declarations = registry.toJson();
      }
      // A pending phone appends its record to the wire list. The order of
      // verified declarations alone does not require another PUT.
      if (!approved ||
          canonicalJsonOf(declarations) !=
              canonicalJsonOf(remoteRegistry.toJson())) {
        // The request and its approval must travel even if this phone
        // cannot publish or open the common.
        return () async {
          final result = await transport.putList(
            auth,
            version: snapshot.version,
            body: V2SnapshotUpload(
              common: snapshot.common,
              registry: declarations,
              keyPackages: snapshot.keyPackages,
            ),
          );
          if (result is V2WriteOk) {
            throw const SurpriseMigrationRetry(progress: true);
          }
          if (result is V2WriteNotFound) throw const V2ListGoneException();
          throw const SurpriseMigrationRetry();
        };
      }
    }
    if (!approved) {
      if (readOnly) {
        throw const V2RecoveryIncompleteException('person_not_approved');
      }
      return _settled(_fullOutcome(status: RemoteCommonStatus.unknownWriter));
    }
    final OpenedCommonEnvelopeV4 remote;
    try {
      remote = await openConfirmed();
    } on _PendingCommonWriter catch (pending) {
      if (readOnly) {
        throw const V2RecoveryIncompleteException('common_unavailable');
      }
      // The last writer may be the phone that just requested a change.
      // Keep the common untouched while another phone reviews its new record.
      // The pause keeps its own reason, and the edits made here since the
      // last common this phone opened stay local until it ends.
      return _settled(
        _fullOutcome(
          confirmed: await _recordBlockedFull(
            state,
            current,
            pendingWriter: pending.deviceId,
          ),
          status: RemoteCommonStatus.unknownWriter,
        ),
      );
    } on EnvelopeMissingKeyException {
      if (readOnly) {
        throw const V2RecoveryIncompleteException('common_unavailable');
      }
      final retained = await local.readRetainedCommons();
      final hash = await _work(snapshot.common, sha256Hex);
      if (!retained.any((entry) => entry.hash == hash)) {
        await local.saveRetainedBytes(hash, snapshot.common);
        await local.saveRetainedCommons([
          ...retained,
          RetainedCommon(
            hash: hash,
            reason: RemoteCommonStatus.missingKey,
            seenAtMillis: _now,
            hasBytes: true,
          ),
        ]);
      }
      return _settled(
        _fullOutcome(
          confirmed: await _recordBlockedFull(state, current),
          status: RemoteCommonStatus.missingKey,
        ),
      );
    }
    if (readOnly) {
      // The recovery workspace starts empty. Scope permissions must use the
      // recipients in the authenticated common.
      final verifiedView = await registry.viewFor(
        me: _me,
        mySigningKey: local.keys.publicKeys.signing,
        livePeople: livePeopleOf(remote.doc),
        rules: IdentityRules.common4,
        retiredWebCredentials: state.revokedWebCredentials,
      );
      return SurpriseMigration(
        local: local,
        transport: transport,
        auth: auth,
        snapshot: snapshot,
        registry: registry,
        view: verifiedView,
        run: run,
      )._installOpenedFull(
        state,
        current,
        remote,
        readOnly: true,
        withinLock: withinLock,
      );
    }
    return _installOpenedFull(
      state,
      current,
      remote,
      readOnly: false,
      withinLock: withinLock,
      handoffWebCommon: handoffWebCommon,
    );
  }

  static Future<V2SyncOutcome> Function() _settled(V2SyncOutcome outcome) =>
      () async => outcome;

  Future<Future<V2SyncOutcome> Function()> _installOpenedFull(
    V2SyncState state,
    FamilyDoc current,
    OpenedCommonEnvelopeV4 remote, {
    required bool readOnly,
    required Future<T> Function<T>(Future<T> Function()) withinLock,
    bool handoffWebCommon = false,
  }) async {
    HlcClock.checkDrift(
      remote.doc.maxStamp,
      nowMillis: transport.serverNow?.millisecondsSinceEpoch ?? _now,
    );
    var journal = await local.readMigrationJournal();
    final legacy =
        !journal.fullInstalled &&
        await local.commonFormatFloor() < kCommonEnvelopeV4Version;
    final baseline = legacy
        ? remote.doc
        : await _work((remote.doc, current), (docs) => docs.$1.merge(docs.$2));
    final observations = await _Observations.read(journal, run);
    final gathered = await _localSources(
      journal,
      observations,
      confirmed: remote.doc,
    );
    final (latestScopes, gatheredRefs) = await _work((gathered, _anchor), (
      input,
    ) {
      final sources = <MigrationSourceKey, LegacyLocalSource>{};
      final refs = <String, V2MigrationSourceRef>{};
      for (final source in input.$1) {
        final ref = V2MigrationSourceRef.fromDescriptor(
          source.descriptor(input.$2),
        );
        sources[_key(ref)] = source;
        refs[ref.sourceId] = ref;
      }
      return (sources, refs);
    });
    final commonRef = legacy ? await _commonRef(current) : null;
    final commonSources = <String, FamilyDoc>{};
    final retainedRefs = <String, V2MigrationSourceRef>{};
    if (commonRef != null) {
      commonSources[commonRef.sourceId] = current;
      retainedRefs[commonRef.sourceId] = commonRef;
    }
    for (final entry in journal.lateSources.entries) {
      final ref = V2MigrationSourceRef.fromDescriptor(entry.value);
      if (_key(ref) != entry.key ||
          ref.descriptor['listId'] != _listId ||
          ref.descriptor['syncId'] != auth.syncId) {
        throw const FormatException('Late source outside the generation');
      }
      retainedRefs[ref.sourceId] = ref;
      if (latestScopes.containsKey(entry.key)) continue;
      final original = await _work(journal.original(entry.key)!, _decodeDoc);
      final d = ref.descriptor;
      if (d['kind'] == 'localCommon') {
        commonSources[ref.sourceId] = original;
      } else if (d['personId'] case final String person
          when d['owner'] == _me &&
              d['ownerRecord'] == view.self.recordDigest &&
              view.selfEntitled(person)) {
        final kind = LegacyLocalKind.values.byName(d['kind'] as String);
        final scope = LegacyLocalSource(
          kind: kind,
          owner: _me,
          ownerRecord: view.self.recordDigest,
          personId: person,
          id: d['id'] as String,
          revision: ref.revision,
          doc: original,
          receipt: kind == LegacyLocalKind.scopeCopy
              ? await _receiptFor(original, person, observations, journal)
              : null,
        );
        if (await _work((
              scope,
              _anchor,
            ), (input) => legacySourceId(input.$1.descriptor(input.$2))) ==
            ref.sourceId) {
          latestScopes[entry.key] = scope;
        }
      }
    }
    final localSources = latestScopes.values;
    final refs = {...retainedRefs, ...gatheredRefs};
    final evidence = await _collect(
      view: view,
      actorId: _me,
      keyring: await local.readKeyring(),
      local: localSources,
    );
    final conversion = await _convert(
      [
        for (final entry in commonSources.entries)
          _commonSource(entry.value, entry.key),
        if (local case final RecoveryMigrationLocal recovery when readOnly)
          for (final source in recovery.recoveryOpenedSlots)
            if (view.selfEntitled(source.personId!)) source,
        for (final entry in evidence.entries)
          if (entry.value.source case final source?
              when refs[entry.key] == null ||
                  !journal.hasAcknowledgement(_key(refs[entry.key]!)))
            source,
      ],
      refs.values,
      confirmed: baseline,
    );
    final next = conversion.doc;
    final covered = await _covered(conversion, remote.doc, refs.keys);
    final confirmedSources = {
      for (final id in covered) _key(refs[id]!): MigrationCoverage.included,
    };
    final confirmedCuts = <SurpriseMigrationAttempt>[];
    var discardFullWrites = false;
    for (final attempt in journal.attempts.values) {
      if (attempt.kind == MigrationAttemptKind.contribution ||
          attempt.version >= snapshot.version) {
        continue;
      }
      discardFullWrites |= attempt.kind == MigrationAttemptKind.fullWrite;
      final upload = await _work(attempt.bytes, _readUpload);
      if (await _work((
        upload.common,
        snapshot.common,
      ), (input) => constantTimeEquals(input.$1, input.$2))) {
        confirmedCuts.add(attempt);
        continue;
      }
      // A newer cut or write may have dominated the prepared candidate. Open
      // the original journaled envelope with the keys available locally.
      try {
        final saved = await CommonV2Cycle(local).openFull(
          upload.common,
          packages: upload.keyPackages,
          registry: registry,
          view: view,
          remember: false,
          mode: remote.header.mode,
        );
        if (await _work((
          remote.doc,
          saved.doc,
        ), (input) => input.$1.covers(input.$2))) {
          confirmedCuts.add(attempt);
        }
      } on EnvelopeException {
        // Keep the original for a later verification.
      }
    }
    await local.saveCommonKeyMode(remote.header.mode);
    Future<void> recordCoverage() async {
      final missing = <MigrationSourceKey, FamilyDoc>{
        for (final entry in latestScopes.entries)
          if (!journal.hasAcknowledgement(entry.key) &&
              !journal.hasOriginal(entry.key))
            entry.key: entry.value.doc,
        if (commonRef != null &&
            !journal.hasAcknowledgement(_key(commonRef)) &&
            !journal.hasOriginal(_key(commonRef)))
          _key(commonRef): current,
      };
      final pending = Map.of(missing)
        ..removeWhere((key, _) => confirmedSources.containsKey(key));
      final originals = pending.isEmpty
          ? const <MigrationSourceKey, Uint8List>{}
          : await _work(
              pending,
              (docs) => docs.map((key, doc) => MapEntry(key, _docBytes(doc))),
            );
      final originalBytes = originals.values.fold<int>(
        0,
        (size, bytes) => size + bytes.length,
      );
      final coveredWrites = originalBytes > journal.remainingPendingBytes
          ? await _coveredFullWrites(journal, next, remote.header.mode)
          : const <String>{};
      var releasedWrites = false;
      await local.updateMigrationJournal((j) {
        j.planMetadata(null);
        for (final entry in confirmedSources.entries) {
          j.acknowledge(
            entry.key,
            confirmedVersion: snapshot.version,
            outcome: entry.value,
            newlyObserved: missing.containsKey(entry.key),
          );
        }
        for (final attempt in confirmedCuts) {
          for (final source in attempt.sources.entries) {
            j.acknowledge(
              source.key,
              confirmedVersion: snapshot.version,
              outcome: source.value!,
            );
          }
          j.confirmCut(attempt.id, confirmedVersion: snapshot.version);
        }
        if (discardFullWrites) j.discardOlderFullWrites(snapshot.version);
        if (originalBytes > j.remainingPendingBytes &&
            coveredWrites.isNotEmpty) {
          j.discardCoveredFullWrites(snapshot.version, coveredWrites);
          releasedWrites = true;
        }
        for (final entry in originals.entries) {
          j.retainEncodedOriginal(entry.key, entry.value);
        }
        for (final entry in latestScopes.entries) {
          if (!j.hasLateSource(entry.key)) {
            j.markLateSource(entry.key, refs[entry.key.sourceId]!.descriptor);
          }
        }
        if (commonRef != null) {
          j.markLateSource(_key(commonRef), commonRef.descriptor);
        }
      });
      if (releasedWrites) journal = await local.readMigrationJournal();
    }

    final writer = remote.header.writer;
    final activeWriter =
        _active.contains(writer) &&
        view.member(writer) != null &&
        !state.revokedWebCredentials.contains(writer);
    final history = state.webRecoveryKeys;
    final signingKey = history?[writer];
    final closing = {
      if (!activeWriter && signingKey != null) writer,
      if (activeWriter) ...{
        for (final id in state.revokedWebCredentials)
          if (history?.containsKey(id) != true || history![id] != null) id,
        for (final entry in (history ?? const <String, String?>{}).entries)
          if (entry.value != null &&
              (!_active.contains(entry.key) || view.member(entry.key) == null))
            entry.key,
      },
    };
    if (closing.isNotEmpty) {
      // Persist the closure before merging. Recovery can retry the same bytes
      // after an interruption.
      state = state.copyWith(
        retiredWebCommon: !activeWriter && signingKey != null
            ? (
                hash: await _work(snapshot.common, sha256Hex),
                signingKey: signingKey,
              )
            : null,
        webRecoveryKeys: {...?history, for (final id in closing) id: null},
      );
      await local.saveState(state);
    }

    if (legacy) {
      final installed = await local.installFullCommon(
        next,
        replacing: current,
        authenticatedRemote: remote.doc,
        fromNode: remote.header.writer,
        beforeInstall: recordCoverage,
      );
      if (!installed) throw const SurpriseMigrationRetry();
    } else if (journal.hasPlannedMetadata ||
        discardFullWrites ||
        confirmedCuts.isNotEmpty ||
        confirmedSources.keys.any((key) => !journal.hasAcknowledgement(key)) ||
        latestScopes.keys.any(
          (key) =>
              !journal.hasAcknowledgement(key) && !journal.hasLateSource(key),
        )) {
      await recordCoverage();
    }
    await local.raiseCommonFormatFloor(kCommonEnvelopeV4Version);
    if (!legacy) {
      await local.mergeFullCommon(
        next,
        authenticatedRemote: remote.doc,
        fromNode: remote.header.writer,
      );
    }
    if (!readOnly) {
      final acknowledged = {
        ...confirmedSources.keys,
        for (final attempt in confirmedCuts) ...attempt.sources.keys,
      };
      for (final entry in latestScopes.entries) {
        final source = entry.value;
        if (source.kind == LegacyLocalKind.overflow &&
            (acknowledged.contains(entry.key) ||
                journal.hasAcknowledgement(entry.key))) {
          await local.clearConfirmedMigrationOverflow(
            source.personId,
            source.doc,
          );
        }
      }
    }

    if (remote.header.mode == CommonKeyMode.epoch) {
      await CommonV2Cycle(local).retryFiles(registry: registry, view: view);
    }
    if (!journal.fullInstalled) {
      await local.updateMigrationJournal((j) => j.markFullInstalled());
    }
    await local.saveState(
      state.copyWith(
        created: true,
        version: snapshot.version,
        clearRetiredWebCommon: activeWriter,
        clearWebRecoveriesAwaitingUpload: activeWriter,
        unpublishedProtected:
            state.unpublishedProtected &&
            latestScopes.keys.any(
              (key) =>
                  !confirmedSources.containsKey(key) &&
                  !journal.hasAcknowledgement(key) &&
                  !confirmedCuts.any(
                    (attempt) => attempt.sources.containsKey(key),
                  ),
            ),
        knownMembers: {...state.knownMembers, ...view.everMembers},
        health: _fullHealth(
          sharedOwnStamp:
              await _work((
                remote.doc,
                local.node,
              ), (input) => _newestOwnStamp(input.$1, input.$2)?.pack()) ??
              Hlc(millis: 0, counter: 0, node: local.node).pack(),
        ),
        // The signed registry and the service revocation are both durable.
        revocationOperations: readOnly
            ? state.revocationOperations
            : {
                for (final entry in state.revocationOperations.entries)
                  if (_active.contains(entry.key)) entry.key: entry.value,
              },
      ),
    );

    final acceptedNotice = accepted(local, journal);
    // A phone that joined in RG 4 has not published its name yet. It leaves
    // with this round, and later ones find it already in the list.
    if (local case final DeviceNameSyncLocal device
        when !readOnly && acceptedNotice) {
      await device.publishDeviceName();
    }
    final installed = await local.common();
    final changed = !await _work((
      remote.doc,
      installed,
    ), (input) => input.$1.covers(input.$2));
    final confirmed =
        !changed || await _visibleEditsConfirmed(installed, remote.doc);
    final forceReseal =
        handoffWebCommon &&
        view.member(writer)?.kind != DeviceKind.mobile &&
        needsWebCommonHandoff(snapshot, view: view, writer: writer);
    final needsRotation =
        forceReseal ||
        !activeWriter ||
        (remote.candidate != null &&
            !remote.candidate!.sealableIn(view, syncId: auth.syncId));
    if (readOnly || !acceptedNotice) {
      return _settled(
        _fullOutcome(
          syncedDoc: installed,
          confirmed: confirmed,
          commonCovered: !changed && !needsRotation,
          migration: acceptedNotice
              ? SurpriseMigrationStatus.idle
              : SurpriseMigrationStatus.noticeRequired,
        ),
      );
    }
    if (activeCredential(snapshot.devices, _me)!.commonFormat <
        kCommonEnvelopeV4Version) {
      await _planMetadata('capability', {
        'commonFormat': kCommonEnvelopeV4Version,
      });
      return () async {
        try {
          await transport.announceCommonFormat(auth, kCommonEnvelopeV4Version);
        } on V2MigrationResponseLost {
          throw const SurpriseMigrationRetry();
        }
        throw const SurpriseMigrationRetry(progress: true);
      };
    }
    if (!changed && !needsRotation) {
      return _settled(
        _fullOutcome(
          syncedDoc: installed,
          uploaded: confirmedCuts.isNotEmpty,
          commonCovered: true,
        ),
      );
    }
    // Wait for a signed retirement before distributing a replacement to the
    // remaining audience, even when the service already disabled access.
    if (_fullHealth().departedDevices.isNotEmpty &&
        remote.header.mode == CommonKeyMode.epoch) {
      return _settled(_fullOutcome(syncedDoc: installed, confirmed: confirmed));
    }
    Future<V2SyncOutcome> failed(Object error, StackTrace stack) async {
      if (_capacityError(error)) {
        return _fullOutcome(
          syncedDoc: installed,
          confirmed: confirmed,
          migration:
              !confirmed &&
                  (error is SyncTransportException ||
                      await _visibleTooLarge(installed))
              ? SurpriseMigrationStatus.capacity
              : SurpriseMigrationStatus.idle,
        );
      }
      if (error is V2MigrationResponseLost ||
          (error is SyncTransportException &&
              (error.failure == SyncFailure.network ||
                  error.failure == SyncFailure.server) &&
              error.retryAfter == null)) {
        throw const SurpriseMigrationRetry();
      }
      Error.throwWithStackTrace(error, stack);
    }

    final String id;
    final V2SnapshotUpload upload;
    final FamilyDoc uploaded;
    try {
      final key = _key(await _commonRef(installed));
      final retired = state.revokedWebCredentials.toList()..sort();
      final context = retired.isEmpty && !forceReseal
          ? ''
          : '/${legacyMigrationDigest([retired, forceReseal])}';
      id = 'full/${snapshot.version}/${key.sha256}$context';
      final previous = journal.attempts[id];
      upload = previous == null
          ? await fullUpload(
              installed,
              mode: remote.header.mode,
              remote: remote,
              forceReseal: forceReseal,
            )
          : await _work(previous.bytes, _readUpload);
      final check = await CommonV2Cycle(local).openFull(
        upload.common,
        packages: upload.keyPackages,
        registry: registry,
        view: view,
        remember: false,
        mode: remote.header.mode,
      );
      uploaded = check.doc;
      SyncUploadClockException.checkDoc(uploaded, local.node);
      if (!await _work((
        check.doc,
        installed,
      ), (input) => input.$1.covers(input.$2))) {
        throw const EnvelopeAuthException(
          'Common upload does not cover local edits',
        );
      }
      if (previous == null) {
        final coveredAttempts = await _coveredFullWrites(
          journal,
          check.doc,
          remote.header.mode,
        );
        final bytes = await _work(upload, migrationWireBytes);
        final coveredByUpload = await _covered(
          conversion,
          check.doc,
          refs.keys,
        );
        await local.updateMigrationJournal((j) {
          j.replaceFullWrites(
            SurpriseMigrationAttempt.encoded(
              id: id,
              kind: MigrationAttemptKind.fullWrite,
              version: snapshot.version,
              bytes: bytes,
              sources: {
                for (final id in coveredByUpload)
                  _key(refs[id]!): MigrationCoverage.included,
              },
            ),
            coveredAttempts,
          );
        });
      }
    } on Object catch (error, stack) {
      return _settled(await failed(error, stack));
    }
    return () async {
      final V2WriteResult result;
      try {
        _checkServiceStamp(uploaded);
        result = await transport.putList(
          auth,
          version: snapshot.version,
          body: upload,
        );
      } on Object catch (error, stack) {
        return withinLock(() => failed(error, stack));
      }
      if (result is V2WriteNotFound) throw const V2ListGoneException();
      if (result is! V2WriteOk) throw const SurpriseMigrationRetry();
      await withinLock(
        () => local.updateMigrationJournal((j) {
          // Another operation may have confirmed and released it meanwhile.
          if (j.attempts[id]?.result == MigrationAttemptResult.pending) {
            j.recordAttemptResult(id, MigrationAttemptResult.uploaded);
          }
        }),
      );
      // Edits saved during the upload leave with the next snapshot.
      throw const SurpriseMigrationRetry(progress: true);
    };
  }

  Future<Set<String>> _coveredFullWrites(
    SurpriseMigrationJournal journal,
    FamilyDoc replacement,
    CommonKeyMode mode,
  ) async {
    final covered = <String>{};
    for (final attempt in journal.attempts.values) {
      if (attempt.kind != MigrationAttemptKind.fullWrite ||
          attempt.version != snapshot.version) {
        continue;
      }
      final old = await _work(attempt.bytes, _readUpload);
      try {
        final opened = await CommonV2Cycle(local).openFull(
          old.common,
          packages: old.keyPackages,
          registry: registry,
          view: view,
          remember: false,
          mode: mode,
        );
        if (await _work((
          replacement,
          opened.doc,
        ), (input) => input.$1.covers(input.$2))) {
          covered.add(attempt.id);
        }
      } on EnvelopeException {
        // Keep the attempt until it can be checked or its ETag changes.
      }
    }
    return covered;
  }

  V2SyncOutcome _fullOutcome({
    FamilyDoc? syncedDoc,
    bool? confirmed = true,
    bool uploaded = false,
    bool commonCovered = false,
    SurpriseMigrationStatus migration = SurpriseMigrationStatus.idle,
    RemoteCommonStatus status = RemoteCommonStatus.opened,
  }) {
    final health = _fullHealth();
    return V2SyncOutcome(
      version: snapshot.version,
      view: view,
      hasOtherActiveCredential: _active.any((id) => id != _me),
      uploaded: uploaded,
      unbackedCredentials: health.unbackedCredentials.toList()..sort(),
      departedDevices: health.departedDevices.toList()..sort(),
      frozenPeople: const [],
      publishedPeople: const [],
      rejectedSlots: 0,
      migrationStatus: migration,
      remoteConfirmed: confirmed,
      syncedDoc: syncedDoc,
      commonCovered: commonCovered,
      commonStatus: status,
      published: status == RemoteCommonStatus.opened
          ? V2Published(
              common: snapshot.common,
              registry: snapshot.registry,
              keyPackages: snapshot.keyPackages,
            )
          : null,
    );
  }
}
