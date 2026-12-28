import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/motion/success_mark.dart';
import 'package:regalos/core/theme/theme.dart';
import 'package:regalos/core/widgets/regalos_switch.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/sharing/presentation/share_screen.dart';
import 'package:regalos/features/sync/domain/sync_status.dart';
import 'package:regalos/features/sync/presentation/invite_screen.dart';
import 'package:regalos/features/sync/presentation/join_invite_screen.dart';
import 'package:regalos/l10n/app_localizations.dart';

import '../helpers/fake_sync_server.dart';
import '../helpers/memory_stores.dart';
import '../helpers/pump_app.dart' show mockPrefs;
import 'sync_harness.dart';

/// La pantalla [home] con el tema, los idiomas y el contenedor del móvil.
Widget screenApp(ProviderContainer container, Widget home) =>
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: const Locale('es'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        theme: buildTheme(AccentId.lavender.palette, Brightness.light),
        home: home,
      ),
    );

void phoneSize(WidgetTester tester) {
  tester.view
    ..physicalSize = const Size(390, 900)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

void main() {
  group('pantallas contra el servidor falso', () {
    testWidgets('Móviles de la familia: tarjeta de estado sin interruptor, Sincronizar ahora, '
        'Dejar de sincronizar en una hoja y Encender', (tester) async {
      phoneSize(tester);
      final server = FakeSyncServer();
      late SyncPhone a;
      await tester.runAsync(() async {
        a = await SyncPhone.create(server);
        await a.createFamily();
        await a.c
            .read(familyControllerProvider.notifier)
            .markPaired(peerName: 'Móvil de Nora');
        await eventually(
          () => a.status.phase == SyncPhase.synced,
          reason: 'la primera sincronización',
        );
      });
      addTearDown(a.dispose);
      await tester.pumpWidget(screenApp(a.c, const ShareScreen()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      expect(find.text('Todo al día'), findsOneWidget);
      expect(
        find.text('Sincronizado ahora. Cifrado de extremo a extremo.'),
        findsOneWidget,
      );
      expect(find.text('Móvil de Nora'), findsOneWidget);
      // Ni interruptor ni pantalla de Sincronización.
      expect(find.byType(RegalosSwitch), findsNothing);
      expect(find.byType(Switch), findsNothing);
      expect(find.text('Sincronizar automáticamente'), findsNothing);
      // El sello solo rebota cuando la persona pide sincronizar.
      expect(find.byType(SuccessMark), findsNothing);

      await tester.runAsync(() async {
        await tester.tap(find.bySemanticsLabel('Sincronizar ahora'));
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(SuccessMark), findsOneWidget);
      expect(find.text('Todo al día'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));

      // «Dejar de sincronizar» está en Más opciones y se confirma en la hoja.
      expect(find.text('Dejar de sincronizar'), findsNothing);
      await tester.tap(find.text('Más opciones'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Cómo se protege la lista'), findsOneWidget);
      await tester.tap(find.text('Dejar de sincronizar'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('¿Dejar de sincronizar?'), findsOneWidget);
      await tester.runAsync(() async {
        await tester.tap(find.text('Dejar de sincronizar').last);
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('Sincronización apagada'), findsOneWidget);
      expect(find.text('Sincronización apagada.'), findsOneWidget);

      // El aviso se va solo (si siguiera, el siguiente lo retiraría desde
      // `runAsync` y su cierre quedaría para después de la prueba).
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(seconds: 3));
      }
      expect(find.byType(SnackBar), findsNothing);

      // Sin interruptor, se vuelve a encender desde la tarjeta.
      await tester.runAsync(() async {
        await tester.tap(find.text('Encender'));
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Sincronización apagada'), findsNothing);
      expect(find.text('Todo al día'), findsOneWidget);
      // Deja irse los avisos antes de desmontar la app de la prueba.
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(seconds: 3));
      }
      expect(find.byType(SnackBar), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      'Sincronización con un solo móvil: a la espera del segundo y sin peticiones',
      (tester) async {
        phoneSize(tester);
        final server = FakeSyncServer();
        late SyncPhone a;
        await tester.runAsync(() async {
          a = await SyncPhone.create(server);
          await a.createFamily();
        });
        addTearDown(a.dispose);
        await tester.pumpWidget(screenApp(a.c, const ShareScreen()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 700));
        expect(find.text('Solo en este móvil'), findsOneWidget);
        expect(
          find.text('La sincronización empezará cuando conectes otro móvil.'),
          findsOneWidget,
        );
        expect(find.text('Todo al día'), findsNothing);
        expect(find.text('No se ha podido sincronizar'), findsNothing);
        // Solo está este móvil en la lista, y ni interruptor ni un «Sincronizar
        // ahora» que no haría nada.
        expect(find.text('Conectado a este grupo'), findsNothing);
        expect(find.byType(RegalosSwitch), findsNothing);
        expect(find.bySemanticsLabel('Sincronizar ahora'), findsNothing);
        expect(find.text('Conectar otro móvil'), findsOneWidget);

        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)),
        );
        await tester.pump();
        expect(
          find.text('La sincronización empezará cuando conectes otro móvil.'),
          findsOneWidget,
        );
        expect(server.calls, isEmpty);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'Móviles de la familia sin servidor: solo en este móvil y sin interruptor',
      (tester) async {
        phoneSize(tester);
        late FakePhone phone;
        await tester.runAsync(
          () async => phone = FakePhone(prefs: await mockPrefs()),
        );
        addTearDown(phone.dispose);
        await tester.pumpWidget(
          screenApp(phone.container, const ShareScreen()),
        );
        await tester.pump();
        expect(find.text('Solo en este móvil'), findsOneWidget);
        expect(find.byType(RegalosSwitch), findsNothing);
        expect(find.text('Sincronizar automáticamente'), findsNothing);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'Unirme con un enlace: un texto que no es un enlace da un error claro',
      (tester) async {
        phoneSize(tester);
        final server = FakeSyncServer();
        late SyncPhone b;
        await tester.runAsync(() async => b = await SyncPhone.create(server));
        addTearDown(b.dispose);
        await tester.pumpWidget(screenApp(b.c, const JoinInviteScreen()));
        await tester.pump();
        await tester.enterText(find.byType(TextField).first, 'hola');
        await tester.runAsync(() async {
          await tester.tap(find.text('Pedir entrada'));
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        await tester.pump();
        expect(
          find.text('Este texto no es un enlace de invitación de Gift Huddle.'),
          findsOneWidget,
        );
        expect(find.text('Qué puedo hacer'), findsNothing);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'sin invitaciones nuevas no se crea ni se abre ninguna antigua',
      (tester) async {
        phoneSize(tester);
        final server = FakeSyncServer();
        late SyncPhone b;
        await tester.runAsync(() async => b = await SyncPhone.create(server));
        addTearDown(b.dispose);
        await tester.pumpWidget(screenApp(b.c, const JoinInviteScreen()));
        await tester.pump();
        await tester.enterText(
          find.byType(TextField).first,
          'https://$kTestHost/i#oKGio6SlpqeoqaqrrK2urw',
        );
        await tester.tap(find.text('Pedir entrada'));
        await tester.pump();
        final unavailable = AppLocalizations.of(
          tester.element(find.byType(JoinInviteScreen)),
        ).joinInviteUnavailable;
        expect(find.text(unavailable), findsOneWidget);
        await tester.pumpWidget(screenApp(b.c, const InviteScreen()));
        await tester.pump();
        expect(find.text(unavailable), findsOneWidget);
        expect(server.calls, isEmpty);
        await tester.pumpWidget(const SizedBox());
      },
    );
  });
}
