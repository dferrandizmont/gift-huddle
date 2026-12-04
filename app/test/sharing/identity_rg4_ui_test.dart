// Plan B de identidad (1.0.11), interfaz sin aprobaciones (RG 4): nombres de
// los móviles («Móvil de Nora»), avisos de salud sin pausa ni revisión y los
// mensajes de la web por estado de acceso. En el formato anterior (legacy)
// todo sigue como estaba.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/sharing/presentation/device_sheets.dart'
    show deviceStatusLabel, deviceTitle, webDeviceStatusHint;
import 'package:regalos/features/sharing/presentation/v2_health_notices.dart';
import 'package:regalos/features/sync/application/family_device_review.dart'
    show FamilyDeviceStatus;
import 'package:regalos/features/sync/application/family_devices.dart'
    show FamilyDeviceRow;
import 'package:regalos/features/sync/application/v2_health.dart';
import 'package:regalos/features/web_device/application/web_sync_engine.dart'
    show WebFamilyAccess;
import 'package:regalos/features/web_device/presentation/web_gate.dart';
import 'package:regalos/features/web_device/presentation/web_gate_model.dart';
import 'package:regalos/l10n/app_localizations.dart';
import 'package:regalos/l10n/app_localizations_ca.dart';
import 'package:regalos/l10n/app_localizations_en.dart';
import 'package:regalos/l10n/app_localizations_es.dart';

import '../helpers/fonts.dart';
import '../helpers/pump_app.dart';
import '../web_device/presentation/gate_test_support.dart';

const _people = {'nora': 'Nora', 'leo': 'Leo'};

void main() {
  setUpAll(loadInter);

  group('nombres de los móviles', () {
    final l10n = AppLocalizationsEs();
    const phone = FamilyDeviceRow(
      deviceId: 'n',
      isSelf: false,
      personId: 'nora',
    );
    const web = FamilyDeviceRow(
      deviceId: 'w',
      isSelf: false,
      isWeb: true,
      personId: 'nora',
    );

    test('con las reglas nuevas, «Móvil de Nora» y «Web de Nora»', () {
      String title(FamilyDeviceRow row, {bool phoneOf = true}) => deviceTitle(
        l10n,
        row,
        people: _people,
        selfName: 'Móvil de prueba',
        phoneOf: phoneOf,
      );
      expect(title(phone), 'Móvil de Nora');
      expect(title(web), 'Web de Nora');
      // Antes del corte se llama como siempre.
      expect(title(phone, phoneOf: false), 'Nora');
      // Sin persona, el nombre del móvil o «Otro móvil».
      expect(
        title(
          const FamilyDeviceRow(
            deviceId: 'x',
            isSelf: false,
            deviceName: 'Pixel',
          ),
        ),
        'Pixel',
      );
      expect(
        title(const FamilyDeviceRow(deviceId: 'x', isSelf: false)),
        'Otro móvil',
      );
    });

    test('el estado no habla de aprobar ni de aval', () {
      expect(
        deviceStatusLabel(l10n, FamilyDeviceStatus.noPerson, common4: true),
        'Aún no ha elegido quién es',
      );
      expect(
        deviceStatusLabel(l10n, FamilyDeviceStatus.noPerson),
        'Conectado, sin persona',
      );
      const needsVouch = FamilyDeviceRow(
        deviceId: 'w',
        isSelf: false,
        isWeb: true,
        personId: 'nora',
        needsWebVouch: true,
      );
      expect(webDeviceStatusHint(l10n, needsVouch), contains('aval'));
      expect(webDeviceStatusHint(l10n, needsVouch, common4: true), isNull);
      const inactive = FamilyDeviceRow(
        deviceId: 'w',
        isSelf: false,
        isWeb: true,
        isInactiveWeb: true,
      );
      expect(
        webDeviceStatusHint(l10n, inactive, common4: true),
        isNot(contains('avale')),
      );
    });

    test('los textos nuevos están en los tres idiomas', () {
      for (final texts in <AppLocalizations>[
        AppLocalizationsEs(),
        AppLocalizationsCa(),
        AppLocalizationsEn(),
      ]) {
        expect(texts.identityWhoTitle, isNotEmpty);
        expect(texts.identityWhoBody, isNotEmpty);
        expect(texts.devicesPhoneOf('Nora'), contains('Nora'));
        expect(texts.identityWebOpenAs('Nora'), contains('Nora'));
        expect(texts.identitySelfFixedHint, isNotEmpty);
      }
    });
  });

  group('avisos de salud sin aprobaciones', () {
    Future<void> pump(
      WidgetTester tester,
      V2Health health, {
      required bool common4,
    }) => pumpThemed(
      tester,
      SingleChildScrollView(
        child: V2HealthNotices(
          health: health,
          common4: common4,
          people: _people,
          onReconnect: () {},
          onReview: () {},
        ),
      ),
    );

    final pending = V2Health(
      frozenPeople: const ['leo'],
      pendingSelfPerson: 'nora',
      commonBlocked: true,
      commonPendingWriter: 'n',
      pausedFromPerson: 'nora',
      pausedToPerson: 'leo',
    );

    testWidgets('antes del corte, la pausa y la revisión salen como siempre', (
      tester,
    ) async {
      await pump(tester, pending, common4: false);
      await tester.pumpAndSettle();
      expect(find.text('Sincronización en pausa'), findsOneWidget);
      expect(find.text('Revisar móvil'), findsOneWidget);
    });

    testWidgets('con las reglas nuevas no sale ni pausa ni revisión', (
      tester,
    ) async {
      await pump(tester, pending, common4: true);
      await tester.pumpAndSettle();
      expect(find.text('Sincronización en pausa'), findsNothing);
      expect(find.text('Revisar móvil'), findsNothing);
      expect(find.textContaining('Sorpresas en pausa'), findsNothing);
      expect(find.text('Revisar móviles'), findsNothing);
    });

    testWidgets('con las reglas nuevas, lo que no es aprobación sigue', (
      tester,
    ) async {
      await pump(
        tester,
        V2Health(revokedByOthers: true, frozenPeople: const ['leo']),
        common4: true,
      );
      await tester.pumpAndSettle();
      expect(find.text('Han quitado este móvil de la familia'), findsOneWidget);
    });
  });

  group('la web, un mensaje por estado de acceso', () {
    Widget gate(
      WebGateView view,
      WebFamilyAccess access,
      FakeGateActions actions,
    ) => WebGate(
      view: view,
      actions: actions,
      familyAccess: access,
      child: const Center(child: Text('La app')),
    );

    testWidgets('comprobando', (tester) async {
      await pumpWeb(
        tester,
        gate(
          const WebGateLocked(),
          WebFamilyAccess.checking,
          FakeGateActions(),
        ),
      );
      expect(
        find.text('Comprobando el acceso de este ordenador…'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await unmount(tester);
    });

    testWidgets('el móvil aún no ha elegido quién es', (tester) async {
      await pumpWeb(
        tester,
        gate(
          const WebGateLocked(),
          WebFamilyAccess.noPerson,
          FakeGateActions(),
        ),
      );
      expect(find.text('Falta que el móvil elija quién es'), findsOneWidget);
      expect(find.textContaining('Esta web se abrirá sola'), findsOneWidget);
      expect(find.textContaining('aval'), findsNothing);
      await unmount(tester);
    });

    testWidgets('se quitó el acceso: se puede conectar otra vez', (
      tester,
    ) async {
      final actions = FakeGateActions();
      await pumpWeb(
        tester,
        gate(const WebGateLocked(), WebFamilyAccess.revoked, actions),
      );
      expect(find.text('Se quitó este acceso'), findsOneWidget);
      await tester.tap(find.text('Conectar otra vez'));
      await tester.pump();
      expect(actions.calls, ['reconnect']);
      await unmount(tester);
    });

    testWidgets('hay que emparejar otra vez desde el móvil', (tester) async {
      await pumpWeb(
        tester,
        gate(
          const WebGateDisconnected(unsentChanges: 2),
          WebFamilyAccess.rePair,
          FakeGateActions(),
        ),
      );
      expect(find.text('Vuelve a emparejar este ordenador'), findsOneWidget);
      expect(find.text('Este ordenador ya no está conectado'), findsNothing);
      expect(find.text('Conectar otra vez'), findsOneWidget);
      await unmount(tester);
    });

    testWidgets('abierta o antes del corte, la puerta de siempre', (
      tester,
    ) async {
      await pumpWeb(
        tester,
        gate(const WebGateOpen(), WebFamilyAccess.open, FakeGateActions()),
      );
      expect(find.text('La app'), findsOneWidget);
      await pumpWeb(
        tester,
        gate(
          const WebGateDisconnected(),
          WebFamilyAccess.legacy,
          FakeGateActions(),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Este ordenador ya no está conectado'), findsOneWidget);
      await unmount(tester);
    });

    for (final size in [desktopSize, phoneSize]) {
      for (final locale in const ['es', 'ca', 'en']) {
        testWidgets('${size.width.toInt()} · $locale sin desbordes', (
          tester,
        ) async {
          for (final access in const [
            WebFamilyAccess.checking,
            WebFamilyAccess.noPerson,
            WebFamilyAccess.revoked,
          ]) {
            await pumpWeb(
              tester,
              gate(const WebGateLocked(), access, FakeGateActions()),
              locale: Locale(locale),
              size: size,
            );
            expect(tester.takeException(), isNull);
          }
          await unmount(tester);
        });
      }
    }
  });
}
