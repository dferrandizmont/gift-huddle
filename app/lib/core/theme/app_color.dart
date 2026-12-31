/// El diseño y el color de la app, que se eligen por separado en Apariencia, y
/// la paleta con la que se pinta cada combinación.
library;

import 'package:flutter/material.dart';

import 'accent_palette.dart';
import 'color_correction.dart';
import 'neutral_palette.dart';
import 'vispera.dart';

/// Los dos diseños. [name] se guarda en `shared_preferences`: no renombrar.
enum AppDesign {
  classic,
  vispera;

  static AppDesign fromName(String? name) =>
      name == vispera.name ? vispera : classic;
}

/// Los ocho colores de la app, en el orden de la rejilla. [name] se guarda en
/// `shared_preferences`: no renombrar.
///
/// No es [AccentId]: aquel reparte también el color de cada persona y sigue
/// teniendo seis.
enum AppColor {
  forest(null, 0x215844),
  lavender(AccentId.lavender, 0x493A97),
  sage(AccentId.sage, 0x395E25),
  peach(AccentId.peach, 0x854416),
  sky(AccentId.sky, 0x185281),
  rose(AccentId.rose, 0x932750),
  butter(AccentId.butter, 0x605100),

  /// El color propio.
  custom(null, 0x215844);

  const AppColor(this.accentId, this.seed);

  /// La pareja del clásico, en los seis de siempre.
  final AccentId? accentId;

  /// El código del que sale el color en Víspera (salvo «Bosque», que tiene los
  /// suyos) y con el que se abre el editor.
  final int seed;

  static const AppColor defaultColor = AppColor.lavender;

  /// Lee el valor guardado; cualquier cosa desconocida cae en el de serie.
  static AppColor fromName(String? name) {
    for (final color in values) {
      if (color.name == name) return color;
    }
    return defaultColor;
  }
}

/// «Bosque» en el diseño clásico.
const AccentPalette kClassicForest = AccentPalette(
  pastel: Color(0xFFD5EBDF),
  tinta: kVisperaKey,
  swatchBorder: Color(0xFFBCD9C9),
);

/// La paleta de [color] en [design]. [custom] es el color propio guardado
/// (`0xRRGGBB`) y solo cuenta con [AppColor.custom]; sin él, el de serie.
AccentPalette appPalette(AppDesign design, AppColor color, [int? custom]) {
  final chosen = color == AppColor.custom && custom == null
      ? AppColor.defaultColor
      : color;
  if (design == AppDesign.classic) {
    return switch (chosen) {
      AppColor.forest => kClassicForest,
      AppColor.custom => _classicFrom(custom!),
      _ => chosen.accentId!.palette,
    };
  }
  return switch (chosen) {
    AppColor.forest => kVisperaAccent,
    AppColor.custom => _visperaFrom(custom!),
    _ => _visperaFrom(chosen.seed),
  };
}

/// Los últimos colores derivados: la app pide la paleta en cada fotograma
/// mientras se arrastra el selector.
final Map<int, DerivedColors> _derived = {};
final Map<int, VisperaAccent> _vispera = {};

DerivedColors _colorsOf(int rgb) {
  if (_derived.length > 64) _derived.clear();
  return _derived[rgb] ??= deriveColors(rgb);
}

Color _opaque(int rgb) => Color(0xFF000000 | rgb);

AccentPalette _classicFrom(int rgb) {
  final colors = _colorsOf(rgb);
  return AccentPalette(
    pastel: _opaque(colors.pastel),
    tinta: _opaque(colors.ink),
    swatchBorder: _opaque(colors.swatchBorder),
  );
}

VisperaAccent _visperaFrom(int rgb) {
  if (_vispera.length > 64) _vispera.clear();
  return _vispera[rgb] ??= () {
    final colors = _colorsOf(rgb);
    return VisperaAccent(
      pastel: _opaque(colors.pastel),
      tinta: _opaque(colors.ink),
      swatchBorder: _opaque(colors.swatchBorder),
      pastelDark: _opaque(colors.pastelDark),
      inkDark: _opaque(colors.inkDark),
      light: _neutrals(colors.light, kVisperaNeutralLight),
      dark: _neutrals(colors.dark, kVisperaNeutralDark, dark: true),
      onKey: kVisperaOnKey,
      onKeyDark: _opaque(colors.onInkDark),
    );
  }();
}

/// Los neutros teñidos. Los rojos de error y de borrado no se tocan: son los
/// de [base].
NeutralPalette _neutrals(
  DerivedNeutrals n,
  NeutralPalette base, {
  bool dark = false,
}) => NeutralPalette(
  bg: _opaque(n.bg),
  surface: _opaque(n.surface),
  sheet: dark ? _opaque(n.surface) : _opaque(n.bg),
  sheetEdge: dark ? _opaque(n.outline) : base.sheetEdge,
  scrim: _opaque(n.scrim).withValues(alpha: base.scrim.a),
  shadow: _opaque(n.shadow),
  danger: base.danger,
  dangerOnTint: base.dangerOnTint,
  dangerSoft: base.dangerSoft,
  dangerRow: base.dangerRow,
  text: _opaque(n.text),
  textSecondary: _opaque(n.textSecondary),
  textOnSoft: _opaque(n.textOnSoft),
  separator: _opaque(n.separator),
  outline: _opaque(n.outline),
  controlBorder: _opaque(n.controlBorder),
  track: _opaque(dark ? n.outline : n.separator),
  idea: _opaque(n.controlBorder),
  sidebar: _opaque(n.sidebar),
  field: _opaque(n.surface),
  popover: _opaque(n.popover),
);
