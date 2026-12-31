import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/wish_boundary.dart';
import 'package:regalos/features/family/application/family_controller.dart';

import 'web_gift_move_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'F1 two file imports keep the moved gifts on every phone and web',
    () async {
      final family = MoveFamily();
      await family.setUp(
        policies: {'casa': false, 'leo': false, 'nora': false},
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
      final older = (await family.remote()).commonBoundary(
        format: kCommonEnvelopeV4Version,
        purpose: FamilyDocPurpose.exchange,
        pendingGiftTransfers: const {},
      );
      for (var i = 0; i < 4; i++) {
        expect(
          await family.moveOnPhone(family.aritz, 'Libro $i', 'nora'),
          GiftWriteResult.saved,
        );
      }
      final sent = (await family.aritz.controller.future).doc.commonBoundary(
        format: kCommonEnvelopeV4Version,
        purpose: FamilyDocPurpose.exchange,
        pendingGiftTransfers: const {},
      );
      expect(sent.recordsIn(Collections.giftRelocations), isEmpty);
      final expected = [for (var i = 0; i < 4; i++) 'nora: Libro $i'];
      await family.leo.controller.mergeRemote(sent, fromNode: 'aritz');
      expect(await family.phoneGifts(family.leo), expected);
      await family.leo.controller.mergeRemote(older, fromNode: 'nora');
      expect(await family.phoneGifts(family.leo), expected);

      await family.push(family.aritz);
      await family.push(family.leo);
      for (final phone in [family.aritz, family.leo, family.nora]) {
        await family.pull(phone);
        expect(
          (await phone.controller.future).doc
              .recordsIn(Collections.gifts)
              .where((row) => !row.isDeleted)
              .map((row) => '${row['recipientId']}: ${row['title']}'),
          unorderedEquals(expected),
        );
      }
      expect(await family.phoneGifts(family.aritz), expected);
      expect(await family.phoneGifts(family.leo), expected);
      expect(await family.phoneGifts(family.nora), isEmpty);
      await family.reopenWeb();
      expect(family.webTitles, expected);
    },
  );
}
