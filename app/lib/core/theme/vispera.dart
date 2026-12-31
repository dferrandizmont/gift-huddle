/// El diseño «Víspera»: el color elegido sobre blanco (o casi negro), con los
/// fondos un poco teñidos de él y dos pasteles fijos, el cálido y el frío.
/// Aquí van sus colores de «Bosque», el verde con el que nació; los de los
/// demás colores salen de `color_correction.dart`. `RegalosTokens.resolve`
/// los reconoce por ser un [VisperaAccent] y cambia con ellos toda la app.
library;

import 'package:flutter/material.dart';

import 'accent_palette.dart';
import 'neutral_palette.dart';

/// Una pareja de Víspera. A diferencia de las seis de Ajustes, su oscuro no se
/// calcula velando el pastel: cada color está dado.
class VisperaPair extends AccentPalette {
  const VisperaPair({
    required super.pastel,
    required super.tinta,
    required super.swatchBorder,
    required this.pastelDark,
    required this.inkDark,
  });

  final Color pastelDark;
  final Color inkDark;

  @override
  Color get pastelD => pastelDark;
  @override
  Color get tintD => pastelDark;
  @override
  Color get tintaD => inkDark;
  @override
  Color get onFill => inkDark;
  @override
  Color get borderD => kVisperaLineDark;
  @override
  Color get selectionD => pastelDark;
  @override
  Color get selection => pastel;
}

/// El acento de la app con el diseño «Víspera»: la pareja del color elegido y
/// todo lo que se tiñe con él.
class VisperaAccent extends VisperaPair {
  const VisperaAccent({
    required super.pastel,
    required super.tinta,
    required super.swatchBorder,
    required super.pastelDark,
    required super.inkDark,
    required this.light,
    required this.dark,
    required this.onKey,
    required this.onKeyDark,
  });

  /// Los neutros teñidos.
  final NeutralPalette light;
  final NeutralPalette dark;

  /// El texto sobre el botón lleno.
  final Color onKey;
  final Color onKeyDark;

  NeutralPalette neutralOf(bool isDark) => isDark ? dark : light;

  /// El relleno del botón principal.
  Color keyOf(bool isDark) => isDark ? inkDark : tinta;
  Color onKeyOf(bool isDark) => isDark ? onKeyDark : onKey;

  @override
  Color get borderD => dark.outline;

  /// Las personas alternan tres pasteles: el del color elegido, el cálido y el
  /// frío.
  List<VisperaPair> get people => [
    VisperaPair(
      pastel: pastel,
      tinta: light.text,
      swatchBorder: swatchBorder,
      pastelDark: pastelDark,
      inkDark: dark.text,
    ),
    kVisperaWarm,
    kVisperaCool,
  ];
}

const Color kVisperaText = Color(0xFF192D26);
const Color kVisperaTextDark = Color(0xFFEFF9F4);
const Color kVisperaKey = Color(0xFF215844);
const Color kVisperaKeyDark = Color(0xFFA1DFC0);

/// Texto sobre el botón lleno (el acento): blanco en claro y, en oscuro, un
/// verde casi negro sobre el verde claro.
const Color kVisperaOnKey = Color(0xFFFFFFFF);
const Color kVisperaOnKeyDark = Color(0xFF123326);

const Color kVisperaLine = Color(0xFFD3DFD8);
const Color kVisperaLineDark = Color(0xFF41584D);

/// Víspera en «Bosque», su verde.
const VisperaAccent kVisperaAccent = VisperaAccent(
  pastel: Color(0xFFD5EBDF),
  tinta: kVisperaKey,
  swatchBorder: Color(0xFFBCD9C9),
  pastelDark: Color(0xFF213F33),
  inkDark: kVisperaKeyDark,
  light: kVisperaNeutralLight,
  dark: kVisperaNeutralDark,
  onKey: kVisperaOnKey,
  onKeyDark: kVisperaOnKeyDark,
);

/// El color de una ocasión en Víspera: su pastel y su tinta, en la misma
/// familia sobria, y el relleno de su dibujo.
class VisperaTone extends VisperaPair {
  const VisperaTone({
    required super.pastel,
    required super.tinta,
    required super.swatchBorder,
    required super.pastelDark,
    required super.inkDark,
    this.fill,
    this.fillDark,
    this.dot,
    this.dotDark,
  });

  /// El relleno de acento del dibujo; sin él, un escalón del propio tono.
  final Color? fill;
  final Color? fillDark;

  /// El punto que la distingue en Reparto, donde dos tintas oscuras se
  /// confunden; sin él, la tinta.
  final Color? dot;
  final Color? dotDark;

  Color artFillOf(bool dark) =>
      (dark ? fillDark : fill) ??
      Color.lerp(surfaceOf(dark), inkOf(dark), 0.22)!;

  @override
  Color get borderD => Color.lerp(pastelDark, inkDark, 0.25)!;
}

/// Cada ocasión con su color, por `OccasionTheme.id`; las «Otra», con el que
/// eligió quien la creó (`custom-<color>`). El cumpleaños parte del coral de
/// siempre y el Tió va en un verde musgo, para no confundirlo con el de base.
const Map<String, VisperaTone> kVisperaTones = {
  'christmas': VisperaTone(
    pastel: Color(0xFFF7CFCB),
    tinta: Color(0xFF8C1D18),
    swatchBorder: Color(0xFFEBB3AD),
    pastelDark: Color(0xFF4E2220),
    inkDark: Color(0xFFFFB4AC),
    fill: Color(0xFFF4D999),
    fillDark: Color(0xFF7A5C22),
    dot: Color(0xFFC4302B),
    dotDark: Color(0xFFFF6F66),
  ),
  'tio': VisperaTone(
    pastel: Color(0xFFDFE7BC),
    tinta: Color(0xFF3F5210),
    swatchBorder: Color(0xFFC6D296),
    pastelDark: Color(0xFF2F3915),
    inkDark: Color(0xFFC3D880),
    fill: Color(0xFFEFB4A6),
    fillDark: Color(0xFF8A352B),
    dot: Color(0xFF3E8A22),
    dotDark: Color(0xFF9BD84E),
  ),
  'kings': VisperaTone(
    pastel: Color(0xFFF9E9A9),
    tinta: Color(0xFF654F00),
    swatchBorder: Color(0xFFE6D175),
    pastelDark: Color(0xFF433A0D),
    inkDark: Color(0xFFEDD35E),
    fill: Color(0xFFF6C58F),
    fillDark: Color(0xFF7A4E1E),
    dot: Color(0xFFA87B00),
    dotDark: Color(0xFFF5CC2E),
  ),
  'birthday': VisperaTone(
    pastel: Color(0xFFFFDFCF),
    tinta: Color(0xFF97391C),
    swatchBorder: Color(0xFFF2C2AC),
    pastelDark: Color(0xFF4C2D1F),
    inkDark: Color(0xFFFFB797),
    fill: Color(0xFFF8E29C),
    fillDark: Color(0xFF786018),
    dot: Color(0xFFD9650F),
    dotDark: Color(0xFFFFA24D),
  ),
  'chineseNewYear': VisperaTone(
    pastel: Color(0xFFFCD9A6),
    tinta: Color(0xFF7A3C00),
    swatchBorder: Color(0xFFEDC184),
    pastelDark: Color(0xFF4F320A),
    inkDark: Color(0xFFFFC066),
    fill: Color(0xFFF3A99B),
    fillDark: Color(0xFF8C2E22),
  ),
  'wedding': VisperaTone(
    pastel: Color(0xFFEEE9DA),
    tinta: Color(0xFF625433),
    swatchBorder: Color(0xFFD9D0B5),
    pastelDark: Color(0xFF38342A),
    inkDark: Color(0xFFDDD0A9),
  ),
  'anniversary': VisperaTone(
    pastel: Color(0xFFE9DCF5),
    tinta: Color(0xFF622F89),
    swatchBorder: Color(0xFFD4BDE9),
    pastelDark: Color(0xFF382A4A),
    inkDark: Color(0xFFD9B9F6),
  ),
  'santJordi': VisperaTone(
    pastel: Color(0xFFF8D5DE),
    tinta: Color(0xFF981A47),
    swatchBorder: Color(0xFFEBB5C3),
    pastelDark: Color(0xFF4A202F),
    inkDark: Color(0xFFFFA8BF),
  ),
  'valentine': VisperaTone(
    pastel: Color(0xFFFAD7EC),
    tinta: Color(0xFF8D1769),
    swatchBorder: Color(0xFFEDB7D9),
    pastelDark: Color(0xFF4B2240),
    inkDark: Color(0xFFFFABDD),
  ),
  'baptism': VisperaTone(
    pastel: Color(0xFFD2E9FA),
    tinta: Color(0xFF125581),
    swatchBorder: Color(0xFFAFD2EF),
    pastelDark: Color(0xFF17384F),
    inkDark: Color(0xFF98CCF6),
  ),
  'communion': VisperaTone(
    pastel: Color(0xFFCAEBEE),
    tinta: Color(0xFF085761),
    swatchBorder: Color(0xFFA7D8DD),
    pastelDark: Color(0xFF123A40),
    inkDark: Color(0xFF86D5DF),
  ),
  'graduation': VisperaTone(
    pastel: Color(0xFFDDE0F8),
    tinta: Color(0xFF303C92),
    swatchBorder: Color(0xFFC0C6EF),
    pastelDark: Color(0xFF282E55),
    inkDark: Color(0xFFBAC2FF),
  ),
  'custom-lavender': VisperaTone(
    pastel: Color(0xFFE6DFF8),
    tinta: Color(0xFF493A97),
    swatchBorder: Color(0xFFCFC4F0),
    pastelDark: Color(0xFF302B4E),
    inkDark: Color(0xFFC8BEFF),
  ),
  'custom-sage': VisperaTone(
    pastel: Color(0xFFDCEACF),
    tinta: Color(0xFF395E25),
    swatchBorder: Color(0xFFC0D8AE),
    pastelDark: Color(0xFF29391F),
    inkDark: Color(0xFFAED292),
  ),
  'custom-peach': VisperaTone(
    pastel: Color(0xFFFCE0CA),
    tinta: Color(0xFF854416),
    swatchBorder: Color(0xFFEFC6A4),
    pastelDark: Color(0xFF49311F),
    inkDark: Color(0xFFFFBB8A),
  ),
  'custom-sky': VisperaTone(
    pastel: Color(0xFFD6E8F8),
    tinta: Color(0xFF185281),
    swatchBorder: Color(0xFFB6D3EE),
    pastelDark: Color(0xFF1D364D),
    inkDark: Color(0xFF9FCAF2),
  ),
  'custom-rose': VisperaTone(
    pastel: Color(0xFFF9D9E2),
    tinta: Color(0xFF932750),
    swatchBorder: Color(0xFFEDB9C8),
    pastelDark: Color(0xFF492634),
    inkDark: Color(0xFFFFAEC6),
  ),
  'custom-butter': VisperaTone(
    pastel: Color(0xFFF6ECBA),
    tinta: Color(0xFF605100),
    swatchBorder: Color(0xFFE4D488),
    pastelDark: Color(0xFF3E3913),
    inkDark: Color(0xFFE3D066),
  ),
  'custom-teal': VisperaTone(
    pastel: Color(0xFFCBEBE4),
    tinta: Color(0xFF095D56),
    swatchBorder: Color(0xFFA8D8CE),
    pastelDark: Color(0xFF163B35),
    inkDark: Color(0xFF87D7CA),
  ),
  'custom-slate': VisperaTone(
    pastel: Color(0xFFDEE3EA),
    tinta: Color(0xFF38485B),
    swatchBorder: Color(0xFFC1CBD8),
    pastelDark: Color(0xFF2C3541),
    inkDark: Color(0xFFBACBDA),
  ),
};

/// El relleno cálido («por comprar») y el frío («por llegar»).
const VisperaPair kVisperaWarm = VisperaPair(
  pastel: Color(0xFFF8E1CD),
  tinta: kVisperaText,
  swatchBorder: Color(0xFFEBCBAD),
  pastelDark: Color(0xFF473528),
  inkDark: kVisperaTextDark,
);
const VisperaPair kVisperaCool = VisperaPair(
  pastel: Color(0xFFE2E8FA),
  tinta: kVisperaText,
  swatchBorder: Color(0xFFC6D1F2),
  pastelDark: Color(0xFF2A354E),
  inkDark: kVisperaTextDark,
);

const NeutralPalette kVisperaNeutralLight = NeutralPalette(
  bg: Color(0xFFFFFFFF),
  surface: Color(0xFFF6F8F6),
  sheet: Color(0xFFFFFFFF),
  sheetEdge: Color(0x00FFFFFF),
  scrim: Color(0x52101D19),
  shadow: Color(0xFF10261D),
  danger: Color(0xFFB3261E),
  dangerOnTint: Color(0xFFA8231B),
  dangerSoft: Color(0xFFF9DEDC),
  dangerRow: Color(0xFFFCEBE9),
  text: kVisperaText,
  textSecondary: Color(0xFF4C6057),
  textOnSoft: Color(0xFF33473E),
  separator: kVisperaLine,
  outline: Color(0xFFC0D0C7),
  controlBorder: Color(0xFF76897F),
  track: kVisperaLine,
  idea: Color(0xFF76897F),
  sidebar: Color(0xFFF6F8F6),
  field: Color(0xFFF6F8F6),
  popover: Color(0xFFFFFFFF),
);

const NeutralPalette kVisperaNeutralDark = NeutralPalette(
  bg: Color(0xFF101D19),
  surface: Color(0xFF1B2B25),
  sheet: Color(0xFF1B2B25),
  sheetEdge: kVisperaLineDark,
  scrim: Color(0x99000000),
  shadow: Color(0xFF000000),
  danger: Color(0xFFFF9A90),
  dangerOnTint: Color(0xFFFFB0A8),
  dangerSoft: Color(0xFF55231F),
  dangerRow: Color(0xFF34201D),
  text: kVisperaTextDark,
  textSecondary: Color(0xFFB9CFC5),
  textOnSoft: Color(0xFFDCEBE3),
  separator: Color(0xFF2F453B),
  outline: kVisperaLineDark,
  controlBorder: Color(0xFF7E968A),
  track: kVisperaLineDark,
  idea: Color(0xFF7E968A),
  sidebar: Color(0xFF16251F),
  field: Color(0xFF1B2B25),
  popover: Color(0xFF22352E),
);

/// Los puntos que distinguen las ocasiones en Reparto, en claro y en oscuro.
const List<(Color, Color)> kVisperaMarks = [
  (kVisperaKey, kVisperaKeyDark), // verde
  (Color(0xFF8A5233), Color(0xFFF2C29B)), // tierra
  (Color(0xFF3B5190), Color(0xFFB7C6F5)), // azul
  (Color(0xFF0D6B73), Color(0xFF86D5DA)), // agua
];
