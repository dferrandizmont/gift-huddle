import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/theme/app_color.dart';
import 'package:regalos/features/settings/presentation/color_editor.dart';

import '../helpers/fonts.dart';
import '../helpers/screens.dart' show rootContext;
import 'appearance_test.dart' show mountAppearance;

// Con la letra de la app: con la de las pruebas, cada línea mide otra cosa.

Finder get _editor => find.byType(ColorEditor);
Finder get _cell => find.byKey(const ValueKey<String>('color-custom'));
Finder get _area => find.byKey(const ValueKey<String>('color-area'));
Finder get _hue => find.byKey(const ValueKey<String>('color-hue'));
Finder get _use => find.byKey(const ValueKey<String>('color-use'));
Finder _field(String name) => find.byKey(ValueKey<String>('color-field-$name'));

const _use1 = {
  'es': 'Usar este color',
  'ca': 'Fer servir aquest color',
  'en': 'Use this colour',
};

/// Los márgenes de un móvil tumbado: la cámara a un lado, la barra de estado y,
/// si se pide, la de gestos.
void _insets(WidgetTester tester, {double left = 50, double bottom = 0}) {
  final padding = FakeViewPadding(left: left, top: 24, bottom: bottom);
  tester.view
    ..padding = padding
    ..viewPadding = padding;
}

Future<void> _mount(
  WidgetTester tester, {
  required Size size,
  String locale = 'en',
  double textScale = 1,
}) async {
  tester.platformDispatcher
    ..localesTestValue = [Locale(locale)]
    ..localeTestValue = Locale(locale)
    ..textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearAllTestValues);
  await mountAppearance(tester, size: size);
}

Future<void> _openSheet(WidgetTester tester) async {
  await Scrollable.ensureVisible(tester.element(_cell), alignment: 0.5);
  await tester.pumpAndSettle();
  await tester.tap(_cell);
  await tester.pumpAndSettle();
  expect(_editor, findsOneWidget);
}

/// La hoja: la superficie que contiene el editor.
Size _sheetSize(WidgetTester tester) => tester.getSize(
  find.ancestor(of: _editor, matching: find.byType(Material)).first,
);

ScrollPosition _scroll(WidgetTester tester) =>
    Scrollable.of(tester.element(_editor)).position;

/// Dos columnas y los dos botones a la vista, sin desplazar nada.
void _expectAllInSight(WidgetTester tester, Size window) {
  expect(
    tester.getRect(_field('hex')).left,
    greaterThan(tester.getRect(_area).right),
    reason: 'dos columnas',
  );
  expect(_scroll(tester).maxScrollExtent, 0, reason: 'sin desplazar');
  for (final button in [_use, find.byType(TextButton).hitTestable().last]) {
    final rect = tester.getRect(button);
    expect(rect.bottom, lessThanOrEqualTo(window.height));
    expect(button.hitTestable(), findsOneWidget);
  }
}

/// Ningún campo esconde parte de su valor.
void _expectUncut(WidgetTester tester) {
  for (final name in const ['hex', 'red', 'green', 'blue']) {
    final inner = tester.state<ScrollableState>(
      find.descendant(of: _field(name), matching: find.byType(Scrollable)),
    );
    expect(
      inner.position.maxScrollExtent,
      lessThan(0.5),
      reason: 'recortado: $name',
    );
  }
}

Future<void> _type(WidgetTester tester, String name, String text) async {
  await tester.enterText(_field(name), text);
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pumpAndSettle();
}

/// Dónde está lo que no puede moverse.
List<Rect> _places(WidgetTester tester) => [
  for (final finder in [_editor, _area, _hue, _field('hex'), _use])
    tester.getRect(finder),
];

/// Cambia de color de todas las maneras y comprueba que nada se mueve.
Future<void> _expectStill(WidgetTester tester) async {
  final before = _places(tester);
  void still(String after) => expect(_places(tester), before, reason: after);

  for (final hex in const [
    '#0F6E8C', '#FFF9B0', '#000000', '#FFFFFF', '#DDDDDD', '#101040', //
  ]) {
    await _type(tester, 'hex', hex);
    still(hex);
  }
  // Y el valor más ancho se ve entero, en la hoja y en el diálogo.
  await _type(tester, 'hex', '#DDDDDD');
  _expectUncut(tester);
  // Un valor que no vale saca el aviso; al arrastrar se va.
  await _type(tester, 'hex', 'zz');
  still('aviso de Hex');
  await _type(tester, 'red', '999');
  still('los dos avisos');
  for (final finder in [_area, _hue]) {
    final rect = tester.getRect(finder);
    final gesture = await tester.startGesture(
      rect.topLeft + Offset(2, rect.height / 2),
    );
    for (var i = 1; i <= 8; i++) {
      await gesture.moveTo(
        Offset(rect.left + rect.width * i / 8 - 1, rect.center.dy - i * 3),
      );
      await tester.pump();
      still('arrastre $i');
    }
    await gesture.up();
    await tester.pumpAndSettle();
  }
}

void main() {
  setUpAll(loadInter);

  group('móvil tumbado: dos columnas y los botones a la vista', () {
    const sizes = [
      Size(640, 360),
      Size(780, 360),
      Size(804, 360),
      Size(914, 411),
      Size(932, 430),
    ];
    for (final size in sizes) {
      for (final locale in _use1.keys) {
        testWidgets('${size.width.toInt()}x${size.height.toInt()} $locale', (
          tester,
        ) async {
          await _mount(tester, size: size, locale: locale);
          _insets(tester);
          await tester.pumpAndSettle();
          await _openSheet(tester);
          expect(find.text(_use1[locale]!), findsOneWidget);
          // La hoja mide 560 aunque la cámara quite sitio a un lado.
          expect(_sheetSize(tester).width, 560);
          _expectAllInSight(tester, size);
          _expectUncut(tester);
          // La nota más larga y, después, los dos avisos.
          await _type(tester, 'hex', '#FFF9B0');
          _expectAllInSight(tester, size);
          await _type(tester, 'hex', 'zz');
          await _type(tester, 'red', '999');
          _expectAllInSight(tester, size);
          expect(tester.takeException(), isNull);
        });
      }
    }

    testWidgets('con la barra de gestos debajo y la de botones al lado', (
      tester,
    ) async {
      const size = Size(640, 360);
      await _mount(tester, size: size, locale: 'ca');
      tester.view
        ..padding = const FakeViewPadding(left: 50, right: 48, top: 24)
        ..viewPadding = const FakeViewPadding(left: 50, right: 48, top: 24);
      await tester.pumpAndSettle();
      await _openSheet(tester);
      expect(_sheetSize(tester).width, 640 - 50 - 48);
      _expectAllInSight(tester, size);
      await tester.tap(find.text('Cancel·lar'));
      await tester.pumpAndSettle();

      _insets(tester, bottom: 24);
      await tester.pumpAndSettle();
      await _openSheet(tester);
      _expectAllInSight(tester, const Size(640, 360 - 24));
    });

    testWidgets('girado con el editor abierto, también mide 560', (
      tester,
    ) async {
      await _mount(tester, size: const Size(411, 914));
      await _openSheet(tester);
      expect(_sheetSize(tester).width, 411);
      tester.view.physicalSize = const Size(914, 411);
      _insets(tester);
      await tester.pumpAndSettle();
      expect(_sheetSize(tester).width, 560);
      _expectAllInSight(tester, const Size(914, 411));
    });

    testWidgets('el lector acaba el color antes de pasar a lo escrito', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await _mount(tester, size: const Size(914, 411));
      await _openSheet(tester);
      final read = [
        for (final node in tester.semantics.simulatedAccessibilityTraversal())
          node.getSemanticsData().label,
      ];
      final order = [
        for (final name in const ['Saturation', 'Hue', 'Hex', 'Blue'])
          read.indexWhere((label) => label.startsWith(name)),
      ];
      expect(order, everyElement(greaterThanOrEqualTo(0)));
      expect(order, [...order]..sort());
      semantics.dispose();
    });

    testWidgets('tocar al lado de la hoja la cierra', (tester) async {
      await _mount(tester, size: const Size(914, 411));
      await _openSheet(tester);
      await tester.tapAt(const Offset(60, 300));
      await tester.pumpAndSettle();
      expect(_editor, findsNothing);
    });

    for (final size in sizes) {
      testWidgets('a 1,3x se desplaza sin tocar el color: '
          '${size.width.toInt()}x${size.height.toInt()}', (tester) async {
        await _mount(tester, size: size, locale: 'ca', textScale: 1.3);
        _insets(tester);
        await tester.pumpAndSettle();
        await _openSheet(tester);
        final hex = tester.widget<TextField>(_field('hex')).controller!;
        final before = hex.text;
        if (_scroll(tester).maxScrollExtent > 0) {
          // Desde la columna de la derecha, que no tiene ni área ni barra.
          await tester.drag(
            find.byKey(const ValueKey<String>('color-verdict')),
            const Offset(0, -300),
          );
          await tester.pumpAndSettle();
          expect(_scroll(tester).pixels, _scroll(tester).maxScrollExtent);
        }
        expect(_use.hitTestable(), findsOneWidget);
        expect(hex.text, before);
        await _type(tester, 'hex', '#DDDDDD');
        _expectUncut(tester);
        expect(tester.takeException(), isNull);
      });
    }
  });

  for (final width in const [360.0, 390.0]) {
    testWidgets('de pie a 1,3x los campos no se recortan: $width', (
      tester,
    ) async {
      await _mount(tester, size: Size(width, 844), textScale: 1.3);
      await _openSheet(tester);
      await _type(tester, 'hex', '#DDDDDD');
      _expectUncut(tester);
    });
  }

  group('nada se mueve al cambiar de color', () {
    for (final locale in _use1.keys) {
      for (final scale in const [1.0, 1.3]) {
        testWidgets('diálogo $locale ${scale}x', (tester) async {
          await _mount(
            tester,
            size: const Size(1440, 900),
            locale: locale,
            textScale: scale,
          );
          showColorEditor(
            rootContext(tester),
            design: AppDesign.classic,
            initial: 0x0F6E8C,
            dialog: true,
          );
          await tester.pumpAndSettle();
          await _expectStill(tester);
        });

        testWidgets('hoja $locale ${scale}x', (tester) async {
          await _mount(
            tester,
            size: const Size(390, 844),
            locale: locale,
            textScale: scale,
          );
          await _openSheet(tester);
          await _expectStill(tester);
        });
      }
    }
  });
}
