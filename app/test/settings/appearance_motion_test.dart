import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/tablet.dart';
import 'appearance_test.dart' show mountAppearance;

/// Posición horizontal (−1 a 1) del recuadro que se desliza en el selector de
/// tema.
double _boxX(WidgetTester tester) => tester
    .widget<FractionallySizedBox>(find.byKey(const ValueKey('theme-box')))
    .alignment
    .resolve(TextDirection.ltr)
    .x;

/// El marco de la casilla [color], o `null` si no tiene.
Finder _ring(String color) =>
    find.byKey(ValueKey<String>('swatch-ring-$color'));

/// Lo que el marco sobresale de la casilla (de 0 a 4).
double _ringGrow(WidgetTester tester, String color) =>
    -tester.widget<Positioned>(_ring(color)).left!;

double _ringAlpha(WidgetTester tester, String color) {
  final box = tester.widget<DecoratedBox>(
    find.descendant(of: _ring(color), matching: find.byType(DecoratedBox)),
  );
  return ((box.decoration as BoxDecoration).border! as Border).top.color.a;
}

void main() {
  group('Apariencia: movimiento', () {
    testWidgets('el recuadro del tema viaja con muelle hasta el segmento', (
      tester,
    ) async {
      await mountAppearance(tester);
      expect(_boxX(tester), -1);

      await tester.tap(find.text('Dark'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      final mid = _boxX(tester);
      expect(mid, greaterThan(-1));
      expect(mid, lessThan(1));

      await tester.pumpAndSettle();
      expect(_boxX(tester), 1);
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('en la vista ancha (dos paneles) el recuadro también viaja', (
      tester,
    ) async {
      await mountAppearance(tester, size: kTabletLandscape);
      expect(_boxX(tester), -1);

      await tester.tap(find.text('Light'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(_boxX(tester), inExclusiveRange(-1, 0));
      await tester.pumpAndSettle();
      expect(_boxX(tester), 0);
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('el color elegido ajusta su marco y suelta el anterior', (
      tester,
    ) async {
      await mountAppearance(tester);
      expect(_ring('lavender'), findsOneWidget);
      expect(_ring('sage'), findsNothing);

      await tester.tap(find.bySemanticsLabel('Sage'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      // A mitad de camino el marco del nuevo ya existe pero no está entero.
      expect(_ringGrow(tester, 'sage'), inExclusiveRange(0, 4));

      await tester.pumpAndSettle();
      expect(_ringGrow(tester, 'sage'), 4);
      expect(_ring('lavender'), findsNothing);
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('con «Reducir movimiento», saltar de un extremo al otro no '
        'enciende el segmento del medio', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await mountAppearance(tester);
      double fill(int i) =>
          tester.widget<Opacity>(find.byKey(ValueKey('theme-fill-$i'))).opacity;
      expect(fill(0), 1);

      await tester.tap(find.text('Dark'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 75));
      expect(fill(1), 0);
      expect(fill(0), inExclusiveRange(0, 1));
      expect(fill(2), inExclusiveRange(0, 1));
      // El que se va y el que llega suman uno: se cruzan, no parpadean.
      expect(fill(0) + fill(2), closeTo(1, 0.01));
      await tester.pumpAndSettle();
      expect(fill(2), 1);
      expect(fill(0), 0);
    });

    testWidgets('con «Reducir movimiento» el marco no crece: solo cambia su '
        'alfa', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await mountAppearance(tester);
      await tester.tap(find.bySemanticsLabel('Sage'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      // El tamaño del marco ya es el definitivo...
      expect(_ringGrow(tester, 'sage'), 4);
      // ...y solo su color está a medio camino.
      expect(_ringAlpha(tester, 'sage'), inExclusiveRange(0, 1));
      await tester.pumpAndSettle();
      expect(_ringAlpha(tester, 'sage'), 1);
    });

    testWidgets('con «Reducir movimiento» el recuadro no viaja y no quedan '
        'animaciones', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await mountAppearance(tester);
      expect(find.byKey(const ValueKey('theme-box')), findsNothing);

      await tester.tap(find.text('Dark'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(tester.hasRunningAnimations, isFalse);
      // El color elegido sigue marcado.
      expect(_ring('lavender'), findsOneWidget);
    });
  });
}
