import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/app.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/web_board/presentation/board_lanes_view.dart';
import 'package:regalos/features/web_device/application/web_app_provider.dart';
import 'package:regalos/features/web_device/application/web_device_providers.dart';
import 'package:regalos/features/web_device/application/web_sync_engine.dart'
    show WebSyncStatus;

import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';
import '../web_device/presentation/gate_test_support.dart';
import 'delivery_fakes.dart';

const _confirmed = WebDeviceState(
  status: WebSyncStatus.confirmed,
  hasRoots: true,
  setAsideChanges: 0,
  persistenceDenied: false,
);

List<Override> _web() => [
  webAppProvider.overrideWithValue(true),
  webGateActionsProvider.overrideWithValue(FakeGateActions()),
  webDeviceStateProvider.overrideWithValue(_confirmed),
];

Future<void> _openTio(WidgetTester tester, FakePhone phone) async {
  await seedSample(tester, phone);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: phone.container,
      child: const RegalosApp(webSession: true),
    ),
  );
  await settle(tester);
  phone.container.read(routerProvider).go('/occasions/seed-tio');
  await settle(tester);
}

Finder key(String value) => find.byKey(ValueKey<String>(value));

void main() {
  setUpAll(loadInter);
  final service = FakeDeliveries();
  setUp(() => service.budgets.clear());

  final overrides = [
    ..._web(),
    ...deliveryOverrides(
      service: service,
      review: () => [tioSection()],
      years: (id) => id == 'seed-tio' ? [2026, 2025] : const [],
      editionGifts: (edition) => edition.occasionId != 'seed-tio'
          ? const []
          : [
              if (edition.year == 2025)
                fakeGift('p2', 'Tren de madera', status: GiftStatus.wrapped),
              if (edition.year == 2026)
                fakeGift(
                  'n2',
                  'Puzle de 48 piezas',
                  status: GiftStatus.delivered,
                ),
            ],
    ),
  ];

  screenTest(
    'a 1280 y con la letra más grande la cabecera no se desborda',
    (tester, phone) async {
      await _openTio(tester, phone);
      expect(key('board-review'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    size: const Size(1280, 800),
    textScale: 1.5,
    overrides: overrides,
  );

  screenTest(
    'en el tablero: entregas, año, entregados y presupuesto',
    (tester, phone) async {
      await _openTio(tester, phone);
      expect(find.text('Entregas pendientes'), findsOneWidget);
      expect(key('board-review'), findsOneWidget);
      expect(find.byType(BoardLanesView), findsOneWidget);

      await tester.tap(key('board-delivered'));
      await settle(tester);
      expect(find.text('Puzle de 48 piezas'), findsOneWidget);
      await tester.tap(find.byTooltip('Cerrar'));
      await settle(tester);

      await tester.tap(key('board-budget'));
      await settle(tester);
      await tester.enterText(key('budget-sheet-field'), '300');
      await tapText(tester, 'Guardar');
      expect(service.budgets, [((occasionId: 'seed-tio', year: 2026), 30000)]);

      await tester.tap(key('edition-year-2025'));
      await settle(tester);
      expect(find.byType(BoardLanesView), findsNothing);
      expect(find.text('Por entregar'), findsOneWidget);
      expect(find.text('Tren de madera'), findsOneWidget);
      expect(find.text('Tió 2025'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    size: const Size(1440, 900),
    overrides: overrides,
  );
}
