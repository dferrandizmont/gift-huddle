import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/widgets/dashed_box.dart';
import 'package:regalos/core/widgets/stroke_icon.dart';

/// Los píxeles de lo que pinta [paint] en 120 × 80.
Future<Uint8List> _pixels(void Function(Canvas canvas) paint) async {
  final recorder = ui.PictureRecorder();
  paint(Canvas(recorder));
  final image = await recorder.endRecording().toImage(120, 80);
  final data = await image.toByteData();
  image.dispose();
  return data!.buffer.asUint8List();
}

/// Comprueba que [now] y [before] enseñan lo mismo: la misma tinta en los
/// mismos píxeles. El pintor de las pruebas suaviza de otra forma el borde de
/// un trazo con muchas rayas (una fracción de píxel); el del móvil, igual.
void _expectSameInk(Uint8List now, Uint8List before) {
  var nowInk = 0;
  var beforeInk = 0;
  for (var i = 3; i < now.length; i += 4) {
    nowInk += now[i];
    beforeInk += before[i];
  }
  expect(nowInk, greaterThan(0));
  expect(nowInk, closeTo(beforeInk, beforeInk * 0.04));
  expect(_maxDifference(now, before), lessThan(80));
}

int _maxDifference(Uint8List a, Uint8List b) {
  var max = 0;
  for (var i = 0; i < a.length; i++) {
    max = math.max(max, (a[i] - b[i]).abs());
  }
  return max;
}

/// Como se pintaba antes: cada raya con su `drawPath`.
void _oneByOne(
  Canvas canvas,
  Path outline,
  Paint paint,
  double dash,
  double gap,
) {
  for (final metric in outline.computeMetrics()) {
    for (var d = 0.0; d < metric.length; d += dash + gap) {
      canvas.drawPath(
        metric.extractPath(d, (d + dash).clamp(0.0, metric.length)),
        paint,
      );
    }
  }
}

void main() {
  Paint stroke(double width) => Paint()
    ..style = PaintingStyle.stroke
    ..color = const Color(0xFF3B5B7A)
    ..strokeWidth = width;

  testWidgets('el marco discontinuo se ve igual que raya a raya, en un solo '
      'trazo', (tester) async {
    const box = DashedBox(
      color: Color(0xFF3B5B7A),
      strokeWidth: 1.2,
      child: SizedBox(width: 68, height: 48),
    );
    await tester.pumpWidget(const Center(child: box));
    expect(
      tester.renderObject(find.byType(CustomPaint)),
      paintsExactlyCountTimes(#drawPath, 1),
    );
    final painter = tester
        .widget<CustomPaint>(find.byType(CustomPaint))
        .foregroundPainter!;
    await tester.runAsync(() async {
      const size = Size(68, 48);
      final now = await _pixels((c) => painter.paint(c, size));
      final before = await _pixels(
        (c) => _oneByOne(
          c,
          Path()..addRRect(
            RRect.fromRectAndRadius(
              const Rect.fromLTWH(0.6, 0.6, 66.8, 46.8),
              const Radius.circular(8),
            ),
          ),
          stroke(1.2),
          4,
          3,
        ),
      );
      _expectSameInk(now, before);
      // Otra medida no reutiliza el trazo de la primera.
      final other = await _pixels((c) => painter.paint(c, const Size(40, 48)));
      expect(_maxDifference(now, other), greaterThan(100));
    });
  });

  testWidgets('el círculo discontinuo se ve igual que raya a raya', (
    tester,
  ) async {
    await tester.runAsync(() async {
      const center = Offset(20, 20);
      final now = await _pixels(
        (c) => paintDashedCircle(
          c,
          center: center,
          radius: 9,
          paint: stroke(1.6),
          dash: 3,
          gap: 3,
        ),
      );
      final before = await _pixels(
        (c) => _oneByOne(
          c,
          Path()..addArc(
            Rect.fromCircle(center: center, radius: 9),
            0,
            2 * math.pi,
          ),
          stroke(1.6),
          3,
          3,
        ),
      );
      _expectSameInk(now, before);
    });
  });
}
