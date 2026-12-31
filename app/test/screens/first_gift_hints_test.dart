// El primer regalo de una persona: la próxima ocasión y «Nosotros» se sugieren
// sin elegirse solos, y un importe sin quien regala dice que no cuenta.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/screens.dart';

const _occasion = ValueKey<String>('suggest-occasion');
const _giver = ValueKey<String>('suggest-giver');
const _uncounted = 'Este importe todavía no cuenta en el gasto de casa.';

Future<void> _openFor(WidgetTester tester, String name) async {
  await tester.tap(find.widgetWithText(FloatingActionButton, 'Añadir regalo'));
  await settle(tester);
  await tester.tap(
    find.bySemanticsLabel(RegExp('^Para quién(,|\n|\$)')).first,
  );
  await settle(tester);
  await tester.tap(find.text(name).last);
  await settle(tester);
}

Future<void> _tapKey(WidgetTester tester, Key key) async {
  await tester.ensureVisible(find.byKey(key));
  await settle(tester);
  await tester.tap(find.byKey(key));
  await settle(tester);
}

void main() {
  screenTest(
    'primer regalo: nada viene elegido, se sugiere la próxima ocasión y '
    '«Nosotros», y el aviso del importe dura hasta que alguien lo regala',
    (tester, phone) async {
      await seedSample(tester, phone, extraPeople: 1);
      await pumpRegalos(tester, phone);
      await _openFor(tester, 'Extra 1');

      expect(find.text('Sin ocasión'), findsOneWidget);
      expect(find.text('Sin asignar'), findsOneWidget);
      expect(
        find.descendant(of: find.byKey(_occasion), matching: find.text('Tió')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(_giver),
          matching: find.text('Nosotros'),
        ),
        findsOneWidget,
      );
      expect(find.text(_uncounted), findsNothing);

      await tester.enterText(
        find.widgetWithText(TextField, 'Regalo'),
        'Cometa',
      );
      await tester.enterText(find.widgetWithText(TextField, 'Previsto'), '20');
      await settle(tester);
      expect(find.text(_uncounted), findsOneWidget);

      await _tapKey(tester, _giver);
      expect(find.byKey(_giver), findsNothing);
      expect(find.text(_uncounted), findsNothing);
      expect(find.text('Sin asignar'), findsNothing);
      await _tapKey(tester, _occasion);
      expect(find.byKey(_occasion), findsNothing);
      expect(find.text('Sin ocasión'), findsNothing);

      await tapText(tester, 'Guardar');
      await settleSaved(tester);
      final saved = (await familyState(
        tester,
        phone,
      )).fullView.allGifts.singleWhere((g) => g.title == 'Cometa');
      expect(saved.occasionId, 'seed-tio');
      expect(saved.giverId, 'us');
    },
    size: const Size(390, 1600),
  );

  screenTest('con regalos ya apuntados no se sugiere nada', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    await _openFor(tester, 'Aritz');
    expect(find.byKey(_occasion), findsNothing);
    expect(find.byKey(_giver), findsNothing);
  }, size: const Size(390, 1600));
}
