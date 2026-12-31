import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/access_policy.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/protected_doc.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/web_device/application/pending_queue.dart';

import '../fixtures/v1_1_0_family_doc.dart' as v110;
import '../fixtures/v1_1_0_gift_writes.dart';
import 'web_gift_move_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'B1 1.1.0 and the phone protect the same gifts before syncing',
    () async {
      final family = MoveFamily();
      await family.setUp(
        policies: {'casa': false},
        seed: (doc, clock) {
          for (var i = 0; i < 4; i++) {
            doc = doc.set(
              clock,
              Collections.gifts,
              'gift$i',
              fullFields('casa', title: 'Libro $i'),
            );
          }
          return doc;
        },
      );
      final base = await family.remote();
      await family.aritz.controller.requestProtection('casa');
      final clock = HlcClock(node: 'leo', last: base.maxStamp);
      final policy = writePublishedPolicy(
        base,
        clock,
        'casa',
        const PolicyState(hideOwnGifts: true, rev: 2),
      );
      final legacy = transitionVisibilityV110(
        v110.FamilyDoc.fromJson(policy.toJson()),
        clock,
        'casa',
        activate: true,
      );
      await family.publish(FamilyDoc.fromJson(legacy.toJson()));
      await family.pull(family.aritz);
      await family.push(family.aritz);
      await family.reopenWeb();
      final titles = [for (var i = 0; i < 4; i++) 'casa: Libro $i'];
      expect(await family.phoneGifts(family.aritz), titles);
      expect(family.webTitles, titles);
      expect(
        (await family.remote())
            .recordsIn(Collections.surprises)
            .where((r) => !r.isDeleted),
        hasLength(4),
      );
    },
  );

  test('G1 the phone and web follow a 1.1.0 recipient edit', () async {
    final family = MoveFamily();
    await family.setUp(
      policies: {'casa': false, 'leo': false},
      seed: (doc, clock) =>
          doc.set(clock, Collections.gifts, 'gift', fullFields('casa')),
    );
    expect(
      await family.moveOnPhone(family.aritz, 'Telescopio', 'leo'),
      GiftWriteResult.saved,
    );
    await family.push(family.aritz);
    final sent = await family.remote();
    final id = sent
        .recordsIn(Collections.gifts)
        .singleWhere((r) => !r.isDeleted)
        .id;
    final legacy = v110.FamilyDoc.fromJson(sent.toJson()).setChanged(
      HlcClock(node: 'leo', last: sent.maxStamp),
      Collections.gifts,
      id,
      {'recipientId': 'casa', 'note': 'Actualizado'},
    );
    await family.publish(FamilyDoc.fromJson(legacy.toJson()));
    await family.pull(family.aritz);
    await family.push(family.aritz);
    await family.reopenWeb();
    expect(await family.phoneGifts(family.aritz), ['casa: Telescopio']);
    expect(family.webTitles, ['casa: Telescopio']);
    expect(family.webGift('Telescopio').note, 'Actualizado');
    final puts = family.transport.puts;
    await family.syncWeb();
    expect(family.transport.puts, puts);
  });

  test(
    'a gift move queued by 1.1.0 and its later edit survive restart',
    () async {
      final family = MoveFamily();
      await family.setUp(
        policies: {'casa': false, 'leo': false},
        seed: (doc, clock) =>
            doc.set(clock, Collections.gifts, 'gift', fullFields('casa')),
      );
      final doc = await family.remote();
      final clock = HlcClock(node: kMoveWebId, last: doc.maxStamp);
      final promised = movedGiftId(
        listId: doc.listId,
        fromPerson: 'casa',
        giftId: 'gift',
        salt: null,
        toPerson: 'leo',
      );
      final empty = v110.FamilyDoc.fromJson(
        FamilyDoc.empty(doc.listId).toJson(),
      );
      final target = empty.set(clock, Collections.gifts, promised, {
        ...doc
            .record(Collections.gifts, 'gift')!
            .fields
            .map((name, field) => MapEntry(name, field.value)),
        'recipientId': 'leo',
      });
      final queued = target.delete(clock, Collections.gifts, 'gift');
      await family.queue.add(
        FamilyDoc.fromJson(queued.toJson()),
        commonV4: true,
        giftPeople: {
          'gift': ['casa'],
          promised: ['leo'],
        },
        newGifts: {promised},
        moves: {
          promised: const GiftMove(
            fromId: 'gift',
            fromPerson: 'casa',
            toPerson: 'leo',
          ),
        },
      );
      await family.queue.add(
        FamilyDoc.fromJson(
          empty.set(clock, Collections.gifts, promised, {
            'status': 'bought',
          }).toJson(),
        ),
        commonV4: true,
        giftPeople: {
          promised: ['leo'],
        },
      );

      await family.reopenWeb();
      expect(family.webTitles, ['leo: Telescopio']);
      expect(family.webGift('Telescopio').status, GiftStatus.bought);
      expect(await family.queue.entries(), isEmpty);
      await family.pull(family.aritz);
      expect(await family.phoneGifts(family.aritz), ['leo: Telescopio']);
      expect(
        (await family.remote())
            .recordsIn(Collections.gifts)
            .where((row) => !row.isDeleted)
            .single['status'],
        'bought',
      );
      final puts = family.transport.puts;
      await family.reopenWeb();
      expect(family.transport.puts, puts);
    },
  );
}
