// QA 1.0.16, m1: un móvil quitado de la familia decía «tus datos siguen en este
// móvil» y sus listas «Sin regalos». Las listas vacías dicen ahora que los
// regalos están ocultos y por qué.
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/widgets/hidden_gifts_note.dart';
import 'package:regalos/features/lock/application/lock_controller.dart';
import 'package:regalos/features/sync/application/sync_controller.dart'
    show syncProjectionRevokedProvider;

import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';

const _why =
    'Este móvil ya no está en la familia. Para verlos, conéctalo de nuevo en '
    'persona con otro móvil de la familia.';

/// La familia como se queda al quitar el móvil: las personas, sin regalos.
Future<void> _seedPeople(WidgetTester tester, FakePhone phone) async {
  await tester.runAsync(() async {
    final family = familyOf(phone);
    await family.createFamily(deviceName: 'Móvil de prueba');
    await family.upsertRecipient(
      const Recipient(
        id: 'aritz',
        name: 'Aritz',
        colorIndex: 0,
        archived: false,
      ),
    );
    await family.upsertGiver(
      const Giver(
        id: 'us',
        name: 'Nosotros',
        colorIndex: 0,
        householdPays: true,
        archived: false,
      ),
    );
    await family.seedDefaultOccasions('ES-CT');
    await phone.container.read(lockControllerProvider.notifier).skipSetup();
  });
}

Future<void> _go(WidgetTester tester, FakePhone phone, String path) async {
  phone.container.read(routerProvider).go(path);
  await settle(tester);
}

void main() {
  screenTest(
    'quitado el móvil, las listas vacías dicen que los regalos están ocultos',
    (tester, phone) async {
      await _seedPeople(tester, phone);
      await pumpRegalos(tester, phone);

      // Personas.
      expect(find.byType(HiddenGiftsNote), findsOneWidget);
      expect(find.textContaining(_why), findsOneWidget);
      expect(find.textContaining('Regalos ocultos'), findsWidgets);
      expect(find.textContaining('Sin regalos'), findsNothing);

      // La lista de Aritz.
      await tapText(tester, 'Aritz');
      expect(find.text('Regalos ocultos'), findsWidgets);
      expect(find.text(_why), findsOneWidget);
      expect(find.text('Aún no hay regalos para Aritz'), findsNothing);
      expect(find.textContaining('Sin regalos'), findsNothing);

      // Ocasiones, presupuesto y «Quién regala».
      await _go(tester, phone, '/occasions');
      expect(find.byType(HiddenGiftsNote), findsOneWidget);
      expect(find.textContaining('Sin regalos'), findsNothing);
      await _go(tester, phone, '/occasions/seed-kings');
      expect(find.textContaining(_why), findsOneWidget);
      expect(find.textContaining('Sin regalos'), findsNothing);
      expect(find.textContaining('no hay regalos'), findsNothing);
      await _go(tester, phone, '/occasions/budget');
      expect(find.text(_why), findsOneWidget);
      await _go(tester, phone, '/family');
      expect(find.byType(HiddenGiftsNote), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    overrides: [
      syncProjectionRevokedProvider.overrideWith((ref) async => true),
    ],
  );

  screenTest('con el móvil en la familia, las listas dicen lo de siempre', (
    tester,
    phone,
  ) async {
    await _seedPeople(tester, phone);
    await pumpRegalos(tester, phone);
    expect(find.byType(HiddenGiftsNote), findsNothing);
    expect(find.textContaining('Sin regalos'), findsWidgets);
    await tapText(tester, 'Aritz');
    expect(find.text('Aún no hay regalos para Aritz'), findsOneWidget);
    expect(find.textContaining('ocultos'), findsNothing);
  });
}
