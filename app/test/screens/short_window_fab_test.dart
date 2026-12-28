// QA 1.0.20 c1: con el móvil tumbado, el «+» tapaba el texto de las tarjetas.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/layout/window_class.dart';

import '../helpers/screens.dart';

void main() {
  screenTest(
    'con el móvil tumbado, el «+» queda al lado de la columna y no sobre ella',
    (tester, phone) async {
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      for (final path in ['/people', '/occasions', '/occasions/seed-kings']) {
        phone.container.read(routerProvider).go(path);
        await settle(tester);
        final button = tester.getRect(find.byType(FloatingActionButton).last);
        // La columna va centrada: su borde derecho.
        final edge = (914 + RegalosLayout.listColumn) / 2;
        expect(button.left, greaterThanOrEqualTo(edge), reason: path);
        expect(button.right, lessThanOrEqualTo(914), reason: path);
      }
    },
    size: const Size(914, 390),
  );

  // QA 1.1.0 m2: en un OnePlus 10 Pro tumbado quedan 66 a cada lado (la cámara
  // ocupa 32 a la izquierda) y el «+» seguía encima de las tarjetas.
  screenTest(
    'con menos margen y la cámara a un lado, el «+» sale igual si cabe',
    (tester, phone) async {
      tester.view
        ..padding = const FakeViewPadding(left: 32)
        ..viewPadding = const FakeViewPadding(left: 32);
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      for (final path in [
        '/people',
        '/people/aritz',
        '/occasions',
        '/occasions/seed-kings',
      ]) {
        phone.container.read(routerProvider).go(path);
        await settle(tester);
        final button = tester.getRect(find.byType(FloatingActionButton).last);
        // La columna va centrada en lo que deja la cámara.
        const edge = 804 - (804 - 32 - RegalosLayout.listColumn) / 2;
        expect(button.left, greaterThanOrEqualTo(edge), reason: path);
        expect(button.right, lessThanOrEqualTo(804), reason: path);
      }
    },
    size: const Size(804, 360),
  );
}
