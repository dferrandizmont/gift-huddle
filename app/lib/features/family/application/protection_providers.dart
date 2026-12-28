import 'dart:async';
import 'dart:convert';
import 'dart:developer' show TimelineTask;

import 'package:clock/clock.dart';
import 'package:cryptography/dart.dart' show DartSha256;
import 'package:flutter/foundation.dart' show mapEquals, setEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/motion/animated_rows.dart' show recentlyDeletedProvider;
import '../../../core/sync/access_policy.dart';
import '../../../core/sync/device_registry.dart';
import '../../../core/sync/family_doc.dart';
import '../../../core/sync/model.dart';
import '../../../core/sync/pairing_v2.dart'
    show syncProtocolOf, kSyncProtocolV2;
import '../../../core/sync/person_view.dart' show PersonViewIdentity;
import '../../../core/sync/protected_doc.dart';
import '../../../core/sync/protected_envelope.dart';
import '../../../core/sync/wish_plan.dart';
import '../../sync/application/sync_controller.dart'
    show
        localRegistryReadProvider,
        localRegistryViewProvider,
        syncProjectionRevokedProvider,
        syncProjectionRevokedViewerProvider,
        syncProjectionWriteProvider;
import '../../sync/data/sync_transport_v2.dart' show kV2MaxSlotsPerWriter;
import '../data/device_keys_store.dart';
import '../data/family_store.dart';
import 'authorized_projection_task.dart';
import 'family_controller.dart';
import 'hidden_gifts.dart';
import 'person_view_provider.dart';
import 'self_recipient_provider.dart' show selfPersonSelectionProvider;

enum PersonProtectionStatus { unprotected, requested, active }

class GiftRecipientAccess {
  const GiftRecipientAccess({
    required this.recipient,
    required this.status,
    required this.canSelect,
    this.reason,
    this.canRequest = false,
    this.requestReason,
    this.viewerIsRecipient = false,
    this.canConfirm = false,
    this.canDeactivate = false,
  });
  final Recipient recipient;
  final PersonProtectionStatus status;
  final bool canSelect;
  final ProtectedPersonReason? reason;
  final bool canRequest;

  /// Why an unprotected recipient cannot have protection requested here.
  final ProtectedPersonReason? requestReason;

  /// Whether this phone is the one assigned to the recipient (display only).
  final bool viewerIsRecipient;
  final bool canConfirm;
  final bool canDeactivate;
  bool get isProtected => status != PersonProtectionStatus.unprotected;
}

/// Own requests are unavailable while the recipient's protection is on.
enum OwnGiftRequestState { allowed, protectionRestricted }

class PendingProtectedGift {
  const PendingProtectedGift(this.personId, this.gift, this.reason);
  final String personId;
  final Gift gift;
  final ProtectedPersonReason reason;
}

class PendingProtectedGiftsRead {
  const PendingProtectedGiftsRead(this.gifts)
    : _authorized = true,
      awaitingApproval = false;

  const PendingProtectedGiftsRead.unavailable({this.awaitingApproval = false})
    : gifts = const [],
      _authorized = false;

  final List<PendingProtectedGift> gifts;
  final bool awaitingApproval;
  final bool _authorized;

  bool confirmedEmpty(String? personId) =>
      _authorized &&
      (personId == null
          ? gifts.isEmpty
          : !gifts.any((gift) => gift.personId == personId));
}

/// While async authorization is loading, remove gifts rather than reusing a
/// previous viewer's data. v1 has no slots but may carry a protection request.
/// [ownPeople] is the screen layer ([ownHiddenPeople]): never their gifts.
FamilyDoc safeCommonProjection(
  FamilyDoc common, {
  bool awaitingV2 = false,
  Set<String> ownPeople = const <String>{},
  Set<String> opened = const <String>{},
}) {
  // Solo cuentan las políticas que dicen «ocultar»: con la protección
  // desactivada (política publicada `hideOwnGifts: false`) los regalos
  // vuelven a verse (revisión de seguridad, lote 6, 3).
  final protected = {
    for (final e in publishedPolicies(common).entries)
      if (e.value.hideOwnGifts && !opened.contains(e.key)) e.key,
    ...ownPeople,
  };
  return FamilyDoc(
    listId: common.listId,
    collections: {
      ...common.collections,
      Collections.gifts: {
        for (final e
            in common.collections[Collections.gifts]?.entries ??
                const <MapEntry<String, SyncRecord>>[])
          if (!awaitingV2 && !protected.contains(e.value['recipientId']))
            e.key: e.value,
      },
    },
  );
}

/// La vista del registro para la capa de pantalla: la de este dispositivo.
/// En el móvil es [localRegistryViewProvider]. La web la sustituye por la
/// suya (su id y su persona, 1.0.6): su vista de siempre está anclada al
/// móvil que verifica las firmas, y con ella `accompanied` y `myPerson`
/// serían los de ese móvil.
final screenRegistryViewProvider = Provider<AsyncValue<RegistryView?>>(
  (ref) => ref.watch(localRegistryViewProvider),
);

/// Capa de pantalla (1.0.6): las personas cuyos regalos no pinta este móvil,
/// la suya mientras esté acompañado ([ownHiddenPeople]). Mientras el
/// registro carga o falla, también la de «Yo» si este móvil está emparejado
/// o conoce otros móviles: ante la duda, se oculta.
final ownHiddenPeopleProvider = Provider<Set<String>>((ref) {
  final family = ref.watch(familyControllerProvider).value;
  final identity = family?.identity;
  if (family == null || identity == null) return const <String>{};
  // La web (revisión final, M1): también las personas del móvil que la
  // conectó, por si ese móvil cambia de persona.
  final extra = ref.read(familyStoreProvider).screenExtraHiddenPeople;
  if (extra.isNotEmpty) {
    return {...ref.watch(ownHiddenOfDeviceProvider), ...extra};
  }
  return ref.watch(ownHiddenOfDeviceProvider);
});

/// [ownHiddenPeopleProvider] sin lo que añade la web. No lo leas directamente:
/// es público solo para que el corte a RG 4 lo vuelva a calcular.
final ownHiddenOfDeviceProvider = Provider<Set<String>>((ref) {
  final family = ref.watch(familyControllerProvider).value;
  final identity = family?.identity;
  if (family == null || identity == null) return const <String>{};
  if (ref.read(familyControllerProvider.notifier).usesCommon4IdentityRules) {
    final snapshot = ref.watch(personViewProvider).value?.snapshot;
    if (snapshot != null && snapshot.viewer == viewerKeyOf(identity)) {
      return snapshot.view.ownPeople;
    }
    // Mientras llega la primera vista RG 4, tampoco lo de quien fue antes este
    // móvil según sus propias fichas.
    final view = ref.watch(screenRegistryViewProvider).value;
    return {
      ...identity.formerSelf,
      ?identity.selfRecipientId,
      if (view != null) ...PersonViewIdentity.formerPeopleOf(view),
    };
  }
  final registry = ref.watch(screenRegistryViewProvider);
  final fallback = ownHiddenPeople(
    view: null,
    selfRecipientId: identity.selfRecipientId,
    paired: identity.paired || family.otherDevicePeople.isNotEmpty,
    formerSelf: identity.formerSelf,
  );
  if (registry.isLoading || registry.hasError || !registry.hasValue) {
    return {
      ...fallback,
      if (registry.hasValue)
        ...ownHiddenPeople(
          view: registry.value,
          selfRecipientId: identity.selfRecipientId,
          paired: identity.paired,
          formerSelf: identity.formerSelf,
        ),
    };
  }
  final view = registry.value;
  if (view == null) return fallback;
  return ownHiddenPeople(
    view: view,
    selfRecipientId: identity.selfRecipientId,
    paired: identity.paired,
    formerSelf: identity.formerSelf,
  );
});

class _ProjectionInputs {
  _ProjectionInputs(
    this.view,
    this.slots,
    this.keyring,
    this.scopes,
    this.revoked,
  );

  final RegistryView view;
  final SlotSet slots;
  final SurpriseKeyring keyring;
  final Map<String, FamilyDoc> scopes;
  final bool revoked;

  ({Set<String> ownPeople, bool alone}) screenFor(FamilyIdentity? identity) {
    final paired = identity?.paired ?? false;
    return (
      ownPeople: ownHiddenPeople(
        view: view,
        selfRecipientId: identity?.selfRecipientId,
        paired: paired,
        formerSelf: identity?.formerSelf ?? const <String>{},
      ),
      alone: ownProtectionLifted(view: view, paired: paired),
    );
  }

  late final _keyringRevision = const DartSha256().hashSync(
    utf8.encode(jsonEncode(keyring.toJson())),
  );
  bool _sameScopes(Map<String, FamilyDoc> other) =>
      scopes.length == other.length &&
      scopes.entries.every((entry) {
        final previous = other[entry.key];
        return previous != null && entry.value.sameContents(previous);
      });

  bool samePermissions(
    _ProjectionInputs other, {
    bool verifiedWrites = false,
  }) =>
      identical(this, other) ||
      (revoked == other.revoked &&
          view.self.recordDigest == other.view.self.recordDigest &&
          setEquals(view.livePeople, other.view.livePeople) &&
          view.registry.sameAs(other.view.registry) &&
          _keyringRevision == other._keyringRevision &&
          // Un slot nuevo también puede cambiar la política autenticada.
          (verifiedWrites ||
              (identical(slots, other.slots) && _sameScopes(other.scopes))));
}

final _projectionInputsProvider = FutureProvider<_ProjectionInputs?>((
  ref,
) async {
  ref.watch(
    familyControllerProvider.select(
      (state) => (
        state.value?.authorizationRevision,
        state.value?.protectedGiftTombstones,
      ),
    ),
  );
  final family = ref.read(familyControllerProvider).value;
  final store = ref.read(familyStoreProvider);
  if (family == null || !store.supportsSecretScopes) return null;
  final updatingList = ref.watch(
    syncProjectionWriteProvider.select((write) => write.updatingList),
  );
  if (updatingList == family.doc.listId) {
    // Los editores esperan la autorización vigente mientras se escriben los
    // ámbitos. Al terminar, el estado de sincronización invalida esta lectura.
    final pending = Completer<_ProjectionInputs?>();
    ref.onDispose(() => pending.complete(null));
    return pending.future;
  }
  // Sin una vista verificada no hay ámbitos que abrir ni revocación que leer.
  // Conserva el tipo de error del registro para la política de reintentos.
  final view = await ref.watch(localRegistryViewProvider.future);
  if (view == null) return null;
  final revoked = await ref.watch(syncProjectionRevokedProvider.future);
  final slots = await store.readSlots();
  final keyring = await ref
      .read(deviceKeysStoreProvider)
      .readKeyring(family.doc.listId);
  final local = <String, FamilyDoc>{};
  if (!revoked) {
    for (final person in keyring.people) {
      if (!view.selfEntitled(person)) continue;
      final scope = await store.readScope(person);
      if (scope != null) local[person] = scope;
    }
  }
  return _ProjectionInputs(view, slots, keyring, local, revoked);
});

final authorizedProjectionProvider = FutureProvider<AuthorizedProjection?>((
  ref,
) async {
  final family = ref.watch(familyControllerProvider).value;
  if (family == null || !ref.read(familyStoreProvider).supportsSecretScopes) {
    return null;
  }
  // RG 4: todo sale de la vista de esta identidad.
  final v4 = await _readPersonView(ref);
  if (v4 != null) {
    return v4.toProjection(extraLocked: ref.watch(_stableOwnHiddenProvider));
  }
  final timeline = TimelineTask()..start('authorizedProjectionProvider');
  try {
    final inputs = await ref.watch(_projectionInputsProvider.future);
    if (inputs == null) return null;
    final _ProjectionInputs(:view, :slots, :keyring, :scopes, :revoked) =
        inputs;
    timeline.instant('projection inputs ready');
    final store = ref.read(familyStoreProvider);
    final (:ownPeople, :alone) = inputs.screenFor(family.identity);
    return await store.runFamilyTask(
      authorizedProjectionTask(
        common: family.doc,
        slots: slots,
        keyring: keyring,
        view: view,
        includeArchived: true,
        hiddenGiftIds: family.hiddenGiftIds,
        localScopes: scopes,
        allowSecretScopes: !revoked,
        ownPeople: ownPeople,
        alone: alone,
      ),
    );
  } finally {
    timeline.finish();
  }
});

/// La vista RG 4 de ahora, o `null` en el formato anterior. Se calcula en el
/// momento: quien la pide ya se vuelve a ejecutar cuando cambia la familia.
Future<PersonViewSnapshot?> _readPersonView(Ref ref) async =>
    (await readPersonViewNow(ref)).snapshot;

/// Qué se sabe del formato de la familia para pintar: [unknown] mientras no
/// hay una vista fiable de esta identidad (se cierra todo), [legacy] hasta el
/// corte y [v4] con la proyección de la `PersonView`.
enum _ReadMode { unknown, legacy, v4 }

class _V4Read {
  const _V4Read(this.mode, [this.projection]);
  final _ReadMode mode;
  final AuthorizedProjection? projection;
}

/// La proyección RG 4, compartida por todos los que pintan. Mientras la vista
/// recarga se conserva solo si es de la misma identidad; si cambia quién mira
/// (otro «Yo», otro móvil, otra lista), no se pinta ni un fotograma de la
/// anterior.
final _v4ReadProvider = Provider<_V4Read>((ref) {
  if (!ref.read(familyStoreProvider).supportsSecretScopes) {
    return const _V4Read(_ReadMode.legacy);
  }
  final async = ref.watch(personViewProvider);
  final identity = ref.watch(
    familyControllerProvider.select((state) => state.value?.identity),
  );
  if (async.hasError) return const _V4Read(_ReadMode.unknown);
  final snapshot = async.value?.snapshot;
  if (snapshot == null) {
    return ref.read(familyControllerProvider.notifier).usesCommon4IdentityRules
        ? const _V4Read(_ReadMode.unknown)
        : const _V4Read(_ReadMode.legacy);
  }
  if (identity == null || snapshot.viewer != viewerKeyOf(identity)) {
    return const _V4Read(_ReadMode.unknown);
  }
  if (snapshot.view.hasApprovedIdentity &&
      ref.watch(syncProjectionRevokedViewerProvider) ==
          (identity.listId, identity.node)) {
    final revoked = ref.watch(syncProjectionRevokedProvider);
    if (revoked.isLoading || revoked.asData?.value != false) {
      return const _V4Read(_ReadMode.unknown);
    }
  }
  final person = snapshot.view.personId;
  if (person != null && snapshot.view.hasApprovedIdentity) {
    final live = ref.watch(
      familyControllerProvider.select(
        (state) =>
            state.value?.doc
                .record(Collections.recipients, person)
                ?.isDeleted ==
            false,
      ),
    );
    if (!live) return const _V4Read(_ReadMode.unknown);
  }
  return _V4Read(
    _ReadMode.v4,
    snapshot.toProjection(extraLocked: ref.watch(_stableOwnHiddenProvider)),
  );
});

/// Shares the typed view if it already reflects the pending deletes.
FamilyView? common4ProjectedFamilyView(
  Ref ref,
  FamilyDoc doc,
  Set<String> hiddenGiftIds,
) {
  final projection = ref.read(_v4ReadProvider).projection;
  if (projection == null ||
      !identical(projection.doc, doc) ||
      hiddenGiftIds.any((id) => doc.record(Collections.gifts, id) != null)) {
    return null;
  }
  return projection.view;
}

/// Las personas cuyo bloque fijo se llama «Sorpresas» (ADR 0010 y 0011): las
/// de esta identidad. En RG 4 todo bloque cerrado es de ese tipo; antes del
/// corte, solo los de la capa de pantalla ([ownHiddenPeopleProvider]).
final surprisesBlockPeopleProvider = Provider<Set<String>>((ref) {
  final own = ref.watch(_stableOwnHiddenProvider);
  if (!ref.watch(isCommonV4ViewProvider)) return own;
  return {for (final block in ref.watch(secretBlocksProvider)) block.personId};
});

/// Si lo que se pinta sale ya de la `PersonView` (RG 4).
final isCommonV4ViewProvider = Provider<bool>(
  (ref) =>
      ref.watch(_v4ReadProvider.select((read) => read.mode)) == _ReadMode.v4,
);

/// [ownHiddenPeopleProvider] sin emitir otra vez cuando solo cambia la
/// instancia del conjunto.
final _stableOwnHiddenProvider = Provider<Set<String>>((ref) {
  final key = ref.watch(
    ownHiddenPeopleProvider.select((people) => ([...people]..sort()).join('|')),
  );
  return key.isEmpty ? const <String>{} : key.split('|').toSet();
});

/// La última proyección que se pintó y de quién era.
class _RetainedProjection {
  (String, String, String?, bool, String)? viewer;
  _ProjectionInputs? inputs;
  FamilyDoc? common;
  Set<String>? hiddenGiftIds;
  Object? familyAuthorization;
  Object? syncAuthorization;
  Object? syncAccess;
  (String, Object)? syncRevision;
  Map<String, FamilyDoc>? protectedGiftTombstones;
  AuthorizedProjection? value;

  /// Regalos cuyo borrado ya se ha guardado en este móvil desde entonces.
  final deletedGiftIds = <String>{};

  /// Lo que ya se ha retirado de [value]. No vuelve hasta que se verifica una
  /// proyección nueva, aunque la causa deje de poder leerse por el camino.
  final withheldPeople = <String>{};
  final withheldGiftIds = <String>{};
}

final _retainedProjection = Provider<_RetainedProjection>(
  (ref) => _RetainedProjection(),
);

/// Lo que se pinta y si le falta algo mientras llega la proyección nueva.
typedef _PaintedRead = ({AuthorizedProjection? projection, bool withheld});

const _PaintedRead _nothingPainted = (projection: null, withheld: false);

/// Lo que se pinta mientras se guarda material nuevo o termina el isolate.
///
/// La última proyección verificada sigue en pantalla, **entera y sin mezclar**,
/// hasta que la nueva la sustituye de una vez: durante la espera nunca entra
/// nada nuevo, solo puede salir. Sale todo si cambia quién mira, si el
/// registro cambia, si este móvil pierde el acceso o si algo falla
/// ([ProjectionChange.access]); y salen los regalos sueltos que lo ya leído
/// quita a este espectador ([_withheldFrom]). Que los contenidos sean otros
/// no es motivo para ocultar: hasta que se abren, este móvil no sabe más que
/// antes de recibirlos.
///
/// Un cambio solo del común se compone con los ámbitos ya abiertos si los
/// permisos siguen siendo los mismos.
final _paintedReadProvider = Provider<_PaintedRead>((ref) {
  final current = ref.watch(familyControllerProvider);
  if (current.isLoading || current.hasError) return _nothingPainted;
  final family = current.value;
  final retained = ref.read(_retainedProjection);
  final v4 = ref.watch(_v4ReadProvider);
  switch (v4.mode) {
    case _ReadMode.v4:
      // Desde el corte manda la vista RG 4: lo anterior ya no se reutiliza.
      retained.value = null;
      return (projection: v4.projection, withheld: false);
    case _ReadMode.unknown:
      // Sin vista de esta identidad no se pinta nada del documento, salvo
      // lo que ya se veía mientras llega la primera después del corte.
      final first = ref.watch(personViewProvider);
      if (first.hasError || first.value?.snapshot != null) {
        return _nothingPainted;
      }
    case _ReadMode.legacy:
      break;
  }
  final projected = ref.watch(authorizedProjectionProvider);
  final write = ref.watch(syncProjectionWriteProvider);
  final updating =
      write.updatingList != null && write.updatingList == family?.doc.listId;
  final identity = family?.identity;
  final own = ref.watch(ownHiddenPeopleProvider);
  final viewer = identity == null
      ? null
      : (
          identity.listId,
          identity.node,
          identity.selfRecipientId,
          identity.paired,
          ([...identity.formerSelf]..sort()).join(','),
        );
  final registry = ref.watch(localRegistryViewProvider);
  final revoked = ref.watch(syncProjectionRevokedProvider);
  final revokedViewer = ref.watch(syncProjectionRevokedViewerProvider);
  final currentInputs = ref.watch(_projectionInputsProvider);
  final inputsKnown =
      !registry.isLoading &&
      !registry.hasError &&
      registry.hasValue &&
      !revoked.isLoading &&
      !revoked.hasError &&
      revoked.hasValue &&
      !currentInputs.isLoading &&
      !currentInputs.hasError &&
      currentInputs.hasValue;
  final inputs = currentInputs.value;
  if (v4.mode == _ReadMode.legacy &&
      !updating &&
      !projected.isLoading &&
      !projected.hasError &&
      inputsKnown) {
    final value = projected.value;
    retained
      ..viewer = viewer
      ..inputs = inputs
      ..common = family?.doc
      ..hiddenGiftIds = family?.hiddenGiftIds
      ..familyAuthorization = family?.authorizationRevision
      ..syncAuthorization = write.authorizationRevision
      ..syncAccess = write.accessRevision
      ..syncRevision = write.revision
      ..protectedGiftTombstones = family?.protectedGiftTombstones
      ..value = value
      ..deletedGiftIds.clear()
      ..withheldPeople.clear()
      ..withheldGiftIds.clear();
    return (projection: value, withheld: false);
  }
  final previousInputs = retained.inputs;
  final previousCommon = retained.common;
  final previous = retained.value;
  if (family == null ||
      viewer == null ||
      previousInputs == null ||
      previousCommon == null ||
      previous == null) {
    return _nothingPainted;
  }
  final common = family.doc;
  final view = registry.value;
  if (retained.viewer != viewer ||
      retained.syncAccess != write.accessRevision ||
      common.listId != previousCommon.listId ||
      syncProtocolOf(common) != syncProtocolOf(previousCommon) ||
      projected.hasError ||
      currentInputs.hasError ||
      registry.hasError ||
      revoked.hasError ||
      revoked.value == true ||
      revokedViewer == (identity!.listId, identity.node) ||
      // Una lectura terminada sin vista o sin entradas no acredita nada.
      (!registry.isLoading && view == null) ||
      (inputsKnown && !updating && inputs == null) ||
      !_keepsAccess(
        previousInputs,
        previous,
        common,
        view ?? previousInputs.view,
        inputsKnown && !updating ? inputs : null,
      )) {
    // Lo que se retira no vuelve hasta que se verifica otra vez.
    retained.value = null;
    return _nothingPainted;
  }
  retained.deletedGiftIds
    ..addAll(ref.read(recentlyDeletedProvider))
    ..addAll([
      for (final scope in family.protectedGiftTombstones.values)
        ...?scope.collections[Collections.gifts]?.keys,
    ]);

  final newTombstones =
      family.protectedGiftTombstones != retained.protectedGiftTombstones;
  final resealed =
      write.revision?.$1 == common.listId &&
      write.revision != retained.syncRevision;
  // El borrado local solo añade lápidas y el resellado verificado conserva
  // los ámbitos.
  final verifiedWrites =
      family.authorizationRevision == retained.familyAuthorization &&
      write.authorizationRevision == retained.syncAuthorization &&
      (resealed || newTombstones) &&
      !registry.isLoading &&
      identical(view, previousInputs.view) &&
      !revoked.isLoading &&
      revoked.value == previousInputs.revoked;
  final sameInputs =
      v4.mode == _ReadMode.legacy &&
      retained.withheldPeople.isEmpty &&
      retained.withheldGiftIds.isEmpty &&
      setEquals(own, previousInputs.screenFor(identity).ownPeople) &&
      (inputsKnown && !updating
          ? inputs!.samePermissions(
              previousInputs,
              verifiedWrites: verifiedWrites,
            )
          : verifiedWrites) &&
      mapEquals(publishedPolicies(common), publishedPolicies(previousCommon));
  if (sameInputs) {
    if (identical(common, previousCommon) &&
        !newTombstones &&
        setEquals(family.hiddenGiftIds, retained.hiddenGiftIds)) {
      return (projection: previous, withheld: false);
    }
    final (:ownPeople, :alone) = previousInputs.screenFor(identity);
    return (
      projection: composeAuthorized(
        common: common,
        opened: previous.openedScopes,
        slots: previousInputs.slots,
        keyPeople: previousInputs.keyring.people,
        view: previousInputs.view,
        currentYear: clock.now().year,
        includeArchived: true,
        hiddenGiftIds: family.hiddenGiftIds,
        localScopes: {
          ...previousInputs.scopes,
          if (newTombstones)
            for (final e in family.protectedGiftTombstones.entries)
              e.key: previousInputs.scopes[e.key]?.merge(e.value) ?? e.value,
        },
        ownPeople: ownPeople,
        alone: alone,
      ),
      withheld: false,
    );
  }

  final withheld = _withheldFrom(
    previous,
    common: common,
    own: own,
    view: view ?? previousInputs.view,
    slots: inputsKnown && !updating ? inputs!.slots : previousInputs.slots,
    keyring: inputsKnown && !updating
        ? inputs!.keyring
        : previousInputs.keyring,
  );
  final people = retained.withheldPeople..addAll(withheld.people);
  final giftIds = retained.withheldGiftIds..addAll(withheld.giftIds);
  final deleted = retained.deletedGiftIds.where(
    (id) => previous.doc.record(Collections.gifts, id) != null,
  );
  if (people.isEmpty &&
      giftIds.isEmpty &&
      deleted.isEmpty &&
      own.every((p) => previous.lockedBlocks.contains(SecretBlock(p))) &&
      setEquals(family.hiddenGiftIds, retained.hiddenGiftIds)) {
    return (projection: previous, withheld: false);
  }
  return (
    projection: previous.withholding(
      people: people,
      lockedPeople: own,
      giftIds: {...giftIds, ...deleted},
      hiddenGiftIds: family.hiddenGiftIds,
    ),
    withheld: people.isNotEmpty || giftIds.isNotEmpty,
  );
});

/// Si este espectador conserva todo el acceso con el que se verificó
/// [projection]. [inputs] solo se conoce cuando ya se han vuelto a leer.
///
/// Las claves de alguien borrado de la familia se purgan sin que este móvil
/// pierda nada de los demás.
bool _keepsAccess(
  _ProjectionInputs previous,
  AuthorizedProjection projection,
  FamilyDoc common,
  RegistryView view,
  _ProjectionInputs? inputs,
) {
  final opened = projection.openedScopes.keys.where(
    (person) =>
        common.record(Collections.recipients, person)?.isDeleted != true,
  );
  return !view.revokedByOthers &&
      view.me == previous.view.me &&
      view.myPerson == previous.view.myPerson &&
      (view.selfApproved || !previous.view.selfApproved) &&
      opened.every(view.selfEntitled) &&
      (inputs == null ||
          (!inputs.revoked && inputs.keyring.people.containsAll(opened)));
}

/// Lo que [projection] ya no puede enseñar según lo que se ha leído: los
/// regalos de las personas propias, los de quien pasa a estar protegido sin
/// que este móvil pueda abrir su bloque, y los que el común ha pasado a una
/// de esas personas.
({Set<String> people, Set<String> giftIds}) _withheldFrom(
  AuthorizedProjection projection, {
  required FamilyDoc common,
  required Set<String> own,
  required RegistryView view,
  required SlotSet slots,
  required SurpriseKeyring keyring,
}) {
  final closed = <String, bool>{};
  bool isClosed(Object? person) =>
      person is String &&
      closed.putIfAbsent(person, () {
        if (own.contains(person) || view.myPerson == person) {
          // La excepción del móvil solo ya está en [own].
          return own.contains(person);
        }
        final hasKey = keyring.people.contains(person);
        if (hasKey && view.selfEntitled(person)) return false;
        return lockedPolicy(
          common: common,
          slots: slots,
          view: view,
          personId: person,
          hasKey: hasKey,
        ).hideOwnGifts;
      });
  final moved = common.collections[Collections.gifts] ?? const {};
  final people = <String>{};
  final giftIds = <String>{};
  final gifts = projection.doc.collections[Collections.gifts] ?? const {};
  for (final MapEntry(key: id, value: gift) in gifts.entries) {
    if (gift.isDeleted) continue;
    final person = gift['recipientId'];
    if (isClosed(person)) people.add(person as String);
    final now = moved[id];
    if (now != null && !now.isDeleted && isClosed(now['recipientId'])) {
      giftIds.add(id);
    }
  }
  return (people: people, giftIds: giftIds);
}

final _paintedProjectionProvider = Provider<AuthorizedProjection?>(
  (ref) => ref.watch(_paintedReadProvider.select((read) => read.projection)),
);

/// Si las listas de regalos ya dicen todo lo que este móvil puede ver.
enum GiftsReadState {
  /// Una lista vacía está vacía de verdad.
  ready,

  /// Se está actualizando y falta algo por pintar: no hay que tomar una lista
  /// vacía por «no hay regalos».
  updating,

  /// No se han podido leer los regalos en este móvil; siguen guardados.
  unavailable,

  /// The inherited list needs a verified mobile connection.
  reconnectRequired,
}

/// Lo que tienen que mirar las pantallas antes de decir que no hay regalos.
/// En la web y en las familias v1, siempre [GiftsReadState.ready].
final giftsReadStateProvider = Provider<GiftsReadState>((ref) {
  if (!ref.read(familyStoreProvider).supportsSecretScopes) {
    return GiftsReadState.ready;
  }
  final current = ref.watch(familyControllerProvider);
  final family = current.value;
  if (family == null || !family.hasFamily) return GiftsReadState.ready;
  // El móvil retirado tiene su propio aviso ([giftsHiddenByRemovalProvider]).
  if (ref.watch(syncProjectionRevokedProvider).value == true) {
    return GiftsReadState.ready;
  }
  final identity = family.identity;
  if (identity?.inheritedSharedList == true) {
    final snapshot = ref.watch(personViewProvider).asData?.value.snapshot;
    if (snapshot != null &&
        snapshot.viewer == viewerKeyOf(identity!) &&
        !snapshot.view.canWrite) {
      final selection = ref.watch(selfPersonSelectionProvider);
      if (selection.isLoading) return GiftsReadState.updating;
      if (selection.asData?.value.canChoose != true) {
        return GiftsReadState.reconnectRequired;
      }
    }
  }
  final painted = ref.watch(_paintedReadProvider);
  if (painted.withheld) return GiftsReadState.updating;
  if (painted.projection != null) {
    // Sin saber aún si han quitado este móvil, «ningún regalo» no vale.
    return ref.watch(giftsRemovalUnknownProvider)
        ? GiftsReadState.updating
        : GiftsReadState.ready;
  }
  final registry = ref.watch(localRegistryReadProvider);
  if (ref.watch(_v4ReadProvider).mode == _ReadMode.unknown &&
      registry.value?.hasV2Identity != true &&
      ref
              .read(familyControllerProvider.notifier)
              .initialLocalPersonView(family) !=
          null) {
    return GiftsReadState.ready;
  }
  if (syncProtocolOf(family.doc) != kSyncProtocolV2 &&
      registry.value?.hasV2Identity == false) {
    return GiftsReadState.ready;
  }
  final view = ref.watch(localRegistryViewProvider);
  final person = ref.watch(personViewProvider);
  final projected = ref.watch(authorizedProjectionProvider);
  if (current.hasError ||
      registry.hasError ||
      view.hasError ||
      person.hasError ||
      projected.hasError) {
    return GiftsReadState.unavailable;
  }
  return current.isLoading ||
          registry.isLoading ||
          view.isLoading ||
          person.isLoading ||
          projected.isLoading ||
          ref.watch(syncProjectionWriteProvider).updatingList ==
              family.doc.listId
      ? GiftsReadState.updating
      : GiftsReadState.unavailable;
});

/// The only application document intended for derived views.
final projectedFamilyDocProvider = Provider<FamilyDoc>((ref) {
  final family = ref.watch(familyControllerProvider).value;
  if (family == null) return FamilyDoc.empty('');
  // Nunca `AsyncValue.value` a pelo: podría conservar a otro espectador; la
  // última proyección solo se reutiliza si es del mismo móvil y persona.
  final projected = ref.watch(_paintedProjectionProvider);
  if (projected != null) return projected.doc;
  if (ref.watch(_v4ReadProvider).mode == _ReadMode.unknown) {
    if (ref.watch(localRegistryReadProvider).value?.hasV2Identity != true) {
      final local = ref
          .read(familyControllerProvider.notifier)
          .initialLocalPersonView(family);
      if (local != null) return local.doc;
    }
    return FamilyDoc(
      listId: family.doc.listId,
      collections: {
        ...family.doc.collections,
        Collections.gifts: const {},
        Collections.surprises: const {},
        if (ref
            .read(familyControllerProvider.notifier)
            .usesCommon4IdentityRules)
          Collections.wishes: const {},
        Collections.wishPlans: const {},
      },
    );
  }
  final store = ref.read(familyStoreProvider);
  return safeCommonProjection(
    family.doc,
    awaitingV2:
        store.supportsSecretScopes &&
        (syncProtocolOf(family.doc) == kSyncProtocolV2 ||
            ref.watch(localRegistryReadProvider).value?.hasV2Identity == true),
    ownPeople: ref.watch(ownHiddenPeopleProvider),
    // La web (1.0.6): lo que abre ya viene en su documento.
    opened: store.openedSecretPeople ?? const <String>{},
  );
});

/// Los planes vivos de los deseos de las personas cuyo bloque abre este móvil
/// (ADR 0010), por id de deseo. Vacío en los móviles de la propia persona y
/// mientras no hay proyección: nunca hay un «cogido» que enseñar a quien no
/// puede abrir el bloque.
final projectedPlansByWishProvider = Provider<Map<String, List<WishPlan>>>(
  (ref) =>
      ref.watch(_paintedProjectionProvider)?.plansByWish ??
      const <String, List<WishPlan>>{},
);

/// Los regalos que la proyección autorizada ha creado a partir de planes.
final projectedPlanGiftIdsProvider = Provider<Set<String>>(
  (ref) => ref.watch(_paintedProjectionProvider)?.planGiftIds ?? const {},
);

/// Los deseos de [person] con el estado que les dan los planes
/// (`available`, `claimed`, `conflictingClaims`, `removedFromList`), solo si
/// este móvil puede abrir su bloque. En los móviles de la propia persona
/// siempre está vacío: sus proveedores nunca llevan esos estados.
final wishPlanRowsProvider = Provider.family<List<WishPlanRow>, String>(
  (ref, person) =>
      ref.watch(_paintedProjectionProvider)?.wishPlanRowsFor(person) ??
      const <WishPlanRow>[],
);

/// Solo la web (1.0.6, ADR 0009): los regalos con cambios que esperan a que
/// los recoja el móvil de su persona («Pendiente de tu móvil»).
final webPendingSecretGiftIdsProvider = Provider<Set<String>>((ref) {
  ref.watch(familyControllerProvider);
  return ref.read(familyStoreProvider).pendingSecretGiftIds;
});

/// Fixed blocks have a person id only: no count, amount, or gift ids.
///
/// La decisión de ocultar es síncrona (1.0.6, QA M2): mientras la proyección
/// carga (por ejemplo un fotograma al girar) o falla, no se vuelve a «no hay
/// bloques», que pintaba un instante la ficha normal de quien no debe ver sus
/// regalos: la persona de este móvil está cerrada siempre, también mientras se
/// lee. A las demás, protegidas, no se las da por cerradas hasta saberlo: sus
/// regalos no se pintan, pero el estado es el de [giftsReadStateProvider] y no
/// se dice que este móvil no los enseña (1.0.19).
final secretBlocksProvider = Provider<List<SecretBlock>>((ref) {
  final projection = ref.watch(_paintedProjectionProvider);
  if (projection != null) return projection.lockedBlocks;
  // Sin proyección (la web y v1, o aún no hay): no hay claves ni slots, solo
  // la política publicada. Cada persona con «ocultar» enseña su bloque secreto
  // de tamaño fijo en vez de «0 regalos» (revisión de seguridad, lote 6, 3).
  final family = ref.watch(familyControllerProvider).value;
  if (family == null) return const [];
  final published = family.commonPolicies;
  final own = ref.watch(ownHiddenPeopleProvider);
  final known = ref.watch(giftsReadStateProvider) == GiftsReadState.ready;
  // La web (1.0.6): lo que abre no es un bloque.
  final opened =
      ref.read(familyStoreProvider).openedSecretPeople ?? const <String>{};
  // El bloque fijo de la propia persona (ADR 0010, decisión 5) no depende de
  // lo que haya dentro ni de si la persona está archivada: sale de la capa de
  // pantalla.
  final people = {
    for (final record in family.doc.recordsIn(Collections.recipients))
      if (Recipient.fromRecord(record) case final Recipient person
          when (known &&
                  published[person.id]?.hideOwnGifts == true &&
                  !opened.contains(person.id)) ||
              own.contains(person.id))
        person.id,
  }.toList()..sort();
  return [for (final id in people) SecretBlock(id)];
});

final giftRecipientAccessProvider = FutureProvider<List<GiftRecipientAccess>>((
  ref,
) async {
  final family = ref.watch(familyControllerProvider).value;
  if (family == null) return const [];
  final store = ref.read(familyStoreProvider);
  // En RG 4 los permisos proceden de la vista, sin buscar otro confirmador.
  final v4 = store.supportsSecretScopes ? await _readPersonView(ref) : null;
  if (v4 != null) {
    return [
      for (final person in v4.view.toFamilyView().recipients)
        _wrapOwnHidden(
          _accessV4(person, v4),
          v4.view.ownPeople.contains(person.id),
        ),
    ];
  }
  // Share the projection's verified snapshot for policy and eligibility.
  VerifiedRegistry? snapshot;
  ProtectedPersonReason? registryFailure;
  if (store.supportsSecretScopes) {
    try {
      final registry = await ref.watch(localRegistryReadProvider.future);
      snapshot = registry.snapshot;
      if (snapshot == null &&
          (registry.hasV2Identity ||
              syncProtocolOf(family.doc) == kSyncProtocolV2)) {
        registryFailure = ProtectedPersonReason.registryUnavailable;
      }
    } on Object catch (error) {
      registryFailure = protectionRegistryFailureReason(error);
    }
  }
  final view = snapshot?.view;
  final projection = view != null
      ? await ref.watch(authorizedProjectionProvider.future)
      : null;
  final keyring = view == null
      ? SurpriseKeyring.empty
      : await ref.read(deviceKeysStoreProvider).readKeyring(family.doc.listId);
  final slots = view == null ? SlotSet.empty : await store.readSlots();
  final candidateViews = <String, Future<RegistryView>>{};
  final own = ref.watch(ownHiddenPeopleProvider);
  final opened = store.openedSecretPeople;
  if (opened != null) {
    // La web (1.0.6, ADR 0009): las personas que abre se eligen si puede
    // escribir su buzón; si no, «hazlo desde el móvil».
    final writable = store.writableSecretPeople;
    final base = await Future.wait([
      for (final person in FamilyView.fromDoc(family.doc).recipients)
        _accessFor(
          person,
          family.doc,
          projection,
          snapshot,
          keyring,
          null,
          registryFailure,
          candidateViews,
          ownHidden: own.contains(person.id),
        ),
    ]);
    return [
      for (final access in base)
        if (!opened.contains(access.recipient.id) ||
            own.contains(access.recipient.id))
          access
        else
          GiftRecipientAccess(
            recipient: access.recipient,
            status: PersonProtectionStatus.active,
            canSelect: writable.contains(access.recipient.id),
            reason: writable.contains(access.recipient.id)
                ? null
                : ProtectedPersonReason.webUseMobile,
          ),
    ];
  }
  return Future.wait([
    for (final person in FamilyView.fromDoc(family.doc).recipients)
      _accessFor(
        person,
        family.doc,
        projection,
        snapshot,
        keyring,
        view == null ? null : slots.authenticatedPolicy(person.id, view),
        registryFailure,
        candidateViews,
        ownHidden: own.contains(person.id),
      ),
  ]);
});

Future<GiftRecipientAccess> _accessFor(
  Recipient person,
  FamilyDoc doc,
  AuthorizedProjection? projection,
  VerifiedRegistry? snapshot,
  SurpriseKeyring keyring,
  PolicyState? authenticated,
  ProtectedPersonReason? registryFailure,
  Map<String, Future<RegistryView>> candidateViews, {
  bool ownHidden = false,
}) async {
  final base = await _baseAccessFor(
    person,
    doc,
    projection,
    snapshot,
    keyring,
    authenticated,
    registryFailure,
    candidateViews,
  );
  return _wrapOwnHidden(base, ownHidden);
}

/// RG 4 (ADR 0011): una persona protegida se elige si esta identidad puede
/// escribir y no es ella; no hay épocas ni claves que esperar.
GiftRecipientAccess _accessV4(Recipient person, PersonViewSnapshot v4) {
  final view = v4.view;
  final protected = v4.policies[person.id]?.hideOwnGifts == true;
  final viewerIsRecipient = view.personId == person.id;
  if (!protected) {
    final requestReason = view.hasApprovedIdentity
        ? null
        : view.canWrite
        ? ProtectedPersonReason.requiresV2
        : ProtectedPersonReason.noEntitlement;
    return GiftRecipientAccess(
      recipient: person,
      status: PersonProtectionStatus.unprotected,
      canSelect: view.canWrite,
      reason: view.canWrite ? null : ProtectedPersonReason.registryUnavailable,
      canRequest: requestReason == null,
      requestReason: requestReason,
      viewerIsRecipient: viewerIsRecipient,
    );
  }
  final ProtectedPersonReason? reason = !view.hasApprovedIdentity
      ? ProtectedPersonReason.registryUnavailable
      : view.ownPeople.contains(person.id)
      ? ProtectedPersonReason.ownRequestsRestricted
      : null;
  return GiftRecipientAccess(
    recipient: person,
    status: PersonProtectionStatus.active,
    canSelect: reason == null,
    reason: reason,
    viewerIsRecipient: viewerIsRecipient,
    canDeactivate: reason == null,
  );
}

GiftRecipientAccess _wrapOwnHidden(GiftRecipientAccess base, bool ownHidden) {
  if (!ownHidden) return base;
  // Capa de pantalla (1.0.6): en el móvil de esta persona no se elige ni se
  // ve nada suyo, tenga o no política. Solo otro móvil puede cambiarlo. La
  // petición de su protección sigue como siempre.
  return GiftRecipientAccess(
    recipient: base.recipient,
    status: base.status,
    canSelect: false,
    reason: ProtectedPersonReason.ownGiftsHidden,
    canRequest: base.canRequest,
    requestReason: base.requestReason,
    viewerIsRecipient: true,
    canConfirm: base.canConfirm,
    canDeactivate: false,
  );
}

Future<GiftRecipientAccess> _baseAccessFor(
  Recipient person,
  FamilyDoc doc,
  AuthorizedProjection? projection,
  VerifiedRegistry? snapshot,
  SurpriseKeyring keyring,
  PolicyState? authenticated,
  ProtectedPersonReason? registryFailure,
  Map<String, Future<RegistryView>> candidateViews,
) async {
  final view = snapshot?.view;
  final policy = projection?.policies[person.id];
  final blocked =
      policy?.hideOwnGifts ?? (publishedPolicy(doc, person.id) != null);
  final viewerIsRecipient = view?.myPerson == person.id;
  if (registryFailure != null) {
    return GiftRecipientAccess(
      recipient: person,
      status: blocked
          ? PersonProtectionStatus.requested
          : PersonProtectionStatus.unprotected,
      canSelect: false,
      reason: registryFailure,
      requestReason: registryFailure,
    );
  }
  if (!blocked) {
    final requestReason = snapshot == null
        ? ProtectedPersonReason.requiresV2
        : await protectionRequestReason(
            snapshot,
            person.id,
            candidateViews: candidateViews,
          );
    return GiftRecipientAccess(
      recipient: person,
      status: PersonProtectionStatus.unprotected,
      canSelect: true,
      canRequest: requestReason == null,
      requestReason: requestReason,
      viewerIsRecipient: viewerIsRecipient,
    );
  }
  final status =
      authenticated?.hideOwnGifts == true && policy?.hideOwnGifts == true
      ? PersonProtectionStatus.active
      : PersonProtectionStatus.requested;
  ProtectedPersonReason? reason;
  if (view == null) {
    reason = ProtectedPersonReason.requiresV2;
  } else if (view.myPerson == person.id) {
    reason = ProtectedPersonReason.ownRequestsRestricted;
  } else if (!view.selfEntitled(person.id)) {
    reason = ProtectedPersonReason.noEntitlement;
  } else if (keyring.sealingKeyFor(
        person.id,
        view.epoch,
        allowed: view.entitledDevices(person.id),
      ) ==
      null) {
    reason = ProtectedPersonReason.missingEpochKey;
  } else if (projection
          ?.openedScopes[person.id]
          ?.unreadableWriters
          .isNotEmpty ==
      true) {
    reason = ProtectedPersonReason.unreadableSlot;
  }
  return GiftRecipientAccess(
    recipient: person,
    status: status,
    canSelect: reason == null,
    reason: reason,
    viewerIsRecipient: viewerIsRecipient,
    canConfirm:
        view?.selfEntitled(person.id) == true &&
        status == PersonProtectionStatus.requested,
    canDeactivate: reason == null && authenticated != null,
  );
}

final ownGiftRequestStateProvider = FutureProvider<OwnGiftRequestState>((
  ref,
) async {
  final self = ref
      .watch(familyControllerProvider)
      .value
      ?.identity
      ?.selfRecipientId;
  if (self != null && ref.watch(ownHiddenPeopleProvider).contains(self)) {
    return OwnGiftRequestState.protectionRestricted;
  }
  final access = await ref.watch(giftRecipientAccessProvider.future);
  return access.any((a) => a.recipient.id == self && a.isProtected)
      ? OwnGiftRequestState.protectionRestricted
      : OwnGiftRequestState.allowed;
});

/// Includes transition overflow and records left out of the current writer's
/// sealed slot. It is never populated for a viewer without current entitlement.
final pendingProtectedGiftsProvider = FutureProvider<PendingProtectedGiftsRead>(
  (ref) async {
    final store = ref.read(familyStoreProvider);
    const unavailable = PendingProtectedGiftsRead.unavailable();
    const awaitingApproval = PendingProtectedGiftsRead.unavailable(
      awaitingApproval: true,
    );
    if (!store.supportsSecretScopes) return unavailable;
    final v4 = (await ref.watch(personViewProvider.future)).snapshot;
    if (await ref.watch(syncProjectionRevokedProvider.future)) {
      return unavailable;
    }
    // The visible view can stay identical while an overflow ID becomes
    // conflicted in the common.
    final family = ref.watch(familyControllerProvider).asData?.value;
    if (family == null) return unavailable;
    if (v4 != null) {
      final identity = family.identity;
      if (identity == null || v4.viewer != viewerKeyOf(identity)) {
        return unavailable;
      }
      final view = v4.view;
      if (!view.hasApprovedIdentity) return unavailable;
      final result = <PendingProtectedGift>[];
      final overflow = await store.readPendingOverflow();
      for (final entry in overflow.entries) {
        for (final record in entry.value) {
          if (record.isDeleted) continue;
          final gift = view.visiblePendingSurprise(
            family.doc,
            record,
            scope: entry.key,
            hiddenGiftIds: family.hiddenGiftIds,
          );
          if (gift == null) continue;
          result.add(
            PendingProtectedGift(
              entry.key,
              gift,
              ProtectedPersonReason.pendingShare,
            ),
          );
        }
      }
      return PendingProtectedGiftsRead(result);
    }
    final projection = await ref.watch(authorizedProjectionProvider.future);
    final view = await ref.watch(localRegistryViewProvider.future);
    if (projection == null || view == null || view.revokedByOthers) {
      return unavailable;
    }
    if (!view.selfApproved) return awaitingApproval;
    final slots = await store.readSlots();
    final keys = await ref
        .read(deviceKeysStoreProvider)
        .readKeyring(family.doc.listId);
    final raw = await store.readSyncV2State();
    final versions = raw is Map ? raw['s'] as Map? ?? {} : const {};
    final ownSlots = versions.keys
        .where((k) => (k as String).endsWith('/${view.me}'))
        .length;
    final deletedPeople = {
      for (final person
          in family.doc.collections[Collections.recipients]?.values ??
              const <SyncRecord>[])
        if (person.isDeleted) person.id,
    };
    final result = <PendingProtectedGift>[];
    for (final person in keys.people) {
      if (!view.selfEntitled(person)) continue;
      final pending = <String, SyncRecord>{
        for (final r in await store.readOverflow(person)) r.id: r,
      };
      final scope = await store.readScope(person);
      var reason = ProtectedPersonReason.blockFull;
      if (!versions.containsKey('$person/${view.me}')) {
        if (ownSlots >= kV2MaxSlotsPerWriter) {
          reason = ProtectedPersonReason.writerSlotsFull;
        } else if (versions.length >= kMaxSlotsPerList) {
          reason = ProtectedPersonReason.slotsFull;
        }
      }
      if (scope != null) {
        final opened = projection.openedScopes[person];
        final sealed = opened?.parts[view.me]?.doc;
        for (final r
            in scope.collections[Collections.gifts]?.values ??
                const <SyncRecord>[]) {
          if (r.isDeleted) continue;
          if (reason != ProtectedPersonReason.blockFull ||
              sealed?.record(Collections.gifts, r.id) == null ||
              slots.slotOf(person, view.me) == null) {
            pending[r.id] = r;
          }
        }
      }
      final resolved = (scope ?? FamilyDoc.empty(family.doc.listId))
          .merge(
            projection.openedScopes[person]?.doc ??
                FamilyDoc.empty(family.doc.listId),
          )
          .merge(
            FamilyDoc(
              listId: family.doc.listId,
              collections: {Collections.gifts: pending},
            ),
          );
      for (final record in pending.values) {
        final effective = resolved.record(Collections.gifts, record.id)!;
        if (effective.isDeleted) continue;
        final gift = Gift.fromRecord(effective, deletedPeople: deletedPeople);
        if (gift != null) {
          result.add(
            PendingProtectedGift(
              person,
              gift,
              surpriseRecordBytes(record) > kMaxSurpriseGiftBytes
                  ? ProtectedPersonReason.giftTooLarge
                  : reason,
            ),
          );
        }
      }
    }
    return PendingProtectedGiftsRead(result);
  },
);
