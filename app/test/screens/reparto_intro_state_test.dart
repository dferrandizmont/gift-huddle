import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/widgets/dashed_box.dart';
import 'package:regalos/core/widgets/filter_pill.dart';
import 'package:regalos/features/family/presentation/family_screen.dart';
import 'package:regalos/features/family/presentation/reparto_grid.dart';
import 'package:regalos/features/family/presentation/reparto_occasion_view.dart';
import 'package:regalos/features/family/presentation/reparto_sheet.dart';

import '../helpers/screens.dart';

/// La entrada de Reparto no vuelve a montar nada: ni al acabar la onda, ni al
/// cambiar de ocasión, ni al parar el deslizamiento de la vista por ocasión.
/// Montar otra vez cada celda al asentarse costaba un tirón por celda.
void main() {
  const tall = Size(390, 1500);

  Set<Element> elements(Finder finder) => finder.evaluate().toSet();

  final cells = find.descendant(
    of: find.byType(RepartoGrid),
    matching: find.byType(DashedBox),
  );
  final avatars = find.descendant(
    of: find.byType(RepartoGrid),
    matching: find.byType(RepartoAvatar),
  );
  final chips = find.descendant(
    of: find.byKey(kOccasionChipsKey),
    matching: find.byType(FilterPill),
  );

  screenTest('la rejilla conserva celdas, nombres y chips al acabar la '
      'entrada y al filtrar', (tester, phone) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    await tester.tap(find.text('Reparto').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final entering = [elements(cells), elements(avatars), elements(chips)];
    expect(entering, everyElement(isNotEmpty));
    await settle(tester);
    expect(elements(cells), entering[0]);
    expect(elements(avatars), entering[1]);
    expect(elements(chips), entering[2]);

    final chip = find.descendant(
      of: find.byKey(kOccasionChipsKey),
      matching: find.widgetWithText(FilterPill, 'Reyes'),
    );
    await tester.ensureVisible(chip);
    await tester.pump();
    await tester.tap(chip);
    await settle(tester);
    expect(elements(avatars), entering[1]);
  }, size: tall);

  screenTest('la vista por ocasión no se vuelve a montar al acabar de '
      'deslizarse', (tester, phone) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    await tester.tap(find.text('Reparto').last);
    await settle(tester);
    await tester.tap(find.bySemanticsLabel('Por ocasión'));
    await settle(tester);
    final chip = find.descendant(
      of: find.byKey(kRepartoOccasionTabsKey),
      matching: find.widgetWithText(FilterPill, 'Reyes'),
    );
    await tester.ensureVisible(chip);
    await tester.pump();
    await tester.tap(chip);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final names = find.descendant(
      of: find.byType(RepartoOccasionView),
      matching: find.byType(RepartoAvatar),
    );
    final sliding = elements(names);
    expect(sliding, isNotEmpty);
    await settle(tester);
    expect(elements(names), sliding);
  }, size: tall);

  screenTest('ni el aviso de entrada ni el último vuelo reconstruyen la '
      'rejilla', (tester, phone) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    final grid = find.byType(RepartoGrid);
    // Una reconstrucción de la pantalla le da a la rejilla otro widget.
    await tester.tap(find.text('Reparto').last);
    await tester.pump();
    final first = tester.widget(grid);
    await settle(tester);
    expect(tester.widget(grid), same(first));

    await tester.tap(find.bySemanticsLabel('Por ocasión'));
    await settle(tester);
    await tester.tap(find.bySemanticsLabel('Rejilla'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    final back = tester.widget(grid);
    await settle(tester);
    expect(tester.widget(grid), same(back));

    // Y se puede volver a cambiar: el vuelo soltó el conmutador.
    await tester.tap(find.bySemanticsLabel('Por ocasión'));
    await settle(tester);
    expect(find.byType(RepartoOccasionView), findsOneWidget);
  }, size: tall);

  screenTest('la hoja de una celda no vuelve a montar su contenido al acabar '
      'de subir', (tester, phone) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    await tester.tap(find.text('Reparto').last);
    await settle(tester);
    await tester.tap(
      find.bySemanticsLabel(RegExp('^Nosotros para Aritz: 2 regalos')),
    );
    await tester.pump();
    final content = find.byKey(kRepartoSheetKey);
    final rising = elements(content);
    expect(rising, hasLength(1));
    // Fotograma a fotograma: el muelle se pasa de 1 y vuelve.
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(elements(content), rising, reason: 'fotograma $i');
    }
  }, size: tall);
}
