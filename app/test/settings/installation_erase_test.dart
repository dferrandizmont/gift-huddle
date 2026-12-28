import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/fresh_install.dart';
import 'package:regalos/features/family/data/generation_storage.dart';
import 'package:regalos/features/family/data/generation_store.dart';
import 'package:regalos/features/settings/application/installation_erase.dart';

import '../helpers/memory_stores.dart';

const _scoped =
    'families.AAAAAAAAAAAAAAAAAAAAAA.generation.BBBBBBBBBBBBBBBBBBBBBQ.family.doc';

class _Files extends MemoryFileStore {
  String? cut;

  /// The note of the departure cannot be written; the consent already is.
  bool noNotes = false;

  @override
  Future<List<String>> listNames() async {
    if (cut == 'enumeration') throw StateError('inventory unavailable');
    return super.listNames();
  }

  @override
  Future<void> writeAtomic(String name, Uint8List bytes) async {
    if (noNotes &&
        name == confirmedEraseFile &&
        await read(confirmedEraseFile) != null) {
      throw StateError('disk full');
    }
    await super.writeAtomic(name, bytes);
    if (cut == 'inventory' &&
        name == confirmedEraseFile &&
        (jsonDecode(utf8.decode(bytes)) as Map)['v'] == 1) {
      throw StateError('inventory committed before interruption');
    }
  }

  @override
  Future<void> delete(String name) async {
    if (cut == 'after wipe' && name == _scoped) {
      throw StateError('disk interrupted after keychain wipe');
    }
    await super.delete(name);
  }
}

void main() {
  Future<InstallationErase> erase(
    MemorySecretStore secrets,
    MemoryFileStore files, {
    Future<void> Function()? wipe,
    Future<void> Function()? finish,
  }) async {
    await files.writeAtomic(_scoped, Uint8List.fromList([7]));
    await secrets.write('family.key', 'family');
    return InstallationErase(
      files: files,
      secrets: secrets,
      wipeSecrets: wipe ?? secrets.eraseAllSecrets,
      finishLocalReset: finish ?? () async {},
    );
  }

  test(
    'a keychain that cannot be wiped keeps the marker and the error',
    () async {
      final files = MemoryFileStore();
      final secrets = MemorySecretStore();
      var broken = true;
      final eraser = await erase(
        secrets,
        files,
        wipe: () async {
          if (broken) throw StateError('keystore broken');
          await secrets.eraseAllSecrets();
        },
      );
      await expectLater(eraser.confirm(), throwsStateError);
      for (var i = 0; i < 2; i++) {
        await expectLater(
          eraser.resume(),
          throwsA(isA<ConfirmedEraseIncomplete>()),
        );
        expect(await eraser.isPending, isTrue);
      }
      broken = false;
      expect(await eraser.resume(), isTrue);
      expect(await eraser.isPending, isFalse);
      expect(secrets.values, isEmpty);
      expect(await eraser.resume(), isFalse);
    },
  );

  test('once the data is gone a harmless leftover does not keep it', () async {
    final files = MemoryFileStore();
    final secrets = MemorySecretStore();
    final eraser = await erase(
      secrets,
      files,
      wipe: () async {
        await secrets.eraseAllSecrets();
        await secrets.write('lock.config', 'written by the lock meanwhile');
      },
      finish: () async => throw StateError('an export could not be deleted'),
    );
    // The first time it is reported; the marker is not kept for it.
    await expectLater(eraser.confirm(), throwsStateError);
    expect(files.files, isEmpty);

    // Nothing left to wipe, although the wipe itself fails.
    await files.writeAtomic(confirmedEraseFile, Uint8List(0));
    secrets.values.clear();
    final again = InstallationErase(
      files: files,
      secrets: secrets,
      wipeSecrets: () async => throw StateError('keystore broken'),
      finishLocalReset: () async {},
    );
    expect(await again.resume(), isTrue);
    expect(files.files, isEmpty);
  });

  test(
    'losing the saved inventory does not matter once all is erased',
    () async {
      final files = _Files();
      final secrets = MemorySecretStore();
      final eraser = await erase(secrets, files);
      files.cut = 'inventory';
      await expectLater(eraser.confirm(), throwsStateError);
      expect(files.files, isEmpty);
      expect(secrets.values, isEmpty);
    },
  );

  test('keys that survive a wipe keep the marker', () async {
    final files = MemoryFileStore();
    final secrets = MemorySecretStore();
    final eraser = await erase(secrets, files, wipe: () async {});
    await expectLater(eraser.confirm(), throwsStateError);
    expect(await eraser.isPending, isTrue);
  });

  // QA 1.1.0 m1: an erase cut short finished without saying that the phone may
  // still be listed in its groups.
  group('what an interrupted erase leaves to be said', () {
    const server = (web: false, several: false);

    /// Another process on the same disk, that finishes the erase.
    Future<InstallationErase> resumed(
      MemorySecretStore secrets,
      MemoryFileStore files,
    ) async {
      final next = await erase(secrets, files);
      expect(await next.resume(), isTrue);
      expect(files.files.keys, isNot(contains(confirmedEraseFile)));
      return next;
    }

    test('cut before the departure answers: said once', () async {
      for (final several in [false, true]) {
        final files = MemoryFileStore();
        final secrets = MemorySecretStore();
        final first = await erase(secrets, files);
        await expectLater(
          first.leaveBeforeSweep<void>(
            () async => throw StateError('killed'),
            ifCut: (web: false, several: several),
          ),
          throwsStateError,
        );
        final next = await resumed(secrets, files);
        expect(next.takeNotice(), (web: false, several: several));
        expect(next.takeNotice(), isNull);
      }
    });

    for (final (label, answer) in [
      ('complete', null),
      ('unconfirmed', server),
      ('a web still paired', (web: true, several: true)),
    ]) {
      test('cut in the sweep after the departure: $label', () async {
        final files = MemoryFileStore();
        final secrets = MemorySecretStore();
        final first = await erase(secrets, files);
        await first.leaveBeforeSweep<void>(
          () async {},
          ifCut: server,
          after: (_) => answer,
        );
        final next = await resumed(secrets, files);
        expect(next.takeNotice(), answer);
      });
    }

    test('with nothing to leave nothing is said', () async {
      final files = MemoryFileStore();
      final secrets = MemorySecretStore();
      final first = await erase(secrets, files);
      await first.leaveBeforeSweep<void>(() async {}, after: (_) => null);
      expect((await resumed(secrets, files)).takeNotice(), isNull);
    });

    test('a note that cannot be written stops neither the departure nor the '
        'sweep', () async {
      final files = _Files();
      final secrets = MemorySecretStore();
      final first = await erase(secrets, files);
      files.noNotes = true;
      expect(
        await first.leaveBeforeSweep<int>(
          () async => 1,
          ifCut: server,
          after: (_) => null,
        ),
        1,
      );
      await first.confirm();
      expect(files.files, isEmpty);
      expect(secrets.values, isEmpty);
    });

    test('a marker nobody can read is finished and says nothing', () async {
      for (final bytes in [
        <int>[],
        utf8.encode('{"v":2,"left":7}'),
        [255],
      ]) {
        final files = MemoryFileStore();
        final secrets = MemorySecretStore();
        await files.writeAtomic(confirmedEraseFile, Uint8List.fromList(bytes));
        expect((await resumed(secrets, files)).takeNotice(), isNull);
      }
    });

    test('the note holds no more than what to say', () async {
      final files = MemoryFileStore();
      final secrets = MemorySecretStore();
      final first = await erase(secrets, files);
      await first.leaveBeforeSweep<void>(
        () async {},
        after: (_) => (web: true, several: true),
      );
      expect(jsonDecode(utf8.decode(files.files[confirmedEraseFile]!)), {
        'v': 2,
        'left': 'web',
        'several': true,
      });
    });
  });

  for (final cut in ['enumeration', 'after wipe']) {
    test('installation resumes confirmed erase after $cut', () async {
      final files = _Files();
      final secrets = MemorySecretStore();
      for (final name in [
        _scoped,
        'family.doc',
        'family.index.shadow',
        'families.AAAAAAAAAAAAAAAAAAAAAA.family.manifest.tmp',
        kInstallMarkerFileName,
        'review.json',
      ]) {
        await files.writeAtomic(name, Uint8List.fromList([7]));
      }
      await secrets.write('lock.pin', 'installation');
      await secrets.write(
        'families.AAAAAAAAAAAAAAAAAAAAAA.family.key',
        'family',
      );
      var finishCount = 0;
      InstallationErase installation() => InstallationErase(
        files: files,
        secrets: secrets,
        wipeSecrets: secrets.eraseAllSecrets,
        finishLocalReset: () async {
          finishCount++;
        },
      );
      files.cut = cut;
      await expectLater(installation().confirm(), throwsStateError);
      expect(await files.read(confirmedEraseFile), isNotNull);
      expect(secrets.values, isEmpty);
      expect(await files.read(_scoped), isNotNull);

      files.cut = null;
      final legacy = LegacyFamilyStorage(secrets, files);
      expect(
        await GenerationStore(
          secrets: legacy.secrets,
          files: legacy.files,
        ).recover(),
        isNull,
      );
      expect(await files.read(confirmedEraseFile), isNotNull);
      await installation().resume();
      expect(
        await files.listNames(),
        unorderedEquals([kInstallMarkerFileName, 'review.json']),
      );
      expect(await files.read('review.json'), [7]);
      expect(secrets.values, isEmpty);
      expect(finishCount, 2);
      await installation().resume();
      expect(finishCount, 2);
    });
  }
}
