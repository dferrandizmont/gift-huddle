// Iconos de trazo de las ocasiones que no tienen guirnalda en el diseño normal
// y de los iconos elegibles para «Otra», con las reglas de Tabler (rejilla de
// 24, sin rellenos, extremos redondos). Solo los usa Víspera, en la guirnalda
// y en el dibujo de la portada.
import 'stroke_icon.dart';
import 'svg_path.dart';
import 'tabler_icons.dart';
import 'occasion_stroke_icons.dart';

final StrokeIconBuilder visperaHeart = svgIcon(const [
  'M19.5 12.6L12 20l-7.5-7.4a5 5 0 1 1 7.5-6.6a5 5 0 1 1 7.5 6.6',
]);

final StrokeIconBuilder visperaBook = svgIcon(const [
  'M3 6a9 9 0 0 1 9 0a9 9 0 0 1 9 0v13a9 9 0 0 0 -9 0a9 9 0 0 0 -9 0z',
  'M12 6v13',
]);

final StrokeIconBuilder visperaMortarboard = svgIcon(const [
  'M22 9l-10 -4l-10 4l10 4l10 -4v6',
  'M6 10.600v5.400a6 3 0 0 0 12 0v-5.400',
]);

final StrokeIconBuilder visperaGlasses = svgIcon(const [
  'M5 3h4l1 5a3 3 0 0 1 -6 0z',
  'M7 11v10m-2 0h4',
  'M15 3h4l1 5a3 3 0 0 1 -6 0z',
  'M17 11v10m-2 0h4',
]);

final StrokeIconBuilder visperaChalice = svgIcon(const [
  'M7 4h10l-.600 5a4.400 4.400 0 0 1 -8.800 0z',
  'M12 13.400v7.600m-3.500 0h7',
  'M7.400 7.500h9.200',
]);

final StrokeIconBuilder visperaBaby = svgIcon(const [
  'M12 3a9 9 0 1 0 0 18a9 9 0 0 0 0 -18',
  'M12 3c-2 1 -2 3.500 0 3.500',
  'M9 11h.010M15 11h.010',
  'M9.500 15a3.500 3.500 0 0 0 5 0',
]);

final StrokeIconBuilder visperaHome = svgIcon(const [
  'M3 12l9 -9l9 9',
  'M5 10v9a2 2 0 0 0 2 2h10a2 2 0 0 0 2 -2v-9',
  'M9.500 21v-6h5v6',
]);

final StrokeIconBuilder visperaPlane = svgIcon(const [
  'M16 10h4a2 2 0 0 1 0 4h-4l-4 7h-3l2 -7h-4l-2 2h-3l2 -4l-2 -4h3l2 2h4'
      'l-2 -7h3z',
]);

final StrokeIconBuilder visperaPaw = svgIcon(const [
  'M12 11.500c1.800 0 2.400 2 3.600 3.200s2.400 1.700 2.400 3.200c0 1.300 -1 2.100 -2 2.100'
      'c-1.300 0 -2.500 -.800 -4 -.800s-2.700 .800 -4 .800c-1 0 -2 -.800 -2 -2.100'
      'c0 -1.500 1.200 -2 2.400 -3.200s1.800 -3.200 3.600 -3.200z',
  'M3.500 10.500a1.500 2 0 1 0 3 0a1.500 2 0 1 0 -3 0',
  'M7.500 5.500a1.500 2 0 1 0 3 0a1.500 2 0 1 0 -3 0',
  'M13.500 5.500a1.500 2 0 1 0 3 0a1.500 2 0 1 0 -3 0',
  'M17.500 10.500a1.500 2 0 1 0 3 0a1.500 2 0 1 0 -3 0',
]);

final StrokeIconBuilder visperaBriefcase = svgIcon(const [
  'M5 7h14a2 2 0 0 1 2 2v9a2 2 0 0 1 -2 2H5a2 2 0 0 1 -2 -2V9a2 2 0 0 1 2 -2z',
  'M8 7V5a2 2 0 0 1 2 -2h4a2 2 0 0 1 2 2v2',
  'M3 13h18M12 12v2',
]);

final StrokeIconBuilder visperaMusic = svgIcon(const [
  'M3 17a3 3 0 1 0 6 0a3 3 0 1 0 -6 0',
  'M13 17a3 3 0 1 0 6 0a3 3 0 1 0 -6 0',
  'M9 17V4h10v13M9 8h10',
]);

final StrokeIconBuilder visperaBall = svgIcon(const [
  'M3 12a9 9 0 1 0 18 0a9 9 0 1 0 -18 0',
  'M12 7.500l4.300 3.100l-1.600 5h-5.400l-1.600 -5z',
  'M12 7.500V3M16.300 10.600l4.200 -1.400M14.700 15.600l2.600 3.700'
      'M9.300 15.600l-2.600 3.700M7.700 10.600L3.500 9.200',
]);

final StrokeIconBuilder visperaFlower = svgIcon(const [
  'M9.500 12a2.500 2.500 0 1 0 5 0a2.500 2.500 0 1 0 -5 0',
  'M9.800 10C7.400 7 8.800 3 12 3s4.600 4 2.200 7',
  'M14 9.800C17 7.400 21 8.800 21 12s-4 4.600 -7 2.200',
  'M14.200 14c2.400 3 1 7 -2.200 7s-4.600 -4 -2.200 -7',
  'M10 14.200C7 16.600 3 15.200 3 12s4 -4.600 7 -2.200',
]);

final StrokeIconBuilder visperaParty = svgIcon(const [
  'M4 5h2M5 4v2M11.500 4l-.500 2M18 5h2M19 4v2M15 9l-1 1M18 13l2 -.500'
      'M18 19h2M19 18v2',
  'M14 16.500L7.500 10L3.100 19.600a1 1 0 0 0 1.300 1.300z',
]);

/// Los iconos de «Otra» (los nombres de `kOccasionIcons`) en trazo.
final Map<String, StrokeIconBuilder> kVisperaCustomIcons = {
  'star': tablerStar,
  'heart': visperaHeart,
  'home': visperaHome,
  'trip': visperaPlane,
  'school': visperaMortarboard,
  'pets': visperaPaw,
  'baby': visperaBaby,
  'work': visperaBriefcase,
  'music': visperaMusic,
  'sport': visperaBall,
  'flower': visperaFlower,
  'party': visperaParty,
};

/// Los tres iconos de la guirnalda de las ocasiones que solo la tienen en
/// Víspera, por `OccasionTheme.id`.
final Map<String, List<StrokeIconBuilder>> kVisperaGarlands = {
  'tio': [tablerGift, occasionIconTio, tablerSnowflake],
  'chineseNewYear': [tablerStar, occasionIconChineseNewYear, tablerStar],
  'wedding': [visperaHeart, occasionIconWedding, visperaFlower],
  'anniversary': [visperaHeart, visperaGlasses, tablerStar],
  'santJordi': [visperaBook, visperaFlower, visperaHeart],
  'valentine': [visperaFlower, visperaHeart, tablerGift],
  'baptism': [tablerStar, visperaBaby, visperaHeart],
  'communion': [visperaFlower, visperaChalice, tablerStar],
  'graduation': [visperaBook, visperaMortarboard, tablerStar],
};
