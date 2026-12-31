// Un guardado que falla por falta de espacio y, después, la ventana cambia de
// ancho: el editor pasa del panel a la hoja (o vuelve) con lo escrito, y ese
// borrador sigue impidiendo que otra pestaña se quede la sesión hasta que se
// guarda o se descarta.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/prefs/shared_preferences_provider.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/theme/theme.dart' hide GiftStatus;
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/protection_providers.dart'
    show screenRegistryViewProvider;
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/gifts/presentation/gift_editor_screen.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/web_board/application/web_board.dart';
import 'package:regalos/features/web_board/presentation/board_editor_host.dart';
import 'package:regalos/features/web_device/application/web_app_provider.dart';
import 'package:regalos/features/web_device/application/web_device_providers.dart';
import 'package:regalos/features/web_device/application/web_pending_work.dart';
import 'package:regalos/features/web_device/application/web_session_controller.dart';
import 'package:regalos/features/web_device/application/web_sync_controller.dart';
import 'package:regalos/features/web_device/data/vault_store.dart';
import 'package:regalos/features/web_device/data/web_family_store.dart';
import 'package:regalos/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/fonts.dart';
import '../../helpers/screens.dart' show driveAsync, settle;
import '../test_support.dart';
import '../web_engine_support.dart';

const _wide = Size(1280, 900);
const _narrow = Size(1000, 900);

/// Un ordenador que deja de poder escribir.
class _FullStore extends MemoryVaultStore {
  bool full = false;

  @override
  Future<void> transaction(VaultState Function(VaultState) update) {
    if (full) throw StateError('disk full');
    return super.transaction(update);
  }
}

class _Web {
  _Web(this.h, this.store, this.container, this.work);
  final WebHarness h;
  final _FullStore store;
  final ProviderContainer container;
  final WebPendingWork work;

  /// Lo que hace la primera pestaña cuando otra pide la sesión.
  Future<WebSessionState> takeover(WidgetTester tester) async {
    late WebSessionState state;
    await tester.runAsync(() async {
      final locks = FakeLockHub();
      final platform = FakeSessionPlatform(locks);
      WebSessionController session(FakeSessionPlatform adapter) =>
          WebSessionController(
            platform: adapter,
            clock: FakeSessionClock(),
            cover: () {},
            cancelWork: () {},
            lockVault: () {},
            disposeContainer: () {},
            createContainer: () {},
            unlockVault: (_) async {},
            prepareTakeoverUnlock: (_) async =>
                () async {},
            pendingLocalSaves: () => h.engine.pendingLocalSaves,
            hasFailedLocalSave: () => h.engine.hasFailedLocalSave,
          );
      final first = session(platform);
      await first.unlock('123456');
      final other = session(FakeSessionPlatform(locks));
      await other.unlock('123456');
      final pending = other.unlock('123456', useHere: true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      state = first.state;
      await first.dispose();
      await pending;
      await other.dispose();
    });
    return state;
  }
}

Future<_Web> _open(WidgetTester tester, {required Size size}) async {
  late WebHarness h;
  late ProviderContainer container;
  late _FullStore store;
  final work = WebPendingWork();
  await tester.runAsync(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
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
        webBoardEnabledProvider.overrideWithValue(true),
        sharedPreferencesProvider.overrideWithValue(prefs),
        webSyncEngineProvider.overrideWithValue(h.engine),
        webPendingWorkProvider.overrideWithValue(work),
        syncControllerProvider.overrideWith(() => WebSyncController(h.engine)),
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
    ..physicalSize = size
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final home = Scaffold(
    body: Builder(
      builder: (context) => TextButton(
        onPressed: () => openGiftEditor(context, gift: gift),
        child: const Text('Abrir'),
      ),
    ),
  );
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: const Locale('es'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: buildTheme(AccentId.rose.palette, Brightness.light),
        // Como en la app: el portador está siempre y el marco del panel solo
        // desde 1280.
        home: BoardEditorCarrier(
          child: Builder(
            builder: (context) => MediaQuery.sizeOf(context).width >= 1280
                ? BoardEditorHost(child: home)
                : home,
          ),
        ),
      ),
    ),
  );
  await settle(tester);
  await tester.tap(find.text('Abrir'));
  await settle(tester);
  return _Web(h, store, container, work);
}

final _editor = find.byType(GiftEditorScreen);

Finder get _title => find
    .descendant(of: _editor, matching: find.byType(TextField))
    .first;

String _typed(WidgetTester tester) =>
    tester.widget<TextField>(_title).controller!.text;

Future<void> _resize(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  await settle(tester);
  await driveAsync(tester, () async {});
  await settle(tester);
}

Future<void> _press(WidgetTester tester, String label) async {
  final button = find.widgetWithText(FilledButton, label).hitTestable();
  await tester.tap(button);
  await settle(tester);
  await driveAsync(tester, () async {});
  await settle(tester);
}

/// Un guardado que el ordenador no puede escribir.
Future<void> _failToSave(WidgetTester tester, _Web web) async {
  await tester.enterText(_title, 'Bufanda azul');
  web.store.full = true;
  await _press(tester, 'Guardar');
  web.store.full = false;
  expect(web.h.engine.hasFailedLocalSave, isTrue);
}

void main() {
  setUpAll(loadInter);

  for (final (name, from, to) in [
    ('del panel a la hoja', _wide, _narrow),
    ('de la hoja que salió del panel, de vuelta al panel', _narrow, _wide),
  ]) {
    for (final discard in [false, true]) {
      testWidgets(
        'un borrador que no se pudo guardar sigue reteniendo la sesión $name '
        'hasta ${discard ? 'descartarlo' : 'guardarlo'}',
        (tester) async {
          final web = await _open(tester, size: _wide);
          // Del panel a la hoja se falla en el panel; al revés, en la hoja que
          // recogió un borrador salido del panel.
          if (from == _narrow) {
            await tester.enterText(_title, 'Gorro');
            await _resize(tester, _narrow);
          }
          await _failToSave(tester, web);

          await _resize(tester, to);
          expect(_editor, findsOneWidget);
          expect(_typed(tester), 'Bufanda azul');
          expect(web.h.engine.hasFailedLocalSave, isTrue);
          expect(await web.takeover(tester), WebSessionState.abierta);

          // Y de vuelta, las veces que haga falta.
          await _resize(tester, from);
          await _resize(tester, to);
          expect(web.h.engine.hasFailedLocalSave, isTrue);
          expect(await web.takeover(tester), WebSessionState.abierta);

          if (discard) {
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
            await settle(tester);
            await _press(tester, 'Descartar');
          } else {
            await _press(tester, 'Guardar');
          }
          expect(_editor, findsNothing);
          expect(web.h.engine.hasFailedLocalSave, isFalse);
          expect(web.work.hasEditors, isFalse);
          expect(await web.takeover(tester), WebSessionState.bloqueada);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
