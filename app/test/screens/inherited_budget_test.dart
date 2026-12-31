// Un límite puesto para una celebración anterior sigue valiendo en la nueva,
// pero se dice de qué año viene; el cálculo no cambia.
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/features/family/application/edition_providers.dart';

import '../helpers/screens.dart';

void main() {
  screenTest(
    'el presupuesto puesto el año pasado lo dice en Presupuesto y en la '
    'celebración, y deja de decirlo al cambiarlo',
    (tester, phone) async {
      await withClock(Clock.fixed(DateTime(2025, 11, 10, 10)), () async {
        await seedSample(tester, phone);
        await setBudgets(tester, phone, const {'seed-santa': 30000});
      });
      await setBudgets(tester, phone, const {'seed-kings': 20000});
      await pumpRegalos(tester, phone);
      phone.container.read(routerProvider).go('/occasions/budget');
      await settle(tester);

      // Navidad arrastra la cifra de 2025; Reyes la tiene puesta para 2027.
      const note = 'El límite es el de la celebración anterior';
      expect(find.text(note), findsOneWidget);
      // Va tras lo que queda, nunca entre el límite y «Disponible».
      expect(
        tester.getTopLeft(find.text(note)).dy,
        greaterThan(
          tester.getTopLeft(find.textContaining('Disponible 300')).dy,
        ),
      );
      expect(
        phone.container
            .read(editionTotalsProvider((occasionId: 'seed-santa', year: 2026)))
            .budgetCents,
        30000,
      );
      expect(
        find.bySemanticsLabel(RegExp('^Navidad 2026, .*Disponible.*, $note\$')),
        findsOneWidget,
      );

      phone.container.read(routerProvider).go('/occasions/seed-santa');
      await settle(tester);
      expect(find.text(note), findsOneWidget);
      expect(
        tester.getTopLeft(find.text(note)).dy,
        greaterThan(tester.getTopLeft(find.textContaining('Disponible')).dy),
      );

      await tester.tap(find.text('Cambiar presupuesto'));
      await settle(tester);
      expect(find.text('Presupuesto de Navidad 2026'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey<String>('budget-sheet-field')),
        '250',
      );
      await tester.tap(find.text('Guardar'));
      await settle(tester);
      expect(find.text(note), findsNothing);
    },
    size: const Size(390, 2200),
  );
}
