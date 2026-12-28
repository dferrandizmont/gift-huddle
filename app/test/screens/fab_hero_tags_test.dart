// QA 1.0.20 iOS F17: la página de una persona y la de una ocasión, abiertas a
// la vez en sus pestañas, tenían dos «+» con la misma etiqueta de Hero.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';

import '../helpers/screens.dart';

void main() {
  screenTest('con una persona y una ocasión abiertas, pasar de pantalla no '
      'tropieza con dos «+» iguales', (tester, phone) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    final router = phone.container.read(routerProvider);
    router.go('/people/aritz');
    await settle(tester);
    router.go('/occasions/seed-kings');
    await settle(tester);

    Navigator.of(
      tester.element(find.byType(FloatingActionButton).first),
      rootNavigator: true,
    ).push(MaterialPageRoute<void>(builder: (_) => const Scaffold()));
    await settle(tester);

    expect(tester.takeException(), isNull);
  });
}
