import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/motion/flat_fade.dart';
import 'package:regalos/features/family/presentation/reparto_flight.dart';

/// Las opacidades de los [FlatFade] (fundidos sin capa) que envuelven a
/// [finder]: se miran junto a las de `Opacity` y `FadeTransition`.
Iterable<double> flatFadeOpacitiesAbove(WidgetTester tester, Finder finder) =>
    tester
        .widgetList<FlatFade>(
          find.ancestor(of: finder, matching: find.byType(FlatFade)),
        )
        .map((f) => f.opacity.value);

/// La opacidad de cada una de las [anchors] de Reparto (0: espera oculta a lo
/// que vuela hasta ella).
Iterable<double> anchorOpacities(Finder anchors) sync* {
  for (final element in anchors.evaluate()) {
    Element? child;
    element.visitChildren((e) => child = e);
    if (child?.widget case FlatFade(:final opacity)) {
      yield opacity.value;
    }
  }
}

/// Las opacidades de las anclas de Reparto que envuelven a [finder].
Iterable<double> anchorOpacitiesAbove(Finder finder) => anchorOpacities(
  find.ancestor(of: finder, matching: find.byType(RepartoAnchor)),
);
