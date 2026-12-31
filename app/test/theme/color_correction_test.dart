import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/theme/theme.dart';

/// Un barrido de todo el cubo RGB (17 valores por canal) más los casos que
/// rompen las reglas sencillas.
final List<int> _colors = [
  for (var r = 0; r <= 255; r += 15)
    for (var g = 0; g <= 255; g += 15)
      for (var b = 0; b <= 255; b += 15) (r << 16) | (g << 8) | b,
  // Negro, blanco, grises y amarillos claros.
  0x000000, 0x010101, 0x0B0B0C, 0xFFFFFF, 0xFEFEFE, //
  0x222222, 0x777777, 0x808080, 0x8A8A8A, 0xBBBBBB, 0xEEEEEE, //
  0xFFFF00, 0xFFF3A6, 0xFFFFE0, 0xFEF9C3, 0xCCFF00, 0x00FFFF, 0x0000FF,
];

int _rgb(Color c) => c.toARGB32() & 0xFFFFFF;

double _contrast(Color a, Color b) => contrastRatio(_rgb(a), _rgb(b));

/// Los pares de texto y fondo que dependen del color elegido.
Map<String, (Color, Color)> _pairs(RegalosTokens t) => {
  'botón': (t.onFill, t.fill),
  'acento sobre superficie': (t.ink, t.soft),
  'acento sobre fondo': (t.ink, t.bg),
  'acento sobre tarjeta': (t.ink, t.cardFill),
  'acento sobre hoja': (t.ink, t.sheet),
  'acento sobre lo elegido': (t.ink, t.selection),
  'texto sobre fondo': (t.text, t.bg),
  'texto sobre superficie': (t.text, t.surface),
  'texto sobre color': (t.textOnSoft, t.soft),
  'secundario sobre fondo': (t.textSecondary, t.bg),
  'secundario sobre superficie': (t.textSecondary, t.surface),
  'aviso de error sobre fondo': (t.danger, t.bg),
};

void main() {
  group('conversiones', () {
    test('hex de 3 y 6 cifras, con o sin almohadilla y con espacios', () {
      expect(parseHexColor('#0F6E8C'), 0x0F6E8C);
      expect(parseHexColor('0f6e8c'), 0x0F6E8C);
      expect(parseHexColor('  #AbC '), 0xAABBCC);
      expect(parseHexColor('fff'), 0xFFFFFF);
      for (final wrong in [
        '',
        '#',
        '#12',
        '#1234',
        '#12345',
        '#1234567',
        '#GGGGGG',
        '##123',
        '12 34 56',
      ]) {
        expect(parseHexColor(wrong), isNull, reason: wrong);
      }
      expect(hexOfRgb(0x00000A), '#00000A');
    });

    test('RGB → HSV → RGB no cambia el color', () {
      for (final rgb in _colors) {
        final hsv = hsvOfRgb(rgb);
        expect(rgbOfHsv(hsv.h, hsv.s, hsv.v), rgb, reason: hexOfRgb(rgb));
      }
    });

    test('RGB → OKLCH → RGB no cambia el color', () {
      for (final rgb in _colors) {
        final c = oklchOf(rgb);
        final back = rgbOfOklch(c.l, c.c, c.h);
        for (final shift in [16, 8, 0]) {
          expect(
            (back >> shift) & 0xFF,
            closeTo((rgb >> shift) & 0xFF, 1),
            reason: hexOfRgb(rgb),
          );
        }
      }
    });
  });

  group('corrección', () {
    for (final design in AppDesign.values) {
      for (final brightness in Brightness.values) {
        test('todo color se lee en ${design.name}, ${brightness.name}', () {
          final worst = <String, (double, int)>{};
          for (final rgb in _colors) {
            final t = RegalosTokens.resolve(
              accent: appPalette(design, AppColor.custom, rgb),
              brightness: brightness,
            );
            for (final MapEntry(:key, :value) in _pairs(t).entries) {
              final ratio = _contrast(value.$1, value.$2);
              if (ratio < (worst[key]?.$1 ?? 99)) {
                worst[key] = (ratio, rgb);
              }
            }
          }
          final failed = {
            for (final MapEntry(:key, :value) in worst.entries)
              if (value.$1 < kMinTextContrast)
                key: '${value.$1.toStringAsFixed(2)} ${hexOfRgb(value.$2)}',
          };
          expect(failed, isEmpty);
        }, timeout: const Timeout(Duration(minutes: 3)));
      }
    }

    test('conserva el matiz y solo mueve la luz', () {
      for (final rgb in _colors) {
        final asked = oklchOf(rgb);
        // En los grises y casi grises el matiz no significa nada.
        if (asked.c < 0.04) continue;
        final used = oklchOf(deriveColors(rgb).ink);
        if (used.c < 0.03) continue;
        final off = (used.h - asked.h).abs();
        expect(off > 180 ? 360 - off : off, lessThan(8), reason: hexOfRgb(rgb));
      }
    });

    test('un color que ya se lee se usa tal cual', () {
      for (final rgb in [0x0F6E8C, 0x215844, 0x493A97, 0x000000]) {
        expect(deriveColors(rgb).ink, rgb, reason: hexOfRgb(rgb));
      }
    });

    test('un amarillo claro se oscurece sin dejar de ser amarillo', () {
      final used = deriveColors(0xFFF3A6).ink;
      expect(used, isNot(0xFFF3A6));
      expect(relativeLuminance(used), lessThan(relativeLuminance(0xFFF3A6)));
      expect(contrastRatio(used, 0xFFFFFF), greaterThanOrEqualTo(4.5));
      expect((used >> 16) & 0xFF, greaterThan(used & 0xFF));
    });

    test('negro, blanco y grises no se tiñen de otro color', () {
      for (final rgb in [0x000000, 0xFFFFFF, 0x808080, 0x8A8A8A]) {
        final d = deriveColors(rgb);
        for (final derived in [d.pastel, d.ink, d.inkDark]) {
          expect(oklchOf(derived).c, lessThan(0.02), reason: hexOfRgb(rgb));
        }
      }
    });
  });

  group('paletas', () {
    test('los seis de siempre en Clásico son los mismos de la 1.1.1', () {
      for (final accent in AccentId.values) {
        final color = AppColor.values.firstWhere((c) => c.accentId == accent);
        expect(appPalette(AppDesign.classic, color), same(accent.palette));
      }
    });

    test('Víspera con Bosque son los colores de la 1.1.1', () {
      expect(
        appPalette(AppDesign.vispera, AppColor.forest),
        same(kVisperaAccent),
      );
    });

    test('las ocasiones y los colores con significado no cambian', () {
      for (final design in AppDesign.values) {
        for (final brightness in Brightness.values) {
          RegalosTokens of(AppColor color) => RegalosTokens.resolve(
            accent: appPalette(design, color, 0x0F6E8C),
            brightness: brightness,
          );
          final base = of(AppColor.forest);
          for (final color in AppColor.values) {
            final t = of(color);
            expect(t.danger, base.danger);
            expect(t.dangerSoft, base.dangerSoft);
            expect(t.notice, base.notice);
            expect(t.givers, base.givers);
            for (final occasion in OccasionTheme.all) {
              expect(
                t.occasionLook(occasion).palette,
                base.occasionLook(occasion).palette,
                reason: '${design.name} ${color.name}',
              );
            }
          }
        }
      }
    });
  });
}
