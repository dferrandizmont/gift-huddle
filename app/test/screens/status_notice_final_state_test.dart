// QA 1.0.16 (iOS, N3): tras cuatro toques muy seguidos en la casilla, el aviso
// decía por un momento «Ha llegado» con la fila ya en «Envuelto»: los avisos
// intermedios hacían cola detrás del que se iba.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/widgets/gift_status_l10n.dart';
import 'package:regalos/core/widgets/gift_status_map.dart';
import 'package:regalos/core/widgets/status_checkbox.dart';
import 'package:regalos/features/family/application/family_providers.dart';
import 'package:regalos/l10n/app_localizations.dart';

import '../helpers/screens.dart';

const _title = 'Libro de dinosaurios con solapas';

Finder get _box => find
    .byWidgetPredicate((w) => w is StatusCheckbox && w.itemName == _title)
    .first;

void main() {
  // [first]: lo que se espera tras el primer toque, con su aviso ya puesto del
  // todo; los otros tres llegan cada [gap].
  for (final (first, gap) in const [(20, 20), (40, 40), (600, 40)]) {
    screenTest(
      'cuatro toques ($first ms y luego cada $gap ms): el aviso solo nombra '
      'el último estado',
      (tester, phone) async {
        await seedSample(tester, phone);
        await pumpRegalos(tester, phone);
        await tapText(tester, 'Aritz');
        await tester.ensureVisible(_box);
        await settle(tester);
        final l10n = AppLocalizations.of(tester.element(_box));

        for (var i = 0; i < 4; i++) {
          await tester.tap(_box);
          await tester.pump();
          // Se guarda sin que pase el reloj de la prueba, como en un móvil
          // rápido: cada toque llega a poner su aviso.
          for (var j = 0; j < 15; j++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 20)),
            );
            await tester.pump();
          }
          for (var t = 0; t < (i == 0 ? first : gap); t += 20) {
            await tester.pump(const Duration(milliseconds: 20));
          }
        }
        final status = phone.container
            .read(familyFullViewProvider)
            .allGifts
            .singleWhere((g) => g.title == _title)
            .status;
        final last = l10n.giftStatusChanged(
          _title,
          status.visualStatus.label(l10n),
        );
        // Desde que el último se ha guardado y hasta que el aviso se va.
        var seen = false;
        for (var i = 0; i < 400; i++) {
          await tester.pump(const Duration(milliseconds: 50));
          final texts = tester
              .widgetList<Text>(
                find.descendant(
                  of: find.byType(SnackBar),
                  matching: find.textContaining('$_title:'),
                ),
              )
              .map((t) => t.data);
          for (final text in texts) {
            expect(text, last);
            seen = true;
          }
        }
        expect(seen, isTrue);
        expect(find.byType(SnackBar), findsNothing);
      },
    );
  }
}
