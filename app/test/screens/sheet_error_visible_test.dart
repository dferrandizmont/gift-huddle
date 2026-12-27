// Las hojas de persona, quien regala, ocasión y presupuesto se desplazan con su
// botón al final: con poco alto y el teclado, el aviso de un guardado que no
// sale se quedaba arriba, sin verse. Como en el editor de un regalo, ahora la
// vista va hasta él.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/root_navigator.dart';
import 'package:regalos/features/family/presentation/giver_sheet.dart';
import 'package:regalos/features/family/presentation/occasion_sheet.dart';
import 'package:regalos/features/family/presentation/person_sheet.dart';

import '../helpers/fonts.dart';
import '../helpers/screens.dart';

const _size = Size(844, 390);
const _keyboard = 200.0;

Future<void> _saveAndRead(
  WidgetTester tester,
  String message, {
  required bool reduce,
}) async {
  final sheet = find
      .ancestor(
        of: find.widgetWithText(FilledButton, 'Guardar'),
        matching: find.byType(SingleChildScrollView),
      )
      .first;
  addTearDown(tester.view.resetViewInsets);
  tester.view.viewInsets = FakeViewPadding(
    bottom: _keyboard * tester.view.devicePixelRatio,
  );
  await settle(tester);
  final position = tester
      .state<ScrollableState>(
        find.descendant(of: sheet, matching: find.byType(Scrollable)).first,
      )
      .position;
  position.jumpTo(position.maxScrollExtent);
  await tester.pump();
  await tester.tap(find.widgetWithText(FilledButton, 'Guardar'));
  await settle(tester);
  expect(tester.takeException(), isNull);
  final box = tester.getRect(sheet);
  final notice = tester.getRect(find.text(message));
  expect(notice.top, greaterThanOrEqualTo(box.top), reason: '$notice $box');
  expect(
    notice.bottom,
    lessThanOrEqualTo(_size.height - _keyboard),
    reason: '$notice $box',
  );
}

void main() {
  setUpAll(loadInter);

  final sheets = <String, (void Function(BuildContext), String)>{
    'persona': (
      (context) => showPersonSheet(context, defaultColorIndex: 0),
      'Escribe un nombre.',
    ),
    'quien regala': (
      (context) => showGiverSheet(context, defaultColorIndex: 0),
      'Escribe un nombre.',
    ),
    'ocasión': ((context) => showOccasionSheet(context), 'Escribe un nombre.'),
  };

  for (final MapEntry(key: name, value: (open, message)) in sheets.entries) {
    for (final reduce in const [false, true]) {
      screenTest(
        'apaisado con teclado, la hoja de $name sin nombre enseña el aviso'
        '${reduce ? ', sin animaciones' : ''}',
        (tester, phone) async {
          if (reduce) {
            tester.platformDispatcher.accessibilityFeaturesTestValue =
                const FakeAccessibilityFeatures(disableAnimations: true);
            addTearDown(
              tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
            );
          }
          await seedSample(tester, phone);
          await pumpRegalos(tester, phone);
          open(rootNavigatorKey.currentContext!);
          await settle(tester);
          FocusManager.instance.primaryFocus?.unfocus();
          await settle(tester);
          await _saveAndRead(tester, message, reduce: reduce);
        },
        size: _size,
      );
    }
  }
}
