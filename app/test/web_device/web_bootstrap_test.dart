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
import 'package:regalos/features/sharing/presentation/share_dialogs.dart';
import 'package:regalos/features/sync/data/sync_config.dart';
import 'package:regalos/features/sync/presentation/invite_link_listener.dart';
import 'package:regalos/features/web_device/application/web_gate_controller.dart';
import 'package:regalos/features/web_device/data/vault_store.dart';
import 'package:regalos/features/web_device/data/web_device_keys_store.dart';
import 'package:regalos/features/web_device/presentation/web_gate_model.dart';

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

void main() {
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
          entries: {'pending-entry': {'ciphertext': 'opaque'}},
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

  testWidgets('1.0.6 (la revisión, 4): la web de Nora, emparejada por el móvil de '
      'Aritz, oculta los regalos de Nora con el registro ya cargado', (
    tester,
  ) async {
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
      ownHiddenPeople(view: engine.view, selfRecipientId: 'nora', paired: true),
      isNot(contains('nora')),
    );
    expect(container.read(screenRegistryViewProvider).value, engine.screenView);
    expect(container.read(ownHiddenPeopleProvider), {'nora'});
    final doc = container.read(projectedFamilyDocProvider);
    expect(doc.record(Collections.gifts, 'gift'), isNull);
    expect(doc.record(Collections.gifts, 'aritz-gift'), isNotNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      await Future<void>.delayed(Duration.zero);
      h.close();
    });
  });
}
