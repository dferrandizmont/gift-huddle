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
            .set(c, Collections.gifts, 'bought', _gift('nora'));
      });
      await withClock(Clock.fixed(DateTime(2027, 2, 1, 12)), () async {
        final a = await v4(family.aritz, seed);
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
        await b.controller.setOccasionBudget(_occasion.id, 2000);
        await a.controller.mergeCommon(b.common, fromNode: family.leo.id);
        expect(occasion(a).budgetCentsFor(2027, current: true), 2000);
        expect(occasion(a).budgetCentsFor(2027, current: false), isNull);
        expect(occasion(a).budgetCentsFor(2026, current: false), 5000);
        await a.controller.upsertOccasion(occasion(a), original: _occasion);
        expect(occasion(a).budgetCentsFor(2026, current: false), 5000);
        expect(occasion(a).budgetCentsFor(2027, current: false), isNull);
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
