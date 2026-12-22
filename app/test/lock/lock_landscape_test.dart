// El teclado del PIN en un móvil apaisado (QA 1.0.9, M2): 689 por 308 dp es el
// OnePlus 10 Pro girado, y el teclado de 4 filas no cabía debajo del título.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/lock/presentation/lock_screen.dart';
import 'package:regalos/features/lock/presentation/pin_pad.dart';

import '../helpers/screens.dart';
import 'lock_tablet_test.dart' show pumpLocked, typePin;

void main() {
  /// Todas las teclas, enteras dentro de la ventana de [size].
  void expectKeypadVisible(WidgetTester tester, Size size) {
    final keys = find.descendant(
      of: find.byType(PinPad),
      matching: find.byType(InkWell),
    );
    expect(keys, findsAtLeastNWidgets(11));
    for (final element in keys.evaluate()) {
      final rect = tester.getRect(find.byElementPredicate((e) => e == element));
      expect(rect.top, greaterThanOrEqualTo(0));
      expect(rect.bottom, lessThanOrEqualTo(size.height));
      expect(rect.right, lessThanOrEqualTo(size.width));
    }
  }

  const phoneLandscape = Size(689, 308);

  screenTest('apaisado, el teclado cabe entero al lado del título y el PIN '
      'abre', (tester, phone) async {
    await pumpLocked(tester, phone);
    expect(tester.takeException(), isNull);
    final scroll = tester.state<ScrollableState>(
      find.descendant(
        of: find.byType(PinBlock),
        matching: find.byType(Scrollable),
      ),
    );
    // Sin desplazar: no hay nada por debajo de la ventana.
    expect(scroll.position.maxScrollExtent, 0);
    expectKeypadVisible(tester, phoneLandscape);
    // El teclado a la derecha y el título a su izquierda, sin solaparse.
    final pad = tester.getRect(find.byType(PinPad));
    final title = tester.getRect(
      find.descendant(
        of: find.byType(LockScreen),
        matching: find.text('Introduce tu PIN'),
      ),
    );
    expect(title.right, lessThanOrEqualTo(pad.left));
    // Las teclas siguen siendo de más de 48 dp de alto.
    final zero = find.descendant(
      of: find.byType(PinPad),
      matching: find.byType(InkWell),
    );
    for (final element in zero.evaluate()) {
      expect(
        tester.getSize(find.byElementPredicate((e) => e == element)).height,
        greaterThanOrEqualTo(48),
      );
    }
    await typePin(tester, '1234');
    await settle(tester);
    expect(find.byType(LockScreen), findsNothing);
  }, size: phoneLandscape);

  screenTest('girar de vertical a apaisado no pierde los dígitos', (
    tester,
    phone,
  ) async {
    await pumpLocked(tester, phone);
    await typePin(tester, '12');
    expect(tester.widget<PinDots>(find.byType(PinDots)).count, 2);
    tester.view.physicalSize = phoneLandscape;
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(tester.widget<PinDots>(find.byType(PinDots)).count, 2);
    expectKeypadVisible(tester, phoneLandscape);
    tester.view.physicalSize = const Size(390, 844);
    await tester.pump();
    expect(tester.widget<PinDots>(find.byType(PinDots)).count, 2);
    await typePin(tester, '34');
    await settle(tester);
    expect(find.byType(LockScreen), findsNothing);
  });
}
