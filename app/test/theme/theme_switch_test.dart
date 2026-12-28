// Pasar de claro a oscuro anima el tema con un muelle que se pasa de largo: el
// botón de añadir no puede quedar con una elevación por debajo de cero.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/features/settings/application/appearance_provider.dart';

import '../helpers/screens.dart';

void main() {
  screenTest(
    'cambiar entre claro y oscuro con el botón de añadir a la vista no '
    'da ningún error',
    (tester, phone) async {
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      phone.container.read(routerProvider).go('/people/leo');
      await settle(tester);
      expect(find.byType(FloatingActionButton), findsOneWidget);
      for (final mode in [ThemeMode.dark, ThemeMode.light, ThemeMode.dark]) {
        phone.container.read(appearanceProvider.notifier).setThemeMode(mode);
        for (var i = 0; i < 40; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(tester.takeException(), isNull, reason: '$mode, frame $i');
        }
      }
    },
  );
}
