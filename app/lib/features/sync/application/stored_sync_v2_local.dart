import 'dart:typed_data';

import '../../family/data/surprise_migration_journal.dart';
import 'surprise_migration.dart';

import '../../../core/sync/device_keys.dart';
import '../../../core/sync/access_policy.dart';
import '../../../core/sync/common_envelope_v4.dart' show CommonKeyMode;
import '../../../core/sync/device_registry.dart';
import '../../../core/sync/envelope.dart';
import '../../../core/sync/family_doc.dart';
import '../../../core/sync/hlc.dart';
import '../../../core/sync/legacy_surprise_conversion.dart';
import '../../../core/sync/model.dart';
import '../../../core/sync/pairing_v2.dart';
import '../../../core/sync/protected_doc.dart';
import '../../../core/sync/wish.dart';
import '../../../core/sync/wish_boundary.dart';
import '../../family/data/device_keys_store.dart';
import '../../family/data/family_session.dart';
import '../../family/data/family_store.dart';
import 'common_v2.dart';
import '../data/sync_transport_v2.dart';
import 'sync_v2_engine.dart';

/// Real encrypted stores in a pinned generation. No application edit state.
class StoredSyncV2Local
    implements
        SyncV2Local,
        SurpriseMigrationLocal,
        RecoveryMigrationLocal,
        RegistryRevisionLocal,
        RecoverySyncLocal,
        RecoveryBootstrapLocal,
        RecoverySlotCacheLocal {
  StoredSyncV2Local({
    required this.store,
    required this.deviceKeys,
    required this.identity,
    required this.keys,
    required this.familyKey,
    this.recoverySource,
    this.recoveryOpenedSlots = const [],
  });
  /// A pinned generation, apart from the open family: it shares nothing.
  @override
  final FamilySession session = FamilySession();
  final FamilyStore store;
  final DeviceKeysStore deviceKeys;
  final FamilyStore? recoverySource;
  @override
  final List<LegacyOpenedSource> recoveryOpenedSlots;
  @override
  final SyncIdentityV2 identity;
  @override
  final DeviceKeys keys;
  @override
  final FamilyKey familyKey;
  @override
  String get node => identity.deviceId;
  RegistryAnchor get _anchor =>
      RegistryAnchor(deviceId: node, signingKey: keys.publicKeys.signing);
  @override
  Future<FamilyDoc> common() async => (await store.load())!.doc;
  @override
  Future<void> mergeCommon(FamilyDoc remote, {required String fromNode}) async {
    final merged = (await common())
        .merge(
          await commonFormatFloor() >= kCommonEnvelopeV4Version
              ? remote.commonBoundary(
                  format: kCommonEnvelopeV4Version,
                  purpose: FamilyDocPurpose.sync,
                )
              : remote.wishBoundary(),
        )
        .normalizedWishes();
    await store.saveDoc(
      reconcileGiverCopies(
        merged,
        HlcClock(node: node, last: store.latestStoredStamp(merged)),
      ),
    );
  }

  late final _legacyRecoverySlots = _readLegacyRecoverySlots();

  Future<Object?> _readLegacyRecoverySlots() async {
    try {
      return await store.readLegacyRecoverySlotCache();
    } on FamilyStoreException {
      await store.clearLegacyRecoverySlotCache();
      return null;
    }
  }

  @override
  Future<Uint8List?> readRecoverySlot(int snapshot, V2SlotRef ref) async {
    final block = await store.readRecoverySlotBlock(ref.key, ref.version);
    if (block != null) return block;
    final raw = await _legacyRecoverySlots;
    if (raw is! Map || raw['snapshot'] != snapshot || raw['slots'] is! Map) {
      return null;
    }
    final entry = (raw['slots'] as Map)[ref.key];
    if (entry is! Map || entry['version'] != ref.version) return null;
    final bytes = entry['bytes'];
    if (bytes is! String) return null;
    try {
      return decodeBase64Url(bytes);
    } on FormatException {
      return null;
    }
  }

  @override
  Future<void> saveRecoverySlot(int snapshot, V2SlotRef ref, Uint8List bytes) =>
      store.saveRecoverySlotBlock(ref.key, ref.version, bytes);

  @override
  Future<V2SnapshotUpload?> readRecoveryBootstrap() async =>
      recoveryBootstrapFromJson(
        await store.readRecoveryBootstrap(identity.syncId),
      );
  @override
  Future<void> saveRecoveryBootstrap(V2SnapshotUpload body) =>
      store.saveRecoveryBootstrap(identity.syncId, recoveryBootstrapJson(body));
  @override
  Future<void> clearRecoveryBootstrap() => store.clearRecoveryBootstrap();

  @override
  Future<void> assertSyncWritable() async {
    await store.assertWritable();
    if (await store.recoveryPersonInvalidationPending()) {
      throw const V2RecoveryInvalidationPendingException();
    }
  }

  @override
  Future<void> markSyncTransferred() => store.markTransferred();
  @override
  Future<int> slotRevisionFloor(String personId) async =>
      (await store.readRecoveryRevisionFloors()).slots['$personId/$node'] ?? 0;
  @override
  Future<void> rememberSlotRevision(String personId, int revision) =>
      store.raiseRecoveryRevisionFloors({'$personId/$node': revision});
  @override
  Future<DeviceRegistry> registry() async =>
      await store.readRegistry(anchor: _anchor) ??
      DeviceRegistry.empty(identity.listId);

  @override
  Future<void> saveRegistry(DeviceRegistry registry) =>
      store.saveRegistry(registry);

  @override
  Future<Future<bool> Function()> captureRegistryRevision() =>
      store.captureRegistryRevision();

  @override
  Future<SlotSet> slots() => store.readSlots();

  @override
  Future<void> saveSlots(SlotSet slots, {bool preservesProjection = false}) =>
      store.saveSlots(slots);

  @override
  Future<SurpriseKeyring> readKeyring() =>
      deviceKeys.readKeyring(identity.listId);

  @override
  Future<SurpriseKeyring> updateKeyring(
    SurpriseKeyring Function(SurpriseKeyring current) update,
  ) => deviceKeys.updateKeyring(identity.listId, update);

  @override
  Future<FamilyDoc?> readScope(String personId) => store.readScope(personId);

  @override
  Future<void> saveScope(
    String personId,
    FamilyDoc scope, {
    bool preservesProjection = false,
  }) => store.saveScope(personId, scope);

  @override
  Future<void> deleteScope(String personId) => store.deleteScope(personId);

  @override
  Future<V2SyncState> readState() async =>
      V2SyncState.fromJson(await store.readSyncV2State());

  @override
  Future<void> saveState(V2SyncState state) =>
      store.saveSyncV2State(state.toJson());

  @override
  Future<CommonKeyState?> readCommonKeys() async {
    final raw = await store.readCommonKeys();
    return raw == null ? null : CommonKeyState.fromJson(raw);
  }

  @override
  Future<void> saveCommonKeys(CommonKeyState state) =>
      store.saveCommonKeys(state.toJson());

  @override
  Future<bool> commonKeysMarked() => store.commonKeysMarked();

  @override
  Future<void> markCommonKeys() => store.markCommonKeys();

  @override
  Future<void> mergeFullCommon(
    FamilyDoc doc, {
    required FamilyDoc authenticatedRemote,
    required String fromNode,
  }) => mergeCommon(doc, fromNode: fromNode);

  @override
  Future<bool> installFullCommon(
    FamilyDoc doc, {
    required FamilyDoc replacing,
    required FamilyDoc authenticatedRemote,
    required String fromNode,
    required Future<void> Function() beforeInstall,
  }) async {
    if (!(await common()).sameContents(replacing)) return false;
    await beforeInstall();
    await store.saveDoc(doc);
    return true;
  }

  @override
  Future<SurpriseMigrationJournal> readMigrationJournal() =>
      store.readSurpriseMigrationJournal(identity);

  @override
  Future<void> updateMigrationJournal(
    void Function(SurpriseMigrationJournal) edit,
  ) => store.updateSurpriseMigrationJournal(identity, edit);

  @override
  Future<Map<String, ({FamilyDoc? scope, FamilyDoc? overflow})>>
  readMigrationScopes() =>
      (recoverySource ?? store).readLegacyMigrationScopes();

  @override
  Future<SlotSet> readRecoveryMigrationSlots() =>
      (recoverySource ?? store).readSlots();

  @override
  Future<void> clearConfirmedMigrationOverflow(
    String person,
    FamilyDoc original,
  ) => store.clearConfirmedMigrationOverflow(person, original);

  @override
  Future<int> commonFormatFloor() => store.readCommonFormatFloor();

  @override
  Future<void> raiseCommonFormatFloor(int format) =>
      store.raiseCommonFormatFloor(format);

  @override
  Future<CommonKeyMode?> commonKeyMode() => store.readCommonKeyMode();

  @override
  Future<void> saveCommonKeyMode(CommonKeyMode mode) =>
      store.saveCommonKeyMode(mode);

  @override
  Future<List<RetainedCommon>> readRetainedCommons() async {
    final raw = await store.readRetainedCommons();
    if (raw == null) return const [];
    if (raw is! List) {
      throw const CommonStateException('índice de comunes retenidos dañado');
    }
    return [for (final item in raw) RetainedCommon.fromJson(item)];
  }

  @override
  Future<void> saveRetainedCommons(List<RetainedCommon> retained) =>
      store.saveRetainedCommons([for (final r in retained) r.toJson()]);

  @override
  Future<Uint8List?> readRetainedBytes(String hash) =>
      store.readRetainedBytes(hash);

  @override
  Future<void> saveRetainedBytes(String hash, Uint8List bytes) =>
      store.saveRetainedBytes(hash, bytes);

  @override
  Future<void> deleteRetainedBytes(String hash) =>
      store.deleteRetainedBytes(hash);
}
