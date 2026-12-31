import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/prefs/shared_preferences_provider.dart';
import 'package:regalos/core/theme/theme.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/settings/application/appearance_provider.dart';
import 'package:regalos/features/settings/application/erase_all.dart';

import '../helpers/pump_app.dart';
import '../helpers/memory_stores.dart' show FakePhone;
import '../helpers/screens.dart';

// El desbloqueo de «Víspera»: siete toques en la versión, en Android y en la
// web (no en la app de Apple); se guarda en ese móvil o navegador, no viaja con
// la familia y una versión anterior de la app no falla al leerlo.

const String _notice = 'Tema Víspera activado. Puedes cambiarlo en Apariencia.';

const Map<String, Object> _unlocked = {
  'appearance.visperaUnlocked': true,
  'appearance.accent': 'vispera',
};

Finder get _version => find.textContaining('Versión ');

Future<void> _openAbout(WidgetTester tester, FakePhone phone) async {
  await seedSample(tester, phone);
  await pumpRegalos(tester, phone);
  phone.container.read(routerProvider).go('/settings/about');
  await settle(tester);
}

Future<void> _tap(WidgetTester tester, int times) async {
  for (var i = 0; i < times; i++) {
    await tester.tap(_version, warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 300));
  }
}

AppearanceSettings _settings(FakePhone phone) =>
    phone.container.read(appearanceProvider);

Future<ProviderContainer> _container(Map<String, Object> values) async {
  final prefs = await mockPrefs(values);
  final c = ProviderContainer(
    overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
  );
  addTearDown(c.dispose);
  return c;
}

void main() {
  test('se ofrece en Android y en la web, no en la app de Apple', () {
    for (final platform in TargetPlatform.values) {
      expect(
        visperaOffered(web: false, platform: platform),
        platform == TargetPlatform.android,
        reason: platform.name,
      );
      expect(visperaOffered(web: true, platform: platform), isTrue);
    }
  });

  test(
    'olvidar el navegador lo vuelve a esconder y respeta lo demás',
    () async {
      final prefs = await mockPrefs({
        ..._unlocked,
        'appearance.themeMode': 'dark',
      });
      await hideVispera(prefs);
      expect(prefs.getBool('appearance.visperaUnlocked'), isNull);
      expect(prefs.getString('appearance.accent'), isNull);
      expect(prefs.getString('appearance.themeMode'), 'dark');

      // Con otro color puesto, el color se queda.
      await prefs.setString('appearance.accent', 'sage');
      await prefs.setBool('appearance.visperaUnlocked', true);
      await hideVispera(prefs);
      expect(prefs.getBool('appearance.visperaUnlocked'), isNull);
      expect(prefs.getString('appearance.accent'), 'sage');
    },
  );

  test('fuera de Android no se activa ni con la preferencia escrita', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final c = await _container(_unlocked);
    expect(c.read(appearanceProvider).vispera, isFalse);
    expect(c.read(appearanceProvider).visperaUnlocked, isFalse);
    expect(c.read(appearanceProvider.notifier).unlockVispera(), isFalse);
    expect(c.read(appearanceProvider).palette, AccentId.lavender.palette);
  });

  test('se guarda, se cambia por otro color y se vuelve', () async {
    final c = await _container({});
    final notifier = c.read(appearanceProvider.notifier);
    notifier.setVispera();
    expect(c.read(appearanceProvider).vispera, isFalse, reason: 'cerrado');

    expect(notifier.unlockVispera(), isTrue);
    expect(c.read(appearanceProvider).vispera, isTrue);
    expect(c.read(appearanceProvider).palette, kVisperaAccent);
    expect(notifier.unlockVispera(), isFalse, reason: 'ya estaba');

    notifier.setAccent(AccentId.peach);
    expect(c.read(appearanceProvider).vispera, isFalse);
    expect(c.read(appearanceProvider).visperaUnlocked, isTrue);
    expect(c.read(appearanceProvider).palette, AccentId.peach.palette);

    notifier.setVispera();
    final prefs = c.read(sharedPreferencesProvider);
    final reopened = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(reopened.dispose);
    expect(reopened.read(appearanceProvider).vispera, isTrue);
  });

  test('la 1.1.0 lee la preferencia y cae en el color de serie', () async {
    final c = await _container({});
    c.read(appearanceProvider.notifier).unlockVispera();
    final stored = c
        .read(sharedPreferencesProvider)
        .getString('appearance.accent');
    expect(stored, 'vispera');
    // El lector de la 1.1.0 (`appearance_provider.dart`, etiqueta v1.1.0).
    expect(AccentId.fromName(stored), AccentId.lavender);
  });

  screenTest('seis toques no hacen nada y el séptimo lo activa', (
    tester,
    phone,
  ) async {
    await _openAbout(tester, phone);
    await _tap(tester, 6);
    expect(_settings(phone).visperaUnlocked, isFalse);
    expect(find.text(_notice), findsNothing);

    await _tap(tester, 1);
    expect(_settings(phone).vispera, isTrue);
    expect(find.text(_notice), findsOneWidget);
    await settle(tester);
    final t = RegalosTokens.of(tester.element(_version));
    expect(t.vispera, isTrue);
  });

  screenTest('con una pausa de más de dos segundos se vuelve a empezar', (
    tester,
    phone,
  ) async {
    await _openAbout(tester, phone);
    await _tap(tester, 4);
    await tester.pump(const Duration(seconds: 3));
    await _tap(tester, 4);
    expect(_settings(phone).visperaUnlocked, isFalse);
    await _tap(tester, 3);
    expect(_settings(phone).vispera, isTrue);
  });

  screenTest('otros siete toques no lo esconden ni vuelven a ponerlo', (
    tester,
    phone,
  ) async {
    await _openAbout(tester, phone);
    await _tap(tester, 7);
    phone.container.read(appearanceProvider.notifier).setAccent(AccentId.sage);
    await settle(tester);
    await _tap(tester, 7);
    expect(_settings(phone).visperaUnlocked, isTrue);
    expect(_settings(phone).vispera, isFalse);
    expect(_settings(phone).accent, AccentId.sage);
  });

  screenTest('en iPhone no se puede activar', (tester, phone) async {
    await _openAbout(tester, phone);
    await _tap(tester, 12);
    expect(_settings(phone).visperaUnlocked, isFalse);
    expect(find.byKey(const ValueKey<String>('about-version')), findsNothing);
    expect(find.text(_notice), findsNothing);
  }, platform: TargetPlatform.iOS);

  screenTest('Apariencia no lo enseña hasta desbloquearlo', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    phone.container.read(routerProvider).go(AppRoutes.appearance);
    await settle(tester);
    expect(find.text('Víspera'), findsNothing);

    phone.container.read(appearanceProvider.notifier).unlockVispera();
    await settle(tester);
    expect(
      find.byKey(const ValueKey<String>('vispera-option')),
      findsOneWidget,
    );

    await tester.tap(find.bySemanticsLabel('Salvia'));
    await settle(tester);
    expect(_settings(phone).vispera, isFalse);
    await tester.tap(find.byKey(const ValueKey<String>('vispera-option')));
    await settle(tester);
    expect(_settings(phone).vispera, isTrue);
  });

  screenTest('activarlo no toca los datos que se comparten', (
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

    final notifier = phone.container.read(appearanceProvider.notifier);
    expect(notifier.unlockVispera(), isTrue);
    notifier.setThemeMode(ThemeMode.dark);
    await settle(tester);

    expect(document(), before);
    expect(document(), isNot(contains('vispera')));
    expect(phone.files.files.keys.toSet(), files);
    // Otro móvil o navegador con la misma familia sigue con lo suyo.
    final other = await _container({});
    expect(other.read(appearanceProvider).visperaUnlocked, isFalse);
  });

  screenTest('«Borrar todo» quita el desbloqueo y la elección', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    expect(_settings(phone).vispera, isTrue);
    await driveAsync(
      tester,
      () => phone.container.read(eraseAllProvider).erase(),
    );
    await tester.pump();
    final prefs = phone.container.read(sharedPreferencesProvider);
    expect(prefs.getString('appearance.accent'), isNull);
    expect(prefs.getBool('appearance.visperaUnlocked'), isNull);
    expect(_settings(phone).visperaUnlocked, isFalse);
  }, prefs: _unlocked);
}
