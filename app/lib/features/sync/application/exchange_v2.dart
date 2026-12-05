// Los ficheros `.gifthuddle` de intercambio tras el corte al formato 2 del
// común (ADR 0005, lote B6), sobre [SyncV2Local]. No depende de Flutter.
//
// - **Guardar:** el común de ahora sellado con la candidata sellable de
//   `kid` menor y firmado por este móvil, los paquetes v4 de esa candidata
//   para el resto de su audiencia y solo las fichas que hacen falta para
//   abrirlos (escritor, creador y audiencia) (`ExchangeFile`).
// - **Abrir** (tras la revisión de seguridad, A1-A3): el registro del fichero
//   **no se guarda nunca**. Decide la vista local de antes; las fichas del
//   fichero solo sirven en memoria para resolver resúmenes de ids que ya
//   están enlazados con la misma clave. Revocaciones y miembros nuevos solo
//   llegan por el servidor o al emparejar. Primero una sola verificación de
//   la firma del común; después, los paquetes de esa candidata; después, el
//   común. Todo eso fuera del hilo de la interfaz (`runTask`).
//   - Otra lista o generación: se rechaza.
//   - Un autor revocado (de verdad), una firma que no vale o basura: se
//     rechaza, sin guardar nada.
//   - Falta la clave, o el escritor (con firma comprobada) aún no es activo
//     en este móvil: se guarda el fichero entero aparte (retenido de
//     fichero) y cada sincronización lo vuelve a probar; nunca es un
//     documento vacío. Si no se puede autenticar al escritor: «sincroniza y
//     vuelve a abrirlo», sin guardar nada.
//   - Un fichero firmado antiguo (otra candidata) de un escritor que sigue
//     activo entra si este móvil tiene esa candidata o el fichero la trae.
// - Nada de aquí baja la marca del formato mínimo, toca el registro ni las
//   credenciales: un fichero (o una copia) antiguo no rebaja la familia ni
//   rehabilita a un revocado.
//
// Quien llama toma la cola de la familia (`V2FamilyLock`): aquí se escribe
// la clave común y los retenidos.
//
// API para la copia de recuperación (fase 3, lote 5): es otro formato. Puede
// reutilizar [CommonV2Cycle.sealForFile] y [CommonV2Cycle.receiveFile] para
// el común, pero lleva además el llavero, los contextos y la marca bajo el
// código de recuperación; al restaurar, [SyncV2Local.raiseCommonFormatFloor]
// solo sube y el registro solo se fusiona.
library;

import 'dart:typed_data';

import '../../../core/platform/task_runner.dart';
import '../../../core/sync/access_policy.dart'
    show effectivePolicy, livePeopleOf, publishedPolicy;
import '../../../core/sync/common_envelope_v4.dart' show CommonKeyMode;
import '../../../core/sync/device_registry.dart';
import '../../../core/sync/envelope.dart';
import '../../../core/sync/exchange_file.dart';
import '../../../core/sync/family_doc.dart';
import '../../../core/sync/family_envelope.dart' show kFamilyEnvelopeVersion;
import '../../../core/sync/model.dart' show Collections;
import '../../../core/sync/protected_doc.dart' show publicGiftsBlockedFor;
import '../../../core/sync/wish_boundary.dart';
import 'common_v2.dart';
import 'sync_v2_engine.dart' show SyncV2Local;

/// Un común de fichero abierto, aún sin fusionar.
class ExchangeOpened {
  /// Crea el resultado.
  const ExchangeOpened({required this.doc, required this.fromNode});

  /// El documento común del fichero.
  final FamilyDoc doc;

  /// El nodo para la fusión (el escritor, o el de este móvil si es suyo).
  final String fromNode;
}

/// Comprueba que el suelo de formato del común pertenezca al conjunto cerrado
/// `{1, 2, 4}` (ADR 0011). Lanza [EnvelopeFormatException] ante suelos no
/// soportados o posteriores.
int requireSupportedCommonFormatFloor(int floor) {
  if (floor == kSimpleEnvelopeVersion ||
      floor == kFamilyEnvelopeVersion ||
      floor == kCommonEnvelopeV4Version) {
    return floor;
  }
  throw const EnvelopeFormatException(
    'la familia usa un formato posterior: hay que actualizar la app',
  );
}

/// Si los regalos ordinarios vivos de [personId] en un documento RG 4 están
/// pendientes de traslado y deben excluirse de una copia ordinaria.
///
/// Sigue la misma regla que al guardar regalos RG 4: la política publicada
/// decide si existe y, sin ella, cualquier persona con dispositivo en el
/// registro verificado está protegida.
bool hidesGiftsInCommonV4(
  FamilyDoc doc,
  String personId, {
  RegistryView? view,
}) =>
    publishedPolicy(doc, personId)?.hideOwnGifts ??
    (view != null && view.devicePeople.contains(personId));

/// Resuelve si una generación con suelo [floor] y modo autenticado y
/// persistido [keyMode] usa intercambio por época (`RX`) o copias simples
/// (`RG 3`). En RG 4 exige conocer el modo persistido: si se desconoce
/// (`null`), bloquea el intercambio con [ExchangeNotReadyException].
bool usesEpochExchangeForMode({
  required int floor,
  required CommonKeyMode? keyMode,
}) {
  final supported = requireSupportedCommonFormatFloor(floor);
  if (supported == kFamilyEnvelopeVersion) return true;
  if (supported == kSimpleEnvelopeVersion) return false;
  return switch (keyMode) {
    CommonKeyMode.epoch => true,
    CommonKeyMode.simple => false,
    null => throw const ExchangeNotReadyException(
      'el modo de clave de esta generación aún no está verificado: hay que '
      'sincronizar',
    ),
  };
}

/// Si [local] usa clave común por época (RG 2 o RG 4 en modo 1) y, por tanto,
/// intercambia ficheros firmados RX en vez de copias RG 3. Valida antes el
/// suelo de formato del común y exige el modo persistido en RG 4.
Future<bool> usesEpochExchangeFor(SyncV2Local local) async {
  final floor = requireSupportedCommonFormatFloor(
    await local.commonFormatFloor(),
  );
  return usesEpochExchangeForMode(
    floor: floor,
    keyMode: floor == kCommonEnvelopeV4Version
        ? await local.commonKeyMode()
        : null,
  );
}

FamilyDoc _policyDocForImport(FamilyDoc localDoc, FamilyDoc remote) {
  final incoming = FamilyDoc(
    listId: remote.listId,
    collections: {
      Collections.recipients: ?remote.collections[Collections.recipients],
      Collections.policies: ?remote.collections[Collections.policies],
    },
  );
  return localDoc.merge(incoming);
}

bool _hidesGiftsInCommonV4Import({
  required FamilyDoc localDoc,
  required FamilyDoc policyDoc,
  required String personId,
  RegistryView? view,
}) {
  final local = publishedPolicy(localDoc, personId);
  final merged = publishedPolicy(policyDoc, personId);
  final effective = switch ((local, merged)) {
    (final l?, final m?) => l.max(m),
    (final l?, null) => l,
    (null, final m?) => m,
    (null, null) => null,
  };
  if (effective != null) return effective.hideOwnGifts;
  return view != null && view.devicePeople.contains(personId);
}

Set<String> _incomingPendingGiftTransfers({
  required FamilyDoc localDoc,
  required FamilyDoc remote,
  required bool Function(String personId) hidesGifts,
}) {
  final pending = pendingGiftTransfersFor(remote, hidesGifts);
  final gifts = remote.collections[Collections.gifts];
  if (gifts == null) return pending;
  for (final entry in gifts.entries) {
    final record = entry.value;
    if (record.isDeleted) continue;
    final id = entry.key;
    if (localDoc.record(Collections.surprises, id) != null) {
      pending.add(id);
      continue;
    }
    if (record['recipientId'] == null) {
      final localPerson = localDoc.record(
        Collections.gifts,
        id,
      )?['recipientId'];
      if (localPerson is String && hidesGifts(localPerson)) {
        pending.add(id);
      }
    }
  }
  return pending;
}

/// Sanea un documento entrante de copia o intercambio (`FamilyDocPurpose.exchange`)
/// bajo el cerrojo de la familia, calculando los regalos pendientes de traslado
/// sobre los regalos entrantes con la política efectiva de [local].
Future<FamilyDoc> sanitizeExchangeDocFor(
  SyncV2Local local,
  FamilyDoc remote, {
  int? floor,
  DeviceRegistry? registry,
}) async {
  final localDoc = await local.common();
  final resolvedFloor = requireSupportedCommonFormatFloor(
    floor ?? await local.commonFormatFloor(),
  );
  final policyDoc = _policyDocForImport(localDoc, remote);
  final view = await (registry ?? await local.registry()).viewFor(
    rules: identityRulesForCommonFormat(resolvedFloor),
    me: local.identity.deviceId,
    mySigningKey: local.keys.publicKeys.signing,
    livePeople: livePeopleOf(policyDoc),
  );
  final Set<String> pending;
  if (resolvedFloor == kCommonEnvelopeV4Version) {
    pending = _incomingPendingGiftTransfers(
      localDoc: localDoc,
      remote: remote,
      hidesGifts: (person) => _hidesGiftsInCommonV4Import(
        localDoc: localDoc,
        policyDoc: policyDoc,
        personId: person,
        view: view,
      ),
    );
  } else {
    final slots = await local.slots();
    final keyring = await local.readKeyring();
    pending = _incomingPendingGiftTransfers(
      localDoc: localDoc,
      remote: remote,
      hidesGifts: (person) => publicGiftsBlockedFor(
        common: policyDoc,
        slots: slots,
        keyring: keyring,
        view: view,
        personId: person,
      ),
    );
  }
  return remote.commonBoundary(
    format: resolvedFloor == kCommonEnvelopeV4Version
        ? kCommonEnvelopeV4Version
        : resolvedFloor == kFamilyEnvelopeVersion
        ? kFamilyEnvelopeVersion
        : kFileEnvelopeVersion,
    purpose: FamilyDocPurpose.exchange,
    pendingGiftTransfers: pending,
  );
}

/// Sanea un documento entrante de copia simple en una familia sin sincronización
/// v2 (sin registro ni slots locales), calculando los traslados pendientes con
/// la política efectiva de [localDoc] y [remote].
FamilyDoc sanitizeSimpleExchangeDoc({
  required FamilyDoc localDoc,
  required FamilyDoc remote,
  required int floor,
}) {
  final resolvedFloor = requireSupportedCommonFormatFloor(floor);
  final policyDoc = _policyDocForImport(localDoc, remote);
  final pending = _incomingPendingGiftTransfers(
    localDoc: localDoc,
    remote: remote,
    hidesGifts: (person) => resolvedFloor == kCommonEnvelopeV4Version
        ? _hidesGiftsInCommonV4Import(
            localDoc: localDoc,
            policyDoc: policyDoc,
            personId: person,
          )
        : effectivePolicy(published: publishedPolicy(policyDoc, person))
              .hideOwnGifts,
  );
  return remote.commonBoundary(
    format: resolvedFloor == kCommonEnvelopeV4Version
        ? kCommonEnvelopeV4Version
        : kFileEnvelopeVersion,
    purpose: FamilyDocPurpose.exchange,
    pendingGiftTransfers: pending,
  );
}

/// Proyección de copia (`FamilyDocPurpose.exchange`) a partir del documento
/// íntegro local y los regalos vivos pendientes de traslado.
///
/// En RG 4 parte siempre del documento íntegro y aplica la frontera de
/// intercambio (excluye todas las sorpresas, planes, lápidas privadas y
/// regalos ordinarios pendientes de traslado, conservando los deseos visibles).
/// En RG 1/2 consulta la política autenticada de los slots.
Future<(FamilyDoc, Set<String>)> exchangeSourceFor(
  SyncV2Local local, {
  DeviceRegistry? registry,
}) async {
  final common = await local.common();
  final floor = requireSupportedCommonFormatFloor(
    await local.commonFormatFloor(),
  );
  final view = await (registry ?? await local.registry()).viewFor(
    rules: identityRulesForCommonFormat(floor),
    me: local.identity.deviceId,
    mySigningKey: local.keys.publicKeys.signing,
    livePeople: livePeopleOf(common),
  );
  final Set<String> pending;
  if (floor == kCommonEnvelopeV4Version) {
    pending = pendingGiftTransfersFor(
      common,
      (person) => hidesGiftsInCommonV4(common, person, view: view),
    );
  } else {
    final slots = await local.slots();
    final keyring = await local.readKeyring();
    pending = pendingGiftTransfersFor(
      common,
      (person) => publicGiftsBlockedFor(
        common: common,
        slots: slots,
        keyring: keyring,
        view: view,
        personId: person,
      ),
    );
  }
  final projected = common.commonBoundary(
    format: floor == kCommonEnvelopeV4Version
        ? kCommonEnvelopeV4Version
        : floor == kFamilyEnvelopeVersion
        ? kFamilyEnvelopeVersion
        : kFileEnvelopeVersion,
    purpose: FamilyDocPurpose.exchange,
    pendingGiftTransfers: pending,
  );
  return (projected, pending);
}

/// Guardar y abrir ficheros `.gifthuddle` / `.regalos` de intercambio RX en
/// modo por época (RG 2 o RG 4 en modo 1).
class ExchangeV2 {
  /// Crea el intercambio sobre [local]. [run] ejecuta lo criptográfico fuera
  /// del hilo de la interfaz (por defecto `runTask`).
  ExchangeV2(this.local, {CommonTaskRunner? run}) : _run = run ?? runTask;

  /// Lo local.
  final SyncV2Local local;

  final CommonTaskRunner _run;

  Future<void> _requireCut() async {
    final floor = requireSupportedCommonFormatFloor(
      await local.commonFormatFloor(),
    );
    final epoch = usesEpochExchangeForMode(
      floor: floor,
      keyMode: floor == kCommonEnvelopeV4Version
          ? await local.commonKeyMode()
          : null,
    );
    if (!epoch) {
      throw const ExchangeNotReadyException(
        'este móvil aún no ha pasado al formato nuevo: hay que sincronizar',
      );
    }
  }

  Future<RegistryView> _viewOf(DeviceRegistry registry) async =>
      registry.viewFor(
        rules: identityRulesForCommonFormat(await local.commonFormatFloor()),
        me: local.identity.deviceId,
        mySigningKey: local.keys.publicKeys.signing,
        livePeople: livePeopleOf(await local.common()),
        retiredWebCredentials: (await local.readState()).revokedWebCredentials,
      );

  /// El fichero con lo de este móvil. Lanza [ExchangeNotAllowedException] si
  /// este móvil no puede repartir la clave común (pendiente o revocado),
  /// [ExchangeNotReadyException] sin la marca del formato 2 y
  /// [EnvelopeTooLargeException] si no cabe.
  Future<Uint8List> export() async {
    await _requireCut();
    final registry = await local.registry();
    final view = await _viewOf(registry);
    final (common, pendingGiftTransfers) = await exchangeSourceFor(
      local,
      registry: registry,
    );
    final sealed = await CommonV2Cycle(local).sealForFile(
      common: common,
      pendingGiftTransfers: pendingGiftTransfers,
      view: view,
      run: _run,
    );
    return ExchangeFile(
      listId: local.identity.listId,
      syncId: local.identity.syncId,
      records: [
        for (final digest in sealed.recordDigests.toList()..sort())
          ?registry.recordByDigest(digest)?.toJson(),
      ],
      packages: sealed.packages,
      common: sealed.common,
    ).encode();
  }

  /// Abre [bytes] con la vista local: verifica el común, abre su paquete y
  /// lo descifra. Deja guardado solo lo que se haya aprendido de la clave
  /// común (o el fichero, si espera); el registro local no cambia. El
  /// documento lo fusiona quien llama.
  ///
  /// Lanza [EnvelopeWrongListException] si es de otra lista,
  /// [ExchangeGenerationException] si es de otra generación,
  /// [ExchangeRevokedWriterException] si lo escribió un revocado,
  /// [ExchangeMissingKeyException] si falta la clave o el escritor no está
  /// confirmado aquí (`kept`: el fichero queda guardado),
  /// [EnvelopeAuthException] si la firma o el cifrado no valen,
  /// [ExchangeNotReadyException] sin la marca del formato 2 y
  /// [EnvelopeFormatException] o [EnvelopeTooLargeException] si no es un
  /// fichero válido.
  Future<ExchangeOpened> receive(
    Uint8List bytes, {
    required int nowMillis,
  }) async {
    await _requireCut();
    final file = ExchangeFile.parse(bytes);
    if (file.listId != local.identity.listId) {
      throw const EnvelopeWrongListException('el fichero es de otra lista');
    }
    if (file.syncId != local.identity.syncId) {
      throw const ExchangeGenerationException(
        'el fichero es de otra generación de la lista',
      );
    }
    final registry = await local.registry();
    final view = await _viewOf(registry);
    if (view.revokedByOthers) {
      throw const ExchangeNotAllowedException(
        'este móvil ya no es de la familia',
      );
    }
    final got = await CommonV2Cycle(local).receiveFile(
      bytes: bytes,
      file: file,
      registry: registry,
      view: view,
      nowMillis: nowMillis,
      run: _run,
    );
    switch (got.status) {
      case RemoteCommonStatus.opened:
        final writer = got.writer!;
        return ExchangeOpened(
          doc: got.doc!,
          fromNode: writer == view.me ? local.node : writer,
        );
      case RemoteCommonStatus.revokedWriter:
        throw const ExchangeRevokedWriterException(
          'lo ha escrito un móvil que ya no es de la familia',
        );
      case RemoteCommonStatus.missingKey:
        throw ExchangeMissingKeyException(
          got.retained
              ? 'falta la clave del fichero: se ha guardado para más tarde'
              : 'falta la clave del fichero: hay que sincronizar y volver a '
                    'abrirlo',
          kept: got.retained,
        );
      case RemoteCommonStatus.unknownWriter when got.writer != null:
        // Firma comprobada de un móvil que aquí no es activo todavía.
        throw ExchangeMissingKeyException(
          got.retained
              ? 'el escritor aún no está confirmado aquí: se ha guardado'
              : 'el escritor aún no está confirmado aquí: hay que '
                    'sincronizar y volver a abrirlo',
          kept: got.retained,
        );
      case RemoteCommonStatus.unknownWriter:
        // Nadie que este móvil conozca: puede ser un miembro nuevo que aún
        // no ha visto. No se guarda nada.
        throw const ExchangeMissingKeyException(
          'escritor desconocido: hay que sincronizar y volver a abrirlo',
          kept: false,
        );
      case _:
        throw const EnvelopeAuthException('firma o cifrado no válidos');
    }
  }
}
