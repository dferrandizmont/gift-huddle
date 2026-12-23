// La hoja de una celda de Reparto (QA 1.0.9, web M2, M3 y C1): un hueco dentro
// de la hoja no la cierra, Esc sí, y el aviso «Deshacer» no tapa sus botones.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/model.dart';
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

  // QA 1.0.16 (web, F2): Esc justo después de cambiar un estado se llevaba
  // también el aviso.
  for (final size in const [Size(390, 844), Size(1280, 800)]) {
    for (final esc in [true, false]) {
      final how = esc ? 'con Esc' : 'tocando fuera';
      screenTest(
        'el aviso «Deshacer» sigue al cerrar la hoja $how (${size.width.round()})',
        (tester, phone) async {
          await openSheet(tester, phone);
          await tester.tap(inSheet(find.bySemanticsLabel(label)));
          await tester.pump(const Duration(milliseconds: 50));
          if (esc) {
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          } else {
            await tester.tapAt(const Offset(8, 8));
          }
          await settle(tester);
          expect(find.byKey(kRepartoSheetKey), findsNothing);
          expect(find.text('$pijama: Envuelto'), findsOneWidget);

          // Y «Deshacer» sigue devolviendo el estado.
          await tester.tap(find.text('Deshacer'));
          await settle(tester);
          final state = await familyState(tester, phone);
          expect(
            state.view.gifts.firstWhere((g) => g.title == pijama).status,
            GiftStatus.arrived,
          );
          expect(tester.takeException(), isNull);
        },
        size: size,
      );
    }
  }

  screenTest('deshecho dentro de la hoja, al cerrarla no vuelve el aviso', (
    tester,
    phone,
  ) async {
    await openSheet(tester, phone);
    await tester.tap(inSheet(find.bySemanticsLabel(label)));
    await settle(tester);
    await tester.tap(find.text('Deshacer'));
    await tester.pump(const Duration(milliseconds: 20));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(find.byKey(kRepartoSheetKey), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
  }, size: const Size(390, 844));
}
