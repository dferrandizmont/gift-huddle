import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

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
import 'package:regalos/core/sync/protected_doc.dart' show SlotSet;
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/data/storage_native.dart';

import '../helpers/memory_stores.dart';
import '../sync/fixtures/family_1010_migration.dart';

class _CountingDirectory extends DirectoryFileStore {
  _CountingDirectory(Directory directory) : super(() async => directory);

  int reads = 0;

  @override
  Future<Uint8List?> read(String name) {
    reads++;
    return super.read(name);
  }
}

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

  test('cold slot reads and writes with two large slots use a worker', () async {
    final family = await Family1010Migration.create();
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
    expect(AesGcm.with256bits(), isA<FlutterAesGcm>());
    messenger.setMockMethodCallHandler(channel, (_) async {
      fail('The worker should use Dart AES-GCM');
    });

    final legacy = DartAesGcm(secretKeyLength: 32);
    final key = Uint8List.fromList(List.generate(32, (i) => i));
    final nonce = Uint8List.fromList(List.filled(12, 7));
    final aad = utf8.encode('regalos-slots:v1');
    final secrets = MemorySecretStore()
      ..values['family.localKey'] = encodeBase64Url(key);
    final files = MemoryFileStore();
    final caller = Isolate.current.controlPort;
    final jobs = <Type>[];
    Future<T> observe<T>(Future<T> Function() task) async {
      final (port, result) = await runTask(
        taskWith(task, (work) async {
          return (Isolate.current.controlPort, await work());
        }),
      );
      expect(port, isNot(caller));
      jobs.add(T);
      return result;
    }

    final store = FamilyStore(
      secrets: secrets,
      files: files,
      deviceKeys: DeviceKeysStore(secrets),
      runDocumentTask: observe,
    );
    // RGD v1, AES-256-GCM over the JSON [], with the key, nonce and AAD above.
    files.files['family.slots'] = base64Decode(
      'UkdEAQcHBwcHBwcHBwcHB1Q3OyFL4MJJV0+uE9JoQI7Kig==',
    );
    expect((await store.readSlots()).all, isEmpty);

    final slots = [family.aritzBranch, family.leoBranch];
    final plain = utf8.encode(
      jsonEncode([for (final slot in slots) encodeBase64Url(slot.bytes)]),
    );
    expect(plain.length, greaterThan(340 * 1024));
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
    jobs.clear();
    final reads = await Future.wait(List.generate(3, (_) => store.readSlots()));
    final loaded = reads.first;
    expect(reads.every((value) => identical(value, loaded)), isTrue);
    expect(loaded.toJson(), jsonDecode(utf8.decode(plain)));
    expect(jobs.where((type) => type == SlotSet), hasLength(1));

    await store.saveIdentity(
      const FamilyIdentity(listId: 'family', node: 'phone', deviceName: 'Nora'),
    );
    expect((await store.readSlots()).sameAs(loaded), isTrue);
    expect(jobs.where((type) => type == SlotSet), hasLength(2));

    await store.saveSlots(loaded);
    expect(jobs.where((type) => type == Uint8List), hasLength(1));
    expect((await store.readSlots()).sameAs(loaded), isTrue);
    expect(jobs.where((type) => type == SlotSet), hasLength(3));
    final bytes = files.files['family.slots']!;
    expect(bytes.sublist(0, 4), [0x52, 0x47, 0x44, 1]);
    final reopened = await legacy.decrypt(
      SecretBox.fromConcatenation(
        bytes.sublist(4),
        nonceLength: 12,
        macLength: 16,
      ),
      secretKey: SecretKey(key),
      aad: aad,
    );
    expect(jsonDecode(utf8.decode(reopened)), loaded.toJson());
    files.files['family.slots']![0] = 0;
    await expectLater(store.readSlots(), throwsA(isA<FamilyStoreException>()));
  });

  test(
    'native slot cache follows a second writer in the same directory',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'regalos_slot_revision',
      );
      addTearDown(() => dir.delete(recursive: true));
      final secrets = MemorySecretStore();
      final readerDisk = _CountingDirectory(dir);
      final writerDisk = DirectoryFileStore(() async => dir);
      FamilyStore store(DirectoryFileStore disk) => FamilyStore(
        secrets: secrets,
        files: disk,
        deviceKeys: DeviceKeysStore(secrets),
      );
      final reader = store(readerDisk);
      final writer = store(writerDisk);
      await writer.saveSlots(SlotSet.empty);
      final file = File('${dir.path}/family.slots');
      final modified = await file.lastModified();

      await reader.readSlots();
      await reader.readSlots();
      expect(readerDisk.reads, 1);

      await writer.saveSlots(SlotSet.empty);
      await file.setLastModified(modified);
      await reader.readSlots();
      await reader.readSlots();
      expect(readerDisk.reads, 2);

      await writerDisk.delete('family.slots');
      expect((await reader.readSlots()).all, isEmpty);
      expect(readerDisk.reads, 2);
    },
  );
}
