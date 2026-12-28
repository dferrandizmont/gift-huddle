import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/family/application/deliveries.dart';

import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';
import 'delivery_fakes.dart';

Future<void> openOccasions(WidgetTester tester, FakePhone phone) async {
  await seedSample(tester, phone);
  await pumpRegalos(tester, phone);
  await tapText(tester, 'Ocasiones');
}

void main() {
  setUpAll(loadInter);
  final service = FakeDeliveries();
  var sections = <DeliverySection>[];
  setUp(() {
    service.delivered.clear();
    sections = [tioSection()];
  });

  final overrides = deliveryOverrides(
    service: service,
    review: () => sections,
    editionGifts: (key) => key.occasionId == 'seed-kings' && key.year == 2027
        ? [fakeGift('k1', 'Tren de madera', occasion: 'seed-kings', year: 2027)]
        : const [],
  );

  screenTest('la tarjeta lleva a la hoja y se marca en dos toques', (
    tester,
    phone,
  ) async {
    await openOccasions(tester, phone);
    expect(find.text('Entregas pendientes'), findsOneWidget);
    expect(find.text('Tió · 24 de diciembre de 2025'), findsOneWidget);
    // Los 2 de Aritz: el de Nora lo ha cogido otra persona y no cuenta.
    expect(find.text('2 regalos'), findsOneWidget);

    await tapText(tester, 'Revisar entregas');
    await tapText(tester, 'Marcar 2 como entregados');
    expect(service.delivered, [
      {'d1', 'd2'},
    ]);

    sections = [];
    phone.container.invalidate(deliveryReviewProvider);
    await settle(tester);
    expect(find.text('Entregas pendientes'), findsNothing);
  }, overrides: overrides);

  screenTest('las tarjetas dicen el año cuando la próxima es de otro', (
    tester,
    phone,
  ) async {
    sections = [];
    await openOccasions(tester, phone);
    expect(find.text('Reyes 2027'), findsOneWidget);
    expect(find.text('Tió'), findsOneWidget);
    // La cuenta rueda cifra a cifra: se lee por la etiqueta de la tarjeta.
    expect(
      find.bySemanticsLabel(RegExp(r'^Reyes 2027\. .* · 1 regalo$')),
      findsOneWidget,
    );
  }, overrides: overrides);
}
