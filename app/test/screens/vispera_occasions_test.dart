import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/theme/theme.dart';
import 'package:regalos/core/widgets/regalos_nav_bar.dart';
import 'package:regalos/features/gifts/presentation/add_gift_button.dart';
import 'package:regalos/features/occasions/presentation/occasion_garland.dart';
import 'package:regalos/features/people/presentation/vispera_cover.dart';
import 'package:regalos/features/people/presentation/vispera_gift_art.dart';

import '../helpers/every_kind.dart';
import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart' show FakePhone;
import '../helpers/screens.dart';
import '../helpers/split_words.dart';

// Víspera: cada ocasión con su color y su dibujo, ninguna palabra partida y la
// lista a la vista también en apaisado.

const Map<String, Object> _vispera = {
  'appearance.visperaUnlocked': true,
  'appearance.accent': 'vispera',
};

double _contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

/// Un nombre largo de varias palabras y otro de una sola que no cabe.
const String _longName = 'Nora Leonora Aritzgoikoetxea';
const String _hugeName = 'Aritzaritzaritzaritzaritzaritzaritz';

Future<void> _open(
  WidgetTester tester,
  FakePhone phone, [
  String path = '/people',
]) async {
  await pumpRegalos(tester, phone);
  phone.container.read(routerProvider).go(path);
  await settle(tester);
}

/// El pastel de la portada que envuelve a [art].
Color? _surfaceOf(WidgetTester tester, Element art) => tester
    .widget<Material>(
      find
          .ancestor(
            of: find.byElementPredicate((e) => e == art),
            matching: find.byType(Material),
          )
          .first,
    )
    .color;

void main() {
  setUpAll(loadInter);

  test('cada ocasión y cada color de «Otra» tienen tono propio y legible', () {
    final ids = [
      for (final theme in OccasionTheme.all) theme.id,
      for (final color in kOccasionColors) 'custom-${color.name}',
    ];
    expect(kVisperaTones.keys, unorderedEquals(ids));
    for (final brightness in Brightness.values) {
      final dark = brightness == Brightness.dark;
      expect(
        {for (final tone in kVisperaTones.values) tone.surfaceOf(dark)},
        hasLength(ids.length),
        reason: 'pasteles repetidos en ${brightness.name}',
      );
      expect(
        kVisperaTones.values.map((t) => t.surfaceOf(dark)),
        isNot(contains(kVisperaAccent.surfaceOf(dark))),
      );
      final base = RegalosTokens.resolve(
        accent: kVisperaAccent,
        brightness: brightness,
      );
      for (final MapEntry(key: id, value: tone) in kVisperaTones.entries) {
        for (final (name, front, back) in [
          ('tinta en pastel', tone.inkOf(dark), tone.surfaceOf(dark)),
          ('tinta en el fondo', tone.inkOf(dark), base.bg),
          ('tinta en superficie', tone.inkOf(dark), base.surface),
          ('texto en pastel', base.text, tone.surfaceOf(dark)),
          ('rótulo en pastel', base.textOnSoft, tone.surfaceOf(dark)),
        ]) {
          expect(
            _contrast(front, back),
            greaterThanOrEqualTo(4.5),
            reason: '$id, $name, ${brightness.name}',
          );
        }
      }
    }
  });

  screenTest('la portada lleva el color y el dibujo de cada ocasión', (
    tester,
    phone,
  ) async {
    await seedEveryKind(tester, phone);
    await _open(tester, phone);
    final arts = find.byType(VisperaGiftArt).evaluate().toList();
    final ids = <String>{};
    for (final element in arts) {
      final look = (element.widget as VisperaGiftArt).look!;
      ids.add(look.id);
      expect(look.palette, same(kVisperaTones[look.id]), reason: look.id);
      expect(
        _surfaceOf(tester, element),
        kVisperaTones[look.id]!.surfaceOf(false),
        reason: look.id,
      );
    }
    expect(ids, kVisperaTones.keys.toSet()..removeAll([
      'custom-lavender',
      'custom-sage',
      'custom-peach',
      'custom-sky',
      'custom-rose',
      'custom-slate',
    ]));
    expect(tester.takeException(), isNull);
  }, prefs: _vispera);

  test('en la pantalla de una ocasión los botones siguen en verde', () {
    for (final brightness in Brightness.values) {
      final theme = buildTheme(
        kVisperaAccent,
        brightness,
        occasion: OccasionTheme.all.first,
      );
      expect(
        theme.textButtonTheme.style!.foregroundColor!.resolve({}),
        kVisperaAccent.inkOf(brightness == Brightness.dark),
      );
    }
  });

  screenTest('en Ocasiones todas tienen su guirnalda', (tester, phone) async {
    await seedEveryKind(tester, phone, names: const ['Aritz']);
    await _open(tester, phone, '/occasions');
    final garlands = tester
        .widgetList<OccasionGarland>(find.byType(OccasionGarland))
        .toList();
    expect(garlands, hasLength(14));
    expect({for (final g in garlands) g.motif.name}, hasLength(14));
    expect({for (final g in garlands) g.color}, hasLength(14));
    expect(splitWords(tester), isEmpty);
  }, prefs: _vispera, size: const Size(390, 3200));

  screenTest(
    'con «Temas de ocasión» apagado todo va en el verde de base',
    (tester, phone) async {
      await seedEveryKind(tester, phone);
      await _open(tester, phone);
      for (final element in find.byType(VisperaGiftArt).evaluate()) {
        expect((element.widget as VisperaGiftArt).look, isNull);
        expect(_surfaceOf(tester, element), kVisperaAccent.surfaceOf(false));
      }
      phone.container.read(routerProvider).go('/occasions');
      await settle(tester);
      expect(find.byType(OccasionGarland), findsNothing);
      final t = RegalosTokens.of(
        tester.element(find.byType(RegalosNavBar)),
      );
      for (final theme in OccasionTheme.all) {
        expect(t.occasionLook(theme).palette, kVisperaAccent);
      }
    },
    prefs: const {..._vispera, 'appearance.occasionThemes': false},
  );

  for (final language in const ['es', 'ca', 'en']) {
    screenTest('ninguna palabra partida ($language)', (tester, phone) async {
      tester.platformDispatcher.localesTestValue = [Locale(language)];
      tester.platformDispatcher.localeTestValue = Locale(language);
      await seedEveryKind(
        tester,
        phone,
        names: const ['Aritz', _longName, _hugeName],
      );
      await _open(tester, phone);
      for (final size in const [
        Size(320, 700),
        Size(360, 780),
        Size(390, 844),
        Size(430, 932),
        Size(640, 360),
        Size(844, 390),
      ]) {
        for (final scale in const [1.0, 1.3]) {
          tester.view.physicalSize = size;
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          await settle(tester);
          final cover = find.byType(VisperaCover);
          expect(cover, findsOneWidget);
          expect(
            splitWords(tester),
            isEmpty,
            reason: '$language, $size, letra $scale',
          );
          expect(tester.takeException(), isNull, reason: '$size x$scale');
          // El nombre que no cabe termina en puntos suspensivos.
          if (size.width == 320 && scale > 1) {
            expect(
              find.descendant(
                of: cover,
                matching: find.textContaining(RegExp(r'Aritzaritz\S*…')),
              ),
              findsWidgets,
            );
          }
        }
      }
    }, prefs: _vispera);
  }

  for (final (size, scale) in const [
    (Size(844, 390), 1.0),
    (Size(915, 412), 1.0),
    (Size(640, 360), 1.0),
    (Size(844, 390), 1.3),
  ]) {
    screenTest(
      'apaisado $size x$scale: se ve la primera persona',
      (tester, phone) async {
        await seedSample(tester, phone);
        await _open(tester, phone);
        final nav = tester.getRect(find.byType(RegalosNavBar)).top;
        final cover = tester.getRect(find.byType(VisperaCover));
        expect(cover.height, lessThan(size.height * 0.45));
        expect(
          tester.getRect(find.text('Aritz').first).top,
          lessThan(nav - 8),
        );
        expect(tester.takeException(), isNull);
      },
      size: size,
      textScale: scale,
      prefs: _vispera,
    );
  }

  for (final scale in const [1.0, 1.3]) {
    screenTest(
      'al final de Personas el botón no tapa la última fila (x$scale)',
      (tester, phone) async {
        await seedSample(tester, phone, extraPeople: 8);
        await _open(tester, phone);
        await tester.drag(
          find.byType(Scrollable).first,
          const Offset(0, -4000),
        );
        await settle(tester);
        expect(
          tester.getRect(find.text('Extra 8')).bottom,
          lessThan(tester.getRect(find.byType(AddGiftButton)).top),
        );
      },
      textScale: scale,
      prefs: _vispera,
    );
  }
}
