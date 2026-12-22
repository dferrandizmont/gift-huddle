// «Ver la lista de…» desde las hojas de Reparto con las animaciones del sistema
// quitadas (QA 1.0.16, B1): la ruta de la hoja se quedaba abierta e invisible
// encima de la lista y la app no respondía.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/family/presentation/reparto_person_sheet.dart';
import 'package:regalos/features/family/presentation/reparto_sheet.dart';
import 'package:regalos/features/gifts/presentation/person_list_screen.dart';

import '../helpers/screens.dart';
import 'family_grid_test.dart' show openFamily;

void main() {
  Future<void> openGrid(WidgetTester tester, dynamic phone) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    await openFamily(tester);
  }

  void removeAnimations(WidgetTester tester) {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
  }

  Future<void> openPersonSheet(WidgetTester tester) async {
    await tester.tap(find.bySemanticsLabel('Abrir la ficha de Aritz').first);
    await settle(tester);
    expect(find.byKey(kRepartoSheetKey), findsOneWidget);
    expect(
      MediaQuery.of(tester.element(find.byKey(kRepartoSheetKey)))
          .disableAnimations,
      isTrue,
    );
  }

  /// La hoja ya no está, se ve la lista y «atrás» vuelve al reparto, que
  /// responde.
  Future<void> expectListThenGrid(WidgetTester tester) async {
    expect(find.byKey(kRepartoSheetKey), findsNothing);
    expect(find.byType(PersonListScreen), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(PersonListScreen), findsNothing);
    expect(find.byKey(kRepartoSheetKey), findsNothing);
    await tester.tap(find.bySemanticsLabel('Abrir la ficha de Aritz').first);
    await settle(tester);
    expect(find.byKey(kRepartoSheetKey), findsOneWidget);
    expect(tester.takeException(), isNull);
  }

  screenTest(
    'sin animaciones, «Ver la lista de…» desde la ficha de una persona '
    'cierra la hoja y la app responde',
    (tester, phone) async {
      removeAnimations(tester);
      await openGrid(tester, phone);
      await openPersonSheet(tester);
      await tester.tap(find.text('Ver la lista de Aritz'));
      await settle(tester);
      await expectListThenGrid(tester);
    },
    size: const Size(390, 844),
  );

  screenTest('sin animaciones, el fundido de salida no vuelve a montar el '
      'contenido de la ficha', (tester, phone) async {
    removeAnimations(tester);
    await openGrid(tester, phone);
    await openPersonSheet(tester);
    final before = tester.element(find.byType(RepartoPersonSheet));
    await tester.tapAt(const Offset(195, 20));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 4));
    expect(before.mounted, isTrue);
    expect(tester.element(find.byType(RepartoPersonSheet)), same(before));
    await settle(tester);
    expect(find.byKey(kRepartoSheetKey), findsNothing);
  }, size: const Size(390, 844));

  screenTest('sin animaciones, «atrás», un toque fuera y un segundo toque '
      'mientras se cierra no quitan otra pantalla', (tester, phone) async {
    removeAnimations(tester);
    await openGrid(tester, phone);
    await openPersonSheet(tester);
    final open = tester.getCenter(find.text('Ver la lista de Aritz'));
    await tester.tapAt(open);
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.tapAt(const Offset(195, 20));
    await tester.tapAt(open);
    await settle(tester);
    // Una sola lista abierta: un «atrás» vuelve al reparto.
    await expectListThenGrid(tester);
  }, size: const Size(390, 844));

  screenTest('tocar «Ver la lista de…» con la hoja todavía creciendo también '
      'la cierra', (tester, phone) async {
    await openGrid(tester, phone);
    await tester.tap(find.bySemanticsLabel('Abrir la ficha de Aritz').first);
    await tester.pump();
    // A medio crecer: el contenido ya se ve y se toca.
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.hasRunningAnimations, isTrue);
    await tester.tap(find.text('Ver la lista de Aritz'));
    await settle(tester);
    await expectListThenGridNormal(tester);
  }, size: const Size(390, 844));

  screenTest('sin animaciones, «Ver la lista de…» desde una celda sigue '
      'cerrando la hoja', (tester, phone) async {
    removeAnimations(tester);
    await openGrid(tester, phone);
    await tester.tap(
      find.bySemanticsLabel(RegExp('^Nosotros para Aritz: 2 regalos')),
    );
    await settle(tester);
    await tester.tap(find.text('Ver la lista de Aritz'));
    await settle(tester);
    await expectListThenGrid(tester);
  }, size: const Size(390, 844));
}

Future<void> expectListThenGridNormal(WidgetTester tester) async {
  expect(find.byKey(kRepartoSheetKey), findsNothing);
  expect(find.byType(PersonListScreen), findsOneWidget);
  await tester.binding.handlePopRoute();
  await settle(tester);
  expect(find.byType(PersonListScreen), findsNothing);
  expect(find.byKey(kRepartoSheetKey), findsNothing);
}
