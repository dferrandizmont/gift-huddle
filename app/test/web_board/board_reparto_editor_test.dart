// En el tablero de la web de escritorio el editor es el panel de la derecha, no
// una ruta: la hoja de una casilla de Reparto se va antes de abrirlo, o lo
// taparía.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/app.dart';
import 'package:regalos/features/family/presentation/reparto_sheet.dart';
import 'package:regalos/features/gifts/presentation/gift_editor_screen.dart';
import 'package:regalos/features/web_board/presentation/board_editor_host.dart';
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

  for (final (name, button) in const [
    ('«Añadir regalo»', 'Añadir regalo'),
    ('un regalo de la hoja', 'Pijama de astronautas, talla 8'),
  ]) {
    screenTest(
      'abrir el editor desde la hoja de una casilla con $name la cierra y deja '
      'el panel libre',
      (tester, phone) async {
        await seedSample(tester, phone);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: phone.container,
            child: const RegalosApp(webSession: true),
          ),
        );
        await settle(tester);
        await tester.tap(find.text('Reparto').first);
        await settle(tester);
        await tester.tap(
          find.bySemanticsLabel(RegExp(r'^Nosotros para Aritz')).first,
        );
        await settle(tester);
        final sheet = find.byKey(kRepartoSheetKey);
        expect(sheet, findsOneWidget);

        await tester.tap(
          find.descendant(of: sheet, matching: find.text(button)).first,
        );
        await settle(tester);

        expect(sheet, findsNothing);
        final editor = find.descendant(
          of: find.byType(BoardEditorHost),
          matching: find.byType(GiftEditorScreen),
        );
        expect(editor, findsOneWidget);
        // Sin velo encima: se puede escribir y guardar.
        expect(
          find
              .descendant(of: editor, matching: find.byType(TextField))
              .first
              .hitTestable(),
          findsOneWidget,
        );
      },
      size: const Size(1440, 900),
      overrides: _web(),
    );
  }
}
