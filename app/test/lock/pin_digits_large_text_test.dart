// QA 1.0.16: apaisado con la letra a 2x los dígitos del PIN salían cortados
// dentro de las teclas de 50 dp.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/lock/presentation/pin_pad.dart';

import '../helpers/fonts.dart';
import '../helpers/pump_app.dart';

void main() {
  setUpAll(loadInter);

  for (final scale in const [2.0, 3.1]) {
    testWidgets(
      'apaisado, letra $scale: cada dígito se ve entero en su tecla',
      (tester) async {
        await pumpThemed(
          tester,
          Center(
            child: PinLayoutScope(
              sideBySide: true,
              child: PinPad(onDigit: (_) {}, onBackspace: () {}),
            ),
          ),
          textScale: scale,
          surfaceSize: const Size(800, 360),
        );
        await tester.pumpAndSettle();
        for (var d = 0; d <= 9; d++) {
          final digit = find.text('$d');
          final paragraph = tester.renderObject<RenderParagraph>(digit);
          // Nada del texto queda fuera de su propio hueco...
          expect(
            paragraph.textSize.height,
            lessThanOrEqualTo(paragraph.size.height + 0.5),
            reason: '$d',
          );
          // ...ni el hueco fuera de la tecla.
          final key = tester.getRect(
            find.ancestor(of: digit, matching: find.byType(InkWell)),
          );
          final rect = tester.getRect(digit);
          expect(key.height, 50);
          expect(rect.top, greaterThanOrEqualTo(key.top), reason: '$d');
          expect(rect.bottom, lessThanOrEqualTo(key.bottom), reason: '$d');
        }
        expect(tester.takeException(), isNull);
      },
    );
  }
}
