// QA iOS 1.0.17 (F4): en un iPad con la letra de accesibilidad más grande, el
// título del PIN se partía dentro de una palabra, «Personas» tocaba el «+» y
// en horizontal había que desplazar para llegar del 7 al 0.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/widgets/screen_header.dart';
import 'package:regalos/features/gifts/presentation/person_list_screen.dart';
import 'package:regalos/features/lock/presentation/pin_pad.dart';

import '../helpers/fonts.dart';
import '../helpers/screens.dart';
import '../lock/lock_tablet_test.dart' show pumpLocked;

const _portrait = Size(820, 1180);
const _landscape = Size(1180, 820);
const _huge = 3.1;

/// Que ninguna palabra de [text] esté partida entre dos líneas.
void _expectWholeWords(WidgetTester tester, String text) {
  final paragraph = tester.renderObject<RenderParagraph>(
    find.descendant(of: find.text(text), matching: find.byType(RichText)),
  );
  var start = 0;
  for (final word in text.split(' ')) {
    final boxes = paragraph.getBoxesForSelection(
      TextSelection(baseOffset: start, extentOffset: start + word.length),
    );
    expect(
      {for (final box in boxes) box.top.round()},
      hasLength(1),
      reason: '«$word» partida',
    );
    start += word.length + 1;
  }
}

/// Las doce teclas enteras a la vista, sin desplazar.
void _expectWholePad(WidgetTester tester, Size size) {
  for (final digit in '1234567890'.split('')) {
    final key = tester.getRect(
      find
          .ancestor(
            of: find.descendant(
              of: find.byType(PinPad),
              matching: find.text(digit),
            ),
            matching: find.byType(InkWell),
          )
          .first,
    );
    expect(key.bottom, lessThanOrEqualTo(size.height), reason: digit);
    expect(key.top, greaterThanOrEqualTo(0), reason: digit);
  }
}

void main() {
  setUpAll(loadInter);

  for (final size in [_portrait, _landscape]) {
    final name = size == _portrait ? 'vertical' : 'horizontal';

    screenTest(
      'iPad en $name con la letra enorme: el título del PIN no parte palabras',
      (tester, phone) async {
        await pumpLocked(tester, phone);
        _expectWholeWords(tester, 'Introduce tu PIN');
        expect(tester.takeException(), isNull);
      },
      size: size,
      textScale: _huge,
    );

    screenTest(
      'iPad en $name con la letra enorme: «Personas» no toca sus botones',
      (tester, phone) async {
        await seedSample(tester, phone);
        await pumpRegalos(tester, phone);
        final header = find.ancestor(
          of: find.text('Personas'),
          matching: find.byType(ScreenHeader),
        );
        final title = tester.getRect(
          find.descendant(of: header, matching: find.text('Personas')),
        );
        final buttons = find.descendant(
          of: header,
          matching: find.byWidgetPredicate((w) => w is InkResponse),
        );
        final left = [
          for (var i = 0; i < buttons.evaluate().length; i++)
            tester.getRect(buttons.at(i)).left,
        ].reduce((a, b) => a < b ? a : b);
        expect(left - title.right, greaterThanOrEqualTo(8));
        expect(
          tester
              .renderObject<RenderParagraph>(
                find.descendant(
                  of: find.descendant(
                    of: header,
                    matching: find.text('Personas'),
                  ),
                  matching: find.byType(RichText),
                ),
              )
              .didExceedMaxLines,
          isFalse,
        );
        expect(tester.takeException(), isNull);
      },
      size: size,
      textScale: _huge,
    );
  }

  screenTest(
    'iPad en horizontal con la letra enorme: los regalos de la persona se ven',
    (tester, phone) async {
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(
        find.text('Patinete'),
        300,
        scrollable: find
            .descendant(
              of: find.byType(PersonListScreen),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(find.text('Patinete').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    size: _landscape,
    textScale: _huge,
  );

  screenTest(
    'iPad en horizontal con la letra enorme: se llega a todas las teclas sin '
    'desplazar y el PIN abre',
    (tester, phone) async {
      await pumpLocked(tester, phone);
      _expectWholePad(tester, _landscape);
      expect(tester.takeException(), isNull);
    },
    size: _landscape,
    textScale: _huge,
  );
}
