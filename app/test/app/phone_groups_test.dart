// ADR 0012, phase D: several groups on one phone. Adding, switching, renaming
// and removing, with cuts at every write and with a round in flight.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:regalos/app/phone_state.dart';
import 'package:regalos/core/prefs/family_preferences.dart';
import 'package:regalos/core/sync/envelope.dart'
    show encodeBase64Url, kFileEnvelopeVersion, seal;
import 'package:regalos/core/sync/hlc.dart' show HlcClock, kMaxHlcDrift;
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/self_person_gate.dart';
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/family/data/family_index.dart';
import 'package:regalos/features/family/data/family_index_migration.dart';
import 'package:regalos/features/family/data/family_manifest.dart';
import 'package:regalos/features/family/data/family_removal.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/data/generation_store.dart';
import 'package:regalos/features/family/data/generation_storage.dart'
    show confirmedEraseFile, generationDirectoryKey;
import 'package:regalos/features/groups/application/groups_view_provider.dart';
import 'package:regalos/features/groups/application/group_join.dart';
import 'package:regalos/features/groups/application/phone_groups.dart';
import 'package:regalos/features/lock/application/lock_gate_state.dart';
import 'package:regalos/features/settings/application/erase_all.dart';
import 'package:regalos/features/settings/application/installation_erase.dart';
import 'package:regalos/features/sharing/application/incoming_share.dart';
import 'package:regalos/features/sharing/application/share_service.dart';
import 'package:regalos/features/sync/application/pairing_v2_controller.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/data/http_sync_clock.dart';
import 'package:regalos/features/sync/data/sync_config.dart';
import 'package:regalos/features/sync/data/sync_transport_common.dart';
import 'package:regalos/features/sync/domain/sync_status.dart';
import 'package:regalos/features/sync/presentation/removed_phone.dart';

import '../helpers/groups_harness.dart';
import '../helpers/inherited_phone.dart';
import '../helpers/joining_harness.dart';
import '../helpers/phone_harness.dart';
import '../sync/sync_harness.dart' show eventually;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  PhoneHarness harness({InheritedPhone? stores, GroupsWorker? worker}) {
    final phone = PhoneHarness(
      stores: stores,
      familyOverrides: worker?.overrides ?? const [],
    );
    addTearDown(phone.kill);
    return phone;
  }

  /// «Casa» with Aritz and «Primos» with Leo, open.
  Future<(PhoneHarness, String casa, String primos)> two({
    GroupsWorker? worker,
  }) async {
    final phone = harness(worker: worker);
    await phone.firstGroup();
    final casa = phone.openId;
    final primos = await phone.addGroup('Primos', currentName: 'Casa');
    await phone.addPerson('Leo');
    return (phone, casa, primos);
  }

  group('sending before removal', () {
    test(
      'a crash before the first upload still leaves an unsent edit',
      () async {
        var now = DateTime.utc(2026, 12, 30, 12);
        await withClock(Clock(() => now), () async {
          final worker = GroupsWorker(timing: const SyncTiming());
          final (phone, casa, other) = await two(worker: worker);
          await phone.actions.switchTo(casa);
          await phone.addPerson('Nora');
          await phone.family
              .read(selfPersonGateActionsProvider)
              .choose('Aritz');
          final id = await phone.connect();
          await phone.addPerson('Leo');
          expect(phone.prefs.getString('sync.unsent'), isNull);
          worker
            ..limitMethod = 'PUT'
            ..limitNext = ('/lists/$id', 3600);
          await phone.restart();
          final sync = phone.family.read(syncControllerProvider.notifier);
          await sync.waitForCurrentSync();
          expect(sync.hasUnsentChanges, isTrue);
          await phone.restart();
          await expectLater(
            phone.actions.remove(casa),
            throwsA(isA<FamilyExitUnconfirmed>()),
          );
          expect(phone.people, contains('Leo'));
          expect(
            worker.requests.where(
              (r) => r.method == 'DELETE' || r.path.endsWith('/revoke'),
            ),
            isEmpty,
          );
          now = now.add(const Duration(hours: 1, seconds: 1));
          worker.requests.clear();
          await phone.restart();
          await phone.actions.remove(casa);
          expect(phone.told.groups.map((group) => group.id), [other]);
          final upload = worker.requests.indexWhere(
            (r) => r.method == 'PUT' && r.path.endsWith('/lists/$id'),
          );
          final departure = worker.requests.indexWhere(
            (r) => r.method == 'DELETE' || r.path.endsWith('/revoke'),
          );
          expect(upload, greaterThanOrEqualTo(0));
          expect(departure, greaterThan(upload));
        });
      },
    );

    test(
      'service time keeps a fast phone from publishing future stamps',
      () async {
        var now = DateTime.utc(2026, 12, 30, 12);
        final serviceTime = now;
        var cached = false;
        final date = DateFormat("EEE, dd MMM yyyy HH:mm:ss 'GMT'", 'en_US');
        await withClock(Clock(() => now), () async {
          final worker = GroupsWorker(timing: const SyncTiming())
            ..serverClock = HttpSyncClock()
            ..tamper = (method, uri, r) => SyncResponse(r.status, {
              ...r.headers,
              'date': date.format(serviceTime),
              if (cached) 'age': '1',
            }, r.body);
          final phone = harness(worker: worker);
          await phone.firstGroup();
          await phone.family
              .read(selfPersonGateActionsProvider)
              .choose('Aritz');
          final id = await phone.connect();
          final version = worker.versionOf(id);
          now = serviceTime.add(const Duration(days: 3));
          // A new uncached response establishes that the local clock is ahead.
          await phone.family.read(syncControllerProvider.notifier).syncNow();
          await phone.addPerson('Leo');
          await phone.family.read(syncControllerProvider.notifier).syncNow();
          expect(worker.versionOf(id), version);
          await phone.restart();
          expect(phone.people, contains('Leo'));
          now = serviceTime;
          cached = true;
          await phone.family.read(syncControllerProvider.notifier).syncNow();
          expect(worker.versionOf(id), greaterThan(version!));
          final stamps = phone.opened.doc
              .record(Collections.recipients, 'Leo')!
              .fields
              .values;
          expect(
            stamps.every(
              (field) =>
                  field.stamp.millis <=
                  serviceTime.add(kMaxHlcDrift).millisecondsSinceEpoch,
            ),
            isTrue,
          );
        });
      },
    );

    test(
      'a clock-held edit blocks removal after restart until it is sent',
      () async {
        final start = DateTime.utc(2026, 12, 28);
        var now = start;
        await withClock(Clock(() => now), () async {
          final worker = GroupsWorker(timing: const SyncTiming());
          final phone = harness(worker: worker);
          await phone.firstGroup();
          final group = phone.openId;
          await phone.addPerson('Nora');
          await phone.family
              .read(selfPersonGateActionsProvider)
              .choose('Aritz');
          final syncId = await phone.connect();
          SyncController sync() =>
              phone.family.read(syncControllerProvider.notifier);
          await sync().waitForCurrentSync();

          final eligible = start.add(const Duration(hours: 1));
          now = eligible.add(kMaxHlcDrift);
          await phone.addPerson('Leo');
          now = start;
          await sync().syncNow();
          expect(
            phone.family.read(syncControllerProvider).uploadEligibleAt?.toUtc(),
            eligible,
          );
          expect(phone.prefs.getString('sync.unsent'), phone.opened.listId);
          expect(sync().hasUnsentChanges, isTrue);

          await phone.restart();
          worker.requests.clear();
          await expectLater(
            phone.actions.remove(group),
            throwsA(isA<FamilyExitUnconfirmed>()),
          );
          expect(phone.people, {'Aritz', 'Nora', 'Leo'});
          expect(worker.hasList(syncId), isTrue);
          expect(
            worker.requests.any(
              (r) => r.method == 'DELETE' || r.path.endsWith('/revoke'),
            ),
            isFalse,
          );

          now = eligible.add(const Duration(seconds: 1));
          await sync().syncNow();
          expect(sync().hasUnsentChanges, isFalse);
          expect(phone.prefs.getString('sync.unsent'), isNull);
          expect(
            phone.family.read(syncControllerProvider).uploadEligibleAt,
            isNull,
          );
        });
      },
    );

    for (final scenario in ['debounced', 'retrying', 'closed']) {
      test('sends a $scenario edit before leaving', () async {
        final worker = GroupsWorker(timing: const SyncTiming());
        final phone = harness(worker: worker);
        await phone.firstGroup();
        final casa = phone.openId;
        final other = await phone.addGroup('Primos', currentName: 'Casa');
        await phone.actions.switchTo(casa);
        await phone.addPerson('Nora');
        await phone.family.read(selfPersonGateActionsProvider).choose('Aritz');
        final syncId = await phone.connect();
        final sync = phone.family.read(syncControllerProvider.notifier);
        await sync.waitForCurrentSync();
        if (scenario != 'debounced') worker.offline = true;
        expect(
          await phone.controller.upsertGift(
            const Gift(
              id: 'book',
              recipientId: 'Nora',
              title: 'Un libro',
              status: GiftStatus.idea,
              rawStatus: 'idea',
              surprise: false,
              year: 2026,
            ),
          ),
          isTrue,
        );
        if (scenario != 'debounced') await sync.syncNow();
        expect(sync.hasUnsentChanges, isTrue);
        if (scenario == 'closed') {
          expect(await phone.actions.switchTo(other), GroupResult.done);
          await phone.quiet();
          expect(phone.told.groups.first.seen?.sync, 'pendingChanges');
          worker.failNextGet = '/v2/lists/$syncId';
        }
        worker.offline = false;
        worker.requests.clear();
        await phone.actions.remove(casa);
        expect(phone.told.groups.map((group) => group.id), [other]);
        final requests = worker.requests
            .where((request) => request.path.contains(syncId))
            .map((r) => (method: r.method, path: r.path))
            .toList();
        final upload = requests.indexWhere(
          (r) => r.method == 'PUT' && r.path.endsWith('/lists/$syncId'),
        );
        final exit = requests.indexWhere(
          (r) => r.method == 'DELETE' || r.path.endsWith('/revoke'),
        );
        expect(upload, greaterThanOrEqualTo(0), reason: '$requests');
        expect(exit, greaterThan(upload), reason: '$requests');
      });
    }

    test(
      'an upload with no answer keeps the changes and does not leave',
      () async {
        final worker = GroupsWorker(
          timing: const SyncTiming(removalFlush: Duration(seconds: 2)),
        );
        final phone = harness(worker: worker);
        await phone.firstGroup();
        final group = phone.openId;
        final syncId = await phone.connect();
        await phone.addPerson('Nora');
        worker
          ..requests.clear()
          ..hold = Completer<void>()
          ..holds = (method, path, _) =>
              method == 'PUT' && path.endsWith('/lists/$syncId');
        try {
          await expectLater(
            phone.actions.remove(group).timeout(const Duration(seconds: 5)),
            throwsA(isA<FamilyExitUnconfirmed>()),
          );
          expect(phone.openId, group);
          expect(phone.people, contains('Nora'));
          expect(worker.requests.any((r) => r.method == 'DELETE'), isFalse);
        } finally {
          worker.release();
        }
      },
    );
  });

  test('recovery share cleanup runs once across group changes', () async {
    final phone = harness();
    await phone.start();
    expect(phone.exchange.recoveryCleanups, 1);
    await phone.createFamily();
    final casa = phone.openId;
    await phone.addGroup('Primos', currentName: 'Casa');
    await phone.actions.switchTo(casa);
    await phone.quiet();
    expect(phone.exchange.recoveryCleanups, 1);
  });

  group('adding', () {
    test('the second one has its own root, and both names stay here', () async {
      final phone = harness();
      await phone.firstGroup();
      final casa = phone.openId;
      expect(phone.told.hasSeveral, isFalse);
      expect(
        await phone.actions.prepareToAdd(),
        FamilyIndexPublication.published,
      );
      final before = phone.family;
      final primos = await phone.addGroup(' Los  primos ', currentName: 'Casa');
      expect(phone.family, isNot(same(before)));
      expect(phone.state.stage, PhoneStage.open);
      expect(phone.people, isEmpty);
      expect(phone.told.groups.map((g) => g.name), ['Casa', 'Los primos']);
      expect(phone.told.openId, primos);
      expect(primos, isNot(casa));
      expect(phone.told.reserved, 0);
      expect(phone.told.notice, isA<GroupAddedNotice>());
      final index = await phone.stores.readIndex();
      expect(index.selected, primos);
      expect(index.entries.last.root, 'families.$primos.');
      expect((await phone.stores.index.operations()).isEmpty, isTrue);
      // The names never enter a document.
      for (final value in phone.bytes().values) {
        expect(value, isNot(contains('Los primos')));
      }
      await phone.restart();
      expect(phone.openId, primos);
      expect(phone.told.groups.map((g) => g.name), ['Casa', 'Los primos']);
    });

    test(
      'up to four, without repeated names, and two at once are one',
      () async {
        final (phone, _, _) = await two();
        expect(
          await phone.actions.create(name: 'casa ', deviceName: 'Pixel'),
          GroupResult.nameTaken,
        );
        expect(
          await phone.actions.create(name: '  ', deviceName: 'Pixel'),
          GroupResult.failed,
        );
        final results = await Future.wait([
          phone.actions.create(name: 'Amigos', deviceName: 'Pixel'),
          phone.actions.create(name: 'Amigos', deviceName: 'Pixel'),
        ]);
        expect(results, [GroupResult.done, GroupResult.failed]);
        await phone.quiet();
        await phone.addGroup('Trabajo');
        final before = phone.bytes();
        expect(
          await phone.actions.create(name: 'Otro', deviceName: 'Pixel'),
          GroupResult.full,
        );
        expect(phone.told.groups, hasLength(4));
        expect(phone.bytes().keys.toSet(), before.keys.toSet());
      },
    );

    test('every write can be cut, before and after: either there is a whole '
        'second group or no trace of it', () async {
      Future<PhoneHarness> one() async {
        final phone = harness();
        await phone.firstGroup();
        return phone;
      }

      var writes = 0;
      {
        final phone = await one();
        void note(String op, String name) {
          if (op == 'before' || op == 'delete') writes++;
        }

        phone.files.fault = note;
        phone.secrets.fault = note;
        await phone.addGroup('Primos', currentName: 'Casa');
        await phone.kill();
      }
      expect(writes, greaterThan(8));
      final outcomes = <int>{};
      for (var n = 0; n < writes; n++) {
        for (final after in [false, true]) {
          final phone = await one();
          final casa = phone.openId;
          var seen = 0;
          var cut = false;
          void powerLoss(String op, String name) {
            if (op == 'read' || op == 'list') return;
            if (cut) throw StateError('no power');
            final counts = after
                ? op == 'after' || op == 'deleted'
                : op == 'before' || op == 'delete';
            if (counts && seen++ == n) {
              cut = true;
              throw StateError('cut');
            }
          }

          phone.files.fault = powerLoss;
          phone.secrets.fault = powerLoss;
          await phone.actions.create(
            name: 'Primos',
            currentName: 'Casa',
            deviceName: 'Pixel',
          );
          await phone.quiet();
          expect(cut, isTrue, reason: '$n $after');
          phone.files.fault = null;
          phone.secrets.fault = null;
          await phone.restart();
          await phone.quiet();
          final reason = 'write $n, after: $after';
          expect(phone.state.stage, PhoneStage.open, reason: reason);
          final index = await phone.stores.readIndex();
          outcomes.add(index.entries.length);
          expect(
            (await phone.stores.index.operations()).isEmpty,
            isTrue,
            reason: reason,
          );
          final roots = {
            for (final name in phone.bytes().keys)
              ?familyRootOfName(name.split(' ').last),
          };
          expect(roots, {
            for (final e in index.entries)
              if (e.root.isNotEmpty) e.root,
          }, reason: reason);
          expect(phone.told.reserved, 0, reason: reason);
          // The one there was is whole, whatever happened.
          await phone.actions.switchTo(casa);
          expect(phone.people, {'Aritz'}, reason: reason);
          await phone.quiet();
          if (index.entries.length == 1) {
            await phone.addGroup('Primos', currentName: 'Casa');
          }
          await phone.kill();
        }
      }
      expect(outcomes, {1, 2});
    });
  });

  group('switching', () {
    test('same ids on both sides and nothing crosses', () async {
      final (phone, casa, primos) = await two();
      await phone.addPerson('Nora de Primos', id: 'same');
      await phone.actions.switchTo(casa);
      await phone.quiet();
      expect(phone.openId, casa);
      expect(phone.people, {'Aritz'});
      await phone.addPerson('Nora de Casa', id: 'same');
      final other = phone.bytes(where: (n) => n.startsWith('families.'));
      await phone.addPerson('Uno');
      await phone.controller.settleWrites();
      expect(phone.bytes(where: (n) => n.startsWith('families.')), other);
      await phone.actions.switchTo(primos);
      expect(phone.people, {'Leo', 'Nora de Primos'});
      await phone.quiet();
      await phone.restart();
      expect(phone.openId, primos);
      expect(phone.people, {'Leo', 'Nora de Primos'});
    });

    test('the lock does not close, the stage stays open and there is never a '
        'moment without a list', () async {
      final (phone, casa, _) = await two();
      await phone.setPin();
      await phone.quiet();
      final states = <PhoneState>[];
      final gates = <LockGateContent>[];
      final a = phone.installation.listen(
        phoneStateProvider,
        (_, next) => states.add(next),
      );
      final b = phone.installation.listen(
        lockGateContentProvider,
        (_, next) => gates.add(next),
      );
      await phone.actions.switchTo(casa);
      await phone.quiet();
      a.close();
      b.close();
      expect(gates, isEmpty);
      expect(states, isNotEmpty);
      for (final state in states) {
        expect(state.stage, PhoneStage.open);
        expect(state.gate.loading, isFalse);
        expect(
          state.family!.read(familyControllerProvider).value?.identity?.listId,
          (await phone.stores.readIndex()).entries.first.listId,
        );
      }
    });

    test('an edit under way reaches its own group', () async {
      final (phone, casa, primos) = await two();
      phone.files.writeDelay = const Duration(milliseconds: 30);
      final edits = [phone.addPerson('Uno'), phone.addPerson('Dos')];
      await phone.actions.switchTo(casa);
      await Future.wait(edits);
      phone.files.writeDelay = Duration.zero;
      expect(phone.people, {'Aritz'});
      await phone.actions.switchTo(primos);
      expect(phone.people, {'Leo', 'Uno', 'Dos'});
    });

    test('a group that does not open leaves the other as it was, and says '
        'so', () async {
      final (phone, casa, primos) = await two();
      await phone.actions.switchTo(casa);
      await phone.quiet();
      final name = 'families.$primos.family.localKey';
      final key = phone.secrets.values.remove(name)!;
      final family = phone.family;
      final watch = Stopwatch()..start();
      expect(await phone.actions.switchTo(primos), GroupResult.broken);
      // It does not wait for every retry of the provider.
      expect(watch.elapsed, lessThan(const Duration(seconds: 4)));
      expect(phone.family, same(family));
      expect(phone.openId, casa);
      expect(phone.people, {'Aritz'});
      expect(phone.told.notice, isA<GroupBrokenNotice>());
      expect(phone.told.groups.last.broken, isTrue);
      expect(phone.installation.read(phoneSwitchProvider), isNull);
      phone.secrets.values[name] = key;
      expect(await phone.actions.switchTo(primos), GroupResult.done);
      await phone.quiet();
      expect(phone.told.groups.last.broken, isFalse);
      expect(phone.people, {'Leo'});
    });

    test('there and back at once ends where it was asked', () async {
      final (phone, casa, primos) = await two();
      for (var i = 0; i < 5; i++) {
        expect(await phone.actions.switchTo(casa), GroupResult.done);
        expect(phone.people, {'Aritz'});
        expect(await phone.actions.switchTo(primos), GroupResult.done);
        expect(phone.people, {'Leo'});
      }
      await phone.quiet();
      expect((await phone.stores.readIndex()).selected, primos);
    });

    test('with a slow storage it says something only if it takes long, and '
        'the open list stays until the other is whole', () async {
      final (phone, casa, _) = await two();
      await phone.quiet();
      final shown = <bool>[];
      final sub = phone.installation.listen(phoneSwitchProvider, (_, next) {
        if (next != null) shown.add(next.shown);
      });
      final watch = Stopwatch()..start();
      await phone.actions.switchTo(casa);
      final fast = watch.elapsedMilliseconds;
      expect(shown, [false]);
      await phone.quiet();
      shown.clear();
      phone.secrets.readDelay = const Duration(milliseconds: 8);
      phone.files.readDelay = const Duration(milliseconds: 12);
      watch.reset();
      await phone.actions.switchTo(phone.told.groups.last.id);
      final slow = watch.elapsedMilliseconds;
      phone.secrets.readDelay = Duration.zero;
      phone.files.readDelay = Duration.zero;
      sub.close();
      // ignore: avoid_print
      print('switch: $fast ms; with 8 ms per key and 12 ms per file: $slow ms');
      expect(fast, lessThan(250));
      expect(shown.first, isFalse);
    });

    test('costs what that group costs at the start, and going back does not '
        'ask the keychain again', () async {
      final (phone, casa, primos) = await two();
      await phone.quiet();
      final secrets = <String>[];
      final files = <String>[];
      phone.secrets.fault = (op, name) {
        if (op == 'read' || op == 'list') secrets.add('$op $name');
      };
      phone.files.fault = (op, name) {
        if (op == 'read' || op == 'list') files.add('$op $name');
      };
      final remembered = phone.secrets.remembered = {};
      final costs = <String>[];
      for (final id in [casa, primos, casa, primos]) {
        secrets.clear();
        files.clear();
        final before = {...remembered};
        phone.secrets.readDelay = const Duration(milliseconds: 8);
        phone.files.readDelay = const Duration(milliseconds: 2);
        final watch = Stopwatch()..start();
        await phone.actions.switchTo(id);
        final took = watch.elapsedMilliseconds;
        final cold = {
          for (final read in secrets)
            if (read.startsWith('read') && !before.contains(read.substring(5)))
              read,
        };
        costs.add(
          '$took ms, ${secrets.length} keys (${cold.length} new), '
          '${files.length} files',
        );
        phone.secrets.readDelay = Duration.zero;
        phone.files.readDelay = Duration.zero;
        // The names are asked for more than once, and the keychain answers the
        // first time; the inventories are the two that a start also needs.
        expect(secrets.toSet().length, lessThanOrEqualTo(16));
        expect(files.length, lessThanOrEqualTo(12));
        expect(secrets.where((r) => r.startsWith('list')), hasLength(1));
        expect(files.where((r) => r.startsWith('list')), hasLength(1));
        await phone.quiet();
      }
      // ignore: avoid_print
      print('switches there and back:\n${costs.join('\n')}');
      expect(costs.last, contains('(0 new)'));
    });
  });

  group('a round in flight', () {
    test('is discarded, and what it carried waits in its group', () async {
      final worker = GroupsWorker();
      final (phone, casa, primos) = await two(worker: worker);
      final primosSync = await phone.connect();
      await phone.actions.switchTo(casa);
      final casaSync = await phone.connect();
      expect(casaSync, isNot(primosSync));
      await phone.quiet();

      final late_ = worker.hold = Completer<void>();
      await phone.addPerson('Pendiente');
      await eventually(() => worker.waiting > 0, reason: 'a request in flight');
      // Another phone is not waiting for it: nor is this one.
      final watch = Stopwatch()..start();
      expect(await phone.actions.switchTo(primos), GroupResult.done);
      expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
      expect(phone.people, {'Leo'});
      final primosBefore = phone.bytes(where: (n) => n.startsWith('families.'));
      await phone.quiet();
      final casaBefore = phone.bytes(
        where: (n) => !n.startsWith('families.') && !n.startsWith('family.i'),
      );
      worker.hold = null;
      late_.complete();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(
        phone.bytes(
          where: (n) => !n.startsWith('families.') && !n.startsWith('family.i'),
        ),
        casaBefore,
        reason: 'the late answer writes nothing',
      );
      expect(phone.told.notice, isA<GroupPendingNotice>());
      expect(phone.told.groups.first.seen!.sync, 'pendingChanges');
      expect(primosBefore, isNotEmpty);

      await phone.actions.switchTo(casa);
      expect(phone.people, {'Aritz', 'Pendiente'});
      await eventually(
        () => !phone.family
            .read(syncControllerProvider.notifier)
            .hasUnsentChanges,
        reason: 'sent on reopening',
      );
      await phone.kill();
    });

    test('only the open group asks, and each one with its own '
        'credentials', () async {
      final worker = GroupsWorker();
      final (phone, casa, primos) = await two(worker: worker);
      final primosSync = await phone.connect();
      await phone.actions.switchTo(casa);
      final casaSync = await phone.connect();
      await phone.quiet();
      final owner = <String, String>{};
      void check() {
        for (final r in worker.requests) {
          final sync = r.path
              .split('/')
              .firstWhere(
                (p) => p == casaSync || p == primosSync,
                orElse: () => '',
              );
          if (sync.isEmpty || r.credential == null) continue;
          expect(owner.putIfAbsent(r.credential!, () => sync), sync);
        }
      }

      check();
      expect(owner.values.toSet(), {casaSync, primosSync});
      for (var i = 0; i < 4; i++) {
        final target = i.isEven ? primos : casa;
        final mine = i.isEven ? primosSync : casaSync;
        final other = i.isEven ? casaSync : primosSync;
        await phone.addPerson('Persona $i');
        await phone.actions.switchTo(target);
        await phone.quiet();
        await eventually(
          () => worker.requests.isNotEmpty,
          reason: 'some request',
        );
        worker.requests.clear();
        await phone.addPerson('Otra $i');
        await eventually(
          () => !phone.family
              .read(syncControllerProvider.notifier)
              .hasUnsentChanges,
          reason: 'the edit is sent',
        );
        expect(
          worker.requests.where((r) => r.path.contains(other)),
          isEmpty,
          reason: 'the closed one is silent',
        );
        expect(worker.requests.where((r) => r.path.contains(mine)), isNotEmpty);
        check();
        expect(worker.watchers(other), 0);
      }
      await phone.actions.switchTo(casa);
      expect(phone.people.where((p) => p.startsWith('Persona')), {
        'Persona 0',
        'Persona 2',
      });
    });

    test('without network it does not wait, and the change survives a '
        'restart', () async {
      final worker = GroupsWorker();
      final (phone, casa, primos) = await two(worker: worker);
      await phone.actions.switchTo(casa);
      await phone.connect();
      worker.offline = true;
      await phone.addPerson('Sin red');
      await phone.actions.switchTo(primos);
      await phone.quiet();
      await eventually(
        () => phone.told.groups.first.seen?.sync == 'pendingChanges',
        reason: 'noted as pending',
      );
      await phone.restart();
      expect(phone.openId, primos);
      expect(phone.told.groups.first.seen!.sync, 'pendingChanges');
      worker.offline = false;
      await phone.actions.switchTo(casa);
      expect(phone.people, contains('Sin red'));
      // Before the first round starts there is nothing to report either, so
      // wait for the round that confirms it.
      await eventually(
        () =>
            phone.family.read(syncControllerProvider).phase ==
                SyncPhase.synced &&
            !phone.family
                .read(syncControllerProvider.notifier)
                .hasUnsentChanges,
        reason: 'sent',
      );
      await phone.actions.switchTo(primos);
      await phone.quiet();
      await eventually(
        () => phone.told.groups.first.seen!.sync == 'upToDate',
        reason: 'no longer pending',
      );
    });
  });

  group('leaving during Undo', () {
    const gift = Gift(
      id: 'undo-gift',
      recipientId: 'h-Leo',
      title: 'Libro',
      status: GiftStatus.idea,
      rawStatus: 'idea',
      surprise: false,
      year: 2026,
    );

    Future<(PhoneHarness, HostPhone, String home, String shared)> twoWithGift(
      GroupsWorker worker,
    ) async {
      final host = await HostPhone.start(worker);
      await host.phone.container
          .read(familyControllerProvider.notifier)
          .upsertRecipient(
            const Recipient(
              id: 'h-Leo',
              name: 'Leo',
              colorIndex: 0,
              archived: false,
            ),
          );
      final phone = PhoneHarness(familyOverrides: joiningOverrides(worker));
      addTearDown(phone.kill);
      await phone.firstGroup();
      final home = phone.openId;
      final shared = await phone.joinFrom(host);
      expect(
        await phone.join.open(name: 'Primos', currentName: 'Casa'),
        GroupResult.done,
      );
      phone.join.unwatch();
      await phone.quiet();
      final sync = phone.family.read(syncControllerProvider.notifier);
      await sync.acceptSurpriseMigrationNotice();
      expect(await phone.controller.upsertGift(gift), isTrue);
      await sync.syncNow();
      await eventually(() async {
        await host.phone.container
            .read(syncControllerProvider.notifier)
            .syncNow();
        return host.family.doc.record(Collections.gifts, gift.id)?.isDeleted ==
                false &&
            !sync.hasUnsentChanges;
      }, reason: 'the public gift reached the other phone');
      return (phone, host, home, shared);
    }

    String? seen(PhoneHarness phone, String id) =>
        phone.told.groups.singleWhere((g) => g.id == id).seen?.sync;

    DateTime journalTime() => DateTime.fromMillisecondsSinceEpoch(
      DateTime.now().millisecondsSinceEpoch,
    );

    test(
      'an interrupted exit still sends edits made after reopening',
      () async {
        final worker = GroupsWorker(timing: const SyncTiming());
        final (phone, host, _, shared) = await twoWithGift(worker);
        final sid =
            (await phone.family.read(familyStoreProvider).readSyncV2())!.syncId;
        worker
          ..hold = Completer<void>()
          ..holdRequests = true
          ..holds = (method, path, _) =>
              method == 'GET' && path == '/v2/lists/$sid';
        addTearDown(worker.release);
        final interrupted = phone.actions
            .remove(shared)
            .then<void>((_) {}, onError: (Object _) {});
        await eventually(
          () => worker.waiting > 0,
          reason: 'the exit is on hold',
        );
        await phone.restart();
        worker.failNextGet = '/v2/lists/$sid';
        worker.release();
        await interrupted;

        await phone.controller.deleteGift(gift.id);
        await phone.actions.remove(shared);
        await host.phone.container
            .read(syncControllerProvider.notifier)
            .syncNow();
        expect(
          host.family.doc.record(Collections.gifts, gift.id)?.isDeleted,
          isTrue,
        );
      },
    );

    test(
      'removal waits for Undo and sends the deletion after it expires',
      () async {
        var now = journalTime();
        await withClock(Clock(() => now), () async {
          final worker = GroupsWorker(timing: const SyncTiming());
          final (phone, host, _, shared) = await twoWithGift(worker);
          expect(await phone.controller.deleteGiftWithUndo(gift.id), isTrue);
          await expectLater(
            phone.actions.remove(shared),
            throwsA(isA<FamilyExitUnconfirmed>()),
          );
          expect(phone.openId, shared);
          now = now.add(
            FamilyController.undoWindow + const Duration(seconds: 1),
          );
          await phone.actions.remove(shared);
          await host.phone.container
              .read(syncControllerProvider.notifier)
              .syncNow();
          expect(
            host.family.doc.record(Collections.gifts, gift.id)?.isDeleted,
            isTrue,
          );
        });
      },
    );

    for (final interruption in [
      'no receipt',
      '1.1.0 no receipt',
      '1.1.0 receipt',
      '1.1.0 reset prepared',
      '1.1.0 reset activated',
    ]) {
      final legacy = interruption.startsWith('1.1.0');
      final reset = interruption.contains('reset');
      test(
        'an edit after an interrupted departure stays on the phone ($interruption)',
        () async {
          final worker = GroupsWorker(timing: const SyncTiming());
          final (phone, _, home, shared) = await twoWithGift(worker);
          final leaving = (await phone.family
              .read(familyStoreProvider)
              .readSyncV2())!;
          worker
            ..hold = Completer<void>()
            ..holds = (method, path, _) =>
                method == 'POST' && path.endsWith('/${leaving.syncId}/revoke');
          addTearDown(worker.release);
          final interrupted = phone.actions
              .remove(shared)
              .then<void>((_) {}, onError: (Object _) {});
          await eventually(
            () => worker.waiting > 0,
            reason: 'reply held after revocation',
          );
          expect(worker.devicesOf(leaving.syncId)[leaving.deviceId], isTrue);
          if (legacy) {
            phone.secrets.values.removeWhere(
              (key, _) => key.endsWith('family.removalCoverage'),
            );
            await phone.family.read(familyPreferencesProvider).setStringList(
              'sync.offLists',
              [leaving.listId],
            );
          }
          await phone.restart();
          worker.release();
          await interrupted;

          if (reset) {
            final store = phone.family.read(familyStoreProvider);
            await store.confirmDeparture(leaving.syncId);
            final generations = phone.family.read(generationStoreProvider);
            await generations.adoptCurrent();
            final directory = 'families.$shared.$generationDirectoryKey';
            expect(phone.secrets.values, contains(directory));
            final cut = interruption.endsWith('activated') ? 'after' : 'before';
            phone.secrets.fault = (operation, key) {
              if (operation != cut || key != directory) return;
              final saved = jsonDecode(phone.secrets.values[key]!) as Map;
              if (cut == 'before'
                  ? (saved['entries'] as Map).length > 1
                  : saved['active'] != leaving.syncId) {
                throw StateError('cut during local reset');
              }
            };
            try {
              await expectLater(
                generations.startLocalGeneration(),
                throwsStateError,
              );
            } finally {
              phone.secrets.fault = null;
            }
            expect(
              (await generations.journal.read())?.data['localReset'],
              true,
            );
            expect(
              await generations.activeSyncId(),
              cut == 'before' ? leaving.syncId : isNot(leaving.syncId),
            );
            await phone.restart();
          }
          final editing =
              (await phone.family.read(familyStoreProvider).readSyncV2())!
                  .syncId;
          if (reset) expect(editing, isNot(leaving.syncId));
          if (reset) {
            expect(
              await phone.controller.upsertGift(
                const Gift(
                  id: 'undo-gift',
                  recipientId: 'h-Leo',
                  title: 'Libro ilustrado',
                  status: GiftStatus.idea,
                  rawStatus: 'idea',
                  surprise: false,
                  year: 2026,
                ),
              ),
              isTrue,
            );
          } else {
            await phone.controller.deleteGift(gift.id);
          }
          if (interruption == '1.1.0 receipt') {
            // Recreate the disk state left by 1.1.0 after the receipt, before
            // the local generation switch, with an edit made while off.
            await phone.family
                .read(familyStoreProvider)
                .confirmDeparture(leaving.syncId);
            await phone.restart();
          } else if (reset) {
            await phone.restart();
          }
          for (var attempt = 0; attempt < 2; attempt++) {
            await expectLater(
              phone.actions.remove(shared),
              throwsA(isA<FamilyExitUnconfirmed>()),
            );
            if (legacy) {
              expect(
                phone.family
                    .read(familyPreferencesProvider)
                    .getStringList('sync.offLists'),
                contains(leaving.listId),
              );
              expect(
                phone.family.read(syncControllerProvider).phase,
                SyncPhase.disabled,
              );
            }
            await phone.restart();
            expect(phone.openId, shared);
            expect(
              (await phone.family.read(familyStoreProvider).readSyncV2())
                  ?.syncId,
              editing,
            );
          }
          final store = phone.family.read(familyStoreProvider);
          final saved = (await store.load())!.doc.record(
            Collections.gifts,
            gift.id,
          );
          if (reset) {
            expect(saved?.isDeleted, isFalse);
            expect(saved?['title'], 'Libro ilustrado');
          } else {
            expect(saved?.isDeleted, isTrue);
          }
          expect(phone.openId, shared);
          await phone.actions.remove(shared, onlyHere: true);
          expect(phone.openId, home);
        },
      );
    }

    test('a failed local removal decision lets the group be edited', () async {
      final worker = GroupsWorker(timing: const SyncTiming());
      final (phone, _, _, shared) = await twoWithGift(worker);
      final leaving = (await phone.family
          .read(familyStoreProvider)
          .readSyncV2())!;
      var failed = false;
      phone.files.fault = (operation, name) {
        if (operation == 'before' &&
            name.endsWith(familyOperationsFile) &&
            worker.devicesOf(leaving.syncId)[leaving.deviceId] == true) {
          failed = true;
          throw StateError('interrupted local removal decision');
        }
      };
      await expectLater(phone.actions.remove(shared), throwsStateError);
      phone.files.fault = null;
      expect(failed, isTrue);
      expect(phone.openId, shared);
      expect(await phone.controller.deleteGiftWithUndo(gift.id), isTrue);
    });

    test('a hurried switch and restart leave time to undo', () async {
      var now = journalTime();
      await withClock(Clock(() => now), () async {
        final worker = GroupsWorker();
        final (phone, host, home, shared) = await twoWithGift(worker);
        final deadline = now.add(FamilyController.undoWindow);
        expect(await phone.controller.deleteGiftWithUndo(gift.id), isTrue);
        expect(
          phone.family
              .read(groupsViewProvider)!
              .groups
              .singleWhere((g) => g.id == shared)
              .sync
              .name,
          'pendingChanges',
        );

        now = now.add(const Duration(seconds: 2));
        expect(await phone.actions.switchTo(home), GroupResult.done);
        await phone.actions.closeOthers();
        await phone.quiet();
        expect(seen(phone, shared), 'pendingChanges');
        expect(phone.told.notice, isA<GroupPendingNotice>());
        expect(
          host.family.doc.record(Collections.gifts, gift.id)?.isDeleted,
          isFalse,
        );

        now = deadline.subtract(const Duration(seconds: 4));
        await phone.restart();
        expect(phone.openId, home);
        expect(seen(phone, shared), 'pendingChanges');
        expect(await phone.actions.switchTo(shared), GroupResult.done);
        expect(
          (await phone.controller.visiblePendingGiftDeletes(
            reopenedOnly: true,
          ))[gift.id],
          deadline,
        );
        expect(await phone.controller.undoDeleteGift(gift.id), isTrue);
        expect(
          (await phone.controller.currentPersonView())!.giftRecord(gift.id),
          isNotNull,
        );
        await eventually(
          () => seen(phone, shared) == 'upToDate',
          reason: 'Undo resolved the previously pending work',
        );
      });
    });

    test(
      'an expired intent survives offline and clears after confirmed upload',
      () async {
        var now = journalTime();
        await withClock(Clock(() => now), () async {
          final worker = GroupsWorker();
          final (phone, host, home, shared) = await twoWithGift(worker);
          final keys = (await phone.family
              .read(deviceKeysStoreProvider)
              .read())!;
          final bearer = 'Bearer ${encodeBase64Url(keys.serviceCredential)}';
          int guestRequests() =>
              worker.requests.where((r) => r.credential == bearer).length;
          final deadline = now.add(FamilyController.undoWindow);
          expect(await phone.controller.deleteGiftWithUndo(gift.id), isTrue);
          worker.offline = true;
          now = now.add(const Duration(seconds: 2));
          expect(await phone.actions.switchTo(home), GroupResult.done);
          await phone.quiet();
          expect(seen(phone, shared), 'pendingChanges');

          final requestsBefore = guestRequests();
          now = deadline.add(const Duration(seconds: 1));
          await Future<void>.delayed(const Duration(milliseconds: 100));
          expect(guestRequests(), requestsBefore);
          await phone.restart();
          expect(seen(phone, shared), 'pendingChanges');
          expect(await phone.actions.switchTo(shared), GroupResult.done);
          await eventually(
            () =>
                phone.opened.doc
                    .record(Collections.gifts, gift.id)
                    ?.isDeleted ==
                true,
            reason: 'the expired intent became a tombstone',
          );
          expect(await phone.controller.undoDeleteGift(gift.id), isFalse);
          expect(seen(phone, shared), 'pendingChanges');
          expect(
            host.family.doc.record(Collections.gifts, gift.id)?.isDeleted,
            isFalse,
          );

          expect(await phone.actions.switchTo(home), GroupResult.done);
          await phone.quiet();
          await phone.restart();
          expect(seen(phone, shared), 'pendingChanges');
          expect(await phone.actions.switchTo(shared), GroupResult.done);
          expect(
            phone.opened.doc.record(Collections.gifts, gift.id)?.isDeleted,
            isTrue,
          );

          worker.offline = false;
          final sync = phone.family.read(syncControllerProvider.notifier);
          await eventually(() async {
            await sync.syncNow();
            await host.phone.container
                .read(syncControllerProvider.notifier)
                .syncNow();
            return host.family.doc
                        .record(Collections.gifts, gift.id)
                        ?.isDeleted ==
                    true &&
                seen(phone, shared) == 'upToDate';
          }, reason: 'the server confirmed the tombstone');
          expect(phone.told.notice, isNot(isA<GroupPendingNotice>()));
          expect(
            (await phone.controller.currentPersonView())!.giftRecord(gift.id),
            isNull,
          );
        });
      },
    );

    test('a failed tombstone write during the drain stays pending', () async {
      var now = journalTime();
      await withClock(Clock(() => now), () async {
        final worker = GroupsWorker();
        final (phone, _, home, shared) = await twoWithGift(worker);
        expect(await phone.controller.deleteGiftWithUndo(gift.id), isTrue);
        now = now.add(FamilyController.undoWindow);
        var attempts = 0;
        phone.files.fault = (operation, name) {
          if (operation == 'before' &&
              name.startsWith('families.$shared.') &&
              name.endsWith('family.doc')) {
            attempts++;
            throw StateError('tombstone write failed');
          }
        };
        expect(await phone.actions.switchTo(home), GroupResult.done);
        await eventually(
          () => attempts > 0,
          timeout: const Duration(seconds: 3),
          reason: 'the drain attempted the expired delete',
        );
        await phone.quiet();
        expect(seen(phone, shared), 'pendingChanges');
        phone.files.fault = null;

        expect(await phone.actions.switchTo(shared), GroupResult.done);
        await eventually(
          () =>
              phone.opened.doc.record(Collections.gifts, gift.id)?.isDeleted ==
              true,
        );
        expect(await phone.controller.undoDeleteGift(gift.id), isFalse);
      });
    });
  });

  group('renaming', () {
    Future<(PhoneHarness, String)> namingPair() async {
      final worker = GroupsWorker();
      final host = await HostPhone.start(worker);
      final phone = PhoneHarness(familyOverrides: joiningOverrides(worker));
      addTearDown(phone.kill);
      await phone.firstGroup();
      expect(
        await phone.actions.rename(phone.openId, 'Casa'),
        GroupResult.done,
      );
      final joined = await phone.joinFrom(host);
      await phone.quiet();
      return (phone, joined);
    }

    for (final cutAfter in [false, true]) {
      test('a cut ${cutAfter ? 'after' : 'before'} the index write leaves one '
          'complete set of names', () async {
        final (phone, _) = await namingPair();
        final current = phone.openId;
        var cut = false;
        phone.files.fault = (operation, name) {
          if (operation == 'read' || operation == 'list') return;
          if (name == familyIndexFile &&
              operation == (cutAfter ? 'after' : 'before')) {
            cut = true;
          }
          if (cut) throw StateError('power cut');
        };
        expect(
          await phone.join.open(name: 'Nora', currentName: 'Trabajo'),
          GroupResult.failed,
        );
        expect(cut, isTrue);
        final names = cutAfter ? ['Trabajo', 'Nora'] : ['Casa', 'Nuevo'];
        expect(
          (await phone.stores.readIndex()).entries.map((e) => e.alias),
          names,
        );
        expect(phone.told.groups.map((g) => g.name), names);
        phone.files.fault = null;
        await phone.restart();
        await phone.quiet();
        expect(phone.openId, current);
        expect(phone.told.groups.map((g) => g.name), names);
      });
    }

    test(
      'retry repairs a manifest after both names reached the index',
      () async {
        final (phone, joined) = await namingPair();
        final current = phone.openId;
        final root = 'families.$joined.';
        var attempts = 0;
        phone.files.fault = (operation, name) {
          if (operation == 'before' && name == '$root$familyManifestFile') {
            attempts++;
            throw StateError('manifest write failed');
          }
        };
        expect(
          await phone.join.open(name: 'Casa', currentName: 'Trabajo'),
          GroupResult.failed,
        );
        expect(attempts, 1);
        expect(phone.openId, current);
        expect(phone.told.groups.map((g) => g.name), ['Trabajo', 'Casa']);
        expect(phone.joining.groupId, joined);

        phone.files.fault = null;
        expect(
          await phone.join.open(name: 'Casa', currentName: 'Trabajo'),
          GroupResult.done,
        );
        final scoped = phone.stores.scoped(joined);
        final manifest = await FamilyMetadataCipher.prepare(
          scoped.secrets,
          familyManifestFile,
          familyManifestKey,
          allowMissingKey: false,
        );
        expect(
          (await manifest.open(
            (await scoped.files.read(familyManifestFile))!,
          ))['alias'],
          'Casa',
        );
        expect(
          (await phone.stores.open(
            familyManifestFile,
            familyManifestKey,
          ))['alias'],
          'Trabajo',
        );
        expect(phone.openId, joined);
      },
    );

    test('changes the name here and nothing of the group', () async {
      final (phone, casa, primos) = await two();
      await phone.quiet();
      final docs = phone.bytes(where: (n) => n.endsWith('family.doc'));
      expect(await phone.actions.rename(casa, 'Nosotros'), GroupResult.done);
      expect(
        await phone.actions.rename(primos, 'nosotros'),
        GroupResult.nameTaken,
      );
      expect(
        await phone.actions.rename(primos, 'Leo y Nora'),
        GroupResult.done,
      );
      expect(phone.told.groups.map((g) => g.name), ['Nosotros', 'Leo y Nora']);
      expect(phone.bytes(where: (n) => n.endsWith('family.doc')), docs);
      await phone.restart();
      expect(phone.told.groups.map((g) => g.name), ['Nosotros', 'Leo y Nora']);
      // The copy of the name rebuilds a lost index.
      await phone.kill();
      phone.files.files.remove(familyIndexFile);
      await phone.start();
      expect(phone.state.repair, PhoneRepair.familyIndex);
      await phone.phone.rebuildIndex();
      await phone.settled();
      expect(phone.told.groups.map((g) => g.name), ['Nosotros', 'Leo y Nora']);
    });
  });

  group('removing', () {
    test(
      'the open one gives way to the other, and only its bytes go',
      () async {
        final (phone, casa, primos) = await two();
        await phone.setPin();
        await phone.quiet();
        final kept = phone.bytes(
          where: (n) => !n.startsWith('families.') && !n.startsWith('family.i'),
        );
        await phone.actions.remove(primos, onlyHere: true);
        expect(phone.openId, casa);
        expect(phone.people, {'Aritz'});
        expect(phone.told.notice, isA<GroupRemovedNotice>());
        await phone.quiet();
        expect(phone.bytes(where: (n) => n.startsWith('families.')), isEmpty);
        final now = phone.bytes();
        for (final MapEntry(:key, :value) in kept.entries) {
          if (key.contains('family.operations')) continue;
          expect(now[key], value, reason: key);
        }
        expect(phone.told.groups.map((g) => g.id), [casa]);
        await phone.restart();
        expect(phone.gate, LockGateContent.locked);
        expect(phone.told.groups.map((g) => g.id), [casa]);
      },
    );

    test('one that is not open goes without moving the open one', () async {
      final worker = GroupsWorker();
      final (phone, casa, primos) = await two(worker: worker);
      await phone.connect();
      await phone.actions.switchTo(casa);
      await phone.quiet();
      final family = phone.family;
      worker.offline = true;
      await expectLater(
        phone.actions.remove(primos),
        throwsA(isA<FamilyExitUnconfirmed>()),
      );
      expect(phone.family, same(family));
      expect(phone.told.groups.last.leaving, isTrue);
      worker.offline = false;
      // Still whole: it can be opened, and asked again.
      await phone.actions.switchTo(primos);
      expect(phone.people, {'Leo'});
      await phone.actions.switchTo(casa);
      await phone.actions.remove(primos);
      await phone.quiet();
      expect(phone.openId, casa);
      expect(phone.told.groups.map((g) => g.id), [casa]);
      expect(phone.bytes(where: (n) => n.startsWith('families.')), isEmpty);
      expect((await phone.stores.index.operations()).isEmpty, isTrue);
    });

    for (final open in [true, false]) {
      test('one that was never shared goes with the real server, '
          '${open ? 'open' : 'not open'}', () async {
        final edge = EdgeWithoutV1();
        final (phone, casa, primos) = await two(worker: GroupsWorker(v1: edge));
        if (!open) await phone.actions.switchTo(casa);
        await phone.quiet();
        await phone.actions.remove(primos);
        await phone.quiet();
        expect(phone.openId, casa);
        expect(phone.people, {'Aritz'});
        expect(phone.told.groups.map((g) => g.id), [casa]);
        expect(phone.bytes(where: (n) => n.startsWith('families.')), isEmpty);
        expect(edge.requests, isEmpty);
      });
    }

    test('a migrated group can be removed with the retired API', () async {
      final edge = EdgeWithoutV1();
      final worker = GroupsWorker(v1: edge);
      final (phone, casa, shared) = await two(worker: worker);
      final sid = await phone.connect();
      final sync = phone.family.read(syncControllerProvider.notifier);
      sync.setV2Pairing(true);
      await sync.syncNow();
      expect(worker.hasList(sid), isTrue);
      final store = phone.family.read(familyStoreProvider);
      await store.saveLegacyV1({
        'l': (await store.readSyncV2())!.listId,
        'k': phone.controller.familyKey!.toBase64Url(),
        'retirementPending': true,
      });
      await phone.actions.remove(shared);
      await phone.quiet();
      expect(phone.told.groups.map((group) => group.id), [casa]);
      expect(worker.hasList(sid), isFalse);
      expect(edge.requests, isEmpty);
    });

    test(
      'one that never left this phone asks nothing to the network',
      () async {
        final worker = GroupsWorker()..offline = true;
        final (phone, casa, primos) = await two(worker: worker);
        await phone.actions.switchTo(casa);
        await phone.quiet();
        await phone.actions.remove(primos);
        await phone.quiet();
        expect(phone.told.groups.map((g) => g.id), [casa]);
        expect(phone.bytes(where: (n) => n.startsWith('families.')), isEmpty);
      },
    );

    test('the inherited root can go, and the other stays', () async {
      final (phone, casa, primos) = await two();
      await phone.actions.remove(casa, onlyHere: true);
      await phone.quiet();
      expect(phone.openId, primos);
      expect(phone.people, {'Leo'});
      expect(phone.files.files.keys, isNot(contains('family.doc')));
      await phone.restart();
      expect(phone.state.stage, PhoneStage.open);
      expect(phone.people, {'Leo'});
      // And a new one can be added next to it.
      await phone.addGroup('Casa');
      expect(phone.told.groups.map((g) => g.name), ['Primos', 'Casa']);
    });

    test('every write can be cut: the other group is never lost', () async {
      for (final open in [true, false]) {
        var writes = 1;
        for (var n = 0; n < writes; n++) {
          final (phone, casa, primos) = await two();
          if (!open) await phone.actions.switchTo(casa);
          await phone.quiet();
          var seen = 0;
          var cut = false;
          void powerLoss(String op, String name) {
            if (op != 'before' && op != 'delete') return;
            if (cut) throw StateError('no power');
            if (seen++ == n) {
              cut = true;
              throw StateError('cut');
            }
          }

          phone.files.fault = powerLoss;
          phone.secrets.fault = powerLoss;
          try {
            await phone.actions.remove(primos, onlyHere: true);
          } on Object {
            // Told to the person, who can ask again.
          }
          await phone.quiet();
          if (cut) writes = n + 2;
          phone.files.fault = null;
          phone.secrets.fault = null;
          await phone.restart();
          await phone.quiet();
          expect(phone.state.stage, PhoneStage.open, reason: '$open $n');
          await phone.actions.switchTo(casa);
          expect(phone.people, {'Aritz'}, reason: '$open $n');
          if (phone.told.groups.length > 1) {
            await phone.actions.switchTo(primos);
            expect(phone.people, {'Leo'}, reason: '$open $n');
          } else {
            expect(
              phone.bytes(where: (n) => n.startsWith('families.')),
              isEmpty,
              reason: '$open $n',
            );
          }
          await phone.kill();
        }
        expect(writes, greaterThan(4));
      }
    });
  });

  group('while the group is changing', () {
    /// The other group is being loaded; the first one is still on screen.
    Future<void> underWay(PhoneHarness phone) async {
      while (phone.phone.families.prepared == null) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    test(
      'what is removed is what was asked, whichever is open by then',
      () async {
        for (final delay in [Duration.zero, const Duration(milliseconds: 5)]) {
          final (phone, casa, primos) = await two();
          await phone.actions.switchTo(casa);
          await phone.quiet();
          phone.secrets.readDelay = delay;
          // «Casa» is still the open one when it is asked.
          final change = phone.actions.switchTo(primos);
          await underWay(phone);
          final removed = phone.actions.remove(casa, onlyHere: true);
          expect(await change, GroupResult.done);
          await removed;
          await phone.quiet();
          expect(phone.told.groups.map((g) => g.id), [primos]);
          expect(phone.openId, primos);
          expect(phone.people, {'Leo'});
          expect(phone.files.files.keys, isNot(contains('family.doc')));
          await phone.kill();
        }
      },
    );

    test('one that has just become the open one is removed as such', () async {
      final (phone, casa, primos) = await two();
      await phone.actions.switchTo(casa);
      await phone.quiet();
      final change = phone.actions.switchTo(primos);
      await underWay(phone);
      final removed = phone.actions.remove(primos, onlyHere: true);
      expect(await change, GroupResult.done);
      await removed;
      await phone.quiet();
      expect(phone.told.groups.map((g) => g.id), [casa]);
      expect(phone.people, {'Aritz'});
      expect(phone.bytes(where: (n) => n.startsWith('families.')), isEmpty);
    });

    test(
      'the open group removes itself, never the one that comes after',
      () async {
        final (phone, casa, primos) = await two();
        await phone.actions.switchTo(casa);
        await phone.quiet();
        final remove = phone.family.read(familyRemovalProvider)!;
        final change = phone.actions.switchTo(primos);
        await underWay(phone);
        final removed = remove(onlyHere: true)
            .then<Object?>((_) => null, onError: (Object error) => error);
        await change;
        expect(await removed, isStateError);
        await phone.quiet();
        expect(phone.told.groups.map((g) => g.id), [casa, primos]);
      },
    );

    test('there is never a moment with a single group', () async {
      final phone = harness();
      await phone.firstGroup();
      final casa = phone.openId;
      final seen = <(String?, bool)>[];
      void note() {
        final id = phone.told.openId;
        final family = phone.state.family;
        if (family == null) return;
        // As the screens of the new group see it, from their first frame.
        seen.add((id, family.read(phoneGroupsProvider)!.hasSeveral));
      }

      final subs = [
        phone.installation.listen(phoneGroupsProvider, (_, _) => note()),
        phone.installation.listen(phoneStateProvider, (_, _) => note()),
      ];
      await phone.addGroup('Primos', currentName: 'Casa');
      for (final sub in subs) {
        sub.close();
      }
      final primos = phone.openId;
      expect(primos, isNot(casa));
      expect(seen, isNotEmpty);
      final first = seen.indexWhere((e) => e.$2);
      expect(
        seen.skip(first).map((e) => e.$2),
        everyElement(isTrue),
        reason: '$seen',
      );
      expect(seen.where((e) => e.$1 == primos && !e.$2), isEmpty);
      expect(first, lessThan(seen.indexWhere((e) => e.$1 == primos)));
    });
  });

  group('copies from outside', () {
    /// The phone passes it on to the open group a moment later.
    Future<void> send(PhoneHarness phone, Uint8List copy) async {
      await phone.exchange.receive!(copy);
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }

    test('wait one behind another, and follow the phone to the group that is '
        'opened', () async {
      final (phone, casa, primos) = await two();
      await phone.setPin();
      final copies = <Uint8List>[];
      for (final name in ['Uno', 'Dos', 'Tres']) {
        await phone.addPerson(name);
        copies.add(
          Uint8List.fromList(
            await phone.family.read(shareServiceProvider).buildEnvelope(),
          ),
        );
      }
      IncomingShareEvent? told() => phone.family.read(incomingShareProvider);
      Uint8List asked() => (told()! as IncomingNeedsGroup).copy;
      for (final copy in copies) {
        await send(phone, copy);
      }
      expect(asked(), copies[0]);
      phone.family.read(incomingShareProvider.notifier).consume();
      expect(asked(), copies[1]);

      // Without having answered: the next group asks about the same ones.
      final left = phone.family;
      await phone.actions.switchTo(casa);
      expect(phone.family, isNot(same(left)));
      await eventually(() => told() != null, reason: 'the copy is given back');
      expect(asked(), copies[1]);
      // What comes later goes behind, and what happened hides nothing.
      await send(phone, Uint8List.fromList([1, 2, 3]));
      expect(asked(), copies[1]);
      await phone.actions.switchTo(primos);
      final events = <Object?>[];
      await eventually(() => told() != null, reason: 'given back again');
      while (told() != null) {
        final event = told();
        events.add(event is IncomingNeedsGroup ? event.copy : event);
        phone.family.read(incomingShareProvider.notifier).consume();
      }
      expect(events, [copies[1], copies[2]]);
      expect(phone.people, {'Leo', 'Uno', 'Dos', 'Tres'});
    });

    test('as many as fit, and the oldest goes first', () async {
      final (phone, casa, primos) = await two();
      await phone.setPin();
      final original = phone.opened.doc;
      final identity = phone.opened.identity!;
      final stamp = HlcClock(node: identity.node, last: original.maxStamp);
      final copies = <Uint8List>[];
      for (var i = 0; i < 6; i++) {
        final doc = original.set(stamp, Collections.recipients, 'person-$i', {
          'name': 'Nora',
          'colorIndex': i,
          'archived': false,
        });
        final copy = await seal(
          doc: doc.toJson(),
          listId: identity.listId,
          fromNode: identity.node,
          at: '',
          key: phone.controller.familyKey!,
          version: kFileEnvelopeVersion,
          pendingGiftTransfers: const {},
        );
        copies.add(copy);
        await send(phone, copy);
      }
      expect(phone.phone.incomingFileRejections.value, 2);
      expect(phone.opened.doc.toJson(), original.toJson());
      await phone.actions.switchTo(casa);
      final seen = <Uint8List>[];
      final sharing = phone.family.read(incomingShareProvider.notifier);
      IncomingShareEvent? next() => phone.family.read(incomingShareProvider);
      await eventually(() => next() is IncomingNeedsGroup);
      for (var event = next(); event is IncomingNeedsGroup; event = next()) {
        seen.add(event.copy);
        sharing.consume();
      }
      expect(
        seen.map(
          (copy) =>
              copies.indexWhere((candidate) => listEquals(candidate, copy)),
        ),
        [2, 3, 4, 5],
      );
      expect(next(), isNull);
      expect(phone.people, {'Aritz'});
      await phone.actions.switchTo(primos);
      expect(phone.opened.doc.toJson(), original.toJson());
      expect(
        await phone.actions.importInto(primos, seen.last),
        GroupResult.done,
      );
      await eventually(
        () =>
            phone.opened.doc.record(
              Collections.recipients,
              'person-5',
            )?['name'] ==
            'Nora',
      );
      expect(
        phone.opened.doc.record(Collections.recipients, 'person-4'),
        isNull,
      );
    });
  });

  group('«Erase everything»', () {
    /// «Casa», «Primos» and «Amigos», all of them on the server; «Casa» open.
    Future<(PhoneHarness, GroupsWorker, List<String> ids, List<String> syncs)>
    three() async {
      final worker = GroupsWorker();
      final (phone, casa, primos) = await two(worker: worker);
      final second = await phone.connect();
      final amigos = await phone.addGroup('Amigos');
      final third = await phone.connect();
      await phone.actions.switchTo(casa);
      final first = await phone.connect();
      await phone.quiet();
      return (phone, worker, [casa, primos, amigos], [first, second, third]);
    }

    Future<EraseAllResult> erase(PhoneHarness phone) async {
      final result = await phone.family.read(eraseAllProvider).erase();
      await phone.settled();
      return result;
    }

    void expectNew(PhoneHarness phone) {
      expect(phone.bytes(where: (n) => n.contains('famil')).keys, isEmpty);
      expect(phone.state.stage, PhoneStage.open);
      expect(phone.opened.hasFamily, isFalse);
    }

    for (final (several, repair, failInOtherGroup) in [
      (false, false, false),
      (true, false, false),
      (true, false, true),
      (true, true, false),
    ]) {
      test(
        'a revoked browser does not warn about web access '
        '(several: $several, repair: $repair, other group fails: $failInOtherGroup)',
        () async {
          final worker = GroupsWorker();
          final phone = harness(worker: worker);
          await phone.firstGroup();
          final first = phone.openId;
          final firstSid = await phone.connect();
          final firstMobile =
              (await phone.family.read(familyStoreProvider).readSyncV2())!
                  .deviceId;
          if (several) {
            await phone.addGroup('Primos', currentName: 'Casa');
            await phone.addPerson('Leo');
          }
          final sid = await phone.connect();
          final mobile =
              (await phone.family.read(familyStoreProvider).readSyncV2())!
                  .deviceId;
          final web = await phone.linkBrowser(worker);
          final failingSid = failInOtherGroup ? firstSid : sid;
          final failingMobile = failInOtherGroup ? firstMobile : mobile;
          if (several) {
            expect(await phone.actions.switchTo(first), GroupResult.done);
          }
          await phone.quiet();
          if (repair) {
            await phone.kill();
            phone.secrets.silent.add('family.localKey');
            await phone.start();
            expect(phone.state.stage, PhoneStage.repair);
            phone.secrets.silent.remove('family.localKey');
          }
          var failures = 0;
          worker.replaceResponse = (method, uri) {
            final failsMobileRevoke =
                uri.path == '/v2/lists/$failingSid/revoke' &&
                method == 'POST' &&
                (failInOtherGroup || worker.devicesOf(sid)[web] == true);
            final failsListDelete =
                failInOtherGroup &&
                uri.path == '/v2/lists/$failingSid' &&
                method == 'DELETE';
            if (failsMobileRevoke || failsListDelete) {
              failures++;
              return SyncResponse(503, const {}, Uint8List(0));
            }
            return null;
          };
          var missedNoticeRead = false;
          phone.files.fault = (operation, name) {
            if (operation == 'read' &&
                name == pendingEraseNoticeFile &&
                !missedNoticeRead &&
                phone.files.files.containsKey(pendingEraseNoticeFile) &&
                !phone.files.files.containsKey(confirmedEraseFile)) {
              missedNoticeRead = true;
              throw StateError('notice could not be read after the sweep');
            }
          };

          final result = repair
              ? await phone.phone.eraseAll()
              : await erase(phone);
          final noticeBeforeRestart = phone.phone.eraseNotice.value;
          phone.files.fault = null;
          expect(failures, greaterThan(0));
          expect(worker.devicesOf(sid)[web], isTrue);
          expect(worker.devicesOf(failingSid)[failingMobile], isFalse);
          await phone.restart();
          expectNew(phone);
          expect(
            (result, phone.phone.eraseNotice.value),
            (EraseAllResult.serverUnconfirmed, (web: false, several: several)),
          );
          expect(missedNoticeRead, isTrue);
          expect(noticeBeforeRestart, (web: false, several: several));
        },
      );
    }

    test(
      'a transient missing identity still records the web before a cut',
      () async {
        final worker = GroupsWorker();
        final phone = harness(worker: worker);
        await phone.firstGroup();
        final sid = await phone.connect();
        final web = await phone.linkBrowser(worker);
        await phone.quiet();
        await phone.family
            .read(syncControllerProvider.notifier)
            .suspendForRecovery();
        final key = phone.secrets.values.keys.singleWhere(
          (name) => name.endsWith('family.syncV2'),
        );
        final lookup = Object();
        var reads = 0;
        phone.secrets.fault = (operation, name) {
          if (operation == 'read' && name == key) {
            if (Zone.current[lookup] == true && ++reads == 1) {
              phone.secrets.silent.add(key);
            } else {
              phone.secrets.silent.remove(key);
            }
          }
        };
        final sync = phone.family.read(syncControllerProvider.notifier);
        expect(
          await runZoned(
            () => sync.hasKnownWebBeforeErase(phone.opened.doc),
            zoneValues: {lookup: true},
          ),
          isTrue,
        );
        expect(reads, greaterThanOrEqualTo(2));
        reads = 0;
        phone.files.fault = (operation, name) {
          if (operation == 'after' && name == confirmedEraseFile) {
            throw StateError('cut after recording consent');
          }
        };
        final eraser = phone.family.read(eraseAllProvider);
        await expectLater(
          runZoned(eraser.erase, zoneValues: {lookup: true}),
          throwsStateError,
        );
        expect(reads, greaterThanOrEqualTo(2));
        phone.secrets.fault = null;
        phone.files.fault = null;
        await phone.restart();
        expectNew(phone);
        expect(worker.devicesOf(sid)[web], isFalse);
        expect(phone.phone.eraseNotice.value, (web: true, several: false));
      },
    );

    test(
      'an interrupted erase with all groups checked keeps the generic warning',
      () async {
        final (phone, _, _, _) = await three();
        phone.files.fault = (operation, name) {
          if (operation == 'after' && name == confirmedEraseFile) {
            throw StateError('cut after recording consent');
          }
        };
        await expectLater(
          phone.family.read(eraseAllProvider).erase(),
          throwsStateError,
        );
        final marker = jsonDecode(
          utf8.decode(phone.files.files[confirmedEraseFile]!),
        );
        expect(marker['left'], 'server');
      },
    );

    test(
      'an interrupted erase warns about a browser in a closed group',
      () async {
        final (phone, worker, ids, syncs) = await three();
        await phone.actions.switchTo(ids[1]);
        await phone.linkBrowser(worker);
        await phone.actions.switchTo(ids[0]);
        await phone.quiet();
        worker
          ..hold = Completer<void>()
          ..holds = (method, path, _) =>
              method == 'POST' && path == '/v2/lists/${syncs[1]}/revoke';
        addTearDown(worker.release);
        final erasing = phone.family
            .read(eraseAllProvider)
            .erase()
            .then<void>((_) {}, onError: (Object _) {});
        try {
          await eventually(() => worker.waiting > 0);
          final marker = jsonDecode(
            utf8.decode((await phone.files.read(confirmedEraseFile))!),
          );
          expect(marker['left'], 'web');
        } finally {
          worker.release();
          await erasing;
        }
      },
    );

    for (final other in [false, true]) {
      test('leaves every group on the server and nothing on the phone, from '
          'the ${other ? 'last' : 'first'} one', () async {
        final (phone, worker, ids, syncs) = await three();
        if (other) await phone.actions.switchTo(ids[2]);
        await phone.quiet();
        expect(await erase(phone), EraseAllResult.complete);
        expect(syncs.map(worker.hasList), [false, false, false]);
        expectNew(phone);
      });
    }

    test('one that does not open does not stop the others, and it is '
        'said', () async {
      final (phone, worker, ids, syncs) = await three();
      phone.secrets.values.remove('families.${ids[1]}.family.localKey');
      expect(await erase(phone), EraseAllResult.webUnconfirmed);
      expect(syncs.map(worker.hasList), [false, true, false]);
      expectNew(phone);
    });

    test('one that does not answer does not stop the others, and it is '
        'said', () async {
      final (phone, worker, _, syncs) = await three();
      worker.unreachable.add(syncs[1]);
      expect(await erase(phone), EraseAllResult.serverUnconfirmed);
      expect(syncs.map(worker.hasList), [false, true, false]);
      expectNew(phone);
    });

    test('if consent cannot be recorded, the erase cannot begin or leave '
        'any group', () async {
      final (phone, worker, ids, syncs) = await three();
      phone.files.fault = (op, name) {
        if (op == 'before' && name == confirmedEraseFile) {
          throw StateError('disk');
        }
      };
      await expectLater(
        phone.family.read(eraseAllProvider).erase(),
        throwsStateError,
      );
      phone.files.fault = null;
      await phone.quiet();
      expect(syncs.map(worker.hasList), [true, true, true]);
      expect(phone.files.files.containsKey(confirmedEraseFile), isFalse);
      expect(await phone.actions.switchTo(ids[1]), GroupResult.done);
      expect(phone.people, {'Leo'});
    });

    test(
      'if the sweep cannot begin after consent, the erase stays pending',
      () async {
        final (phone, worker, _, syncs) = await three();
        var recorded = false;
        phone.files.fault = (op, name) {
          if (name != confirmedEraseFile) return;
          if (op == 'after') recorded = true;
          if (recorded && op == 'read') throw StateError('disk');
        };
        await expectLater(
          phone.family.read(eraseAllProvider).erase(),
          throwsA(isA<ConfirmedEraseIncomplete>()),
        );
        expect(phone.state.stage, PhoneStage.eraseIncomplete);
        expect(phone.files.files.containsKey(confirmedEraseFile), isTrue);
        expect(
          phone.bytes(where: (n) => n.endsWith('family.localKey')).length,
          3,
        );
        expect(syncs.map(worker.hasList), [false, false, false]);
        phone.files.fault = null;
        await phone.restart();
        expectNew(phone);
        // Every group was left: nothing to say.
        expect(phone.phone.eraseNotice.value, isNull);
      },
    );

    for (final (label, legacy, added) in [
      ('a single inherited group', true, 0),
      ('a single scoped group', false, 1),
      ('several groups', true, 2),
    ]) {
      test('a cut during departure erases $label before unlocking', () async {
        final worker = GroupsWorker();
        final phone = PhoneHarness(familyOverrides: joiningOverrides(worker));
        addTearDown(phone.kill);
        addTearDown(worker.release);
        await phone.firstGroup();
        final inherited = phone.openId;
        final devices = <String, String>{};

        Future<void> recordDevice() async {
          final local = (await phone.family
              .read(familyStoreProvider)
              .readSyncV2())!;
          devices[local.syncId] = local.deviceId;
          expect(
            worker.devicesOf(local.syncId).values.where((v) => !v),
            hasLength(2),
          );
        }

        if (legacy) {
          await phone.addPerson('Nora');
          await phone.family
              .read(selfPersonGateActionsProvider)
              .choose('Aritz');
          await phone.connect();
          final host = phone.family.read(pairingV2HostProvider.notifier);
          await host.start(guestPerson: 'Nora');
          final offer = phone.family.read(pairingV2HostProvider).link!;
          final other = PhoneHarness(familyOverrides: joiningOverrides(worker));
          addTearDown(other.kill);
          await other.firstGroup();
          await other.ask(offer.substring(offer.indexOf('#') + 1));
          await other.joinReaches(GroupJoinPhase.compare);
          other.join.confirmCode();
          await eventually(
            () =>
                phone.family.read(pairingV2HostProvider).phase ==
                PairingV2HostPhase.compare,
          );
          await host.confirm();
          await other.joinReaches(GroupJoinPhase.done);
          await recordDevice();
        }

        for (var i = 0; i < added; i++) {
          final group = await phone.joinFrom(await HostPhone.start(worker));
          expect(await phone.actions.switchTo(group), GroupResult.done);
          await phone.quiet();
          await recordDevice();
        }
        if (!legacy) await phone.actions.remove(inherited, onlyHere: true);
        await phone.quiet();
        await phone.setPin();

        final held = devices.keys.first;
        worker
          ..hold = Completer<void>()
          ..holds = (method, path, _) =>
              method == 'POST' &&
              path.contains(held) &&
              path.endsWith('/revoke');
        final erasing = phone.family
            .read(eraseAllProvider)
            .erase()
            .then<Object?>(
              (result) => result,
              onError: (Object error) => error,
            );
        await eventually(
          () => worker.waiting > 0,
          reason: 'departure on the server',
        );
        expect(phone.files.files.containsKey(confirmedEraseFile), isTrue);
        expect(
          await phone.installation.read(installationEraseProvider).resume(),
          isFalse,
        );
        expect(
          phone.bytes(where: (n) => n.endsWith('family.localKey')).length,
          devices.length,
        );
        await eventually(
          () => devices.entries.every(
            (e) => worker.devicesOf(e.key)[e.value] == true,
          ),
          timeout: const Duration(seconds: 5),
          reason: 'every group left',
        );

        await phone.restart();
        expectNew(phone);
        expect(phone.gate, isNot(LockGateContent.locked));
        expect(phone.family.read(phoneRemovedProvider), isFalse);
        // The departure never answered: said over the first use, once.
        final notice = (web: false, several: devices.length > 1);
        expect(phone.phone.eraseNotice.value, notice);
        await phone.phone.acknowledgeEraseNotice(notice);
        expect(phone.phone.eraseNotice.value, isNull);
        worker.release();
        await erasing;
        expectNew(phone);
      });
    }

    test('from the repair takes the healthy ones out of the server', () async {
      final (phone, worker, ids, syncs) = await three();
      await phone.kill();
      phone.secrets.values.remove('family.localKey');
      await phone.start();
      expect(phone.state.stage, PhoneStage.repair, reason: ids[0]);
      expect(await phone.phone.eraseAll(), EraseAllResult.webUnconfirmed);
      await phone.settled();
      expect(syncs.map(worker.hasList), [true, false, false]);
      expect(phone.bytes(where: (n) => n.contains('famil')), isEmpty);
      expect(phone.state.stage, PhoneStage.open);
      expect(phone.opened.hasFamily, isFalse);
    });

    for (final (repair, failSyncState) in [
      (false, false),
      (true, false),
      (false, true),
    ]) {
      test('a cut before revoking a web from '
          '${repair
              ? 'repair'
              : failSyncState
              ? 'settings with unreadable sync state'
              : 'settings'} warns once', () async {
        final worker = GroupsWorker();
        final PhoneHarness phone;
        final String? casa;
        if (failSyncState) {
          phone = harness(worker: worker);
          await phone.firstGroup();
          casa = null;
        } else {
          (phone, casa, _) = await two(worker: worker);
        }
        final sid = await phone.connect();
        await phone.quiet();
        final webId = await phone.linkBrowser(worker);
        expect(
          await phone.family
              .read(syncControllerProvider.notifier)
              .hasKnownWebBeforeErase(phone.opened.doc),
          isTrue,
          reason: 'browser can be checked while its group is open',
        );
        if (casa != null) {
          expect(await phone.actions.switchTo(casa), GroupResult.done);
          await phone.connect();
        }
        await phone.quiet();
        if (!repair && casa != null) {
          expect(
            await phone.family.read(
              otherGroupsHaveKnownWebBeforeEraseProvider,
            )!(),
            isTrue,
          );
        }
        if (repair) {
          await phone.kill();
          phone.secrets.values.remove('family.localKey');
          await phone.start();
          expect(phone.state.stage, PhoneStage.repair);
        }

        worker
          ..hold = Completer<void>()
          ..holdRequests = true
          ..holds = (method, path, _) =>
              method == 'POST' &&
              path.contains(sid) &&
              path.endsWith('/revoke');
        addTearDown(worker.release);
        var failedReads = 0;
        if (failSyncState) {
          phone.secrets.fault = (operation, name) {
            if (operation == 'read' &&
                name.endsWith('family.syncV2State') &&
                !phone.files.files.containsKey(confirmedEraseFile)) {
              failedReads++;
              throw StateError('unreadable sync state');
            }
          };
        }
        unawaited(
          (repair
                  ? phone.phone.eraseAll()
                  : phone.family.read(eraseAllProvider).erase())
              .then<void>((_) {}, onError: (Object _) {}),
        );
        await eventually(() => worker.waiting > 0, reason: 'web revoke held');
        expect(
          jsonDecode(
            utf8.decode(phone.files.files[confirmedEraseFile]!),
          )['left'],
          'web',
        );
        if (failSyncState) {
          expect(failedReads, greaterThan(0));
          phone.secrets.fault = null;
        }
        expect(worker.devicesOf(sid)[webId], isFalse);
        await phone.restart();
        expectNew(phone);
        expect(worker.devicesOf(sid)[webId], isFalse);
        final notice = phone.phone.eraseNotice.value;
        expect(notice?.web, isTrue);
        await phone.phone.acknowledgeEraseNotice(notice!);
        expect(phone.phone.eraseNotice.value, isNull);
        await phone.restart();
        expectNew(phone);
        expect(phone.phone.eraseNotice.value, isNull);
      });
    }

    for (final (label, several, marker) in [
      ('settings', true, '{"v":2,"left":"server","several":true}'),
      ('repair', false, '{"v":2,"left":"server"}'),
    ]) {
      test(
        'a 1.1.0 erase from $label still warns on the next launch',
        () async {
          final worker = GroupsWorker();
          final PhoneHarness phone;
          final String? first;
          if (several) {
            (phone, first, _) = await two(worker: worker);
          } else {
            phone = harness(worker: worker);
            await phone.firstGroup();
            first = null;
          }
          final sid = await phone.connect();
          final webId = await phone.linkBrowser(worker);
          if (first != null) {
            expect(await phone.actions.switchTo(first), GroupResult.done);
          }
          await phone.kill();
          await phone.files.writeAtomic(
            confirmedEraseFile,
            Uint8List.fromList(utf8.encode(marker)),
          );
          final notice = (web: true, several: several);
          await phone.start();
          expectNew(phone);
          expect(phone.phone.eraseNotice.value, notice);
          await phone
              .restart(); // The first process closed before displaying it.
          expectNew(phone);
          expect(phone.phone.eraseNotice.value, notice);
          expect(worker.devicesOf(sid)[webId], isFalse);
          await phone.phone.acknowledgeEraseNotice(notice);
          await phone.createFamily();
          final listId = phone.opened.listId;
          await phone.restart();
          expect(phone.opened.listId, listId);
          expect(phone.phone.eraseNotice.value, isNull);
        },
      );
    }

    test('from the repair does not wait for a network that does not '
        'answer', () async {
      final (phone, worker, _, syncs) = await three();
      await phone.kill();
      phone.secrets.values.remove('family.localKey');
      await phone.start();
      worker.hold = Completer<void>();
      final watch = Stopwatch()..start();
      expect(await phone.phone.eraseAll(), EraseAllResult.webUnconfirmed);
      await phone.settled();
      // Ten seconds of patience, and room for a busy machine: without a limit
      // it would never end.
      expect(watch.elapsed, lessThan(const Duration(seconds: 30)));
      expect(phone.bytes(where: (n) => n.contains('famil')), isEmpty);
      worker.release();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(phone.bytes(where: (n) => n.contains('famil')), isEmpty);
      expect(syncs.where(worker.hasList), isNotEmpty);
    });
  });

  group('when the selected one does not open', () {
    test('the other can be opened from the repair', () async {
      final (phone, casa, primos) = await two();
      await phone.kill();
      phone.secrets.values.remove('families.$primos.family.localKey');
      await phone.start();
      expect(phone.state.stage, PhoneStage.repair);
      expect(phone.told.openId, primos);
      await phone.phone.openOther(casa);
      await phone.settled();
      expect(phone.state.stage, PhoneStage.open);
      expect(phone.people, {'Aritz'});
      await phone.quiet();
      await phone.restart();
      expect(phone.openId, casa);
    });

    test('one that was being deleted gives way to a whole one', () async {
      final (phone, casa, primos) = await two();
      await phone.quiet();
      final index = await phone.stores.readIndex();
      await phone.kill();
      await phone.stores.index.publish(
        index.put(index.entries.last.withState(FamilyEntryState.erasing)),
      );
      await phone.start();
      expect(phone.openId, casa);
      await phone.quiet();
      expect(phone.told.groups.map((g) => g.id), [casa]);
      expect(primos, isNot(casa));
      expect(phone.bytes(where: (n) => n.startsWith('families.')), isEmpty);
    });
  });

  test('the names are nowhere in clear', () async {
    final (phone, _, _) = await two();
    await phone.quiet();
    for (final e in phone.files.files.entries) {
      expect(latin1.decode(e.value), isNot(contains('Primos')), reason: e.key);
    }
  });
}
