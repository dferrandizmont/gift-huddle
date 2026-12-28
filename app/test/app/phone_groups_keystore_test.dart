// ADR 0012 with the key store protections of 1.0.18: a key store that does not
// answer, or answers «nothing» of what it holds, for one group or for the
// index. The other group opens or the app says why, the PIN is asked for, and
// nothing is erased or written over.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/phone_state.dart';
import 'package:regalos/features/family/data/family_index.dart';
import 'package:regalos/features/family/data/family_index_migration.dart';
import 'package:regalos/features/family/data/family_manifest.dart';
import 'package:regalos/features/family/data/family_removal.dart';
import 'package:regalos/features/family/data/family_store.dart'
    show FamilyStoreUnavailable;
import 'package:regalos/features/family/data/generation_storage.dart';
import 'package:regalos/features/family/data/recovery_store.dart';
import 'package:regalos/features/groups/application/phone_groups.dart';
import 'package:regalos/features/lock/application/lock_controller.dart';
import 'package:regalos/features/lock/application/lock_gate_state.dart';

import '../helpers/groups_harness.dart';
import '../helpers/inherited_phone.dart';
import '../helpers/phone_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final unavailable = throwsA(isA<FamilyStoreUnavailable>());

  PhoneHarness harness({InheritedPhone? stores, GroupsWorker? worker}) {
    final phone = PhoneHarness(
      stores: stores,
      familyOverrides: worker?.overrides ?? const [],
    );
    addTearDown(phone.kill);
    return phone;
  }

  /// «Casa» with Aritz and «Primos» with Leo, open, behind a PIN.
  Future<(PhoneHarness, String casa, String primos)> two({
    GroupsWorker? worker,
  }) async {
    final phone = harness(worker: worker);
    await phone.firstGroup();
    final casa = phone.openId;
    final primos = await phone.addGroup('Primos', currentName: 'Casa');
    await phone.addPerson('Leo');
    await phone.setPin();
    await phone.quiet();
    return (phone, casa, primos);
  }

  /// What no failure may change: the lists, their keys and the PIN.
  Map<String, String> vital(PhoneHarness phone) => phone.bytes(
    where: (name) =>
        name == 'lock.pin' ||
        const [
          'family.identity',
          'family.key',
          'family.localKey',
          'family.doc',
          'family.manifest',
          'family.manifestKey',
        ].any(name.endsWith),
  );

  /// Waits for the lock, that is read on its own.
  Future<LockGateContent> gate(PhoneHarness phone) async {
    try {
      await phone.installation.read(lockControllerProvider.future);
    } on Object {
      // The gate says it.
    }
    return phone.gate;
  }

  Future<void> retry(PhoneHarness phone) async {
    await phone.phone.retry();
    await phone.settled();
  }

  group('one group does not answer', () {
    for (final name in ['family.identity', 'family.key', 'family.localKey']) {
      test('$name at start: the PIN first, then the other group opens or '
          'Retry does it', () async {
        final (phone, casa, primos) = await two();
        final before = vital(phone);
        await phone.kill();
        phone.secrets.silent.add('families.$primos.$name');
        await phone.start();
        expect(phone.state.stage, PhoneStage.repair);
        expect(phone.state.repair, PhoneRepair.family);
        expect(await gate(phone), LockGateContent.locked);

        await retry(phone);
        expect(phone.state.stage, PhoneStage.repair);
        expect(await gate(phone), LockGateContent.locked);
        expect(vital(phone), before);

        // The other one, that is healthy, without another PIN.
        await phone.unlock();
        await phone.phone.openOther(casa);
        await phone.settled();
        expect(phone.state.stage, PhoneStage.open);
        expect(phone.people, {'Aritz'});
        expect(phone.gate, LockGateContent.none);

        // Entering the one that does not answer changes nothing.
        expect(await phone.actions.switchTo(primos), GroupResult.broken);
        await phone.quiet();
        expect(phone.openId, casa);
        expect(phone.told.groups, hasLength(2));
        expect(vital(phone), before);

        phone.secrets.silent.clear();
        expect(await phone.actions.switchTo(primos), GroupResult.done);
        expect(phone.people, {'Leo'});
        await phone.quiet();
        expect(vital(phone), before);
      });
    }

    test('Retry opens it as soon as it answers, behind the PIN', () async {
      final (phone, _, primos) = await two();
      final before = vital(phone);
      await phone.kill();
      phone.secrets.silent.add('families.$primos.family.identity');
      await phone.start();
      expect(phone.state.stage, PhoneStage.repair);
      phone.secrets.silent.clear();
      await retry(phone);
      expect(phone.state.stage, PhoneStage.open);
      expect(await gate(phone), LockGateContent.locked);
      await phone.unlock();
      expect(phone.people, {'Leo'});
      expect(vital(phone), before);
    });
  });

  group('the index does not answer', () {
    test('at start and on Retry: the app says it behind the PIN', () async {
      final (phone, _, primos) = await two();
      final before = vital(phone);
      final index = phone.files.files[familyIndexFile];
      await phone.kill();
      phone.secrets.silent.add(familyIndexKey);
      await phone.start();
      for (var i = 0; i < 2; i++) {
        expect(phone.state.repair, PhoneRepair.familyIndex);
        expect(await gate(phone), LockGateContent.locked);
        await retry(phone);
      }
      expect(phone.files.files[familyIndexFile], index);
      phone.secrets.silent.clear();
      await retry(phone);
      expect(phone.state.stage, PhoneStage.open);
      expect(phone.openId, primos);
      expect(phone.told.groups.map((g) => g.name), ['Casa', 'Primos']);
      expect(vital(phone), before);
    });

    test('for one read: nobody notices', () async {
      final (phone, _, primos) = await two();
      await phone.kill();
      var pending = true;
      phone.secrets.fault = (operation, name) {
        phone.secrets.silent.clear();
        if (pending && operation == 'read' && name == familyIndexKey) {
          pending = false;
          phone.secrets.silent.add(name);
        }
      };
      await phone.start();
      expect(pending, isFalse);
      expect(phone.state.stage, PhoneStage.open);
      expect(phone.openId, primos);
    });

    test('for good: its repair, asked for, brings both groups back', () async {
      final (phone, _, _) = await two();
      final before = vital(phone);
      await phone.kill();
      // The key store does hold it, and never answers for the old value.
      final lost = phone.secrets.values[familyIndexKey];
      phone.secrets
        ..silent.add(familyIndexKey)
        ..fault = (operation, name) {
          if (operation == 'after' && name == familyIndexKey) {
            phone.secrets.silent.remove(name);
          }
        };
      await phone.start();
      expect(phone.state.repair, PhoneRepair.familyIndex);
      await phone.phone.rebuildIndex();
      await phone.settled();
      expect(phone.state.stage, PhoneStage.open);
      expect(await gate(phone), LockGateContent.locked);
      expect(phone.told.groups.map((g) => g.name), ['Casa', 'Primos']);
      expect(phone.secrets.values[familyIndexKey], isNot(lost));
      expect(vital(phone), before);
    });

    test('a change does not write over it with another key', () async {
      final (phone, _, primos) = await two();
      final store = phone.stores.index;
      final index = await phone.stores.readIndex();
      await store.beginChange('families.$primos.');
      final before = phone.stores.snapshot();
      phone.secrets.silent.addAll([familyIndexKey, familyOperationsKey]);
      final family = phone.stores.scoped(primos);
      phone.secrets.silent.add('families.$primos.$familyManifestKey');

      await expectLater(store.publish(index.select(primos)), unavailable);
      await expectLater(store.operations(), unavailable);
      await expectLater(store.beginChange(inheritedFamilyRoot), unavailable);
      await expectLater(
        writeFamilyManifest(
          family.secrets,
          family.files,
          FamilyManifest.of(localFamilyId: primos, listId: 'x', alias: ''),
        ),
        unavailable,
      );
      expect(phone.stores.snapshot(), before);
    });
  });

  group('a key store that comes back never opens a list without its PIN', () {
    // Everything reads and lists as empty: also the lock, that then seems not
    // to have been created.
    Future<(PhoneHarness, String, Map<String, String>)> emptied() async {
      final (phone, casa, _) = await two();
      final all = Map.of(phone.secrets.values);
      await phone.kill();
      phone.secrets.values.clear();
      await phone.start();
      expect(phone.state.stage, PhoneStage.repair);
      expect(await gate(phone), LockGateContent.none);
      phone.secrets.values.addAll(all);
      return (phone, casa, all);
    }

    for (final (name, action)
        in <(String, Future<void> Function(PhoneHarness, String))>[
          ('Retry', (phone, _) => phone.phone.retry()),
          ('Rebuild', (phone, _) => phone.phone.rebuildIndex()),
          ('Start again', (phone, _) => phone.phone.startRecoveryAgain()),
          ('Open another group', (phone, casa) => phone.phone.openOther(casa)),
        ]) {
      test(name, () async {
        final (phone, casa, all) = await emptied();
        await action(phone, casa);
        await phone.settled();
        expect(phone.state.stage, PhoneStage.open);
        expect(await gate(phone), LockGateContent.locked);
        for (final MapEntry(:key, :value) in all.entries) {
          if (key.startsWith('family.operations')) continue;
          expect(phone.secrets.values[key], value, reason: key);
        }
      });
    }

    // Only the lock was read too early: by the time the family is there, the
    // key store answers for everything.
    for (final slow in [false, true]) {
      test('the lock reads as never created and the list opens'
          '${slow ? ', before the lock has answered' : ''}', () async {
        final (phone, _, primos) = await two();
        final before = vital(phone);
        await phone.kill();
        phone.secrets.silent.addAll([
          for (final name in phone.secrets.values.keys)
            if (name.startsWith('lock.')) name,
        ]);
        expect(phone.secrets.silent, contains('lock.pin'));
        final answer = Completer<void>();
        phone.secrets.enumerate = () async {
          phone.secrets.enumerate = null;
          final keys = phone.secrets.values.keys
              .where((name) => !name.startsWith('lock.'))
              .toList();
          if (slow) await answer.future;
          phone.secrets.silent.clear();
          return keys;
        };
        final seen = <LockGateContent>[];
        await phone.boot();
        final sub = phone.installation.listen(
          lockGateContentProvider,
          (_, now) => seen.add(now),
        );
        addTearDown(sub.close);
        await phone.phone.start();
        await phone.settled();
        expect(phone.state.stage, PhoneStage.open);
        expect(phone.openId, primos);
        answer.complete();
        await pumpEventQueue();
        expect(await gate(phone), LockGateContent.locked);
        expect(phone.secrets.enumerate, isNull);
        expect(seen, isNot(contains(LockGateContent.none)));
        await phone.unlock();
        expect(phone.gate, LockGateContent.none);
        expect(vital(phone), before);
      });
    }

    test('an owner who has not decided about the PIN is still asked', () async {
      final phone = harness();
      await phone.firstGroup();
      await phone.kill();
      await phone.start();
      expect(phone.state.stage, PhoneStage.open);
      expect(await gate(phone), LockGateContent.setup);
      await phone.setPin();
      expect(phone.gate, LockGateContent.none);
    });

    test('the PIN outlives the last group, also without inventory', () async {
      final phone = harness();
      await phone.firstGroup();
      await phone.setPin();
      await phone.phone.removeOpenFamily(onlyHere: true);
      await phone.settled();
      await phone.kill();
      phone.secrets
        ..silent.add('lock.pin')
        ..enumerate = () async => throw StateError('keychain');
      await phone.start();
      expect(await gate(phone), LockGateContent.error);
      phone.secrets
        ..silent.clear()
        ..enumerate = null;
      await retry(phone);
      expect(await gate(phone), LockGateContent.locked);
    });
  });

  group('removing', () {
    test('a group that is on the server is not erased because its credentials '
        'do not answer', () async {
      for (final name in ['family.syncV2', 'device.keys']) {
        final worker = GroupsWorker();
        final (phone, casa, primos) = await two(worker: worker);
        await phone.connect();
        await phone.actions.switchTo(casa);
        await phone.quiet();
        final before = vital(phone);
        phone.secrets.silent.addAll(
          phone.secrets.values.keys.where(
            (key) => key.startsWith('families.$primos.') && key.endsWith(name),
          ),
        );
        expect(phone.secrets.silent, isNotEmpty);
        await expectLater(
          phone.actions.remove(primos),
          throwsA(isA<FamilyExitUnconfirmed>()),
          reason: name,
        );
        await phone.quiet();
        expect(vital(phone), before, reason: name);
        expect(phone.told.groups, hasLength(2));

        phone.secrets.silent.clear();
        await phone.actions.remove(primos);
        await phone.quiet();
        expect(phone.told.groups.map((g) => g.id), [casa]);
        expect(phone.bytes(where: (n) => n.startsWith('families.')), isEmpty);
        await phone.kill();
      }
    });

    test('a directory that does not answer leaves nothing behind', () async {
      final stores = await inheritedPhone(
        InheritedLayout.managedGeneration,
        v1016: true,
      );
      expect(await stores.migrate(), isTrue);
      final entry = (await stores.readIndex()).entries.single;
      final remover = FamilyRemover(
        secrets: stores.secrets,
        files: stores.files,
        index: stores.index,
        clearPreferences: (_) async {},
      );
      await remover.leave(entry, exit: null, onlyHere: true);
      final decided = (await stores.readIndex()).entries.single;
      stores.secrets.silent.add(generationDirectoryKey);
      await expectLater(
        remover.resume(decided),
        throwsA(isA<FamilyRemovalIncomplete>()),
      );
      expect((await stores.readIndex()).entries, hasLength(1));

      stores.secrets.silent.clear();
      await remover.resume(decided);
      expect((await stores.readIndex()).entries, isEmpty);
      expect(
        [
          ...stores.secrets.values.keys,
          ...stores.files.files.keys,
        ].where((name) => name.startsWith('generation.')),
        isEmpty,
      );
    });

    test('rebuilding never erases a family for the note of another one while '
        'its identity does not answer', () async {
      final stores = await inheritedPhone(
        InheritedLayout.root,
        document: false,
        v1016: true,
      );
      final before = Map.of(stores.secrets.values);
      await stores.index.publish(
        FamilyIndex(selected: null, entries: const []),
      );
      await stores.index.saveRemoval(
        const FamilyRemoval(
          localFamilyId: kArchiveId,
          root: inheritedFamilyRoot,
          listId: 'another-list',
          syncId: null,
          phase: FamilyRemovalPhase.local,
        ),
      );
      stores.secrets.silent.add('family.identity');
      await stores.rebuild();
      expect((await stores.readIndex()).entries, isEmpty);
      for (final MapEntry(:key, :value) in before.entries) {
        expect(stores.secrets.values[key], value, reason: key);
      }
    });
  });

  test('a list that does not answer is not told as damaged', () async {
    final stores = await inheritedPhone(InheritedLayout.root, v1016: true);
    for (final name in ['family.identity', 'family.key', 'family.localKey']) {
      stores.secrets.silent
        ..clear()
        ..add(name);
      expect(await stores.publish(), FamilyIndexPublication.unavailable);
      stores.expectNoIndex();
    }
    stores.secrets.silent.clear();
    expect(await stores.publish(), FamilyIndexPublication.published);
    // Nor does a manifest whose key does not answer give it another id.
    final id = await stores.localId();
    stores.secrets.silent.add(familyManifestKey);
    stores.files.files.remove(familyIndexActiveFile);
    expect(await stores.publish(), FamilyIndexPublication.unavailable);
    stores.secrets.silent.clear();
    expect(await stores.localId(), id);
  });

  test('an older family does not open in the place of the installed one, also '
      'with an unreadable journal', () async {
    final stores = await inheritedPhone(InheritedLayout.restored, v1016: true);
    final old = await inheritedPhone(InheritedLayout.root, listId: 'old-list');
    stores.secrets.values.addAll(old.secrets.values);
    stores.files.files['family.doc'] = old.files.files['family.doc']!;
    await RecoveryStore(
      secrets: stores.secrets,
      files: stores.files,
    ).saveRestore(
      RecoveryJournal(
        operationId: kWorkspaceId,
        phase: RecoveryPhase.active,
        data: const {},
      ),
    );
    stores.secrets.values.remove(recoveryJournalKey);
    stores.secrets.silent.add(generationDirectoryKey);
    final phone = harness(stores: stores);
    await phone.start();
    expect(phone.state.repair, PhoneRepair.family);
    stores.secrets.silent.clear();
    await retry(phone);
    expect(phone.state.stage, PhoneStage.open);
    expect(phone.opened.listId, kInheritedList);
  });
}
