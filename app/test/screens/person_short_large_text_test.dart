// La lista de una persona con la letra al doble y el móvil en horizontal: lo de
// encima de la lista (presupuesto y filtros) no cabe fijo, así que se desplaza
// con ella.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';

import '../helpers/fonts.dart';
import '../helpers/screens.dart';

/// Lo que se desplaza en vertical de la lista de la persona.
Finder get _list => find
    .byWidgetPredicate((w) => w is Scrollable && w.axis == Axis.vertical)
    .last;

void main() {
  setUpAll(loadInter);

  for (final lang in ['es', 'ca', 'en']) {
    screenTest(
      '$lang 844x390 a letra 2.0: la lista de una persona no desborda y los '
      'filtros y los regalos se alcanzan',
      (tester, phone) async {
        tester.platformDispatcher.localesTestValue = [Locale(lang)];
        tester.platformDispatcher.localeTestValue = Locale(lang);
        await seedSample(tester, phone);
        await pumpRegalos(tester, phone);
        phone.container.read(routerProvider).go('/people/aritz');
        await settle(tester);
        expect(tester.takeException(), isNull);

        await tester.scrollUntilVisible(
          find.text('Patinete'),
          80,
          scrollable: _list,
        );
        await settle(tester);
        expect(find.text('Patinete').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
      size: const Size(844, 390),
      textScale: 2,
    );
  }
}
