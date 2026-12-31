/// Códec del documento común íntegro, RG 4 (ADR 0011). Dart puro.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'access_policy.dart' show KeyScope;
import '../platform/task_runner.dart';
import 'device_keys.dart';
import 'device_registry.dart' show KnownDevice;
import 'envelope.dart';
import 'family_candidate.dart';
import 'family_doc.dart';
import 'family_envelope.dart';
import 'hkdf.dart';
import 'wish_boundary.dart';

const _prefixLength = 5;
const _nonceLength = 12;
const _tagLength = 16;
const _signatureLength = 64;
const _simpleDomain = 'gift-huddle-common-v4-simple';
const _epochDomain = 'gift-huddle-common-v4-epoch';
final _epochPrefix = [...utf8.encode(_epochDomain), 0];
final _aes = AesGcm.with256bits();

/// Modo de clave fijado por la generación.
enum CommonKeyMode {
  simple(0),
  epoch(1);

  const CommonKeyMode(this.wireValue);

  /// Valor de `m` en la cabecera y en el protocolo de sincronización.
  final int wireValue;
}

/// Cabecera de RG 4. Solo el resultado de abrir el sobre está autenticado.
final class CommonEnvelopeV4Header {
  CommonEnvelopeV4Header._({
    required this.listId,
    required this.syncId,
    required this.writer,
    required this.revision,
    this.epoch,
  }) {
    if (!kSyncIdPattern.hasMatch(listId) ||
        !kV2SyncIdPattern.hasMatch(syncId) ||
        !kSyncIdPattern.hasMatch(writer) ||
        !isJsonInt(revision, max: kMaxFamilyRevision)) {
      throw const EnvelopeFormatException('cabecera no válida');
    }
  }

  final String listId;
  final String syncId;
  final String writer;
  final int revision;
  final FamilyEnvelopeHeader? epoch;

  int get version => kCommonEnvelopeV4Version;
  CommonKeyMode get mode =>
      epoch == null ? CommonKeyMode.simple : CommonKeyMode.epoch;

  List<int> _bytes() => canonicalHeaderBytes({
    ...?epoch?.toJson(),
    'l': listId,
    'm': mode.wireValue,
    'r': revision,
    's': KeyScope.family,
    'sid': syncId,
    'v': version,
    'w': writer,
  });
}

/// Documento íntegro y cabecera autenticada. En modo por época incluye la
/// candidata exacta que abrió el sobre.
final class OpenedCommonEnvelopeV4 {
  const OpenedCommonEnvelopeV4._(this.header, this.doc, this.candidate);

  final CommonEnvelopeV4Header header;
  final FamilyDoc doc;
  final FamilyCandidate? candidate;
}

Future<SecretKey> _simpleKey(FamilyKey key) => hkdfSha256(
  secretKey: SecretKey(key.bytes),
  nonce: const [],
  info: utf8.encode(_simpleDomain),
);

Future<SecretKey> _epochKey(FamilyCandidate candidate) => hkdfSha256(
  secretKey: SecretKey(candidate.secret),
  nonce: const [],
  info: [..._epochPrefix, ...ascii.encode(candidate.kid)],
);

/// Sella RG 4 (modo 0) para sincronización, checkpoint o restauración.
Future<Uint8List> sealCommonEnvelopeV4Simple({
  required FamilyDoc doc,
  required String syncId,
  required String writer,
  required int revision,
  required FamilyKey familyKey,
  required FamilyDocPurpose purpose,
}) => _sealInWorker(
  doc: doc,
  purpose: purpose,
  header: CommonEnvelopeV4Header._(
    listId: doc.listId,
    syncId: syncId,
    writer: writer,
    revision: revision,
  ),
  familyKey: familyKey,
);

/// Sella RG 4 (modo 1) con la candidata de la generación y la firma de la
/// ficha [writer], que debe pertenecer a la audiencia de la candidata.
Future<Uint8List> sealCommonEnvelopeV4Epoch({
  required FamilyDoc doc,
  required FamilyCandidate candidate,
  required KnownDevice writer,
  required int revision,
  required DeviceKeys signer,
  required FamilyDocPurpose purpose,
}) async {
  if (doc.listId != candidate.listId) {
    throw const EnvelopeWrongListException('el documento es de otra lista');
  }
  if (!constantTimeEquals(signer.publicKeys.signing, writer.signingKey) ||
      candidate.audienceOf(writer.deviceId)?.recordDigest !=
          writer.recordDigest) {
    throw const EnvelopeFormatException(
      'ficha o firmante fuera de la audiencia',
    );
  }
  final epoch = FamilyEnvelopeHeader(
    listId: candidate.listId,
    syncId: candidate.syncId,
    epochNumber: candidate.epochNumber,
    epochContext: candidate.epochContext,
    kid: candidate.kid,
    writer: writer.deviceId,
    writerRecord: writer.recordDigest,
    revision: revision,
  );
  return _sealInWorker(
    doc: doc,
    purpose: purpose,
    header: CommonEnvelopeV4Header._(
      listId: epoch.listId,
      syncId: epoch.syncId,
      writer: epoch.writer,
      revision: epoch.revision,
      epoch: epoch,
    ),
    candidate: candidate,
    signer: signer,
  );
}

Future<Uint8List> _sealInWorker({
  required FamilyDoc doc,
  required FamilyDocPurpose purpose,
  required CommonEnvelopeV4Header header,
  FamilyKey? familyKey,
  FamilyCandidate? candidate,
  DeviceKeys? signer,
}) => runTask(
  taskWith(
    (doc, purpose, header, familyKey, candidate, signer),
    (input) => _seal(
      doc: input.$1,
      purpose: input.$2,
      header: input.$3,
      deriveKey: () =>
          input.$5 == null ? _simpleKey(input.$4!) : _epochKey(input.$5!),
      signer: input.$6,
    ),
  ),
);

Future<Uint8List> _seal({
  required FamilyDoc doc,
  required FamilyDocPurpose purpose,
  required CommonEnvelopeV4Header header,
  required Future<SecretKey> Function() deriveKey,
  DeviceKeys? signer,
}) async {
  _requireFullPurpose(purpose);
  final headerBytes = header._bytes();
  if (headerBytes.length > kMaxFamilyHeaderBytes) {
    throw const EnvelopeFormatException('cabecera demasiado larga');
  }
  final body = await encodeFamilyDocBody(
    doc.commonBoundary(format: kCommonEnvelopeV4Version, purpose: purpose),
  );
  final signatureLength = signer == null ? 0 : _signatureLength;
  if (_prefixLength +
          headerBytes.length +
          _nonceLength +
          body.length +
          _tagLength +
          signatureLength >
      kMaxEnvelopeBytes) {
    throw const EnvelopeTooLargeException('sobre demasiado grande');
  }
  final aad = Uint8List.fromList([
    0x52,
    0x47,
    kCommonEnvelopeV4Version,
    headerBytes.length >> 8,
    headerBytes.length & 0xFF,
    ...headerBytes,
  ]);
  final nonce = secureRandomBytes(_nonceLength);
  final box = await _aes.encrypt(
    body,
    secretKey: await deriveKey(),
    nonce: nonce,
    aad: aad,
  );
  final unsigned = BytesBuilder(copy: false)
    ..add(aad)
    ..add(nonce)
    ..add(box.cipherText)
    ..add(box.mac.bytes);
  if (signer != null) {
    unsigned.add(await signer.sign(_signedMessage(unsigned.toBytes())));
  }
  return unsigned.takeBytes();
}

Uint8List _signedMessage(Uint8List unsigned) =>
    (BytesBuilder(copy: false)
          ..add(_epochPrefix)
          ..add(unsigned))
        .toBytes();

void _requireFullPurpose(FamilyDocPurpose purpose) {
  if (purpose.isPublic) {
    throw const EnvelopeFormatException('RG 4 solo admite el común íntegro');
  }
}

({CommonEnvelopeV4Header header, int aadEnd, int signatureStart}) _parse(
  Uint8List bytes,
  CommonKeyMode expectedMode,
) {
  if (commonEnvelopeVersion(bytes) != kCommonEnvelopeV4Version) {
    throw const EnvelopeFormatException('el sobre no es RG 4');
  }
  final length = (bytes[3] << 8) | bytes[4];
  if (length > kMaxFamilyHeaderBytes) {
    throw const EnvelopeFormatException('cabecera demasiado larga');
  }
  final aadEnd = _prefixLength + length;
  final signatureStart =
      bytes.length -
      (expectedMode == CommonKeyMode.epoch ? _signatureLength : 0);
  if (length == 0 || signatureStart < aadEnd + _nonceLength + _tagLength) {
    throw const EnvelopeFormatException('sobre truncado');
  }
  final headerBytes = Uint8List.sublistView(bytes, _prefixLength, aadEnd);
  final Object? raw;
  try {
    raw = jsonDecode(utf8.decode(headerBytes));
  } on FormatException {
    throw const EnvelopeFormatException('cabecera dañada');
  }
  if (raw is! Map ||
      raw['v'] != kCommonEnvelopeV4Version ||
      raw['s'] != KeyScope.family ||
      raw['l'] is! String ||
      raw['sid'] is! String ||
      raw['w'] is! String ||
      !isJsonInt(raw['r'], max: kMaxFamilyRevision)) {
    throw const EnvelopeFormatException('cabecera no válida');
  }
  // El modo se fija desde fuera del sobre. La cabecera recibida jamás elige
  // la clave, la longitud de firma ni si se exige verificarla.
  if (raw['m'] != expectedMode.wireValue) {
    throw const EnvelopeFormatException('modo de clave inesperado');
  }
  final listId = raw['l'] as String;
  final syncId = raw['sid'] as String;
  final writer = raw['w'] as String;
  final revision = raw['r'] as int;
  FamilyEnvelopeHeader? epoch;
  if (expectedMode == CommonKeyMode.epoch) {
    if (!isJsonInt(raw['e'], min: 1, max: 0xFFFFFFFF) ||
        raw['ctx'] is! String ||
        raw['kid'] is! String ||
        raw['wr'] is! String) {
      throw const EnvelopeFormatException('cabecera de época no válida');
    }
    epoch = FamilyEnvelopeHeader(
      listId: listId,
      syncId: syncId,
      writer: writer,
      revision: revision,
      epochNumber: raw['e'] as int,
      epochContext: raw['ctx'] as String,
      kid: raw['kid'] as String,
      writerRecord: raw['wr'] as String,
    );
  }
  final header = CommonEnvelopeV4Header._(
    listId: listId,
    syncId: syncId,
    writer: writer,
    revision: revision,
    epoch: epoch,
  );
  // La comparación canónica exige también el conjunto exacto de claves.
  if (!constantTimeEquals(header._bytes(), headerBytes)) {
    throw const EnvelopeFormatException('cabecera no canónica');
  }
  return (header: header, aadEnd: aadEnd, signatureStart: signatureStart);
}

/// Lee la cabecera sin autenticarla. Sirve para localizar paquetes del
/// `kid` en la generación; para instalar el documento hay que abrirlo.
CommonEnvelopeV4Header peekCommonEnvelopeV4(
  Uint8List bytes, {
  required CommonKeyMode expectedMode,
}) => _parse(bytes, expectedMode).header;

/// Abre exclusivamente RG 4 en modo 0. [expectedWriter] y [expectedRevision]
/// permiten contrastar metadatos de un checkpoint o publicación.
Future<OpenedCommonEnvelopeV4> openCommonEnvelopeV4Simple(
  Uint8List bytes, {
  required String expectedListId,
  required String expectedSyncId,
  required FamilyKey familyKey,
  required FamilyDocPurpose purpose,
  String? expectedWriter,
  int? expectedRevision,
}) => runTask(
  taskWith(
    (
      bytes,
      expectedListId,
      expectedSyncId,
      purpose,
      expectedWriter,
      expectedRevision,
      familyKey,
    ),
    (input) => _open(
      input.$1,
      mode: CommonKeyMode.simple,
      expectedListId: input.$2,
      expectedSyncId: input.$3,
      purpose: input.$4,
      expectedWriter: input.$5,
      expectedRevision: input.$6,
      simpleKey: input.$7,
    ),
  ),
);

/// Abre exclusivamente RG 4 en modo 1. Verifica la firma con la ficha
/// enlazada resuelta por [resolveWriter] y su pertenencia a la audiencia.
/// Si falta la candidata exacta lanza [EnvelopeMissingKeyException].
Future<OpenedCommonEnvelopeV4> openCommonEnvelopeV4Epoch(
  Uint8List bytes, {
  required String expectedListId,
  required String expectedSyncId,
  required FamilyWriterResolver resolveWriter,
  required FamilyKeyring keyring,
  required FamilyDocPurpose purpose,
  String? expectedWriter,
  int? expectedRevision,
}) => _open(
  bytes,
  mode: CommonKeyMode.epoch,
  expectedListId: expectedListId,
  expectedSyncId: expectedSyncId,
  purpose: purpose,
  expectedWriter: expectedWriter,
  expectedRevision: expectedRevision,
  resolveWriter: resolveWriter,
  keyring: keyring,
);

Future<OpenedCommonEnvelopeV4> _open(
  Uint8List input, {
  required CommonKeyMode mode,
  required String expectedListId,
  required String expectedSyncId,
  required FamilyDocPurpose purpose,
  required String? expectedWriter,
  required int? expectedRevision,
  FamilyKey? simpleKey,
  FamilyWriterResolver? resolveWriter,
  FamilyKeyring? keyring,
}) async {
  _requireFullPurpose(purpose);
  final parsed = _parse(input, mode);
  // Firma y GCM verifican los mismos bytes aunque el llamador reutilice
  // su búfer mientras esperamos al resolvedor o al proveedor criptográfico.
  final bytes = Uint8List.fromList(input);
  final header = parsed.header;
  if (header.listId != expectedListId || header.syncId != expectedSyncId) {
    throw const EnvelopeWrongListException(
      'el sobre es de otra lista o generación',
    );
  }
  final epoch = header.epoch;
  final SecretKey key;
  final FamilyCandidate? candidate;
  if (epoch == null) {
    key = await _simpleKey(simpleKey!);
    candidate = null;
  } else {
    final signingKey = await resolveWriter!(epoch.writer, epoch.writerRecord);
    if (signingKey == null) {
      throw const EnvelopeUnknownWriterException('escritor no reconocido');
    }
    final ok = await verifyDeviceSignature(
      message: _signedMessage(
        Uint8List.sublistView(bytes, 0, parsed.signatureStart),
      ),
      signature: Uint8List.sublistView(bytes, parsed.signatureStart),
      signingPublicKey: signingKey,
    );
    if (!ok) throw const EnvelopeAuthException('firma no válida');
    candidate = epoch.resolveCandidate(keyring!);
    key = await _epochKey(candidate);
  }
  final nonceEnd = parsed.aadEnd + _nonceLength;
  final tagStart = parsed.signatureStart - _tagLength;
  final List<int> body;
  try {
    body = await _aes.decrypt(
      SecretBox(
        Uint8List.sublistView(bytes, nonceEnd, tagStart),
        nonce: Uint8List.sublistView(bytes, parsed.aadEnd, nonceEnd),
        mac: Mac(Uint8List.sublistView(bytes, tagStart, parsed.signatureStart)),
      ),
      secretKey: key,
      aad: Uint8List.sublistView(bytes, 0, parsed.aadEnd),
    );
  } on SecretBoxAuthenticationError {
    throw const EnvelopeAuthException('clave equivocada o sobre manipulado');
  }
  if ((expectedWriter != null && header.writer != expectedWriter) ||
      (expectedRevision != null && header.revision != expectedRevision)) {
    throw const EnvelopeAuthException('escritor o revisión inesperados');
  }
  final doc = decodeFamilyDocBody(body, expectedListId: header.listId)
      .commonBoundary(
        format: kCommonEnvelopeV4Version,
        purpose: purpose,
        // Sync compares the received version with its repair before publishing.
        repairDerivedRecords: purpose != FamilyDocPurpose.sync,
      );
  return OpenedCommonEnvelopeV4._(header, doc, candidate);
}
