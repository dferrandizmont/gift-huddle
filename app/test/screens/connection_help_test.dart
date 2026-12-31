// La ayuda «Si no se puede conectar» (ADR 0014, opción D): se abre desde la
// tarjeta de «Móviles de la familia» y desde Ajustes, y dice una cosa en el
// móvil y otra en la web. Todo son textos de la app: no hace falta conexión.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/app.dart';
import 'package:regalos/features/sharing/presentation/connection_help.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/data/sync_config.dart'
    show syncLikelyBlockedProvider;
import 'package:regalos/features/sync/domain/sync_status.dart';
import 'package:regalos/features/sync/presentation/join_invite_screen.dart';
import 'package:regalos/features/web_device/application/web_app_provider.dart';
import 'package:regalos/features/web_device/application/web_device_providers.dart';
import 'package:regalos/features/web_device/application/web_sync_engine.dart'
    show WebSyncStatus;
import 'package:regalos/l10n/app_localizations.dart';

import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';
import '../web_device/presentation/gate_test_support.dart';

class _OfflineSync extends SyncController {
  @override
  SyncStatus build() => const SyncStatus(SyncPhase.offline);
}

List<Override> _offline({required bool blocked}) => [
  syncControllerProvider.overrideWith(_OfflineSync.new),
  syncLikelyBlockedProvider.overrideWith((ref) => Stream.value(blocked)),
];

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

AppLocalizations _l10n(WidgetTester tester) =>
    AppLocalizations.of(tester.element(find.byType(Scaffold).first));

Future<void> _openDevices(WidgetTester tester, FakePhone phone) async {
  await seedSample(tester, phone);
  await tester.runAsync(() => familyOf(phone).markPaired());
  await pumpRegalos(tester, phone);
  await tester.tap(find.text('Ajustes').last);
  await settle(tester);
  await tapText(tester, 'Móviles del grupo');
}

Future<void> _openFromSettings(WidgetTester tester) async {
  await tester.tap(find.text('Ajustes').last);
  await settle(tester);
  final row = find.text(_l10n(tester).connectionHelpTitle);
  await tester.scrollUntilVisible(
    row,
    200,
    scrollable: find.byType(Scrollable).last,
  );
  await settle(tester);
  await tester.tap(row);
  await settle(tester);
}

/// El nombre exacto del botón de pegar el enlace, dentro del paso de la ayuda.
Finder _inviteStep(AppLocalizations l10n) =>
    find.textContaining('› ${l10n.devicesPasteLinkTitle}');

void main() {
  setUpAll(loadInter);

  screenTest(
    'la pista del bloqueo abre la ayuda, y «Entendido» la cierra',
    (tester, phone) async {
      await _openDevices(tester, phone);
      final l10n = _l10n(tester);
      await tester.tap(find.text(l10n.connectionHelpAction));
      await settle(tester);
      expect(find.byType(ConnectionHelp), findsOneWidget);
      expect(find.text(l10n.connectionHelpSavedBody), findsOneWidget);
      expect(find.text(l10n.connectionHelpNetworkBody), findsOneWidget);
      expect(find.text(l10n.connectionHelpComputerBody), findsOneWidget);
      expect(find.text(l10n.connectionHelpKeepBody), findsOneWidget);
      expect(_inviteStep(l10n), findsOneWidget);
      expect(find.text(l10n.connectionHelpLastResort), findsOneWidget);
      await tester.ensureVisible(find.text(l10n.actionUnderstood));
      await tester.tap(find.text(l10n.actionUnderstood));
      await settle(tester);
      expect(find.byType(ConnectionHelp), findsNothing);
    },
    overrides: _offline(blocked: true),
  );

  screenTest('el paso del enlace dice la ruta entera y deja pegarlo ya', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    await _openFromSettings(tester);
    // Con un grupo falta «Unirme a otro grupo»; sin app, la bienvenida.
    expect(
      find.textContaining(
        've a Móviles del grupo › Más opciones › Unirme a otro grupo › '
        'Pegar un enlace de invitación',
      ),
      findsOneWidget,
    );
    expect(
      find.textContaining('Unirme a un grupo › Unirme con un enlace'),
      findsOneWidget,
    );
    final direct = find.widgetWithText(
      TextButton,
      'Pegar un enlace de invitación',
    );
    await tester.ensureVisible(direct);
    await tester.tap(direct);
    await settle(tester);
    expect(find.byType(JoinInviteScreen), findsOneWidget);
    expect(find.byType(ConnectionHelp), findsNothing);
  }, size: const Size(390, 1200));

  screenTest(
    'sin bloqueo probable no sale la acción de ayuda',
    (tester, phone) async {
      await _openDevices(tester, phone);
      expect(find.text(_l10n(tester).connectionHelpAction), findsNothing);
    },
    overrides: _offline(blocked: false),
  );

  for (final brightness in Brightness.values) {
    screenTest(
      'desde Ajustes, con letra grande en pantalla estrecha · ${brightness.name}',
      (tester, phone) async {
        await seedSample(tester, phone);
        await pumpRegalos(tester, phone);
        await _openFromSettings(tester);
        expect(find.byType(ConnectionHelp), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
      size: const Size(320, 640),
      textScale: 2,
      brightness: brightness,
    );
  }

  screenTest(
    'en una tablet, la hoja no pasa de 560 de ancho',
    (tester, phone) async {
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      await _openFromSettings(tester);
      expect(
        tester.getSize(find.byType(ConnectionHelp)).width,
        lessThanOrEqualTo(560),
      );
      expect(tester.takeException(), isNull);
    },
    size: const Size(1280, 800),
  );

  for (final (name, size) in const [
    ('tablero', Size(1280, 800)),
    ('estrecha', Size(390, 844)),
  ]) {
    screenTest(
      'en la web habla de este navegador, sin lo de las invitaciones · $name',
      (tester, phone) async {
        await seedSample(tester, phone);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: phone.container,
            child: const RegalosApp(webSession: true),
          ),
        );
        await settle(tester);
        await tester.tap(find.text('Ajustes').last);
        await settle(tester);
        // En la ventana estrecha la fila está en la lista de Ajustes; en el
        // tablero, al final de «Acerca de».
        final l10n = _l10n(tester);
        final row = find.text(l10n.connectionHelpTitle);
        if (size.width < 800) {
          await tester.scrollUntilVisible(
            row,
            200,
            scrollable: find.byType(Scrollable).last,
          );
        }
        await tester.ensureVisible(row);
        await settle(tester);
        await tester.tap(row);
        await settle(tester);
        expect(find.text(l10n.connectionHelpSavedBodyWeb), findsOneWidget);
        expect(find.text(l10n.connectionHelpNetworkBodyWeb), findsOneWidget);
        expect(find.text(l10n.connectionHelpKeepBodyWeb), findsOneWidget);
        expect(find.text(l10n.connectionHelpComputerBody), findsNothing);
        expect(_inviteStep(l10n), findsNothing);
        expect(find.text(l10n.devicesPasteLinkTitle), findsNothing);
        expect(tester.takeException(), isNull);
      },
      size: size,
      overrides: _web(),
    );
  }
}
