// Los móviles de la familia v2 (ADR 0004): salir de la familia desde este
// móvil, quitar otro móvil y saber qué personas tienen móvil. La interfaz es
// de la fase 3; esto es la API, en Dart puro.
library;

import 'dart:convert';

import '../../../core/sync/access_policy.dart' show livePeopleOf;
import '../../../core/sync/common_envelope_v4.dart';
import '../../../core/sync/device_keys.dart' show constantTimeEquals;
import '../../../core/sync/envelope.dart'
    show EnvelopeException, kCommonEnvelopeV4Version;
import '../../../core/sync/device_registry.dart';
import '../../../core/sync/device_names.dart';
import '../../../core/sync/family_doc.dart';
import '../../../core/sync/hlc.dart';
import '../../../core/sync/model.dart' show Collections;
import '../../../core/sync/protected_envelope.dart'
    show ProtectedEnvelopeException;
import '../../../core/sync/family_envelope.dart'
    show EnvelopeMissingKeyException, kFamilyEnvelopeVersion;
import '../data/sync_transport.dart';
import '../data/sync_transport_v2.dart';
import 'common_v2.dart';
import 'surprise_migration.dart' show needsWebCommonHandoff;
import 'sync_v2_engine.dart';

/// Las personas que tienen un móvil activo en la familia según [view]
/// (también este móvil, si tiene persona).
Set<String> devicePersonIds(RegistryView view) => {
  for (final id in view.members)
    if (view.member(id)!.personId case final String person) person,
};

/// Si alguna ficha activa del registro (de otro móvil o de este) es de
/// [recipientId]: esa persona no se puede archivar ni eliminar mientras
/// tenga móvil.
bool isDevicePerson(RegistryView view, String recipientId) =>
    devicePersonIds(view).contains(recipientId);

/// Una fila de la lista «Conectados» de Móviles de la familia (v2): un móvil
/// activo del registro firmado.
class FamilyDeviceRow {
  /// Crea la fila.
  const FamilyDeviceRow({
    required this.deviceId,
    required this.isSelf,
    this.personId,
    this.deviceName,
    this.isWeb = false,
    this.isInactiveWeb = false,
    this.needsWebVouch = false,
    this.namedAt,
  });

  /// Id del móvil.
  final String deviceId;

  /// Si es una web (el navegador de un ordenador emparejado como un
  /// dispositivo más) y no un móvil.
  final bool isWeb;

  /// Web conocida cuyo registro ya no tiene una cadena activa.
  final bool isInactiveWeb;

  /// La web tiene persona, pero ha perdido el aval de un móvil de esa persona.
  final bool needsWebVouch;

  /// Si es este móvil.
  final bool isSelf;

  /// Persona dueña según la ficha firmada del móvil, o null si se unió con
  /// «Elegir después».
  final String? personId;

  /// Nombre local o recibido en el documento común cifrado; null hasta llegar.
  final String? deviceName;

  /// Cuándo se escribió ese nombre en el documento común (normalmente, al
  /// conectarse), o null si aún no ha llegado. Solo ordena los números de los
  /// móviles que se llaman igual.
  final Hlc? namedAt;
}

/// Los dispositivos activos de [view] y las webs sin cadena activa.
/// Este móvil va primero y los demás van por nombre y, a igualdad, por id.
Future<List<FamilyDeviceRow>> familyDeviceRows(
  RegistryView view, {
  String? selfName,
  FamilyDoc? common,
  Set<String> activePhones = const {},
  Set<String> departedPhones = const {},
}) async {
  final name = selfName?.trim();
  final inactiveWebs = {for (final web in view.inactiveWebs) web.deviceId};
  final rows = [
    for (final device in [
      for (final id in view.members)
        if (!departedPhones.contains(id)) view.member(id)!,
      ...view.inactiveWebs,
    ])
      FamilyDeviceRow(
        deviceId: device.deviceId,
        isSelf: device.deviceId == view.me,
        personId: device.personId,
        isWeb: device.kind == DeviceKind.web,
        isInactiveWeb: inactiveWebs.contains(device.deviceId),
        needsWebVouch:
            device.kind == DeviceKind.web &&
            !inactiveWebs.contains(device.deviceId) &&
            device.personId != null &&
            await view.resolveOwnPhoneView(
                  device.deviceId,
                  device.personId!,
                  phoneAvailable: activePhones.contains,
                ) ==
                null,
        deviceName:
            device.deviceId == view.me && name != null && name.isNotEmpty
            ? name
            : common == null
            ? null
            : deviceNameIn(common, device.deviceId),
        namedAt: common
            ?.record(Collections.meta, 'device:${device.deviceId}')
            ?.field('name')
            ?.stamp,
      ),
  ];
  rows.sort((a, b) {
    if (a.isSelf != b.isSelf) return a.isSelf ? -1 : 1;
    final byName = (a.deviceName ?? '').toLowerCase().compareTo(
      (b.deviceName ?? '').toLowerCase(),
    );
    return byName != 0 ? byName : a.deviceId.compareTo(b.deviceId);
  });
  return rows;
}

V2Auth _auth(SyncV2Local local) => V2Auth(
  syncId: local.identity.syncId,
  deviceId: local.identity.deviceId,
  credential: local.keys.serviceCredential,
);

/// El registro de este móvil visto desde él.
Future<RegistryView> localView(SyncV2Local local) async =>
    (await local.registry()).viewFor(
      rules: identityRulesForCommonFormat(await local.commonFormatFloor()),
      me: local.identity.deviceId,
      mySigningKey: local.keys.publicKeys.signing,
      livePeople: livePeopleOf(await local.common()),
    );

Iterable<String> _activeWebCredentials(V2Snapshot snapshot, String mobileId) =>
    snapshot.devices
        .where(
          (device) =>
              device.role == 'web' &&
              !device.revoked &&
              device.approvedBy == mobileId,
        )
        .map((device) => device.deviceId);

/// What remains to be checked or revoked in one generation during an erase.
class EraseWebs {
  Set<String> _pending = {};
  bool _checked = false;

  bool get mayRemain => !_checked || _pending.isNotEmpty;

  void checked(Set<String> webs) {
    _pending = webs;
    _checked = true;
  }

  void update(V2Snapshot snapshot, String mobileId) {
    final unattributed = snapshot.devices.where(
      (d) => d.role == 'web' && !d.revoked && d.approvedBy == null,
    );
    _pending = {
      ..._activeWebCredentials(snapshot, mobileId),
      for (final device in unattributed)
        if (_pending.contains(device.deviceId)) device.deviceId,
    };
    // Older rows can lack approval provenance. Only a local check can say
    // whether those still-active browsers were vouched for by this phone.
    _checked = _checked || unattributed.isEmpty;
  }

  void revoked(String web) => _pending.remove(web);
}

/// Leave the server copy using its current version. Distinguish an explicit
/// receipt from finding a copy gone. Before a final retirement, save its contents
/// in the departing generation. Before cutting a web's access, hand off its
/// common to the phones that remain.
/// With [publishLocal], confirm the common against the exact version used to
/// revoke before giving up access to the copy. If protected edits remain
/// unpublished, neither `gone` nor `confirmed` is set and access stays live.
Future<({bool gone, bool confirmed})> departFamily({
  required SyncV2Transport transport,
  required SyncV2Local local,
  Future<T> Function<T>(Future<T> Function())? withinRoundLock,
  Future<void> Function()? beforeDeparture,
  Future<void> Function()? beforeFinalRetirement,
  bool publishLocal = false,
  bool retireLocalName = true,
  void Function()? check,
  void Function()? beforeEraseRequest,
  EraseWebs? pendingEraseWebs,
}) async {
  final auth = _auth(local);
  final erase = beforeEraseRequest != null;
  for (var attempt = 0; attempt < 3; attempt++) {
    check?.call();
    beforeEraseRequest?.call();
    final got = await transport.getList(auth, requireWorkerError: true);
    check?.call();
    beforeEraseRequest?.call();
    if (got is V2GetNotFound) {
      pendingEraseWebs?.checked({});
      return (gone: true, confirmed: false);
    }
    if (got is! V2GetOk) break;
    final snapshot = got.snapshot;
    pendingEraseWebs?.update(snapshot, auth.deviceId);
    final ownWebs = _activeWebCredentials(snapshot, auth.deviceId).toSet();
    final full =
        snapshot.minCommonFormat == kCommonEnvelopeV4Version ||
        await local.commonFormatFloor() == kCommonEnvelopeV4Version;
    final others = snapshot.devices.any(
      (d) =>
          !d.revoked &&
          d.deviceId != auth.deviceId &&
          (erase || !ownWebs.contains(d.deviceId)),
    );
    final leaveForOthers =
        others || (full && await _othersMayRemain(local, snapshot));
    if (publishLocal) {
      final outcome = await SyncV2Engine(
        transport: transport,
        local: local,
        withinRoundLock: withinRoundLock,
        handoffWebCommon: true,
      ).sync();
      if (outcome.remoteConfirmed != true || outcome.morePending) {
        continue;
      }
      if (outcome.unpublishedProtected) {
        return (gone: false, confirmed: false);
      }
      if (outcome.version != snapshot.version) continue;
      final published = outcome.published;
      if (!outcome.commonCovered ||
          published == null ||
          !constantTimeEquals(published.common, snapshot.common)) {
        throw const SyncTransportException(
          SyncFailure.protocol,
          'common changes are not confirmed on the server',
        );
      }
    }
    if (!erase && !others) {
      final engine = SyncV2Engine(
        transport: transport,
        local: local,
        readOnly: true,
      );
      Future<bool> merge() => engine.mergeSnapshotForRetirement(snapshot);
      if (!await (withinRoundLock?.call(merge) ?? merge())) continue;
      await beforeFinalRetirement?.call();
    }
    check?.call();
    try {
      if (leaveForOthers || ownWebs.isNotEmpty) {
        await leaveFamily(
          transport: transport,
          local: local,
          snapshot: snapshot,
          withinRoundLock: withinRoundLock,
          handoffWebCommon: erase || leaveForOthers,
          check: check,
          beforeRevocations: beforeDeparture,
          beforeEraseRequest: beforeEraseRequest,
          pendingEraseWebs: pendingEraseWebs,
          retryStale: false,
          retireLocalName: retireLocalName && full,
        );
        return (gone: !leaveForOthers, confirmed: true);
      }
      await beforeDeparture?.call();
      check?.call();
      beforeEraseRequest?.call();
      final deleted = await transport.deleteList(
        auth,
        version: snapshot.version,
        requireWorkerError: true,
      );
      if (deleted is! V2WriteStale) {
        return (gone: true, confirmed: deleted is V2WriteOk);
      }
    } on V2RevokeStaleException {
      // Reclassify the remaining access and cover the new snapshot.
    }
  }
  throw const SyncTransportException(
    SyncFailure.server,
    'list changed during departure',
  );
}

Future<bool> _legacyWebInboxesCovered(
  SyncV2Local local,
  V2Snapshot snapshot,
  Iterable<V2SlotRef> inboxes, {
  FamilyDoc? authenticatedCommon,
}) async {
  final state = await local.readState();
  final slots = await local.slots();
  final view = await localView(local);
  final ring = await local.readKeyring();
  for (final inbox in inboxes) {
    if (authenticatedCommon
            ?.record(Collections.recipients, inbox.personId)
            ?.isDeleted ==
        true) {
      continue;
    }
    final floor = state.webInboxFloors[inbox.key];
    if (state.webInboxDone[inbox.key] != inbox.version || floor == null) {
      return false;
    }
    // The local inbox is marked collected before the slot upload. Require
    // the same acknowledgement in a signed slot present on the server.
    var covered = false;
    for (final ref in snapshot.slots) {
      if (ref.personId != inbox.personId ||
          state.slotVersions[ref.key] != ref.version) {
        continue;
      }
      final writer = view.entitled(ref.deviceId, ref.personId);
      final slot = slots.slotOf(ref.personId, ref.deviceId);
      if (writer == null ||
          writer.kind != DeviceKind.mobile ||
          writer.personId != view.myPerson ||
          slot == null ||
          state.slotSignatures[ref.key] != base64Encode(slot.signature)) {
        continue;
      }
      final header = slot.header;
      final key = ring.keyFor(ref.personId, header.epoch, header.kid);
      if (key == null) continue;
      try {
        final opened = await slot.open(
          expectedListId: view.listId,
          key: key,
          signingKey: writer.signingKey,
        );
        final seen = opened.seen[inbox.deviceId];
        if (seen != null &&
            seen.compareTo(floor) >= 0 &&
            (state.webPlanInboxSeen[inbox.key] != floor ||
                opened.planInboxSeen[inbox.deviceId] == seen)) {
          covered = true;
          break;
        }
      } on ProtectedEnvelopeException {
        // Check the remaining confirmed slots.
      }
    }
    if (!covered) return false;
  }
  return true;
}

/// A phone missing from the server manifest may still be in the signed list.
Future<bool> _othersMayRemain(SyncV2Local local, V2Snapshot snapshot) async {
  final view = await localView(local);
  final refused = {
    for (final device in snapshot.devices)
      if (device.revoked) device.deviceId,
  };
  return view.registry.records.any(
    (record) =>
        record.kind == DeviceKind.mobile &&
        record.deviceId != view.me &&
        view.everMembers.contains(record.deviceId) &&
        !view.explicitlyRevoked.contains(record.deviceId) &&
        !refused.contains(record.deviceId),
  );
}

/// Quita el móvil [deviceId] de la familia: lo revoca en el servidor (deja
/// de tener acceso en ese momento; revocar gana) y en el registro firmado, y
/// publica el registro con una vuelta, que también rota las claves de
/// sorpresa que conocía. Devuelve el cambio, con los huérfanos que hay que
/// confirmar uno a uno (fase 3). Lanza [RegistryException] si ese móvil no
/// se puede revocar (es este, o no existe).
///
/// [rememberOrphans] se llama con esos huérfanos **antes** de guardar nada ni
/// hablar con la red: si la vuelta falla, la revocación queda guardada (y el
/// motor corta el acceso cuando haya conexión) y los huérfanos ya están
/// anotados para confirmarlos.
Future<RegistryChange> removeDevice({
  required SyncV2Transport transport,
  required SyncV2Local local,
  required String deviceId,
  Future<void> Function(List<KnownDevice> orphans)? rememberOrphans,
  void Function(V2SyncOutcome outcome)? onSynced,
}) async {
  final change = await queueDeviceRemoval(
    local: local,
    deviceId: deviceId,
    rememberOrphans: rememberOrphans,
  );
  final outcome = await SyncV2Engine(transport: transport, local: local).sync();
  onSynced?.call(outcome);
  return change;
}

/// Guarda la intención bajo el cerrojo para que el motor pueda reintentar
/// la sincronización entre transacciones.
Future<RegistryChange> queueDeviceRemoval({
  required SyncV2Local local,
  required String deviceId,
  Future<void> Function(List<KnownDevice> orphans)? rememberOrphans,
}) async {
  if (deviceId == local.identity.deviceId) {
    throw const RegistryException('para este móvil, salir de la familia');
  }
  final view = await localView(local);
  final change = await revokeDevice(
    registry: await local.registry(),
    view: view,
    myKeys: local.keys,
    deviceId: deviceId,
  );
  await rememberOrphans?.call(change.orphans);
  final state = await local.readState();
  await local.saveState(
    state.copyWith(
      knownMembers: {...state.knownMembers, ...view.everMembers},
      pendingRevocations: {...state.pendingRevocations, deviceId},
      revocationOperations: {
        ...state.revocationOperations,
        deviceId: change.registry.toJson(),
      },
    ),
  );
  return change;
}

/// Este móvil sale de la familia: revoca su propia credencial en el servidor,
/// conservando sus slots, igual que al quitar otro móvil. Son instantáneas
/// compartidas que pueden contener regalos aún no copiados por los demás.
/// No borra la lista para los demás. Lo local
/// se queda en el móvil. Los demás lo ven revocado en el servidor
/// ([V2SyncOutcome.departedDevices]) y lo revocan en el registro (fase 3),
/// que rota las claves que conocía; un móvil no puede firmar su propia
/// revocación.
/// Con [handoffWebCommon] desactivado el último móvil ya ha guardado el común.
/// [beforeEraseRequest] guards each request against the erase deadline.
Future<void> leaveFamily({
  required SyncV2Transport transport,
  required SyncV2Local local,
  V2Snapshot? snapshot,
  Future<T> Function<T>(Future<T> Function())? withinRoundLock,
  bool handoffWebCommon = true,
  void Function()? check,
  Future<void> Function()? beforeRevocations,
  void Function()? beforeEraseRequest,
  EraseWebs? pendingEraseWebs,
  bool retryStale = true,
  bool retireLocalName = true,
}) async {
  final auth = _auth(local);
  final floor = await local.commonFormatFloor();
  const handoffIncomplete = SyncTransportException(
    SyncFailure.protocol,
    'common handoff incomplete',
  );
  for (var attempt = 0; ; attempt++) {
    if (snapshot == null) {
      check?.call();
      beforeEraseRequest?.call();
      final got = await transport.getList(auth);
      if (got is V2GetNotFound) {
        pendingEraseWebs?.checked({});
        throw const V2ListGoneException();
      }
      if (got is! V2GetOk) {
        throw const SyncTransportException(SyncFailure.protocol, '304');
      }
      snapshot = got.snapshot;
    }
    pendingEraseWebs?.update(snapshot, auth.deviceId);
    final full =
        floor == kCommonEnvelopeV4Version ||
        snapshot.minCommonFormat == kCommonEnvelopeV4Version;
    if (!full) {
      final ownWebs = _activeWebCredentials(snapshot, auth.deviceId).toSet();
      final inboxes = snapshot.slots.where((s) => ownWebs.contains(s.deviceId));
      if (inboxes.isNotEmpty &&
          !await _legacyWebInboxesCovered(local, snapshot, inboxes)) {
        // Keep the browser accessible if its inbox cannot be collected
        // within the erase deadline.
        if (beforeEraseRequest != null) throw handoffIncomplete;
        check?.call();
        final outcome = await SyncV2Engine(
          transport: transport,
          local: local,
          withinRoundLock: withinRoundLock,
        ).sync();
        if (outcome.version != snapshot.version) {
          if (!retryStale || attempt >= 2) throw const V2RevokeStaleException();
          snapshot = null;
          continue;
        }
        final published = outcome.published;
        if (!await _legacyWebInboxesCovered(
          local,
          snapshot,
          inboxes,
          authenticatedCommon:
              published != null &&
                  constantTimeEquals(published.common, snapshot.common)
              ? published.authenticatedLegacyCommon
              : null,
        )) {
          throw handoffIncomplete;
        }
      }
    }
    if (handoffWebCommon && full) {
      try {
        final mode =
            await local.commonKeyMode() ??
            (snapshot.commonMode == CommonKeyMode.epoch.wireValue ||
                    floor == kFamilyEnvelopeVersion ||
                    (await local.readState()).commonFormatV2
                ? CommonKeyMode.epoch
                : CommonKeyMode.simple);
        if (snapshot.commonMode != null &&
            snapshot.commonMode != mode.wireValue) {
          throw const SyncTransportException(
            SyncFailure.protocol,
            'common mode conflicts with the generation',
          );
        }
        final header = peekCommonEnvelopeV4(
          snapshot.common,
          expectedMode: mode,
        );
        final registry = await local.registry();
        final view = await localView(local);
        final signingKey = view.linkedSigningKey(header.writer);
        final records = header.epoch == null
            ? registry.records
            : [?registry.recordByDigest(header.epoch!.writerRecord)];
        final knownMobile =
            signingKey != null &&
            records.any(
              (record) =>
                  record.deviceId == header.writer &&
                  record.kind == DeviceKind.mobile &&
                  constantTimeEquals(signingKey, record.keys.signing),
            );
        if (knownMobile && mode == CommonKeyMode.epoch) {
          try {
            await CommonV2Cycle(local).openFull(
              snapshot.common,
              packages: snapshot.keyPackages,
              registry: registry,
              view: view,
              mode: mode,
              remember: false,
              allowRetiredWriter: true,
            );
          } on EnvelopeMissingKeyException {
            // RG 4 verifies the mobile's signature before resolving the key.
          }
        } else if (!knownMobile &&
            needsWebCommonHandoff(
              snapshot,
              view: view,
              writer: header.writer,
            )) {
          // A phone that has never seen the web's admission won't be able to
          // recover its common after this phone's credential is cut.
          if (beforeEraseRequest != null) throw handoffIncomplete;
          final outcome = await SyncV2Engine(
            transport: transport,
            local: local,
            withinRoundLock: withinRoundLock,
            handoffWebCommon: true,
          ).sync();
          final common = outcome.published?.common;
          if (common == null) throw handoffIncomplete;
          final got = await transport.getList(auth);
          if (got is V2GetNotFound) throw const V2ListGoneException();
          if (got is! V2GetOk ||
              got.snapshot.version != outcome.version ||
              !constantTimeEquals(got.snapshot.common, common)) {
            if (attempt >= 2) throw handoffIncomplete;
            snapshot = null;
            continue;
          }
          final confirmed = peekCommonEnvelopeV4(common, expectedMode: mode);
          if (outcome.view.member(confirmed.writer)?.kind !=
                  DeviceKind.mobile &&
              needsWebCommonHandoff(
                got.snapshot,
                view: outcome.view,
                writer: confirmed.writer,
              )) {
            throw handoffIncomplete;
          }
          if (!retryStale) throw const V2RevokeStaleException();
          snapshot = got.snapshot;
        }
      } on EnvelopeException {
        throw handoffIncomplete;
      }
    }
    var version = snapshot.version;
    try {
      await beforeRevocations?.call();
      for (final web in _activeWebCredentials(snapshot, auth.deviceId)) {
        check?.call();
        beforeEraseRequest?.call();
        version = await transport.revoke(auth, web, ifVersion: version);
        pendingEraseWebs?.revoked(web);
      }
      check?.call();
      beforeEraseRequest?.call();
      await transport.revoke(auth, auth.deviceId, ifVersion: version);
      break;
    } on V2RevokeStaleException {
      if (!retryStale || attempt >= 2) rethrow;
      snapshot = null;
    }
  }
  if (retireLocalName && handoffWebCommon && beforeEraseRequest == null) {
    Future<void> retireName() => retireDeviceNames(local, [auth.deviceId]);
    await (withinRoundLock?.call(retireName) ?? retireName());
  }
}
