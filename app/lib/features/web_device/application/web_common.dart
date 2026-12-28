// La clave común por época en la web (ADR 0005, lote B5). La web es un
// dispositivo `kind: web` (ADR 0003): recibe candidatas por paquetes v4 y
// firma el común con su Ed25519, pero nunca crea candidatas, nunca reparte
// y nunca sella con una candidata cuyo reparto no esté hecho (B6 de la revisión de seguridad).
//
// Todo vive dentro de la caja cifrada (`vault.opened.data`), en la misma
// escritura atómica que el registro y la instantánea:
// - [kWebCommonKeysField]: el `CommonKeyState` (llavero, revisión y `kid`
//   del último común abierto o publicado, con la referencia `common`). Cada
//   candidata lleva su contexto de época, su audiencia y su procedencia.
// - [kWebCommonFloorField]: la marca irreversible del formato mínimo.
// - `snapshot.writerKey`: la clave Ed25519 con la que se verificó el común
//   guardado (formato 2), para reabrirlo sin la red.
// - [kWebSeenVersionField]: la versión más alta vista, aunque su común no se
//   haya podido abrir (el suelo contra la vuelta atrás).
// PIN, guarda y secreto de la caja no cambian al rotar la clave común: solo
// cambia el contenido.
library;

import 'dart:typed_data';

import '../../../core/sync/common_envelope_v4.dart';
import '../../../core/sync/device_keys.dart';
import '../../../core/sync/device_registry.dart';
import '../../../core/sync/envelope.dart';
import '../../../core/sync/family_candidate.dart';
import '../../../core/sync/family_doc.dart';
import '../../../core/sync/family_envelope.dart';
import '../../../core/sync/family_key_bundle.dart';
import '../../../core/sync/key_bundle.dart' show KeyBundleException;
import '../../../core/sync/access_policy.dart' show livePeopleOf;
import '../../../core/sync/wish_boundary.dart';
import '../../sync/application/common_v2.dart';
import '../../sync/application/common_v2_cutover.dart';
import '../../sync/data/sync_transport_v2.dart';
import '../data/vault_store.dart';
import 'vault_service.dart';

/// Installation acknowledgement committed with the encrypted identity.
const webPendingCheckpointField = 'pendingCheckpoint';

/// Identidad y personas anteriores del móvil que emparejó esta caja.
const kWebPairingPeopleField = 'pairingPeople';

Iterable<String> webPairingHistory(VaultJson data) {
  final people = data[kWebPairingPeopleField];
  final history = people is Map ? people['history'] : null;
  return history is List ? history.whereType<String>() : const [];
}

Future<void> acknowledgeWebCheckpoint(
  VaultService vault,
  SyncV2Transport transport, {
  void Function()? onRequest,
  void Function()? check,
}) async {
  final data = vault.opened.data;
  final inviteId = data[webPendingCheckpointField];
  if (inviteId is! String) return;
  onRequest?.call();
  await transport.releaseInviteCheckpoint(
    inviteId,
    credential: decodeBase64Url(data['credential'] as String),
  );
  check?.call();
  await vault.atomicUpdate((current, open) async {
    if (open.data[webPendingCheckpointField] != inviteId) {
      return (next: current, data: null);
    }
    return (
      next: current,
      data: {...open.data}..remove(webPendingCheckpointField),
    );
  }, check: check);
}

/// El estado de la clave común en la caja.
const String kWebCommonKeysField = 'commonKeys';

/// La marca irreversible del formato mínimo del común en la caja.
const String kWebCommonFloorField = 'commonFormatFloor';

/// El modo de clave de RG 4 (`0` = simple, `1` = por época) fijado por la
/// generación (ADR 0011).
const String kWebCommonModeField = 'commonMode';

/// Revisión monótona del común RG 4 en modo simple, guardada antes de sellar.
const String kWebCommonRevisionField = 'commonV4Revision';

/// La versión más alta del servidor que ha visto esta web.
const String kWebSeenVersionField = 'seenVersion';

/// La clave del escritor del común guardado, dentro de `snapshot`.
const String kWebWriterKeyField = 'writerKey';

/// Formatos de común que entiende esta versión (RG 1, RG 2 y RG 4; el 3 es de
/// archivos, nunca del común).
bool isSupportedCommonFormat(int format) =>
    format == kSimpleEnvelopeVersion ||
    format == kFamilyEnvelopeVersion ||
    format == kCommonEnvelopeV4Version;

/// Si [bytes] dicen ser un sobre común RG 4.
bool isCommonEnvelopeV4(Uint8List bytes) =>
    commonEnvelopeVersion(bytes) == kCommonEnvelopeV4Version;

/// La marca del formato mínimo de la caja: 1 si no la hay; una que no se
/// entiende cuenta como 2 (como en los móviles); una posterior se devuelve
/// tal cual (hay que actualizar).
int webCommonFloor(VaultJson data) {
  final v = data[kWebCommonFloorField];
  if (v == null) return 1;
  if (v is int && v >= 1) return v;
  return kCommonFormatLatest;
}

/// Modo de clave RG 4 esperado para la caja (ADR 0011). Se deriva de la marca
/// guardada o, antes del corte, del formato heredado (RG 1 -> modo simple,
/// RG 2 -> modo por época); jamás se fía del campo `m` recibido de la red.
CommonKeyMode webCommonMode(VaultJson data) {
  final raw = data[kWebCommonModeField];
  if (raw == CommonKeyMode.simple.wireValue) return CommonKeyMode.simple;
  if (raw == CommonKeyMode.epoch.wireValue) return CommonKeyMode.epoch;
  if (webCommonFloor(data) == kFamilyEnvelopeVersion) {
    return CommonKeyMode.epoch;
  }
  final snapshot = data['snapshot'];
  if (snapshot is Map && snapshot['common'] is String) {
    try {
      final bytes = decodeBase64Url(snapshot['common'] as String);
      if (isFamilyEnvelope(bytes)) return CommonKeyMode.epoch;
    } on FormatException {
      // Fall through to simple.
    }
  }
  return CommonKeyMode.simple;
}

/// Revisión monótona del común RG 4 en modo simple guardada en la caja.
int webCommonV4Revision(VaultJson data) {
  final v = data[kWebCommonRevisionField];
  return v is int && v >= 0 ? v : 0;
}

/// El estado de la clave común de la caja. Sin él y con la marca puesta para
/// formato 2 o RG 4 en modo por época, lanza [CommonStateException]: perder
/// las claves no se arregla empezando con un llavero vacío. Un estado dañado
/// lanza [FamilyKeyException].
CommonKeyState webCommonKeys(VaultJson data) {
  final raw = data[kWebCommonKeysField];
  if (raw == null) {
    final floor = webCommonFloor(data);
    final needsEpochKeys =
        floor == kFamilyEnvelopeVersion ||
        (floor == kCommonEnvelopeV4Version &&
            webCommonMode(data) == CommonKeyMode.epoch);
    if (needsEpochKeys) {
      throw const CommonStateException('falta el estado de la clave común');
    }
    return CommonKeyState();
  }
  return CommonKeyState.fromJson(raw);
}

/// Abre el común de la instantánea guardada en la caja.
/// - RG 4 modo simple: con `familyKey` y el modo fijado en la caja.
/// - RG 4 modo por época: con la candidata por `kid` y `writerKey`.
/// - Formato 2: con su candidata (por `kid`, referenciada como `common`) y
///   `writerKey`.
/// - Formato 1: solo si se guardó antes de la marca.
Future<FamilyDoc> openSavedCommon(
  VaultJson data, {
  required String listId,
  required String syncId,
}) async {
  final snapshot = data['snapshot'] as Map;
  final bytes = decodeBase64Url(snapshot['common'] as String);
  if (isCommonEnvelopeV4(bytes)) {
    final mode = webCommonMode(data);
    if (mode == CommonKeyMode.epoch) {
      final writerKey = decodeBase64Url(snapshot[kWebWriterKeyField] as String);
      final opened = await openCommonEnvelopeV4Epoch(
        bytes,
        expectedListId: listId,
        expectedSyncId: syncId,
        resolveWriter: (_, _) => writerKey,
        keyring: webCommonKeys(data).keyring,
        purpose: FamilyDocPurpose.sync,
      );
      return opened.doc;
    }
    final opened = await openCommonEnvelopeV4Simple(
      bytes,
      expectedListId: listId,
      expectedSyncId: syncId,
      familyKey: FamilyKey.fromBase64Url(data['familyKey'] as String),
      purpose: FamilyDocPurpose.sync,
    );
    return opened.doc;
  }
  if (isFamilyEnvelope(bytes)) {
    final writerKey = decodeBase64Url(snapshot[kWebWriterKeyField] as String);
    final opened = await openFamilyEnvelope(
      bytes,
      expectedListId: listId,
      expectedSyncId: syncId,
      resolveWriter: (_, _) => writerKey,
      keyring: webCommonKeys(data).keyring,
    );
    return opened.doc;
  }
  final plain = await open(
    bytes,
    key: FamilyKey.fromBase64Url(data['familyKey'] as String),
    expectedListId: listId,
  );
  return FamilyDoc.fromJson(plain.doc);
}

/// La candidata con la que la web puede sellar, o null (entonces la web no
/// publica y retiene sus cambios cifrados en la cola).
///
/// La web no crea candidatas ni reparte, así que solo vuelve a sellar con la
/// del común remoto que acaba de abrir ([remoteKid]) y solo si:
/// - está en su llavero y no es histórica ni comprometida;
/// - sella desde [view] (la vista de su raíz): misma lista y generación,
///   contexto actual y audiencia exactamente igual a los activos con su
///   ficha, la web incluida;
/// - su reparto está hecho: cada miembro de la audiencia que no es la web,
///   ni su creador, ni [writer] (quien selló el común remoto con ella) tiene
///   en [packages] un paquete que lo entrega ([webDeliveredPackage]).
Future<FamilyCandidate?> webSealingCandidate({
  required FamilyKeyring keyring,
  required String? remoteKid,
  required String? writer,
  required RegistryView view,
  required DeviceRegistry registry,
  required String syncId,
  required String me,
  required List<Map<String, Object?>> packages,
}) async {
  if (remoteKid == null) return null;
  final entry = keyring.entry(remoteKid);
  if (entry == null || !entry.usable) return null;
  final candidate = entry.candidate;
  final self = view.member(me);
  if (self == null ||
      candidate.audienceOf(me)?.recordDigest != self.recordDigest ||
      !candidate.sealableIn(view, syncId: syncId)) {
    return null;
  }
  for (final m in candidate.audience) {
    if (m.deviceId == me ||
        m.deviceId == candidate.creator ||
        m.deviceId == writer) {
      continue;
    }
    var delivered = false;
    for (final p in packages) {
      if (p['to'] == m.deviceId &&
          await webDeliveredPackage(p, candidate, m, view, registry)) {
        delivered = true;
        break;
      }
    }
    if (!delivered) return null;
  }
  return candidate;
}

/// Si el paquete v4 [raw] entrega [candidate] a [to] (revisión de seguridad,
/// B1). Es más estricto que [usefulFamilyPackage] (el de los móviles, que no
/// cambia):
/// - el emisor es un miembro activo **móvil** de [view], con `fr` igual a su
///   ficha actual o a una anterior del mismo id, del mismo tipo y con la
///   misma clave de firma; ni él ni el destinatario están revocados;
/// - el destinatario es [to] con su ficha (`to`, `tr`) y esa ficha está en
///   el registro;
/// - la cabecera es la de la candidata: `l`, `sid`, `e`, `ctx`, `kid`, `c`,
///   `cr`, `cs` y la audiencia, idénticos;
/// - y la firma del emisor vale con su clave y la de acuerdo del destino.
/// No se puede abrir (no es para la web): esto prueba que lo firmó un
/// miembro para esa candidata, no que se abra.
Future<bool> webDeliveredPackage(
  Map<String, Object?> raw,
  FamilyCandidate candidate,
  AudienceMember to,
  RegistryView view,
  DeviceRegistry registry,
) async {
  final FamilyKeyBundle bundle;
  try {
    bundle = FamilyKeyBundle.fromJson(raw);
  } on KeyBundleException {
    return false;
  }
  final sender = view.member(bundle.fromDevice);
  final senderRecord = registry.recordByDigest(bundle.senderRecord);
  final recipient = registry.recordByDigest(bundle.recipientRecord);
  if (sender == null ||
      sender.kind != DeviceKind.mobile ||
      senderRecord == null ||
      senderRecord.deviceId != bundle.fromDevice ||
      senderRecord.kind != DeviceKind.mobile ||
      (bundle.senderRecord != sender.recordDigest &&
          !constantTimeEquals(senderRecord.keys.signing, sender.signingKey)) ||
      reallyRevoked(view, bundle.fromDevice) ||
      reallyRevoked(view, bundle.toDevice) ||
      bundle.toDevice != to.deviceId ||
      bundle.recipientRecord != to.recordDigest ||
      recipient == null ||
      recipient.deviceId != to.deviceId) {
    return false;
  }
  final sameAudience =
      bundle.audience.length == candidate.audience.length &&
      [
        for (var i = 0; i < bundle.audience.length; i++)
          bundle.audience[i] == candidate.audience[i],
      ].every((same) => same);
  if (bundle.listId != candidate.listId ||
      bundle.syncId != candidate.syncId ||
      bundle.epochNumber != candidate.epochNumber ||
      bundle.epochContext != candidate.epochContext ||
      bundle.kid != candidate.kid ||
      bundle.creator != candidate.creator ||
      bundle.creatorRecord != candidate.creatorRecord ||
      !constantTimeEquals(
        bundle.creatorSignature,
        candidate.creatorSignature,
      ) ||
      !sameAudience) {
    return false;
  }
  return bundle.verifySender(
    senderSigningKey: senderRecord.keys.signing,
    recipientAgreementKey: recipient.keys.agreement,
  );
}

/// Si [bytes] dicen ser un sobre "RG" de un formato de común no soportado
/// (p. ej. 3, que es de archivos, o > 4).
bool laterCommonFormat(Uint8List bytes) {
  final version = commonEnvelopeVersion(bytes);
  return !isSupportedCommonFormat(version);
}

/// Ancla del móvil verificado por el QR, independiente de las raíces
/// cambiantes que sirven para verificar el común.
const String kWebPairingMobileField = 'pairingMobile';

/// Instala el móvil emparejador en todos los formatos y prepara la base
/// local del común para los formatos 2 y 4 (B7 y ADR 0011).
///
/// - Con [commonFormat] 1 conserva la instantánea del alta.
/// - Con 2 o 4 (modo por época): [commonKeys] tiene que traer en `lastKid` la
///   candidata del checkpoint; si no, [CommonStateException].
/// - Con 4 (modo simple): sella la base solo en local con `familyKey`.
/// - Un formato no soportado (p. ej. 3 o posterior a 4) lanza
///   [EnvelopeFormatException].
Future<VaultJson> webCommonInstall(
  VaultJson data, {
  required int commonFormat,
  required CommonKeyState? commonKeys,
  required FamilyDoc common,
  required DeviceKeys keys,
  required String deviceId,
  required DeviceRegistry registry,
  required RegistryAnchor root,
  required String syncId,
  CommonKeyMode? commonMode,
}) async {
  if (!isSupportedCommonFormat(commonFormat)) {
    throw const EnvelopeFormatException(
      'la familia usa un formato posterior del común: hay que actualizar',
    );
  }
  final installedData = <String, Object?>{
    ...data,
    kWebPairingMobileField: {
      'deviceId': root.deviceId,
      'signingKey': encodeBase64Url(root.signingKey),
    },
  };
  if (commonFormat == kSimpleEnvelopeVersion) return installedData;
  if (commonFormat == kCommonEnvelopeV4Version) {
    final mode = commonMode;
    if (mode == null || (mode == CommonKeyMode.simple && commonKeys != null)) {
      throw const CommonStateException('modo del checkpoint no válido');
    }
    final VaultJson installed;
    if (mode == CommonKeyMode.simple) {
      final bytes = await sealCommonEnvelopeV4Simple(
        doc: common,
        syncId: syncId,
        writer: deviceId,
        revision: 0,
        familyKey: FamilyKey.fromBase64Url(data['familyKey']! as String),
        purpose: FamilyDocPurpose.checkpoint,
      );
      installed = <String, Object?>{
        ...installedData,
        kWebCommonFloorField: kCommonEnvelopeV4Version,
        kWebCommonModeField: CommonKeyMode.simple.wireValue,
        kWebCommonRevisionField: 0,
        'snapshot': {
          ...(data['snapshot']! as Map).cast<String, Object?>(),
          'common': encodeBase64Url(bytes),
        },
      };
    } else {
      final lastKid = commonKeys?.lastKid;
      final entry = lastKid == null ? null : commonKeys!.keyring.entry(lastKid);
      if (entry == null) {
        throw const CommonStateException('falta la clave común del checkpoint');
      }
      final view = await registry.viewFor(
        me: root.deviceId,
        mySigningKey: root.signingKey,
        livePeople: livePeopleOf(common),
        rules: identityRulesForCommonFormat(commonFormat),
      );
      final writer = view.member(deviceId);
      if (writer == null) {
        throw const CommonStateException('la web no es miembro de la familia');
      }
      final bytes = await sealCommonEnvelopeV4Epoch(
        doc: common,
        candidate: entry.candidate,
        writer: writer,
        revision: commonKeys!.revision,
        signer: keys,
        purpose: FamilyDocPurpose.checkpoint,
      );
      final state = CommonKeyState(
        keyring: withCommonReferences(
          commonKeys.keyring,
          lastKid: lastKid,
          outbox: const [],
          retained: const [],
        ),
        revision: commonKeys.revision,
        lastKid: lastKid,
      );
      installed = <String, Object?>{
        ...installedData,
        kWebCommonKeysField: state.toJson(),
        kWebCommonFloorField: kCommonEnvelopeV4Version,
        kWebCommonModeField: CommonKeyMode.epoch.wireValue,
        'snapshot': {
          ...(data['snapshot']! as Map).cast<String, Object?>(),
          'common': encodeBase64Url(bytes),
          kWebWriterKeyField: encodeBase64Url(keys.publicKeys.signing),
        },
      };
    }
    try {
      await openSavedCommon(
        installed,
        listId: data['listId']! as String,
        syncId: syncId,
      );
    } on Exception {
      throw const CommonStateException('la base instalada no se puede abrir');
    }
    return installed;
  }
  final lastKid = commonKeys?.lastKid;
  final entry = lastKid == null ? null : commonKeys!.keyring.entry(lastKid);
  if (entry == null) {
    throw const CommonStateException('falta la clave común del checkpoint');
  }
  final view = await registry.viewFor(
    me: root.deviceId,
    mySigningKey: root.signingKey,
    livePeople: livePeopleOf(common),
    rules: identityRulesForCommonFormat(commonFormat),
  );
  final writer = view.member(deviceId);
  if (writer == null) {
    throw const CommonStateException('la web no es miembro de la familia');
  }
  final bytes = await sealFamilyEnvelope(
    doc: common,
    candidate: entry.candidate,
    writer: writer,
    revision: commonKeys!.revision,
    signer: keys,
  );
  final state = CommonKeyState(
    keyring: withCommonReferences(
      commonKeys.keyring,
      lastKid: lastKid,
      outbox: const [],
      retained: const [],
    ),
    revision: commonKeys.revision,
    lastKid: lastKid,
  );
  final installed = <String, Object?>{
    ...installedData,
    kWebCommonKeysField: state.toJson(),
    kWebCommonFloorField: kCommonFormatLatest,
    'snapshot': {
      ...(data['snapshot']! as Map).cast<String, Object?>(),
      'common': encodeBase64Url(bytes),
      kWebWriterKeyField: encodeBase64Url(keys.publicKeys.signing),
    },
  };
  try {
    await openSavedCommon(
      installed,
      listId: data['listId']! as String,
      syncId: syncId,
    );
  } on Exception {
    throw const CommonStateException('la base instalada no se puede abrir');
  }
  return installed;
}
