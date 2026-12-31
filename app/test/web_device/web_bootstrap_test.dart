import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:regalos/app/web_bootstrap.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/protected_doc.dart' show ownHiddenPeople;
import 'package:regalos/features/family/application/protection_providers.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/settings/application/appearance_provider.dart';
import 'package:regalos/core/theme/theme.dart';
import 'package:regalos/features/web_device/presentation/web_gate.dart';
import 'package:regalos/core/widgets/header_button.dart';
import 'package:regalos/features/sharing/presentation/share_dialogs.dart';
import 'package:regalos/features/sync/data/sync_config.dart';
import 'package:regalos/features/sync/presentation/invite_link_listener.dart';
import 'package:regalos/features/web_device/application/web_gate_controller.dart';
import 'package:regalos/features/web_device/application/web_session_platform.dart';
import 'package:regalos/features/web_device/application/vault_service.dart';
import 'package:regalos/features/web_device/data/vault_store.dart';
import 'package:regalos/features/web_device/data/web_device_keys_store.dart';
import 'package:regalos/features/web_device/presentation/web_gate_model.dart';
import 'package:regalos/features/web_device/presentation/web_secrets_notice.dart';

import '../sync/v2_harness.dart';
import 'test_support.dart';
import 'web_engine_support.dart';

class _UnreadableStore extends VaultStore {
  _UnreadableStore(this.error);
  final Object error;
  bool closed = false;

  @override
  Future<VaultState> read() async => throw error;

  @override
  Future<void> transaction(VaultState Function(VaultState) update) async =>
      throw StateError('Unexpected write during startup');

  @override
  void close() => closed = true;
}

/// An unlocked desktop web with a fake clock and platform for its session.
Future<
  ({
    WebHarness h,
    WebGateController gate,
    FakeSessionClock clock,
    FakeSessionPlatform platform,
    ProviderContainer container,
  })
>
_openWeb(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  late WebHarness h;
  late WebGateController gate;
  late SharedPreferences prefs;
  final clock = FakeSessionClock();
  final platform = FakeSessionPlatform(FakeLockHub());
  await tester.runAsync(() async {
    h = WebHarness();
    await h.setup();
    h.engine.stop();
    h.vault.lock();
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });
  await tester.pumpWidget(
    WebBootstrap(
      preferences: prefs,
      gateFactory: (create, dispose, changed) => gate = WebGateController(
        vault: h.vault,
        platform: platform,
        clock: clock,
        transport: () => h.client,
        createContainer: create,
        disposeContainer: dispose,
        candidateChanged: changed,
      ),
    ),
  );
  await _unlock(tester, gate);
  final container = _container(tester);
  await tester.runAsync(() async {
    await container
        .read(familyControllerProvider.future)
        .timeout(const Duration(seconds: 15));
  });
  await tester.pumpAndSettle();
  return (
    h: h,
    gate: gate,
    clock: clock,
    platform: platform,
    container: container,
  );
}

/// Lets the gate finish reading what it reads after a lock. No frame is drawn.
Future<void> _settleGate(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 40)),
    );
    await tester.idle();
  }
}

Future<void> _unlock(WidgetTester tester, WebGateController gate) async {
  await _settleGate(tester);
  await tester.runAsync(() async {
    await Future<void>.delayed(Duration.zero);
    await gate.submitPin('123456').timeout(const Duration(seconds: 15));
    await gate.engine!.sync();
    await Future<void>.delayed(Duration.zero);
  });
  await tester.pump();
}

ProviderContainer _container(WidgetTester tester) => tester
    .widget<UncontrolledProviderScope>(
      find.byType(UncontrolledProviderScope).first,
    )
    .container;

bool _released(ProviderContainer container) {
  try {
    container.read(familyControllerProvider);
    return false;
  } on StateError {
    return true;
  }
}

Future<void> _closeWeb(WidgetTester tester, WebHarness h) async {
  await _settleGate(tester);
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.runAsync(() async {
    await Future<void>.delayed(Duration.zero);
    h.close();
  });
}

/// The idle limit has passed without the timer firing (the computer slept) and
/// the next thing to happen is [event].
void _wake(
  FakeSessionClock clock,
  FakeSessionPlatform platform, [
  SessionLifecycle event = SessionLifecycle.activity,
]) {
  clock.elapse(const Duration(minutes: 20), timers: false);
  platform.life.add(event);
}

void main() {
  testWidgets('a lock set off by a click leaves no old widget reading a closed '
      'session', (tester) async {
    final web = await _openWeb(tester);
    // Press and release in the same frame (a tap on a touchpad, a screen
    // reader): the release still reaches the old widgets. An error there, with
    // accessibility on, left the whole web deaf to clicks until reload.
    final button = find.byType(HeaderIconButton).hitTestable();
    expect(button, findsOneWidget);
    final press = await tester.startGesture(tester.getCenter(button));
    _wake(web.clock, web.platform);
    // Covered and closed at once.
    expect(web.gate.view, isNot(isA<WebGateOpen>()));
    expect(web.h.vault.status, VaultStatus.locked);
    await press.up();
    expect(tester.takeException(), isNull);
    await tester.pump();
    expect(find.byType(UncontrolledProviderScope), findsNothing);
    expect(_released(web.container), isTrue);
    expect(tester.takeException(), isNull);
    await _closeWeb(tester, web.h);
  });

  for (final event in [SessionLifecycle.pagehide, SessionLifecycle.activity]) {
    testWidgets('the session is released without waiting for a frame '
        '(${event.name}, then pagehide)', (tester) async {
      final web = await _openWeb(tester);
      _wake(web.clock, web.platform, event);
      if (event == SessionLifecycle.activity) {
        expect(_released(web.container), isFalse);
        web.platform.life.add(SessionLifecycle.pagehide);
      }
      expect(_released(web.container), isTrue);
      await tester.pump();
      await _closeWeb(tester, web.h);
    });
  }

  testWidgets('while it waits, the old session writes nothing, and unlocking '
      'again keeps the new one', (tester) async {
    final web = await _openWeb(tester);
    Future<String> stored() async =>
        '${(await web.h.store.read()).current!.entries}';
    late String before;
    await tester.runAsync(() async => before = await stored());
    _wake(web.clock, web.platform);
    expect(_released(web.container), isFalse);
    final published = web.h.worker.calls['PUT list'];
    await tester.runAsync(() async {
      try {
        await web.container
            .read(familyControllerProvider.notifier)
            .addPersonAsGiver('nora')
            .timeout(const Duration(seconds: 5));
      } on Object {
        // Refused, which is the point.
      }
      expect(await stored(), before);
    });
    expect(web.h.worker.calls['PUT list'], published);
    // The PIN guard takes one attempt every two seconds.
    for (final guard in web.h.worker.guard.guards.values) {
      guard.nextAttemptAt = null;
    }
    await _unlock(tester, web.gate);
    expect(_released(web.container), isTrue);
    final next = _container(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(_released(next), isFalse);
    expect(tester.takeException(), isNull);
    await _closeWeb(tester, web.h);
  });

  testWidgets('a vault that opens after disposal is closed immediately', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final opening = Completer<VaultStore>();
    final store = _UnreadableStore(StateError('Unexpected read'));
    var platforms = 0;
    await tester.pumpWidget(
      WebBootstrap(
        preferences: prefs,
        vaultStoreOpener: () => opening.future,
        sessionPlatformFactory: () {
          platforms++;
          return FakeSessionPlatform(FakeLockHub());
        },
      ),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    opening.complete(store);
    await tester.pumpAndSettle();
    expect(store.closed, isTrue);
    expect(platforms, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a vault is closed if the session platform cannot be built', (
    tester,
  ) async {
    tester.platformDispatcher.localeTestValue = const Locale('en');
    addTearDown(tester.platformDispatcher.clearLocaleTestValue);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final store = _UnreadableStore(StateError('Unexpected read'));
    await tester.pumpWidget(
      WebBootstrap(
        preferences: prefs,
        vaultStoreOpener: () async => store,
        sessionPlatformFactory: () => throw StateError('Platform unavailable'),
      ),
    );
    await tester.pumpAndSettle();
    expect(store.closed, isTrue);
    expect(find.text('Try again'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('con Víspera en este navegador, la puerta lleva su diseño y su '
      'color, y olvidar el ordenador respeta el aspecto', (tester) async {
    SharedPreferences.setMockInitialValues({
      'appearance.design': 'vispera',
      'appearance.accent': 'sky',
      'appearance.themeMode': 'dark',
      // Para saber cuándo ha terminado el borrado.
      kWebSecretsSharedNoticeSeenKey: true,
    });
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      WebBootstrap(
        preferences: prefs,
        vaultStoreOpener: () async => MemoryVaultStore(),
        sessionPlatformFactory: () => FakeSessionPlatform(FakeLockHub()),
      ),
    );
    await tester.pumpAndSettle();
    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.themeMode, ThemeMode.dark);
    final context = tester.element(find.byType(Navigator).first);
    expect(RegalosTokens.of(context).vispera, isTrue);
    final expected = appPalette(AppDesign.vispera, AppColor.sky);
    expect(
      Theme.of(context).scaffoldBackgroundColor,
      (expected as VisperaAccent).dark.bg,
    );

    final gate = tester.widget<WebGate>(find.byType(WebGate));
    await tester.runAsync(() async {
      // Después de borrar vuelve a pedir el emparejamiento y eso habla con el
      // servidor, que aquí no contesta: solo se espera al borrado.
      unawaited(gate.actions.eraseComputer().catchError((Object _) {}));
      for (
        var i = 0;
        i < 100 && prefs.getBool(kWebSecretsSharedNoticeSeenKey) != null;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    await tester.pump();
    expect(prefs.getBool(kWebSecretsSharedNoticeSeenKey), isNull);
    expect(prefs.getString('appearance.design'), 'vispera');
    expect(prefs.getString('appearance.accent'), 'sky');
    expect(prefs.getString('appearance.themeMode'), 'dark');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 30));
    expect(tester.takeException(), isNull);
  });

  testWidgets('el aspecto de la web no viaja con la familia', (tester) async {
    final web = await _openWeb(tester);
    final published = web.h.worker.calls['PUT list'];
    final version = web.h.worker.versionOf(kV2Sync);
    web.container.read(appearanceProvider.notifier)
      ..setDesign(AppDesign.vispera)
      ..setCustomColor(0x0F6E8C);
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await web.gate.engine!.sync();
      final remote = '${(await web.h.remote()).toJson()}';
      expect(remote, isNot(contains('vispera')));
      expect(remote, isNot(contains('0F6E8C')));
    });
    expect(web.h.worker.calls['PUT list'], published);
    expect(web.h.worker.versionOf(kV2Sync), version);
    await _closeWeb(tester, web.h);
  });

  testWidgets('the gate carries the app title and follows the system theme', (
    tester,
  ) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      WebBootstrap(
        preferences: prefs,
        vaultStoreOpener: () async => MemoryVaultStore(),
        sessionPlatformFactory: () => FakeSessionPlatform(FakeLockHub()),
      ),
    );
    await tester.pumpAndSettle();
    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.title, 'Gift Huddle');
    expect(app.themeMode, ThemeMode.system);
    expect(app.darkTheme, isNotNull);
    // La pantalla de la puerta ya sale oscura, no con el tema claro.
    final context = tester.element(find.byType(Navigator).first);
    expect(Theme.of(context).brightness, Brightness.dark);
  });

  for (final failure in ['open', 'read', 'damaged']) {
    testWidgets('vault startup recovers after a $failure failure', (
      tester,
    ) async {
      final dispatcher = tester.platformDispatcher;
      dispatcher.localeTestValue = const Locale('en');
      addTearDown(dispatcher.clearLocaleTestValue);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = MemoryVaultStore();
      await store.writePending(
        VaultSet(
          header: {'syncId': 'stored-list'},
          box: {'ciphertext': 'opaque'},
          entries: {
            'pending-entry': {'ciphertext': 'opaque'},
          },
        ),
      );
      final broken = _UnreadableStore(
        failure == 'damaged'
            ? const VaultStoreFormatException()
            : StateError('IndexedDB unavailable'),
      );
      var opens = 0;
      final reopened = Completer<VaultStore>();
      await tester.pumpWidget(
        WebBootstrap(
          preferences: prefs,
          sessionPlatformFactory: () => FakeSessionPlatform(FakeLockHub()),
          vaultStoreOpener: () async {
            if (++opens > 1) return reopened.future;
            if (failure == 'open') throw StateError('IndexedDB unavailable');
            return broken;
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Try again'), findsOneWidget);
      if (failure == 'damaged') {
        expect(find.textContaining('damaged'), findsOneWidget);
      } else {
        expect(
          find.text('This browser’s storage couldn’t be opened.'),
          findsOneWidget,
        );
      }
      expect(broken.closed, failure != 'open');
      expect(tester.takeException(), isNull);
      final retry = find.widgetWithText(FilledButton, 'Try again');
      await tester.tap(retry);
      await tester.pump();
      expect(tester.widget<FilledButton>(retry).onPressed, isNull);
      reopened.complete(store);
      await tester.pumpAndSettle();
      expect(find.text('Try again'), findsNothing);
      expect(find.byType(TextField), findsOneWidget);
      expect(opens, 2);
      final saved = (await store.read()).pending!;
      expect(saved.header['syncId'], 'stored-list');
      expect(saved.entries.keys, ['pending-entry']);
    });
  }

  testWidgets(
    'real bootstrap receives phone changes live and destroys its container on lock',
    (tester) async {
      late WebHarness h;
      final locks = FakeLockHub();
      late WebGateController gate;
      late SharedPreferences prefs;
      await tester.runAsync(() async {
        // Create the fake store's Future queue in the real async zone.
        h = WebHarness();
        await h.setup();
        h.engine.stop();
        h.vault.lock();
        SharedPreferences.setMockInitialValues({});
        prefs = await SharedPreferences.getInstance();
      });
      await tester.pumpWidget(
        WebBootstrap(
          preferences: prefs,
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
      await tester.runAsync(() async {
        await Future<void>.delayed(Duration.zero);
        await gate.submitPin('123456').timeout(const Duration(seconds: 15));
        // Complete the startup refresh before rendering under the fake clock.
        await gate.engine!.sync();
        await Future<void>.delayed(Duration.zero);
      });
      await tester.pump();
      expect(gate.view, isA<WebGateOpen>());
      // The web gate owns invitations. The Wasm guard's reviewed dead
      // InviteLinkListener traps rely on native listeners never mounting here.
      expect(
        find.byType(IncomingShareListener, skipOffstage: false),
        findsNothing,
      );
      expect(
        find.byType(InviteLinkListener, skipOffstage: false),
        findsNothing,
      );
      final container = tester
          .widget<UncontrolledProviderScope>(
            find.byType(UncontrolledProviderScope).first,
          )
          .container;
      expect(
        container.read(deviceKeysStoreProvider),
        isA<WebDeviceKeysStore>(),
      );
      expect(container.read(syncTransportProvider), isNull);
      expect(container.read(syncV2TransportProvider), isNull);
      var destroyed = false;
      final probe = Provider<int>((ref) {
        ref.onDispose(() => destroyed = true);
        return 1;
      });
      container.read(probe);
      await tester.runAsync(() async {
        await container
            .read(familyControllerProvider.future)
            .timeout(const Duration(seconds: 15));
        await h.publish(
          doc: h.phone.doc.set(h.phone.clock, Collections.gifts, 'gift', {
            'title': 'Libro',
          }),
        );
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (container
                    .read(familyControllerProvider)
                    .value!
                    .doc
                    .record(Collections.gifts, 'gift')!['title'] !=
                'Libro' &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(
          container
              .read(familyControllerProvider)
              .value!
              .doc
              .record(Collections.gifts, 'gift')!['title'],
          'Libro',
        );
        expect(
          await container
              .read(familyControllerProvider.notifier)
              .deleteGiftWithUndo('gift'),
          isTrue,
        );
        tester.testTextInput.log.clear();
        await gate.lock();
      });
      await tester.pump();
      expect(
        tester.testTextInput.log.any(
          (call) =>
              call.method == 'TextInput.finishAutofillContext' &&
              call.arguments == false,
        ),
        isTrue,
      );
      expect(destroyed, isTrue);
      expect(() => container.read(familyControllerProvider), throwsStateError);
      expect(find.byType(UncontrolledProviderScope), findsNothing);
      expect(gate.view, isA<WebGateUnlock>());
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      await tester.runAsync(() async {
        expect((await h.store.read()).current!.entries, hasLength(1));
      });
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        await Future<void>.delayed(Duration.zero);
        h.close();
      });
    },
  );

  testWidgets(
    '1.0.6 (la revisión, 4): la web de Nora, emparejada por el móvil de '
    'Aritz, oculta los regalos de Nora con el registro ya cargado',
    (tester) async {
      late WebHarness h;
      final locks = FakeLockHub();
      late WebGateController gate;
      late SharedPreferences prefs;
      await tester.runAsync(() async {
        h = WebHarness(webPerson: 'nora');
        await h.setup();
        // Un regalo público de Aritz, que la web de Nora sí ve.
        h.phone.addGift('aritz-gift', 'aritz', 'Reloj');
        await h.publish();
        h.engine.stop();
        h.vault.lock();
        SharedPreferences.setMockInitialValues({});
        prefs = await SharedPreferences.getInstance();
      });
      await tester.pumpWidget(
        WebBootstrap(
          preferences: prefs,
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
      await tester.runAsync(() async {
        await Future<void>.delayed(Duration.zero);
        await gate.submitPin('123456').timeout(const Duration(seconds: 15));
        await gate.engine!.sync();
        await Future<void>.delayed(Duration.zero);
      });
      await tester.pump();
      final container = tester
          .widget<UncontrolledProviderScope>(
            find.byType(UncontrolledProviderScope).first,
          )
          .container;
      await tester.runAsync(() async {
        await container
            .read(familyControllerProvider.future)
            .timeout(const Duration(seconds: 15));
      });
      final engine = gate.engine!;
      // La raíz que verifica es el móvil de Aritz; la de pantalla, la web.
      expect(engine.view!.me, 'aritz-phone');
      expect(engine.screenView!.me, engine.auth.deviceId);
      expect(engine.screenView!.myPerson, 'nora');
      // Con la raíz, Nora no estaría acompañada (el fallo de antes).
      expect(
        ownHiddenPeople(
          view: engine.view,
          selfRecipientId: 'nora',
          paired: true,
        ),
        isNot(contains('nora')),
      );
      expect(
        container.read(screenRegistryViewProvider).value,
        engine.screenView,
      );
      expect(container.read(ownHiddenPeopleProvider), {'nora'});
      final doc = container.read(projectedFamilyDocProvider);
      expect(doc.record(Collections.gifts, 'gift'), isNull);
      expect(doc.record(Collections.gifts, 'aritz-gift'), isNotNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        await Future<void>.delayed(Duration.zero);
        h.close();
      });
    },
  );
}
