// Código de recuperación sin código creado: a la vista quedan el título, una
// frase y el aviso de seguridad; el resto se despliega en «Cómo funciona».
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/widgets/settings_row.dart';
import 'package:regalos/features/recovery/presentation/recovery_screen.dart';
import 'package:regalos/features/sync/application/recovery_providers.dart';

import '../helpers/fake_recovery.dart';
import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';
import '../helpers/settings_column.dart';
import 'settings_test.dart' show openSettings;

const _saved =
    'Al crear el código, la app guarda una copia cifrada para sincronizar, '
    'aunque solo tengas este móvil.';
const _how =
    'Con las 24 palabras puedes recuperar la lista sincronizada en otro móvil '
    'con los mismos permisos.';

Future<void> _open(WidgetTester tester, FakePhone phone) async {
  await seedSample(tester, phone);
  await pumpRegalos(tester, phone);
  await openSettings(tester);
  await tapVisible(
    tester,
    find.widgetWithText(SettingsRow, 'Código de recuperación'),
  );
  expect(find.byType(RecoveryScreen), findsOneWidget);
}

void main() {
  for (final reduce in [false, true]) {
    screenTest(
      'sin código: aviso a la vista y el resto en «Cómo funciona»'
      '${reduce ? ' (reducir movimiento)' : ''}',
      (tester, phone) async {
        if (reduce) {
          tester.platformDispatcher.accessibilityFeaturesTestValue =
              const FakeAccessibilityFeatures(disableAnimations: true);
          addTearDown(
            tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
          );
        }
        await _open(tester, phone);
        expect(find.text(_saved), findsOneWidget);
        expect(find.textContaining('Quien tenga las palabras'), findsOneWidget);
        expect(find.text(_how), findsNothing);
        final row = find.text('Cómo funciona');
        expect(
          tester.getSemantics(find.bySemanticsLabel('Cómo funciona')),
          isSemantics(
            isButton: true,
            hasExpandedState: true,
            isExpanded: false,
          ),
        );
        final button = find.text('Crear código de recuperación');
        final before = tester.getRect(button);

        await tester.tap(row);
        await settle(tester);
        expect(find.text(_how), findsOneWidget);
        // Se despliega debajo: el botón no se mueve.
        expect(tester.getRect(button), before);

        await tester.tap(row);
        await settle(tester);
        expect(find.text(_how), findsNothing);
      },
      overrides: [
        recoveryApplicationProvider.overrideWith(
          () => FakeRecovery(
            initial: const RecoveryStatus(RecoveryReadiness.absent),
          ),
        ),
      ],
    );
  }
}
