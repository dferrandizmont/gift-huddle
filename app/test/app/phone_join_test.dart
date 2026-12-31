// Joining another group (ADR 0012, phase E): it is added in a root of its own
// next to the ones there are, by QR code or link, and whatever stops it halfway
// ends in a whole group or in nothing.
@Timeout(Duration(minutes: 4))
library;

import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/phone_state.dart';
import 'package:regalos/features/family/data/family_index.dart';
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/groups/application/group_join.dart';
import 'package:regalos/features/groups/application/groups_view_provider.dart';
import 'package:regalos/features/groups/application/phone_groups.dart';
import 'package:regalos/features/lock/application/lock_gate_state.dart';
import 'package:regalos/features/sync/application/recovery_providers.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/data/sync_transport_common.dart';
import 'package:regalos/features/sync/data/sync_transport_v2.dart';

import '../helpers/groups_harness.dart';
import '../helpers/inherited_phone.dart';
import '../helpers/joining_harness.dart';
import '../helpers/phone_harness.dart';
import '../sync/sync_harness.dart' show eventually;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late GroupsWorker worker;
  setUp(() => worker = GroupsWorker());

  /// A phone with one group, «Casa» once it needs a name, with Leo in it.
  Future<PhoneHarness> one({InheritedPhone? stores}) async {
    final phone = PhoneHarness(
      stores: stores,
      familyOverrides: joiningOverrides(worker),
    );
    addTearDown(phone.kill);
    await phone.start();
    await phone.createFamily();
    await phone.addPerson('Leo');
    await phone.phone.published;
    return phone;
  }

  Iterable<SeenRequest> asked(String method, String end) =>
      worker.requests.where((r) => r.method == method && r.path.endsWith(end));

  group('adding', () {
    test('it is added apart: the open one stays open and untouched', () async {
      final host = await HostPhone.start(worker);
      final phone = await one();
      final casa = phone.openId;
      final own = phone.opened.identity!.listId;
      final family = phone.family;
      final root = phone.bytes(where: (name) => !name.startsWith('families.'))
        ..removeWhere((name, _) => name.contains('family.operations'))
        ..removeWhere((name, _) => name.contains('family.index'));
      final added = await phone.joinFrom(host);
      expect(phone.family, same(family));
      expect(phone.openId, casa);
      expect(phone.people, {'Leo'});
      expect(
        phone.bytes(where: (name) => !name.startsWith('families.'))
          ..removeWhere((name, _) => name.contains('family.operations'))
          ..removeWhere((name, _) => name.contains('family.index')),
        root,
      );
      expect(phone.told.groups.map((g) => g.name), ['', 'Nuevo']);
      await phone.nothingHalfway();
      expect((await phone.stores.readIndex()).selected, casa);

      // Its names, and to it.
      expect(
        await phone.join.open(name: 'Primos', currentName: 'Primos'),
        GroupResult.nameTaken,
      );
      expect(
        await phone.join.open(name: 'Primos', currentName: 'Casa'),
        GroupResult.done,
      );
      phone.join.unwatch();
      expect(phone.openId, added);
      expect(phone.told.groups.map((g) => g.name), ['Casa', 'Primos']);
      expect(phone.told.notice, isA<GroupAddedNotice>());
      expect(phone.joining.phase, GroupJoinPhase.idle);
      expect(phone.opened.identity!.listId, host.listId);
      expect(phone.opened.identity!.selfRecipientId, 'h-Nora');
      expect(phone.opened.identity!.deviceName, 'Pixel');
      expect(phone.people, {'Aritz', 'Nora'});

      // It is a member like any other: what it writes reaches the other phone.
      await phone.addPerson('Leo');
      final sync = phone.family.read(syncControllerProvider.notifier);
      await sync.acceptSurpriseMigrationNotice();
      await sync.syncNow();
      await eventually(() async {
        await host.phone.container
            .read(syncControllerProvider.notifier)
            .syncNow();
        return host.people.contains('Leo');
      }, reason: 'the host does not receive');
      // The other side never sees the private names.
      expect(
        host.phone.secrets.values.values.join(),
        isNot(contains('Primos')),
      );

      await phone.restart();
      await phone.quiet();
      expect(phone.openId, added);
      expect((await phone.look(casa)).listId, own);
      expect(phone.people, {'Leo'});
      expect((await phone.look(added)).people, {'Aritz', 'Nora', 'Leo'});
      await phone.nothingHalfway();
    });

    test('with several, also from the second one, and up to four', () async {
      final phone = await one();
      final casa = phone.openId;
      final ids = [casa];
      for (final name in ['Primos', 'Trabajo', 'Amigos']) {
        final host = await HostPhone.start(worker);
        final id = await phone.joinFrom(host, name: name);
        expect(
          await phone.join.open(
            name: name,
            currentName: ids.length == 1 ? 'Casa' : null,
          ),
          GroupResult.done,
        );
        phone.join.unwatch();
        await phone.quiet();
        ids.add(id);
      }
      expect(phone.told.groups.map((g) => g.id), ids);
      worker.requests.clear();
      final host = await HostPhone.start(worker);
      final invite = await host.invite();
      worker.requests.clear();
      await phone.ask(invite);
      expect(phone.joining.phase, GroupJoinPhase.full);
      // It waits for a place: some minutes, or until another one is asked for
      // or everything is erased.
      final waiting = (inviteId: invite, deviceName: 'Pixel', asked: true);
      expect(phone.join.waiting(), waiting);
      withClock(
        Clock.fixed(clock.now().add(const Duration(minutes: 11))),
        () => expect(phone.join.waiting(), isNull),
      );
      expect(phone.join.waiting(), isNull);
      await phone.ask(invite);
      phone.join.stop();
      expect(phone.join.waiting(), isNull);
      phone.join.goOn();
      await phone.ask(invite);
      expect(phone.join.waiting(take: true), waiting);
      expect(phone.join.waiting(), isNull);
      await phone.ask(invite);
      await phone.join.begin('A' * 22, name: 'Otro');
      expect(phone.join.waiting(), isNull);
      worker.requests.clear();
      await phone.ask(invite);
      // Nothing was answered: the invitation still works for another phone.
      expect(asked('POST', '/answer'), isEmpty);
      await phone.nothingHalfway();
      expect((await phone.look(casa)).people, {'Leo'});
    });

    test(
      'locking forgets the return but keeps the invitation waiting for room',
      () async {
        final phone = await one();
        final previous = phone.openId;
        await phone.setPin();
        await phone.addGroup('Primos', currentName: 'Casa');
        await phone.addGroup('Trabajo');
        await phone.addGroup('Amigos');
        final host = await HostPhone.start(worker);
        final invite = await host.invite();
        await phone.ask(invite);
        expect(phone.joining.phase, GroupJoinPhase.full);
        final waiting = phone.join.waiting();
        expect(waiting?.inviteId, invite);
        phone.join.returnTo(previous, 'return');
        expect(phone.join.returning(previous), isNotNull);

        await phone.lockAgain();
        expect(phone.gate, LockGateContent.locked);
        expect(phone.join.returning(previous), isNull);
        expect(phone.join.waiting(), waiting);

        await phone.unlock();
        expect(phone.join.returning(previous, take: true), isNull);
        expect(phone.join.waiting(), waiting);
      },
    );

    test(
      'its place counts while it waits, and the names do not clash',
      () async {
        final host = await HostPhone.start(worker);
        final phone = await one();
        await phone.addGroup('Primos', currentName: 'Casa');
        await phone.addGroup('Nuevo');
        await phone.ask(await host.invite());
        await phone.joinReaches(GroupJoinPhase.compare);
        expect(phone.told.reserved, 1);
        expect(
          await phone.actions.create(name: 'Otro', deviceName: ''),
          GroupResult.full,
        );
        phone.join.confirmCode();
        await host.approve();
        await phone.joinReaches(GroupJoinPhase.done);
        expect(phone.joining.name, 'Nuevo 2');
        expect(phone.told.groups, hasLength(4));
        await phone.nothingHalfway();
      },
    );

    test('a group is created at the same time: there are three', () async {
      final host = await HostPhone.start(worker);
      final phone = await one();
      final casa = phone.openId;
      await phone.ask(await host.invite());
      await phone.joinReaches(GroupJoinPhase.compare);
      phone.join.confirmCode();
      await host.approve();
      final primos = await phone.addGroup('Primos', currentName: 'Casa');
      await phone.joinReaches(GroupJoinPhase.done);
      expect(phone.told.groups, hasLength(3));
      expect(phone.openId, primos);
      expect((await phone.look(phone.joining.groupId!)).listId, host.listId);
      expect((await phone.look(casa)).people, {'Leo'});
      expect((await phone.look(primos)).people, isEmpty);
      await phone.nothingHalfway();
    });
  });

  group('a list that is already here', () {
    /// Joined, and with «Casa» open.
    Future<(HostPhone, PhoneHarness, String)> both() async {
      final host = await HostPhone.start(worker);
      final phone = await one();
      final id = await phone.joinFrom(host);
      phone.join.unwatch();
      await phone.quiet();
      return (host, phone, id);
    }

    Future<void> knows(
      HostPhone host,
      PhoneHarness phone,
      String id, {
      InvitedCopy copy = InvitedCopy.same,
      KnownGroupWay way = KnownGroupWay.open,
    }) async {
      final invite = await host.invite();
      await phone.family
          .read(syncControllerProvider.notifier)
          .waitForCurrentSync();
      final before = phone.bytes(
        where: (name) =>
            !name.contains('family.operations') &&
            !name.contains('family.index'),
      );
      worker.requests.clear();
      await phone.ask(invite);
      expect(phone.joining.phase, GroupJoinPhase.known);
      expect(phone.joining.groupId, id);
      expect(phone.joining.copy, copy);
      expect(phone.family.read(knownGroupWayProvider), way);
      expect(asked('POST', '/answer'), isEmpty);
      expect(
        phone.bytes(
          where: (name) =>
              !name.contains('family.operations') &&
              !name.contains('family.index'),
        ),
        before,
      );
      phone.join.unwatch();
      await phone.nothingHalfway();
      expect(phone.told.groups, hasLength(2));
      await host.pairing.cancel();
    }

    test('open or not, it is only offered to open it', () async {
      final (host, phone, id) = await both();
      await knows(host, phone, id);
      await phone.look(id);
      await phone.quiet();
      await knows(host, phone, id);
    });

    test('also if it stopped synchronizing', () async {
      final (host, phone, id) = await both();
      await phone.look(id);
      await phone.family.read(syncControllerProvider.notifier).stopSyncing();
      await phone.quiet();
      Future<void> back() => knows(
        host,
        phone,
        id,
        copy: InvitedCopy.other,
        way: KnownGroupWay.reconnect,
      );
      await back();
      await phone.actions.switchTo(phone.told.groups.first.id);
      await phone.quiet();
      await back();
    });

    test('a change of it that was cut leaves both ways', () async {
      final (host, phone, id) = await both();
      await phone.stores.index.beginChange('families.$id.');
      final invite = await host.invite();
      await phone.ask(invite);
      expect(phone.joining.phase, GroupJoinPhase.known);
      expect(phone.joining.copy, InvitedCopy.unknown);
      expect(phone.family.read(knownGroupWayProvider), KnownGroupWay.either);
      phone.join.unwatch();
    });

    test('also if its identity moved to another phone', () async {
      final (host, phone, id) = await both();
      await phone.look(id);
      await phone.family.read(familyStoreProvider).markTransferred();
      await phone.quiet();
      await phone.restart();
      // As its screens do.
      phone.family.listen(recoveryStatusProvider, (_, _) {});
      await eventually(
        () =>
            phone.family.read(recoveryStatusProvider).readiness ==
            RecoveryReadiness.transferred,
        reason: 'what is known of its code',
      );
      await phone.actions.switchTo(phone.told.groups.first.id);
      await phone.quiet();
      await knows(host, phone, id);
    });

    test('also if it cannot be opened', () async {
      final (host, phone, id) = await both();
      phone.secrets.values.removeWhere(
        (name, _) => name.startsWith('families.$id.') && name.endsWith('.key'),
      );
      expect(await phone.actions.switchTo(id), GroupResult.broken);
      await phone.quiet();
      await knows(host, phone, id);
    });
  });

  group('halfway', () {
    test('without an answer yet, there is nothing to go on with', () async {
      final host = await HostPhone.start(worker);
      final phone = await one();
      final invite = await host.invite();
      worker
        ..hold = Completer<void>()
        ..holds = (method, path, _) => path.endsWith('/offer');
      phone.join.watch();
      unawaited(phone.join.begin(invite, name: 'Nuevo'));
      await eventually(() => worker.waiting == 1, reason: 'the offer');
      expect(phone.joining.phase, GroupJoinPhase.opening);
      expect(phone.told.reserved, 0);
      await phone.join.cancel();
      expect(phone.joining.phase, GroupJoinPhase.cancelled);
      worker.release();
      await phone.nothingHalfway();
      expect(phone.joining.phase, GroupJoinPhase.cancelled);
      expect(asked('POST', '/answer'), isEmpty);
    });

    for (final step in ['asked', 'compared', 'confirmed', 'approved']) {
      test('the app closes once it was $step: it is finished', () async {
        final host = await HostPhone.start(worker);
        final phone = await one();
        final casa = phone.openId;
        await phone.ask(await host.invite());
        if (step != 'asked') await phone.joinReaches(GroupJoinPhase.compare);
        if (step == 'confirmed' || step == 'approved') {
          phone.join.confirmCode();
          await phone.phone.published;
        }
        if (step == 'approved') {
          // Its network goes just before the other phone lets it in.
          worker
            ..hold = Completer<void>()
            ..holds = (method, path, _) => path.endsWith('/result');
          await eventually(() => worker.waiting > 0, reason: 'the question');
          await host.approve();
        }
        await phone.kill();
        worker
          ..release()
          ..holds = null;
        // The other person does not know, and lets it in meanwhile.
        if (step != 'approved') await host.approve();
        await phone.start();
        await phone.quiet();
        expect(phone.openId, casa);
        if (step == 'asked' || step == 'compared') {
          await phone.joinReaches(GroupJoinPhase.compare);
          expect(phone.told.reserved, 1);
          expect(phone.told.notice, isA<GroupJoinHalfwayNotice>());
          expect(phone.joining.code, host.state.code);
          phone.join
            ..watch()
            ..confirmCode();
          await phone.joinReaches(GroupJoinPhase.done);
        } else {
          // Nobody has to do anything.
          await eventually(
            () => phone.told.groups.length == 2,
            reason: '${phone.joining.phase} ${phone.joining.failureCode}',
          );
          expect(phone.told.notice, isA<GroupJoinedNotice>());
        }
        await phone.nothingHalfway();
        expect(phone.people, {'Leo'});
        final id = phone.told.groups.last.id;
        final seen = await phone.look(id);
        expect(seen.listId, host.listId);
        expect(seen.people, {'Aritz', 'Nora'});
        expect(seen.self, 'h-Nora');
      });
    }

    test('the answer was lost on its way back: it is not sent over', () async {
      final host = await HostPhone.start(worker);
      final phone = await one();
      final invite = await host.invite();
      worker
        ..hold = Completer<void>()
        ..holds = (method, path, _) => path.endsWith('/answer');
      phone.join.watch();
      unawaited(phone.join.begin(invite, name: 'Nuevo'));
      await eventually(() => worker.waiting == 1, reason: 'the answer');
      await phone.kill();
      worker
        ..release()
        ..holds = null
        ..requests.clear();
      await phone.start();
      await phone.joinReaches(GroupJoinPhase.compare);
      expect(asked('POST', '/answer'), isEmpty);
      phone.join
        ..watch()
        ..confirmCode();
      await host.approve();
      await phone.joinReaches(GroupJoinPhase.done);
      await phone.nothingHalfway();
    });

    test('it never got out: it is sent again', () async {
      final host = await HostPhone.start(worker);
      final phone = await one();
      final invite = await host.invite();
      worker
        ..holdRequests = true
        ..hold = Completer<void>()
        ..holds = (method, path, _) => path.endsWith('/answer');
      phone.join.watch();
      unawaited(phone.join.begin(invite, name: 'Nuevo'));
      await eventually(() => worker.waiting == 1, reason: 'the answer');
      await phone.kill();
      // The request that was waiting dies with the process.
      worker
        ..hold = null
        ..holds = null
        ..holdRequests = false;
      await phone.start();
      phone.join.watch();
      await phone.joinReaches(GroupJoinPhase.compare);
      phone.join.confirmCode();
      await host.approve();
      await phone.joinReaches(GroupJoinPhase.done);
      await phone.nothingHalfway();
    });

    test(
      'an impossible pending reveal keeps the same invitation across restart',
      () async {
        final host = await HostPhone.start(worker);
        final phone = await one();
        final invite = await host.invite();
        worker.replaceResponse = (method, uri) =>
            method == 'GET' && uri.path == '/v2/invites/$invite/result'
            ? SyncResponse(
                202,
                {},
                utf8.encode('{"status":"pending","reveal":{}}'),
              )
            : null;
        await phone.ask(invite);
        await eventually(
          () => phone.joining.notReady || phone.told.reserved == 0,
        );
        expect(phone.told.reserved, 1);
        expect(phone.joining.notReady, isTrue);
        final before = phone.bytes(where: (name) => name.contains('join'));
        expect(before, isNotEmpty);
        await phone.kill();
        expect(phone.bytes(where: (name) => name.contains('join')), before);
        worker.replaceResponse = null;
        await phone.start();
        phone.join.watch();
        await phone.joinReaches(GroupJoinPhase.compare);
        phone.join.confirmCode();
        await host.approve();
        await phone.joinReaches(GroupJoinPhase.done);
        await phone.nothingHalfway();
        expect(phone.told.groups, hasLength(2));
      },
    );

    test('without network it waits, and says so', () async {
      final host = await HostPhone.start(worker);
      final phone = await one();
      await phone.ask(await host.invite());
      await phone.joinReaches(GroupJoinPhase.compare);
      phone.join.confirmCode();
      worker.unreachable.add('/invites/');
      await eventually(() => phone.joining.notReady, reason: 'offline');
      expect(phone.joining.phase, GroupJoinPhase.waitingApproval);
      worker.unreachable.clear();
      await host.approve();
      await phone.joinReaches(GroupJoinPhase.done);
      expect(phone.joining.notReady, isFalse);
    });

    test(
      'edge errors after approval keep the same journal across restarts',
      () async {
        final host = await HostPhone.start(worker);
        final phone = await one();
        final invite = await host.invite();
        await phone.ask(invite);
        await phone.joinReaches(GroupJoinPhase.compare);
        phone.join.confirmCode();
        await phone.phone.published;
        await phone.kill();
        await host.approve();
        final before = phone.bytes(where: (name) => name.contains('join'));
        expect(before, isNotEmpty);

        for (final route in ['checkpoint', 'result']) {
          for (final (status, body) in [
            (401, '<html>'),
            (403, '<html>'),
            (404, '<html>'),
            (401, '{"error":'),
            (200, '{"truncated":'),
          ]) {
            worker.replaceResponse = (method, uri) =>
                method == 'GET' && uri.path == '/v2/invites/$invite/$route'
                ? SyncResponse(status, {}, utf8.encode(body))
                : null;
            await phone.start();
            await eventually(
              () =>
                  phone.joining.notReady ||
                  phone.told.notice is GroupJoinLostNotice,
              reason: '$status on $route',
            );
            expect(phone.joining.notReady, isTrue, reason: '$status on $route');
            expect(phone.told.reserved, 1);
            await phone.kill();
            expect(phone.bytes(where: (name) => name.contains('join')), before);
          }
        }
        worker.replaceResponse = null;
        await phone.start();
        await eventually(
          () => phone.told.groups.length == 2,
          reason: 'joined once',
        );
        await phone.nothingHalfway();
        expect(phone.people, {'Leo'});
      },
    );

    test(
      'the invitation is gone while the app was closed: its place is free',
      () async {
        for (final confirmed in [false, true]) {
          worker = GroupsWorker();
          final host = await HostPhone.start(worker);
          final phone = await one();
          await phone.ask(await host.invite());
          await phone.joinReaches(GroupJoinPhase.compare);
          if (confirmed) {
            phone.join.confirmCode();
            await phone.phone.published;
          }
          await phone.kill();
          worker.expireInvites();
          await phone.start();
          await eventually(
            () => phone.told.notice is GroupJoinLostNotice,
            reason: '${phone.joining.phase}',
          );
          await phone.nothingHalfway();
          expect(phone.joining.phase, GroupJoinPhase.idle);
          expect(phone.told.groups, hasLength(1));
          expect(phone.people, {'Leo'});
          await phone.kill();
        }
      },
    );

    test('while the server does not answer, its place is kept', () async {
      final host = await HostPhone.start(worker);
      final phone = await one();
      await phone.ask(await host.invite());
      await phone.joinReaches(GroupJoinPhase.compare);
      phone.join.confirmCode();
      await phone.phone.published;
      await phone.kill();
      await host.approve();
      worker.unreachable.add('/invites/');
      for (var i = 0; i < 2; i++) {
        await phone.start();
        await eventually(() => phone.joining.notReady, reason: 'offline');
        expect(phone.told.reserved, 1);
        await phone.kill();
      }
      worker.unreachable.clear();
      await phone.start();
      await eventually(() => phone.told.groups.length == 2, reason: 'joined');
      await phone.nothingHalfway();
    });

    test('a journal that does not answer is not a reason to delete', () async {
      final host = await HostPhone.start(worker);
      final phone = await one();
      await phone.ask(await host.invite());
      await phone.joinReaches(GroupJoinPhase.compare);
      phone.join.confirmCode();
      await phone.phone.published;
      final journal = phone.secrets.values.keys.singleWhere(
        (name) => name.endsWith(kJoinJournal),
      );
      await phone.kill();
      await host.approve();
      phone.secrets.silent.add(journal);
      await phone.start();
      await phone.quiet();
      expect(phone.secrets.values, contains(journal));
      expect(phone.told.reserved, 1);
      expect(phone.joining.phase, GroupJoinPhase.idle);
      await phone.kill();
      phone.secrets.silent.clear();
      await phone.start();
      await eventually(() => phone.told.groups.length == 2, reason: 'joined');
      await phone.nothingHalfway();
    });

    test(
      'an approved guest revoked before collecting the group frees its place',
      () async {
        final host = await HostPhone.start(worker);
        final phone = await one();
        await phone.ask(await host.invite());
        await phone.joinReaches(GroupJoinPhase.compare);
        await host.approve();
        final container = host.phone.container;
        final identity = (await container
            .read(familyStoreProvider)
            .readSyncV2())!;
        final keys = (await container.read(deviceKeysStoreProvider).read())!;
        final guest = worker
            .devicesOf(identity.syncId)
            .keys
            .singleWhere((id) => id != identity.deviceId);
        await worker.recorded.revoke(
          V2Auth(
            syncId: identity.syncId,
            deviceId: identity.deviceId,
            credential: keys.serviceCredential,
          ),
          guest,
        );
        phone.join.confirmCode();
        await phone.joinReaches(
          GroupJoinPhase.gone,
          within: const Duration(seconds: 2),
        );
        await phone.nothingHalfway();
        expect(phone.told.groups, hasLength(1));
      },
    );

    test(
      'cancelling withdraws the answer before the host can approve it',
      () async {
        final host = await HostPhone.start(worker);
        final phone = await one();
        final invite = await host.invite();
        await phone.ask(invite);
        await phone.joinReaches(GroupJoinPhase.compare);
        await host.compares();
        await phone.join.cancel();
        expect(phone.joining.phase, GroupJoinPhase.cancelled);
        await eventually(
          () =>
              worker.requests.any((r) => r.path.endsWith('/$invite/withdraw')),
          timeout: const Duration(seconds: 2),
        );
        await host.pairing.confirm();
        expect(host.state.phase.name, isNot('done'));
        await phone.nothingHalfway();
      },
    );

    test(
      'cancelling ends on screen while the withdrawal has no answer',
      () async {
        final host = await HostPhone.start(worker);
        final phone = await one();
        await phone.ask(await host.invite());
        await phone.joinReaches(GroupJoinPhase.compare);
        worker
          ..hold = Completer<void>()
          ..holds = (method, path, _) => path.endsWith('/withdraw');
        try {
          final cancelled = phone.join.cancel();
          expect(phone.joining.phase, GroupJoinPhase.cancelled);
          await eventually(() => worker.waiting > 0);
          await cancelled.timeout(const Duration(seconds: 4));
          await phone.nothingHalfway();
        } finally {
          worker.release();
        }
      },
    );

    test(
      'cancelling after a restart withdraws an answer that may have arrived',
      () async {
        final host = await HostPhone.start(worker);
        final phone = await one();
        final invite = await host.invite();
        await phone.ask(invite);
        await phone.joinReaches(GroupJoinPhase.compare);
        await host.compares();
        worker.unreachable.add('/$invite/result');
        await phone.restart();
        phone.join.watch();
        await phone.joinReaches(GroupJoinPhase.waitingCode);
        await phone.join.cancel();
        expect(phone.joining.phase, GroupJoinPhase.cancelled);
        expect(
          worker.requests.any((r) => r.path.endsWith('/$invite/withdraw')),
          isTrue,
        );
        await host.pairing.confirm();
        expect(host.state.phase.name, isNot('done'));
        await phone.nothingHalfway();
      },
    );

    test('cancelled, nothing is left and nothing comes back', () async {
      for (final confirmed in [false, true]) {
        for (final broken in [false, true]) {
          worker = GroupsWorker();
          final host = await HostPhone.start(worker);
          final phone = await one();
          await phone.ask(await host.invite());
          await phone.joinReaches(GroupJoinPhase.compare);
          await host.compares();
          if (confirmed) {
            phone.join.confirmCode();
            await phone.phone.published;
          }
          if (broken) {
            // The keychain does not let go of anything but the journal.
            phone.secrets.fault = (op, name) {
              if (op == 'delete' && !name.endsWith(kJoinJournal)) {
                throw StateError('keychain');
              }
            };
            phone.files.fault = (op, name) {
              if (op == 'before' && name == familyOperationsFile) {
                throw StateError('disk');
              }
            };
          }
          await phone.join.cancel();
          expect(phone.joining.phase, GroupJoinPhase.cancelled);
          phone.join.unwatch();
          await phone.quiet();
          phone.secrets.fault = null;
          phone.files.fault = null;
          await host.pairing.confirm();
          await phone.restart();
          await phone.nothingHalfway(reason: '$confirmed $broken');
          expect(phone.joining.phase, GroupJoinPhase.idle);
          expect(phone.told.groups, hasLength(1));
          await phone.kill();
        }
      }
    });

    test('another invitation waits until the first one ends', () async {
      final first = await HostPhone.start(worker);
      final second = await HostPhone.start(worker);
      final phone = await one();
      await phone.ask(await first.invite());
      await phone.joinReaches(GroupJoinPhase.compare);
      final other = await second.invite();
      worker.requests.clear();
      await phone.join.begin(other, name: 'Otro');
      expect(phone.joining.otherInvitation, isTrue);
      expect(phone.joining.phase, GroupJoinPhase.compare);
      expect(worker.requests.where((r) => r.path.contains(other)), isEmpty);
      await phone.join.cancel();
      await phone.join.begin(other, name: 'Otro');
      await phone.joinReaches(GroupJoinPhase.compare);
      phone.join.confirmCode();
      await second.approve();
      await phone.joinReaches(GroupJoinPhase.done);
      expect((await phone.look(phone.joining.groupId!)).listId, second.listId);
      await phone.nothingHalfway();
    });

    test('every write can be cut, before and after: a whole group, or one that '
        'goes on, or no trace of it', () async {
      Future<int> run(int n, {required bool after}) async {
        worker = GroupsWorker();
        final host = await HostPhone.start(worker);
        final phone = await one();
        final casa = phone.openId;
        final invite = await host.invite();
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
        // The person does everything they can until the power goes.
        await phone.ask(invite);
        for (var i = 0; i < 400 && !cut; i++) {
          final phase = phone.joining.phase;
          if (phase == GroupJoinPhase.compare) phone.join.confirmCode();
          if (phase == GroupJoinPhase.waitingApproval &&
              host.state.code != null &&
              host.state.phase.name == 'compare') {
            await host.pairing.confirm();
          }
          if (phase == GroupJoinPhase.done) break;
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        await phone.quiet();
        final reason = 'write $n, after: $after';
        if (n < 0) return seen;
        expect(cut, isTrue, reason: reason);
        await phone.kill();
        phone.files.fault = null;
        phone.secrets.fault = null;
        await phone.start();
        await phone.quiet();
        expect(phone.state.stage, PhoneStage.open, reason: reason);
        phone.join.watch();
        for (var i = 0; i < 1000; i++) {
          final phase = phone.joining.phase;
          if (!phone.joining.halfway) break;
          if (phase == GroupJoinPhase.compare) phone.join.confirmCode();
          if (host.state.phase.name == 'compare') await host.pairing.confirm();
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        await phone.nothingHalfway(reason: reason);
        final groups = phone.told.groups;
        expect(groups.first.id, casa, reason: reason);
        // Once the other phone approved, there is always a group.
        if (host.state.phase.name == 'done') {
          expect(groups, hasLength(2), reason: reason);
        }
        if (groups.length == 2) {
          final joined = await phone.look(groups.last.id);
          expect(joined.listId, host.listId, reason: reason);
          expect(joined.people, {'Aritz', 'Nora'}, reason: reason);
        }
        expect((await phone.look(casa)).people, {'Leo'}, reason: reason);
        await phone.kill();
        return groups.length;
      }

      final writes = await run(-1, after: false);
      expect(writes, greaterThan(15));
      final outcomes = <int>{};
      for (var n = 0; n < writes - 2; n++) {
        for (final after in [false, true]) {
          outcomes.add(await run(n, after: after));
        }
      }
      expect(outcomes, {1, 2});
    }, timeout: const Timeout(Duration(minutes: 8)));
  });

  group('its name', () {
    test(
      'validates both final names together and publishes them together',
      () async {
        final host = await HostPhone.start(worker);
        final phone = await one();
        final casa = phone.openId;
        final third = await phone.addGroup(
          'Familia grande',
          currentName: 'Casa',
        );
        expect(await phone.actions.switchTo(casa), GroupResult.done);
        final joined = await phone.joinFrom(host);
        await phone.quiet();
        final written = <List<String>>[];
        final subscription = phone.installation.listen(phoneGroupsProvider, (
          _,
          next,
        ) {
          if (next != null) {
            written.add(next.groups.map((g) => g.name).toList());
          }
        });
        addTearDown(subscription.close);

        expect(
          await phone.join.open(name: ' En  casa ', currentName: 'en CASA'),
          GroupResult.nameTaken,
        );
        expect(
          await phone.join.open(name: 'Casa', currentName: ' familia  GRANDE '),
          GroupResult.nameTaken,
        );
        expect(
          await phone.join.open(
            name: ' FAMILIA  grande ',
            currentName: 'Trabajo',
          ),
          GroupResult.nameTaken,
        );
        expect(phone.joining.phase, GroupJoinPhase.done);
        expect(phone.openId, casa);
        expect((await phone.stores.readIndex()).entries.map((e) => e.alias), [
          'Casa',
          'Familia grande',
          'Nuevo',
        ]);

        expect(
          await phone.join.open(name: ' Casa ', currentName: ' Trabajo '),
          GroupResult.done,
        );
        expect(phone.openId, joined);
        expect(phone.told.groups.map((g) => (g.id, g.name)), [
          (casa, 'Trabajo'),
          (third, 'Familia grande'),
          (joined, 'Casa'),
        ]);
        expect(written, isNotEmpty);
        for (final names in written) {
          expect(
            names,
            anyOf(
              equals(['Casa', 'Familia grande', 'Nuevo']),
              equals(['Trabajo', 'Familia grande', 'Casa']),
            ),
          );
        }
      },
    );

    Map<String, Object> kept(PhoneHarness phone) => {
      for (final key in phone.prefs.getKeys()) key: phone.prefs.get(key)!,
    };

    /// The process ends, and another one starts with the same preferences.
    Future<void> again(PhoneHarness phone) async {
      final preferences = kept(phone);
      await phone.kill();
      await phone.start(preferences: preferences);
      await phone.quiet();
    }

    test('the app closes while it is asked for: it is asked again, for both '
        'groups', () async {
      final host = await HostPhone.start(worker);
      final phone = await one();
      final casa = phone.openId;
      final id = await phone.joinFrom(host);
      await again(phone);
      expect(phone.openId, casa);
      expect(phone.told.groups.map((g) => g.name), ['', 'Nuevo']);
      final notice = phone.told.notice! as GroupJoinedNotice;
      expect((notice.id, notice.name, notice.again), (id, 'Nuevo', true));

      expect(phone.join.nameAgain(casa), isFalse);
      expect(phone.join.nameAgain(id), isTrue);
      expect(phone.joining.phase, GroupJoinPhase.done);
      expect(phone.joining.groupId, id);
      phone.join.watch();
      expect(
        await phone.join.open(name: 'Primos', currentName: 'Casa'),
        GroupResult.done,
      );
      phone.join.unwatch();
      await phone.quiet();
      expect(phone.openId, id);
      expect(phone.told.groups.map((g) => g.name), ['Casa', 'Primos']);
      await again(phone);
      expect(phone.told.notice, isNull);
      await phone.nothingHalfway();
    });

    test('it is not asked again once it is opened, named or removed', () async {
      final host = await HostPhone.start(worker);
      final phone = await one();
      final casa = phone.openId;
      final id = await phone.joinFrom(host);
      phone.join.unwatch();
      final notice = phone.told.notice! as GroupJoinedNotice;
      expect((notice.id, notice.again), (id, false));
      await phone.look(id);
      await phone.look(casa);
      await phone.quiet();
      expect(phone.join.nameAgain(id), isFalse);
      await again(phone);
      expect(phone.told.notice, isNull);

      final other = await HostPhone.start(worker);
      final named = await phone.joinFrom(other, name: 'Otro');
      phone.join.unwatch();
      expect(await phone.actions.rename(named, 'Trabajo'), GroupResult.done);
      expect(phone.join.nameAgain(named), isFalse);
      await again(phone);
      expect(phone.told.notice, isNull);

      final third = await HostPhone.start(worker);
      final gone = await phone.joinFrom(third, name: 'Tercero');
      phone.join.unwatch();
      await phone.actions.remove(gone);
      await phone.quiet();
      expect(phone.prefs.getKeys().where((k) => k.contains(gone)), isEmpty);
      await again(phone);
      expect(phone.told.notice, isNull);
    });
  });

  group('changing group meanwhile', () {
    test('the join goes on, and ends without a screen', () async {
      final host = await HostPhone.start(worker);
      final phone = await one();
      final casa = phone.openId;
      final primos = await phone.addGroup('Primos', currentName: 'Casa');
      await phone.ask(await host.invite());
      await phone.joinReaches(GroupJoinPhase.compare);
      phone.join.confirmCode();
      expect(await phone.actions.switchTo(casa), GroupResult.done);
      phone.join.unwatch();
      expect(phone.joining.phase, GroupJoinPhase.waitingApproval);
      expect(await phone.actions.switchTo(primos), GroupResult.done);
      await host.approve();
      await eventually(() => phone.told.groups.length == 3, reason: 'joined');
      await phone.nothingHalfway();
      expect(phone.openId, primos);
      expect(phone.told.notice, isA<GroupJoinedNotice>());
      expect(phone.joining.phase, GroupJoinPhase.idle);
      final id = phone.told.groups.last.id;
      expect((await phone.look(id)).people, {'Aritz', 'Nora'});
      expect((await phone.look(casa)).people, {'Leo'});
      expect((await phone.look(primos)).people, isEmpty);
    });

    test('the open one is removed, or another one: the join goes on', () async {
      final host = await HostPhone.start(worker);
      final phone = await one();
      final casa = phone.openId;
      final primos = await phone.addGroup('Primos', currentName: 'Casa');
      await phone.ask(await host.invite());
      await phone.joinReaches(GroupJoinPhase.compare);
      phone.join.confirmCode();
      await phone.actions.remove(primos);
      await phone.quiet();
      expect(phone.openId, casa);
      await host.approve();
      await phone.joinReaches(GroupJoinPhase.done);
      await phone.nothingHalfway();
      expect(phone.told.groups, hasLength(2));
    });
  });
}
