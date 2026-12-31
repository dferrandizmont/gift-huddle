// Capturas de la portada de «Víspera» por ocasión y de Ocasiones, en claro y
// en oscuro, con un mosaico de cada.
//
// No corre con el resto de pruebas:
//   flutter test test/screens/vispera_occasions_capture_test.dart \
//     --dart-define=CAPTURE=true --dart-define=CAPTURE_DIR=<carpeta>
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/app.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/features/people/presentation/vispera_gift_art.dart';

import '../helpers/every_kind.dart';
import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart' show FakePhone;
import '../helpers/screens.dart';

const bool _capture = bool.fromEnvironment('CAPTURE');
const String _dir = String.fromEnvironment(
  'CAPTURE_DIR',
  defaultValue: 'build/screens/vispera-ocasiones',
);

final GlobalKey _boundary = GlobalKey();

Future<void> _materialIcons() async {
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

Future<void> _app(WidgetTester tester, FakePhone phone) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: phone.container,
      child: RepaintBoundary(key: _boundary, child: const RegalosApp()),
    ),
  );
  await settle(tester);
}

/// Las imágenes de [names], una al lado de otra en filas de [columns].
Future<void> _mosaic(
  WidgetTester tester,
  String out,
  List<String> names, {
  required Color background,
  int columns = 4,
}) async {
  await tester.runAsync(() async {
    final images = <ui.Image>[];
    for (final name in names) {
      final codec = await ui.instantiateImageCodec(
        await File('$_dir/$name.png').readAsBytes(),
      );
      images.add((await codec.getNextFrame()).image);
    }
    const gap = 24.0;
    final w = images.first.width.toDouble();
    final h = images.first.height.toDouble();
    final rows = (images.length / columns).ceil();
    final width = columns * w + (columns + 1) * gap;
    final height = rows * h + (rows + 1) * gap;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..drawRect(
        Rect.fromLTWH(0, 0, width, height),
        Paint()..color = background,
      );
    for (final (i, image) in images.indexed) {
      canvas.drawImage(
        image,
        Offset(
          gap + (i % columns) * (w + gap),
          gap + (i ~/ columns) * (h + gap),
        ),
        Paint(),
      );
    }
    final mosaic = await recorder.endRecording().toImage(
      width.round(),
      height.round(),
    );
    final data = await mosaic.toByteData(format: ui.ImageByteFormat.png);
    await File('$_dir/$out.png').writeAsBytes(data!.buffer.asUint8List());
  });
}

void main() {
  if (!_capture) {
    test('las capturas por ocasión solo se hacen a petición', () {});
    return;
  }
  setUpAll(() async {
    await _materialIcons();
    await loadInter();
  });

  for (final brightness in Brightness.values) {
    final mode = brightness == Brightness.dark ? 'oscuro' : 'claro';
    screenTest(
      'portadas y Ocasiones en $mode',
      (tester, phone) async {
        await seedEveryKind(tester, phone);
        await _app(tester, phone);
        phone.container.read(routerProvider).go('/people');
        await settle(tester);
        final pages = find.byKey(const ValueKey<String>('vispera-pages'));
        final controller = tester
            .widget<SingleChildScrollView>(pages)
            .controller!;
        final ids = [
          for (final element in find.byType(VisperaGiftArt).evaluate())
            (element.widget as VisperaGiftArt).look!.id,
        ];
        final width = tester.getSize(pages).width;
        final names = <String>[];
        for (final (i, id) in ids.indexed) {
          controller.jumpTo(i * width);
          await _shot(tester, '$mode-$id');
          if (!names.contains('$mode-$id')) names.add('$mode-$id');
        }
        tester.view.physicalSize = const Size(390, 3000);
        phone.container.read(routerProvider).go('/occasions');
        await _shot(tester, '$mode-ocasiones');
        final background = brightness == Brightness.dark
            ? const Color(0xFF3A3F3D)
            : const Color(0xFFB9C2BD);
        final first = [
          for (final id in [
            'christmas',
            'tio',
            'kings',
            'birthday',
            'chineseNewYear',
          ])
            '$mode-$id',
        ];
        await _mosaic(
          tester,
          'mosaico-$mode',
          first,
          background: background,
          columns: 5,
        );
        await _mosaic(
          tester,
          'mosaico-$mode-todas',
          names,
          background: background,
          columns: 7,
        );
      },
      brightness: brightness,
      prefs: const {
        'appearance.visperaUnlocked': true,
        'appearance.accent': 'vispera',
      },
    );
  }
}
