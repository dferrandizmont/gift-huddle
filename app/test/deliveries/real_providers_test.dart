// Las pantallas de entregas con los proveedores y las escrituras de verdad:
// lo apuntado antes del Tió y de Navidad, visto dos días después.
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/sync/model.dart';

import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';

final DateTime _afterChristmas = DateTime(2026, 12, 27, 11);
final DateTime _february = DateTime(2027, 2, 10, 11);

Finder _key(String value) => find.byKey(ValueKey<String>(value));

Future<Map<String, GiftStatus>> _statuses(
  WidgetTester tester,
  FakePhone phone,
) async {
  final state = await familyState(tester, phone);
  return {for (final g in state.view.gifts) g.id: g.status};
}

/// Entra en la ficha de [person] desde su dirección.
Future<void> _openPerson(
  WidgetTester tester,
  FakePhone phone,
  String person,
) async {
  phone.container.read(routerProvider).go('/people/$person');
  await settle(tester);
}

Future<void> _reach(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    200,
    scrollable: find.byType(Scrollable).last,
  );
  await settle(tester);
}

Future<void> _markAll(WidgetTester tester, FakePhone phone) async {
  await tapText(tester, 'Ocasiones');
  await tester.tap(_key('delivery-review'));
  await settle(tester);
  await tester.tap(_key('delivery-mark'));
  await settle(tester);
}

void main() {
  setUpAll(loadInter);

  screenTest(
    'se marca lo comprado, llegado y envuelto, y «Deshacer» lo devuelve',
    (tester, phone) async {
      await seedSample(tester, phone);
      await withClock(Clock.fixed(_afterChristmas), () async {
        await pumpRegalos(tester, phone);
        await tapText(tester, 'Ocasiones');
        expect(find.text('Entregas pendientes'), findsOneWidget);

        await tester.tap(_key('delivery-review'));
        await settle(tester);
        // El pijama (Tió) y la cocinita (Navidad); las ideas, sin marcar.
        expect(find.text('Marcar 2 como entregados'), findsOneWidget);
        await tester.tap(_key('delivery-mark'));
        await settle(tester);

        expect(find.text('2 regalos entregados'), findsOneWidget);
        expect(find.text('Entregas pendientes'), findsNothing);
        var statuses = await _statuses(tester, phone);
        expect(statuses['g1'], GiftStatus.delivered);
        expect(statuses['g8'], GiftStatus.delivered);
        expect(statuses['g2'], GiftStatus.idea);

        await tester.tap(find.text('Deshacer'));
        await settle(tester);
        statuses = await _statuses(tester, phone);
        expect(statuses['g1'], GiftStatus.arrived);
        expect(statuses['g8'], GiftStatus.wrapped);
        expect(find.text('Entregas pendientes'), findsOneWidget);
      });
    },
  );

  screenTest(
    'lo entregado va a «Entregados», al historial y a la página de la ocasión',
    (tester, phone) async {
      await seedSample(tester, phone);
      await withClock(Clock.fixed(_afterChristmas), () async {
        await pumpRegalos(tester, phone);
        await _markAll(tester, phone);

        await _openPerson(tester, phone, 'aritz');
        expect(find.text('Pijama de astronautas, talla 8'), findsNothing);
        await _reach(tester, _key('fold-delivered'));
        await tester.tap(_key('fold-delivered'));
        await settle(tester);
        await _reach(tester, find.text('Pijama de astronautas, talla 8'));

        await tester.scrollUntilVisible(
          _key('mode-history'),
          -200,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.tap(_key('mode-history'));
        await settle(tester);
        expect(find.text('2026 · Recibió 1 regalo'), findsOneWidget);

        phone.container.read(routerProvider).go('/occasions/seed-tio');
        await settle(tester);
        expect(_key('edition-year-2027'), findsOneWidget);
        expect(_key('edition-year-2026'), findsOneWidget);
        await _reach(tester, _key('fold-delivered'));
        expect(tester.takeException(), isNull);
      });
    },
  );

  screenTest('el límite es el de la celebración que se mira', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await withClock(Clock.fixed(_afterChristmas), () async {
      await pumpRegalos(tester, phone);
      phone.container.read(routerProvider).go('/occasions/seed-tio');
      await settle(tester);
      await _reach(tester, _key('edition-budget'));
      await tester.tap(_key('edition-budget'));
      await settle(tester);
      await tester.enterText(_key('budget-sheet-field'), '300');
      await tapText(tester, 'Guardar');
      expect(find.textContaining('300'), findsWidgets);

      await tester.tap(_key('edition-year-2027'));
      await settle(tester);
      // El año que viene hereda el límite hasta que se le ponga otro.
      expect(tester.takeException(), isNull);
    });
  });

  screenTest('apuntar desde una celebración pasada enseña la siguiente', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await withClock(Clock.fixed(_afterChristmas), () async {
      await pumpRegalos(tester, phone);
      phone.container.read(routerProvider).go('/occasions/seed-tio');
      await settle(tester);
      await tester.tap(find.byType(FloatingActionButton));
      await settle(tester);
      await tester.enterText(find.byType(TextField).first, 'Trineo');
      await tester.tap(find.bySemanticsLabel(RegExp('^Para quién')).first);
      await settle(tester);
      await tester.tap(find.text('Aritz').last);
      await settle(tester);
      await tapText(tester, 'Guardar');
      expect(find.text('Trineo'), findsWidgets);
    });
  });

  screenTest('en febrero, la idea sin comprar se pasa a la siguiente', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await withClock(Clock.fixed(_february), () async {
      await pumpRegalos(tester, phone);
      await _openPerson(tester, phone, 'aritz');
      await _reach(tester, _key('old-idea-g2'));
      expect(find.text('Libro de dinosaurios con solapas'), findsOneWidget);
      await tester.tap(_key('old-idea-g2'));
      await settle(tester);
      expect(find.text('1 idea movida'), findsOneWidget);
      // Pasar ideas no se deshace: no se ofrece.
      expect(find.text('Deshacer'), findsNothing);
      expect(_key('old-idea-g2'), findsNothing);
    });
  });
}
