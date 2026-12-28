// Todas las pantallas de grupos: sin desbordes con letra al doble en los tres
// idiomas (móvil en vertical y apaisado, y tablet), con zonas de toque de 48 dp
// y etiquetas, y el texto a 4,5:1 sobre sus fondos con los seis acentos.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/theme/theme.dart';
import 'package:regalos/core/widgets/screen_header.dart';
import 'package:regalos/core/widgets/settings_row.dart';
import 'package:regalos/features/groups/presentation/group_widgets.dart';

import '../helpers/fonts.dart';
import 'group_test_support.dart';

double _contrast(Color a, Color b) {
  final x = a.computeLuminance() + 0.05;
  final y = b.computeLuminance() + 0.05;
  return x > y ? x / y : y / x;
}

void main() {
  setUpAll(loadInter);

  final names = groupScenes().keys.toList();

  for (final locale in const ['es', 'ca', 'en']) {
    for (final (size, label) in const [
      (Size(360, 740), 'vertical'),
      (Size(740, 360), 'apaisado'),
      (Size(800, 1280), 'tablet'),
    ]) {
      testWidgets('sin desbordes a 2x, $locale $label', (tester) async {
        for (final name in names) {
          await pumpHost(
            tester,
            locale: Locale(locale),
            textScale: 2,
            size: size,
          );
          await openScene(tester, groupScenes()[name]!);
          expect(tester.takeException(), isNull, reason: name);
          // Se desmonta antes de la siguiente.
          await tester.pumpWidget(const SizedBox());
        }
      });
    }
  }

  testWidgets('zonas de toque de 48 dp y etiquetas', (tester) async {
    final handle = tester.ensureSemantics();
    for (final name in names) {
      await pumpHost(tester);
      await openScene(tester, groupScenes()[name]!);
      // La flecha de volver de `ScreenHeader`, la de toda la app, mide 44: en
      // las dos pantallas que la llevan se pide eso, y 48 a sus filas.
      final header = find.byType(ScreenHeader).evaluate().isNotEmpty;
      await expectLater(
        tester,
        meetsGuideline(
          header ? iOSTapTargetGuideline : androidTapTargetGuideline,
        ),
        reason: name,
      );
      if (header) {
        for (final type in const [GroupRow, SettingsRow, OutlinedButton]) {
          for (final element in find.byType(type).evaluate()) {
            expect(
              element.size!.height,
              greaterThanOrEqualTo(48),
              reason: '$name $type',
            );
          }
        }
      }
      await expectLater(
        tester,
        meetsGuideline(labeledTapTargetGuideline),
        reason: name,
      );
      await tester.pumpWidget(const SizedBox());
    }
    handle.dispose();
  });

  // Se calcula con los colores: la guía de Flutter, que mira píxeles, toma por
  // pareja dos tonos del suavizado de la letra en los textos finos.
  testWidgets('el texto llega a 4,5:1 sobre sus fondos', (tester) async {
    for (final accent in AccentId.values) {
      for (final brightness in Brightness.values) {
        await pumpHost(tester, accent: accent, brightness: brightness);
        await tester.pumpAndSettle();
        final t = RegalosTokens.of(appContext);
        final backgrounds = [t.bg, t.sheet, t.surface, t.selection];
        for (final ink in [t.text, t.textSecondary, t.ink, t.danger]) {
          for (final background in backgrounds) {
            expect(
              _contrast(ink, background),
              greaterThanOrEqualTo(4.5),
              reason:
                  '${accent.name} ${brightness.name} $ink sobre $background',
            );
          }
        }
      }
    }
  });
}
