// A network that does not answer never stops the phone (ADR 0012, phase D):
// the first upload of a group and the upkeep of its recovery copy, the two
// moments in which a round talks to the server with the family in its hands.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/phone_state.dart';
import 'package:regalos/features/family/data/family_index.dart';
import 'package:regalos/features/family/data/family_index_migration.dart'
    show FamilyIndexPublication;
import 'package:regalos/features/groups/application/phone_groups.dart';
import 'package:regalos/features/sync/application/app_sync_v2_local.dart'
    show v2FamilyLockProvider;
import 'package:regalos/features/sync/application/sync_controller.dart';

import '../helpers/groups_harness.dart';
import '../helpers/phone_harness.dart';
import '../sync/sync_harness.dart' show eventually;

/// What the person waits at most: the patience with a request (1 s) and the
/// work of the phone itself, on a busy machine.
const _prompt = Duration(milliseconds: 2500);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<(PhoneHarness, GroupsWorker, String casa, String primos)> two() async {
    final worker = GroupsWorker();
    final phone = PhoneHarness(familyOverrides: worker.overrides);
    addTearDown(() async {
      worker.release();
      await phone.kill();
    });
    await phone.firstGroup();
    final casa = phone.openId;
    final primos = await phone.addGroup('Primos', currentName: 'Casa');
    await phone.addPerson('Leo');
    await phone.actions.switchTo(casa);
    await phone.quiet();
    return (phone, worker, casa, primos);
  }

  Future<T> prompt<T>(Future<T> Function() task, {Duration most = _prompt}) {
    final watch = Stopwatch()..start();
    return task()
        .timeout(
          const Duration(seconds: 6),
          onTimeout: () => fail('it waits for the network'),
        )
        .whenComplete(
          () => expect(watch.elapsed, lessThan(most), reason: 'it waited'),
        );
  }

  final stalls = <String, Future<void> Function(PhoneHarness, GroupsWorker)>{
    'the first upload': (phone, worker) async {
      worker
        ..hold = Completer<void>()
        ..holds = isFirstUpload;
      await phone.startConnecting();
      await eventually(() => worker.waiting > 0, reason: 'the first upload');
    },
    'the upkeep of the recovery copy': (phone, worker) async {
      await phone.connect();
      await phone.outdateRecoveryCopy();
      worker
        ..hold = Completer<void>()
        ..holds = isRecoveryUpload;
      unawaited(phone.family.read(syncControllerProvider.notifier).syncNow());
      await eventually(() => worker.waiting > 0, reason: 'the recovery copy');
    },
  };

  for (final MapEntry(key: name, value: stall) in stalls.entries) {
    group('$name does not answer:', () {
      test('to another group and back, twice', () async {
        final (phone, worker, casa, primos) = await two();
        await stall(phone, worker);
        for (var i = 0; i < 2; i++) {
          expect(
            await prompt(() => phone.actions.switchTo(primos)),
            GroupResult.done,
          );
          expect(phone.people, {'Leo'});
          expect(
            await prompt(() => phone.actions.switchTo(casa)),
            GroupResult.done,
          );
          expect(phone.people, {'Aritz'});
        }
        worker.release();
        await eventually(
          () => !phone.family
              .read(syncControllerProvider.notifier)
              .hasUnsentChanges,
          reason: 'it is sent once there is network',
        );
      });

      test('an edit does not wait for it, and goes with its group', () async {
        final (phone, worker, casa, primos) = await two();
        await stall(phone, worker);
        await prompt(() => phone.addPerson('Nora'));
        expect(phone.people, {'Aritz', 'Nora'});
        // And one that is still being written when the group changes.
        final late_ = phone.addPerson('Sin esperar');
        expect(
          await prompt(() => phone.actions.switchTo(primos)),
          GroupResult.done,
        );
        await late_;
        await phone.kill();
        worker.release();
        // The process can end at once: which one opens then does not matter,
        // what was written does.
        await phone.start();
        await phone.actions.switchTo(primos);
        expect(phone.people, {'Leo'});
        await phone.actions.switchTo(casa);
        expect(phone.people, {'Aritz', 'Nora', 'Sin esperar'});
        await eventually(
          () => !phone.family
              .read(syncControllerProvider.notifier)
              .hasUnsentChanges,
          reason: 'both edits are sent',
        );
      });

      test('a group is added', () async {
        final (phone, worker, _, _) = await two();
        await stall(phone, worker);
        expect(
          await prompt(
            () => phone.actions.create(name: 'Amigos', deviceName: 'Pixel'),
          ),
          GroupResult.done,
        );
        expect(phone.people, isEmpty);
        expect(phone.told.groups, hasLength(3));
      });

      test('a group is renamed, and another removed', () async {
        final (phone, worker, casa, primos) = await two();
        await stall(phone, worker);
        expect(
          await prompt(() => phone.actions.rename(primos, 'Los primos')),
          GroupResult.done,
        );
        await prompt(() => phone.actions.remove(primos, onlyHere: true));
        expect(phone.told.groups.map((g) => g.id), [casa]);
        expect(phone.bytes(where: (n) => n.startsWith('families.')), isEmpty);
        expect(phone.people, {'Aritz'});
      });
    });
  }

  group('something else has the open group in its hands:', () {
    test('it stays, the screen is free and the edit is not lost', () async {
      final (phone, _, casa, primos) = await two();
      final hands = Completer<void>();
      final taken = phone.family
          .read(v2FamilyLockProvider)
          .run(() => hands.future);
      final edit = phone.addPerson('Nora');
      for (final change in [
        () => phone.actions.switchTo(primos),
        () => phone.actions.create(name: 'Amigos', deviceName: 'Pixel'),
        () => phone.actions.rename(primos, 'Los primos'),
      ]) {
        expect(
          await prompt(change, most: const Duration(seconds: 3)),
          GroupResult.failed,
        );
        expect(phone.openId, casa);
        expect(phone.installation.read(phoneSwitchProvider), isNull);
      }
      hands.complete();
      await taken;
      await edit;
      expect(phone.people, {'Aritz', 'Nora'});
      expect(phone.told.groups.map((g) => g.name), ['Casa', 'Primos']);
      expect(await phone.actions.switchTo(primos), GroupResult.done);
      expect(await phone.actions.switchTo(casa), GroupResult.done);
      expect(phone.people, {'Aritz', 'Nora'});
      await phone.quiet();
      expect((await phone.stores.index.operations()).isEmpty, isTrue);
    });

    test('bringing the index up to date does not stop a change of '
        'group', () async {
      final (phone, _, casa, primos) = await two();
      await phone.stores.index.beginChange(inheritedFamilyRoot);
      final hands = Completer<void>();
      final taken = phone.family
          .read(v2FamilyLockProvider)
          .run(() => hands.future);
      final asked = phone.actions.prepareToAdd();
      expect(
        await prompt(
          () => phone.actions.switchTo(primos),
          most: const Duration(seconds: 4),
        ),
        GroupResult.done,
      );
      expect(await asked, FamilyIndexPublication.unavailable);
      hands.complete();
      await taken;
      expect(await phone.actions.switchTo(casa), GroupResult.done);
      await phone.quiet();
      expect((await phone.stores.index.operations()).isEmpty, isTrue);
    });

    test('the index comes up to date as soon as it can be', () async {
      final (phone, _, casa, _) = await two();
      final index = phone.stores.index;
      await index.beginChange(inheritedFamilyRoot);
      final hands = Completer<void>();
      final taken = phone.family
          .read(v2FamilyLockProvider)
          .run(() => hands.future);
      expect(
        await prompt(
          phone.actions.prepareToAdd,
          most: const Duration(seconds: 4),
        ),
        FamilyIndexPublication.unavailable,
      );
      hands.complete();
      await taken;
      // Nobody asks for it again.
      await eventually(
        () async => (await index.operations()).isEmpty,
        timeout: const Duration(seconds: 5),
        reason: 'the index is up to date',
      );
      expect(phone.openId, casa);
    });

    test('a group whose removal was decided is deleted as soon as it can '
        'be, without starting again', () async {
      final (phone, _, casa, primos) = await two();
      bool ofGroup(String name) => name.startsWith('families.');
      final hands = Completer<void>();
      final taken = phone.family
          .read(v2FamilyLockProvider)
          .run(() => hands.future);
      await prompt(
        () => phone.actions.remove(primos, onlyHere: true),
        most: const Duration(seconds: 4),
      );
      expect(phone.bytes(where: ofGroup), isNotEmpty);
      hands.complete();
      await taken;
      await eventually(
        () => phone.bytes(where: ofGroup).isEmpty,
        timeout: const Duration(seconds: 5),
        reason: 'the data of the removed group',
      );
      await phone.quiet();
      expect(phone.told.groups.map((g) => g.id), [casa]);
      expect((await phone.stores.index.operations()).isEmpty, isTrue);
    });

    test('what is noted about the one that was left waits aside', () async {
      final (phone, _, casa, primos) = await two();
      final hands = Completer<void>();
      Future<void>? taken;
      final sub = phone.installation.listen(phoneStateProvider, (_, now) {
        taken ??= now.family
            ?.read(v2FamilyLockProvider)
            .run(() => hands.future);
      });
      expect(await phone.actions.switchTo(primos), GroupResult.done);
      sub.close();
      expect(taken, isNotNull);
      expect(
        await prompt(() => phone.actions.switchTo(casa)),
        GroupResult.done,
      );
      expect((await phone.stores.readIndex()).selected, casa);
      hands.complete();
      await phone.quiet();
      final index = await phone.stores.readIndex();
      expect(index.selected, casa);
      expect(index.entries.map((e) => e.seen), everyElement(isNotNull));
    });
  });
}
