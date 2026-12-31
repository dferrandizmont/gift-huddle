import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/protected_envelope.dart';
import 'package:regalos/core/sync/wish_plan.dart';
import 'package:regalos/features/family/application/deliveries.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/web_device/data/web_family_store.dart';

import '../sync/protected_harness.dart' show giftFields;
import 'web_engine_support.dart';
import 'web_gift_move_support.dart';
import 'web_secrets_test.dart' show protectNora;

const _occasion = Occasion(
  id: 'christmas',
  kind: OccasionKind.santa,
  rawKind: 'santa',
  name: 'Navidad',
  month: 12,
  day: 25,
  recurring: true,
  archived: false,
  budgetCents: 5000,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a queued reservation is cleared when its person was deleted', () async {
    final f = MoveFamily();
    await f.setUp(
      seed: (doc, c) => doc.set(c, Collections.wishes, 'wish', {
        'recipientId': 'casa',
        'authorPersonId': 'casa',
        'suggested': false,
        'title': 'Libro',
        'year': 2026,
      }),
    );
    final claim = await f.engine.claimWish('wish');
    expect(claim.ok, isTrue);
    expect((await f.queue.entries()).single.newPlans, contains(claim.planId));
    final edit = await f.engine.editPlan(
      'casa',
      claim.planId!,
      const PrivatePlanPatch(giverNote: 'Papel de regalo'),
    );
    expect(edit.ok, isTrue);
    final queued = await f.queue.entries();
    expect(queued, hasLength(2));
    expect(
      queued.last.delta.record(
        Collections.wishPlans,
        claim.planId!,
      )?['recipientId'],
      isNull,
    );
    final common = await f.remote();
    final deleted = common.delete(
      HlcClock(node: 'leo-phone', last: common.maxStamp),
      Collections.recipients,
      'casa',
    );
    await f.publish(deleted);
    await f.syncWeb();
    expect(await f.queue.entries(), isEmpty);
    expect(
      (await f.remote()).record(Collections.recipients, 'casa')!.isDeleted,
      isTrue,
    );
  });

  test(
    'web delivery skips a gift moved out of the reviewed celebration',
    () async {
      final f = MoveFamily();
      await f.setUp(
        seed: (doc, c) => doc
            .set(c, Collections.occasions, _occasion.id, _occasion.toFields())
            .set(c, Collections.gifts, 'book', {
              ...giftFields('casa', 'Libro'),
              'occasionId': _occasion.id,
              'status': 'bought',
            }),
      );
      final common = await f.remote();
      final gift = Gift.fromRecord(common.record(Collections.gifts, 'book')!)!;
      final reviewed = deliverySelectionOf(gift, _occasion);
      await f.publish(
        common.set(
          HlcClock(node: 'leo-phone', last: common.maxStamp),
          Collections.gifts,
          'book',
          {'occasionId': null},
        ),
      );
      await f.syncWeb();
      final result = await f.container
          .read(deliveryServiceProvider)
          .deliver({'book'}, reviewed: {'book': reviewed});
      expect(result.count, 0);
      expect(result.skipped, 1);
      expect(result.undo, isNull);
      expect(await f.queue.entries(), isEmpty);
    },
  );

  for (final generalEditor in [true, false]) {
    test('web preserves the budget of a year with only a reservation '
        '(general editor: $generalEditor)', () async {
      final f = MoveFamily();
      final current = currentEditionYear(_occasion, DateTime.now())!;
      final year = current - 2;
      final delivered = DateTime(year, 12, 25, 12);
      await f.setUp(
        seed: (doc, c) {
          final seeded = doc.set(
            c,
            Collections.occasions,
            _occasion.id,
            _occasion.toFields(),
          );
          return withClock(
            Clock.fixed(delivered),
            () => seeded.set(
              HlcClock(node: 'aritz-phone'),
              Collections.wishPlans,
              'old-plan',
              {
                'recipientId': 'casa',
                'claimantPersonId': 'aritz',
                'sourceWishId': 'old-wish',
                'reservedYear': year,
                'reservedOccasionId': _occasion.id,
                'title': 'Libro',
                'status': 'delivered',
              },
            ),
          );
        },
      );
      expect(
        f.engine.wishPlanRows('casa').single.plans.single.planId,
        'old-plan',
      );
      await withClock(Clock.fixed(f.time), () async {
        if (generalEditor) {
          await f.web.upsertOccasion(
            _occasion.copyWith(budgetCents: 8000),
            original: _occasion,
          );
        } else {
          await f.container.read(deliveryServiceProvider).setBudget((
            occasionId: _occasion.id,
            year: current,
          ), 8000);
        }
        await f.syncWeb();
        await f.reopenWeb();
        await f.pull(f.leo);
        final remote = (await f.remote()).record(
          Collections.occasions,
          _occasion.id,
        )!;
        final mobile = f.leo.common.record(
          Collections.occasions,
          _occasion.id,
        )!;
        final web = (await f.store.load())!.doc.record(
          Collections.occasions,
          _occasion.id,
        )!;
        for (final record in [remote, mobile, web]) {
          final budget = Occasion.fromRecord(record)!;
          expect(budget.budgetCentsFor(year, current: false), 5000);
          expect(budget.budgetCentsFor(current - 1, current: false), 5000);
          expect(budget.budgetCentsFor(current, current: true), 8000);
        }
      });
    });
  }

  test('RG 4 queues one action for gifts and the web person’s plan', () async {
    final f = MoveFamily();
    await f.setUp(
      seed: (doc, c) {
        var seeded = doc
            .set(c, Collections.occasions, _occasion.id, _occasion.toFields())
            .set(
              c,
              Collections.gifts,
              'ordinary',
              giftFields('casa', 'Libro')..['status'] = 'bought',
            )
            .set(
              c,
              Collections.surprises,
              'secret',
              giftFields('leo', 'Patinete')..['status'] = 'wrapped',
            )
            .set(c, Collections.surprises, 'own', giftFields('aritz', 'Bici'));
        for (final id in ['wish-a', 'wish-b']) {
          seeded = seeded.set(c, Collections.wishes, id, {
            'recipientId': 'nora',
            'authorPersonId': 'nora',
            'suggested': false,
            'title': 'Libro',
            'occasionId': _occasion.id,
            'year': 2026,
          });
        }
        return seeded;
      },
    );
    final other = await f.leo.controller.claimWish('wish-b');
    expect(other.write.ok, isTrue);
    await f.publish(f.leo.common);
    await f.syncWeb();
    final own = await f.engine.claimWish('wish-a');
    expect(own.ok, isTrue);
    await f.syncWeb();
    final service = f.container.read(deliveryServiceProvider);
    final result = await service.deliver({
      'ordinary',
      'secret',
      'own',
      own.planId!,
      other.write.planId!,
      'unknown',
    });
    expect(result.count, 3);
    final entries = await f.queue.entries();
    expect(entries.every((entry) => entry.commonV4), isTrue);
    expect(
      [
        for (final entry in entries)
          for (final MapEntry(key: collection, value: records)
              in entry.delta.collections.entries)
            for (final id in records.keys) (collection, id),
      ],
      unorderedEquals([
        (Collections.gifts, 'ordinary'),
        (Collections.surprises, 'secret'),
        (Collections.wishPlans, own.planId),
      ]),
    );
    await f.syncWeb();
    final remote = await f.remote();
    final c = HlcClock(node: 'leo-phone', last: remote.maxStamp);
    await f.publish(
      remote.set(c, Collections.gifts, 'ordinary', {'actualCents': 2450}).set(
        c,
        Collections.surprises,
        'secret',
        {'status': 'arrived'},
      ),
    );
    await f.syncWeb();
    expect(await result.undo!(), (restored: 2, kept: 1));
    await f.syncWeb();
    final restored = await f.remote();
    expect(restored.record(Collections.gifts, 'ordinary')!['status'], 'bought');
    expect(
      restored.record(Collections.gifts, 'ordinary')!['actualCents'],
      2450,
    );
    expect(
      restored.record(Collections.surprises, 'secret')!['status'],
      'arrived',
    );
    expect(
      restored.record(Collections.wishPlans, own.planId!)!['status'],
      'decided',
    );
    expect(
      restored.record(Collections.wishPlans, other.write.planId!)!['status'],
      'decided',
    );

    final year = currentEditionYear(_occasion, f.time)!;
    await service.setBudget((occasionId: _occasion.id, year: year), 0);
    await f.syncWeb();
    final budget = Occasion.fromRecord(
      (await f.remote()).record(Collections.occasions, _occasion.id)!,
    )!;
    expect(budget.budgetCentsFor(year, current: true), 0);
    expect(budget.budgetCentsFor(year - 1, current: false), 5000);
  });

  test('a gift deleted elsewhere does not hold back the rest', () async {
    final f = MoveFamily();
    await f.setUp(
      seed: (doc, c) {
        var seeded = doc;
        for (final id in ['one', 'two', 'gone']) {
          seeded = seeded.set(
            c,
            Collections.gifts,
            id,
            giftFields('casa', 'Libro')..['status'] = 'bought',
          );
        }
        return seeded;
      },
    );
    await f.syncWeb();
    final service = f.container.read(deliveryServiceProvider);
    expect((await service.deliver({'one', 'two', 'gone'})).count, 3);
    // Before the web sends it, a phone deletes one of them.
    final remote = await f.remote();
    await f.publish(
      remote.delete(
        HlcClock(node: 'leo-phone', last: remote.maxStamp),
        Collections.gifts,
        'gone',
      ),
    );
    await f.syncWeb();
    await f.syncWeb();
    final synced = await f.remote();
    for (final id in ['one', 'two']) {
      expect(synced.record(Collections.gifts, id)!['status'], 'delivered');
    }
    expect(synced.record(Collections.gifts, 'gone')!.isDeleted, isTrue);
    expect(await f.queue.entries(), isEmpty);
  });

  test(
    'queued deliveries are checked after a restart against the latest list',
    () async {
      final f = MoveFamily();
      await f.setUp(
        seed: (doc, c) {
          var seeded = doc.set(
            c,
            Collections.occasions,
            _occasion.id,
            _occasion.toFields(),
          );
          for (final (id, person, occasion) in [
            ('occasion', 'nora', _occasion.id),
            ('person', 'casa', null),
            ('valid', 'nora', null),
            ('old-queue', 'nora', _occasion.id),
          ]) {
            seeded = seeded.set(c, Collections.gifts, id, {
              ...giftFields(person, 'Libro'),
              'occasionId': occasion,
              'status': 'bought',
            });
          }
          return seeded.set(c, Collections.wishes, 'wish', {
            'recipientId': 'nora',
            'authorPersonId': 'nora',
            'suggested': false,
            'title': 'Libro',
            'year': 2026,
          });
        },
      );
      final claim = await f.engine.claimWish('wish');
      expect(claim.ok, isTrue);
      final id = claim.planId!;
      await f.syncWeb();
      expect(
        (await f.engine.editPlan(
          'nora',
          id,
          const PrivatePlanPatch(status: GiftStatus.bought),
        )).ok,
        isTrue,
      );
      await f.syncWeb();
      final service = f.container.read(deliveryServiceProvider);
      expect(
        (await service.deliver({'occasion', 'person', 'valid', id})).count,
        4,
      );

      final remote = await f.remote();
      final c = HlcClock(node: 'leo-phone', last: remote.maxStamp);
      // v1.1.0 stored only the delivery delta and the ordinary gift metadata.
      await f.queue.add(
        FamilyDoc.empty(remote.listId)
            .set(c, Collections.gifts, 'old-queue', {'status': 'delivered'}),
        commonV4: true,
        giftPeople: {
          'old-queue': ['nora'],
        },
      );
      final competing = await f.leo.controller.claimWish('wish');
      expect(competing.write.ok, isTrue);
      await f.publish(
        remote
            .merge(f.leo.common)
            .set(c, Collections.occasions, _occasion.id, {'archived': true})
            .set(c, Collections.recipients, 'casa', {'archived': true}),
      );

      for (var start = 0; start < 2; start++) {
        await f.reopenWeb();
        await f.syncWeb();
        final synced = await f.remote();
        for (final id in ['occasion', 'person']) {
          expect(
            synced.record(Collections.gifts, id)!['status'],
            'bought',
            reason: id,
          );
        }
        expect(synced.record(Collections.wishPlans, id)!['status'], 'bought');
        expect(
          synced.record(Collections.wishPlans, competing.write.planId!),
          isNotNull,
        );
        for (final id in ['valid', 'old-queue']) {
          expect(
            synced.record(Collections.gifts, id)!['status'],
            'delivered',
            reason: id,
          );
        }
        expect(await f.queue.entries(), isEmpty);
      }
    },
  );

  test(
    'legacy web sends a large lot in several inboxes and carries an idea',
    () async {
      final today = DateTime(2027, 2, 1, 12);
      await withClock(Clock.fixed(today), () async {
        final h = WebHarness(webPerson: 'aritz', now: () => today);
        addTearDown(h.close);
        await h.setup();
        await protectNora(h);
        final c = h.phone.clock;
        final ids = {for (var i = 0; i <= kMaxWebInboxRecords; i++) 'book-$i'};
        final old = DateTime(2026, 12, 1, 12);
        var scope = h.phone.scopes['nora']!;
        scope = withClock(
          Clock.fixed(old),
          () => scope.set(
            HlcClock(node: 'aritz-phone'),
            Collections.gifts,
            'old',
            {...giftFields('nora', 'Patinete'), 'occasionId': _occasion.id},
          ),
        );
        for (final id in ids) {
          scope = scope.set(
            c,
            Collections.gifts,
            id,
            giftFields('nora', 'Libro')..['status'] = 'bought',
          );
        }
        scope = scope.set(c, Collections.gifts, 'archived-private', {
          ...giftFields('nora', 'Libro'),
          'occasionId': _occasion.id,
          'status': 'bought',
        });
        h.phone.scopes['nora'] = scope;
        h.phone.state = h.phone.state.copyWith(deferred: {'nora'});
        h.phone.doc = h.phone.doc
            .set(c, Collections.occasions, _occasion.id, _occasion.toFields())
            .set(c, Collections.gifts, 'public', giftFields('leo', 'Bici'))
            .set(c, Collections.gifts, 'archived-public', {
              ...giftFields('leo', 'Libro'),
              'occasionId': _occasion.id,
              'status': 'bought',
            })
            .set(c, Collections.gifts, 'own', giftFields('aritz', 'Bici'));
        await h.phone.engine(h.client).sync();
        await h.engine.sync();
        expect(h.engine.writableSecretPeople, contains('nora'));
        var saves = 0;
        final container = ProviderContainer(
          overrides: [
            familyStoreProvider.overrideWithValue(
              WebFamilyStore(h.vault, h.engine, onSaved: () => saves++),
            ),
          ],
        );
        addTearDown(container.dispose);
        final service = container.read(deliveryServiceProvider);
        final result = await service.deliver({
          ...ids,
          'public',
          'archived-private',
          'archived-public',
          'own',
          'missing',
        });
        expect(result.count, ids.length + 3);
        expect(saves, 1);
        final queued = await h.queue.entries();
        final inbox = queued.where((entry) => entry.inboxPerson == 'nora');
        expect(
          inbox.map((entry) => entry.delta.recordsIn(Collections.gifts).length),
          List.filled(ids.length + 1, 1),
        );
        expect(
          queued
              .where((entry) => entry.inboxPerson == null)
              .map(
                (entry) => entry.delta.recordsIn(Collections.gifts).single.id,
              ),
          unorderedEquals(['public', 'archived-public']),
        );

        final previous = scope
            .record(Collections.gifts, 'old')!
            .field('occasionId')!;
        final carry = await service.carryIdeas({'old', 'own'});
        expect(carry.count, 1);
        expect(carry.undo, isNull);
        expect(saves, 2);
        h.phone.doc = h.phone.doc.set(c, Collections.occasions, _occasion.id, {
          'archived': true,
        });
        await h.phone.engine(h.client).sync();
        for (var round = 0; round < 4; round++) {
          await h.engine.sync();
          await h.phone.engine(h.client).sync();
        }
        await h.engine.sync();
        expect(await h.queue.entries(), isEmpty);
        expect(h.engine.discardedSecretCount, 1);
        final synced = h.phone.scopes['nora']!;
        expect(
          synced.record(Collections.gifts, 'archived-private')!['status'],
          'bought',
        );
        expect(
          (await h.remote()).record(
            Collections.gifts,
            'archived-public',
          )!['status'],
          'bought',
        );
        expect(
          (await h.remote()).record(Collections.gifts, 'public')!['status'],
          'delivered',
        );
        for (final id in ids) {
          expect(synced.record(Collections.gifts, id)!['status'], 'delivered');
        }
        final carried = synced.record(Collections.gifts, 'old')!;
        expect(carried['occasionId'], previous.value);
        expect(carried.field('occasionId')!.stamp > previous.stamp, isTrue);
        expect(editionOf(Gift.fromRecord(carried)!, _occasion)?.year, 2027);
      });
    },
  );
}
