import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/widgets/picker_field.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/widgets/countdown_card.dart';
import 'package:regalos/core/theme/regalos_tokens.dart';
import 'package:regalos/features/occasions/presentation/occasion_garland.dart';
import 'package:regalos/features/settings/application/appearance_provider.dart';

import '../helpers/screens.dart';

Future<void> openOccasions(WidgetTester tester) async {
  await tester.tap(find.text('Ocasiones').last);
  await settle(tester);
}

void main() {
  const tall = Size(390, 1900);

  screenTest('la lista de ocasiones va por orden, con días y regalos', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    await openOccasions(tester);
    expect(find.text('Presupuesto de la casa'), findsOneWidget);
    expect(
      find.bySemanticsLabel(
        'Tió. 24 de diciembre · Faltan 45 días · 2 regalos',
      ),
      findsOneWidget,
    );
    expect(
      find.bySemanticsLabel(
        'Reyes 2027. 6 de enero · Faltan 58 días · 6 regalos',
      ),
      findsOneWidget,
    );
    // El primero es el Tió (el más cercano).
    expect(
      tester.getTopLeft(find.text('Tió')).dy,
      lessThan(tester.getTopLeft(find.text('Reyes 2027')).dy),
    );
    expect(find.text('Cumpleaños de Nora 2027'), findsOneWidget);
  }, size: tall);

  screenTest(
    'la vista de Reyes: cuenta atrás, por envolver, reparto y compras',
    (tester, phone) async {
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      await openOccasions(tester);
      await tapText(tester, 'Reyes 2027');

      expect(find.text('58'), findsOneWidget);
      expect(find.text('días para Reyes'), findsOneWidget);
      expect(find.text('Hoy, 9 de noviembre'), findsOneWidget);
      expect(find.text('6 de enero de 2027'), findsOneWidget);
      expect(find.bySemanticsLabel('0 por envolver'), findsOneWidget);
      expect(find.bySemanticsLabel('2 por llegar'), findsOneWidget);

      // Cada persona con lo que recibe y el reparto entre Tió, Navidad, Reyes.
      expect(find.text('Por persona'), findsOneWidget);
      expect(find.text('Estación de bomberos de bloques'), findsOneWidget);
      expect(find.text('Tren de madera'), findsOneWidget);
      expect(find.text('0 · 2 · 2'), findsOneWidget); // Nora
      expect(find.text('2 · 0 · 3'), findsOneWidget); // Aritz
      expect(
        find.bySemanticsLabel(
          'Regalos para Nora por ocasión: Tió 0, Navidad 2, Reyes 2',
        ),
        findsOneWidget,
      );

      // Lo pendiente de comprar, por tienda.
      expect(find.text('Pendiente de comprar'), findsOneWidget);
      expect(find.text('Decathlon'), findsOneWidget);
      expect(find.text('Juguetería del barrio'), findsNothing); // solo ideas
      await tester.tap(
        find.bySemanticsLabel('Marcar como comprado: Bici de 20" con cambios'),
      );
      await settle(tester);
      final state = await familyState(tester, phone);
      expect(
        state.view.gifts.firstWhere((g) => g.id == 'g4').status,
        GiftStatus.bought,
      );
      expect(find.text('Decathlon'), findsNothing);
      expect(find.textContaining('No hay compras pendientes'), findsOneWidget);
      expect(find.bySemanticsLabel('3 por llegar'), findsOneWidget);
    },
    size: tall,
  );

  screenTest('el tema de ocasión sigue al interruptor de Apariencia', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    phone.container.read(routerProvider).go('/occasions/seed-kings');
    await settle(tester);
    RegalosTokens tokens() =>
        Theme.of(tester.element(find.byType(CountdownCard)))
            .extension<RegalosTokens>()!;
    expect(tokens().occasion?.id, 'kings');

    phone.container
        .read(appearanceProvider.notifier)
        .setOccasionThemes(enabled: false);
    await settle(tester);
    expect(tokens().occasion, isNull);

    phone.container.read(routerProvider).go('/occasions/birthday-nora');
    await settle(tester);
    expect(tokens().occasion, isNull);
    phone.container
        .read(appearanceProvider.notifier)
        .setOccasionThemes(enabled: true);
    await settle(tester);
    expect(tokens().occasion?.id, 'birthday');
  }, size: tall);

  screenTest('un cumpleaños enseña la edad y sus días', (tester, phone) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    phone.container.read(routerProvider).go('/occasions/birthday-nora');
    await settle(tester);
    expect(find.text('Cumpleaños de Nora'), findsOneWidget);
    // La edad es la que cumple en esa celebración, no la de hoy.
    expect(find.text('12 de junio de 2027 · Nora, 5 años'), findsOneWidget);
    expect(find.text('215'), findsOneWidget);
    expect(find.text('días para el cumpleaños de Nora'), findsOneWidget);
    // Sin regalos, una sola frase (y el «+» flotante), sin contadores vacíos.
    expect(
      find.text('Todavía no hay regalos para esta ocasión.'),
      findsOneWidget,
    );
    // Un regalo nuevo desde la ocasión ya lleva la ocasión y la persona.
    await tester.tap(find.byType(FloatingActionButton));
    await settle(tester);
    final dropdowns = find.byType(PickerField<String>);
    expect(
      find.descendant(of: dropdowns.at(0), matching: find.text('Nora')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: dropdowns.at(2),
        matching: find.text('Cumpleaños de Nora 2027'),
      ),
      findsOneWidget,
    );
  }, size: tall);

  screenTest('el presupuesto cuenta solo lo que paga la casa', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await setBudgets(tester, phone, {'seed-santa': 15000, 'seed-kings': 30000});
    await pumpRegalos(tester, phone);
    await openOccasions(tester);
    await tapText(tester, 'Presupuesto de la casa');
    expect(
      find.textContaining('Puedes poner un presupuesto en cada ocasión'),
      findsOneWidget,
    );
    expect(find.text(eur('450 €')), findsWidgets); // presupuesto
    // Solo las ocasiones con presupuesto; los 24 € de Tió van aparte.
    expect(find.text(eur('145,49 €')), findsWidgets); // gastado
    expect(
      find.text(eur('304,51 €')),
      findsWidgets,
    ); // queda (y si compras lo que falta)
    expect(
      find.text(
        eur(
          'Además, la casa ha gastado 24 € fuera de las ocasiones con presupuesto.',
        ),
      ),
      findsOneWidget,
    );
    expect(find.text('Disponible'), findsOneWidget);
    // Los 180 € de los yayos son un regalo, no un gasto de la casa.
    expect(find.textContaining('180'), findsNothing);
    expect(find.text('Por persona'), findsOneWidget);
    expect(find.text('Por ocasión'), findsOneWidget);
    expect(find.text('Aritz'), findsOneWidget);
    expect(
      find.bySemanticsLabel(
        RegExp(RegExp.escape(eur('Gastado: 73,99 € de 79 €'))),
      ),
      findsOneWidget,
    );
  }, size: tall);

  screenTest('sin nada que pague la casa, el presupuesto lo explica', (
    tester,
    phone,
  ) async {
    await bareFamily(tester, phone);
    await pumpRegalos(tester, phone);
    phone.container.read(routerProvider).go('/occasions/budget');
    await settle(tester);
    expect(
      find.textContaining('Activa «Cuenta como gasto de casa»'),
      findsOneWidget,
    );
  });

  screenTest(
    'la guirnalda sale en la lista y en la cabecera, y se apaga con los '
    'temas',
    (tester, phone) async {
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      await openOccasions(tester);
      // Tió, Navidad, Reyes y tres cumpleaños: seis guirnaldas.
      expect(find.byType(OccasionGarland), findsNWidgets(6));
      final motifs = tester
          .widgetList<OccasionGarland>(find.byType(OccasionGarland))
          .map((g) => g.motif)
          .toSet();
      expect(motifs, GarlandMotif.values.toSet());
      // En la lista mide 24 con iconos de 18.
      final first = tester.widget<OccasionGarland>(
        find.byType(OccasionGarland).first,
      );
      expect(first.height, 24);
      expect(first.iconSize, 18);

      await tapText(tester, 'Reyes 2027');
      expect(find.byType(OccasionGarland), findsOneWidget);
      final header = tester.widget<OccasionGarland>(
        find.byType(OccasionGarland),
      );
      expect(header.motif, GarlandMotif.kings);
      expect(header.height, 28);
      expect(header.iconSize, 22);

      phone.container
          .read(appearanceProvider.notifier)
          .setOccasionThemes(enabled: false);
      await settle(tester);
      expect(find.byType(OccasionGarland), findsNothing);
    },
    size: tall,
  );
}
