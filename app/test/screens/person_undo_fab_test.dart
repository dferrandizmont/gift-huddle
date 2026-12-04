import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/family/application/family_controller.dart';

import '../helpers/screens.dart';

/// Los avisos con «Deshacer» de la página de una persona no se solapan con el
/// «+» de «Nuevo regalo»: quedan por encima de él y tocar «Deshacer» devuelve
/// el regalo a como estaba, sin abrir el editor.
void main() {
  const tall = Size(390, 1500);

  Future<Gift> patinete(WidgetTester tester, dynamic phone) async {
    final state = await familyState(tester, phone);
    return state.view.gifts.firstWhere((g) => g.title == 'Patinete');
  }

  /// La superficie visible del aviso (no solo el texto de su acción).
  void expectAboveFab(WidgetTester tester) {
    final bar = find.byType(SnackBar);
    expect(bar, findsOneWidget);
    final fab = find.byType(FloatingActionButton);
    expect(fab, findsOneWidget);
    // El `SnackBar` mide también su margen: se mide la tarjeta que se ve.
    final surface = find
        .descendant(of: bar, matching: find.byType(Material))
        .first;
    final barRect = tester.getRect(surface);
    final fabRect = tester.getRect(fab);
    expect(
      barRect.bottom,
      lessThanOrEqualTo(fabRect.top),
      reason: 'aviso=$barRect botón=$fabRect',
    );
    expect(barRect.overlaps(fabRect), isFalse);
  }

  screenTest(
    'el aviso de cambio de estado queda sobre el «+» y «Deshacer» devuelve '
    'el estado',
    (tester, phone) async {
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      await tester.tap(find.text('Aritz'));
      await settle(tester);
      final before = (await patinete(tester, phone)).status;
      await tester.tap(
        find.bySemanticsLabel(RegExp('^Cambiar estado de Patinete')),
      );
      await settle(tester);
      final changed = (await patinete(tester, phone)).status;
      expect(changed, isNot(before));

      expectAboveFab(tester);
      await tester.tap(find.text('Deshacer'));
      await settle(tester);
      expect(find.text('Nuevo regalo'), findsNothing);
      expect((await patinete(tester, phone)).status, before);
    },
    size: tall,
  );

  screenTest('el aviso de borrar desde el editor también queda sobre el «+» y '
      '«Deshacer» devuelve el regalo', (tester, phone) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    await tester.tap(find.text('Aritz'));
    await settle(tester);
    await tapText(tester, 'Patinete');
    await tester.scrollUntilVisible(
      find.text('Eliminar regalo'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await settle(tester);
    await tapText(tester, 'Eliminar regalo');
    await tapText(tester, 'Eliminar');
    await tester.pumpAndSettle(const Duration(milliseconds: 100));

    expect(find.text('Se eliminará «Patinete»'), findsOneWidget);
    expectAboveFab(tester);
    // El borrado está pendiente hasta que se toca «Deshacer».
    final controller = phone.container.read(familyControllerProvider.notifier);
    final id = (await patinete(tester, phone)).id;
    expect(await controller.visibleGiftDeleteDeadline(id), isNotNull);
    await tester.tap(find.text('Deshacer'));
    await settle(tester);
    expect(find.text('Nuevo regalo'), findsNothing);
    expect(await controller.visibleGiftDeleteDeadline(id), isNull);
    expect((await patinete(tester, phone)).title, 'Patinete');
    expect(find.text('Patinete'), findsOneWidget);
  }, size: tall);
}
