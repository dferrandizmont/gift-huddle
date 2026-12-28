// Segunda ronda de interfaz, web: el aviso al cerrar la pestaña con algo sin
// guardar, «no se ha guardado en este ordenador», los cambios de «Para quién»
// que esperan o chocan y la otra pestaña que no cede.
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/web_bootstrap.dart';
import 'package:regalos/core/prefs/shared_preferences_provider.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/theme/theme.dart' hide GiftStatus;
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/protection_providers.dart'
    show screenRegistryViewProvider;
import 'package:regalos/features/family/application/wish_service.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/gifts/presentation/gift_editor_screen.dart';
import 'package:regalos/features/gifts/presentation/wish_editor.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/web_device/application/web_app_provider.dart';
import 'package:regalos/features/web_device/application/web_device_providers.dart';
import 'package:regalos/features/web_device/application/web_gate_controller.dart';
import 'package:regalos/features/web_device/application/web_sync_controller.dart';
import 'package:regalos/features/web_device/application/web_sync_engine.dart';
import 'package:regalos/features/web_device/data/vault_store.dart';
import 'package:regalos/features/web_device/data/web_family_store.dart';
import 'package:regalos/features/web_device/presentation/web_operation_guard.dart';
import 'package:regalos/features/web_device/presentation/web_status_strip.dart';
import 'package:regalos/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/fonts.dart';
import '../../helpers/screens.dart' show driveAsync, settle;
import '../test_support.dart';
import '../web_engine_support.dart';

const _notSaved =
    'No se ha guardado en este ordenador. Inténtalo de nuevo antes de cerrar '
    'la pestaña.';

/// Un ordenador que deja de poder escribir.
class _FullStore extends MemoryVaultStore {
  bool full = false;

  @override
  Future<void> transaction(VaultState Function(VaultState) update) {
    if (full) throw StateError('disk full');
    return super.transaction(update);
  }
}

class _FailedEngine extends Fake implements WebSyncEngine {
  @override
  bool get hasFailedLocalSave => true;
}

Widget _app(
  Widget home, {
  double textScale = 1,
}) => MaterialApp(
  locale: const Locale('es'),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  theme: buildTheme(AccentId.rose.palette, Brightness.light),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(
      context,
    ).copyWith(textScaler: TextScaler.linear(textScale)),
    child: child!,
  ),
  home: home,
);

void main() {
  setUpAll(loadInter);

  testWidgets('cerrar la pestaña avisa solo si queda algo sin guardar', (
    tester,
  ) async {
    late WebHarness h;
    late SharedPreferences prefs;
    late WebGateController gate;
    // Creado en la zona real: su cola de escrituras tiene que poder avanzar.
    late _FullStore store;
    final locks = FakeLockHub();
    bool Function()? shouldWarn;
    var removed = false;
    await tester.runAsync(() async {
      store = _FullStore();
      h = WebHarness(store: store);
      await h.setup();
      h.engine.stop();
      h.vault.lock();
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
    });
    await tester.pumpWidget(
      WebBootstrap(
        preferences: prefs,
        unloadWarning: (value) {
          shouldWarn = value;
          return () => removed = true;
        },
        gateFactory: (create, dispose, changed) => gate = WebGateController(
          vault: h.vault,
          platform: FakeSessionPlatform(locks),
          transport: () => h.client,
          createContainer: create,
          disposeContainer: dispose,
          candidateChanged: changed,
        ),
      ),
    );
    // En la pantalla de bloqueo no hay nada que perder.
    expect(shouldWarn!(), isFalse);
    await tester.runAsync(() async {
      await Future<void>.delayed(Duration.zero);
      await gate.submitPin('123456').timeout(const Duration(seconds: 15));
      await gate.engine!.sync();
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pump();
    expect(shouldWarn!(), isFalse);
    final container = tester
        .widget<UncontrolledProviderScope>(
          find.byType(UncontrolledProviderScope).first,
        )
        .container;
    await tester.runAsync(() async {
      await container
          .read(familyControllerProvider.future)
          .timeout(const Duration(seconds: 15));
      final controller = container.read(familyControllerProvider.notifier);
      store.full = true;
      await expectLater(
        controller.upsertGift(
          const Gift(
            id: 'nuevo',
            recipientId: 'nora',
            title: 'Bufanda azul',
            status: GiftStatus.idea,
            rawStatus: 'idea',
            surprise: false,
            year: 2026,
          ),
        ),
        throwsA(isA<WebOperationException>()),
      );
    });
    expect(shouldWarn!(), isTrue);
    expect(removed, isFalse);
    store.full = false;
    await tester.pumpWidget(const SizedBox.shrink());
    expect(removed, isTrue);
    await tester.runAsync(() async {
      await Future<void>.delayed(Duration.zero);
      h.close();
    });
  });

  testWidgets('si no se puede escribir, el editor de regalos sigue abierto, '
      'con lo escrito, y lo dice', (tester) async {
    late WebHarness h;
    late ProviderContainer container;
    late SharedPreferences prefs;
    // Creado en la zona real: su cola de escrituras tiene que poder avanzar.
    late _FullStore store;
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
      store = _FullStore();
      h = WebHarness(webPerson: 'aritz', store: store);
      await h.setup();
      await h.publish(
        doc: h.phone.doc.set(h.phone.clock, Collections.gifts, 'gift', {
          'archived': false,
          'surprise': false,
        }),
      );
      await h.engine.sync();
      container = ProviderContainer(
        overrides: [
          familyStoreProvider.overrideWithValue(
            WebFamilyStore(h.vault, h.engine),
          ),
          webAppProvider.overrideWithValue(true),
          sharedPreferencesProvider.overrideWithValue(prefs),
          webSyncEngineProvider.overrideWithValue(h.engine),
          syncControllerProvider.overrideWith(
            () => WebSyncController(h.engine),
          ),
          localRegistryViewProvider.overrideWith((ref) async => h.engine.view),
          screenRegistryViewProvider.overrideWith(
            (ref) => ref
                .watch(familyControllerProvider)
                .whenData((_) => h.engine.screenView),
          ),
        ],
      );
      await container.read(familyControllerProvider.future);
    });
    addTearDown(h.close);
    addTearDown(container.dispose);
    final gift = Gift.fromRecord(
      h.engine.candidate!.record(Collections.gifts, 'gift')!,
    )!;
    tester.view
      ..physicalSize = const Size(900, 1400)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _app(
          Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => openGiftEditor(context, gift: gift),
                child: const Text('Abrir'),
              ),
            ),
          ),
        ),
      ),
    );
    await settle(tester);
    await tester.tap(find.text('Abrir'));
    await settle(tester);
    final l10n = AppLocalizations.of(
      tester.element(find.byType(GiftEditorScreen)),
    );
    await tester.enterText(
      find.widgetWithText(TextField, l10n.giftFieldTitle),
      'Bufanda azul',
    );
    store.full = true;
    await tester.tap(find.widgetWithText(FilledButton, 'Guardar').hitTestable());
    await settle(tester);
    await driveAsync(tester, () async {});
    await settle(tester);

    expect(find.byType(GiftEditorScreen), findsOneWidget);
    expect(find.text('Bufanda azul'), findsOneWidget);
    expect(find.text(_notSaved), findsWidgets);
    expect(find.text(l10n.giftSaveError), findsNothing);
    expect(h.engine.hasFailedLocalSave, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('en un deseo, «no se ha hecho» por el disco dice que no se ha '
      'guardado en este ordenador', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          webAppProvider.overrideWithValue(true),
          webSyncEngineProvider.overrideWithValue(_FailedEngine()),
        ],
        child: _app(
          Scaffold(
            body: Consumer(
              builder: (context, ref, _) => TextButton(
                onPressed: () => showWishProblem(
                  context,
                  ref,
                  const WishResult.failed(WishProblem.failed),
                ),
                child: const Text('Guardar'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();
    expect(find.text(_notSaved), findsOneWidget);
  });

  testWidgets('lo que no recoge un formulario también lo dice, no «esto no se '
      'puede hacer desde el ordenador»', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [webAppProvider.overrideWithValue(true)],
        child: _app(
          const WebOperationGuard(child: Scaffold(body: SizedBox.expand())),
        ),
      ),
    );
    final handler = PlatformDispatcher.instance.onError!;
    expect(
      handler(const WebOperationException('localSaveFailed'), StackTrace.empty),
      isTrue,
    );
    await tester.pump();
    expect(find.text(_notSaved), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final size in [const Size(390, 844), const Size(844, 390)]) {
    testWidgets('los cambios de «Para quién» que esperan o chocan salen donde '
        'el estado (${size.width}, letra al doble)', (tester) async {
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final overrides = <Override>[
        webAppProvider.overrideWithValue(true),
        sharedPreferencesProvider.overrideWithValue(prefs),
        webDeviceStateProvider.overrideWithValue(
          const WebDeviceState(
            commonV4: true,
            status: WebSyncStatus.confirmed,
            hasRoots: true,
            setAsideChanges: 0,
            persistenceDenied: false,
            giftMovesWaitingForInbox: 2,
            giftMoveConflictCount: 1,
          ),
        ),
      ];
      await tester.pumpWidget(
        ProviderScope(
          overrides: overrides,
          child: _app(
            const Scaffold(
              body: SingleChildScrollView(child: WebStatusStrip()),
            ),
            textScale: 2,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Hay 2 cambios pendientes en «Para quién». Abre'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Hay un cambio pendiente en «Para quién» porque'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }
}
