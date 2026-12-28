import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/gifts/presentation/add_gift_button.dart';

import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';

Future<void> _choose(WidgetTester tester, String label, String name) async {
  await tester.tap(find.bySemanticsLabel(RegExp('^$label(,|\n|\$)')).first);
  await settle(tester);
  await tester.tap(find.text(name).last);
  await settle(tester);
}

Finder _occasion(String name) =>
    find.bySemanticsLabel(RegExp('^Ocasión, $name'));

Future<void> _open(WidgetTester tester, FakePhone phone) async {
  await seedSample(tester, phone);
  await pumpRegalos(tester, phone);
  await tapText(tester, 'Ocasiones');
}

void main() {
  screenTest(
    'un regalo apuntado desde la lista de Ocasiones propone la que antes '
    'viene y se cuenta en su fila',
    (tester, phone) async {
      await _open(tester, phone);
      final tio = find.bySemanticsLabel(RegExp(r'^Tió\. .*2 regalos'));
      expect(tio, findsOneWidget);

      await tester.tap(find.byType(AddGiftButton));
      await settle(tester);
      expect(_occasion('Tió'), findsOneWidget);
      await _choose(tester, 'Para quién', 'Aritz');
      await tester.enterText(
        find.widgetWithText(TextField, 'Regalo'),
        'Peonza',
      );
      await tapText(tester, 'Guardar');

      expect(
        find.bySemanticsLabel(RegExp(r'^Tió\. .*3 regalos')),
        findsOneWidget,
      );
    },
    size: const Size(390, 1500),
  );

  screenTest(
    'la propuesta no se queda puesta para quien no la celebra, y lo que se '
    'elige a mano no se toca',
    (tester, phone) async {
      await seedSample(tester, phone);
      await driveAsync(
        tester,
        () =>
            familyOf(phone)
                .setRecipientSkipOccasion('aritz', 'seed-tio', skip: true),
      );
      await pumpRegalos(tester, phone);
      await tapText(tester, 'Ocasiones');
      await tester.tap(find.byType(AddGiftButton));
      await settle(tester);

      await _choose(tester, 'Para quién', 'Aritz');
      expect(_occasion('Sin ocasión'), findsOneWidget);
      await _choose(tester, 'Para quién', 'Nora');
      expect(_occasion('Tió'), findsOneWidget);

      await _choose(tester, 'Ocasión', 'Reyes 2027');
      await _choose(tester, 'Para quién', 'Leo');
      expect(_occasion('Reyes'), findsOneWidget);
    },
    size: const Size(390, 1500),
  );
}
