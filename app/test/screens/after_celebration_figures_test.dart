// Cifras y textos pasada una fiesta: el año cuando «Navidad» podría ser
// cualquiera de las dos, las ideas contadas igual en la ficha y en la fila, y
// sin sumar en el rótulo los regalos de dos años.
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/widgets/filter_pill.dart';
import 'package:regalos/features/family/presentation/reparto_occasion_view.dart';

import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';

Future<void> _gift(
  WidgetTester tester,
  FakePhone phone,
  String id,
  String person,
  String title, {
  String? occasion,
  GiftStatus status = GiftStatus.idea,
  String? giver = 'us',
}) => driveAsync(
  tester,
  () => familyOf(phone).upsertGift(
    Gift(
      id: id,
      recipientId: person,
      title: title,
      giverId: giver,
      occasionId: occasion,
      status: status,
      rawStatus: status.name,
      surprise: false,
      year: clock.now().year,
    ),
  ),
);

void main() {
  setUpAll(loadInter);

  screenTest('recién pasados los Reyes, «Todo comprado» dice de qué año', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await withClock(Clock.fixed(DateTime(2027, 1, 10, 10)), () async {
      await _gift(
        tester,
        phone,
        'k28',
        'leo',
        'Peonza',
        occasion: 'seed-kings',
        status: GiftStatus.bought,
      );
      await pumpRegalos(tester, phone);
      await tapText(tester, 'Leo');
      expect(find.text('Todo comprado para Reyes 2028'), findsOneWidget);
      expect(find.text('Todo comprado para Reyes'), findsNothing);
    });
  }, size: const Size(390, 1500));

  screenTest('con lo comprado y una idea, la fila no dice que falta por '
      'comprar lo que la ficha da por completo', (tester, phone) async {
    await seedSample(tester, phone);
    await _gift(tester, phone, 'idea', 'leo', 'Peonza');
    await pumpRegalos(tester, phone);
    expect(
      find.bySemanticsLabel(RegExp(r'^Leo\. .*todo comprado · 1 idea')),
      findsOneWidget,
    );
    expect(
      find.bySemanticsLabel(RegExp(r'^Leo\. .*falta 1 por comprar')),
      findsNothing,
    );
  }, size: const Size(390, 1500));

  screenTest('con solo una idea del año pasado no dice «Sin regalos»', (
    tester,
    phone,
  ) async {
    await bareFamily(tester, phone);
    await tester.runAsync(() async {
      await familyOf(phone).upsertRecipient(
        const Recipient(id: 'leo', name: 'Leo', colorIndex: 3, archived: false),
      );
      await familyOf(phone).seedDefaultOccasions('ES');
    });
    await _gift(
      tester,
      phone,
      'old',
      'leo',
      'Peonza',
      occasion: 'seed-santa',
      giver: null,
    );
    await withClock(Clock.fixed(DateTime(2027, 2, 1, 10)), () async {
      await pumpRegalos(tester, phone);
      expect(
        find.bySemanticsLabel(RegExp(r'^Leo\. .*1 idea del año pasado')),
        findsOneWidget,
      );
      await tapText(tester, 'Leo');
      expect(find.bySemanticsLabel('1 idea del año pasado'), findsOneWidget);
      expect(find.bySemanticsLabel('Sin regalos'), findsNothing);
    });
  }, size: const Size(390, 1500));

  screenTest(
    'por ocasión, el rótulo cuenta la que viene y dice aparte lo del año '
    'anterior, que en las tarjetas lleva su año',
    (tester, phone) async {
      await seedSample(tester, phone);
      await withClock(Clock.fixed(DateTime(2026, 12, 28, 10)), () async {
        await _gift(
          tester,
          phone,
          's27',
          'nora',
          'Peonza',
          occasion: 'seed-santa',
          status: GiftStatus.bought,
        );
        await pumpRegalos(tester, phone);
        await tapText(tester, 'Reparto');
        await tapLabel(tester, 'Por ocasión');
        final tab = find.descendant(
          of: find.byKey(kRepartoOccasionTabsKey),
          matching: find.widgetWithText(FilterPill, 'Navidad'),
        );
        await tester.ensureVisible(tab);
        await settle(tester);
        await tester.tap(tab);
        await settle(tester);

        expect(find.text('1 regalo'), findsOneWidget);
        expect(find.text('3 regalos'), findsNothing);
        expect(find.text('2 de 2026'), findsOneWidget);
        expect(
          find.bySemanticsLabel('Cocinita de madera, 2026'),
          findsOneWidget,
        );
        expect(find.bySemanticsLabel('Peonza'), findsOneWidget);
      });
    },
    size: const Size(390, 1500),
  );
}
