// QA 1.0.16: apaisado a 844x390 con el teclado abierto, el editor se salía 31 px
// y el campo «Regalo» quedaba medio tapado por «Guardar» (iPhone 17e).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/gifts/presentation/gift_editor_screen.dart';

import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';

const _libro = 'Libro de dinosaurios con solapas';
final _title = find.widgetWithText(TextField, 'Regalo');

Future<void> _open(WidgetTester tester, FakePhone phone) async {
  await seedSample(tester, phone);
  await pumpRegalos(tester, phone);
  await tapText(tester, 'Aritz');
  await tapText(tester, _libro);
  expect(find.byType(GiftEditorScreen), findsOneWidget);
}

/// Abre el teclado de [height] puntos, cuadro a cuadro como el sistema.
Future<void> _keyboard(WidgetTester tester, double height) async {
  final ratio = tester.view.devicePixelRatio;
  for (var i = 1; i <= 4; i++) {
    tester.view.viewInsets = FakeViewPadding(bottom: height * i / 4 * ratio);
    await tester.pump(const Duration(milliseconds: 50));
  }
  await settle(tester);
}

void main() {
  setUpAll(loadInter);

  for (final keyboard in const [260.0, 216.0]) {
    for (final reduce in const [false, true]) {
      screenTest('apaisado con un teclado de ${keyboard.round()}'
          '${reduce ? ' sin animaciones' : ''}, el campo se ve entero sobre '
          '«Guardar»', (tester, phone) async {
        if (reduce) {
          tester.platformDispatcher.accessibilityFeaturesTestValue =
              const FakeAccessibilityFeatures(disableAnimations: true);
          addTearDown(
            tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
          );
        }
        addTearDown(tester.view.resetViewInsets);
        await _open(tester, phone);
        await tester.tap(_title);
        await tester.pump();
        await _keyboard(tester, keyboard);

        expect(tester.takeException(), isNull);
        final field = tester.getRect(_title);
        final form = tester.getRect(
          find.descendant(
            of: find.byType(GiftEditorScreen),
            matching: find.byType(ListView),
          ),
        );
        final save = tester.getRect(
          find.widgetWithText(FilledButton, 'Guardar'),
        );
        expect(field.top, greaterThanOrEqualTo(form.top));
        expect(field.bottom, lessThanOrEqualTo(form.bottom));
        expect(form.bottom, lessThanOrEqualTo(save.top));
        // Sigue con el foco: cambiar de forma no rehace los campos.
        final editable = tester.widget<EditableText>(
          find.descendant(of: _title, matching: find.byType(EditableText)),
        );
        expect(editable.focusNode.hasFocus, isTrue);

        // Al cerrarlo, la cabecera vuelve a quedarse fija arriba.
        await _keyboard(tester, 0);
        expect(tester.takeException(), isNull);
        expect(find.text('Editar regalo'), findsOneWidget);
      }, size: const Size(844, 390));
    }
  }
}
