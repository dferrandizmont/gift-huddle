// Los móviles de la familia v2 (ADR 0004): salir de la familia desde este
// móvil, quitar otro móvil y saber qué personas tienen móvil. La interfaz es
// de la fase 3; esto es la API, en Dart puro.
library;

import '../../../core/sync/access_policy.dart' show livePeopleOf;
import '../../../core/sync/envelope.dart' show kCommonEnvelopeV4Version;
import '../../../core/sync/device_registry.dart';
import '../../../core/sync/device_names.dart';
import '../../../core/sync/family_doc.dart';
import '../data/sync_transport.dart';
import '../data/sync_transport_v2.dart';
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
}

/// Los dispositivos activos de [view] y las webs sin cadena activa.
/// Este móvil va primero y los demás van por nombre y, a igualdad, por id.
Future<List<FamilyDeviceRow>> familyDeviceRows(
  RegistryView view, {
  String? selfName,
  FamilyDoc? common,
  Set<String> activePhones = const {},
}) async {
  final name = selfName?.trim();
  final inactiveWebs = {for (final web in view.inactiveWebs) web.deviceId};
  final rows = [
    for (final device in [
      for (final id in view.members) view.member(id)!,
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

/// Si en el servidor queda algún otro móvil con acceso a la lista (una
/// credencial sin revocar que no es la de este). Sin ninguno, este es el
/// último y «Dejar de sincronizar» puede borrar la lista entera.
Future<bool> othersHaveAccess({
  required SyncV2Transport transport,
  required SyncV2Local local,
}) async {
  final got = await transport.getList(_auth(local));
  if (got is! V2GetOk) return false;
  return got.snapshot.devices.any(
    (d) => !d.revoked && d.deviceId != local.identity.deviceId,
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
Future<void> leaveFamily({
  required SyncV2Transport transport,
  required SyncV2Local local,
  V2Snapshot? snapshot,
}) async {
  final auth = _auth(local);
  if ((snapshot?.minCommonFormat ?? await local.commonFormatFloor()) <
      kCommonEnvelopeV4Version) {
    await transport.revoke(auth, auth.deviceId);
  } else {
    for (var attempt = 0; ; attempt++) {
      if (snapshot == null) {
        final got = await transport.getList(auth);
        if (got is V2GetNotFound) throw const V2ListGoneException();
        if (got is! V2GetOk) {
          throw const SyncTransportException(SyncFailure.protocol, '304');
        }
        snapshot = got.snapshot;
      }
      var version = snapshot.version;
      try {
        for (final web in snapshot.devices) {
          if (web.role == 'web' &&
              !web.revoked &&
              web.approvedBy == auth.deviceId) {
            version = await transport.revoke(
              auth,
              web.deviceId,
              ifVersion: version,
            );
          }
        }
        await transport.revoke(auth, auth.deviceId, ifVersion: version);
        break;
      } on V2RevokeStaleException {
        if (attempt >= 2) rethrow;
        snapshot = null;
      }
    }
  }
  await retireDeviceNames(local, [auth.deviceId]);
}
