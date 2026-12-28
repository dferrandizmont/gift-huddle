import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/family/domain/occasion_edition.dart';

Occasion occasion(int month, int day, {int? year}) => Occasion(
  id: 'o',
  kind: OccasionKind.custom,
  rawKind: OccasionKind.custom.name,
  name: 'O',
  month: month,
  day: day,
  year: year,
  recurring: year == null,
  archived: false,
);

final christmas = occasion(12, 25);
final reyes = occasion(1, 6);

Hlc _at(DateTime d) =>
    Hlc(millis: d.millisecondsSinceEpoch, counter: 0, node: 'n');

Gift gift({
  required DateTime noted,
  DateTime? given,
  GiftStatus status = GiftStatus.idea,
  bool withOccasion = true,
}) => Gift.fromRecord(
  SyncRecord(
    id: 'g',
    fields: {
      for (final e in {
        'recipientId': 'leo',
        'title': 'Libro',
        'occasionId': withOccasion ? 'o' : null,
        'surprise': false,
        // What every version writes: the year in which it was noted.
        'year': noted.year,
      }.entries)
        e.key: FieldValue(value: e.value, stamp: _at(noted)),
      'status': FieldValue(
        value: (given == null ? status : GiftStatus.delivered).name,
        stamp: _at(given ?? noted),
      ),
    },
  ),
)!;

void main() {
  int? year(Occasion? o, DateTime noted, [DateTime? given]) => editionOf(
    gift(noted: noted, given: given, withOccasion: o != null),
    o,
  )?.year;

  test('a gift is for the first celebration after it was noted', () {
    expect(year(christmas, DateTime(2026, 11, 20)), 2026);
    expect(year(christmas, DateTime(2026, 12, 25, 23)), 2026);
    expect(year(christmas, DateTime(2026, 12, 27)), 2027);
    // Noted in December for Epiphany: January, not the year of the record.
    expect(year(reyes, DateTime(2026, 12, 10)), 2027);
  });

  test('once given, it is for the celebration it was given in', () {
    final nov = DateTime(2026, 11, 20);
    expect(year(christmas, nov, DateTime(2026, 12, 27)), 2026);
    // From a phone that has not been updated.
    expect(year(reyes, DateTime(2026, 12, 10), DateTime(2027, 1, 6)), 2027);
    // A parcel that came late.
    expect(year(christmas, nov, DateTime(2027, 2, 15)), 2026);
    expect(year(christmas, nov, DateTime(2027, 9, 1)), 2026);
    // Given a few days before.
    expect(year(christmas, nov, DateTime(2026, 12, 20)), 2026);
    // An old idea that is given the next year, also a few days before.
    expect(year(christmas, nov, DateTime(2027, 12, 20)), 2027);
    expect(year(christmas, nov, DateTime(2027, 12, 26)), 2027);
  });

  test('a gift written down after the celebration is from that one', () {
    final dec = DateTime(2026, 12, 27);
    expect(year(christmas, dec, dec), 2026);
    // Given long before its day.
    expect(year(christmas, DateTime(2027, 5, 1), DateTime(2027, 9, 1)), 2027);
  });

  test('without an occasion only a given gift has a year', () {
    expect(year(null, DateTime(2026, 12, 10)), isNull);
    expect(year(null, DateTime(2026, 12, 10), DateTime(2027, 1, 2)), 2027);
  });

  test('an occasion that does not repeat keeps its year', () {
    final once = occasion(6, 1, year: 2026);
    expect(year(once, DateTime(2026, 7, 1), DateTime(2027, 2, 1)), 2026);
  });

  test('29 February falls on the last day of the month', () {
    final leap = occasion(2, 29);
    expect(year(leap, DateTime(2027, 2, 28)), 2027);
    expect(previousDateOf(leap, DateTime(2027, 3, 1)), DateTime(2027, 2, 28));
  });

  test('the last celebration stays in front for a month', () {
    int? at(Occasion o, int y, int m, int d) =>
        currentEditionYear(o, DateTime(y, m, d));
    expect(at(christmas, 2026, 12, 24), 2026);
    expect(at(christmas, 2026, 12, 27), 2026);
    expect(at(christmas, 2027, 1, 24), 2026);
    expect(at(christmas, 2027, 1, 25), 2027);
    expect(at(reyes, 2026, 12, 27), 2027);
    expect(at(occasion(6, 1, year: 2020), 2026, 1, 1), 2020);
  });

  test('only the celebrations whose day has come have arrived', () {
    final today = DateTime(2026, 12, 25, 9);
    bool arrived(Occasion? o, int y) =>
        editionHasArrived((occasionId: o?.id, year: y), o, today);
    expect(arrived(christmas, 2026), isTrue);
    expect(arrived(christmas, 2027), isFalse);
    expect(arrived(reyes, 2027), isFalse);
    expect(arrived(null, 2026), isTrue);
  });
}
