/// La corrección de contraste del color propio y los juegos de color que salen
/// de un solo código. **Dart puro, sin Flutter**: se prueba con
/// `flutter test test/theme/color_correction_test.dart`.
///
/// Los colores van como `0xRRGGBB`. La regla es siempre la misma: se conserva
/// el matiz elegido y solo se mueve la luz (en OKLCH) hasta que texto y botones
/// llegan a 4,5:1. Si la pantalla no puede dar ese color con esa luz, baja la
/// saturación, nunca cambia el matiz.
library;

import 'dart:math' as math;

/// El contraste mínimo de texto y botones (WCAG AA).
const double kMinTextContrast = 4.5;

const int _white = 0xFFFFFF;

/// Los fondos fijos sobre los que se escribe en el tinte del color: el pastel
/// cálido y el frío de Víspera y la superficie suave del clásico.
const List<int> _lightGrounds = [_white, 0xF8E1CD, 0xE2E8FA, 0xF5F5F8];
const List<int> _darkGrounds = [0x473528, 0x2A354E];

/// Los avisos en rojo se escriben sobre el pastel y no cambian con el color
/// elegido, así que es el pastel el que tiene que dejarlos leer.
const List<int> _onPastelTexts = [0xB3261E, 0xA8231B, 0x3F3F46];

double _linear(int channel) {
  final c = channel / 255;
  return c <= 0.04045
      ? c / 12.92
      : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
}

double _gamma(double c) => c <= 0.0031308
    ? 12.92 * c
    : 1.055 * math.pow(c, 1 / 2.4).toDouble() - 0.055;

/// La luminancia relativa de [rgb] (WCAG).
double relativeLuminance(int rgb) =>
    0.2126 * _linear((rgb >> 16) & 0xFF) +
    0.7152 * _linear((rgb >> 8) & 0xFF) +
    0.0722 * _linear(rgb & 0xFF);

/// El contraste WCAG entre dos colores, de 1 a 21.
double contrastRatio(int a, int b) {
  final la = relativeLuminance(a);
  final lb = relativeLuminance(b);
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

/// Luz, saturación y matiz (grados) de OKLCH.
typedef Oklch = ({double l, double c, double h});

double _cbrt(double x) => math.pow(x, 1 / 3).toDouble();

/// [rgb] en OKLCH.
Oklch oklchOf(int rgb) {
  final r = _linear((rgb >> 16) & 0xFF);
  final g = _linear((rgb >> 8) & 0xFF);
  final b = _linear(rgb & 0xFF);
  final l = _cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b);
  final m = _cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b);
  final s = _cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b);
  final lightness = 0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s;
  final a = 1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s;
  final bb = 0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s;
  return (
    l: lightness,
    c: math.sqrt(a * a + bb * bb),
    h: (math.atan2(bb, a) * 180 / math.pi + 360) % 360,
  );
}

List<double> _linearOfOklch(double l, double c, double h) {
  final a = c * math.cos(h * math.pi / 180);
  final b = c * math.sin(h * math.pi / 180);
  final x = l + 0.3963377774 * a + 0.2158037573 * b;
  final y = l - 0.1055613458 * a - 0.0638541728 * b;
  final z = l - 0.0894841775 * a - 1.291485548 * b;
  final ll = x * x * x;
  final mm = y * y * y;
  final ss = z * z * z;
  return [
    4.0767416621 * ll - 3.3077115913 * mm + 0.2309699292 * ss,
    -1.2684380046 * ll + 2.6097574011 * mm - 0.3413193965 * ss,
    -0.0041960863 * ll - 0.7034186147 * mm + 1.707614701 * ss,
  ];
}

/// El color de pantalla de un OKLCH. Fuera de lo que la pantalla puede dar se
/// baja la saturación hasta que entra: ni la luz ni el matiz se tocan.
int rgbOfOklch(double l, double c, double h) {
  bool fits(List<double> v) => v.every((x) => x >= -1e-4 && x <= 1.0001);
  var value = _linearOfOklch(l, c, h);
  if (!fits(value)) {
    var low = 0.0;
    var high = c;
    for (var i = 0; i < 18; i++) {
      final middle = (low + high) / 2;
      if (fits(_linearOfOklch(l, middle, h))) {
        low = middle;
      } else {
        high = middle;
      }
    }
    value = _linearOfOklch(l, low, h);
  }
  var rgb = 0;
  for (final channel in value) {
    final v = (_gamma(channel.clamp(0.0, 1.0)) * 255).round().clamp(0, 255);
    rgb = (rgb << 8) | v;
  }
  return rgb;
}

/// `#RRGGBB`, en mayúsculas.
String hexOfRgb(int rgb) =>
    '#${(rgb & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

final RegExp _hexPattern = RegExp(r'^#?([0-9a-fA-F]{3}|[0-9a-fA-F]{6})$');

/// Lo escrito en el campo Hex: tres o seis cifras, con o sin `#` y con o sin
/// espacios alrededor. `null` si no es un color.
int? parseHexColor(String text) {
  final match = _hexPattern.firstMatch(text.trim());
  if (match == null) return null;
  var digits = match.group(1)!;
  if (digits.length == 3) {
    digits = [for (final d in digits.split('')) '$d$d'].join();
  }
  return int.parse(digits, radix: 16);
}

/// Matiz (0 a 360), saturación y brillo (0 a 1).
typedef Hsv = ({double h, double s, double v});

/// [rgb] en matiz, saturación y brillo.
Hsv hsvOfRgb(int rgb) {
  final r = ((rgb >> 16) & 0xFF) / 255;
  final g = ((rgb >> 8) & 0xFF) / 255;
  final b = (rgb & 0xFF) / 255;
  final high = math.max(r, math.max(g, b));
  final low = math.min(r, math.min(g, b));
  final d = high - low;
  var h = 0.0;
  if (d > 0) {
    if (high == r) {
      h = ((g - b) / d) % 6;
    } else if (high == g) {
      h = (b - r) / d + 2;
    } else {
      h = (r - g) / d + 4;
    }
    h = (h * 60 + 360) % 360;
  }
  return (h: h, s: high == 0 ? 0 : d / high, v: high);
}

/// El color de un matiz, una saturación y un brillo.
int rgbOfHsv(double h, double s, double v) {
  int channel(int n) {
    final k = (n + h / 60) % 6;
    final x = v - v * s * math.max(0, math.min(k, math.min(4 - k, 1)));
    return (x * 255).round().clamp(0, 255);
  }

  return (channel(5) << 16) | (channel(3) << 8) | channel(1);
}

/// Los neutros teñidos de Víspera para un color, en un brillo.
class DerivedNeutrals {
  const DerivedNeutrals({
    required this.bg,
    required this.surface,
    required this.popover,
    required this.sidebar,
    required this.text,
    required this.textSecondary,
    required this.textOnSoft,
    required this.separator,
    required this.outline,
    required this.controlBorder,
    required this.scrim,
    required this.shadow,
  });

  final int bg;
  final int surface;
  final int popover;
  final int sidebar;
  final int text;
  final int textSecondary;
  final int textOnSoft;
  final int separator;
  final int outline;
  final int controlBorder;

  /// Sin su transparencia.
  final int scrim;
  final int shadow;
}

/// Todo lo que sale de un color.
class DerivedColors {
  const DerivedColors({
    required this.pastel,
    required this.ink,
    required this.swatchBorder,
    required this.pastelDark,
    required this.inkDark,
    required this.onInkDark,
    required this.light,
    required this.dark,
  });

  /// El relleno suave en claro. Si el color ya es muy claro, es él mismo.
  final int pastel;

  /// El color como texto, trazo y botón lleno en claro: el elegido o, si no se
  /// leería, el mismo matiz más oscuro.
  final int ink;

  /// El borde de la muestra en claro.
  final int swatchBorder;

  /// El relleno suave en oscuro.
  final int pastelDark;

  /// El color como texto, trazo y botón lleno en oscuro.
  final int inkDark;

  /// El texto sobre [inkDark].
  final int onInkDark;

  final DerivedNeutrals light;
  final DerivedNeutrals dark;
}

/// Los juegos claro y oscuro de [rgb], con 4,5:1 garantizado.
DerivedColors deriveColors(int rgb) {
  final (:l, :c, :h) = oklchOf(rgb);
  int at(double lightness, double chroma) => rgbOfOklch(lightness, chroma, h);

  // Claro. El pastel no pasa de 0,94 de luz (un blanco se perdería sobre el
  // fondo) ni baja de 0,90 (encima van textos).
  var pastelL = l > 0.86 ? l.clamp(0.90, 0.94) : 0.925;
  final pastelC = l > 0.86 ? math.min(c, 0.1) : math.min(c * 0.4, 0.04);
  var pastel = at(pastelL, pastelC);
  while (pastelL < 0.95 &&
      _onPastelTexts.any((t) => contrastRatio(t, pastel) < kMinTextContrast)) {
    pastelL += 0.005;
    pastel = at(pastelL, pastelC);
  }

  var inkL = l;
  var ink = rgb;
  bool readsOnLight(int color) =>
      contrastRatio(color, pastel) >= kMinTextContrast &&
      _lightGrounds.every((g) => contrastRatio(color, g) >= kMinTextContrast);
  while (!readsOnLight(ink) && inkL > 0.04) {
    inkL -= 0.01;
    ink = at(inkL, c);
  }

  // Oscuro. El color se aclara hasta leerse; la saturación se frena para que
  // no deslumbre.
  final pastelDark = at(0.335, math.min(c * 0.45, 0.05));
  final onInkDark = at(0.26, math.min(c, 0.06));
  var inkDarkL = math.max(l, 0.8);
  var inkDark = at(inkDarkL, math.min(c, 0.12));
  bool readsOnDark(int color) =>
      contrastRatio(color, pastelDark) >= kMinTextContrast &&
      contrastRatio(color, onInkDark) >= kMinTextContrast &&
      _darkGrounds.every((g) => contrastRatio(color, g) >= kMinTextContrast);
  while (!readsOnDark(inkDark) && inkDarkL < 0.99) {
    inkDarkL += 0.01;
    inkDark = at(inkDarkL, math.min(c, 0.12));
  }

  return DerivedColors(
    pastel: pastel,
    ink: ink,
    swatchBorder: at(0.86, math.min(c * 0.5, 0.055)),
    pastelDark: pastelDark,
    inkDark: inkDark,
    onInkDark: onInkDark,
    light: DerivedNeutrals(
      bg: _white,
      surface: at(0.975, math.min(c * 0.05, 0.005)),
      popover: _white,
      sidebar: at(0.975, math.min(c * 0.05, 0.005)),
      text: at(0.28, math.min(c * 0.3, 0.03)),
      textSecondary: at(0.47, math.min(c * 0.25, 0.025)),
      textOnSoft: at(0.375, math.min(c * 0.28, 0.028)),
      separator: at(0.89, math.min(c * 0.12, 0.013)),
      outline: at(0.845, math.min(c * 0.15, 0.018)),
      controlBorder: at(0.60, math.min(c * 0.2, 0.02)),
      scrim: at(0.21, math.min(c * 0.2, 0.02)),
      shadow: at(0.25, math.min(c * 0.3, 0.03)),
    ),
    dark: DerivedNeutrals(
      bg: at(0.21, math.min(c * 0.2, 0.02)),
      surface: at(0.27, math.min(c * 0.22, 0.022)),
      popover: at(0.31, math.min(c * 0.24, 0.026)),
      sidebar: at(0.245, math.min(c * 0.2, 0.021)),
      text: at(0.97, math.min(c * 0.1, 0.012)),
      textSecondary: at(0.83, math.min(c * 0.2, 0.025)),
      textOnSoft: at(0.92, math.min(c * 0.15, 0.018)),
      separator: at(0.36, math.min(c * 0.22, 0.026)),
      outline: at(0.43, math.min(c * 0.25, 0.03)),
      controlBorder: at(0.65, math.min(c * 0.25, 0.03)),
      scrim: 0x000000,
      shadow: 0x000000,
    ),
  );
}
