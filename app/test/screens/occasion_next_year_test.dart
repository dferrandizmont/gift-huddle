import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/family/application/family_providers.dart';

import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';

/// Cuatro días después del Tió: la página enseñaría aún el de este año.
final DateTime _after = DateTime(2026, 12, 28, 10);

Finder _year(int year) => find.byKey(ValueKey<String>('edition-year-$year'));

/// El año que dice la fecha de la cabecera: solo va con año si no es este.
Finder _date2027 = find.text('24 de diciembre de 2027');

Future<void> _open(WidgetTester tester, FakePhone phone) async {
  await seedSample(tester, phone);
  await pumpRegalos(tester, phone);
}

void main() {
  setUpAll(loadInter);

  screenTest('la fila «Tió 2027» abre la página en 2027, también la segunda '
      'vez', (tester, phone) async {
    await withClock(Clock.fixed(_after), () async {
      await _open(tester, phone);
      await tapText(tester, 'Ocasiones');
      await tapText(tester, 'Tió 2027');
      expect(_date2027, findsOneWidget);
      expect(_year(2026), findsOneWidget);
      expect(_year(2027), findsOneWidget);

      // El año recién pasado sigue a un toque.
      await tester.tap(_year(2026));
      await settle(tester);
      expect(_date2027, findsNothing);

      await tapLabel(tester, 'Volver a Ocasiones');
      await settle(tester);
      await tapText(tester, 'Tió 2027');
      expect(_date2027, findsOneWidget);
    });
  });

  screenTest('la cuenta atrás de Personas también abre la que cuenta', (
    tester,
    phone,
  ) async {
    await withClock(Clock.fixed(_after), () async {
      await seedSample(tester, phone);
      // Solo queda el Tió: su tarjeta es la que se ve.
      final occasions = phone.container.read(occasionsProvider);
      await driveAsync(tester, () async {
        for (final o in occasions) {
          if (o.id != 'seed-tio') await familyOf(phone).archiveOccasion(o.id);
        }
      });
      await pumpRegalos(tester, phone);
      await tapLabel(tester, RegExp(r'días\. Tió\.'));
      expect(_date2027, findsOneWidget);
    });
  });

  screenTest('con dos paneles, tocar otra vez la fila elegida vuelve a 2027', (
    tester,
    phone,
  ) async {
    await withClock(Clock.fixed(_after), () async {
      await _open(tester, phone);
      await tapText(tester, 'Ocasiones');
      await tapText(tester, 'Tió 2027');
      expect(_date2027, findsOneWidget);
      await tester.tap(_year(2026));
      await settle(tester);
      expect(_date2027, findsNothing);

      await tapText(tester, 'Tió 2027');
      expect(_date2027, findsOneWidget);
    });
  }, size: const Size(1280, 800));
}
