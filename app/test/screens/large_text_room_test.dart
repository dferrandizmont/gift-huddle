import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/widgets/gift_row.dart';
import 'package:regalos/features/gifts/presentation/gift_search.dart';

import '../helpers/fonts.dart';
import '../helpers/screens.dart';

/// Ninguna palabra de los textos de [finder] queda partida: la más larga de
/// cada uno cabe en el ancho que se le da.
void _expectWholeWords(WidgetTester tester, Finder finder) {
  expect(finder, findsWidgets);
  for (final element in finder.evaluate()) {
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(
        of: find.byElementPredicate((e) => e == element),
        matching: find.byType(RichText),
        matchRoot: true,
      ),
    );
    expect(
      paragraph.getMinIntrinsicWidth(double.infinity),
      lessThanOrEqualTo(paragraph.size.width + 0.5),
      reason: paragraph.text.toPlainText(),
    );
    expect(
      paragraph.didExceedMaxLines,
      isFalse,
      reason: paragraph.text.toPlainText(),
    );
  }
}

void _catalan(WidgetTester tester) {
  tester.platformDispatcher.localesTestValue = const [Locale('ca')];
  tester.platformDispatcher.localeTestValue = const Locale('ca');
  addTearDown(tester.platformDispatcher.clearLocalesTestValue);
  addTearDown(tester.platformDispatcher.clearLocaleTestValue);
}

Future<void> _openAritz(WidgetTester tester) async {
  await tester.scrollUntilVisible(
    find.text('Aritz'),
    80,
    scrollable: find.byType(Scrollable).first,
  );
  await settle(tester);
  await tester.tap(find.text('Aritz').first);
  await settle(tester);
}

Rect _listView(WidgetTester tester) =>
    tester.getRect(find.byType(Scrollable).hitTestable().first);

/// Las filas de regalo que asoman en la lista.
List<Rect> _rowsInView(WidgetTester tester) {
  final view = _listView(tester);
  return [
    for (final element in find.byType(GiftRow).evaluate())
      tester.getRect(find.byElementPredicate((e) => e == element)),
  ].where((r) => r.bottom > view.top && r.top < view.bottom).toList();
}

Future<void> _scrollBy(WidgetTester tester, double dy) async {
  var left = dy;
  while (left > 0) {
    final step = left > 100 ? 100.0 : left;
    await tester.drag(
      find.byType(Scrollable).hitTestable().first,
      Offset(0, -step - 20),
      warnIfMissed: false,
    );
    await tester.pump(const Duration(milliseconds: 100));
    left -= step;
  }
  await settle(tester);
}

void main() {
  setUpAll(loadInter);

  screenTest(
    'horizontal con la letra muy grande, cabe entera una fila de regalo',
    (tester, phone) async {
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      await _openAritz(tester);
      var whole = false;
      for (var i = 0; i < 20 && !whole; i++) {
        await _scrollBy(tester, 60);
        final view = _listView(tester);
        whole = _rowsInView(
          tester,
        ).any((r) => r.top >= view.top - 0.5 && r.bottom <= view.bottom + 0.5);
      }
      expect(whole, isTrue);
    },
    size: const Size(896, 414),
    textScale: 3.1,
  );

  screenTest(
    'al girar con la letra muy grande sigue habiendo un regalo a la vista',
    (tester, phone) async {
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      await _openAritz(tester);
      await _scrollBy(tester, 500);
      expect(_rowsInView(tester), isNotEmpty);

      final ratio = tester.view.devicePixelRatio;
      tester.view.physicalSize = const Size(896, 414) * ratio;
      await settle(tester);
      expect(_rowsInView(tester), isNotEmpty, reason: 'en horizontal');

      tester.view.physicalSize = const Size(414, 896) * ratio;
      await settle(tester);
      expect(_rowsInView(tester), isNotEmpty, reason: 'de vuelta');
    },
    size: const Size(414, 896),
    textScale: 3.1,
  );

  screenTest(
    'las dos barras del presupuesto no parten «Household»',
    (tester, phone) async {
      tester.platformDispatcher.localesTestValue = const [Locale('en')];
      tester.platformDispatcher.localeTestValue = const Locale('en');
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      addTearDown(tester.platformDispatcher.clearLocaleTestValue);
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      await _openAritz(tester);
      _expectWholeWords(tester, find.text('Household spending · total'));
    },
    size: const Size(320, 640),
    textScale: 2,
  );

  screenTest(
    'en una tablet con la letra muy grande, el mes y el conmutador caben',
    (tester, phone) async {
      _catalan(tester);
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      _expectWholeWords(tester, find.text('24 de desembre'));
      await tester.tap(find.text('Repartiment').first);
      await settle(tester);
      // La leyenda del final, sin desbordar (la prueba falla si desborda).
      for (var i = 0; i < 5; i++) {
        await tester.dragFrom(const Offset(410, 900), const Offset(0, -600));
        await settle(tester);
      }
      expect(tester.takeException(), isNull);
    },
    size: const Size(820, 1180),
    textScale: 3.1,
  );

  screenTest(
    'en un móvil con la letra muy grande, «Repartiment» sale entero',
    (tester, phone) async {
      _catalan(tester);
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      await tester.tap(find.text('Repartiment').first);
      await settle(tester);
      final title = find.text('Repartiment').first;
      _expectWholeWords(tester, title);
    },
    size: const Size(390, 844),
    textScale: 3.1,
  );

  screenTest(
    'buscador de una tablet en horizontal: campo ancho y sin hueco del aviso',
    (tester, phone) async {
      _catalan(tester);
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      await tester.tap(
        find.byKey(const ValueKey<String>('people-gift-search-button')),
      );
      await settle(tester);
      final field = find.byType(GiftSearchField);
      await tester.enterText(
        find.descendant(of: field, matching: find.byType(TextField)),
        'pu',
      );
      await settle(tester);
      final box = tester.getRect(field);
      final typed = tester.getRect(
        find.descendant(of: field, matching: find.byType(EditableText)),
      );
      expect(box.width, greaterThan(220));
      expect(typed.center.dy, moreOrLessEquals(box.center.dy, epsilon: 6));
      final cancel = tester.getRect(
        find.byKey(const ValueKey<String>('people-gift-search-cancel')),
      );
      expect(cancel.top, greaterThanOrEqualTo(box.bottom));
    },
    size: const Size(1180, 820),
    textScale: 3.1,
  );

  screenTest(
    'detalle de una ocasión en tablet horizontal: nada cortado',
    (tester, phone) async {
      _catalan(tester);
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      await tester.tap(find.text('Ocasions').first);
      await settle(tester);
      // Los cuatro contadores, sin partir sus rótulos.
      for (final label in ['idea', 'decidit']) {
        _expectWholeWords(tester, find.text(label));
      }
      // «Afegir un regal» queda en un «+»: a 44 de alto se cortaba la «g».
      final add = find.byKey(const ValueKey<String>('add-gift-header'));
      expect(
        find.descendant(of: add, matching: find.byType(Text)),
        findsNothing,
      );
    },
    size: const Size(1180, 820),
    textScale: 3.1,
  );

  screenTest(
    'filas de regalo en tablet horizontal: quien regala y el estado, enteros',
    (tester, phone) async {
      _catalan(tester);
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      await tester.tap(find.text('Aritz').hitTestable().first);
      await settle(tester);
      for (var i = 0; i < 30 && find.byType(GiftRow).evaluate().isEmpty; i++) {
        await tester.dragFrom(const Offset(800, 700), const Offset(0, -300));
        await tester.pump(const Duration(milliseconds: 100));
      }
      await settle(tester);
      expect(find.byType(GiftRow), findsWidgets);
      for (final element in find
          .descendant(of: find.byType(GiftRow), matching: find.byType(RichText))
          .evaluate()) {
        final paragraph = element.renderObject! as RenderParagraph;
        expect(
          paragraph.didExceedMaxLines,
          isFalse,
          reason: paragraph.text.toPlainText(),
        );
      }
    },
    size: const Size(1180, 820),
    textScale: 3.1,
  );
}
