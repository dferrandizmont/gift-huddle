import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/prefs/shared_preferences_provider.dart';
import '../../../core/theme/accent_palette.dart';
import '../../../core/theme/vispera.dart';

/// El interruptor de «Víspera» en las apps nativas de Apple: con `true` se
/// ofrece también en iPhone y iPad. Mientras sea `false` es un tema escondido
/// de Android y de la web (Apple no admite funciones ocultas en una app; la web
/// abierta en Safari es web).
const bool kVisperaEverywhere = false;

/// Si «Víspera» se puede desbloquear y usar aquí.
bool visperaOffered({required bool web, required TargetPlatform platform}) =>
    kVisperaEverywhere || web || platform == TargetPlatform.android;

/// Solo para las pruebas, que no corren en un navegador: hacer como si sí.
@visibleForTesting
bool debugVisperaOnWeb = false;

/// Lo mismo para este aparato. Sin providers a propósito: la apariencia vive
/// en el contenedor de la instalación, que no deja leer nada de una familia.
bool get _offeredHere => visperaOffered(
  web: kIsWeb || debugVisperaOnWeb,
  platform: defaultTargetPlatform,
);

/// La apariencia guardada en este móvil o navegador. La lee también la puerta
/// de la web, que pinta el bloqueo antes de abrir ninguna familia.
AppearanceSettings readAppearance(SharedPreferences prefs) {
  final accent = prefs.getString(AppearanceNotifier.accentKey);
  final unlocked =
      _offeredHere &&
      (prefs.getBool(AppearanceNotifier.visperaUnlockedKey) ?? false);
  return AppearanceSettings(
    vispera: unlocked && accent == AppearanceNotifier.visperaName,
    visperaUnlocked: unlocked,
    accent: AccentId.fromName(accent),
    themeMode: ThemeMode.values.firstWhere(
      (m) => m.name == prefs.getString(AppearanceNotifier.themeModeKey),
      orElse: () => ThemeMode.system,
    ),
    occasionThemes: prefs.getBool(AppearanceNotifier.occasionThemesKey) ?? true,
  );
}

/// Vuelve a esconder «Víspera» al olvidar un navegador, como «Borrar todo» en
/// el móvil. El resto de la apariencia se queda como estaba.
Future<void> hideVispera(SharedPreferences prefs) async {
  await Future.wait([
    prefs.remove(AppearanceNotifier.visperaUnlockedKey),
    if (prefs.getString(AppearanceNotifier.accentKey) ==
        AppearanceNotifier.visperaName)
      prefs.remove(AppearanceNotifier.accentKey),
  ]);
}

/// Apariencia elegida en Ajustes › Apariencia.
@immutable
class AppearanceSettings {
  const AppearanceSettings({
    this.accent = AccentId.defaultAccent,
    this.themeMode = ThemeMode.system,
    this.occasionThemes = true,
    this.vispera = false,
    this.visperaUnlocked = false,
  });

  final AccentId accent;
  final ThemeMode themeMode;

  /// Si las ocasiones (Navidad, cumpleaños) usan su propio acento.
  final bool occasionThemes;

  /// Si está puesto el tema «Víspera» (en lugar de uno de los seis colores).
  final bool vispera;

  /// Si «Víspera» ya se desbloqueó en este móvil (o navegador) y sale en
  /// Apariencia.
  final bool visperaUnlocked;

  /// La pareja con la que se pinta la app.
  AccentPalette get palette => vispera ? kVisperaAccent : accent.palette;

  AppearanceSettings copyWith({
    AccentId? accent,
    ThemeMode? themeMode,
    bool? occasionThemes,
    bool? vispera,
    bool? visperaUnlocked,
  }) => AppearanceSettings(
    accent: accent ?? this.accent,
    themeMode: themeMode ?? this.themeMode,
    occasionThemes: occasionThemes ?? this.occasionThemes,
    vispera: vispera ?? this.vispera,
    visperaUnlocked: visperaUnlocked ?? this.visperaUnlocked,
  );

  @override
  bool operator ==(Object other) =>
      other is AppearanceSettings &&
      other.accent == accent &&
      other.themeMode == themeMode &&
      other.occasionThemes == occasionThemes &&
      other.vispera == vispera &&
      other.visperaUnlocked == visperaUnlocked;

  @override
  int get hashCode =>
      Object.hash(accent, themeMode, occasionThemes, vispera, visperaUnlocked);
}

/// Guarda y aplica la apariencia. Lee de `shared_preferences` al crearse (sin
/// parpadeo al arrancar) y escribe en cada cambio.
class AppearanceNotifier extends Notifier<AppearanceSettings> {
  static const accentKey = 'appearance.accent';
  static const themeModeKey = 'appearance.themeMode';
  static const occasionThemesKey = 'appearance.occasionThemes';
  static const visperaUnlockedKey = 'appearance.visperaUnlocked';

  /// Lo que se guarda en [accentKey] con «Víspera» puesto. Una versión
  /// anterior no lo conoce y cae en su color de serie.
  static const visperaName = 'vispera';

  late SharedPreferences _prefs;

  @override
  AppearanceSettings build() {
    _prefs = ref.watch(sharedPreferencesProvider);
    return readAppearance(_prefs);
  }

  void setAccent(AccentId accent) {
    state = state.copyWith(accent: accent, vispera: false);
    unawaited(_prefs.setString(accentKey, accent.name));
  }

  /// Pone «Víspera». Sin desbloquear no hace nada.
  void setVispera() {
    if (!state.visperaUnlocked) return;
    state = state.copyWith(vispera: true, accent: AccentId.defaultAccent);
    unawaited(_prefs.setString(accentKey, visperaName));
  }

  /// Desbloquea «Víspera» y lo pone. Devuelve si ha cambiado algo: donde no se
  /// ofrece, o ya desbloqueado, no.
  bool unlockVispera() {
    if (state.visperaUnlocked || !_offeredHere) return false;
    state = state.copyWith(visperaUnlocked: true);
    unawaited(_prefs.setBool(visperaUnlockedKey, true));
    setVispera();
    return true;
  }

  void setThemeMode(ThemeMode mode) {
    state = state.copyWith(themeMode: mode);
    unawaited(_prefs.setString(themeModeKey, mode.name));
  }

  void setOccasionThemes({required bool enabled}) {
    state = state.copyWith(occasionThemes: enabled);
    unawaited(_prefs.setBool(occasionThemesKey, enabled));
  }
}

final appearanceProvider =
    NotifierProvider<AppearanceNotifier, AppearanceSettings>(
      AppearanceNotifier.new,
    );
