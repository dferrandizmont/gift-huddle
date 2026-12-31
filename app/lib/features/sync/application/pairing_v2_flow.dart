// Emparejamiento v2 sobre las invitaciones del Worker (ADR 0004, fase 2b):
// compromiso, respuesta con nonce del invitado, revelación y código de seis
// cifras que se compara a los dos lados (`pairing_v2.dart`). Sirve igual para
// el QR «Está aquí» (el QR lleva el enlace de la invitación) y para el enlace
// «Está lejos»: en los dos casos solo viaja el id de la invitación, nunca una
// clave.
//
// Dart puro: la aplicación guarda lo que devuelve.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../../core/sync/common_envelope_v4.dart';
import '../../../core/sync/device_keys.dart';
import '../../../core/sync/device_registry.dart';
import '../../../core/sync/envelope.dart';
import '../../../core/sync/envelope.dart' as env show open;
import '../../../core/sync/access_policy.dart' show livePeopleOf;
import '../../../core/sync/family_candidate.dart';
import '../../../core/sync/family_doc.dart';
import '../../../core/sync/family_envelope.dart';
import '../../../core/sync/family_key_bundle.dart';
import '../../../core/sync/key_bundle.dart';
import '../../../core/sync/pairing_v2.dart';
import '../../../core/sync/wish_boundary.dart';
import '../data/sync_transport.dart';
import '../data/sync_transport_common.dart' show UnconfirmedWorkerError;
import '../data/sync_transport_v2.dart';
import '../domain/sync_clock.dart';
import 'common_v2.dart' show CommonKeyState, commonWriterResolver, kCommonRef;
import 'surprise_migration.dart';
import 'sync_v2_engine.dart';
import 'v2_family_lock.dart';

/// Versión del paquete que entrega el anfitrión al aprobar: la aprobación
/// con checkpoint (ADR 0005, B7). La 3 (solo la clave y las revisiones, sin
/// compromiso del común) ya no se acepta. La 5 (1.0.7) firma además el
/// protocolo de deseos ([kWishProtocolField]); la 4 (1.0.6) ya no se acepta.
const int kPairingPackageVersion = 5;
const int kPairingCommonPackageVersion = 6;

const _commonApprovalKeys = {'commonMode', 'personId', 'role'};

/// Si la web puede emparejarse con una familia que ya cortó al formato 2 del
/// común. Encendido con B5: `WebPairingGuest.enroll` guarda en la caja
/// [PairingV2Joined.commonKeys] y la marca de [PairingV2Joined.commonFormat]
/// (`webCommonInstall`). Apagado, ni el anfitrión aprueba ni el invitado web
/// instala con el formato 2, antes de crear ninguna credencial.
const bool kWebPairingCommonV2 = true;

/// Como mucho, cuántos paquetes v4 de la clave común lleva la aprobación.
const int kPairingMaxFamilyPackages = 4;

/// Los campos de la aprobación heredada y su extensión negociada.
const Set<String> _approvalKeys = {
  'v',
  'listId',
  'syncId',
  'inviteId',
  'transcriptHash',
  'hostRecord',
  'guestRecord',
  'minVersion',
  'commonCheckpointHash',
  'registryCheckpointHash',
  'minCommonFormat',
  'familyKeyPackages',
  'slotFloors',
  kWishProtocolField,
  'sig',
};

const kWebPairingOrigin = String.fromEnvironment(
  'WEB_APP_ORIGIN',
  defaultValue: 'https://web.gifthuddle.app',
);

const _webPairingOrigins = {'https://web.gifthuddle.app'};

/// Strict mobile-side parser. A mobile invitation or arbitrary origin is refused.
class WebPairingQr {
  const WebPairingQr(this.inviteId, this.fingerprint);
  final String inviteId, fingerprint;
  static WebPairingQr parse(String value, {String origin = kWebPairingOrigin}) {
    final uri = Uri.tryParse(value);
    final base = Uri.parse(origin);
    final acceptedOrigins = _webPairingOrigins.contains(base.origin)
        ? _webPairingOrigins
        : {base.origin};
    // Check the raw authority too: Uri normalizes away an explicit :443.
    final authority = RegExp(r'^https://([^/?#]+)').firstMatch(value)?.group(1);
    if (uri == null ||
        uri.scheme != 'https' ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        !acceptedOrigins.contains(uri.origin) ||
        authority != uri.host ||
        uri.path != '/w' ||
        uri.hasQuery ||
        uri.userInfo.isNotEmpty) {
      throw const PairingException('QR web no válido');
    }
    final parts = uri.fragment.split('.');
    if (parts.length != 2 ||
        parts.any((s) => !RegExp(r'^[A-Za-z0-9_-]{22}$').hasMatch(s))) {
      throw const PairingException('QR web no válido');
    }
    try {
      for (final part in parts) {
        if (decodeBase64Url(part).length != 16 ||
            encodeBase64Url(decodeBase64Url(part)) != part) {
          throw const PairingException('QR web no válido');
        }
      }
    } on FormatException {
      throw const PairingException('QR web no válido');
    }
    return WebPairingQr(parts[0], parts[1]);
  }

  String url({String origin = kWebPairingOrigin}) =>
      '${Uri.parse(origin).origin}/w#$inviteId.$fingerprint';
}

/// La oferta ya leída y comprobada de una invitación ([PairingV2Guest.fetchOffer]).
class PairingV2Offered {
  PairingV2Offered._(this.got, this.offer);

  /// Lo que contestó el Worker.
  final V2InviteOffer got;

  /// La oferta, con la firma comprobada.
  final PairingOffer offer;
}

/// Los móviles no entienden la misma versión de aprobación: hay que
/// actualizarlos antes de volver a empezar con otra invitación.
class PairingV2VersionMismatchException extends PairingException {
  /// Crea el error sin datos de la familia.
  const PairingV2VersionMismatchException()
    : super('versión de aprobación incompatible');
}

/// Translates the Worker's format rejection for both mobile and web guests.
Future<T> withPairingFormatError<T>(Future<T> request) async {
  try {
    return await request;
  } on V2InviteConflictException catch (error) {
    if (error.code == 'common_format_too_old') {
      throw const PairingV2VersionMismatchException();
    }
    rethrow;
  } on SyncTransportException catch (error) {
    if (error.failure == SyncFailure.protocol &&
        error.message == 'common_format_too_old') {
      throw const PairingV2VersionMismatchException();
    }
    rethrow;
  }
}

/// El anfitrión firma el JSON canónico de la aprobación salvo la firma.
List<int> _approvalBytes(Map<String, Object?> package) => [
  ...utf8.encode('gift-huddle-pairing-approval-v${package['v']}'),
  0,
  ...utf8.encode(
    canonicalJsonText({
      for (final e in package.entries)
        if (e.key != 'sig') e.key: e.value,
    }),
  ),
];

final _hash43 = RegExp(r'^[A-Za-z0-9_-]{43}$');

// La aprobación de 1.0.11 exige las claves de primer nivel exactas y
// autentica todo `slotFloors`. Su lector web solo convierte en slots
// las claves con `/`, así que las entradas con este prefijo se ignoran.
const _hostFormerSelfPrefix = 'formerSelf:';

/// El común que se iba a aprobar no tiene en secreto los regalos de la
/// persona del móvil nuevo (1.0.6): no se aprueba.
class PairingCheckpointUnprotectedException extends PairingException {
  /// Crea el error.
  const PairingCheckpointUnprotectedException()
    : super('el común aprobado no protege a la persona del móvil nuevo');
}

/// Revoca en el registro de este móvil al invitado [guestDeviceId] que no
/// llegó a aprobarse (1.0.6: el emparejamiento falla en cerrado). No hace
/// nada si ya no está o ya está revocado.
Future<void> revokeUnapprovedGuest(
  SyncV2Local local,
  String guestDeviceId,
) async {
  final registry = await local.registry();
  final view = await registry.viewFor(
    rules: identityRulesForCommonFormat(await local.commonFormatFloor()),
    me: local.identity.deviceId,
    mySigningKey: local.keys.publicKeys.signing,
    livePeople: livePeopleOf(await local.common()),
  );
  if (view.device(guestDeviceId) == null ||
      view.revoked.contains(guestDeviceId)) {
    return;
  }
  final me = registry.recordByDigest(view.self.recordDigest)!;
  await local.saveRegistry(
    await registry.withRevocation(
      await Revocation.create(
        keys: local.keys,
        by: me,
        deviceId: guestDeviceId,
      ),
      anchor: view.anchor,
    ),
  );
}

/// Lo que ve el anfitrión cuando el invitado ya ha respondido.
class PairingV2Answered {
  /// Crea el resultado.
  const PairingV2Answered({
    required this.code,
    required this.guestDeviceId,
    required this.guestPersonId,
  });

  /// El código de seis cifras.
  final String code;

  /// Móvil del invitado.
  final String guestDeviceId;

  /// Persona que eligió el invitado (null si lo marcó sin persona).
  final String? guestPersonId;
}

/// El emparejamiento v2 en el móvil que ya está en la familia.
class PairingV2Host {
  PairingV2Host._(
    this._transport,
    this._local,
    this._lock,
    this._session,
    this.inviteId,
  );

  /// Crea la lista si hace falta, publica la oferta y devuelve el
  /// emparejamiento en marcha.
  ///
  /// [v1Key] es la clave de la familia v1 que este móvil conserva tras
  /// migrar (`LegacyV1`): con ella la oferta lleva la prueba
  /// ([v1ListProof]) que deja entrar como «misma lista» a un móvil de v1 de
  /// esa lista (hallazgo 6). Sin ella, ninguno lo es.
  ///
  /// En RG 4, o con [hostPicksPerson], el anfitrión elige [guestPerson]
  /// para el móvil nuevo. La oferta lleva la marca y el servidor guarda
  /// la persona para dársela al invitado ([PairingHost.start]).
  static Future<PairingV2Host> start({
    required SyncV2Transport transport,
    required SyncV2Local local,
    required V2FamilyLock lock,
    void Function(String phase)? onPhase,
    Future<void> Function()? beforeCreate,
    WebPairingQr? web,
    String? guestPerson,
    FamilyKey? v1Key,
    bool inviteCopy = true,
    bool hostPicksPerson = false,
  }) async {
    final engine = SyncV2Engine(
      transport: transport,
      local: local,
      withinRoundLock: lock.run,
    );
    await lock.run(() async {
      if (web != null) await _refuseWebAfterCut(local);
      if (web == null &&
          guestPerson == null &&
          await local.commonFormatFloor() == kCommonEnvelopeV4Version) {
        throw const PairingException('el móvil nuevo no tiene persona');
      }
      onPhase?.call('create');
      await beforeCreate?.call();
      await engine.ensureCreated(inviteCopy: inviteCopy);
    });
    onPhase?.call('sync');
    await engine.sync();
    return lock.run(() async {
      if (local case final RecoverySyncLocal recovery) {
        await recovery.assertSyncWritable();
      }
      if (web != null) await _refuseWebAfterCut(local);
      final floor = await local.commonFormatFloor();
      await _requireCheckpointNotice(local, floor);
      onPhase?.call('registry');
      final registry = await local.registry();
      onPhase?.call('view');
      final view = await _viewOf(local, registry, floor);
      onPhase?.call('session');
      final session = PairingHost.start(
        registry,
        view,
        expectWeb: web != null,
        inviteId: web?.inviteId,
        guestPerson: guestPerson,
        expectedFingerprint: web?.fingerprint,
        hostPicksPerson:
            web == null &&
            (hostPicksPerson || view.rules == IdentityRules.common4),
        minCommonFormat: floor,
        syncId: local.identity.syncId,
      );
      onPhase?.call('invite');
      await session.signOffer(local.keys);
      final offer = session.offer.toJson();
      if (v1Key != null && web == null) {
        offer[kV1ProofField] = encodeBase64Url(
          v1ListProof(v1Key, session.offer),
        );
      }
      final ticket = await withPairingFormatError(
        transport.createInvite(
          _authOf(local),
          offer,
          inviteId: web?.inviteId,
          guestPerson: guestPerson,
        ),
      );
      session.bindInvite(ticket.inviteId);
      return PairingV2Host._(transport, local, lock, session, ticket.inviteId);
    });
  }

  final SyncV2Transport _transport;
  final SyncV2Local _local;
  final V2FamilyLock _lock;
  final PairingHost _session;

  /// Id de la invitación (lo lleva el QR o el enlace).
  final String inviteId;

  /// Si este móvil eligió la persona del móvil nuevo ([start]).
  bool get hostPicksPerson => _session.hostPicksPerson;

  /// La persona que eligió este móvil, o null.
  String? get guestPerson => _session.guestPerson;

  /// Liveness while the host is comparing an already answered invitation.
  Future<void> ensureAlive() async {
    await _inviteState();
  }

  Future<V2InviteState> _inviteState() =>
      withPairingFormatError(_transport.getInvite(_authOf(_local), inviteId));

  PairingV2Answered? _answered;
  ({String answer, PairingReveal reveal, PairingV2Answered result})? _revealing;
  Future<PairingV2Answered?>? _polling;

  /// Mira si el invitado ha respondido. Si sí, comprueba la respuesta, revela
  /// el nonce y devuelve el código; si no, null.
  ///
  /// Una respuesta que no vale gasta la única respuesta del servidor: se
  /// borra la invitación y se lanza [PairingException] (hay que empezar otra).
  Future<PairingV2Answered?> poll() =>
      _polling ??= _pollAnswer().whenComplete(() => _polling = null);

  Future<PairingV2Answered?> _pollAnswer() async {
    final done = _answered;
    if (done != null) return done;
    final state = await _inviteState();
    var pending = _revealing;
    if (pending != null) {
      if (state.answer == null ||
          canonicalJsonText(state.answer) != pending.answer) {
        throw UnconfirmedWorkerError(200);
      }
      if (state.revealed) {
        _revealing = null;
        return _answered = pending.result;
      }
    } else {
      if (state.answer == null) return null;
      try {
        final answer = PairingAnswer.fromJson(state.answer);
        final claimed = answer.guest.personId;
        if (claimed != null &&
            !livePeopleOf(await _local.common()).contains(claimed)) {
          throw const PairingException('esa persona no existe en la familia');
        }
        final reveal = await _session.receive(answer);
        pending = _revealing = (
          answer: canonicalJsonText(state.answer),
          reveal: reveal,
          result: PairingV2Answered(
            code: _session.code,
            guestDeviceId: answer.guest.deviceId,
            guestPersonId: claimed,
          ),
        );
      } on PairingException {
        await cancel();
        rethrow;
      }
    }
    await withPairingFormatError(
      _transport.revealInvite(
        _authOf(_local),
        inviteId,
        pending.reveal.toJson(),
      ),
    );
    _revealing = null;
    return _answered = pending.result;
  }

  /// Una persona ha confirmado que los dos códigos coinciden y de quién es el
  /// móvil: publica su ficha y los dos avales, reparte las claves de
  /// sorpresa que le tocan y aprueba con la aprobación firmada del estado
  /// exacto que queda en el servidor (B7, [_package]): el checkpoint del
  /// común y del registro, la clave para abrirlo cifrada para su clave
  /// persistente y las revisiones de los slots que este móvil conoce
  /// (pendiente 13).
  ///
  /// Lanza [PairingException] si no hay respuesta, si el invitado no tiene
  /// persona y no se pasa [guestWithoutPerson], o si tiene persona y
  /// [confirmedPersonId] no es ella (alguien tiene que haber visto aparte de
  /// quién dice ser el móvil, hallazgo 3) o ya no existe.
  ///
  /// [beforePublish] se llama dentro del cerrojo, con la ficha y los avales
  /// del invitado ya guardados y antes de la sincronización que fija el
  /// checkpoint: la aplicación pone ahí en secreto los regalos de la persona
  /// del móvil nuevo (1.0.6). Si lanza, no se aprueba nada.
  ///
  /// [verifyCheckpoint] recibe en cada intento el común exacto que se va a
  /// aprobar (abierto con las claves de este móvil) y, si devuelve false, no
  /// se aprueba. [onPending] se llama antes de guardar la ficha del invitado
  /// y [onSettled] borra la marca de revocación local antes de que el
  /// Worker pueda registrar la credencial, o después de revocar el aval.
  /// [readFormerSelf] lee el historial local bajo el cerrojo al aprobar una web.
  ///
  /// Si algo falla antes de que el servidor acepte la aprobación, el
  /// invitado queda revocado en el registro de este móvil (falla en
  /// cerrado: su ficha avalada no se queda como un móvil más).
  Future<void> confirm({
    bool guestWithoutPerson = false,
    String? confirmedPersonId,
    Future<void> Function()? beforePublish,
    Future<bool> Function(FamilyDoc common)? verifyCheckpoint,
    Future<Set<String>> Function()? readFormerSelf,
    Future<void> Function(String guestDeviceId)? onPending,
    Future<void> Function()? onSettled,
  }) async {
    if (_answered == null) {
      throw const PairingException('todavía no hay respuesta');
    }
    final guest = _session.answer!.guest.deviceId;
    var pending = true;
    await _lock.run(() async {
      if (_local case final RecoverySyncLocal recovery) {
        await recovery.assertSyncWritable();
      }
      // B1 y M2: antes de publicar la ficha y los avales del invitado.
      if (_session.expectWeb) await _refuseWebAfterCut(_local);
      final state = await _inviteState();
      final floor = await _local.commonFormatFloor();
      _requireOfferFormat(floor);
      await _requireCheckpointNotice(_local, floor);
      if (!state.canApprove) {
        throw const PairingException(
          'hoy ya no caben más dispositivos nuevos en la familia',
        );
      }
      final registry = await _local.registry();
      final view = await _viewOf(_local, registry, floor);
      final change = await acceptPairing(
        registry: registry,
        view: view,
        myKeys: _local.keys,
        session: _session,
        guestWithoutPerson: guestWithoutPerson,
        confirmedPersonId: confirmedPersonId,
      );
      if (!_confirming.add(guest)) {
        throw const PairingException('la confirmación ya está en marcha');
      }
      try {
        if (onPending != null) await onPending(guest);
        await _local.saveRegistry(change.registry);
        if (beforePublish != null) await beforePublish();
      } on Object {
        _confirming.remove(guest);
        await revokeUnapprovedGuest(_local, guest);
        if (onSettled != null) await onSettled();
        rethrow;
      }
    });
    try {
      final engine = SyncV2Engine(
        transport: _transport,
        local: _local,
        withinRoundLock: _lock.run,
      );
      var rewritten = false;
      for (var attempt = 0; ; attempt++) {
        final out = await engine.sync();
        final done = await _lock.run(() async {
          if (_local case final RecoverySyncLocal recovery) {
            await recovery.assertSyncWritable();
          }
          if (_session.expectWeb) await _refuseWebAfterCut(_local);
          _requireOfferFormat(await _local.commonFormatFloor());
          final published = out.published;
          if (published == null) {
            throw const PairingException('no se sabe qué hay en el servidor');
          }
          final (package, claim, common) = await _package(
            out,
            guest,
            published,
            readFormerSelf: readFormerSelf,
          );
          if (verifyCheckpoint != null && !await verifyCheckpoint(common)) {
            throw const PairingCheckpointUnprotectedException();
          }
          final V2WriteResult approved;
          try {
            if (pending) {
              if (onSettled != null) await onSettled();
              pending = false;
            }
            SyncUploadClockException.checkDoc(common, _local.node);
            _approvalUncertain = true;
            approved = await withPairingFormatError(
              _transport.approveInvite(
                _authOf(_local),
                inviteId,
                version: out.version,
                package: package,
                role: _session.expectWeb ? 'web' : 'device',
                checkpoint: claim,
              ),
            );
          } on PairingV2VersionMismatchException {
            _approvalUncertain = false;
            rethrow;
          } on V2InviteConflictException catch (e) {
            if (e.code != 'invalid_state') _approvalUncertain = false;
            // B3: lo guardado no se serializa como aquí (base64url no
            // canónico, un registro raro). Una vez: se reescribe con lo mismo
            // y se vuelve a aprobar sobre la versión nueva.
            if (e.code != 'checkpoint_mismatch' || rewritten) rethrow;
            rewritten = true;
            // El registro verificado y fusionado de este móvil, en su JSON
            // limpio; nunca lo que diga el servidor tal cual.
            final declarations = (await _local.registry()).toJson();
            SyncUploadClockException.checkDoc(common, _local.node);
            await _transport.putList(
              _authOf(_local),
              version: out.version,
              body: V2SnapshotUpload(
                common: published.common,
                registry: declarations,
                keyPackages: published.keyPackages,
              ),
            );
            return false;
          }
          switch (approved) {
            case V2WriteOk():
              final state = await _local.readState();
              await _local.saveState(state.copyWith(version: approved.version));
              _approvalUncertain = false;
              return true;
            case V2WriteStale():
              _approvalUncertain = false;
              if (attempt >= 3) {
                throw const SyncTransportException(
                  SyncFailure.server,
                  'la lista cambia demasiado deprisa',
                );
              }
              return false;
            case V2WriteNotFound():
              throw const V2ListGoneException();
          }
        });
        if (done) return;
      }
    } on Object {
      final resolved = await _lock.run(() async {
        if (_approvalUncertain) {
          final approved = await _resolveApproval(guest);
          _approvalUncertain = approved == null;
          if (approved == true) return true;
        }
        if (!_approvalUncertain) {
          await revokeUnapprovedGuest(_local, guest);
          if (pending && onSettled != null) await onSettled();
        }
        return false;
      });
      if (resolved) return;
      rethrow;
    } finally {
      _confirming.remove(guest);
    }
  }

  /// Los invitados que esta familia está aprobando ahora mismo: su marca de
  /// pendiente no es de un cierre (`AppSyncV2Local.load`).
  Set<String> get _confirming => _local.session.confirmingGuests;

  bool _approvalUncertain = false;

  /// A lost reply can leave the invitation approved or already acknowledged.
  bool get approvalUncertain => _approvalUncertain;

  Future<bool?> _resolveApproval(String guest) async {
    final auth = _authOf(_local);
    try {
      var closed = false;
      try {
        if ((await _transport.getInvite(auth, inviteId)).approved) return true;
        // Fence the outstanding POST before rolling back its local vouch.
        await _transport.deleteInvite(auth, inviteId);
        closed = true;
      } on InviteGoneException {
        // The guest may already have installed and released the checkpoint.
        closed = true;
      } on SyncTransportException catch (e) {
        if (e.message == 'already_approved') return true;
      }
      final list = await _transport.getList(auth);
      if (list is V2GetOk &&
          list.snapshot.devices.any(
            (device) => device.deviceId == guest && !device.revoked,
          )) {
        return true;
      }
      return closed && (list is V2GetOk || list is V2GetNotFound)
          ? false
          : null;
    } on Object {
      return null;
    }
  }

  void _requireOfferFormat(int format) {
    if ((format == kCommonEnvelopeV4Version) !=
        (_session.offer.minCommonFormat == kCommonEnvelopeV4Version)) {
      throw const PairingV2VersionMismatchException();
    }
  }

  /// La aprobación firmada (ADR 0005, §6 y B7) del estado exacto [published]
  /// que hay en el servidor en `out.version`, bajo la cola de la familia, y
  /// los hashes del checkpoint que el Worker copia con el mismo `If-Match`.
  ///
  /// Abre y autentica los bytes publicados antes de entregar la clave simple
  /// o los paquetes de la candidata por época que los abren.
  Future<(Map<String, Object?>, V2CheckpointClaim, FamilyDoc)> _package(
    V2SyncOutcome out,
    String guest,
    V2Published published, {
    required Future<Set<String>> Function()? readFormerSelf,
  }) async {
    final view = out.view;
    final syncId = _local.identity.syncId;
    final answer = _session.answer!;
    final negotiated =
        _session.offer.commonSignature != null &&
        answer.commonSignature != null;
    final floor = await _local.commonFormatFloor();
    final format = _checkpointFormat(published.common);
    final full = format == kCommonEnvelopeV4Version;
    _requireOfferFormat(format);
    if (format < floor || (full && !negotiated)) {
      throw const PairingV2VersionMismatchException();
    }
    await _requireCheckpointNotice(_local, format);
    final mode = full
        ? await _local.commonKeyMode()
        : format == kFamilyEnvelopeVersion
        ? CommonKeyMode.epoch
        : CommonKeyMode.simple;
    if (mode == null) {
      throw const PairingException('falta el modo de clave del común');
    }

    final registry = await _verifiedCheckpointRegistry(
      published.registry,
      anchor: view.anchor,
      host: _session.offer.host,
      guest: answer.guest,
    );
    final checkpointView = await _viewOf(_local, registry, floor);
    late final FamilyDoc approvedCommon;
    try {
      if (mode == CommonKeyMode.epoch) {
        approvedCommon = await _openEpochCheckpoint(
          published.common,
          full: full,
          listId: view.listId,
          syncId: syncId,
          view: checkpointView,
          registry: registry,
          ring: (await _local.readCommonKeys() ?? CommonKeyState()).keyring,
        );
      } else {
        approvedCommon = await _openSimpleCheckpoint(
          published.common,
          full: full,
          listId: view.listId,
          syncId: syncId,
          familyKey: _local.familyKey,
        );
      }
    } on EnvelopeException {
      throw const PairingException(
        'este móvil no puede abrir el común que aprobaría',
      );
    } on FormatException {
      throw const PairingException(
        'este móvil no puede abrir el común que aprobaría',
      );
    }
    _requireCheckpointPerson(approvedCommon, answer.guest.personId);
    final List<Map<String, Object?>> familyKeyPackages;
    if (mode == CommonKeyMode.epoch) {
      final kid = _checkpointKid(published.common, full: full);
      final me = _local.identity.deviceId;
      familyKeyPackages = [
        for (final p in published.keyPackages)
          if (FamilyKeyBundle.isV4(p) && p['to'] == guest && p['kid'] == kid) p,
      ]..sort((a, b) => (a['from'] == me ? 0 : 1) - (b['from'] == me ? 0 : 1));
      if (familyKeyPackages.isEmpty) {
        throw const PairingException(
          'la clave común todavía no está repartida al móvil nuevo',
        );
      }
      if (familyKeyPackages.length > kPairingMaxFamilyPackages) {
        familyKeyPackages.removeRange(
          kPairingMaxFamilyPackages,
          familyKeyPackages.length,
        );
      }
    } else {
      final bundle = await KeyBundle.sealFamilyKey(
        sender: _local.keys,
        view: checkpointView,
        toDevice: guest,
        epoch: checkpointView.epoch,
        familyKey: _local.familyKey,
      );
      familyKeyPackages = [bundle.toJson()];
    }
    final commonHash = pairingCheckpointHash(
      'common',
      encodeBase64Url(published.common),
    );
    final registryHash = pairingCheckpointHash(
      'registry',
      canonicalJsonText(published.registry),
    );
    final slots = full ? null : await _local.slots();
    final host = _session.offer.host;
    final hostFormerSelf = _session.expectWeb
        ? {
            ...?await readFormerSelf?.call(),
            for (final record in view.registry.records)
              if (record.deviceId == host.deviceId &&
                  record.kind == DeviceKind.mobile &&
                  constantTimeEquals(record.keys.signing, host.keys.signing))
                ?record.personId,
          }.difference({?host.personId})
        : const <String>{};
    final package = <String, Object?>{
      'v': negotiated ? kPairingCommonPackageVersion : kPairingPackageVersion,
      'listId': view.listId,
      'syncId': _local.identity.syncId,
      'inviteId': inviteId,
      'transcriptHash': _session.transcriptHash(
        inviteId,
        bindCommon: negotiated,
      ),
      'hostRecord': host.digest,
      'guestRecord': answer.guest.digest,
      // La versión que deja la aprobación (la credencial sube una).
      'minVersion': out.version + 1,
      'commonCheckpointHash': commonHash,
      'registryCheckpointHash': registryHash,
      'minCommonFormat': format,
      'familyKeyPackages': familyKeyPackages,
      'slotFloors': {
        if (slots != null)
          for (final s in slots.all)
            '${s.header.personId}/${s.header.writer}': s.header.revision,
        for (final person in hostFormerSelf) '$_hostFormerSelfPrefix$person': 0,
      },
      if (negotiated) ...{
        'commonMode': mode.wireValue,
        'personId': answer.guest.personId,
        'role': _session.expectWeb ? 'web' : 'device',
      },
      kWishProtocolField: kWishProtocol,
      // 1.0.6: la persona que eligió este móvil, firmada (el invitado la
      // exige: la marca de la oferta no va firmada).
      if (_session.hostPicksPerson && _session.guestPerson != null)
        kHostPicksPersonField: _session.guestPerson,
    };
    package['sig'] = encodeBase64Url(
      await _local.keys.sign(_approvalBytes(package)),
    );
    return (
      package,
      V2CheckpointClaim(common: commonHash, registry: registryHash),
      approvedCommon,
    );
  }

  /// Cancela la invitación («No coinciden», cerrar o caducar).
  Future<void> cancel() async {
    if (_approvalUncertain) return;
    try {
      await _transport.deleteInvite(_authOf(_local), inviteId);
    } on Object {
      // Caduca sola en 24 h.
    }
  }
}

/// Lo que recibe el invitado al quedar dentro.
class PairingV2Joined {
  /// Crea el resultado.
  const PairingV2Joined({
    required this.identity,
    required this.familyKey,
    required this.registry,
    required this.minSlotRevisions,
    required this.minVersion,
    required this.common,
    required this.hostDeviceId,
    required this.snapshot,
    required this.hostAnchor,
    this.commonFormat = 1,
    this.commonMode,
    this.commonKeys,
    this.personId,
    this.hostFormerSelf = const {},
  });

  /// El documento común del checkpoint que aprobó el anfitrión (la base,
  /// ADR 0005, §6), para instalarlo y fusionar con él la copia local de v1
  /// si la había (`mergeLocalV1IntoV2`). Lo que haya después en el servidor
  /// se fusiona en la primera vuelta.
  final FamilyDoc common;

  /// Formato del checkpoint firmado y suelo de la identidad que se instala.
  final int commonFormat;

  /// Modo de la generación para un checkpoint RG 4.
  final CommonKeyMode? commonMode;

  /// Persona de la ficha del invitado que autentica la aprobación.
  final String? personId;

  /// Personas anteriores del móvil, autenticadas en la aprobación web.
  final Set<String> hostFormerSelf;

  /// En modo por época, el llavero común con la candidata del checkpoint
  /// (abierta del paquete v4 y referenciada como la del común). Se guarda
  /// antes de instalar.
  final CommonKeyState? commonKeys;

  /// Móvil del anfitrión.
  final String hostDeviceId;
  final RegistryAnchor hostAnchor;
  final V2Snapshot snapshot;

  /// Identidad v2 de este móvil.
  final SyncIdentityV2 identity;

  /// La clave de la familia, abierta del paquete v3 en modo simple.
  /// En modo por época es una clave local aleatoria.
  final FamilyKey familyKey;

  /// El registro, ya con la ficha y los avales de los dos.
  final DeviceRegistry registry;

  /// Revisiones de slot que el anfitrión ya conocía (pendiente 13).
  final Map<String, int> minSlotRevisions;

  /// La versión que creó la aprobación.
  final int minVersion;
}

/// El emparejamiento v2 en el móvil que entra.
class PairingV2Guest {
  PairingV2Guest._(
    this._transport,
    this.inviteId,
    this.offer,
    this._keys,
    this._deviceId,
    this.kind, {
    this.onRequest,
    this.assignedPerson,
  });

  /// Lee la oferta de la invitación y comprueba la ficha del anfitrión.
  ///
  /// [deviceIdFor] recibe la lista de la oferta y si el anfitrión ha probado
  /// tener [v1Key], la clave v1 de este móvil (hallazgo 6): solo entonces es
  /// «la misma lista». El `listId` solo no prueba nada: es público.
  static Future<PairingV2Guest> open({
    required SyncV2Transport transport,
    required String inviteId,
    required DeviceKeys keys,
    required String Function(String listId, bool v1Proven) deviceIdFor,
    FamilyKey? v1Key,
    void Function()? onRequest,
    PairingV2Offered? offered,
  }) async {
    final read =
        offered ??
        await fetchOffer(
          transport: transport,
          inviteId: inviteId,
          onRequest: onRequest,
        );
    final got = read.got;
    final offer = read.offer;
    final proven =
        v1Key != null &&
        verifyV1ListProof(v1Key, offer, (got.offer! as Map)[kV1ProofField]);
    return PairingV2Guest._(
      transport,
      inviteId,
      offer,
      keys,
      deviceIdFor(offer.listId, proven),
      DeviceKind.mobile,
      onRequest: onRequest,
      assignedPerson: offer.hostPicksPerson ? got.guestPerson : null,
    );
  }

  /// Pide, lee y comprueba la oferta (versión, capacidad y firma) sin tocar
  /// nada de este móvil: claves, credencial ni instalaciones pendientes. Lo
  /// primero que hay que hacer al abrir una invitación; [open] la acepta
  /// después en [offered].
  static Future<PairingV2Offered> fetchOffer({
    required SyncV2Transport transport,
    required String inviteId,
    void Function()? onRequest,
  }) async {
    onRequest?.call();
    final got = await withPairingFormatError(transport.getOffer(inviteId));
    final offer = await PairingOffer.fromJson(got.offer);
    // 1.0.7: una oferta sin el protocolo de deseos es de un anfitrión
    // anterior: no se responde, no se crea ninguna credencial.
    _requireWishProtocol(offer);
    return PairingV2Offered._(got, offer);
  }

  /// Si el anfitrión ha elegido de quién es este móvil (marca
  /// [kHostPicksPersonField] de la oferta, 1.0.6). Sin ella, el anfitrión es
  /// de una versión que deja entrar sin persona y un móvil 1.0.6 no entra.
  bool get hostPicksPerson => offer.hostPicksPerson;

  /// La persona que eligió el anfitrión (id estable), o null («alguien que
  /// no está en la lista», o sin marca). La da el servidor: si la cambiara,
  /// el anfitrión rechaza la respuesta.
  final String? assignedPerson;

  final SyncV2Transport _transport;

  /// La invitación.
  final String inviteId;

  /// La oferta del anfitrión (verificada).
  final PairingOffer offer;
  final DeviceKeys _keys;
  final String _deviceId;
  final DeviceKind kind;

  /// Se llama antes de cada petición a la invitación: quien sondea lleva la
  /// cuenta para no pasar del límite del Worker (`InvitePollPacer`).
  final void Function()? onRequest;

  /// Web uses the already fetched offer: no second offer request or identity.
  static PairingV2Guest forWeb({
    required SyncV2Transport transport,
    required String inviteId,
    required PairingOffer offer,
    required DeviceKeys keys,
    required String deviceId,
    void Function()? onRequest,
  }) {
    _requireWishProtocol(offer);
    return PairingV2Guest._(
      transport,
      inviteId,
      offer,
      keys,
      deviceId,
      DeviceKind.web,
      onRequest: onRequest,
    );
  }

  static void _requireWishProtocol(PairingOffer offer) {
    if (offer.wishProtocol != kWishProtocol) {
      throw const PairingV2VersionMismatchException();
    }
  }

  PairingJoin? _join;

  /// La respuesta preparada y todavía sin aceptar por el Worker.
  PairingJoin? _prepared;
  String? _preparedPerson;
  bool _preparedWithoutPerson = false;
  bool _approved = false;
  bool _answerSent = false, _withdrawRequested = false;
  Future<void>? _withdrawal;
  bool _withdrawGone = false;
  V2WithdrawInvite? _withdrawInvite;

  /// Best effort, once per attempt. A late answer retries a pre-answer 404.
  /// A restored journal can name an answer that may already have arrived.
  Future<void> withdraw({
    V2WithdrawInvite? send,
    bool answerMayHaveArrived = false,
  }) {
    _withdrawInvite ??= send;
    _withdrawRequested = true;
    if (!_answerSent && !answerMayHaveArrived) return Future<void>.value();
    return _withdrawal ??= _withdraw();
  }

  Future<void> _withdrawAfterAnswer() async {
    await withdraw();
    // A 404 may have been decided before the answer was accepted, even if
    // its response arrived afterwards. Retry once after both requests settle.
    if (_withdrawGone) {
      _withdrawGone = false;
      _withdrawal = null;
      await withdraw();
    }
  }

  Future<void> _withdraw() async {
    try {
      onRequest?.call();
      final send = _withdrawInvite;
      final V2InviteWithdrawal result;
      if (send == null) {
        result = await _transport
            .withdrawInvite(inviteId, credential: _keys.serviceCredential)
            .timeout(const Duration(seconds: 2));
        if (result == V2InviteWithdrawal.alreadyApproved) {
          await _revokeApprovedWeb(_transport);
        }
      } else {
        // The polling connection may already be closed. Cleanup must use the
        // sender's separate client, with two seconds for each of three steps.
        result = await send(
          inviteId,
          credential: _keys.serviceCredential,
          onAlreadyApproved: _revokeApprovedWeb,
        ).timeout(const Duration(seconds: 6));
      }
      if (result == V2InviteWithdrawal.alreadyApproved) _approved = true;
      _withdrawGone = result == V2InviteWithdrawal.gone;
    } on Object {
      // Network loss/page termination remains best effort.
    }
  }

  Future<void> _revokeApprovedWeb(SyncV2Transport transport) async {
    _approved = true;
    if (kind != DeviceKind.web) return;
    try {
      onRequest?.call();
      final outcome = await transport
          .pollInviteResult(inviteId, credential: _keys.serviceCredential)
          .timeout(const Duration(seconds: 2));
      if (outcome is! V2InviteApproved) return;
      await transport
          .revoke(
            V2Auth(
              syncId: outcome.syncId,
              deviceId: _deviceId,
              credential: _keys.serviceCredential,
            ),
            _deviceId,
          )
          .timeout(const Duration(seconds: 2));
    } on Object {
      // Approval is real, but cancellation must never wait for or surface
      // network/server failures while trying to remove the unused credential.
    }
  }

  /// Si el servidor ya ha dado la aprobación: la credencial de servicio de
  /// este móvil está registrada en la lista aunque no se llegue a instalar.
  bool get approved => _approved;

  /// Whether the server has ever said that the other phone let this one in,
  /// also before the code was confirmed here: then it is in the list.
  bool get seenApproved => _approved || _seenApproved;
  bool _seenApproved = false;

  /// Confirms installation: the Worker erases the invitation, its encrypted
  /// package and its checkpoint. Retry transient delivery failures.
  Future<void> releaseCheckpoint() async {
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        onRequest?.call();
        await _transport.releaseInviteCheckpoint(
          inviteId,
          credential: _keys.serviceCredential,
        );
        return;
      } on Object {
        if (attempt < 2) {
          await Future<void>.delayed(
            Duration(milliseconds: 100 * (attempt + 1)),
          );
        }
      }
    }
    // The app also queues the acknowledgement durably; old clients retain
    // the 24-hour expiry as a fallback if every delivery fails.
  }

  String? _code;
  bool _confirmed = false;

  /// La lista a la que se entra.
  String get listId => offer.listId;

  /// A join that this phone had begun before its process ended, with the exact
  /// [answer] it kept. [code] is the one that the person confirmed, or null:
  /// then it is compared again. With [sent] false it is not known whether the
  /// answer arrived.
  static Future<PairingV2Guest> resume({
    required SyncV2Transport transport,
    required String inviteId,
    required Object? offer,
    required Object? answer,
    required DeviceKeys keys,
    required String? assignedPerson,
    required bool sent,
    String? code,
    void Function()? onRequest,
  }) async {
    final read = await PairingOffer.fromJson(offer);
    _requireWishProtocol(read);
    final join = await reopenJoin(
      offer: read,
      answer: PairingAnswer.fromJson(answer),
      keys: keys,
    );
    final guest = PairingV2Guest._(
      transport,
      inviteId,
      read,
      keys,
      join.answer.guest.deviceId,
      DeviceKind.mobile,
      onRequest: onRequest,
      assignedPerson: assignedPerson,
    );
    guest
      .._prepared = join
      .._preparedPerson = join.answer.guest.personId
      .._preparedWithoutPerson = join.answer.withoutPerson
      .._join = sent ? join : null
      .._answerSent = sent
      .._code = sent ? code : null
      .._confirmed = sent && code != null;
    return guest;
  }

  /// Whether the answer of this phone was accepted, as far as it knows.
  bool get answered => _join != null;

  /// Whether the server already has the answer of this phone. False does not
  /// say why: it answers the same for an invitation that is gone, that another
  /// phone took, or that never got it. [answer] can then be sent again.
  Future<bool> answerArrived() async {
    final prepared = _prepared;
    if (_join != null) return true;
    if (prepared == null) return false;
    if (await _poll() is V2InviteGone) return false;
    _join = prepared;
    _answerSent = true;
    return true;
  }

  /// Responde con la ficha de este móvil y su persona (N2: sin persona solo
  /// con [withoutPerson]). Lanza [PairingException] o
  /// [InviteTakenException] si otro respondió antes.
  Future<void> answer({String? personId, bool withoutPerson = false}) async {
    final join = await prepare(
      personId: personId,
      withoutPerson: withoutPerson,
    );
    if (_withdrawRequested) {
      throw const PairingException('emparejamiento cancelado');
    }
    if (_answerSent && await answerArrived()) return;
    final verifier = await _keys.serviceCredentialVerifier();
    if (_withdrawRequested) {
      throw const PairingException('emparejamiento cancelado');
    }
    onRequest?.call();
    _answerSent = true;
    try {
      await withPairingFormatError(
        _transport.answerInvite(
          inviteId,
          answer: join.answer.toJson(),
          verifier: verifier,
        ),
      );
      _join = join;
    } on SyncTransportException catch (error) {
      // The reply can be lost after the Worker has stored this exact answer.
      // Only a result for our own credential can acknowledge it.
      if (_withdrawRequested ||
          (error.failure != SyncFailure.network &&
              error.failure != SyncFailure.server) ||
          !await answerArrived()) {
        rethrow;
      }
    } finally {
      if (_withdrawRequested) unawaited(_withdrawAfterAnswer());
    }
  }

  Future<void> retryPreparedAnswer() =>
      answer(personId: _preparedPerson, withoutPerson: _preparedWithoutPerson);

  /// The answer that [answer] will send, without sending it: whoever has to
  /// survive a cut keeps it before.
  Future<PairingJoin> prepare({
    String? personId,
    bool withoutPerson = false,
  }) async {
    if (_join != null) {
      throw const PairingException('ya se ha respondido');
    }
    if (kind == DeviceKind.mobile &&
        offer.minCommonFormat == kCommonEnvelopeV4Version &&
        (!hostPicksPerson ||
            withoutPerson ||
            personId == null ||
            personId != assignedPerson)) {
      throw const PairingV2VersionMismatchException();
    }
    // Un reintento (tras un 429 o un corte) manda la misma respuesta: el
    // mismo transcript, nunca otro.
    final prepared = _prepared;
    if (prepared != null &&
        (_preparedPerson != personId ||
            _preparedWithoutPerson != withoutPerson)) {
      throw const PairingException('la respuesta ya es de otra persona');
    }
    final verifier = await _keys.serviceCredentialVerifier();
    final join =
        prepared ??
        await joinPairing(
          offer: offer,
          keys: _keys,
          deviceId: _deviceId,
          personId: personId,
          withoutPerson: withoutPerson,
          kind: kind,
          inviteId: inviteId,
          verifier: verifier,
          supportsCommonV4: offer.commonFormat == kCommonEnvelopeV4Version,
        );
    _prepared = join;
    _preparedPerson = personId;
    _preparedWithoutPerson = withoutPerson;
    return join;
  }

  /// El código, en cuanto el anfitrión revela su nonce (null antes). Lanza
  /// [PairingException] si la revelación no casa con la oferta (alguien en
  /// medio) e [InviteGoneException] si la invitación ya no existe.
  Future<String?> code() async {
    final join = _join;
    if (join == null) throw const PairingException('todavía no hay respuesta');
    if (_code != null) return _code;
    final outcome = await _poll();
    final reveal = switch (outcome) {
      V2InvitePending() => outcome.reveal,
      V2InviteApproved() => outcome.reveal,
      V2InviteGone() => throw const InviteGoneException(),
    };
    if (reveal == null) return null;
    return _code = join.codeFor(PairingReveal.fromJson(reveal));
  }

  /// Mira si la invitación sigue viva mientras se comparan los códigos (sin
  /// confirmar todavía): lanza [InviteGoneException] si el anfitrión la
  /// canceló o ya no está. No cambia nada más.
  Future<void> ensureAlive() async {
    if (_join == null) throw const PairingException('todavía no hay respuesta');
    final outcome = await _poll();
    if (outcome is V2InviteGone) throw const InviteGoneException();
  }

  /// La persona ha visto que los dos códigos coinciden.
  void confirmCode() {
    if (_code == null) throw const PairingException('todavía no hay código');
    _confirmed = true;
  }

  Future<V2InviteOutcome> _poll() async {
    onRequest?.call();
    final outcome = await withPairingFormatError(
      _transport.pollInviteResult(
        inviteId,
        credential: _keys.serviceCredential,
      ),
    );
    if (outcome is V2InviteApproved) _seenApproved = true;
    return outcome;
  }

  /// Recoge la aprobación (null si todavía no la hay o si el servidor no da
  /// el checkpoint): ADR 0005, §6 y B7.
  ///
  /// 1. Comprueba la firma con la clave del anfitrión de la oferta (la que
  ///    autenticó el código en persona), y que la aprobación es de esta
  ///    lista, generación, invitación, transcript y fichas.
  /// 2. Descarga el checkpoint y exige los dos hashes exactos firmados.
  /// 3. Verifica el registro del checkpoint y lo fusiona con el suyo.
  /// 4. Abre el paquete que corresponde al modo firmado.
  /// 5. Autentica y abre el común del checkpoint: es la base que se instala.
  /// 6. Construye la instantánea inicial con la revisión y el suelo firmados.
  ///
  /// Un servidor que retiene el checkpoint deja el emparejamiento pendiente
  /// (null), nunca instalado con otra base. Lanza [PairingException] si el
  /// código no se ha confirmado aquí o si algo no casa.
  Future<PairingV2Joined?> finish() async {
    final join = _join;
    if (join == null || _code == null || !_confirmed) {
      throw const PairingException('el código no se ha confirmado');
    }
    final outcome = await _poll();
    if (outcome is V2InviteGone) throw const InviteGoneException();
    if (outcome is! V2InviteApproved) return null;
    // Desde aquí la credencial de este móvil ya está registrada en la lista:
    // un fallo definitivo la deja colgada (M3, ver [approved]).
    _approved = true;
    // La revelación tiene que ser la misma con la que se enseñó el código.
    final reveal = PairingReveal.fromJson(outcome.reveal);
    if (join.codeFor(reveal) != _code) {
      throw const PairingException('la revelación ha cambiado');
    }
    final package = outcome.package;
    final approval = await _checkApproval(package, join, reveal, outcome);

    // 2. El checkpoint exacto.
    onRequest?.call();
    final checkpoint = await _transport.getInviteCheckpoint(
      inviteId,
      credential: _keys.serviceCredential,
    );
    if (checkpoint == null) return null;
    if (!constantTimeEquals(
          utf8.encode(pairingCheckpointHash('common', checkpoint.common)),
          utf8.encode(approval.commonHash),
        ) ||
        !constantTimeEquals(
          utf8.encode(pairingCheckpointHash('registry', checkpoint.registry)),
          utf8.encode(approval.registryHash),
        )) {
      throw const PairingException('el checkpoint no es el aprobado');
    }

    // 3. El registro aprobado.
    final anchor = RegistryAnchor(
      deviceId: kind == DeviceKind.web ? offer.host.deviceId : _deviceId,
      signingKey: kind == DeviceKind.web
          ? offer.host.keys.signing
          : _keys.publicKeys.signing,
    );
    final DeviceRegistry registry;
    try {
      registry = await join.registry.merge(
        await _verifiedCheckpointRegistry(
          jsonDecode(checkpoint.registry),
          anchor: anchor,
          host: offer.host,
          guest: join.answer.guest,
        ),
        anchor: anchor,
      );
    } on RegistryException {
      throw const PairingException('registro no válido');
    } on FormatException {
      throw const PairingException('registro no válido');
    }
    // Las personas no hacen falta para abrir la clave ni el común (el
    // contexto de la época no depende de ellas).
    final view = await registry.viewFor(
      rules: identityRulesForCommonFormat(approval.commonFormat),
      me: anchor.deviceId,
      mySigningKey: anchor.signingKey,
      livePeople: livePeopleOf(FamilyDoc.empty(offer.listId)),
    );
    final host = view.member(offer.host.deviceId);
    if (host == null || host.recordDigest != offer.host.digest) {
      throw const PairingException('el anfitrión no me ha avalado');
    }
    if (kind == DeviceKind.web &&
        (view.revokedByOthers ||
            webStatusIn(view, _deviceId) != WebDeviceStatus.confirmed ||
            view.member(_deviceId)?.recordDigest != join.answer.guest.digest)) {
      throw const PairingException('la web no está avalada por el anfitrión');
    }
    if (kind == DeviceKind.mobile &&
        (view.revokedByOthers ||
            !view.selfApproved ||
            view.self.recordDigest != join.answer.guest.digest)) {
      throw const PairingException('el móvil no está avalado por el anfitrión');
    }

    // 4 y 5. La clave y la base.
    final Uint8List bytes;
    try {
      bytes = decodeBase64Url(checkpoint.common);
    } on FormatException {
      throw const PairingException('documento común no válido');
    }
    if (encodeBase64Url(bytes) != checkpoint.common ||
        _checkpointFormat(bytes) != approval.commonFormat) {
      throw const PairingException('documento común no válido');
    }
    final full = approval.commonFormat == kCommonEnvelopeV4Version;
    final FamilyKey familyKey;
    final FamilyDoc openedCommon;
    CommonKeyState? commonKeys;
    if (approval.commonMode == CommonKeyMode.epoch) {
      if (kind == DeviceKind.web && !kWebPairingCommonV2) {
        throw const PairingException(
          'la web todavía no sigue el formato 2 del común',
        );
      }
      (openedCommon, commonKeys) = await _openEpoch(
        bytes,
        approval.packages,
        view: view,
        registry: registry,
        syncId: outcome.syncId,
        full: full,
      );
      // No viaja ninguna `familyKey`: la de este móvil es local y no abre
      // nada (nunca se abre un formato 1 con la marca).
      familyKey = await FamilyKey.generate();
    } else {
      (openedCommon, familyKey) = await _openSimple(
        bytes,
        approval.packages,
        view: view,
        syncId: outcome.syncId,
        full: full,
      );
    }
    // The guest installs the host's checkpoint through the wish boundary
    // (ADR 0010): a host that is not on this version cannot hand over private
    // plan fields or a malformed wish as the family's common.
    final common = full ? openedCommon : openedCommon.wishBoundary();
    if (syncProtocolOf(common) != kSyncProtocolV2) {
      throw const PairingException('el documento común no es de v2');
    }
    final personId = join.answer.guest.personId;
    _requireCheckpointPerson(common, personId);

    // 6. Nada de lo que diga el servidor fuera del checkpoint entra aquí
    // (M1): la instantánea de partida (la que guarda la web en su caja) es
    // el checkpoint verificado con el suelo de versión firmado, sin
    // paquetes ni dispositivos. Los slots que conocía el anfitrión salen de
    // sus suelos firmados (la web los usa como testigo de quién está
    // protegido), con versión 0: nunca se leen. La primera vuelta lee lo actual, lo
    // verifica y lo fusiona, y rechaza una versión anterior a ese suelo.
    final identity = SyncIdentityV2(
      listId: offer.listId,
      deviceId: _deviceId,
      syncId: outcome.syncId,
    );
    final snap = V2Snapshot(
      version: approval.minVersion,
      common: bytes,
      registry: jsonDecode(checkpoint.registry),
      keyPackages: const [],
      slots: [
        for (final key in approval.slotFloors.keys.toList()..sort())
          if (key.indexOf('/') case final i when i > 0)
            V2SlotRef(
              personId: key.substring(0, i),
              deviceId: key.substring(i + 1),
              version: 0,
            ),
      ],
      devices: const [],
      minCommonFormat: approval.commonFormat,
      commonMode: full ? approval.commonMode.wireValue : null,
    );
    return PairingV2Joined(
      common: common,
      hostDeviceId: offer.host.deviceId,
      hostAnchor: RegistryAnchor(
        deviceId: offer.host.deviceId,
        signingKey: offer.host.keys.signing,
      ),
      snapshot: snap,
      identity: identity,
      familyKey: familyKey,
      registry: registry,
      minVersion: approval.minVersion,
      minSlotRevisions: approval.slotFloors,
      commonFormat: approval.commonFormat,
      commonMode: full ? approval.commonMode : null,
      commonKeys: commonKeys,
      personId: personId,
      hostFormerSelf: approval.hostFormerSelf,
    );
  }

  /// Paso 1: la forma exacta, la firma del anfitrión de la oferta y que es
  /// de esta lista, generación, invitación, transcript y fichas.
  Future<_Approval> _checkApproval(
    Map<String, Object?> package,
    PairingJoin join,
    PairingReveal reveal,
    V2InviteApproved outcome,
  ) async {
    const bad = PairingException('aprobación sin autenticar');
    final negotiated =
        offer.commonSignature != null && join.answer.commonSignature != null;
    final version = negotiated
        ? kPairingCommonPackageVersion
        : kPairingPackageVersion;
    if (package['v'] != version) {
      throw const PairingV2VersionMismatchException();
    }
    // 1.0.6: la persona que eligió el anfitrión va firmada en la aprobación
    // ([kHostPicksPersonField]); es la única clave opcional.
    final picked = package.containsKey(kHostPicksPersonField);
    final required = {..._approvalKeys, if (negotiated) ..._commonApprovalKeys};
    if (package.length != required.length + (picked ? 1 : 0) ||
        !package.keys.every(
          (k) => required.contains(k) || k == kHostPicksPersonField,
        )) {
      throw bad;
    }
    final sig = package['sig'];
    final minVersion = package['minVersion'];
    final format = package['minCommonFormat'];
    final packages = package['familyKeyPackages'];
    final floors = package['slotFloors'];
    final cc = package['commonCheckpointHash'];
    final rc = package['registryCheckpointHash'];
    if (sig is! String ||
        minVersion is! int ||
        minVersion < 1 ||
        format is! int ||
        !pairingCommonFormats.contains(format) ||
        packages is! List ||
        packages.isEmpty ||
        packages.length > kPairingMaxFamilyPackages ||
        packages.any((p) => p is! Map) ||
        floors is! Map ||
        floors.entries.any(
          (e) => e.key is! String || e.value is! int || (e.value as int) < 0,
        ) ||
        package[kWishProtocolField] != kWishProtocol ||
        cc is! String ||
        !_hash43.hasMatch(cc) ||
        rc is! String ||
        !_hash43.hasMatch(rc)) {
      throw bad;
    }
    try {
      if (!await verifyDeviceSignature(
        message: _approvalBytes(package),
        signature: decodeBase64Url(sig),
        signingPublicKey: offer.host.keys.signing,
      )) {
        throw bad;
      }
    } on FormatException {
      throw bad;
    }
    final full = format == kCommonEnvelopeV4Version;
    final offerIsFull = offer.minCommonFormat == kCommonEnvelopeV4Version;
    if (full != offerIsFull ||
        (full && !negotiated) ||
        format < (offer.minCommonFormat ?? kSimpleEnvelopeVersion)) {
      throw const PairingV2VersionMismatchException();
    }
    final mode = switch (format) {
      kSimpleEnvelopeVersion => CommonKeyMode.simple,
      kFamilyEnvelopeVersion => CommonKeyMode.epoch,
      _ => switch (package['commonMode']) {
        0 => CommonKeyMode.simple,
        1 => CommonKeyMode.epoch,
        _ => throw bad,
      },
    };
    // Firmada por el anfitrión: ahora, ¿es de este emparejamiento?
    if (package['listId'] != offer.listId ||
        package['syncId'] != outcome.syncId ||
        (offer.syncId != null && offer.syncId != outcome.syncId) ||
        package['inviteId'] != inviteId ||
        package['hostRecord'] != offer.host.digest ||
        package['guestRecord'] != join.answer.guest.digest ||
        package['transcriptHash'] !=
            join.transcriptHash(inviteId, reveal, bindCommon: negotiated)) {
      throw const PairingException('la aprobación es de otro emparejamiento');
    }
    if (negotiated &&
        (package['commonMode'] is! int ||
            package['commonMode'] != mode.wireValue ||
            package['personId'] != join.answer.guest.personId ||
            package['role'] != (kind == DeviceKind.web ? 'web' : 'device'))) {
      throw const PairingException('la aprobación no corresponde al invitado');
    }
    if (full &&
        kind == DeviceKind.web &&
        (offer.host.personId == null ||
            join.answer.guest.personId != offer.host.personId)) {
      throw const PairingException(
        'la web no pertenece a la persona anfitriona',
      );
    }
    // 1.0.6: un móvil entra solo con la persona que eligió el anfitrión y
    // que este firma: así se sabe que la marca de la oferta era suya y que
    // protegió el común antes de aprobar (una marca añadida por el camino a
    // la oferta de un anfitrión viejo no llega firmada).
    if (kind == DeviceKind.mobile &&
        (assignedPerson == null ||
            package[kHostPicksPersonField] != assignedPerson ||
            (full && join.answer.guest.personId != assignedPerson))) {
      throw const PairingV2VersionMismatchException();
    }
    final slotFloors = <String, int>{};
    final hostFormerSelf = <String>{};
    for (final entry in floors.entries) {
      final key = entry.key as String;
      final value = entry.value as int;
      if (key.startsWith(_hostFormerSelfPrefix)) {
        final person = key.substring(_hostFormerSelfPrefix.length);
        if (kind != DeviceKind.web ||
            value != 0 ||
            !kSyncIdPattern.hasMatch(person)) {
          throw bad;
        }
        hostFormerSelf.add(person);
      } else {
        slotFloors[key] = value;
      }
    }
    return _Approval(
      minVersion: minVersion,
      commonFormat: format,
      commonMode: mode,
      commonHash: cc,
      registryHash: rc,
      packages: [for (final p in packages) Map<String, Object?>.from(p as Map)],
      slotFloors: slotFloors,
      hostFormerSelf: Set.unmodifiable(hostFormerSelf),
    );
  }

  /// La `familyKey` en v3 del anfitrión abre el común en modo simple.
  Future<(FamilyDoc, FamilyKey)> _openSimple(
    Uint8List bytes,
    List<Map<String, Object?>> packages, {
    required RegistryView view,
    required String syncId,
    required bool full,
  }) async {
    if (packages.length != 1) {
      throw const PairingException('paquete no válido');
    }
    final KeyBundle bundle;
    final FamilyKey familyKey;
    try {
      bundle = KeyBundle.fromJson(packages.single);
      if (bundle.fromDevice != offer.host.deviceId ||
          bundle.toDevice != _deviceId) {
        throw const PairingException('el paquete no es del anfitrión');
      }
      familyKey = await bundle.openFamilyKey(mine: _keys, view: view);
    } on KeyBundleException {
      throw const PairingException('la clave de la familia no se abre');
    }
    try {
      final opened = await _openSimpleCheckpoint(
        bytes,
        full: full,
        listId: offer.listId,
        syncId: syncId,
        familyKey: familyKey,
      );
      return (opened, familyKey);
    } on EnvelopeException {
      throw const PairingException('documento común no válido');
    } on FormatException {
      throw const PairingException('documento común no válido');
    }
  }

  /// Tras el corte: el paquete v4 de la candidata del común (verificado
  /// como cualquier otro: emisor, audiencia, creador enlazado y `kid`) y el
  /// común firmado por un miembro activo. Devuelve la base y el llavero con
  /// esa candidata referenciada como la del común.
  Future<(FamilyDoc, CommonKeyState)> _openEpoch(
    Uint8List bytes,
    List<Map<String, Object?>> packages, {
    required RegistryView view,
    required DeviceRegistry registry,
    required String syncId,
    required bool full,
  }) async {
    final kid = _checkpointKid(bytes, full: full);
    bool sealable(FamilyCandidate c) => c.sealableIn(view, syncId: syncId);
    var keyring = FamilyKeyring.empty;
    // B4: los que no abren se saltan; hace falta al menos uno válido.
    for (final raw in packages) {
      try {
        final bundle = FamilyKeyBundle.fromJson(raw);
        if (bundle.toDevice != _deviceId || bundle.kid != kid) continue;
        final candidate = await bundle.open(
          mine: _keys,
          view: view,
          registry: registry,
          syncId: syncId,
        );
        keyring = keyring.withReceivedCandidate(
          candidate,
          from: bundle.fromDevice,
          fromRecord: bundle.senderRecord,
          sealable: sealable,
          wanted: {kid},
        );
      } on KeyBundleException {
        continue;
      } on FamilyKeyException {
        continue;
      }
    }
    if (keyring.entry(kid) == null) {
      throw const PairingException('la clave común no se abre');
    }
    final FamilyDoc doc;
    try {
      doc = await _openEpochCheckpoint(
        bytes,
        full: full,
        listId: offer.listId,
        syncId: syncId,
        view: view,
        registry: registry,
        ring: keyring,
      );
    } on EnvelopeException {
      throw const PairingException('documento común no válido');
    }
    return (
      doc,
      CommonKeyState(
        keyring: keyring.withReference(kid, kCommonRef),
        lastKid: kid,
      ),
    );
  }
}

/// La aprobación ya comprobada.
class _Approval {
  const _Approval({
    required this.minVersion,
    required this.commonFormat,
    required this.commonMode,
    required this.commonHash,
    required this.registryHash,
    required this.packages,
    required this.slotFloors,
    required this.hostFormerSelf,
  });

  final int minVersion;
  final int commonFormat;
  final CommonKeyMode commonMode;
  final String commonHash;
  final String registryHash;
  final List<Map<String, Object?>> packages;
  final Map<String, int> slotFloors;
  final Set<String> hostFormerSelf;
}

/// B1: tras el corte una web no se empareja hasta B5 ([kWebPairingCommonV2]);
/// se para antes de publicar ninguna ficha, aval ni reparto.
Future<void> _refuseWebAfterCut(SyncV2Local local) async {
  if (!kWebPairingCommonV2 &&
      await local.commonFormatFloor() >= kFamilyEnvelopeVersion) {
    throw const PairingException(
      'la web todavía no sigue el formato 2 del común',
    );
  }
}

Future<void> _requireCheckpointNotice(SyncV2Local local, int format) async {
  if (format != kCommonEnvelopeV4Version) return;
  if (local is! SurpriseMigrationLocal ||
      !SurpriseMigration.accepted(local, await local.readMigrationJournal())) {
    throw const SurpriseMigrationNoticeRequired();
  }
}

int _checkpointFormat(Uint8List bytes) {
  try {
    return commonEnvelopeVersion(bytes);
  } on EnvelopeException {
    throw const PairingException('documento común no válido');
  }
}

String _checkpointKid(Uint8List bytes, {required bool full}) {
  try {
    return full
        ? peekCommonEnvelopeV4(
            bytes,
            expectedMode: CommonKeyMode.epoch,
          ).epoch!.kid
        : peekFamilyEnvelope(bytes).kid;
  } on EnvelopeException {
    throw const PairingException('documento común no válido');
  }
}

Future<FamilyDoc> _openSimpleCheckpoint(
  Uint8List bytes, {
  required bool full,
  required String listId,
  required String syncId,
  required FamilyKey familyKey,
}) async => full
    ? (await openCommonEnvelopeV4Simple(
        bytes,
        expectedListId: listId,
        expectedSyncId: syncId,
        familyKey: familyKey,
        purpose: FamilyDocPurpose.checkpoint,
      )).doc
    : FamilyDoc.fromJson(
        (await env.open(bytes, key: familyKey, expectedListId: listId)).doc,
      );

Future<FamilyDoc> _openEpochCheckpoint(
  Uint8List bytes, {
  required bool full,
  required String listId,
  required String syncId,
  required RegistryView view,
  required DeviceRegistry registry,
  required FamilyKeyring ring,
}) async {
  final resolveWriter = commonWriterResolver(view, registry);
  return full
      ? (await openCommonEnvelopeV4Epoch(
          bytes,
          expectedListId: listId,
          expectedSyncId: syncId,
          resolveWriter: resolveWriter,
          keyring: ring,
          purpose: FamilyDocPurpose.checkpoint,
        )).doc
      : (await openFamilyEnvelope(
          bytes,
          expectedListId: listId,
          expectedSyncId: syncId,
          resolveWriter: resolveWriter,
          keyring: ring,
        )).doc;
}

Future<DeviceRegistry> _verifiedCheckpointRegistry(
  Object? json, {
  required RegistryAnchor anchor,
  required DeviceRecord host,
  required DeviceRecord guest,
}) async {
  final DeviceRegistry registry;
  try {
    registry = await DeviceRegistry.fromJsonVerified(json, anchor: anchor);
  } on RegistryException {
    throw const PairingException('registro no válido');
  }
  if (!registry.vouches.any(
    (v) => v.byRecord == host.digest && v.recordDigest == guest.digest,
  )) {
    throw const PairingException(
      'el checkpoint no incluye el aval del anfitrión',
    );
  }
  return registry;
}

void _requireCheckpointPerson(FamilyDoc doc, String? personId) {
  if (personId != null && !livePeopleOf(doc).contains(personId)) {
    throw const PairingException('la persona ya no existe');
  }
}

V2Auth _authOf(SyncV2Local local) => V2Auth(
  syncId: local.identity.syncId,
  deviceId: local.identity.deviceId,
  credential: Uint8List.fromList(local.keys.serviceCredential),
);

Future<RegistryView> _viewOf(
  SyncV2Local local,
  DeviceRegistry registry,
  int floor,
) async => registry.viewFor(
  rules: identityRulesForCommonFormat(floor),
  me: local.identity.deviceId,
  mySigningKey: local.keys.publicKeys.signing,
  livePeople: livePeopleOf(await local.common()),
);
