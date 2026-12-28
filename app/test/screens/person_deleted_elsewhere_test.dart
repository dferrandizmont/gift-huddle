// Borrar a una persona desde Ajustes con su ficha abierta en la otra pestaña
// dejaba la ficha vacía al volver (1.0.18).
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/gifts/presentation/person_list_screen.dart';
import 'package:regalos/features/people/presentation/people_screen.dart';

import '../helpers/fonts.dart';
import '../helpers/screens.dart';

void main() {
  setUpAll(loadInter);

  screenTest('al volver a la pestaña sale la lista, no una ficha vacía', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    final router = phone.container.read(routerProvider);
    router.go('/people/nora');
    await settle(tester);
    expect(find.byType(PersonListScreen), findsOneWidget);

    router.go('/settings');
    await settle(tester);
    await tester.runAsync(
      () => phone.container
          .read(familyControllerProvider.notifier)
          .deleteRecipient('nora'),
    );
    await settle(tester);

    await tester.tap(find.text('Personas').last);
    await settle(tester);
    await settle(tester);

    expect(find.byType(PersonListScreen), findsNothing);
    expect(find.byType(PeopleScreen), findsOneWidget);
    expect(router.state.uri.path, '/people');
    expect(tester.takeException(), isNull);
  });

  screenTest('si la familia se relee un momento, la ficha sigue abierta', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    final router = phone.container.read(routerProvider);
    router.go('/people/nora');
    await settle(tester);

    phone.container.invalidate(familyControllerProvider);
    await settle(tester);

    expect(find.byType(PersonListScreen), findsOneWidget);
    expect(router.state.uri.path, '/people/nora');
  });
}
