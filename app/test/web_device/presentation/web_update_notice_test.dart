// El aviso flotante de «Hay una versión nueva» de la web: entra con un
// fundido y una pequeña subida (solo fundido con «Reducir movimiento»), «Luego»
// lo cierra, «Actualizar» recarga una sola vez y bloquea los botones. Español,
// catalán e inglés; claro y oscuro; móvil y escritorio; letra grande.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/root_navigator.dart';
import 'package:regalos/core/theme/accent_palette.dart';
import 'package:regalos/core/theme/app_theme.dart';
import 'package:regalos/l10n/app_localizations.dart';
import 'package:regalos/features/web_device/application/web_version_check.dart';
import 'package:regalos/features/web_device/presentation/web_update_notice.dart';

import '../web_version_test_support.dart';
import 'gate_test_support.dart';

const _later = 'Luego';
const _update = 'Actualizar';
const _text = 'Hay una versión nueva de Gift Huddle.';

class _Rig {
  _Rig({Future<void> Function()? prepare, bool Function()? blocked})
    : platform = FakeVersionPlatform() {
    check = WebVersionCheck(
      platform: platform,
      prepareReload: prepare,
      reloadBlocked: blocked,
    );
  }

  final FakeVersionPlatform platform;
  late final WebVersionCheck check;

  /// Arranca y publica una versión distinta.
  Future<void> publishNewVersion(WidgetTester tester) async {
    check.start();
    await tester.pump();
    platform.next = 'v2';
    platform.isHidden = false;
    // Pasan los 60 s del hueco mínimo y la pestaña vuelve a verse.
    await tester.pump(const Duration(seconds: 61));
    platform.wakeUp();
    // The first pump lets the read finish; the second builds the notice and
    // starts its entrance at t = 0.
    await tester.pump();
    await tester.pump();
  }
}

Future<_Rig> _mount(
  WidgetTester tester, {
  WebUpdatePlacement placement = WebUpdatePlacement.bottom,
  Locale locale = const Locale('es'),
  Size size = desktopSize,
  Brightness brightness = Brightness.light,
  bool reduce = false,
  double textScale = 1,
  Future<void> Function()? prepare,
  bool Function()? blocked,
}) async {
  final rig = _Rig(prepare: prepare, blocked: blocked);
  await pumpWeb(
    tester,
    Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: WebUpdateNoticeLayer(
          check: rig.check,
          placement: placement,
          child: const ColoredBox(color: Color(0xFFEEEEEE)),
        ),
      ),
    ),
    locale: locale,
    size: size,
    brightness: brightness,
    reduce: reduce,
    settle: Duration.zero,
  );
  return rig;
}

Future<void> _unmount(WidgetTester tester, _Rig rig) async {
  await unmount(tester);
  rig.check.dispose();
}

double _opacity(WidgetTester tester) =>
    tester.widget<Opacity>(find.byKey(webUpdateNoticeFadeKey)).opacity;

Offset _rise(WidgetTester tester) {
  final v = tester
      .widget<Transform>(find.byKey(webUpdateNoticeRiseKey))
      .transform
      .getTranslation();
  return Offset(v.x, v.y);
}

void main() {
  // F11 (1.0.18): el aviso tapaba «Guardar» de la hoja del editor.
  testWidgets('with a sheet or a dialog open it waits, and comes back after', (
    tester,
  ) async {
    final rig = _Rig();
    final navigation = RootNavigation();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigation.key,
        navigatorObservers: [navigation.observer],
        theme: buildTheme(AccentId.lavender.palette, Brightness.light),
        locale: const Locale('es'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => WebUpdateNoticeLayer(
          check: rig.check,
          routes: navigation.observer,
          child: child!,
        ),
        home: const Scaffold(),
      ),
    );
    await rig.publishNewVersion(tester);
    await tester.pumpAndSettle();
    expect(find.text(_text), findsOneWidget);

    showModalBottomSheet<void>(
      context: navigation.key.currentContext!,
      builder: (_) => const SizedBox(height: 300),
    );
    await tester.pumpAndSettle();
    expect(find.text(_text), findsNothing);

    navigation.key.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.text(_text), findsOneWidget);
    await _unmount(tester, rig);
  });

  testWidgets('nothing on screen until there is a new version', (tester) async {
    final rig = await _mount(tester);
    rig.check.start();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text(_text), findsNothing);
    expect(find.byType(FilledButton), findsNothing);
    await _unmount(tester, rig);
  });

  testWidgets('appears with a fade and a small rise, then settles', (
    tester,
  ) async {
    final rig = await _mount(tester);
    await rig.publishNewVersion(tester);
    expect(find.text(_text), findsOneWidget);
    expect(find.text(_later), findsOneWidget);
    expect(find.text(_update), findsOneWidget);
    // First frame: transparent and a few pixels low.
    expect(_opacity(tester), lessThan(0.2));
    expect(_rise(tester).dy, greaterThan(8));
    await tester.pump(const Duration(milliseconds: 90));
    expect(_opacity(tester), inExclusiveRange(0.2, 1.0));
    await tester.pump(const Duration(milliseconds: 500));
    expect(_opacity(tester), 1.0);
    expect(_rise(tester), Offset.zero);
    await _unmount(tester, rig);
  });

  testWidgets('with reduced motion it only fades', (tester) async {
    final rig = await _mount(tester, reduce: true);
    await rig.publishNewVersion(tester);
    await tester.pump(const Duration(milliseconds: 60));
    expect(_opacity(tester), inExclusiveRange(0.0, 1.0));
    expect(_rise(tester), Offset.zero);
    await tester.pump(const Duration(milliseconds: 200));
    expect(_opacity(tester), 1.0);
    await _unmount(tester, rig);
  });

  testWidgets('is a polite live region', (tester) async {
    final rig = await _mount(tester);
    final handle = tester.ensureSemantics();
    await rig.publishNewVersion(tester);
    await tester.pump(const Duration(milliseconds: 500));
    final node = tester.getSemantics(
      find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.liveRegion == true,
      ),
    );
    expect(node.getSemanticsData().flagsCollection.isLiveRegion, isTrue);
    expect(node.label, contains(_text));
    handle.dispose();
    await _unmount(tester, rig);
  });

  testWidgets('"Luego" hides it and it stays hidden for the same version', (
    tester,
  ) async {
    final rig = await _mount(tester);
    await rig.publishNewVersion(tester);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text(_later));
    await tester.pump();
    expect(rig.check.visible, isFalse);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text(_text), findsNothing);
    // Same version later on: still hidden. A different one: back.
    await tester.pump(const Duration(minutes: 31));
    expect(find.text(_text), findsNothing);
    rig.platform.next = 'v3';
    await tester.pump(const Duration(minutes: 31));
    await tester.pump();
    expect(find.text(_text), findsOneWidget);
    await _unmount(tester, rig);
  });

  testWidgets('"Actualizar" reloads once and disables both buttons', (
    tester,
  ) async {
    final rig = await _mount(tester);
    await rig.publishNewVersion(tester);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text(_update));
    await tester.pump();
    expect(rig.platform.reloads, 1);
    expect(rig.check.reloading, isTrue);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    expect(
      tester.widget<TextButton>(find.byType(TextButton)).onPressed,
      isNull,
    );
    await tester.tap(find.text(_update), warnIfMissed: false);
    await tester.tap(find.text(_later), warnIfMissed: false);
    await tester.pump();
    expect(rig.platform.reloads, 1);
    expect(find.text(_text), findsOneWidget);
    await _unmount(tester, rig);
  });

  testWidgets(
    '"Actualizar" prepares, readies the new version, checks, reloads',
    (tester) async {
      late _Rig rig;
      rig = await _mount(
        tester,
        prepare: () async => rig.platform.order.add('prepare'),
        blocked: () {
          rig.platform.order.add('blocked?');
          return false;
        },
      );
      await rig.publishNewVersion(tester);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text(_update));
      await tester.pump();
      expect(rig.platform.order, [
        'prepare',
        'prepare-update',
        'prepare-update-done',
        'blocked?',
        'reload',
      ]);
      await _unmount(tester, rig);
    },
  );

  testWidgets('blocked: the notice says why, nothing reloads, buttons return', (
    tester,
  ) async {
    var editing = true;
    final rig = await _mount(tester, blocked: () => editing);
    await rig.publishNewVersion(tester);
    await tester.pump(const Duration(milliseconds: 500));
    const message =
        'Cierra lo que estás editando y vuelve a pulsar Actualizar.';
    expect(find.text(message), findsNothing);
    await tester.tap(find.text(_update));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(rig.platform.reloads, 0);
    expect(find.text(message), findsOneWidget);
    expect(find.text(_text), findsOneWidget);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNotNull,
    );
    expect(
      tester.widget<TextButton>(find.byType(TextButton)).onPressed,
      isNotNull,
    );
    // The editor is closed: pressing again reloads and the line goes.
    editing = false;
    await tester.tap(find.text(_update));
    await tester.pump();
    expect(rig.platform.reloads, 1);
    expect(find.text(message), findsNothing);
    await _unmount(tester, rig);
  });

  for (final (locale, message) in [
    ('ca', 'Tanca el que estàs editant i torna a prémer Actualitza.'),
    ('en', 'Close what you are editing, then tap Update again.'),
  ]) {
    testWidgets('the blocked line in $locale', (tester) async {
      final rig = await _mount(
        tester,
        locale: Locale(locale),
        blocked: () => true,
      );
      await rig.publishNewVersion(tester);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byType(FilledButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text(message), findsOneWidget);
      await _unmount(tester, rig);
    });
  }

  testWidgets('bottom on desktop: centred, at most 440 wide, inside', (
    tester,
  ) async {
    final rig = await _mount(tester);
    await rig.publishNewVersion(tester);
    await tester.pump(const Duration(milliseconds: 500));
    final card = tester.getRect(
      find
          .ancestor(of: find.text(_text), matching: find.byType(DecoratedBox))
          .first,
    );
    expect(card.width, lessThanOrEqualTo(440));
    expect(card.center.dx, closeTo(desktopSize.width / 2, 1));
    expect(card.bottom, closeTo(desktopSize.height - 24, 1));
    await _unmount(tester, rig);
  });

  testWidgets('on a phone it clears the bottom bar and leaves a gutter', (
    tester,
  ) async {
    final rig = await _mount(tester, size: phoneSize);
    await rig.publishNewVersion(tester);
    await tester.pump(const Duration(milliseconds: 500));
    final card = tester.getRect(
      find
          .ancestor(of: find.text(_text), matching: find.byType(DecoratedBox))
          .first,
    );
    expect(card.left, 12);
    expect(card.right, phoneSize.width - 12);
    // 68 of bottom bar, 88 for the "+" button and its air, plus the 12 margin.
    expect(
      card.bottom,
      lessThanOrEqualTo(phoneSize.height - 68 - 88 - 12 + 0.5),
    );
    await _unmount(tester, rig);
  });

  testWidgets('on the lock screen it floats at the top', (tester) async {
    final rig = await _mount(
      tester,
      size: phoneSize,
      placement: WebUpdatePlacement.top,
    );
    await rig.publishNewVersion(tester);
    await tester.pump(const Duration(milliseconds: 500));
    final card = tester.getRect(
      find
          .ancestor(of: find.text(_text), matching: find.byType(DecoratedBox))
          .first,
    );
    expect(card.top, 12);
    await _unmount(tester, rig);
  });

  for (final (locale, text, later, update) in [
    ('ca', 'Hi ha una versió nova de Gift Huddle.', 'Més tard', 'Actualitza'),
    ('en', 'A new version of Gift Huddle is available.', 'Later', 'Update'),
  ]) {
    testWidgets('texts in $locale', (tester) async {
      final rig = await _mount(tester, locale: Locale(locale));
      await rig.publishNewVersion(tester);
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text(text), findsOneWidget);
      expect(find.text(later), findsOneWidget);
      expect(find.text(update), findsOneWidget);
      await _unmount(tester, rig);
    });
  }

  testWidgets('dark theme and huge text do not overflow', (tester) async {
    final rig = await _mount(
      tester,
      size: phoneSize,
      brightness: Brightness.dark,
      textScale: 2,
    );
    await rig.publishNewVersion(tester);
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.takeException(), isNull);
    expect(find.text(_update), findsOneWidget);
    final card = tester.getRect(
      find
          .ancestor(of: find.text(_text), matching: find.byType(DecoratedBox))
          .first,
    );
    expect(card.left, greaterThanOrEqualTo(0));
    expect(card.right, lessThanOrEqualTo(phoneSize.width));
    expect(card.top, greaterThanOrEqualTo(0));
    await _unmount(tester, rig);
  });

  testWidgets('does not block what is underneath outside the card', (
    tester,
  ) async {
    var taps = 0;
    final rig = _Rig();
    await pumpWeb(
      tester,
      WebUpdateNoticeLayer(
        check: rig.check,
        child: Center(
          child: ElevatedButton(
            onPressed: () => taps++,
            child: const Text('Debajo'),
          ),
        ),
      ),
      settle: Duration.zero,
    );
    await rig.publishNewVersion(tester);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('Debajo'));
    expect(taps, 1);
    await _unmount(tester, rig);
  });

  testWidgets('on a tablet in portrait it clears the "+" zone', (tester) async {
    final rig = await _mount(tester, size: const Size(600, 800));
    await rig.publishNewVersion(tester);
    await tester.pump(const Duration(milliseconds: 500));
    final card = tester.getRect(
      find
          .ancestor(of: find.text(_text), matching: find.byType(DecoratedBox))
          .first,
    );
    // 88 for the "+" button and its air, plus the 24 margin; no bottom bar.
    expect(card.bottom, lessThanOrEqualTo(800 - 88 - 24 + 0.5));
    await _unmount(tester, rig);
  });

  testWidgets('its text has no warning underline outside a Material', (
    tester,
  ) async {
    final rig = await _mount(tester, placement: WebUpdatePlacement.top);
    await rig.publishNewVersion(tester);
    await tester.pump(const Duration(milliseconds: 500));
    for (final label in [_text, _later, _update]) {
      final element = tester.element(find.text(label));
      final style = DefaultTextStyle.of(element).style
          .merge(tester.widget<Text>(find.text(label)).style);
      expect(style.decoration, isNot(TextDecoration.underline), reason: label);
      expect(style.decorationColor, isNot(const Color(0xFFFFFF00)));
    }
    await _unmount(tester, rig);
  });
}
