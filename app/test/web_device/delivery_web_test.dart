import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/protected_envelope.dart';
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
        h.phone.scopes['nora'] = scope;
        h.phone.state = h.phone.state.copyWith(deferred: {'nora'});
        h.phone.doc = h.phone.doc
            .set(c, Collections.occasions, _occasion.id, _occasion.toFields())
            .set(c, Collections.gifts, 'public', giftFields('leo', 'Bici'))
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
          'own',
          'missing',
        });
        expect(result.count, ids.length + 1);
        expect(saves, 1);
        final queued = await h.queue.entries();
        final inbox = queued.where((entry) => entry.inboxPerson == 'nora');
        expect(
          inbox.map((entry) => entry.delta.recordsIn(Collections.gifts).length),
          List.filled(ids.length, 1),
        );
        expect(
          queued
              .where((entry) => entry.inboxPerson == null)
              .single
              .delta
              .recordsIn(Collections.gifts)
              .single
              .id,
          'public',
        );

        final previous = scope
            .record(Collections.gifts, 'old')!
            .field('occasionId')!;
        final carry = await service.carryIdeas({'old', 'own'});
        expect(carry.count, 1);
        expect(carry.undo, isNull);
        expect(saves, 2);
        for (var round = 0; round < 4; round++) {
          await h.engine.sync();
          await h.phone.engine(h.client).sync();
        }
        await h.engine.sync();
        expect(await h.queue.entries(), isEmpty);
        expect(h.engine.discardedSecretCount, 0);
        final synced = h.phone.scopes['nora']!;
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
