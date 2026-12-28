// QA 1.0.20 web F4: «Nueva persona» desde la barra lateral salía con el ancho
// de la barra, abajo a la izquierda.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/app.dart';
import 'package:regalos/features/web_board/presentation/board_sidebar.dart';
import 'package:regalos/features/web_device/application/web_app_provider.dart';
import 'package:regalos/features/web_device/application/web_device_providers.dart';
import 'package:regalos/features/web_device/application/web_sync_engine.dart'
    show WebSyncStatus;

import '../helpers/fonts.dart';
import '../helpers/screens.dart';
import '../web_device/presentation/gate_test_support.dart';

List<Override> _web() => [
  webAppProvider.overrideWithValue(true),
  webGateActionsProvider.overrideWithValue(FakeGateActions()),
  webDeviceStateProvider.overrideWithValue(
    const WebDeviceState(
      status: WebSyncStatus.confirmed,
      hasRoots: true,
      setAsideChanges: 0,
      persistenceDenied: false,
    ),
  ),
];

void main() {
  setUpAll(loadInter);

  screenTest(
    'la hoja de una persona nueva desde la barra lateral se abre a su ancho '
    'y centrada',
    (tester, phone) async {
      await seedSample(tester, phone);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: phone.container,
          child: const RegalosApp(webSession: true),
        ),
      );
      await settle(tester);

      final add = find.descendant(
        of: find.byType(BoardSidebar),
        matching: find.text('Nueva persona'),
      );
      await tester.ensureVisible(add);
      await settle(tester);
      await tester.tap(add);
      await settle(tester);

      final field = tester.getRect(find.byType(TextField).last);
      expect(field.width, greaterThan(400));
      expect(field.center.dx, closeTo(720, 1));
    },
    size: const Size(1440, 900),
    overrides: _web(),
  );
}
