import 'package:flutter/material.dart';

import 'dash_path.dart';

/// Marco de trazo discontinuo («nada aún», «sin asignar»).
class DashedBox extends StatelessWidget {
  const DashedBox({
    super.key,
    required this.color,
    required this.child,
    this.radius = 8,
    this.strokeWidth = 1.5,
  });

  final Color color;
  final Widget child;
  final double radius;
  final double strokeWidth;

  @override
  Widget build(BuildContext context) => CustomPaint(
    foregroundPainter: _DashedBoxPainter(color, radius, strokeWidth),
    child: child,
  );
}

class _DashedBoxPainter extends CustomPainter {
  const _DashedBoxPainter(this.color, this.radius, this.strokeWidth);

  final Color color;
  final double radius;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawPath(
      dashedPath(
        (DashedBox, size, radius, strokeWidth),
        () {
          final inset = strokeWidth / 2;
          return Path()..addRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(
                inset,
                inset,
                size.width - strokeWidth,
                size.height - strokeWidth,
              ),
              Radius.circular(radius),
            ),
          );
        },
        dash: 4,
        gap: 3,
      ),
      Paint()
        ..style = PaintingStyle.stroke
        ..color = color
        ..strokeWidth = strokeWidth,
    );
  }

  @override
  bool shouldRepaint(_DashedBoxPainter old) =>
      old.color != color ||
      old.radius != radius ||
      old.strokeWidth != strokeWidth;
}
