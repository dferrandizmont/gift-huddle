import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/family/application/deliveries.dart';

import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';
import 'delivery_fakes.dart';

Future<void> openAritz(WidgetTester tester, FakePhone phone) async {
  await seedSample(tester, phone);
  await pumpRegalos(tester, phone);
  await tapText(tester, 'Aritz');
}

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
  setUp(() => service.carried.clear());

  final noted = DateTime(2025, 11, 2);
  final lists = EditionLists(
    active: [fakeGift('a1', 'Cocinita de madera', year: 2026)],
    pendingBefore: [fakeGift('p1', 'Pijama de astronautas', noted: noted)],
    delivered: [
      fakeGift('e1', 'Puzle de 48 piezas', status: GiftStatus.delivered),
    ],
    oldIdeas: [
      fakeGift('i1', 'Patinete', status: GiftStatus.idea, noted: noted),
    ],
  );
  final history = <int, List<HistoryEntry>>{
    2025: [
      (
        edition: (occasionId: 'seed-tio', year: 2025),
        occasion: kTio,
        date: DateTime(2025, 12, 24),
        gifts: [
          fakeGift(
            'h1',
            'Tren de madera',
            status: GiftStatus.delivered,
            planned: 3100,
          ),
          fakeGift('h2', 'Libro de cuentos', status: GiftStatus.delivered),
        ],
      ),
    ],
  };

  final overrides = deliveryOverrides(
    service: service,
    lists: (person) => person == 'aritz' ? lists : const EditionLists(),
    history: (person) => person == 'aritz' ? history : const {},
  );

  screenTest('pendientes de antes, ideas del año pasado y entregados', (
    tester,
    phone,
  ) async {
    await openAritz(tester, phone);
    expect(find.text('Cocinita de madera'), findsOneWidget);
    await reach(tester, find.text('Pendientes de 2025'));
    await reach(tester, key('old-ideas-all'));
    expect(find.text('Pasar todas a 2026'), findsOneWidget);
    await reach(tester, key('fold-delivered'));
    expect(find.text('Puzle de 48 piezas'), findsNothing);
    await tester.tap(key('fold-delivered'));
    await settle(tester);
    await reach(tester, find.text('Puzle de 48 piezas'));

    await tester.scrollUntilVisible(
      key('old-idea-i1'),
      -100,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(key('old-idea-i1'));
    await settle(tester);
    expect(service.carried, [
      {'i1'},
    ]);
    expect(find.text('1 idea movida'), findsOneWidget);
  }, overrides: overrides);

  screenTest('el historial por año', (tester, phone) async {
    await openAritz(tester, phone);
    await tester.tap(key('mode-history'));
    await settle(tester);
    expect(find.text('2025 · Recibió 2 regalos'), findsOneWidget);
    expect(find.text('Libro de cuentos'), findsOneWidget);
    expect(find.text('Tren de madera'), findsOneWidget);
    expect(find.text('Cocinita de madera'), findsNothing);
    expect(find.text('Filtros'), findsNothing);
    await tapText(tester, '1 regalo sigue pendiente');
    expect(find.text('Cocinita de madera'), findsOneWidget);
  }, overrides: overrides);

  screenTest('sin historial no sale el selector', (tester, phone) async {
    await openAritz(tester, phone);
    expect(key('mode-history'), findsNothing);
  }, overrides: deliveryOverrides(lists: (_) => lists));

  for (final size in [
    const Size(390, 844),
    // Justo donde la cabecera todavía queda fija con el selector.
    const Size(390, 830),
    const Size(360, 720),
  ]) {
    screenTest(
      '${size.width.toInt()}x${size.height.toInt()} con la letra al 200 % '
      'no se desborda',
      (tester, phone) async {
        await openAritz(tester, phone);
        expect(tester.takeException(), isNull);
        for (var i = 0; i < 5; i++) {
          await tester.drag(
            find.byType(Scrollable).last,
            const Offset(0, -500),
          );
          await settle(tester);
          expect(tester.takeException(), isNull);
        }
      },
      size: size,
      textScale: 2,
      brightness: Brightness.dark,
      overrides: overrides,
    );
  }
}
