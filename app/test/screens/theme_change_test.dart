// Al pasar de claro a oscuro saltaba la aserción «elevation >= 0.0» en el botón
// de añadir (iOS, 1.0.19): el muelle del tema se pasa de largo.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/fonts.dart';
import '../helpers/screens.dart';

void main() {
  setUpAll(loadInter);

  screenTest(
    'de claro a oscuro y vuelta, fotograma a fotograma, sin aserciones',
    (tester, phone) async {
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      expect(find.byType(FloatingActionButton), findsOneWidget);

      for (final next in [Brightness.dark, Brightness.light]) {
        tester.platformDispatcher.platformBrightnessTestValue = next;
        for (var i = 0; i < 90; i++) {
          await tester.pump(const Duration(milliseconds: 8));
          expect(tester.takeException(), isNull, reason: '$next, $i');
        }
      }
    },
  );
}
