// La versión abierta de la web («1.0.7 (48)»): abajo a la izquierda en la
// pantalla de bloqueo, y en una fila propia al pie del raíl y de la barra
// lateral dentro de la app. Sale de la compilación (o de la primera lectura),
// no tapa ni recibe toques, no se ve en ventanas compactas ni sin versión y no
// lleva el subrayado de aviso de Flutter.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/web_device/application/web_app_provider.dart';
import 'package:regalos/features/web_device/application/web_device_providers.dart';
import 'package:regalos/features/web_device/application/web_sync_engine.dart'
    show WebSyncStatus;
import 'package:regalos/features/web_device/application/web_version_check.dart';
import 'package:regalos/features/web_device/application/web_version_provider.dart';
import 'package:regalos/features/web_device/presentation/web_status_strip.dart';
import 'package:regalos/features/web_device/presentation/web_update_notice.dart';

import '../web_version_test_support.dart';
import 'gate_test_support.dart';

const _label = '1.0.7 (48)';
const _message = 'Hay una versión nueva de Gift Huddle.';

String _fingerprint(String version, String build, String etag) =>
    webVersionFingerprint(
      versionJson:
          '{"app_name":"regalos","version":"$version","build_number":"$build"}',
      etag: etag,
    )!;

class _Rig {
  /// [compiled]: la compilación lleva identificador; si no, la versión sale
  /// de la primera lectura.
  _Rig({this.compiled = true, String? first})
    : platform = FakeVersionPlatform() {
    platform
      ..next = first ?? _fingerprint('1.0.7', '48', '"a"')
      ..nextId = 'A';
    check = WebVersionCheck(
      platform: platform,
      compiledBuildId: compiled ? 'A' : '',
      compiledLabel: _label,
    );
  }

  final bool compiled;
  final FakeVersionPlatform platform;
  late final WebVersionCheck check;

  Future<void> start(WidgetTester tester) async {
    check.start();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }
}

Future<void> _mount(
  WidgetTester tester,
  _Rig rig, {
  Locale locale = const Locale('es'),
  Size size = desktopSize,
  WebUpdatePlacement placement = WebUpdatePlacement.top,
  bool versionLabel = true,
  Widget child = const ColoredBox(color: Color(0xFFEEEEEE)),
}) => pumpWeb(
  tester,
  WebUpdateNoticeLayer(
    check: rig.check,
    placement: placement,
    versionLabel: versionLabel,
    child: child,
  ),
  locale: locale,
  size: size,
  settle: Duration.zero,
);

Future<void> _end(WidgetTester tester, _Rig rig) async {
  await unmount(tester);
  rig.check.dispose();
}

void main() {
  group('on the lock screen layer', () {
    testWidgets('bottom-left from the first instant with a build id', (
      tester,
    ) async {
      final rig = _Rig();
      await _mount(tester, rig);
      await rig.start(tester);
      expect(find.text(_label), findsOneWidget);
      final rect = tester.getRect(find.text(_label));
      expect(rect.left, 8);
      expect(rect.bottom, closeTo(desktopSize.height - 8, 0.5));
      await _end(tester, rig);
    });

    testWidgets('without a build id it appears once the baseline is read', (
      tester,
    ) async {
      final rig = _Rig(compiled: false);
      await _mount(tester, rig);
      expect(find.text(_label), findsNothing);
      await rig.start(tester);
      expect(find.text(_label), findsOneWidget);
      expect(rig.platform.fetches, 1, reason: 'no request of its own');
      await _end(tester, rig);
    });

    testWidgets('shows nothing when the version cannot be read', (
      tester,
    ) async {
      final rig = _Rig(compiled: false);
      rig.platform.next = null;
      await _mount(tester, rig);
      await rig.start(tester);
      expect(find.byType(Text), findsNothing);
      await _end(tester, rig);
    });

    testWidgets('shows nothing when version.json has no version', (
      tester,
    ) async {
      final rig = _Rig(compiled: false, first: '{}|etag:"a"');
      await _mount(tester, rig);
      await rig.start(tester);
      expect(find.byType(Text), findsNothing);
      await _end(tester, rig);
    });

    testWidgets('the app layer does not draw it (the rail does)', (
      tester,
    ) async {
      final rig = _Rig();
      await _mount(tester, rig, versionLabel: false);
      await rig.start(tester);
      expect(find.text(_label), findsNothing);
      await _end(tester, rig);
    });

    testWidgets('hidden on compact windows: phone, and landscape phone', (
      tester,
    ) async {
      for (final size in const [Size(390, 844), Size(844, 390)]) {
        final rig = _Rig();
        await _mount(tester, rig, size: size);
        await rig.start(tester);
        expect(find.text(_label), findsNothing, reason: '$size');
        await _end(tester, rig);
      }
    });

    testWidgets('shown from 600 wide and 480 high', (tester) async {
      final rig = _Rig();
      await _mount(tester, rig, size: const Size(600, 900));
      await rig.start(tester);
      expect(find.text(_label), findsOneWidget);
      await _end(tester, rig);
    });

    testWidgets('keeps the version of this tab when a newer deploy appears', (
      tester,
    ) async {
      final rig = _Rig();
      await _mount(tester, rig);
      await rig.start(tester);
      rig.platform.nextId = 'B';
      await tester.pump(const Duration(minutes: 31));
      await tester.pump();
      expect(find.text(_label), findsOneWidget);
      expect(find.text(_message), findsOneWidget);
      await _end(tester, rig);
    });

    testWidgets('lets taps through to what is underneath', (tester) async {
      var taps = 0;
      final rig = _Rig();
      await _mount(
        tester,
        rig,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => taps++,
          child: const SizedBox.expand(),
        ),
      );
      await rig.start(tester);
      await tester.tap(find.text(_label));
      expect(taps, 1);
      await _end(tester, rig);
    });

    testWidgets('has no warning underline outside a Material', (tester) async {
      final rig = _Rig();
      await _mount(tester, rig);
      await rig.start(tester);
      final element = tester.element(find.text(_label));
      final style = DefaultTextStyle.of(element).style
          .merge(tester.widget<Text>(find.text(_label)).style);
      expect(style.decoration, isNot(TextDecoration.underline));
      expect(
        find.ancestor(of: find.text(_label), matching: find.byType(Material)),
        findsWidgets,
      );
      await _end(tester, rig);
    });

    for (final (locale, spoken) in [
      ('es', 'Versión 1.0.7 (48)'),
      ('ca', 'Versió 1.0.7 (48)'),
      ('en', 'Version 1.0.7 (48)'),
    ]) {
      testWidgets('screen reader reads "$spoken"', (tester) async {
        final handle = tester.ensureSemantics();
        final rig = _Rig();
        await _mount(tester, rig, locale: Locale(locale));
        await rig.start(tester);
        expect(find.bySemanticsLabel(spoken), findsOneWidget);
        expect(find.bySemanticsLabel(_label), findsNothing);
        handle.dispose();
        await _end(tester, rig);
      });
    }

    testWidgets('does not collide with the update notice', (tester) async {
      for (final size in const [Size(600, 900), Size(1280, 800)]) {
        final rig = _Rig();
        await _mount(
          tester,
          rig,
          size: size,
          placement: WebUpdatePlacement.bottom,
        );
        await rig.start(tester);
        rig.platform.nextId = 'B';
        await tester.pump(const Duration(minutes: 31));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text(_message), findsOneWidget);
        final label = tester.getRect(find.text(_label));
        final card = tester.getRect(
          find
              .ancestor(
                of: find.text(_message),
                matching: find.byType(DecoratedBox),
              )
              .first,
        );
        expect(label.overlaps(card), isFalse, reason: '$size');
        await _end(tester, rig);
      }
    });

    testWidgets('huge text and reduced motion: one line, no errors', (
      tester,
    ) async {
      final rig = _Rig();
      await pumpWeb(
        tester,
        Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: WebUpdateNoticeLayer(
              check: rig.check,
              versionLabel: true,
              child: const SizedBox.expand(),
            ),
          ),
        ),
        reduce: true,
        settle: Duration.zero,
      );
      await rig.start(tester);
      expect(tester.takeException(), isNull);
      expect(find.text(_label), findsOneWidget);
      await _end(tester, rig);
    });
  });

  group('in the rail and the sidebar footers', () {
    WebDeviceState state() => const WebDeviceState(
      status: WebSyncStatus.confirmed,
      hasRoots: true,
      setAsideChanges: 0,
      persistenceDenied: false,
    );

    Future<void> mountFooter(
      WidgetTester tester,
      Widget footer, {
      WebVersionCheck? check,
      Size size = desktopSize,
      double width = 80,
      Brightness brightness = Brightness.light,
    }) async {
      await pumpWeb(
        tester,
        ProviderScope(
          overrides: [
            webAppProvider.overrideWithValue(true),
            webDeviceStateProvider.overrideWith((ref) => state()),
            webVersionCheckProvider.overrideWithValue(check),
          ],
          child: Align(
            alignment: Alignment.bottomLeft,
            child: SizedBox(width: width, child: footer),
          ),
        ),
        size: size,
        brightness: brightness,
        settle: const Duration(milliseconds: 400),
      );
    }

    testWidgets('the rail shows "Guardado" and the version on their own rows', (
      tester,
    ) async {
      final rig = _Rig();
      await mountFooter(tester, const WebRailStatus(), check: rig.check);
      expect(find.text('Guardado'), findsOneWidget);
      expect(find.text(_label), findsOneWidget);
      final saved = tester.getRect(find.text('Guardado'));
      final version = tester.getRect(find.text(_label));
      expect(saved.overlaps(version), isFalse);
      expect(version.top, greaterThanOrEqualTo(saved.bottom));
      expect(version.left, greaterThanOrEqualTo(0));
      expect(version.right, lessThanOrEqualTo(80));
      expect(version.bottom, lessThan(desktopSize.height));
      await unmount(tester);
      rig.check.dispose();
    });

    testWidgets('the sidebar footer: left-aligned under "Guardado"', (
      tester,
    ) async {
      final rig = _Rig();
      await mountFooter(
        tester,
        const WebSidebarStatus(),
        check: rig.check,
        width: 264,
      );
      final saved = tester.getRect(find.text('Guardado'));
      final version = tester.getRect(find.text(_label));
      expect(saved.overlaps(version), isFalse);
      expect(version.left, 20);
      await unmount(tester);
      rig.check.dispose();
    });

    testWidgets('the folded sidebar (64 wide) squeezes it in', (tester) async {
      final rig = _Rig();
      await mountFooter(
        tester,
        const WebSidebarStatus(compact: true),
        check: rig.check,
        width: 64,
      );
      expect(tester.takeException(), isNull);
      final version = tester.getRect(find.text(_label));
      expect(version.left, greaterThanOrEqualTo(0));
      expect(version.right, lessThanOrEqualTo(64));
      await unmount(tester);
      rig.check.dispose();
    });

    testWidgets('no version read, no check, or a compact window: no row', (
      tester,
    ) async {
      final unread = _Rig(compiled: false);
      unread.platform.next = null;
      await mountFooter(tester, const WebRailStatus(), check: unread.check);
      unread.check.start();
      await tester.pump();
      expect(find.text(_label), findsNothing);
      expect(find.text('Guardado'), findsOneWidget);
      await unmount(tester);
      unread.check.dispose();

      await mountFooter(tester, const WebRailStatus());
      expect(find.text(_label), findsNothing);

      final rig = _Rig();
      for (final size in const [Size(390, 844), Size(844, 390)]) {
        await mountFooter(
          tester,
          const WebRailStatus(),
          check: rig.check,
          size: size,
        );
        expect(find.text(_label), findsNothing, reason: '$size');
      }
      await unmount(tester);
      rig.check.dispose();
    });

    testWidgets('the version appears in the footer once it is read', (
      tester,
    ) async {
      final rig = _Rig(compiled: false);
      await mountFooter(tester, const WebRailStatus(), check: rig.check);
      expect(find.text(_label), findsNothing);
      await rig.start(tester);
      expect(find.text(_label), findsOneWidget);
      await unmount(tester);
      rig.check.dispose();
    });
  });
}
