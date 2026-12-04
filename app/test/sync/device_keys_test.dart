import 'dart:async';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/device_keys.dart';
import 'package:regalos/core/sync/envelope.dart';

class _CountingVerifier extends DartEd25519 {
  int calls = 0;
  Object? error;

  @override
  Future<bool> verify(List<int> message, {required Signature signature}) {
    calls++;
    if (error case final failure?) return Future.error(failure);
    return super.verify(message, signature: signature);
  }
}

class _CountingCryptography extends DartCryptography {
  final verifier = _CountingVerifier();

  @override
  Ed25519 ed25519() => verifier;
}

/// Claves por móvil (ADR 0004, fase 1). Los paquetes: key_bundle_test.dart.
void main() {
  // Puntos de orden bajo de Curve25519: con cualquier clave privada el
  // secreto X25519 sale todo ceros.
  final lowOrder = <List<int>>[
    Uint8List(32),
    [1, ...List<int>.filled(31, 0)],
    _hex('e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800'),
    _hex('5f9c95bca3508c24b1d0b1559c83ef5b04445cc4581c8e86d8224eddd09f1157'),
    _hex('ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f'),
  ];

  group('claves del móvil', () {
    test(
      'common verification rejects encodings and ordinary verifier errors',
      () async {
        final previous = Cryptography.instance;
        final provider = _CountingCryptography();
        Cryptography.instance = provider;
        addTearDown(() => Cryptography.instance = previous);
        final keys = await DeviceKeys.generate();
        final signature = await keys.sign([1]);
        Future<bool> verify(List<int> key, List<int> bytes) =>
            verifyDeviceSignature(
              message: [1],
              signature: bytes,
              signingPublicKey: key,
            );

        final nonCanonicalPoint = [0xed, ...List.filled(30, 0xff), 0x7f];
        final nonCanonicalScalar = Uint8List.fromList(signature)..[63] = 0xff;
        final publicKey = keys.publicKeys.signing;
        expect(await verify(nonCanonicalPoint, signature), isFalse);
        expect(
          await verify(publicKey, [
            ...nonCanonicalPoint,
            ...signature.skip(32),
          ]),
          isFalse,
        );
        expect(await verify(publicKey, nonCanonicalScalar), isFalse);
        expect(provider.verifier.calls, 0);

        for (final error in [
          const FormatException('invalid point'),
          StateError('invalid signature'),
          UnsupportedError('browser verifier error'),
        ]) {
          provider.verifier.error = error;
          expect(await verify(publicKey, signature), isFalse);
        }
        provider.verifier.error = TimeoutException(
          'verification channel timed out',
        );
        await expectLater(
          verify(publicKey, signature),
          throwsA(isA<SignatureVerifierUnavailable>()),
        );
        provider.verifier.error = null;
        expect(await verify(publicKey, signature), isTrue);
      },
    );

    test(
      'comparte aciertos simultáneos y no guarda firmas rechazadas',
      () async {
        final previous = Cryptography.instance;
        final counting = _CountingCryptography();
        Cryptography.instance = counting;
        addTearDown(() => Cryptography.instance = previous);
        final keys = await DeviceKeys.generate();
        final publicKey = keys.publicKeys.signing;
        final signature = await keys.sign([1, 2]);
        Future<bool> verify(
          List<int> message,
          List<int> signature,
          List<int> key,
        ) => verifyDeviceSignature(
          message: message,
          signature: signature,
          signingPublicKey: key,
        );

        expect(
          await Future.wait([
            verify([1, 2], signature, publicKey),
            verify([1, 2], signature.toList(), publicKey.toList()),
          ]),
          [true, true],
        );
        expect(await verify([1, 2], signature, publicKey), isTrue);
        expect(counting.verifier.calls, 1);
        expect(await verify([257, 2], signature, publicKey), isFalse);
        expect(counting.verifier.calls, 1);
        for (var i = 0; i < 2; i++) {
          expect(await verify([1, 3], signature, publicKey), isFalse);
        }
        expect(await verify([1, 2], Uint8List(64), publicKey), isFalse);
        final other = await DeviceKeys.generate();
        expect(
          await verify([1, 2], signature, other.publicKeys.signing),
          isFalse,
        );
        expect(counting.verifier.calls, 5);
      },
    );

    test('se generan distintas cada vez, con credencial aleatoria', () async {
      final a = await DeviceKeys.generate();
      final b = await DeviceKeys.generate();
      expect(a.publicKeys.agreement, isNot(b.publicKeys.agreement));
      expect(a.publicKeys.signing, isNot(b.publicKeys.signing));
      expect(a.serviceCredential, isNot(b.serviceCredential));
      expect(a.serviceCredential, hasLength(32));
    });

    test(
      'la credencial de servicio no depende de la clave de la familia',
      () async {
        final familyKey = await FamilyKey.generate();
        final keys = await DeviceKeys.generate();
        expect(keys.serviceCredential, isNot(familyKey.bytes));
        expect(await keys.serviceCredentialVerifier(), hasLength(32));
      },
    );

    test('ida y vuelta por JSON con las mismas claves públicas', () async {
      final keys = await DeviceKeys.generate();
      final back = await DeviceKeys.fromJson(keys.toJson());
      expect(back.publicKeys.agreement, keys.publicKeys.agreement);
      expect(back.publicKeys.signing, keys.publicKeys.signing);
      expect(back.serviceCredential, keys.serviceCredential);
      expect(keys.toString(), isNot(contains(keys.toJson()['x'] as String)));
    });

    test(
      'vector fijo: de las semillas salen siempre las mismas claves',
      () async {
        final keys = await DeviceKeys.fromSeedsForTesting(
          agreementSeed: _hex(
            '77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a',
          ),
          signingSeed: List<int>.generate(32, (i) => 32 + i),
          serviceCredential: List<int>.filled(32, 7),
        );
        // RFC 7748 §6.1: la clave pública de Alice.
        expect(
          _toHex(keys.publicKeys.agreement),
          '8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a',
        );
        final signature = await keys.sign([1, 2, 3]);
        expect(
          await verifyDeviceSignature(
            message: [1, 2, 3],
            signature: signature,
            signingPublicKey: keys.publicKeys.signing,
          ),
          isTrue,
        );
      },
    );

    test('firma falsa o de otro móvil: no vale', () async {
      final a = await DeviceKeys.generate();
      final b = await DeviceKeys.generate();
      final signature = await a.sign([9, 9]);
      expect(
        await verifyDeviceSignature(
          message: [9, 9],
          signature: signature,
          signingPublicKey: b.publicKeys.signing,
        ),
        isFalse,
      );
      expect(
        await verifyDeviceSignature(
          message: [9, 9],
          signature: Uint8List(64),
          signingPublicKey: a.publicKeys.signing,
        ),
        isFalse,
      );
      expect(
        await verifyDeviceSignature(
          message: [9, 8],
          signature: signature,
          signingPublicKey: a.publicKeys.signing,
        ),
        isFalse,
      );
    });

    test('rechaza las claves X25519 de orden bajo', () async {
      final keys = await DeviceKeys.generate();
      for (final point in lowOrder) {
        await expectLater(
          keys.agree(point),
          throwsA(isA<DeviceKeyException>()),
          reason: _toHex(point),
        );
      }
      await expectLater(
        keys.agree(Uint8List(31)),
        throwsA(isA<DeviceKeyException>()),
      );
    });
  });
}

Uint8List _hex(String hex) => Uint8List.fromList([
  for (var i = 0; i < hex.length; i += 2)
    int.parse(hex.substring(i, i + 2), radix: 16),
]);

String _toHex(List<int> bytes) =>
    [for (final b in bytes) b.toRadixString(16).padLeft(2, '0')].join();
