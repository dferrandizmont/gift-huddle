// QA 1.0.16: apaisado a 844x390 con el teclado abierto, el editor se salía 31 px
// y el campo «Regalo» quedaba medio tapado por «Guardar» (iPhone 17e).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/root_navigator.dart';
import 'package:regalos/features/gifts/presentation/gift_editor_screen.dart';
import 'package:regalos/features/gifts/presentation/wish_editor.dart';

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

/// El móvil de la QA 1.0.17 (m3): 923x411 con la barra de estado alta y el
/// teclado acoplado de lado a lado.
const _phone = Size(923, 411);
const _statusBar = 53.0;
const _docked = 252.0;

/// El campo con el foco se ve entero en el formulario y «Guardar», esté fijo o
/// al final de la lista, no le quita sitio: se llega a él y guarda.
Future<void> _fieldThenSave(
  WidgetTester tester,
  Finder editor,
  Finder field, {
  bool saves = true,
}) async {
  await tester.tap(field);
  await tester.pump();
  await _keyboard(tester, _docked);
  expect(tester.takeException(), isNull);
  final list = find.descendant(of: editor, matching: find.byType(ListView));
  final form = tester.getRect(list);
  final rect = tester.getRect(field);
  expect(rect.top, greaterThanOrEqualTo(form.top), reason: '$rect $form');
  expect(rect.bottom, lessThanOrEqualTo(form.bottom), reason: '$rect $form');
  final editable = tester.widget<EditableText>(
    find.descendant(of: field, matching: find.byType(EditableText)),
  );
  expect(editable.focusNode.hasFocus, isTrue);

  final save = find.descendant(
    of: editor,
    matching: find.widgetWithText(FilledButton, 'Guardar'),
  );
  await tester.scrollUntilVisible(
    save,
    60,
    scrollable: find
        .descendant(of: list, matching: find.byType(Scrollable))
        .first,
  );
  await settle(tester);
  expect(save.hitTestable(), findsOneWidget);
  // Un deseo solo lo guarda su persona: ahí basta con llegar al botón.
  if (saves) {
    await tester.tap(save);
    await settle(tester);
    expect(editor, findsNothing);
  }
  await _keyboard(tester, 0);
  expect(tester.takeException(), isNull);
  // Sin teclado vuelve abajo, fijo, fuera de la lista.
  if (!saves) {
    expect(
      find.descendant(of: list, matching: find.byType(FilledButton)),
      findsNothing,
    );
    expect(save, findsOneWidget);
  }
}

void _statusBarOn(WidgetTester tester) {
  final ratio = tester.view.devicePixelRatio;
  tester.view.padding = FakeViewPadding(top: _statusBar * ratio);
  tester.view.viewPadding = FakeViewPadding(top: _statusBar * ratio);
  addTearDown(tester.view.resetPadding);
  addTearDown(tester.view.resetViewPadding);
  addTearDown(tester.view.resetViewInsets);
}

void main() {
  setUpAll(loadInter);

  for (final scale in const [1.0, 2.0]) {
    screenTest(
      'con el teclado acoplado a letra $scale, el campo del regalo se ve entero',
      (tester, phone) async {
        await seedSample(tester, phone);
        await pumpRegalos(tester, phone);
        openGiftEditor(rootNavigatorKey.currentContext!, recipientId: 'aritz');
        await settle(tester);
        _statusBarOn(tester);
        await tester.pump();
        await tester.enterText(_title, 'Cometa');
        await _fieldThenSave(tester, find.byType(GiftEditorScreen), _title);
      },
      size: _phone,
      textScale: scale,
    );

    screenTest(
      'con el teclado acoplado a letra $scale, el campo del deseo se ve entero',
      (tester, phone) async {
        await seedSample(tester, phone);
        await pumpRegalos(tester, phone);
        openWishEditor(rootNavigatorKey.currentContext!, recipientId: 'aritz');
        await settle(tester);
        _statusBarOn(tester);
        await tester.pump();
        final editor = find.byType(WishEditor);
        final field = find
            .descendant(of: editor, matching: find.byType(TextField))
            .first;
        await tester.enterText(field, 'Cometa');
        await _fieldThenSave(tester, editor, field, saves: false);
      },
      size: _phone,
      textScale: scale,
    );
  }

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
