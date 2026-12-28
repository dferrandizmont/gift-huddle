// Con la sincronización apagada, los avisos de borrado decían que se borraría
// también en los otros móviles (1.0.19).
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/domain/sync_status.dart';

import '../helpers/fonts.dart';
import '../helpers/screens.dart';

class _Off extends SyncController {
  @override
  SyncStatus build() => const SyncStatus(SyncPhase.disabled);
}

void main() {
  setUpAll(loadInter);

  screenTest(
    'borrar un regalo pide confirmación sin hablar de otros móviles',
    (tester, phone) async {
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      await tapText(tester, 'Aritz');
      await tapText(tester, 'Patinete');
      await tester.scrollUntilVisible(
        find.text('Eliminar regalo'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await settle(tester);
      await tapText(tester, 'Eliminar regalo');

      expect(find.text('¿Eliminar «Patinete»?'), findsOneWidget);
      expect(find.textContaining('móviles'), findsNothing);
      expect(tester.takeException(), isNull);
    },
    overrides: [syncControllerProvider.overrideWith(_Off.new)],
  );

  screenTest(
    'borrar una persona dice que no se puede deshacer, sin más',
    (tester, phone) async {
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      phone.container.read(routerProvider).go('/settings/people');
      await settle(tester);
      await tester.tap(find.bySemanticsLabel(RegExp('Eliminar.*Nora')).first);
      await settle(tester);

      expect(find.textContaining('No se puede deshacer.'), findsOneWidget);
      expect(find.textContaining('móviles'), findsNothing);
      expect(tester.takeException(), isNull);
    },
    overrides: [syncControllerProvider.overrideWith(_Off.new)],
  );
}
