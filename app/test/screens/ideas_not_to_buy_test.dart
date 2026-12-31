// Una idea no es una compra pendiente en ningún recuento de «comprados»: las
// rayas de Personas, las tarjetas de cuenta atrás, la ficha de la ocasión, la
// rejilla de Reparto y el filtro «Falta comprar». Con de los dos, «1 de 2
// comprados · 1 idea»; con solo ideas, «2 ideas» y sin barra.
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/widgets/budget_meter.dart';
import 'package:regalos/core/widgets/gift_segments.dart';

import '../helpers/memory_stores.dart';
import '../helpers/mixed_ideas.dart';
import '../helpers/screens.dart';

final _november = Clock.fixed(DateTime(2026, 11, 2, 10));

Finder _person(String name) =>
    find.bySemanticsLabel(RegExp('^${RegExp.escape(name)}\\. '));

Finder _segments(String name) =>
    find.descendant(of: _person(name), matching: find.byType(GiftSegments));

/// La barra de una celda de la rejilla, que es privada.
final _bar = find.byWidgetPredicate(
  (w) => w.runtimeType.toString() == '_ProgressBar',
);

Finder _cell(String person) =>
    find.bySemanticsLabel(RegExp('^Nosotros para $person: '));

void main() {
  void mixed(
    String description,
    Future<void> Function(WidgetTester tester, FakePhone phone) body, {
    Map<String, Object> prefs = const <String, Object>{},
  }) {
    screenTest(
      description,
      (tester, phone) async {
        await withClock(_november, () async {
          await seedMixedIdeas(tester, phone);
          await pumpRegalos(tester, phone);
          await body(tester, phone);
        });
      },
      size: const Size(390, 1500),
      prefs: prefs,
    );
  }

  mixed('Personas: las rayas no cuentan las ideas', (tester, phone) async {
    final leo = tester.widget<GiftSegments>(_segments('Leo'));
    expect((leo.done, leo.total), (1, 2));
    final aritz = tester.widget<GiftSegments>(_segments('Aritz'));
    expect((aritz.done, aritz.total), (2, 2));
    // Solo ideas: se dice cuántas y no hay rayas.
    expect(_segments('Nora'), findsNothing);
    expect(find.bySemanticsLabel(loose('3 ideas')), findsWidgets);
  });

  mixed(
    'Personas: las rayas no cuentan las ideas con Víspera',
    (tester, phone) async {
      final leo = tester.widget<GiftSegments>(_segments('Leo'));
      expect((leo.done, leo.total), (1, 2));
      final aritz = tester.widget<GiftSegments>(_segments('Aritz'));
      expect((aritz.done, aritz.total), (2, 2));
      // Solo ideas: se dice cuántas y no hay rayas.
      expect(_segments('Nora'), findsNothing);
      expect(find.bySemanticsLabel(loose('3 ideas')), findsWidgets);
    },
    prefs: const <String, Object>{
      'appearance.visperaUnlocked': true,
      'appearance.accent': 'vispera',
    },
  );

  mixed('las tarjetas de cuenta atrás cuentan las ideas aparte', (
    tester,
    phone,
  ) async {
    expect(
      find.textContaining(loose('2 de 3 comprados · 4 ideas')),
      findsOneWidget,
    );
    expect(find.textContaining('de 7'), findsNothing);
    await tester.drag(find.byType(PageView), const Offset(-900, 0));
    await settle(tester);
    expect(find.textContaining('0 de 1'), findsNothing);
    expect(find.textContaining(loose('1 idea')), findsWidgets);
  });

  mixed(
    'la ficha de la ocasión: barra sin ideas y, con solo ideas, el número',
    (tester, phone) async {
      phone.container.read(routerProvider).go('/occasions/$kPartyId');
      await settle(tester);
      final bars = tester
          .widgetList<BudgetBar>(find.byType(BudgetBar))
          .toList();
      expect([for (final b in bars) b.fraction], unorderedEquals([0.5, 1.0]));
      expect(
        find.bySemanticsLabel(loose('1 de 2 regalos comprados · 1 idea')),
        findsOneWidget,
      );
      expect(
        find.bySemanticsLabel(loose('1 de 1 regalo comprado · 1 idea')),
        findsOneWidget,
      );
      expect(find.text('2\u00a0ideas'), findsOneWidget);
    },
  );

  mixed('Reparto: la celda no cuenta las ideas', (tester, phone) async {
    await tapText(tester, 'Reparto');
    final leo = find.descendant(of: _cell('Leo'), matching: _bar);
    expect((tester.widget(leo) as dynamic).fraction, 0.5);
    // Solo ideas: ni barra ni «algo pendiente».
    expect(find.descendant(of: _cell('Nora'), matching: _bar), findsNothing);
    expect(
      find.bySemanticsLabel(RegExp(r'^Nosotros para Nora: .*3\sideas')),
      findsOneWidget,
    );
    // Lo suyo comprado y una idea: está todo comprado.
    expect(find.descendant(of: _cell('Aritz'), matching: _bar), findsNothing);
    expect(
      find.bySemanticsLabel(RegExp(r'^Nosotros para Aritz: .*todo comprado')),
      findsOneWidget,
    );
  });

  mixed('el filtro «Falta comprar» no enseña las ideas', (tester, phone) async {
    phone.container.read(routerProvider).go('/people/leo');
    await settle(tester);
    expect(find.text('Peonza'), findsOneWidget);
    await tapText(tester, 'Falta comprar');
    expect(find.text('Puzle'), findsOneWidget);
    expect(find.text('Peonza'), findsNothing);
  });
}
