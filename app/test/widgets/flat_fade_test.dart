import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/motion/flat_fade.dart';
import 'package:regalos/core/motion/rolling_number.dart';
import 'package:regalos/core/motion/stagger.dart';
import 'package:regalos/core/theme/theme.dart';

import '../helpers/pump_app.dart';

const Key _shot = ValueKey<String>('shot');

/// Los píxeles (RGBA) de lo que hay bajo [_shot].
Future<Uint8List> _pixels(WidgetTester tester) async {
  final box = tester.renderObject<RenderRepaintBoundary>(find.byKey(_shot));
  final bytes = await tester.runAsync(() async {
    final image = await box.toImage();
    final data = await image.toByteData();
    image.dispose();
    return data!.buffer.asUint8List();
  });
  return bytes!;
}

int _maxDifference(Uint8List a, Uint8List b) {
  expect(a.length, b.length);
  var max = 0;
  for (var i = 0; i < a.length; i++) {
    final d = (a[i] - b[i]).abs();
    if (d > max) {
      max = d;
    }
  }
  return max;
}

/// Las capas de opacidad a medias que hay en pantalla.
int _partialOpacityLayers(WidgetTester tester) {
  var count = 0;
  void walk(Layer? layer) {
    if (layer is OpacityLayer) {
      final alpha = layer.alpha ?? 255;
      if (alpha > 0 && alpha < 255) {
        count++;
      }
    }
    if (layer is ContainerLayer) {
      for (var c = layer.firstChild; c != null; c = c.nextSibling) {
        walk(c);
      }
    }
  }

  walk(tester.binding.renderViews.first.debugLayer);
  return count;
}

/// Un contenido con texto, formas de color, bordes y algo translúcido.
Widget _content(RegalosTokens t) => SizedBox(
  width: 200,
  height: 80,
  child: Stack(
    children: [
      Positioned.fill(
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border.all(color: t.separator),
            borderRadius: BorderRadius.circular(8),
          ),
        ),
      ),
      Positioned(
        left: 8,
        top: 8,
        child: ColoredBox(
          color: t.soft,
          child: const SizedBox.square(dimension: 40),
        ),
      ),
      Positioned(
        left: 30,
        top: 30,
        child: ColoredBox(
          color: t.ink.withValues(alpha: 0.4),
          child: const SizedBox.square(dimension: 40),
        ),
      ),
      Positioned(
        left: 80,
        top: 20,
        child: Text('Aritz 45 €', style: t.styles.rowTitle),
      ),
    ],
  ),
);

/// Cuenta las veces que se pinta.
class _CountingPainter extends CustomPainter {
  _CountingPainter(this.counts, this.name);

  final Map<String, int> counts;
  final String name;

  @override
  void paint(Canvas canvas, Size size) {
    counts[name] = (counts[name] ?? 0) + 1;
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFF336699),
    );
  }

  @override
  bool shouldRepaint(_CountingPainter old) => false;
}

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('pinta lo mismo que FadeTransition (${brightness.name})', (
      tester,
    ) async {
      Future<Uint8List> render(double alpha, {required bool flat}) async {
        await pumpThemed(
          tester,
          Builder(
            builder: (context) {
              final t = RegalosTokens.of(context);
              final opacity = AlwaysStoppedAnimation<double>(alpha);
              return Center(
                child: RepaintBoundary(
                  key: _shot,
                  child: ColoredBox(
                    color: t.bg,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: flat
                          ? FlatFade(
                              opacity: opacity,
                              color: t.bg,
                              child: _content(t),
                            )
                          : FadeTransition(
                              opacity: opacity,
                              child: _content(t),
                            ),
                    ),
                  ),
                ),
              );
            },
          ),
          brightness: brightness,
        );
        return _pixels(tester);
      }

      for (final alpha in [0.0, 0.05, 0.25, 0.5, 0.75, 0.95, 1.0]) {
        final layer = await render(alpha, flat: false);
        final flat = await render(alpha, flat: true);
        expect(
          _maxDifference(layer, flat),
          lessThanOrEqualTo(2),
          reason: 'alfa $alpha',
        );
      }
    });
  }

  testWidgets('a 0 no se toca para el lector de pantalla; sin color o bajo un '
      'FlatBackdrop no liso funde con capa', (tester) async {
    final semantics = tester.ensureSemantics();
    Future<void> pump(double alpha, {Color? color, bool flat = true}) =>
        tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: FlatBackdrop(
              flat: flat,
              child: Center(
                child: FlatFade(
                  opacity: AlwaysStoppedAnimation<double>(alpha),
                  color: color,
                  child: const Text('uno'),
                ),
              ),
            ),
          ),
        );

    const white = Color(0xFFFFFFFF);
    await pump(0, color: white);
    expect(find.bySemanticsLabel('uno'), findsNothing);
    await pump(0.5, color: white);
    expect(find.bySemanticsLabel('uno'), findsOneWidget);
    expect(_partialOpacityLayers(tester), 0);
    await pump(0.5);
    expect(_partialOpacityLayers(tester), 1);
    await pump(0.5, color: white, flat: false);
    expect(_partialOpacityLayers(tester), 1);
    await pump(1, color: white, flat: false);
    expect(_partialOpacityLayers(tester), 0);
    semantics.dispose();
  });

  testWidgets('los bordes de una cifra que rueda son los del ShaderMask, sin '
      'capa', (tester) async {
    const soft = Color(0xFFE6E0F8);
    Future<Uint8List> render(Color? background, int ms) async {
      await pumpThemed(
        tester,
        Center(
          child: RepaintBoundary(
            key: _shot,
            child: ColoredBox(
              color: soft,
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: RollingNumber(
                  key: ValueKey<String>('$background $ms'),
                  value: 58,
                  rollFromEmpty: true,
                  background: background,
                  style: const TextStyle(fontSize: 56, height: 1.1),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(Duration(milliseconds: ms));
      return _pixels(tester);
    }

    for (final ms in [40, 90, 160]) {
      final masked = await render(null, ms);
      final covered = await render(soft, ms);
      // Sin capa, el borde de algún glifo se suaviza de otra manera: unos
      // pocos píxeles sueltos, nunca una franja.
      var different = 0;
      for (var i = 0; i < masked.length; i += 4) {
        if ((masked[i] - covered[i]).abs() > 2) {
          different++;
        }
      }
      expect(different, lessThan(20), reason: '$ms ms');
    }
    await tester.pumpAndSettle();
  });

  testWidgets('en la entrada escalonada cada fila se pinta una vez, sin capas '
      'de opacidad, y en reposo no queda el límite de fuera', (tester) async {
    final paints = <String, int>{};
    await pumpThemed(
      tester,
      Builder(
        builder: (context) => StaggerScope(
          color: RegalosTokens.of(context).bg,
          child: Column(
            children: [
              for (var i = 0; i < 4; i++)
                StaggerItem(
                  index: i,
                  child: CustomPaint(
                    size: const Size(200, 40),
                    painter: _CountingPainter(paints, 'fila $i'),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    final boundaries = <int>[];
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(_partialOpacityLayers(tester), 0);
      boundaries.add(_offsetLayers(tester));
    }
    await tester.pumpAndSettle();
    expect(paints, {for (var i = 0; i < 4; i++) 'fila $i': 1});
    // Durante la entrada, dos capas por fila; después, una.
    final peak = boundaries.reduce((a, b) => a > b ? a : b);
    expect(peak - _offsetLayers(tester), 4);
  });
}

/// Cuántas capas de desplazamiento (una por límite de repintado) hay.
int _offsetLayers(WidgetTester tester) {
  var count = 0;
  void walk(Layer? layer) {
    if (layer is OffsetLayer) {
      count++;
    }
    if (layer is ContainerLayer) {
      for (var c = layer.firstChild; c != null; c = c.nextSibling) {
        walk(c);
      }
    }
  }

  walk(tester.binding.renderViews.first.debugLayer);
  return count;
}
