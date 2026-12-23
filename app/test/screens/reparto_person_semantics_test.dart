// QA 1.0.16 (iOS, N2): en la ficha de una persona de «Quién regala qué», «Sale
// en el reparto» y las casillas de las ocasiones salían desactivadas en el
// árbol de accesibilidad aunque funcionaban.
import 'dart:ui' show SemanticsAction, Tristate;

import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/features/family/presentation/reparto_person_sheet.dart';

import '../helpers/screens.dart';

void main() {
  screenTest('las casillas de la ficha se anuncian activas', (
    tester,
    phone,
  ) async {
    final handle = tester.ensureSemantics();
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    phone.container.read(routerProvider).go('/family');
    await settle(tester);
    await tester.tapAt(tester.getCenter(find.text('Aritz').first));
    await settle(tester);

    final boxes = find.descendant(
      of: find.byType(RepartoPersonSheet),
      matching: find.byWidgetPredicate(
        (w) => '${w.runtimeType}' == '_OptionRow',
      ),
    );
    expect(boxes, findsAtLeastNWidgets(2));
    for (var i = 0; i < boxes.evaluate().length; i++) {
      final data = tester.getSemantics(boxes.at(i)).getSemanticsData();
      expect(
        data.flagsCollection.isEnabled,
        Tristate.isTrue,
        reason: data.label,
      );
      expect(data.hasAction(SemanticsAction.tap), isTrue, reason: data.label);
    }
    handle.dispose();
  });
}
