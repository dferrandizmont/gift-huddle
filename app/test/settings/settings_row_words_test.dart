// Las filas de Ajustes no parten una palabra del título: si el título y el
// valor de la derecha no caben lado a lado, el valor baja bajo el título.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/widgets/settings_row.dart';

import '../helpers/fonts.dart';
import '../helpers/screens.dart';

/// Las líneas que ocupa el texto [finder].
int _lines(WidgetTester tester, Finder finder) {
  final paragraph = tester.renderObject<RenderParagraph>(
    find.descendant(of: finder, matching: find.byType(RichText)).first,
  );
  final text = paragraph.text.toPlainText();
  return paragraph
      .getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: text.length),
      )
      .map((box) => box.top.round())
      .toSet()
      .length;
}

void main() {
  setUpAll(loadInter);

  for (final width in [320.0, 360.0, 412.0]) {
    for (final scale in [1.0, 1.3]) {
      screenTest(
        '«Apariencia» entera en una línea a ${width.round()} ×$scale',
        (tester, phone) async {
          await seedSample(tester, phone);
          await pumpRegalos(tester, phone);
          phone.container.read(routerProvider).go('/settings');
          await settle(tester);
          final title = find.descendant(
            of: find.byType(SettingsRow),
            matching: find.text('Apariencia'),
          );
          await tester.scrollUntilVisible(
            title,
            200,
            scrollable: find.byType(Scrollable).first,
          );
          await settle(tester);
          expect(_lines(tester, title), 1);
          expect(tester.takeException(), isNull);
        },
        size: Size(width, 780),
        textScale: scale,
      );
    }
  }
}
