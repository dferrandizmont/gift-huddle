import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/motion/slide_scale.dart';

/// Un hijo que cuenta cuántas veces se monta y se construye.
class _Probe extends StatefulWidget {
  const _Probe({required this.onTap});

  static int mounts = 0;
  static int builds = 0;
  final VoidCallback onTap;

  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe> {
  @override
  void initState() {
    super.initState();
    _Probe.mounts++;
  }

  @override
  Widget build(BuildContext context) {
    _Probe.builds++;
    return GestureDetector(
      key: const ValueKey<String>('probe'),
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      child: const SizedBox(width: 100, height: 40),
    );
  }
}

void main() {
  testWidgets(
    'sigue a la animación como `Transform`, sin reconstruir ni volver '
    'a montar al hijo',
    (tester) async {
      _Probe.mounts = _Probe.builds = 0;
      var taps = 0;
      final c = AnimationController(
        vsync: tester,
        duration: const Duration(milliseconds: 100),
      );
      addTearDown(c.dispose);
      double dy(double v) => 8 * (1 - v);
      double scale(double v) => 0.5 + 0.5 * v;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            children: [
              Align(
                alignment: Alignment.topLeft,
                child: SlideScale(
                  animation: c,
                  dy: dy,
                  scale: scale,
                  child: _Probe(onTap: () => taps++),
                ),
              ),
              Align(
                alignment: Alignment.topRight,
                child: AnimatedBuilder(
                  animation: c,
                  builder: (context, child) => Transform.translate(
                    offset: Offset(0, dy(c.value)),
                    child: Transform.scale(scale: scale(c.value), child: child),
                  ),
                  child: const SizedBox(
                    key: ValueKey<String>('twin'),
                    width: 100,
                    height: 40,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      Rect rect(String key) =>
          tester.getRect(find.byKey(ValueKey<String>(key)));
      void same() {
        final twin = rect('twin').shift(const Offset(-700, 0));
        expect(rect('probe').left, moreOrLessEquals(twin.left));
        expect(rect('probe').top, moreOrLessEquals(twin.top));
        expect(rect('probe').right, moreOrLessEquals(twin.right));
        expect(rect('probe').bottom, moreOrLessEquals(twin.bottom));
      }

      same();
      // Los toques van a donde se ve: encogido, el borde no es del hijo.
      await tester.tapAt(const Offset(4, 4));
      expect(taps, 0);
      await tester.tapAt(rect('probe').center);
      expect(taps, 1);

      c.forward();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      same();
      await tester.pumpAndSettle();
      same();
      expect(rect('probe'), const Rect.fromLTWH(0, 0, 100, 40));
      await tester.tapAt(const Offset(4, 4));
      expect(taps, 2);
      expect(_Probe.mounts, 1);
      expect(_Probe.builds, 1);
    },
  );
}
