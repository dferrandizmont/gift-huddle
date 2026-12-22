import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/motion/flat_fade.dart';

/// Las opacidades de los [FlatFade] (fundidos sin capa) que envuelven a
/// [finder]: se miran junto a las de `Opacity` y `FadeTransition`.
Iterable<double> flatFadeOpacitiesAbove(WidgetTester tester, Finder finder) =>
    tester
        .widgetList<FlatFade>(
          find.ancestor(of: finder, matching: find.byType(FlatFade)),
        )
        .map((f) => f.opacity.value);
