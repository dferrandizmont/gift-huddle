// QA 1.0.9, m1: con la letra a 1,5× la franja «Sorpresas» de la propia
// persona en Reparto salía «Sor…». Ahora se encoge hasta leerse entera.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/widgets/secret_block.dart';

import '../helpers/fonts.dart';
import '../helpers/pump_app.dart';

void main() {
  setUpAll(loadInter);

  for (final scale in [1.5, 2.0]) {
    for (final width in [67.0, 52.0]) {
      for (final title in ['Surprises', 'Sorpresas', 'Sorpreses']) {
        testWidgets('«$title» se lee entera en $width, letra $scale', (
          tester,
        ) async {
          await pumpThemed(
            tester,
            Center(
              child: SizedBox(
                width: width,
                height: 56,
                child: SecretStrip(shown: true, name: 'Nora', title: title),
              ),
            ),
            textScale: scale,
          );
          await tester.pumpAndSettle();
          final finder = find.descendant(
            of: find.byType(SecretStrip),
            matching: find.text(title),
          );
          expect(finder, findsOneWidget);
          // Sin «…»: el título entero, encogido, y dentro de la franja.
          expect(
            tester.widget<Text>(finder).overflow,
            isNot(TextOverflow.ellipsis),
          );
          final strip = tester.getRect(find.byType(SecretStrip));
          final painted = tester.getRect(finder);
          expect(painted.left, greaterThanOrEqualTo(strip.left - 0.5));
          expect(painted.right, lessThanOrEqualTo(strip.right + 0.5));
          expect(
            tester.renderObject<RenderParagraph>(finder).didExceedMaxLines,
            isFalse,
          );
          expect(tester.takeException(), isNull);
        });
      }
    }
  }
}
