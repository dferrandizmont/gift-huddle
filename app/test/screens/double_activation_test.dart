// Con lector de pantalla, un botón puede activarse dos veces seguidas: la
// segunda no cierra la pantalla de debajo del diálogo o de la hoja.
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/widgets/confirm_dialog.dart';
import 'package:regalos/features/family/presentation/person_sheet.dart';

import '../helpers/screens.dart';

/// Dos activaciones por la capa de accesibilidad antes de que se pinte nada:
/// esa capa no pasa por el bloqueo de toques del Navigator.
Future<void> _activateTwice(WidgetTester tester, Finder button) async {
  final node = tester.getSemantics(button);
  final owner = node.owner!;
  owner.performAction(node.id, SemanticsAction.tap);
  owner.performAction(node.id, SemanticsAction.tap);
  await settle(tester);
}

void main() {
  screenTest('confirmar un borrado dos veces solo cierra el diálogo', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    final context = tester.element(find.text('Aritz').first);
    var answers = 0;
    showRegalosConfirm(
      context,
      title: '¿Borrar?',
      body: '',
      confirmLabel: 'Borrar',
      cancelLabel: 'Cancelar',
    ).then((ok) => answers += ok ? 1 : 0);
    await settle(tester);

    await _activateTwice(tester, find.widgetWithText(FilledButton, 'Borrar'));

    expect(answers, 1);
    expect(find.text('¿Borrar?'), findsNothing);
    expect(find.text('Aritz'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  screenTest('«Guardar» dos veces en la hoja de una persona responde una vez y '
      'deja la pantalla de debajo', (tester, phone) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    final context = tester.element(find.text('Aritz').first);
    var answers = 0;
    showPersonSheet(
      context,
      defaultColorIndex: 0,
    ).then((r) => answers += r == null ? 0 : 1);
    await settle(tester);
    await tester.enterText(find.byType(TextField).first, 'Nora');
    await tester.pump();

    final save = find.widgetWithText(FilledButton, 'Guardar');
    await tester.ensureVisible(save);
    await settle(tester);
    await _activateTwice(tester, save);

    expect(answers, 1);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Aritz'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
