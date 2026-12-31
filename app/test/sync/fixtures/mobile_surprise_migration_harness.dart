import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/common_envelope_v4.dart';
import 'package:regalos/core/sync/device_keys.dart' show constantTimeEquals;
import 'package:regalos/core/sync/device_registry.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/family_candidate.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/family_envelope.dart';
import 'package:regalos/core/sync/legacy_contribution.dart';
import 'package:regalos/core/sync/pairing_v2.dart';
import 'package:regalos/core/sync/person_view.dart';
import 'package:regalos/core/sync/protected_envelope.dart';
import 'package:regalos/features/family/data/surprise_migration_journal.dart';
import 'package:regalos/features/sync/application/surprise_migration.dart';
import 'package:regalos/features/sync/application/sync_v2_engine.dart';
import 'package:regalos/features/sync/data/sync_transport.dart';
import 'package:regalos/features/sync/data/sync_transport_v2.dart';

import 'family_1010_migration.dart';
import '../v2_harness.dart';

class MigrationTestPhone extends MemoryV2Phone
    implements SurpriseMigrationLocal, SurpriseMigrationProjectionLocal {
  MigrationTestPhone.fromPhone(MemoryV2Phone phone)
    : super.fromFixture(
        identity: phone.identity,
        keys: phone.keys,
        familyKey: phone.familyKey,
        doc: phone.doc,
        reg: phone.reg,
        person: phone.person,
      );

  MigrationTestPhone(
    Legacy1010Device device,
    DeviceRegistry registry,
    FamilyDoc common,
  ) : super.fromFixture(
        identity: SyncIdentityV2(
          listId: Family1010Migration.listId,
          syncId: Family1010Migration.syncId,
          deviceId: device.phone.id,
        ),
        keys: device.phone.keys,
        familyKey: device.familyKey,
        doc: common,
        reg: registry,
        person: device.phone.self,
      ) {
    keyring = device.surpriseKeys;
  }

  String? _journal;
  int get migrationJournalBytes => utf8.encode(_journal ?? '').length;
  final overflow = <String, FamilyDoc>{};
  bool pendingUndo = false;
  bool unreadableMigrationScopes = false;

  @override
  SyncV2Engine engine(SyncV2Transport transport) => SyncV2Engine(
    transport: transport,
    local: this,
    commonV2Ready: commonV2Ready,
    delayMigration: (_) async {},
  );

  @override
  Future<bool> hasPendingMigrationUndo() async => pendingUndo;

  @override
  Future<PersonView> migrationPersonView(FamilyDoc doc) async =>
      PersonView.fromDoc(
        doc,
        PersonViewIdentity.mobile(
          registry: await view(),
          localPersonId: person,
        ),
      );

  @override
  Future<SurpriseMigrationJournal> readMigrationJournal() async =>
      _journal == null
      ? SurpriseMigrationJournal(identity)
      : SurpriseMigrationJournal.fromJson(jsonDecode(_journal!), identity);

  @override
  Future<void> updateMigrationJournal(
    void Function(SurpriseMigrationJournal) edit,
  ) async {
    final journal = await readMigrationJournal();
    edit(journal);
    _journal = jsonEncode(journal.toJson());
  }

  @override
  Future<Map<String, ({FamilyDoc? scope, FamilyDoc? overflow})>>
  readMigrationScopes() async {
    if (unreadableMigrationScopes) {
      throw const FormatException('Unreadable legacy scope');
    }
    return {
      for (final person in {...scopes.keys, ...overflow.keys})
        person: (scope: scopes[person], overflow: overflow[person]),
    };
  }

  @override
  Future<void> clearConfirmedMigrationOverflow(
    String person,
    FamilyDoc original,
  ) async {
    if (overflow[person]?.sameContents(original) == true) {
      overflow.remove(person);
    }
  }

  @override
  Future<void> mergeFullCommon(
    FamilyDoc doc, {
    required FamilyDoc authenticatedRemote,
    required String fromNode,
  }) async {
    final stamp = authenticatedRemote.maxStamp;
    if (stamp != null) clock.receive(stamp);
    this.doc = keepProtocolV2(
      before: this.doc,
      merged: this.doc.merge(doc),
      clock: clock,
    );
    merges++;
  }

  @override
  Future<bool> installFullCommon(
    FamilyDoc doc, {
    required FamilyDoc replacing,
    required FamilyDoc authenticatedRemote,
    required String fromNode,
    required Future<void> Function() beforeInstall,
  }) async {
    if (!this.doc.sameContents(replacing)) return false;
    await beforeInstall();
    this.doc = doc;
    return true;
  }

  @override
  Future<void> saveCommonKeyMode(CommonKeyMode mode) async => keyMode = mode;
}

class MigrationTestWorker extends Fake implements SyncV2Transport {
  int version = 0;
  int floor = 1;
  int? mode;
  int creates = 0;
  int cutWrites = 0;
  String? cutWriter;
  int fullWrites = 0;
  int staleWrites = 0;
  int fullReads = 0;
  int snapshotReads = 0;
  int unchangedReads = 0;
  int manifestReads = 0;
  bool staleCut = false;
  bool loseCutResponse = false;
  bool closeOnCut = false;
  bool rejectFull = false;
  bool enforceCutCoverage = false;
  Future<void> Function(V2SnapshotUpload)? beforeCut;
  Future<void> Function(V2SnapshotUpload)? beforePut;
  Future<void> Function(String deviceId)? beforeRevoke;
  void Function(V2Auth, bool write)? onRequest;
  final writeAttempts = <(String, String), int>{};
  int estimatedRows = 0;

  void _write(V2Auth auth, String resource, int rows) {
    final key = (auth.deviceId, resource);
    writeAttempts.update(key, (n) => n + 1, ifAbsent: () => 1);
    onRequest?.call(auth, true);
    // Conservative estimate for small fixtures, including an accounting row
    // and up to one settlement row. Stale attempts cost no snapshot rows.
    estimatedRows += rows;
  }

  Uint8List? common;
  bool _deleted = false;
  Map<String, Object?> registry = {};
  List<Map<String, Object?>> packages = [];
  final capabilities = <String, int>{};
  final omittedDevices = <String>{};
  final approvedBy = <String, String>{};
  final retired = <String, int>{};
  final slots = <String, (SealedSlot, int)>{};
  final answers = <String, LegacyContributionEnvelope>{};
  final inventories = <String, SignedLegacyInventory>{};
  final requests = <String, V2MigrationRequest>{};
  final requestAssignments = <String>{};

  @override
  Future<V2GetResult> getList(
    V2Auth auth, {
    int? ifNoneMatch,
    bool requireWorkerError = true,
  }) async {
    onRequest?.call(auth, false);
    if (common == null) return const V2GetNotFound();
    if (retired.containsKey(auth.deviceId)) {
      throw const V2ForbiddenException('revoked');
    }
    if (ifNoneMatch == version) {
      unchangedReads++;
      return const V2GetNotModified();
    }
    snapshotReads++;
    if (floor == 4) fullReads++;
    return V2GetOk(
      V2Snapshot(
        version: version,
        common: common!,
        registry: registry,
        keyPackages: packages,
        minCommonFormat: floor,
        commonMode: mode,
        slots: [
          for (final (slot, written) in slots.values)
            V2SlotRef(
              personId: slot.header.personId,
              deviceId: slot.header.writer,
              version: written,
            ),
        ],
        devices: [
          for (final entry in capabilities.entries)
            if (!omittedDevices.contains(entry.key))
              V2Device(
                deviceId: entry.key,
                commonFormat: entry.value,
                revoked: retired.containsKey(entry.key),
                role: entry.key.endsWith('-web') ? 'web' : 'device',
                approvedBy: approvedBy[entry.key],
              ),
        ],
      ),
    );
  }

  @override
  Future<V2WriteResult> createList(V2Auth auth, V2SnapshotUpload body) async {
    _write(auth, 'PUT create', 6 + body.slots.length);
    creates++;
    if (_deleted) return const V2WriteNotFound();
    if (common != null) return V2WriteStale(version);
    capabilities[auth.deviceId] = body.minCommonFormat ?? 1;
    floor = body.minCommonFormat ?? 1;
    if (floor == 4) mode = 0;
    common = body.common;
    registry = body.registry;
    packages = body.keyPackages;
    return V2WriteOk(++version);
  }

  @override
  Future<V2SlotResult> getSlot(
    V2Auth auth, {
    required int version,
    required String personId,
    required String deviceId,
  }) async {
    onRequest?.call(auth, false);
    if (version != this.version) return const V2SlotStale();
    final row = slots['$personId/$deviceId'];
    if (row == null) return const V2SlotMissing();
    return V2SlotOk(version: version, slotVersion: row.$2, data: row.$1.bytes);
  }

  @override
  Future<int> announceCommonFormat(V2Auth auth, int format) async {
    _write(auth, 'POST capability', 3);
    if ((capabilities[auth.deviceId] ?? 1) >= format) return version;
    capabilities[auth.deviceId] = format;
    return ++version;
  }

  @override
  Future<int> revoke(V2Auth auth, String deviceId, {int? ifVersion}) async {
    if (_deleted) throw const V2ListGoneException();
    await beforeRevoke?.call(deviceId);
    if (ifVersion != null && ifVersion != version) {
      throw const V2RevokeStaleException();
    }
    retired.putIfAbsent(deviceId, () => ++version);
    if (deviceId.endsWith('-web')) {
      slots.removeWhere((_, row) => row.$1.header.writer == deviceId);
    }
    if (capabilities.keys.every(retired.containsKey)) _deleteContents();
    return version;
  }

  @override
  Future<V2WriteResult> deleteList(
    V2Auth auth, {
    required int version,
    bool automaticRetirement = false,
    bool requireWorkerError = true,
  }) async {
    if (common == null) return const V2WriteNotFound();
    if (version != this.version) return V2WriteStale(this.version);
    if (capabilities.keys.any(
      (id) => id != auth.deviceId && !retired.containsKey(id),
    )) {
      throw const SyncTransportException(SyncFailure.server, 'devices_active');
    }
    _deleteContents();
    return V2WriteOk(version);
  }

  void _deleteContents() {
    _deleted = true;
    common = null;
    registry = {};
    packages = [];
    capabilities.clear();
    omittedDevices.clear();
    approvedBy.clear();
    slots.clear();
    inventories.clear();
    requests.clear();
    answers.clear();
    requestAssignments.clear();
  }

  @override
  Future<V2WriteResult> putList(
    V2Auth auth, {
    required int version,
    required V2SnapshotUpload body,
  }) async {
    final cut = body.migrationCoverageVersion != null;
    _write(
      auth,
      cut ? 'PUT cut' : 'PUT common',
      version != this.version
          ? 0
          : 6 +
                2 * body.slots.length +
                (cut
                    ? inventories.length + requests.length + answers.length
                    : 0),
    );
    final hook = beforePut;
    beforePut = null;
    if (hook != null) await hook(body);
    if (version != this.version) {
      staleWrites++;
      return V2WriteStale(this.version);
    }
    if (body.migrationCoverageVersion != null) {
      expect(body.migrationCoverageVersion, version);
      expect(body.minCommonFormat, 4);
      expect(body.slots, isEmpty);
      expect(
        capabilities.keys.where((id) => !retired.containsKey(id)),
        everyElement(inventories.containsKey),
      );
      if (enforceCutCoverage &&
          requests.values.any(
            (request) => request.contributionSha256 == null,
          )) {
        throw const V2MigrationException(409, 'migration_coverage_pending');
      }
      cutWrites++;
      cutWriter = auth.deviceId;
      if (beforeCut case final callback?) await callback(body);
      if (closeOnCut) {
        closeOnCut = false;
        throw StateError('closed at cut');
      }
      if (staleCut) {
        staleCut = false;
        return V2WriteStale(++this.version);
      }
      mode = floor == 1 ? 0 : 1;
      floor = 4;
    } else if (floor == 4) {
      expect(body.slots, isEmpty);
      if (rejectFull) {
        throw const SyncTransportException(SyncFailure.tooLarge, 'too_large');
      }
      fullWrites++;
    }
    if (enforceCutCoverage && floor < 4) {
      final commonChanged = !constantTimeEquals(common!, body.common);
      _forgetRequests((source) {
        final d = source.descriptor;
        if (d['kind'] == 'common') return commonChanged;
        return body.slots.any(
          (slot) => slot.personId == d['personId'] && slot.deviceId == d['writer'],
        );
      });
    }
    common = body.common;
    registry = body.registry;
    packages = body.keyPackages;
    final next = ++this.version;
    for (final slot in body.slots) {
      final key = '${slot.personId}/${auth.deviceId}';
      if (slot.data case final Uint8List bytes) {
        slots[key] = (SealedSlot.parse(bytes), next);
      } else {
        slots.remove(key);
      }
    }
    if (loseCutResponse && body.migrationCoverageVersion != null) {
      loseCutResponse = false;
      throw const V2MigrationResponseLost(
        null,
        SyncTransportException(SyncFailure.network, 'closed connection'),
      );
    }
    return V2WriteOk(next);
  }

  String record(String writer) => (registry['records'] as List)
      .map(DeviceRecord.fromJson)
      .firstWhere((record) => record.deviceId == writer)
      .digest;

  @override
  Future<V2MigrationResult<V2MigrationManifest>> getMigration(
    V2Auth auth, {
    required int version,
  }) async {
    manifestReads++;
    onRequest?.call(auth, false);
    if (version != this.version) return V2MigrationStale(this.version);
    final manifest = V2MigrationManifest(
      closed: floor == 4,
      common: floor == 4
          ? null
          : V2MigrationRow(
              source: V2MigrationSourceRef.fromDescriptor({
                'listId': Family1010Migration.listId,
                'syncId': auth.syncId,
                'kind': 'common',
                'format': floor,
                'revision': floor == 1
                    ? 0
                    : peekFamilyEnvelope(common!).revision,
                'sha256': sha256Hex(common!),
              }),
              available: true,
            ),
      slots: [
        for (final (slot, written) in slots.values)
          V2MigrationRow(
            source: V2MigrationSourceRef.fromDescriptor({
              'listId': Family1010Migration.listId,
              'syncId': auth.syncId,
              'kind': slot.header.writer.endsWith('-web') ? 'inbox' : 'slot',
              'personId': slot.header.personId,
              'writer': slot.header.writer,
              'writerRecord': record(slot.header.writer),
              'epoch': slot.header.epoch,
              'kid': slot.header.kid,
              'revision': slot.header.revision,
              'sha256': sha256Hex(slot.bytes),
            }),
            version: written,
            available: true,
            retirementVersion: retired[slot.header.writer],
          ),
      ],
      inventories: [
        for (final i in inventories.values)
          V2MigrationInventoryStatus(i, stale: false),
      ],
      requests: requests.values.toList(),
      cancelledInboxes: const [],
    );
    return V2MigrationOk(version, manifest);
  }

  @override
  Future<V2MigrationResult<V2MigrationReceipt>> putMigrationInventory(
    V2Auth auth, {
    required int version,
    required SignedLegacyInventory inventory,
  }) async {
    _write(auth, 'PUT inventory', version == this.version ? 4 : 0);
    if (version != this.version) return V2MigrationStale(this.version);
    if (enforceCutCoverage) {
      final next = inventory.inventory;
      final live = {
        for (final entry in next.entries)
          V2MigrationSourceRef.fromDescriptor(next.descriptor(entry)).sourceId,
      };
      _forgetRequests(
        (source) =>
            source.descriptor['owner'] == auth.deviceId &&
            !live.contains(source.sourceId),
      );
    }
    inventories[auth.deviceId] = inventory;
    return V2MigrationOk(++this.version, const V2MigrationReceipt());
  }

  void _forgetRequests(bool Function(V2MigrationSourceRef) stale) {
    requests.removeWhere((id, request) {
      if (!stale(request.source)) return false;
      answers.remove(id);
      return true;
    });
  }

  @override
  Future<V2MigrationResult<V2MigrationReceipt>> putMigrationRequest(
    V2Auth auth, {
    required int version,
    required V2MigrationSourceRef source,
    required String assignedTo,
    required String assignedRecord,
  }) async {
    _write(auth, 'PUT request', version == this.version ? 4 : 0);
    if (version != this.version) return V2MigrationStale(this.version);
    requestAssignments.add(assignedTo);
    final request = V2MigrationRequest(
      source: source,
      requestId: encodeBase64Url(Uint8List(16)..[15] = version % 256),
      requestedBy: auth.deviceId,
      requestedByRecord: record(auth.deviceId),
      assignedTo: assignedTo,
      assignedRecord: assignedRecord,
    );
    requests[source.sourceId] = request;
    return V2MigrationOk(
      ++this.version,
      V2MigrationReceipt(requestId: request.requestId),
    );
  }

  @override
  Future<V2MigrationResult<V2MigrationReceipt>> deleteMigrationRequest(
    V2Auth auth, {
    required int version,
    required String sourceId,
  }) async {
    _write(auth, 'DELETE request', version == this.version ? 5 : 0);
    if (version != this.version) return V2MigrationStale(this.version);
    requests.remove(sourceId);
    answers.remove(sourceId);
    return V2MigrationOk(++this.version, const V2MigrationReceipt());
  }

  @override
  Future<V2MigrationResult<LegacyContributionEnvelope>> getMigrationSource(
    V2Auth auth, {
    required int version,
    required V2MigrationRequest request,
  }) async {
    onRequest?.call(auth, false);
    if (version != this.version) return V2MigrationStale(this.version);
    final answer = answers[request.source.sourceId];
    return answer == null
        ? const V2MigrationMissing()
        : V2MigrationOk(version, answer);
  }

  @override
  Future<V2MigrationResult<V2MigrationReceipt>> putMigrationSource(
    V2Auth auth, {
    required int version,
    required V2MigrationRequest request,
    required LegacyContributionEnvelope envelope,
  }) async {
    _write(auth, 'PUT contribution', version == this.version ? 5 : 0);
    if (version != this.version) return V2MigrationStale(this.version);
    expect(auth.deviceId, request.assignedTo);
    final id = request.source.sourceId;
    answers[id] = envelope;
    requests[id] = V2MigrationRequest(
      source: request.source,
      requestId: request.requestId,
      requestedBy: request.requestedBy,
      requestedByRecord: request.requestedByRecord,
      assignedTo: request.assignedTo,
      assignedRecord: request.assignedRecord,
      contributionSha256: envelope.sha256,
    );
    return V2MigrationOk(
      ++this.version,
      V2MigrationReceipt(
        requestId: request.requestId,
        contributionSha256: envelope.sha256,
      ),
    );
  }
}
