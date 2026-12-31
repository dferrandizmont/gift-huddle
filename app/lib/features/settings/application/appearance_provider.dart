import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/prefs/shared_preferences_provider.dart';
import '../../../core/theme/accent_palette.dart';
import '../../../core/theme/app_color.dart';
import '../../../core/theme/color_correction.dart';
import '../../../core/theme/vispera.dart';

/// Lo que las versiones hasta la 1.1.1 guardaban en el color con «Víspera»
/// puesto, cuando era un color más. Hoy es el diseño Víspera en «Bosque».
const String _legacyVispera = 'vispera';

/// La apariencia guardada en este móvil o navegador. La lee también la puerta
/// de la web, que pinta el bloqueo antes de abrir ninguna familia.
///
/// Cualquier valor que no se entienda (de otro tipo, o un nombre que no
/// existe) cae en el de serie.
AppearanceSettings readAppearance(SharedPreferences prefs) {
  String? text(String key) {
    final value = prefs.get(key);
    return value is String ? value : null;
  }

  final stored = text(AppearanceNotifier.accentKey);
  final legacy = stored == _legacyVispera;
  final custom = parseHexColor(text(AppearanceNotifier.customColorKey) ?? '');
  var color = legacy ? AppColor.forest : AppColor.fromName(stored);
  if (color == AppColor.custom && custom == null) color = AppColor.defaultColor;
  final occasionThemes = prefs.get(AppearanceNotifier.occasionThemesKey);
  return AppearanceSettings(
    design: legacy
        ? AppDesign.vispera
        : AppDesign.fromName(text(AppearanceNotifier.designKey)),
    color: color,
    customColor: custom,
    themeMode: ThemeMode.values.firstWhere(
      (m) => m.name == text(AppearanceNotifier.themeModeKey),
      orElse: () => ThemeMode.system,
    ),
    occasionThemes: occasionThemes is bool ? occasionThemes : true,
  );
}

/// Apariencia elegida en Ajustes › Apariencia. Es de cada móvil o navegador:
/// no viaja con la familia.
@immutable
class AppearanceSettings {
  const AppearanceSettings({
    this.design = AppDesign.classic,
    this.color = AppColor.defaultColor,
    this.customColor,
    this.themeMode = ThemeMode.system,
    this.occasionThemes = true,
  });

  final AppDesign design;
  final AppColor color;

  /// El color propio guardado (`0xRRGGBB`), esté elegido o no.
  final int? customColor;

  final ThemeMode themeMode;

  /// Si las ocasiones (Navidad, cumpleaños) usan su propio acento.
  final bool occasionThemes;

  bool get vispera => design == AppDesign.vispera;

  /// La pareja con la que se pinta la app.
  AccentPalette get palette => appPalette(design, color, customColor);

  AppearanceSettings copyWith({
    AppDesign? design,
    AppColor? color,
    int? customColor,
    ThemeMode? themeMode,
    bool? occasionThemes,
  }) => AppearanceSettings(
    design: design ?? this.design,
    color: color ?? this.color,
    customColor: customColor ?? this.customColor,
    themeMode: themeMode ?? this.themeMode,
    occasionThemes: occasionThemes ?? this.occasionThemes,
  );

  @override
  bool operator ==(Object other) =>
      other is AppearanceSettings &&
      other.design == design &&
      other.color == color &&
      other.customColor == customColor &&
      other.themeMode == themeMode &&
      other.occasionThemes == occasionThemes;

  @override
  int get hashCode =>
      Object.hash(design, color, customColor, themeMode, occasionThemes);
}

/// Guarda y aplica la apariencia. Lee de `shared_preferences` al crearse (sin
/// parpadeo al arrancar) y escribe en cada cambio.
class AppearanceNotifier extends Notifier<AppearanceSettings> {
  static const designKey = 'appearance.design';
  static const accentKey = 'appearance.accent';
  static const customColorKey = 'appearance.customColor';
  static const themeModeKey = 'appearance.themeMode';
  static const occasionThemesKey = 'appearance.occasionThemes';

  /// El fondo oscuro de Víspera con el color puesto. Lo lee
  /// `web/flutter_bootstrap.js` para pintar la página mientras carga.
  static const launchDarkKey = 'appearance.launchDark';

  late SharedPreferences _prefs;

  @override
  AppearanceSettings build() {
    _prefs = ref.watch(sharedPreferencesProvider);
    return readAppearance(_prefs);
  }

  void setDesign(AppDesign design) {
    state = state.copyWith(design: design);
    _saveLook();
  }

  /// Elige una de las ocho casillas. El color propio sin guardar no se puede
  /// elegir: se pone con [setCustomColor].
  void setColor(AppColor color) {
    if (color == AppColor.custom && state.customColor == null) return;
    state = state.copyWith(color: color);
    _saveLook();
  }

  /// Guarda [rgb] como color propio y lo elige.
  void setCustomColor(int rgb) {
    state = state.copyWith(customColor: rgb, color: AppColor.custom);
    unawaited(_prefs.setString(customColorKey, hexOfRgb(rgb)));
    _saveLook();
  }

  /// El diseño y el color se escriben siempre juntos: quien venía de Víspera
  /// como color solo tiene la clave del color, y cambiarlo no le puede quitar
  /// el diseño.
  void _saveLook() {
    unawaited(_prefs.setString(designKey, state.design.name));
    unawaited(_prefs.setString(accentKey, state.color.name));
    if (state.palette case final VisperaAccent accent) {
      unawaited(
        _prefs.setString(
          launchDarkKey,
          hexOfRgb(accent.dark.bg.toARGB32() & 0xFFFFFF),
        ),
      );
    }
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
