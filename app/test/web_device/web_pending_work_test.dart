// Lo que «Actualizar» de la web comprueba antes de recargar: editores abiertos,
// guardados en curso, hojas y diálogos abiertos. Y que fuera de la web el
// registro no hace nada.
import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/root_navigator.dart';
import 'package:regalos/core/theme/theme.dart';
import 'package:regalos/core/widgets/confirm_dialog.dart';
import 'package:regalos/features/web_device/application/web_pending_work.dart';
import 'package:regalos/l10n/app_localizations.dart';

void main() {
  group('WebPendingWork', () {
    test('empty: no editors, nothing saving', () {
      final work = WebPendingWork();
      expect(work.hasEditors, isFalse);
      expect(work.saving, isFalse);
    });

    test('an open editor counts until it unregisters', () {
      final work = WebPendingWork();
      final token = work.register(() => false);
      expect(work.hasEditors, isTrue);
      expect(work.saving, isFalse);
      work.unregister(token);
      expect(work.hasEditors, isFalse);
    });

    test('saving is read live', () {
      final work = WebPendingWork();
      var saving = false;
      work.register(() => saving);
      expect(work.saving, isFalse);
      saving = true;
      expect(work.saving, isTrue);
    });

    test('local writes are counted from the call until they end', () {
      final work = WebPendingWork();
      expect(work.writesInFlight, 0);
      final a = work.beginWrite();
      final b = work.beginWrite();
      expect(work.writesInFlight, 2);
      expect(work.saving, isTrue);
      expect(work.hasEditors, isFalse);
      work.endWrite(a);
      work.endWrite(a);
      expect(work.writesInFlight, 1, reason: 'a token ends once');
      work.endWrite(b);
      expect(work.writesInFlight, 0);
      expect(work.saving, isFalse);
    });

    test('settle waits for the writes in flight', () {
      fakeAsync((async) {
        final work = WebPendingWork();
        final token = work.beginWrite();
        bool? result;
        unawaited(
          work.settle(const Duration(seconds: 3)).then((v) => result = v),
        );
        async.elapse(const Duration(seconds: 1));
        expect(result, isNull);
        work.endWrite(token);
        async.elapse(const Duration(milliseconds: 100));
        expect(result, isTrue);
      });
    });

    test('the disabled registry (mobile, tests) keeps nothing', () {
      final work = WebPendingWork.disabled();
      final token = work.register(() => true);
      expect(work.hasEditors, isFalse);
      expect(work.saving, isFalse);
      work.endWrite(work.beginWrite());
      expect(work.writesInFlight, 0);
      work.beginWrite();
      expect(work.saving, isFalse, reason: 'mobile never blocks anything');
      work.unregister(token);
    });

    test('settle returns at once when nothing is saving', () {
      fakeAsync((async) {
        final work = WebPendingWork();
        bool? result;
        unawaited(
          work.settle(const Duration(seconds: 3)).then((v) => result = v),
        );
        async.flushMicrotasks();
        expect(result, isTrue);
      });
    });

    test('settle waits for the save to finish', () {
      fakeAsync((async) {
        final work = WebPendingWork();
        var saving = true;
        work.register(() => saving);
        bool? result;
        unawaited(
          work.settle(const Duration(seconds: 3)).then((v) => result = v),
        );
        async.elapse(const Duration(seconds: 1));
        expect(result, isNull);
        saving = false;
        async.elapse(const Duration(milliseconds: 100));
        expect(result, isTrue);
      });
    });

    test('settle gives up when the save is still pending at the limit', () {
      fakeAsync((async) {
        final work = WebPendingWork();
        work.register(() => true);
        bool? result;
        unawaited(
          work.settle(const Duration(seconds: 3)).then((v) => result = v),
        );
        async.elapse(const Duration(seconds: 3, milliseconds: 10));
        expect(result, isFalse);
      });
    });
  });

  group('webReloadBlocked', () {
    bool blocked({
      bool open = true,
      WebPendingWork? work,
      bool popup = false,
      bool pairing = false,
    }) => webReloadBlocked(
      sessionOpen: open,
      work: work ?? WebPendingWork(),
      popupOpen: () => popup,
      pairingPending: pairing,
    );

    test('clear: nothing is blocking', () {
      expect(blocked(), isFalse);
    });

    test('an open editor blocks, even a clean one', () {
      final work = WebPendingWork()..register(() => false);
      expect(blocked(work: work), isTrue);
    });

    test('a save in progress blocks', () {
      final work = WebPendingWork()..register(() => true);
      expect(blocked(work: work), isTrue);
    });

    test('an open sheet or dialog blocks', () {
      expect(blocked(popup: true), isTrue);
    });

    test('a write in flight blocks, even with every sheet closed', () {
      final work = WebPendingWork()..beginWrite();
      expect(blocked(work: work), isTrue);
    });

    test('an approved pairing not yet saved blocks, and only until then', () {
      expect(blocked(open: false, pairing: true), isTrue);
      expect(blocked(open: false, pairing: false), isFalse);
    });

    test('on the lock screen there is nothing to protect', () {
      final work = WebPendingWork()..register(() => true);
      expect(blocked(open: false, work: work, popup: true), isFalse);
    });
  });

  group('RootNavigation.hasPopup (real navigator)', () {
    late RootNavigation navigation;
    setUp(() => navigation = RootNavigation());

    Future<NavigatorState> mountRoot(WidgetTester tester) async {
      await tester.pumpWidget(_app(navigation));
      return navigation.key.currentState!;
    }

    testWidgets('no navigator mounted: false', (tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      expect(navigation.hasPopup, isFalse);
    });

    testWidgets('only the base route: false', (tester) async {
      await mountRoot(tester);
      expect(navigation.hasPopup, isFalse);
      expect(find.text('base'), findsOneWidget, reason: 'nothing was popped');
    });

    testWidgets('a pushed page is not a popup', (tester) async {
      final nav = await mountRoot(tester);
      unawaited(
        nav.push(MaterialPageRoute<void>(builder: (_) => const Text('page'))),
      );
      await tester.pumpAndSettle();
      expect(navigation.hasPopup, isFalse);
      expect(find.text('page'), findsOneWidget);
    });

    testWidgets('a bottom sheet is', (tester) async {
      await mountRoot(tester);
      unawaited(
        showModalBottomSheet<void>(
          context: navigation.key.currentContext!,
          builder: (_) => const SizedBox(height: 100, child: Text('sheet')),
        ),
      );
      await tester.pumpAndSettle();
      expect(navigation.hasPopup, isTrue);
      expect(find.text('base'), findsOneWidget, reason: 'nothing was popped');
      Navigator.of(tester.element(find.text('sheet'))).pop();
      await tester.pumpAndSettle();
      expect(navigation.hasPopup, isFalse);
    });

    testWidgets('the app confirmation dialog is, and closing it clears it', (
      tester,
    ) async {
      await tester.pumpWidget(_app(navigation));
      unawaited(
        showRegalosConfirm(
          navigation.key.currentContext!,
          title: 'Título',
          body: 'Cuerpo',
          confirmLabel: 'Sí',
          cancelLabel: 'No',
        ),
      );
      await tester.pumpAndSettle();
      expect(navigation.hasPopup, isTrue);
      await tester.tap(find.text('No'));
      await tester.pumpAndSettle();
      expect(navigation.hasPopup, isFalse);
    });
  });
}

Widget _app(RootNavigation navigation) => MaterialApp(
  navigatorKey: navigation.key,
  localizationsDelegates: const [
    AppLocalizations.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  supportedLocales: AppLocalizations.supportedLocales,
  locale: const Locale('es'),
  theme: buildTheme(AccentId.lavender.palette, Brightness.light),
  home: const Scaffold(body: Text('base')),
);
