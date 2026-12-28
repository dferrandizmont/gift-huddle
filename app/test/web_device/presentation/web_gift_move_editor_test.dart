// The gift editor of the web when «Para quién» changes: with the real engine
// and queue behind it, it closes only when the change can really go out.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/prefs/shared_preferences_provider.dart';
import 'package:regalos/core/sync/access_policy.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/theme/theme.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/protection_providers.dart'
    show screenRegistryViewProvider;
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/gifts/presentation/gift_editor_screen.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/web_device/application/web_app_provider.dart';
import 'package:regalos/features/web_device/application/web_device_providers.dart';
import 'package:regalos/features/web_device/application/web_sync_controller.dart';
import 'package:regalos/features/web_device/application/web_sync_engine.dart';
import 'package:regalos/features/web_device/data/web_family_store.dart';
import 'package:regalos/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/screens.dart' show driveAsync, settle;
import '../web_engine_support.dart';
import '../web_gift_move_support.dart';

late SharedPreferences _prefs;

/// What `WebBootstrap` puts in the container of an unlocked session.
List<Override> _session(WebSyncEngine engine) => [
  webAppProvider.overrideWithValue(true),
  sharedPreferencesProvider.overrideWithValue(_prefs),
  webSyncEngineProvider.overrideWithValue(engine),
  syncControllerProvider.overrideWith(() => WebSyncController(engine)),
  localRegistryViewProvider.overrideWith((ref) async => engine.view),
  screenRegistryViewProvider.overrideWith(
    (ref) =>
        ref.watch(familyControllerProvider).whenData((_) => engine.screenView),
  ),
];

Future<AppLocalizations> _openEditor(
  WidgetTester tester,
  ProviderContainer container,
  Gift gift,
) async {
  tester.view
    ..physicalSize = const Size(900, 1400)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: const Locale('es'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: buildTheme(AccentId.rose.palette, Brightness.light),
        home: Scaffold(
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
  expect(find.byType(GiftEditorScreen), findsOneWidget);
  return AppLocalizations.of(tester.element(find.byType(GiftEditorScreen)));
}

Future<void> _chooseLeo(WidgetTester tester) async {
  await tester.tap(find.bySemanticsLabel(RegExp(r'^Para quién')).first);
  await settle(tester);
  await tester.tap(find.text('Leo').last);
  await settle(tester);
}

Future<void> _save(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(FilledButton, 'Guardar').hitTestable());
  await settle(tester);
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    _prefs = await SharedPreferences.getInstance();
  });

  for (final policies in [
    {'nora': true, 'leo': true},
    <String, bool>{},
  ]) {
    testWidgets('it closes and the gift is for the new person ($policies)', (
      tester,
    ) async {
      final f = MoveFamily(overrides: _session);
      await tester.runAsync(() async {
        await f.setUp(policies: policies);
        await f.web.upsertGift(fullGift('g1', 'nora'));
        await f.syncWeb();
      });
      final l10n = await _openEditor(
        tester,
        f.container,
        f.webGift('Telescopio'),
      );
      await _chooseLeo(tester);
      await _save(tester);
      // Sealing is real work: a busy machine takes longer than the frames.
      for (
        var i = 0;
        i < 100 && find.byType(GiftEditorScreen).evaluate().isNotEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await settle(tester);
      }

      expect(find.byType(GiftEditorScreen), findsNothing);
      expect(find.text(l10n.giftSaveError), findsNothing);
      expect(find.text(l10n.giftNoLongerVisibleWeb), findsNothing);
      expect(f.webTitles, ['leo: Telescopio']);
      await driveAsync(tester, f.syncWeb);
      expect(f.engine.setAsideCount, 0);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('before RG 4 it says why, stays open and keeps what was typed', (
    tester,
  ) async {
    late WebHarness h;
    late ProviderContainer container;
    await tester.runAsync(() async {
      h = WebHarness(webPerson: 'aritz');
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
          ..._session(h.engine),
        ],
      );
      await container.read(familyControllerProvider.future);
    });
    addTearDown(h.close);
    addTearDown(container.dispose);
    final gift = Gift.fromRecord(
      h.engine.candidate!.record(Collections.gifts, 'gift')!,
    )!;
    final l10n = await _openEditor(tester, container, gift);
    final title = find.widgetWithText(TextField, l10n.giftFieldTitle);
    await tester.enterText(title, 'Bufanda azul');
    await _chooseLeo(tester);
    // Leo hides their gifts while the editor is open, with Leo already chosen.
    // Chosen before that, the list itself says it and does not let them in.
    await tester.runAsync(() async {
      await h.publish(
        doc: writePublishedPolicy(
          h.phone.doc,
          h.phone.clock,
          'leo',
          const PolicyState(hideOwnGifts: true, rev: 1),
        ),
      );
      await h.engine.sync();
    });
    await _save(tester);

    expect(find.byType(GiftEditorScreen), findsOneWidget);
    expect(find.text('Bufanda azul'), findsOneWidget);
    expect(
      find.textContaining(l10n.protectionReason_webUseMobile('Leo')),
      findsOneWidget,
    );
    final queued = await driveAsync(tester, h.queue.entries);
    expect(queued, isEmpty);
    expect(h.engine.setAsideCount, 0);
    expect(tester.takeException(), isNull);
  });
}
