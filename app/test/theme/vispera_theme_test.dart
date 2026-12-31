import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/theme/theme.dart';
import 'package:regalos/core/widgets/person_avatar.dart' show personPalette;

// El tema «Víspera»: sus colores, su contraste y que con cualquier otro color
// los tokens son los de siempre.

double _contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

RegalosTokens _tokens(AccentPalette accent, Brightness brightness) =>
    RegalosTokens.resolve(accent: accent, brightness: brightness);

void main() {
  test('la paleta es la pedida, en claro y en oscuro', () {
    final light = _tokens(kVisperaAccent, Brightness.light);
    expect(light.vispera, isTrue);
    expect(light.bg, const Color(0xFFFFFFFF));
    expect(light.text, const Color(0xFF192D26));
    expect(light.ink, const Color(0xFF215844));
    expect(light.soft, const Color(0xFFD5EBDF));
    expect(light.fill, const Color(0xFF215844));
    expect(light.onFill, const Color(0xFFFFFFFF));

    final dark = _tokens(kVisperaAccent, Brightness.dark);
    expect(dark.bg, const Color(0xFF101D19));
    expect(dark.text, const Color(0xFFEFF9F4));
    expect(dark.ink, const Color(0xFFA1DFC0));
    expect(dark.soft, const Color(0xFF213F33));
    expect(dark.fill, const Color(0xFFA1DFC0));
    expect(dark.onFill, const Color(0xFF123326));

    expect(kVisperaWarm.surfaceOf(false), const Color(0xFFF8E1CD));
    expect(kVisperaWarm.surfaceOf(true), const Color(0xFF473528));
    expect(kVisperaCool.surfaceOf(false), const Color(0xFFE2E8FA));
    expect(kVisperaCool.surfaceOf(true), const Color(0xFF2A354E));
  });

  for (final brightness in Brightness.values) {
    test('el texto llega a 4,5:1 en ${brightness.name}', () {
      final t = _tokens(kVisperaAccent, brightness);
      final pastels = [
        for (final pair in [kVisperaAccent, kVisperaWarm, kVisperaCool])
          pair.surfaceOf(t.isDark),
      ];
      final pairs = <(String, Color, Color)>[
        ('texto', t.text, t.bg),
        ('texto en superficie', t.text, t.surface),
        ('acento', t.ink, t.bg),
        ('acento en superficie', t.ink, t.surface),
        ('acento en pastel', t.ink, t.soft),
        ('botón lleno', t.onFill, t.fill),
        ('secundario', t.textSecondary, t.bg),
        ('secundario en superficie', t.textSecondary, t.surface),
        ('borrar', t.danger, t.bg),
        for (final (i, pastel) in pastels.indexed) ...[
          ('texto en pastel $i', t.text, pastel),
          ('rótulo en pastel $i', t.textOnSoft, pastel),
          ('aviso en pastel $i', t.dangerOnTint, pastel),
        ],
        for (var i = 0; i < 3; i++)
          (
            'inicial de persona $i',
            t.personColors(i).inkOf(t.isDark),
            t.personColors(i).surfaceOf(t.isDark),
          ),
      ];
      for (final (name, front, back) in pairs) {
        expect(
          _contrast(front, back),
          greaterThanOrEqualTo(4.5),
          reason: '$name en ${brightness.name}',
        );
      }
    });
  }

  test('las personas alternan los tres pasteles', () {
    final t = _tokens(kVisperaAccent, Brightness.light);
    expect(
      [for (var i = 0; i < 4; i++) t.personColors(i).surfaceOf(false)],
      [
        const Color(0xFFD5EBDF),
        const Color(0xFFF8E1CD),
        const Color(0xFFE2E8FA),
        const Color(0xFFD5EBDF),
      ],
    );
  });

  test('cada ocasión pasa a los colores de Víspera', () {
    final t = _tokens(kVisperaAccent, Brightness.light);
    for (final occasion in OccasionTheme.all) {
      final look = t.occasionLook(occasion);
      expect(look.palette, same(kVisperaTones[occasion.id]), reason: occasion.id);
      expect(look.id, occasion.id);
      expect(
        look.inVispera(),
        same(look),
        reason: occasion.id,
      );
      expect(occasion.inVispera(colored: false).palette, kVisperaAccent);
      expect(
        RegalosTokens.resolve(
          accent: kVisperaAccent,
          brightness: Brightness.light,
          occasion: occasion,
        ).fill,
        t.fill,
        reason: occasion.id,
      );
    }
  });

  test('con los otros seis colores no cambia nada', () {
    for (final id in AccentId.values) {
      for (final brightness in Brightness.values) {
        final t = _tokens(id.palette, brightness);
        expect(t.vispera, isFalse, reason: id.name);
        for (var i = 0; i < 8; i++) {
          expect(t.personColors(i), personPalette(i), reason: id.name);
        }
        for (final occasion in OccasionTheme.all) {
          expect(t.occasionLook(occasion), same(occasion));
        }
      }
    }
  });
}
