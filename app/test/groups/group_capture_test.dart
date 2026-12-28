// Capturas de las pantallas de grupos, para revisarlas a ojo.
//
// No corre con el resto de pruebas: hay que pedirlo con
//   flutter test test/groups/group_capture_test.dart --dart-define=CAPTURE=true
// Las imágenes van a `qa/grupos/`, en la raíz del repositorio.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/groups/presentation/group_selector.dart';

import 'group_test_support.dart';

const bool _capture = bool.fromEnvironment('CAPTURE');

const Size _phone = Size(390, 844);
const Size _tablet = Size(800, 1280);
const Size _landscape = Size(1280, 800);

/// Inter también como «Roboto» y «Ahem», las fuentes de las pruebas para el
/// texto sin familia, y los iconos de Material.
Future<void> _loadFonts() async {
  for (final family in const ['Inter', 'Roboto', 'Ahem']) {
    final loader = FontLoader(family);
    for (final weight in const ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      final bytes = File('assets/fonts/inter/Inter-$weight.ttf')
          .readAsBytesSync();
      loader.addFont(Future.value(ByteData.sublistView(bytes)));
    }
    await loader.load();
  }
  final root = Platform.environment['FLUTTER_ROOT'];
  if (root == null) return;
  final icons = FontLoader('MaterialIcons')
    ..addFont(
      Future.value(
        ByteData.sublistView(
          File(
            '$root/bin/cache/artifacts/material_fonts/materialicons-regular.otf',
          ).readAsBytesSync(),
        ),
      ),
    );
  await icons.load();
}

Future<void> _shot(WidgetTester tester, String name) async {
  final view = tester.binding.renderViews.first;
  final layer = view.debugLayer! as OffsetLayer;
  await tester.runAsync(() async {
    final image = await layer.toImage(view.paintBounds, pixelRatio: 1.5);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    File('../qa/grupos/$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(bytes!.buffer.asUint8List());
  });
}

void main() {
  setUpAll(() async {
    if (!_capture) return;
    // Sin la cinta de «debug» en la esquina.
    WidgetsApp.debugAllowBannerOverride = false;
    await _loadFonts();
  });

  Future<void> run(
    WidgetTester tester,
    Iterable<String> names, {
    required String suffix,
    Size size = _phone,
    Brightness brightness = Brightness.light,
    double textScale = 1,
  }) async {
    debugDisableShadows = false;
    try {
      for (final name in names) {
        await pumpHost(
          tester,
          size: size,
          brightness: brightness,
          textScale: textScale,
        );
        await openScene(tester, groupScenes()[name]!);
        await _shot(tester, '$name-$suffix');
        await tester.pumpWidget(const SizedBox());
      }
    } finally {
      debugDisableShadows = true;
    }
  }

  testWidgets('claro', (tester) async {
    await run(tester, groupScenes().keys, suffix: 'claro');
  }, skip: !_capture);

  testWidgets('oscuro', (tester) async {
    await run(
      tester,
      const [
        'personas',
        'selector-4',
        'crear-primero',
        'quitar-pendiente-sin-codigo',
        'gestionar',
        'importar',
        'cambiando',
      ],
      suffix: 'oscuro',
      brightness: Brightness.dark,
    );
  }, skip: !_capture);

  testWidgets('letra al doble', (tester) async {
    await run(
      tester,
      const [
        'personas',
        'selector-2',
        'crear-primero',
        'quitar-pendiente-sin-codigo',
        'ajustes',
        'ficha',
      ],
      suffix: '2x',
      textScale: 2,
    );
  }, skip: !_capture);

  testWidgets('tablet', (tester) async {
    await run(
      tester,
      const ['gestionar', 'quitar-pendiente-sin-codigo', 'crear-otro'],
      suffix: 'tablet',
      size: _tablet,
    );
    debugDisableShadows = false;
    try {
      for (final (size, suffix) in const [
        (_tablet, 'tablet'),
        (_landscape, 'tablet-apaisada'),
      ]) {
        await pumpHost(tester, size: size);
        await openScene(tester, groupScenes()['personas']!);
        await tester.tap(
          find.descendant(
            of: find.byType(GroupNameButton),
            matching: find.byType(InkWell),
          ),
        );
        await openScene(tester, () {});
        await _shot(tester, 'selector-$suffix');
        await tester.pumpWidget(const SizedBox());
      }
    } finally {
      debugDisableShadows = true;
    }
  }, skip: !_capture);
}
