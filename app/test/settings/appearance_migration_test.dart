import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/prefs/shared_preferences_provider.dart';
import 'package:regalos/core/theme/theme.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/settings/application/appearance_provider.dart';
import 'package:regalos/features/settings/application/erase_all.dart';

import '../helpers/pump_app.dart';
import '../helpers/screens.dart';

// Lo que guardaban las versiones hasta la 1.1.1 (un solo valor de «acento»,
// donde Víspera era uno más) y lo que se guarda ahora (diseño y color por
// separado). Es de cada móvil o navegador y no viaja con la familia.

/// Víspera puesto en la 1.1.0 o la 1.1.1.
const Map<String, Object> _oldVispera = {
  'appearance.visperaUnlocked': true,
  'appearance.accent': 'vispera',
};

Future<ProviderContainer> _container(Map<String, Object> values) async {
  final prefs = await mockPrefs(values);
  final c = ProviderContainer(
    overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
  );
  addTearDown(c.dispose);
  return c;
}

ProviderContainer _reopen(ProviderContainer c) {
  final reopened = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(
        c.read(sharedPreferencesProvider),
      ),
    ],
  );
  addTearDown(reopened.dispose);
  return reopened;
}

AppearanceSettings _settings(ProviderContainer c) => c.read(appearanceProvider);

void main() {
  group('migración desde la 1.1.1', () {
    test('quien tenía Víspera pasa a Víspera con Bosque', () async {
      for (final platform in TargetPlatform.values) {
        debugDefaultTargetPlatformOverride = platform;
        final c = await _container(_oldVispera);
        final s = _settings(c);
        expect(s.design, AppDesign.vispera, reason: platform.name);
        expect(s.color, AppColor.forest);
        // Los mismos colores exactos, no unos parecidos.
        expect(s.palette, same(kVisperaAccent));
      }
      debugDefaultTargetPlatformOverride = null;
    });

    test('quien tenía un color sigue en Clásico con ese color', () async {
      for (final accent in AccentId.values) {
        for (final unlocked in [null, true, false]) {
          final c = await _container({
            'appearance.accent': accent.name,
            'appearance.visperaUnlocked': ?unlocked,
          });
          final s = _settings(c);
          expect(s.design, AppDesign.classic, reason: '$accent $unlocked');
          expect(s.color.accentId, accent);
          expect(s.palette, same(accent.palette));
        }
      }
    });

    test('quien lo desbloqueó sin elegirlo se queda en Clásico', () async {
      final c = await _container({'appearance.visperaUnlocked': true});
      expect(_settings(c).design, AppDesign.classic);
      expect(_settings(c).color, AppColor.lavender);
    });

    test('instalación nueva: Clásico con lavanda', () async {
      final c = await _container({});
      final s = _settings(c);
      expect(s.design, AppDesign.classic);
      expect(s.color, AppColor.lavender);
      expect(s.customColor, isNull);
      expect(s.themeMode, ThemeMode.system);
      expect(s.occasionThemes, isTrue);
      // Leer no escribe nada.
      expect(c.read(sharedPreferencesProvider).getKeys(), isEmpty);
    });

    test('lo migrado se puede cambiar y se recupera al reabrir', () async {
      final c = await _container(_oldVispera);
      c.read(appearanceProvider.notifier).setColor(AppColor.peach);
      final prefs = c.read(sharedPreferencesProvider);
      expect(prefs.getString('appearance.design'), 'vispera');
      expect(prefs.getString('appearance.accent'), 'peach');
      expect(_settings(_reopen(c)).design, AppDesign.vispera);
      expect(_settings(_reopen(c)).color, AppColor.peach);
    });

    test('cambiar de diseño sin tocar el color guarda los dos', () async {
      final c = await _container(_oldVispera);
      c.read(appearanceProvider.notifier).setDesign(AppDesign.classic);
      final s = _settings(_reopen(c));
      expect(s.design, AppDesign.classic);
      expect(s.color, AppColor.forest);
      expect(s.palette, kClassicForest);
    });

    test('valores corruptos o desconocidos: el de serie, sin fallar', () async {
      final broken = <Map<String, Object>>[
        {'appearance.accent': 'turquoise', 'appearance.design': 'neon'},
        {'appearance.accent': 7, 'appearance.design': true},
        {'appearance.accent': 'custom'},
        {'appearance.accent': 'custom', 'appearance.customColor': '#GGGGGG'},
        {'appearance.accent': 'custom', 'appearance.customColor': 123},
        {'appearance.themeMode': 3, 'appearance.occasionThemes': 'yes'},
      ];
      for (final values in broken) {
        final s = _settings(await _container(values));
        expect(s.design, AppDesign.classic, reason: '$values');
        expect(s.color, AppColor.lavender, reason: '$values');
        expect(s.customColor, isNull, reason: '$values');
        expect(s.themeMode, ThemeMode.system, reason: '$values');
        expect(s.occasionThemes, isTrue, reason: '$values');
      }
    });

    test('un diseño desconocido no pierde el color', () async {
      final c = await _container({
        'appearance.design': 'neon',
        'appearance.accent': 'sky',
      });
      expect(_settings(c).design, AppDesign.classic);
      expect(_settings(c).color, AppColor.sky);
    });
  });

  group('color propio', () {
    test('se guarda como #RRGGBB y vuelve igual', () async {
      final c = await _container({});
      c.read(appearanceProvider.notifier).setCustomColor(0x0F6E8C);
      expect(_settings(c).color, AppColor.custom);
      final prefs = c.read(sharedPreferencesProvider);
      expect(prefs.getString('appearance.customColor'), '#0F6E8C');
      expect(prefs.getString('appearance.accent'), 'custom');
      final s = _settings(_reopen(c));
      expect(s.color, AppColor.custom);
      expect(s.customColor, 0x0F6E8C);
    });

    test('elegir otro color no lo borra', () async {
      final c = await _container({});
      final notifier = c.read(appearanceProvider.notifier)
        ..setCustomColor(0x123456)
        ..setColor(AppColor.sage);
      expect(_settings(c).customColor, 0x123456);
      notifier.setColor(AppColor.custom);
      expect(_settings(c).color, AppColor.custom);
    });

    test('sin color guardado no se puede elegir la casilla', () async {
      final c = await _container({});
      c.read(appearanceProvider.notifier).setColor(AppColor.custom);
      expect(_settings(c).color, AppColor.lavender);
    });

    test(
      'la web pinta el fondo oscuro de Víspera teñido al arrancar',
      () async {
        final c = await _container({});
        final notifier = c.read(appearanceProvider.notifier)
          ..setDesign(AppDesign.vispera);
        final prefs = c.read(sharedPreferencesProvider);
        String? launch() => prefs.getString('appearance.launchDark');
        for (final color in [AppColor.forest, AppColor.sky]) {
          notifier.setColor(color);
          final accent = _settings(c).palette as VisperaAccent;
          expect(
            launch(),
            hexOfRgb(accent.dark.bg.toARGB32() & 0xFFFFFF),
            reason: color.name,
          );
        }
        notifier.setColor(AppColor.forest);
        expect(launch(), '#101D19');
      },
    );

    test('la 1.1.1 lee lo nuevo y cae en el color de serie', () async {
      final c = await _container({});
      c.read(appearanceProvider.notifier).setCustomColor(0x0F6E8C);
      final stored = c
          .read(sharedPreferencesProvider)
          .getString('appearance.accent');
      // El lector de la 1.1.1.
      expect(AccentId.fromName(stored), AccentId.lavender);
    });
  });

  screenTest('cambiar de aspecto no toca los datos que se comparten', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    String document() => jsonEncode(
      phone.container.read(familyControllerProvider).value!.doc.toJson(),
    );
    final before = document();
    final files = {...phone.files.files.keys};

    phone.container.read(appearanceProvider.notifier)
      ..setDesign(AppDesign.vispera)
      ..setCustomColor(0x0F6E8C)
      ..setThemeMode(ThemeMode.dark);
    await settle(tester);

    expect(document(), before);
    expect(document(), isNot(contains('vispera')));
    expect(document(), isNot(contains('0F6E8C')));
    expect(phone.files.files.keys.toSet(), files);
    // Otro móvil o navegador con la misma familia sigue con lo suyo.
    final other = await _container({});
    expect(other.read(appearanceProvider).design, AppDesign.classic);
  });

  screenTest('«Borrar todo» devuelve el aspecto de fábrica', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    phone.container.read(appearanceProvider.notifier)
      ..setCustomColor(0x0F6E8C)
      ..setThemeMode(ThemeMode.dark);
    await driveAsync(
      tester,
      () => phone.container.read(eraseAllProvider).erase(),
    );
    await tester.pump();
    final prefs = phone.container.read(sharedPreferencesProvider);
    for (final key in [
      'appearance.design',
      'appearance.accent',
      'appearance.customColor',
      'appearance.themeMode',
      'appearance.launchDark',
    ]) {
      expect(prefs.get(key), isNull, reason: key);
    }
    final s = phone.container.read(appearanceProvider);
    expect(s.design, AppDesign.classic);
    expect(s.color, AppColor.lavender);
    expect(s.customColor, isNull);
  }, prefs: _oldVispera);

  screenTest('Acerca de ya no esconde nada en la versión', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    phone.container.read(routerProvider).go('/settings/about');
    await settle(tester);
    for (var i = 0; i < 10; i++) {
      await tester.tap(find.textContaining('Versión '), warnIfMissed: false);
      await tester.pump(const Duration(milliseconds: 100));
    }
    await settle(tester);
    expect(find.byType(SnackBar), findsNothing);
    expect(phone.container.read(appearanceProvider).design, AppDesign.classic);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    screenTest('Víspera está a la vista (${platform.name})', (
      tester,
      phone,
    ) async {
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      phone.container.read(routerProvider).go(AppRoutes.appearance);
      await settle(tester);
      expect(find.text('Víspera'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey<String>('design-vispera')));
      await settle(tester);
      final s = phone.container.read(appearanceProvider);
      expect(s.design, AppDesign.vispera);
      expect(s.color, AppColor.lavender, reason: 'el color no cambia');
      final t = RegalosTokens.of(tester.element(find.text('Víspera')));
      expect(t.vispera, isTrue);
    }, platform: platform);
  }
}
