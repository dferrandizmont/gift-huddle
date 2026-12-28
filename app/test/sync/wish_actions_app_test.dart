// Deseos propios y planes por los controladores reales (ADR 0010, fase 4a):
// quién crea, edita y quita, qué ve cada móvil por los providers, y que el
// móvil de la propia persona no recibe nada de lo que hacen los demás.
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/device_registry.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/pairing_v2.dart';
import 'package:regalos/core/sync/access_policy.dart';
import 'package:regalos/core/sync/protected_doc.dart';
import 'package:regalos/core/sync/protected_envelope.dart';
import 'package:regalos/core/sync/wish.dart';
import 'package:regalos/core/sync/wish_plan.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/family_providers.dart';
import 'package:regalos/features/family/application/gift_search.dart';
import 'package:regalos/features/family/application/person_view_provider.dart';
import 'package:regalos/features/family/application/remote_change.dart';
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/data/generation_storage.dart';
import 'package:regalos/features/family/presentation/secret_blocks.dart';
import 'package:regalos/features/sync/application/app_sync_v2_local.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/application/sync_v2_engine.dart';

import '../helpers/fake_worker_v2.dart';
import '../helpers/memory_stores.dart';
import 'fixtures/protected_envelope_v106.dart' as v106;
import 'protected_harness.dart';

final _localProvider = FutureProvider<AppSyncV2Local?>(
  (ref) => AppSyncV2Local.load(ref),
);

const _syncId = 'AAAAAAAAAAAAAAAAAAAAAA';
const _wish = 'wbike';

class _FailingSecrets extends MemorySecretStore {
  String? unreadableKey;
  String? unwritableKey;

  @override
  Future<String?> read(String key) async {
    if (key == unreadableKey) {
      throw const DeviceKeysStoreException('storage unavailable');
    }
    return super.read(key);
  }

  @override
  Future<void> write(String key, String value) async {
    if (key == unwritableKey) throw StateError('storage unavailable');
    await super.write(key, value);
  }
}

class _Phone {
  _Phone(this.phone, this.member);
  final FakePhone phone;
  final Phone member;

  ProviderContainer get c => phone.container;
  FamilyController get controller => c.read(familyControllerProvider.notifier);
  FamilyStore get store => c.read(familyStoreProvider);
  FamilyDoc get common => c.read(familyControllerProvider).value!.doc;

  /// Vuelve a calcular la proyección y espera a que esté.
  Future<AuthorizedProjection> ready() async {
    c.invalidate(localRegistryReadProvider);
    c.invalidate(authorizedProjectionProvider);
    final projection = await c.read(authorizedProjectionProvider.future);
    return projection!;
  }

  Future<AppSyncV2Local> local() async {
    final local = await phone.container.read(_localProvider.future);
    return local!;
  }
}

void main() {
  setUpAll(() => newFamiliesStartInCommonV4 = true);
  tearDownAll(() => newFamiliesStartInCommonV4 = false);

  TestWidgetsFlutterBinding.ensureInitialized();
  late Family family;
  late FamilyKey familyKey;
  late FamilyDoc common;

  setUp(() async {
    family = await Family.create();
    familyKey = await FamilyKey.generate();
    final clock = HlcClock(node: family.aritz.id);
    common = commonWithPeople(clock).set(
      clock,
      Collections.meta,
      kProtocolRecordId,
      {kProtocolVersionField: kSyncProtocolV2},
    );
  });

  Future<_Phone> install(
    Phone member, {
    FamilyDoc? doc,
    bool withKey = false,
    SlotSet? slots,
    DeviceRegistry? registry,
    bool commonV4 = false,
    String? localPersonId,
    MemorySecretStore? secrets,
  }) async {
    final fake = FakePhone(secrets: secrets);
    addTearDown(fake.dispose);
    final p = _Phone(fake, member);
    final keys = fake.container.read(deviceKeysStoreProvider);
    await keys.restore(member.keys);
    await p.store.saveFamily(
      StoredFamily(
        identity: FamilyIdentity(
          listId: kListId,
          node: member.id,
          deviceName: member.self ?? 'Móvil',
          paired: true,
          selfRecipientId: localPersonId ?? member.self,
        ),
        key: familyKey,
        doc: doc ?? common,
      ),
    );
    await p.store.saveSyncV2(
      SyncIdentityV2(listId: kListId, deviceId: member.id, syncId: _syncId),
    );
    await p.store.saveRegistry(registry ?? family.registry);
    if (withKey) await keys.saveKeyring(kListId, family.authorizedKeyring);
    if (slots != null) await p.store.saveSlots(slots);
    if (commonV4) {
      await p.store.raiseCommonFormatFloor(kCommonEnvelopeV4Version);
    }
    await fake.container.read(familyControllerProvider.future);
    return p;
  }

  /// El móvil de Leo, también al día, ya ha publicado su slot de Nora: un
  /// plan solo se escribe cuando todos los que leen el bloque anuncian los
  /// planes (revisión de seguridad, A1).
  Future<void> leoPublishes(
    _Phone a, {
    int revision = 1,
    bool v106Slot = false,
  }) async {
    const policy = PolicyState(hideOwnGifts: true, rev: 1);
    final doc = FamilyDoc.empty(kListId);
    final slot = v106Slot
        ? SealedSlot.parse(
            (await v106.SealedSlot.seal(
              writerKeys: family.leo.keys,
              writer: family.leo.id,
              revision: revision,
              key: family.key,
              policy: policy,
              doc: doc,
            )).bytes,
          )
        : await SealedSlot.seal(
            writerKeys: family.leo.keys,
            writer: family.leo.id,
            revision: revision,
            key: family.key,
            policy: policy,
            doc: doc,
          );
    final slots = await a.store.readSlots();
    final (merged, _) = await slots.merge([slot], view: family.view);
    await a.store.saveSlots(merged);
  }

  /// Aritz con la protección de Nora activa y Nora con su móvil al día.
  Future<(_Phone, _Phone)> aritzAndNora({bool leoIsOld = false}) async {
    final a = await install(family.aritz, withKey: true);
    await a.controller.activateProtection('nora');
    await leoPublishes(a, v106Slot: leoIsOld);
    final n = await install(
      family.nora,
      doc: a.common,
      slots: await a.store.readSlots(),
    );
    return (a, n);
  }

  /// Nora apunta [_wish] y Aritz lo recibe.
  Future<void> noraWrites(_Phone a, _Phone n, {String? occasionId}) async {
    final w = await n.controller.createOwnWish(
      VisibleWishPatch(
        title: 'Bicicleta',
        year: 2026,
        occasionId: occasionId,
        description: 'Roja con timbre',
      ),
      id: _wish,
    );
    expect(w.ok, isTrue, reason: '${w.error} ${w.authorError}');
    await a.controller.mergeRemote(n.common, fromNode: family.nora.id);
  }

  group('RG 4', () {
    test('a local person cannot open gifts when the registry fails', () async {
      final hw = _FailingSecrets();
      final stamp = HlcClock(node: family.aritz.id);
      final doc =
          writePublishedPolicy(
                common,
                stamp,
                'nora',
                const PolicyState(hideOwnGifts: true, rev: 1),
              )
              .set(
                stamp,
                Collections.gifts,
                'late',
                giftFields('nora', 'Álbum'),
              )
              .set(
                stamp,
                Collections.gifts,
                'ordinary',
                giftFields('aritz', 'Libro'),
              );
      final n = await install(
        family.nora,
        doc: doc,
        commonV4: true,
        localPersonId: 'leo',
        secrets: hw,
      );
      final identity = (await n.store.load())!.identity;
      expect(identity.formerSelf, isEmpty);
      expect(identity.selfRecipientId, 'leo');
      hw.unreadableKey = kDeviceKeysSecret;
      final view = (await n.controller.currentPersonView())!;
      expect(view.canWrite, isFalse);
      expect(view.toFamilyView().allGifts, isEmpty);
    });

    test('an ordinary gift and a surprise with opposite recipients stay out of reach', () async {
      const id = 'conflict';
      final stamp = HlcClock(node: family.aritz.id);
      final doc = common
          .set(stamp, Collections.gifts, id, giftFields('leo', 'Libro'))
          .set(stamp, Collections.surprises, id, giftFields('nora', 'Álbum'));
      final n = await install(family.nora, doc: doc, commonV4: true);
      final a = await install(family.aritz, doc: doc, commonV4: true);
      final draft = Gift.fromRecord(doc.record(Collections.gifts, id)!)!;
      for (final phone in [n, a]) {
        expect(
          (await phone.controller.currentPersonView())!.giftRecord(id),
          isNull,
        );
        expect(
          await phone.controller.upsertGiftResult(draft, original: draft),
          GiftWriteResult.giftUnavailable,
        );
        expect(await phone.controller.deleteGiftWithUndo(id), isFalse);
        await phone.controller.deleteGift(id);
        expect((await phone.store.load())!.doc.sameContents(doc), isTrue);
      }
    });

    test('a hidden recipient conflict preserves both originals and merges public gifts', () async {
      const id = 'conflict';
      final local = common.set(
        HlcClock(node: family.aritz.id),
        Collections.surprises,
        id,
        giftFields('nora', 'Álbum'),
      );
      final stamp = HlcClock(node: family.leo.id);
      final remote = common.set(
        stamp,
        Collections.surprises,
        id,
        giftFields('leo', 'Libro'),
      );
      final n = await install(family.nora, doc: local, commonV4: true);
      final batch = remote.set(
        stamp,
        Collections.gifts,
        'public',
        giftFields('aritz', 'Botas'),
      );
      final signal = n.c.read(remoteChangeProvider);
      final summary = await n.controller.mergeRemote(
        batch,
        fromNode: family.leo.id,
      );
      expect(summary.giftsAdded, 1);
      expect(n.c.read(remoteChangeProvider), signal + 1);
      n.phone.restart();
      await n.c.read(familyControllerProvider.future);
      final stored = (await n.store.load())!.doc;
      expect(stored.record(Collections.gifts, 'public')?['title'], 'Botas');
      expect(stored.record(Collections.surprises, id), isNull);
      final archived = stored.record(Collections.surpriseConflicts, id)!;
      Map<String, Object?> originalFields(FamilyDoc source) => {
        for (final field
            in source.record(Collections.surprises, id)!.fields.entries)
          field.key: [field.value.value, field.value.stamp.pack()],
      };
      expect(
        archived.fields.values.map(
          (field) => jsonDecode(field.value as String),
        ),
        unorderedEquals([originalFields(local), originalFields(remote)]),
      );
      expect(batch.merge(local).sameContents(stored), isTrue);
      final afterRestart = n.c.read(remoteChangeProvider);
      final replay = await n.controller.mergeRemote(
        remote,
        fromNode: family.leo.id,
      );
      expect(replay.docChanged, isFalse);
      expect(n.c.read(remoteChangeProvider), afterRestart);
      expect((await n.controller.currentPersonView())!.giftRecord(id), isNull);
    });

    test(
      'joining a legacy family replaces the local floor across restart',
      () async {
        final storage = _FailingSecrets();
        final fake = FakePhone(secrets: storage);
        addTearDown(fake.dispose);
        var c = fake.container;
        var controller = c.read(familyControllerProvider.notifier);
        await controller.createFamily(deviceName: 'Nora');
        await controller.upsertRecipient(
          const Recipient(
            id: 'nora',
            name: 'Nora',
            colorIndex: 0,
            archived: false,
          ),
        );
        final old = (await c.read(familyControllerProvider.future)).identity!;
        final store = c.read(familyStoreProvider);
        expect(await store.readCommonFormatFloor(), kCommonEnvelopeV4Version);
        Future<JoinResult> join() => controller.joinFamily(
          payload: PairingPayload(
            listId: kListId,
            key: familyKey,
            deviceName: 'Leo',
          ),
          replace: true,
        );
        storage.unwritableKey = legacyFamilyNamespaceKey;
        await expectLater(join(), throwsStateError);
        final source = (await store.load())!;
        expect(source.identity.listId, old.listId);
        expect(source.doc.record(Collections.recipients, 'nora'), isNotNull);
        expect(await store.readCommonFormatFloor(), kCommonEnvelopeV4Version);

        storage.unwritableKey = null;
        final joined = await join();
        expect(joined.replacedFamily, isTrue);
        fake.restart();
        c = fake.container;
        final reloaded = await c.read(familyControllerProvider.future);
        controller = c.read(familyControllerProvider.notifier);
        expect(reloaded.identity!.listId, kListId);
        expect(reloaded.identity!.node, isNot(old.node));
        expect(reloaded.doc.listId, kListId);
        expect(reloaded.doc.recordsIn(Collections.recipients), isEmpty);
        expect(
          await c.read(familyStoreProvider).readCommonFormatFloor(),
          kSimpleEnvelopeVersion,
        );
        expect(await controller.currentPersonView(), isNull);
      },
    );

    test('concurrent reservations, withdrawal and giver deletion', () async {
      final a = await install(family.aritz, commonV4: true);
      final n = await install(family.nora, commonV4: true);
      await noraWrites(a, n);
      final l = await install(family.leo, doc: a.common, commonV4: true);
      final wishBefore = a.common.record(Collections.wishes, _wish);
      expect(
        (await a.controller.editVisibleWish(
          _wish,
          const VisibleWishPatch(title: 'Otro'),
        )).error,
        WishError.notWishOwner,
      );
      expect(
        (await a.controller.claimWish(
          _wish,
          planId: 'pa',
          giverId: 'nosotros',
        )).ok,
        isTrue,
      );
      expect((await l.controller.claimWish(_wish, planId: 'pl')).ok, isTrue);
      await a.controller.mergeRemote(l.common, fromNode: family.leo.id);
      expect(
        (await a.controller.wishPlanRows('nora')).single.state,
        WishPlanState.conflictingClaims,
      );
      expect(
        (await a.controller.editWishPlan(
          'nora',
          'pl',
          const PrivatePlanPatch(actualCents: 500),
        )).write.error,
        WishPlanError.notClaimant,
      );
      await l.controller.mergeRemote(a.common, fromNode: family.aritz.id);
      expect((await l.controller.releaseWishPlan('nora', 'pl')).ok, isTrue);
      await a.controller.mergeRemote(l.common, fromNode: family.leo.id);
      expect(
        (await a.controller.editWishPlan(
          'nora',
          'pa',
          const PrivatePlanPatch(actualCents: 750),
        )).ok,
        isTrue,
      );
      expect(
        a.common.record(Collections.wishes, _wish)!.fields,
        wishBefore!.fields,
      );

      final oldSignal = n.c.read(remoteChangeProvider);
      final update = await n.controller.mergeRemote(
        a.common,
        fromNode: family.aritz.id,
      );
      expect(update.docChanged, isFalse);
      expect(n.c.read(remoteChangeProvider), oldSignal);
      expect(n.common.record(Collections.wishPlans, 'pa'), isNotNull);
      expect((await n.controller.wishPlanRows('nora')), isEmpty);
      expect(
        (await n.controller.deleteWishPlan('nora', 'pa')).write.error,
        WishPlanError.notEntitled,
      );

      final impact = await a.controller.giverAliasDeleteImpact('nosotros');
      await a.controller.deleteGiverAlias('nosotros', expectedImpact: impact);
      expect(a.common.record(Collections.wishPlans, 'pa')!['giverId'], isNull);
      expect((await n.controller.removeWish(_wish)).ok, isTrue);
      await a.controller.mergeRemote(n.common, fromNode: family.nora.id);
      final row = (await a.controller.wishPlanRows('nora')).single;
      expect(row.state, WishPlanState.removedFromList);
      expect(row.plans.single.actualCents, 750);
      final converted = await a.controller.convertWishPlanToSurprise(
        'nora',
        'pa',
        year: 2026,
        giftId: 'converted',
      );
      expect(converted.ok, isTrue);
      expect(
        a.common.record(Collections.surprises, 'converted')!['actualCents'],
        750,
      );
      expect(a.common.record(Collections.wishPlans, 'pa')!.isDeleted, isTrue);
      expect(a.common.record(Collections.wishes, _wish)!.isDeleted, isTrue);
    });

    test('two phones convert the same reservation into one surprise', () async {
      final a = await install(family.aritz, commonV4: true);
      final n = await install(family.nora, commonV4: true);
      await noraWrites(a, n);
      final claim = await a.controller.claimWish(_wish, giverId: 'nosotros');
      expect(claim.ok, isTrue);
      final plan = claim.write.planId!;
      expect(
        (await a.controller.editWishPlan(
          'nora',
          plan,
          const PrivatePlanPatch(store: 'Tienda', actualCents: 500),
        )).ok,
        isTrue,
      );
      final second = await Phone.create('aritz-phone-2', 'aritz', 9);
      final registry = await registryOf([
        family.aritz,
        second,
        family.leo,
        family.nora,
      ]);
      await a.store.saveRegistry(registry);
      final b = await install(
        second,
        doc: a.common,
        registry: registry,
        commonV4: true,
      );
      final wish = a.common.record(Collections.wishes, _wish)!;
      // Each offline phone changes different fields before converting.
      expect(
        (await a.controller.editWishPlan(
          'nora',
          plan,
          const PrivatePlanPatch(status: GiftStatus.bought, actualCents: 750),
        )).ok,
        isTrue,
      );
      expect(
        (await b.controller.editWishPlan(
          'nora',
          plan,
          const PrivatePlanPatch(
            giverNote: 'Lo envuelvo yo',
            clear: {WishPlanField.store},
          ),
        )).ok,
        isTrue,
      );
      final purchase = a.common.record(Collections.wishPlans, plan)!;
      final notes = b.common.record(Collections.wishPlans, plan)!;
      final first = await a.controller.convertWishPlanToSurprise(
        'nora',
        plan,
        year: 2026,
      );
      final other = await b.controller.convertWishPlanToSurprise(
        'nora',
        plan,
        year: 2026,
      );
      expect(first.ok, isTrue);
      expect(other.ok, isTrue);
      final firstDoc = a.common;
      final otherDoc = b.common;
      await a.controller.mergeRemote(otherDoc, fromNode: second.id);
      await b.controller.mergeRemote(firstDoc, fromNode: family.aritz.id);

      expect(a.common.sameContents(b.common), isTrue);
      final gift = a.common.recordsIn(Collections.surprises).single;
      expect(gift.id, first.write.giftId);
      expect(gift.id, other.write.giftId);
      expect(gift.id, isNot(plan));
      expect(gift.field('status'), purchase.field('status'));
      expect(gift.field('actualCents'), purchase.field('actualCents'));
      expect(gift.field('note'), notes.field('giverNote'));
      expect(gift.field('store'), notes.field('store'));
      expect(a.common.record(Collections.wishPlans, plan)!.isDeleted, isTrue);
      expect(a.common.record(Collections.wishes, _wish)!.fields, wish.fields);
      await a.c.read(personViewProvider.future);
      expect(a.c.read(budgetProvider).total.spentCents, 750);

      await n.controller.mergeRemote(a.common, fromNode: family.aritz.id);
      final noraView = await n.ready();
      expect(noraView.view.gifts, isEmpty);
      expect(noraView.plansByWish, isEmpty);
      expect(noraView.view.visibleWishes.single.id, _wish);
    });

    test(
      'a converted surprise can be restored with Undo and published',
      () async {
        final a = await install(family.aritz, commonV4: true);
        final n = await install(family.nora, commonV4: true);
        await noraWrites(a, n);
        await a.controller.activateProtection('nora');
        final claim = await a.controller.claimWish(_wish);
        expect(claim.ok, isTrue);
        final plan = claim.write.planId!;
        final conversion = await a.controller.convertWishPlanToSurprise(
          'nora',
          plan,
          year: 2026,
        );
        expect(conversion.ok, isTrue);
        final id = conversion.write.giftId!;
        final surprise = a.common.record(Collections.surprises, id)!;
        await n.controller.mergeRemote(a.common, fromNode: family.aritz.id);
        expect((await n.ready()).view.gifts, isEmpty);

        expect(await a.controller.deleteGiftWithUndo(id), isTrue);
        expect(
          (await a.controller.currentPersonView())!.giftRecord(id),
          isNull,
        );
        expect(await a.controller.undoDeleteGift(id), isTrue);
        expect(
          (await a.controller.currentPersonView())!.giftRecord(id)!.fields,
          surprise.fields,
        );

        await a.controller.deactivateProtection('nora');
        final publishedId = publishedGiftId(
          listId: kListId,
          personId: 'nora',
          giftId: id,
          salt: '',
          rev: 0,
        );
        expect(publishedId, isNot(id));
        expect(a.common.record(Collections.surprises, id)!.isDeleted, isTrue);
        expect(a.common.record(Collections.wishPlans, plan)!.isDeleted, isTrue);
        expect(
          a.common.record(Collections.gifts, publishedId)!.fields,
          surprise.fields,
        );
        final l = await install(family.leo, doc: a.common, commonV4: true);
        final published = (await l.controller.currentPersonView())!;
        expect(published.giftRecord(id), isNull);
        expect(published.giftCollection(publishedId), Collections.gifts);
        expect((await l.ready()).view.visibleWishes.single.id, _wish);
      },
    );

    test(
      'offline phones can convert two distinct reservations for one wish',
      () async {
        final a = await install(family.aritz, commonV4: true);
        final n = await install(family.nora, commonV4: true);
        await noraWrites(a, n);
        final l = await install(family.leo, doc: a.common, commonV4: true);
        final wish = a.common.record(Collections.wishes, _wish)!;
        final planIds = <String>{};
        final giftIds = <String>{};
        for (final (phone, cost) in [(a, 750), (l, 900)]) {
          final claim = await phone.controller.claimWish(
            _wish,
            giverId: 'nosotros',
          );
          expect(claim.ok, isTrue);
          final plan = claim.write.planId!;
          planIds.add(plan);
          expect(
            (await phone.controller.editWishPlan(
              'nora',
              plan,
              PrivatePlanPatch(status: GiftStatus.bought, actualCents: cost),
            )).ok,
            isTrue,
          );
          final conversion = await phone.controller.convertWishPlanToSurprise(
            'nora',
            plan,
            year: 2026,
          );
          expect(conversion.ok, isTrue);
          giftIds.add(conversion.write.giftId!);
        }
        expect(planIds, hasLength(2));
        expect(giftIds, hasLength(2));
        await a.controller.mergeRemote(l.common, fromNode: family.leo.id);
        final plans = a.common.recordsIn(Collections.wishPlans);
        expect(plans.map((record) => record.id), unorderedEquals(planIds));
        expect(plans.every((record) => record.isDeleted), isTrue);
        final gifts = a.common.recordsIn(Collections.surprises);
        expect(gifts.map((record) => record.id), unorderedEquals(giftIds));
        expect(
          gifts.map((record) => record['actualCents']),
          unorderedEquals([750, 900]),
        );
        expect(a.common.record(Collections.wishes, _wish)!.fields, wish.fields);
        await a.c.read(personViewProvider.future);
        expect(a.c.read(budgetProvider).total.spentCents, 1650);
      },
    );

    test('hidden IDs and stale editors cannot change surprises', () async {
      final stamp = HlcClock(node: family.aritz.id);
      final start = common.set(
        stamp,
        Collections.gifts,
        'visible-before',
        giftFields('nora', 'Libro'),
      );
      final a = await install(family.aritz, doc: start, commonV4: true);
      await a.controller.activateProtection('nora');
      final n = await install(family.nora, doc: a.common, commonV4: true);
      final draft = Gift.fromRecord(
        start.record(Collections.gifts, 'visible-before')!,
      )!;
      expect(
        await n.controller.upsertGiftResult(draft, original: draft),
        GiftWriteResult.giftUnavailable,
      );
      expect(
        await n.controller.setGiftGiver(draft.id, 'nosotros'),
        GiftWriteResult.giftUnavailable,
      );
      expect(await n.controller.deleteGiftWithUndo(draft.id), isFalse);
      await n.controller.deleteGift(draft.id);
      expect(n.common.sameContents(a.common), isTrue);
      final oldSignal = n.c.read(remoteChangeProvider);
      final late = a.common.set(
        stamp,
        Collections.gifts,
        'late',
        giftFields('nora', 'Álbum'),
      );
      final summary = await n.controller.mergeRemote(
        late,
        fromNode: family.aritz.id,
      );
      expect(summary.docChanged, isFalse);
      expect(summary.giftsAdded, 0);
      expect(n.c.read(remoteChangeProvider), oldSignal);
      expect(n.common.record(Collections.gifts, 'late'), isNotNull);
      expect(
        (await n.controller.currentPersonView())!.giftRecord('late'),
        isNull,
      );

      expect(await a.controller.deleteGiftWithUndo(draft.id), isTrue);
      expect(
        (await a.controller.currentPersonView())!.giftRecord(draft.id),
        isNull,
      );
      a.phone.restart();
      await a.c.read(familyControllerProvider.future);
      expect(
        await a.controller.visiblePendingGiftDeletes(reopenedOnly: true),
        contains(draft.id),
      );
      // Si falla la lectura del registro, el editor de antes pierde acceso.
      await a.store.saveRegistry(DeviceRegistry.empty(kListId));
      expect(await a.controller.visiblePendingGiftDeletes(), isEmpty);
      expect(await a.controller.undoDeleteGift(draft.id), isFalse);
      await a.store.saveRegistry(family.registry);
      expect(await a.controller.undoDeleteGift(draft.id), isTrue);
      expect(
        (await a.controller.currentPersonView())!.giftRecord(draft.id),
        isNotNull,
      );
      expect(await a.controller.deleteGiftWithUndo(draft.id), isTrue);
      await a.controller.flushPendingDeletes();
      expect(
        a.common.record(Collections.surprises, draft.id)!.isDeleted,
        isTrue,
      );
    });

    test(
      'person deletion tombstones gifts, surprises, wishes and plans',
      () async {
        final c = HlcClock(node: family.aritz.id);
        final doc = common
            .set(c, Collections.gifts, 'ordinary', giftFields('leo', 'Álbum'))
            .set(
              c,
              Collections.surprises,
              'surprise',
              giftFields('leo', 'Botas'),
            )
            .set(c, Collections.wishes, _wish, {
              'recipientId': 'leo',
              'authorPersonId': 'leo',
              'suggested': false,
              'title': 'Bicicleta',
              'year': 2026,
            })
            .set(c, Collections.wishPlans, 'plan', {
              'recipientId': 'leo',
              'sourceWishId': _wish,
              'claimantPersonId': 'nora',
              'title': 'Bicicleta',
              'status': 'decided',
            });
        final a = await install(
          family.aritz,
          doc: doc,
          commonV4: true,
          registry: await registryOf([family.aritz, family.nora]),
        );
        final impact = await a.controller.recipientDeleteImpact('leo');
        await a.controller.deleteRecipient('leo', expectedImpact: impact);
        final reloaded = (await a.store.load())!.doc;
        for (final (collection, id) in [
          (Collections.recipients, 'leo'),
          (Collections.gifts, 'ordinary'),
          (Collections.surprises, 'surprise'),
          (Collections.wishes, _wish),
          (Collections.wishPlans, 'plan'),
        ]) {
          expect(reloaded.record(collection, id)!.isDeleted, isTrue);
        }
      },
    );

    test(
      'an expired deletion follows a publication delivered in parts',
      () async {
        final a = await install(family.aritz, commonV4: true);
        await a.controller.activateProtection('nora');
        const id = 'secret';
        final gift = Gift(
          id: id,
          recipientId: 'nora',
          title: 'Libro',
          status: GiftStatus.decided,
          rawStatus: GiftStatus.decided.name,
          surprise: true,
          year: 2026,
        );
        expect(await a.controller.upsertGift(gift), isTrue);
        expect(await a.controller.deleteGiftWithUndo(id), isTrue);

        final publisher = await install(
          family.leo,
          doc: a.common,
          commonV4: true,
        );
        await publisher.controller.deactivateProtection('nora');
        final publishedId = publishedGiftId(
          listId: kListId,
          personId: 'nora',
          giftId: id,
          salt: '',
          rev: 0,
        );
        final publication = publisher.common;
        final firstPart = FamilyDoc(
          listId: kListId,
          collections: {...publication.collections, Collections.gifts: {}},
        );
        await a.controller.mergeRemote(firstPart, fromNode: family.leo.id);
        a.phone.restart();
        await a.c.read(familyControllerProvider.future);
        await a.controller.flushPendingDeletes();
        final signal = a.c.read(remoteChangeProvider);
        final summary = await a.controller.mergeRemote(
          publication,
          fromNode: family.leo.id,
        );
        expect(summary.docChanged, isFalse);
        expect(a.c.read(remoteChangeProvider), signal);
        expect(
          a.common.record(Collections.gifts, publishedId)?.isDeleted,
          isTrue,
        );
      },
    );

    test(
      'a confirmed deletion blocks publication that has yet to arrive',
      () async {
        var now = DateTime.now();
        await withClock(Clock(() => now), () async {
          final a = await install(family.aritz, commonV4: true);
          await a.controller.activateProtection('nora');
          const id = 'secret';
          final gift = Gift.fromRecord(
            common
                .set(
                  HlcClock(node: family.aritz.id),
                  Collections.surprises,
                  id,
                  giftFields('nora', 'Libro'),
                )
                .record(Collections.surprises, id)!,
          )!;
          expect(await a.controller.upsertGift(gift), isTrue);
          final publisher = await install(
            family.leo,
            doc: a.common,
            commonV4: true,
          );
          expect(await a.controller.deleteGiftWithUndo(id), isTrue);
          await publisher.controller.deactivateProtection('nora');
          final publishedId = publishedGiftId(
            listId: kListId,
            personId: 'nora',
            giftId: id,
            salt: '',
            rev: 0,
          );
          expect(
            publisher.common.record(Collections.gifts, publishedId)?.isDeleted,
            isFalse,
          );
          now = now.add(FamilyController.undoWindow);
          await a.controller.flushPendingDeletes(expiredOnly: true);
          expect(a.common.record(Collections.surprises, id)?.isDeleted, isTrue);
          a.phone.restart();
          await a.c.read(familyControllerProvider.future);
          final signal = a.c.read(remoteChangeProvider);
          final summary = await a.controller.mergeRemote(
            publisher.common,
            fromNode: family.leo.id,
          );
          expect(summary.docChanged, isFalse);
          expect(a.c.read(remoteChangeProvider), signal);
          expect(
            a.common.record(Collections.gifts, publishedId)?.isDeleted,
            isTrue,
          );
        });
      },
    );
  });

  test(
    'legacy automatic sync saves the common when the keyring is unreadable',
    () async {
      final hw = _FailingSecrets();
      final a = await install(family.aritz, withKey: true, secrets: hw);
      final remote = common.set(
        HlcClock(node: family.leo.id),
        Collections.gifts,
        'public',
        giftFields('nora', 'Libro'),
      );
      final signal = a.c.read(remoteChangeProvider);
      hw.unreadableKey = kSurpriseKeysSecret;
      await a.controller.mergeCommon(remote, fromNode: family.leo.id);
      expect(
        (await a.store.load())!.doc.record(
          Collections.gifts,
          'public',
        )?['title'],
        'Libro',
      );
      expect(a.common.record(Collections.gifts, 'public')?['title'], 'Libro');
      expect(a.c.read(remoteChangeProvider), signal);
    },
  );

  group('crear, editar y quitar', () {
    test('Nora crea, edita y quita su deseo; nadie más', () async {
      final (a, n) = await aritzAndNora();
      await noraWrites(a, n);
      final wish = a.common.record(Collections.wishes, _wish)!;
      expect(wish['recipientId'], 'nora');
      expect(wish['authorPersonId'], 'nora');
      expect(wish['suggested'], false);

      // Aritz no edita ni quita el deseo de Nora: no escribe nada.
      final before = a.common.canonicalJson();
      final edit = await a.controller.editVisibleWish(
        _wish,
        const VisibleWishPatch(title: 'Otra cosa'),
      );
      expect(edit.error, WishError.notWishOwner);
      final remove = await a.controller.removeWish(_wish);
      expect(remove.error, WishError.notWishOwner);
      expect(a.common.canonicalJson(), before);

      final mine = await n.controller.editVisibleWish(
        _wish,
        const VisibleWishPatch(title: 'Bicicleta azul'),
      );
      expect(mine.ok, isTrue);
      expect(n.common.wishesFor('nora').single.title, 'Bicicleta azul');
      final gone = await n.controller.removeWish(_wish);
      expect(gone.ok, isTrue);
      expect(n.common.record(Collections.wishes, _wish)!.isDeleted, isTrue);
      expect(n.common.wishesFor('nora'), isEmpty);
    });

    test('Aritz sugiere «Visible para Nora»: la crea y desde entonces solo '
        'Nora la cambia', () async {
      final (a, n) = await aritzAndNora();
      final s = await a.controller.suggestVisibleWish(
        'nora',
        const VisibleWishPatch(title: 'Patines', year: 2026),
        id: 'wskates',
      );
      expect(s.ok, isTrue, reason: '${s.error}');
      final record = a.common.record(Collections.wishes, 'wskates')!;
      expect(record['authorPersonId'], 'aritz');
      expect(record['suggested'], true);
      expect(record['recipientId'], 'nora');
      // Una persona no se sugiere a sí misma.
      final self = await a.controller.suggestVisibleWish(
        'aritz',
        const VisibleWishPatch(title: 'Algo', year: 2026),
      );
      expect(self.error, WishError.suggestionForSelf);
      // Quien sugirió ya no la edita.
      final edit = await a.controller.editVisibleWish(
        'wskates',
        const VisibleWishPatch(title: 'Patines rojos'),
      );
      expect(edit.error, WishError.notWishOwner);
      await n.controller.mergeRemote(a.common, fromNode: family.aritz.id);
      final noraEdit = await n.controller.editVisibleWish(
        'wskates',
        const VisibleWishPatch(title: 'Patines rojos'),
      );
      expect(noraEdit.ok, isTrue);
    });

    test('un móvil revocado no escribe deseos', () async {
      final a = await install(family.aritz, withKey: true);
      final change = await revokeDevice(
        registry: family.registry,
        view: family.view,
        myKeys: family.aritz.keys,
        deviceId: family.leo.id,
      );
      final rev = await install(
        family.leo,
        withKey: true,
        doc: a.common,
        registry: change.registry,
      );
      final before = rev.common.canonicalJson();
      final w = await rev.controller.createOwnWish(
        const VisibleWishPatch(title: 'Algo', year: 2026),
      );
      expect(w.ok, isFalse);
      expect(w.error, WishError.authorRefused);
      expect(rev.common.canonicalJson(), before);
    });

    test(
      'un móvil que cambia de persona no escribe como la anterior',
      () async {
        final (a, n) = await aritzAndNora();
        await n.controller.changeSelfPerson('leo');
        final before = n.common.canonicalJson();
        final w = await n.controller.createOwnWish(
          const VisibleWishPatch(title: 'Algo', year: 2026),
        );
        // Pendiente de aprobar: o se rechaza o escribe como la persona de su
        // ficha avalada, nunca como Nora.
        if (w.ok) {
          expect(
            n.common.record(Collections.wishes, w.wishId!)!['recipientId'],
            isNot('nora'),
          );
        } else {
          expect(w.error, WishError.authorRefused);
          expect(n.common.canonicalJson(), before);
        }
        expect(a.common.wishesFor('nora'), isEmpty);
      },
    );
  });

  group('lo que ve cada móvil por los providers', () {
    test('Aritz coge el deseo: fila cogida, un regalo y su acción', () async {
      final (a, n) = await aritzAndNora();
      await noraWrites(a, n);
      await a.ready();
      var rows = a.c.read(wishPlanRowsProvider('nora'));
      expect(rows.single.state, WishPlanState.available);
      var actions = a.c.read(
        wishActionsProvider((person: 'nora', wishId: _wish)),
      )!;
      expect(actions.canClaim, isTrue);
      expect(actions.canEdit, isFalse);

      final claim = await a.controller.claimWish(_wish, planId: 'p1');
      expect(claim.ok, isTrue, reason: '${claim.write.error}');
      final edit = await a.controller.editWishPlan(
        'nora',
        'p1',
        const PrivatePlanPatch(
          giverId: 'nosotros',
          plannedCents: 4000,
          store: 'Tienda Sol',
          giverNote: 'Nota secreta',
        ),
      );
      expect(edit.ok, isTrue, reason: '${edit.write.error}');
      await a.ready();

      rows = a.c.read(wishPlanRowsProvider('nora'));
      expect(rows.single.state, WishPlanState.claimed);
      actions = a.c.read(wishActionsProvider((person: 'nora', wishId: _wish)))!;
      expect(actions.state, WishPlanState.claimed);
      expect(actions.canClaim, isFalse);
      expect(actions.canEditOwnPlan, isTrue);
      expect(actions.ownPlan!.planId, 'p1');
      // Una fila de deseo, un regalo, un solo precio.
      expect(a.c.read(visibleWishesForProvider('nora')), hasLength(1));
      expect(a.c.read(giftsForProvider('nora')).map((g) => g.id), ['p1']);
      expect(a.c.read(budgetProvider).total.plannedCents, 4000);
      // El buscador encuentra la nota privada en el plan y el texto del
      // deseo; el deseo y su plan salen una vez.
      final byNote = a.c.read(searchResultsProvider('secreta'));
      expect(byNote.gifts.map((g) => g.id), ['p1']);
      expect(byNote.wishes, isEmpty);
      final byDescription = a.c.read(searchResultsProvider('timbre'));
      expect(byDescription.gifts.map((g) => g.id), ['p1']);
      expect(byDescription.wishes, isEmpty);
    });

    test(
      'con un móvil de la 1.0.6 en la familia no se escribe ningún plan: '
      'error tipado, nada en el bloque, y se puede en cuanto se actualiza',
      () async {
        final (a, n) = await aritzAndNora(leoIsOld: true);
        await noraWrites(a, n);
        final before = await a.store.readScope('nora');
        final claim = await a.controller.claimWish(_wish, planId: 'p1');
        expect(claim.write.error, WishPlanError.devicesNeedUpdate);
        expect(claim.pendingReason, isNull);
        expect(
          (await a.store.readScope('nora'))?.canonicalJson(),
          before?.canonicalJson(),
        );
        expect(
          (await a.store.readScope('nora'))
              ?.collections[ScopeCollections.wishPlans],
          isNull,
        );
        // Las demás acciones sobre planes tampoco escriben nada.
        expect(
          (await a.controller.editWishPlan(
            'nora',
            'p1',
            const PrivatePlanPatch(status: GiftStatus.bought),
          )).write.error,
          WishPlanError.devicesNeedUpdate,
        );
        expect(
          (await a.controller.releaseWishPlan('nora', 'p1')).write.error,
          WishPlanError.devicesNeedUpdate,
        );
        // Leo actualiza y vuelve a publicar su slot (ahora con «wp»).
        await leoPublishes(a, revision: 2);
        final retry = await a.controller.claimWish(_wish, planId: 'p1');
        expect(retry.write.error, isNull, reason: '${retry.write.error}');
        expect(
          (await a.store.readScope('nora'))!
              .record(ScopeCollections.wishPlans, 'p1'),
          isNotNull,
        );
      },
    );

    test('Nora no ve sus planes en Presupuesto al sincronizar', () async {
      // Today, so that the celebration is always the current one.
      final today = DateTime.now();
      final clock = HlcClock(node: family.aritz.id);
      common = common.set(clock, Collections.occasions, 'navidad', {
        'kind': 'santa',
        'name': 'Navidad',
        'month': today.month,
        'day': today.day,
        'recurring': true,
        'archived': false,
        'budgetCents': 10000,
      });
      final (a, n) = await aritzAndNora();
      await noraWrites(a, n, occasionId: 'navidad');
      await n.ready();
      final before = n.c.read(budgetProvider);
      expect(before.total, const BudgetTotals(budgetCents: 10000));
      final claim = await a.controller.claimWish(_wish, planId: 'p1');
      expect(claim.ok, isTrue);
      final edit = await a.controller.editWishPlan(
        'nora',
        'p1',
        const PrivatePlanPatch(
          plannedCents: 4000,
          status: GiftStatus.bought,
          store: 'Tienda Sol',
          giverNote: 'Nota secreta',
        ),
      );
      expect(edit.ok, isTrue, reason: '${edit.write.error}');
      await a.ready();
      final authorizedBudget = a.c.read(budgetProvider);
      expect(authorizedBudget.total.spentCents, 4000);
      expect(authorizedBudget.ofOccasion('navidad').spentCents, 4000);
      expect(authorizedBudget.ofRecipient('nora').spentCents, 4000);
      // Una vuelta real entre los dos móviles.
      final worker = FakeWorkerV2();
      final transport = worker.client();
      final engineA = SyncV2Engine(
        transport: transport,
        local: await a.local(),
      );
      await engineA.ensureCreated();
      worker.addCredentialForTesting(
        _syncId,
        family.nora.id,
        family.nora.keys.serviceCredential,
      );
      await engineA.sync();
      final engineN = SyncV2Engine(
        transport: transport,
        local: await n.local(),
      );
      await engineN.sync();
      await engineA.sync();
      await engineN.sync();

      final projection = await n.ready();
      expect(projection.plansByWish, isEmpty);
      expect(projection.view.gifts, isEmpty);
      expect(projection.wishPlanRowsFor('nora'), isEmpty);
      // Su deseo llega y no cambia con lo que hace Aritz.
      expect(n.c.read(visibleWishesForProvider('nora')), hasLength(1));
      expect(n.c.read(wishPlanRowsProvider('nora')), isEmpty);
      final actions = n.c.read(
        wishActionsProvider((person: 'nora', wishId: _wish)),
      )!;
      expect(actions.isOwner, isTrue);
      expect(actions.canEdit, isTrue);
      expect(actions.canRemove, isTrue);
      expect(actions.canClaim, isFalse);
      expect(actions.state, isNull);
      expect(actions.plans, isEmpty);
      final after = n.c.read(budgetProvider);
      expect(after.total, before.total);
      expect(after.budgeted, before.budgeted);
      expect(after.byOccasion, before.byOccasion);
      expect(after.byRecipient, before.byRecipient);
      expect(after.allGiftsByRecipient, before.allGiftsByRecipient);
      expect(n.c.read(giftsForProvider('nora')), isEmpty);
      expect(n.c.read(searchResultsProvider('secreta')).gifts, isEmpty);
      expect(n.c.read(searchResultsProvider('Tienda')).gifts, isEmpty);
      expect(n.c.read(searchResultsProvider('timbre')).wishes, hasLength(1));
      // Nada privado en lo que guarda: ni en el común ni en los slots.
      expect(await n.store.readScope('nora'), isNull);
      final stored = [
        jsonEncode(n.common.toJson()),
        for (final s in (await n.store.readSlots()).all)
          latin1.decode(s.bytes, allowInvalid: true),
      ].join('\n');
      for (final secret in ['Nota secreta', 'Tienda Sol', 'sourceWishId']) {
        expect(stored, isNot(contains(secret)));
      }
    });

    test('el bloque fijo de Nora existe desde que se une, sin slots, sin '
        'clave y sin planes', () async {
      final n = await install(family.nora);
      expect(await n.store.readSlots(), isA<SlotSet>());
      expect((await n.store.readSlots()).all, isEmpty);
      final projection = await n.ready();
      expect(projection.lockedBlocks, [const SecretBlock('nora')]);
      expect(n.c.read(secretBlocksProvider), [const SecretBlock('nora')]);
      expect(n.c.read(lockedPeopleProvider), {'nora'});
      // Con un deseo y un filtro de año distinto, el bloque sigue igual.
      await n.controller.createOwnWish(
        const VisibleWishPatch(title: 'Libro', year: 2025),
      );
      n.c.read(yearFilterProvider.notifier).set(2026);
      await n.ready();
      expect(n.c.read(lockedPeopleProvider), {'nora'});
      expect(n.c.read(visibleWishesForProvider('nora')), isEmpty);
      n.c.read(yearFilterProvider.notifier).set(null);
      expect(n.c.read(visibleWishesForProvider('nora')), hasLength(1));
    });
  });
}
