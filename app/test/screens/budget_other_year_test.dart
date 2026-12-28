// Lo gastado para la celebración del año que viene no es gasto «fuera de las
// ocasiones con presupuesto»: se dice por su nombre.
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/sync/model.dart';

import '../helpers/screens.dart';

void main() {
  screenTest('lo del año que viene no sale como fuera de las ocasiones con '
      'presupuesto', (tester, phone) async {
    await seedSample(tester, phone);
    await setBudgets(tester, phone, const {
      'seed-tio': 20000,
      'seed-santa': 20000,
      'seed-kings': 20000,
    });
    await withClock(Clock.fixed(DateTime(2026, 12, 28, 10)), () async {
      await driveAsync(
        tester,
        () => familyOf(phone).upsertGift(
          const Gift(
            id: 's27',
            recipientId: 'nora',
            title: 'Peonza',
            giverId: 'us',
            occasionId: 'seed-santa',
            status: GiftStatus.bought,
            rawStatus: 'bought',
            actualCents: 4500,
            surprise: false,
            year: 2026,
          ),
        ),
      );
      await pumpRegalos(tester, phone);
      phone.container.read(routerProvider).go('/occasions/budget');
      await settle(tester);

      expect(
        find.text(eur('Gastado en celebraciones de otro año: 45 €.')),
        findsOneWidget,
      );
      expect(
        find.textContaining('fuera de las ocasiones con presupuesto'),
        findsNothing,
      );
    });
  }, size: const Size(390, 2200));
}
