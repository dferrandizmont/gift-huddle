import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/family/application/family_controller.dart';

import 'web_gift_move_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final moveFirst in [true, false]) {
    test(
      'G2 a gift moved away survives a person deletion: move first=$moveFirst',
      () async {
        final family = MoveFamily();
        await family.setUp(
          seed: (doc, clock) => doc
              .set(
                clock,
                Collections.gifts,
                'moved',
                fullFields('casa', title: 'Libro'),
              )
              .set(
                clock,
                Collections.gifts,
                'stays',
                fullFields('casa', title: 'Juego'),
              ),
        );
        expect(
          await family.moveOnPhone(family.aritz, 'Libro', 'nora'),
          GiftWriteResult.saved,
        );
        await family.leo.controller.deleteRecipient('casa');
        expect(await family.phoneGifts(family.leo), isEmpty);
        for (final phone
            in moveFirst
                ? [family.aritz, family.leo]
                : [family.leo, family.aritz]) {
          await family.push(phone);
        }
        await family.pull(family.aritz);
        await family.pull(family.leo);
        await family.pull(family.nora);
        await family.reopenWeb();
        expect(await family.phoneGifts(family.aritz), ['nora: Libro']);
        expect(await family.phoneGifts(family.leo), ['nora: Libro']);
        expect(await family.phoneGifts(family.nora), isEmpty);
        expect(family.webTitles, ['nora: Libro']);
      },
    );
  }

  test(
    'G2 a web cascade queued offline does not follow a moved gift',
    () async {
      final family = MoveFamily();
      await family.setUp(
        policies: {'casa': false, 'nora': true, 'leo': true},
        seed: (doc, clock) => doc
            .set(
              clock,
              Collections.gifts,
              'moved',
              fullFields('casa', title: 'Libro'),
            )
            .set(
              clock,
              Collections.gifts,
              'stays',
              fullFields('casa', title: 'Juego'),
            ),
      );
      expect(
        await family.moveOnPhone(family.aritz, 'Libro', 'nora'),
        GiftWriteResult.saved,
      );
      await family.web.deleteRecipient('casa');
      await family.push(family.aritz);
      await family.reopenWeb();
      await family.pull(family.aritz);
      expect(family.webTitles, ['nora: Libro']);
      expect(await family.phoneGifts(family.aritz), ['nora: Libro']);
      expect(await family.queue.entries(), isEmpty);
      expect(
        (await family.remote())
            .record(Collections.recipients, 'casa')!
            .isDeleted,
        isTrue,
      );
    },
  );
}
