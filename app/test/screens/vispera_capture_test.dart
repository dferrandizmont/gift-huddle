// Capturas de la app con el tema «Víspera», para revisarlas a ojo. De paso
// apunta en la salida las palabras partidas y los errores de cada pantalla.
//
// No corre con el resto de pruebas: hay que pedirlo con
//   flutter test test/screens/vispera_capture_test.dart \
//     --dart-define=CAPTURE=true
// Con `--dart-define=VISPERA_OFF=true`, las mismas pantallas sin el tema: para
// compararlas, píxel a píxel, con las de antes de añadirlo.
// Las imágenes van a `build/screens/vispera/` o a `CAPTURE_DIR`.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/app.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/features/lock/application/lock_controller.dart';

import '../helpers/fonts.dart';
import '../helpers/screens.dart';
import '../helpers/split_words.dart';

const bool _capture = bool.fromEnvironment('CAPTURE');
const bool _off = bool.fromEnvironment('VISPERA_OFF');
const String _dir = String.fromEnvironment(
  'CAPTURE_DIR',
  defaultValue: 'build/screens/vispera',
);

const Map<String, Object> _vispera = {
  'appearance.visperaUnlocked': true,
  'appearance.accent': 'vispera',
};

final GlobalKey _boundary = GlobalKey();

Future<void> _icons() async {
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
  await settle(tester);
  final split = splitWords(tester);
  if (split.isNotEmpty) debugPrint('PARTIDA $name: ${split.toSet()}');
  final error = tester.takeException();
  if (error != null) debugPrint('ERROR $name: $error');
  await tester.runAsync(() async {
    final boundary =
        _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File('$_dir/$name.png');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(data!.buffer.asUint8List());
  });
}

void _scenes(
  String suffix, {
  Brightness brightness = Brightness.light,
  Size size = const Size(390, 844),
  double textScale = 1,
  List<String> only = const [],
}) {
  screenTest(
    'capturas de Víspera $suffix',
    (tester, phone) async {
      await seedSample(tester, phone);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: phone.container,
          child: RepaintBoundary(key: _boundary, child: const RegalosApp()),
        ),
      );
      await settle(tester);
      Future<void> at(String name, String path) async {
        if (only.isNotEmpty && !only.contains(name)) return;
        phone.container.read(routerProvider).go(path);
        await _shot(tester, '$name-$suffix');
      }

      await at('1-inicio', '/people');
      await at('2-persona', '/people/aritz');
      await at('4-reparto', '/family');
      await at('5-ocasion', '/occasions/seed-kings');
      await at('6-ajustes', '/settings');
      await at('7-apariencia', '/settings/appearance');
      await at('8-ocasiones', '/occasions');
      await at('9-acerca', '/settings/about');
      await at('10-presupuesto', '/occasions/budget');
      await at('11-detalle-tio', '/occasions/seed-tio');
      await at('12-detalle-navidad', '/occasions/seed-santa');
      await at('13-detalle-cumple', '/occasions/birthday-aritz');
      Future<void> after(
        String name,
        String path,
        Future<bool> Function() act,
      ) async {
        if (only.isNotEmpty && !only.contains(name)) return;
        phone.container.read(routerProvider).go(path);
        await settle(tester);
        if (!await act()) {
          debugPrint('SIN $name-$suffix');
          return;
        }
        await _shot(tester, '$name-$suffix');
        // La hoja se cierra para la siguiente.
        final navigator = tester.state<NavigatorState>(
          find.byType(Navigator).first,
        );
        if (navigator.canPop()) navigator.pop();
        await settle(tester);
      }

      Future<bool> tap(Finder finder) async {
        if (finder.evaluate().isEmpty) return false;
        await tester.tap(finder.first, warnIfMissed: false);
        await settle(tester);
        return true;
      }

      await after(
        '14-reparto-ocasion',
        '/family',
        () => tap(find.bySemanticsLabel('Por ocasión')),
      );
      await after(
        '15-hoja-persona',
        '/people',
        () => tap(find.bySemanticsLabel('Añadir persona')),
      );
      await after(
        '16-hoja-ocasion',
        '/occasions',
        () => tap(find.bySemanticsLabel('Nueva ocasión')),
      );
      if (only.isEmpty || only.contains('3-editor')) {
        phone.container.read(routerProvider).go('/people/aritz');
        await settle(tester);
        final fab = find.byType(FloatingActionButton);
        if (fab.evaluate().isNotEmpty) {
          await tester.tap(fab.first);
        } else {
          await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
        }
        await _shot(tester, '3-editor-$suffix');
      }
    },
    brightness: brightness,
    size: size,
    textScale: textScale,
    prefs: _off ? const <String, Object>{} : _vispera,
  );
}

void main() {
  if (!_capture) {
    test('las capturas de Víspera solo se hacen a petición', () {});
    return;
  }
  setUpAll(() async {
    await _icons();
    await loadInter();
  });
  screenTest('captura del bloqueo con PIN', (tester, phone) async {
    await seedSample(tester, phone, pin: true);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: phone.container,
        child: RepaintBoundary(key: _boundary, child: const RegalosApp()),
      ),
    );
    await tester.runAsync(
      () => phone.container.read(lockControllerProvider.notifier).lockNow(),
    );
    await _shot(tester, '17-bloqueo-claro');
  }, prefs: _off ? const <String, Object>{} : _vispera);
  _scenes('claro');
  _scenes('oscuro', brightness: Brightness.dark);
  _scenes('grande', textScale: 1.3);
  _scenes('apaisado', size: const Size(844, 390));
  _scenes(
    'tableta',
    size: const Size(800, 1280),
    only: [
      '1-inicio',
      '2-persona',
      '4-reparto',
      '6-ajustes',
      '8-ocasiones',
      '11-detalle-tio',
    ],
  );
  _scenes(
    'tableta-apaisada',
    size: const Size(1280, 800),
    only: ['1-inicio', '5-ocasion'],
  );
  _scenes(
    'tableta-oscuro',
    brightness: Brightness.dark,
    size: const Size(1024, 768),
    only: ['1-inicio'],
  );
}
