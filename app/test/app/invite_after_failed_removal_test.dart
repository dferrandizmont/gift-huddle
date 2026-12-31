@Timeout(Duration(minutes: 3))
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/sync/application/app_sync_v2_local.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/family/data/family_removal.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/groups/application/group_join.dart';
import 'package:regalos/features/sync/application/pairing_v2_controller.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';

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

  PairingV2HostState hostOf(PhoneHarness phone) =>
      phone.family.read(pairingV2HostProvider);

  Future<String?> syncIdOf(PhoneHarness phone) async =>
      (await phone.family.read(familyStoreProvider).readSyncV2())?.syncId;

  /// Null when the invitation cannot even be made.
  Future<String?> inviteFrom(PhoneHarness phone) async {
    await phone.family
        .read(pairingV2HostProvider.notifier)
        .start(guestPerson: 'h-Nora');
    final link = hostOf(phone).link;
    if (link == null) return null;
    return link.substring(link.indexOf('#') + 1);
  }

  Future<PhoneHarness> letIn(PhoneHarness phone, String invite) async {
    final guest = await phoneWith('Leo');
    await guest.ask(invite);
    await guest.joinReaches(GroupJoinPhase.compare);
    guest.join.confirmCode();
    await eventually(
      () => hostOf(phone).phase == PairingV2HostPhase.compare,
      reason: 'the host',
    );
    await phone.family.read(pairingV2HostProvider.notifier).confirm();
    await guest.joinReaches(GroupJoinPhase.done);
    final joined = guest.joining.groupId!;
    guest.join.unwatch();
    await guest.look(joined);
    return guest;
  }

  for (final failed in [false, true]) {
    test(
      'a phone left alone can invite after ${failed ? 'a failed' : 'no'} removal',
      () async {
        final phone = await phoneWith('Leo');
        for (final name in ['Aritz', 'Nora']) {
          await phone.controller.upsertRecipient(
            Recipient(
              id: 'h-$name',
              name: name,
              colorIndex: 0,
              archived: false,
            ),
          );
        }
        await phone.controller.setSelfRecipient('h-Aritz');
        SyncController sync() =>
            phone.family.read(syncControllerProvider.notifier);
        final id = phone.openId;
        await phone.family.read(
          FutureProvider(
            (ref) => ref
                .read(v2FamilyLockProvider)
                .run(() => ensureV2FamilyWithinLock(ref)),
          ).future,
        );
        await sync().acceptSurpriseMigrationNotice();
        final guest = await letIn(phone, (await inviteFrom(phone))!);
        await sync().acceptSurpriseMigrationNotice();
        await sync().syncNow();
        final node = guest.opened.identity!.node;
        if (failed) {
          worker.offline = true;
          await expectLater(
            phone.actions.remove(id),
            throwsA(isA<FamilyExitUnconfirmed>()),
          );
          worker.offline = false;
          await phone.restart();
        }
        await sync().syncNow();
        final before = (await syncIdOf(phone))!;
        await sync().removeDevice(node);
        await sync().syncNow();
        expect(worker.hasList(before), isFalse);
        expect(await syncIdOf(phone), isNot(before));

        final invite = await inviteFrom(phone);
        expect(invite, isNotNull, reason: hostOf(phone).failureCode);
        final next = await letIn(phone, invite!);
        await sync().syncNow();
        await next.family.read(syncControllerProvider.notifier).syncNow();
        expect(next.people, containsAll(['Aritz', 'Nora', 'Leo']));
        await phone.actions.remove(id);
      },
    );
  }
}
