// En el tablero de la web, la tarjeta «Tió 2027» abre Ocasiones en 2027.
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/app.dart';
import 'package:regalos/features/web_board/presentation/board_occasion_strip.dart';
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
    'en el tablero, «Ver todas» y la tarjeta «Tió 2027» enseñan 2027',
    (tester, phone) async {
      await withClock(Clock.fixed(DateTime(2026, 12, 28, 10)), () async {
        await seedSample(tester, phone);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: phone.container,
            child: const RegalosApp(webSession: true),
          ),
        );
        await settle(tester);
        await tester.tap(find.text('Ocasiones').first);
        await settle(tester);

        final card = find.ancestor(
          of: find.text('Tió 2027'),
          matching: find.byType(BoardOccasionCard),
        );
        await tester.ensureVisible(card.first);
        await settle(tester);
        await tester.tap(card.first);
        await settle(tester);

        bool selected(int year) => tester
            .widgetList<Semantics>(
              find.ancestor(
                of: find.byKey(ValueKey<String>('edition-year-$year')),
                matching: find.byType(Semantics),
              ),
            )
            .any((s) => s.properties.selected == true);
        expect(selected(2027), isTrue);
        expect(selected(2026), isFalse);
      });
    },
    size: const Size(1440, 900),
    overrides: _web(),
  );
}
