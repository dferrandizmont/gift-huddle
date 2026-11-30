// El aviso de versión nueva sobre la pantalla real de Personas: el botón «+»
// (el extendido de «Añadir regalo») sigue a la vista y se puede pulsar con el
// aviso puesto, en el móvil (390 x 844) y en una tablet en vertical (600 x 800).
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/app.dart';
import 'package:regalos/features/web_device/application/web_version_check.dart';

import '../helpers/screens.dart';
import '../web_device/web_version_test_support.dart';

const _message = 'Hay una versión nueva de Gift Huddle.';

void _fabTest(String name, Size size) => screenTest(name, (
  tester,
  phone,
) async {
  await seedSample(tester, phone);
  final platform = FakeVersionPlatform()..nextId = 'B';
  final check = WebVersionCheck(platform: platform, compiledBuildId: 'A');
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
  expect(find.text(_message), findsOneWidget);

  final fab = find.widgetWithText(FloatingActionButton, 'Añadir regalo');
  expect(fab, findsOneWidget);
  final card = tester.getRect(
    find
        .ancestor(of: find.text(_message), matching: find.byType(DecoratedBox))
        .first,
  );
  expect(card.overlaps(tester.getRect(fab)), isFalse);

  await tester.tap(fab);
  await settle(tester);
  expect(find.text('Nuevo regalo'), findsOneWidget, reason: 'the "+" worked');
  check.dispose();
}, size: size);

void main() {
  _fabTest(
    'phone 390 x 844: "+" stays tappable under the notice',
    const Size(390, 844),
  );
  _fabTest(
    'tablet 600 x 800: "+" stays tappable under the notice',
    const Size(600, 800),
  );
}
