// Segunda ronda de interfaz, bloque A: quién compra y quién puede marcar en
// «Pendiente de comprar», el total estimado de Reparto y la ficha que ya no
// existe al guardar.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:regalos/app/router.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/wish.dart';
import 'package:regalos/core/sync/wish_plan.dart';
import 'package:regalos/core/widgets/choice_grid.dart';
import 'package:regalos/core/widgets/status_checkbox.dart';
import 'package:regalos/features/family/application/family_providers.dart';
import 'package:regalos/features/family/presentation/reparto_grid.dart';
import 'package:regalos/features/family/presentation/reparto_sheet.dart'
    show kRepartoSheetKey;

import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart' show FakePhone;
import '../helpers/screens.dart';
import 'family_grid_test.dart' show openFamily;

const _wish = Wish(
  id: 'wbike',
  recipientId: 'nora',
  authorPersonId: 'nora',
  suggested: false,
  title: 'Bicicleta roja',
  year: 2026,
);

const _plan = WishPlan(
  planId: 'p1',
  recipientId: 'nora',
  sourceWishId: 'wbike',
  claimantPersonId: 'aritz',
  title: 'Bicicleta roja',
  status: GiftStatus.decided,
  giverId: 'us',
);

/// Un deseo de Nora que ha cogido Aritz, visto desde el móvil de [reader].
List<Override> _claimed(String reader) => [
  wishReaderProvider.overrideWithValue(reader),
  visibleWishesForProvider.overrideWith(
    (ref, person) => person == 'nora' ? const [_wish] : const <Wish>[],
  ),
  wishPlanRowsProvider.overrideWith(
    (ref, person) => person == 'nora'
        ? [
            const WishPlanRow(
              recipientId: 'nora',
              sourceWishId: 'wbike',
              state: WishPlanState.claimed,
              plans: [_plan],
              wish: _wish,
            ),
          ]
        : const <WishPlanRow>[],
  ),
  projectedPlansByWishProvider.overrideWithValue(const {
    'wbike': [_plan],
  }),
];

Gift _gift(
  String id,
  String recipient,
  String title, {
  String giver = 'us',
  String occasion = 'seed-kings',
  GiftStatus status = GiftStatus.decided,
  int? planned,
  int? actual,
}) => Gift(
  id: id,
  recipientId: recipient,
  title: title,
  giverId: giver,
  occasionId: occasion,
  status: status,
  rawStatus: status.name,
  plannedCents: planned,
  actualCents: actual,
  surprise: false,
  year: 2026,
);

Future<void> _seed(
  WidgetTester tester,
  FakePhone phone,
  List<Gift> gifts,
) async {
  await seedSample(tester, phone);
  await tester.runAsync(() async {
    for (final g in gifts) {
      await familyOf(phone).upsertGift(g);
    }
  });
  await pumpRegalos(tester, phone);
}

Future<void> _openKings(WidgetTester tester, FakePhone phone) async {
  phone.container.read(routerProvider).go('/occasions/seed-kings');
  await settle(tester);
}

Future<GiftStatus> _status(
  WidgetTester tester,
  FakePhone phone,
  String id,
) async => (await familyState(
  tester,
  phone,
)).view.gifts.firstWhere((g) => g.id == id).status;

/// La casilla de la fila de compra de «Bicicleta roja».
Finder _buyCircle() => find.ancestor(
  of: find.byKey(const ValueKey<String>('occasion-buyer-p1')),
  matching: find.byType(Row),
);

void main() {
  setUpAll(loadInter);

  group('«Pendiente de comprar»', () {
    const tall = Size(390, 1800);

    screenTest(
      'un deseo cogido por otra persona dice quién y no se puede marcar',
      (tester, phone) async {
        await _seed(tester, phone, [_gift('p1', 'nora', 'Bicicleta roja')]);
        await _openKings(tester, phone);

        final buyer = find.byKey(const ValueKey<String>('occasion-buyer-p1'));
        expect(tester.widget<Text>(buyer).data, 'Lo ha cogido Aritz');
        expect(
          find.bySemanticsLabel('Marcar como comprado: Bicicleta roja'),
          findsNothing,
        );
        // La casilla solo enseña el estado: ni toque ni pulsación larga.
        final box = tester.widget<StatusCheckbox>(
          find
              .descendant(
                of: _buyCircle().last,
                matching: find.byType(StatusCheckbox),
              )
              .first,
        );
        expect(box.onTap, isNull);
        expect(box.onLongPress, isNull);
        // Mantener pulsado no abre el selector de estado: es un toque más en
        // la fila, que sigue abriendo el regalo (aquí, el plan del deseo).
        await tester.longPress(buyer);
        await settle(tester);
        expect(find.text('Deseo cogido'), findsOneWidget);
        expect(await _status(tester, phone, 'p1'), GiftStatus.decided);
        expect(tester.takeException(), isNull);
      },
      size: tall,
      overrides: _claimed('leo'),
    );

    screenTest(
      'quien lo cogió sí lo marca',
      (tester, phone) async {
        await _seed(tester, phone, [_gift('p1', 'nora', 'Bicicleta roja')]);
        await _openKings(tester, phone);
        expect(find.text('Lo has cogido tú'), findsWidgets);
        expect(
          find.bySemanticsLabel('Marcar como comprado: Bicicleta roja'),
          findsOneWidget,
        );
      },
      size: tall,
      overrides: _claimed('aritz'),
    );

    screenTest(
      'un regalo dice quién regala si no es «Nosotros»',
      (tester, phone) async {
        await _seed(tester, phone, [_gift('own', 'leo', 'Peonza')]);
        await _openKings(tester, phone);
        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey<String>('occasion-buyer-g4')),
              )
              .data,
          'Quién regala: Yayos de Terrassa',
        );
        expect(
          find.byKey(const ValueKey<String>('occasion-buyer-own')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
      size: tall,
    );

    for (final (name, size, scale) in [
      ('letra al 200 %', const Size(360, 800), 2.0),
      ('horizontal', const Size(844, 390), 1.0),
      ('horizontal y letra al 200 %', const Size(844, 390), 2.0),
    ]) {
      screenTest(
        'la línea de quién compra no desborda con $name',
        (tester, phone) async {
          await _seed(tester, phone, [_gift('p1', 'nora', 'Bicicleta roja')]);
          await _openKings(tester, phone);
          await tester.scrollUntilVisible(
            find.byKey(const ValueKey<String>('occasion-buyer-p1')),
            150,
            scrollable: find.byType(Scrollable).first,
          );
          expect(tester.takeException(), isNull);
        },
        size: size,
        textScale: scale,
        overrides: _claimed('leo'),
      );
    }
  });

  screenTest(
    'lista de la persona: el regalo de un deseo cogido por otra persona no '
    'cambia de estado',
    (tester, phone) async {
      await _seed(tester, phone, [_gift('p1', 'nora', 'Bicicleta roja')]);
      await tester.ensureVisible(find.text('Nora').first);
      await tapText(tester, 'Nora');
      await tester.scrollUntilVisible(
        find.text('Bicicleta roja'),
        150,
        scrollable: find.byType(Scrollable).last,
      );
      expect(
        find.bySemanticsLabel(
          RegExp('Cambiar estado de Bicicleta roja'),
        ),
        findsNothing,
      );
      await tester.longPress(find.text('Bicicleta roja'));
      await settle(tester);
      expect(find.byType(ChoiceGrid), findsNothing);
      // Los demás regalos siguen como siempre.
      expect(
        find.bySemanticsLabel(RegExp('Cambiar estado de Cocinita')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
    size: const Size(390, 1800),
    overrides: _claimed('leo'),
  );

  group('Reparto: total estimado', () {
    screenTest(
      'la hoja de la celda suma regalo a regalo y el pie dice que es estimado',
      (tester, phone) async {
        await _seed(tester, phone, [
          _gift('a', 'leo', 'Peonza', giver: 'pere', planned: 4000),
          _gift(
            'b',
            'leo',
            'Cometa',
            giver: 'pere',
            status: GiftStatus.bought,
            actual: 1800,
          ),
        ]);
        await openFamily(tester);
        expect(find.text('Total estimado'), findsOneWidget);
        expect(
          find.bySemanticsLabel(RegExp(r'^Total estimado\n')),
          findsOneWidget,
        );
        await tester.tap(
          find.bySemanticsLabel(RegExp('Tío Pere para Leo')),
        );
        await settle(tester);
        expect(
          find.descendant(
            of: find.byKey(kRepartoSheetKey),
            matching: find.textContaining(RegExp(r'58\s€')),
          ),
          findsOneWidget,
        );
      },
      size: const Size(390, 1500),
    );

    screenTest(
      'un 0 € es un precio, no «sin precio»',
      (tester, phone) async {
        await _seed(tester, phone, [
          _gift('a', 'leo', 'Peonza', giver: 'pere', actual: 0),
        ]);
        await openFamily(tester);
        final cell = find.bySemanticsLabel(RegExp('Tío Pere para Leo'));
        expect(tester.getSemantics(cell).label, matches(RegExp(r'0\s€')));
        await tester.tap(cell);
        await settle(tester);
        expect(
          find.descendant(
            of: find.byKey(kRepartoSheetKey),
            matching: find.textContaining(RegExp(r'0\s€ · toca')),
          ),
          findsOneWidget,
        );
      },
      size: const Size(390, 1500),
    );

    for (final (name, size, scale) in [
      ('letra al 200 %', const Size(360, 800), 2.0),
      ('horizontal y letra al 200 %', const Size(844, 390), 2.0),
    ]) {
      screenTest(
        'el pie no desborda con $name',
        (tester, phone) async {
          await _seed(tester, phone, const []);
          await openFamily(tester);
          await tester.scrollUntilVisible(
            find.text('Total estimado'),
            150,
            scrollable: find
                .byWidgetPredicate(
                  (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
                )
                .last,
          );
          expect(find.byType(RepartoGrid), findsWidgets);
          expect(tester.takeException(), isNull);
        },
        size: size,
        textScale: scale,
      );
    }
  });

  group('la ficha ya no existe al guardar', () {
    Future<void> openManage(WidgetTester tester, String section) async {
      await tester.tap(find.text('Ajustes').last);
      await settle(tester);
      await tester.ensureVisible(find.text(section).first);
      await tapText(tester, section);
    }

    Future<void> editFirst(WidgetTester tester, String name) async {
      await tester.tap(find.text(name).first);
      await settle(tester);
    }

    screenTest(
      'persona: se dice que no se ha guardado',
      (tester, phone) async {
        await _seed(tester, phone, const []);
        await openManage(tester, 'Personas');
        await editFirst(tester, 'Leo');
        await tester.enterText(find.byType(TextField).first, 'Leo pequeño');
        await driveAsync(tester, () => familyOf(phone).deleteRecipient('leo'));
        await tester.ensureVisible(find.text('Guardar'));
        await tapText(tester, 'Guardar');
        expect(find.text('«Leo» ya no está en la lista'), findsOneWidget);
        expect(
          find.text('Lo que habías cambiado no se ha guardado.'),
          findsOneWidget,
        );
        await tapText(tester, 'Entendido');
        expect(find.text('Leo pequeño'), findsNothing);
        expect(tester.takeException(), isNull);
      },
      size: const Size(390, 1500),
    );

    screenTest(
      'quién regala: se dice que no se ha guardado',
      (tester, phone) async {
        await _seed(tester, phone, const []);
        await openManage(tester, 'Quién regala');
        await editFirst(tester, 'Tío Pere');
        await tester.enterText(find.byType(TextField).first, 'Tío Pere y Ana');
        await driveAsync(tester, () => familyOf(phone).deleteGiver('pere'));
        await tester.ensureVisible(find.text('Guardar'));
        await tapText(tester, 'Guardar');
        expect(find.text('«Tío Pere» ya no está en la lista'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
      size: const Size(390, 1500),
    );
  });
}
