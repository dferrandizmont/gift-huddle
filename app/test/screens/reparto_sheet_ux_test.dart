// La hoja de una celda de Reparto (QA 1.0.9, web M2, M3 y C1): un hueco dentro
// de la hoja no la cierra, Esc sí, y el aviso «Deshacer» no tapa sus botones.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/family/presentation/reparto_sheet.dart';

import '../helpers/screens.dart';
import 'family_grid_test.dart' show openFamily;

void main() {
  const pijama = 'Pijama de astronautas, talla 8';
  const label = 'Cambiar estado de $pijama. Estado actual: Llegó';

  Future<void> openSheet(WidgetTester tester, dynamic phone) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    await openFamily(tester);
    await tester.tap(
      find.bySemanticsLabel(RegExp('^Nosotros para Aritz: 2 regalos')),
    );
    await settle(tester);
    expect(find.byKey(kRepartoSheetKey), findsOneWidget);
  }

  Finder inSheet(Finder f) =>
      find.descendant(of: find.byKey(kRepartoSheetKey), matching: f);

  screenTest('tocar un hueco dentro de la hoja no la cierra; fuera, sí', (
    tester,
    phone,
  ) async {
    await openSheet(tester, phone);
    final sheet = tester.getRect(find.byKey(kRepartoSheetKey));
    // Entre el último regalo y «Añadir regalo» y a los lados de «Ver la
    // lista de…»: el margen de 16 de la hoja, sin ningún control debajo.
    await tester.tapAt(Offset(sheet.left + 6, sheet.bottom - 6));
    await settle(tester);
    expect(find.byKey(kRepartoSheetKey), findsOneWidget);
    await tester.tapAt(Offset(sheet.right - 6, sheet.center.dy));
    await settle(tester);
    expect(find.byKey(kRepartoSheetKey), findsOneWidget);

    // Fuera de la hoja (sobre ella, en el velo) sí la cierra.
    await tester.tapAt(Offset(sheet.center.dx, sheet.top - 20));
    await settle(tester);
    expect(find.byKey(kRepartoSheetKey), findsNothing);
  }, size: const Size(390, 844));

  screenTest('Esc cierra la hoja y el foco vuelve a la pantalla', (
    tester,
    phone,
  ) async {
    await openSheet(tester, phone);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(find.byKey(kRepartoSheetKey), findsNothing);
    expect(tester.takeException(), isNull);
  }, size: const Size(390, 844));

  screenTest('el aviso «Deshacer» queda encima de la hoja y no tapa «Ver la '
      'lista de…»', (tester, phone) async {
    await openSheet(tester, phone);
    await tester.tap(inSheet(find.bySemanticsLabel(label)));
    await settle(tester);
    final notice = tester.getRect(find.byType(SnackBar));
    final sheet = tester.getRect(find.byKey(kRepartoSheetKey));
    expect(find.text('Deshacer'), findsOneWidget);
    expect(notice.bottom, lessThanOrEqualTo(sheet.top + 0.5));
    final open = tester.getRect(find.textContaining('Ver la lista de'));
    expect(notice.overlaps(open), isFalse);
    // El aviso se toca (su «Deshacer» sigue recibiendo el toque).
    await tester.tap(find.text('Deshacer'));
    await settle(tester);
    expect(find.byKey(kRepartoSheetKey), findsOneWidget);
  }, size: const Size(390, 844));
}
