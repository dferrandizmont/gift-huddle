import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/sync/common_envelope_v4.dart' show CommonKeyMode;
import '../../../core/sync/device_keys.dart';
import '../../../core/sync/device_registry.dart';
import '../../../core/sync/envelope.dart';
import '../../../core/sync/family_candidate.dart';
import '../../../core/sync/family_doc.dart';
import '../../../core/sync/model.dart' show Collections;
import '../../../core/sync/pairing_v2.dart';
import '../../../core/sync/protected_doc.dart'
    show ownGiftsWereHidden, purgeOwnGiftsOnLeaving;
import 'device_keys_store.dart';
import 'family_store.dart';
import 'generation_storage.dart';
import 'gift_delete_store.dart';
import 'renewal_journal_store.dart';
import 'recovery_store.dart';
import 'storage.dart';
import 'storage_providers.dart';

const _recoveryWorkspaceMaxAge = Duration(days: 30);
final _recoveryWorkspacePrefix = RegExp(
  r'^(generation|recovery\.read)\.([A-Za-z0-9_-]{22})\.',
);

class RecoverySourceException implements Exception {
  const RecoverySourceException(this.code);
  final String code;
}

/// A pinned context. It keeps reading/writing the same generation after the
/// active pointer changes. Serialize edits and installation with the family lock.
class GenerationContext {
  GenerationContext._({
    required this.syncId,
    required this.family,
    required this.deviceKeys,
    required this.giftDeletes,
  });

  final String syncId;
  final FamilyStore family;
  final DeviceKeysStore deviceKeys;
  final GiftDeleteStore giftDeletes;
}

/// Exact durable preparation. Ed25519, X25519, service credential, deviceId,
/// family key and syncId are fresh; the source document keeps its HLCs,
/// tombstones and unknown fields. Source scopes are left in the source context
/// for an authorized reader to transfer, never silently treated as empty.
class PreparedGeneration {
  PreparedGeneration._({
    required this.identity,
    required this.family,
    required this.deviceKeys,
    required this.commonFormatFloor,
  });

  final SyncIdentityV2 identity;
  final StoredFamily family;
  final DeviceKeys deviceKeys;
  final int commonFormatFloor;

  Map<String, Object?> toJson() => {
    'identity': identity.toJson(),
    'familyIdentity': family.identity.toJson(),
    'familyKey': family.key.toBase64Url(),
    'doc': family.doc.toJson(),
    'deviceKeys': deviceKeys.toJson(),
    'commonFormatFloor': commonFormatFloor,
  };

  static Future<PreparedGeneration> fromJson(Object? raw) async {
    try {
      final json = raw as Map;
      final identity = SyncIdentityV2.fromJson(json['identity']);
      final family = StoredFamily(
        identity: FamilyIdentity.fromJson(
          Map<String, Object?>.from(json['familyIdentity'] as Map),
        ),
        key: FamilyKey.fromBase64Url(json['familyKey'] as String),
        doc: FamilyDoc.fromJson(Map<String, Object?>.from(json['doc'] as Map)),
      );
      final floor = json['commonFormatFloor'] as int;
      if (family.identity.listId != identity.listId ||
          family.identity.node != identity.deviceId ||
          family.doc.listId != identity.listId ||
          (floor != 2 && floor != kCommonEnvelopeV4Version)) {
        throw const FormatException();
      }
      return PreparedGeneration._(
        identity: identity,
        family: family,
        deviceKeys: await DeviceKeys.fromJson(
          Map<String, Object?>.from(json['deviceKeys'] as Map),
        ),
        commonFormatFloor: floor,
      );
    } on Object {
      throw const FormatException('prepared generation damaged');
    }
  }
}

/// Two (or more preserved branches of) complete local contexts. Pruning keeps
/// every registered generation. Use stable family stores. Public mutating operations
/// are serialized; the application must hold its family queue across network
/// work and invalidate/reload in-memory family state after activate/recover.
class GenerationStore {
  GenerationStore({
    required SecretStore secrets,
    required FileStore files,
    this._beforeListChange,
    this._isInstalledList,
  }) : _secrets = secrets,
       _files = files,
       journal = RenewalJournalStore(secrets: secrets, files: files),
       _queue = GenerationStorageQueue.on(
         secrets,
         generationDirectoryQueueName,
       );

  final SecretStore _secrets;
  final FileStore _files;
  final Future<void> Function()? _beforeListChange;

  /// Whether the index of the phone agrees that this list is the installed
  /// one. Null where there is no index.
  final bool Function(String listId)? _isInstalledList;
  final GenerationStorageQueue _queue;
  final RenewalJournalStore journal;
  final Map<String, GenerationContext> _contexts = {};

  GenerationContext _context(
    String syncId, {
    String? prefix,
    bool staging = false,
  }) => _contexts.putIfAbsent('$syncId/${prefix ?? "dynamic"}/$staging', () {
    final secrets = prefix == null
        ? GenerationSecretStore(_secrets, syncId: syncId)
        : GenerationSecretStore.pinned(
            _secrets,
            prefix,
            recoveryStaging: staging,
          );
    final keys = DeviceKeysStore(secrets);
    final files = GenerationFileStore(_files, secrets);
    return GenerationContext._(
      syncId: syncId,
      deviceKeys: keys,
      giftDeletes: GiftDeleteStore(secrets, files),
      family: FamilyStore(secrets: secrets, files: files, deviceKeys: keys),
    );
  });

  /// Register the installed v2 layout in place, without rewriting any data.
  /// This is the only legacy namespace; subsequent generations are isolated.
  Future<String> adoptCurrent() => _queue.run(_adoptCurrent);

  Future<String> _adoptCurrent() async {
    final existing = await GenerationDirectory.read(_secrets);
    if (existing != null) return existing.active;
    final prefix = await legacyFamilyPrefix(_secrets);
    final keys = DeviceKeysStore(_secrets);
    final store = FamilyStore(
      secrets: _secrets,
      files: _files,
      deviceKeys: keys,
    );
    final identity = await store.readSyncV2();
    final family = await store.load();
    final install = await store.readPendingV2();
    if (install is Map && install['sid'] is String) {
      throw StateError('finish the pending generation installation first');
    }
    if (identity == null ||
        family == null ||
        await keys.read() == null ||
        await _files.read('${prefix}family.doc') == null ||
        identity.listId != family.identity.listId ||
        identity.deviceId != family.identity.node) {
      throw StateError('no complete installed v2 generation');
    }
    await requireNoUnreadSelector(_secrets, legacyPrefix: prefix);
    await GenerationDirectory(
      active: identity.syncId,
      entries: {
        identity.syncId: (listId: identity.listId, legacy: prefix.isEmpty),
      },
      storagePrefixes: {if (prefix.isNotEmpty) identity.syncId: prefix},
    ).save(_secrets);
    return identity.syncId;
  }

  Future<String?> activeSyncId() async =>
      (await GenerationDirectory.read(_secrets))?.active;

  Future<Set<String>> generationIds({
    bool includeRecoveryRetained = true,
  }) async {
    final directory = await GenerationDirectory.read(_secrets);
    return {...?directory?.entries.keys}..removeAll(
      includeRecoveryRetained
          ? const <String>{}
          : directory?.recoveryRetained ?? {},
    );
  }

  /// Follow local resets to the generation that still holds removal evidence.
  Future<bool> wasRevokedBeforeLocalReset(String syncId) async {
    final directory = await GenerationDirectory.read(_secrets);
    if (directory == null || !directory.entries.containsKey(syncId)) {
      return false;
    }
    // The archive keeps no data: a reset names its operation after its source.
    final resets = {
      for (final entry in await journal.readArchives())
        if (entry.operationId == entry.sourceSyncId)
          entry.destinationSyncId: entry.sourceSyncId,
    };
    final visited = {syncId};
    var predecessor = resets[syncId];
    while (predecessor != null && visited.add(predecessor)) {
      if (!directory.entries.containsKey(predecessor)) break;
      final source = await open(predecessor);
      if (await source.family.syncRevocationConfirmed()) return true;
      DeviceRegistry? registry;
      try {
        registry = await source.family.readRegistry();
      } on FamilyStoreUnavailable {
        rethrow; // Reading again can work: until then, nothing is known.
      } on FamilyStoreException {
        // A damaged registry holds no evidence, as when the list is gone.
      }
      if (registry != null && registry.revocations.isNotEmpty) {
        final identity = (await source.family.readSyncV2())!;
        final keys = (await source.deviceKeys.read())!;
        final view = await registry.viewFor(
          me: identity.deviceId,
          mySigningKey: keys.publicKeys.signing,
          livePeople: const {},
          rules: identityRulesForCommonFormat(
            await source.family.readCommonFormatFloor(),
          ),
        );
        if (view.revokedByOthers) return true;
      }
      predecessor = resets[predecessor];
    }
    return false;
  }

  Future<GenerationContext> open(String syncId) async {
    checkGenerationId(syncId);
    final directory = await GenerationDirectory.read(_secrets);
    if (directory?.entries.containsKey(syncId) != true) {
      throw StateError('generation not registered');
    }
    final entry = directory!.entries[syncId]!;
    return _context(
      syncId,
      prefix:
          directory.storagePrefixes[syncId] ??
          (entry.legacy ? '' : 'generation.$syncId.'),
    );
  }

  /// An unregistered context is invisible to active app stores. The operation
  /// id fixes its namespace across every crash and retry, even on an empty app.
  GenerationContext recoveryStaging(String operationId) {
    checkGenerationId(operationId);
    return _context(
      operationId,
      prefix: 'generation.$operationId.',
      staging: true,
    );
  }

  /// Isolated read workspace, retained across interrupted downloads.
  GenerationContext recoveryReader(String syncId) {
    checkGenerationId(syncId);
    return _context(syncId, prefix: 'recovery.read.$syncId.', staging: true);
  }

  /// Sweep owned temporary workspaces. Legacy readers may have a credential
  /// but no timestamp yet. Untagged generation files have uncertain ownership.
  ///
  /// A family recovered with a code lives in what was one of them, so nothing
  /// is erased unless it is proven which family is installed: with a selector
  /// that does not answer, without a family, or if the index of the phone does
  /// not agree, everything stays for another start.
  ///
  /// Throws [FamilyStoreUnavailable] if the inventory shows a selector that
  /// cannot be read: loading now could open an older family in its place.
  Future<void> pruneRecoveryWorkspaces(
    RecoveryJournal? restore, {
    Future<void> Function()? clearGate,
  }) => _queue.run(() async {
    final files = _files;
    final secrets = _secrets;
    // The one that became the family. Its journal outlives the directory.
    final activated = restore?.phase == RecoveryPhase.active
        ? restore!.operationId
        : null;
    if (activated != null) restore = null;
    final payload = restore?.data['payload'];
    final identity = payload is Map ? payload['identity'] : null;
    final readerId = identity is Map ? identity['sid'] : null;
    final now = clock.now().millisecondsSinceEpoch;
    var unread = false;
    try {
      final directory = await GenerationDirectory.read(secrets);
      // Every start comes through here: what the inventory already answers is
      // not read again.
      Set<String>? keys;
      if (secrets is ListableSecretStore) {
        try {
          keys = (await secrets.listKeys()).toSet();
        } on Object {
          // Without it nothing is swept, but the gate is still looked at.
        }
      }
      // Read once: every check below must talk about the same namespace.
      final legacyPrefix = keys?.contains(legacyFamilyNamespaceKey) ?? true
          ? await legacyFamilyPrefix(secrets)
          : '';
      if (keys != null &&
          installedGenerationUnknown(keys, directory, legacyPrefix)) {
        // Listing makes the store forget the miss: ask once more.
        unread = installedGenerationUnknown(
          keys,
          await GenerationDirectory.read(secrets),
          await legacyFamilyPrefix(secrets),
        );
        if (unread) throw const FamilyStoreUnavailable();
        return;
      }
      if (restore == null &&
          (keys?.contains(recoveryRestoringKey) ??
              await secrets.read(recoveryRestoringKey) != null)) {
        if (clearGate == null) return;
        await clearGate();
      }
      if (keys == null && secrets is ListableSecretStore) return;
      // Without a directory the family can only be the original one. If it is
      // not there, a workspace may be the family itself.
      if (keys != null &&
          directory == null &&
          !keys.contains('${legacyPrefix}family.identity')) {
        return;
      }
      final installed = {
        legacyPrefix,
        if (directory != null)
          for (final id in directory.entries.keys) ...[
            directory.prefixFor(id),
            'recovery.read.$id.',
          ],
      };
      final names = {
        if (files is ListableFileStore) ...await files.listNames(),
        ...?keys,
      };
      // Installed ones stopped being temporary, and 1.0.16 left their age.
      for (final prefix in installed) {
        if (prefix.startsWith('generation.') &&
            names.contains('$prefix$recoveryWorkspaceAgeFile')) {
          await files.delete('$prefix$recoveryWorkspaceAgeFile');
        }
      }
      bool? proven;
      final workspaces = {
        for (final name in names)
          if (_recoveryWorkspacePrefix.firstMatch(name) case final match?)
            match[0]!: (isReader: match[1] == 'recovery.read', id: match[2]!),
      };
      for (final entry in workspaces.entries) {
        final prefix = entry.key;
        final (isReader: isReader, id: id) = entry.value;
        if (installed.contains(prefix) ||
            (isReader &&
                restore != null &&
                (readerId == null || readerId == id)) ||
            (!isReader && id == (restore?.operationId ?? activated))) {
          continue;
        }
        final ageName = '$prefix$recoveryWorkspaceAgeFile';
        final ageBytes = names.contains(ageName)
            ? await files.read(ageName)
            : null;
        final age = ageBytes == null
            ? null
            : int.tryParse(utf8.decode(ageBytes, allowMalformed: true));
        if (ageBytes != null && (age == null || age < 0 || age > now)) continue;
        if (age == null &&
            (!isReader ||
                await secrets.read('$prefix$kDeviceKeysSecret') == null)) {
          continue;
        }
        final workspace = isReader ? recoveryReader(id) : recoveryStaging(id);
        if (age == null) {
          await workspace.family.touchRecoveryWorkspace();
        } else if (now - age >= _recoveryWorkspaceMaxAge.inMilliseconds) {
          // Read only when there is something to erase.
          proven ??= await _familyProven(directory, legacyPrefix, names);
          if (!proven) return;
          await workspace.family.clearRecoveryWorkspace();
        }
      }
    } on Object {
      // Leave the remaining workspaces for a later startup if inventory or
      // ownership could not be established.
      if (unread) rethrow;
    }
  });

  /// The same check for a start that must not sweep: throws
  /// [FamilyStoreUnavailable] while nobody can tell which generation is the
  /// installed one.
  Future<void> requireKnownGeneration() => _queue.run(() async {
    if (await GenerationDirectory.read(_secrets) != null) return;
    try {
      await requireNoUnreadSelector(_secrets);
    } on FamilyStoreUnavailable {
      // Listing makes the store forget the miss: ask once more.
      if (await GenerationDirectory.read(_secrets) == null) rethrow;
    }
  });

  /// Whether the installed family is there and everybody says the same of it.
  Future<bool> _familyProven(
    GenerationDirectory? directory,
    String legacyPrefix,
    Set<String> names,
  ) async {
    final prefix = directory?.prefixFor(directory.active) ?? legacyPrefix;
    if (_files is ListableFileStore && !names.contains('${prefix}family.doc')) {
      return false;
    }
    final raw = await _secrets.read('${prefix}family.identity');
    if (raw == null) return false;
    final listId = (jsonDecode(raw) as Map)['listId'];
    return listId is String &&
        (directory == null ||
            directory.entries[directory.active]!.listId == listId) &&
        (_isInstalledList?.call(listId) ?? true);
  }

  /// An installed workspace is not temporary any more. If this fails, the next
  /// start does it.
  Future<void> _keepWorkspace(String prefix) async {
    try {
      await _files.delete('$prefix$recoveryWorkspaceAgeFile');
    } on Object {
      // The family is already active.
    }
  }

  /// Capture under the family lock before discovery/claim. Existing v2 data is
  /// retained; a v1 family needs the explicit replacement flow, not an overwrite.
  Future<Map<String, Object?>> recoverySource({bool replaceExisting = false}) =>
      _queue.run(() async {
        var directory = await GenerationDirectory.read(_secrets);
        if (directory == null) {
          await requireNoUnreadSelector(_secrets);
          final family = FamilyStore(
            secrets: _secrets,
            files: _files,
            deviceKeys: DeviceKeysStore(_secrets),
          );
          final installed = await family.load();
          if (installed != null) {
            if (await family.readSyncV2() == null) {
              if (!replaceExisting) {
                throw const RecoverySourceException('existing_v1_family');
              }
              return {
                'active': null,
                'activation': 0,
                'replaceV1': true,
                'v1ListId': installed.identity.listId,
                'v1Node': installed.identity.node,
              };
            }
            await _adoptCurrent();
            directory = await GenerationDirectory.read(_secrets);
          }
        }
        return {
          'active': directory?.active,
          'activation': directory?.activation ?? 0,
        };
      });

  Future<GenerationContext?> recoveryLocal(String sid) async {
    final directory = await GenerationDirectory.read(_secrets);
    return directory?.entries.containsKey(sid) == true ? open(sid) : null;
  }

  Future<bool> isRecoveryActive(String operationId, String syncId) async {
    final directory = await GenerationDirectory.read(_secrets);
    return directory?.active == syncId &&
        directory?.storagePrefixes[syncId] == 'generation.$operationId.';
  }

  Future<Set<String>> pendingReplacementDepartures({
    bool includeUnconfirmed = false,
  }) async {
    final directory = await GenerationDirectory.read(_secrets);
    return {
      ...?directory?.replacementDepartures,
      if (includeUnconfirmed) ...?directory?.unconfirmedReplacementDepartures,
    };
  }

  Future<({GenerationContext context, SyncIdentityV2 identity})?>
  openReplacementDeparture(String id, {bool includeUnconfirmed = false}) =>
      _queue.run(() async {
        final directory = await GenerationDirectory.read(_secrets);
        if (directory == null ||
            (!directory.replacementDepartures.contains(id) &&
                !(includeUnconfirmed &&
                    directory.unconfirmedReplacementDepartures.contains(id)))) {
          return null;
        }
        final context = _context(id, prefix: directory.prefixFor(id));
        final identity = await context.family.readSyncV2();
        if (identity == null ||
            identity.syncId != (directory.recoveryArchives[id] ?? id) ||
            identity.listId != directory.entries[id]!.listId) {
          throw const FamilyStoreException('invalid departure generation');
        }
        return (context: context, identity: identity);
      });

  Future<void> completeReplacementDeparture(
    GenerationContext source, {
    bool unconfirmed = false,
  }) => _queue.run(() async {
    final id = source.syncId;
    final directory = await GenerationDirectory.read(_secrets);
    if (directory == null ||
        !directory.replacementDepartures.contains(id) ||
        !identical(source, _context(id, prefix: directory.prefixFor(id)))) {
      return;
    }
    await GenerationDirectory(
      active: directory.active,
      activation: directory.activation,
      entries: directory.entries,
      storagePrefixes: directory.storagePrefixes,
      recoveryArchives: directory.recoveryArchives,
      recoveryRetained: directory.recoveryRetained,
      replacementDepartures: {...directory.replacementDepartures}..remove(id),
      unconfirmedReplacementDepartures: {
        ...directory.unconfirmedReplacementDepartures,
        if (unconfirmed) id,
      },
    ).save(_secrets);
  });

  /// All bytes, keys and remoteSyncEnabled must already be durable. The single
  /// pointer write is the activation transaction; no copying into active files.
  /// An old copy of this same sid is retained under the operation's archive id.
  Future<void> activateRecovery({
    required String operationId,
    required String syncId,
    required Map<String, Object?> source,
    bool departSource = false,
  }) => _queue.run(() async {
    checkGenerationId(syncId);
    final prefix = 'generation.$operationId.';
    final directory = await GenerationDirectory.read(_secrets);
    if (directory?.active == syncId &&
        directory?.storagePrefixes[syncId] == prefix) {
      await _keepWorkspace(prefix);
      return;
    }
    if (directory?.active != source['active'] ||
        (directory?.activation ?? 0) != source['activation']) {
      throw const RecoverySourceException('different_family');
    }
    if (directory == null) await requireNoUnreadSelector(_secrets);
    if (directory == null && source['replaceV1'] != true) {
      final root = FamilyStore(
        secrets: _secrets,
        files: _files,
        deviceKeys: DeviceKeysStore(_secrets),
      );
      if (await root.load() != null) {
        throw const RecoverySourceException('different_family');
      }
    }
    final staged = recoveryStaging(operationId);
    final family = await staged.family.load();
    final identity = await staged.family.readSyncV2();
    final keys = await staged.deviceKeys.read();
    if (family == null ||
        identity?.syncId != syncId ||
        family.identity.listId != identity!.listId ||
        family.identity.node != identity.deviceId ||
        keys == null ||
        await staged.family.readRegistry() == null ||
        !await staged.family.remoteSyncEnabled()) {
      throw const RecoverySourceException('incomplete_installation');
    }
    final entries = {...?directory?.entries};
    final prefixes = {...?directory?.storagePrefixes};
    final archives = {...?directory?.recoveryArchives};
    final retained = {...?directory?.recoveryRetained}..remove(syncId);
    final departures = {...?directory?.replacementDepartures};
    final unconfirmed = {...?directory?.unconfirmedReplacementDepartures};
    if (directory != null && directory.active != syncId) {
      retained.add(directory.active);
      if (departSource) departures.add(directory.active);
    }
    if (entries.containsKey(syncId)) {
      if (entries.containsKey(operationId) || operationId == syncId) {
        throw const RecoverySourceException('recovery_namespace_conflict');
      }
      final previous = entries[syncId]!;
      // Only one legacy entry is allowed; its archive retains that property.
      entries[operationId] = previous;
      archives[operationId] = syncId;
      prefixes[operationId] =
          prefixes[syncId] ?? (previous.legacy ? '' : 'generation.$syncId.');
      final departurePending = departures.remove(syncId);
      var replacingActiveIdentity = false;
      if (departSource && directory?.active == syncId) {
        final installed = _context(
          syncId,
          prefix: directory!.prefixFor(syncId),
        );
        final oldIdentity = await installed.family.readSyncV2();
        final oldKeys = await installed.deviceKeys.read();
        if (oldIdentity == null || oldKeys == null) {
          throw const FamilyStoreUnavailable();
        }
        replacingActiveIdentity =
            oldIdentity.deviceId != identity.deviceId ||
            !constantTimeEquals(
              oldKeys.serviceCredential,
              keys.serviceCredential,
            );
      }
      if (departurePending || replacingActiveIdentity) {
        departures.add(operationId);
        retained.add(operationId);
      }
      if (unconfirmed.remove(syncId)) {
        unconfirmed.add(operationId);
        retained.add(operationId);
      }
    }
    final previousActive = directory?.active;
    final previousList =
        directory?.entries[previousActive]?.listId ?? source['v1ListId'];
    entries[syncId] = (listId: identity.listId, legacy: false);
    prefixes[syncId] = prefix;
    if (previousList != identity.listId) await _beforeListChange?.call();
    await GenerationDirectory(
      active: syncId,
      entries: entries,
      storagePrefixes: prefixes,
      recoveryArchives: archives,
      recoveryRetained: retained,
      replacementDepartures: departures,
      unconfirmedReplacementDepartures: unconfirmed,
      activation: (directory?.activation ?? 0) + 1,
    ).save(_secrets);
    await _keepWorkspace(prefix);
  });

  /// Local reset after confirmed server retirement. Uses the same durable
  /// preparation as renewal, but never publishes or attests a remote transfer.
  /// The caller holds the controller write queue through activation and reload.
  /// [continueFamily] carries the RG 4 identity and privacy acknowledgement.
  /// [useSimpleCommonKey] starts the fresh RG 4 generation with its new
  /// family key after the user removed the old online copy.
  Future<void> startLocalGeneration({
    bool continueFamily = false,
    bool useSimpleCommonKey = false,
  }) => _queue.run(() async {
    var existing = await journal.read();
    if (existing != null && existing.data['localReset'] != true) {
      // The caller has confirmed remote retirement. That source can no longer
      // complete a renewal; retain its contexts and archive its reference before
      // preparing a local-only generation. A crash can resume either step.
      await journal.archive(existing.operationId);
      existing = null;
    }
    final sourceId = existing?.sourceSyncId ?? await _adoptCurrent();
    await _prepare(
      operationId: sourceId,
      localOnly: true,
      continueFamily: continueFamily,
      useSimpleCommonKey: useSimpleCommonKey,
    );
    await _finishLocalGeneration(
      (await journal.read())!,
      refreshPreparation: existing != null,
    );
  });

  Future<void> _finishLocalGeneration(
    RenewalJournal pending, {
    required bool refreshPreparation,
  }) async {
    if (await activeSyncId() != pending.destinationSyncId) {
      final source = await open(pending.sourceSyncId);
      final target = await open(pending.destinationSyncId);
      // After an interrupted preparation, edits may have resumed on the
      // source. Keep the prepared credentials and refresh the editable data.
      final family = (await source.family.load())!;
      final full =
          await source.family.readCommonFormatFloor() ==
          kCommonEnvelopeV4Version;
      final continueFamily =
          pending.data['continueFamily'] == true ||
          await source.family.departureConfirmed(pending.sourceSyncId);
      final scopes = full
          ? <String, FamilyDoc>{}
          : await source.family.readRecoveryScopes();
      final targetSync = (await target.family.readSyncV2())!;
      final targetId = targetSync.deviceId;
      final identity = full
          ? await _localCommon4Identity(
              source,
              family,
              targetId,
              continueFamily: continueFamily,
            )
          : FamilyIdentity(
              listId: family.identity.listId,
              node: targetId,
              deviceName: family.identity.deviceName,
              selfRecipientId: family.identity.selfRecipientId,
            );
      if (refreshPreparation ||
          (full &&
              jsonEncode(identity.toJson()) !=
                  jsonEncode(
                    (await target.family.load())?.identity.toJson(),
                  ))) {
        final doc = full
            ? family.doc
            : await _localGenerationDoc(
                source,
                family,
                sourceDeviceId: family.identity.node,
                destinationDeviceId: targetId,
              );
        await target.family.saveDoc(doc);
        await target.family.saveIdentity(identity);
        await target.deviceKeys.purgePerson(identity.selfRecipientId);
        await _saveOwnRegistry(
          target,
          identity,
          (await target.deviceKeys.read())!,
        );
        for (final person in (await target.family.readRecoveryScopes()).keys) {
          if (!scopes.containsKey(person)) {
            await target.family.deleteScope(person);
          }
        }
      }
      for (final entry in scopes.entries) {
        await target.family.saveScope(entry.key, entry.value);
      }
      if (full) {
        final mode = pending.data['useSimpleCommonKey'] == true
            ? CommonKeyMode.simple
            : await source.family.readCommonKeyMode();
        if (mode != null) await target.family.saveCommonKeyMode(mode);
        await target.family.raiseCommonFormatFloor(kCommonEnvelopeV4Version);
        if (continueFamily && !identity.inheritedSharedList) {
          final sourceSync = (await source.family.readSyncV2())!;
          final sourceKeys = (await source.deviceKeys.read())!;
          final notice = await source.family.readSurpriseMigrationJournal(
            sourceSync,
          );
          if (notice.privacyAccepted(sha256Hex(sourceKeys.serviceCredential))) {
            final targetKeys = (await target.deviceKeys.read())!;
            await target.family.updateSurpriseMigrationJournal(
              targetSync,
              (journal) => journal.acceptPrivacy(
                sha256Hex(targetKeys.serviceCredential),
              ),
            );
          }
        }
      }
      await target.family.disableRemoteSync();
      await target.family.setRecoveryRemovalPending(false);
      // Copy before switching the pointer. A retry rereads the source in
      // case an edit or Undo succeeded after an interrupted preparation.
      final deletes = await source.giftDeletes.read(family.identity);
      if (deletes.isNotEmpty) {
        await target.giftDeletes.save(identity, deletes);
      } else if ((await target.giftDeletes.read(identity)).isNotEmpty) {
        await target.giftDeletes.clear(identity);
      }
      await _switch(pending);
    }
    final source = await open(pending.sourceSyncId);
    await source.family.savePendingAutomaticRetirement(
      syncId: pending.sourceSyncId,
    );
    await journal.archive(pending.operationId);
  }

  Future<FamilyIdentity> _localCommon4Identity(
    GenerationContext source,
    StoredFamily family,
    String node, {
    required bool continueFamily,
  }) async {
    final identity = family.identity;
    final serviceRevoked = await source.family.syncRevocationConfirmed();
    DeviceRegistry? registry;
    RegistryView? previous;
    try {
      if (continueFamily && !serviceRevoked) {
        final verified = await source.family.readVerifiedRegistry(family.doc);
        registry = verified?.registry;
        previous = verified?.view;
      } else {
        registry = await source.family.readRegistry();
      }
    } on FamilyStoreUnavailable {
      // The key store did not answer: reading again can work, and going on
      // would drop the person of this phone. The source stays installed.
      rethrow;
    } on FamilyStoreException {
      // Keep the durable local anchors if the source registry is unreadable.
    }
    // Somebody deleted from the list belongs to nobody any more.
    final approvedPerson =
        previous != null &&
            previous.self.kind == DeviceKind.mobile &&
            previous.selfApproved &&
            !previous.revokedByOthers &&
            (!identity.inheritedSharedList || previous.admittedByActiveMobile)
        ? previous.self.personId
        : null;
    final continuingPerson =
        previous?.livePeople.contains(approvedPerson) == true
        ? approvedPerson
        : null;
    final stayedLocal =
        !serviceRevoked &&
        !identity.paired &&
        !identity.inheritedSharedList &&
        identity.formerSelf.isEmpty &&
        registry != null &&
        registry.revocations.isEmpty &&
        registry.records.isNotEmpty &&
        registry.records.every(
          (record) =>
              record.deviceId == identity.node &&
              record.kind == DeviceKind.mobile &&
              record.personId == identity.selfRecipientId,
        );
    // Cancelar una primera invitación conserva la elección del anfitrión.
    // Al salir de la familia compartida, la identidad pasa al historial.
    return FamilyIdentity(
      listId: identity.listId,
      node: node,
      deviceName: identity.deviceName,
      selfRecipientId: stayedLocal
          ? identity.selfRecipientId
          : continuingPerson,
      inheritedSharedList: !stayedLocal && continuingPerson == null,
      formerSelf: stayedLocal
          ? const <String>{}
          : {
              ...identity.formerSelf,
              ?identity.selfRecipientId,
              ?continuingPerson,
              for (final record in registry?.records ?? const <DeviceRecord>[])
                if (record.deviceId == identity.node) ?record.personId,
            },
    );
  }

  Future<FamilyDoc> _localGenerationDoc(
    GenerationContext source,
    StoredFamily family, {
    required String sourceDeviceId,
    required String destinationDeviceId,
  }) async {
    // 1.0.6: antes de levantar la protección cuando el móvil queda solo, se
    // quitan los regalos para sus personas que aún estaban en el común.
    DeviceRegistry? registry;
    var unreadable = false;
    try {
      registry = await source.family.readRegistry();
    } on FamilyStoreException {
      // Sin poder leerlo, se supone que hubo compañía.
      unreadable = true;
    }
    final people = [
      family.identity.selfRecipientId,
      ...family.identity.formerSelf,
      // Con un cambio pendiente, la capa también oculta las personas de
      // todas las fichas de este móvil (revisión de seguridad, B4).
      for (final r in registry?.records ?? const <DeviceRecord>[])
        if (r.deviceId == sourceDeviceId) r.personId,
    ];
    return purgeOwnGiftsOnLeaving(
      family.doc,
      node: destinationDeviceId,
      people: people,
      hadCompany: ownGiftsWereHidden(
        registry: registry,
        me: sourceDeviceId,
        people: people,
        paired: family.identity.paired,
        unreadable: unreadable,
      ),
    );
  }

  /// Prepare once before reserving remotely. Supplying destinationSyncId is
  /// useful for a mobile reconnecting to an already chosen destination.
  /// The approved checkpoint can then be installed in the returned context.
  /// A retry of the operation always uses the exact same prepared secrets.
  Future<PreparedGeneration> prepare({
    required String operationId,
    String? destinationSyncId,
  }) => _queue.run(
    () => _prepare(
      operationId: operationId,
      destinationSyncId: destinationSyncId,
    ),
  );

  /// A remote replace keeps its operation id and original source even when
  /// the active pointer already names a destination. Persist selection and
  /// fresh secrets atomically before installing; recover resumes that choice.
  Future<PreparedGeneration> prepareReplacement({
    required String operationId,
    required String destinationSyncId,
  }) => _queue.run(
    () => _prepare(
      operationId: operationId,
      destinationSyncId: destinationSyncId,
      replace: true,
    ),
  );

  Future<PreparedGeneration> _prepare({
    required String operationId,
    String? destinationSyncId,
    bool replace = false,
    bool localOnly = false,
    bool continueFamily = false,
    bool useSimpleCommonKey = false,
  }) async {
    final adopted = await _adoptCurrent();
    var pending = await journal.read();
    final sourceId = pending?.sourceSyncId ?? adopted;
    final source = _context(sourceId);
    final floor = await source.family.readCommonFormatFloor();
    final fullLocal = localOnly && floor == kCommonEnvelopeV4Version;
    if (floor > 2 && !fullLocal) throw StateError('unsupported common format');
    if (pending != null) {
      if (pending.operationId != operationId ||
          (pending.data['localReset'] == true) != localOnly) {
        throw StateError('another renewal is pending');
      }
      if (destinationSyncId == null ||
          pending.destinationSyncId == destinationSyncId) {
        final prepared = await _prepared(pending);
        if (pending.data['preparationInstalled'] != true) {
          await _installPreparation(pending);
        }
        return prepared;
      }
      if (!replace) throw StateError('another renewal is pending');
    } else if (replace) {
      throw StateError('no renewal to replace');
    }
    final family = (await source.family.load())!;
    final sourceIdentity = (await source.family.readSyncV2())!;
    final destination = destinationSyncId ?? SyncIdentityV2.newSyncId();
    checkGenerationId(destination);
    final directory = (await GenerationDirectory.read(_secrets))!;
    if (directory.entries.containsKey(destination)) {
      throw StateError('destination already exists');
    }
    final deviceId = encodeBase64Url(secureRandomBytes(16));
    final doc = localOnly && !fullLocal
        ? await _localGenerationDoc(
            source,
            family,
            sourceDeviceId: sourceIdentity.deviceId,
            destinationDeviceId: deviceId,
          )
        : family.doc;
    final identity = SyncIdentityV2(
      listId: sourceIdentity.listId,
      deviceId: deviceId,
      syncId: destination,
    );
    final prepared = PreparedGeneration._(
      identity: identity,
      family: StoredFamily(
        identity: fullLocal
            ? await _localCommon4Identity(
                source,
                family,
                deviceId,
                continueFamily: continueFamily,
              )
            : FamilyIdentity(
                listId: identity.listId,
                node: deviceId,
                deviceName: family.identity.deviceName,
                selfRecipientId: family.identity.selfRecipientId,
                // Una renovación con los demás conserva la capa de protección.
                paired: !localOnly && family.identity.paired,
                inheritedSharedList: family.identity.inheritedSharedList,
                formerSelf: localOnly
                    ? const <String>{}
                    : family.identity.formerSelf,
              ),
        key: await FamilyKey.generate(),
        doc: doc,
      ),
      deviceKeys: await DeviceKeys.generate(),
      commonFormatFloor: fullLocal ? kCommonEnvelopeV4Version : 2,
    );
    final previous = pending;
    pending = RenewalJournal(
      operationId: operationId,
      sourceSyncId: sourceId,
      destinationSyncId: destination,
      phase: 'preparation',
      revision: previous == null ? 0 : previous.revision + 1,
      data: {
        if (localOnly) 'localReset': true,
        if (fullLocal && continueFamily) 'continueFamily': true,
        if (fullLocal && useSimpleCommonKey) 'useSimpleCommonKey': true,
        'preparedGeneration': prepared.toJson(),
        'preparationInstalled': false,
        if (previous != null) ...{
          'operationContext':
              previous.data['operationContext'] ?? <String, Object?>{},
          'previousPreparations': {
            ...?previous.data['previousPreparations'] as Map?,
            previous.destinationSyncId: {
              for (final e in previous.data.entries)
                if (e.key != 'previousPreparations' &&
                    e.key != 'operationContext')
                  e.key: e.value,
            },
          },
        },
        if (previous != null)
          'previousDestinations': [
            ...?previous.data['previousDestinations'] as List?,
            previous.destinationSyncId,
          ],
      },
    );
    // The complete preparation is one encrypted atomic write, before either
    // the destination directory entry or any destination data is written.
    if (previous == null) {
      await journal.save(pending);
    } else {
      await journal.replaceDestination(pending);
    }
    await _installPreparation(pending);
    return prepared;
  }

  Future<PreparedGeneration> _prepared(RenewalJournal pending) async {
    final prepared = await PreparedGeneration.fromJson(
      pending.data['preparedGeneration'],
    );
    if (prepared.identity.syncId != pending.destinationSyncId) {
      throw StateError('destination substitution');
    }
    final source = _context(pending.sourceSyncId);
    if (pending.data['localReset'] != true &&
        (prepared.commonFormatFloor != 2 ||
            await source.family.readCommonFormatFloor() > 2)) {
      throw StateError('unsupported common format');
    }
    final sourceKeys = await source.deviceKeys.read();
    final sourceIdentity = await source.family.readSyncV2();
    final sourceFamily = await source.family.load();
    if (sourceKeys == null ||
        sourceIdentity == null ||
        sourceFamily == null ||
        sourceIdentity.syncId != pending.sourceSyncId ||
        sourceIdentity.listId != prepared.identity.listId ||
        sourceIdentity.deviceId == prepared.identity.deviceId ||
        constantTimeEquals(
          sourceKeys.publicKeys.signing,
          prepared.deviceKeys.publicKeys.signing,
        ) ||
        constantTimeEquals(
          sourceKeys.publicKeys.agreement,
          prepared.deviceKeys.publicKeys.agreement,
        ) ||
        constantTimeEquals(
          sourceKeys.serviceCredential,
          prepared.deviceKeys.serviceCredential,
        ) ||
        sourceFamily.key.toBase64Url() == prepared.family.key.toBase64Url()) {
      throw StateError('renewal must use independent identities and secrets');
    }
    return prepared;
  }

  Future<void> _installPreparation(RenewalJournal pending) async {
    final prepared = await _prepared(pending);
    final directory = (await GenerationDirectory.read(_secrets))!;
    final destination = prepared.identity.syncId;
    final entry = directory.entries[destination];
    if (entry != null &&
        (entry.legacy || entry.listId != prepared.identity.listId)) {
      throw StateError('destination namespace conflict');
    }
    if (entry == null) {
      await GenerationDirectory(
        active: directory.active,
        activation: directory.activation,
        storagePrefixes: directory.storagePrefixes,
        recoveryArchives: directory.recoveryArchives,
        recoveryRetained: directory.recoveryRetained,
        replacementDepartures: directory.replacementDepartures,
        unconfirmedReplacementDepartures:
            directory.unconfirmedReplacementDepartures,
        entries: {
          ...directory.entries,
          destination: (listId: prepared.identity.listId, legacy: false),
        },
      ).save(_secrets);
    }
    final target = _context(destination);
    await target.deviceKeys.restore(prepared.deviceKeys);
    await target.deviceKeys.purgePerson(
      prepared.family.identity.selfRecipientId,
    );
    await _saveOwnRegistry(
      target,
      prepared.family.identity,
      prepared.deviceKeys,
    );
    await target.family.saveFamily(prepared.family);
    if (prepared.commonFormatFloor == kCommonEnvelopeV4Version) {
      final source = _context(pending.sourceSyncId);
      final mode = pending.data['useSimpleCommonKey'] == true
          ? CommonKeyMode.simple
          : await source.family.readCommonKeyMode();
      if (mode != null) await target.family.saveCommonKeyMode(mode);
    }
    await target.family.raiseCommonFormatFloor(prepared.commonFormatFloor);
    await target.family.saveSyncV2(prepared.identity);
    await journal.save(
      pending.next(
        phase: 'prepared',
        data: {...pending.data, 'preparationInstalled': true},
      ),
    );
  }

  Future<void> _saveOwnRegistry(
    GenerationContext target,
    FamilyIdentity identity,
    DeviceKeys keys,
  ) async {
    final own = await DeviceRecord.create(
      keys: keys,
      listId: identity.listId,
      deviceId: identity.node,
      personId: identity.selfRecipientId,
    );
    await target.family.saveRegistry(
      await DeviceRegistry.empty(own.listId).withRecord(own),
    );
  }

  Future<void> _validateDestination(RenewalJournal pending) async {
    final prepared = await _prepared(pending);
    final target = _context(pending.destinationSyncId);
    final family = await target.family.load();
    final identity = await target.family.readSyncV2();
    final keys = await target.deviceKeys.read();
    final registry = await target.family.readRegistry();
    final commonKeys = await target.family.readCommonKeys();
    if (family == null ||
        identity == null ||
        keys == null ||
        registry == null ||
        identity.syncId != prepared.identity.syncId ||
        identity.deviceId != prepared.identity.deviceId ||
        family.identity.node != identity.deviceId ||
        family.identity.listId != identity.listId ||
        jsonEncode(keys.toJson()) != jsonEncode(prepared.deviceKeys.toJson()) ||
        await target.family.readCommonFormatFloor() !=
            prepared.commonFormatFloor ||
        commonKeys is! Map ||
        !await target.family.commonKeysMarked()) {
      throw StateError('destination context is incomplete');
    }
    final keyring = FamilyKeyring.fromJson(commonKeys['k']);
    if (commonKeys['v'] != 1 ||
        commonKeys['c'] is! String ||
        keyring.entry(commonKeys['c'] as String) == null ||
        keyring.candidates.any(
          (c) => c.syncId != identity.syncId || c.listId != identity.listId,
        )) {
      throw StateError(
        'common keys belong to another generation or are missing',
      );
    }
    final view = await registry.viewFor(
      rules: identityRulesForCommonFormat(prepared.commonFormatFloor),
      me: identity.deviceId,
      mySigningKey: keys.publicKeys.signing,
      livePeople: {
        for (final person
            in (family.doc.collections[Collections.recipients] ?? const {})
                .values)
          if (!person.isDeleted) person.id,
      },
    );
    if (view.member(identity.deviceId) == null ||
        !view.selfApproved ||
        view.revokedByOthers) {
      throw StateError('destination identity is not active');
    }
  }

  /// The engine sets data.destinationReady=true only after it has verified
  /// full publication (pairing alone is insufficient). Persist the activation
  /// intent first, validate the durable context, then change the pointer last.
  /// This method does not attest transfer, issue a receipt or retire the source.
  Future<void> activate(String operationId) => _queue.run(() async {
    var pending = await journal.read();
    if (pending == null ||
        pending.operationId != operationId ||
        pending.data['destinationReady'] != true) {
      throw StateError('destination publication not confirmed');
    }
    await _validateDestination(pending);
    if (pending.data['activationPrepared'] != true) {
      pending = pending.next(
        phase: pending.phase,
        data: {...pending.data, 'activationPrepared': true},
      );
      await journal.save(pending);
    }
    await _switch(pending);
  });

  Future<void> _switch(RenewalJournal pending) async {
    final directory = (await GenerationDirectory.read(_secrets))!;
    if (directory.active == pending.destinationSyncId) return;
    if ((directory.active != pending.sourceSyncId &&
            !(pending.data['previousDestinations'] as List? ?? []).contains(
              directory.active,
            )) ||
        !directory.entries.containsKey(pending.destinationSyncId)) {
      throw StateError('active generation conflict');
    }
    await GenerationDirectory(
      active: pending.destinationSyncId,
      entries: directory.entries,
      activation: directory.activation + 1,
      storagePrefixes: directory.storagePrefixes,
      recoveryArchives: directory.recoveryArchives,
      replacementDepartures: directory.replacementDepartures,
      unconfirmedReplacementDepartures:
          directory.unconfirmedReplacementDepartures,
      recoveryRetained: {
        ...directory.recoveryRetained,
        // The retired source and any abandoned renewal preparations remain
        // local history, not pending transitions blocking a new recovery code.
        if (pending.data['localReset'] == true)
          ...directory.entries.keys.where(
            (id) => id != pending.destinationSyncId,
          ),
      },
    ).save(_secrets);
  }

  /// Call before Gone/reset handling and before exposing an editable family.
  /// Replays preparation or a committed activation intent using the same keys.
  /// Other phases are returned untouched for the renewal engine to resume.
  Future<RenewalJournal?> recover() => _queue.run(() async {
    final pending = await journal.read();
    if (pending == null) {
      await _restoreConfirmedDeparture();
      return null;
    }
    await _prepared(pending);
    if (pending.data['preparationInstalled'] != true) {
      await _installPreparation(pending);
    }
    if (pending.data['localReset'] == true) {
      await _finishLocalGeneration(
        (await journal.read())!,
        refreshPreparation: true,
      );
      return null;
    }
    if (pending.data['activationPrepared'] == true) {
      if (pending.data['destinationReady'] != true) {
        throw StateError('invalid activation intent');
      }
      await _validateDestination(pending);
      await _switch(pending);
    }
    return journal.read();
  });

  Future<void> _restoreConfirmedDeparture() async {
    final activeId = await activeSyncId();
    if (activeId == null) return;
    final reset = (await journal.readArchives())
        .where(
          (item) =>
              item.destinationSyncId == activeId &&
              item.operationId == item.sourceSyncId,
        )
        .lastOrNull;
    if (reset == null ||
        !(await generationIds()).contains(reset.sourceSyncId)) {
      return;
    }
    final source = await open(reset.sourceSyncId);
    if (!await source.family.departureConfirmed(reset.sourceSyncId) ||
        await source.family.readCommonFormatFloor() !=
            kCommonEnvelopeV4Version) {
      return;
    }
    final active = await open(activeId);
    if (await active.family.isTransferred() ||
        await active.family.readCommonFormatFloor() !=
            kCommonEnvelopeV4Version) {
      return;
    }
    final targetFamily = await active.family.load();
    if (targetFamily == null ||
        !targetFamily.identity.inheritedSharedList ||
        targetFamily.identity.paired ||
        await active.family.readSyncV2State() != null ||
        await active.family.remoteSyncEnabled() ||
        await active.family.recoveryActivationPending()) {
      return;
    }
    final verified = await active.family.readVerifiedRegistry(targetFamily.doc);
    final oldFamily = await source.family.load();
    if (verified == null ||
        !verified.view.alone ||
        verified.view.revokedByOthers ||
        oldFamily == null ||
        oldFamily.identity.listId != targetFamily.identity.listId) {
      return;
    }
    final target = targetFamily.identity;
    final recovered = await _localCommon4Identity(
      source,
      oldFamily,
      target.node,
      continueFamily: true,
    );
    final person = recovered.selfRecipientId;
    if (person == null ||
        recovered.inheritedSharedList ||
        !verified.view.livePeople.contains(person)) {
      return;
    }
    final restored = FamilyIdentity(
      listId: target.listId,
      node: target.node,
      deviceName: target.deviceName,
      selfRecipientId: person,
      formerSelf: {
        ...target.formerSelf,
        ...recovered.formerSelf,
        ?target.selfRecipientId,
        person,
      },
    );
    // Keep the installed document and its deletions.
    await _saveOwnRegistry(active, restored, verified.keys);
    await active.family.saveIdentity(restored);
  }
}

final generationStoreProvider = Provider<GenerationStore>(
  (ref) => GenerationStore(
    secrets: ref.watch(familyRootSecretStoreProvider),
    files: ref.watch(familyRootFileStoreProvider),
    beforeListChange: ref.watch(beforeFamilyListChangeProvider),
    isInstalledList: ref.watch(installedListProvider),
  ),
);
