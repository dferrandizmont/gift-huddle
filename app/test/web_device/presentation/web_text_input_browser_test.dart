@TestOn('browser')
library;

import 'dart:async';
import 'dart:ui_web' as ui_web;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/root_navigator.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/app/web_bootstrap.dart';
import 'package:regalos/core/widgets/sheet_frame.dart';
import 'package:regalos/features/gifts/presentation/gift_editor_screen.dart';
import 'package:regalos/features/web_device/application/web_gate_controller.dart';
import 'package:regalos/features/web_device/presentation/web_gate_model.dart';
import 'package:regalos/features/web_device/presentation/web_settings_section.dart';
import 'package:regalos/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web/web.dart' as web;

import '../test_support.dart';
import '../web_engine_support.dart';
import 'gate_test_support.dart';

Iterable<String> _inputValues({bool semanticsOnly = false}) sync* {
  final prefix = semanticsOnly ? 'flt-semantics ' : '';
  final inputs = web.document.querySelectorAll('${prefix}input');
  for (var i = 0; i < inputs.length; i++) {
    yield (inputs.item(i) as web.HTMLInputElement).value;
  }
  final areas = web.document.querySelectorAll('${prefix}textarea');
  for (var i = 0; i < areas.length; i++) {
    yield (areas.item(i) as web.HTMLTextAreaElement).value;
  }
}

void _useRealTextInput(WidgetTester tester, {bool semantics = false}) {
  // Enable the engine's platform channels as well as bypassing the stub.
  final environment = ui_web.TestEnvironment.instance;
  ui_web.TestEnvironment.setUp(
    ui_web.TestEnvironment(
      forceTestFonts: environment.forceTestFonts,
      disableFontFallbacks: environment.disableFontFallbacks,
      keepSemanticsDisabledOnUpdate: !semantics,
      defaultToTestUrlStrategy: environment.defaultToTestUrlStrategy,
    ),
  );
  addTearDown(() => ui_web.TestEnvironment.setUp(environment));
  tester.testTextInput.unregister();
}

void main() {
  testWidgets(
    'unlock, closing the gift editor and Lock now clear Flutter web inputs',
    (tester) async {
      _useRealTextInput(tester);
      tester.view
        ..physicalSize = const Size(1024, 1200)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late final WebHarness harness;
      late final SharedPreferences preferences;
      await tester.runAsync(() async {
        harness = WebHarness();
        await harness.setup();
        harness.engine.stop();
        harness.vault.lock();
        SharedPreferences.setMockInitialValues({});
        preferences = await SharedPreferences.getInstance();
      });
      addTearDown(harness.close);

      late final WebGateController gate;
      await tester.pumpWidget(
        WebBootstrap(
          preferences: preferences,
          gateFactory: (create, dispose, changed) => gate = WebGateController(
            vault: harness.vault,
            platform: FakeSessionPlatform(FakeLockHub()),
            transport: () => harness.client,
            createContainer: create,
            disposeContainer: dispose,
            candidateChanged: changed,
          ),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      final pinField = find.byType(TextField);
      final pin = tester.widget<TextField>(pinField).controller!;
      final gateStrings = AppLocalizations.of(tester.element(pinField));
      await tester.showKeyboard(pinField);
      pin.text = '123456';
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      expect(_inputValues(), contains('123456'));

      await tester.runAsync(() async {
        final opened = Completer<void>();
        void listener() {
          if (gate.view is WebGateOpen) opened.complete();
        }

        gate.addListener(listener);
        try {
          await tester.tap(find.text(gateStrings.webGateUnlock));
          await opened.future.timeout(const Duration(seconds: 15));
        } finally {
          gate.removeListener(listener);
        }
        await gate.engine!.sync();
      });
      await tester.pumpAndSettle();
      expect(pin.text, isEmpty);
      expect(_inputValues(), everyElement(isEmpty));

      final scope = tester.widget<UncontrolledProviderScope>(
        find.byType(UncontrolledProviderScope).first,
      );
      scope.container.read(routerProvider).go(AppRoutes.settings);
      await tester.pumpAndSettle();

      final navigator = scope.container
          .read(rootNavigationProvider)
          .key
          .currentState!;
      unawaited(openGiftEditor(navigator.context, recipientId: 'nora'));
      await tester.pumpAndSettle();
      final titleField = find.widgetWithText(
        TextField,
        AppLocalizations.of(navigator.context).giftFieldTitle,
      );
      await tester.showKeyboard(titleField);
      tester.widget<TextField>(titleField).controller!.text = 'Bufanda';
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      expect(_inputValues(), contains('Bufanda'));
      navigator.pop();
      await tester.pumpAndSettle();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      expect(gate.view, isA<WebGateOpen>());
      expect(_inputValues(), everyElement(isEmpty));

      // Exercise the lock's cleanup with a field still using default autofill.
      final editor = TextEditingController();
      addTearDown(editor.dispose);
      unawaited(
        showEditSheet<void>(
          navigator.context,
          (_) => TextField(controller: editor, autofocus: true),
        ),
      );
      await tester.pumpAndSettle();
      await tester.showKeyboard(find.byType(TextField));
      editor.text = 'Bufanda';
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      expect(_inputValues(), contains('Bufanda'));
      navigator.pop();
      await tester.pumpAndSettle();

      // The RG 4 privacy notice covers everything until it is accepted.
      final accept = find.text(
        AppLocalizations.of(navigator.context).surprisesV4NoticeAccept,
      );
      await tester.runAsync(() async {
        await tester.tap(accept);
        // Saving to the vault needs real time.
        for (var i = 0; i < 200 && gate.engine!.rg4PrivacyNoticeRequired; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      });
      await tester.pumpAndSettle();
      expect(gate.engine!.rg4PrivacyNoticeAccepted, isTrue);
      expect(accept, findsNothing);

      final lock = find.text(
        AppLocalizations.of(navigator.context).webSettingsLockNow,
      );
      await tester.ensureVisible(lock);
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        final locked = Completer<void>();
        void listener() {
          if (gate.view is WebGateUnlock) locked.complete();
        }

        gate.addListener(listener);
        try {
          await tester.tap(lock);
          await locked.future.timeout(const Duration(seconds: 5));
        } finally {
          gate.removeListener(listener);
        }
      });
      await tester.pumpAndSettle();
      expect(gate.view, isA<WebGateUnlock>());
      expect(tester.widget<TextField>(pinField).controller!.text, isEmpty);
      expect(_inputValues(), everyElement(isEmpty));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      // The engine removes the disposed text input on a zero-delay timer.
      await tester.pump(Duration.zero);
    },
    // Exercise the default web editing strategy that retains autofill forms.
    semanticsEnabled: false,
  );
}

// The engine chooses its text editing strategy once per browser test suite.
void testPinSemantics() {
  testWidgets('a failed PIN change removes values from semantics inputs', (
    tester,
  ) async {
    _useRealTextInput(tester, semantics: true);
    // Let testWidgets manage the framework handle while the real DOM is active.
    final dispatcher = tester.platformDispatcher;
    dispatcher.semanticsEnabledTestValue = false;
    addTearDown(dispatcher.clearSemanticsEnabledTestValue);
    final focus = FocusManager.instance;
    final previousStrategy = focus.highlightStrategy;
    // DOM focus is sent back to Flutter during the semantics update.
    focus.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    addTearDown(() => focus.highlightStrategy = previousStrategy);
    await tester.pumpWidget(Semantics(container: true));
    final actions = FakeGateActions()..changeResult = WebPinChangeResult.failed;
    await pumpWeb(tester, Scaffold(body: WebChangePinSheet(actions: actions)));
    final fields = find.byType(TextField);
    const pins = ['123456', '654321', '654321'];
    for (var i = 0; i < pins.length; i++) {
      final field = fields.at(i);
      await tester.showKeyboard(field);
      tester.widget<TextField>(field).controller!.text = pins[i];
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    }
    final semanticValues = _inputValues(semanticsOnly: true).toList();
    expect(semanticValues, unorderedEquals(pins));

    final l10n = l10nOf(tester);
    await tester.tap(find.text(l10n.actionSave));
    await tester.pumpAndSettle();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    expect(actions.calls, ['changePin:123456:654321']);
    expect(find.text(l10n.webSettingsChangeFailed), findsOneWidget);
    expect(_inputValues(semanticsOnly: true), unorderedEquals(['', '', '']));
    expect(_inputValues(), everyElement(isEmpty));
    await unmount(tester);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
  }, semanticsEnabled: true);
}
