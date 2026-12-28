import '../../../core/sync/model.dart';
import 'next_occasion.dart';

/// One celebration of an occasion: Christmas of 2026 is not that of 2027.
///
/// Without an occasion it is the calendar year in which the gift was given.
typedef EditionKey = ({String? occasionId, int year});

/// How long a celebration stays in front after its day.
const int kRecentCelebrationDays = 30;

/// How long after a celebration a gift can still be written down as given in
/// it, when nobody had noted it before.
const int _kNotedLateDays = 60;

DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

int _daysBetween(DateTime from, DateTime to) => DateTime.utc(
  to.year,
  to.month,
  to.day,
).difference(DateTime.utc(from.year, from.month, from.day)).inDays;

/// The last celebration of [occasion] up to [today] (today counts), or null
/// when there is none.
DateTime? previousDateOf(Occasion occasion, DateTime today) {
  final day = _day(today);
  final years = occasion.recurring
      ? [day.year, day.year - 1]
      : [?occasion.year];
  for (final year in years) {
    final date = celebrationIn(occasion, year);
    if (date != null && !date.isAfter(day)) return date;
  }
  return null;
}

/// The year of the celebration that the screens show first: the last one for
/// [kRecentCelebrationDays] days, and the next one the rest of the year.
int? currentEditionYear(Occasion occasion, DateTime today) {
  if (!occasion.recurring) return occasion.year;
  final last = previousDateOf(occasion, today);
  if (last != null && _daysBetween(last, today) <= kRecentCelebrationDays) {
    return last.year;
  }
  return nextDateOf(occasion, today)?.year;
}

/// The celebration [gift] belongs to, or null when it cannot be told: a gift
/// without an occasion that has not been given, or one without times.
///
/// Nothing is stored for this. Every value already keeps when it was written,
/// in every published version: a gift is for the first celebration after it
/// was noted for that occasion, and once given, for the one it was given in.
/// `Gift.year` is the year in which it was noted, so it does not serve.
EditionKey? editionOf(Gift gift, Occasion? occasion) {
  final since = gift.times?.occasionSince;
  final given = gift.status == GiftStatus.delivered
      ? gift.times?.statusSince
      : null;
  if (occasion == null) {
    return given == null ? null : (occasionId: null, year: given.year);
  }
  if (!occasion.recurring) {
    final year = occasion.year ?? given?.year ?? since?.year;
    return year == null ? null : (occasionId: occasion.id, year: year);
  }
  if (since == null && given == null) return null;
  final noted = since == null ? null : nextDateOf(occasion, since);
  DateTime? date = noted;
  if (given != null) {
    final next = nextDateOf(occasion, given);
    final last = previousDateOf(occasion, given);
    if (next != null && _daysBetween(given, next) <= kRecentCelebrationDays) {
      date = next;
    } else if (noted != null && noted.isAfter(given)) {
      // Noted after the last celebration: written down late, or given early.
      date = last != null && _daysBetween(last, given) <= _kNotedLateDays
          ? last
          : noted;
    } else {
      date = last ?? noted;
    }
  }
  return date == null ? null : (occasionId: occasion.id, year: date.year);
}

/// Whether the celebration of [edition] has arrived. Without an occasion
/// there is no day to wait for.
bool editionHasArrived(EditionKey edition, Occasion? occasion, DateTime today) {
  if (occasion == null) return true;
  final date = celebrationIn(occasion, edition.year);
  return date != null && !date.isAfter(_day(today));
}
