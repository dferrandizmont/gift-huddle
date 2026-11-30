// Los editores avisan a la web de que están abiertos y de si guardan: con uno
// abierto «Actualizar» no recarga, y al cerrarlo deja de contar (sin fichas
// olvidadas). Fuera de la web (el registro por defecto) no se guarda nada.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/gifts/presentation/gift_editor_screen.dart';
import 'package:regalos/features/web_device/application/web_pending_work.dart';

import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';

final _editor = find.byType(GiftEditorScreen);

Finder _field(String label) => find.byWidgetPredicate(
  (w) => w is TextField && w.decoration?.labelText == label,
);

Future<void> _openEditor(WidgetTester tester, FakePhone phone) async {
  await seedSample(tester, phone);
  await tester.runAsync(() async {
    await familyOf(phone).upsertGift(
      Gift(
        id: 'pw',
        recipientId: 'aritz',
        title: 'Peonza lisa',
        status: GiftStatus.idea,
        rawStatus: 'idea',
        surprise: false,
        year: 2026,
      ),
    );
  });
  await pumpRegalos(tester, phone);
  await tapText(tester, 'Aritz');
  await tapText(tester, 'Peonza lisa');
  expect(find.text('Editar regalo'), findsOneWidget);
}

void main() {
  final work = WebPendingWork();
  screenTest(
    'the web session registry sees the open editor and forgets it on close',
    (tester, phone) async {
      expect(work.hasEditors, isFalse);
      await _openEditor(tester, phone);
      expect(work.hasEditors, isTrue);
      expect(work.saving, isFalse);

      await tester.enterText(_field('Regalo'), 'Otro título');
      await tester.pump();
      await tester.binding.handlePopRoute();
      await settle(tester);
      await tester.tap(find.text('Descartar'));
      await settle(tester);
      expect(_editor, findsNothing);
      expect(work.hasEditors, isFalse, reason: 'the editor unregistered');
    },
    size: const Size(390, 2600),
    overrides: [webPendingWorkProvider.overrideWithValue(work)],
  );

  screenTest('without the web session (mobile) nothing is registered', (
    tester,
    phone,
  ) async {
    await _openEditor(tester, phone);
    final registry = ProviderScope.containerOf(tester.element(_editor))
        .read(webPendingWorkProvider);
    expect(registry.hasEditors, isFalse);
    expect(registry.saving, isFalse);
  }, size: const Size(390, 2600));
}
