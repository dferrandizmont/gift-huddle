import 'dart:async';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/platform/mobile_ed25519.dart';
import 'package:regalos/core/platform/task_runner.dart';
import 'package:regalos/core/platform/task_runner_native.dart'
    show resetTaskWorkerForTesting;
import 'package:regalos/core/sync/device_keys.dart';

const _channel = MethodChannel('com.dferrandizmont.regalos/ed25519');
final _seed = _hex(
  '4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb',
);
final _publicKey = _hex(
  '3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c',
);
final _signature = _hex(
  '92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da'
  '085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00',
);
const _message = [0x72];

Uint8List _hex(String text) => Uint8List.fromList([
  for (var i = 0; i < text.length; i += 2)
    int.parse(text.substring(i, i + 2), radix: 16),
]);

class _MobileProvider extends DartCryptography {
  @override
  Ed25519 ed25519() => const MobileEd25519(TargetPlatform.android);
}

Future<(List<int>, List<int>, bool)> _allOperations(Uint8List seed) async {
  final algorithm = Ed25519();
  final pair = await algorithm.newKeyPairFromSeed(seed);
  final signature = await algorithm.sign(_message, keyPair: pair);
  return (
    (await pair.extractPublicKey()).bytes,
    signature.bytes,
    await verifyDeviceSignature(
      message: _message,
      signature: signature.bytes,
      signingPublicKey: (signature.publicKey as SimplePublicKey).bytes,
    ),
  );
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  final original = Cryptography.instance;

  tearDown(() {
    resetTaskWorkerForTesting();
    messenger.setMockMethodCallHandler(_channel, null);
    Cryptography.instance = original;
  });

  test('iOS signs deterministically and matches RFC 8032 TEST 2', () async {
    final methods = <String>[];
    messenger.setMockMethodCallHandler(_channel, (call) async {
      methods.add(call.method);
      return switch (call.method) {
        'publicKey' => _publicKey,
        'verify' => true,
        _ => throw MissingPluginException(),
      };
    });
    const ios = MobileEd25519(TargetPlatform.iOS);
    final key = await ios.newKeyPairFromSeed(_seed);
    expect(key.publicKey.bytes, _publicKey);
    for (var i = 0; i < 2; i++) {
      expect((await ios.sign(_message, keyPair: key)).bytes, _signature);
    }
    expect(
      await ios.verify(
        _message,
        signature: Signature(_signature, publicKey: key.publicKey),
      ),
      isTrue,
    );
    expect(methods, ['publicKey', 'verify']);
  });

  test('the worker can derive, sign and verify on the main isolate', () async {
    // This worker has no BackgroundIsolateBinaryMessenger.
    configureTaskWorker(() => Cryptography.instance = _MobileProvider());
    final methods = <String>[];
    messenger.setMockMethodCallHandler(_channel, (call) async {
      methods.add(call.method);
      return switch (call.method) {
        'publicKey' => _publicKey,
        'sign' => _signature,
        'verify' => true,
        _ => throw MissingPluginException(),
      };
    });
    final (key, signature, valid) = await runTask(
      taskWith(_seed, _allOperations),
    );
    expect(key, _publicKey);
    expect(signature, _signature);
    expect(valid, isTrue);
    expect(methods, ['publicKey', 'sign', 'verify']);
  });

  test(
    'successful main-isolate retries keep one long worker job alive',
    () async {
      resetTaskWorkerForTesting(timeout: const Duration(seconds: 1));
      configureTaskWorker(() => Cryptography.instance = _MobileProvider());
      final methods = <String>[];
      messenger.setMockMethodCallHandler(_channel, (call) async {
        methods.add(call.method);
        await Future<void>.delayed(const Duration(milliseconds: 280));
        return true;
      });
      final results = await runTask(
        taskWith((_signature, _publicKey), (input) async {
          return [
            for (var i = 0; i < 5; i++)
              await verifyDeviceSignature(
                message: [i],
                signature: input.$1,
                signingPublicKey: input.$2,
              ),
          ];
        }),
      );
      expect(results, List.filled(5, true));
      expect(methods, List.filled(5, 'verify'));
    },
  );

  test(
    'failed or missing replies are retryable, and false is preserved',
    () async {
      configureTaskWorker(() => Cryptography.instance = _MobileProvider());
      Future<bool> verify() => verifyDeviceSignature(
        message: _message,
        signature: _signature,
        signingPublicKey: _publicKey,
      );
      for (final handler in <Future<Object?> Function(MethodCall)>[
        (_) async => throw MissingPluginException(),
        (_) async => throw PlatformException(code: 'ed25519_failed'),
        (_) async => null,
      ]) {
        messenger.setMockMethodCallHandler(_channel, handler);
        await expectLater(
          verify(),
          throwsA(isA<SignatureVerifierUnavailable>()),
        );
      }
      messenger.setMockMethodCallHandler(_channel, (_) async => false);
      expect(await verify(), isFalse);
      messenger.setMockMethodCallHandler(_channel, (_) async => true);
      expect(await verify(), isTrue);
    },
  );

  test('the main isolate also bounds a silent channel', () async {
    final silent = Completer<Object?>();
    addTearDown(() => silent.complete(null));
    messenger.setMockMethodCallHandler(_channel, (_) => silent.future);
    const ios = MobileEd25519(
      TargetPlatform.iOS,
      channelTimeout: Duration(milliseconds: 50),
    );
    await expectLater(
      ios.newKeyPairFromSeed(_seed),
      throwsA(isA<TimeoutException>()),
    );
  });

  test(
    'rejects Wycheproof encoding cases before entering the channel',
    () async {
      var calls = 0;
      messenger.setMockMethodCallHandler(_channel, (_) async {
        calls++;
        return true;
      });
      Cryptography.instance = _MobileProvider();
      Future<bool> verify(List<int> key, List<int> bytes) =>
          verifyDeviceSignature(
            message: _message,
            signature: bytes,
            signingPublicKey: key,
          );
      expect(await verify(_publicKey, _signature), isTrue);
      // RFC 8032 TEST 2 with the NonCanonicalPublicKey, NonCanonicalR and
      // SignatureMalleability mutations tested by Wycheproof eddsa.
      final p = [0xed, ...List.filled(30, 0xff), 0x7f];
      final negativeOne = [1, ...List.filled(30, 0), 0x80];
      final negativeMinusOne = [0xec, ...List.filled(30, 0xff), 0xff];
      final sPlusL = _hex(
        'f52db7415978abc61b2c2eb6aeebfca0387b2eaeb4302aeeb00d291612bb0c10',
      );
      for (final point in [p, negativeOne, negativeMinusOne]) {
        expect(await verify(point, _signature), isFalse);
        expect(
          await verify(_publicKey, [...point, ..._signature.skip(32)]),
          isFalse,
        );
      }
      expect(
        await verify(_publicKey, [..._signature.take(32), ...sPlusL]),
        isFalse,
      );
      expect(calls, 1);
    },
  );
}
