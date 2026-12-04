import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/pairing_v2.dart';
import 'package:regalos/core/sync/protected_doc.dart';
import 'package:regalos/dev/main_store_demo.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/protection_providers.dart';
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/lock/application/lock_controller.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/legacy_family_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the local RG 4 demo opens as Leo with Nora’s sample wishes', () async {
    SharedPreferences.setMockInitialValues({});
    final demo = await createStoreDemo(await SharedPreferences.getInstance());
    addTearDown(demo.dispose);

    final view = (await demo.read(
      familyControllerProvider.notifier,
    ).currentPersonView())!;
    expect(view.personId, 'leo');
    expect(view.doc.recordsIn(Collections.wishes), isNotEmpty);
    final gifts = view.toFamilyView().allGifts;
    expect(gifts.where((gift) => gift.recipientId == 'aritz'), isNotEmpty);
    expect(gifts.where((gift) => gift.recipientId == 'leo'), isEmpty);
  });

  test('the protected RG 4 demo keeps its surprises in the common', () async {
    SharedPreferences.setMockInitialValues({});
    final demo = await createStoreDemo(
      await SharedPreferences.getInstance(),
      protect: 1,
    );
    addTearDown(demo.dispose);

    final family = await demo.read(familyControllerProvider.future);
    final store = demo.read(familyStoreProvider);
    expect(await store.readCommonFormatFloor(), 4);
    expect((await store.readSlots()).people, isEmpty);
    expect(
      family.doc.recordsIn(Collections.surprises).where((row) => row['recipientId'] == 'leo'),
      isNotEmpty,
    );
    final view = (await demo.read(
      familyControllerProvider.notifier,
    ).currentPersonView())!;
    expect(view.personId, 'leo');
    expect(view.toFamilyView().allGifts.where((gift) => gift.recipientId == 'leo'), isEmpty);
  });

  for (final (people, scale, protect, self) in [
    (13, 8, 6, 'perf-person-0'),
    (0, 0, 1, 'leo'),
  ]) {
    test(
      'DEMO_PROTECT=$protect opens encrypted scopes and hides own gifts',
      () async {
        useLegacyFamilyFormat();
        SharedPreferences.setMockInitialValues({});
        final demo = await createStoreDemo(
          await SharedPreferences.getInstance(),
          people: people,
          scale: scale,
          protect: protect,
          lock: true,
        );
        addTearDown(demo.dispose);

        final lock = demo.read(lockControllerProvider.notifier);
        expect((await demo.read(lockControllerProvider.future)).locked, isTrue);
        await lock.unlock('2468');
        expect(
          (await demo.read(lockControllerProvider.future)).locked,
          isFalse,
        );

        final family = await demo.read(familyControllerProvider.future);
        expect(syncProtocolOf(family.doc), kSyncProtocolV2);
        expect(family.identity?.paired, isTrue);
        expect(family.identity?.selfRecipientId, self);
        final view = (await demo.read(localRegistryViewProvider.future))!;
        expect(view.myPerson, self);
        expect(view.accompanied(self), isTrue);

        final protected = {
          self,
          for (var i = 0; i < protect; i++) 'perf-person-$i',
        };
        final open = protected.difference({self});
        final store = demo.read(familyStoreProvider);
        final slots = await store.readSlots();
        expect(slots.people, unorderedEquals(protected));
        final keys = await demo
            .read(deviceKeysStoreProvider)
            .readKeyring(family.doc.listId);
        expect(keys.people, unorderedEquals(open));
        expect(await store.readScope(self), isNull);

        final projection = (await demo.read(
          authorizedProjectionProvider.future,
        ))!;
        expect(projection.openedScopes.keys, unorderedEquals(open));
        expect(projection.lockedBlocks, [SecretBlock(self)]);
        expect(demo.read(secretBlocksProvider), [SecretBlock(self)]);
        expect(projection.view.recipients, hasLength(people == 0 ? 4 : people));
        expect(
          projection.view.gifts.where((g) => g.recipientId == self),
          isEmpty,
        );
        for (final person in protected) {
          expect(slots.authenticatedPolicy(person, view)?.hideOwnGifts, isTrue);
          expect(projection.policies[person]?.hideOwnGifts, isTrue);
        }
        final localScopes = <String, FamilyDoc>{};
        for (final person in open) {
          final local = await store.readScope(person);
          expect(local?.collections[Collections.gifts]?.values, isNotEmpty);
          localScopes[person] = local!;
          final gifts = projection.view.gifts.where(
            (g) => g.recipientId == person,
          );
          expect(gifts, hasLength(scale == 0 ? 1 : scale));
          expect(
            gifts.every((g) => projection.secretGiftIds.contains(g.id)),
            isTrue,
          );
        }

        if (people != 13) return;
        final year = clock.now().year;
        final keyPeople = keys.people;
        AuthorizedProjection compose() => composeAuthorized(
          common: family.doc,
          opened: projection.openedScopes,
          slots: slots,
          keyPeople: keyPeople,
          view: view,
          currentYear: year,
          includeArchived: true,
          localScopes: localScopes,
          hiddenGiftIds: family.hiddenGiftIds,
          ownPeople: {self},
        );

        final times = <int>[];
        final timer = Stopwatch()..start();
        final composed = compose();
        timer.stop();
        final first = timer.elapsedMicroseconds;
        for (var i = 0; i < 100; i++) {
          timer
            ..reset()
            ..start();
          compose();
          timer.stop();
          times.add(timer.elapsedMicroseconds);
        }
        times.sort();
        final p95 = times[94];
        debugPrintSynchronously(
          'DEMO_PEOPLE=13 DEMO_PROTECT=6 DEMO_SCALE=8 composition '
          '(first / median / p95, µs): $first / ${times[50]} / $p95',
        );
        expect(p95, lessThan(8000));
        expect(composed.doc.canonicalJson(), projection.doc.canonicalJson());
        expect(composed.policies, projection.policies);
        expect(composed.lockedBlocks, projection.lockedBlocks);
        expect(composed.secretGiftIds, projection.secretGiftIds);
        expect(composed.planGiftIds, projection.planGiftIds);
      },
    );
  }
}
