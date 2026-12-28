// «Actualizar» de la web no recarga mientras una escritura local sigue en
// curso, aunque la hoja que la pidió ya se haya cerrado: añadir una persona,
// pulsar «Guardar» y tener el disco (IndexedDB) tardando.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/app.dart';
import 'package:regalos/app/root_navigator.dart';
import 'package:regalos/features/web_device/application/web_pending_work.dart';
import 'package:regalos/features/web_device/application/web_version_check.dart';

import '../helpers/screens.dart';
import '../web_device/web_version_test_support.dart';

/// Deja pasar [time] repintando y dando huecos de tiempo real: la cola de
/// escrituras del controlador nace en la zona real (ver `settle`).
Future<void> _wait(WidgetTester tester, Duration time) async {
  var left = time;
  const step = Duration(milliseconds: 100);
  while (left > Duration.zero) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    final next = left < step ? left : step;
    await tester.pump(next);
    left -= next;
  }
}

void main() {
  final work = WebPendingWork();
  screenTest(
    'a person saved from the sheet: Update is blocked while the write lasts, '
    'then reloads',
    (tester, phone) async {
      await seedSample(tester, phone);
      final platform = FakeVersionPlatform()..nextId = 'B';
      final check = WebVersionCheck(
        platform: platform,
        compiledBuildId: 'A',
        // The same two steps WebBootstrap passes.
        prepareReload: () => work.settle(const Duration(seconds: 3)),
        reloadBlocked: () => webReloadBlocked(
          sessionOpen: true,
          work: work,
          popupOpen: () =>
              phone.container.read(rootNavigationProvider).hasPopup,
        ),
      );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: phone.container,
          child: RegalosApp(versionCheck: check),
        ),
      );
      await settle(tester);
      check.start();
      await tester.pump();
      await settle(tester);
      expect(check.visible, isTrue);
      expect(work.writesInFlight, 0);

      // The disk now takes 5 s per write.
      phone.files.writeDelay = const Duration(seconds: 5);
      await tapLabel(tester, 'Añadir persona');
      await tester.enterText(find.widgetWithText(TextField, 'Nombre'), 'Leo');
      await tester.tap(find.text('Guardar'));
      await tester.pump();
      await _wait(tester, const Duration(milliseconds: 500));
      expect(
        phone.container.read(rootNavigationProvider).hasPopup,
        isFalse,
        reason: 'the sheet is closed',
      );
      expect(work.writesInFlight, greaterThan(0), reason: 'the write is not');

      await tester.tap(find.text('Actualizar'));
      await _wait(tester, const Duration(milliseconds: 100));
      // prepareReload waits up to 3 s for the write; it is still pending.
      await _wait(tester, const Duration(seconds: 3, milliseconds: 200));
      expect(platform.reloads, 0);
      expect(check.blocked, isTrue);
      expect(find.text('Actualizar'), findsOneWidget);

      // The write ends; pressing again reloads.
      for (var i = 0; i < 80 && work.writesInFlight > 0; i++) {
        await _wait(tester, const Duration(milliseconds: 500));
      }
      expect(work.writesInFlight, 0);
      await tester.tap(find.text('Actualizar'));
      await _wait(tester, const Duration(milliseconds: 300));
      expect(platform.reloads, 1);
      check.dispose();
    },
    size: const Size(390, 844),
    inlineDocumentTasks: true,
    overrides: [webPendingWorkProvider.overrideWithValue(work)],
  );
}
