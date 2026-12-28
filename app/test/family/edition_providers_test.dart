import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/protected_doc.dart' show SecretBlock;
import 'package:regalos/core/sync/wish_plan.dart';
import 'package:regalos/features/family/application/deliveries.dart';
import 'package:regalos/features/family/application/edition_providers.dart'
    show editionCompletionGiftsProvider, editionTodayProvider;
import 'package:regalos/features/family/application/family_controller.dart'
    show pendingGiftDeleteCheckProvider;
import 'package:regalos/features/family/application/family_providers.dart';
import 'package:regalos/features/family/application/gift_search.dart';
import 'package:regalos/features/gifts/application/person_completion.dart';
import 'package:regalos/features/web_board/application/board_lanes.dart';

final _nov = DateTime(2026, 11, 25);
final _dec27 = DateTime(2026, 12, 27);
const _tio = (occasionId: 'tio', year: 2026);
const _christmas = (occasionId: 'christmas', year: 2026);
const _nextChristmas = (occasionId: 'christmas', year: 2027);
const _kings = (occasionId: 'kings', year: 2027);
const _birthday = (occasionId: 'birthday', year: 2026);
const _once = (occasionId: 'once', year: 2026);
const _without = (occasionId: null, year: 2026);

Hlc _stamp(DateTime at) =>
    Hlc(millis: at.millisecondsSinceEpoch, counter: 0, node: 'test');

SyncRecord _record(String id, Map<String, Object?> values, [DateTime? at]) =>
    SyncRecord(
      id: id,
      fields: {
        for (final entry in values.entries)
          entry.key: FieldValue(value: entry.value, stamp: _stamp(at ?? _nov)),
      },
    );

SyncRecord _person(String id, String name, {bool archived = false}) =>
    _record(id, {'name': name, 'colorIndex': 0, 'archived': archived});

SyncRecord _occasion(
  String id,
  int month,
  int day, {
  int? year,
  int? budget,
  String? person,
  bool archived = false,
}) => _record(id, {
  'kind': person == null ? 'custom' : 'birthday',
  'name': id,
  'month': month,
  'day': day,
  'year': year,
  'recurring': year == null,
  'recipientId': person,
  'archived': archived,
  'budgetCents': budget,
});

SyncRecord _gift(
  String id,
  GiftStatus status, {
  String person = 'nora',
  String? occasion = 'christmas',
  String? giver = 'us',
  DateTime? noted,
  DateTime? given,
  int? cents = 100,
  String? title,
}) {
  final record = _record(id, {
    'recipientId': person,
    'title': title ?? id,
    'occasionId': occasion,
    'giverId': giver,
    'status': status.name,
    'plannedCents': cents,
    'actualCents': status.isBoughtOrLater ? cents : null,
    'surprise': false,
    'year': (noted ?? _nov).year,
  }, noted);
  if (given == null) return record;
  return SyncRecord(
    id: id,
    fields: {
      ...record.fields,
      'status': FieldValue(value: status.name, stamp: _stamp(given)),
    },
  );
}

FamilyDoc _document(List<SyncRecord> gifts) => FamilyDoc(
  listId: 'editions',
  collections: {
    Collections.recipients: {
      'nora': _person('nora', 'Nora'),
      'leo': _person('leo', 'Leo'),
      'aritz': _person('aritz', 'Aritz'),
      'former': _person('former', 'Aritz'),
      'archived': _person('archived', 'Nora', archived: true),
    },
    Collections.givers: {
      for (final (id, pays, archived) in [
        ('us', true, false),
        ('other', false, false),
        ('archived', true, true),
      ])
        id: _record(id, {
          'name': id,
          'colorIndex': 0,
          'householdPays': pays,
          'archived': archived,
        }),
    },
    Collections.occasions: {
      'tio': _occasion('tio', 12, 24),
      'christmas': _occasion('christmas', 12, 25, budget: 2000),
      'kings': _occasion('kings', 1, 6),
      'birthday': _occasion('birthday', 12, 26, person: 'nora'),
      'once': _occasion('once', 12, 1, year: 2026),
      'archived': _occasion('archived', 12, 1, archived: true),
    },
    Collections.gifts: {for (final gift in gifts) gift.id: gift},
  },
);

({
  ProviderContainer container,
  StateController<DateTime> day,
  StateController<FamilyDoc> document,
})
_fixture(
  List<SyncRecord> gifts, {
  DateTime? today,
  Set<String> blocked = const {},
  Set<String> pending = const {},
  List<WishPlanRow> rows = const [],
}) {
  final document = StateProvider((ref) => _document(gifts));
  final day = StateProvider((ref) => today ?? _dec27);
  final container = ProviderContainer(
    overrides: [
      allYearsFamilyViewProvider.overrideWith(
        (ref) => FamilyView.fromDoc(ref.watch(document)),
      ),
      editionTodayProvider.overrideWith((ref) => ref.watch(day)),
      ownHiddenPeopleProvider.overrideWithValue({'former'}),
      secretBlocksProvider.overrideWithValue([
        for (final person in blocked) SecretBlock(person),
      ]),
      wishReaderProvider.overrideWithValue('leo'),
      pendingGiftDeleteCheckProvider.overrideWithValue(pending.contains),
      allWebPlanGiftsProvider.overrideWith(
        (ref, person) => [
          for (final row in rows)
            for (final plan in row.plans)
              if (plan.recipientId == person)
                wishPlanAsGift(plan, wish: row.wish, year: 2026),
        ],
      ),
      wishPlanStateRowsProvider('nora').overrideWithValue(rows),
      webWishPlansProvider.overrideWithValue({}),
    ],
  );
  addTearDown(container.dispose);
  return (
    container: container,
    day: container.read(day.notifier),
    document: container.read(document.notifier),
  );
}

WishPlan _plan(
  String id,
  String claimant, {
  String person = 'nora',
  String? wish,
  int? cents = 400,
}) => WishPlan(
  planId: id,
  recipientId: person,
  sourceWishId: wish ?? id,
  claimantPersonId: claimant,
  title: id,
  status: GiftStatus.bought,
  reservedOccasionId: 'christmas',
  plannedCents: cents,
  times: (occasionSince: _nov, statusSince: _nov),
);

WishPlanRow _row(List<WishPlan> plans) => WishPlanRow(
  recipientId: plans.first.recipientId,
  sourceWishId: plans.first.sourceWishId,
  state: plans.length > 1
      ? WishPlanState.conflictingClaims
      : WishPlanState.claimed,
  plans: plans,
  wish: null,
);

Iterable<String> _ids(Iterable<Gift> gifts) => gifts.map((gift) => gift.id);
Iterable<DeliveryRow> _rows(DeliverySection section) =>
    section.people.expand((person) => person.rows);

void main() {
  test('27 December reviews Tió and Christmas, and puts Kings in January', () {
    final f = _fixture(
      [
        _gift('tio-bought', GiftStatus.bought, occasion: 'tio', giver: null),
        _gift('tio-decided', GiftStatus.decided, occasion: 'tio'),
        _gift('christmas-arrived', GiftStatus.arrived, giver: 'other'),
        _gift('christmas-wrapped', GiftStatus.wrapped),
        _gift('christmas-idea', GiftStatus.idea),
        _gift('pending-delete', GiftStatus.wrapped),
        _gift('own', GiftStatus.wrapped, person: 'leo'),
        _gift('archived-person', GiftStatus.wrapped, person: 'archived'),
        _gift('archived-occasion', GiftStatus.wrapped, occasion: 'archived'),
        _gift('birthday-decided', GiftStatus.decided, occasion: 'birthday'),
        _gift('without-wrapped', GiftStatus.wrapped, occasion: null),
        _gift('kings-bought', GiftStatus.bought, occasion: 'kings'),
      ],
      pending: {'pending-delete'},
      rows: [
        _row([_plan('my-plan', 'leo')]),
        _row([_plan('their-plan', 'aritz')]),
        _row([
          _plan('conflict1', 'leo', wish: 'conflict'),
          _plan('conflict2', 'aritz', wish: 'conflict'),
        ]),
      ],
    );
    final c = f.container;
    final review = c.read(deliveryReviewProvider);
    expect(review.map((section) => section.edition), [_tio, _christmas]);
    expect(_rows(review.first).single.gift.id, 'tio-bought');
    expect(_rows(review.first).single.selected, isTrue);
    expect(review.first.notBought.single.gift.id, 'tio-decided');
    expect(review.first.notBought.single.selected, isFalse);
    expect(review.last.notBought.single.gift.id, 'christmas-idea');
    expect(
      {
        for (final row in _rows(review.last))
          row.gift.id: (row.selected, row.editable),
      },
      {
        'christmas-arrived': (true, true),
        'christmas-wrapped': (true, true),
        'my-plan': (true, true),
        'their-plan': (false, false),
      },
    );
    expect(c.read(occasionYearsProvider('kings')), [2028, 2027]);
    expect(_ids(c.read(editionGiftsProvider(_kings))), ['kings-bought']);
    expect(_ids(c.read(editionGiftsProvider(_birthday))), ['birthday-decided']);
    expect(_ids(c.read(editionGiftsProvider(_christmas))), contains('my-plan'));
  });

  test(
    'day 30 keeps deliveries in front, day 31 carries work and hides old ideas',
    () {
      final gifts = [
        _gift('old-idea', GiftStatus.idea, title: 'Patinete'),
        _gift('package', GiftStatus.bought),
        _gift('old-decided', GiftStatus.decided),
        _gift('given', GiftStatus.delivered, given: DateTime(2026, 12, 25)),
        _gift(
          'no-occasion',
          GiftStatus.delivered,
          occasion: null,
          given: DateTime(2026, 12, 25),
        ),
        _gift(
          'new',
          GiftStatus.bought,
          noted: DateTime(2027, 1, 10),
          title: 'Patinete',
        ),
        _gift('unknown', GiftStatus.idea, occasion: null),
      ];
      final f = _fixture(gifts, today: DateTime(2027, 1, 24));
      final c = f.container;
      final lists = personListsProvider('nora');
      expect(
        _ids(c.read(lists).delivered),
        unorderedEquals(['given', 'no-occasion']),
      );
      expect(c.read(deliveryReviewProvider).single.notBought, hasLength(2));
      expect(c.read(personGiftCountsProvider('nora')), (total: 7, pending: 3));
      expect(c.read(duplicatesProvider), hasLength(1));
      expect(c.read(budgetProvider).ofOccasion('christmas').spentCents, 200);
      expect(
        c
            .read(familyGridForOccasionProvider('christmas'))
            .cell('nora', 'us')
            .giftCount,
        5,
      );

      f.day.state = DateTime(2027, 1, 25);
      expect(c.read(lists).delivered, isEmpty);
      expect(_ids(c.read(lists).active), unorderedEquals(['new', 'unknown']));
      expect(
        _ids(c.read(lists).pendingBefore),
        unorderedEquals(['package', 'old-decided']),
      );
      expect(_ids(c.read(lists).oldIdeas), ['old-idea']);
      expect(
        _rows(c.read(deliveryReviewProvider).single).single.gift.id,
        'package',
      );
      expect(c.read(deliveryReviewProvider).single.notBought, isEmpty);
      expect(c.read(personGiftCountsProvider('nora')), (total: 4, pending: 2));
      expect(c.read(duplicatesProvider), isEmpty);
      expect(
        _ids(c.read(giftSearchProvider('patinete'))),
        unorderedEquals(['new', 'old-idea']),
      );
      expect(_ids(c.read(boardLanesProvider(null))[BoardLane.decide]!), [
        'unknown',
      ]);
      expect(
        _ids(
          c
              .read(familyViewProvider)
              .gifts
              .where((gift) => gift.status == GiftStatus.decided),
        ),
        ['old-decided'],
      );
      expect(c.read(personCompletionProvider('nora')).complete, isTrue);
      expect(c.read(personCompletionProvider('nora')).total, 1);
      // The parcel of 2026 is still to be given: it is said apart, it does not
      // use up the limit of 2027.
      expect(c.read(budgetProvider).ofOccasion('christmas').spentCents, 100);
      expect(c.read(budgetProvider).spentOutsideBudgetCents, 100);
      expect(c.read(budgetProvider).total.spentCents, 200);
      expect(
        c
            .read(familyGridForOccasionProvider('christmas'))
            .cell('nora', 'us')
            .giftCount,
        3,
      );

      f.day.state = DateTime(2027, 2, 15);
      final oldIdea = gifts.first;
      f.document.state = _document([
        ...gifts.where(
          (record) => record.id != 'package' && record.id != 'old-idea',
        ),
        _gift('package', GiftStatus.delivered, given: DateTime(2027, 2, 15)),
        SyncRecord(
          id: oldIdea.id,
          fields: {
            ...oldIdea.fields,
            'occasionId': FieldValue(
              value: oldIdea['occasionId'],
              stamp: _stamp(DateTime(2027, 2, 15)),
            ),
          },
        ),
      ]);
      expect(c.read(deliveryReviewProvider), isEmpty);
      expect(c.read(lists).oldIdeas, isEmpty);
      expect(
        _ids(c.read(editionGiftsProvider(_nextChristmas))),
        unorderedEquals(['new', 'old-idea']),
      );
      expect(_ids(c.read(lists).pendingBefore), ['old-decided']);
      expect(c.read(budgetProvider).ofOccasion('christmas').spentCents, 100);
      expect(c.read(editionTotalsProvider(_christmas)).spentCents, 200);
      final history = c.read(personHistoryProvider('nora'))[2026]!;
      expect(_ids(history.first.gifts), unorderedEquals(['given', 'package']));
      expect(history.last.edition, _without);
    },
  );

  test(
    'history includes current birthdays, a single occasion and January gifts',
    () {
      final f = _fixture([
        _gift(
          'birthday',
          GiftStatus.delivered,
          occasion: 'birthday',
          given: DateTime(2026, 12, 26),
        ),
        _gift(
          'once',
          GiftStatus.delivered,
          occasion: 'once',
          given: DateTime(2026, 12, 1),
        ),
        _gift(
          'kings',
          GiftStatus.delivered,
          occasion: 'kings',
          given: DateTime(2027, 1, 6),
        ),
      ], today: DateTime(2027, 1, 7));
      final c = f.container;
      final history = c.read(personHistoryProvider('nora'));
      expect(history.keys, [2027, 2026]);
      expect(
        historyStartYear(history, DateTime(2026, 12, 27)),
        2026,
        reason: 'a gift for January given early does not open 2027',
      );
      expect(historyStartYear(history, DateTime(2027, 1, 7)), 2027);
      expect(history[2027]!.single.edition, _kings);
      expect(history[2026]!.map((entry) => entry.edition), [_birthday, _once]);
      expect(history[2026]!.first.date, DateTime(2026, 12, 26));
      expect(
        _ids(c.read(personListsProvider('nora')).delivered),
        unorderedEquals(['birthday', 'kings']),
      );
      expect(c.read(occasionYearsProvider('once')), [2026]);
      expect(c.read(occasionYearsProvider('birthday')), [2027, 2026]);
    },
  );

  test('edition totals use the household payer rules and survive delivery', () {
    final other = [
      _gift('not-household', GiftStatus.bought, giver: 'other'),
      _gift('archived-payer', GiftStatus.bought, giver: 'archived'),
      _gift('unassigned', GiftStatus.bought, giver: null),
      _gift('decided', GiftStatus.decided),
    ];
    final f = _fixture(
      [...other, _gift('package', GiftStatus.bought, cents: 300)],
      rows: [
        _row([_plan('unassigned-plan', 'leo')]),
        _row([_plan('unpriced-plan', 'leo', cents: null)]),
      ],
    );
    final c = f.container;
    final before = c.read(editionTotalsProvider(_christmas));
    expect(
      before,
      const BudgetTotals(
        budgetCents: 2000,
        plannedCents: 800,
        spentCents: 700,
        pendingCents: 100,
        expectedCents: 800,
        boughtCents: 700,
      ),
    );
    final household = c.read(budgetProvider).total;
    final reparto = c.read(familyGridProvider).cell('nora', 'us');
    f.document.state = _document([
      ...other,
      _gift('package', GiftStatus.delivered, given: _dec27, cents: 300),
    ]);
    expect(c.read(editionTotalsProvider(_christmas)), before);
    expect(c.read(budgetProvider).total, household);
    final after = c.read(familyGridProvider).cell('nora', 'us');
    expect(
      (after.giftCount, after.spentCents),
      (reparto.giftCount, reparto.spentCents),
    );
  });

  test(
    'a gift noted just after the celebration is seen everywhere at once',
    () {
      final f = _fixture([
        _gift(
          'given',
          GiftStatus.delivered,
          given: DateTime(2026, 12, 25),
          cents: 1900,
        ),
        _gift(
          'kite',
          GiftStatus.bought,
          noted: DateTime(2026, 12, 28),
          cents: 1200,
        ),
        _gift(
          'train',
          GiftStatus.bought,
          occasion: 'birthday',
          noted: DateTime(2026, 12, 28),
          cents: 500,
        ),
      ], today: DateTime(2026, 12, 28));
      final c = f.container;
      for (final key in ['christmas', null]) {
        expect(
          _ids(c.read(repartoFamilyViewProvider(key)).gifts),
          contains('kite'),
        );
      }
      final cell = c
          .read(familyGridForOccasionProvider('christmas'))
          .cell('nora', 'us');
      expect((cell.giftCount, cell.spentCents), (2, 3100));

      final budget = c.read(budgetProvider);
      expect(budget.total.spentCents, 3600);
      expect(budget.ofRecipient('nora').spentCents, 3600);
      expect(budget.ofRecipientAllGivers('nora').boughtCents, 3600);
      // The limit of 2026 only pays for 2026, and the rest is said apart.
      expect(budget.ofOccasion('christmas').spentCents, 1900);
      expect(budget.budgeted.isOver, isFalse);
      expect(budget.spentOutsideBudgetCents, 1700);
      // Without a limit there is nothing to compare it with.
      expect(budget.ofOccasion('birthday').spentCents, 500);

      // The next celebration becomes the current one, with its own limit.
      f.day.state = DateTime(2027, 1, 25);
      final next = c.read(budgetProvider);
      expect(next.ofOccasion('christmas').spentCents, 1200);
      expect(next.spentOutsideBudgetCents, 500);
      expect(_ids(c.read(repartoFamilyViewProvider('christmas')).gifts), [
        'kite',
      ]);
    },
  );

  test('everything bought is said of the next celebration, not the last', () {
    withClock(Clock.fixed(DateTime(2026, 12, 28, 10)), () {
      final c = _fixture([
        _gift('given', GiftStatus.delivered, given: DateTime(2026, 12, 25)),
        _gift('kings', GiftStatus.decided, occasion: 'kings'),
      ], today: DateTime(2026, 12, 28)).container;
      final completion = c.read(personCompletionProvider('nora'));
      expect(completion.occasion?.id, 'kings');
      expect(completion.complete, isFalse);
      // The gift given on Christmas says nothing about the next one.
      expect(c.read(editionCompletionGiftsProvider('nora')).map((g) => g.id), [
        'kings',
      ]);
    });
  });

  test('what was given on a day that is not repeated goes to the history', () {
    final f = _fixture([
      _gift(
        'party',
        GiftStatus.delivered,
        occasion: 'once',
        given: DateTime(2026, 12, 1),
      ),
      _gift(
        'late',
        GiftStatus.delivered,
        occasion: 'once',
        given: DateTime(2026, 12, 20),
      ),
    ], today: DateTime(2026, 12, 31));
    final lists = personListsProvider('nora');
    expect(
      _ids(f.container.read(lists).delivered),
      unorderedEquals(['party', 'late']),
    );
    f.day.state = DateTime(2027, 1, 1);
    expect(_ids(f.container.read(lists).delivered), ['late']);
    expect(
      _ids(f.container.read(personHistoryProvider('nora'))[2026]!.single.gifts),
      unorderedEquals(['party', 'late']),
    );
  });

  test('what somebody else has claimed asks for no review on its own', () {
    final row = _row([_plan('their-plan', 'aritz')]);
    expect(
      _fixture([], rows: [row]).container.read(deliveryReviewProvider),
      isEmpty,
    );
    final idea = _gift('idea', GiftStatus.idea);
    expect(
      _fixture([idea], rows: [row]).container.read(deliveryReviewProvider),
      isEmpty,
    );
  });

  test('the reader and a closed person are listed but never reviewed', () {
    final c = _fixture(
      [
        _gift('own', GiftStatus.wrapped, person: 'leo'),
        _gift('closed', GiftStatus.wrapped, person: 'aritz'),
      ],
      blocked: {'aritz'},
    ).container;
    expect(c.read(deliveryReviewProvider), isEmpty);
    expect(_ids(c.read(personListsProvider('leo')).active), ['own']);
    expect(_ids(c.read(personListsProvider('aritz')).active), ['closed']);
  });

  test('invisible and own gifts change no review, year, result or total', () {
    final visible = [
      _gift('visible', GiftStatus.wrapped, title: 'Sorpresa visible'),
      _gift('given', GiftStatus.delivered, given: DateTime(2026, 12, 25)),
    ];
    final withHidden = [
      ...visible,
      for (final person in ['former', 'archived']) ...[
        _gift(
          'bought-$person',
          GiftStatus.bought,
          person: person,
          occasion: 'tio',
          title: 'Sorpresa comprada',
          cents: 9999,
        ),
        _gift(
          'given-$person',
          GiftStatus.delivered,
          person: person,
          noted: DateTime(2024, 11, 1),
          given: DateTime(2024, 12, 25),
          title: 'Sorpresa entregada',
          cents: 9999,
        ),
      ],
    ];
    Object snapshot(ProviderContainer c) {
      final budget = c.read(budgetProvider);
      final grid = c.read(familyGridProvider);
      return {
        'review': [
          for (final section in c.read(deliveryReviewProvider))
            [
              section.edition,
              section.date,
              [
                for (final row in [..._rows(section), ...section.notBought])
                  (row.gift, row.selected, row.editable),
              ],
            ],
        ],
        'people': {
          for (final person in ['nora', 'leo', 'aritz', 'former', 'archived'])
            person: [
              c.read(personListsProvider(person)).active,
              c.read(personListsProvider(person)).pendingBefore,
              c.read(personListsProvider(person)).delivered,
              c.read(personListsProvider(person)).oldIdeas,
              c
                  .read(personHistoryProvider(person))
                  .map(
                    (year, entries) => MapEntry(year, [
                      for (final entry in entries)
                        [entry.edition, entry.date, entry.gifts],
                    ]),
                  ),
              c.read(personGiftCountsProvider(person)),
              c.read(personCompletionProvider(person)),
              c.read(boardPersonCountProvider(person)).total,
              grid.cell(person, 'us').giftCount,
            ],
        },
        'years': {
          for (final occasion in [
            'tio',
            'christmas',
            'kings',
            'birthday',
            'once',
            'archived',
          ])
            occasion: c.read(occasionYearsProvider(occasion)),
        },
        'editions': {
          for (final key in <EditionKey>[
            _tio,
            _christmas,
            _kings,
            _birthday,
            _once,
            _without,
            (occasionId: 'christmas', year: 2024),
          ])
            key: [
              c.read(editionGiftsProvider(key)),
              c.read(editionTotalsProvider(key)),
            ],
        },
        'budget': [
          budget.total,
          budget.byRecipient,
          budget.allGiftsByRecipient,
          budget.byOccasion,
        ],
        'reparto': c.read(repartoFamilyViewProvider(null)).gifts,
        'filteredGrid': c
            .read(familyGridForOccasionProvider('tio'))
            .cell('nora', 'us')
            .giftCount,
        'duplicates': [
          for (final pair in c.read(duplicatesProvider))
            (pair.first, pair.second),
        ],
        'lanes': c.read(boardLanesProvider(null)),
        'board': [
          c.read(boardCountProvider).total,
          c.read(boardCountProvider).bought,
        ],
        'search': c.read(giftSearchProvider('sorpresa')),
      };
    }

    final a = _fixture(visible, blocked: {'aritz'});
    final b = _fixture(
      withHidden,
      blocked: {'aritz'},
      rows: [
        _row([_plan('hidden-plan', 'nora', person: 'aritz')]),
        _row([_plan('own-plan', 'nora', person: 'leo')]),
      ],
    );
    expect(snapshot(b.container), equals(snapshot(a.container)));
  });
}
