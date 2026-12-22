import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/wish.dart';

import '../sync/protected_harness.dart';

void main() {
  test('orden anterior con mayúsculas, acentos y títulos empatados', () {
    final clock = clockOf('aritz-phone', 1);
    var doc = commonWithPeople(clock);
    const titles = ['Álbum', 'album', 'álbum', 'Libro', 'LIBRO', 'Érase'];
    for (var i = 47; i >= 0; i--) {
      final title = titles[i % titles.length];
      final year = i % 4 == 0 ? 2027 : 2026;
      doc = doc
          .set(clock, Collections.gifts, 'gift-$i', {
            ...giftFields('leo', title),
            'year': year,
          })
          .set(clock, Collections.wishes, 'wish-$i', {
            'recipientId': 'leo',
            'authorPersonId': 'leo',
            'suggested': false,
            'title': title,
            'year': year,
          });
    }

    final gifts = doc
        .recordsIn(Collections.gifts)
        .map((record) => Gift.fromRecord(record)!);
    int compareGifts(Gift a, Gift b) =>
        a.title.toLowerCase().compareTo(b.title.toLowerCase());
    final allGifts = gifts.toList()..sort(compareGifts);
    final yearGifts = gifts.where((gift) => gift.year == 2026).toList()
      ..sort(compareGifts);
    final wishes =
        doc
            .recordsIn(Collections.wishes)
            .map((record) => Wish.fromRecord(record)!)
            .toList()
          ..sort((a, b) {
            final byTitle = a.title.toLowerCase().compareTo(
              b.title.toLowerCase(),
            );
            return byTitle != 0 ? byTitle : a.id.compareTo(b.id);
          });

    final view = FamilyView.fromDoc(doc, year: 2026);
    expect(
      view.allGifts.map((gift) => gift.id),
      allGifts.map((gift) => gift.id),
    );
    expect(view.gifts.map((gift) => gift.id), yearGifts.map((gift) => gift.id));
    expect(
      view.allVisibleWishes.map((wish) => wish.id),
      wishes.map((wish) => wish.id),
    );
  });

  test('la reconversión del regalo respeta quién pidió y ya fue borrado', () {
    final clock = clockOf('aritz-phone', 1);
    final doc = commonWithPeople(clock).set(clock, Collections.gifts, 'gift', {
      ...giftFields('leo', 'Libro'),
      'requestedBy': {'recipientId': 'nora'},
    });
    final record = doc.record(Collections.gifts, 'gift')!;
    expect(
      Gift.fromRecord(record)?.requestedBy,
      const RequestedByRecipient('nora'),
    );
    expect(
      Gift.fromRecord(record, deletedPeople: {'nora'})?.requestedBy,
      isNull,
    );
    expect(
      Gift.fromRecord(record)?.requestedBy,
      const RequestedByRecipient('nora'),
    );
  });
}
