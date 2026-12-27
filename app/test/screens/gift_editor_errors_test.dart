import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/gifts/presentation/gift_editor_screen.dart';

import '../helpers/screens.dart';

// F4: los errores de «Para quién» y de «Regalo» se alinean igual.
void main() {
  screenTest('en el editor, los errores de Para quién y Regalo van alineados', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    await tester.tap(
      find.widgetWithText(FloatingActionButton, 'Añadir regalo'),
    );
    await settle(tester);
    await tapText(tester, 'Guardar');
    await settle(tester);

    final who = find.text('Elige para quién es el regalo.');
    final what = find.text('Escribe qué regalo es.');
    expect(who, findsOneWidget);
    expect(what, findsOneWidget);
    expect(tester.widget<Text>(who).textAlign, TextAlign.start);
    // A la izquierda, junto al margen del campo, no centrado.
    final field = tester.getTopLeft(find.widgetWithText(TextField, 'Regalo'));
    expect(tester.getTopLeft(who).dx, lessThan(field.dx + 20));
    expect(
      (tester.getTopLeft(who).dx - tester.getTopLeft(what).dx).abs(),
      lessThan(4),
    );
  });

  // QA 1.0.18: con «Quitar animaciones», `animateTo` recibía una duración cero,
  // lanzaba un error y el aviso se quedaba arriba, fuera de la pantalla.
  for (final reduce in const [false, true]) {
    for (final (what, named) in const [('nada', false), ('nombre', true)]) {
      screenTest(
        'guardar desde abajo sin persona sube hasta el aviso, con $what '
        'escrito${reduce ? ', sin animaciones' : ''}',
        (tester, phone) async {
          if (reduce) {
            tester.platformDispatcher.accessibilityFeaturesTestValue =
                const FakeAccessibilityFeatures(disableAnimations: true);
            addTearDown(
              tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
            );
          }
          await seedSample(tester, phone);
          await pumpRegalos(tester, phone);
          await tester.tap(find.byType(FloatingActionButton).hitTestable());
          await settle(tester);
          if (named) {
            await tester.enterText(
              find.widgetWithText(TextField, 'Regalo'),
              'Puzle',
            );
            FocusManager.instance.primaryFocus?.unfocus();
            await settle(tester);
          }
          final list = find.descendant(
            of: find.byType(GiftEditorScreen),
            matching: find.byType(ListView),
          );
          final position = tester
              .state<ScrollableState>(
                find
                    .descendant(of: list, matching: find.byType(Scrollable))
                    .first,
              )
              .position;
          await tester.drag(list, const Offset(0, -900));
          await settle(tester);
          expect(position.pixels, greaterThan(60));

          await tapText(tester, 'Guardar');
          await settle(tester);
          expect(tester.takeException(), isNull);
          expect(position.pixels, 0);
          expect(
            find.text('Elige para quién es el regalo.').hitTestable(),
            findsOneWidget,
          );
        },
        size: const Size(915, 412),
      );
    }
  }
}
