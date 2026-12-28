import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsNode;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/family/presentation/reparto_grid.dart';
import 'package:regalos/features/family/presentation/reparto_sheet.dart';

import '../helpers/screens.dart';
import 'family_grid_test.dart' show openFamily;
import 'family_occasion_test.dart' show pick;

List<String> semanticLabels(WidgetTester tester) {
  final out = <String>[];
  void visit(SemanticsNode n) {
    out.add(n.label);
    n.visitChildren((c) {
      visit(c);
      return true;
    });
  }

  visit(tester.getSemantics(find.byType(MaterialApp).first));
  return out;
}

void main() {
  screenTest(
    'con «Cumpleaños», quien no tiene cumpleaños apuntado no tiene casillas en '
    'las que anotar un regalo que luego no se vería: su fila lo dice y abre '
    'su ficha',
    (tester, phone) async {
      await seedSample(tester, phone, extraPeople: 1);
      await pumpRegalos(tester, phone);
      await openFamily(tester);

      // En «Todas» sí las tiene: ahí un regalo sin ocasión se ve.
      // Las casillas que de verdad llegan al lector de pantalla.
      Iterable<String> cellsOf(String name) =>
          semanticLabels(tester).where((label) => label.contains('para $name'));
      expect(cellsOf('Extra 1'), isNotEmpty);
      expect(find.text('Sin cumpleaños apuntado'), findsNothing);

      await pick(tester, 'Cumpleaños');
      expect(cellsOf('Extra 1'), isEmpty);
      expect(find.bySemanticsLabel('Sin cumpleaños apuntado'), findsOneWidget);
      // Quien sí tiene cumpleaños no cambia.
      expect(cellsOf('Aritz'), isNotEmpty);

      await tester.tap(find.bySemanticsLabel('Sin cumpleaños apuntado'));
      await settle(tester);
      expect(find.byKey(kRepartoSheetKey), findsOneWidget);
      expect(find.byType(RepartoGrid), findsOneWidget);
    },
    size: const Size(390, 1500),
  );
}
