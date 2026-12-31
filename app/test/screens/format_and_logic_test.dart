import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:regalos/core/format/dates.dart';
import 'package:regalos/core/format/money.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/family/application/gift_logic.dart';

Gift gift(
  String id, {
  String title = 'Bloques',
  String recipient = 'aritz',
  String? giver,
  String? occasion,
  GiftStatus status = GiftStatus.idea,
}) => Gift(
  id: id,
  recipientId: recipient,
  title: title,
  giverId: giver,
  occasionId: occasion,
  status: status,
  rawStatus: status.name,
  surprise: false,
  year: 2026,
);

Occasion occasion(
  String id,
  int month,
  int day, {
  bool recurring = true,
  int? year,
}) => Occasion(
  id: id,
  kind: OccasionKind.custom,
  rawKind: 'custom',
  name: id,
  month: month,
  day: day,
  year: year,
  recurring: recurring,
  archived: false,
);

void main() {
  setUpAll(() => initializeDateFormatting());

  group('importes', () {
    test('se leen con coma, con punto, con el euro y con millares', () {
      expect(parseCents('12'), 1200);
      expect(parseCents('12,5'), 1250);
      expect(parseCents('12,50'), 1250);
      expect(parseCents('12.50'), 1250);
      expect(parseCents('€ 12'), 1200);
      expect(parseCents(' 49,99 € '), 4999);
      expect(parseCents('1.250,00 €'), 125000);
      expect(parseCents('1,250.00', locale: 'es'), 125000);
      expect(parseCents('1.234,56'), 123456);
      expect(parseCents('1,234.56'), 123456);
      expect(parseCents('1.234'), 123400);
      expect(parseCents('0,05'), 5);
      expect(parseCents(',5'), 50);
      expect(parseCents('12,345'), 1234500);
    });

    test('los tres espacios de millares separan grupos completos', () {
      for (final space in [' ', '\u00a0', '\u202f']) {
        expect(parseCents('12${space}345,67 €', locale: 'es'), 1234567);
        expect(parseCents('€ 12${space}345.67', locale: 'en'), 1234567);
        expect(parseCents('1${space}234${space}567', locale: 'ca'), 123456700);
        expect(parseCents('12${space}345,'), 1234500);
        expect(parseCents('1${space}23,45'), isNull);
        expect(parseCents('12${space}50'), isNull);
      }
    });

    test('coma y punto valen de decimal, también al final', () {
      expect(parseCents('12,'), 1200);
      expect(parseCents('12.'), 1200);
      expect(parseCents('7.5'), 750);
      expect(parseCents('7,5'), 750);
      expect(parseCents('0.99'), 99);
      expect(parseCents('1.234,', locale: 'es'), 123400);
      expect(parseCents('1.234,', locale: 'ca'), 123400);
      expect(parseCents('1,234.', locale: 'en'), 123400);
      expect(parseCents('1.234.', locale: 'es'), isNull);
    });

    test('con el idioma, un solo separador con tres cifras es un millar solo '
        'si es el de millares', () {
      // es y ca: el punto agrupa y la coma separa decimales.
      expect(parseCents('1.234', locale: 'es'), 123400);
      expect(parseCents('1,234', locale: 'es'), isNull);
      expect(parseCents('12,5', locale: 'es'), 1250);
      expect(parseCents('12.5', locale: 'es'), 1250);
      expect(parseCents('1.234,56', locale: 'ca'), 123456);
      // en: al revés.
      expect(parseCents('1,234', locale: 'en'), 123400);
      expect(parseCents('1.234', locale: 'en'), isNull);
      expect(parseCents('12,5', locale: 'en'), 1250);
      expect(parseCents('12.5', locale: 'en'), 1250);
      // Varios grupos no son ambiguos.
      expect(parseCents('1.234.567', locale: 'es'), 123456700);
    });

    test('lo que no es un importe da null', () {
      for (final bad in [
        '',
        'abc',
        '-3',
        '1,2,3',
        '12,345,6',
        '12 euros',
        '12 € 50 €',
        '€12€',
        '12€50',
        '1  234,56',
        '1234 567,89',
        '1 234,5 6',
        '1\t234,56',
        '1 .250,00',
        '.',
        ',',
      ]) {
        expect(parseCents(bad), isNull, reason: bad);
      }
      expect(parseCents('99999999999'), isNull);
      expect(parseCents('4611686018427387904,'), isNull);
    });

    test('se escriben sin decimales si son redondos', () {
      expect(formatCents(3100, 'es'), '31 €');
      expect(formatCents(7294, 'es'), '72,94 €');
      expect(formatCents(7294, 'en'), '€72.94');
      expect(formatCents(0, 'es'), '0 €');
    });
  });

  group('fechas', () {
    test('día y mes en corto y en largo', () {
      expect(shortDayMonth(12, 24, 'es'), '24 dic');
      expect(longDayMonth(1, 6, 'es'), '6 de enero');
      expect(longDayMonth(2, 29, 'es'), '29 de febrero');
    });

    test('la edad espera al cumpleaños', () {
      const nora = Recipient(
        id: 'n',
        name: 'Nora',
        colorIndex: 0,
        birthMonth: 6,
        birthDay: 12,
        birthYear: 2022,
        archived: false,
      );
      expect(ageOf(nora, DateTime(2026, 6, 11)), 3);
      expect(ageOf(nora, DateTime(2026, 6, 12)), 4);
      expect(ageOf(nora, DateTime(2026, 11, 9)), 4);
      const sin = Recipient(id: 's', name: 'S', colorIndex: 0, archived: false);
      expect(ageOf(sin, DateTime(2026, 6, 12)), isNull);
    });
  });

  group('filtros de regalos', () {
    final idea = gift('1');
    final decided = gift(
      '2',
      status: GiftStatus.decided,
      giver: 'us',
      occasion: 'kings',
    );
    final bought = gift('3', status: GiftStatus.bought, giver: 'us');
    final arrived = gift('4', status: GiftStatus.arrived, occasion: 'kings');
    final all = [idea, decided, bought, arrived];

    List<String> ids(GiftFilter f) => [
      for (final g in all)
        if (f.matches(g)) g.id,
    ];

    test('sin filtros pasan todos', () {
      expect(ids(const GiftFilter()), ['1', '2', '3', '4']);
      expect(const GiftFilter().isActive, isFalse);
    });

    test('falta comprar es lo decidido, no las ideas; falta envolver, lo que '
        'llegó', () {
      expect(ids(const GiftFilter(needsBuy: true)), ['2']);
      expect(ids(const GiftFilter(needsWrap: true)), ['4']);
      expect(ids(const GiftFilter(needsBuy: true, needsWrap: true)), isEmpty);
    });

    test('por ocasión, por quien regala y sin asignar', () {
      expect(ids(const GiftFilter(occasionId: 'kings')), ['2', '4']);
      expect(ids(const GiftFilter(occasionId: GiftFilter.kNoOccasion)), [
        '1',
        '3',
      ]);
      expect(ids(const GiftFilter(giverId: 'us')), ['2', '3']);
      expect(ids(const GiftFilter(giverId: kUnassignedGiver)), ['1', '4']);
      expect(ids(const GiftFilter(status: GiftStatus.bought)), ['3']);
      expect(ids(const GiftFilter(occasionId: 'kings', giverId: 'us')), ['2']);
    });

    test('copyWith pone y quita filtros, y los cuenta', () {
      var f = const GiftFilter().copyWith(occasionId: 'a', needsBuy: true);
      expect(f.count, 2);
      f = f.copyWith(clearOccasion: true);
      expect(f.occasionId, isNull);
      expect(f.count, 1);
    });

    const unassigned = GiftFilter(
      occasionId: GiftFilter.kNoOccasion,
      giverId: kUnassignedGiver,
    );
    final filters = <GiftFilter Function(GiftFilter)>[
      (f) => f.copyWith(needsBuy: true),
      (f) => f.copyWith(needsWrap: true),
      (f) => f.copyWith(status: GiftStatus.bought),
    ];
    final clear = <GiftFilter Function(GiftFilter)>[
      (f) => f.copyWith(needsBuy: false),
      (f) => f.copyWith(needsWrap: false),
      (f) => f.copyWith(clearStatus: true),
    ];

    for (var from = 0; from < filters.length; from++) {
      for (var to = 0; to < filters.length; to++) {
        if (from == to) continue;
        test('copyWith sustituye el filtro $from por $to', () {
          final f = filters[to](filters[from](unassigned));
          expect(
            (f.needsBuy, f.needsWrap, f.status),
            (to == 0, to == 1, to == 2 ? GiftStatus.bought : null),
          );
          expect(f.count, 3);
          expect(f.occasionId, GiftFilter.kNoOccasion);
          expect(f.giverId, kUnassignedGiver);
          expect(clear[from](f).count, 3);
          expect(clear[to](f).count, 2);
        });
      }
    }
  });

  test('el total de un grupo cuenta cada regalo una sola vez', () {
    Gift gift(
      String id, {
      int? planned,
      int? actual,
      required GiftStatus status,
    }) => Gift(
      id: id,
      recipientId: 'nora',
      title: 'Libro',
      status: status,
      rawStatus: status.name,
      plannedCents: planned,
      actualCents: actual,
      surprise: false,
      year: 2026,
    );
    final totals = totalsOf([
      gift('1', planned: 4000, actual: 3500, status: GiftStatus.decided),
      gift('2', planned: 3000, status: GiftStatus.bought),
      gift('3', planned: 2500, status: GiftStatus.idea),
      gift('4', planned: 500, actual: 0, status: GiftStatus.idea),
      gift('5', actual: 2000, status: GiftStatus.idea),
      gift('6', status: GiftStatus.idea),
    ]);
    expect(
      totals,
      const BudgetTotals(
        plannedCents: 12000,
        spentCents: 8500,
        pendingCents: 2500,
        expectedCents: 11000,
        boughtCents: 3000,
      ),
    );
  });

  group('duplicados al guardar', () {
    const aritz = Recipient(
      id: 'aritz',
      name: 'Aritz',
      colorIndex: 0,
      archived: false,
    );
    const nora = Recipient(
      id: 'nora',
      name: 'Nora',
      colorIndex: 1,
      archived: false,
    );
    FamilyView view(List<Gift> gifts) => FamilyView(
      recipients: const [aritz, nora],
      givers: const [],
      occasions: const [],
      gifts: gifts,
    );

    test('encuentra un regalo casi igual de la misma persona', () {
      final v = view([gift('a', title: 'Puzle de 48 piezas')]);
      final pairs = duplicatesOf(v, gift('b', title: 'puzle 48 piezas'));
      expect(pairs, hasLength(1));
    });

    test('no cuenta a otras personas, ni a sí mismo, ni lo distinto', () {
      final v = view([
        gift('a', title: 'Puzle de 48 piezas', recipient: 'nora'),
        gift('b', title: 'Patinete'),
      ]);
      expect(duplicatesOf(v, gift('c', title: 'Puzle de 48 piezas')), isEmpty);
      expect(duplicatesOf(v, gift('b', title: 'Patinete')), isEmpty);
      expect(duplicatesOf(v, gift('d', title: 'Libro de cuentos')), isEmpty);
    });

    test(
      'un regalo que ya está y se edita no se compara con su versión vieja',
      () {
        final v = view([gift('a', title: 'Puzle de 48 piezas')]);
        expect(
          duplicatesOf(v, gift('a', title: 'Puzle de 48 piezas XL')),
          isEmpty,
        );
      },
    );
  });

  group('ocasiones por fecha', () {
    final now = DateTime(2026, 11, 9);

    test('van por la próxima fecha y las pasadas al final', () {
      final ordered = occasionsByNextDate([
        occasion('reyes', 1, 6),
        occasion('tio', 12, 24),
        occasion('comunion', 5, 20, recurring: false, year: 2026),
        occasion('cumple', 11, 9),
      ], now);
      expect(
        [for (final o in ordered) o.id],
        ['cumple', 'tio', 'reyes', 'comunion'],
      );
    });

    test('los días que faltan', () {
      expect(daysUntil(occasion('reyes', 1, 6), now), 58);
      expect(daysUntil(occasion('hoy', 11, 9), now), 0);
      expect(
        daysUntil(occasion('pasada', 3, 1, recurring: false, year: 2026), now),
        isNull,
      );
    });
  });

  test('los totales suman lo previsto y lo gastado', () {
    final totals = totalsOf([
      Gift(
        id: 'a',
        recipientId: 'p',
        title: 'A',
        status: GiftStatus.bought,
        rawStatus: 'bought',
        plannedCents: 1000,
        actualCents: 900,
        surprise: false,
        year: 2026,
      ),
      gift('b'),
    ]);
    expect(totals.plannedCents, 1000);
    expect(totals.spentCents, 900);
  });
}
