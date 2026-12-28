import 'dart:typed_data';

import '../../../core/sync/device_registry.dart';
import '../../../core/sync/envelope.dart';
import '../../../core/sync/family_doc.dart';
import '../../../core/sync/hlc.dart';
import '../../../core/sync/pairing_v2.dart';
import '../../../core/sync/person_view.dart';
import '../../../core/sync/protected_doc.dart';
import '../../family/application/delivery_batch.dart';
import '../../family/data/family_store.dart';
import '../../family/data/storage.dart';
import '../../family/domain/occasion_edition.dart' show EditionKey;
import '../application/pending_queue.dart';
import '../application/vault_service.dart';
import '../application/web_common.dart' show webCommonFloor;
import '../application/web_sync_engine.dart';
import 'web_device_keys_store.dart';

/// No filesystem or ordinary secret-store persistence. Each save becomes one
/// encrypted queue action (all indirect field writes included).
class WebFamilyStore extends FamilyStore {
  WebFamilyStore(this.vault, this.engine, {this.onSaved})
    : super(
        secrets: _DeniedSecrets(),
        files: _DeniedFiles(),
        deviceKeys: WebDeviceKeysStore(vault),
      );
  final VaultService vault;
  final WebSyncEngine engine;
  final void Function()? onSaved;
  FamilyDoc? _displayed;

  /// The newest **public** stamp this web has seen (ADR 0010): the saved
  /// common and its public queue. The private scopes keep their own maxima
  /// in the engine ([WebSyncEngine.scopeStamp]).
  Hlc? _latest;
  void _remember(Hlc? stamp) {
    if (stamp != null && (_latest == null || stamp > _latest!)) _latest = stamp;
  }

  @override
  Hlc? latestStoredStamp(FamilyDoc doc) {
    _remember(engine.publicStamp);
    return _latest;
  }

  /// Newest stamp of the private scope of [personId], kept apart from
  /// [latestStoredStamp] (the public clock).
  Hlc? latestScopeStamp(String personId) => engine.scopeStamp(personId);

  /// Whether the screen shows the fixed «Sorpresas» block of this web's own
  /// person from the start (ADR 0010, decision 5), independently of any
  /// secret, key or content.
  bool get showsOwnSurprisesBlock => engine.showsOwnSurprisesBlock;

  /// Authoritative [PersonView] for the web UI once in RG 4 (ADR 0011).
  /// Null before RG 4 or before the first snapshot is opened.
  PersonView? get personView => engine.personView;

  /// Whether this web session is operating in RG 4.
  bool get isCommonV4 => engine.isCommonV4;

  /// Whether the user has explicitly accepted the RG 4 privacy notice on this
  /// web (required before announcing `commonFormat: 4`).
  bool get rg4PrivacyNoticeAccepted => engine.rg4PrivacyNoticeAccepted;

  /// Whether the RG 4 privacy notice still needs acceptance before announcing
  /// capability 4 (independent of surprises).
  bool get rg4PrivacyNoticeRequired => engine.rg4PrivacyNoticeRequired;

  /// Persists explicit acceptance of the RG 4 privacy notice.
  Future<void> acceptRg4PrivacyNotice() => engine.acceptRg4PrivacyNotice();

  FamilyDoc _requireCandidate() =>
      engine.candidate ?? (throw StateError('No coherent web snapshot'));

  Future<Object?> writeDeliveryBatch(DeliveryBatch batch) async {
    final access = await engine.writeDeliveryBatch(batch);
    if (batch.written.isNotEmpty) onSaved?.call();
    return access;
  }

  Future<void> writeEditionBudget(EditionKey edition, int? cents) async {
    if (await engine.writeDeliveryBudget(edition, cents)) onSaved?.call();
  }

  FamilyIdentity get identity => FamilyIdentity(
    listId: engine.listId,
    node: vault.opened.header.deviceId,
    deviceName: '',
    paired: true,
    selfRecipientId: engine.ownPersonId,
  );
  @override
  Future<StoredFamily?> load() async {
    if (engine.candidate == null ||
        (engine.isCommonV4 && engine.familyAccess != WebFamilyAccess.open)) {
      return null;
    }
    final List<PendingEntry> entries;
    try {
      entries = await engine.queue.entries();
    } on StateError {
      if (engine.candidate == null) return null;
      rethrow;
    }
    // Locking the session clears the candidate while the queue read waits.
    final doc = engine.candidate;
    if (doc == null ||
        (engine.isCommonV4 && engine.familyAccess != WebFamilyAccess.open)) {
      return null;
    }
    // Only the public actions of the queue before RG 4, or admitted visible
    // RG 4 entries after cutover: never leak hidden foreign timestamps.
    _latest = null;
    for (final entry in entries) {
      if ((engine.isCommonV4 && entry.commonV4 && !entry.setAside) ||
          (!engine.isCommonV4 &&
              entry.kind == PendingKind.publicChange &&
              entry.inboxPerson == null)) {
        _remember(entry.delta.maxStamp);
      }
    }
    _remember(engine.publicStamp);
    _displayed = doc;
    return StoredFamily(
      identity: identity,
      key: FamilyKey.fromBase64Url(vault.opened.data['familyKey'] as String),
      doc: doc,
    );
  }

  @override
  FamilyDoc savedDoc(FamilyDoc requested) => _requireCandidate();
  @override
  bool get durableGiftDeletes => true;
  @override
  bool get supportsRecovery => false;
  @override
  bool get rebuildClockFromStoredStamp => true;
  @override
  Future<int> readCommonFormatFloor() async =>
      webCommonFloor(vault.opened.data);
  @override
  Set<String>? get openedSecretPeople =>
      engine.secrets.isOpen ? engine.secrets.openedPeople : null;
  @override
  Set<String> get writableSecretPeople => engine.writableSecretPeople;
  @override
  Set<String> get pendingSecretGiftIds => engine.pendingSecretGiftIds;
  @override
  Set<String> get screenExtraHiddenPeople => engine.screenHiddenPeople;
  @override
  Future<void> assertWritable() async {
    // Web writes are gated by the open vault and checked again by the engine
    // when persisted. Mobile transfer and restore flags do not exist here.
    vault.opened;
    if (engine.isCommonV4 && engine.familyAccess != WebFamilyAccess.open) {
      throw const WebOperationException('restrictedDocument');
    }
  }

  @override
  Future<void> saveGiftDeleteIntent(
    FamilyDoc before,
    FamilyDoc after,
    String id,
    Duration window,
  ) async {
    await engine.save(
      before,
      after,
      undoGiftId: id,
      publishAfter: engine.now().add(window),
    );
    _remember(engine.publicStamp);
    _displayed = engine.candidate;
    onSaved?.call();
  }

  @override
  Future<bool> undoGiftDeleteIntent(String id) async {
    final undone = await engine.undoGiftDelete(id);
    _displayed = engine.candidate;
    if (undone) onSaved?.call();
    return undone;
  }

  @override
  Future<FamilyDoc> cascadeDoc(FamilyDoc displayed) async {
    if (engine.isCommonV4) {
      return engine.cascadeDocRg4();
    }
    // Read deltas first: sync persists its confirmed snapshot before acking
    // them. Reading the snapshot first could miss a delta acked in between.
    final entries = await engine.queue.entries();
    var doc = await engine.savedCommon();
    final blocked = await engine.queue.blockedPeople();
    for (final entry in entries) {
      // A provisional tombstone must not hide a gift's references from a
      // cascade. Its independent undo intent remains durable and cancellable.
      if (entry.undoGiftId == null &&
          !entry.setAside &&
          webEntryAllowed(doc, entry, blocked)) {
        doc = doc.merge(entry.delta);
      }
    }
    return doc;
  }

  @override
  Future<void> saveCascadeDoc(FamilyDoc before, FamilyDoc after) async {
    await engine.saveCascade(before, after);
    _remember(engine.publicStamp);
    _displayed = engine.candidate;
    onSaved?.call();
  }

  @override
  void requireMobileOperation(String operation) =>
      throw WebOperationException(operation);
  @override
  Future<void> saveDoc(FamilyDoc doc) async {
    await engine.save(_displayed ?? _requireCandidate(), doc);
    _remember(engine.publicStamp);
    _displayed = engine.candidate;
    onSaved?.call();
  }

  @override
  Future<void> saveFamily(StoredFamily family) async =>
      throw const WebOperationException('replaceFamily');
  @override
  Future<void> saveIdentity(FamilyIdentity identity) async {
    if (identity.toJson().toString() != this.identity.toJson().toString()) {
      throw const WebOperationException('changeIdentity');
    }
  }

  @override
  Future<void> clear() async =>
      throw const WebOperationException('leaveFamily');
  @override
  Future<void> saveSelfRecipient(String? recipientId) async {
    if (recipientId != identity.selfRecipientId) {
      throw const WebOperationException('changePerson');
    }
  }

  @override
  Future<String?> readSelfRecipient() async => identity.selfRecipientId;
  @override
  Future<SyncIdentityV2?> readSyncV2() async => SyncIdentityV2(
    listId: engine.listId,
    deviceId: identity.node,
    syncId: vault.opened.header.syncId,
  );
  @override
  Future<Object?> readSyncV2State() async => {
    'version': engine.version,
    'created': true,
  };
  @override
  Future<Object?> readLegacyV1() async => null;
  @override
  Future<Object?> readPendingV2() async => null;
  @override
  Future<RegistryView?> readDevicePersonView(FamilyDoc doc) async =>
      engine.isCommonV4 ? engine.secrets.view : engine.view;

  @override
  Future<DeviceRegistry?> readRegistry({RegistryAnchor? anchor}) async =>
      DeviceRegistry.fromLocalStoreJson(
        vault.opened.data['registryLocal'],
        anchor: anchor,
      );
  @override
  Future<SlotSet> readSlots() async => SlotSet.empty;
  @override
  Future<List<Map<String, Object?>>> readOrphans() async => [];
  @override
  Future<String?> orphanScope() async => null;
}

class _DeniedSecrets implements SecretStore {
  Never _deny() => throw const WebOperationException('restrictedStorage');
  @override
  Future<String?> read(String key) async => _deny();
  @override
  Future<void> write(String key, String value) async => _deny();
  @override
  Future<void> delete(String key) async => _deny();
}

class _DeniedFiles implements FileStore {
  Never _deny() => throw const WebOperationException('restrictedStorage');
  @override
  Future<Uint8List?> read(String name) async => _deny();
  @override
  Future<void> writeAtomic(String name, Uint8List bytes) async => _deny();
  @override
  Future<void> delete(String name) async => _deny();
}
