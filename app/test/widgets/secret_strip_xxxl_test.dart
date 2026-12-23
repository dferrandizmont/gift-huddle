// QA 1.0.16 (iPad apaisado, letra de accesibilidad XXXL): «Surprises» en la
// franja de la propia persona se partía en «Surprise / s» y perdía el candado.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/widgets/secret_block.dart';
import 'package:regalos/core/widgets/stroke_icon.dart';

import '../helpers/fonts.dart';
import '../helpers/pump_app.dart';

void main() {
  setUpAll(loadInter);

  for (final title in ['Surprises', 'Sorpresas', 'Sorpreses']) {
    testWidgets('«$title» no se parte y conserva el candado, letra 3,1', (
      tester,
    ) async {
      // De una franja estrecha a la de un iPad, de 2 en 2: el corte salía
      // justo donde la palabra medida cabía y la pintada no.
      for (var width = 120.0; width <= 330; width += 2) {
        await pumpThemed(
          tester,
          Center(
            child: SizedBox(
              width: width,
              height: 60,
              child: SecretStrip(shown: true, name: 'Nora', title: title),
            ),
          ),
          textScale: 3.1,
        );
        await tester.pumpAndSettle();
        final finder = find.descendant(
          of: find.byType(SecretStrip),
          matching: find.text(title),
        );
        final paragraph = tester.renderObject<RenderParagraph>(finder);
        final lines = paragraph
            .getBoxesForSelection(
              TextSelection(baseOffset: 0, extentOffset: title.length),
            )
            .map((b) => b.top.round())
            .toSet();
        expect(lines, hasLength(1), reason: 'ancho $width');
        expect(paragraph.didExceedMaxLines, isFalse, reason: 'ancho $width');
        expect(
          find.descendant(
            of: find.byType(SecretStrip),
            matching: find.byType(StrokeIcon),
          ),
          findsOneWidget,
          reason: 'candado, ancho $width',
        );
        expect(tester.takeException(), isNull, reason: 'ancho $width');
      }
    });
  }
}
