// QA 1.0.20 iOS F6: en un iPad, «Regalo añadido» se quedaba sobre «Añadir
// regalo» hasta que se iba.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/layout/window_class.dart';
import 'package:regalos/core/widgets/regalos_snack_bar.dart';
import 'package:regalos/features/gifts/presentation/add_gift_button.dart';

import '../helpers/screens.dart';
import '../helpers/tablet.dart';

void main() {
  screenTest('en una tablet en vertical, el aviso no tapa el botón de añadir', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    final button = find.byType(FloatingActionButton).first;
    var undone = false;
    showRegalosSnackBar(
      tester.element(find.byType(AddGiftButton).first),
      SnackBar(
        persist: false,
        content: const Text('Regalo añadido'),
        action: SnackBarAction(
          label: 'Deshacer',
          onPressed: () => undone = true,
        ),
      ),
    );
    await settle(tester);

    // Lo que se pinta del aviso; lo que queda debajo no se ve ni se toca.
    Rect painted() {
      final material = find
          .descendant(
            of: find.byType(SnackBar),
            matching: find.byType(Material),
          )
          .first;
      return tester
          .widget<Material>(material)
          .shape!
          .getOuterPath(
            tester.getRect(material),
            textDirection: TextDirection.ltr,
          )
          .getBounds();
    }

    void expectCentred() {
      final notice = painted();
      final window = tester.view.physicalSize / tester.view.devicePixelRatio;
      expect(notice.width, 480);
      // Centrado en el área de contenido, a la derecha del raíl.
      expect(notice.center.dx, (RegalosLayout.railWidth + window.width) / 2);
      // El texto y la acción siguen centrados en lo que se pinta.
      expect(
        tester.getCenter(find.text('Regalo añadido')).dy,
        moreOrLessEquals(notice.center.dy, epsilon: 1),
      );
      expect(
        tester.getCenter(find.text('Deshacer')).dy,
        moreOrLessEquals(notice.center.dy, epsilon: 1),
      );
    }

    expectCentred();
    expect(painted().overlaps(tester.getRect(button)), isFalse);

    // El hueco de debajo del aviso deja llegar al botón.
    final hit = tester.hitTestOnBinding(tester.getCenter(button));
    final material = tester.renderObject(
      find
          .descendant(
            of: find.byType(SnackBar),
            matching: find.byType(Material),
          )
          .first,
    );
    expect(hit.path.map((e) => e.target), isNot(contains(material)));

    // Al girar con el aviso a la vista sigue igual de ancho y centrado.
    await rotate(tester);
    await settle(tester);
    expectCentred();

    await tapText(tester, 'Deshacer');
    expect(undone, isTrue);
  }, size: const Size(820, 1180));
}
