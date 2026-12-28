// «Entregas pendientes» en Personas: la misma tarjeta y la misma fuente que en
// Ocasiones.
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/model.dart';

import '../groups/group_test_support.dart' show severalGroups;
import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';
import '../helpers/tablet.dart';

final DateTime _afterChristmas = DateTime(2026, 12, 27, 11);

Finder _key(String value) => find.byKey(ValueKey<String>(value));

/// Una persona con un solo regalo del Tió, ya comprado.
Future<void> _seedOneBought(WidgetTester tester, FakePhone phone) async {
  await bareFamily(tester, phone);
  await driveAsync(tester, () async {
    final c = familyOf(phone);
    await c.upsertRecipient(
      const Recipient(id: 'leo', name: 'Leo', colorIndex: 3, archived: false),
    );
    await c.seedDefaultOccasions('ES-CT');
    await c.upsertGift(
      const Gift(
        id: 'tren',
        recipientId: 'leo',
        title: 'Tren de madera',
        occasionId: 'seed-tio',
        status: GiftStatus.bought,
        rawStatus: 'bought',
        surprise: false,
        year: 2026,
      ),
    );
  });
}

/// Abre la app dos días después de Navidad.
Future<void> _withAfterChristmas(Future<void> Function() body) =>
    withClock(Clock.fixed(_afterChristmas), body);

void main() {
  setUpAll(loadInter);

  screenTest(
    'sale antes de la cuenta atrás, lleva a la revisión y el aviso queda sobre '
    'el «+»',
    (tester, phone) async {
      await seedSample(tester, phone);
      await _withAfterChristmas(() async {
        await pumpRegalos(tester, phone);
        expect(find.text('Entregas pendientes'), findsOneWidget);
        expect(
          tester.getTopLeft(find.text('Entregas pendientes')).dy,
          lessThan(tester.getTopLeft(find.text('Próximas ocasiones')).dy),
        );

        await tester.tap(_key('delivery-review'));
        await settle(tester);
        await tester.tap(_key('delivery-mark'));
        await settle(tester);

        expect(find.text('Deshacer'), findsOneWidget);
        final notice = tester.getRect(
          find
              .descendant(
                of: find.byType(SnackBar),
                matching: find.byType(Material),
              )
              .first,
        );
        final fab = tester.getRect(find.byType(FloatingActionButton));
        expect(notice.bottom, lessThanOrEqualTo(fab.top));
      });
    },
  );

  screenTest('desaparece al marcar todo', (tester, phone) async {
    await _seedOneBought(tester, phone);
    await _withAfterChristmas(() async {
      await pumpRegalos(tester, phone);
      expect(find.text('Entregas pendientes'), findsOneWidget);

      await tester.tap(_key('delivery-review'));
      await settle(tester);
      await tester.tap(_key('delivery-mark'));
      await settle(tester);

      expect(find.text('Entregas pendientes'), findsNothing);
      expect(_key('delivery-review'), findsNothing);
    });
  });

  screenTest('sin nada pendiente no sale', (tester, phone) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    expect(find.text('Próximas ocasiones'), findsOneWidget);
    expect(find.text('Entregas pendientes'), findsNothing);
  });

  screenTest('con el buscador abierto se pliega y vuelve al cancelar', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await _withAfterChristmas(() async {
      await pumpRegalos(tester, phone);
      await tester.tap(_key('people-gift-search-button'));
      await settle(tester);
      expect(find.text('Entregas pendientes'), findsNothing);
      // Lo demás de la lista sigue como estaba.
      expect(find.text('Próximas ocasiones'), findsOneWidget);

      await tester.tap(_key('people-gift-search-cancel'));
      await settle(tester);
      expect(find.text('Entregas pendientes'), findsOneWidget);
    });
  });

  screenTest(
    'con la letra al doble y varios grupos no se desborda',
    (tester, phone) async {
      await seedSample(tester, phone);
      await _withAfterChristmas(() async {
        await pumpRegalos(tester, phone);
        await tester.scrollUntilVisible(
          _key('delivery-review'),
          100,
          scrollable: find.byType(Scrollable).first,
        );
        await settle(tester);
        expect(tester.takeException(), isNull);
        expect(find.text('Entregas pendientes'), findsOneWidget);
      });
    },
    textScale: 2,
    overrides: severalGroups,
  );

  screenTest('en un móvil apaisado no se desborda', (tester, phone) async {
    await seedSample(tester, phone);
    await _withAfterChristmas(() async {
      await pumpRegalos(tester, phone);
      expect(tester.takeException(), isNull);
      expect(find.text('Entregas pendientes'), findsOneWidget);
    });
  }, size: const Size(844, 390));

  tabletScreenTest('en la tablet sale una sola vez', (
    tester,
    phone,
    size,
  ) async {
    await seedSample(tester, phone);
    await _withAfterChristmas(() async {
      await pumpRegalos(tester, phone);
      expect(tester.takeException(), isNull);
      expect(find.text('Entregas pendientes'), findsOneWidget);
    });
  });
}
