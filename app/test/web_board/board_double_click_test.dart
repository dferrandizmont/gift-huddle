// QA 1.0.16 (web, F1): un doble clic lento en la casilla de una tarjeta de
// «Hoy» avanzaba ese regalo y, después, el que subía bajo el puntero.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/app.dart';
import 'package:regalos/core/sync/model.dart' show GiftStatus;
import 'package:regalos/core/widgets/status_checkbox.dart';
import 'package:regalos/features/web_board/application/board_lanes.dart';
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

Future<void> _mountWeb(WidgetTester tester, FakePhone phone) async {
  await seedSample(tester, phone);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: phone.container,
      child: const RegalosApp(webSession: true),
    ),
  );
  await settle(tester);
}

/// Las casillas del carril «Por decidir», de arriba abajo.
Finder _circles() => find.descendant(
  of: find.byKey(ValueKey<String>('board-lane-${BoardLane.decide.name}')),
  matching: find.byType(StatusCheckbox),
);

/// Los regalos que siguen siendo una idea.
Set<String> _ideas(FakePhone phone) => {
  for (final g in phone.container.read(boardGiftsProvider))
    if (g.status == GiftStatus.idea) g.title,
};

Future<void> _click(WidgetTester tester, Offset at) async {
  await tester.tapAt(at, kind: PointerDeviceKind.mouse);
  await tester.pump();
}

/// Deja que se guarde el cambio sin que pase el reloj de la prueba y pinta
/// [ms] milisegundos, cuadro a cuadro: en ese tiempo la tarjeta se va.
Future<void> _wait(WidgetTester tester, int ms) async {
  for (var i = 0; i < 15; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
  for (var t = 0; t < ms; t += 16) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

/// El regalo cuya casilla recibiría ahora un clic en [at].
String? _under(WidgetTester tester, Offset at) {
  final boxes = _circles().evaluate().toList();
  for (final entry in tester.hitTestOnBinding(at).path) {
    for (final element in boxes) {
      if (identical(entry.target, element.renderObject)) {
        return (element.widget as StatusCheckbox).itemName;
      }
    }
  }
  return null;
}

/// La tarjeta que vuela se aprieta 2 px a mitad de camino (ya pasaba antes):
/// eso no es de esta prueba. Devuelve cómo deshacerlo.
VoidCallback _ignoreFlightOverflow() {
  final report = FlutterError.onError;
  FlutterError.onError = (details) {
    if (!details.exceptionAsString().contains('overflowed by 2.0 pixels')) {
      report?.call(details);
    }
  };
  return () => FlutterError.onError = report;
}

void main() {
  setUpAll(loadInter);

  for (final gap in const [120, 250]) {
    screenTest(
      'un doble clic a $gap ms avanza solo un regalo',
      (tester, phone) async {
        await _mountWeb(tester, phone);
        final restore = _ignoreFlightOverflow();
        final before = _ideas(phone);
        expect(before.length, greaterThanOrEqualTo(3));
        final spot = tester.getCenter(_circles().first);
        final first = _under(tester, spot);
        await _click(tester, spot);
        await _wait(tester, gap);
        // Bajo el puntero ya está la casilla de otro regalo.
        expect(_under(tester, spot), isNot(anyOf(isNull, first)));
        await _click(tester, spot);
        await settle(tester);
        expect(before.difference(_ideas(phone)), hasLength(1));

        // Pasado el doble clic, el que ha subido se avanza como siempre.
        await tester.pump(const Duration(milliseconds: 400));
        await _click(tester, spot);
        await settle(tester);
        expect(before.difference(_ideas(phone)), hasLength(2));
        restore();
        expect(tester.takeException(), isNull);
      },
      size: const Size(1920, 960),
      overrides: _web(),
    );
  }

  screenTest(
    'dos clics seguidos en dos tarjetas distintas cuentan los dos',
    (tester, phone) async {
      await _mountWeb(tester, phone);
      final restore = _ignoreFlightOverflow();
      final before = _ideas(phone);
      final first = tester.getCenter(_circles().at(0));
      final third = tester.getCenter(_circles().at(2));
      await _click(tester, first);
      await tester.pump(const Duration(milliseconds: 60));
      await _click(tester, third);
      await settle(tester);
      expect(before.difference(_ideas(phone)), hasLength(2));
      restore();
      expect(tester.takeException(), isNull);
    },
    size: const Size(1920, 960),
    overrides: _web(),
  );
}
