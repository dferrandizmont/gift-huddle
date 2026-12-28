import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/family/application/deliveries.dart';

import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';
import 'delivery_fakes.dart';

Future<void> openTio(WidgetTester tester, FakePhone phone) async {
  await seedSample(tester, phone);
  await pumpRegalos(tester, phone);
  await tapText(tester, 'Ocasiones');
  await tapText(tester, 'Tió');
}

/// Desplaza la página hasta [finder] y lo pulsa.
Future<void> reach(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    200,
    scrollable: find.byType(Scrollable).last,
  );
  await settle(tester);
}

Finder key(String value) => find.byKey(ValueKey<String>(value));

void main() {
  setUpAll(loadInter);
  final service = FakeDeliveries();
  setUp(() => service.budgets.clear());

  final last = [
    fakeGift('p1', 'Pijama de astronautas', noted: DateTime(2025, 11, 2)),
    fakeGift(
      'p2',
      'Tren de madera',
      status: GiftStatus.wrapped,
      noted: DateTime(2025, 11, 2),
    ),
    fakeGift('p3', 'Patinete', status: GiftStatus.idea),
    fakeGift('p4', 'Libro de cuentos', status: GiftStatus.delivered),
  ];
  final now = [
    fakeGift('n1', 'Cocinita de madera', year: 2026),
    fakeGift('n2', 'Puzle de 48 piezas', status: GiftStatus.delivered),
  ];

  final overrides = deliveryOverrides(
    service: service,
    review: () => [tioSection()],
    years: (id) => id == 'seed-tio' ? [2026, 2025] : const [],
    editionGifts: (edition) => edition.occasionId != 'seed-tio'
        ? const []
        : (edition.year == 2025 ? last : now),
    lists: (person) => person == 'aritz'
        ? EditionLists(pendingBefore: [last.first])
        : const EditionLists(),
    totals: (edition) =>
        const BudgetTotals(budgetCents: 20000, spentCents: 5000),
  );

  screenTest('la celebración de ahora: pendientes de antes y entregados', (
    tester,
    phone,
  ) async {
    await openTio(tester, phone);
    expect(key('edition-year-2026'), findsOneWidget);
    expect(key('edition-year-2025'), findsOneWidget);
    expect(find.textContaining('Gastado 50'), findsOneWidget);
    expect(key('occasion-menu'), findsOneWidget);

    await reach(tester, key('fold-delivered'));
    expect(find.text('Puzle de 48 piezas'), findsNothing);
    await tester.tap(key('fold-delivered'));
    await settle(tester);
    expect(find.text('Puzle de 48 piezas'), findsOneWidget);
    await reach(tester, find.text('Pendientes de 2025'));
    expect(find.text('Pijama de astronautas'), findsOneWidget);
  }, overrides: overrides);

  screenTest('el presupuesto se guarda en la celebración que se mira', (
    tester,
    phone,
  ) async {
    await openTio(tester, phone);
    await tapText(tester, 'Cambiar presupuesto');
    await tester.enterText(key('budget-sheet-field'), '300');
    await tapText(tester, 'Guardar');
    expect(service.budgets, [((occasionId: 'seed-tio', year: 2026), 30000)]);
  }, overrides: overrides);

  screenTest('una ya pasada: por llegar, por entregar y lo demás plegado', (
    tester,
    phone,
  ) async {
    await openTio(tester, phone);
    await tester.tap(key('edition-year-2025'));
    await settle(tester);
    expect(find.text('24 de diciembre de 2025'), findsOneWidget);
    expect(key('occasion-review'), findsOneWidget);
    // Un regalo nuevo sería para la que viene: aquí no se apunta.
    expect(find.byType(FloatingActionButton), findsNothing);
    await reach(tester, find.text('Por llegar'));
    await reach(tester, find.text('Por entregar'));
    await reach(tester, key('fold-not-bought'));
    expect(find.text('Patinete'), findsNothing);
    await reach(tester, find.text('Han recibido'));
    expect(key('received-aritz'), findsOneWidget);
  }, overrides: overrides);

  screenTest(
    'con la letra al 200 % y en oscuro no se desborda',
    (tester, phone) async {
      await openTio(tester, phone);
      expect(tester.takeException(), isNull);
      await reach(tester, key('edition-year-2025'));
      await tester.tap(key('edition-year-2025'));
      await settle(tester);
      for (var i = 0; i < 4; i++) {
        await tester.drag(find.byType(Scrollable).last, const Offset(0, -500));
        await settle(tester);
        expect(tester.takeException(), isNull);
      }
    },
    textScale: 2,
    brightness: Brightness.dark,
    overrides: overrides,
  );
}
