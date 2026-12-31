// A network that does not answer never stops the phone (ADR 0012, phase D):
// the first upload of a group and the upkeep of its recovery copy, the two
// moments in which a round talks to the server with the family in its hands.
import 'dart:async';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/phone_state.dart';
import 'package:regalos/core/prefs/family_preferences.dart';
import 'package:regalos/features/family/data/family_index.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/data/family_index_migration.dart'
    show FamilyIndexPublication;
import 'package:regalos/features/groups/application/phone_groups.dart';
import 'package:regalos/features/sync/application/app_sync_v2_local.dart'
    show v2FamilyLockProvider;
import 'package:regalos/features/sync/application/giving_way.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/data/sync_transport.dart';
import 'package:regalos/features/sync/data/sync_transport_common.dart';
import 'package:regalos/features/sync/data/sync_transport_v2.dart';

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

  test(
    'an ambiguous write limit survives switching groups and restarting',
    () async {
      var now = DateTime.utc(2026, 12, 30, 12);
      await withClock(Clock(() => now), () async {
        final (phone, worker, casa, primos) = await two();
        final first = await phone.connect();
        await phone.actions.switchTo(primos);
        final second = await phone.connect();
        await phone.actions.switchTo(casa);
        worker
          ..limitMethod = 'PUT'
          ..limitNext = ('/lists/$first', 3600);
        await phone.addPerson('Nora');
        await phone.family.read(syncControllerProvider.notifier).syncNow();
        expect(worker.limitNext, isNull);
        worker.requests.clear();
        await phone.actions.switchTo(primos);
        await phone.addPerson('Aritz', id: 'another');
        await phone.family.read(syncControllerProvider.notifier).syncNow();
        await phone.restart();
        await phone.family.read(syncControllerProvider.notifier).syncNow();
        expect(
          worker.requests.where(
            (r) => r.method == 'PUT' && r.path.endsWith('/lists/$second'),
          ),
          isEmpty,
        );
        expect(
          worker.requests.any(
            (r) => r.method == 'GET' && r.path.endsWith('/lists/$second'),
          ),
          isTrue,
        );
        now = now.add(const Duration(hours: 1, seconds: 1));
        await phone.restart();
        await phone.family
            .read(syncControllerProvider.notifier)
            .waitForCurrentSync();
        expect(
          worker.requests.any(
            (r) => r.method == 'PUT' && r.path.endsWith('/lists/$second'),
          ),
          isTrue,
        );
        await phone.actions.switchTo(casa);
        await phone.family.read(syncControllerProvider.notifier).syncNow();
        expect(
          worker.requests.any(
            (r) => r.method == 'PUT' && r.path.endsWith('/lists/$first'),
          ),
          isTrue,
        );
      });
    },
  );

  test(
    'a write limit expires automatically after correcting the clock',
    () async {
      var now = DateTime.utc(2026, 12, 30, 14);
      await withClock(Clock(() => now), () async {
        final (phone, worker, _, _) = await two();
        final id = await phone.connect();
        worker
          ..limitMethod = 'PUT'
        ..limitNext = ('/lists/$id', 60);
      final elapsed = Stopwatch()..start();
        await phone.addPerson('Nora');
        await phone.family.read(syncControllerProvider.notifier).syncNow();
        expect(worker.limitNext, isNull);
        now = now.subtract(const Duration(hours: 2));
        worker.requests.clear();
      await Future<void>.delayed(const Duration(seconds: 55));
        await eventually(
          () => worker.requests.any(
            (r) => r.method == 'PUT' && r.path == '/v2/lists/$id',
          ),
        timeout: const Duration(seconds: 8),
          reason: 'automatic PUT after the real wait',
        );
      expect(elapsed.elapsed, greaterThanOrEqualTo(const Duration(seconds: 60)));
        final prefs = phone.family.read(familyPreferencesProvider);
        final identity = (await phone.family
            .read(familyStoreProvider)
            .readSyncV2())!;
        expect(
          prefs.getString(
            '${FamilyPreferences.rateLimitPrefix}${identity.listId}.write',
          ),
          isNull,
        );
      });
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );

  test('a 401 revocation check gives way to a durable save', () async {
    final (phone, worker, _, _) = await two();
    final id = await phone.connect();
    final path = '/v2/lists/$id';
    worker.tamper = (method, uri, response) =>
        method == 'GET' && uri.path == path
        ? SyncResponse(
            401,
            const {},
            Uint8List.fromList('{"error":"unauthorized"}'.codeUnits),
          )
        : response;
    worker
      ..hold = Completer<void>()
      ..holds = (method, path, _) =>
          method == 'GET' && path.endsWith('/migration');
    final running = phone.family
        .read(syncControllerProvider.notifier)
        .syncNow();
    try {
      await eventually(() => worker.waiting > 0, reason: 'revocation check');
      await prompt(() => phone.addPerson('Nora'));
      expect(
        (await phone.family.read(familyStoreProvider).load())!
            .doc
            .collections['recipients'],
        contains('Nora'),
      );
    } finally {
      worker.release();
      await running;
    }
  });

  for (final otherPhone in [false, true]) {
    test(
      'a read limit in one group allows departure from another ($otherPhone)',
      () async {
        final (phone, worker, casa, primos) = await two();
        final first = await phone.connect();
        await phone.actions.switchTo(primos);
        final second = await phone.connect();
        final store = phone.family.read(familyStoreProvider);
        final self = (await store.readSyncV2())!.deviceId;
        if (otherPhone) {
          worker.addCredentialForTesting(
            second,
            'leo-phone',
            Uint8List(32),
            advanceVersion: true,
          );
        }
        await phone.actions.switchTo(casa);
        worker
          ..limitMethod = 'GET'
          ..limitNext = ('/lists/$first', 3600);
        await phone.family.read(syncControllerProvider.notifier).syncNow();
        expect(worker.limitNext, isNull);
        await phone.restart();
        await phone.actions.switchTo(primos);
        await phone.family.read(syncControllerProvider.notifier).stopSyncing();
        expect(worker.hasList(second), otherPhone);
        if (otherPhone) expect(worker.devicesOf(second)[self], isTrue);
        expect(worker.hasList(first), isTrue);
      },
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

  for (final (method, path) in [
    ('GET', '/v2/lists/aritz/migration'),
    ('PUT', '/v2/lists/aritz/migration/inventory'),
  ]) {
    test('a held migration $method gives way to a durable save', () async {
      final (phone, worker, _, _) = await two();
      final lock = phone.family.read(v2FamilyLockProvider);
      final wire =
          givingWay(worker.recorded, lock, migration: true) as SyncV2Client;
      worker
        ..hold = Completer<void>()
        ..holds = (actualMethod, actualPath, _) =>
            actualMethod == method && actualPath == path;
      final running = lock.run(
        () => wire.sendRequest(method, wire.base.resolve(path)),
      );
      final gaveWay = expectLater(
        running,
        throwsA(
          isA<SyncTransportException>().having(
            (error) => error.failure,
            'failure',
            SyncFailure.network,
          ),
        ),
      );
      await eventually(
        () => worker.waiting > 0,
        reason: 'migration on the wire',
      );
      try {
        await prompt(() => phone.addPerson('Nora'));
        final store = phone.family.read(familyStoreProvider);
        expect(
          (await store.load())!.doc.collections['recipients'],
          contains('Nora'),
        );
        await phone.restart();
        expect(phone.people, contains('Nora'));
        await gaveWay;
      } finally {
        worker.release();
      }
    });
  }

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
