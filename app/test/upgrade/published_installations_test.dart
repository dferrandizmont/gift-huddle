import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/phone_state.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/wish_plan.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/family_providers.dart';
import 'package:regalos/features/family/application/self_person_gate.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/lock/application/lock_controller.dart';
import 'package:regalos/features/sync/application/pairing_v2_controller.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/data/sync_config.dart';

import '../helpers/groups_harness.dart';
import '../helpers/inherited_phone.dart';
import '../helpers/joining_harness.dart';
import '../helpers/memory_stores.dart';
import '../helpers/phone_harness.dart';
import '../helpers/pump_app.dart' show mockPrefs;
import '../sync/sync_harness.dart' show eventually, kFastTiming;

// Build numbers and expected family data are independent of the stored bytes
// and the code that wrote them.
const _versions = [
  '1.0.0+33',
  '1.0.1+34',
  '1.0.2+35',
  '1.0.3+36',
  '1.0.4+40',
  '1.0.5+42',
  '1.0.6+43',
  '1.0.7+48',
  '1.0.8+49',
  '1.0.9+50',
  '1.0.10+53',
  '1.0.11+58',
  '1.0.12+59',
  '1.0.13+60',
  '1.0.14+61',
  '1.0.15+62',
  '1.0.16+63',
  '1.0.17+64',
  '1.0.18+65',
  '1.0.19+66',
  '1.0.20+74',
  '1.1.0+77',
];

final _timing = SyncTiming(
  debounce: kFastTiming.debounce,
  backoff: kFastTiming.backoff,
  watchBackoff: kFastTiming.watchBackoff,
  invitePoll: kFastTiming.invitePoll,
  inviteHostPoll: kFastTiming.inviteHostPoll,
  inviteTimeout: kFastTiming.inviteTimeout,
  peerPoll: kFastTiming.peerPoll,
  // The fake service has no shared migration write budget to wait out.
  delayMigration: (_) async {},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (releaseIndex, release) in _versions.indexed) {
    test('opens, edits and reopens the $release installation', () async {
      final version = release.split('+').first;
      final snapshot = jsonDecode(
        File('test/upgrade/fixtures/$version.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      expect(snapshot['release'], release);
      debugDefaultTargetPlatformOverride = switch (snapshot['platform']) {
        'ios' => TargetPlatform.iOS,
        'android' => TargetPlatform.android,
        _ => throw StateError('Unknown platform for $release'),
      };
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final stores = InheritedPhone();
      stores.secrets.values.addAll(
        Map<String, String>.from(snapshot['secrets'] as Map),
      );
      for (final entry in (snapshot['files'] as Map<String, dynamic>).entries) {
        stores.files.files[entry.key] = base64Decode(entry.value as String);
      }

      final worker = GroupsWorker(timing: _timing);
      final network = joiningOverrides(worker);
      final phone = PhoneHarness(stores: stores, familyOverrides: network);
      addTearDown(phone.kill);
      expect((await phone.start()).stage, PhoneStage.open);
      expect(
        (await phone.installation.read(lockControllerProvider.future)).pinSet,
        isTrue,
      );
      await phone.unlock();
      final list = phone.opened.listId;
      expect(list, 'AAAAAAAAAAAAAAAAAAAAAg');

      Future<void> check(GiftStatus puzzleStatus) async {
        expect(phone.opened.listId, list);
        final view = phone.opened.fullView;
        expect(phone.people, {'Aritz', 'Nora'});
        expect(view.recipients.map((p) => (p.id, p.name, p.archived)), [
          ('aritz', 'Aritz', false),
          ('leo', 'Leo', true),
          ('nora', 'Nora', false),
        ]);
        expect(view.givers.single.name, 'Leo');
        final occasion = view.occasions.single;
        expect(
          (occasion.id, occasion.month, occasion.day, occasion.budgetCents),
          ('celebration', 12, 25, 8000),
        );
        final gifts = {for (final gift in view.allGifts) gift.id: gift};
        expect(gifts.keys, unorderedEquals(['puzzle', 'book', 'kite']));
        final puzzle = gifts['puzzle']!;
        expect(
          (puzzle.title, puzzle.recipientId, puzzle.giverId, puzzle.occasionId),
          ('Puzle', 'nora', 'giver', 'celebration'),
        );
        expect(
          (puzzle.status, puzzle.plannedCents, puzzle.actualCents),
          (puzzleStatus, 2300, 1950),
        );
        expect(
          (
            gifts['book']!.status,
            gifts['book']!.year,
            gifts['book']!.actualCents,
          ),
          (GiftStatus.delivered, 2026, 0),
        );
        expect(
          (gifts['kite']!.surprise, gifts['kite']!.pendingCents),
          (true, 1200),
        );
        expect(
          phone.opened.doc.record(Collections.gifts, 'discarded')?.isDeleted,
          isTrue,
        );

        if (releaseIndex < 7) {
          expect(view.allVisibleWishes, isEmpty);
          return;
        }
        final wish = view.allVisibleWishes.single;
        expect(
          (wish.id, wish.title, wish.recipientId, wish.occasionId),
          ('skates', 'Patines', 'nora', 'celebration'),
        );
        expect(
          phone.opened.doc
              .record(Collections.wishes, 'discarded-wish')
              ?.isDeleted,
          isTrue,
        );
        final scope = await phone.family
            .read(familyStoreProvider)
            .readScope('nora');
        expect(scope, isNotNull);
        final plan = WishPlan.fromRecord(
          scope!.record('wishPlans', 'reservation')!,
        )!;
        expect(
          (
            plan.sourceWishId,
            plan.claimantPersonId,
            plan.giverId,
            plan.plannedCents,
          ),
          ('skates', 'aritz', 'giver', 3200),
        );
        expect(
          (plan.status, plan.reservedYear, plan.reservedOccasionId),
          (GiftStatus.decided, 2026, 'celebration'),
        );
        expect(scope.record('wishPlans', 'discarded-plan')?.isDeleted, isTrue);
      }

      await check(GiftStatus.bought);
      expect(
        await phone.controller.setGiftStatus('puzzle', GiftStatus.arrived),
        isTrue,
      );
      for (var restart = 0; restart < 2; restart++) {
        expect((await phone.restart()).stage, PhoneStage.open);
        await phone.unlock();
        await check(GiftStatus.arrived);
      }

      await phone.family.read(selfPersonGateActionsProvider).choose('aritz');
      await phone.connect();
      final peer = FakePhone(
        prefs: await mockPrefs(),
        syncHost: null,
        extraOverrides: network,
      );
      addTearDown(peer.dispose);
      final target = peer.container;
      final host = phone.family.read(pairingV2HostProvider.notifier);
      final guest = target.read(pairingV2GuestProvider.notifier);
      await host.start(guestPerson: 'nora');
      await guest.begin(
        phone.family.read(pairingV2HostProvider).link!.split('#').last,
      );
      await eventually(
        () =>
            phone.family.read(pairingV2HostProvider).phase ==
                PairingV2HostPhase.compare &&
            target.read(pairingV2GuestProvider).phase ==
                PairingV2GuestPhase.compare,
      );
      expect(
        target.read(pairingV2GuestProvider).code,
        phone.family.read(pairingV2HostProvider).code,
      );
      guest.confirmCode();
      await host.confirm();
      await eventually(
        () =>
            target.read(pairingV2GuestProvider).phase ==
            PairingV2GuestPhase.done,
      );
      await target
          .read(syncControllerProvider.notifier)
          .acceptSurpriseMigrationNotice();
      final peerFamily = await target.read(familyControllerProvider.future);
      expect(peerFamily.listId, list);
      final peerView = target.read(familyFullViewProvider);
      expect(peerView.recipients.where((p) => !p.archived).map((p) => p.name), [
        'Aritz',
        'Nora',
      ]);
      expect(peerView.allGifts.map((gift) => gift.id), isNot(contains('kite')));
      expect(
        peerFamily.doc.record(Collections.gifts, 'discarded')?.isDeleted,
        isTrue,
      );
      if (releaseIndex >= 7) {
        expect(peerView.allVisibleWishes.map((wish) => wish.id), ['skates']);
        expect(peerView.plansByWish, isEmpty);
      }

      await target
          .read(familyControllerProvider.notifier)
          .upsertRecipient(
            const Recipient(
              id: 'nora',
              name: 'Nora',
              colorIndex: 4,
              archived: false,
            ),
          );
      await eventually(() async {
        await target.read(syncControllerProvider.notifier).syncNow();
        await phone.family.read(syncControllerProvider.notifier).syncNow();
        return phone.family
                .read(familyFullViewProvider)
                .recipientsById['nora']
                ?.colorIndex ==
            4;
      }, reason: 'the updated phone receives a subsequent edit from its peer');
    });
  }
}
