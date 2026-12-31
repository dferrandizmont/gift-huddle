import 'dart:async';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/access_policy.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/legacy_surprise_conversion.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/pairing_v2.dart';
import 'package:regalos/core/sync/protected_doc.dart';
import 'package:regalos/core/sync/protected_envelope.dart';
import 'package:regalos/core/sync/wish_boundary.dart';
import 'package:regalos/core/sync/wish_plan.dart';
import 'package:regalos/features/family/application/deliveries.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/domain/next_occasion.dart';
import 'package:regalos/features/sync/application/app_sync_v2_local.dart';
import 'package:regalos/features/sync/data/http_sync_clock.dart';
import 'package:regalos/features/sync/data/sync_transport.dart';
import 'package:regalos/features/sync/data/sync_transport_v2.dart';

import '../helpers/memory_stores.dart';
import '../sync/protected_harness.dart';
import '../sync/v4_phone_harness.dart';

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
const _policy = PolicyState(hideOwnGifts: true, rev: 1);
const _sync = 'AAAAAAAAAAAAAAAAAAAAAA';

class _CountingDisk extends MemoryFileStore {
  int commonSaves = 0;
  int scopeJournals = 0;

  @override
  Future<void> writeAtomic(String name, Uint8List bytes) async {
    if (name.endsWith('family.doc')) commonSaves++;
    if (name.endsWith('family.protection')) scopeJournals++;
    await super.writeAtomic(name, bytes);
  }
}

HlcClock _at(DateTime date) => HlcClock(
  node: 'aritz-phone',
  last: Hlc(
    millis: date.millisecondsSinceEpoch,
    counter: 0,
    node: 'aritz-phone',
  ),
);

Map<String, Object?> _gift(String person, [String status = 'bought']) => {
  ...giftFields(person, 'Libro'),
  'occasionId': _occasion.id,
  'status': status,
};

Map<String, Object?> _wish() => {
  'recipientId': 'nora',
  'authorPersonId': 'nora',
  'suggested': false,
  'title': 'Libro',
  'occasionId': _occasion.id,
  'year': 2026,
};

// writeEditionBudget in delivery_batch.dart at v1.0.20 and v1.1.0.
FamilyDoc _publishedEditionBudget(
  FamilyDoc doc,
  HlcClock clock,
  EditionKey edition,
  int? cents,
  DateTime today,
) {
  final value = Occasion.checkedBudgetCents(cents);
  final id = edition.occasionId;
  if (id == null) return doc;
  final record = doc.record(Collections.occasions, id);
  final occasion = record == null ? null : Occasion.fromRecord(record);
  if (occasion == null) return doc;
  final year = edition.year;
  if (celebrationIn(occasion, year) == null ||
      (!occasion.recurring && year != occasion.year)) {
    return doc;
  }
  final current = currentEditionYear(occasion, today) == year;
  final previous = Occasion.budgetFieldFor(year - 1);
  return doc.set(clock, Collections.occasions, id, {
    if (current && occasion.recurring && record!.field(previous) == null)
      previous: occasion.budgetCents,
    if (current) Occasion.budgetField: value,
    Occasion.budgetFieldFor(year): value,
  });
}

// The write in setOccasionBudget in family_controller.dart at both tags.
FamilyDoc _publishedGeneralBudget(FamilyDoc doc, HlcClock clock, int? cents) =>
    doc.set(clock, Collections.occasions, _occasion.id, {
      Occasion.budgetField: Occasion.checkedBudgetCents(cents),
    });

SyncRecord _budgetRecord(FamilyDoc doc) =>
    doc.record(Collections.occasions, _occasion.id)!;

int? _budgetAt(FamilyDoc doc, int year, DateTime today) {
  final occasion = Occasion.fromRecord(_budgetRecord(doc))!;
  return occasion.budgetCentsFor(
    year,
    current: currentEditionYear(occasion, today) == year,
  );
}

FamilyDoc _budgetSeed() => withClock(Clock.fixed(DateTime(2026, 11, 1)), () {
  final base = v4BaseDoc();
  return base.set(
    HlcClock(node: 'aritz-phone', last: base.maxStamp),
    Collections.occasions,
    _occasion.id,
    _occasion.toFields(),
  );
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Family family;
  late FamilyKey key;

  setUp(() async {
    family = await Family.create();
    key = await FamilyKey.generate();
  });

  Future<V4Phone> v4(Phone phone, FamilyDoc doc) =>
      installV4Phone(family, phone, doc, key, addTearDown);

  test(
    'RG 4 batches visible gifts and only the claimant’s reservations',
    () async {
      final doc = v4BaseDoc();
      final c = HlcClock(node: family.aritz.id, last: doc.maxStamp);
      final seeded = doc
          .set(c, Collections.occasions, _occasion.id, _occasion.toFields())
          .set(c, Collections.gifts, 'ordinary', _gift('nora'))
          .set(c, Collections.surprises, 'secret', _gift('leo', 'wrapped'))
          .set(c, Collections.surprises, 'own', _gift('aritz'))
          .set(c, Collections.gifts, 'done', _gift('nora', 'delivered'))
          .set(c, Collections.gifts, 'remove', _gift('nora'))
          .set(c, Collections.gifts, 'deleted', _gift('nora'))
          .delete(c, Collections.gifts, 'deleted')
          .set(c, Collections.wishes, 'wish-a', _wish())
          .set(c, Collections.wishes, 'wish-b', _wish());
      final claimed = seeded.claimWish(
        c,
        family.view,
        seeded,
        'wish-a',
        planId: 'mine',
        commonFormat: true,
      );
      expect(claimed.ok, isTrue);
      final other = claimed.scope.claimWish(
        c,
        family.viewOf(family.leo),
        seeded,
        'wish-b',
        planId: 'theirs',
        commonFormat: true,
      );
      expect(other.ok, isTrue);
      final a = await v4(family.aritz, other.scope);
      expect(await a.controller.deleteGiftWithUndo('remove'), isTrue);
      final service = a.container.read(deliveryServiceProvider);
      final result = await service.deliver({
        'ordinary',
        'secret',
        'mine',
        'theirs',
        'own',
        'done',
        'remove',
        'deleted',
        'missing',
        'wish-a',
      });
      expect(result.count, 3);
      final delivered = a.common;
      final stamp = delivered
          .record(Collections.gifts, 'ordinary')!
          .field('status')!
          .stamp;
      for (final (collection, id) in [
        (Collections.gifts, 'ordinary'),
        (Collections.surprises, 'secret'),
        (Collections.wishPlans, 'mine'),
      ]) {
        expect(
          delivered.record(collection, id)!.field('status'),
          FieldValue(value: 'delivered', stamp: stamp),
        );
      }
      expect(
        delivered.record(Collections.wishPlans, 'theirs')!['status'],
        'decided',
      );
      expect(
        delivered.record(Collections.surprises, 'own')!['status'],
        'bought',
      );
      expect(await result.undo!(), (restored: 3, kept: 0));
      final restored = a.common.record(Collections.gifts, 'ordinary')!;
      expect(restored['status'], 'bought');
      expect(restored.field('status')!.stamp > stamp, isTrue);
      expect(
        restored.field('occasionId'),
        seeded.record(Collections.gifts, 'ordinary')!.field('occasionId'),
      );
    },
  );

  test(
    'undo keeps a newer status and leaves a concurrent price and title edit',
    () async {
      final doc = v4BaseDoc();
      final c = HlcClock(node: family.aritz.id, last: doc.maxStamp);
      final seeded = doc
          .set(c, Collections.gifts, 'state', _gift('nora'))
          .set(c, Collections.gifts, 'price', _gift('nora'));
      final a = await v4(family.aritz, seeded);
      final b = await v4(family.leo, seeded);
      final result = await a.container.read(deliveryServiceProvider).deliver({
        'state',
        'price',
      });
      await b.controller.mergeCommon(a.common, fromNode: family.aritz.id);
      final remote = HlcClock(node: family.leo.id, last: b.common.maxStamp);
      final edited = b.common
          .set(remote, Collections.gifts, 'state', {'status': 'arrived'})
          .set(remote, Collections.gifts, 'price', {
            'actualCents': 2450,
            'title': 'Bici',
          });
      await a.controller.mergeCommon(edited, fromNode: family.leo.id);
      expect(await result.undo!(), (restored: 1, kept: 1));
      expect(a.common.record(Collections.gifts, 'state')!['status'], 'arrived');
      final price = a.common.record(Collections.gifts, 'price')!;
      expect(price['status'], 'bought');
      expect(price['actualCents'], 2450);
      expect(price['title'], 'Bici');
    },
  );

  test('changing the local person expires undo', () async {
    final phone = FakePhone();
    addTearDown(phone.dispose);
    final seed = commonWithPeople(HlcClock(node: family.aritz.id)).set(
      HlcClock(node: family.aritz.id),
      Collections.gifts,
      'book',
      _gift('nora'),
    );
    await phone.container
        .read(familyStoreProvider)
        .saveFamily(
          StoredFamily(
            identity: FamilyIdentity(
              listId: kListId,
              node: family.aritz.id,
              deviceName: 'Aritz',
              selfRecipientId: 'aritz',
            ),
            key: key,
            doc: seed,
          ),
        );
    await phone.container.read(familyControllerProvider.future);
    final controller = phone.container.read(familyControllerProvider.notifier);
    final result = await phone.container.read(deliveryServiceProvider).deliver({
      'book',
    });
    expect(result.count, 1);
    await controller.setSelfRecipient('leo');
    expect(
      phone.container
          .read(familyControllerProvider)
          .value!
          .identity!
          .selfRecipientId,
      'leo',
    );
    expect(await result.undo!(), (restored: 0, kept: 0));
  });

  test('a change in protection expires undo for the whole lot', () async {
    final doc = v4BaseDoc();
    final c = HlcClock(node: family.aritz.id, last: doc.maxStamp);
    final a = await v4(
      family.aritz,
      doc
          .set(c, Collections.gifts, 'nora-book', _gift('nora'))
          .set(c, Collections.gifts, 'leo-book', _gift('leo')),
    );
    final result = await a.container.read(deliveryServiceProvider).deliver({
      'nora-book',
      'leo-book',
    });
    expect(result.count, 2);
    await a.controller.activateProtection('nora');
    expect(
      a.common.record(Collections.surprises, 'nora-book')!['status'],
      'delivered',
    );
    expect(await result.undo!(), (restored: 0, kept: 0));
    expect(
      a.common.record(Collections.gifts, 'leo-book')!['status'],
      'delivered',
    );
  });

  test(
    'an own gift with a later clock does not affect the delivery year',
    () async {
      final today = DateTime(2026, 12, 31, 23, 30);
      await withClock(Clock.fixed(today), () async {
        final doc = v4BaseDoc()
            .set(_at(today), Collections.gifts, 'visible', _gift('nora'))
            .set(
              _at(DateTime(2027, 1, 1)),
              Collections.surprises,
              'own',
              _gift('aritz'),
            );
        final a = await v4(family.aritz, doc);
        final result = await a.container.read(deliveryServiceProvider).deliver({
          'visible',
          'own',
        });
        expect(result.count, 1);
        final delivered = Gift.fromRecord(
          a.common.record(Collections.gifts, 'visible')!,
        )!;
        expect(delivered.times!.statusSince!.year, 2026);
      });
    },
  );

  test(
    'legacy batches a public gift, secret gift and the claimant’s plan',
    () async {
      final c = HlcClock(node: family.aritz.id);
      final common =
          writePublishedPolicy(commonWithPeople(c), c, 'nora', _policy)
              .set(c, Collections.meta, kProtocolRecordId, {
                kProtocolVersionField: kSyncProtocolV2,
              })
              .set(c, Collections.gifts, 'public', _gift('leo'))
              .set(c, Collections.gifts, 'own', _gift('aritz'))
              .set(c, Collections.wishes, 'wish-a', _wish())
              .set(c, Collections.wishes, 'wish-b', _wish());
      final scope = FamilyDoc.empty(kListId)
          .set(c, Collections.gifts, 'secret', _gift('nora'));
      final mine = scope.claimWish(
        c,
        family.view,
        common,
        'wish-a',
        planId: 'mine',
      );
      final other = mine.scope.claimWish(
        c,
        family.viewOf(family.leo),
        common,
        'wish-b',
        planId: 'theirs',
      );
      expect(other.ok, isTrue);
      final slot = await SealedSlot.seal(
        writerKeys: family.aritz.keys,
        writer: family.aritz.id,
        revision: 1,
        key: family.key,
        policy: _policy,
        doc: other.scope,
      );
      final leoSlot = await SealedSlot.seal(
        writerKeys: family.leo.keys,
        writer: family.leo.id,
        revision: 1,
        key: family.key,
        policy: _policy,
        doc: FamilyDoc.empty(kListId),
      );
      final disk = _CountingDisk();
      final phone = FakePhone(files: disk);
      addTearDown(phone.dispose);
      final container = phone.container;
      final keys = container.read(deviceKeysStoreProvider);
      await keys.restore(family.aritz.keys);
      await keys.saveKeyring(kListId, family.authorizedKeyring);
      final store = container.read(familyStoreProvider);
      await store.saveFamily(
        StoredFamily(
          identity: FamilyIdentity(
            listId: kListId,
            node: family.aritz.id,
            deviceName: 'Aritz',
            paired: true,
            selfRecipientId: 'aritz',
          ),
          key: key,
          doc: common,
        ),
      );
      await store.saveSyncV2(
        SyncIdentityV2(
          listId: kListId,
          deviceId: family.aritz.id,
          syncId: _sync,
        ),
      );
      await store.saveRegistry(family.registry);
      await store.saveSlots(await family.setOf([slot, leoSlot]));
      await container.read(familyControllerProvider.future);
      final savesBefore = disk.commonSaves;
      final journalsBefore = disk.scopeJournals;
      final result = await container.read(deliveryServiceProvider).deliver({
        'public',
        'own',
        'secret',
        'mine',
        'theirs',
        'absent',
      });
      expect(result.count, 3);
      expect(disk.commonSaves - savesBefore, 1);
      expect(disk.scopeJournals - journalsBefore, 1);
      final saved = (await store.readScope('nora'))!;
      expect(saved.record(Collections.gifts, 'secret')!['status'], 'delivered');
      expect(
        saved.record(Collections.wishPlans, 'mine')!['status'],
        'delivered',
      );
      expect(
        saved.record(Collections.wishPlans, 'theirs')!['status'],
        'decided',
      );
      expect(
        (await store.load())!.doc.record(
          Collections.gifts,
          'public',
        )!['status'],
        'delivered',
      );
      expect(await result.undo!(), (restored: 3, kept: 0));
    },
  );

  test(
    'same-value carry changes edition, wins and converges on two mobiles',
    () async {
      final seedDate = DateTime(2026, 12, 1, 12);
      final seed = withClock(Clock.fixed(seedDate), () {
        final c = _at(seedDate);
        return v4BaseDoc()
            .set(c, Collections.occasions, _occasion.id, _occasion.toFields())
            .set(c, Collections.gifts, 'idea', _gift('nora', 'idea'))
            .set(c, Collections.gifts, 'own', _gift('aritz', 'idea'))
            .set(c, Collections.gifts, 'bought', _gift('nora'))
            .set(c, Collections.gifts, 'no-occasion', {
              ..._gift('nora'),
              'occasionId': null,
            });
      });
      final editDate = DateTime(2027, 2, 1, 12);
      await withClock(Clock.fixed(editDate), () async {
        final a = await installV4Phone(
          family,
          family.aritz,
          seed,
          key,
          addTearDown,
          transport: SyncV2Client(
            base: Uri.parse('https://sync.test'),
            serverClock: HttpSyncClock(),
            sendRequest: (method, uri, {body, headers = const {}}) async {
              throw const SyncTransportException(
                SyncFailure.network,
                'offline',
              );
            },
          ),
        );
        final b = await v4(family.leo, seed);
        final result = await a.container
            .read(deliveryServiceProvider)
            .carryIdeas({'idea', 'own', 'bought', 'missing'});
        expect(result.count, 1);
        expect(result.undo, isNull);
        expect(a.common.sameContents(seed), isFalse);
        final before = seed.record(Collections.gifts, 'idea')!;
        final carried = a.common.record(Collections.gifts, 'idea')!;
        expect(carried['occasionId'], before['occasionId']);
        expect(
          carried.field('occasionId')!.stamp >
              before.field('occasionId')!.stamp,
          isTrue,
        );
        expect(carried.field('status'), before.field('status'));
        final delivered = await a.container
            .read(deliveryServiceProvider)
            .deliver({'no-occasion'});
        expect(delivered.count, 1);
        for (var restart = 0; restart < 2; restart++) {
          a.phone.restart();
          await a.container.read(familyControllerProvider.future);
          expect(
            a.common
                .record(Collections.gifts, 'no-occasion')!
                .field('status')!
                .stamp
                .millis,
            editDate.millisecondsSinceEpoch,
          );
        }
        await b.controller.mergeCommon(a.common, fromNode: family.aritz.id);
        await a.controller.mergeCommon(b.common, fromNode: family.leo.id);
        expect(a.common.sameContents(b.common), isTrue);
        expect(
          editionOf(
            Gift.fromRecord(b.common.record(Collections.gifts, 'idea')!)!,
            _occasion,
          )?.year,
          2027,
        );
      });
    },
  );

  test(
    'delivery keeps a gift changed before the write gets its turn',
    () async {
      final base = v4BaseDoc();
      final c = HlcClock(node: family.aritz.id, last: base.maxStamp);
      final seeded = base
          .set(c, Collections.occasions, _occasion.id, _occasion.toFields())
          .set(c, Collections.gifts, 'changed', _gift('nora'))
          .set(c, Collections.gifts, 'unchanged', _gift('nora'));
      final a = await v4(family.aritz, seeded);
      final b = await v4(family.leo, seeded);
      final changed = b.common.set(
        HlcClock(node: family.leo.id, last: seeded.maxStamp),
        Collections.gifts,
        'changed',
        {'status': 'idea'},
      );
      final release = Completer<void>();
      final locked = Completer<void>();
      final held = a.container.read(v2FamilyLockProvider).run(() async {
        locked.complete();
        await release.future;
        await a.controller.mergeCommonWithinLock(
          changed,
          fromNode: family.leo.id,
        );
      });
      await locked.future;
      final pending = a.container.read(deliveryServiceProvider).deliver({
        'changed',
        'unchanged',
      });
      release.complete();
      await held;
      expect((await pending).count, 1);
      expect(a.common.record(Collections.gifts, 'changed')!['status'], 'idea');
    },
  );

  test(
    'startup persists the repair of a previously saved late reservation',
    () async {
      final base = v4BaseDoc();
      final c = HlcClock(node: family.aritz.id, last: base.maxStamp);
      final common = base.set(c, Collections.wishes, 'wish', _wish());
      final claim = common.claimWish(
        c,
        family.view,
        common,
        'wish',
        planId: 'plan',
        commonFormat: true,
      );
      expect(claim.ok, isTrue);
      final dirty = claim.scope.delete(c, Collections.recipients, 'nora');
      final deleted = FamilyDoc(
        listId: dirty.listId,
        collections: {...dirty.collections}..remove(Collections.wishPlans),
      );
      final a = await v4(family.aritz, dirty);
      final saved = (await a.store.load())!.doc;
      final plan = saved.record(Collections.wishPlans, 'plan')!;
      expect(plan.isDeleted, isTrue);
      expect(plan.hasTombstoneContent, isFalse);
      a.container.invalidate(familyControllerProvider);
      expect(
        (await a.container.read(familyControllerProvider.future)).doc
            .sameContents(saved),
        isTrue,
      );
      final restored = dirty.commonBoundary(
        format: kCommonEnvelopeV4Version,
        purpose: FamilyDocPurpose.restore,
      );
      expect(
        restored.record(Collections.wishPlans, 'plan')!.fields,
        plan.fields,
      );

      final b = await v4(family.leo, deleted);
      await b.controller.mergeCommon(claim.scope, fromNode: family.aritz.id);
      final afterMerge = (await b.store.load())!.doc;
      expect(
        afterMerge.record(Collections.wishPlans, 'plan')!.fields,
        plan.fields,
      );
      await b.controller.mergeCommon(claim.scope, fromNode: family.aritz.id);
      expect((await b.store.load())!.doc.sameContents(afterMerge), isTrue);
    },
  );

  for (final change in ['occasion', 'recipient', 'reservation']) {
    test(
      'delivery skips a reviewed row after a concurrent $change change',
      () async {
        final base = v4BaseDoc();
        final c = HlcClock(node: family.aritz.id, last: base.maxStamp);
        final seeded = base
            .set(c, Collections.occasions, _occasion.id, _occasion.toFields())
            .set(c, Collections.gifts, 'book', _gift('nora'))
            .set(c, Collections.wishes, 'wish', _wish());
        final mine = seeded.claimWish(
          c,
          family.view,
          seeded,
          'wish',
          planId: 'mine',
          commonFormat: true,
        );
        final remoteClock = HlcClock(
          node: family.leo.id,
          last: seeded.maxStamp,
        );
        final theirs = seeded.claimWish(
          remoteClock,
          family.viewOf(family.leo),
          seeded,
          'wish',
          planId: 'theirs',
          commonFormat: true,
        );
        expect(mine.ok && theirs.ok, isTrue);
        final initial = change == 'reservation' ? mine.scope : seeded;
        final a = await v4(family.aritz, initial);
        final changed = switch (change) {
          'occasion' => seeded.set(
            remoteClock,
            Collections.occasions,
            _occasion.id,
            {'archived': true},
          ),
          'recipient' => seeded.set(
            remoteClock,
            Collections.recipients,
            'nora',
            {'archived': true},
          ),
          _ => theirs.scope,
        };
        final release = Completer<void>();
        final locked = Completer<void>();
        final held = a.container.read(v2FamilyLockProvider).run(() async {
          locked.complete();
          await release.future;
          await a.controller.mergeCommonWithinLock(
            changed,
            fromNode: family.leo.id,
          );
        });
        await locked.future;
        final id = change == 'reservation' ? 'mine' : 'book';
        final pending = a.container.read(deliveryServiceProvider).deliver({id});
        release.complete();
        await held;
        final result = await pending;
        expect(result.count, 0);
        expect(result.skipped, 1);
        expect(result.undo, isNull);
        expect(
          a.common.record(
            change == 'reservation' ? Collections.wishPlans : Collections.gifts,
            id,
          )!['status'],
          change == 'reservation' ? 'decided' : 'bought',
        );
      },
    );
  }

  for (final historical in [6000, null]) {
    test(
      'an offline explicit historical budget ($historical) survives a general edit',
      () async {
        final seed = _budgetSeed();
        // The released 1.1.0 editor writes this field when editing a past year.
        final explicit = withClock(Clock.fixed(DateTime(2027, 1, 28)), () {
          return _publishedEditionBudget(
            seed,
            HlcClock(node: family.leo.id, last: seed.maxStamp),
            (occasionId: _occasion.id, year: 2026),
            historical,
            clock.now(),
          );
        });
        await withClock(Clock.fixed(DateTime(2027, 2, 1, 12)), () async {
          final a = await v4(family.aritz, seed);
          final b = await v4(family.leo, explicit);
          await a.controller.upsertOccasion(
            _occasion.copyWith(budgetCents: 8000),
            original: _occasion,
          );
          final general = a.common;
          final published = _publishedEditionBudget(
            general,
            HlcClock(node: 'published-phone', last: general.maxStamp),
            (occasionId: _occasion.id, year: 2027),
            9000,
            clock.now(),
          );
          await a.controller.mergeCommon(
            published,
            fromNode: 'published-phone',
          );
          await a.controller.mergeCommon(explicit, fromNode: family.leo.id);
          await b.controller.mergeCommon(
            published,
            fromNode: 'published-phone',
          );
          for (final phone in [a, b]) {
            phone.container.invalidate(familyControllerProvider);
            final reloaded = await phone.container.read(
              familyControllerProvider.future,
            );
            final record = reloaded.doc.record(
              Collections.occasions,
              _occasion.id,
            )!;
            final occasion = Occasion.fromRecord(record)!;
            expect(
              record.field(Occasion.budgetFieldFor(2026)),
              explicit
                  .record(Collections.occasions, _occasion.id)!
                  .field(Occasion.budgetFieldFor(2026)),
            );
            expect(occasion.budgetCentsFor(2026, current: false), historical);
            expect(occasion.budgetCentsFor(2027, current: true), 9000);
          }
          expect(a.common.sameContents(b.common), isTrue);
        });
      },
    );
  }

  test(
    'the published annual editor keeps the previous year across sync',
    () async {
      final seed = _budgetSeed();
      final today = DateTime(2027, 2, 1, 12);
      await withClock(Clock.fixed(today), () async {
        final a = await v4(family.aritz, seed);
        final edition = (occasionId: _occasion.id, year: 2027);
        await a.container
            .read(deliveryServiceProvider)
            .setBudget(edition, 8000);
        final updated = a.common;
        final published = _publishedEditionBudget(
          updated,
          HlcClock(node: family.leo.id, last: updated.maxStamp),
          edition,
          9000,
          today,
        );
        final previous = Occasion.budgetFieldFor(2026);
        expect(_budgetRecord(published).field(previous)?.value, 5000);
        expect(
          _budgetRecord(published).field(previous),
          _budgetRecord(updated).field(previous),
        );
        final b = await v4(family.leo, published);
        await a.controller.mergeCommon(published, fromNode: family.leo.id);
        await b.controller.mergeCommon(updated, fromNode: family.aritz.id);
        for (final phone in [a, b]) {
          phone.container.invalidate(familyControllerProvider);
          final reloaded = await phone.container.read(
            familyControllerProvider.future,
          );
          expect(_budgetAt(reloaded.doc, 2026, today), 5000);
          expect(_budgetAt(reloaded.doc, 2027, today), 9000);
        }
      });
    },
  );

  for (final source in [6000, null]) {
    test('concurrent cuts keep the latest general budget ($source)', () async {
      final stale = _budgetSeed();
      final latest = withClock(
        Clock.fixed(DateTime(2026, 12, 1)),
        () => _publishedGeneralBudget(
          stale,
          HlcClock(node: family.aritz.id, last: stale.maxStamp),
          source,
        ),
      );
      final today = DateTime(2027, 2, 1, 12);
      await withClock(Clock.fixed(today), () async {
        final a = await v4(family.aritz, latest);
        final b = await v4(family.leo, stale);
        final edition = (occasionId: _occasion.id, year: 2027);
        await a.container
            .read(deliveryServiceProvider)
            .setBudget(edition, 8000);
        await withClock(
          Clock.fixed(today.add(const Duration(hours: 1))),
          () => b.container
              .read(deliveryServiceProvider)
              .setBudget(edition, 9000),
        );
        final aCut = a.common;
        final bCut = b.common;
        // The controller admits stamps up to one day ahead.
        await a.controller.mergeCommon(bCut, fromNode: family.leo.id);
        await b.controller.mergeCommon(aCut, fromNode: family.aritz.id);
        for (final phone in [a, b]) {
          phone.container.invalidate(familyControllerProvider);
          final saved = (await phone.container.read(
            familyControllerProvider.future,
          )).doc;
          expect(_budgetAt(saved, 2025, today), source);
          expect(_budgetAt(saved, 2026, today), source);
          expect(_budgetAt(saved, 2027, today), 9000);
          expect(
            _budgetRecord(saved).field(Occasion.budgetFieldBefore(2027)),
            _budgetRecord(latest).field(Occasion.budgetField),
          );
          expect(
            _budgetRecord(saved).field(Occasion.budgetFieldFor(2026))?.value,
            source,
          );
        }
        expect(a.common.sameContents(b.common), isTrue);
      });
    });
  }

  for (final legacyValue in [9000, null]) {
    test(
      'a published general edit ($legacyValue) follows 2027 into history',
      () async {
        final today = DateTime(2027, 2, 1, 12);
        final nextYear = DateTime(2028, 2, 1, 12);
        final seed = _budgetSeed();
        final a = await withClock(Clock.fixed(today), () async {
          final a = await v4(family.aritz, seed);
          await a.container.read(deliveryServiceProvider).setBudget((
            occasionId: _occasion.id,
            year: 2027,
          ), 8000);
          return a;
        });
        // January still belongs to Christmas 2027 during the 30-day window.
        final legacyDate = legacyValue == null
            ? DateTime(2028, 1, 10, 12)
            : today;
        final (b, legacy) = await withClock(Clock.fixed(legacyDate), () async {
          final updated = a.common;
          final legacy = _publishedGeneralBudget(
            updated,
            HlcClock(node: family.leo.id, last: updated.maxStamp),
            legacyValue,
          );
          final b = await v4(family.leo, legacy);
          await a.controller.mergeCommon(legacy, fromNode: family.leo.id);
          await b.controller.mergeCommon(updated, fromNode: family.aritz.id);
          expect(_budgetAt(a.common, 2027, legacyDate), legacyValue);
          return (b, legacy);
        });
        await withClock(Clock.fixed(nextYear), () async {
          for (final phone in [a, b]) {
            phone.container.invalidate(familyControllerProvider);
            final reloaded = await phone.container.read(
              familyControllerProvider.future,
            );
            expect(_budgetAt(reloaded.doc, 2027, nextYear), legacyValue);
            await phone.container.read(deliveryServiceProvider).setBudget((
              occasionId: _occasion.id,
              year: 2028,
            ), 10000);
            expect(_budgetAt(phone.common, 2026, nextYear), 5000);
            expect(_budgetAt(phone.common, 2027, nextYear), legacyValue);
            expect(_budgetAt(phone.common, 2028, nextYear), 10000);
            expect(
              _budgetRecord(phone.common).field(Occasion.budgetFieldFor(2027)),
              _budgetRecord(legacy).field(Occasion.budgetField),
            );
          }
        });
      },
    );
  }

  test(
    'editing the occasion preserves the inherited budget across a reload',
    () async {
      await withClock(Clock.fixed(DateTime(2027, 2, 1, 12)), () async {
        final base = v4BaseDoc();
        final c = HlcClock(node: family.aritz.id, last: base.maxStamp);
        final occasionDoc = base.set(
          c,
          Collections.occasions,
          _occasion.id,
          _occasion.toFields(),
        );
        final historicalDate = DateTime(2025, 12, 24, 12);
        final seed = withClock(
          Clock.fixed(historicalDate),
          () => occasionDoc.set(
            _at(historicalDate),
            Collections.gifts,
            'earlier',
            _gift('nora'),
          ),
        );
        final a = await v4(family.aritz, seed);
        final b = await v4(family.leo, seed);
        Occasion read(FamilyDoc doc) => Occasion.fromRecord(
          doc.record(Collections.occasions, _occasion.id)!,
        )!;
        await a.controller.upsertOccasion(
          _occasion.copyWith(budgetCents: 8000),
          original: _occasion,
        );
        final saved = (await a.container.read(familyStoreProvider).load())!.doc;
        await b.controller.mergeCommon(saved, fromNode: family.aritz.id);
        expect(read(b.common).budgetCentsFor(2026, current: false), 5000);
        expect(read(b.common).budgetCentsFor(2025, current: false), 5000);
        expect(read(b.common).budgetCentsFor(2027, current: true), 8000);
        await a.controller.upsertOccasion(
          _occasion.copyWith(budgetCents: null),
          original: read(a.common),
        );
        expect(read(a.common).budgetCentsFor(2026, current: false), 5000);
        expect(read(a.common).budgetCentsFor(2025, current: false), 5000);
        expect(read(a.common).budgetCentsFor(2027, current: true), isNull);
      });
    },
  );

  test(
    'budgets freeze inheritance and merge with a legacy edit and the editor',
    () async {
      await withClock(Clock.fixed(DateTime(2027, 2, 1, 12)), () async {
        final base = v4BaseDoc();
        final c = HlcClock(node: family.aritz.id, last: base.maxStamp);
        final seed = base.set(
          c,
          Collections.occasions,
          _occasion.id,
          _occasion.toFields(),
        );
        final a = await v4(family.aritz, seed);
        final b = await v4(family.leo, seed);
        Occasion occasion(V4Phone p) => Occasion.fromRecord(
          p.common.record(Collections.occasions, _occasion.id)!,
        )!;
        final edition = (occasionId: _occasion.id, year: 2027);
        final service = a.container.read(deliveryServiceProvider);
        expect(occasion(a).budgetCentsFor(2026, current: false), 5000);
        await service.setBudget(edition, 0);
        expect(occasion(a).budgetCentsFor(2027, current: true), 0);
        expect(occasion(a).budgetCentsFor(2026, current: false), 5000);
        await service.setBudget(edition, null);
        await b.controller.mergeCommon(a.common, fromNode: family.aritz.id);
        expect(occasion(b).budgetCentsFor(2027, current: true), isNull);
        expect(occasion(b).budgetCentsFor(2027, current: false), isNull);
        final legacy = b.common.set(
          HlcClock(node: family.leo.id, last: b.common.maxStamp),
          Collections.occasions,
          _occasion.id,
          {Occasion.budgetField: 2000},
        );
        await a.controller.mergeCommon(legacy, fromNode: family.leo.id);
        expect(occasion(a).budgetCentsFor(2027, current: true), 2000);
        expect(occasion(a).budgetCentsFor(2027, current: false), 2000);
        expect(occasion(a).budgetCentsFor(2026, current: false), 5000);
        await a.controller.upsertOccasion(occasion(a), original: _occasion);
        expect(occasion(a).budgetCentsFor(2026, current: false), 5000);
        expect(occasion(a).budgetCentsFor(2027, current: false), 2000);
      });
    },
  );

  test(
    'conversion, protection, copy, restore and RG 4 preserve both marks',
    () {
      final c = HlcClock(node: family.aritz.id);
      final common = commonWithPeople(c)
          .set(c, Collections.gifts, 'book', _gift('nora'))
          .set(c, Collections.wishes, 'wish', _wish());
      final plan = FamilyDoc.empty(kListId)
          .claimWish(c, family.view, common, 'wish', planId: 'plan')
          .scope
          .editPlan(
            c,
            family.view,
            'plan',
            const PrivatePlanPatch(status: GiftStatus.delivered),
          )
          .scope;
      final converted = plan.convertPlanToSurprise(
        c,
        family.view,
        'plan',
        common: common,
        year: 2026,
        occasionId: _occasion.id,
        giftId: 'converted',
      );
      expect(converted.ok, isTrue);
      final planRecord = plan.record(Collections.wishPlans, 'plan')!;
      final surprise = converted.scope.record(Collections.gifts, 'converted')!;
      expect(
        surprise.field('occasionId')!.stamp,
        planRecord.field('recipientId')!.stamp,
      );
      expect(surprise.field('status'), planRecord.field('status'));

      final protected = activateProtection(
        common: common,
        scope: converted.scope,
        key: family.key,
        publicClock: c,
        scopeClock: c,
      );
      final original = common.record(Collections.gifts, 'book')!;
      void expectMarks(SyncRecord record) {
        for (final field in ['occasionId', 'status']) {
          expect(record.field(field), original.field(field), reason: field);
        }
      }

      expectMarks(protected.scope.record(Collections.gifts, 'book')!);
      final public = deactivateProtection(
        common: protected.common,
        scope: protected.scope,
        key: family.key,
        publicClock: c,
        scopeClock: c,
        authenticated: protected.policy,
      );
      final published = public.common
          .recordsIn(Collections.gifts)
          .firstWhere(
            (record) => !record.isDeleted && record['status'] == 'bought',
          );
      expectMarks(published);
      final copy = public.common.commonBoundary(
        format: kSimpleEnvelopeVersion,
        purpose: FamilyDocPurpose.publicCopy,
        pendingGiftTransfers: const {},
      );
      expectMarks(
        FamilyDoc.fromJson(copy.toJson())
            .record(Collections.gifts, published.id)!,
      );
      final migrated = convertLegacySurprises(
        listId: kListId,
        syncId: _sync,
        sources: [
          LegacyOpenedSource(
            sourceId: 'common',
            syncId: _sync,
            kind: LegacySourceKind.common,
            doc: protected.common,
          ),
          LegacyOpenedSource(
            sourceId: 'scope',
            syncId: _sync,
            kind: LegacySourceKind.adopted,
            doc: protected.scope,
            personId: 'nora',
            policy: protected.policy,
          ),
        ],
      ).doc;
      expectMarks(migrated.record(Collections.surprises, 'book')!);
      final restored = FamilyDoc.fromJson(migrated.toJson()).commonBoundary(
        format: kCommonEnvelopeV4Version,
        purpose: FamilyDocPurpose.restore,
      );
      expectMarks(restored.record(Collections.surprises, 'book')!);
    },
  );
}
