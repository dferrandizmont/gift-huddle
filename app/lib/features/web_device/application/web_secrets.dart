// La web como extensión del móvil de su persona (1.0.6, ADR 0009): lee y
// escribe los regalos en secreto de los demás, nunca los de su persona.
//
// - Lectura (A.1-A.7): un móvil de la misma persona que la web, con derecho a
//   P y que avaló su ficha, le entrega la clave de cada P distinta de la suya
//   en un paquete v3 dirigido a la web (sin añadirla a la audiencia de la
//   candidata). La web abre esos paquetes con la vista de una raíz móvil de
//   su misma persona y baja los slots de los móviles con derecho. Las claves
//   y lo abierto viven solo en memoria de la sesión: al bloquear o cerrar la
//   pestaña se pierden y se rehacen al desbloquear.
// - Escritura (A.8): la web sella sus cambios pendientes de P en un slot
//   suyo (el buzón) que solo recogen los móviles de su persona. Ver
//   `absorbWebInbox` y `buildWebInbox` en `protected_doc.dart`.
library;

import 'package:clock/clock.dart';

import '../../../core/sync/access_policy.dart';
import '../../../core/sync/device_keys.dart';
import '../../../core/sync/device_registry.dart';
import '../../../core/sync/family_doc.dart';
import '../../../core/sync/key_bundle.dart';
import '../../../core/sync/protected_doc.dart';
import '../../../core/sync/protected_envelope.dart';
import '../../sync/application/common_v2_cutover.dart' show activeCredential;
import '../../sync/data/sync_transport.dart'
    show SyncFailure, SyncTransportException;
import '../../sync/data/sync_transport_v2.dart';

/// Whether legacy protection hides public gifts for this person.
bool hideLegacyPublicGift({
  required String personId,
  required FamilyDoc common,
  required Set<String> screenHiddenPeople,
  required RegistryView? view,
  required bool hasKey,
  required bool hasSnapshotSlot,
  required bool hasUnverifiedSlot,
  required SlotSet slots,
  required OpenedScope? scope,
}) {
  if (screenHiddenPeople.contains(personId)) return true;
  final published = publishedPolicy(common, personId);
  final hasEvidence =
      published != null ||
      hasKey ||
      hasSnapshotSlot ||
      slots.slotsFor(personId).isNotEmpty ||
      scope != null;
  if (!hasEvidence) return false;
  if (view == null ||
      hasUnverifiedSlot ||
      hasMalformedPublishedPolicy(common, personId)) {
    return true;
  }
  if (scope == null) {
    return lockedPolicy(
      common: common,
      slots: slots,
      view: view,
      personId: personId,
      hasKey: hasKey,
    ).hideOwnGifts;
  }
  return scope.authenticatedPolicy == null ||
      scope.unreadableWriters.isNotEmpty ||
      scope.effective(published).hideOwnGifts;
}

/// Qué puede hacer la web con los regalos en secreto ahora.
enum WebSecretsState {
  /// Todavía no se ha leído nada, o la web no está confirmada.
  off,

  /// La web no tiene persona: no ve ningún regalo en secreto.
  noPerson,

  /// Ningún móvil activo de su persona la verifica (lo han revocado o ha
  /// cambiado de persona): «vuelve a conectar este ordenador desde tu
  /// móvil».
  reconnect,

  /// Hay un móvil de su persona, pero todavía no le ha dado ninguna clave
  /// (aún no ha sincronizado, o sigue en la 1.0.5: «actualiza tu móvil»).
  waitingKeys,

  /// Ve los regalos en secreto de los demás.
  open,
}

/// Lo que la web sabe de los regalos en secreto durante una sesión. Nada de
/// esto se guarda: [clear] lo borra al bloquear, y al desbloquear se rehace.
class WebSecrets {
  /// La vista de la raíz móvil de la misma persona que la web.
  RegistryView? view;

  /// La persona de la web según su ficha.
  String? person;

  /// Las claves de las sorpresas de los demás, por persona y `kid`.
  SurpriseKeyring keyring = SurpriseKeyring.empty;

  /// Los slots de los móviles con derecho, verificados con [view].
  SlotSet slots = SlotSet.empty;

  /// Los ámbitos abiertos, por persona (nunca la de la web).
  Map<String, OpenedScope> opened = const {};

  /// Los buzones de esta web que hay en el servidor: persona -> versión.
  Map<String, int> ownInbox = const {};

  /// El estado para la interfaz.
  WebSecretsState state = WebSecretsState.off;

  bool _commonV4 = false;
  Set<String> _commonV4People = const {};
  Set<String> _snapshotSlotPeople = const {};
  Set<String> _unverifiedSlotPeople = const {};

  final Map<String, (int, SealedSlot)> _cache = {};

  /// Prepares the next snapshot with its own cache and permissions.
  WebSecrets forSnapshot(V2Snapshot snap) => WebSecrets()
    .._snapshotSlotPeople = Set.unmodifiable(snap.slots.map((r) => r.personId))
    .._cache.addAll(_cache);

  /// People named in the legacy manifest, including skipped references.
  Set<String> get snapshotSlotPeople => _snapshotSlotPeople;

  /// People with relevant legacy slots whose verification could not finish.
  Set<String> get unverifiedSlotPeople => _unverifiedSlotPeople;

  /// Si la sesión ya opera en RG 4 (sin claves ni buzones heredados).
  bool get isCommonV4 => _commonV4;

  /// Borra todo lo de la sesión.
  void clear() {
    view = null;
    person = null;
    keyring = SurpriseKeyring.empty;
    slots = SlotSet.empty;
    opened = const {};
    ownInbox = const {};
    state = WebSecretsState.off;
    _commonV4 = false;
    _commonV4People = const {};
    _snapshotSlotPeople = const {};
    _unverifiedSlotPeople = const {};
    _cache.clear();
  }

  /// Configura el estado de sesión tras el corte a RG 4 (ADR 0011): sin claves
  /// de sorpresas, sin slots y sin buzón protegido. La disponibilidad solo
  /// depende de la identidad avalada de la web, nunca de si hay sorpresas.
  void configureForCommonV4({
    required RegistryView? phoneView,
    required String? personId,
    required WebSecretsState nextState,
    Set<String> people = const {},
  }) {
    keyring = SurpriseKeyring.empty;
    slots = SlotSet.empty;
    opened = const {};
    ownInbox = const {};
    _cache.clear();
    _commonV4 = true;
    view = phoneView;
    person = personId;
    state = nextState;
    _commonV4People = nextState == WebSecretsState.open
        ? Set.unmodifiable(people)
        : const {};
  }

  /// Si hay acceso abierto a sorpresas (bloqueo a los 5 minutos). En RG 4
  /// depende solo del estado avalado, nunca del contenido ni del número de
  /// sorpresas.
  bool get isOpen =>
      _commonV4 ? state == WebSecretsState.open : opened.isNotEmpty;

  /// Las personas cuyos regalos en secreto ve la web.
  Set<String> get openedPeople =>
      _commonV4 ? _commonV4People : opened.keys.toSet();

  /// Si [writer] es un móvil activo de la persona de la web.
  bool ownPhone(String writer) {
    final device = view?.member(writer);
    return device != null &&
        device.kind == DeviceKind.mobile &&
        person != null &&
        device.personId == person;
  }

  /// La clave con la que la web sella el buzón de [personId]: la de un slot
  /// de un móvil de su persona en la época de ahora, si la tiene; si no, la
  /// que elegiría su móvil ([SurpriseKeyring.sealingKeyFor]).
  SurpriseKey? sealingKeyFor(String personId) {
    if (_commonV4) return null;
    final v = view;
    if (v == null) return null;
    for (final slot in slots.slotsFor(personId)) {
      final h = slot.header;
      if (h.epoch != v.epoch || !ownPhone(h.writer)) continue;
      final key = keyring.keyFor(personId, h.epoch, h.kid);
      if (key != null) return key;
    }
    return keyring.sealingKeyFor(
      personId,
      v.epoch,
      allowed: v.entitledDevices(personId),
    );
  }

  /// Las personas cuyos regalos en secreto puede cambiar la web: en RG 4 todas
  /// las personas vivas ajenas cuando la identidad web está avalada; en
  /// formato heredado, las abiertas con «ocultar» autenticado y clave.
  Set<String> get writablePeople => _commonV4
      ? _commonV4People
      : {
          for (final e in opened.entries)
            if (e.key != person &&
                e.value.authenticatedPolicy?.hideOwnGifts == true &&
                sealingKeyFor(e.key) != null)
              e.key,
        };

  /// Exige tanto el aval del registro como la credencial activa del móvil.
  static Future<RegistryView?> resolveOwnPhoneView({
    required V2Snapshot snap,
    required RegistryView root,
    required String webDeviceId,
    required String personId,
  }) => root.resolveOwnPhoneView(
    webDeviceId,
    personId,
    phoneAvailable: (id) =>
        activeCredential(snap.devices, id)?.role == 'device',
  );

  /// Rehace lo de esta instantánea [snap]: elige la raíz de la persona de la
  /// web (desde [root], la raíz que verificó el registro), abre los paquetes
  /// dirigidos a la web y baja los slots que han cambiado. [webDeviceId] y
  /// [keys] son los de la web. [check] se llama tras cada espera: lanza si
  /// la sesión ya no vale.
  Future<void> refresh({
    required V2Snapshot snap,
    required RegistryView root,
    required String webDeviceId,
    required DeviceKeys keys,
    required SyncV2Transport transport,
    required V2Auth auth,
    required void Function() check,
    Set<String> hiddenPeople = const {},
  }) async {
    _commonV4 = false;
    _commonV4People = const {};
    final web = root.member(webDeviceId);
    final mine = web != null && web.kind == DeviceKind.web
        ? web.personId
        : null;
    ownInbox = {
      for (final ref in snap.slots)
        if (ref.deviceId == webDeviceId) ref.personId: ref.version,
    };
    if (mine == null || !root.livePeople.contains(mine)) {
      _drop(WebSecretsState.noPerson);
      return;
    }
    final chosen = await resolveOwnPhoneView(
      snap: snap,
      root: root,
      webDeviceId: webDeviceId,
      personId: mine,
    );
    check();
    if (chosen == null) {
      _drop(WebSecretsState.reconnect);
      return;
    }
    var ring = SurpriseKeyring.empty;
    for (final raw in snap.keyPackages) {
      if (raw['v'] != 3 || raw['to'] != webDeviceId) continue;
      try {
        final bundle = KeyBundle.fromJson(raw);
        final person = KeyScope.personOf(bundle.scope);
        if (person == null || hiddenPeople.contains(person)) continue;
        final key = await bundle.openSurpriseKeyAsWeb(
          mine: keys,
          view: chosen,
          webDeviceId: webDeviceId,
        );
        check();
        ring = ring.withKey(
          key,
          registryEpoch: chosen.epoch,
          allowed: chosen.entitledDevices(key.personId),
        );
      } on KeyBundleException {
        continue;
      } on KeyringConflictException {
        continue;
      }
    }
    final relevant = [
      for (final ref in snap.slots)
        if (ref.personId != mine &&
            !hiddenPeople.contains(ref.personId) &&
            chosen.entitled(ref.deviceId, ref.personId) != null)
          ref,
    ];
    final keyedPeople = ring.people;
    final wanted = <SealedSlot>[];
    final live = <String>{};
    for (final ref in relevant) {
      if (!keyedPeople.contains(ref.personId)) continue;
      live.add(ref.key);
      final cached = _cache[ref.key];
      if (cached != null && cached.$1 == ref.version) {
        wanted.add(cached.$2);
        continue;
      }
      final got = await transport.getSlot(
        auth,
        version: snap.version,
        personId: ref.personId,
        deviceId: ref.deviceId,
      );
      check();
      if (got is V2SlotMissing) {
        _cache.remove(ref.key);
        continue;
      }
      if (got is! V2SlotOk ||
          got.version != snap.version ||
          got.slotVersion != ref.version) {
        throw const SyncTransportException(
          SyncFailure.server,
          'snapshot slot unavailable',
        );
      }
      try {
        final slot = SealedSlot.parse(got.data);
        if (slot.header.personId != ref.personId ||
            slot.header.writer != ref.deviceId) {
          continue;
        }
        _cache[ref.key] = (ref.version, slot);
        wanted.add(slot);
      } on ProtectedEnvelopeException {
        continue;
      }
    }
    _cache.removeWhere((key, _) => !live.contains(key));
    final serverTime = transport.serverNow;
    final (verified, _) = await (serverTime == null
        ? SlotSet.verified(wanted, view: chosen)
        : withClock(
            Clock.fixed(serverTime),
            () => SlotSet.verified(wanted, view: chosen),
          ));
    check();
    final unverified = <String>{};
    for (final ref in relevant) {
      if (verified.slotOf(ref.personId, ref.deviceId) != null) continue;
      _cache.remove(ref.key);
      unverified.add(ref.personId);
    }
    final scopes = <String, OpenedScope>{};
    for (final p in keyedPeople) {
      if (p == mine || hiddenPeople.contains(p)) continue;
      final scope = await openScope(
        personId: p,
        slots: verified,
        keyring: ring,
        view: chosen,
      );
      check();
      // Sin ningún slot legible (falta la clave con que sellan todos) la
      // persona no está abierta: se ve su bloque, no una lista vacía que
      // invitaría a duplicar sus regalos (revisión de seguridad, M2).
      if (scope == null) continue;
      if (scope.parts.isNotEmpty) {
        scopes[p] = scope;
      } else if (scope.unreadableWriters.isNotEmpty) {
        // Keep the failure when dropping the empty scope.
        unverified.add(p);
      }
    }
    view = chosen;
    person = mine;
    keyring = ring;
    slots = verified;
    opened = Map.unmodifiable(scopes);
    _unverifiedSlotPeople = Set.unmodifiable(unverified);
    // Sin nada abierto: si hay sorpresas de alguien más, faltan sus claves.
    state =
        scopes.isEmpty &&
            snap.slots.any(
              (r) => r.personId != mine && r.deviceId != webDeviceId,
            )
        ? WebSecretsState.waitingKeys
        : WebSecretsState.open;
  }

  void _drop(WebSecretsState next) {
    final inbox = ownInbox;
    final manifestPeople = _snapshotSlotPeople;
    clear();
    ownInbox = inbox;
    _snapshotSlotPeople = manifestPeople;
    state = next;
  }
}
