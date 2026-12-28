// QA 1.0.20 web F3: en «Hoy» a 1280 de ancho, bajar la ventana y volver a
// subirla dejaba una franja gris («Too many elements»).
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/app.dart';
import 'package:regalos/features/web_board/presentation/board_lanes_view.dart';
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
    'en «Hoy», bajar la ventana y volver a subirla no rompe nada',
    (tester, phone) async {
      await seedSample(tester, phone);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: phone.container,
          child: const RegalosApp(webSession: true),
        ),
      );
      await settle(tester);
      expect(find.byType(BoardLanesView), findsOneWidget);

      for (final height in [450.0, 800.0, 450.0]) {
        tester.view.physicalSize = Size(1280, height);
        await settle(tester);
        expect(tester.takeException(), isNull, reason: 'a $height de alto');
      }
    },
    size: const Size(1280, 800),
    overrides: _web(),
  );
}
