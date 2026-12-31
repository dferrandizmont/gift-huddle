import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/family/data/family_scoped_storage.dart';
import 'package:regalos/features/family/data/generation_storage.dart';
import 'package:regalos/features/family/data/listable_storage_native.dart';
import 'package:regalos/features/family/data/secure_wipe_native.dart';
import 'package:regalos/features/family/data/storage.dart';
import 'package:regalos/features/family/data/storage_native.dart'
    hide createSecretStore;

import '../helpers/fake_keychain.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'wipe verification also sees names filtered from family inventories',
    () async {
      final keychain = FakeKeychain();
      keychain.values['old/secret'] = 'leftover';
      final store = createSecretStore() as ListableSecretStore;
      expect(await store.listKeys(), isEmpty);
      await expectLater(requireEmptySecretStore(store), throwsStateError);
      await wipeSecureStorage();
      await requireEmptySecretStore(store);
    },
  );

  test('native handles invalidate cached hits and misses on write, delete and wipe', () async {
    final keychain = FakeKeychain();
    final otherHandle = FlutterSecretStore();
    const key = 'family.key';
    const otherKey = 'device.keys';
    keychain.values[otherKey] = 'device';

    expect(await keychain.read(key), isNull);
    expect(await otherHandle.read(key), isNull);
    expect(keychain.reads[key], 1);
    expect(await keychain.read(otherKey), 'device');

    await otherHandle.write(key, 'initial');
    expect(await keychain.read(key), 'initial');
    await otherHandle.write(key, 'rotated');
    expect(await keychain.read(key), 'rotated');
    await otherHandle.delete(key);
    expect(await keychain.read(key), isNull);
    expect(await keychain.read(otherKey), 'device');
    expect(keychain.reads, {key: 4, otherKey: 1});

    await otherHandle.write(key, 'replaced');
    expect(await keychain.read(key), 'replaced');
    await wipeSecureStorage();
    expect(await keychain.read(key), isNull);
    expect(await keychain.read(otherKey), isNull);
    expect(keychain.reads, {key: 6, otherKey: 2});
  });

  test(
    'scoped native caches and enumeration share the physical queue',
    () async {
      final keychain = FakeKeychain();
      final physical = createSecretStore() as ListableSecretStore;
      const aId = 'AAAAAAAAAAAAAAAAAAAAAA';
      const bId = 'BBBBBBBBBBBBBBBBBBBBBQ';
      const key = 'family.key';
      final a = FamilyScopedSecretStore(physical, aId);
      final b = FamilyScopedSecretStore(physical, bId);
      await a.write(key, 'a');
      await b.write(key, 'b');
      expect(await a.read(key), 'a');
      expect(await b.read(key), 'b');

      final writing = Completer<void>();
      final release = Completer<void>();
      var enumerated = false;
      keychain.beforeCall = (call) async {
        if (call.method == 'write') {
          writing.complete();
          await release.future;
        }
        if (call.method == 'readAll') enumerated = true;
      };
      final write = a.write('family.identity', 'new');
      await writing.future;
      final keys = a.listKeys();
      await Future<void>.delayed(Duration.zero);
      expect(enumerated, isFalse);
      release.complete();
      await write;
      expect(await keys, unorderedEquals([key, 'family.identity']));
      expect(await b.listKeys(), [key]);
      await a.delete(key);
      expect(await a.read(key), isNull);
      expect(await b.read(key), 'b');
      expect(keychain.reads, {
        'families.$aId.$key': 2,
        'families.$bId.$key': 1,
      });
      await wipeSecureStorage();
      expect(await b.read(key), isNull);
      expect(await a.listKeys(), isEmpty);
    },
  );

  test('a listed key that read as missing is read again', () async {
    final keychain = FakeKeychain();
    final app = createSecretStore() as ListableSecretStore;
    const key = 'family.identity';
    const absent = 'family.generations';
    keychain.values[key] = 'aritz';
    keychain.silent.add(key);
    expect(await app.read(key), isNull);
    expect(await app.read(absent), isNull);
    keychain.silent.clear();
    expect(await app.read(key), isNull, reason: 'a miss is remembered');

    expect(await app.listKeys(), [key]);
    expect(await app.read(key), 'aritz');
    // What is really missing is not asked for again.
    expect(await app.read(absent), isNull);
    expect(keychain.reads, {key: 2, absent: 1});
  });

  test('pending native reads and mutations complete in order', () async {
    final keychain = FakeKeychain();
    final otherHandle = FlutterSecretStore();
    const key = 'family.key';
    keychain.values[key] = 'old';
    final started = Completer<void>();
    final release = Completer<void>();
    keychain.beforeCall = (call) async {
      if (call.method != 'read' || started.isCompleted) return;
      started.complete();
      await release.future;
    };

    final initial = keychain.read(key);
    await started.future;
    final write = otherHandle.write(key, 'new');
    final updated = keychain.read(key);
    final wipe = wipeSecureStorage();
    final erased = keychain.read(key);
    release.complete();

    expect(await initial, 'old');
    await write;
    expect(await updated, 'new');
    await wipe;
    expect(await erased, isNull);
  });

  test(
    'a failed native mutation invalidates the previous cached value',
    () async {
      final keychain = FakeKeychain();
      const key = 'family.key';
      await keychain.write(key, 'old');
      expect(await keychain.read(key), 'old');
      keychain.beforeCall = (call) async {
        if (call.method != 'write') return;
        // The backend changed the value but failed to report success.
        keychain.values[key] = 'new';
        throw PlatformException(code: 'interrupted');
      };
      await expectLater(
        keychain.write(key, 'new'),
        throwsA(isA<PlatformException>()),
      );
      expect(await keychain.read(key), 'new');
    },
  );

  test(
    'generation activation changes which cached physical key is read',
    () async {
      final keychain = FakeKeychain();
      final root = FlutterSecretStore();
      final active = GenerationSecretStore(root);
      const legacy = 'aaaaaaaaaaaaaaaaaaaaaa';
      const next = 'bbbbbbbbbbbbbbbbbbbbbb';
      const entries = {
        legacy: (listId: 'legacy', legacy: true),
        next: (listId: 'next', legacy: false),
      };
      const key = 'family.key';
      await GenerationDirectory(active: legacy, entries: entries).save(root);
      await root.write(key, 'legacy key');
      await root.write('generation.$next.$key', 'new key');
      expect(await active.read(key), 'legacy key');
      final pinned = GenerationSecretStore(root, syncId: next);
      expect(await pinned.read(key), 'new key');

      await GenerationDirectory(active: next, entries: entries).save(root);
      expect(await active.read(key), 'new key');
      expect(keychain.reads[generationDirectoryKey], 2);
    },
  );

  test('case aliases on Windows cannot reach another physical root', () async {
    final dir = await Directory.systemTemp.createTemp('regalos_storage_case');
    addTearDown(() => dir.delete(recursive: true));
    final disk = DirectoryFileStore(() async => dir);
    final a = FamilyScopedFileStore(disk, 'aaaaaaaaaaaaaaaaaaaaaa');
    final b = FamilyScopedFileStore(disk, 'AAAAAAAAAAAAAAAAAAAAAA');
    const name = 'family.doc';
    await a.writeAtomic(name, Uint8List.fromList([1]));
    expect(await b.read(name), isNull);
    expect(await b.readRevision(name, headerLength: 1), isNull);
    await b.delete(name);
    await expectLater(
      b.writeAtomic(name, Uint8List(1)),
      throwsA(isA<FileSystemException>()),
    );
    expect(await a.read(name), [1]);
  }, skip: !Platform.isWindows);

  test('dos escritores, una lectura y un borrado del mismo fichero '
      'conservan el orden y no comparten el temporal', () async {
    final dir = await Directory.systemTemp.createTemp('regalos_storage_race');
    addTearDown(() => dir.delete(recursive: true));
    final entered = Completer<void>();
    final resume = Completer<void>();
    var writes = 0;
    final store = DirectoryFileStore(
      () async => dir,
      excludeFromBackupHook: (path) async {
        if (path.endsWith('.tmp') && ++writes == 1) {
          entered.complete();
          await resume.future;
        }
      },
    );
    final first = store.writeAtomic('family.registry', Uint8List.fromList([1]));
    await entered.future;
    final second = store.writeAtomic(
      'family.registry',
      Uint8List.fromList([2]),
    );
    final reading = store.read('family.registry');
    final deleting = store.delete('family.registry');
    resume.complete();
    await Future.wait([first, second, deleting]);
    expect(await reading, [2]);
    expect(await store.read('family.registry'), isNull);
    expect(await dir.list().toList(), isEmpty);
  });

  test('un fallo al escribir no bloquea la siguiente escritura', () async {
    final dir = await Directory.systemTemp.createTemp('regalos_storage_retry');
    addTearDown(() => dir.delete(recursive: true));
    var fail = true;
    final store = DirectoryFileStore(
      () async => dir,
      excludeFromBackupHook: (path) async {
        if (path.endsWith('.tmp') && fail) {
          fail = false;
          throw const FileSystemException('interrumpido');
        }
      },
    );
    await expectLater(
      store.writeAtomic('family.registry', Uint8List.fromList([1])),
      throwsA(isA<FileSystemException>()),
    );
    await store.writeAtomic('family.registry', Uint8List.fromList([2]));
    expect(await store.read('family.registry'), [2]);
  });

  test('cada escritura marca el temporal y el fichero final', () async {
    final dir = await Directory.systemTemp.createTemp('regalos_storage');
    addTearDown(() => dir.delete(recursive: true));
    final marked = <String>[];
    final store = DirectoryFileStore(
      () async => dir,
      excludeDirectory: true,
      excludeFromBackupHook: (path) async => marked.add(
        path == dir.path
            ? 'directory'
            : path.split(Platform.pathSeparator).last,
      ),
    );
    await store.writeAtomic('family.doc', Uint8List.fromList([1, 2, 3]));
    expect(marked, ['directory', 'family.doc.tmp', 'family.doc']);
    expect(await store.read('family.doc'), [1, 2, 3]);
    expect(
      File('${dir.path}${Platform.pathSeparator}family.doc.tmp').existsSync(),
      isFalse,
    );

    await store.writeAtomic('family.doc', Uint8List.fromList([4]));
    expect(marked, hasLength(5));
  });

  test(
    'el destino confirmado se puede leer mientras se reintenta marcarlo',
    () async {
      final dir = await Directory.systemTemp.createTemp('regalos_storage_mark');
      addTearDown(() => dir.delete(recursive: true));
      var fail = true;
      final store = DirectoryFileStore(
        () async => dir,
        excludeFromBackupHook: (path) async {
          if (fail && path.endsWith('family.doc')) {
            throw const FileSystemException('exclusión interrumpida');
          }
        },
      );
      await store.writeAtomic('family.doc', Uint8List.fromList([1]));
      expect(await store.read('family.doc'), [1]);
      await store.writeAtomic('family.doc', Uint8List.fromList([2]));
      expect(await store.read('family.doc'), [2]);
      fail = false;
      await store.writeAtomic('family.doc', Uint8List.fromList([3]));
      expect(await store.read('family.doc'), [3]);
    },
  );

  test('un fallo de exclusión del directorio se reintenta sin bloquear el guardado', () async {
    final dir = await Directory.systemTemp.createTemp('regalos_storage_parent');
    addTearDown(() => dir.delete(recursive: true));
    var parentAttempts = 0;
    final marked = <String>[];
    final store = DirectoryFileStore(
      () async => dir,
      excludeDirectory: true,
      excludeFromBackupHook: (path) async {
        if (path == dir.path && ++parentAttempts == 1) {
          throw const FileSystemException('exclusión interrumpida');
        }
        marked.add(path);
      },
    );
    await store.writeAtomic('family.doc', Uint8List.fromList([1]));
    expect(await store.read('family.doc'), [1]);
    expect(marked.first, endsWith('family.doc.tmp'));
    await store.writeAtomic('family.doc', Uint8List.fromList([2]));
    expect(await store.read('family.doc'), [2]);
    expect(marked, contains(dir.path));
    expect(parentAttempts, 2);
  });

  test('fuera de iOS excluir de la copia no hace nada ni falla', () async {
    if (Platform.isIOS) {
      return;
    }
    await excludeFromBackup('no-importa');
  });

  test('el almacén seguro usa Keychain solo de este móvil', () {
    expect(
      kSecureStorage.iOptions.toMap()['accessibility'],
      'first_unlock_this_device',
    );
  });
}
