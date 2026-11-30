import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:cryptography_flutter/cryptography_flutter.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/platform/mobile_cryptography.dart';
import 'package:regalos/core/platform/task_runner.dart';
import 'package:regalos/core/sync/envelope.dart' show encodeBase64Url;
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/family/data/family_store.dart';

import '../helpers/memory_stores.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    test('only AES-GCM uses the plugin on $platform', () {
      final original = Cryptography.instance;
      final originalPlatform = debugDefaultTargetPlatformOverride;
      addTearDown(() {
        Cryptography.instance = original;
        debugDefaultTargetPlatformOverride = originalPlatform;
      });
      debugDefaultTargetPlatformOverride = platform;
      FlutterCryptography.registerWith(); // Flutter runs it before main.
      enableMobileCryptography();

      expect(Ed25519(), isA<DartEd25519>());
      expect(X25519(), isA<DartX25519>());
      final hmac = Hmac.sha256();
      expect(hmac, isA<DartHmac>());
      expect(
        Pbkdf2(macAlgorithm: hmac, iterations: 2, bits: 256),
        isA<DartPbkdf2>(),
      );
      expect(Hkdf(hmac: hmac, outputLength: 32), isA<DartHkdf>());
      expect(AesGcm.with256bits(), isA<FlutterAesGcm>());
      expect(AesGcm.with256bits(nonceLength: 16), isA<DartAesGcm>());
    });
  }

  test('slots keep their format and large reads use the native channel', () async {
    final original = Cryptography.instance;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    const channel = MethodChannel('cryptography_flutter');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      debugDefaultTargetPlatformOverride = null;
      Cryptography.instance = original;
    });
    enableMobileCryptography();
    final algorithm = AesGcm.with256bits();
    expect(algorithm, isA<FlutterAesGcm>());
    expect(await runTask(() => AesGcm.with256bits() is DartAesGcm), isTrue);

    final legacy = DartAesGcm(secretKeyLength: 32);
    final key = Uint8List.fromList(List.generate(32, (i) => i));
    final nonce = Uint8List.fromList(List.filled(12, 7));
    final aad = utf8.encode('regalos-slots:v1');
    final secrets = MemorySecretStore()
      ..values['family.localKey'] = encodeBase64Url(key);
    final files = MemoryFileStore();
    final store = FamilyStore(
      secrets: secrets,
      files: files,
      deviceKeys: DeviceKeysStore(secrets),
    );
    // RGD v1, AES-256-GCM over the JSON [], with the key, nonce and AAD above.
    files.files['family.slots'] = base64Decode(
      'UkdEAQcHBwcHBwcHBwcHB1Q3OyFL4MJJV0+uE9JoQI7Kig==',
    );
    expect((await store.readSlots()).all, isEmpty);

    // Padding keeps the JSON valid and passes the plugin's size threshold.
    final plain = Uint8List.fromList(utf8.encode('[]'.padRight(4096)));
    final oldBox = await legacy.encrypt(
      plain,
      secretKey: SecretKey(key),
      nonce: nonce,
      aad: aad,
    );
    files.files['family.slots'] = Uint8List.fromList([
      0x52,
      0x47,
      0x44,
      1,
      ...nonce,
      ...oldBox.cipherText,
      ...oldBox.mac.bytes,
    ]);
    var decrypts = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.arguments['algo'], 'AES_GCM');
      expect(call.arguments['key'], key);
      expect(call.arguments['nonce'], nonce);
      expect(call.arguments['aad'], aad);
      if (call.method == 'encrypt') {
        expect(call.arguments['data'], plain);
        return {
          'cipherText': Uint8List.fromList(oldBox.cipherText),
          'mac': Uint8List.fromList(oldBox.mac.bytes),
        };
      }
      expect(call.method, 'decrypt');
      expect(call.arguments['data'], oldBox.cipherText);
      expect(call.arguments['mac'], oldBox.mac.bytes);
      decrypts++;
      return {'clearText': plain};
    });
    final slots = await Future.wait(List.generate(3, (_) => store.readSlots()));
    expect(slots.every((value) => value.all.isEmpty), isTrue);
    expect(decrypts, 1);

    await store.saveIdentity(
      const FamilyIdentity(listId: 'family', node: 'phone', deviceName: 'Nora'),
    );
    expect((await store.readSlots()).all, isEmpty);
    expect(decrypts, 2);

    await store.saveSlots(slots.first);
    expect((await store.readSlots()).all, isEmpty);
    expect(decrypts, 2);
    files.files['family.slots']![0] = 0;
    await expectLater(store.readSlots(), throwsA(isA<FamilyStoreException>()));

    final newBox = await algorithm.encrypt(
      plain,
      secretKey: SecretKey(key),
      nonce: nonce,
      aad: aad,
    );
    expect(
      await legacy.decrypt(newBox, secretKey: SecretKey(key), aad: aad),
      plain,
    );
  });
}
