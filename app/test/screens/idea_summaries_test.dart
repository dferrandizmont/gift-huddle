// Una idea no es una compra pendiente: Personas, la ficha y Reparto la cuentan
// aparte de lo que falta por comprar.
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/widgets/filter_pill.dart';
import 'package:regalos/features/family/presentation/reparto_occasion_view.dart';

import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';

Future<void> _family(
  WidgetTester tester,
  FakePhone phone,
  List<(String, GiftStatus)> gifts,
) async {
  await bareFamily(tester, phone);
  await tester.runAsync(() async {
    await familyOf(phone).upsertRecipient(
      const Recipient(id: 'leo', name: 'Leo', colorIndex: 3, archived: false),
    );
    await familyOf(phone).upsertGiver(
      const Giver(
        id: 'us',
        name: 'Nosotros',
        colorIndex: 0,
        householdPays: true,
        archived: false,
      ),
    );
    await familyOf(phone).seedDefaultOccasions('ES');
  });
  for (final (title, status) in gifts) {
    await driveAsync(
      tester,
      () => familyOf(phone).upsertGift(
        Gift(
          id: title,
          recipientId: 'leo',
          title: title,
          giverId: 'us',
          occasionId: 'seed-santa',
          status: status,
          rawStatus: status.name,
          surprise: false,
          year: 2026,
        ),
      ),
    );
  }
}

/// Los espacios de «· 1 idea» no parten de línea: `\s` los acepta todos.
Finder _row(String text) => find.bySemanticsLabel(
  RegExp('^Leo\\. .*${text.split(' ').map(RegExp.escape).join(r'\s')}'),
);

Future<void> _occasionBand(WidgetTester tester) async {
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
}

void main() {
  final november = Clock.fixed(DateTime(2026, 11, 2, 10));

  screenTest('solo una idea: «1 idea», sin nada por comprar', (
    tester,
    phone,
  ) async {
    await withClock(november, () async {
      await _family(tester, phone, const [('Peonza', GiftStatus.idea)]);
      await pumpRegalos(tester, phone);
      expect(_row('1 regalo · 1 idea'), findsOneWidget);
      expect(_row('por comprar'), findsNothing);
      await _occasionBand(tester);
      expect(find.text('1\u00a0idea'), findsOneWidget);
      expect(find.textContaining('por comprar'), findsNothing);
    });
  }, size: const Size(390, 1500));

  screenTest('dos decididos y una idea: «2 por comprar · 1 idea»', (
    tester,
    phone,
  ) async {
    await withClock(november, () async {
      await _family(tester, phone, const [
        ('Cometa', GiftStatus.decided),
        ('Puzle', GiftStatus.decided),
        ('Peonza', GiftStatus.idea),
      ]);
      await pumpRegalos(tester, phone);
      expect(_row('2 por comprar · 1 idea'), findsOneWidget);
      expect(_row('faltan 3'), findsNothing);
      await _occasionBand(tester);
      expect(find.text('2 por comprar'), findsOneWidget);
      expect(find.text('1\u00a0idea'), findsOneWidget);
    });
  }, size: const Size(390, 1500));

  screenTest('todo comprado y una idea: la ficha y Reparto lo dicen igual que '
      'la fila', (tester, phone) async {
    await withClock(november, () async {
      await _family(tester, phone, const [
        ('Cometa', GiftStatus.bought),
        ('Peonza', GiftStatus.idea),
      ]);
      await pumpRegalos(tester, phone);
      expect(_row('todo comprado · 1 idea'), findsOneWidget);
      await tapText(tester, 'Leo');
      expect(
        find.text('Todo comprado para Navidad\u00a0· 1\u00a0idea'),
        findsOneWidget,
      );
      phone.container.read(routerProvider).go('/people');
      await settle(tester);
      await _occasionBand(tester);
      expect(find.text('todo comprado'), findsOneWidget);
      expect(find.text('1\u00a0idea'), findsOneWidget);
    });
  }, size: const Size(390, 1500));
}
