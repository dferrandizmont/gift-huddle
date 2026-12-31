import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show FlutterError;
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/sync/model.dart';
import '../domain/next_occasion.dart';
import '../domain/occasion_edition.dart';
import 'deliveries.dart'
    show DeliveryRow, DeliverySection, EditionLists, HistoryEntry;
import 'family_controller.dart' show pendingGiftDeleteCheckProvider;
import 'family_providers.dart';

/// The local calendar day, refreshed at midnight and on resuming.
final editionTodayProvider = Provider<DateTime>((ref) {
  final now = clock.now();
  final today = DateTime(now.year, now.month, now.day);
  final midnight = DateTime(now.year, now.month, now.day + 1);
  final timer = Zone.root.createTimer(
    midnight.difference(now),
    ref.invalidateSelf,
  );
  ref.onDispose(timer.cancel);
  try {
    final listener = AppLifecycleListener(
      onResume: () {
        final now = clock.now();
        if (DateTime(now.year, now.month, now.day) != today) {
          ref.invalidateSelf();
        }
      },
    );
    ref.onDispose(listener.dispose);
  } on FlutterError {
    // Providers can also be used without a widgets binding.
  }
  return today;
});

bool _isRecent(DateTime date, DateTime today) {
  final days = DateTime.utc(
    today.year,
    today.month,
    today.day,
  ).difference(DateTime.utc(date.year, date.month, date.day)).inDays;
  return days >= 0 && days <= kRecentCelebrationDays;
}

enum _List { active, pendingBefore, delivered, oldIdeas, history }

typedef _EditionGift = ({Gift gift, EditionKey? edition, _List list});

class _Editions {
  _Editions(this.source, this.today, this.webPlanIds)
    : occasions = source.occasionsById,
      currentYears = {
        for (final occasion in source.occasions)
          occasion.id: currentEditionYear(occasion, today),
      };

  final FamilyView source;
  final DateTime today;
  final Set<String> webPlanIds;
  final Map<String, Occasion> occasions;

  /// People who only give stay in the lists, never in the figures.
  late final receivers = {
    for (final person in source.giftRecipients) person.id,
  };
  final Map<String, int?> currentYears;
  final byPerson = <String, List<_EditionGift>>{};
  final byEdition = <EditionKey, List<_EditionGift>>{};
  final allGifts = <Gift>[];
  final work = <Gift>[];
  final forTotals = <Gift>[];

  /// Gifts for a celebration that is not the current one: noted for the next
  /// one, or for an earlier one and not given yet.
  final otherYearIds = <String>{};

  void add(Gift gift) {
    final occasion = occasions[gift.occasionId];
    final edition = editionOf(gift, occasion);
    final current = currentYears[occasion?.id];
    final year = edition?.year;
    final before = current != null && year != null && year < current;
    final after = current != null && year != null && year > current;
    final given = gift.times?.statusSince;
    final list = switch (gift.status) {
      GiftStatus.delivered =>
        (occasion == null
                ? given != null && _isRecent(given, today)
                : edition != null &&
                      year == current &&
                      !_isOver(occasion, given))
            ? _List.delivered
            : _List.history,
      GiftStatus.idea when before => _List.oldIdeas,
      _ when before => _List.pendingBefore,
      _ => _List.active,
    };
    final entry = (gift: gift, edition: edition, list: list);
    allGifts.add(gift);
    (byPerson[gift.recipientId] ??= []).add(entry);
    if (edition != null) (byEdition[edition] ??= []).add(entry);
    if (list == _List.oldIdeas || list == _List.history) return;
    work.add(gift);
    if (before || after) otherYearIds.add(gift.id);
    if (receivers.contains(gift.recipientId)) forTotals.add(gift);
  }

  /// A celebration without a next one leaves the lists after the same days as
  /// the others, unless its gift has just been given.
  bool _isOver(Occasion occasion, DateTime? given) {
    final year = occasion.year;
    if (occasion.recurring || year == null) return false;
    final date = celebrationIn(occasion, year);
    return date != null &&
        !date.isAfter(today) &&
        !_isRecent(date, today) &&
        !(given != null && _isRecent(given, today));
  }

  FamilyView view(List<Gift> gifts, {List<Occasion>? occasions}) => FamilyView(
    recipients: source.recipients,
    givers: source.givers,
    occasions: occasions ?? source.occasions,
    gifts: gifts,
    allGifts: allGifts,
    allGivers: source.allGivers,
    includeArchived: source.includeArchived,
    allRecipientsById: source.allRecipientsById,
    visibleWishes: source.visibleWishes,
    allVisibleWishes: source.allVisibleWishes,
    plansByWish: visiblePlansByWish,
    planGiftIds: planIds,
  );

  late final planIds = {
    for (final gift in allGifts)
      if (source.planGiftIds.contains(gift.id) || webPlanIds.contains(gift.id))
        gift.id,
  };

  late final visiblePlansByWish = {
    for (final entry in source.plansByWish.entries)
      entry.key: entry.value
          .where((plan) => planIds.contains(plan.planId))
          .toList(),
  };
}

/// Resolve the edition once, after applying the screen's access rules.
final _editionsProvider = Provider<_Editions>((ref) {
  final source = ref.watch(allYearsFamilyViewProvider);
  final today = ref.watch(editionTodayProvider);
  // The source is already what this device may show.
  final hidden = ref.watch(ownHiddenPeopleProvider);
  final allowed = {
    for (final person in source.recipients)
      if (!person.archived && !hidden.contains(person.id)) person.id,
  };
  final ordinary = [
    for (final gift in source.allGifts.isEmpty ? source.gifts : source.allGifts)
      if (allowed.contains(gift.recipientId)) gift,
  ];
  final ids = {for (final gift in ordinary) gift.id};
  // A plan for the reader, or for somebody closed here, is a surprise.
  final closed = {
    ?ref.watch(wishReaderProvider),
    for (final block in ref.watch(secretBlocksProvider)) block.personId,
  };
  final webPlans = [
    for (final person in allowed.difference(closed))
      for (final plan in ref.watch(allWebPlanGiftsProvider(person)))
        if (plan.recipientId == person && ids.add(plan.id)) plan,
  ];
  final editions = _Editions(source, today, {
    for (final plan in webPlans) plan.id,
  });
  for (final gift in [...ordinary, ...webPlans]) {
    editions.add(gift);
  }
  return editions;
});

/// Active and outstanding gifts, plus deliveries still in the current lists.
final editionWorkViewProvider = Provider<FamilyView>((ref) {
  final editions = ref.watch(_editionsProvider);
  return editions.view(editions.work);
});

/// Ordinary gifts and locally projected plans for screens that add web plans.
final editionLocalGiftsProvider = Provider<List<Gift>>((ref) {
  final editions = ref.watch(_editionsProvider);
  return [
    for (final gift in editions.work)
      if (!editions.webPlanIds.contains(gift.id)) gift,
  ];
});

final editionWebPlansProvider = Provider.family<List<Gift>, String>((ref, id) {
  final editions = ref.watch(_editionsProvider);
  return [
    for (final entry in editions.byPerson[id] ?? const <_EditionGift>[])
      if (editions.webPlanIds.contains(entry.gift.id) &&
          entry.list != _List.history &&
          entry.list != _List.oldIdeas)
        entry.gift,
  ];
});

/// Gifts for the current celebration of each occasion, for the next one and
/// earlier work: what has just been noted is seen everywhere at once.
final editionTotalsViewProvider = Provider<FamilyView>((ref) {
  final editions = ref.watch(_editionsProvider);
  return editions.view(
    editions.forTotals,
    occasions: [
      for (final occasion in editions.source.occasions)
        if (editions.currentYears[occasion.id] case final int year)
          occasion.copyWith(
            budgetCents: occasion.budgetCentsFor(year, current: true),
          )
        else
          occasion,
    ],
  );
});

/// Gifts of [editionTotalsViewProvider] that the current budget of their
/// occasion does not pay for: they are for another celebration.
final editionOtherYearGiftIdsProvider = Provider<Set<String>>(
  (ref) => ref.watch(_editionsProvider).otherYearIds,
);

/// Gifts that can contribute to the buying celebration for this person: those
/// of the next celebration, never of the one that has just passed.
final editionCompletionGiftsProvider = Provider.family<List<Gift>, String>(
  (ref, personId) => [
    for (final gift in _ofBuyingCelebration(
      ref.watch(_editionsProvider),
      personId,
    ))
      if (gift.status != GiftStatus.idea) gift,
  ],
);

/// The ideas of that same celebration: they do not count to complete it, but
/// the header says that they are there.
final editionCompletionIdeasProvider = Provider.family<List<Gift>, String>(
  (ref, personId) => [
    for (final gift in _ofBuyingCelebration(
      ref.watch(_editionsProvider),
      personId,
    ))
      if (gift.status == GiftStatus.idea) gift,
  ],
);

Iterable<Gift> _ofBuyingCelebration(_Editions editions, String personId) => [
  for (final entry in editions.byPerson[personId] ?? const <_EditionGift>[])
    if ((entry.list == _List.active || entry.list == _List.delivered) &&
        entry.gift.occasionId != null &&
        (entry.edition == null ||
            entry.edition!.year ==
                switch (editions.occasions[entry.gift.occasionId]) {
                  final Occasion occasion =>
                    nextDateOf(occasion, editions.today)?.year ?? occasion.year,
                  null => null,
                }))
      entry.gift,
];

/// The celebrations that have arrived and still have something to give,
/// oldest first.
final deliveryReviewProvider = Provider<List<DeliverySection>>((ref) {
  final editions = ref.watch(_editionsProvider);
  final view = ref.watch(familyViewWithWishPlansProvider);
  final visible = {for (final gift in view.allGifts) gift.id};
  final reader = ref.watch(wishReaderProvider);
  // Nobody reviews their own gifts, not even those that they can see, nor
  // those of somebody whose gifts cannot all be read here.
  final apart = {
    ?reader,
    for (final block in ref.watch(secretBlocksProvider)) block.personId,
  };
  final pending = ref.watch(pendingGiftDeleteCheckProvider);
  final sections = <DeliverySection>[];
  for (final MapEntry(key: edition, value: entries)
      in editions.byEdition.entries) {
    final occasion = editions.occasions[edition.occasionId];
    if (occasion == null || occasion.archived) continue;
    final date = celebrationIn(occasion, edition.year);
    if (date == null || date.isAfter(editions.today)) continue;
    final recent = _isRecent(date, editions.today);
    final byPerson = <String, List<DeliveryRow>>{};
    final notBought = <DeliveryRow>[];
    for (final entry in entries) {
      final gift = entry.gift;
      if (!visible.contains(gift.id) ||
          apart.contains(gift.recipientId) ||
          gift.status == GiftStatus.delivered ||
          pending(gift.id)) {
        continue;
      }
      final bought = gift.status.isBoughtOrLater;
      if (!bought && !recent) continue;
      var editable = true;
      if (view.planGiftIds.contains(gift.id)) {
        final row = ref.watch(
          wishPlanRowByPlanProvider(gift.recipientId),
        )[gift.id];
        final plans = row?.plans.where(
          (plan) => view.planGiftIds.contains(plan.planId),
        );
        if ((plans?.length ?? 0) > 1) continue;
        final plan = plans?.where((plan) => plan.planId == gift.id).firstOrNull;
        editable = reader != null && reader == plan?.claimantPersonId;
      }
      final row = DeliveryRow(
        gift: gift,
        selected: bought && editable,
        editable: editable,
      );
      if (bought) {
        (byPerson[gift.recipientId] ??= []).add(row);
      } else {
        notBought.add(row);
      }
    }
    // With only gifts that somebody else has claimed there is nothing to do.
    if (!byPerson.values.any((rows) => rows.any((row) => row.editable))) {
      continue;
    }
    sections.add(
      DeliverySection(
        edition: edition,
        occasion: occasion,
        date: date,
        people: [
          for (final person in view.recipients)
            if (byPerson[person.id] case final List<DeliveryRow> rows)
              (person: person, rows: rows),
        ],
        notBought: notBought,
      ),
    );
  }
  return sections..sort((a, b) {
    final byDate = a.date.compareTo(b.date);
    return byDate != 0 ? byDate : a.occasion.id.compareTo(b.occasion.id);
  });
});

/// The lists of a person in every occasion.
final personListsProvider = Provider.family<EditionLists, String>((ref, id) {
  final lists = <_List, List<Gift>>{};
  final entries =
      ref.watch(_editionsProvider).byPerson[id] ?? const <_EditionGift>[];
  for (final entry in entries) {
    (lists[entry.list] ??= []).add(entry.gift);
  }
  return EditionLists(
    active: lists[_List.active] ?? const [],
    pendingBefore: lists[_List.pendingBefore] ?? const [],
    delivered: lists[_List.delivered] ?? const [],
    oldIdeas: lists[_List.oldIdeas] ?? const [],
  );
});

/// Delivered gifts grouped by celebration, newest years first.
final personHistoryProvider =
    Provider.family<Map<int, List<HistoryEntry>>, String>((ref, id) {
      final editions = ref.watch(_editionsProvider);
      final groups = <EditionKey, List<Gift>>{};
      for (final entry in editions.byPerson[id] ?? const <_EditionGift>[]) {
        final (:gift, :edition, list: _) = entry;
        if (edition != null && gift.status == GiftStatus.delivered) {
          (groups[edition] ??= []).add(gift);
        }
      }
      final entries =
          <HistoryEntry>[
            for (final MapEntry(key: edition, value: gifts) in groups.entries)
              (
                edition: edition,
                occasion: editions.occasions[edition.occasionId],
                date: switch (editions.occasions[edition.occasionId]) {
                  final Occasion occasion => celebrationIn(
                    occasion,
                    edition.year,
                  ),
                  null => null,
                },
                gifts: gifts,
              ),
          ]..sort((a, b) {
            final byYear = b.edition.year.compareTo(a.edition.year);
            if (byYear != 0) return byYear;
            final byDate = (b.date ?? DateTime(b.edition.year)).compareTo(
              a.date ?? DateTime(a.edition.year),
            );
            if (byDate != 0) return byDate;
            return (a.edition.occasionId ?? '').compareTo(
              b.edition.occasionId ?? '',
            );
          });
      final byYear = <int, List<HistoryEntry>>{};
      for (final entry in entries) {
        (byYear[entry.edition.year] ??= []).add(entry);
      }
      return byYear;
    });

/// The current and next years, plus any with visible gifts.
final occasionYearsProvider = Provider.family<List<int>, String>((ref, id) {
  final editions = ref.watch(_editionsProvider);
  final current = editions.currentYears[id];
  return {
    ?current,
    if (current != null && editions.occasions[id]!.recurring) current + 1,
    for (final edition in editions.byEdition.keys)
      if (edition.occasionId == id) edition.year,
  }.toList()..sort((a, b) => b.compareTo(a));
});

/// The gifts of one celebration.
final editionGiftsProvider = Provider.family<List<Gift>, EditionKey>((
  ref,
  key,
) {
  return [
    for (final entry
        in ref.watch(_editionsProvider).byEdition[key] ??
            const <_EditionGift>[])
      entry.gift,
  ];
});

/// The household figures of one celebration, with its own limit.
final editionTotalsProvider = Provider.family<BudgetTotals, EditionKey>((
  ref,
  key,
) {
  final editions = ref.watch(_editionsProvider);
  final occasion = editions.occasions[key.occasionId];
  final gifts = [
    for (final gift in ref.watch(editionGiftsProvider(key)))
      if (editions.receivers.contains(gift.recipientId)) gift,
  ];
  return editions
      .view(
        gifts,
        occasions: [
          if (occasion != null &&
              (occasion.recurring || occasion.year == key.year))
            occasion.copyWith(
              budgetCents: occasion.budgetCentsFor(
                key.year,
                current: editions.currentYears[occasion.id] == key.year,
              ),
            ),
        ],
      )
      .budget()
      .ofOccasion(key.occasionId ?? Budget.noOccasion);
});
