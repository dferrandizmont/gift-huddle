// Los carriles solo construyen las filas que se ven (y las de justo
// alrededor): lo que hacían con la lista entera (seguir la marca del teclado,
// volar a su sitio, arrastrar) sigue igual con las filas sin construir.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/app.dart';
import 'package:regalos/core/motion/rect_flight.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/web_board/application/board_lanes.dart';
import 'package:regalos/features/web_board/application/board_metrics.dart';
import 'package:regalos/features/web_board/presentation/board_cursor.dart';
import 'package:regalos/features/web_board/presentation/board_gift_table.dart';
import 'package:regalos/features/web_board/presentation/board_lane_move.dart';
import 'package:regalos/features/web_board/presentation/board_lanes_view.dart';
import 'package:regalos/features/web_board/presentation/board_sidebar.dart';
import 'package:regalos/features/web_device/application/web_app_provider.dart';
import 'package:regalos/features/web_device/application/web_device_providers.dart';
import 'package:regalos/features/web_device/application/web_sync_engine.dart'
    show WebSyncStatus;

import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart';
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

/// La muestra con 60 ideas y 60 decididos más, de «Idea 00» a «Idea 59» y de
/// «Listo 00» a «Listo 59», sin ocasión (van detrás de las de la muestra).
Future<void> _mountLong(WidgetTester tester, FakePhone phone) async {
  await seedSample(tester, phone);
  final family = phone.container.read(familyControllerProvider.notifier);
  await tester.runAsync(() async {
    for (final (prefix, status) in const [
      ('Idea', GiftStatus.idea),
      ('Listo', GiftStatus.decided),
    ]) {
      for (var i = 0; i < 60; i++) {
        final n = '$i'.padLeft(2, '0');
        await family.upsertGift(
          Gift(
            id: '$prefix$n',
            recipientId: 'nora',
            title: '$prefix $n',
            status: status,
            rawStatus: status.name,
            surprise: false,
            year: 2026,
          ),
        );
      }
    }
  });
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: phone.container,
      child: const RegalosApp(webSession: true),
    ),
  );
  await settle(tester);
}

Finder _lane(BoardLane lane) =>
    find.byKey(ValueKey<String>('board-lane-${lane.name}'));

Finder _inLane(BoardLane lane, String title) =>
    find.descendant(of: _lane(lane), matching: find.text(title));

ScrollPosition _scrollOf(WidgetTester tester, BoardLane lane) => tester
    .state<ScrollableState>(
      find.descendant(of: _lane(lane), matching: find.byType(Scrollable)),
    )
    .position;

/// Pulsa [key] [times] veces y comprueba tras cada una que la fila marcada se
/// ve entera en su lista.
Future<void> _walk(
  WidgetTester tester,
  FakePhone phone,
  LogicalKeyboardKey key,
  int times,
) async {
  final cursor = phone.container.read(boardGiftCursorProvider);
  for (var i = 0; i < times; i++) {
    await tester.sendKeyEvent(key);
    await settle(tester);
    final row = find.byWidgetPredicate(
      (w) => w is BoardCursorTarget && w.giftId == cursor.current,
    );
    expect(row, findsOneWidget, reason: 'paso $i: ${cursor.current}');
    final view = tester.getRect(
      find.ancestor(of: row, matching: find.byType(Scrollable)).first,
    );
    final rect = tester.getRect(row);
    expect(
      rect.top >= view.top - 0.5 && rect.bottom <= view.bottom + 0.5,
      isTrue,
      reason: 'paso $i: ${cursor.current} en $rect, lista $view',
    );
  }
}

/// Lo que vuela encima de todo.
Finder get _flying => find.byWidgetPredicate(
  (w) =>
      w is Positioned &&
      w.width != null &&
      w.height != null &&
      w.child is IgnorePointer,
);

void main() {
  setUpAll(loadInter);

  for (final reduce in [false, true]) {
    screenTest(
      'la marca del teclado se ve entera al bajar y al subir por un carril '
      '(reducir movimiento: $reduce)',
      (tester, phone) async {
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            FakeAccessibilityFeatures(disableAnimations: reduce);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
        await _mountLong(tester, phone);
        await _walk(tester, phone, LogicalKeyboardKey.arrowDown, 24);
        await _walk(tester, phone, LogicalKeyboardKey.arrowUp, 22);
      },
      size: const Size(1280, 720),
      overrides: _web(),
    );
  }

  screenTest(
    'la marca del teclado se ve entera al bajar y al subir por la tabla de '
    'una persona',
    (tester, phone) async {
      await _mountLong(tester, phone);
      await tester.tap(
        find.descendant(
          of: find.byType(BoardSidebar),
          matching: find.text('Nora'),
        ),
      );
      await settle(tester);
      await _walk(tester, phone, LogicalKeyboardKey.arrowDown, 30);
      await _walk(tester, phone, LogicalKeyboardKey.arrowUp, 28);
    },
    size: const Size(1280, 720),
    overrides: _web(),
  );

  screenTest(
    'un carril largo solo construye lo que se ve y se desplaza hasta el final',
    (tester, phone) async {
      await _mountLong(tester, phone);
      final rows = find.descendant(
        of: _lane(BoardLane.decide),
        matching: find.byType(BoardGiftRow),
      );
      expect(rows.evaluate().length, inInclusiveRange(8, 30));
      expect(_inLane(BoardLane.decide, 'Idea 59'), findsNothing);
      final position = _scrollOf(tester, BoardLane.decide);
      position.jumpTo(position.maxScrollExtent);
      await tester.pump();
      position.jumpTo(position.maxScrollExtent);
      await settle(tester);
      expect(_inLane(BoardLane.decide, 'Idea 59'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    size: const Size(1920, 960),
    overrides: _web(),
  );

  screenTest(
    'la marca del teclado lleva el carril hasta una fila sin construir',
    (tester, phone) async {
      await _mountLong(tester, phone);
      final cursor = phone.container.read(boardGiftCursorProvider);
      cursor.set('Idea49');
      await settle(tester);
      final row = _inLane(BoardLane.decide, 'Idea 49');
      expect(row, findsOneWidget);
      final lane = tester.getRect(_lane(BoardLane.decide));
      expect(lane.contains(tester.getCenter(row)), isTrue);
      // Y con la flecha, a la de al lado.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(tester);
      expect(cursor.current, 'Idea50');
      expect(tester.takeException(), isNull);
    },
    size: const Size(1920, 960),
    overrides: _web(),
  );

  screenTest(
    'un regalo que va a un sitio que no se ve también vuela',
    (tester, phone) async {
      await _mountLong(tester, phone);
      final position = _scrollOf(tester, BoardLane.decide);
      position.jumpTo(position.maxScrollExtent);
      await tester.pump();
      position.jumpTo(position.maxScrollExtent);
      await settle(tester);
      // «Idea 59» pasa detrás de «Idea», delante de los sesenta «Listo»: con
      // el carril de destino al final, su sitio queda por encima.
      final buy = _scrollOf(tester, BoardLane.buy);
      buy.jumpTo(buy.maxScrollExtent);
      await tester.pump();
      buy.jumpTo(buy.maxScrollExtent);
      await settle(tester);
      final row = find.ancestor(
        of: _inLane(BoardLane.decide, 'Idea 59'),
        matching: find.byType(BoardGiftRow),
      );
      await tester.tap(
        find.descendant(of: row, matching: find.byType(InkResponse)).first,
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      await tester.pump(const Duration(milliseconds: 120));
      expect(_inLane(BoardLane.buy, 'Idea 59'), findsNothing);
      expect(
        find.descendant(of: _flying, matching: find.text('Idea 59')),
        findsOneWidget,
      );
      await settle(tester);
      expect(_flying, findsNothing);
      // Y no queda nada suyo que se quede con el próximo vuelo.
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is FlightTarget &&
              w.flightKey == BoardGiftRow.flightKeyOf('Idea59'),
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
    size: const Size(1920, 960),
    inlineDocumentTasks: true,
    overrides: _web(),
  );

  screenTest(
    'el arrastre sigue aunque el carril se desplace y su fila quede lejos',
    (tester, phone) async {
      await _mountLong(tester, phone);
      final from = tester.getCenter(_inLane(BoardLane.decide, 'Idea 00'));
      final gesture = await tester.startGesture(
        from,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await gesture.moveBy(const Offset(12, 0));
      await tester.pump();
      final position = _scrollOf(tester, BoardLane.decide);
      position.jumpTo(position.maxScrollExtent);
      await tester.pump();
      final pointer = phone.container.read(boardDragPointerProvider);
      await gesture.moveTo(tester.getCenter(_lane(BoardLane.arrive)));
      await tester.pump();
      expect(pointer.value, isNotNull);
      await gesture.up();
      await settle(tester);
      expect(pointer.value, isNull);
      expect(
        phone.container
            .read(boardGiftsProvider)
            .firstWhere((g) => g.id == 'Idea00')
            .status,
        GiftStatus.bought,
      );
      expect(tester.takeException(), isNull);
    },
    size: const Size(1920, 960),
    overrides: _web(),
  );

  screenTest(
    'la tabla de una persona solo construye lo que se ve y sigue a la marca',
    (tester, phone) async {
      await _mountLong(tester, phone);
      await tester.tap(
        find
            .descendant(
              of: find.byType(BoardSidebar),
              matching: find.text('Nora'),
            )
            .first,
      );
      await settle(tester);
      final rows = find.byType(BoardGiftTableRow);
      expect(rows.evaluate().length, inInclusiveRange(8, 45));
      expect(find.text('Listo 59'), findsNothing);
      phone.container.read(boardGiftCursorProvider).set('Listo59');
      await settle(tester);
      final row = find.ancestor(
        of: find.text('Listo 59'),
        matching: find.byType(BoardGiftTableRow),
      );
      expect(row, findsOneWidget);
      expect(tester.getRect(row).bottom, lessThanOrEqualTo(960));
      expect(tester.takeException(), isNull);
    },
    size: const Size(1920, 960),
    overrides: _web(),
  );
}
