/// What the screens use to review deliveries, look back and prepare the next
/// celebration. Everything comes from the authorized view: nothing here ever
/// counts, names or hints at a gift that this device must not show, nor at
/// one for the person of this device.
///
/// See `docs/adr/0018-ediciones-sin-campo.md`.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/sync/model.dart';
import '../domain/occasion_edition.dart';
import 'delivery_batch.dart' show DeliverySelection;
import 'delivery_service.dart';

export '../domain/occasion_edition.dart';
export 'delivery_batch.dart' show DeliverySelection, deliverySelectionOf;
export 'edition_providers.dart'
    show
        deliveryReviewProvider,
        editionGiftsProvider,
        editionTotalsProvider,
        occasionYearsProvider,
        personHistoryProvider,
        personListsProvider;

/// A gift in the review sheet.
class DeliveryRow {
  const DeliveryRow({
    required this.gift,
    required this.selected,
    this.editable = true,
  });

  final Gift gift;

  /// Whether it starts ticked: bought, arrived and wrapped, whoever gives it.
  final bool selected;

  /// False for what somebody else has claimed: it is shown without a box.
  final bool editable;
}

/// The gifts of one celebration that can be marked as given.
class DeliverySection {
  const DeliverySection({
    required this.edition,
    required this.occasion,
    required this.date,
    required this.people,
    required this.notBought,
  });

  final EditionKey edition;
  final Occasion occasion;
  final DateTime date;

  /// Bought, arrived and wrapped, by person.
  final List<({Recipient person, List<DeliveryRow> rows})> people;

  /// Ideas and decided gifts, apart and never ticked at the start.
  final List<DeliveryRow> notBought;
}

/// The gifts of a person or of an occasion, as the lists show them.
class EditionLists {
  const EditionLists({
    this.active = const [],
    this.pendingBefore = const [],
    this.delivered = const [],
    this.oldIdeas = const [],
  });

  /// Not given yet, for a celebration that is current or to come.
  final List<Gift> active;

  /// Decided or bought for an earlier celebration and never given.
  final List<Gift> pendingBefore;

  /// Given in the current celebration: folded in "Entregados (n)".
  final List<Gift> delivered;

  /// Ideas of earlier celebrations: "Ideas del año pasado".
  final List<Gift> oldIdeas;
}

/// What a person received in a celebration.
typedef HistoryEntry = ({
  EditionKey edition,
  Occasion? occasion,
  DateTime? date,
  List<Gift> gifts,
});

/// How many gifts were written, and how to take that back.
class DeliveryResult {
  const DeliveryResult({required this.count, this.skipped = 0, this.undo});

  /// The gifts that did change.
  final int count;

  /// Selected gifts that could not be marked and may need a new review.
  final int skipped;

  /// Null when nothing was written.
  final DeliveryUndo? undo;
}

/// Opaque for the screens.
abstract interface class DeliveryUndo {
  /// Puts back only what nobody has changed since, and says how many gifts
  /// were put back and how many had newer changes that this device can see.
  /// After a change of list, person or access it does nothing.
  Future<({int restored, int kept})> call();
}

/// The writes. One user action is one save and one notice to sync.
abstract interface class DeliveryService {
  /// Marks as given the [giftIds] that are still pending, visible and
  /// editable. Skips the rest.
  Future<DeliveryResult> deliver(
    Set<String> giftIds, {
    Map<String, DeliverySelection>? reviewed,
  });

  /// Moves ideas of earlier celebrations to the next one. They keep their id.
  Future<DeliveryResult> carryIdeas(Set<String> giftIds);

  /// The limit of one celebration. Null means no limit for that year.
  Future<void> setBudget(EditionKey edition, int? cents);
}

/// Replaced by the implementation of each platform.
final deliveryServiceProvider = Provider<DeliveryService>(
  createDeliveryService,
);

/// The year the history opens on: the one of the last celebration that has
/// already passed, even if something for the next one was given early.
int historyStartYear(Map<int, List<HistoryEntry>> history, DateTime today) {
  int? year;
  DateTime? last;
  for (final entry in history.values.expand((entries) => entries)) {
    final date = entry.date;
    if (date == null || date.isAfter(today)) continue;
    if (last == null || date.isAfter(last)) {
      last = date;
      year = entry.edition.year;
    }
  }
  return year ?? history.keys.reduce((a, b) => a > b ? a : b);
}
