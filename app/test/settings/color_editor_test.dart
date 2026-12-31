import 'dart:convert';
import 'dart:io';
import 'dart:ui' show SemanticsAction, Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show SemanticsData;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/theme/theme.dart';
import 'package:regalos/features/settings/presentation/color_editor.dart';
import 'package:regalos/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/pump_app.dart';
import 'appearance_test.dart' show mountAppearance;

Finder get _editor => find.byType(ColorEditor);
Finder get _cell => find.byKey(const ValueKey<String>('color-custom'));
Finder get _area => find.byKey(const ValueKey<String>('color-area'));
Finder get _use => find.byKey(const ValueKey<String>('color-use'));
Finder get _verdict => find.byKey(const ValueKey<String>('color-verdict'));
Finder _field(String name) => find.byKey(ValueKey<String>('color-field-$name'));

String _text(WidgetTester tester, String name) =>
    tester.widget<TextField>(_field(name)).controller!.text;

Future<void> _open(
  WidgetTester tester, {
  Map<String, Object> values = const {},
  Size size = const Size(390, 844),
}) async {
  await mountAppearance(tester, values: values, size: size);
  // Al centro: apaisado, abajo del todo queda el borde de la ventana.
  await Scrollable.ensureVisible(tester.element(_cell), alignment: 0.5);
  await tester.pumpAndSettle();
  await tester.tap(_cell);
  await tester.pumpAndSettle();
  expect(_editor, findsOneWidget);
}

Future<void> _type(WidgetTester tester, String name, String text) async {
  await tester.enterText(_field(name), text);
  await tester.pumpAndSettle();
}

Future<void> _pressUse(WidgetTester tester) async {
  await tester.ensureVisible(_use);
  await tester.tap(_use);
  await tester.pumpAndSettle();
}

Future<String?> _stored(String key) async =>
    (await SharedPreferences.getInstance()).getString(key);

void main() {
  testWidgets('cada campo se lee una sola vez, con su valor y editable', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _open(tester);
    // Un solo nodo nombra el campo.
    SemanticsData read(String name) => find.semantics
        .byLabel(RegExp('\\b$name\\b'))
        .evaluate()
        .single
        .getSemanticsData();
    for (final (name, value) in const [
      ('Hex', '#493A97'),
      ('Red', '73'),
      ('Green', '58'),
      ('Blue', '151'),
    ]) {
      final data = read(name);
      expect(data.label, name);
      expect(data.value, value);
      expect(data.flagsCollection.isTextField, isTrue);
      expect(data.hasAction(SemanticsAction.tap), isTrue);
    }
    await tester.tap(_field('red'));
    await tester.pumpAndSettle();
    expect(read('Red').label, 'Red');
    expect(read('Red').flagsCollection.isFocused, Tristate.isTrue);
    await tester.enterText(_field('red'), '12');
    await tester.pumpAndSettle();
    expect(read('Red').value, '12');
    semantics.dispose();
  });

  test('en inglés se escribe «colour»', () {
    final arb = jsonDecode(
      File('lib/l10n/app_en.arb').readAsStringSync(),
    ) as Map<String, dynamic>;
    expect({
      for (final MapEntry(:key, :value) in arb.entries)
        if (!key.startsWith('@') &&
            RegExp(r'\bcolors?\b', caseSensitive: false).hasMatch('$value'))
          key: value,
    }, isEmpty);
  });

  testWidgets('se abre con el color puesto y dice que se usa tal cual', (
    tester,
  ) async {
    await _open(tester);
    expect(_text(tester, 'hex'), '#493A97');
    expect(_text(tester, 'red'), '73');
    expect(_text(tester, 'green'), '58');
    expect(_text(tester, 'blue'), '151');
    expect(
      find.descendant(
        of: _verdict,
        matching: find.textContaining('Used as it is'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('cancelar no cambia nada', (tester) async {
    await _open(tester);
    await _type(tester, 'hex', '#0F6E8C');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(_editor, findsNothing);
    expect(await _stored('appearance.accent'), isNull);
    expect(await _stored('appearance.customColor'), isNull);
  });

  testWidgets('volver atrás tampoco cambia nada', (tester) async {
    await _open(tester);
    await _type(tester, 'hex', '#0F6E8C');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(_editor, findsNothing);
    expect(await _stored('appearance.customColor'), isNull);
  });

  testWidgets('el Hex rellena R, G y B; usarlo lo pone y se vuelve a abrir '
      'con él', (tester) async {
    await _open(tester);
    await _type(tester, 'hex', '0f6e8c');
    expect(_text(tester, 'red'), '15');
    expect(_text(tester, 'green'), '110');
    expect(_text(tester, 'blue'), '140');
    // Mientras se escribe en él, el campo se queda como se escribió.
    expect(_text(tester, 'hex'), '0f6e8c');
    await _pressUse(tester);

    expect(_editor, findsNothing);
    expect(await _stored('appearance.accent'), 'custom');
    expect(await _stored('appearance.customColor'), '#0F6E8C');
    expect(find.text('Custom · #0F6E8C'), findsOneWidget);
    final t = RegalosTokens.of(tester.element(_cell));
    expect(t.ink, const Color(0xFF0F6E8C));

    await tester.tap(_cell);
    await tester.pumpAndSettle();
    expect(_text(tester, 'hex'), '#0F6E8C');
  });

  testWidgets('con otro color elegido, la casilla reabre el guardado', (
    tester,
  ) async {
    await _open(
      tester,
      values: {
        'appearance.accent': 'sage',
        'appearance.customColor': '#AA3300',
      },
    );
    expect(_text(tester, 'hex'), '#AA3300');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(await _stored('appearance.accent'), 'sage');
  });

  testWidgets('R, G y B escriben el Hex', (tester) async {
    await _open(tester);
    await _type(tester, 'red', '255');
    await _type(tester, 'green', '0');
    await _type(tester, 'blue', '16');
    expect(_text(tester, 'hex'), '#FF0010');
  });

  testWidgets('tres cifras, pegado con espacios', (tester) async {
    await _open(tester);
    await _type(tester, 'hex', ' #abc ');
    expect(_text(tester, 'red'), '170');
    expect(_text(tester, 'green'), '187');
    expect(_text(tester, 'blue'), '204');
    await _pressUse(tester);
    expect(await _stored('appearance.customColor'), '#AABBCC');
  });

  testWidgets('un Hex que no vale se dice, sin perder lo escrito ni cerrar', (
    tester,
  ) async {
    await _open(tester);
    await _type(tester, 'hex', '#12');
    // A medio escribir todavía no se avisa.
    expect(find.textContaining('hex digits'), findsNothing);
    await _pressUse(tester);
    expect(_editor, findsOneWidget);
    expect(find.textContaining('hex digits'), findsOneWidget);
    expect(_text(tester, 'hex'), '#12');

    // Una letra que no es hexadecimal se dice al momento.
    await _type(tester, 'hex', '#12G');
    expect(find.textContaining('hex digits'), findsOneWidget);
    expect(_text(tester, 'hex'), '#12G');

    await _type(tester, 'hex', '#123456');
    expect(find.textContaining('hex digits'), findsNothing);
    await _pressUse(tester);
    expect(await _stored('appearance.customColor'), '#123456');
  });

  testWidgets('un canal fuera de 0 a 255 se dice y no cambia el color', (
    tester,
  ) async {
    await _open(tester);
    await _type(tester, 'red', '300');
    expect(find.textContaining('from 0 to 255'), findsOneWidget);
    expect(_text(tester, 'red'), '300');
    expect(_text(tester, 'hex'), '#493A97');
    await _pressUse(tester);
    expect(_editor, findsOneWidget);
    expect(await _stored('appearance.customColor'), isNull);
  });

  testWidgets('tocar y arrastrar en el área elige saturación y brillo, sin '
      'llevarse la hoja', (tester) async {
    await _open(tester);
    final box = tester.getRect(_area);
    final title = tester.getTopLeft(find.text('Custom colour').last);
    await tester.tapAt(box.topRight + const Offset(-1, 1));
    await tester.pumpAndSettle();
    var hsv = hsvOfRgb(parseHexColor(_text(tester, 'hex'))!);
    expect(hsv.s, greaterThan(0.95));
    expect(hsv.v, greaterThan(0.95));

    // Un trazo hacia abajo desde el área: es del área, no de la hoja.
    await tester.dragFrom(box.center, const Offset(0, 300));
    await tester.pumpAndSettle();
    expect(_editor, findsOneWidget);
    expect(tester.getTopLeft(find.text('Custom colour').last), title);
    hsv = hsvOfRgb(parseHexColor(_text(tester, 'hex'))!);
    expect(hsv.v, 0);
  });

  testWidgets('la barra de matiz cambia el tono', (tester) async {
    await _open(tester);
    final bar = tester.getRect(find.byKey(const ValueKey<String>('color-hue')));
    await tester.tapAt(Offset(bar.left + 1, bar.center.dy));
    await tester.pumpAndSettle();
    expect(hsvOfRgb(parseHexColor(_text(tester, 'hex'))!).h, closeTo(0, 2));
    await tester.tapAt(Offset(bar.center.dx, bar.center.dy));
    await tester.pumpAndSettle();
    expect(hsvOfRgb(parseHexColor(_text(tester, 'hex'))!).h, closeTo(180, 2));
  });

  testWidgets('con teclado: flechas en el área y en el matiz', (tester) async {
    await _open(tester, values: {'appearance.customColor': '#804040'});
    Hsv read() => hsvOfRgb(parseHexColor(_text(tester, 'hex'))!);
    Future<void> key(LogicalKeyboardKey k, {bool shift = false}) async {
      if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(k);
      if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
    }

    // Se llega con el tabulador, sin tocar.
    Future<void> tabTo(String label) async {
      for (var i = 0; i < 20; i++) {
        if (FocusManager.instance.primaryFocus?.debugLabel == label) return;
        await key(LogicalKeyboardKey.tab);
      }
      fail('no se llega a $label');
    }

    await tabTo('color-area');
    var before = read();
    await key(LogicalKeyboardKey.arrowRight, shift: true);
    expect(read().s, closeTo(before.s + 0.1, 0.01));
    before = read();
    await key(LogicalKeyboardKey.arrowDown, shift: true);
    expect(read().v, closeTo(before.v - 0.1, 0.01));

    await tabTo('color-hue');
    before = read();
    await key(LogicalKeyboardKey.arrowRight, shift: true);
    expect(read().h, closeTo(before.h + 10, 1.5));
    await key(LogicalKeyboardKey.home);
    expect(read().h, closeTo(0, 1));
  });

  testWidgets('el lector de pantalla ajusta saturación, brillo y matiz', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await _open(tester, values: {'appearance.customColor': '#804040'});
    for (final (key, label) in [
      ('color-saturation', 'Saturation'),
      ('color-brightness', 'Brightness'),
      ('color-hue', 'Hue'),
    ]) {
      final node = tester.getSemantics(find.byKey(ValueKey<String>(key)));
      expect(node.label, label);
      final before = _text(tester, 'hex');
      tester.semantics.performAction(
        find.semantics.byLabel(label),
        SemanticsAction.increase,
      );
      await tester.pumpAndSettle();
      expect(_text(tester, 'hex'), isNot(before), reason: label);
    }
    expect(find.bySemanticsLabel(RegExp('Red')), findsOneWidget);
    handle.dispose();
  });

  testWidgets('la casilla propia dice su código al lector de pantalla', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await mountAppearance(
      tester,
      values: {
        'appearance.accent': 'custom',
        'appearance.customColor': '#0F6E8C',
      },
    );
    final node = tester.getSemantics(find.bySemanticsLabel('Custom colour'));
    expect(node.value, '#0F6E8C');
    handle.dispose();
  });

  for (final (name, size, scale) in const [
    ('360 × 640', Size(360, 640), 1.0),
    ('360 × 640 con letra 2×', Size(360, 640), 2.0),
    ('390 con letra 1,3×', Size(390, 844), 1.3),
    ('apaisado 800 × 360', Size(800, 360), 1.0),
    ('apaisado 640 × 320 con letra 1,3×', Size(640, 320), 1.3),
  ]) {
    testWidgets('cabe con el teclado abierto: $name', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await _open(tester, size: size);
      expect(tester.takeException(), isNull);
      tester.view.viewInsets = FakeViewPadding(bottom: size.height * 0.45);
      await tester.pumpAndSettle();
      await tester.ensureVisible(_field('hex'));
      await tester.pumpAndSettle();
      await tester.tap(_field('hex'));
      await _type(tester, 'hex', '#FFF3A6');
      expect(tester.takeException(), isNull);
      // Se llega al botón desplazando la hoja.
      await _pressUse(tester);
      expect(tester.takeException(), isNull);
      expect(await _stored('appearance.customColor'), '#FFF3A6');
    });
  }

  testWidgets('en la web ancha es un diálogo', (tester) async {
    tester.view
      ..physicalSize = const Size(1440, 900)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      await scopeWith(
        MaterialApp(
          theme: buildTheme(AccentId.lavender.palette, Brightness.light),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SizedBox(),
        ),
        {},
      ),
    );
    final context = tester.element(find.byType(SizedBox).first);
    for (final dialog in [true, false]) {
      int? result;
      var done = false;
      showColorEditor(
        context,
        design: AppDesign.classic,
        initial: 0x0F6E8C,
        dialog: dialog,
      ).then((value) {
        result = value;
        done = true;
      });
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), dialog ? findsNothing : findsOneWidget);
      if (dialog) {
        expect(tester.getSize(_editor).width, lessThanOrEqualTo(400));
      }
      await _pressUse(tester);
      expect(done, isTrue);
      expect(result, 0x0F6E8C);
    }
  });
}
