import 'package:clock/clock.dart' as time;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/access_policy.dart';
import 'package:regalos/core/sync/device_registry.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/person_view.dart';
import 'package:regalos/core/sync/wish_plan.dart';

import 'protected_harness.dart';

void main() {
  const nora = PersonViewIdentity(
    state: PersonIdentityState.approved,
    personId: 'nora',
  );
  const aritz = PersonViewIdentity(
    state: PersonIdentityState.approved,
    personId: 'aritz',
  );
  final clock = clockOf('aritz-phone', 1);
  final base =
      writePublishedPolicy(
            commonWithPeople(clock),
            clock,
            'nora',
            const PolicyState(hideOwnGifts: true, rev: 1),
          )
          .set(clock, Collections.gifts, 'ordinary', giftFields('leo', 'Libro'))
          .set(clock, Collections.wishes, 'wish-a', {
            'recipientId': 'nora',
            'authorPersonId': 'nora',
            'suggested': false,
            'title': 'Bicicleta',
            'year': 2026,
          })
          .set(clock, Collections.wishes, 'wish-b', {
            'recipientId': 'nora',
            'authorPersonId': 'nora',
            'suggested': false,
            'title': 'Álbum',
            'year': 2026,
          });
  final full = base
      .set(clock, Collections.gifts, 'late', giftFields('nora', 'Taza'))
      .set(clock, Collections.surprises, 'secret', giftFields('nora', 'Botas'))
      .set(clock, Collections.wishPlans, 'claim', {
        'recipientId': 'nora',
        'sourceWishId': 'wish-a',
        'claimantPersonId': 'aritz',
        'title': 'Bicicleta',
        'status': 'bought',
      });

  test(
    'the projection cache compares every identity field and the document',
    () {
      const identity = PersonViewIdentity(
        state: PersonIdentityState.approved,
        personId: 'nora',
      );
      final cases = {
        'state': const PersonViewIdentity(
          state: PersonIdentityState.revoked,
          personId: 'nora',
        ),
        'list': const PersonViewIdentity(
          state: PersonIdentityState.approved,
          listId: kListId,
          personId: 'nora',
        ),
        'person': aritz,
        'local person': const PersonViewIdentity(
          state: PersonIdentityState.approved,
          personId: 'nora',
          localPersonId: 'nora',
        ),
        'hidden people': const PersonViewIdentity(
          state: PersonIdentityState.approved,
          personId: 'nora',
          ownHiddenPeople: {'leo'},
        ),
        'rules': const PersonViewIdentity(
          state: PersonIdentityState.approved,
          personId: 'nora',
          rules: IdentityRules.common4,
        ),
      };
      final cache = PersonViewCache();
      for (final entry in cases.entries) {
        final previous = cache.project(full, identity);
        expect(cache.project(full, nora), same(previous));
        expect(
          cache.project(full, entry.value),
          isNot(same(previous)),
          reason: entry.key,
        );
        expect(
          cache.project(full, identity),
          isNot(same(previous)),
          reason: 'single slot for ${entry.key}',
        );
      }
      final previous = cache.project(full, identity);
      final anotherDoc = full.set(clock, Collections.gifts, 'ordinary', {
        'status': 'bought',
      });
      expect(cache.project(anotherDoc, identity), isNot(same(previous)));
    },
  );

  test(
    'pending deletes have one slot and leave the base projection intact',
    () {
      final cache = PersonViewCache();
      final previous = cache.project(full, aritz);
      final pending = cache.project(
        full,
        aritz,
        pendingGiftIds: (_) => {'ordinary'},
      );
      expect(pending.giftRecord('ordinary'), isNull);
      expect(cache.project(full, aritz), same(previous));
      expect(
        cache.project(full, aritz, pendingGiftIds: (_) => {'ordinary'}),
        same(pending),
      );
      final changed = cache.project(
        full,
        aritz,
        pendingGiftIds: (_) => {'secret'},
      );
      expect(changed, isNot(same(pending)));
      expect(changed.giftRecord('ordinary'), isNotNull);
      expect(changed.giftRecord('secret'), isNull);
      expect(
        cache.project(full, aritz, pendingGiftIds: (_) => {}),
        same(previous),
      );
      expect(
        cache.project(full, aritz, pendingGiftIds: (_) => {'secret'}),
        isNot(same(changed)),
      );
    },
  );

  test(
    'default projection refreshes orphan plan gifts at the year boundary',
    () {
      final withOrphan = full.set(clock, Collections.wishPlans, 'orphan', {
        'recipientId': 'nora',
        'sourceWishId': 'missing',
        'claimantPersonId': 'aritz',
        'title': 'Libro',
        'status': 'bought',
      });
      var now = DateTime(2026, 12, 31);
      time.withClock(time.Clock(() => now), () {
        final cache = PersonViewCache();
        final view = cache.project(withOrphan, aritz);
        final doc = view.viewDocument().doc;
        final typed = view.toFamilyView();
        expect(view.viewDocument().doc, same(doc));
        expect(view.toFamilyView(), same(typed));
        expect(
          typed.gifts.singleWhere((gift) => gift.id == 'orphan').year,
          2026,
        );
        expect(view.toFamilyView(includePlanGifts: false).planGiftIds, isEmpty);

        now = DateTime(2027);
        expect(cache.project(withOrphan, aritz), isNot(same(view)));
        expect(view.viewDocument().doc, isNot(same(doc)));
        final updated = view.toFamilyView();
        expect(updated, isNot(same(typed)));
        expect(
          updated.gifts.singleWhere((gift) => gift.id == 'orphan').year,
          2027,
        );
      });
    },
  );

  for (final status in [
    PersonIdentityState.unknown,
    PersonIdentityState.ambiguous,
    PersonIdentityState.pending,
    PersonIdentityState.revoked,
    PersonIdentityState.transitioning,
    PersonIdentityState.historical,
  ]) {
    test('$status closes private records and possible own gifts', () {
      final closed = PersonView.fromDoc(
        full,
        PersonViewIdentity(
          state: status,
          localPersonId: 'aritz',
          ownHiddenPeople: const {'nora'},
        ),
      );
      expect(closed.canWrite, isFalse);
      expect(closed.giftRecord('secret'), isNull);
      expect(closed.giftRecord('late'), isNull);
      expect(closed.giftRecord('ordinary'), isNotNull);
      expect(closed.doc.recordsIn(Collections.wishPlans), isEmpty);
      expect(closed.toFamilyView().visibleWishes, hasLength(2));
      final noHistory = PersonView.fromDoc(
        full,
        PersonViewIdentity(state: status, localPersonId: 'leo'),
      );
      expect(noHistory.toFamilyView().allGifts, isEmpty);
    });
  }

  test('a first mobile can work before choosing its person', () {
    final local = PersonView.fromDoc(
      full,
      const PersonViewIdentity(state: PersonIdentityState.local),
    );
    expect(local.canWrite, isTrue);
    expect(local.giftRecord('ordinary'), isNotNull);
    expect(local.giftRecord('secret'), isNull);
  });

  test('RG 4 local view keeps a historical person hidden', () {
    final doc = writePublishedPolicy(
      full,
      clock,
      'nora',
      const PolicyState(hideOwnGifts: false, rev: 2),
    );
    final local = PersonView.fromDoc(
      doc,
      const PersonViewIdentity(
        state: PersonIdentityState.local,
        personId: 'nora',
        ownHiddenPeople: {'nora'},
        rules: IdentityRules.common4,
      ),
    );
    expect(local.canWrite, isTrue);
    expect(local.giftRecord('late'), isNull);
    expect(local.giftRecord('ordinary'), isNotNull);
  });

  test('approved identities and a web vouched for by its mobile', () async {
    final family = await Family.create();
    final web = await Phone.create('nora-web', 'nora', 4);
    final record = await DeviceRecord.create(
      keys: web.keys,
      listId: kListId,
      deviceId: web.id,
      personId: 'nora',
      kind: DeviceKind.web,
    );
    final registry = await family.registry.withRecord(record);
    final vouch = await Vouch.create(
      keys: family.nora.keys,
      voucher: await family.nora.record(),
      record: record,
    );
    final root = await family.nora.viewOf(await registry.withVouch(vouch));
    final evidence = PersonViewIdentity.web(
      root: root,
      webDeviceId: web.id,
      rootHistory: const {'leo'},
    );
    expect(evidence.state, PersonIdentityState.webApproved);
    final browser = PersonView.fromDoc(full, evidence);
    expect(browser.toFamilyView().allGifts, isEmpty);
    expect(browser.wishPlanRows('nora'), isEmpty);
    final unvouched = PersonViewIdentity.web(
      root: await family.nora.viewOf(registry),
      webDeviceId: web.id,
    );
    expect(unvouched.ownHiddenPeople, {'nora'});
    final closed = PersonView.fromDoc(full, unvouched);
    expect(closed.canWrite, isFalse);
    expect(closed.toFamilyView().allGifts, isEmpty);
    expect(closed.doc.recordsIn(Collections.wishPlans), isEmpty);
    final mobile = PersonViewIdentity.mobile(
      registry: family.viewOf(family.nora),
      localPersonId: 'nora',
    );
    expect(mobile.state, PersonIdentityState.approved);
    expect(
      PersonView.fromDoc(
        full,
        mobile,
      ).sameVisibleContents(PersonView.fromDoc(full, nora)),
      isTrue,
    );
  });

  test(
    'RG 4 keeps signed and local history after the mobile is approved',
    () async {
      final family = await Family.create();
      final nora = family.nora;
      Future<RegistryView> view(DeviceRegistry registry) => registry.viewFor(
        me: nora.id,
        mySigningKey: nora.keys.publicKeys.signing,
        livePeople: kPeople,
        rules: IdentityRules.common4,
      );
      final changed = await changePerson(
        registry: family.registry,
        view: await view(family.registry),
        myKeys: nora.keys,
        personId: 'leo',
      );
      final registry = await view(changed.registry);
      final doc = writePublishedPolicy(
        full,
        clock,
        'nora',
        const PolicyState(hideOwnGifts: false, rev: 2),
      ).set(clock, Collections.gifts, 'other', giftFields('aritz', 'Cometa'));
      final mobile = PersonView.mobile(
        doc,
        registry: registry,
        localPersonId: 'nora',
      );
      expect(mobile.hasApprovedIdentity, isTrue);
      expect(mobile.personId, 'leo');
      expect(mobile.ownPeople, {'nora', 'leo'});
      expect(mobile.toFamilyView().allGifts.map((gift) => gift.id), ['other']);
      expect(mobile.wishPlanRows('nora'), isEmpty);
      expect(
        mobile.visiblePendingSurprise(
          doc,
          doc.record(Collections.surprises, 'secret')!,
          scope: 'nora',
          hiddenGiftIds: const {},
        ),
        isNull,
      );

      final showCurrent = writePublishedPolicy(
        doc,
        clock,
        'leo',
        const PolicyState(hideOwnGifts: false, rev: 1),
      );
      final current = PersonView.mobile(
        showCurrent,
        registry: registry,
        localPersonId: 'nora',
      );
      expect(current.giftRecord('ordinary'), isNull);
      expect(current.giftRecord('late'), isNull);
      final withHistory = PersonView.mobile(
        showCurrent,
        registry: registry,
        localPersonId: 'leo',
        history: const {'aritz', 'leo'},
      );
      expect(withHistory.ownPeople, {'aritz', 'nora', 'leo'});
      expect(withHistory.toFamilyView().allGifts, isEmpty);

      final unassigned = await changePerson(
        registry: changed.registry,
        view: registry,
        myKeys: nora.keys,
        personId: null,
      );
      final evidence = PersonViewIdentity.mobile(
        registry: await view(unassigned.registry),
        localPersonId: 'nora',
      );
      expect(evidence.state, PersonIdentityState.unknown);
      expect(evidence.ownHiddenPeople, {'nora', 'leo'});
      final unknown = PersonView.fromDoc(doc, evidence);
      expect(unknown.canWrite, isFalse);
      expect(unknown.toFamilyView().allGifts, isEmpty);
      expect(unknown.toFamilyView().allVisibleWishes, isEmpty);
    },
  );

  test(
    'RG 4 hides ordinary gifts for the current person in every view',
    () async {
      final family = await Family.create();
      final nora = family.nora;
      final web = await Phone.create('nora-web', 'nora', 4);
      final webRecord = await DeviceRecord.create(
        keys: web.keys,
        listId: kListId,
        deviceId: web.id,
        personId: 'nora',
        kind: DeviceKind.web,
      );
      final registry = await family.registry.withDeclarations(
        records: [webRecord],
        vouches: [
          await Vouch.create(
            keys: nora.keys,
            voucher: await nora.record(),
            record: webRecord,
          ),
        ],
      );
      final view = await registry.viewFor(
        me: nora.id,
        mySigningKey: nora.keys.publicKeys.signing,
        livePeople: kPeople,
        rules: IdentityRules.common4,
      );
      final gifts = commonWithPeople(clock)
          .set(clock, Collections.gifts, 'own', giftFields('nora', 'Libro'))
          .set(
            clock,
            Collections.gifts,
            'other',
            giftFields('aritz', 'Cometa'),
          );
      for (final hide in [null, false, true]) {
        final doc = hide == null
            ? gifts
            : writePublishedPolicy(
                gifts,
                clock,
                'nora',
                PolicyState(hideOwnGifts: hide, rev: 1),
              );
        final projections = [
          PersonView.fromDoc(
            doc,
            const PersonViewIdentity(
              state: PersonIdentityState.local,
              rules: IdentityRules.common4,
              personId: 'nora',
            ),
          ),
          PersonView.mobile(doc, registry: view, localPersonId: 'nora'),
          PersonView.web(doc, pairingMobile: view, webDeviceId: web.id),
        ];
        for (final projection in projections) {
          expect(projection.personId, 'nora');
          expect(projection.canWrite, isTrue);
          expect(projection.toFamilyView().allGifts.map((gift) => gift.id), [
            'other',
          ]);
        }
      }
    },
  );

  test(
    'RG 4 web follows the selected pairing mobile and closes with it',
    () async {
      final aritz = await Phone.create('aritz-phone', 'aritz', 1);
      final nora = await Phone.create('nora-phone', 'nora', 3);
      final web = await Phone.create('nora-web', 'nora', 4);
      final record = await DeviceRecord.create(
        keys: web.keys,
        listId: kListId,
        deviceId: web.id,
        personId: 'nora',
        kind: DeviceKind.web,
      );
      final registry = await (await registryOf([aritz, nora])).withDeclarations(
        records: [record],
        vouches: [
          await Vouch.create(
            keys: nora.keys,
            voucher: await nora.record(),
            record: record,
          ),
        ],
      );
      Future<RegistryView> view(DeviceRegistry registry, Phone phone) =>
          registry.viewFor(
            me: phone.id,
            mySigningKey: phone.keys.publicKeys.signing,
            livePeople: kPeople,
            rules: IdentityRules.common4,
          );
      PersonView browser(RegistryView pairingMobile) => PersonView.web(
        full,
        pairingMobile: pairingMobile,
        webDeviceId: web.id,
        localPersonId: 'nora',
        rootHistory: const {'aritz'},
      );
      final root = await view(registry, nora);
      expect(browser(root).personId, 'nora');
      final otherMobile = await view(registry, aritz);
      expect(otherMobile.member(web.id), isNotNull);
      expect(browser(otherMobile).canWrite, isFalse);

      final changed = await changePerson(
        registry: registry,
        view: root,
        myKeys: nora.keys,
        personId: 'leo',
      );
      final changedRoot = await view(changed.registry, nora);
      final open = browser(changedRoot);
      expect(open.canWrite, isTrue);
      expect(open.personId, 'leo');
      expect(open.ownPeople, {'aritz', 'nora', 'leo'});
      expect(open.toFamilyView().allGifts, isEmpty);
      final resolved = await (await view(
        changed.registry,
        aritz,
      )).resolveOwnPhoneView(web.id, 'leo', phoneAvailable: (_) => true);
      expect(resolved?.rules, IdentityRules.common4);
      expect(resolved?.me, nora.id);

      final unassigned = await changePerson(
        registry: changed.registry,
        view: changedRoot,
        myKeys: nora.keys,
        personId: null,
      );
      final revokedMobile = await revokeDevice(
        registry: changed.registry,
        view: await view(changed.registry, aritz),
        myKeys: aritz.keys,
        deviceId: nora.id,
      );
      final revokedWeb = await revokeDevice(
        registry: changed.registry,
        view: changedRoot,
        myKeys: nora.keys,
        deviceId: web.id,
      );
      for (final closedRegistry in [
        unassigned.registry,
        revokedMobile.registry,
        revokedWeb.registry,
      ]) {
        final closed = browser(await view(closedRegistry, nora));
        expect(closed.canWrite, isFalse);
        expect(closed.personId, isNull);
        expect(closed.toFamilyView().allGifts, isEmpty);
      }
    },
  );

  test('orphaned, withdrawn and contradictory sources stay private', () {
    final extra = full
        .set(clock, Collections.wishPlans, 'orphan', {
          'recipientId': 'nora',
          'sourceWishId': 'missing',
          'claimantPersonId': 'aritz',
          'title': 'Copia',
          'status': 'decided',
        })
        .delete(clock, Collections.wishes, 'wish-a');
    final before = PersonView.fromDoc(full, aritz);
    final view = PersonView.fromDoc(extra, aritz);
    final rows = view.wishPlanRows('nora');
    final orphan = rows.singleWhere((row) => row.sourceWishId == 'missing');
    expect(orphan.wish, isNull);
    expect(PersonView.sourceUncertain(orphan), isTrue);
    expect(
      rows.singleWhere((row) => row.sourceWishId == 'wish-a').state,
      WishPlanState.removedFromList,
    );
    expect(before.sameVisibleContents(view), isFalse);
    expect(
      PersonView.fromDoc(extra, nora).doc.recordsIn(Collections.wishPlans),
      isEmpty,
    );
    final contradictory = extra.merge(full).set(
      clock,
      Collections.wishPlans,
      'wrong-source',
      {
        'recipientId': 'leo',
        'sourceWishId': 'wish-b',
        'claimantPersonId': 'aritz',
        'title': 'Copia',
        'status': 'decided',
      },
    );
    expect(
      PersonView.fromDoc(
        contradictory,
        aritz,
      ).doc.record(Collections.wishPlans, 'wrong-source'),
      isNull,
    );
    expect(
      PersonView.fromDoc(
        contradictory,
        nora,
      ).sameVisibleContents(PersonView.fromDoc(extra, nora)),
      isTrue,
    );
  });

  test(
    'zero and twenty surprises give Nora the same wishes, order and totals',
    () {
      var changed = full;
      for (var i = 1; i < 20; i++) {
        changed = changed.set(
          clock,
          Collections.surprises,
          'secret$i',
          giftFields('nora', 'Regalo $i', plannedCents: 500),
        );
      }
      final before = PersonView.fromDoc(base, nora);
      final after = PersonView.fromDoc(changed, nora);
      expect(
        after.toFamilyView().visibleWishes,
        before.toFamilyView().visibleWishes,
      );
      expect(
        after.toFamilyView().budget().total,
        before.toFamilyView().budget().total,
      );
      expect(after.sameVisibleContents(before), isTrue);
      expect(
        PersonView.fromDoc(
          changed,
          aritz,
        ).sameVisibleContents(PersonView.fromDoc(base, aritz)),
        isFalse,
      );
      final newerClock = base.set(clock, Collections.gifts, 'ordinary', {
        'title': 'Libro',
      });
      expect(
        PersonView.fromDoc(newerClock, nora).sameVisibleContents(before),
        isTrue,
      );
    },
  );
}
