// Lo local del ciclo v2 en la app: el documento común pasa por
// `FamilyController` (misma cola que las ediciones), y el registro, los
// slots, el llavero, los ámbitos y el estado, por `FamilyStore` y
// `DeviceKeysStore`, cifrados en el móvil.
library;

import 'dart:typed_data';

import '../../family/data/surprise_migration_journal.dart';
import 'surprise_migration.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/sync/access_policy.dart';
import '../../../core/sync/common_envelope_v4.dart' show CommonKeyMode;
import '../../../core/sync/device_keys.dart';
import '../../../core/sync/device_registry.dart';
import '../../../core/sync/envelope.dart';
import '../../../core/sync/family_doc.dart';
import '../../../core/sync/model.dart' show Collections;
import '../../../core/sync/pairing_v2.dart';
import '../../../core/sync/person_view.dart';
import '../../../core/sync/protected_doc.dart';
import '../../family/application/family_controller.dart';
import '../../family/application/person_view_provider.dart';
import '../../family/application/protection_providers.dart'
    show ownHiddenOfDeviceProvider, pendingProtectedGiftsProvider;
import '../../family/data/device_keys_store.dart';
import '../../family/data/family_session.dart';
import '../../family/data/family_session_provider.dart';
import '../../family/data/family_store.dart';
import 'common_v2.dart';
import '../data/sync_transport_v2.dart';
import 'family_snapshot.dart';
import 'pairing_v2_flow.dart' show revokeUnapprovedGuest;
import 'sync_controller.dart' show noteSyncProjectionRevoked;
import 'sync_v2_engine.dart';
import 'v2_family_lock.dart';

/// Una sola cola por los almacenes de familia de este contenedor.
final v2FamilyLockProvider = Provider<V2FamilyLock>((ref) => V2FamilyLock());

/// [SyncV2Local] sobre los almacenes de la app.
class AppSyncV2Local
    implements
        SyncV2Local,
        SurpriseMigrationLocal,
        SurpriseMigrationProjectionLocal,
        RegistryRevisionLocal,
        ProtectedScopeRevisionLocal,
        ProtectionSyncLocal,
        DeviceNameSyncLocal,
        RecoverySyncLocal,
        RecoveryBootstrapLocal,
        V2RevocationObserver {
  AppSyncV2Local._(
    this._ref,
    this.identity,
    this._storedKeys,
    this.node,
    this.familyKey, [
    this._onProjectionChange,
  ]) : session = _ref.read(familySessionProvider);

  /// Lo local de la familia v2 de este móvil, o null si no hay familia, sigue
  /// en v1 o le faltan las claves del móvil.
  static Future<AppSyncV2Local?> load(Ref ref) async {
    final store = ref.read(familyStoreProvider);
    final v2 = await store.readSyncV2();
    if (v2 == null) return null;
    await ref
        .read(familyControllerProvider.notifier)
        .recoverProtectionWithinLock();
    final fam = await familySnapshot(ref);
    final key = ref.read(familyControllerProvider.notifier).familyKey;
    final keys = await ref.read(deviceKeysStoreProvider).readWithRevision();
    final identity = fam.identity;
    if (identity == null ||
        key == null ||
        keys == null ||
        identity.listId != v2.listId) {
      return null;
    }
    final local = AppSyncV2Local._(ref, v2, keys, identity.node, key);
    // 1.0.6: un emparejamiento que se cortó antes de aprobar no deja al
    // invitado avalado en este registro: antes de que nadie lo lea.
    final pending = await store.readPairingPendingGuest();
    if (pending != null && !local.session.confirmingGuests.contains(pending)) {
      await revokeUnapprovedGuest(local, pending);
      await store.savePairingPendingGuest(null);
    }
    return local;
  }

  /// Carga solo la identidad y las claves locales que hacen falta para guardar
  /// el aviso de privacidad. El diario de la migración tiene su propia cola de
  /// lectura y escritura, así que no hace falta el candado de la familia (que
  /// una ronda retiene mientras espera al servidor).
  static Future<AppSyncV2Local?> loadForNoticeAcceptance(Ref ref) async {
    final store = ref.read(familyStoreProvider);
    final v2 = await store.readSyncV2();
    if (v2 == null) return null;
    final fam = await familySnapshot(ref);
    final key = ref.read(familyControllerProvider.notifier).familyKey;
    final keys = await ref.read(deviceKeysStoreProvider).readWithRevision();
    final identity = fam.identity;
    if (identity == null ||
        key == null ||
        keys == null ||
        identity.listId != v2.listId ||
        identity.node != v2.deviceId ||
        v2.syncId.isEmpty) {
      return null;
    }
    return AppSyncV2Local._(ref, v2, keys, identity.node, key);
  }

  final Ref _ref;

  @override
  final FamilySession session;

  final void Function(ProjectionChange change)? _onProjectionChange;

  /// Notify the controller before writing inputs used by the projection.
  AppSyncV2Local trackProjectionChanges(
    void Function(ProjectionChange change) onChange,
  ) => AppSyncV2Local._(_ref, identity, _storedKeys, node, familyKey, onChange);

  @override
  final SyncIdentityV2 identity;

  final StoredDeviceKeys _storedKeys;

  @override
  DeviceKeys get keys => _storedKeys.keys;

  Future<bool> keysStillCurrent() =>
      _ref.read(deviceKeysStoreProvider).matchesRevision(_storedKeys);

  @override
  final String node;

  @override
  final FamilyKey familyKey;

  FamilyStore get _store => _ref.read(familyStoreProvider);

  @override
  Future<V2SnapshotUpload?> readRecoveryBootstrap() async =>
      recoveryBootstrapFromJson(
        await _store.readRecoveryBootstrap(identity.syncId),
      );
  @override
  Future<void> saveRecoveryBootstrap(V2SnapshotUpload body) => _store
      .saveRecoveryBootstrap(identity.syncId, recoveryBootstrapJson(body));
  @override
  Future<void> clearRecoveryBootstrap() => _store.clearRecoveryBootstrap();

  @override
  Future<void> assertSyncWritable() async {
    final active = await _store.readSyncV2();
    if (active?.syncId != identity.syncId ||
        active?.deviceId != identity.deviceId ||
        !await keysStillCurrent()) {
      throw const V2TransferredException();
    }
    await _store.assertWritable();
    if (await _store.recoveryPersonInvalidationPending()) {
      throw const V2RecoveryInvalidationPendingException();
    }
  }

  @override
  Future<void> markSyncTransferred() => _store.markTransferred();
  @override
  Future<int> slotRevisionFloor(String personId) async =>
      (await _store.readRecoveryRevisionFloors())
          .slots['$personId/${identity.deviceId}'] ??
      0;
  @override
  Future<void> rememberSlotRevision(String personId, int revision) =>
      _store.raiseRecoveryRevisionFloors({
        '$personId/${identity.deviceId}': revision,
      });

  @override
  Future<void> publishDeviceName() => _ref
      .read(familyControllerProvider.notifier)
      .publishDeviceNameWithinLock();

  @override
  Future<void> reconcileProtectionBeforePublish() async {
    await publishDeviceName();
    await _ref
        .read(familyControllerProvider.notifier)
        .reconcileProtectedPeopleWithinLock();
  }

  RegistryAnchor get _anchor => RegistryAnchor(
    deviceId: identity.deviceId,
    signingKey: keys.publicKeys.signing,
  );

  @override
  Future<FamilyDoc> common() async => (await familySnapshot(_ref)).doc;

  @override
  Future<void> mergeCommon(FamilyDoc remote, {required String fromNode}) => _ref
      .read(familyControllerProvider.notifier)
      .mergeCommonWithinLock(remote, fromNode: fromNode);

  @override
  Future<DeviceRegistry> registry() async =>
      await _store.readRegistry(anchor: _anchor) ??
      DeviceRegistry.empty(identity.listId);

  @override
  Future<void> saveRegistry(DeviceRegistry registry) =>
      _store.saveRegistry(registry);

  @override
  Future<Future<bool> Function()> captureRegistryRevision() =>
      _store.captureRegistryRevision();

  @override
  Future<SlotSet> slots() => _store.readSlots();

  static ProjectionChange _changeOf(bool preservesProjection) =>
      preservesProjection
      ? ProjectionChange.resealed
      : ProjectionChange.contents;

  /// Purging what belonged to somebody deleted from the family withdraws
  /// nothing about the others. Any other purge is a loss of access.
  ProjectionChange _purgeOf(Set<String> people) {
    final doc = _ref.read(familyControllerProvider).value?.doc;
    return people.every(
          (person) =>
              doc?.record(Collections.recipients, person)?.isDeleted == true,
        )
        ? ProjectionChange.contents
        : ProjectionChange.access;
  }

  @override
  Future<void> saveSlots(SlotSet slots, {bool preservesProjection = false}) {
    _onProjectionChange?.call(_changeOf(preservesProjection));
    return _store.saveSlots(slots);
  }

  @override
  Future<SurpriseKeyring> readKeyring() =>
      _ref.read(deviceKeysStoreProvider).readKeyring(identity.listId);

  @override
  Future<SurpriseKeyring> updateKeyring(
    SurpriseKeyring Function(SurpriseKeyring current) update,
  ) => _ref
      .read(deviceKeysStoreProvider)
      .updateKeyring(
        identity.listId,
        update,
        onChange: _onProjectionChange == null
            ? null
            : ({required removedPeople}) =>
                  _onProjectionChange(_purgeOf(removedPeople)),
      );

  @override
  Future<FamilyDoc?> readScope(String personId) => _store.readScope(personId);

  @override
  Future<String?> protectedScopeRevision() => _store.readSyncRevision();

  @override
  Future<void> saveScope(
    String personId,
    FamilyDoc scope, {
    bool preservesProjection = false,
  }) async {
    final onChange = _onProjectionChange;
    if (onChange != null) {
      final current = await _store.readScope(personId);
      if (current?.canonicalJson() == scope.canonicalJson()) return;
      onChange(_changeOf(preservesProjection));
    }
    await _store.saveScope(personId, scope);
  }

  @override
  Future<void> deleteScope(String personId) => _store.deleteScope(
    personId,
    beforeDelete: _onProjectionChange == null
        ? null
        : () => _onProjectionChange(_purgeOf({personId})),
  );

  @override
  void noteRevoked() => noteSyncProjectionRevoked(_ref, identity);

  @override
  Future<V2SyncState> readState() async =>
      V2SyncState.fromJson(await _store.readSyncV2State());

  @override
  Future<void> saveState(V2SyncState state) =>
      _store.saveSyncV2State(state.toJson());

  @override
  Future<CommonKeyState?> readCommonKeys() async {
    final raw = await _store.readCommonKeys();
    return raw == null ? null : CommonKeyState.fromJson(raw);
  }

  @override
  Future<void> saveCommonKeys(CommonKeyState state) =>
      _store.saveCommonKeys(state.toJson());

  @override
  Future<bool> commonKeysMarked() => _store.commonKeysMarked();

  @override
  Future<void> markCommonKeys() => _store.markCommonKeys();

  @override
  Future<PersonView> migrationPersonView(FamilyDoc doc) => _ref
      .read(familyControllerProvider.notifier)
      .migrationPersonViewWithinLock(doc);

  @override
  Future<bool> hasPendingMigrationUndo() => _ref
      .read(familyControllerProvider.notifier)
      .hasPendingMigrationUndoWithinLock();

  @override
  Future<void> mergeFullCommon(
    FamilyDoc doc, {
    required FamilyDoc authenticatedRemote,
    required String fromNode,
  }) => _ref
      .read(familyControllerProvider.notifier)
      .mergeCommonWithinLock(
        doc,
        authenticatedRemote: authenticatedRemote,
        fromNode: fromNode,
      );

  @override
  Future<bool> installFullCommon(
    FamilyDoc doc, {
    required FamilyDoc replacing,
    required FamilyDoc authenticatedRemote,
    required String fromNode,
    required Future<void> Function() beforeInstall,
  }) => _ref
      .read(familyControllerProvider.notifier)
      .installMigratedCommonWithinLock(
        doc,
        replacing: replacing,
        authenticatedRemote: authenticatedRemote,
        fromNode: fromNode,
        beforeInstall: beforeInstall,
      );

  @override
  Future<SurpriseMigrationJournal> readMigrationJournal() =>
      _store.readSurpriseMigrationJournal(identity);

  @override
  Future<void> updateMigrationJournal(
    void Function(SurpriseMigrationJournal) edit,
  ) => _store.updateSurpriseMigrationJournal(identity, edit);

  @override
  Future<Map<String, ({FamilyDoc? scope, FamilyDoc? overflow})>>
  readMigrationScopes() => _store.readLegacyMigrationScopes();

  @override
  Future<void> clearConfirmedMigrationOverflow(
    String person,
    FamilyDoc original,
  ) async {
    await _store.clearConfirmedMigrationOverflow(person, original);
    if (_ref.mounted) _ref.invalidate(pendingProtectedGiftsProvider);
  }

  @override
  Future<int> commonFormatFloor() => _store.readCommonFormatFloor();

  @override
  Future<void> raiseCommonFormatFloor(int format) async {
    final switching =
        format == kCommonEnvelopeV4Version &&
        format > await commonFormatFloor();
    if (switching) {
      // The RG 4 view of this phone replaces the projection when it is ready.
      _onProjectionChange?.call(ProjectionChange.contents);
      _ref.read(familyControllerProvider.notifier).noteCommonV4Rules();
      _ref.invalidate(ownHiddenOfDeviceProvider);
    }
    try {
      await _store.raiseCommonFormatFloor(format);
    } on Object {
      // With the rules of RG 4 over the older format no view would ever be
      // ready, and the lists would stay as they were until a restart.
      if (switching && _ref.mounted) {
        _ref.read(familyControllerProvider.notifier).dropCommonV4Rules();
        _ref.invalidate(ownHiddenOfDeviceProvider);
      }
      rethrow;
    }
    if (switching && _ref.mounted) _ref.invalidate(personViewProvider);
  }

  @override
  Future<CommonKeyMode?> commonKeyMode() => _store.readCommonKeyMode();

  @override
  Future<void> saveCommonKeyMode(CommonKeyMode mode) =>
      _store.saveCommonKeyMode(mode);

  @override
  Future<List<RetainedCommon>> readRetainedCommons() async {
    final raw = await _store.readRetainedCommons();
    if (raw == null) return const [];
    if (raw is! List) {
      throw const CommonStateException('índice de comunes retenidos dañado');
    }
    return [for (final item in raw) RetainedCommon.fromJson(item)];
  }

  @override
  Future<void> saveRetainedCommons(List<RetainedCommon> retained) =>
      _store.saveRetainedCommons([for (final r in retained) r.toJson()]);

  @override
  Future<Uint8List?> readRetainedBytes(String hash) =>
      _store.readRetainedBytes(hash);

  @override
  Future<void> saveRetainedBytes(String hash, Uint8List bytes) =>
      _store.saveRetainedBytes(hash, bytes);

  @override
  Future<void> deleteRetainedBytes(String hash) =>
      _store.deleteRetainedBytes(hash);
}
