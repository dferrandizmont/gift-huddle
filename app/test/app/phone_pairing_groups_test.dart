// Inviting, connecting again and linking the web when there are several groups
// (ADR 0012, phase E): always of the open one, and what happens if it is left
// in the middle. And the budget of what the pairings ask.
@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/groups/application/group_join.dart';
import 'package:regalos/features/groups/application/groups_view_provider.dart';
import 'package:regalos/features/groups/application/phone_groups.dart';
import 'package:regalos/features/settings/application/erase_all.dart';
import 'package:regalos/features/sync/application/invite_paces.dart';
import 'package:regalos/features/sync/application/invite_paces_provider.dart';
import 'package:regalos/features/sync/application/pairing_v2_controller.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/data/sync_transport_common.dart';
import 'package:regalos/features/sync/domain/sync_status.dart';
import 'package:regalos/features/web_device/application/web_pairing_guest.dart';

import '../helpers/groups_harness.dart';
import '../helpers/joining_harness.dart';
import '../helpers/phone_harness.dart';
import '../sync/sync_harness.dart' show eventually;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late GroupsWorker worker;
  setUp(() => worker = GroupsWorker());

  Future<PhoneHarness> phoneWith(String person) async {
    final phone = PhoneHarness(familyOverrides: joiningOverrides(worker));
    addTearDown(phone.kill);
    await phone.start();
    await phone.createFamily();
    await phone.addPerson(person);
    await phone.phone.published;
    return phone;
  }

  Iterable<SeenRequest> asked(String method, String end) =>
      worker.requests.where((r) => r.method == method && r.path.endsWith(end));

  group('inviting', () {
    PairingV2HostState hostOf(PhoneHarness phone) =>
        phone.family.read(pairingV2HostProvider);

    /// «Casa», with nobody else, and «Primos», open, with Aritz, that is the
    /// person of the phone, and Nora.
    Future<(PhoneHarness, String casa, String primos)> inviter() async {
      final phone = await phoneWith('Leo');
      final casa = phone.openId;
      final primos = await phone.addGroup('Primos', currentName: 'Casa');
      for (final name in ['Aritz', 'Nora']) {
        await phone.controller.upsertRecipient(
          Recipient(id: 'h-$name', name: name, colorIndex: 0, archived: false),
        );
      }
      await phone.controller.setSelfRecipient('h-Aritz');
      await phone.connect();
      await phone.quiet();
      return (phone, casa, primos);
    }

    Future<String> inviteFrom(PhoneHarness phone) async {
      await phone.family
          .read(pairingV2HostProvider.notifier)
          .start(guestPerson: 'h-Nora');
      final link = hostOf(phone).link!;
      return link.substring(link.indexOf('#') + 1);
    }

    test('gives the open group, and only it', () async {
      final (phone, casa, primos) = await inviter();
      final list = phone.opened.identity!.listId;
      final guest = await phoneWith('Leo');
      await guest.ask(await inviteFrom(phone));
      await guest.joinReaches(GroupJoinPhase.compare);
      guest.join.confirmCode();
      await eventually(
        () => hostOf(phone).phase == PairingV2HostPhase.compare,
        reason: 'the host',
      );
      await phone.family.read(pairingV2HostProvider.notifier).confirm();
      await guest.joinReaches(GroupJoinPhase.done);
      final seen = await guest.look(guest.joining.groupId!);
      expect(seen.listId, list);
      expect(seen.people, {'Aritz', 'Nora'});
      expect(seen.self, 'h-Nora');
      // The private names of the phone that invites are only on it.
      expect(guest.secrets.values.values.join(), isNot(contains('Primos')));
      await phone.look(casa);
      expect(phone.opened.identity!.paired, isFalse);
      expect((await phone.look(primos)).listId, list);
    });

    test('another group is opened with the invitation on screen: it is '
        'withdrawn, also from the server', () async {
      final (phone, casa, _) = await inviter();
      final invite = await inviteFrom(phone);
      expect(await phone.actions.switchTo(casa), GroupResult.done);
      await phone.quiet();
      expect(asked('DELETE', '/invites/$invite'), isNotEmpty);
      final guest = await phoneWith('Leo');
      await guest.ask(invite);
      expect(guest.joining.phase, GroupJoinPhase.gone);
      await guest.nothingHalfway();
    });

    test('and without network nobody waits for it', () async {
      final (phone, casa, primos) = await inviter();
      final invite = await inviteFrom(phone);
      worker
        ..hold = Completer<void>()
        ..holds = (method, path, _) => method == 'DELETE';
      final watch = Stopwatch()..start();
      expect(await phone.actions.switchTo(casa), GroupResult.done);
      expect(watch.elapsed, lessThan(const Duration(milliseconds: 1500)));
      expect(await phone.actions.switchTo(primos), GroupResult.done);
      expect(invite, isNotEmpty);
      worker.release();
      await phone.quiet();
      expect((await phone.look(primos)).people, {'Aritz', 'Nora'});
    });

    test('the access that is being given is not cut: the change waits, or is '
        'not made', () async {
      for (final slow in [false, true]) {
        worker = GroupsWorker();
        final (phone, casa, primos) = await inviter();
        final guest = await phoneWith('Leo');
        await guest.ask(await inviteFrom(phone));
        await guest.joinReaches(GroupJoinPhase.compare);
        guest.join.confirmCode();
        await eventually(
          () => hostOf(phone).phase == PairingV2HostPhase.compare,
          reason: 'the host',
        );
        worker
          ..hold = Completer<void>()
          ..holds = (method, path, _) => path.endsWith('/approve');
        final approving = phone.family
            .read(pairingV2HostProvider.notifier)
            .confirm();
        await eventually(() => worker.waiting > 0, reason: 'the approval');
        final change = phone.actions.switchTo(casa);
        if (slow) {
          expect(await change, isNot(GroupResult.done));
          expect(phone.openId, primos);
          worker.release();
          await approving;
          expect(hostOf(phone).phase, PairingV2HostPhase.done);
        } else {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          worker.release();
          expect(await change, GroupResult.done);
        }
        await guest.joinReaches(GroupJoinPhase.done);
        await phone.quiet();
        await phone.look(primos);
        expect(phone.opened.identity!.paired, isTrue);
        await phone.kill();
        await guest.kill();
      }
    });

    test(
      'the web is linked to the open group and its person, and stays there',
      () async {
        final (phone, casa, primos) = await inviter();
        final list = phone.opened.identity!.listId;
        await phone.family
            .read(syncControllerProvider.notifier)
            .acceptSurpriseMigrationNotice();
        final web = await WebPairingGuest.create(transport: worker.recorded);
        final host = phone.family.read(pairingV2HostProvider.notifier);
        await host.startWeb(
          web.qr.url(),
          guestPerson: phone.opened.identity!.selfRecipientId,
        );
        await web.poll();
        await eventually(
          () => hostOf(phone).phase == PairingV2HostPhase.compare,
          reason:
              'the web: ${hostOf(phone).phase} ${hostOf(phone).failureCode}',
        );
        await web.poll();
        web.confirmCode();
        await host.confirm();
        await host.confirmPerson();
        expect(hostOf(phone).phase, PairingV2HostPhase.done);
        expect(await phone.actions.switchTo(casa), GroupResult.done);
        await web.poll();
        expect(web.joined!.identity.listId, list);
        expect(web.joined!.personId, 'h-Aritz');
        expect((await phone.look(primos)).self, 'h-Aritz');
      },
    );
  });

  group('connecting again a group that this phone is out of', () {
    /// In the group of the host, and then taken out of it.
    Future<(HostPhone, PhoneHarness, String casa, String id)> removed() async {
      final host = await HostPhone.start(worker);
      final phone = await phoneWith('Leo');
      final casa = phone.openId;
      final id = await phone.joinFrom(host, name: 'Primos');
      phone.join.unwatch();
      await phone.look(id);
      final sync = phone.family.read(syncControllerProvider.notifier);
      await sync.acceptSurpriseMigrationNotice();
      await sync.syncNow();
      await host.phone.container
          .read(syncControllerProvider.notifier)
          .removeDevice(phone.opened.identity!.node);
      await sync.syncNow();
      await eventually(
        () =>
            phone.family.read(syncControllerProvider).phase ==
            SyncPhase.removed,
        reason: '${phone.family.read(syncControllerProvider)}',
      );
      await phone.quiet();
      return (host, phone, casa, id);
    }

    PairingV2GuestState guestOf(PhoneHarness phone) =>
        phone.family.read(pairingV2GuestProvider);

    test('it goes back to its own root, and the rest do not change', () async {
      final (host, phone, casa, id) = await removed();
      expect(phone.people, {'Aritz', 'Nora'});
      final guest = phone.family.read(pairingV2GuestProvider.notifier);
      await guest.begin(await host.invite(), deviceName: 'Pixel');
      expect(guestOf(phone).phase, PairingV2GuestPhase.confirmReplace);
      await guest.confirmReplace();
      await eventually(
        () => guestOf(phone).phase == PairingV2GuestPhase.compare,
        reason: '${guestOf(phone).phase} ${guestOf(phone).failureCode}',
      );
      guest.confirmCode();
      await host.approve();
      await eventually(
        () => guestOf(phone).phase == PairingV2GuestPhase.done,
        reason: '${guestOf(phone).phase} ${guestOf(phone).failureCode}',
      );
      await phone.quiet();
      expect(phone.openId, id);
      expect(phone.told.groups.map((g) => g.name), ['', 'Primos']);
      await phone.restart();
      await phone.quiet();
      expect((await phone.look(casa)).people, {'Leo'});
      final again = await phone.look(id);
      expect(again.listId, host.listId);
      expect(again.people, {'Aritz', 'Nora'});
      expect(
        phone.family.read(syncControllerProvider).phase,
        isNot(SyncPhase.removed),
      );
      await phone.nothingHalfway();
    });

    test('removed while it was closed: the invitation that opens it is the '
        'way back', () async {
      final host = await HostPhone.start(worker);
      final phone = await phoneWith('Leo');
      final casa = phone.openId;
      final id = await phone.joinFrom(host, name: 'Primos');
      phone.join.unwatch();
      await phone.look(id);
      final sync = phone.family.read(syncControllerProvider.notifier);
      await sync.acceptSurpriseMigrationNotice();
      await sync.syncNow();
      final node = phone.opened.identity!.node;
      expect(phone.family.read(outOfOpenGroupProvider), isFalse);
      await phone.look(casa);
      await phone.quiet();
      final hostSync = host.phone.container.read(
        syncControllerProvider.notifier,
      );
      // The list stays, as when there is a third phone in it.
      hostSync.setV2Pairing(true);
      await hostSync.removeDevice(node);

      final invite = await host.invite();
      await phone.ask(invite);
      expect(phone.joining.phase, GroupJoinPhase.known);
      expect(phone.joining.groupId, id);
      phone.join.returnTo(id, invite, deviceName: 'Pixel');
      expect(phone.join.returning(casa), isNull);
      phone.join.unwatch();
      expect(await phone.actions.switchTo(id), GroupResult.done);
      await phone.settled();
      phone.family.listen(outOfOpenGroupProvider, (_, _) {});
      await phone.family.read(syncControllerProvider.notifier).syncNow();
      expect(phone.family.read(outOfOpenGroupProvider), isTrue);
      expect(phone.join.returning(id), (
        inviteId: invite,
        deviceName: 'Pixel',
        reconnect: false,
      ));
      final back = phone.join.returning(id, take: true)!;
      expect(phone.join.returning(id), isNull, reason: 'only once');

      final guest = phone.family.read(pairingV2GuestProvider.notifier);
      await guest.begin(back.inviteId, deviceName: back.deviceName);
      expect(guestOf(phone).phase, PairingV2GuestPhase.confirmReplace);
      await guest.confirmReplace();
      await eventually(
        () => guestOf(phone).phase == PairingV2GuestPhase.compare,
        reason: '${guestOf(phone).phase} ${guestOf(phone).failureCode}',
      );
      guest.confirmCode();
      await host.approve();
      await eventually(
        () => guestOf(phone).phase == PairingV2GuestPhase.done,
        reason: '${guestOf(phone).phase} ${guestOf(phone).failureCode}',
      );
      await phone.quiet();
      expect(phone.openId, id);
      expect(phone.people, {'Aritz', 'Nora'});
      expect(phone.family.read(outOfOpenGroupProvider), isFalse);
      expect(phone.told.groups, hasLength(2));
      expect((await phone.look(casa)).people, {'Leo'});
      await phone.nothingHalfway();
    });

    test(
      'only a successful round for the target group forgets the return',
      () async {
        final host = await HostPhone.start(worker);
        final phone = await phoneWith('Leo');
        final other = phone.openId;
        final id = await phone.joinFrom(host);
        phone.join.unwatch();
        final invite = await host.invite();

        phone.join.returnTo(id, invite);
        await phone.connect();
        expect(phone.openId, other);
        expect(
          phone.family.read(syncControllerProvider).phase,
          SyncPhase.synced,
        );
        expect(phone.join.returning(id)?.inviteId, invite);

        worker.offline = true;
        await phone.look(id);
        final sync = phone.family.read(syncControllerProvider.notifier);
        await sync.acceptSurpriseMigrationNotice();
        await sync.syncNow();
        expect(phone.join.returning(id)?.inviteId, invite);

        worker.offline = false;
        await eventually(() async {
          await sync.syncNow();
          return phone.family.read(syncControllerProvider).phase ==
              SyncPhase.synced;
        });
        expect(phone.join.returning(id, take: true), isNull);
      },
    );

    test('the invitation waits a few minutes, for that group and not after '
        'asking for another one', () async {
      final phone = await phoneWith('Leo');
      final now = DateTime(2026, 12, 24, 12);
      withClock(Clock.fixed(now), () {
        phone.join.returnTo('primos', 'one');
        expect(phone.join.returning('casa'), isNull);
        expect(phone.join.returning('primos')?.inviteId, 'one');
      });
      withClock(Clock.fixed(now.add(const Duration(minutes: 11))), () {
        expect(phone.join.returning('primos'), isNull);
      });
      phone.join.returnTo('primos', 'one');
      final host = await HostPhone.start(worker);
      await phone.ask(await host.invite());
      expect(phone.join.returning('primos'), isNull);
      await phone.join.cancel();
    });

    test('an invitation of another list never takes its place', () async {
      final (_, phone, _, id) = await removed();
      final other = await HostPhone.start(worker);
      final invite = await other.invite();
      worker.requests.clear();
      final before = phone.bytes();
      final guest = phone.family.read(pairingV2GuestProvider.notifier);
      await guest.begin(invite, deviceName: 'Pixel');
      expect(guestOf(phone).phase, PairingV2GuestPhase.failed);
      expect(guestOf(phone).failureCode, kPairingOtherGroup);
      expect(asked('POST', '/answer'), isEmpty);
      expect(phone.bytes(), before);
      expect(phone.openId, id);
      // That one is joined apart.
      await phone.ask(invite);
      await phone.joinReaches(GroupJoinPhase.compare);
      phone.join.confirmCode();
      await other.approve();
      await phone.joinReaches(GroupJoinPhase.done);
      expect(phone.told.groups, hasLength(3));
    });

    test('left in the middle, it stays as it was', () async {
      final (host, phone, casa, id) = await removed();
      final guest = phone.family.read(pairingV2GuestProvider.notifier);
      await guest.begin(await host.invite(), deviceName: 'Pixel');
      await guest.confirmReplace();
      await eventually(
        () => guestOf(phone).phase == PairingV2GuestPhase.compare,
        reason: '${guestOf(phone).phase}',
      );
      expect(await phone.actions.switchTo(casa), GroupResult.done);
      await phone.quiet();
      final again = await phone.look(id);
      expect(again.listId, host.listId);
      expect(again.people, {'Aritz', 'Nora'});
      await phone.nothingHalfway();
    });
  });

  test('«Erase everything» stops a join and leaves nothing of it', () async {
    final host = await HostPhone.start(worker);
    final phone = await phoneWith('Leo');
    await phone.ask(await host.invite());
    await phone.joinReaches(GroupJoinPhase.compare);
    phone.join.confirmCode();
    await phone.phone.published;
    await phone.family.read(eraseAllProvider).eraseLocal();
    await phone.settled();
    await host.compares();
    await host.pairing.confirm();
    worker.requests.clear();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(worker.requests.where((r) => r.path.contains('/invites/')), isEmpty);
    expect(
      phone.bytes().keys.where((name) => name.contains('families.')),
      isEmpty,
    );
    expect(phone.joining.phase, GroupJoinPhase.idle);
  });

  group('the budget', () {
    test(
      'an offer pause survives cancellation, a group change and restart',
      () async {
        var now = DateTime.now();
        await withClock(Clock(() => now), () async {
          final host = await HostPhone.start(worker);
          final anotherHost = await HostPhone.start(worker);
          final phone = await phoneWith('Leo');
          final firstGroup = phone.openId;
          await phone.addGroup('Trabajo', currentName: 'Casa');
          final first = await host.invite();
          final second = await anotherHost.invite();
          worker.requests.clear();
          worker.limitNext = ('/offer', 40);

          final pending = phone.join.begin(first, name: 'Nuevo');
          await eventually(
            () => phone.joining.retryAt != null,
            reason: 'the offer is waiting for Retry-After',
          );
          expect(phone.joining.phase, GroupJoinPhase.opening);
          expect(phone.joining.canCancel, isTrue);
          expect(phone.joining.retryAt, now.add(const Duration(seconds: 40)));
          expect(phone.told.reserved, 0);
          expect(asked('GET', '/offer'), hasLength(1));
          await phone.join.cancel();
          await pending.timeout(const Duration(seconds: 1));
          expect(phone.joining.phase, GroupJoinPhase.cancelled);

          expect(await phone.actions.switchTo(firstGroup), GroupResult.done);
          final other = phone.join.begin(second, name: 'Nuevo');
          await eventually(() => phone.joining.retryAt != null);
          expect(asked('GET', '/offer'), hasLength(1));
          final saved = phone.prefs.getString('invites.pace')!;
          await phone.kill();
          await other.timeout(const Duration(seconds: 1));
          await phone.start(preferences: {'invites.pace': saved});

          now = now.add(const Duration(seconds: 39));
          final restarted = phone.join.begin(second, name: 'Nuevo');
          await eventually(() => phone.joining.retryAt != null);
          expect(asked('GET', '/offer'), hasLength(1));
          expect(phone.told.reserved, 0);
          await phone.join.cancel();
          await restarted.timeout(const Duration(seconds: 1));

          now = now.add(const Duration(seconds: 1));
          await phone.ask(second);
          await phone.joinReaches(GroupJoinPhase.compare);
          expect(phone.joining.retryAt, isNull);
          expect(asked('GET', '/offer').map((r) => r.path), [
            '/v2/invites/$first/offer',
            '/v2/invites/$second/offer',
          ]);
        });
      },
    );

    test('offers without Retry-After back off before retrying', () async {
      final host = await HostPhone.start(worker);
      final phone = await phoneWith('Leo');
      final invite = await host.invite();
      var refusals = 0;
      worker.tamper = (method, uri, response) {
        if (method == 'GET' && uri.path.endsWith('/offer') && refusals < 2) {
          refusals++;
          return SyncResponse(
            429,
            const {},
            Uint8List.fromList('{"error":"rate_limited"}'.codeUnits),
          );
        }
        return response;
      };

      final pending = phone.join.begin(invite, name: 'Nuevo');
      await eventually(() => phone.joining.retryAt != null);
      final first = phone.joining.retryAt!;
      expect(
        first.difference(clock.now()),
        greaterThan(const Duration(seconds: 1)),
      );
      expect(refusals, 1);
      await eventually(
        () => refusals == 2 && (phone.joining.retryAt?.isAfter(first) ?? false),
        timeout: const Duration(seconds: 5),
      );
      expect(phone.joining.phase, GroupJoinPhase.opening);
      expect(
        phone.joining.retryAt!.difference(clock.now()),
        greaterThan(const Duration(seconds: 3)),
      );
      expect(
        phone.installation.read(invitePacesProvider).paused,
        greaterThan(const Duration(seconds: 3)),
      );
      expect(phone.told.reserved, 0);
      await phone.join.cancel();
      await pending.timeout(const Duration(seconds: 1));
      expect(asked('GET', '/offer'), hasLength(2));
    });

    test('a 429 stops them all, also after starting again', () async {
      final host = await HostPhone.start(worker);
      final phone = await phoneWith('Leo');
      await phone.ask(await host.invite());
      await phone.joinReaches(GroupJoinPhase.compare);
      worker.limitNext = ('/result', 40);
      phone.join.confirmCode();
      await eventually(
        () =>
            phone.installation.read(invitePacesProvider).paused > Duration.zero,
        reason: 'the pause',
      );
      expect(phone.joining.phase, GroupJoinPhase.waitingApproval);
      expect(phone.joining.notReady, isFalse);
      await host.approve();
      await phone.kill();
      worker.requests.clear();
      final saved = phone.prefs.getString('invites.pace')!;
      await phone.start(preferences: {'invites.pace': saved});
      await phone.quiet();
      expect(
        phone.installation.read(invitePacesProvider).paused,
        greaterThan(const Duration(seconds: 20)),
      );
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(
        worker.requests.where((r) => r.path.contains('/invites/')),
        isEmpty,
      );
      expect(phone.told.reserved, 1);
    });

    test(
      'it is of the phone: what one pairing spends, the other does not have',
      () {
        final paces = InvitePaces();
        for (var i = 0; i < 40; i++) {
          paces.sent('one');
        }
        const minute = Duration(minutes: 1);
        expect(paces.roomFor(2, minute), Duration.zero);
        for (var i = 0; i < 20; i++) {
          paces.sent('two');
        }
        expect(paces.ages('two', minute), hasLength(20));
        expect(paces.roomFor(1, minute), greaterThan(Duration.zero));
      },
    );
  });
}
