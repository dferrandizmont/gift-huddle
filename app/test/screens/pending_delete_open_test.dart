// QA iOS 1.0.17 (F2): un regalo recién borrado sigue a la vista mientras se
// puede deshacer, pero ya no se abre: se abría y acababa diciendo que este
// móvil no podía verlo.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/family/presentation/reparto_sheet.dart';
import 'package:regalos/features/gifts/presentation/gift_editor_screen.dart';

import '../helpers/memory_stores.dart' show FakePhone;
import '../helpers/screens.dart';

const _tall = Size(390, 1500);
const _pending = 'Se eliminará «Patinete»';

Future<void> _openPatinete(WidgetTester tester, FakePhone phone) async {
  await seedSample(tester, phone);
  await pumpRegalos(tester, phone);
  await tester.tap(find.text('Aritz'));
  await settle(tester);
  await tapText(tester, 'Patinete');
  expect(find.byType(GiftEditorScreen), findsOneWidget);
}

Future<void> _deleteFromEditor(WidgetTester tester) async {
  await tester.scrollUntilVisible(
    find.text('Eliminar regalo'),
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await settle(tester);
  await tapText(tester, 'Eliminar regalo');
  await tapText(tester, 'Eliminar');
  await settle(tester);
}

void main() {
  screenTest('mientras se puede deshacer, el regalo borrado no se abre y el '
      'aviso deja recuperarlo', (tester, phone) async {
    await _openPatinete(tester, phone);
    await _deleteFromEditor(tester);

    await tapText(tester, 'Patinete');
    expect(find.byType(GiftEditorScreen), findsNothing);
    expect(find.text(_pending), findsOneWidget);

    await tester.tap(find.text('Deshacer'));
    await settle(tester);
    await tapText(tester, 'Patinete');
    expect(find.byType(GiftEditorScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, size: _tall);

  screenTest('su casilla de estado dice lo mismo, no que no se puede ver', (
    tester,
    phone,
  ) async {
    await _openPatinete(tester, phone);
    await _deleteFromEditor(tester);

    await tester.tap(
      find.bySemanticsLabel(RegExp('^Cambiar estado de Patinete')),
    );
    await settle(tester);
    expect(find.text(_pending), findsOneWidget);
    expect(find.textContaining('ya no'), findsNothing);
    expect(tester.takeException(), isNull);
  }, size: _tall);

  screenTest('en Reparto tampoco se le cambia quién regala', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    await tester.tap(find.text('Reparto').last);
    await settle(tester);
    await tester.tap(find.text('Todas'));
    await settle(tester);
    final gift = (await familyState(tester, phone)).view.gifts.firstWhere(
      (g) => g.recipientId == 'aritz' && g.giverId == 'us',
    );
    await tester.tap(find.bySemanticsLabel(RegExp('^Nosotros para Aritz: ')));
    await settle(tester);
    // Se borra entrando en él desde la hoja; la hoja sigue detrás.
    await tapText(tester, gift.title);
    await _deleteFromEditor(tester);
    await tester.tap(
      find.bySemanticsLabel(RegExp('^Quién regala: Nosotros')).first,
    );
    await settle(tester);
    await tester.tap(
      find.descendant(
        of: find.byKey(kRepartoSheetKey),
        matching: find.text('Tío Pere'),
      ),
    );
    await settle(tester);

    expect(find.textContaining('Se eliminará «'), findsWidgets);
    expect(find.textContaining('ya no'), findsNothing);
    final after = (await familyState(
      tester,
      phone,
    )).view.gifts.where((g) => g.id == gift.id && g.giverId == 'pere');
    expect(after, isEmpty);
    expect(tester.takeException(), isNull);
  }, size: _tall);
}
