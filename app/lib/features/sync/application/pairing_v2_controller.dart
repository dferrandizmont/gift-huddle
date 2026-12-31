// Emparejamiento v2 en la app: el anfitrión (QR «Está aquí» y enlace «Está
// lejos») y el invitado, con migración de v1 a v2 al empezar (ADR 0004).
// La interfaz solo lee estos estados y llama a sus métodos.
library;

import 'dart:async';
import 'dart:math';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/device/device_name.dart';
import '../../../core/prefs/shared_preferences_provider.dart';
import '../../../core/sync/access_policy.dart' show livePeopleOf;
import '../../../core/sync/device_keys.dart';
import '../../../core/sync/device_registry.dart';
import '../../../core/sync/envelope.dart'
    show FamilyKey, encodeBase64Url, kCommonEnvelopeV4Version;
import '../../../core/sync/family_doc.dart' show FamilyDoc;
import '../../../core/sync/hlc.dart';
import '../../../core/sync/model.dart' show Recipient, reconcileGiverCopies;
import '../../../core/sync/protected_doc.dart'
    show commonHidesGiftsFor, nothingToProtectFor;
import '../../../core/sync/pairing_v2.dart';
import '../../family/application/family_controller.dart';
import '../../family/application/gift_logic.dart' show newId;
import '../../family/data/device_keys_store.dart';
import '../../family/data/family_store.dart';
import '../../family/data/generation_store.dart';
import '../data/sync_config.dart';
import '../data/sync_transport.dart';
import '../data/sync_transport_v2.dart';
import '../data/sync_transport_common.dart';
import '../../web_device/data/guard_client.dart';
import '../../web_device/data/vault_crypto.dart';
import '../invites/invite_link.dart';
import 'app_sync_v2_local.dart';
import 'common_v2_cutover.dart' show kCommonFormatLatest;
import 'family_snapshot.dart';
import 'generation_v2.dart';
import 'identity_rules_provider.dart' show identityRulesProvider;
import 'invite_paces_provider.dart';
import 'invite_poll_pacer.dart';
import 'migration_v2.dart';
import 'pairing_v2_flow.dart';
import 'surprise_migration.dart' show SurpriseMigrationNoticeRequired;
import 'recovery_providers.dart'
    show
        RecoveryApplicationException,
        recoveryMaintenanceWithinLock,
        requireNoPendingRestore;
import '../../groups/application/phone_groups.dart' show groupActionsProvider;
import 'sync_controller.dart';
import 'sync_v2_engine.dart';

// Solo etiquetas de código y tipos: nunca el mensaje, la pila ni la respuesta.
String _failureCode(String phase, Object error) {
  final kind = error is SyncTransportException
      ? 'SyncTransportException.${error.failure.name}'
      : error.runtimeType.toString();
  final code = '$phase:$kind';
  debugPrint('pairingV2 $code');
  return code;
}

/// Si esta versión empareja en v2: hay servidor y cliente v2.
final pairingV2AvailableProvider = Provider<bool>(
  (ref) => ref.watch(syncV2TransportProvider) != null,
);

/// Si hay que avisar en Ajustes › Móviles de la familia de que hay que
/// volver a conectar los móviles: la familia sigue en v1 con otro móvil
/// emparejado, o ya migró pero queda alguno que escribió en v1 y no ha
/// vuelto a conectarse.
final syncReconnectNeededProvider = FutureProvider<bool>((ref) async {
  if (!ref.watch(pairingV2AvailableProvider)) return false;
  final fam = await ref.watch(familyControllerProvider.future);
  final identity = fam.identity;
  if (identity == null) return false;
  final store = ref.read(familyStoreProvider);
  final v2 = await store.readSyncV2();
  if (v2 == null) {
    return identity.paired &&
        await store.readCommonFormatFloor() < kCommonEnvelopeV4Version;
  }
  return await store.readLegacyV1() != null;
});

/// Pasa la familia de este móvil a v2 si todavía está en v1 y devuelve lo
/// local de v2. Antes recoge los cambios pendientes de v1 (una vuelta, si
/// estaba emparejado) y guarda la clave v1 para fusionar lo que escriban
/// los que sigan en v1 y borrar después esa copia.
///
/// Todo pasa por un pendiente ([PendingV2]) escrito antes del documento: si
/// se corta, se termina con la misma clave nueva. Un documento que ya dice v2
/// sin identidad v2 (una migración cortada sin pendiente, o una marca que
/// llegó por la lista v1) estrena siempre clave: la que tiene el móvil la
/// conocen los de v1 (hallazgo 7).
Future<AppSyncV2Local> ensureV2Family(Ref ref) async {
  // La última vuelta v1 pide la misma cola al comprobar si ya hay v2.
  // Se espera antes de tomarla; dentro se vuelve a cargar todo el estado.
  final fam = await familySnapshot(ref);
  if (syncProtocolOf(fam.doc) == 1 &&
      fam.identity?.paired == true &&
      await ref.read(familyStoreProvider).readCommonFormatFloor() <
          kCommonEnvelopeV4Version) {
    await ref.read(syncControllerProvider.notifier).syncNow();
  }
  return ref
      .read(v2FamilyLockProvider)
      .run(() => ensureV2FamilyWithinLock(ref));
}

/// The caller owns v2FamilyLockProvider; this function never reacquires it.
Future<AppSyncV2Local> ensureV2FamilyWithinLock(Ref ref) async {
  await finishPendingV2(ref);
  var existing = await AppSyncV2Local.load(ref);
  if (existing != null) return existing;
  final store = ref.read(familyStoreProvider);
  // What reads as missing could be there: a new identity would take the place
  // of the one that the rest of the family knows.
  await store.confirmMissingV2();
  existing = await AppSyncV2Local.load(ref);
  if (existing != null) return existing;
  final family = ref.read(familyControllerProvider.notifier);
  final keysStore = ref.read(deviceKeysStoreProvider);
  final fam = await familySnapshot(ref);
  final identity = fam.identity;
  final v1Key = family.familyKey;
  if (identity == null || v1Key == null) {
    throw StateError('no hay familia');
  }
  final protocol = syncProtocolOf(fam.doc);
  final keys = await keysStore.read() ?? await keysStore.create();
  if (protocol == 1) {
    final commonV4 =
        await store.readCommonFormatFloor() == kCommonEnvelopeV4Version;
    final migration = await migrateToV2(
      v1Doc: fam.doc,
      // This marks the format change, not the date of a user edit. A phone
      // whose clock needs correcting can retry its first creation immediately.
      clock: HlcClock(
        node: identity.node,
        last: fam.doc.maxStamp,
        physicalNow: () =>
            DateTime.fromMillisecondsSinceEpoch(fam.doc.maxStamp?.millis ?? 0),
      ),
      keys: keys,
      deviceId: identity.node,
      personId: identity.selfRecipientId,
    );
    // Lo primero, la clave y el syncId nuevos: el documento con la marca va
    // después y la identidad v2, la última.
    await store.savePendingV2(
      PendingV2(
        key: migration.familyKey,
        syncId: migration.identity.syncId,
        fromV1: !commonV4,
      ).toJson(),
    );
    await store.saveRegistry(migration.registry);
    if (commonV4) {
      await store.saveLegacyV1(null);
      await store.saveV1ProofKey(null);
    } else if (identity.paired) {
      await store.saveLegacyV1(
        LegacyV1(
          listId: identity.listId,
          key: v1Key,
          since: clock.now(),
          nodes: writerNodesOf(fam.doc),
        ).toJson(),
      );
      await store.saveV1ProofKey(null);
    } else {
      // Sin emparejar en v1 también pudo leer su QR otro móvil que este no
      // llegó a ver: la clave se guarda solo para probarla (hallazgo 6).
      await store.saveV1ProofKey({
        'l': identity.listId,
        'k': v1Key.toBase64Url(),
        's': clock.now().millisecondsSinceEpoch,
      });
    }
    await store.saveSyncV2State(const V2SyncState().toJson());
    // El documento con la marca va antes que la identidad v2: desde la marca
    // este móvil ya no habla en v1 (ver `SyncController`), y con la
    // identidad, en v2.
    await family.installV2(
      listId: identity.listId,
      node: identity.node,
      key: migration.familyKey,
      doc: migration.common,
    );
    await store.saveSyncV2(
      commonV4
          ? SyncIdentityV2(
              listId: migration.identity.listId,
              deviceId: migration.identity.deviceId,
              syncId: migration.identity.syncId,
            )
          : migration.identity,
    );
    await store.savePendingV2(null);
  } else {
    // El documento dice v2 y no hay identidad ni pendiente: clave nueva
    // siempre, nunca la que tiene este móvil.
    await store.savePendingV2((await PendingV2.fresh(fromV1: true)).toJson());
    await finishPendingV2(ref);
  }
  final local = await AppSyncV2Local.load(ref);
  if (local == null) throw StateError('no se ha podido pasar a v2');
  return local;
}

// ------------------------------------------------------------- anfitrión

/// En qué punto está el emparejamiento que ofrece este móvil.
enum PairingV2HostPhase {
  /// Nada en marcha.
  idle,

  /// «¿Para quién es el móvil nuevo?» (1.0.6): quien invita elige la persona
  /// antes de crear nada ([PairingV2HostController.choose] y después
  /// [PairingV2HostController.start]).
  choosePerson,

  /// La familia sigue en v1 con otros móviles conectados: pasarla a v2 no se
  /// puede deshacer y hay que confirmarlo antes
  /// ([PairingV2HostController.confirmMigration]; hallazgo 8).
  confirmMigration,

  /// Pasando a v2 si hace falta y creando la invitación.
  preparing,

  /// Enseñando el QR o el enlace; nadie ha respondido.
  waiting,

  /// El otro móvil ha respondido: hay que comparar el código.
  compare,

  /// Los códigos coinciden y el otro móvil dice ser de una persona: hay que
  /// confirmarlo aparte ([PairingV2HostController.confirmPerson]; hallazgo
  /// 3).
  confirmPerson,

  /// Publicando la ficha y aprobando.
  approving,

  /// El otro móvil ya puede entrar.
  done,

  /// «No coinciden», cancelado o caducado: la invitación ya no vale.
  cancelled,

  /// No se ha podido.
  failed,
}

/// Estado del emparejamiento del anfitrión.
@immutable
class PairingV2HostState {
  /// Crea el estado.
  const PairingV2HostState(
    this.phase, {
    this.link,
    this.code,
    this.guestWithoutPerson = false,
    this.guestPersonId,
    this.guestPersonName,
    this.notReady = false,
    this.failureCode,
    this.rateLimited = false,
    this.retryAfter,
    this.retryAt,
    this.needsNewWebQr = false,
    this.people = const [],
    this.selfPersonId,
    this.hostPicked = false,
    this.needsSelfPerson = false,
    this.protectFailed = false,
    this.guestOutdated = false,
    this.approveFailed = false,
    this.hostPending = false,
    this.versionMismatch = false,
    this.needsPrivacyNotice = false,
  });

  /// Si antes de invitar hay que preguntar «¿Quién eres?»
  /// (`selfPersonGateProvider`).
  bool get needsWhoAreYou => selfPersonId == null;

  /// Fase.
  final PairingV2HostPhase phase;

  /// Las personas de la familia, para [PairingV2HostPhase.choosePerson].
  final List<PairingV2Person> people;

  /// De quién es este móvil («Este móvil es de»), o null. Sin persona, este
  /// móvil no puede conectar el de otra persona ([needsSelfPerson]).
  final String? selfPersonId;

  /// Este móvil ha elegido la persona del móvil nuevo (1.0.6): entonces
  /// [guestPersonId] y [guestPersonName] son esa persona desde
  /// [PairingV2HostPhase.waiting] (null: «alguien que no está en la lista»),
  /// y al coincidir los códigos se aprueba sin otro paso.
  final bool hostPicked;

  /// Falló porque este móvil no tiene persona y quería conectar el móvil de
  /// otra: antes hay que decir de quién es este (no se ha creado nada).
  final bool needsSelfPerson;

  /// Falló al aprobar porque no se pudieron poner en secreto los regalos
  /// para [guestPersonName]: el móvil nuevo no se ha conectado.
  final bool protectFailed;

  /// La versión del invitado no entiende el protocolo exigido por la familia.
  final bool guestOutdated;

  /// Falló al aprobar (sea por la protección o por otra causa): el otro móvil
  /// queda quitado y puede que tenga que volver a conectarse (B8, ADR 0009).
  final bool approveFailed;

  /// Este móvil espera que otro apruebe su ficha antes de invitar.
  final bool hostPending;

  /// El formato de la sesión es incompatible. Hay que abrir otra invitación.
  final bool versionMismatch;

  /// El anfitrión debe aceptar el aviso antes de entregar el común RG 4.
  final bool needsPrivacyNotice;

  /// Enlace de la invitación (`https://<origen>/i#<id>`): lo lleva el QR y
  /// es lo que se comparte. No lleva ninguna clave.
  final String? link;

  /// El código de seis cifras (solo en [PairingV2HostPhase.compare] y
  /// después).
  final String? code;

  /// El otro móvil no ha elegido persona: la pantalla tiene que decirlo y
  /// confirmarlo a propósito (N2).
  final bool guestWithoutPerson;

  /// La persona que dice ser el otro móvil (id estable), o null.
  final String? guestPersonId;

  /// Su nombre en la copia de este móvil (para «Este móvil dice ser de…»).
  final String? guestPersonName;

  /// Falló porque no hay servidor, la sincronización está apagada o no hay
  /// red.
  final bool notReady;

  /// Diagnóstico sin datos de la familia, ids ni claves.
  final String? failureCode;

  /// La creación de la lista o invitación ha agotado su cupo.
  final bool rateLimited;
  final Duration? retryAfter;

  /// Desde cuándo se puede volver a intentar, si el servidor dio un plazo.
  final DateTime? retryAt;

  /// invite_exists: ask the browser for a fresh QR, never retry this id.
  final bool needsNewWebQr;

  PairingV2HostState _as(PairingV2HostPhase next) => PairingV2HostState(
    next,
    link: link,
    code: code,
    guestWithoutPerson: guestWithoutPerson,
    guestPersonId: guestPersonId,
    guestPersonName: guestPersonName,
    failureCode: failureCode,
    hostPicked: hostPicked,
  );
}

/// El emparejamiento v2 que ofrece este móvil.
class PairingV2HostController extends Notifier<PairingV2HostState> {
  PairingV2HostController({this._pollRandom, this._pollElapsed});

  final Random? _pollRandom;
  final Duration Function()? _pollElapsed;
  WebPairingQr? _webQr;
  String? _webPerson;

  /// La persona que eligió este móvil para el móvil nuevo ([start]).
  String? _guestPerson;
  PairingV2Host? _host;
  Timer? _timer;
  InvitePollPacer? _pacer;
  int _run = 0;

  /// Sube solo al empezar un emparejamiento ([_start]): una cancelación en
  /// vuelo se rinde si ha empezado otro, no si solo se ha cerrado la pantalla.
  int _starts = 0;

  @override
  PairingV2HostState build() {
    ref.onDispose(_stop);
    return const PairingV2HostState(PairingV2HostPhase.idle);
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// Si hay un sondeo programado (las pruebas comprueban que se para).
  @visibleForTesting
  bool get polling => _timer?.isActive ?? false;

  /// Si empezar pasaría a v2 una familia v1 que tiene otros móviles
  /// conectados (lo que no se puede deshacer).
  Future<bool> _migrationNeedsConsent() async {
    final store = ref.read(familyStoreProvider);
    if (await store.readSyncV2() != null) return false;
    final identity = (await familySnapshot(ref)).identity;
    return identity != null && identity.paired;
  }

  /// Primer paso (1.0.6): enseña las personas para elegir de quién es el
  /// móvil nuevo ([PairingV2HostPhase.choosePerson]). No crea nada; si había
  /// una invitación en marcha, la cancela.
  Future<void> choose() async {
    final run = ++_run;
    _stop();
    final previous = _host;
    _host = null;
    if (previous != null) unawaited(previous.cancel());
    final fam = await familySnapshot(ref);
    if (run != _run || !ref.mounted) return;
    final live = livePeopleOf(fam.doc);
    final self = fam.identity?.selfRecipientId;
    final hasSelf = self != null && live.contains(self);
    state = PairingV2HostState(
      PairingV2HostPhase.choosePerson,
      people: [
        for (final r in fam.view.recipients) PairingV2Person(r.id, r.name),
      ],
      selfPersonId: hasSelf ? self : null,
    );
  }

  /// «No está en la lista» o, con [noGifts], «Nadie» para el móvil nuevo
  /// (1.0.6): da de alta a [name] (con [noGifts], alguien que solo regala) y
  /// empieza la invitación para esa persona ([start]).
  Future<void> startForNewPerson(String name, {bool noGifts = false}) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) throw ArgumentError.value(name, 'name');
    final family = ref.read(familyControllerProvider.notifier);
    final fam = await familySnapshot(ref);
    final id = newId();
    await family.upsertRecipient(
      Recipient(
        id: id,
        name: trimmed,
        colorIndex: fam.fullView.recipients.length,
        archived: false,
        noGifts: noGifts,
        inReparto: !noGifts,
      ),
    );
    await start(guestPerson: id);
  }

  /// Empieza (o vuelve a empezar) un emparejamiento para el móvil de
  /// [guestPerson], la persona que ha elegido este móvil (1.0.6: el móvil
  /// nuevo entra ya con esa persona, sin elegir nada él; quien no está en la
  /// lista se da de alta antes con [startForNewPerson], y «Nadie» es una
  /// persona que solo regala). Si la familia sigue en v1 con otros móviles
  /// conectados, primero pide confirmación
  /// ([PairingV2HostPhase.confirmMigration]) y no toca nada.
  ///
  /// Este móvil tiene que ser de alguien: si no, falla con
  /// [PairingV2HostState.needsSelfPerson] sin crear nada («¿Quién eres?»).
  /// Antes de crear la invitación intenta poner en secreto los regalos para
  /// [guestPerson]; el intento que cuenta es el de antes de aprobar.
  Future<void> start({required String guestPerson}) {
    _webQr = null;
    _webPerson = null;
    _guestPerson = guestPerson;
    return _start(migrationConfirmed: false);
  }

  /// Mobile UI: scan, then call this method. No offer is created until the
  /// QR has been validated. 1.0.6 (ADR 0009): the web is an extension of
  /// this phone, so by default it inherits this phone's person
  /// ([guestPerson] stays only for tests and older flows).
  Future<void> startWeb(
    String qr, {
    String? guestPerson,
    String origin = kWebPairingOrigin,
  }) async {
    final parsed = WebPairingQr.parse(qr, origin: origin);
    final family = await familySnapshot(ref);
    await _requireWebSponsor(family);
    final person = guestPerson ?? family.identity?.selfRecipientId;
    if (person != null &&
        !family.fullView.recipients.any((p) => p.id == person)) {
      throw const PairingException('esa persona no existe');
    }
    _webQr = parsed;
    _webPerson = person;
    _guestPerson = null;
    await _start(migrationConfirmed: false);
  }

  Future<void> _requireWebSponsor(FamilyState family) async {
    if (family.identity?.inheritedSharedList == true &&
        (await ref.read(familyControllerProvider.notifier).currentPersonView())
                ?.hasApprovedIdentity !=
            true) {
      throw const PairingException('reconnect_mobile_first');
    }
  }

  /// Mobile credential only. The header is just a route identifier here;
  /// salt/token/version are not sent by GuardClient.resume.
  Future<void> resumeWebUnlock(String deviceId, {GuardClient? guard}) async {
    final local = await AppSyncV2Local.load(ref);
    if (local == null) throw StateError('no hay familia v2');
    final family = await familySnapshot(ref);
    final rules = identityRulesForCommonFormat(await local.commonFormatFloor());
    final view = await local.registry().then(
      (r) => r.viewFor(
        rules: rules,
        me: local.identity.deviceId,
        mySigningKey: local.keys.publicKeys.signing,
        livePeople: family.fullView.recipients.map((r) => r.id).toSet(),
      ),
    );
    if (view.device(deviceId)?.kind != DeviceKind.web) {
      throw const PairingException('esa ficha no es web');
    }
    final rawTransport = ref.read(syncTransportProvider);
    final client =
        guard ??
        (rawTransport is BaseSyncTransport
            ? GuardClient(
                base: rawTransport.endpoint.base,
                send: (method, uri, {body, headers = const {}}) => rawTransport
                    .send(method, uri, body: body, headers: headers),
              )
            : throw StateError('no hay transporte de guarda'));
    await client.resume(
      VaultHeader(
        syncId: local.identity.syncId,
        deviceId: deviceId,
        salt: const [],
        guardToken: const [],
        guardVersion: 1,
      ),
      local.keys.serviceCredential,
    );
  }

  /// La clave v1 que este móvil conserva de [listId] tras migrar, o null: con
  /// ella la invitación prueba a los móviles de v1 que es su misma lista
  /// (hallazgo 6).
  Future<FamilyKey?> _legacyV1Key(String listId) async {
    final store = ref.read(familyStoreProvider);
    final raw = await store.readLegacyV1();
    if (raw != null) {
      try {
        final legacy = LegacyV1.fromJson(raw);
        if (legacy.listId == listId) return legacy.key;
      } on FormatException {
        // Se mira la de las pruebas.
      }
    }
    final proof = await store.readV1ProofKey();
    final since = proof is Map && proof['s'] is int
        ? DateTime.fromMillisecondsSinceEpoch(proof['s'] as int)
        : null;
    // Mismo plazo que `LegacyV1`; sin fecha, caducada.
    if (since == null || clock.now().difference(since) >= kLegacyV1MaxAge) {
      if (proof != null) await store.saveV1ProofKey(null);
      return null;
    }
    if (proof is Map && proof['l'] == listId && proof['k'] is String) {
      try {
        return FamilyKey.fromBase64Url(proof['k'] as String);
      } on ArgumentError {
        return null;
      }
    }
    return null;
  }

  /// Tras aceptar el aviso de las sorpresas (RG 4, ADR 0011), cuando el
  /// emparejamiento había parado por [PairingV2HostState.needsPrivacyNotice]:
  /// lo reintenta con la misma persona o el mismo QR de la web. Si había
  /// fallado al aprobar, la invitación ya está cerrada y se vuelve a la
  /// elección de persona.
  Future<void> retryAfterNotice() async {
    final current = state;
    if (current.phase != PairingV2HostPhase.failed ||
        !current.needsPrivacyNotice) {
      return;
    }
    if (current.approveFailed && _webQr == null) {
      await choose();
    } else {
      await _start(migrationConfirmed: false);
    }
  }

  /// «Continuar» en el aviso de pasar a la sincronización nueva.
  Future<void> confirmMigration() async {
    if (state.phase != PairingV2HostPhase.confirmMigration) return;
    await _start(migrationConfirmed: true);
  }

  Future<void> _start({required bool migrationConfirmed}) async {
    ref.read(familyStoreProvider).requireMobileOperation('invite');
    _starts++;
    final run = ++_run;
    _stop();
    final previous = _host;
    _host = null;
    if (previous != null) unawaited(previous.cancel());
    final transport = ref.read(syncV2TransportProvider);
    final endpoint = ref.read(syncEndpointProvider);
    if (transport == null || endpoint == null) {
      state = PairingV2HostState(
        PairingV2HostPhase.failed,
        notReady: true,
        failureCode: _failureCode('config', StateError('unavailable')),
      );
      return;
    }
    var phase = 'migration';
    final sync = ref.read(syncControllerProvider.notifier);
    final picked = _webQr == null;
    final person = picked ? _guestPerson : null;
    String? personName;
    try {
      // 1.0.6: para invitar a otro dispositivo (móvil o web), este móvil
      // tiene que ser de una persona («¿Quién eres?», antes de crear la
      // familia v2; «Nadie» también es una persona, que solo regala).
      phase = 'person';
      final fam = await familySnapshot(ref);
      if (run != _run || !ref.mounted) return;
      if (fam.identity?.inheritedSharedList == true &&
          await syncServiceRevoked(ref, inheritedSharedList: true)) {
        throw const PairingException('reconnect_mobile_first');
      }
      final live = livePeopleOf(fam.doc);
      final self = fam.identity?.selfRecipientId;
      final hasSelf = self != null && live.contains(self);
      if (person != null) {
        for (final r in fam.fullView.recipients) {
          if (r.id == person) personName = r.name;
        }
        if (!live.contains(person) || personName == null) {
          throw const PairingException('esa persona no existe');
        }
      }
      // Sin persona, este móvil no tiene derecho a las sorpresas de nadie:
      // no podría poner en secreto los regalos del móvil nuevo.
      if (!hasSelf) {
        state = PairingV2HostState(
          PairingV2HostPhase.failed,
          needsSelfPerson: true,
          hostPicked: picked,
          guestPersonId: person,
          guestPersonName: personName,
          failureCode: _failureCode(
            phase,
            const PairingException('este móvil no tiene persona'),
          ),
        );
        return;
      }
      phase = 'migration';
      if (!migrationConfirmed) {
        final ask = await _migrationNeedsConsent();
        if (run != _run || !ref.mounted) return;
        if (ask) {
          state = const PairingV2HostState(PairingV2HostPhase.confirmMigration);
          return;
        }
      }
      state = const PairingV2HostState(PairingV2HostPhase.preparing);
      sync.setV2Pairing(true);
      final local = await ensureV2Family(ref);
      final store = ref.read(familyStoreProvider);
      final view = await (await local.registry()).viewFor(
        rules: identityRulesForCommonFormat(await local.commonFormatFloor()),
        me: local.identity.deviceId,
        mySigningKey: local.keys.publicKeys.signing,
        livePeople: const {},
      );
      final inviteCopy =
          !view.paired &&
          !await store.remoteSyncEnabled() &&
          !await store.recoveryActivationPending();
      if (inviteCopy) await sync.markV2InviteCopy(local.identity.syncId);
      // La web también (1.0.6): los regalos para su persona, igual que para
      // un móvil. Si es la de este móvil, no hay nada que ocultar.
      final protectFirst = picked ? person : _webPerson;
      if (protectFirst != null) {
        if (transport.hasServiceClock && !(await local.readState()).created) {
          // The protection policy is saved before the invite. Check the
          // service time before writing it with an uncorrected local clock.
          phase = 'create';
          if (transport.serverNow == null) {
            await transport.getList(
              V2Auth(
                syncId: local.identity.syncId,
                deviceId: local.identity.deviceId,
                credential: local.keys.serviceCredential,
              ),
            );
          }
          if (run != _run || !ref.mounted) return;
          transport.checkPhoneUploadStamp(null);
        }
        // Primer intento (1.0.6): los regalos para esa persona, en secreto
        // antes de enseñar nada. Si este móvil aún no puede (por ejemplo,
        // espera a que aprueben su persona), vale el intento de antes de
        // aprobar, que falla en cerrado.
        phase = 'protect';
        await ref
            .read(familyControllerProvider.notifier)
            .protectBeforeInvite(protectFirst);
      }
      await ref.read(syncControllerProvider.notifier).firstUploadSettled();
      final host = await PairingV2Host.start(
        transport: transport,
        local: local,
        lock: ref.read(v2FamilyLockProvider),
        onPhase: (next) => phase = next,
        beforeCreate: () async {
          if (!picked) await _requireWebSponsor(await familySnapshot(ref));
          // A person change can finish while an ordinary sync PUT is still
          // in flight. Finish its recovery invalidation before inviting.
          if (await store.recoveryPersonInvalidationPending()) {
            await (await recoveryMaintenanceWithinLock(ref))?.maintain();
          }
        },
        web: _webQr,
        guestPerson: picked ? person : _webPerson,
        inviteCopy: inviteCopy,
        v1Key: await _legacyV1Key(local.identity.listId),
        hostPicksPerson: picked,
      );
      if (run != _run || !ref.mounted) {
        unawaited(host.cancel());
        return;
      }
      _host = host;
      // La ruta autenticada cuenta para la credencial y la IP, que puede
      // compartir con la web. Se reserva margen para la revelación.
      _pacer = InvitePollPacer(
        base: ref.read(syncTimingProvider).inviteHostPoll,
        budget: kInviteHostPollBudget,
        window: ref.read(syncTimingProvider).inviteHostPoll * 60,
        random: _pollRandom,
        elapsed: _pollElapsed,
        shared: ref.read(invitePacesProvider),
        invite: host.inviteId,
      );
      state = PairingV2HostState(
        PairingV2HostPhase.waiting,
        link: inviteLink(endpoint.invitationHost, host.inviteId),
        hostPicked: picked,
        guestPersonId: person,
        guestPersonName: personName,
        guestWithoutPerson: picked && person == null,
      );
      _schedule(run);
    } on V2InviteConflictException catch (e) {
      sync.setV2Pairing(false);
      if (run != _run || !ref.mounted) return;
      state = PairingV2HostState(
        PairingV2HostPhase.failed,
        needsNewWebQr: e.code == 'invite_exists',
        failureCode: _failureCode(phase, e),
      );
    } on SyncTransportException catch (e) {
      sync.setV2Pairing(false);
      if (run != _run || !ref.mounted) return;
      state = PairingV2HostState(
        PairingV2HostPhase.failed,
        notReady: e.failure == SyncFailure.network,
        rateLimited: e.failure == SyncFailure.rateLimited,
        retryAfter: e.retryAfter,
        retryAt: _retryAt(e.failure == SyncFailure.rateLimited, e.retryAfter),
        failureCode: _failureCode(phase, e),
      );
    } on Object catch (e) {
      sync.setV2Pairing(false);
      if (run != _run || !ref.mounted) return;
      state = PairingV2HostState(
        PairingV2HostPhase.failed,
        failureCode: _failureCode(phase, e),
        versionMismatch: e is PairingV2VersionMismatchException,
        needsPrivacyNotice: e is SurpriseMigrationNoticeRequired,
      );
    } finally {
      if (ref.mounted) ref.invalidate(identityRulesProvider);
    }
  }

  static DateTime? _retryAt(bool limited, Duration? retryAfter) =>
      limited && retryAfter != null && retryAfter > Duration.zero
      ? clock.now().add(retryAfter)
      : null;

  void _schedule(int run, {bool limited = false, Duration? retryAfter}) {
    // Un sondeo viejo no toca el temporizador ni la cadencia del nuevo.
    if (run != _run || !ref.mounted) return;
    _timer?.cancel();
    final pacer = _pacer;
    final Duration wait;
    if (pacer == null) {
      wait = ref.read(syncTimingProvider).inviteHostPoll;
    } else if (limited) {
      wait = pacer.limited(retryAfter);
    } else if (pacer.inWindow >= 5) {
      // Tras cinco consultas rápidas (1-2 s), espacia a 2,5-3 s para no
      // agotar el presupuesto de 60 s y dejar de preguntar de golpe.
      wait = pacer.next(base: pacer.base * 2.5, spread: pacer.spread ~/ 2);
    } else {
      wait = pacer.next();
    }
    _timer = Timer(wait, () {
      if (run != _run || !ref.mounted) return;
      unawaited(_check(run).catchError((Object _) {}));
    });
  }

  /// Mira ya si el otro móvil ha respondido (también lo hace solo, cada
  /// `SyncTiming.inviteHostPoll`).
  Future<void> check() => _check(_run);

  Future<void> _check(int run) async {
    final host = _host;
    if (host == null) return;
    if (state.phase == PairingV2HostPhase.compare ||
        state.phase == PairingV2HostPhase.confirmPerson) {
      try {
        _pacer?.sent();
        await host.ensureAlive();
        if (run != _run ||
            !ref.mounted ||
            (state.phase != PairingV2HostPhase.compare &&
                state.phase != PairingV2HostPhase.confirmPerson)) {
          return;
        }
        _pacer?.succeeded();
        _schedule(run);
      } on InviteGoneException catch (e) {
        if (run == _run &&
            ref.mounted &&
            (state.phase == PairingV2HostPhase.compare ||
                state.phase == PairingV2HostPhase.confirmPerson)) {
          _end(
            PairingV2HostPhase.cancelled,
            failureCode: _failureCode('poll', e),
          );
        }
      } on PairingV2VersionMismatchException catch (e) {
        if (run != _run ||
            !ref.mounted ||
            (state.phase != PairingV2HostPhase.compare &&
                state.phase != PairingV2HostPhase.confirmPerson)) {
          return;
        }
        await host.cancel();
        if (run != _run || !ref.mounted) return;
        _end(
          PairingV2HostPhase.failed,
          failureCode: _failureCode('poll', e),
          versionMismatch: true,
        );
      } on Object catch (e) {
        if (run != _run ||
            !ref.mounted ||
            (state.phase != PairingV2HostPhase.compare &&
                state.phase != PairingV2HostPhase.confirmPerson)) {
          return;
        }
        final limited =
            e is SyncTransportException && e.failure == SyncFailure.rateLimited;
        _schedule(
          run,
          limited: limited,
          retryAfter: limited ? e.retryAfter : null,
        );
      }
      return;
    }
    if (state.phase != PairingV2HostPhase.waiting) return;
    try {
      _pacer?.sent();
      final answered = await host.poll();
      if (run != _run || !ref.mounted) return;
      _pacer?.succeeded();
      if (answered == null) {
        _schedule(run);
        return;
      }
      final person = answered.guestPersonId;
      String? name;
      if (person != null) {
        final fam = await familySnapshot(ref);
        for (final r in fam.fullView.recipients) {
          if (r.id == person) name = r.name;
        }
        if (run != _run || !ref.mounted) return;
        if (name == null) {
          // `poll` ya rechaza a quien no existe; por si se borró entre medias.
          await host.cancel();
          _end(
            PairingV2HostPhase.failed,
            failureCode: _failureCode(
              'person',
              const PairingException('persona ausente'),
            ),
          );
          return;
        }
      }
      state = PairingV2HostState(
        PairingV2HostPhase.compare,
        link: state.link,
        code: answered.code,
        guestWithoutPerson: person == null,
        guestPersonId: person,
        guestPersonName: name,
        hostPicked: host.hostPicksPerson,
      );
      _schedule(run);
    } on InviteGoneException catch (e) {
      // De una invitación vieja: la nueva no se toca.
      if (run != _run || !ref.mounted) return;
      _end(PairingV2HostPhase.cancelled, failureCode: _failureCode('poll', e));
    } on PairingException catch (e) {
      if (run != _run || !ref.mounted) return;
      // La respuesta no valía (o era de una persona que no existe) y la
      // invitación ya está borrada.
      if (e is PairingV2VersionMismatchException) await host.cancel();
      if (run != _run || !ref.mounted) return;
      _end(
        PairingV2HostPhase.failed,
        failureCode: _failureCode('poll', e),
        guestOutdated: e is PairingGuestOutdatedException,
        versionMismatch: e is PairingV2VersionMismatchException,
      );
    } on Object catch (e) {
      if (run == _run && ref.mounted) {
        state = PairingV2HostState(
          state.phase,
          link: state.link,
          failureCode: _failureCode('poll', e),
          hostPicked: state.hostPicked,
          guestPersonId: state.guestPersonId,
          guestPersonName: state.guestPersonName,
          guestWithoutPerson: state.guestWithoutPerson,
        );
      }
      final limited =
          e is SyncTransportException && e.failure == SyncFailure.rateLimited;
      if (run == _run && ref.mounted) {
        _schedule(
          run,
          limited: limited,
          retryAfter: limited ? e.retryAfter : null,
        );
      }
    }
  }

  /// «Coinciden». Si la persona la eligió este móvil (1.0.6), da acceso al
  /// otro móvil como de esa persona. Si no (la web y las versiones viejas) y
  /// el otro móvil dice ser de alguien, antes hay que confirmarlo aparte
  /// ([confirmPerson]); si no, da acceso al otro móvil.
  Future<void> confirm() async {
    final host = _host;
    if (host == null || state.phase != PairingV2HostPhase.compare) return;
    if (state.guestPersonId != null && !host.hostPicksPerson) {
      state = state._as(PairingV2HostPhase.confirmPerson);
      return;
    }
    await _approve(confirmedPersonId: state.guestPersonId);
  }

  /// «Sí, es de…»: da acceso al otro móvil como de esa persona.
  Future<void> confirmPerson() async {
    if (_host == null || state.phase != PairingV2HostPhase.confirmPerson) {
      return;
    }
    await _approve(confirmedPersonId: state.guestPersonId);
  }

  Future<void>? _approving;
  Future<void>? _cancelling;

  /// Until the access that is being given is given, or fails. The group is not
  /// left meanwhile: the other phone would be half in.
  Future<void> approvalSettled() async => await _approving;

  /// Withdraws what this group was offering, because it is being left. It ends
  /// when the server has been told: without network, the invitation expires on
  /// its own.
  Future<void> withdraw() async {
    dismiss();
    await _cancelling;
  }

  Future<void> _approve({required String? confirmedPersonId}) {
    final approving = _giveAccess(confirmedPersonId: confirmedPersonId);
    _approving = approving.then<void>((_) {}, onError: (_, _) {});
    return approving;
  }

  Future<void> _giveAccess({required String? confirmedPersonId}) async {
    final host = _host!;
    final run = _run;
    final current = state;
    _stop();
    state = current._as(PairingV2HostPhase.approving);
    // La web pasa por el mismo intento obligatorio que un móvil (1.0.6).
    final protect = host.hostPicksPerson || _webQr != null
        ? confirmedPersonId
        : null;
    final store = ref.read(familyStoreProvider);
    try {
      final fam = await familySnapshot(ref);
      // Hay que ocultar algo si el móvil nuevo es de otra persona que recibe
      // regalos (no el segundo móvil de la misma persona).
      final mustHide =
          protect != null &&
          protect != fam.identity?.selfRecipientId &&
          !nothingToProtectFor(fam.doc, protect);
      await host.confirm(
        guestWithoutPerson: current.guestWithoutPerson,
        confirmedPersonId: confirmedPersonId,
        // Segundo intento, el que cuenta (1.0.6): con la ficha del móvil
        // nuevo ya guardada y antes del checkpoint. Si no se puede, no se
        // aprueba.
        beforePublish: protect == null
            ? null
            : () => ref
                  .read(familyControllerProvider.notifier)
                  .protectForPairingWithinLock(protect),
        // Y en cada intento, el común exacto que se aprueba.
        verifyCheckpoint: mustHide
            ? (common) async => commonHidesGiftsFor(common, protect)
            // Quien solo regala se salta la protección solo si el común
            // exacto que se aprueba sigue sin ningún regalo vivo suyo (B5).
            : protect != null && protect != fam.identity?.selfRecipientId
            ? (common) async => nothingToProtectFor(common, protect)
            : null,
        readFormerSelf: store.readFormerSelf,
        onPending: store.savePairingPendingGuest,
        onSettled: () => store.savePairingPendingGuest(null),
      );
      if (run != _run || !ref.mounted) return;
      await ref.read(familyControllerProvider.notifier).markPaired();
      _host = null;
      _end(PairingV2HostPhase.done, code: current.code);
      if (ref.mounted) ref.invalidate(localRegistryReadProvider);
      unawaited(ref.read(syncControllerProvider.notifier).resumeAfterPairing());
    } on Object catch (e) {
      if (run != _run || !ref.mounted) return;
      await host.cancel();
      final rateLimited =
          _webQr != null &&
          e is SyncTransportException &&
          e.failure == SyncFailure.rateLimited;
      _end(
        PairingV2HostPhase.failed,
        failureCode: _failureCode('approve', e),
        dropCopy: !host.approvalUncertain,
        protectFailed:
            e is PairingProtectionException ||
            e is PairingCheckpointUnprotectedException,
        approveFailed: true,
        hostPending: e is PairingHostPendingException,
        versionMismatch: e is PairingV2VersionMismatchException,
        needsPrivacyNotice: e is SurpriseMigrationNoticeRequired,
        rateLimited: rateLimited,
        retryAfter: rateLimited ? e.retryAfter : null,
        personName: current.guestPersonName,
      );
    } finally {
      if (ref.mounted) ref.invalidate(identityRulesProvider);
    }
  }

  /// «No coinciden», «No es suyo» o cerrar: la invitación se borra y no se
  /// reintenta con la misma oferta.
  Future<void> cancel() => _cancel(PairingV2HostPhase.cancelled);

  Future<void> _cancel(PairingV2HostPhase endAs) {
    final cancelling = _withdraw(endAs);
    _cancelling = cancelling.then<void>((_) {}, onError: (_, _) {});
    return cancelling;
  }

  Future<void> _withdraw(PairingV2HostPhase endAs) async {
    final host = _host;
    _host = null;
    final starts = _starts;
    final run = ++_run;
    _stop();
    if (host != null) await host.cancel();
    // Mientras se borraba ha empezado otro emparejamiento: ni su estado ni su
    // lista son de este. Cerrar la pantalla, en cambio, no lo detiene.
    if (starts != _starts || !ref.mounted) return;
    final sync = ref.read(syncControllerProvider.notifier)..setV2Pairing(false);
    if (run == _run) state = PairingV2HostState(endAs);
    // Sin nadie nuevo, la lista que subió para invitar no se queda en el
    // servidor (hallazgo 14).
    if (host != null && !host.approvalUncertain) await sync.dropV2InviteCopy();
  }

  /// Vuelve a reposo (al cerrar la pantalla).
  void dismiss() {
    if (_host != null) {
      unawaited(_cancel(PairingV2HostPhase.idle));
    } else {
      _run++;
    }
    if (ref.mounted) state = const PairingV2HostState(PairingV2HostPhase.idle);
  }

  /// Termina el emparejamiento. Si acaba sin nadie nuevo ([dropCopy] y no
  /// [PairingV2HostPhase.done]), la lista que subió para invitar se borra
  /// del servidor si este móvil sigue solo (hallazgo 14).
  void _end(
    PairingV2HostPhase phase, {
    String? code,
    String? failureCode,
    bool dropCopy = true,
    bool protectFailed = false,
    bool guestOutdated = false,
    bool approveFailed = false,
    bool hostPending = false,
    bool versionMismatch = false,
    bool needsPrivacyNotice = false,
    bool rateLimited = false,
    Duration? retryAfter,
    String? personName,
  }) {
    _stop();
    final sync = ref.read(syncControllerProvider.notifier)..setV2Pairing(false);
    state = PairingV2HostState(
      phase,
      code: code,
      failureCode: failureCode,
      protectFailed: protectFailed,
      guestOutdated: guestOutdated,
      approveFailed: approveFailed,
      hostPending: hostPending,
      versionMismatch: versionMismatch,
      needsPrivacyNotice: needsPrivacyNotice,
      rateLimited: rateLimited,
      retryAfter: retryAfter,
      retryAt: _retryAt(rateLimited, retryAfter),
      guestPersonName: protectFailed ? personName : null,
    );
    if (dropCopy && phase != PairingV2HostPhase.done) {
      unawaited(sync.dropV2InviteCopy());
    }
  }
}

/// El emparejamiento v2 que ofrece este móvil.
final pairingV2HostProvider =
    NotifierProvider<PairingV2HostController, PairingV2HostState>(
      PairingV2HostController.new,
    );

// ---------------------------------------------------------------- invitado

/// En qué punto está el emparejamiento de este móvil como invitado.
enum PairingV2GuestPhase {
  /// Nada en marcha.
  idle,

  /// Leyendo la invitación.
  opening,

  /// Este móvil tiene otra familia con datos: hay que confirmar que se
  /// sustituye ([PairingV2GuestController.confirmReplace]).
  confirmReplace,

  /// Hay que elegir de quién es este móvil (N2), o «Elegir después».
  choosePerson,

  /// Esperando a que el otro móvil revele su parte del código.
  waitingCode,

  /// Hay que comparar el código con el del otro móvil.
  compare,

  /// Coinciden: esperando a que el otro móvil dé acceso.
  waitingApproval,

  /// Dentro de la familia.
  done,

  /// «No coinciden» o cancelado.
  cancelled,

  /// La invitación ya no existe o ya la ha usado otro móvil.
  gone,

  /// No se ha podido; [PairingV2GuestState.notReady] dice si es la red.
  failed,
}

/// `PairingV2GuestState.failureCode` when the invitation is of another group
/// than the one that is being connected again.
const kPairingOtherGroup = 'other_group';

/// Una persona que se puede elegir como «Yo» al entrar.
@immutable
class PairingV2Person {
  /// Crea la persona.
  const PairingV2Person(this.id, this.name);

  /// Id estable.
  final String id;

  /// Nombre (de la copia local de este móvil).
  final String name;
}

/// Estado del invitado.
@immutable
class PairingV2GuestState {
  /// Crea el estado.
  const PairingV2GuestState(
    this.phase, {
    this.code,
    this.people = const [],
    this.selfId,
    this.notReady = false,
    this.versionMismatch = false,
    this.failureCode,
    this.leftoverDevice = false,
    this.hostAssigned = false,
    this.assignedPersonId,
    this.otherCopy = false,
    this.retryAt,
  });

  /// Fase.
  final PairingV2GuestPhase phase;

  /// With [PairingV2GuestPhase.confirmReplace]: the signed offer names a copy
  /// of the list that is not the one that this phone synchronizes.
  final bool otherCopy;

  /// The retry deadline while opening, waiting for code or approval.
  final DateTime? retryAt;

  /// Quien invita ha elegido de quién es este móvil (1.0.6): no hay que
  /// elegir nada. El nombre solo se conoce al llegar la lista.
  final bool hostAssigned;

  /// La persona que eligió quien invita (id estable), o null («alguien que
  /// no está en la lista»).
  final String? assignedPersonId;

  /// El código de seis cifras.
  final String? code;

  /// Personas que este móvil ya conoce de esa misma lista (si tenía una
  /// copia de v1). Vacío: solo se puede «Elegir después».
  final List<PairingV2Person> people;

  /// De quién era ya este móvil («Este móvil es de»,
  /// `FamilyIdentity.selfRecipientId`), si esa persona está en [people]: la
  /// pantalla la enseña ya elegida para confirmarla. `null`: sin nadie
  /// marcado, o marcado pero que no está en la familia a la que se une.
  final String? selfId;

  /// Falló por la red o sin servidor.
  final bool notReady;

  /// Ambos móviles deben actualizarse antes de volver a emparejar.
  final bool versionMismatch;

  /// Diagnóstico sin datos de la familia, ids ni claves.
  final String? failureCode;

  /// La aprobación registró un dispositivo que aún no se ha instalado.
  final bool leftoverDevice;
}

const _inviteRetryUntilKey = 'mobileInviteRetryUntilMillis';

final _mobileInviteRetryPauseProvider = Provider<InviteRetryPause>((ref) {
  final prefs = ref.watch(sharedPreferencesProvider);
  return InviteRetryPause(
    savedUntilMillis: prefs.getInt(_inviteRetryUntilKey),
    save: (millis) async {
      try {
        await prefs.setInt(_inviteRetryUntilKey, millis);
      } on Exception {
        debugPrint('pairingV2 could not persist the invitation pause');
      }
    },
  );
});

/// El emparejamiento v2 de este móvil como invitado.
class PairingV2GuestController extends Notifier<PairingV2GuestState> {
  PairingV2Guest? _guest;
  Timer? _timer;
  InvitePollPacer? _pacer;
  int _run = 0;
  String? _inviteId;
  bool _sameList = false;

  /// «Sustituir y unirme» confirmado: la familia de este móvil se sustituye
  /// solo al quedar dentro de la nueva ([_install]), nunca antes (hallazgo 5).
  bool _replacing = false;

  /// Claves de este móvil para la familia nueva. Al sustituir son nuevas y
  /// viven solo en memoria hasta [_install]: si se cancela, nada ha cambiado.
  DeviceKeys? _keys;
  String? _joinOperationId;
  bool _retriedGenerationSwitch = false;
  String _confirmedDeviceName = '';

  /// La persona que eligió quien invita ([PairingV2Guest.assignedPerson]).
  String? _assigned;

  /// Si [_install] está en marcha: ni [begin], ni [reset] ni [cancel] la
  /// cortan.
  bool _installing = false;
  Future<void>? _installed;

  /// Until the group that is being connected again is written down.
  Future<void> installSettled() async => await _installed;

  /// Si el «hecho» publicado ya lo ha recogido alguien ([claimDone]).
  bool _doneClaimed = false;

  /// Quien enseña el final (la pantalla que entra o, sin ella, la app) lo
  /// pide aquí tras ver «hecho»: solo el primero recibe `true`, una vez por
  /// cada entrada. Vale aunque luego se haya vuelto a reposo o abierto otra
  /// invitación (la vista que se desmonta repone en un microtask).
  bool claimDone() {
    if (_doneClaimed) return false;
    _doneClaimed = true;
    return true;
  }

  /// Si se está instalando la familia que entra: un enlace que llega ahora
  /// no abre otra pantalla de unirse.
  bool get installing => _installing;

  PairingV2GuestState _assignedState(
    PairingV2GuestPhase phase, {
    String? code,
    DateTime? retryAt,
  }) => PairingV2GuestState(
    phase,
    code: code,
    retryAt: retryAt,
    hostAssigned: true,
    assignedPersonId: _assigned,
  );

  @override
  PairingV2GuestState build() {
    ref.onDispose(() => _timer?.cancel());
    return const PairingV2GuestState(PairingV2GuestPhase.idle);
  }

  /// Abre la invitación [inviteId] (del QR o del enlace). [deviceName] solo
  /// lleva el nombre ya escrito o aceptado en un campo; no propone el modelo.
  Future<void> begin(String inviteId, {String deviceName = ''}) async {
    // Una instalación en marcha no se pisa: ni su invitación, ni su nombre, ni
    // su intento (su «hecho» y su acuse se quedan con la que entra).
    if (_installing ||
        (inviteId == _inviteId &&
            state.phase == PairingV2GuestPhase.waitingApproval)) {
      return;
    }
    ref.read(familyStoreProvider).requireMobileOperation('pairMobile');
    _confirmedDeviceName = deviceName;
    return _open(inviteId, replacing: false);
  }

  Future<void> _open(
    String inviteId, {
    required bool replacing,
    InvitePollPacer? retryPacer,
  }) async {
    if (_installing) return;
    final run = ++_run;
    _timer?.cancel();
    _replacing = replacing;
    _joinOperationId = null;
    _retriedGenerationSwitch = false;
    _guest = null;
    final transport = ref.read(syncV2TransportProvider);
    if (transport == null) {
      state = PairingV2GuestState(
        PairingV2GuestPhase.failed,
        notReady: true,
        failureCode: _failureCode('config', StateError('unavailable')),
      );
      return;
    }
    _inviteId = inviteId;
    state = const PairingV2GuestState(PairingV2GuestPhase.opening);
    var phase = 'offer';
    try {
      // Una restauración a medias se avisa antes de ir a la red: solo lee el
      // diario de recuperación, no toca nada (BAJA-2).
      await ref
          .read(v2FamilyLockProvider)
          .run(() => requireNoPendingRestore(ref));
      if (run != _run || !ref.mounted) return;
      // Después, la oferta: versión, capacidad y firma se comprueban
      // antes de tocar nada de este móvil (instalaciones pendientes, claves o
      // credencial de servicio).
      // 1-2 s, con el presupuesto de la invitación: la oferta, la respuesta
      // y cada sondeo cuentan en el límite público del Worker.
      final pacer =
          retryPacer ??
          InvitePollPacer(
            base: ref.read(syncTimingProvider).invitePoll,
            window: ref.read(syncTimingProvider).invitePoll * 60,
            shared: ref.read(invitePacesProvider),
            invite: inviteId,
          );
      final pause = ref.read(_mobileInviteRetryPauseProvider);
      final sharedWait = pause.remaining;
      final inviteWait = pacer.soon();
      final wait = sharedWait > inviteWait ? sharedWait : inviteWait;
      if (wait > Duration.zero) {
        _waitForOffer(run, inviteId, replacing, pacer, wait);
        return;
      }
      final PairingV2Offered offered;
      try {
        offered = await PairingV2Guest.fetchOffer(
          transport: transport,
          inviteId: inviteId,
          onRequest: pacer.sent,
        );
        pacer.succeeded();
      } on SyncTransportException catch (e) {
        if (e.failure != SyncFailure.rateLimited) rethrow;
        pacer.limited(e.retryAfter);
        await pause.extend(pacer.retryRemaining);
        if (run == _run && ref.mounted) {
          _waitForOffer(run, inviteId, replacing, pacer, pause.remaining);
        }
        return;
      }
      if (run != _run || !ref.mounted) return;
      // 1.0.6: quien invita elige la persona. Un anfitrión sin la marca es
      // de una versión que deja entrar sin persona: no se entra («actualiza»).
      if (!offered.offer.hostPicksPerson ||
          (offered.offer.minCommonFormat == kCommonEnvelopeV4Version &&
              offered.got.guestPerson == null)) {
        throw const PairingV2VersionMismatchException();
      }
      phase = 'keys';
      await ref
          .read(v2FamilyLockProvider)
          .run(() => requireNoPendingRestore(ref));
      final keysStore = ref.read(deviceKeysStoreProvider);
      // Una instalación de otro emparejamiento que quedó a medias se termina
      // o se deshace antes (B7: si se deshace, la credencial se cambia).
      await familySnapshot(ref);
      await ref.read(v2FamilyLockProvider).run(() async {
        await requireNoPendingRestore(ref);
        await finishPendingV2(ref);
      });
      var keys = replacing
          ? await DeviceKeys.generate()
          : await ref.read(v2FamilyLockProvider).run(() async {
              await requireNoPendingRestore(ref);
              return await keysStore.read() ?? await keysStore.create();
            });
      phase = 'family';
      final fam = await familySnapshot(ref);
      final identity = fam.identity;
      // Un móvil que ya está en v2 nunca es «la misma lista» de nadie: entrar
      // en otra familia v2 es siempre sustituir la suya, con confirmación y
      // limpieza (hallazgo 6).
      final alreadyV2 =
          identity != null &&
          (syncProtocolOf(fam.doc) == kSyncProtocolV2 ||
              await ref.read(familyStoreProvider).readSyncV2() != null);
      // In a phone with groups, this is only the way back into the open one: a
      // list that is not its own never takes its place. That one is added
      // apart (`GroupJoinActions`), whatever screen this was asked from.
      if (identity != null &&
          ref.read(groupActionsProvider) != null &&
          offered.offer.listId != identity.listId) {
        _set(
          run,
          const PairingV2GuestState(
            PairingV2GuestPhase.failed,
            failureCode: kPairingOtherGroup,
          ),
        );
        return;
      }
      if (!replacing && !alreadyV2) {
        // B7 (resto de M3): la credencial de servicio de un móvil que no
        // está en ninguna lista v2 no la usa nadie. Se estrena una para cada
        // emparejamiento: una aprobación que no llegó a instalarse
        // (cancelar, cerrar la app o fallar después) nunca deja
        // `credential_exists` al volver a intentarlo.
        keys = await ref.read(v2FamilyLockProvider).run(() async {
          await requireNoPendingRestore(ref);
          await rotateServiceCredential(ref);
          return (await keysStore.read())!;
        });
      }
      final v1Key = replacing || alreadyV2
          ? null
          : ref.read(familyControllerProvider.notifier).familyKey;
      phase = 'offer';
      var sameList = false;
      final guest = await PairingV2Guest.open(
        transport: transport,
        inviteId: inviteId,
        keys: keys,
        v1Key: v1Key,
        onRequest: pacer.sent,
        offered: offered,
        deviceIdFor: (listId, v1Proven) {
          // El `listId` es público: solo cuenta si el anfitrión ha probado
          // tener la clave v1 de este móvil (hallazgo 6).
          sameList =
              v1Key != null &&
              v1Proven &&
              identity != null &&
              identity.listId == listId;
          return identity != null && sameList
              ? identity.node
              : HlcClock.newNode();
        },
      );
      // Una apertura vieja no pisa lo de la que está en marcha.
      if (run != _run || !ref.mounted) return;
      // 1.0.6: quien invita elige la persona. Un anfitrión sin la marca es
      // de una versión que deja entrar sin persona: no se entra («actualiza»).
      if (!guest.hostPicksPerson) {
        throw const PairingV2VersionMismatchException();
      }
      _sameList = sameList;
      _guest = guest;
      _pacer = pacer;
      _keys = keys;
      _assigned = guest.assignedPerson;
      if (!replacing &&
          !_sameList &&
          identity != null &&
          (fam.hasData || alreadyV2)) {
        final own = (await ref.read(familyStoreProvider).readSyncV2())?.syncId;
        final named = offered.offer.syncId;
        _set(
          run,
          PairingV2GuestState(
            PairingV2GuestPhase.confirmReplace,
            otherCopy: own != null && named != null && own != named,
          ),
        );
        return;
      }
      await _answerAssigned(run);
    } on RecoveryApplicationException catch (e) {
      _set(
        run,
        PairingV2GuestState(PairingV2GuestPhase.failed, failureCode: e.code),
      );
    } on InviteGoneException catch (e) {
      _guestFailure(run, phase, e, gone: true);
    } on SyncTransportException catch (e) {
      _set(
        run,
        PairingV2GuestState(
          PairingV2GuestPhase.failed,
          notReady: e.failure == SyncFailure.network,
          failureCode: _failureCode(phase, e),
        ),
      );
    } on Object catch (e) {
      _guestFailure(run, phase, e);
    }
  }

  void _waitForOffer(
    int run,
    String inviteId,
    bool replacing,
    InvitePollPacer pacer,
    Duration wait,
  ) {
    _timer = Timer(wait, () {
      if (run != _run || !ref.mounted) return;
      unawaited(_open(inviteId, replacing: replacing, retryPacer: pacer));
    });
    state = PairingV2GuestState(
      PairingV2GuestPhase.opening,
      retryAt: clock.now().add(wait),
    );
  }

  void _guestFailure(
    int run,
    String phase,
    Object error, {
    bool gone = false,
    bool leftover = false,
  }) {
    _set(
      run,
      PairingV2GuestState(
        gone ? PairingV2GuestPhase.gone : PairingV2GuestPhase.failed,
        versionMismatch: error is PairingV2VersionMismatchException,
        notReady:
            error is SyncTransportException &&
            error.failure == SyncFailure.network,
        failureCode: _failureCode(phase, error),
        leftoverDevice: leftover,
      ),
    );
  }

  void _set(int run, PairingV2GuestState next) {
    if (run == _run && ref.mounted) state = next;
  }

  /// Responde con la persona que eligió quien invita (1.0.6): este móvil no
  /// elige nada. El anfitrión solo acepta esa persona.
  Future<void> _answerAssigned(int run) async {
    final guest = _guest;
    if (guest == null || run != _run || !ref.mounted) return;
    final person = _assigned;
    // 1.0.6: ningún móvil entra sin persona.
    if (person == null) {
      _guestFailure(run, 'answer', const PairingV2VersionMismatchException());
      return;
    }
    await _sendAnswer(run, guest, person);
  }

  /// Sí, sustituir la familia de este móvil por la de la invitación. La
  /// pantalla ya ha pedido el PIN o la biometría (hallazgo 5). No se borra
  /// nada todavía: la invitación se vuelve a abrir con claves nuevas en
  /// memoria, y lo de este móvil se sustituye solo cuando el otro móvil le
  /// ha dado acceso y el paquete se ha abierto ([_install]). Cancelar o
  /// fallar antes deja este móvil como estaba.
  Future<void> confirmReplace() async {
    final inviteId = _inviteId;
    if (state.phase != PairingV2GuestPhase.confirmReplace || inviteId == null) {
      return;
    }
    await _open(inviteId, replacing: true);
  }

  /// Responde con la persona elegida ([personId]) o, con null, sin persona
  /// («Elegir después», que la pantalla tiene que dejar claro: N2).
  Future<void> choosePerson(String? personId) async {
    final guest = _guest;
    if (guest == null || state.phase != PairingV2GuestPhase.choosePerson) {
      return;
    }
    await _sendAnswer(_run, guest, personId);
  }

  static bool _canRetryAnswer(SyncTransportException error) =>
      error.failure == SyncFailure.network ||
      error.failure == SyncFailure.server ||
      error.failure == SyncFailure.rateLimited;

  Future<void> _sendAnswer(
    int run,
    PairingV2Guest guest,
    String? personId,
  ) async {
    try {
      await guest.answer(personId: personId, withoutPerson: personId == null);
      _set(run, _assignedState(PairingV2GuestPhase.waitingCode));
      _schedule(run);
    } on InviteTakenException catch (e) {
      _guestFailure(run, 'answer', e, gone: true);
    } on InviteGoneException catch (e) {
      _guestFailure(run, 'answer', e, gone: true);
    } on SyncTransportException catch (e) {
      if (!_canRetryAnswer(e)) {
        _guestFailure(run, 'answer', e);
        return;
      }
      if (run != _run || !ref.mounted) return;
      _set(run, _assignedState(PairingV2GuestPhase.waitingCode));
      _schedule(run, pollWait: e.retryAfter);
    } on Object catch (e) {
      _guestFailure(run, 'answer', e);
    }
  }

  void _schedule(int run, {Duration? pollWait}) {
    // Un sondeo viejo no toca el temporizador ni la cadencia del nuevo.
    if (run != _run || !ref.mounted) return;
    final next =
        pollWait ?? _pacer?.steady() ?? ref.read(syncTimingProvider).invitePoll;
    final pause = ref.read(_mobileInviteRetryPauseProvider).remaining;
    _timer?.cancel();
    _timer = Timer(pause > next ? pause : next, () {
      if (run != _run || !ref.mounted) return;
      unawaited(_tick(run).catchError((Object _) {}));
    });
  }

  /// Si hay un sondeo programado (las pruebas comprueban que se para).
  @visibleForTesting
  bool get polling => _timer?.isActive ?? false;

  /// Sondea ya, sin esperar al temporizador (las pruebas de carreras).
  @visibleForTesting
  Future<void> pollNow() => _tick(_run);

  Future<void> _tick(int run) async {
    final guest = _guest;
    if (guest == null || run != _run || !ref.mounted) return;
    final guestPhase = state.phase;
    if (guestPhase != PairingV2GuestPhase.waitingCode &&
        guestPhase != PairingV2GuestPhase.waitingApproval) {
      return;
    }
    final pacer = _pacer;
    final pause = ref.read(_mobileInviteRetryPauseProvider);
    final wait = pause.remaining;
    if (wait > Duration.zero) {
      _schedule(run, pollWait: wait);
      _set(
        run,
        _assignedState(
          state.phase,
          code: state.code,
          retryAt: clock.now().add(wait),
        ),
      );
      return;
    }
    if (state.retryAt != null) {
      _set(run, _assignedState(state.phase, code: state.code));
    }
    var phase = guestPhase == PairingV2GuestPhase.waitingCode
        ? 'reveal'
        : 'approval';
    try {
      switch (guestPhase) {
        case PairingV2GuestPhase.waitingCode:
          if (!guest.answered) {
            phase = 'answer';
            await guest.retryPreparedAnswer();
            if (run != _run || !ref.mounted) return;
            phase = 'reveal';
          }
          final code = await guest.code();
          if (run != _run || !ref.mounted) return;
          _pacer?.succeeded();
          if (code == null) {
            _schedule(run);
          } else {
            _set(run, _assignedState(PairingV2GuestPhase.compare, code: code));
          }
        case PairingV2GuestPhase.waitingApproval:
          final joined = await guest.finish();
          if (run != _run || !ref.mounted) return;
          _pacer?.succeeded();
          if (joined == null) {
            _schedule(run);
          } else {
            phase = 'install';
            // Lo instalado ya no se deshace: aunque la pantalla se cierre a
            // medias (y la reponga), «hecho» se publica igual.
            _installing = true;
            final installed = Completer<void>();
            _installed = installed.future;
            try {
              if (_replacing) {
                final family = ref.read(familyControllerProvider.notifier);
                if (family.hasPendingGiftDeleteWork) {
                  await family.flushPendingDeletes(expiredOnly: true);
                }
              }
              await ref.read(v2FamilyLockProvider).run(() => _install(joined));
              if (_replacing && ref.mounted) {
                // The old copy is already pinned in the directory. A failed
                // attempt leaves it there for the next sync or restart.
                ref.invalidate(replacementDeparturePendingProvider);
                await ref
                    .read(syncControllerProvider.notifier)
                    .retryReplacementDepartures()
                    .timeout(const Duration(seconds: 15), onTimeout: () {});
              }
            } finally {
              _installing = false;
              installed.complete();
            }
            // Installation is complete: acknowledge removal of the whole invitation.
            unawaited(guest.releaseCheckpoint());
            if (ref.mounted) {
              ref.invalidate(localRegistryReadProvider);
              ref.invalidate(identityRulesProvider);
              await ref
                  .read(syncControllerProvider.notifier)
                  .resumeAfterGuestPairing();
            }
            if (run == _run && ref.mounted) _doneClaimed = false;
            _set(
              run,
              _assignedState(PairingV2GuestPhase.done, code: state.code),
            );
          }
        default:
          return;
      }
    } on InviteGoneException catch (e) {
      // Lo de un intento viejo no toca el actual (ni sus claves).
      if (run != _run || !ref.mounted) return;
      _guestFailure(run, phase, e, gone: true, leftover: guest.approved);
    } on InviteTakenException catch (e) {
      _guestFailure(run, phase, e, gone: true);
    } on PairingV2VersionMismatchException catch (e) {
      if (run != _run || !ref.mounted) return;
      _guestFailure(run, phase, e, leftover: guest.approved);
    } on SyncTransportException catch (e) {
      if (phase == 'answer' && !_canRetryAnswer(e)) {
        _guestFailure(run, phase, e);
        return;
      }
      final limited =
          phase != 'install' && e.failure == SyncFailure.rateLimited;
      if (limited && pacer != null) {
        pacer.limited(e.retryAfter);
        await pause.extend(pacer.retryRemaining);
      }
      if (run != _run || !ref.mounted) return;
      _set(
        run,
        PairingV2GuestState(
          state.phase,
          code: state.code,
          failureCode: _failureCode(phase, e),
          hostAssigned: state.hostAssigned,
          assignedPersonId: state.assignedPersonId,
          retryAt: limited ? clock.now().add(pause.remaining) : null,
        ),
      );
      _schedule(run);
    } on Object catch (e) {
      if (run != _run || !ref.mounted) return;
      if (phase == 'install' &&
          _joinOperationId != null &&
          !_retriedGenerationSwitch) {
        _retriedGenerationSwitch = true;
        _retryApprovedCheckpoint(run, e);
      } else if (phase == 'approval' && guest.approved) {
        _retryApprovedCheckpoint(run, e);
      } else {
        _guestFailure(run, phase, e, leftover: guest.approved);
      }
    }
  }

  void _retryApprovedCheckpoint(int run, Object error) {
    _set(
      run,
      PairingV2GuestState(
        PairingV2GuestPhase.waitingApproval,
        code: state.code,
        failureCode: _failureCode('approval', error),
        hostAssigned: state.hostAssigned,
        assignedPersonId: state.assignedPersonId,
      ),
    );
    _schedule(run);
  }

  /// «Coinciden»: espera a que el otro móvil dé acceso.
  void confirmCode() {
    final guest = _guest;
    if (guest == null || state.phase != PairingV2GuestPhase.compare) return;
    guest.confirmCode();
    state = _assignedState(
      PairingV2GuestPhase.waitingApproval,
      code: state.code,
    );
    _schedule(_run);
  }

  /// «No coinciden» o cancelar: este móvil no usa la invitación. Con la
  /// instalación ya en marcha no hay vuelta atrás: no hace nada.
  void cancel() {
    if (_installing) return;
    _run++;
    _timer?.cancel();
    _guest = null;
    state = const PairingV2GuestState(PairingV2GuestPhase.cancelled);
  }

  /// Vuelve a reposo. Con la instalación en marcha (la pantalla que entra se
  /// cierra a medias) no corta nada: este móvil ya está entrando, y «hecho»
  /// se publica para que lo recoja quien quede ([PairingV2GuestPhase.done]).
  void reset() {
    if (_installing ||
        (_guest?.approved == true &&
            state.phase == PairingV2GuestPhase.waitingApproval)) {
      return;
    }
    _run++;
    _timer?.cancel();
    _guest = null;
    state = const PairingV2GuestState(PairingV2GuestPhase.idle);
  }

  Future<void> _install(PairingV2Joined joined) async {
    await requireNoPendingRestore(ref);
    if (!_replacing) return _installInto(joined);
    return _installReplacement(joined);
  }

  Future<void> _installReplacement(PairingV2Joined joined) async {
    final generations = ref.read(generationStoreProvider);
    final family = ref.read(familyControllerProvider.notifier);
    final currentStore = ref.read(familyStoreProvider);
    final operationId = _joinOperationId ??= encodeBase64Url(
      secureRandomBytes(16),
    );
    final syncId = joined.identity.syncId;
    final alreadyActive = await generations.isRecoveryActive(
      operationId,
      syncId,
    );
    await family.switchStoredGenerationWithinLock(() async {
      if (alreadyActive) return;
      if (family.hasPendingGiftDeleteWork) {
        throw const SyncTransportException(
          SyncFailure.protocol,
          'a gift deletion is still pending',
        );
      }
      final source = await generations.recoverySource(replaceExisting: true);
      final previous = (await currentStore.load())?.identity;
      final history = <String>{};
      if (previous != null && previous.listId == joined.identity.listId) {
        history.addAll(previous.formerSelf);
        if (previous.selfRecipientId case final person?) history.add(person);
        try {
          final registry = await currentStore.readRegistry();
          for (final record in registry?.records ?? const <DeviceRecord>[]) {
            if (record.deviceId == previous.node && record.personId != null) {
              history.add(record.personId!);
            }
          }
        } on FamilyStoreException {
          // Keep the durable local history when the old registry is damaged.
        }
      }
      var name = _confirmedDeviceName.trim().isNotEmpty
          ? _confirmedDeviceName.trim()
          : previous?.deviceName ?? '';
      if (isLegacyDeviceName(name)) name = '';

      final staged = generations.recoveryStaging(operationId);
      final store = staged.family;
      await store.touchRecoveryWorkspace();
      await staged.deviceKeys.restore(_keys!);
      await store.saveRegistry(joined.registry);
      if (joined.commonKeys case final keys?) {
        await store.saveCommonKeys(keys.toJson());
        await store.markCommonKeys();
      }
      final doc = reconcileGiverCopies(
        joined.common,
        HlcClock(node: joined.identity.deviceId, last: joined.common.maxStamp),
      );
      await store.saveFamily(
        StoredFamily(
          identity: FamilyIdentity(
            listId: joined.identity.listId,
            node: joined.identity.deviceId,
            deviceName: name,
            paired: true,
            selfRecipientId: joined.personId,
            formerSelf: history,
          ),
          key: joined.familyKey,
          doc: doc,
        ),
      );
      await store.saveSyncV2State(
        V2SyncState(
          created: true,
          version: joined.minVersion,
          minSlotRevisions: joined.minSlotRevisions,
          commonFormatV2: joined.commonKeys != null,
        ).toJson(),
      );
      if (joined.commonMode case final mode?) {
        await store.saveCommonKeyMode(mode);
      }
      if (joined.commonFormat >= kCommonFormatLatest) {
        await store.raiseCommonFormatFloor(joined.commonFormat);
      }
      await store.savePendingInviteAcknowledgement({
        'syncId': syncId,
        'inviteId': _inviteId!,
      });
      await store.enableRemoteSync();
      await store.saveSyncV2(joined.identity);
      await generations.activateRecovery(
        operationId: operationId,
        syncId: syncId,
        source: source,
        departSource: true,
      );
    });
  }

  Future<void> _installInto(PairingV2Joined joined) async {
    final family = ref.read(familyControllerProvider.notifier);
    final fam = await familySnapshot(ref);
    final identity = fam.identity;
    final v1Key = family.familyKey;
    var doc = joined.common;
    if (_sameList && syncProtocolOf(fam.doc) == 1) {
      // Lo local de v1 entra en v2 sin perder nada.
      doc = mergeLocalV1IntoV2(v2Doc: joined.common, localV1: fam.doc);
    }
    var deviceName = _confirmedDeviceName.isNotEmpty
        ? _confirmedDeviceName
        : identity?.deviceName ?? '';
    if (isLegacyDeviceName(deviceName)) deviceName = '';
    await _writeJoined(
      ref,
      joined,
      doc: doc,
      inviteId: _inviteId!,
      deviceName: deviceName,
      legacy: _sameList && identity != null && identity.paired && v1Key != null
          ? LegacyV1(
              listId: joined.identity.listId,
              key: v1Key,
              since: clock.now(),
              nodes: writerNodesOf(fam.doc),
            )
          : null,
    );
  }
}

/// Writes the family that has just let this phone in, in a root where there is
/// none or whose old list is being merged into [doc].
Future<void> _writeJoined(
  Ref ref,
  PairingV2Joined joined, {
  required FamilyDoc doc,
  required String inviteId,
  required String deviceName,
  LegacyV1? legacy,
}) async {
  final store = ref.read(familyStoreProvider);
  // La clave y el syncId de la familia que entra, antes que nada; con el
  // formato mínimo firmado, para que un cierre a medias termine con la
  // marca (`finishPendingV2`, B7).
  final epoch = joined.commonKeys != null;
  await store.savePendingV2(
    PendingV2(
      key: joined.familyKey,
      syncId: joined.identity.syncId,
      fromV1: joined.identity.migratedFromV1,
      commonFormat: joined.commonFormat,
      commonMode: joined.commonMode,
      pairing: true,
      inviteId: inviteId,
    ).toJson(),
  );
  await store.saveRegistry(joined.registry);
  // B7: las claves de la base aprobada, antes de instalar el documento.
  // Sin el corte no se hereda un llavero de otro intento (B2).
  if (epoch) {
    await store.saveCommonKeys(joined.commonKeys!.toJson());
    await store.markCommonKeys();
  } else {
    await store.clearCommonKeys();
  }
  if (legacy != null) await store.saveLegacyV1(legacy.toJson());
  await store.saveSyncV2State(
    V2SyncState(
      created: true,
      version: joined.minVersion,
      minSlotRevisions: joined.minSlotRevisions,
      commonFormatV2: epoch,
    ).toJson(),
  );
  await ref
      .read(familyControllerProvider.notifier)
      .installV2(
        listId: joined.identity.listId,
        node: joined.identity.deviceId,
        key: joined.familyKey,
        doc: doc,
        deviceName: deviceName,
        paired: true,
        // «Este móvil es de» la persona que eligió quien invita, la de la
        // ficha firmada (también si es nadie).
        setSelfRecipient: true,
        selfRecipientId: joined.personId,
      );
  // Tras el corte, nace con la marca irreversible antes de la identidad:
  // ninguna vuelta abre nunca un formato 1 (no se fía del mínimo del
  // servidor, que no va firmado).
  if (joined.commonMode case final mode?) {
    await store.saveCommonKeyMode(mode);
  }
  if (joined.commonFormat >= kCommonFormatLatest) {
    await store.raiseCommonFormatFloor(joined.commonFormat);
  }
  // Persist before completing the installation journal. A foreground sync
  // retries this acknowledgement if the immediate request/response is lost.
  await store.savePendingInviteAcknowledgement({
    'syncId': joined.identity.syncId,
    'inviteId': inviteId,
  });
  await store.saveSyncV2(joined.identity);
  await store.savePendingV2(null);
}

/// Whether the family of this container was installed whole by
/// [installJoinedGroup], or a cut stopped it somewhere in the middle. Throws
/// if the key store does not let anybody tell.
Future<bool> joinedGroupIsWhole(Ref ref) =>
    ref.read(familyStoreProvider).isInstalledWhole();

/// Installs an approved join in the root of this container, that is new and
/// empty (ADR 0012, phase E). It leaves no family and replaces nothing. A cut
/// leaves a half that [joinedGroupIsWhole] recognises.
Future<void> installJoinedGroup(
  Ref ref,
  PairingV2Joined joined, {
  required DeviceKeys keys,
  required String inviteId,
  required String deviceName,
}) => ref.read(v2FamilyLockProvider).run(() async {
  if (await ref.read(familyStoreProvider).hasFamily()) {
    throw StateError('the new root is not empty');
  }
  await requireNoPendingRestore(ref);
  await ref.read(deviceKeysStoreProvider).restore(keys);
  await _writeJoined(
    ref,
    joined,
    doc: joined.common,
    inviteId: inviteId,
    deviceName: isLegacyDeviceName(deviceName) ? '' : deviceName,
  );
});

/// El emparejamiento v2 de este móvil como invitado.
final pairingV2GuestProvider =
    NotifierProvider<PairingV2GuestController, PairingV2GuestState>(
      PairingV2GuestController.new,
    );
