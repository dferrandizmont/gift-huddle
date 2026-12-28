// El bloque «Deseos sin coger» de la lista de otra persona: con seis deseos
// libres o más en una ocasión van aparte, tras los regalos.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/wish.dart';
import 'package:regalos/core/sync/wish_plan.dart';
import 'package:regalos/core/widgets/gift_row.dart';
import 'package:regalos/core/widgets/section_header.dart';
import 'package:regalos/core/widgets/wish_row.dart';
import 'package:regalos/features/family/application/family_providers.dart';
import 'package:regalos/features/gifts/presentation/person_list_screen.dart';

import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';

/// Los deseos que alguien ha cogido durante la prueba, por id, con el id de su
/// plan (el regalo que pasa a ser).
class _Claims extends Notifier<Map<String, String>> {
  @override
  Map<String, String> build() => const {};

  void claim(String wish, String plan) => state = {...state, wish: plan};
}

final _claims = NotifierProvider<_Claims, Map<String, String>>(_Claims.new);

Wish _wish(int i, {String? occasion = 'seed-kings'}) => Wish(
  id: 'w$i',
  recipientId: 'nora',
  authorPersonId: 'nora',
  suggested: false,
  title: 'Deseo número $i',
  year: 2026,
  occasionId: occasion,
);

List<Override> _overrides(
  int count, {
  String reader = 'aritz',
  String? occasion = 'seed-kings',
}) {
  final wishes = [
    for (var i = 1; i <= count; i++) _wish(i, occasion: occasion),
  ];
  return [
    wishReaderProvider.overrideWithValue(reader),
    visibleWishesForProvider.overrideWith(
      (ref, person) => person == 'nora' ? wishes : const <Wish>[],
    ),
    wishPlanRowsProvider.overrideWith((ref, person) {
      final claims = ref.watch(_claims);
      // En el móvil de la propia persona no hay filas de planes.
      if (person != 'nora' || reader == 'nora') return const <WishPlanRow>[];
      return [
        for (final w in wishes)
          WishPlanRow(
            recipientId: 'nora',
            sourceWishId: w.id,
            state: claims.containsKey(w.id)
                ? WishPlanState.claimed
                : WishPlanState.available,
            plans: [
              if (claims[w.id] case final plan?)
                WishPlan(
                  planId: plan,
                  recipientId: 'nora',
                  sourceWishId: w.id,
                  claimantPersonId: 'aritz',
                  title: w.title,
                  status: GiftStatus.decided,
                  giverId: 'us',
                ),
            ],
            wish: w,
          ),
      ];
    }),
  ];
}

/// Alguien coge el deseo [i]: pasa a ser un regalo de Reyes de Nora.
Future<void> _claim(WidgetTester tester, FakePhone phone, int i) async {
  await driveAsync(
    tester,
    () => familyOf(phone).upsertGift(
      Gift(
        id: 'plan$i',
        recipientId: 'nora',
        title: _wish(i).title,
        occasionId: 'seed-kings',
        giverId: 'us',
        status: GiftStatus.decided,
        rawStatus: GiftStatus.decided.name,
        surprise: false,
        year: 2026,
      ),
    ),
  );
  phone.container.read(_claims.notifier).claim('w$i', 'plan$i');
  await settle(tester);
}

Future<void> _openNora(WidgetTester tester, FakePhone phone) async {
  await seedSample(tester, phone);
  await pumpRegalos(tester, phone);
  await tapText(tester, 'Nora');
}

final Finder _heading = find.byWidgetPredicate(
  (w) => w is SectionHeader && w.title == 'Deseos sin coger',
);

int _count(WidgetTester tester) =>
    tester.widget<SectionHeader>(_heading).count!;

double _top(WidgetTester tester, String text) =>
    tester.getTopLeft(find.text(text).first).dy;

// La lista alta, para que se construyan todas las filas.
const _tall = Size(390, 2000);

/// El de Reyes: el de Navidad, con el mismo nombre, va antes.
double _topOfKings(WidgetTester tester) =>
    tester.getTopLeft(find.text('Puzle de 48 piezas').last).dy;

void main() {
  screenTest(
    'con seis deseos libres van aparte, tras los regalos',
    size: _tall,
    overrides: _overrides(6),
    (tester, phone) async {
      await _openNora(tester, phone);

      expect(_heading, findsOneWidget);
      expect(_count(tester), 6);
      final heading = _top(tester, 'Deseos sin coger');
      // Los regalos de Reyes, arriba aunque por orden alfabético fueran
      // después de los deseos.
      expect(_topOfKings(tester), lessThan(heading));
      for (var i = 1; i <= 6; i++) {
        expect(_top(tester, 'Deseo número $i'), greaterThan(heading));
      }
      // Las filas de deseo son las de siempre.
      expect(find.byType(WishRow), findsNWidgets(6));
      // El subrótulo es una cabecera para el lector de pantalla.
      final node = tester.getSemantics(find.text('Deseos sin coger'));
      expect(node.flagsCollection.isHeader, isTrue);
    },
  );

  // Un deseo de una ocasión que ya no existe cuenta como «Sin ocasión».
  for (final occasion in const [null, 'borrada']) {
    screenTest(
      '«Sin ocasión» también los junta (ocasión: $occasion)',
      size: _tall,
      overrides: _overrides(6, occasion: occasion),
      (tester, phone) async {
        await _openNora(tester, phone);

        expect(_count(tester), 6);
        final heading = _top(tester, 'Deseos sin coger');
        expect(_top(tester, 'Sin ocasión'), lessThan(heading));
        for (var i = 1; i <= 6; i++) {
          expect(_top(tester, 'Deseo número $i'), greaterThan(heading));
        }
      },
    );
  }

  screenTest(
    'con cinco no hay bloque: deseos y regalos por orden alfabético',
    size: _tall,
    overrides: _overrides(5),
    (tester, phone) async {
      await _openNora(tester, phone);

      expect(_heading, findsNothing);
      expect(_top(tester, 'Deseo número 1'), lessThan(_topOfKings(tester)));
    },
  );

  screenTest(
    'al coger uno pasa a los regalos y el bloque se queda hasta salir',
    size: _tall,
    overrides: _overrides(6),
    (tester, phone) async {
      await _openNora(tester, phone);

      await _claim(tester, phone, 3);

      expect(_heading, findsOneWidget);
      expect(_count(tester), 5);
      expect(find.byType(WishRow), findsNWidgets(5));
      expect(find.widgetWithText(GiftRow, 'Deseo número 3'), findsOneWidget);
      expect(
        _top(tester, 'Deseo número 3'),
        lessThan(_top(tester, 'Deseos sin coger')),
      );

      // Al salir y volver, con cinco, la lista es la de siempre.
      await tester.tap(find.bySemanticsLabel('Volver a Personas'));
      await settle(tester);
      expect(find.byType(PersonListScreen), findsNothing);
      await tapText(tester, 'Nora');
      expect(_heading, findsNothing);
      expect(find.byType(WishRow), findsNWidgets(5));
    },
  );

  screenTest('vacío, el bloque se va', size: _tall, overrides: _overrides(6), (
    tester,
    phone,
  ) async {
    await _openNora(tester, phone);

    for (var i = 1; i <= 6; i++) {
      await _claim(tester, phone, i);
    }

    expect(_heading, findsNothing);
    expect(find.byType(WishRow), findsNothing);
  });

  screenTest(
    'en la lista de la propia persona no hay bloque',
    size: _tall,
    overrides: _overrides(8, reader: 'nora'),
    (tester, phone) async {
      await _openNora(tester, phone);

      expect(find.byType(WishRow), findsNWidgets(8));
      expect(_heading, findsNothing);
    },
  );
}
