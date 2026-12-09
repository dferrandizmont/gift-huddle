import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/fresh_install.dart' show kFamilyDocFileName;
import 'package:regalos/core/sync/device_registry.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/pairing_v2.dart';
import 'package:regalos/core/sync/protected_doc.dart';
import 'package:regalos/core/sync/wish.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/family_providers.dart';
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/review/application/review_providers.dart';

import '../helpers/legacy_family_fixture.dart';
import '../helpers/memory_stores.dart';
import '../sync/protected_harness.dart' as protected;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final legacy in [false, true]) {
    group(legacy ? 'legacy family' : 'RG 4 family', () {
      late FakePhone phone;
      late FamilyController family;
      late ReviewOpportunity opportunity;
      late FailingGiftFiles files;
      late String familyId;

      setUp(() async {
        if (legacy) useLegacyFamilyFormat();
        files = FailingGiftFiles();
        phone = FakePhone(
          files: files,
          extraOverrides: [reviewEnabledProvider.overrideWithValue(true)],
        );
        addTearDown(phone.dispose);
        family = phone.container.read(familyControllerProvider.notifier);
        opportunity = phone.container.read(reviewOpportunityProvider);
        await family.createFamily(deviceName: 'Aritz');
        for (final (id, name) in [('aritz', 'Aritz'), ('nora', 'Nora')]) {
          await family.upsertRecipient(
            Recipient(id: id, name: name, colorIndex: 0, archived: false),
          );
        }
        familyId = (await phone.container.read(familyControllerProvider.future))
            .listId!;
        for (var i = 0; i < 4; i++) {
          expect(await family.upsertGift(gift(i)), isTrue);
        }
        expect(opportunity.isArmed, isFalse);
      });

      tearDown(() {
        expect(files.reviewAccesses, 0);
        expect(files.files, isNot(contains('review.json')));
      });

      test('arms at five and rearms after a changed edit', () async {
        expect(await family.upsertGift(gift(4, surprise: true)), isTrue);
        expect(opportunity.take(), familyId);
        expect(await family.upsertGift(gift(4, surprise: true)), isTrue);
        expect(opportunity.isArmed, isFalse);
        expect(
          await family.upsertGift(
            gift(4, surprise: true, title: 'Book'),
            original: gift(4, surprise: true),
          ),
          isTrue,
        );
        expect(opportunity.take(), familyId);
      });

      test('counts gifts across recipients', () async {
        expect(await family.upsertGift(gift(4, recipientId: 'nora')), isTrue);
        expect(opportunity.take(), familyId);
      });

      test('counts gifts and wishes across recipients and years', () async {
        await family.setSelfRecipient('nora');
        const patch = VisibleWishPatch(title: 'Book', year: 2024);
        final write = await family.createOwnWish(patch);
        expect(write.ok, isTrue);
        expect(opportunity.take(), familyId);
        expect(await family.setGiftStatus('gift-0', GiftStatus.bought), isTrue);
        expect(opportunity.take(), familyId);

        expect((await family.editVisibleWish(write.wishId!, patch)).ok, isTrue);
        expect(opportunity.isArmed, isFalse);
        expect(
          (await family.editVisibleWish(
            write.wishId!,
            const VisibleWishPatch(title: 'Bike'),
          )).ok,
          isTrue,
        );
        expect(opportunity.take(), familyId);
      });

      test('arms from a quick status change only when it saves', () async {
        await family.upsertGift(gift(4));
        opportunity.take();
        expect(await family.setGiftStatus('gift-4', GiftStatus.idea), isTrue);
        expect(opportunity.isArmed, isFalse);
        expect(await family.setGiftStatus('gift-4', GiftStatus.bought), isTrue);
        expect(opportunity.take(), familyId);
      });

      test('excludes a deleted gift', () async {
        await family.upsertGift(gift(4));
        opportunity.take();
        await family.deleteGift('gift-4');
        expect(await family.setGiftStatus('gift-0', GiftStatus.bought), isTrue);
        expect(opportunity.isArmed, isFalse);
      });

      if (!legacy) {
        test('excludes gifts hidden from their recipient', () async {
          await family.setSelfRecipient('aritz');
          expect(await family.upsertGift(gift(4, recipientId: 'nora')), isTrue);
          expect(opportunity.isArmed, isFalse);
        });

        test('excludes a gift hidden while deletion is pending', () async {
          await family.upsertGift(gift(4));
          opportunity.take();
          expect(await family.deleteGiftWithUndo('gift-4'), isTrue);
          expect(
            await family.setGiftStatus('gift-0', GiftStatus.bought),
            isTrue,
          );
          expect(opportunity.isArmed, isFalse);
        });
      }

      for (final viaSync in [false, true]) {
        test(
          '${viaSync ? 'synchronizing' : 'importing'} the fifth gift leaves it unarmed',
          () async {
            final current = await phone.container.read(
              familyControllerProvider.future,
            );
            const node = 'other-device';
            final remote = current.doc.set(
              HlcClock(node: node, last: current.doc.maxStamp),
              Collections.gifts,
              'gift-4',
              gift(4).toFields(),
            );
            if (viaSync) {
              await family.mergeCommon(remote, fromNode: node);
            } else {
              await family.mergeRemote(remote, fromNode: node);
            }
            final merged = await phone.container.read(
              familyControllerProvider.future,
            );
            expect(merged.doc.record(Collections.gifts, 'gift-4'), isNotNull);
            expect(opportunity.isArmed, isFalse);
            expect(
              await family.setGiftStatus('gift-0', GiftStatus.bought),
              isTrue,
            );
            expect(opportunity.take(), familyId);
          },
        );
      }

      test('a failed gift write does not arm an opportunity', () async {
        files.failNextSave = true;
        await expectLater(
          family.upsertGift(gift(4)),
          throwsA(isA<FileSystemException>()),
        );
        expect(opportunity.isArmed, isFalse);
      });
    });
  }

  group('protected legacy family', () {
    late protected.Family fixture;
    late DeviceRegistry registry;
    late FamilyKey key;
    late FamilyDoc common;

    Future<FakePhone> install(
      protected.Phone member,
      FamilyDoc doc, {
      SlotSet? slots,
    }) async {
      final phone = FakePhone(
        extraOverrides: [reviewEnabledProvider.overrideWithValue(true)],
      );
      addTearDown(phone.dispose);
      await phone.container.read(deviceKeysStoreProvider).restore(member.keys);
      final store = phone.container.read(familyStoreProvider);
      await store.saveFamily(
        StoredFamily(
          identity: FamilyIdentity(
            listId: doc.listId,
            node: member.id,
            deviceName: member.self!,
            selfRecipientId: member.self,
            paired: true,
          ),
          key: key,
          doc: doc,
        ),
      );
      await store.saveSyncV2(
        SyncIdentityV2(
          listId: doc.listId,
          deviceId: member.id,
          syncId: 'AAAAAAAAAAAAAAAAAAAAAA',
        ),
      );
      await store.saveRegistry(registry);
      if (slots != null) await store.saveSlots(slots);
      await phone.container.read(familyControllerProvider.future);
      return phone;
    }

    setUp(() async {
      fixture = await protected.Family.create();
      registry = await protected.registryOf([fixture.aritz, fixture.nora]);
      key = await FamilyKey.generate();
      final clock = HlcClock(node: fixture.aritz.id);
      common = protected.commonWithPeople(clock).set(
        clock,
        Collections.meta,
        kProtocolRecordId,
        {kProtocolVersionField: kSyncProtocolV2},
      );
      for (var i = 0; i < 3; i++) {
        final ordinary = gift(i, recipientId: 'leo');
        common = common.set(
          clock,
          Collections.gifts,
          ordinary.id,
          ordinary.toFields(),
        );
      }
    });

    test(
      'a sealed surprise counts only on the phone that can open it',
      () async {
        final aritz = await install(fixture.aritz, common);
        final writer = aritz.container.read(familyControllerProvider.notifier);
        final writerOpportunity = aritz.container.read(
          reviewOpportunityProvider,
        );
        await writer.activateProtection('nora');
        expect(
          await writer.upsertGift(gift(5, recipientId: 'nora', surprise: true)),
          isTrue,
        );
        expect(writerOpportunity.isArmed, isFalse);
        final visible = await aritz.container.read(
          authorizedProjectionProvider.future,
        );
        expect(visible!.secretGiftIds, contains('gift-5'));

        final saved = await aritz.container.read(
          familyControllerProvider.future,
        );
        final slots = await aritz.container
            .read(familyStoreProvider)
            .readSlots();
        final nora = await install(fixture.nora, saved.doc, slots: slots);
        final hidden = await nora.container.read(
          authorizedProjectionProvider.future,
        );
        expect(
          hidden!.view.allGifts.map((gift) => gift.id),
          isNot(contains('gift-5')),
        );
        expect(await writer.upsertGift(gift(3, recipientId: 'leo')), isTrue);
        expect(writerOpportunity.take(), common.listId);

        final reader = nora.container.read(familyControllerProvider.notifier);
        final readerOpportunity = nora.container.read(
          reviewOpportunityProvider,
        );
        expect(await reader.upsertGift(gift(3, recipientId: 'leo')), isTrue);
        expect(readerOpportunity.isArmed, isFalse);
        expect(await reader.upsertGift(gift(4, recipientId: 'leo')), isTrue);
        expect(readerOpportunity.take(), common.listId);
      },
    );

    test('a wish plan projected as a gift adds nothing to the count', () async {
      final aritz = await install(fixture.aritz, common);
      final writer = aritz.container.read(familyControllerProvider.notifier);
      final opportunity = aritz.container.read(reviewOpportunityProvider);
      await writer.activateProtection('nora');
      final wish = await writer.suggestVisibleWish(
        'nora',
        const VisibleWishPatch(title: 'Bike', year: 2024),
      );
      expect(wish.ok, isTrue);
      expect((await writer.claimWish(wish.wishId!, planId: 'plan')).ok, isTrue);
      final projection = await aritz.container.read(
        authorizedProjectionProvider.future,
      );
      expect(projection!.view.planGiftIds, contains('plan'));
      expect(projection.view.allGifts.map((gift) => gift.id), contains('plan'));
      expect(await writer.setGiftStatus('gift-0', GiftStatus.bought), isTrue);
      expect(opportunity.isArmed, isFalse);
      expect(await writer.upsertGift(gift(3, recipientId: 'leo')), isTrue);
      expect(opportunity.take(), common.listId);
    });
  });
}

class FailingGiftFiles extends MemoryFileStore {
  bool failNextSave = false;
  int reviewAccesses = 0;

  @override
  Future<Uint8List?> read(String name) {
    if (name == 'review.json') reviewAccesses++;
    return super.read(name);
  }

  @override
  Future<void> writeAtomic(String name, Uint8List bytes) async {
    if (name == 'review.json') reviewAccesses++;
    if (failNextSave && name == kFamilyDocFileName) {
      failNextSave = false;
      throw FileSystemException('Gift save failed', name);
    }
    await super.writeAtomic(name, bytes);
  }
}

Gift gift(
  int number, {
  String recipientId = 'aritz',
  bool surprise = false,
  String title = 'Puzzle',
}) => Gift(
  id: 'gift-$number',
  recipientId: recipientId,
  title: title,
  status: GiftStatus.idea,
  rawStatus: GiftStatus.idea.name,
  surprise: surprise,
  year: 2026,
);
