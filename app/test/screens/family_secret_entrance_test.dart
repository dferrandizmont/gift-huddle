// QA iOS 1.0.17 (F3): de «Por ocasión» a la rejilla, la franja de
// «Sorpresas» salía antes que el resto. Entra con las celdas de su fila.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/motion/flat_fade.dart';
import 'package:regalos/core/widgets/secret_block.dart';
import 'package:regalos/features/family/application/protection_providers.dart';
import 'package:regalos/features/family/presentation/reparto_grid.dart';

import '../helpers/legacy_family_fixture.dart';
import '../helpers/screens.dart';

/// Lo opaco que se ve [of] mientras entra: 1 si nada lo está fundiendo.
double _opacity(WidgetTester tester, Finder of) {
  var opacity = 1.0;
  for (final fade in tester.widgetList<FlatFade>(
    find.ancestor(of: of, matching: find.byType(FlatFade)),
  )) {
    opacity *= fade.opacity.value;
  }
  return opacity;
}

void main() {
  screenTest(
    'la franja de secreto entra con las celdas, no antes',
    (tester, phone) async {
      useLegacyFamilyFormat();
      await seedSample(tester, phone);
      // Y a Aritz no se le regala en ninguna ocasión: su franja gris.
      await tester.runAsync(() async {
        final family = familyOf(phone);
        for (final o in ['seed-kings', 'seed-tio']) {
          await family.setRecipientSkipOccasion('aritz', o, skip: true);
        }
      });
      await pumpRegalos(tester, phone);
      await tester.tap(find.text('Reparto').last);
      await settle(tester);
      await tapLabel(tester, 'Por ocasión');
      await tester.pumpAndSettle();
      expect(find.byType(RepartoGrid), findsNothing);

      await tester.tap(find.bySemanticsLabel('Rejilla').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      final strips = find.byType(SecretStrip);
      expect(strips, findsOneWidget);
      expect(_opacity(tester, strips), lessThan(0.5));
      // Y lo que no se debe ver no se pinta ni un fotograma: las celdas de
      // Nora nacen ocultas, no se funden.
      final hidden = find.byKey(ValueKey<String>(repartoCellKey('nora', 'us')));
      final fade = tester.widget<FadeTransition>(
        find.ancestor(of: hidden, matching: find.byType(FadeTransition)).first,
      );
      expect(fade.opacity.value, 0);
      final gray = find.textContaining('No le regal');
      expect(gray, findsOneWidget);
      expect(_opacity(tester, gray), lessThan(0.5));

      await tester.pumpAndSettle();
      expect(_opacity(tester, strips), 1);
      expect(_opacity(tester, gray), 1);
      expect(tester.takeException(), isNull);
    },
    size: const Size(390, 1500),
    overrides: [
      ownHiddenPeopleProvider.overrideWithValue({'nora'}),
    ],
  );
}
