// «Víspera» en la web: se activa igual que en Android, también en Safari de un
// iPhone, y el tablero de escritorio lleva el color, el icono y el dibujo de
// cada ocasión. Con los otros colores el tablero es el de siempre.
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/app.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/sync/model.dart' show Giver;
import 'package:regalos/core/theme/theme.dart';
import 'package:regalos/core/widgets/person_avatar.dart' show personPalette;
import 'package:regalos/core/widgets/stroke_icon.dart';
import 'package:regalos/features/people/presentation/vispera_gift_art.dart';
import 'package:regalos/features/settings/application/appearance_provider.dart';
import 'package:regalos/features/web_board/presentation/board_budget_view.dart';
import 'package:regalos/features/web_board/presentation/board_occasion_strip.dart';
import 'package:regalos/features/web_device/application/web_app_provider.dart';
import 'package:regalos/features/web_device/application/web_device_providers.dart';
import 'package:regalos/features/web_device/application/web_sync_engine.dart'
    show WebSyncStatus;

import '../helpers/every_kind.dart';
import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';
import '../helpers/split_words.dart';
import '../web_device/presentation/gate_test_support.dart';

const _confirmed = WebDeviceState(
  status: WebSyncStatus.confirmed,
  hasRoots: true,
  setAsideChanges: 0,
  persistenceDenied: false,
);

List<Override> _web() => [
  webAppProvider.overrideWithValue(true),
  webGateActionsProvider.overrideWithValue(FakeGateActions()),
  webDeviceStateProvider.overrideWithValue(_confirmed),
];

const Map<String, Object> _vispera = {
  'appearance.visperaUnlocked': true,
  'appearance.accent': 'vispera',
};

/// Como si las pruebas corrieran en un navegador.
void _onTheWeb() {
  debugVisperaOnWeb = true;
  addTearDown(() => debugVisperaOnWeb = false);
}

Future<void> _mount(
  WidgetTester tester,
  FakePhone phone, {
  bool everyKind = false,
  String path = AppRoutes.people,
}) async {
  if (everyKind) {
    await seedEveryKind(tester, phone);
    // Con alguien que regala, para que Reparto tenga su rejilla.
    await tester.runAsync(
      () => familyOf(phone).upsertGiver(
        const Giver(
          id: 'us',
          name: 'Nosotros',
          colorIndex: 0,
          householdPays: true,
          archived: false,
        ),
      ),
    );
  } else {
    await seedSample(tester, phone);
  }
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: phone.container,
      child: const RegalosApp(webSession: true),
    ),
  );
  await settle(tester);
  await _go(tester, phone, path);
}

Future<void> _go(WidgetTester tester, FakePhone phone, String path) async {
  phone.container.read(routerProvider).go(path);
  await settle(tester);
}

RegalosTokens _tokensOf(WidgetTester tester, Finder finder) =>
    RegalosTokens.of(tester.element(finder.first));

double _contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

/// El fondo de cada tarjeta de la tira.
Map<String, Color> _cardColors(WidgetTester tester) => {
  for (final card in tester.widgetList<BoardOccasionCard>(
    find.byType(BoardOccasionCard),
  ))
    card.occasion.id:
        (tester
                    .widget<AnimatedContainer>(
                      find
                          .descendant(
                            of: find.byWidget(card),
                            matching: find.byType(AnimatedContainer),
                          )
                          .first,
                    )
                    .decoration!
                as BoxDecoration)
            .color!,
};

void main() {
  setUpAll(loadInter);

  for (final platform in [TargetPlatform.macOS, TargetPlatform.iOS]) {
    screenTest(
      'en la web, siete toques en Acerca de lo activan (${platform.name})',
      (tester, phone) async {
        _onTheWeb();
        await _mount(tester, phone, path: '/settings/about');
        final version = find.textContaining('Versión ');
        for (var i = 0; i < 7; i++) {
          expect(phone.container.read(appearanceProvider).vispera, isFalse);
          await tester.tap(version, warnIfMissed: false);
          await tester.pump(const Duration(milliseconds: 300));
        }
        await settle(tester);
        expect(phone.container.read(appearanceProvider).vispera, isTrue);
        expect(_tokensOf(tester, version).vispera, isTrue);

        await _go(tester, phone, AppRoutes.appearance);
        expect(
          find.byKey(const ValueKey<String>('vispera-option')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
      size: const Size(1440, 900),
      overrides: _web(),
      platform: platform,
    );
  }

  test('la web lo ofrece en cualquier sistema y la app de Apple, no', () {
    for (final platform in TargetPlatform.values) {
      expect(visperaOffered(web: true, platform: platform), isTrue);
    }
    expect(visperaOffered(web: false, platform: TargetPlatform.iOS), isFalse);
    expect(visperaOffered(web: false, platform: TargetPlatform.macOS), isFalse);
  });

  screenTest(
    '«Hoy»: cada ocasión en su color y la próxima con su dibujo',
    (tester, phone) async {
      _onTheWeb();
      await _mount(tester, phone, everyKind: true);
      final strip = find.byType(BoardOccasionStrip);
      final t = _tokensOf(tester, strip);
      final shown = tester.widget<BoardOccasionStrip>(strip).occasions;
      final colors = _cardColors(tester);
      expect(colors, isNotEmpty);
      for (final occasion in shown) {
        final color = colors[occasion.id];
        if (color == null) continue;
        final look = t.occasionLook(OccasionTheme.forOccasion(occasion));
        expect(
          color,
          look.palette.surfaceOf(false),
          reason: occasion.kind.name,
        );
      }
      expect(colors.values.toSet().length, greaterThan(1));
      // Un solo dibujo, el de la primera.
      final art = find.descendant(
        of: strip,
        matching: find.byType(VisperaGiftArt),
      );
      expect(art, findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(ValueKey<String>('board-occasion-${shown.first.id}')),
          matching: art,
        ),
        findsOneWidget,
      );
      // Las demás, con su icono.
      expect(
        find.descendant(
          of: find.byKey(ValueKey<String>('board-occasion-${shown[1].id}')),
          matching: find.byType(StrokeIcon),
        ),
        findsOneWidget,
      );
      // La tira no crece: el tablero conserva su sitio.
      expect(
        tester.getSize(find.byType(BoardOccasionCard).first).height,
        BoardOccasionStrip.cardHeight,
      );
      // Las personas de la barra, en los tres pasteles.
      expect(t.personColors(0), isNot(personPalette(0)));
      expect(splitWords(tester), isEmpty);
      expect(tester.takeException(), isNull);
    },
    size: const Size(1920, 960),
    overrides: _web(),
    prefs: _vispera,
  );

  screenTest(
    'Ocasiones, Reparto y Presupuesto llevan el dibujo de la ocasión',
    (tester, phone) async {
      _onTheWeb();
      await _mount(tester, phone, path: AppRoutes.occasions);
      expect(find.byType(VisperaArtTile), findsOneWidget);
      await _go(tester, phone, AppRoutes.family);
      expect(find.byType(VisperaArtTile), findsOneWidget);
      await _go(tester, phone, AppRoutes.budget);
      expect(
        find.descendant(
          of: find.byType(BoardBudgetView),
          matching: find.byType(VisperaGiftArt),
        ),
        findsWidgets,
      );
      expect(tester.takeException(), isNull);
    },
    size: const Size(1920, 960),
    overrides: _web(),
    prefs: _vispera,
  );

  screenTest(
    'con otro color el tablero es el de siempre',
    (tester, phone) async {
      _onTheWeb();
      await _mount(tester, phone);
      final strip = find.byType(BoardOccasionStrip);
      final t = _tokensOf(tester, strip);
      expect(t.vispera, isFalse);
      final shown = tester.widget<BoardOccasionStrip>(strip).occasions;
      final colors = _cardColors(tester);
      for (final occasion in shown) {
        final color = colors[occasion.id];
        if (color == null) continue;
        expect(
          color,
          OccasionTheme.forOccasion(occasion).palette.surfaceOf(false),
          reason: occasion.kind.name,
        );
      }
      expect(
        find.descendant(of: strip, matching: find.byType(StrokeIcon)),
        findsNothing,
      );
      for (final path in [
        AppRoutes.people,
        AppRoutes.occasions,
        AppRoutes.family,
        AppRoutes.budget,
      ]) {
        await _go(tester, phone, path);
        expect(find.byType(VisperaGiftArt), findsNothing, reason: path);
        expect(find.byType(VisperaArtTile), findsNothing, reason: path);
      }
      expect(tester.takeException(), isNull);
    },
    size: const Size(1920, 960),
    overrides: _web(),
  );

  for (final brightness in Brightness.values) {
    for (final size in const [
      Size(1280, 720),
      Size(1440, 900),
      Size(3440, 1300),
    ]) {
      screenTest(
        'el tablero cabe sin partir palabras a ${size.width.toInt()} '
        '(${brightness.name})',
        (tester, phone) async {
          _onTheWeb();
          await _mount(tester, phone, everyKind: true);
          for (final path in [
            AppRoutes.people,
            AppRoutes.occasions,
            AppRoutes.family,
            AppRoutes.budget,
            '/settings/appearance',
          ]) {
            await _go(tester, phone, path);
            expect(splitWords(tester), isEmpty, reason: path);
            expect(tester.takeException(), isNull, reason: path);
          }
        },
        size: size,
        brightness: brightness,
        overrides: _web(),
        prefs: _vispera,
      );
    }
  }

  test('el texto de las tarjetas del tablero llega a 4,5:1', () {
    for (final brightness in Brightness.values) {
      final dark = brightness == Brightness.dark;
      final t = RegalosTokens.resolve(
        accent: kVisperaAccent,
        brightness: brightness,
      );
      for (final theme in OccasionTheme.all) {
        final palette = t.occasionLook(theme).palette;
        for (final front in [palette.inkOf(dark), t.text]) {
          expect(
            _contrast(front, palette.surfaceOf(dark)),
            greaterThanOrEqualTo(4.5),
            reason: '${theme.id} en ${brightness.name}',
          );
        }
      }
    }
  });
}
