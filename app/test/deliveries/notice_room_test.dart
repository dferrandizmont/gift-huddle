import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/sync/model.dart';

import '../helpers/fonts.dart';
import '../helpers/screens.dart';

/// El aviso de las entregas: por encima del «+», y sin tapar para siempre lo
/// último de la lista.

final _afterChristmas = DateTime(2026, 12, 27, 11);
final _march = DateTime(2027, 3, 10, 11);

Finder _key(String value) => find.byKey(ValueKey<String>(value));

/// Lo que se ve del aviso (sin su margen).
Rect _notice(WidgetTester tester) => tester.getRect(
  find
      .descendant(of: find.byType(SnackBar), matching: find.byType(Material))
      .first,
);

void _expectOverFab(WidgetTester tester) {
  final fab = tester.getRect(find.byType(FloatingActionButton));
  expect(_notice(tester).bottom, lessThanOrEqualTo(fab.top));
}

Future<void> _toEnd(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.drag(find.byType(Scrollable).last, const Offset(0, -400));
    await tester.pump(const Duration(milliseconds: 100));
  }
  await tester.pump(const Duration(milliseconds: 600));
}

void main() {
  setUpAll(loadInter);

  screenTest('en Ocasiones, el aviso queda sobre el «+»', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await withClock(Clock.fixed(_afterChristmas), () async {
      await pumpRegalos(tester, phone);
      await tapText(tester, 'Ocasiones');
      await tester.tap(_key('delivery-review'));
      await settle(tester);
      await tester.tap(_key('delivery-mark'));
      await settle(tester);
      expect(find.text('Deshacer'), findsOneWidget);
      _expectOverFab(tester);
    });
  });

  screenTest('en la página de la ocasión, también', (tester, phone) async {
    await seedSample(tester, phone);
    await withClock(Clock.fixed(_afterChristmas), () async {
      await pumpRegalos(tester, phone);
      phone.container.read(routerProvider).go('/occasions/seed-tio');
      await settle(tester);
      await tester.tap(_key('occasion-review'));
      await settle(tester);
      await tester.tap(_key('delivery-mark'));
      await settle(tester);
      expect(find.text('Deshacer'), findsOneWidget);
      _expectOverFab(tester);
    });
  });

  screenTest('en la ficha, sobre el «+» y sin tapar el último plegado', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await withClock(Clock.fixed(_march), () async {
      // Algo ya entregado en la celebración en curso, para que la ficha acabe
      // en un plegado. Cuenta la hora a la que se apunta, no el campo `year`.
      await tester.runAsync(
        () => familyOf(phone).upsertGift(
          Gift(
            id: 'done',
            recipientId: 'nora',
            title: 'Cubos apilables',
            giverId: 'us',
            occasionId: 'seed-tio',
            status: GiftStatus.delivered,
            rawStatus: GiftStatus.delivered.name,
            surprise: false,
            year: 2027,
          ),
        ),
      );
      await pumpRegalos(tester, phone);
      await tapText(tester, 'Nora');
      await _toEnd(tester);
      // Se pasan las ideas del año pasado: sale el aviso.
      final move = find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith('old-idea-'),
      );
      await tester.scrollUntilVisible(
        move.first,
        -120,
        scrollable: find.byType(Scrollable).last,
      );
      await settle(tester);
      await tester.tap(move.first);
      await settle(tester);
      expect(find.byType(SnackBar), findsOneWidget);
      _expectOverFab(tester);
      await _toEnd(tester);
      expect(find.byType(SnackBar), findsOneWidget);
      final fold = tester.getRect(_key('fold-delivered'));
      expect(fold.bottom, lessThanOrEqualTo(_notice(tester).top));
    });
  });
}
