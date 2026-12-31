// En el tablero de la web, una idea tampoco es una compra pendiente: las
// tarjetas de ocasión, la cabecera de una celebración y la barra lateral.
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/app.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/features/web_board/presentation/board_occasion_strip.dart';
import 'package:regalos/features/web_board/presentation/board_sidebar.dart';
import 'package:regalos/features/web_device/application/web_app_provider.dart';
import 'package:regalos/features/web_device/application/web_device_providers.dart';
import 'package:regalos/features/web_device/application/web_sync_engine.dart'
    show WebSyncStatus;

import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart';
import '../helpers/mixed_ideas.dart';
import '../helpers/screens.dart';
import '../web_device/presentation/gate_test_support.dart';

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

final _november = Clock.fixed(DateTime(2026, 11, 2, 10));

void main() {
  setUpAll(loadInter);

  void board(
    String description,
    Future<void> Function(WidgetTester tester, FakePhone phone) body,
  ) {
    screenTest(
      description,
      (tester, phone) async {
        await withClock(_november, () async {
          await seedMixedIdeas(tester, phone);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: phone.container,
              child: const RegalosApp(webSession: true),
            ),
          );
          await settle(tester);
          await body(tester, phone);
        });
      },
      size: const Size(1536, 900),
      overrides: _web(),
    );
  }

  Finder inCards(Pattern text) => find.descendant(
    of: find.byType(BoardOccasionCard),
    matching: find.textContaining(text),
  );

  Finder inSidebar(Pattern text) => find.descendant(
    of: find.byType(BoardSidebar),
    matching: find.textContaining(text),
  );

  board('las tarjetas de ocasión cuentan las ideas aparte', (
    tester,
    phone,
  ) async {
    expect(inCards(loose('2 de 3 comprados · 4 ideas')), findsOneWidget);
    // Solo ideas: se dice cuántas y no hay barra.
    expect(inCards(loose('· 1 idea')), findsOneWidget);
    expect(inCards('0 de 1'), findsNothing);
    final bars = find.descendant(
      of: find.byType(BoardOccasionCard),
      matching: find.byType(AnimatedFractionallySizedBox),
    );
    // La de la fiesta (2 de 3) y la de Papá Noel (1 de 1).
    expect(
      tester
          .widgetList<AnimatedFractionallySizedBox>(bars)
          .map((b) => b.widthFactor),
      unorderedEquals([2 / 3, 1.0]),
    );
  });

  board('la barra lateral: comprados de lo que no es idea', (
    tester,
    phone,
  ) async {
    expect(inSidebar('1/2'), findsOneWidget);
    expect(inSidebar('2/2'), findsOneWidget);
    expect(inSidebar(loose('3 ideas')), findsOneWidget);
    expect(inSidebar('0/3'), findsNothing);
  });

  board('la cabecera de una celebración', (tester, phone) async {
    phone.container.read(routerProvider).go('/occasions/$kPartyId');
    await settle(tester);
    expect(
      find.textContaining(loose('2 de 3 comprados · 4 ideas')),
      findsWidgets,
    );
    phone.container.read(routerProvider).go('/occasions/seed-kings');
    await settle(tester);
    expect(find.textContaining('0 de 1'), findsNothing);
  });
}
