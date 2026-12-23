// Personas en el teléfono: la tarjeta de «Próximas ocasiones» es baja para que
// la lista se vea desde el principio; en una tablet sigue como estaba.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/widgets/occasion_countdown_card.dart';
import 'package:regalos/core/widgets/regalos_nav_bar.dart';

import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';
import '../helpers/tablet.dart';

Future<void> _open(WidgetTester tester, FakePhone phone) async {
  await seedSample(tester, phone);
  await tester.runAsync(() async {
    for (var i = 0; i < 8; i++) {
      await familyOf(phone).upsertRecipient(
        Recipient(
          id: 'more$i',
          name: 'Persona ${i + 1}',
          colorIndex: i % 6,
          archived: false,
        ),
      );
    }
  });
  await pumpRegalos(tester, phone);
}

/// Cuántos nombres de persona se ven enteros por encima de la barra de abajo.
int _visible(WidgetTester tester) {
  final bottom = tester.getRect(find.byType(RegalosNavBar)).top;
  return [
    'Aritz',
    'Leo',
    'Nora',
    for (var i = 1; i <= 8; i++) 'Persona $i',
  ].where((name) {
    final finder = find.text(name);
    return finder.evaluate().isNotEmpty &&
        tester.getRect(finder.first).bottom <= bottom;
  }).length;
}

/// Pasa hasta la tarjeta del cumpleaños de Aritz y comprueba que su título se
/// lee entero: el nombre es lo que la distingue de las demás.
Future<void> _expectWholeBirthday(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.drag(find.byType(PageView), const Offset(-340, 0));
    await settle(tester);
  }
  final paragraph = tester.renderObject<RenderParagraph>(
    find.descendant(
      of: find.text('Cumpleaños de Aritz'),
      matching: find.byType(RichText),
    ),
  );
  expect(paragraph.didExceedMaxLines, isFalse);
  expect(tester.takeException(), isNull);
}

void main() {
  // Con la letra de la app: la de prueba es mucho más ancha y parte la línea de
  // la fecha que en un móvil cabe.
  setUpAll(loadInter);

  screenTest('móvil: tarjeta baja y al menos siete personas a la vista', (
    tester,
    phone,
  ) async {
    await _open(tester, phone);
    final card = tester.getSize(find.byType(OccasionCountdownCard).first);
    expect(card.height, lessThanOrEqualTo(80));
    // El nombre va antes que la cuenta atrás.
    final first = find.byType(OccasionCountdownCard).first;
    Finder inCard(String text) =>
        find.descendant(of: first, matching: find.text(text));
    expect(
      tester.getRect(inCard('Tió')).right,
      lessThan(tester.getRect(inCard('días')).left),
    );
    // Con la tarjeta de 156 se veían cinco filas enteras (seis nombres).
    expect(_visible(tester), greaterThanOrEqualTo(7));
    expect(tester.takeException(), isNull);
    await _expectWholeBirthday(tester);
  }, size: kPhoneSize);

  screenTest(
    'móvil con letra al doble: al menos dos personas a la vista',
    (tester, phone) async {
      await _open(tester, phone);
      expect(_visible(tester), greaterThanOrEqualTo(2));
      expect(tester.takeException(), isNull);
      await _expectWholeBirthday(tester);
    },
    size: kPhoneSize,
    textScale: 2,
  );

  screenTest('tablet: la tarjeta de siempre', (tester, phone) async {
    await _open(tester, phone);
    final card = tester.getSize(find.byType(OccasionCountdownCard).first);
    expect(card.height, greaterThanOrEqualTo(156));
  }, size: kTabletPortrait);
}
