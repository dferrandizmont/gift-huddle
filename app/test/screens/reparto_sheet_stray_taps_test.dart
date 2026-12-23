// QA 1.0.16, m3: un toque 0,1 s después de cerrar la ficha de una persona
// caía en «Sale en el reparto» (la hoja que se iba) o en lo de debajo, y podía
// dejar a la persona fuera para toda la familia.
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/features/family/application/family_providers.dart';
import 'package:regalos/features/family/presentation/reparto_person_sheet.dart';
import 'package:regalos/features/family/presentation/reparto_sheet.dart';

import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';

bool _aritzIn(FakePhone phone) =>
    phone.container.read(familyViewProvider).recipientsById['aritz']!.inReparto;

Future<void> _openFamily(WidgetTester tester, FakePhone phone) async {
  await seedSample(tester, phone);
  await pumpRegalos(tester, phone);
  phone.container.read(routerProvider).go('/family');
  await settle(tester);
}

/// Fuera de la ficha, arriba del todo: cierra la hoja.
const Offset _outside = Offset(195, 8);

void main() {
  for (final reduce in [false, true]) {
    final how = reduce ? 'sin animaciones' : 'con animaciones';
    screenTest('al irse la ficha, un toque no cambia nada ($how)', (
      tester,
      phone,
    ) async {
      if (reduce) {
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
      }
      await _openFamily(tester, phone);
      final name = tester.getCenter(find.text('Aritz').first);
      await tester.tapAt(name);
      await settle(tester);
      final box = find.byKey(kRepartoInRepartoKey);
      expect(box, findsOneWidget);
      final boxAt = tester.getCenter(box);

      // Se cierra y, 0,1 s después, un toque donde estaba la casilla (la hoja
      // va pasando por debajo del dedo) y donde está ahora.
      await tester.tapAt(_outside);
      await tester.pump(const Duration(milliseconds: 20));
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tapAt(boxAt);
      if (box.evaluate().isNotEmpty) {
        final now = tester.getCenter(box);
        if (now.dy < 844) await tester.tapAt(now);
      }
      // Y justo cuando acaba de irse, un toque en lo que hay debajo.
      await tester.pump(const Duration(milliseconds: 180));
      await tester.tapAt(name);
      await settle(tester);

      expect(_aritzIn(phone), isTrue);
      expect(find.byKey(kRepartoSheetKey), findsNothing);
      expect(tester.takeException(), isNull);
    });

    screenTest('el segundo de un doble toque no marca la casilla ($how)', (
      tester,
      phone,
    ) async {
      if (reduce) {
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
      }
      await _openFamily(tester, phone);
      await tester.tapAt(tester.getCenter(find.text('Aritz').first));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tapAt(tester.getCenter(find.byKey(kRepartoInRepartoKey)));
      await settle(tester);
      expect(_aritzIn(phone), isTrue);
      // Ya puesta la hoja, la casilla funciona como siempre.
      await tester.tap(find.byKey(kRepartoInRepartoKey));
      await settle(tester);
      expect(_aritzIn(phone), isFalse);
    });
  }
}
