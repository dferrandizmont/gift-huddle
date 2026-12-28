import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/deliveries/presentation/delivery_review_sheet.dart';
import 'package:regalos/features/family/application/deliveries.dart';

import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';
import 'delivery_fakes.dart';

/// Abre la hoja sobre la app montada.
Future<void> openSheet(WidgetTester tester, FakePhone phone) async {
  await seedSample(tester, phone);
  await pumpRegalos(tester, phone);
  final context = tester.element(find.byType(Scaffold).last);
  openDeliveryReview(context);
  await settle(tester);
}

Finder get markButton => find.byKey(const ValueKey<String>('delivery-mark'));

bool enabled(WidgetTester tester) =>
    tester.widget<FilledButton>(markButton).onPressed != null;

Future<void> tapKey(WidgetTester tester, String key) async {
  final finder = find.byKey(ValueKey<String>(key));
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await settle(tester);
}

void main() {
  setUpAll(loadInter);
  final service = FakeDeliveries();
  setUp(() {
    service
      ..delivered.clear()
      ..undone = 0
      ..fails = false
      ..undoResult = (restored: 0, kept: 0);
  });

  List<DeliverySection> sections = [tioSection()];
  setUp(() => sections = [tioSection()]);

  final overrides = deliveryOverrides(service: service, review: () => sections);

  screenTest('un doble toque marca una vez y no cierra la pantalla de debajo', (
    tester,
    phone,
  ) async {
    await openSheet(tester, phone);
    // Los dos toques, antes de que se pinte nada, y por la capa de
    // accesibilidad: esa no pasa por el bloqueo de toques del Navigator.
    final node = tester.getSemantics(markButton);
    final owner = node.owner!;
    owner.performAction(node.id, SemanticsAction.tap);
    owner.performAction(node.id, SemanticsAction.tap);
    await settle(tester);
    expect(service.delivered, hasLength(1));
    expect(markButton, findsNothing);
    expect(find.text('Ocasiones'), findsWidgets);
    expect(find.text('Deshacer'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, overrides: overrides);

  screenTest('marca lo comprado y envuelto, y se puede deshacer', (
    tester,
    phone,
  ) async {
    await openSheet(tester, phone);
    // Dentro de la hoja: la tarjeta de Personas, que queda detrás, lo dice
    // también.
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('delivery-list')),
        matching: find.text('Tió · 24 de diciembre de 2025'),
      ),
      findsOneWidget,
    );
    expect(find.text('Marcar 2 como entregados'), findsOneWidget);
    // A la vista, corto; el lector de pantalla dice qué se cuenta.
    expect(
      find.descendant(
        of: find.byKey(
          const ValueKey<String>('delivery-section-seed-tio-2025'),
        ),
        matching: find.text('2 de 2'),
      ),
      findsOneWidget,
    );
    expect(find.bySemanticsLabel(RegExp('2 de 2 marcados')), findsOneWidget);
    expect(find.text('Lo ha reservado otra persona'), findsOneWidget);
    expect(
      find.text(
        '1 regalo figura como comprado. Desmárcalo si todavía está en camino.',
      ),
      findsOneWidget,
    );

    await tester.tap(markButton);
    await settle(tester);
    expect(service.delivered, [
      {'d1', 'd2'},
    ]);
    expect(find.text('2 regalos entregados'), findsOneWidget);

    service.undoResult = (restored: 1, kept: 1);
    await tester.tap(find.text('Deshacer'));
    await settle(tester);
    expect(service.undone, 1);
    expect(
      find.text('Se ha deshecho 1. Los demás tienen cambios más recientes.'),
      findsOneWidget,
    );
  }, overrides: overrides);

  screenTest('las casillas de grupo y el botón sin nada marcado', (
    tester,
    phone,
  ) async {
    await openSheet(tester, phone);
    await tapKey(tester, 'delivery-select-all');
    expect(enabled(tester), isFalse);
    expect(find.text('Marcar como entregados'), findsOneWidget);
    expect(find.text('Se queda pendiente'), findsOneWidget);

    // «Seleccionar todos» no toca lo que está sin comprar.
    await tapKey(tester, 'delivery-select-all');
    expect(find.text('Marcar 2 como entregados'), findsOneWidget);

    // «Sin comprar e ideas» tiene su propia casilla.
    await tapKey(tester, 'delivery-rest-seed-tio-2025');
    expect(find.text('Marcar 3 como entregados'), findsOneWidget);

    await tapKey(tester, 'delivery-row-d1');
    expect(find.text('Marcar 2 como entregados'), findsOneWidget);
    // A la vista, corto; el lector de pantalla dice qué se cuenta.
    expect(
      find.descendant(
        of: find.byKey(
          const ValueKey<String>('delivery-section-seed-tio-2025'),
        ),
        matching: find.text('1 de 2'),
      ),
      findsOneWidget,
    );
    expect(find.bySemanticsLabel(RegExp('1 de 2 marcados')), findsOneWidget);
    await tapKey(tester, 'delivery-section-seed-tio-2025');
    expect(find.text('Marcar 3 como entregados'), findsOneWidget);

    await tester.tap(markButton);
    await settle(tester);
    expect(service.delivered, [
      {'d1', 'd2', 'd4'},
    ]);
  }, overrides: overrides);

  screenTest('lo que desaparece con la hoja abierta sale sin decir nada', (
    tester,
    phone,
  ) async {
    await openSheet(tester, phone);
    final full = sections.single;
    sections = [
      DeliverySection(
        edition: full.edition,
        occasion: full.occasion,
        date: full.date,
        people: [
          (person: kAritz, rows: [full.people.first.rows.first]),
        ],
        notBought: const [],
      ),
    ];
    phone.container.invalidate(deliveryReviewProvider);
    await settle(tester);
    expect(find.text('Tren de madera'), findsNothing);
    expect(find.text('Marcar 1 como entregado'), findsOneWidget);
    await tester.tap(markButton);
    await settle(tester);
    expect(service.delivered, [
      {'d1'},
    ]);
  }, overrides: overrides);

  screenTest('si no se puede guardar, lo dice', (tester, phone) async {
    service.fails = true;
    await openSheet(tester, phone);
    await tester.tap(markButton);
    await settle(tester);
    expect(
      find.text('No se ha podido guardar. Inténtalo de nuevo.'),
      findsOneWidget,
    );
  }, overrides: overrides);

  screenTest(
    'con la letra al 200 % y apaisado no se desborda',
    (tester, phone) async {
      await openSheet(tester, phone);
      expect(tester.takeException(), isNull);
      await tester.drag(
        find.byKey(const ValueKey<String>('delivery-list')),
        const Offset(0, -600),
      );
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(markButton, findsOneWidget);
    },
    size: const Size(844, 390),
    textScale: 2,
    brightness: Brightness.dark,
    overrides: overrides,
  );
}
