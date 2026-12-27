// QA 1.0.17: a letra 1,3 (aún no «grande») el resumen de una tarjeta de «Por
// ocasión» se cortaba: «Nothing for Chr…».
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/family/application/reparto_view_provider.dart';

import '../helpers/fonts.dart';
import '../helpers/screens.dart';

void main() {
  setUpAll(loadInter);

  for (final scale in [1.0, 1.3]) {
    screenTest(
      'a letra $scale, «Nada en la ocasión» se lee entero en la tarjeta',
      (tester, phone) async {
        tester.platformDispatcher.localesTestValue = const [Locale('en')];
        tester.platformDispatcher.localeTestValue = const Locale('en');
        await seedSample(tester, phone);
        // Un solo regalo de Navidad, para que las demás personas digan que
        // no tienen nada (como en la QA).
        await tester.runAsync(
          () => familyOf(phone).upsertGift(
            const Gift(
              id: 'kings',
              recipientId: 'aritz',
              title: 'Cometa',
              occasionId: 'seed-santa',
              status: GiftStatus.idea,
              rawStatus: 'idea',
              surprise: false,
              year: 2026,
            ),
          ),
        );
        await phone.prefs!.setString(RepartoViewNotifier.prefsKey, 'occasion');
        await pumpRegalos(tester, phone);
        phone.container.read(routerProvider).go('/family');
        await settle(tester);
        // La de Navidad.
        await tester.tap(find.text('Christmas').first);
        await settle(tester);
        final nothing = find.textContaining('Nothing for');
        expect(nothing, findsWidgets);
        for (final element in nothing.evaluate()) {
          final paragraph = tester.renderObject<RenderParagraph>(
            find.descendant(
              of: find.byElementPredicate((e) => e == element),
              matching: find.byType(RichText),
            ),
          );
          expect(paragraph.didExceedMaxLines, isFalse);
        }
        expect(tester.takeException(), isNull);
      },
      size: const Size(390, 1500),
      textScale: scale,
    );
  }
}
