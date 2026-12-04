// Claves propias de cada móvil. Dart puro (sin Flutter).
// Decisión: docs/adr/0004-yo-sorpresas-revocar.md (fase 1).
//
// Cada móvil genera, y nunca comparte en claro:
// - un par X25519 persistente para recibir paquetes de claves (ECDH);
// - un par Ed25519 para firmar lo que publica (slots de sorpresas, paquetes);
// - una credencial de servicio aleatoria de 32 bytes, independiente de la
//   `familyKey`, que el Worker usará en la fase 2 (guardará su SHA-256).
//
// Formato guardado (JSON, en el almacén seguro del sistema):
//   {"v":1,"x":<semilla X25519>,"e":<semilla Ed25519>,"c":<credencial>}
// todo en base64url sin relleno. Las claves públicas se recalculan al leer.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart' show DartSha256;
import 'package:meta/meta.dart';

import '../platform/task_runner.dart';
import 'envelope.dart' show decodeBase64Url, encodeBase64Url;

/// Versión del formato guardado de [DeviceKeys].
const int kDeviceKeysVersion = 1;

const _seedLength = 32;
const _publicLength = 32;
const _signatureLength = 64;
const _credentialLength = 32;

/// Patrón de los identificadores (lista, móvil, persona) que viajan en las
/// cabeceras: los mismos caracteres que el `listId` de los sobres v1.
final RegExp kSyncIdPattern = RegExp(r'^[A-Za-z0-9_-]{1,128}$');

/// Una clave o una firma que no vale (formato roto, clave de orden bajo,
/// firma que no corresponde).
class DeviceKeyException implements Exception {
  /// Crea el error.
  const DeviceKeyException(this.message);

  /// Qué pasó (sin claves).
  final String message;

  @override
  String toString() => 'DeviceKeyException: $message';
}

/// La comprobación de firmas no está disponible. Conserva los datos y
/// reintenta la operación cuando se recupere el verificador.
class SignatureVerifierUnavailable implements Exception {
  const SignatureVerifierUnavailable();

  @override
  String toString() => 'SignatureVerifierUnavailable';
}

/// `n` bytes aleatorios de un generador criptográfico.
Uint8List secureRandomBytes(int n) {
  final rnd = Random.secure();
  return Uint8List.fromList(List<int>.generate(n, (_) => rnd.nextInt(256)));
}

/// Compara dos listas de bytes en tiempo constante respecto al contenido.
bool constantTimeEquals(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

// Lo que este móvil sabe de los demás (`KnownDevice`) sale solo del registro
// firmado de móviles: device_registry.dart.

/// Las claves públicas de un móvil: lo que conocen los demás.
class DevicePublicKeys {
  /// Crea el par de claves públicas. Lanza [DeviceKeyException] si alguna no
  /// tiene 32 bytes.
  DevicePublicKeys({required List<int> agreement, required List<int> signing})
    : agreement = Uint8List.fromList(agreement),
      signing = Uint8List.fromList(signing) {
    if (this.agreement.length != _publicLength ||
        this.signing.length != _publicLength) {
      throw const DeviceKeyException('clave pública no válida');
    }
  }

  /// Lee las claves de [toJson]. Lanza [DeviceKeyException] si no valen.
  factory DevicePublicKeys.fromJson(Map<String, Object?> json) {
    final x = json['x'];
    final e = json['e'];
    if (x is! String || e is! String) {
      throw const DeviceKeyException('claves públicas no válidas');
    }
    try {
      return DevicePublicKeys(
        agreement: decodeBase64Url(x),
        signing: decodeBase64Url(e),
      );
    } on FormatException {
      throw const DeviceKeyException('claves públicas no válidas');
    }
  }

  /// Clave pública X25519 (para cifrarle paquetes de claves).
  final Uint8List agreement;

  /// Clave pública Ed25519 (para comprobar sus firmas).
  final Uint8List signing;

  /// `{"x":..., "e":...}` en base64url.
  Map<String, Object?> toJson() => <String, Object?>{
    'x': encodeBase64Url(agreement),
    'e': encodeBase64Url(signing),
  };
}

/// Las claves secretas de este móvil. Nunca aparecen en `toString()`.
class DeviceKeys {
  DeviceKeys._({
    required this._agreementPair,
    required this._agreementSeed,
    required this._signingSeed,
    required this._signingPair,
    required this._serviceCredential,
    required this.publicKeys,
  });

  static final X25519 _x25519 = X25519();

  final SimpleKeyPairData _agreementPair;
  final Uint8List _agreementSeed;
  final Uint8List _signingSeed;
  final SimpleKeyPairData _signingPair;
  final Uint8List _serviceCredential;

  /// Las claves públicas de este móvil.
  final DevicePublicKeys publicKeys;

  /// Genera claves nuevas y aleatorias.
  static Future<DeviceKeys> generate() => _build(
    secureRandomBytes(_seedLength),
    secureRandomBytes(_seedLength),
    secureRandomBytes(_credentialLength),
  );

  /// Claves deterministas a partir de semillas: solo para pruebas y
  /// vectores fijos.
  @visibleForTesting
  static Future<DeviceKeys> fromSeedsForTesting({
    required List<int> agreementSeed,
    required List<int> signingSeed,
    required List<int> serviceCredential,
  }) => _build(agreementSeed, signingSeed, serviceCredential);

  /// Lee las claves guardadas con [toJson]. Lanza [DeviceKeyException] si
  /// no valen.
  static Future<DeviceKeys> fromJson(Map<String, Object?> json) async {
    if (json['v'] != kDeviceKeysVersion) {
      throw const DeviceKeyException('versión de claves no soportada');
    }
    final x = json['x'];
    final e = json['e'];
    final c = json['c'];
    if (x is! String || e is! String || c is! String) {
      throw const DeviceKeyException('claves dañadas');
    }
    try {
      return await _build(
        decodeBase64Url(x),
        decodeBase64Url(e),
        decodeBase64Url(c),
      );
    } on FormatException {
      throw const DeviceKeyException('claves dañadas');
    }
  }

  static Future<DeviceKeys> _build(
    List<int> agreementSeed,
    List<int> signingSeed,
    List<int> credential,
  ) async {
    if (agreementSeed.length != _seedLength ||
        signingSeed.length != _seedLength ||
        credential.length != _credentialLength) {
      throw const DeviceKeyException('claves de longitud no válida');
    }
    final agreement = await (await _x25519.newKeyPairFromSeed(agreementSeed))
        .extract();
    final signing = await (await Ed25519().newKeyPairFromSeed(signingSeed))
        .extract();
    return DeviceKeys._(
      agreementPair: agreement,
      agreementSeed: Uint8List.fromList(agreementSeed),
      signingSeed: Uint8List.fromList(signingSeed),
      signingPair: signing,
      serviceCredential: Uint8List.fromList(credential),
      publicKeys: DevicePublicKeys(
        agreement: agreement.publicKey.bytes,
        signing: signing.publicKey.bytes,
      ),
    );
  }

  /// Las claves para guardarlas en el almacén seguro (contiene secretos).
  Map<String, Object?> toJson() => <String, Object?>{
    'v': kDeviceKeysVersion,
    'x': encodeBase64Url(_agreementSeed),
    'e': encodeBase64Url(_signingSeed),
    'c': encodeBase64Url(_serviceCredential),
  };

  /// Copia de la credencial de servicio (32 bytes). Solo se genera y se
  /// guarda: el Worker la usará en la fase 2.
  Uint8List get serviceCredential => Uint8List.fromList(_serviceCredential);

  /// Las mismas claves con otra credencial de servicio aleatoria (B7, M3):
  /// la credencial es independiente de las claves de la ficha, así que una
  /// que quedó registrada en una lista sin llegar a instalarla se abandona
  /// sin cambiar de identidad.
  Future<DeviceKeys> withNewServiceCredential() => _build(
    _agreementSeed,
    _signingSeed,
    secureRandomBytes(_credentialLength),
  );

  /// `SHA-256(credencial)`: lo que guardará el servidor en la fase 2.
  Future<Uint8List> serviceCredentialVerifier() async =>
      Uint8List.fromList((await Sha256().hash(_serviceCredential)).bytes);

  /// Firma [message] con la clave Ed25519 de este móvil (64 bytes).
  Future<Uint8List> sign(List<int> message) async {
    final signature = await Ed25519().sign(message, keyPair: _signingPair);
    return Uint8List.fromList(signature.bytes);
  }

  /// Secreto compartido X25519 con [theirPublicKey].
  ///
  /// Lanza [DeviceKeyException] si la clave no tiene 32 bytes o es de orden
  /// bajo (el secreto sale todo ceros).
  Future<SecretKey> agree(List<int> theirPublicKey) =>
      x25519Agree(_agreementPair, theirPublicKey);

  @override
  String toString() => 'DeviceKeys(…)';
}

/// Secreto X25519 entre [mine] y [theirPublicKey], rechazando las claves de
/// orden bajo (secreto de ceros) y las de longitud equivocada.
Future<SecretKey> x25519Agree(
  SimpleKeyPair mine,
  List<int> theirPublicKey,
) async {
  if (theirPublicKey.length != _publicLength) {
    throw const DeviceKeyException('clave pública no válida');
  }
  final SecretKey secret;
  try {
    secret = await X25519().sharedSecretKey(
      keyPair: mine,
      remotePublicKey: SimplePublicKey(
        theirPublicKey,
        type: KeyPairType.x25519,
      ),
    );
  } catch (_) {
    throw const DeviceKeyException('clave pública no válida');
  }
  final bytes = await secret.extractBytes();
  if (bytes.every((b) => b == 0)) {
    throw const DeviceKeyException('clave pública de orden bajo');
  }
  return secret;
}

/// Comprueba una firma Ed25519 de [message] con la clave pública
/// [signingPublicKey]. Devuelve false si el formato o la firma no valen.
/// Lanza [SignatureVerifierUnavailable] si no se pudo comprobar.
Future<bool> verifyDeviceSignature({
  required List<int> message,
  required List<int> signature,
  required List<int> signingPublicKey,
}) async {
  if (signature.length != _signatureLength ||
      signingPublicKey.length != _publicLength) {
    return false;
  }
  final (Uint8List, Uint8List, Uint8List) inputs;
  try {
    // Take one snapshot for both the digest and verification. Reject bytes
    // outside 0–255 before converting to Uint8List.
    inputs = (
      _signatureBytes(signingPublicKey),
      _signatureBytes(signature),
      _signatureBytes(message),
    );
  } on DeviceKeyException {
    return false;
  }
  try {
    return await (hasConfiguredTaskWorker
        ? runTask(taskWith(inputs, _verifySignature))
        : _verifySignature(inputs));
  } on SignatureVerifierUnavailable {
    rethrow;
  } catch (error, stack) {
    if (error is TimeoutException || isTaskWorkerFailure(error)) {
      Error.throwWithStackTrace(const SignatureVerifierUnavailable(), stack);
    }
    return false;
  }
}

Uint8List _signatureBytes(List<int> bytes) {
  if (bytes is! Uint8List && bytes.any((b) => b < 0 || b > 255)) {
    throw const DeviceKeyException('bytes no válidos');
  }
  return Uint8List.fromList(bytes);
}

final _verificationCaches = Expando<_VerificationCache>();

Future<bool> _verifySignature((Uint8List, Uint8List, Uint8List) inputs) async {
  try {
    final provider = Cryptography.instance;
    final cache = _verificationCaches[provider] ??= _VerificationCache();
    return await cache.verify(provider, inputs);
  } on SignatureVerifierUnavailable {
    rethrow;
  } on TimeoutException {
    rethrow;
  } catch (error) {
    if (isTaskWorkerFailure(error)) rethrow;
    return false;
  }
}

class _VerificationCache {
  static const _capacity = 2048;
  final _verified = <Hash>{};
  final _inFlight = <Hash, Future<bool>>{};

  Future<bool> verify(
    Cryptography provider,
    (Uint8List, Uint8List, Uint8List) inputs,
  ) async {
    final (publicKey, signature, message) = inputs;
    // The first two fields have already been checked to be exactly 32 and
    // 64 bytes. Only the digest is retained, even for large envelopes.
    final hash =
        (const DartSha256().newHashSink()
              ..add(publicKey)
              ..add(signature)
              ..add(message)
              ..close())
            .hashSync();
    if (_verified.remove(hash)) {
      _verified.add(hash);
      return true;
    }
    if (_inFlight[hash] case final running?) return running;
    if (!_canonicalPoint(publicKey) ||
        !_canonicalPoint(signature) ||
        !_lessThan(signature, 32, _order)) {
      return false;
    }

    final checking = provider.ed25519().verify(
      message,
      signature: Signature(
        signature,
        publicKey: SimplePublicKey(publicKey, type: KeyPairType.ed25519),
      ),
    );
    if (_inFlight.length < _capacity) _inFlight[hash] = checking;
    try {
      final valid = await checking;
      if (valid) {
        if (_verified.length == _capacity) _verified.remove(_verified.first);
        _verified.add(hash);
      }
      return valid;
    } finally {
      if (identical(_inFlight[hash], checking)) _inFlight.remove(hash);
    }
  }
}

// RFC 8032 §5.1.3 and §5.1.7. Both bounds are little-endian.
final _field = Uint8List(32)
  ..fillRange(0, 31, 0xff)
  ..[0] = 0xed
  ..[31] = 0x7f;
final _minusOne = Uint8List.fromList(_field)..[0] = 0xec;
final _one = Uint8List(32)..[0] = 1;
const _order = [
  0xed,
  0xd3,
  0xf5,
  0x5c,
  0x1a,
  0x63,
  0x12,
  0x58,
  0xd6,
  0x9c,
  0xf7,
  0xa2,
  0xde,
  0xf9,
  0xde,
  0x14,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0x10,
];

bool _canonicalPoint(List<int> bytes) {
  if (!_lessThan(bytes, 0, _field, point: true)) return false;
  if (bytes[31] & 0x80 == 0) return true;
  // The two points with x=0 have y=1 and y=p-1. Neither has a sign bit.
  return !_equalPoint(bytes, _one) && !_equalPoint(bytes, _minusOne);
}

bool _equalPoint(List<int> bytes, List<int> y) {
  if ((bytes[31] & 0x7f) != y[31]) return false;
  for (var i = 0; i < 31; i++) {
    if (bytes[i] != y[i]) return false;
  }
  return true;
}

bool _lessThan(
  List<int> bytes,
  int start,
  List<int> bound, {
  bool point = false,
}) {
  for (var i = 31; i >= 0; i--) {
    final byte = bytes[start + i] & (point && i == 31 ? 0x7f : 0xff);
    if (byte != bound[i]) return byte < bound[i];
  }
  return false;
}

/// Texto JSON compacto con las claves ordenadas, para AAD y firmas.
List<int> canonicalHeaderBytes(Map<String, Object?> fields) {
  final keys = fields.keys.toList()..sort();
  return utf8.encode(
    jsonEncode(<String, Object?>{for (final k in keys) k: fields[k]}),
  );
}
