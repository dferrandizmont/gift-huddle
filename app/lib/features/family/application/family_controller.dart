import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show kIsWeb, mapEquals, setEquals;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../core/device/device_name.dart' show isLegacyDeviceName;
import '../../../core/motion/animated_rows.dart' show recentlyDeletedProvider;
import '../../../core/sync/envelope.dart';
import '../../../core/sync/device_registry.dart';
import '../../../core/sync/access_policy.dart';
import '../../../core/sync/access_policy.dart' as protection_policy;
import '../../../core/sync/common_envelope_v4.dart' show CommonKeyMode;
import '../../../core/sync/device_keys.dart';
import '../../../core/sync/device_names.dart';
import '../../../core/sync/protected_doc.dart';
import '../../../core/sync/protected_doc.dart' as protection_model;
import '../../../core/sync/protected_envelope.dart';
import '../../../core/sync/family_doc.dart';
import '../../../core/sync/hlc.dart';
import '../../../core/sync/model.dart';
import '../../../core/sync/person_view.dart';
import '../../../core/sync/wish.dart';
import '../../../core/sync/wish_author.dart';
import '../../../core/sync/wish_boundary.dart';
import '../../../core/sync/wish_plan.dart';
import '../../../core/sync/pairing_v2.dart'
    show SyncIdentityV2, keepProtocolV2, kSyncProtocolV2, syncProtocolOf;
import '../../review/application/review_providers.dart';
import '../../settings/application/installation_erase.dart'
    show ConfirmedEraseIncomplete;
import '../data/family_store.dart';
import '../data/device_keys_store.dart';
import '../data/gift_delete_store.dart';
import '../data/recovery_store.dart';
import '../../sync/application/app_sync_v2_local.dart'
    show v2FamilyLockProvider;
import '../../sync/application/family_device_review.dart';
import '../../sync/application/migration_v2.dart' show PendingV2;
import '../../sync/application/recovery_providers.dart'
    show
        recoverySupportedProvider,
        resumeRecoveryBeforeFamily,
        requireNoPendingRestore;
import '../../sync/application/sync_controller.dart'
    show localRegistryReadProvider, syncControllerProvider, syncServiceRevoked;
import '../../sync/data/sync_config.dart' show syncV2TransportProvider;
import '../../sync/data/sync_transport_v2.dart'
    show SyncV2Transport, V2ServerTime, kV2MaxSlotsPerWriter;
import '../../sync/application/sync_v2_engine.dart'
    show V2RevokedException, V2SyncState;
import '../../web_device/application/web_pending_work.dart'
    show webPendingWorkProvider;
import '../domain/delete_impact.dart';
import '../domain/family_errors.dart';
import '../domain/occasion_edition.dart' show EditionKey;
import 'authorized_projection_task.dart';
import 'delivery_batch.dart';
import 'occasion_names.dart';
import 'remote_change.dart';
import 'self_person_change.dart';

export 'self_person_change.dart';
export '../domain/delete_impact.dart' show DeleteImpactChanged;
export '../domain/family_errors.dart'
    show GiftWriteResult, GiverPersonNeedsPublicAdd;

part 'person_protection.dart';
part 'mobile_delivery_service.dart';

const _uuid = Uuid();

/// Signals a failed background deletion without exposing gift details.
final giftDeleteFailureProvider = NotifierProvider<GiftDeleteFailure, int>(
  GiftDeleteFailure.new,
);

class GiftDeleteFailure extends Notifier<int> {
  @override
  int build() => 0;

  void report() => state++;
}

/// The current deletion must be resolved before publishing the gifts.
class GiftDeletionPendingException implements Exception {
  const GiftDeletionPendingException();
}

/// Los errores de datos locales se resuelven al cambiar el guardado, las
/// claves o el registro. Los proveedores vuelven a leer al invalidarse. Un
/// «Borrar todo» sin terminar espera a que alguien pida reintentar.
Duration? familyRetry(int retryCount, Object error) {
  if (error is FamilyStoreException ||
      error is ConfirmedEraseIncomplete ||
      error is RegistryException ||
      error is DeviceKeysStoreException ||
      retryCount >= 3) {
    return null;
  }
  return Duration(milliseconds: 200 * (1 << retryCount));
}

/// Estado de la familia en este móvil.
class FamilyState {
  /// Crea el estado de una familia.
  FamilyState({
    required this.doc,
    required this.identity,
    this.hiddenGiftIds = const <String>{},
    this.protectionRevision = 0,
    this.otherDevicePeople = const <String>{},
    Object? authorizationRevision,
    this.protectedGiftTombstones = const {},
    bool authorized = false,
    this.plansByWish = const <String, List<WishPlan>>{},
    Set<String> planGiftIds = const <String>{},
    FamilyView? projectedView,
  }) : authorizationRevision = authorizationRevision ?? Object(),
       _authorized = authorized,
       _planGiftIds = planGiftIds.isEmpty
           ? const {}
           : Set.unmodifiable(planGiftIds),
       _projectedView = authorized ? projectedView : null;

  /// Primer arranque: todavía no hay familia.
  FamilyState.noFamily()
    : doc = FamilyDoc.empty(''),
      _projectedView = _emptyView,
      _planGiftIds = const {},
      hiddenGiftIds = const <String>{},
      protectionRevision = 0,
      authorizationRevision = Object(),
      protectedGiftTombstones = const {},
      otherDevicePeople = const <String>{},
      plansByWish = const <String, List<WishPlan>>{},
      _authorized = false,
      identity = null;

  static final FamilyView _emptyView = FamilyView.fromDoc(FamilyDoc.empty(''));

  /// El documento.
  final FamilyDoc doc;
  final bool _authorized;
  final FamilyView? _projectedView;
  final Set<String> _planGiftIds;

  late final Map<String, PolicyState> commonPolicies = Map.unmodifiable(
    publishedPolicies(doc),
  );

  /// Los planes vivos de los deseos que este móvil puede ver, por id de deseo
  /// (ADR 0010). Vacío en los móviles de la propia persona.
  final Map<String, List<WishPlan>> plansByWish;

  static FamilyDoc _safeStateDoc(
    FamilyDoc doc, {
    Map<String, PolicyState>? policies,
  }) {
    // Solo se ocultan las personas cuya política publicada dice «ocultar»
    // (también un registro roto o una lápida): tras desactivar la protección
    // sus regalos vuelven a verse (revisión de seguridad, lote 6, 3).
    final protected = {
      for (final e in (policies ?? publishedPolicies(doc)).entries)
        if (e.value.hideOwnGifts) e.key,
    };
    if (protected.isEmpty) return doc;
    return FamilyDoc(
      listId: doc.listId,
      collections: {
        ...doc.collections,
        Collections.gifts: {
          for (final e
              in doc.collections[Collections.gifts]?.entries ??
                  const <MapEntry<String, SyncRecord>>[])
            if (!protected.contains(e.value['recipientId'])) e.key: e.value,
        },
      },
    );
  }

  /// El documento visto como listas tipadas: sin lo borrado ni las personas
  /// y quien regala archivados, de todos los años.
  late final FamilyView view =
      _projectedView ??
      FamilyView.fromDoc(
        _authorized ? doc : _safeStateDoc(doc, policies: commonPolicies),
        hiddenGiftIds: hiddenGiftIds,
        plansByWish: plansByWish,
        planGiftIds: _planGiftIds,
      );

  /// Identidad de este móvil, o `null` si todavía no hay familia.
  final FamilyIdentity? identity;

  /// Si ya hay una familia en este móvil.
  bool get hasFamily => identity != null;

  /// Si hay otro móvil emparejado.
  bool get paired => identity?.paired ?? false;

  /// Id de la lista, o `null` si no hay familia.
  String? get listId => identity?.listId;

  /// De qué móvil de la familia es dueña la persona [recipientId], o `null`
  /// si de ninguno. A una persona con móvil no se la puede archivar ni
  /// eliminar (ni en la pantalla ni en el controlador).
  ///
  /// - **Este móvil:** es «Yo» (`identity.selfRecipientId`, ADR 0004).
  /// - **Otro dispositivo de la familia:** [otherDevicePeople].
  DevicePersonOwner? devicePersonOwner(String recipientId) {
    if (identity?.selfRecipientId == recipientId) {
      return DevicePersonOwner.thisDevice;
    }
    if (otherDevicePeople.contains(recipientId)) {
      return DevicePersonOwner.otherDevice;
    }
    return null;
  }

  /// Si la persona [recipientId] es dueña de un móvil de la familia: el
  /// único predicado que deciden la pantalla de gestionar personas y el
  /// controlador para no archivarla ni eliminarla.
  bool isDevicePerson(String recipientId) =>
      devicePersonOwner(recipientId) != null;

  /// Las personas dueñas de los **otros** móviles conectados de la familia.
  final Set<String> otherDevicePeople;

  /// Si el documento tiene algún registro (borrado o no).
  bool get hasData =>
      doc.collections.values.any((records) => records.isNotEmpty);

  /// Regalos que el usuario acaba de borrar y esperan a que caduque el aviso
  /// con «Deshacer»: ya no se ven, pero su lápida aún no está escrita (el
  /// contenido sigue en [doc], en memoria).
  final Set<String> hiddenGiftIds;

  /// Local protected writes and self-person changes need an upload even
  /// when the common is unchanged.
  final int protectionRevision;

  /// Identifies the state for which authorization was read.
  final Object authorizationRevision;

  /// Local deletions committed without changing authorization, by scope.
  final Map<String, FamilyDoc> protectedGiftTombstones;

  /// El documento con todo, también lo archivado (para gestionar archivados).
  FamilyView get fullView => view.withArchived;

  /// Copia con otro documento, identidad o regalos a la espera de borrarse.
  FamilyState copyWith({
    FamilyDoc? doc,
    FamilyIdentity? identity,
    Set<String>? hiddenGiftIds,
    int? protectionRevision,
    Set<String>? otherDevicePeople,
  }) => _copyWith(
    doc: doc,
    identity: identity,
    hiddenGiftIds: hiddenGiftIds,
    protectionRevision: protectionRevision,
    otherDevicePeople: otherDevicePeople,
    // Un borrado provisional solo cambia qué regalos se pintan.
    authorizationRevision:
        hiddenGiftIds != null &&
            doc == null &&
            identity == null &&
            protectionRevision == null &&
            otherDevicePeople == null
        ? authorizationRevision
        : null,
  );

  // Only common-only writes and display metadata can keep the same inputs.
  FamilyState _withPublicChanges({
    FamilyDoc? doc,
    Set<String>? hiddenGiftIds,
    Set<String>? otherDevicePeople,
  }) {
    final sameAuthorization =
        doc == null ||
        (doc.listId == this.doc.listId &&
            syncProtocolOf(doc) == syncProtocolOf(this.doc) &&
            (mapEquals(
                  doc.collections[Collections.recipients],
                  this.doc.collections[Collections.recipients],
                ) ||
                setEquals(livePeopleOf(doc), livePeopleOf(this.doc))) &&
            (mapEquals(
                  doc.collections[Collections.policies],
                  this.doc.collections[Collections.policies],
                ) ||
                mapEquals(publishedPolicies(doc), commonPolicies)));
    return _copyWith(
      doc: doc,
      hiddenGiftIds: hiddenGiftIds,
      otherDevicePeople: otherDevicePeople,
      authorizationRevision: sameAuthorization ? authorizationRevision : null,
    );
  }

  FamilyState _copyWith({
    FamilyDoc? doc,
    FamilyIdentity? identity,
    Set<String>? hiddenGiftIds,
    int? protectionRevision,
    Set<String>? otherDevicePeople,
    Object? authorizationRevision,
    Map<String, FamilyDoc>? protectedGiftTombstones,
  }) => FamilyState(
    doc: doc ?? this.doc,
    identity: identity ?? this.identity,
    hiddenGiftIds: hiddenGiftIds ?? this.hiddenGiftIds,
    protectionRevision: protectionRevision ?? this.protectionRevision,
    otherDevicePeople: otherDevicePeople ?? this.otherDevicePeople,
    authorizationRevision: authorizationRevision,
    protectedGiftTombstones:
        protectedGiftTombstones ??
        (authorizationRevision == this.authorizationRevision
            ? this.protectedGiftTombstones
            : const {}),
    authorized: _authorized,
    plansByWish: plansByWish,
    planGiftIds: _planGiftIds,
  );
}

/// Lo que devuelve unirse a una familia.
class JoinResult {
  /// Crea el resultado.
  const JoinResult({required this.peerName, required this.replacedFamily});

  /// Nombre del móvil que mostró el QR.
  final String peerName;

  /// Si se sustituyó otra familia.
  final bool replacedFamily;
}

/// Controlador de la familia: guarda, edita y mezcla el documento.
///
/// Todas las operaciones de escritura van una detrás de otra y guardan en
/// disco antes de cambiar el estado.
class FamilyController extends AsyncNotifier<FamilyState> {
  HlcClock? _clock;
  FamilyKey? _key;
  Future<void> _tail = Future<void>.value();
  final _localWrites = <Object, Future<void>>{};
  bool _generationReloadPending = false;
  bool _recipientPurgePending = false;

  FamilyStore get _store => ref.read(familyStoreProvider);
  Ref get _protectionRef => ref;
  set _protectionState(AsyncValue<FamilyState> value) => state = value;

  @override
  Future<FamilyState> build() async {
    _dropPending();
    ref.onDispose(_dropPending);
    final supportsRecovery = ref.read(recoverySupportedProvider);
    if (supportsRecovery) {
      try {
        await resumeRecoveryBeforeFamily(ref);
      } on GiftDeleteJournalUnavailable {
        // An interrupted local renewal keeps the source active until its
        // journal and the destination journal can both be read.
      }
    }
    final writable = await _canMaintainStorage();
    if (writable) await _store.recoverProtectionOperation();
    final stored = await _store.load();
    _recipientPurgePending = false;
    if (stored == null) {
      _clock = null;
      _key = null;
      return FamilyState.noFamily();
    }
    _adopt(stored.identity, stored.key, stored.doc);
    await _usesCommonV4();
    if (supportsRecovery) {
      final recoveryFloor = (await _store.readRecoveryRevisionFloors()).hlc;
      if (recoveryFloor != null && recoveryFloor > _clock!.last) {
        _clock = _makeEditClock(
          node: stored.identity.node,
          last: recoveryFloor,
        );
      }
    }
    // Las lápidas de versiones anteriores conservaban el contenido de lo
    // borrado: se vuelven a borrar con el reloj de ahora (así el vaciado gana
    // por marca, también en los móviles antiguos) y se guarda el resultado.
    var doc = stored.doc.tombstonePlansForDeletedRecipients();
    final dirty = doc.tombstonesWithContent();
    for (final (collection, id) in dirty) {
      doc = doc.delete(_clock!, collection, id);
    }
    if (_store.supportsSecretScopes) {
      doc = doc.tombstoneWishesForDeletedRecipients();
    }
    if (!identical(doc, stored.doc) && writable) {
      await _store.saveDoc(doc);
      doc = _store.savedDoc(doc);
    }
    // Recovery and pairing may need this snapshot while holding the v2 lock.
    // The next locked write can replay cleanup from the saved tombstones.
    _recipientPurgePending =
        _store.supportsSecretScopes && _hasDeletedRecipients(doc);
    if (writable) {
      await _restorePendingDeletes(stored.identity, doc, reopened: true);
    }
    return FamilyState(
      doc: doc,
      identity: stored.identity,
      otherDevicePeople: await _readOtherActiveDevicePeople(doc),
    );
  }

  bool _hasDeletedRecipients(FamilyDoc doc) =>
      doc.collections[Collections.recipients]?.values.any(
        (record) => record.isDeleted,
      ) ??
      false;

  Future<bool> _canMaintainStorage() async {
    if (!ref.read(recoverySupportedProvider)) return true;
    final restoring = await ref.read(recoveryStoreProvider).readRestore();
    return !await _store.isTransferred() &&
        (restoring == null || restoring.phase == RecoveryPhase.active);
  }

  // The common is already durable and visible. Retry failed cleanup under
  // the family lock before another write. Startup can replay it from disk.
  Future<void> _purgeRecipientScopes(FamilyDoc doc) async {
    if (!_store.supportsSecretScopes || !_hasDeletedRecipients(doc)) {
      _recipientPurgePending = false;
      return;
    }
    _recipientPurgePending = true;
    if (!await _canMaintainStorage()) return;
    await _store.purgeDeletedRecipientScopes(doc);
    _recipientPurgePending = false;
  }

  Future<void> _resumeRecipientPurge() async {
    if (!_recipientPurgePending) return;
    final doc = state.value?.doc;
    if (doc != null) await _purgeRecipientScopes(doc);
  }

  Future<Set<String>> _readOtherActiveDevicePeople(FamilyDoc doc) async {
    try {
      return otherActiveDevicePeople(
        await _store.readDevicePersonView(doc),
        excludingDevice: (await _store.readSyncV2())?.deviceId,
      );
    } on RegistryException {
      // Display metadata only: archiving and deleting verify it afresh
      // (_refuseDevicePerson), so a mixed identity cannot block the family.
      return const {};
    } on FamilyStoreException {
      return const {};
    } on DeviceKeysStoreException {
      return const {};
    }
  }

  /// La clave de la familia, o `null` si no hay familia. Nunca va en el
  /// estado.
  FamilyKey? get familyKey {
    _store.requireMobileOperation('familyKeyExport');
    return _key;
  }

  // The web keeps its own upload clock, next to its engine.
  SyncV2Transport? get _editTimeTransport =>
      kIsWeb || _store.rebuildClockFromStoredStamp
      ? null
      : ref.read(syncV2TransportProvider);

  DateTime _editTime() {
    final wall = clock.now();
    final reference = _editTimeTransport?.serviceStampTime;
    return reference != null && wall.difference(reference) > kMaxHlcDrift
        ? reference
        : wall;
  }

  DateTime _scopeEditTime() => _editTimeTransport?.hasServiceClock == true
      ? _editTime()
      : DateTime.now();

  HlcClock _makeEditClock({required String node, Hlc? last}) =>
      HlcClock(node: node, last: last, physicalNow: _editTime);

  void _adopt(FamilyIdentity identity, FamilyKey key, FamilyDoc doc) {
    _key = key;
    _clock = _makeEditClock(
      node: identity.node,
      last: _store.latestStoredStamp(doc),
    );
  }

  /// Ejecuta [action] cuando acaben las escrituras anteriores.
  Future<T> _serial<T>(
    Future<T> Function() action, {
    bool recoverGeneration = true,
  }) {
    final result = _tail.then((_) async {
      if (recoverGeneration && _generationReloadPending) {
        await _reloadStoredCandidate();
      }
      return action();
    });
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  // Public-only edits can normally run during sync. If a previous command
  // left cleanup pending, release the write queue before taking the v2 lock.
  Future<T> _serialCommonWrite<T>(Future<T> Function() action) =>
      _trackLocalWrite(() => _serialCommonWriteNow(action));

  /// Anota ante la web («Actualizar» no recarga con una escritura local en
  /// curso) que esta escritura empieza ya, antes de esperar al candado de
  /// sincronización o a las escrituras anteriores, y hasta que acabe o falle.
  /// Fuera de la web, sin efecto.
  Future<T> _trackLocalWrite<T>(Future<T> Function() action) async {
    if (_editsPausedForRemoval) throw StateError('group removal in progress');
    final work = ref.read(webPendingWorkProvider);
    final token = work.beginWrite();
    final done = Completer<void>();
    _localWrites[done] = done.future;
    try {
      return await action();
    } finally {
      work.endWrite(token);
      _localWrites.remove(done);
      done.complete();
    }
  }

  bool _editsPausedForRemoval = false;

  /// Keep the checked copy stable until the removal decision is on disk.
  void pauseEditsForRemoval(bool paused) => _editsPausedForRemoval = paused;

  /// Completes when every edit already asked for has reached the disk, also the
  /// ones that wait for the family lock. Before closing the family.
  Future<void> settleWrites() async {
    while (true) {
      final tail = _tail;
      await Future.wait([tail, ..._localWrites.values]);
      if (identical(tail, _tail) && _localWrites.isEmpty) return;
    }
  }

  Future<T> _serialCommonWriteNow<T>(Future<T> Function() action) async {
    await _current();
    final result = await _serial<({T value})?>(() async {
      if (_recipientPurgePending) return null;
      return (value: await action());
    });
    if (result == null) return _protectionSerial(action);
    return result.value;
  }

  Future<FamilyState> _current() async => state.value ?? await future;

  Future<T> _changeFamily<T>(Future<T> Function() action) =>
      _trackLocalWrite(() => _changeFamilyNow(action));

  Future<T> _changeFamilyNow<T>(Future<T> Function() action) =>
      _serial(_current).then(
        (_) => ref
            .read(v2FamilyLockProvider)
            .runSoon(
              () => _serial(() async {
                await requireNoPendingRestore(ref);
                return action();
              }),
            ),
      );

  /// Adopts the stored candidate and its latest logical clock in edit order.
  Future<void> reloadStoredCandidate() =>
      _serial(_reloadStoredCandidate, recoverGeneration: false);

  /// Sync already holds the v2 lock. Keep edits queued from the source
  /// snapshot through activation and reload, including a partially failed
  /// activation that has already switched the active pointer.
  Future<void> switchStoredGenerationWithinLock(
    Future<void> Function() activate,
  ) => _serial(() async {
    if (_editsPausedForRemoval) throw StateError('group removal in progress');
    if (_pendingDeletesDirty) {
      await _savePendingDeletes((await _requireFamily()).identity!);
    }
    try {
      await activate();
    } finally {
      // load() may have accepted the new activation before reading its doc.
      // Keep the queue from writing until the active candidate is in memory.
      _generationReloadPending = true;
      await _reloadStoredCandidate();
    }
  });

  Future<void> _reloadStoredCandidate() async {
    if (!ref.mounted) return;
    final current = await _current();
    if (!ref.mounted) return;
    final stored = await _store.load();
    if (!ref.mounted) return;
    if (stored == null) {
      if (_generationReloadPending) {
        throw const FamilyStoreException('falta la familia de la generación');
      }
      return;
    }
    _key = stored.key;
    final max = _store.latestStoredStamp(stored.doc);
    if (_store.rebuildClockFromStoredStamp) {
      _clock = _makeEditClock(node: stored.identity.node, last: max);
    } else if (_clock == null ||
        current.identity?.node != stored.identity.node) {
      _clock = _makeEditClock(node: stored.identity.node);
    }
    if (max != null && max > _clock!.last) _clock!.receive(max);
    final otherPeople = await _readOtherActiveDevicePeople(stored.doc);
    if (!ref.mounted) return;
    await _usesCommonV4();
    if (!ref.mounted) return;
    if (current.identity?.node != stored.identity.node ||
        current.identity?.listId != stored.identity.listId) {
      _dropPending();
      await _restorePendingDeletes(stored.identity, stored.doc);
    } else if (_generationReloadPending) {
      _personViews = PersonViewCache();
    }
    if (!ref.mounted) return;
    state = AsyncData(
      current.copyWith(
        doc: stored.doc,
        identity: stored.identity,
        otherDevicePeople: otherPeople,
      ),
    );
    _generationReloadPending = false;
  }

  // ------------------------------------------------------------- familia

  /// Crea una familia nueva: lista, clave y nodo propios.
  ///
  /// Lanza [FamilyAlreadyExistsException] si ya hay una con datos.
  Future<void> createFamily({required String deviceName}) =>
      _changeFamily(() async {
        final current = await _current();
        if (current.hasFamily && current.hasData) {
          throw const FamilyAlreadyExistsException();
        }
        final key = await FamilyKey.generate();
        final identity = FamilyIdentity(
          listId: _uuid.v4(),
          node: HlcClock.newNode(),
          deviceName: deviceName.trim(),
        );
        final doc = FamilyDoc.empty(identity.listId);
        await _saveNewLocalFamily(identity, key, doc);
        _dropPending();
        _adopt(identity, key, doc);
        state = AsyncData(FamilyState(doc: doc, identity: identity));
      });

  /// Crea una familia nueva con todo lo del primer uso ya dentro: personas,
  /// quien regala y ocasiones.
  ///
  /// Se guarda y se publica de una vez: el estado pasa de «sin familia» a la
  /// familia completa sin pasos intermedios. Si se fuera creando y rellenando
  /// por partes, la app saldría del primer uso (la ruta reacciona en cuanto
  /// hay familia) y enseñaría Personas a medio rellenar mientras acaban de
  /// guardarse las demás escrituras.
  ///
  /// Lanza [FamilyAlreadyExistsException] si ya hay una con datos.
  Future<void> createFamilyWith({
    required String deviceName,
    List<Recipient> recipients = const [],
    List<Giver> givers = const [],
    List<Occasion> occasions = const [],
    required String region,
    Set<OccasionKind>? kinds,
  }) => _changeFamily(() async {
    final current = await _current();
    if (current.hasFamily && current.hasData) {
      throw const FamilyAlreadyExistsException();
    }
    final key = await FamilyKey.generate();
    final identity = FamilyIdentity(
      listId: _uuid.v4(),
      node: HlcClock.newNode(),
      deviceName: deviceName.trim(),
    );
    final clock = _makeEditClock(node: identity.node);
    var doc = FamilyDoc.empty(identity.listId);
    for (final recipient in recipients) {
      doc = _withRecipient(doc, clock, recipient);
    }
    for (final giver in givers) {
      doc = _writeChanged(
        doc,
        clock,
        Collections.givers,
        giver.id,
        giver.toFields(),
      );
    }
    for (final occasion in occasions) {
      doc = _writeChanged(
        doc,
        clock,
        Collections.occasions,
        occasion.id,
        occasion.toFields(),
      );
    }
    doc = _withSeedOccasions(doc, clock, region, kinds);
    await _saveNewLocalFamily(identity, key, doc);
    _dropPending();
    _adopt(identity, key, doc);
    state = AsyncData(FamilyState(doc: doc, identity: identity));
  });

  Future<void> _saveNewLocalFamily(
    FamilyIdentity identity,
    FamilyKey key,
    FamilyDoc doc,
  ) async {
    if (newFamiliesStartInCommonV4 && _store.supportsSecretScopes) {
      // Set the floor and local key mode before publishing the new family.
      await _store.saveCommonKeyMode(CommonKeyMode.simple);
      await _store.raiseCommonFormatFloor(kCommonEnvelopeV4Version);
      _commonV4ForDeleteNotices = true;
    }
    await _store.saveFamily(
      StoredFamily(identity: identity, key: key, doc: doc),
    );
  }

  /// Une este móvil a la familia de un QR de la versión 1 ya interpretado.
  /// La app ya no entra así (ADR 0012); lo usan las pruebas para preparar
  /// las familias v1 que todavía hay que saber migrar.
  ///
  /// Nunca sustituye: si hay otra familia con datos, lanza
  /// [FamilyConflictException]; lo mismo si la lista es la misma pero la clave
  /// del QR es otra. Si lista y clave coinciden, solo se marca emparejado.
  ///
  /// Un móvil que ya está en v2 no entra nunca por un QR o una invitación de
  /// v1: lanza [V1PairingOnV2Exception] sin tocar nada
  /// (revisión de la fase 2b, hallazgo 13).
  @visibleForTesting
  Future<JoinResult> joinFamily({
    required PairingPayload payload,
    String deviceName = '',
  }) => _changeFamily(() async {
    final current = await _current();
    final existing = current.identity;
    if (existing != null &&
        (syncProtocolOf(current.doc) == kSyncProtocolV2 ||
            await _store.readSyncV2() != null)) {
      throw const V1PairingOnV2Exception();
    }
    // Misma lista y misma clave: es el mismo grupo, solo se marca emparejado.
    // Misma lista con otra clave se trata como otra familia.
    if (existing != null &&
        existing.listId == payload.listId &&
        _key == payload.key) {
      final identity = existing.copyWith(
        peerName: payload.deviceName,
        paired: true,
      );
      await _store.saveFamily(
        StoredFamily(identity: identity, key: payload.key, doc: current.doc),
      );
      _adopt(identity, payload.key, current.doc);
      state = AsyncData(current.copyWith(identity: identity));
      return JoinResult(peerName: payload.deviceName, replacedFamily: false);
    }
    if (existing != null && current.hasData) {
      throw FamilyConflictException(existingListId: existing.listId);
    }
    final identity = FamilyIdentity(
      listId: payload.listId,
      node: HlcClock.newNode(),
      deviceName: deviceName.trim(),
      peerName: payload.deviceName,
      paired: true,
    );
    final doc = FamilyDoc.empty(identity.listId);
    await _store.installLegacyFamily(
      StoredFamily(identity: identity, key: payload.key, doc: doc),
    );
    _commonV4ForDeleteNotices = false;
    _dropPending();
    _adopt(identity, payload.key, doc);
    state = AsyncData(FamilyState(doc: doc, identity: identity));
    return JoinResult(peerName: payload.deviceName, replacedFamily: false);
  });

  /// Completa la instalación pendiente en un solo turno, desde la captura
  /// del documento hasta el guardado de la identidad v2.
  Future<bool> finishPendingV2({
    required Future<void> Function() rotatePairingCredential,
  }) => _serial(() async {
    final store = _store;
    final raw = await store.readPendingV2();
    if (raw == null) return false;
    final pending = PendingV2.fromJson(raw);
    final fam = await _current();
    final identity = fam.identity;
    if (pending == null ||
        identity == null ||
        (!pending.reset && syncProtocolOf(fam.doc) != kSyncProtocolV2)) {
      if (pending != null && pending.pairing) {
        // Un invitado que se cortó antes del documento (B7): se deshace lo que
        // escribió y se abandona la credencial, que el anfitrión ya registró
        // (si no, volver a emparejar daría `credential_exists`). Queda un
        // dispositivo fantasma que el anfitrión tiene que quitar.
        await store.discardPairingInstall();
        await rotatePairingCredential();
      }
      await store.savePendingV2(null);
      return true;
    }
    final keysStore = ref.read(deviceKeysStoreProvider);
    final keys = await keysStore.read() ?? await keysStore.create();
    Future<DeviceRegistry> own() async =>
        DeviceRegistry.empty(identity.listId).withRecord(
          await DeviceRecord.create(
            keys: keys,
            listId: identity.listId,
            deviceId: identity.node,
            personId: identity.selfRecipientId,
          ),
        );
    var doc = fam.doc;
    if (pending.reset) {
      // 1.0.6: sin nadie más, este móvil vuelve a ver lo suyo. Antes se quitan
      // del común de la generación nueva los regalos para su persona que la
      // protección aún no había pasado al bloque secreto (nunca se pintaron
      // aquí). Este común no sube a la lista de la familia: es otra generación.
      final previous = await store.readRegistry();
      // La ficha más reciente de este móvil (un cambio de persona pendiente).
      DeviceRecord? previousSelf;
      for (final r in previous?.records ?? const <DeviceRecord>[]) {
        if (r.deviceId == identity.node &&
            (previousSelf == null || r.seq > previousSelf.seq)) {
          previousSelf = r;
        }
      }
      final people = [
        identity.selfRecipientId,
        previousSelf?.personId,
        ...identity.formerSelf,
        // Las de todas las fichas de este móvil, como la capa de pantalla con
        // un cambio pendiente (revisión de seguridad, B4).
        for (final r in previous?.records ?? const <DeviceRecord>[])
          if (r.deviceId == identity.node) r.personId,
      ];
      doc = purgeOwnGiftsOnLeaving(
        doc,
        node: identity.node,
        people: people,
        // La misma regla que la capa de pantalla: dos dispositivos de la misma
        // persona, sin nadie más, no se ocultaban nada y no se purga.
        hadCompany: ownGiftsWereHidden(
          registry: previous,
          me: identity.node,
          people: people,
          paired: identity.paired,
        ),
      );
      await store.disableRemoteSync();
      await store.savePendingInviteAcknowledgement(null);
      await store.setRecoveryRemovalPending(false);
      // Nada de la generación anterior: ni sus fichas, ni sus slots, ni sus
      // claves de sorpresa, ni lo que recordaba del servidor. Los ámbitos
      // locales se quedan y se vuelven a sellar con las claves nuevas.
      await store.saveRegistry(await own());
      await store.saveSyncV2State(const V2SyncState().toJson());
      await store.saveSlots(SlotSet.empty);
      await keysStore.saveKeyring(identity.listId, SurpriseKeyring.empty);
    } else if (await store.readRegistry() == null) {
      await store.saveRegistry(await own());
    }
    await _installV2(
      fam,
      listId: identity.listId,
      node: identity.node,
      key: pending.key,
      doc: doc,
    );
    if (pending.reset) await _markUnpaired();
    if (pending.commonMode case final mode?) {
      await store.saveCommonKeyMode(mode);
    }
    // Un invitado que entró tras el corte (B7) nace con la marca: antes de la
    // identidad, para que ninguna vuelta abra nunca un formato 1.
    if (pending.commonFormat > 1) {
      await store.raiseCommonFormatFloor(pending.commonFormat);
    }
    if (pending.inviteId case final inviteId?) {
      await store.savePendingInviteAcknowledgement({
        'syncId': pending.syncId,
        'inviteId': inviteId,
      });
    }
    await store.saveSyncV2(
      SyncIdentityV2(
        listId: identity.listId,
        deviceId: identity.node,
        syncId: pending.syncId,
        migratedFromV1: pending.fromV1,
      ),
    );
    await store.savePendingV2(null);
    return true;
  });

  /// Pasa esta familia a v2 (ADR 0004) o la instala desde un emparejamiento
  /// v2: guarda [doc] y la clave de la familia [key] con la identidad de
  /// lista [listId] y nodo [node]. Si ya había una familia de la misma lista
  /// con ese nodo conserva su nombre y su «Yo»; [doc] ya trae fusionado lo
  /// que había (`migrateToV2` o `mergeLocalV1IntoV2`).
  Future<void> installV2({
    required String listId,
    required String node,
    required FamilyKey key,
    required FamilyDoc doc,
    String deviceName = '',
    String? peerName,
    bool paired = false,
    bool setSelfRecipient = false,
    String? selfRecipientId,
  }) => _serial(() async {
    await _installV2(
      await _current(),
      listId: listId,
      node: node,
      key: key,
      doc: doc,
      deviceName: deviceName,
      peerName: peerName,
      paired: paired,
      setSelfRecipient: setSelfRecipient,
      selfRecipientId: selfRecipientId,
    );
  });

  Future<void> _installV2(
    FamilyState current, {
    required String listId,
    required String node,
    required FamilyKey key,
    required FamilyDoc doc,
    String deviceName = '',
    String? peerName,
    bool paired = false,
    bool setSelfRecipient = false,
    String? selfRecipientId,
  }) async {
    await requireNoPendingRestore(ref);
    final existing = current.identity;
    final same =
        existing != null && existing.listId == listId && existing.node == node;
    var identity = same
        ? existing.copyWith(
            peerName: peerName,
            paired: paired || existing.paired,
            // El nombre que la persona envió al unirse gana al anterior.
            deviceName: deviceName.trim().isEmpty ? null : deviceName.trim(),
          )
        : FamilyIdentity(
            listId: listId,
            node: node,
            deviceName: deviceName.trim(),
            peerName: peerName,
            paired: paired,
          );
    // Al unirse a una invitación 1.0.6, «Este móvil es de» es la persona que
    // eligió quien invita (la de la ficha firmada), también si es nadie.
    if (setSelfRecipient) {
      identity = identity.withSelfRecipient(selfRecipientId);
    }
    final reconciled = reconcileGiverCopies(
      doc,
      _makeEditClock(node: node, last: doc.maxStamp),
    );
    await _store.saveFamily(
      StoredFamily(identity: identity, key: key, doc: reconciled),
    );
    // El almacén de claves recuerda la persona: nunca guarda las de sus
    // propias sorpresas (M7).
    if (setSelfRecipient) await _store.saveSelfRecipient(selfRecipientId);
    if (same) {
      _personViews = PersonViewCache();
    } else {
      _dropPending();
    }
    _adopt(identity, key, reconciled);
    state = AsyncData(FamilyState(doc: reconciled, identity: identity));
  }

  /// Marca esta familia como emparejada con otro móvil y guarda cómo se llama.
  ///
  /// Lo usa quien invita al aprobar una invitación: desde ese momento el otro
  /// móvil tiene la clave, aunque todavía no haya subido nada. [peerName] es
  /// el nombre que escribió el otro móvil; vacío no cambia el que había.
  Future<void> markPaired({String? peerName}) => _serial(() async {
    final current = await _current();
    final identity = current.identity;
    if (identity == null) {
      return;
    }
    final name = peerName?.trim() ?? '';
    final next = identity.copyWith(
      peerName: name.isEmpty ? null : name,
      paired: true,
    );
    if (next.paired == identity.paired && next.peerName == identity.peerName) {
      return;
    }
    await _store.saveIdentity(next);
    state = AsyncData(current.copyWith(identity: next));
  });

  /// Marca esta familia como sin otros móviles: tras salir de ella o al
  /// estrenar una generación v2 (un `syncId` nuevo), hasta volver a
  /// conectar otro móvil.
  Future<void> markUnpaired() => _serial(_markUnpaired);

  Future<void> _markUnpaired() async {
    final current = await _current();
    final identity = current.identity;
    if (identity == null || (!identity.paired && identity.formerSelf.isEmpty)) {
      _personViews = PersonViewCache();
      return;
    }
    // Una generación sin nadie: ni emparejado ni personas de antes que
    // ocultar (1.0.6; ya se purgaron).
    final fullHistory =
        await _store.readCommonFormatFloor() == kCommonEnvelopeV4Version
        ? {...identity.formerSelf, ?identity.selfRecipientId}
        : const <String>{};
    final next = identity.copyWith(paired: false).withFormerSelf(fullHistory);
    await _store.saveIdentity(next);
    _personViews = PersonViewCache();
    state = AsyncData(current.copyWith(identity: next));
  }

  /// Cambia el nombre con que este móvil se presenta a los demás. Vacío no
  /// hace nada.
  Future<void> setDeviceName(String name) => _serialCommonWrite(() async {
    final current = await _current();
    final identity = current.identity;
    final clean = name.trim();
    if (identity == null || clean.isEmpty || clean == identity.deviceName) {
      return;
    }
    final next = identity.copyWith(deviceName: clean);
    await _store.saveIdentity(next);
    final doc = await _store.readSyncV2() == null
        ? current.doc
        : withDeviceName(current.doc, _clock!, next.node, clean);
    if (!identical(doc, current.doc)) await _store.saveDoc(doc);
    state = AsyncData(current.copyWith(identity: next, doc: doc));
  });

  /// Publish missing names for existing installations on their next v2 cycle.
  /// Caller holds the family lock before publishing a v2 snapshot.
  Future<void> publishDeviceNameWithinLock() => _serial(() async {
    final current = await _requireFamily();
    final identity = current.identity!;
    final name = identity.deviceName.trim();
    if (name.isEmpty ||
        isLegacyDeviceName(name) ||
        deviceNameIn(current.doc, identity.node) == name ||
        current.doc
                .record(Collections.meta, 'device:${identity.node}')
                ?.isDeleted ==
            true) {
      return;
    }
    // Startup sync may have captured an older document while loading the
    // family. Add the name to the saved common so pending edits survive.
    final saved = (await _store.load())?.doc ?? current.doc;
    final latest = _store.latestStoredStamp(saved);
    if (latest != null && latest > _clock!.last) _clock!.receive(latest);
    final doc = withDeviceName(saved, _clock!, identity.node, name);
    if (!identical(doc, saved)) await _store.saveDoc(doc);
    if (!current.doc.sameContents(doc)) {
      state = AsyncData(current._withPublicChanges(doc: doc));
    }
  });

  /// Dice de quién es este móvil («Yo», ADR 0004): [recipientId] es el id
  /// estable de una persona de la familia, o `null` para quitarla.
  ///
  /// En RG 4 aplica la misma elección fija que [changeSelfPerson].
  /// En RG 1/2 cambia solo la identidad local y purga las claves propias.
  Future<void> setSelfRecipient(String? recipientId) async {
    final result = await withRecoveredSelfPersonChange(
      () => _serial(() async {
        final current = await _current();
        final identity = current.identity;
        if (identity == null) return ChangeSelfPersonResult.unchanged;
        if (await _selfPersonRules() == IdentityRules.common4) {
          _store.requireMobileOperation('changePerson');
          return _chooseCommon4Person(current, identity, recipientId);
        }
        if (recipientId == null
            ? identity.selfRecipientId == null
            : _isGone(current.doc, Collections.recipients, recipientId)) {
          return ChangeSelfPersonResult.unchanged;
        }
        await _store.saveSelfRecipient(recipientId);
        state = AsyncData(
          current.copyWith(identity: identity.withSelfRecipient(recipientId)),
        );
        return ChangeSelfPersonResult.localOnly;
      }),
    );
    if (result == ChangeSelfPersonResult.accepted) _syncSelfPerson();
  }

  /// Cambia «Yo» y los permisos v2. Vive aquí porque este controlador posee
  /// la identidad local en memoria; toma primero el cerrojo v2 y después su
  /// cola habitual, como sincronización. No necesita conexión para guardar.
  /// La interfaz debe usar este método en lugar de [setSelfRecipient].
  Future<ChangeSelfPersonResult> changeSelfPerson(String? personId) async {
    final result = await withRecoveredSelfPersonChange(
      () => _serial(() async {
        _store.requireMobileOperation('changePerson');
        final current = await _current();
        final identity = current.identity;
        if (identity == null) return ChangeSelfPersonResult.unchanged;
        final rules = await _selfPersonRules();
        if (rules == IdentityRules.common4) {
          return _chooseCommon4Person(current, identity, personId);
        }
        if (personId != null && !livePeopleOf(current.doc).contains(personId)) {
          return ChangeSelfPersonResult.unchanged;
        }
        final v2 = await _store.readSyncV2();
        if (v2 == null) {
          if (identity.selfRecipientId == personId) {
            return ChangeSelfPersonResult.unchanged;
          }
          // 1.0.6: emparejado, la persona de antes sigue oculta aquí (en
          // v1 nadie aprueba el cambio): un regalo público tardío para
          // ella no vuelve a verse.
          var base = identity;
          final old = identity.selfRecipientId;
          if (old != null && identity.paired) {
            base = identity.withFormerSelf({...identity.formerSelf, old});
            await _store.saveIdentity(base);
          }
          await _store.saveSelfRecipient(personId);
          state = AsyncData(
            current.copyWith(identity: base.withSelfRecipient(personId)),
          );
          return ChangeSelfPersonResult.localOnly;
        }
        final keys = (await ref.read(deviceKeysStoreProvider).read())!;
        final anchor = RegistryAnchor(
          deviceId: v2.deviceId,
          signingKey: keys.publicKeys.signing,
        );
        final registry = (await _store.readRegistry(anchor: anchor))!;
        final view = await registry.viewFor(
          me: v2.deviceId,
          mySigningKey: keys.publicKeys.signing,
          livePeople: livePeopleOf(current.doc),
          rules: rules,
        );
        // Choque 6 (1.0.6): un móvil solo no tiene a nadie que apruebe su
        // ficha nueva. Si su ficha nunca ha salido de este móvil (sin lista
        // en el servidor, ni sincronización ni recuperación), se sustituye
        // por una primera ficha con la persona nueva: vale sin aprobación y
        // nadie puede tener la anterior para hacerla ambigua.
        if (await _ownRecordNeverLeft(view, identity)) {
          if (view.myPerson == personId && view.selfApproved) {
            await _assignSelfLocally(current, identity, personId);
            return ChangeSelfPersonResult.unchanged;
          }
          final fresh = await DeviceRegistry.empty(v2.listId).withRecord(
            await DeviceRecord.create(
              keys: keys,
              listId: v2.listId,
              deviceId: v2.deviceId,
              personId: personId,
            ),
          );
          await _store.prepareSelfPersonChange(
            personId: personId,
            registry: fresh,
            orphans: const [],
            replaceRegistry: true,
          );
          await _finishSelfPersonChange();
          return ChangeSelfPersonResult.localOnly;
        }
        // 1.0.6: hasta que otro apruebe la ficha nueva, la persona de antes
        // sigue oculta aquí (y se purga si este móvil se queda solo). Va en
        // la misma intención que el cambio.
        final old = identity.selfRecipientId ?? view.myPerson;
        final change = await _changePersonRecord(
          registry,
          view,
          keys,
          personId,
        );
        if (!change.rotates) {
          state = AsyncData(current.copyWith(identity: identity));
          return ChangeSelfPersonResult.unchanged;
        }
        // Until somebody approves the new record this phone opens nothing,
        // and the writer of a slot can be removed in the meantime.
        final ctx = await _protectionContext(current.doc);
        for (final person in ctx?.slots.people ?? const <String>{}) {
          if (person == personId) continue;
          await _keepOpenSlots(ctx!, current.doc.listId, person);
        }
        await _store.prepareSelfPersonChange(
          personId: personId,
          registry: change.registry,
          formerSelf: old != null && old != personId ? old : null,
          orphans: [
            for (final d in change.orphans)
              DeviceReviewItem(
                deviceId: d.deviceId,
                personId: d.personId,
                reason: DeviceReviewReason.orphan,
                recordDigest: d.recordDigest,
                recordChanged:
                    (registry.recordByDigest(d.recordDigest)?.seq ?? 1) > 1,
              ).toJson(),
          ],
        );
        await _finishSelfPersonChange();
        return ChangeSelfPersonResult.pendingApproval;
      }),
    );
    if (result == ChangeSelfPersonResult.accepted) _syncSelfPerson();
    return result;
  }

  Future<IdentityRules> _selfPersonRules() async =>
      identityRulesForCommonFormat(await _store.readCommonFormatFloor());

  bool _isLocalSelfPerson(FamilyDoc doc, FamilyIdentity identity) =>
      !identity.paired &&
      !identity.inheritedSharedList &&
      syncProtocolOf(doc) != kSyncProtocolV2;

  Future<VerifiedRegistry?> _common4Registry(
    FamilyDoc doc,
    LocalRegistryRead read,
  ) async {
    final snapshot = read.snapshot;
    if (snapshot == null || snapshot.view.rules == IdentityRules.common4) {
      return snapshot;
    }
    final view = await snapshot.registry.viewFor(
      me: snapshot.view.me,
      mySigningKey: snapshot.keys.publicKeys.signing,
      livePeople: livePeopleOf(doc),
      rules: IdentityRules.common4,
    );
    return (registry: snapshot.registry, view: view, keys: snapshot.keys);
  }

  Future<bool> _canAssignCommon4Person(
    RegistryView view,
    FamilyIdentity identity,
  ) async =>
      view.self.kind == DeviceKind.mobile &&
      view.selfApproved &&
      !view.revokedByOthers &&
      (!identity.inheritedSharedList ||
          (!await syncServiceRevoked(ref, inheritedSharedList: true) &&
              (view.admittedByActiveMobile || view.alone)));

  /// La elección disponible y si la persona de este móvil RG 4 está fijada.
  Future<({bool canChoose, bool fixed})> readSelfPersonSelection({
    LocalRegistryRead? registryRead,
  }) async {
    final current = await _current();
    final identity = current.identity;
    if (identity == null || !_store.supportsSecretScopes) {
      return (canChoose: false, fixed: false);
    }
    final rules = await _selfPersonRules();
    final local = _isLocalSelfPerson(current.doc, identity);
    if (rules == IdentityRules.legacy) {
      return (
        canChoose:
            local &&
            identity.selfRecipientId == null &&
            await _store.readSyncV2() == null,
        fixed: false,
      );
    }
    final read = registryRead ?? await _store.readLocalRegistry(current.doc);
    final registry = await _common4Registry(current.doc, read);
    if (registry != null) {
      final view = registry.view;
      final canAssign = await _canAssignCommon4Person(view, identity);
      return (
        // Without its former person, a name opens nothing here: it has to be
        // connected again.
        canChoose:
            canAssign &&
            view.self.personId == null &&
            (!identity.inheritedSharedList ||
                view.admittedByActiveMobile ||
                identity.formerSelf.isNotEmpty),
        fixed:
            (!identity.inheritedSharedList || canAssign) &&
            view.self.personId != null,
      );
    }
    return (
      canChoose:
          !read.hasV2Identity && local && identity.selfRecipientId == null,
      fixed: !identity.inheritedSharedList && identity.selfRecipientId != null,
    );
  }

  Future<ChangeSelfPersonResult> _chooseCommon4Person(
    FamilyState current,
    FamilyIdentity identity,
    String? personId,
  ) async {
    final snapshot = await _requireSelfPersonAuthority(current, identity);
    final assigned = _assignedSelfPerson(identity, snapshot);
    if (assigned != null && assigned != personId) {
      throw const SelfPersonFixedException();
    }
    if (personId != assigned && !livePeopleOf(current.doc).contains(personId)) {
      return ChangeSelfPersonResult.unchanged;
    }
    if (personId != assigned || identity.selfRecipientId != personId) {
      await _saveSelfPersonChoice(
        identity,
        snapshot,
        personId,
        changed: personId != assigned,
      );
    }
    return personId == assigned
        ? ChangeSelfPersonResult.unchanged
        : ChangeSelfPersonResult.accepted;
  }

  Future<VerifiedRegistry?> _requireSelfPersonAuthority(
    FamilyState current,
    FamilyIdentity identity,
  ) async {
    final read = await _store.readLocalRegistry(current.doc);
    final snapshot = await _common4Registry(current.doc, read);
    final view = snapshot?.view;
    if (view == null
        ? read.hasV2Identity || !_isLocalSelfPerson(current.doc, identity)
        : !await _canAssignCommon4Person(view, identity)) {
      throw const SelfPersonFixedException();
    }
    return snapshot;
  }

  String? _assignedSelfPerson(
    FamilyIdentity identity,
    VerifiedRegistry? snapshot,
  ) =>
      snapshot == null ? identity.selfRecipientId : snapshot.view.self.personId;

  Future<void> _saveSelfPersonChoice(
    FamilyIdentity identity,
    VerifiedRegistry? snapshot,
    String? personId, {
    required bool changed,
    FamilyDoc? commonChange,
  }) async {
    final registry = snapshot == null || !changed
        ? snapshot?.registry
        : (await _changePersonRecord(
            snapshot.registry,
            snapshot.view,
            snapshot.keys,
            personId,
          )).registry;
    final view = snapshot?.view;
    final history = {
      if (identity.selfRecipientId != personId) ?identity.selfRecipientId,
      if (view != null)
        for (final record in view.registry.records)
          if (record.deviceId == view.me &&
              record.kind == view.self.kind &&
              record.digest != view.self.recordDigest &&
              constantTimeEquals(record.keys.signing, view.self.signingKey))
            ?record.personId,
    }..removeAll(identity.formerSelf);
    await _store.prepareSelfPersonChange(
      personId: personId,
      registry: registry,
      orphans: const [],
      formerPeople: history,
      commonChange: commonChange,
    );
    await _finishSelfPersonChange();
  }

  Future<RegistryChange> _changePersonRecord(
    DeviceRegistry registry,
    RegistryView view,
    DeviceKeys keys,
    String? personId,
  ) async {
    try {
      return await changePerson(
        registry: registry,
        view: view,
        myKeys: keys,
        personId: personId,
      );
    } on RegistryException catch (error) {
      if (error.message == 'este móvil ya no puede cambiar de persona') {
        throw const SelfPersonSequenceExhaustedException();
      }
      rethrow;
    }
  }

  void _syncSelfPerson() {
    if (!ref.mounted) return;
    // Sync already observes this controller. Trigger it through the container
    // so the first choice does not add a dependency in the opposite direction.
    final container = ref.container;
    if (container.read(syncControllerProvider.exists) &&
        container.read(syncControllerProvider).active) {
      unawaited(container.read(syncControllerProvider.notifier).syncNow());
    }
  }

  // La identidad local con [personId] cuando la ficha ya lo dice.
  Future<void> _assignSelfLocally(
    FamilyState current,
    FamilyIdentity identity,
    String? personId,
  ) async {
    if (identity.selfRecipientId == personId) return;
    await _store.saveSelfRecipient(personId);
    state = AsyncData(
      current.copyWith(identity: identity.withSelfRecipient(personId)),
    );
  }

  // Si la ficha de este móvil nunca ha salido de él: no hay otro
  // dispositivo en el registro, no se ha emparejado, no hay lista en el
  // servidor y ni la sincronización ni la recuperación están puestas.
  Future<bool> _ownRecordNeverLeft(
    RegistryView view,
    FamilyIdentity identity,
  ) async {
    if (!view.alone || identity.paired) return false;
    // La creación de la lista pudo entrar aunque se perdiera la respuesta:
    // su intención se guarda antes de enviarla (createSent).
    final sync = V2SyncState.fromJson(await _store.readSyncV2State());
    if (sync.created || sync.createSent) return false;
    if (await _store.remoteSyncEnabled()) return false;
    if (await _store.recoveryConfigured()) return false;
    return true;
  }

  /// «¿Quién eres?» (1.0.6), antes de invitar a otro dispositivo: este
  /// móvil es de [personId] ([changeSelfPerson]; en un móvil solo cuya ficha
  /// no ha salido de él, sin aprobación).
  Future<ChangeSelfPersonResult> answerWhoAreYou(String personId) =>
      changeSelfPerson(personId);

  /// Crea y asigna una persona protegida con una sola intención recuperable.
  Future<String> createSelfPerson(String name) => _createSelfPerson(name);

  Future<String> _createSelfPerson(String name, {int? colorIndex}) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) throw ArgumentError.value(name, 'name');
    final id = await withRecoveredSelfPersonChange(
      () => _serial(() async {
        _store.requireMobileOperation('changePerson');
        final current = await _requireFamily();
        final identity = current.identity!;
        if (await _selfPersonRules() == IdentityRules.legacy &&
            (!_isLocalSelfPerson(current.doc, identity) ||
                await _store.readSyncV2() != null)) {
          throw const SelfPersonFixedException();
        }
        final snapshot = await _requireSelfPersonAuthority(current, identity);
        if (_assignedSelfPerson(identity, snapshot) != null) {
          throw const SelfPersonFixedException();
        }
        final id = _uuid.v4();
        final person = Recipient(
          id: id,
          name: trimmed,
          colorIndex: colorIndex ?? current.fullView.recipients.length,
          archived: false,
          inReparto: true,
        );
        final created = _withRecipient(
          FamilyDoc.empty(identity.listId),
          _clock!,
          person,
        );
        await _saveSelfPersonChoice(
          identity,
          snapshot,
          id,
          changed: true,
          commonChange: _transitionCommonV4(created, id, activate: true),
        );
        return id;
      }),
    );
    _syncSelfPerson();
    return id;
  }

  /// Crea y elige a [name]. En RG 1/2 también admite [noGifts] para «Nadie»,
  /// la persona que regala sin recibir. Devuelve su id y el resultado.
  Future<(String, ChangeSelfPersonResult)> answerWhoAreYouNew(
    String name, {
    bool noGifts = false,
    int? colorIndex,
  }) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) throw ArgumentError.value(name, 'name');
    final family = await future;
    if (await _selfPersonRules() == IdentityRules.common4) {
      if (noGifts) throw const SelfPersonFixedException();
      final id = await _createSelfPerson(trimmed, colorIndex: colorIndex);
      return (id, ChangeSelfPersonResult.accepted);
    }
    final id = _uuid.v4();
    await upsertRecipient(
      Recipient(
        id: id,
        name: trimmed,
        colorIndex: colorIndex ?? family.fullView.recipients.length,
        archived: false,
        noGifts: noGifts,
        inReparto: !noGifts,
      ),
    );
    return (id, await answerWhoAreYou(id));
  }

  /// Recupera un cambio de «Yo» bajo el cerrojo v2 y la cola de escrituras,
  /// actualiza también la identidad en memoria y relee sus vistas derivadas.
  /// Ejecuta después [transaction] sin soltar el cerrojo: la carga local y
  /// la siguiente operación no pueden intercalarse con otro cambio de «Yo».
  /// [transaction] puede usar la cola de escrituras, pero no tomar el cerrojo.
  Future<T> withRecoveredSelfPersonChange<T>(
    Future<T> Function() transaction,
  ) async {
    await _current();
    return ref.read(v2FamilyLockProvider).run(() async {
      await _serial(_finishSelfPersonChange);
      return transaction();
    });
  }

  // Solo dentro de la cola de escrituras y del cerrojo v2.
  Future<void> _finishSelfPersonChange() async {
    final current = await _current();
    // Un fallo puede haber persistido parte del cambio: refrescar también
    // entonces. Si no había intención, las vistas en carga siguen su curso.
    bool? finished;
    FamilyDoc? common;
    try {
      finished = await _store.finishSelfPersonChange(
        onCommonChange: (doc) => common = doc,
      );
    } finally {
      if (finished != false) {
        final identity = current.identity;
        if (identity != null) {
          final person = await _store.readSelfRecipient();
          final former = await _store.readFormerSelf();
          final doc = common ?? current.doc;
          if (common != null) {
            final latest = _store.latestStoredStamp(doc);
            if (latest != null && latest > _clock!.last) {
              _clock!.receive(latest);
            }
          }
          if (finished == true ||
              identity.selfRecipientId != person ||
              former.length != identity.formerSelf.length ||
              !former.containsAll(identity.formerSelf)) {
            state = AsyncData(
              current.copyWith(
                doc: doc,
                identity: identity
                    .withSelfRecipient(person)
                    .withFormerSelf(former),
                protectionRevision:
                    current.protectionRevision + (finished == true ? 1 : 0),
              ),
            );
          }
        }
        // Estas vistas observan FamilyController. Invalidarlas por el
        // contenedor evita declarar una dependencia circular desde su Ref.
        ref.container.invalidate(localRegistryReadProvider);
        ref.container.invalidate(rememberedOrphansProvider);
      }
    }
  }

  /// Borra todo lo guardado en este móvil y vuelve al estado sin familia.
  ///
  /// Para salir de un guardado que no se puede leer y para «Borrar todo» de
  /// Ajustes. Los regalos que esperaban su «Deshacer» se olvidan: ya no hay
  /// documento en el que escribir su lápida.
  Future<void> resetLocalData() => _serial(() async {
    final identity = state.value?.identity;
    await _store.clear();
    _dropPending();
    _clock = null;
    _key = null;
    _generationReloadPending = false;
    _recipientPurgePending = false;
    state = AsyncData(FamilyState.noFamily());
    if (_store.supportsSecretScopes && identity != null) {
      await _giftDeleteStore.clear(identity);
    }
  }, recoverGeneration: false);

  /// «Borrar todo» quitó sus datos pero no pudo terminar: suelta lo que queda
  /// en memoria, sin tocar el guardado.
  void forgetErasedFamily() {
    _dropPending();
    _clock = null;
    _key = null;
    _generationReloadPending = false;
    _recipientPurgePending = false;
    state = AsyncData(FamilyState.noFamily());
  }

  /// Mezcla un documento recibido de otro móvil y guarda el resultado.
  ///
  /// Lanza [ImportClockDriftException] si el reloj del otro móvil va más de
  /// un día adelantado, y [NoFamilyException] si todavía no hay familia.
  Future<ImportSummary> mergeRemote(
    FamilyDoc remote, {
    required String fromNode,
  }) async {
    await _current();
    return ref
        .read(v2FamilyLockProvider)
        .run(() => mergeRemoteWithinLock(remote, fromNode: fromNode));
  }

  /// La sincronización automática v1 adquiere el candado de la familia.
  Future<void> mergeCommon(FamilyDoc remote, {required String fromNode}) async {
    await _current();
    await ref
        .read(v2FamilyLockProvider)
        .run(() => mergeCommonWithinLock(remote, fromNode: fromNode));
  }

  /// La importación firmada ya tiene el candado y muestra un resumen.
  Future<ImportSummary> mergeRemoteWithinLock(
    FamilyDoc remote, {
    required String fromNode,
  }) async => (await _mergeRemoteWithinLock(
    remote,
    fromNode: fromNode,
    summarize: true,
  ))!;

  /// El ciclo automático v2 ya tiene el candado de la familia.
  Future<void> mergeCommonWithinLock(
    FamilyDoc remote, {
    required String fromNode,
    FamilyDoc? authenticatedRemote,
  }) async {
    await _mergeRemoteWithinLock(
      remote,
      fromNode: fromNode,
      summarize: false,
      authenticatedRemote: authenticatedRemote,
    );
  }

  Future<PersonView> migrationPersonViewWithinLock(FamilyDoc doc) async =>
      _personView(doc, applyPending: true, rules: await _selfPersonRules());

  Future<bool> hasPendingMigrationUndoWithinLock() => _serial(() async {
    final identity = (await _requireFamily()).identity!;
    await _ensurePendingDeletesLoaded(identity);
    return _pendingDeletesUnavailable || _pending.isNotEmpty;
  });

  /// The converted document already contains the authorized local union.
  Future<bool> installMigratedCommonWithinLock(
    FamilyDoc doc, {
    required FamilyDoc replacing,
    required FamilyDoc authenticatedRemote,
    required String fromNode,
    required Future<void> Function() beforeInstall,
  }) async {
    var installs = false;
    await _mergeRemoteWithinLock(
      doc,
      fromNode: fromNode,
      summarize: false,
      replacing: replacing,
      authenticatedRemote: authenticatedRemote,
      beforeInstall: () async {
        await beforeInstall();
        installs = true;
      },
    );
    return installs;
  }

  Future<ImportSummary?> _mergeRemoteWithinLock(
    FamilyDoc remote, {
    required String fromNode,
    required bool summarize,
    FamilyDoc? replacing,
    FamilyDoc? authenticatedRemote,
    Future<void> Function()? beforeInstall,
  }) => _serial(() async {
    _store.requireMobileOperation('import');
    final current = await _requireFamily();
    final installMigration = replacing != null;
    if (replacing != null && !current.doc.sameContents(replacing)) return null;
    final identity = current.identity!;
    final paired = fromNode != identity.node && !identity.paired
        ? identity.copyWith(paired: true)
        : identity;
    final commonV4 = installMigration || await _usesCommonV4();
    remote = commonV4
        ? remote.commonBoundary(
            format: kCommonEnvelopeV4Version,
            purpose: FamilyDocPurpose.sync,
          )
        : remote.wishBoundary();
    final remoteMax = (authenticatedRemote ?? remote).maxStamp;
    if (remoteMax != null) {
      // Antes de tocar nada: si el otro móvil va muy adelantado se rechaza.
      try {
        _clock!.receive(remoteMax);
      } on HlcDriftException catch (e) {
        throw ImportClockDriftException(ahead: e.lead);
      }
    }
    if (authenticatedRemote != null) {
      // Converted local sources already belong to this phone's clock.
      final retained = remote.maxStamp;
      if (retained != null && retained > _clock!.last) {
        _clock = _makeEditClock(node: identity.node, last: retained);
      }
    }
    var merged = (installMigration ? remote : current.doc.merge(remote))
        .normalizedWishes()
        .tombstonePlansForDeletedRecipients();
    // Una lápida que el otro móvil aún llena de contenido (un móvil antiguo,
    // o una edición suya posterior al borrado) se borra otra vez con el reloj
    // de ahora: así el vaciado gana por marca en cualquier versión y los dos
    // documentos acaban siendo iguales.
    for (final (collection, id) in current.doc.staleTombstonesIn(
      remote,
      merged,
    )) {
      // Versions that support plans already clear their tombstones on merge.
      if (collection == Collections.wishPlans) continue;
      merged = merged.delete(_clock!, collection, id);
    }
    // Una familia v2 no vuelve a v1 por lo que llega (hallazgo 1).
    merged = keepProtocolV2(
      before: current.doc,
      merged: merged,
      clock: _clock!,
    );
    final beforeGiverRepair = merged;
    merged = reconcileGiverCopies(merged, _clock!);
    final giverCopiesRepaired = !identical(beforeGiverRepair, merged);
    await _ensurePendingDeletesLoaded(identity);
    final rules = installMigration
        ? await _selfPersonRules()
        : IdentityRules.common4;
    final before = commonV4
        ? await _personView(current.doc, applyPending: true, rules: rules)
        : null;
    if (!installMigration) await _followRemoteGiftPublications(current, merged);
    final changed = !current.doc.sameContents(merged);
    var summary = summarize ? const ImportSummary() : null;
    var visibleChanged = false;
    if (before != null && (changed || paired != identity)) {
      final after = await _personView(
        merged,
        applyPending: true,
        identity: paired,
        rules: rules,
      );
      visibleChanged = !before.sameVisibleContents(after);
      if (summarize) {
        summary = ImportSummary.between(
          before.toFamilyView(),
          after.toFamilyView(),
          docChanged: visibleChanged,
        );
      }
    }
    // The legacy views are read before the write, as they always were: a
    // stopped projection must not hold back a common that is already merged.
    if (!commonV4 && changed) {
      try {
        final oldView = await _authorizedView(
          current.doc,
          policySource: merged,
        );
        final newView = await _authorizedView(merged);
        final viewChanged = !PersonView.sameFamilyView(oldView, newView);
        if (summarize) {
          summary = ImportSummary.between(
            oldView,
            newView,
            // Both views already use the person's current name and color.
            docChanged: viewChanged || giverCopiesRepaired,
          );
        }
        visibleChanged = viewChanged;
      } on Object {
        // Without both authorized views there is no basis for a remote-change
        // signal or summary; the common is still saved below.
      }
    }
    await beforeInstall?.call();
    if (changed) await _store.saveDoc(merged);
    final next = changed
        ? current._withPublicChanges(doc: _store.savedDoc(merged))
        : current;
    if (changed) state = AsyncData(next);
    if (!installMigration) await _purgeRecipientScopes(merged);
    if (paired != identity) {
      await _store.saveIdentity(paired);
      state = AsyncData(next.copyWith(identity: paired));
    }
    // Lo que llega de fuera se anima en silencio (sin celebración).
    if (visibleChanged) ref.read(remoteChangeProvider.notifier).bump();
    return summary;
  });

  Future<FamilyState> _requireFamily() async {
    await _store.assertWritable();
    await _recoverProtection();
    await _resumeRecipientPurge();
    final current = await _current();
    if (!current.hasFamily) {
      throw const NoFamilyException();
    }
    return current;
  }

  // ------------------------------------------------------ altas y cambios

  int? get _reviewGeneration => ref.read(reviewEnabledProvider)
      ? ref.read(reviewOpportunityProvider).generation
      : null;

  Future<void> _armReviewAfterSave(int? generation, String familyId) async {
    if (generation == null || !ref.mounted) return;
    final opportunity = ref.read(reviewOpportunityProvider);
    final family = state.asData?.value;
    if (family?.listId != familyId || generation != opportunity.generation) {
      return;
    }
    try {
      final view = await _authorizedView(family!.doc);
      if (!ref.mounted || state.asData?.value.listId != familyId) return;
      final gifts = view.allGifts.where(
        (gift) =>
            !family.hiddenGiftIds.contains(gift.id) &&
            !view.planGiftIds.contains(gift.id),
      );
      if (gifts.length + view.allVisibleWishes.length >= 5) {
        opportunity.arm(familyId, generation);
      }
    } on Object {
      // An unavailable review count must not turn a saved edit into an error.
    }
  }

  /// Escribe en el documento y guarda. [change] devuelve el mismo documento
  /// si no hay nada que cambiar.
  Future<bool> _commit(
    FamilyDoc Function(FamilyDoc doc, HlcClock clock) change, {
    bool cascade = false,
  }) => _serialCommonWrite(() => _commitNow(change, cascade: cascade));

  Future<bool> _commitNow(
    FutureOr<FamilyDoc> Function(FamilyDoc doc, HlcClock clock) change, {
    bool cascade = false,
  }) async {
    final current = await _requireFamily();
    final before = cascade ? await _store.cascadeDoc(current.doc) : current.doc;
    // The store may know newer stamps than the state on screen: the web does
    // not reload the family for changes that cannot be seen.
    final latest = _store.latestStoredStamp(before);
    if (latest != null && latest > _clock!.last) _clock!.receive(latest);
    final next = await change(before, _clock!);
    if (identical(next, before)) {
      return false;
    }
    if (cascade) {
      await _store.saveCascadeDoc(before, next);
    } else {
      await _store.saveDoc(next);
    }
    state = AsyncData(current._withPublicChanges(doc: _store.savedDoc(next)));
    return true;
  }

  /// Da de alta o cambia una persona. Solo se escriben los campos que
  /// cambian, y si cambia su fecha de cumpleaños también la de su ocasión.
  /// En el alta se aceptan `inReparto` y `skipOccasions`. En una persona ya
  /// existente se conservan explícitamente los valores Y sellos guardados de
  /// ambos, aunque [recipient] traiga otros valores (o los predeterminados).
  /// Para cambiarlos usa [setRecipientInReparto] y [setRecipientSkipOccasion].
  /// Así un editor abierto antes de una sincronización no pisa sus cambios.
  ///
  /// Lanza [DevicePersonException] (y no escribe nada) si con esto se
  /// archivaría a la persona de un móvil de la familia.
  ///
  /// With [original], saves the form's edits over the current record.
  /// [createBirthdayOccasion] adds a missing occasion with the profile date.
  /// Returns false when the record is unavailable.
  Future<bool> upsertRecipient(
    Recipient recipient, {
    Recipient? original,
    bool createBirthdayOccasion = false,
  }) => _protectionSerial(() async {
    assert(original == null || original.id == recipient.id);
    var available = true;
    await _commitNow((doc, clock) async {
      final record = doc.record(Collections.recipients, recipient.id);
      if (record?.isDeleted == true || (record == null && original != null)) {
        available = false;
        return doc;
      }
      if (recipient.archived && original?.archived != true) {
        await _refuseArchivingDevicePerson(doc, recipient.id);
      }
      return _withRecipient(
        doc,
        clock,
        recipient,
        original: original,
        createBirthdayOccasion: createBirthdayOccasion,
      );
    });
    return available;
  });

  /// Lanza [DevicePersonException] si [id] es de una persona que existe, es
  /// dueña de un móvil de la familia (`FamilyState.isDevicePerson`) y todavía
  /// no está archivada. Recuperarla, o tocar a una que ya llegó archivada,
  /// no lanza.
  Future<void> _refuseArchivingDevicePerson(FamilyDoc doc, String id) async {
    final record = doc.record(Collections.recipients, id);
    if (record == null || record.isDeleted || record['archived'] == true) {
      return;
    }
    await _refuseDevicePerson(doc, id);
  }

  Future<void> _refuseDevicePerson(FamilyDoc doc, String id) async {
    final registry = await _store.readDevicePersonView(doc);
    final device = (await _store.readSyncV2())?.deviceId;
    final selfId = (await _current()).identity?.selfRecipientId;
    final registrySelf = device == null || device == registry?.me
        ? registry?.myPerson
        : registry?.member(device)?.personId;
    final owner = selfId == id || registrySelf == id
        ? DevicePersonOwner.thisDevice
        : otherActiveDevicePeople(
            registry,
            excludingDevice: device,
          ).contains(id)
        ? DevicePersonOwner.otherDevice
        : null;
    if (owner != null) {
      throw DevicePersonException(recipientId: id, owner: owner);
    }
    if (registry == null &&
        (device != null || syncProtocolOf(doc) == kSyncProtocolV2)) {
      throw ProtectedPersonException(
        id,
        reason: ProtectedPersonReason.registryUnavailable,
      );
    }
  }

  /// Incluye o saca a una persona de Reparto sin archivar ni borrar nada.
  /// No hace nada si la persona no existe o está borrada.
  Future<void> setRecipientInReparto(String id, bool inReparto) => _commit(
    (doc, clock) => _writeChanged(doc, clock, Collections.recipients, id, {
      'inReparto': inReparto,
    }, onlyExisting: true),
  );

  /// Cambia una sola ocasión (id estable, nunca el nombre traducido).
  /// `skip: false` conserva una lápida con HLC: no se elimina la entrada,
  /// para que una exclusión antigua no reaparezca al sincronizar.
  /// No hace nada si el id de ocasión no existe o su registro está borrado.
  Future<void> setRecipientSkipOccasion(
    String id,
    String occasionKey, {
    required bool skip,
  }) => _commit((doc, clock) {
    final occasion = doc.record(Collections.occasions, occasionKey);
    if (occasion == null || Occasion.fromRecord(occasion) == null) return doc;
    return _writeChanged(doc, clock, Collections.recipients, id, {
      Recipient.skipOccasionField(occasionKey): skip,
    }, onlyExisting: true);
  });

  FamilyDoc _withRecipient(
    FamilyDoc doc,
    HlcClock clock,
    Recipient recipient, {
    Recipient? original,
    bool createBirthdayOccasion = false,
  }) {
    final id = recipient.id;
    final previous = doc.record(Collections.recipients, id);
    final fields = recipient.toFields();
    final birthday = {
      'birthMonth': fields.remove('birthMonth'),
      'birthDay': fields.remove('birthDay'),
      'birthYear': fields.remove('birthYear'),
    };
    if (previous != null) {
      // Reparto settings have their own write actions.
      fields.removeWhere(
        (key, _) =>
            key == 'inReparto' ||
            key.startsWith(Recipient.skipOccasionFieldPrefix),
      );
    }
    final before = original?.toFields();
    final birthdayEdited = birthday.entries.any(
      (field) =>
          field.value !=
          (before == null ? (previous?[field.key]) : before[field.key]),
    );
    var next = doc;
    if (before == null) {
      next = _writeChanged(doc, clock, Collections.recipients, id, fields);
    } else {
      fields.removeWhere(
        (key, value) =>
            value == before[key] || (value != null && value == previous?[key]),
      );
      if (fields.isNotEmpty) {
        next = doc.set(clock, Collections.recipients, id, fields);
      }
    }
    if (birthdayEdited) {
      final month = recipient.birthMonth;
      final day = recipient.birthDay;
      final changes = [
        (collection: Collections.recipients, id: id, fields: birthday),
      ];
      // Clearing the profile date keeps existing occasions and their history.
      if (month != null && day != null) {
        final occasions = FamilyView.fromDoc(doc).occasions.where(
          (occasion) =>
              occasion.kind == OccasionKind.birthday &&
              occasion.recipientId == id,
        );
        if (createBirthdayOccasion &&
            occasions.isEmpty &&
            next.record(Collections.recipients, id)?['archived'] != true) {
          final occasion = _birthdayOccasion(id, month, day);
          if (doc.record(Collections.occasions, occasion.id) == null) {
            changes.add((
              collection: Collections.occasions,
              id: occasion.id,
              fields: _newOccasionFields(occasion),
            ));
          }
        }
        for (final occasion in occasions) {
          changes.add((
            collection: Collections.occasions,
            id: occasion.id,
            fields: {
              ..._occasionDateFields(occasion),
              'month': month,
              'day': day,
            },
          ));
        }
      }
      next = next.setTogether(clock, changes);
    }
    final saved = next.record(Collections.recipients, id);
    if (previous?['name'] != saved?['name'] ||
        previous?['colorIndex'] != saved?['colorIndex']) {
      return reconcileGiverCopies(next, clock, onlyPersonId: id);
    }
    return next;
  }

  /// Da de alta o cambia a alguien que regala.
  /// El vínculo se cambia únicamente con [linkGiver] y [unlinkGiver].
  ///
  /// With [original], saves the form's edits over the current record.
  /// Returns false when the record is unavailable.
  Future<bool> upsertGiver(Giver giver, {Giver? original}) async {
    assert(original == null || original.id == giver.id);
    var available = true;
    await _commit((doc, clock) {
      final record = doc.record(Collections.givers, giver.id);
      if (record?.isDeleted == true ||
          (record == null &&
              (original != null ||
                  giver.id.startsWith(Giver.personIdPrefix)))) {
        available = false;
        return doc;
      }
      final fields = giver.toFields()..remove(Giver.recipientIdField);
      if (original != null) {
        final before = original.toFields();
        fields.removeWhere((key, value) => before[key] == value);
      }
      if (record?[Giver.recipientIdField] is String) {
        fields
          ..remove('name')
          ..remove('colorIndex');
      }
      return _writeChanged(doc, clock, Collections.givers, giver.id, fields);
    });
    return available;
  }

  /// Links a giver only if its current link matches [expectedPersonId].
  /// A null expectation requires an unlinked giver.
  Future<bool> linkGiver(
    String giverId,
    String recipientId, {
    String? expectedPersonId,
  }) => _commit((doc, clock) {
    final view = FamilyView.fromDoc(doc);
    final person = view.allRecipientsById[recipientId];
    final giver = view.giversByOriginalId[giverId];
    if (person == null ||
        giver == null ||
        giver.recipientId != expectedPersonId) {
      return doc;
    }
    return doc.setChanged(clock, Collections.givers, giverId, {
      Giver.recipientIdField: recipientId,
      'name': person.name,
      'colorIndex': person.colorIndex,
    });
  });

  /// Clears the expected link and returns the name preserved on the giver.
  /// Returns null if the giver is gone or its link has changed.
  Future<String?> unlinkGiver(
    String giverId, {
    required String expectedPersonId,
  }) async {
    String? retainedName;
    await _commit((doc, clock) {
      final giver = FamilyView.fromDoc(doc).giversByOriginalId[giverId];
      if (giver == null || giver.recipientId != expectedPersonId) return doc;
      retainedName = giver.name;
      return doc.setChanged(clock, Collections.givers, giverId, {
        Giver.recipientIdField: null,
        'name': giver.name,
        'colorIndex': giver.colorIndex,
      });
    });
    return retainedName;
  }

  /// Da de alta o cambia una ocasión. Con [original], aplica solo los campos
  /// que el editor cambió desde que se abrió, sobre el documento actual.
  /// Para cambiar el presupuesto de una ocasión existente, pasa [original]
  /// o usa [setOccasionBudget].
  Future<void> upsertOccasion(Occasion occasion, {Occasion? original}) =>
      _commit((doc, hlc) {
        assert(original == null || original.id == occasion.id);
        final record = doc.record(Collections.occasions, occasion.id);
        if (record?.isDeleted == true || (record == null && original != null)) {
          return doc;
        }
        final date = _occasionDateFields(occasion);
        final before = original?.toFields();
        final dateEdited = date.entries.any(
          (field) =>
              field.value !=
              (before == null ? (record?[field.key]) : before[field.key]),
        );
        final fields = occasion.toFields()
          ..removeWhere(
            (key, value) =>
                date.containsKey(key) ||
                (before != null && value == before[key]),
          );
        final budgetEdited =
            original != null && fields.containsKey(Occasion.budgetField);
        if (record != null) {
          fields.remove(Occasion.budgetField);
        }
        var next = _writeChanged(
          doc,
          hlc,
          Collections.occasions,
          occasion.id,
          fields,
        );
        if (dateEdited) {
          next = next.set(hlc, Collections.occasions, occasion.id, date);
        }
        return budgetEdited
            ? writeCurrentEditionBudget(
                next,
                hlc,
                occasion.id,
                occasion.budgetCents,
                clock.now(),
              )
            : next;
      });

  /// Cambia solo el presupuesto de una ocasión existente. `null` lo quita
  /// con un sello propio, aunque el documento local aún no tenga el campo.
  Future<void> setOccasionBudget(String id, int? cents) => _commit(
    (doc, hlc) => writeCurrentEditionBudget(doc, hlc, id, cents, clock.now()),
  );

  /// Da de alta o cambia un regalo. Con [original], solo aplica los campos
  /// que el editor cambió desde que se abrió, sobre el documento actual.
  /// Los demás conservan tanto su valor como su sello, aunque lleguen cambios
  /// remotos mientras se edita o se espera en la cola de escrituras.
  ///
  /// Devuelve `false` si el regalo ya está eliminado, su persona ya no existe
  /// o la pareja final de destinatario y quien regala es inválida. La pareja
  /// se valida en el alta y cuando cambia uno de los dos roles. Devuelve
  /// `true` si se guardó o si no había nada que cambiar.
  Future<bool> upsertGift(Gift gift, {Gift? original}) async =>
      await _upsertGift(
        gift,
        original: original,
        reviewGeneration: _reviewGeneration,
      ) ==
      GiftWriteResult.saved;

  /// Like [upsertGift], but says why a save was rejected.
  Future<GiftWriteResult> upsertGiftResult(Gift gift, {Gift? original}) => ref
      .read(webPendingWorkProvider)
      .saveEditor(
        () => _upsertGift(
          gift,
          original: original,
          reviewGeneration: _reviewGeneration,
        ),
      );

  /// Saves a form and confirms its People choice in the same protected edit.
  /// Throws [GiverPersonNeedsPublicAdd] if a protected gift needs a public
  /// giver. Retry explicitly after [addPersonAsGiver].
  Future<GiftWriteResult> upsertGiftWithGiverPerson(
    Gift gift,
    String giverPersonId, {
    Gift? original,
  }) => ref
      .read(webPendingWorkProvider)
      .saveEditor(
        () => _upsertGift(
          gift,
          original: original,
          giverPersonId: giverPersonId,
          reviewGeneration: _reviewGeneration,
        ),
      );

  Future<GiftWriteResult> _upsertGift(
    Gift gift, {
    Gift? original,
    String? giverPersonId,
    required int? reviewGeneration,
  }) {
    assert(original == null || original.id == gift.id);
    final fields = gift.toFields();
    if (original != null) {
      final before = original.toFields();
      fields.removeWhere(
        (key, value) => canonicalJsonOf(value) == canonicalJsonOf(before[key]),
      );
    }
    return _protectionSerial(() async {
      return _writeGiftFields(
        await _requireFamily(),
        gift,
        fields,
        original,
        giverPersonId: giverPersonId,
        reviewGeneration: reviewGeneration,
      );
    });
  }

  /// Updates only the gift's `giverId` field. Null leaves it unassigned.
  Future<GiftWriteResult> setGiftGiver(String giftId, String? giverId) =>
      _assignGiftGiver(giftId, {
        'giverId': giverId,
      }, reviewGeneration: _reviewGeneration);

  /// Resolves the person's giver against the current gift and protection
  /// state and updates only the gift's `giverId` field. A public gift can
  /// restore or create its giver as part of the edit.
  /// A protected gift without an active link throws [GiverPersonNeedsPublicAdd].
  Future<GiftWriteResult> assignPersonAsGiver(
    String giftId,
    String recipientId,
  ) => _assignGiftGiver(
    giftId,
    {},
    giverPersonId: recipientId,
    reviewGeneration: _reviewGeneration,
  );

  Future<GiftWriteResult> _assignGiftGiver(
    String giftId,
    Map<String, Object?> fields, {
    String? giverPersonId,
    required int? reviewGeneration,
  }) => _protectionSerial(() async {
    final current = await _requireFamily();
    if (await _giftEditBlocked(current, giftId) ||
        current.hiddenGiftIds.contains(giftId)) {
      return GiftWriteResult.giftUnavailable;
    }
    final view = await _usesCommonV4() ? await _personView(current.doc) : null;
    if (view?.canWrite == false ||
        (view == null && await _movedOutOfSight(current, giftId))) {
      return GiftWriteResult.giftUnavailable;
    }
    final record = view != null
        ? view.giftRecord(giftId)
        : await _secretGift(giftId) ??
              current.doc.record(Collections.gifts, giftId);
    if (record == null) return GiftWriteResult.giftUnavailable;
    if (record.isDeleted) return GiftWriteResult.giftDeleted;
    final gift = Gift.fromRecord(record);
    if (gift == null) return GiftWriteResult.giftUnavailable;
    return _writeGiftFields(
      current,
      gift,
      fields,
      gift,
      giverPersonId: giverPersonId,
      reviewGeneration: reviewGeneration,
    );
  });

  Future<GiftWriteResult> _writeGiftFields(
    FamilyState current,
    Gift gift,
    Map<String, Object?> fields,
    Gift? original, {
    String? giverPersonId,
    required int? reviewGeneration,
  }) async {
    if (await _giftEditBlocked(current, gift.id)) {
      return GiftWriteResult.giftUnavailable;
    }
    if (await _usesCommonV4()) {
      return _writeCommonV4Gift(
        current,
        gift,
        fields,
        original,
        giverPersonId: giverPersonId,
        reviewGeneration: reviewGeneration,
      );
    }
    // Quien solo regala no recibe regalos (1.0.6): ni nuevos ni movidos a
    // él. Un regalo que ya era suyo se puede seguir editando.
    final target = fields['recipientId'];
    if (target is String &&
        target != original?.recipientId &&
        receivesNoGifts(current.doc, target)) {
      return GiftWriteResult.recipientUnavailable;
    }
    final context = await _protectionContext(current.doc);
    return context != null
        ? _upsertProtectedAware(
            current,
            context,
            gift,
            fields,
            original,
            giverPersonId: giverPersonId,
            reviewGeneration: reviewGeneration,
          )
        : _upsertCommonGift(
            current,
            gift,
            fields,
            original,
            giverPersonId: giverPersonId,
            reviewGeneration: reviewGeneration,
          );
  }

  Future<GiftWriteResult> _upsertCommonGift(
    FamilyState current,
    Gift gift,
    Map<String, Object?> fields,
    Gift? original, {
    required String? giverPersonId,
    required int? reviewGeneration,
  }) async {
    final doc = current.doc;
    final previous = doc.record(Collections.gifts, gift.id);
    final recipientId =
        fields['recipientId'] as String? ??
        previous?['recipientId'] as String? ??
        gift.recipientId;
    if (previous?.isDeleted == true) {
      return GiftWriteResult.giftDeleted;
    }
    if (original != null && previous == null) {
      return GiftWriteResult.giftUnavailable;
    }
    if (_isDeletedRecord(doc, Collections.recipients, recipientId)) {
      return GiftWriteResult.recipientUnavailable;
    }
    // Even without v2 credentials a requested policy fails closed.
    if (_store.supportsSecretScopes) {
      final slots = await _store.readSlots();
      final keyring = await ref
          .read(deviceKeysStoreProvider)
          .readKeyring(doc.listId);
      for (final person in {recipientId, previous?['recipientId']}) {
        if (person is String &&
            (publishedPolicy(doc, person) != null ||
                slots.people.contains(person) ||
                keyring.people.contains(person))) {
          throw ProtectedPersonException(
            person,
            reason: ProtectedPersonReason.requiresV2,
          );
        }
      }
    }
    final (result, prepared) = _prepareGiftGiver(
      doc,
      recipientId,
      fields,
      previous: previous,
      giverPersonId: giverPersonId,
      protected: false,
    );
    if (result != GiftWriteResult.saved) return result;
    final next = prepared.setChanged(
      _clock!,
      Collections.gifts,
      gift.id,
      fields,
    );
    if (!identical(next, doc)) {
      await _store.saveDoc(next);
      state = AsyncData(current._withPublicChanges(doc: _store.savedDoc(next)));
      if (!identical(next, prepared)) {
        await _armReviewAfterSave(reviewGeneration, doc.listId);
      }
    }
    return GiftWriteResult.saved;
  }

  /// Runs inside the protection queue after resolving the real recipient.
  (GiftWriteResult, FamilyDoc) _prepareGiftGiver(
    FamilyDoc doc,
    String recipientId,
    Map<String, Object?> fields, {
    required SyncRecord? previous,
    required String? giverPersonId,
    required bool protected,
  }) {
    if (giverPersonId != null) {
      final view = FamilyView.fromDoc(doc);
      final person = view.allRecipientsById[giverPersonId];
      if (person == null) return (GiftWriteResult.giverPersonUnavailable, doc);
      if (person.archived) return (GiftWriteResult.giverPersonArchived, doc);
      if (person.id == recipientId) return (GiftWriteResult.invalidPair, doc);
      final existing = view.giverForPerson(person.id);
      if (existing != null && !existing.archived) {
        fields['giverId'] = existing.id;
        return (GiftWriteResult.saved, doc);
      }
      if (protected) throw GiverPersonNeedsPublicAdd(person.id);
      final giver = existing ?? _newPersonGiver(doc, person);
      fields['giverId'] = giver.id;
      final next = doc.setChanged(
        _clock!,
        Collections.givers,
        giver.id,
        existing == null ? giver.toFields() : {'archived': false},
      );
      return (GiftWriteResult.saved, next);
    }
    final oldId = previous?['giverId'];
    final id = fields.containsKey('giverId') ? fields['giverId'] : oldId;
    final selectingGiver = previous == null || id != oldId;
    if (id is! String ||
        (!selectingGiver && recipientId == previous['recipientId'])) {
      return (GiftWriteResult.saved, doc);
    }
    final record = doc.record(Collections.givers, id);
    final giver = record == null ? null : Giver.fromRecord(record);
    if (giver == null) return (GiftWriteResult.giverUnavailable, doc);
    if (giver.recipientId == recipientId) {
      return (GiftWriteResult.invalidPair, doc);
    }
    if (selectingGiver && giver.archived) {
      return (GiftWriteResult.giverArchived, doc);
    }
    return (GiftWriteResult.saved, doc);
  }

  Giver _newPersonGiver(FamilyDoc doc, Recipient person) => Giver(
    id: Giver.nextPersonGiverId(doc, person.id),
    name: person.name,
    colorIndex: person.colorIndex,
    householdPays: false,
    archived: false,
    recipientId: person.id,
  );

  /// Explicitly adds or restores a person's public giver without editing gifts.
  /// Returns its original record, or null if the person is unavailable.
  Future<Giver?> addPersonAsGiver(String personId) async {
    Giver? result;
    await _commit((doc, clock) {
      final view = FamilyView.fromDoc(doc);
      final person = view.allRecipientsById[personId];
      if (person == null || person.archived) return doc;
      final existing = view.giverForPerson(personId);
      final giver = existing ?? _newPersonGiver(doc, person);
      final next = existing == null
          ? doc.setChanged(
              clock,
              Collections.givers,
              giver.id,
              giver.toFields(),
            )
          : doc.setChanged(clock, Collections.givers, giver.id, {
              'archived': false,
            });
      result = Giver.fromRecord(next.record(Collections.givers, giver.id)!)!
          .withPersonDetails(person);
      return next;
    });
    return result;
  }

  /// Cambia el estado de un regalo. Devuelve `false` (y no escribe nada) si
  /// el regalo no existe o ya está eliminado. [recipientId] permite indicar
  /// que falta acceso cuando un regalo que se veía deja de estar disponible.
  Future<bool> setGiftStatus(
    String id,
    GiftStatus status, {
    String? recipientId,
  }) async {
    if (!_store.supportsSecretScopes) {
      var exists = true;
      await _commit((doc, clock) {
        if (!_isAlive(doc, Collections.gifts, id)) {
          exists = false;
          return doc;
        }
        return _writeChanged(doc, clock, Collections.gifts, id, {
          'status': status.name,
        }, onlyExisting: true);
      });
      return exists;
    }
    final reviewGeneration = _reviewGeneration;
    final record = await _protectionSerial<SyncRecord?>(() async {
      final current = await _requireFamily();
      if (await _giftEditBlocked(current, id)) return null;
      if (await _usesCommonV4()) {
        final view = await _personView(current.doc);
        if (!view.canWrite) return null;
        final record = view.giftRecord(id);
        return recipientId == null || record?['recipientId'] == recipientId
            ? record
            : null;
      }
      if (await _movedOutOfSight(current, id)) return null;
      return await _secretGift(
            id,
            current: current,
            pendingRecipient: recipientId,
          ) ??
          current.doc.record(Collections.gifts, id);
    });
    if (record != null && !record.isDeleted) {
      final original = Gift.fromRecord(record);
      if (original == null) return false;
      final updated = Gift.fromRecord(
        SyncRecord(
          id: id,
          fields: {
            ...record.fields,
            'status': FieldValue(
              value: status.name,
              stamp: record.fields.values.first.stamp,
            ),
          },
        ),
      )!;
      return await _upsertGift(
            updated,
            original: original,
            reviewGeneration: reviewGeneration,
          ) ==
          GiftWriteResult.saved;
    }
    return false;
  }

  /// Archiva (o recupera, con `archived: false`) a una persona.
  ///
  /// Lanza [DevicePersonException] (y no escribe nada) al archivar a la
  /// persona de un móvil de la familia. Recuperarla siempre se puede.
  Future<void> archiveRecipient(String id, {bool archived = true}) =>
      _protectionSerial(
        () => _commitNow((doc, clock) async {
          if (archived) {
            await _refuseArchivingDevicePerson(doc, id);
          }
          return _writeChanged(doc, clock, Collections.recipients, id, {
            'archived': archived,
          }, onlyExisting: true);
        }),
      );

  /// Archiva (o recupera) a alguien que regala.
  Future<void> archiveGiver(String id, {bool archived = true}) =>
      _archive(Collections.givers, id, archived);

  /// Archiva (o recupera) una ocasión.
  Future<void> archiveOccasion(String id, {bool archived = true}) =>
      _archive(Collections.occasions, id, archived);

  Future<void> _archive(String collection, String id, bool archived) => _commit(
    (doc, clock) => _writeChanged(doc, clock, collection, id, {
      'archived': archived,
    }, onlyExisting: true),
  );

  /// Borra un regalo (queda una lápida). No hace nada si no existe.
  Future<void> deleteGift(String id) => _protectionSerial(() async {
    final current = await _requireFamily();
    if (await _usesCommonV4()) {
      final view = await _personView(current.doc);
      final collection = view.giftCollection(id);
      if (view.canWrite && collection != null) {
        await _saveCommonV4(
          current,
          current.doc.deleteCommonGift(_clock!, collection, id),
        );
      }
      return;
    }
    if (await _deleteSecretGiftNow(id, current: current)) return;
    await _commitNow((doc, clock) {
      final record = doc.record(Collections.gifts, id);
      if (record == null || record.isDeleted) {
        return doc;
      }
      return doc.delete(clock, Collections.gifts, id);
    });
  });

  // ------------------------------------------- borrar un regalo con Deshacer

  /// Cuánto dura el aviso con «Deshacer» tras borrar un regalo; hasta que
  /// caduca no se escribe la lápida.
  static const Duration undoWindow = Duration(seconds: 7);

  /// Cuánto se ve el aviso: menos que [undoWindow], para que «Deshacer» no
  /// se pueda pulsar cuando ya no hace nada.
  static const Duration undoNoticeDuration = Duration(seconds: 5);

  final Map<String, GiftDeleteIntent> _pending = {};
  final Map<String, Timer> _deleteTimers = {};
  final Set<String> _reopenedDeletes = {};
  final Set<String> _cancellingDeletes = {};
  bool _pendingDeletesDirty = false;
  bool _pendingDeletesUnavailable = false;
  _RetryDeletesOnResume? _deleteObserver;
  bool _commonV4ForDeleteNotices = false;
  PersonViewCache _personViews = PersonViewCache();

  /// Local work still held by the delete journal.
  bool get hasPendingGiftDeleteWork =>
      _pending.isNotEmpty || _pendingDeletesDirty || _pendingDeletesUnavailable;

  void _tellGiftDeleteWork() {
    if (!ref.mounted) return;
    ref
        .read(pendingGiftDeleteWorkProvider.notifier)
        .set(hasPendingGiftDeleteWork);
  }

  /// Journal work that can be attempted without shortening Undo.
  bool get needsGiftDeleteFlush {
    final now = clock.now();
    return _pendingDeletesDirty ||
        _pendingDeletesUnavailable ||
        _pending.values.any((intent) => !now.isBefore(intent.expiresAt));
  }

  GiftDeleteStore get _giftDeleteStore => ref.read(giftDeleteStoreProvider);

  /// Confirma la intención de borrar un regalo. En móvil el regalo sigue
  /// visible hasta guardar su lápida, después del plazo para deshacer.
  /// Devuelve `false` si no hay un regalo vivo que borrar.
  Future<bool> deleteGiftWithUndo(String id) {
    if (_store.durableGiftDeletes) return _deletePublicGiftWithUndo(id);
    return _protectionSerial(() async {
      final current = await _requireFamily();
      final commonV4 = await _usesCommonV4();
      final view = commonV4 ? await _personView(current.doc) : null;
      if (view != null && (!view.canWrite || view.giftRecord(id) == null)) {
        return false;
      }
      await _ensurePendingDeletesLoaded(current.identity!);
      final pendingId = _pendingDeleteId(id);
      if (pendingId != null) {
        if (_cancellingDeletes.contains(pendingId)) {
          await _savePendingDeletes(current.identity!);
          return false;
        }
        final pending = _pending[pendingId]!;
        if (clock.now().isBefore(pending.expiresAt)) return false;
        // A failed timer leaves its intent durable. A new request for the
        // same gift can retry the expired operation immediately.
        await _commitPendingDelete(pendingId);
        return true;
      }
      if (!commonV4 &&
          (await _giftEditBlocked(current, id) ||
              await _movedOutOfSight(current, id))) {
        return false;
      }
      final legacyPublic = view == null
          ? current.doc.record(Collections.gifts, id)
          : null;
      final record = view != null
          ? view.giftRecord(id)
          : await _secretGift(id, current: current) ?? legacyPublic;
      final person = record?['recipientId'];
      if (record == null || record.isDeleted || person is! String) return false;
      final salt = record[kPublishSaltField];
      final collection = view?.giftCollection(id);
      final secret = view == null
          ? !identical(record, legacyPublic)
          : collection == Collections.surprises;
      final intent = GiftDeleteIntent(
        expiresAt: clock.now().add(undoWindow),
        recipientId: person,
        publishSalt: salt is String ? salt : (secret ? '' : null),
        commonCollection: collection,
      );
      try {
        await _savePendingDeletes(current.identity!, additions: {id: intent});
      } on GiftDeleteJournalUnavailable {
        rethrow;
      } on Object {
        // A slow failed write can consume the whole Undo window. Try the
        // deletion itself while we still hold the write and protection locks.
        if (clock.now().isBefore(intent.expiresAt)) rethrow;
        return _commitGiftDeletion(current, id, intent);
      }
      if (!ref.mounted) return true;
      if (!clock.now().isBefore(intent.expiresAt)) {
        _pending[id] = intent;
        ref.invalidate(pendingGiftDeleteCheckProvider);
        _observeLifecycle();
        await _commitPendingDelete(id);
      } else {
        _scheduleDelete(id, intent);
        if (view != null) state = AsyncData(current._withPublicChanges());
      }
      return true;
    });
  }

  Future<bool> _deletePublicGiftWithUndo(String id) {
    final result = _serial(() async {
      final current = await _requireFamily();
      if (!_isAlive(current.doc, Collections.gifts, id)) return false;
      final deleted = current.doc.delete(_clock!, Collections.gifts, id);
      await _store.saveGiftDeleteIntent(current.doc, deleted, id, undoWindow);
      state = AsyncData(current.copyWith(doc: _store.savedDoc(deleted)));
      return true;
    });
    _deleteIntents[id] = result;
    ref.invalidate(pendingGiftDeleteCheckProvider);
    unawaited(
      result.then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
        if (identical(_deleteIntents[id], result)) {
          _deleteIntents.remove(id);
          if (ref.mounted) ref.invalidate(pendingGiftDeleteCheckProvider);
        }
      }),
    );
    return result;
  }

  /// Intenciones de borrado duraderas cuya escritura aún no terminó.
  /// «Deshacer» espera solo a la de su regalo, no a toda la cola [_serial].
  final Map<String, Future<bool>> _deleteIntents = <String, Future<bool>>{};

  /// Cancela una intención que sigue dentro del plazo para deshacer.
  Future<bool> undoDeleteGift(String id) async {
    if (_store.durableGiftDeletes) {
      // La cancelación va directa a la cola cifrada, fuera de [_serial]: una
      // edición que espera a la red no puede dejar vencer antes la intención.
      final intent = _deleteIntents[id];
      if (intent != null) {
        try {
          await intent;
        } on Object {
          // Sin intención duradera no hay nada que cancelar.
        }
      }
      final undone = await _store.undoGiftDeleteIntent(id);
      if (undone) {
        // Solo la vista va en orden con las demás escrituras.
        await _serial(() async {
          if (!ref.mounted) return;
          final current = await _current();
          if (!ref.mounted) return;
          state = AsyncData(
            current.copyWith(doc: _store.savedDoc(current.doc)),
          );
        });
      }
      return undone;
    }
    final requestedAt = clock.now();
    Future<bool> undo() => _serial(() async {
      final commonV4 = await _usesCommonV4();
      if (commonV4) await _finishSelfPersonChange();
      final current = await _current();
      final identity = current.identity;
      if (identity == null) return false;
      await _ensurePendingDeletesLoaded(identity);
      final pendingId = _pendingDeleteId(id);
      if (pendingId == null) return false;
      final intent = _pending[pendingId]!;
      final view = commonV4 ? await _personView(current.doc) : null;
      // The published ID can be recorded before the merged document is saved.
      if (view != null &&
          (!view.canWrite ||
              !{pendingId, ?intent.publishedId}.any(
                (giftId) =>
                    _visibleDeleteCollection(view, giftId, pendingId, intent) !=
                    null,
              ))) {
        return false;
      }
      if (!_cancellingDeletes.contains(pendingId) &&
          !requestedAt.isBefore(intent.expiresAt)) {
        return false;
      }
      // Disarm the timer before any storage maintenance. Until the journal
      // confirms Undo, the gift remains blocked for editing.
      _deleteTimers.remove(pendingId)?.cancel();
      _reopenedDeletes.remove(pendingId);
      _cancellingDeletes.add(pendingId);
      _pendingDeletesDirty = true;
      await _savePendingDeletes(identity);
      if (view != null) {
        state = AsyncData(current._withPublicChanges());
        return true;
      }

      // The journal is authoritative for cancellation. Scope reads are only
      // needed to distinguish a separate deletion from a successful Undo.
      try {
        if (intent.publishedId case final publishedId?
            when _isAlive(current.doc, Collections.gifts, publishedId)) {
          return true;
        }
        final record =
            await _secretGift(
              pendingId,
              current: current,
              pendingRecipient: intent.recipientId,
            ) ??
            current.doc.record(Collections.gifts, pendingId);
        return record != null && !record.isDeleted;
      } on Object {
        return true;
      }
    });
    await _current();
    // Only RG 4 reads the verified registry here, so only RG 4 orders Undo
    // with sync. Before the cutover Undo stays durable without the v2 lock and
    // takes its place in the queue right away, ahead of later flushes.
    if (!_commonV4ForDeleteNotices) return undo();
    return ref.read(v2FamilyLockProvider).runSoon(undo);
  }

  String? _pendingDeleteId(String id) {
    if (_pending.containsKey(id)) return id;
    for (final entry in _pending.entries) {
      if (entry.value.publishedId == id) return entry.key;
    }
    return null;
  }

  DateTime? pendingGiftDeleteDeadline(String id) => _commonV4ForDeleteNotices
      ? null
      : _pending[_pendingDeleteId(id)]?.expiresAt;

  /// Lo que queda para deshacer el borrado de [id], o `null` si no está
  /// pendiente. Para no abrir un regalo que este móvil aún tiene a la vista.
  Duration? pendingGiftDeleteTimeLeft(String id) {
    final pendingId = _pendingDeleteId(id);
    if (pendingId == null || _cancellingDeletes.contains(pendingId)) {
      return null;
    }
    return _pending[pendingId]!.expiresAt.difference(clock.now());
  }

  /// The deadline for a deletion the current person is allowed to undo.
  Future<DateTime?> visibleGiftDeleteDeadline(String id) async {
    if (!await _usesCommonV4()) return pendingGiftDeleteDeadline(id);
    return (await visiblePendingGiftDeletes())[id];
  }

  Future<bool> _giftEditBlocked(FamilyState current, String id) async {
    try {
      await _ensurePendingDeletesLoaded(current.identity!);
    } on GiftDeleteJournalUnavailable {
      return true;
    }
    if (_pending.isEmpty) return false;
    final pendingId = _pendingDeleteId(id);
    if (!await _usesCommonV4()) {
      if (pendingId != null) return true;
      // The claimed policy can identify a replacement before the signed
      // scope arrives. Keep the match provisional, even across a restart.
      final awaitingPolicy = await _followRemoteGiftPublications(
        current,
        current.doc,
      );
      return _pendingDeleteId(id) != null ||
          awaitingPolicy.values.any((intent) => intent.publishedId == id);
    }
    if (pendingId == null) return false;
    final view = await _personView(current.doc);
    return _visibleDeleteCollection(
          view,
          id,
          pendingId,
          _pending[pendingId]!,
        ) !=
        null;
  }

  /// Plazos para volver a ofrecer «Deshacer» al abrir la app.
  Map<String, DateTime> get reopenedGiftDeletes => {
    if (!_commonV4ForDeleteNotices)
      for (final id in _reopenedDeletes)
        _pending[id]!.publishedId ?? id: _pending[id]!.expiresAt,
  };

  /// Pending deadlines that may be shown to the currently verified person.
  Future<Map<String, DateTime>> visiblePendingGiftDeletes({
    bool reopenedOnly = false,
  }) async {
    final current = await _current();
    final view = await _personView(current.doc);
    return {
      if (view.canWrite)
        for (final entry in _pending.entries)
          if (!reopenedOnly || _reopenedDeletes.contains(entry.key))
            if (_visibleDeleteCollection(
                  view,
                  entry.value.publishedId ?? entry.key,
                  entry.key,
                  entry.value,
                ) !=
                null)
              entry.value.publishedId ?? entry.key: entry.value.expiresAt,
    };
  }

  Future<void> _ensurePendingDeletesLoaded(FamilyIdentity identity) async {
    if (!_pendingDeletesUnavailable) return;
    await _restorePendingDeletes(
      identity,
      (await _current()).doc,
      reopened: true,
    );
    if (_pendingDeletesUnavailable) {
      throw const GiftDeleteJournalUnavailable();
    }
  }

  Future<void> _restorePendingDeletes(
    FamilyIdentity identity,
    FamilyDoc doc, {
    bool reopened = false,
  }) async {
    if (!_store.supportsSecretScopes) return;
    final Map<String, GiftDeleteIntent> saved;
    try {
      saved = await _giftDeleteStore.read(identity);
    } on GiftDeleteJournalUnavailable {
      _pendingDeletesUnavailable = true;
      _tellGiftDeleteWork();
      if (ref.mounted) _observeLifecycle();
      return;
    }
    if (!ref.mounted) return;
    _pendingDeletesUnavailable = false;
    final latest = clock.now().add(undoWindow);
    var needsSave = false;
    for (final entry in saved.entries) {
      final id = entry.key;
      var intent = entry.value;
      // A failed Undo may have left the original intent on disk while the
      // publication was saved in the common document.
      final published = _commonV4ForDeleteNotices
          ? _commonV4GiftPublication(doc, id, intent)
          : null;
      if (published != null) {
        intent = intent.copyWith(publishedId: published);
        needsSave = true;
      }
      if (intent.expiresAt.isAfter(latest)) {
        intent = intent.copyWith(expiresAt: latest);
        needsSave = true;
      }
      _scheduleDelete(id, intent);
    }
    if (reopened) _reopenedDeletes.addAll(saved.keys);
    _tellGiftDeleteWork();
    if (needsSave) {
      _pendingDeletesDirty = true;
      try {
        await _savePendingDeletes(identity);
      } on Object {
        // Use the restored intentions now. Retry persisting them on the next
        // journal write, resume or generation change.
      }
    }
  }

  void _scheduleDelete(String id, GiftDeleteIntent intent) {
    _pending[id] = intent;
    _tellGiftDeleteWork();
    ref.invalidate(pendingGiftDeleteCheckProvider);
    late final Timer timer;
    timer = Timer(intent.expiresAt.difference(clock.now()), () {
      if (!ref.mounted) return;
      _reportDeleteFailure(
        () => _protectionSerial(() async {
          if (identical(_deleteTimers[id], timer)) {
            await _commitPendingDelete(id);
          }
        }),
        id: id,
      ).ignore();
    });
    _deleteTimers[id] = timer;
    _observeLifecycle();
  }

  Future<void> _reportDeleteFailure(
    Future<void> Function() action, {
    String? id,
  }) async {
    try {
      await action();
    } on Object {
      if (!ref.mounted) return;
      if (await _usesCommonV4()) {
        final visible = await visiblePendingGiftDeletes();
        if (id == null
            ? visible.isEmpty
            : !visible.containsKey(_pending[id]?.publishedId ?? id)) {
          return;
        }
      }
      if (ref.mounted) ref.read(giftDeleteFailureProvider.notifier).report();
    }
  }

  /// Guarda las lápidas pendientes. Se retiran del registro una vez guardadas.
  Future<void> flushPendingDeletes({bool expiredOnly = false}) =>
      _protectionSerial(() async {
        final identity = (await _current()).identity;
        if (identity == null) return;
        await _ensurePendingDeletesLoaded(identity);
        Object? firstError;
        StackTrace? firstTrace;
        for (final id in _pending.keys.toList()) {
          final intent = _pending[id];
          if (intent != null &&
              !_cancellingDeletes.contains(id) &&
              (!expiredOnly || !clock.now().isBefore(intent.expiresAt))) {
            try {
              await _commitPendingDelete(id);
            } catch (error, trace) {
              firstError ??= error;
              firstTrace ??= trace;
            }
          }
        }
        if (firstError != null) {
          Error.throwWithStackTrace(firstError, firstTrace!);
        }
        if (_pendingDeletesDirty) await _savePendingDeletes(identity);
      });

  Future<void> _commitPendingDelete(String id) async {
    if (_cancellingDeletes.contains(id)) return;
    final current = await _requireFamily();
    final awaitingPolicy = await _followRemoteGiftPublications(
      current,
      current.doc,
    );
    final intent = _pending[id];
    if (intent == null || awaitingPolicy.containsKey(id)) return;
    await _finishPendingDelete(current, id, intent);
  }

  Future<void> _finishPendingDelete(
    FamilyState current,
    String id,
    GiftDeleteIntent intent,
  ) async {
    if (!await _commitGiftDeletion(current, id, intent)) return;
    if (!ref.mounted) return;
    // The tombstone is durable. A failed cleanup can replay without
    // rewriting the tombstone or resurrecting the gift.
    _forgetPendingDelete(id);
    _pendingDeletesDirty = true;
    await _savePendingDeletes(current.identity!);
  }

  Future<bool> _commitGiftDeletion(
    FamilyState current,
    String id,
    GiftDeleteIntent intent,
  ) async {
    if (await _usesCommonV4()) {
      final view = await _personView(current.doc);
      if (!view.canWrite) return false;
      var doc = current.doc;
      final source = _visibleDeleteCollection(view, id, id, intent);
      final publishedId =
          intent.publishedId ??
          (source == Collections.surprises
              ? _commonV4PublishedId(
                  doc.listId,
                  intent.recipientId,
                  id,
                  intent.publishSalt ?? '',
                )
              : null);
      final deletedIds = <String>[];
      for (final giftId in {id, ?publishedId}) {
        final collection = _visibleDeleteCollection(view, giftId, id, intent);
        if (collection != null) {
          doc = doc.deleteCommonGift(_clock!, collection, giftId);
          deletedIds.add(giftId);
        }
      }
      if (identical(doc, current.doc) &&
          view.ownPeople.contains(intent.recipientId)) {
        return false;
      }
      // The deterministic publication can arrive after the undo window
      // expires. Commit both tombstones together when its ID is still free.
      if (publishedId != null &&
          !view.ownPeople.contains(intent.recipientId) &&
          !doc.hasGiftRecipientConflict(publishedId) &&
          doc.collections[Collections.gifts]?.containsKey(publishedId) !=
              true &&
          doc.collections[Collections.surprises]?.containsKey(publishedId) !=
              true) {
        doc = doc.delete(_clock!, Collections.gifts, publishedId);
      }
      await _saveCommonV4(current, doc);
      if (ref.mounted) {
        for (final deletedId in deletedIds) {
          ref.read(recentlyDeletedProvider.notifier).add(deletedId);
        }
      }
      return true;
    }
    // Somebody moved it to the viewer in the meantime. It is not the gift they
    // deleted any more: keep it, as RG 4 does, and settle the intent.
    if (await _movedOutOfSight(current, id)) return true;
    await _commitGiftId(current, id, intent.recipientId);
    if (intent.publishedId case final publishedId? when ref.mounted) {
      // The correspondence may have been saved before the matching common.
      // Tombstone this ID even if the public record arrives on a later sync,
      // but not if it has been moved to the viewer: writing there throws, and
      // it would stop every later round.
      final latest = await _current();
      if (await _movedOutOfSight(latest, publishedId)) return true;
      await _commitGiftId(
        latest,
        publishedId,
        intent.recipientId,
        published: true,
      );
    }
    return true;
  }

  String? _visibleDeleteCollection(
    PersonView view,
    String id,
    String originalId,
    GiftDeleteIntent intent,
  ) {
    final collection = view.giftCollection(id);
    if (view.giftRecord(id)?['recipientId'] != intent.recipientId ||
        (id == originalId &&
            intent.commonCollection == Collections.surprises &&
            collection == Collections.gifts)) {
      return null;
    }
    return collection;
  }

  Future<void> _commitGiftId(
    FamilyState current,
    String id,
    String recipientId, {
    bool published = false,
  }) async {
    final deletedSecret = await _deleteSecretGiftNow(
      id,
      current: current,
      pendingRecipient: recipientId,
    );
    final record = current.doc.record(Collections.gifts, id);
    if (deletedSecret || (record?.isDeleted ?? !published)) return;
    final doc = current.doc.delete(_clock!, Collections.gifts, id);
    await _store.saveDoc(doc);
    if (!ref.mounted) return;
    ref.read(recentlyDeletedProvider.notifier).add(id);
    state = AsyncData(current._withPublicChanges(doc: _store.savedDoc(doc)));
  }

  Future<void> _savePendingDeletes(
    FamilyIdentity identity, {
    Map<String, GiftDeleteIntent> additions = const {},
  }) async {
    await _giftDeleteStore.save(identity, {
      for (final entry in _pending.entries)
        if (!_cancellingDeletes.contains(entry.key)) entry.key: entry.value,
      ...additions,
    });
    for (final id in _cancellingDeletes) {
      _forgetPendingDelete(id);
    }
    _cancellingDeletes.clear();
    _pendingDeletesDirty = false;
    _tellGiftDeleteWork();
  }

  void _forgetPendingDelete(String id) {
    _reopenedDeletes.remove(id);
    _pending.remove(id);
    _deleteTimers.remove(id)?.cancel();
    ref.invalidate(pendingGiftDeleteCheckProvider);
  }

  void _observeLifecycle() {
    if (_deleteObserver != null) {
      return;
    }
    try {
      final observer = _RetryDeletesOnResume(this);
      WidgetsBinding.instance.addObserver(observer);
      _deleteObserver = observer;
    } on Object {
      // Sin motor de widgets (pruebas de lógica): solo manda el temporizador.
    }
  }

  void _dropPending() {
    _personViews = PersonViewCache();
    for (final timer in _deleteTimers.values) {
      timer.cancel();
    }
    _deleteTimers.clear();
    _reopenedDeletes.clear();
    _pending.clear();
    _cancellingDeletes.clear();
    _pendingDeletesDirty = false;
    _pendingDeletesUnavailable = false;
    final observer = _deleteObserver;
    if (observer != null) {
      WidgetsBinding.instance.removeObserver(observer);
      _deleteObserver = null;
    }
  }

  /// Elimina a una persona para siempre: su registro pasa a lápida (sin
  /// nombre, notas ni fecha), y también todos sus regalos, sus deseos y su
  /// ocasión de cumpleaños. Si era quien había pedido otros regalos, ese
  /// dato se borra de ellos. No hace nada si no existe o ya está eliminada.
  ///
  /// Lanza [DevicePersonException] (y no escribe nada) si es la persona de
  /// un móvil de la familia y [V2RevokedException] si han quitado este móvil.
  Future<void> deleteRecipient(String id, {DeleteImpact? expectedImpact}) =>
      _deleteWithCascade(
        id,
        DeleteImpact.ofRecipient,
        expectedImpact: expectedImpact,
        person: true,
      );

  /// Deletes one original giver record and clears its gift assignments.
  /// This is the unit displayed by a row in Settings and Archive.
  /// Pass the impact shown in the dialog as [expectedImpact]. A changed set
  /// raises [DeleteImpactChanged] before either the common or a scope is saved.
  /// A reader without wish-plan support can block the cascade with
  /// [WishPlanError.devicesNeedUpdate]. A removed phone throws
  /// [V2RevokedException].
  Future<void> deleteGiverAlias(String id, {DeleteImpact? expectedImpact}) =>
      _deleteWithCascade(
        id,
        DeleteImpact.ofGiverAlias,
        expectedImpact: expectedImpact,
      );

  /// Deletes one original giver record. See [deleteGiverAlias].
  Future<void> deleteGiver(String id) => deleteGiverAlias(id);

  /// Deletes every alias in a grouped column after confirming its impact.
  Future<void> deleteGiverColumn(
    String id, {
    required DeleteImpact expectedImpact,
  }) => _deleteWithCascade(
    id,
    DeleteImpact.ofGiverColumn,
    expectedImpact: expectedImpact,
  );

  /// The gifts, requests, birthday and giver history relevant to confirmation.
  Future<DeleteImpact> recipientDeleteImpact(String id) =>
      _deleteImpact(id, DeleteImpact.ofRecipient, person: true);

  /// The record and gifts that can be named in an original row's confirmation.
  Future<DeleteImpact> giverAliasDeleteImpact(String id) =>
      _deleteImpact(id, DeleteImpact.ofGiverAlias);

  /// The aliases and gifts that can be named in a grouped column's confirmation.
  Future<DeleteImpact> giverColumnDeleteImpact(String id) =>
      _deleteImpact(id, DeleteImpact.ofGiverColumn);

  Future<DeleteImpact> _deleteImpact(
    String id,
    DeleteImpact Function(FamilyView, String) impactOf, {
    bool person = false,
  }) => _protectionSerial(() async {
    final current = await _current();
    final doc = await _store.cascadeDoc(current.doc);
    Future<DeleteImpact> readImpact() async {
      final impact = impactOf(
        await _authorizedView(doc, includePending: true),
        id,
      );
      return impact.withPlans(
        await _affectedPlanIds(doc, person ? id : null, {
          if (!person) id,
          for (final giver in impact.affectedAliases) giver.id,
        }),
      );
    }

    final wasRevoked = await syncServiceRevoked(ref);
    final impact = await readImpact();
    return !wasRevoked && await syncServiceRevoked(ref) ? readImpact() : impact;
  });

  // See the latest authorized impact inside the same queue as the write.
  Future<void> _deleteWithCascade(
    String id,
    DeleteImpact Function(FamilyView, String) impactOf, {
    required DeleteImpact? expectedImpact,
    bool person = false,
  }) => _protectionSerial(() async {
    final current = await _requireFamily();
    final before = await _store.cascadeDoc(current.doc);
    final commonV4 = await _usesCommonV4();
    final canWrite = !commonV4 || (await _personView(before)).canWrite;
    if (await syncServiceRevoked(ref)) throw const V2RevokedException();
    if (!canWrite) return;
    final collection = person ? Collections.recipients : Collections.givers;
    final impact = impactOf(
      await _authorizedView(before, includePending: true),
      id,
    );
    final aliases = {
      if (!person) id,
      for (final giver in impact.affectedAliases) giver.id,
    };
    final withPlans = impact.withPlans(
      await _affectedPlanIds(before, person ? id : null, aliases),
    );
    if (await syncServiceRevoked(ref)) throw const V2RevokedException();
    if (expectedImpact != null && !expectedImpact.matches(withPlans)) {
      throw DeleteImpactChanged(withPlans);
    }
    if (_isGone(before, collection, id)) return;
    if (person) await _refuseDevicePerson(before, id);
    final clock = _makeEditClock(node: _clock!.node, last: _clock!.last);
    final latest = _store.latestStoredStamp(before);
    if (latest != null && latest > clock.last) clock.receive(latest);
    // A live giver can have gift references before all its required fields
    // have arrived. Its id may be absent from the confirmation view
    // (see `aliases` above).
    FamilyDoc changeGifts(FamilyDoc doc, HlcClock clock) =>
        _cascadeGiftReferences(
          doc,
          clock,
          person ? id : null,
          aliases,
          commonV4: commonV4,
        );
    var next = changeGifts(before, clock);
    if (person) {
      // Preserve the person's last name and color in their giver history.
      next = reconcileGiverCopies(next, clock, onlyPersonId: id);
      for (final record in _live(before, Collections.occasions)) {
        if (record['kind'] == OccasionKind.birthday.name &&
            record['recipientId'] == id) {
          next = next.delete(clock, Collections.occasions, record.id);
        }
      }
      next = next.deleteRecipientWithWishes(clock, id);
    }
    for (final alias in aliases) {
      next = next.delete(clock, collection, alias);
    }
    // A protected cascade can be replayed from its journal after an error.
    if (person && _store.supportsSecretScopes) _recipientPurgePending = true;
    final protected =
        !commonV4 && await _saveProtectedCascade(before, next, changeGifts);
    if (!protected) await _store.saveCascadeDoc(before, next);
    _clock = clock;
    state = AsyncData(
      current.copyWith(
        doc: _store.savedDoc(next),
        protectionRevision: current.protectionRevision + (protected ? 1 : 0),
      ),
    );
    if (person) await _purgeRecipientScopes(next);
  });

  FamilyDoc _cascadeGiftReferences(
    FamilyDoc doc,
    HlcClock clock,
    String? personId,
    Set<String> aliases, {
    bool commonV4 = false,
  }) {
    var next = doc;
    for (final collection in [
      Collections.gifts,
      if (commonV4) Collections.surprises,
    ]) {
      for (final record in _live(doc, collection)) {
        if (personId != null && record['recipientId'] == personId) {
          next = commonV4 && !_store.durableGiftDeletes
              ? next.deleteCommonGift(
                  clock,
                  collection,
                  record.id,
                  person: personId,
                )
              : next.delete(clock, collection, record.id);
          continue;
        }
        final by = RequestedBy.fromFields(record['requestedBy']);
        final fields = <String, Object?>{
          if (personId != null &&
              by is RequestedByRecipient &&
              by.recipientId == personId)
            'requestedBy': null,
          if (aliases.contains(record['giverId'])) 'giverId': null,
        };
        if (fields.isNotEmpty) {
          next = next.setChanged(clock, collection, record.id, fields);
        }
      }
    }
    // Wish plans (ADR 0010) live in the secret scopes and get the same
    // treatment: a deleted person's plans are deleted; a deleted giver is
    // cleared from the plans that name it.
    if (personId != null) {
      next = tombstoneRecipientWishPlans(next, clock, personId);
    }
    for (final record in _live(next, ScopeCollections.wishPlans)) {
      if (aliases.contains(record['giverId'])) {
        next = next.setChanged(clock, ScopeCollections.wishPlans, record.id, {
          'giverId': null,
        });
      }
    }
    return next;
  }

  /// Elimina una ocasión para siempre: su registro pasa a lápida. Sus regalos
  /// no se borran: se quedan sin ocasión (siguen con su persona). No hace
  /// nada si no existe o ya está eliminada.
  Future<void> deleteOccasion(String id) => _commit((doc, clock) {
    if (_isGone(doc, Collections.occasions, id)) {
      return doc;
    }
    var next = doc;
    for (final record in _live(doc, Collections.gifts)) {
      if (record['occasionId'] == id) {
        next = next.setChanged(clock, Collections.gifts, record.id, {
          'occasionId': null,
        });
      }
    }
    return next.delete(clock, Collections.occasions, id);
  }, cascade: true);

  // ------------------------------------------------------- primer uso

  /// Crea las ocasiones de serie: las fijas que elija el usuario y un
  /// cumpleaños por cada persona con fecha.
  ///
  /// [kinds] son las fijas elegidas (Tió, Papá Noel, Reyes); sin ellas, las
  /// que se proponen para [region] (`ES`, `ES-CT`...). Los ids son fijos
  /// (`seed-tio`...), así que si dos móviles lo hacen no se duplican, y lo
  /// que ya existe no se toca.
  ///
  /// No guardan nombre (`name` vacío): cada móvil lo pone en su idioma al
  /// mostrarlas, según el tipo y, en los cumpleaños, la persona.
  Future<void> seedDefaultOccasions(
    String region, {
    Set<OccasionKind>? kinds,
  }) => _commit((doc, clock) => _withSeedOccasions(doc, clock, region, kinds));

  FamilyDoc _withSeedOccasions(
    FamilyDoc doc,
    HlcClock clock,
    String region,
    Set<OccasionKind>? kinds,
  ) {
    final chosen = kinds ?? suggestedOccasionKinds(region);
    var next = doc;
    final fixed = <(OccasionKind, int, int)>[
      (OccasionKind.tio, 12, 24),
      (OccasionKind.santa, 12, 25),
      (OccasionKind.kings, 1, 6),
    ];
    for (final (kind, month, day) in fixed) {
      if (!chosen.contains(kind)) {
        continue;
      }
      next = _createOccasion(
        next,
        clock,
        Occasion(
          id: 'seed-${kind.name}',
          kind: kind,
          rawKind: kind.name,
          name: kSeedOccasionName,
          month: month,
          day: day,
          recurring: true,
          archived: false,
        ),
      );
    }
    return _addBirthdays(next, clock);
  }

  /// Crea la ocasión de cumpleaños de cada persona con fecha que todavía no
  /// la tenga.
  Future<void> ensureBirthdayOccasions() =>
      _commit((doc, clock) => _addBirthdays(doc, clock));

  FamilyDoc _addBirthdays(FamilyDoc doc, HlcClock clock) {
    var next = doc;
    final view = FamilyView.fromDoc(doc);
    for (final recipient in view.recipients) {
      final month = recipient.birthMonth;
      final day = recipient.birthDay;
      if (month == null || day == null || recipient.archived) {
        continue;
      }
      final hasOne = view.occasions.any(
        (o) => o.kind == OccasionKind.birthday && o.recipientId == recipient.id,
      );
      if (hasOne) {
        continue;
      }
      next = _createOccasion(
        next,
        clock,
        _birthdayOccasion(recipient.id, month, day),
      );
    }
    return next;
  }

  /// Crea la ocasión solo si no existe ya un registro con ese id.
  FamilyDoc _createOccasion(FamilyDoc doc, HlcClock clock, Occasion occasion) {
    if (doc.record(Collections.occasions, occasion.id) != null) {
      return doc;
    }
    return doc.set(
      clock,
      Collections.occasions,
      occasion.id,
      _newOccasionFields(occasion),
    );
  }
}

/// Reintenta los borrados vencidos al volver al primer plano.
class _RetryDeletesOnResume with WidgetsBindingObserver {
  _RetryDeletesOnResume(this._controller);

  final FamilyController _controller;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        _controller.hasPendingGiftDeleteWork) {
      _controller
          ._reportDeleteFailure(
            () => _controller.flushPendingDeletes(expiredOnly: true),
          )
          .ignore();
    }
  }
}

/// Si el registro existe y no es una lápida.
bool _isAlive(FamilyDoc doc, String collection, String id) {
  final record = doc.record(collection, id);
  return record != null && !record.isDeleted;
}

/// Si el registro existe y es una lápida.
bool _isDeletedRecord(FamilyDoc doc, String collection, String id) =>
    doc.record(collection, id)?.isDeleted ?? false;

/// Si el registro no existe o ya es una lápida.
bool _isGone(FamilyDoc doc, String collection, String id) {
  final record = doc.record(collection, id);
  return record == null || record.isDeleted;
}

/// Los registros vivos (no lápidas) de una colección.
Iterable<SyncRecord> _live(FamilyDoc doc, String collection) => [
  for (final record
      in doc.collections[collection]?.values ?? const <SyncRecord>[])
    if (!record.isDeleted) record,
];

/// Escribe en un registro solo los campos de [fields] cuyo valor cambia, con
/// `FamilyDoc.setChanged`. Si no cambia nada devuelve el mismo [doc]. Con
/// [onlyExisting], un registro que no existe o está borrado no se toca.
FamilyDoc _writeChanged(
  FamilyDoc doc,
  HlcClock clock,
  String collection,
  String id,
  Map<String, Object?> fields, {
  bool onlyExisting = false,
}) {
  if (onlyExisting) {
    final current = doc.record(collection, id);
    if (current == null || current.isDeleted) {
      return doc;
    }
  }
  return doc.setChanged(clock, collection, id, fields);
}

Map<String, Object?> _occasionDateFields(Occasion occasion) => {
  'month': occasion.month,
  'day': occasion.day,
  'year': occasion.year,
  'recurring': occasion.recurring,
};

Map<String, Object?> _newOccasionFields(Occasion occasion) =>
    occasion.toFields()
      ..removeWhere((key, value) => value == null && key != 'year');

Occasion _birthdayOccasion(String recipientId, int month, int day) => Occasion(
  id: 'birthday-$recipientId',
  kind: OccasionKind.birthday,
  rawKind: OccasionKind.birthday.name,
  name: kSeedOccasionName,
  month: month,
  day: day,
  recurring: true,
  recipientId: recipientId,
  archived: false,
);

/// Controlador de la familia.
final familyControllerProvider =
    AsyncNotifierProvider<FamilyController, FamilyState>(FamilyController.new);

/// Whether the local delete journal still needs work, without gift details.
/// The family controller writes it, so it cannot depend on that controller.
final pendingGiftDeleteWorkProvider =
    NotifierProvider<PendingGiftDeleteWork, bool>(PendingGiftDeleteWork.new);

class PendingGiftDeleteWork extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool pending) => state = pending;
}

/// Whether a visible gift is still awaiting its deletion.
///
/// The controller invalidates it, so it cannot depend on that controller: it
/// asks for it when the question is made. With a dependency, deleting a gift
/// while a list of celebrations was alive failed Riverpod's cycle check.
final pendingGiftDeleteCheckProvider = Provider<bool Function(String)>((ref) {
  final container = ref.container;
  return (giftId) {
    final controller = container.read(familyControllerProvider.notifier);
    return controller._pendingDeleteId(giftId) != null ||
        controller._deleteIntents.containsKey(giftId);
  };
});
