// QA 1.0.17: a letra 1,3 (aún no «grande») el resumen de una tarjeta de «Por
// ocasión» se cortaba: «Nothing for Chr…».
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/family/application/reparto_view_provider.dart';
import 'package:regalos/l10n/app_localizations.dart';

import '../helpers/fonts.dart';
import '../helpers/screens.dart';

void main() {
  setUpAll(loadInter);

  for (final (today, date, days) in [
    (DateTime(2027, 3, 28, 10), DateTime(2027, 3, 29), 1),
    (DateTime(2027, 10, 31, 10), DateTime(2027, 11, 1), 1),
    (DateTime(2027, 6, 12, 10), DateTime(2027, 6, 12), 0),
    (DateTime(2027, 6, 12, 10), DateTime(2027, 6, 13), 1),
    (DateTime(2027, 6, 12, 10), DateTime(2027, 6, 11), null),
  ]) {
    screenTest(
      'Reparto cuenta días de calendario del ${today.month}/${today.day} '
      'al ${date.month}/${date.day}',
      (tester, phone) async {
        await bareFamily(tester, phone);
        await tester.runAsync(() async {
          final c = familyOf(phone);
          await c.upsertRecipient(
            const Recipient(
              id: 'nora',
              name: 'Nora',
              colorIndex: 0,
              archived: false,
            ),
          );
          await c.upsertGiver(
            const Giver(
              id: 'giver',
              name: 'Leo',
              colorIndex: 1,
              householdPays: true,
              archived: false,
            ),
          );
          await c.upsertOccasion(
            Occasion(
              id: 'party',
              kind: OccasionKind.custom,
              rawKind: 'custom',
              name: 'Fiesta',
              month: date.month,
              day: date.day,
              year: date.year,
              recurring: false,
              archived: false,
            ),
          );
        });
        await phone.prefs!.setString(RepartoViewNotifier.prefsKey, 'occasion');
        await withClock(Clock.fixed(today), () async {
          await pumpRegalos(tester, phone);
          phone.container.read(routerProvider).go('/family');
          await settle(tester);
          final title = find.text('Fiesta').first;
          expect(title, findsOneWidget);
          final l10n = AppLocalizations.of(tester.element(title));
          if (days == null) {
            expect(find.text(l10n.occasionPassed), findsNothing);
            expect(find.text(l10n.occasionDaysLeft(0)), findsNothing);
          } else {
            expect(find.text(l10n.occasionDaysLeft(days)), findsWidgets);
          }
        });
      },
      size: const Size(390, 1500),
    );
  }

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
