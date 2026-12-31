// A key store can answer «nothing» for a record that it holds. That must not
// pass for «no family», nor for a missing local key: both would end up writing
// over a family that is still there.
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/fresh_install.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/data/generation_storage.dart';
import 'package:regalos/features/family/data/generation_store.dart';
import 'package:regalos/features/family/data/recovery_store.dart';
import 'package:regalos/features/settings/application/erase_all.dart';

import '../helpers/memory_stores.dart';
import '../helpers/pump_app.dart' show mockPrefs;
import '../helpers/unread_secret_store.dart';

const _aritz = Recipient(
  id: 'aritz',
  name: 'Aritz',
  colorIndex: 0,
  archived: false,
);

PairingPayload _invitation(String listId) => PairingPayload(
  listId: listId,
  key: FamilyKey.fromBase64Url(
    base64Url.encode(List.filled(32, 3)).replaceAll('=', ''),
  ),
  deviceName: 'Nora',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late UnreadSecretStore secrets;
  late MemoryFileStore files;

  Future<FakePhone> phone() async {
    final phone = FakePhone(
      secrets: secrets,
      files: files,
      prefs: await mockPrefs(),
    );
    addTearDown(phone.dispose);
    return phone;
  }

  FamilyController controller(FakePhone phone) =>
      phone.container.read(familyControllerProvider.notifier);
  Future<FamilyState> loaded(FakePhone phone) =>
      phone.container.read(familyControllerProvider.future);
  FamilyStore store(FakePhone phone) =>
      phone.container.read(familyStoreProvider);

  Map<String, Object> contents() => {
    ...secrets.values,
    for (final file in files.files.entries) file.key: base64Encode(file.value),
  };

  Future<void> createWorks(FakePhone phone) async {
    expect((await loaded(phone)).hasFamily, isFalse);
    await controller(phone).createFamily(deviceName: 'Pixel');
    await controller(phone).upsertRecipient(_aritz);
    phone.restart();
    expect((await loaded(phone)).view.recipients.single.name, 'Aritz');
  }

  setUp(() {
    secrets = UnreadSecretStore();
    files = MemoryFileStore();
  });

  // A family in the original namespace, and one with its own (a v1 join).
  for (final joined in [false, true]) {
    group(joined ? 'a joined family' : 'a family created here', () {
      late String prefix;

      setUp(() async {
        final first = await phone();
        await loaded(first);
        if (joined) {
          await controller(first)
              .joinFamily(payload: _invitation('lista'), deviceName: 'Leo');
        } else {
          await controller(first).createFamily(deviceName: 'Pixel');
        }
        await controller(first).upsertRecipient(_aritz);
        prefix = await legacyFamilyPrefix(secrets);
        expect(prefix.isEmpty, !joined);
        // Leave only what a start leaves, so contents() can be compared.
        first.restart();
        await loaded(first);
      });

      test(
        'normal use only takes the inventory of the startup sweep',
        () async {
          secrets.lists = 0;
          final p = await phone();
          expect((await loaded(p)).hasFamily, isTrue);
          expect(secrets.lists, 1);
          await controller(p).upsertRecipient(
            const Recipient(
              id: 'nora',
              name: 'Nora',
              colorIndex: 1,
              archived: false,
            ),
          );
          await store(p).load();
          expect(secrets.lists, 1);
        },
      );

      for (final key in ['family.identity', 'family.localKey', 'family.key']) {
        test('$key missing once goes unnoticed', () async {
          final before = contents();
          secrets.unread['$prefix$key'] = 1;
          final p = await phone();
          final family = await loaded(p);
          expect(family.hasFamily, isTrue);
          expect(family.view.recipients.single.name, 'Aritz');
          expect(contents(), before);
        });

        test('$key missing for a while is an error that recovers', () async {
          final before = contents();
          secrets.unread['$prefix$key'] = kAlways;
          final p = await phone();
          await expectLater(loaded(p), throwsA(isA<FamilyStoreException>()));
          await expectLater(
            controller(p).createFamily(deviceName: 'Otro'),
            throwsA(isA<FamilyStoreException>()),
          );
          await expectLater(
            controller(p).joinFamily(payload: _invitation('otra')),
            throwsA(isA<FamilyStoreException>()),
          );
          await expectLater(
            p.container
                .read(generationStoreProvider)
                .recoverySource(replaceExisting: true),
            throwsA(isA<FamilyStoreException>()),
          );
          expect(contents(), before);

          secrets.unread.clear();
          p.container.invalidate(familyControllerProvider);
          expect((await loaded(p)).view.recipients.single.name, 'Aritz');
          expect(contents(), before);
        });
      }

      test('an identity that cannot be confirmed is not «no family»', () async {
        final before = contents();
        secrets
          ..unread['${prefix}family.identity'] = kAlways
          ..failsToList = true;
        final p = await phone();
        await expectLater(loaded(p), throwsA(isA<FamilyStoreException>()));
        expect(contents(), before);
      });

      test('a save never replaces a local key that reads as missing', () async {
        final p = await phone();
        final doc = (await loaded(p)).doc;
        final before = contents();
        final localKey = '${prefix}family.localKey';

        secrets.unread[localKey] = kAlways;
        await expectLater(
          store(p).saveDoc(doc),
          throwsA(isA<FamilyStoreException>()),
        );
        await expectLater(
          controller(p).upsertRecipient(
            const Recipient(
              id: 'nora',
              name: 'Nora',
              colorIndex: 1,
              archived: false,
            ),
          ),
          throwsA(isA<FamilyStoreException>()),
        );
        expect(contents(), before);

        // The first read and the one under the lock.
        secrets.unread[localKey] = 2;
        await store(p).saveDoc(doc);
        expect(secrets.values[localKey], before[localKey]);
        p.restart();
        expect((await loaded(p)).view.recipients.single.name, 'Aritz');
      });

      for (final failsToList in [false, true]) {
        test('a save without its key leaves the document alone '
            '(${failsToList ? 'no inventory' : 'really gone'})', () async {
          final p = await phone();
          final doc = (await loaded(p)).doc;
          secrets.values.remove('${prefix}family.localKey');
          secrets.failsToList = failsToList;
          final before = contents();
          await expectLater(
            store(p).saveDoc(doc),
            throwsA(isA<FamilyStoreException>()),
          );
          expect(contents(), before);
        });
      }

      test('erasing the family leaves a phone that can start again', () async {
        final p = await phone();
        await loaded(p);
        await p.container.read(eraseAllProvider).eraseLocal();
        expect(secrets.values, isNot(contains('${prefix}family.identity')));
        await createWorks(p);
      });
    });
  }

  test('a pointer that reads as missing is not «no family»', () async {
    final first = await phone();
    await loaded(first);
    await controller(first)
        .joinFamily(payload: _invitation('lista'), deviceName: 'Leo');
    first.restart();
    await loaded(first);
    final before = contents();
    secrets.unread[legacyFamilyNamespaceKey] = kAlways;
    final p = await phone();
    await expectLater(loaded(p), throwsA(isA<FamilyStoreException>()));
    await expectLater(
      controller(p).createFamily(deviceName: 'Otro'),
      throwsA(isA<FamilyStoreException>()),
    );
    expect(contents(), before);
    secrets.unread.clear();
    p.container.invalidate(familyControllerProvider);
    expect((await loaded(p)).identity!.listId, 'lista');
  });

  test('an older family never opens in place of the installed one', () async {
    final first = await phone();
    await loaded(first);
    // Without data: only then can another list take its place in v1.
    await controller(first).createFamily(deviceName: 'Pixel');
    await controller(first)
        .joinFamily(payload: _invitation('lista'), deviceName: 'Leo');
    first.restart();
    expect((await loaded(first)).identity!.listId, 'lista');
    final before = contents();

    secrets.unread[legacyFamilyNamespaceKey] = kAlways;
    final p = await phone();
    await expectLater(loaded(p), throwsA(isA<FamilyStoreException>()));
    await expectLater(
      controller(p).upsertRecipient(_aritz),
      throwsA(isA<FamilyStoreException>()),
    );
    expect(contents(), before);

    secrets.unread.clear();
    secrets.lists = 0;
    p.container.invalidate(familyControllerProvider);
    expect((await loaded(p)).identity!.listId, 'lista');
    expect(secrets.lists, 1);
  });

  group('the recovery journal', () {
    late RecoveryStore journal;
    late Map<String, Object> before;

    setUp(() async {
      journal = RecoveryStore(secrets: secrets, files: files);
      await journal.saveRestore(
        RecoveryJournal(
          operationId: 'A' * 22,
          phase: RecoveryPhase.locating,
          data: {'entropy': 'x'},
        ),
      );
      secrets.values['family.recoveryRestoring'] = 'true';
      before = contents();
    });

    test('is read again when its key reads as missing', () async {
      secrets.unread[recoveryJournalKey] = 1;
      expect((await journal.readRestore())!.phase, RecoveryPhase.locating);
      expect(contents(), before);
    });

    for (final failsToList in [false, true]) {
      test('is never erased while its key may be there '
          '(${failsToList ? 'without' : 'with'} inventory)', () async {
        secrets
          ..unread[recoveryJournalKey] = kAlways
          ..failsToList = failsToList;
        await expectLater(
          journal.readRestore(),
          throwsA(isA<FamilyStoreException>()),
        );
        expect(contents(), before);
        secrets.unread.clear();
        expect((await journal.readRestore())!.phase, RecoveryPhase.locating);
      });
    }

    test('only stops recovery when its key is gone', () async {
      secrets.values.remove(recoveryJournalKey);
      final kept = contents();
      expect(await journal.readRestore(), isNull);
      expect(await journal.hasUnreadableJournal(), isTrue);
      expect(contents(), kept);
      // Its repair, that somebody asks for, sets it aside.
      expect(await journal.replaceUnreadable(), isTrue);
      expect(await journal.hasUnreadableJournal(), isFalse);
      expect(secrets.values, isNot(contains('family.recoveryRestoring')));
      expect(
        files.files.keys.where(
          (name) => name.startsWith(recoveryJournalKeptPrefix),
        ),
        hasLength(1),
      );
    });
  });

  for (final failsToList in [false, true]) {
    test('a new install starts without a family '
        '(${failsToList ? 'without' : 'with'} inventory)', () async {
      secrets.failsToList = failsToList;
      await createWorks(await phone());
    });
  }

  test('a first family cut short before its identity can be created', () async {
    final p = await phone();
    await loaded(p);
    await controller(p).createFamily(deviceName: 'Pixel');
    secrets.values.remove('family.identity');
    p.restart();
    await createWorks(p);
  });

  test(
    'a document without identity nor key does not block a new one',
    () async {
      files.files['family.doc'] = Uint8List(64);
      await createWorks(await phone());
    },
  );

  for (final wiped in [true, false]) {
    test('iPhone: reinstalling over an old keychain starts without a family '
        '(${wiped ? 'wiped' : 'the wipe failed'})', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final old = await phone();
      await loaded(old);
      await controller(old).createFamily(deviceName: 'iPhone');
      await controller(old).upsertRecipient(_aritz);
      files.files.clear(); // Uninstalling takes the files, not the keychain.

      final p = await phone();
      expect(
        await recognizeInstallation(
          prefs: await mockPrefs(),
          files: files,
          wipeSecureStorage: () async {
            if (!wiped) throw StateError('keychain');
            await secrets.eraseAllSecrets();
          },
        ),
        wiped
            ? InstallationRecognition.cleaned
            : InstallationRecognition.pending,
      );
      if (wiped) {
        expect(secrets.values, isEmpty);
      } else {
        // Without a document there is nothing to protect.
        secrets.unread['family.identity'] = kAlways;
        expect((await loaded(p)).hasFamily, isFalse);
        secrets.unread.clear();
        p.restart();
        secrets.values.remove('family.identity');
      }
      debugDefaultTargetPlatformOverride = null;
      await createWorks(p);
    });
  }
}
