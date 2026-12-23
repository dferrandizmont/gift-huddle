import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/widgets/edge_swipe_back.dart';
import 'package:regalos/features/gifts/presentation/gift_editor_screen.dart';

import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';

// El gesto de volver de iOS (arrastrar desde el borde izquierdo) en el editor
// de regalos pasa por el mismo cierre que la flecha: con cambios sin guardar
// pregunta antes de descartarlos, y sin cambios cierra sin preguntar. En
// Android el gesto es el de volver del sistema y no hay franja.

const _libro = 'Libro de dinosaurios con solapas';
const _question = '¿Descartar los cambios?';
final _editor = find.byType(GiftEditorScreen);
final _title = find.widgetWithText(TextField, 'Regalo');

Future<void> _open(WidgetTester tester, FakePhone phone) async {
  await seedSample(tester, phone);
  await pumpRegalos(tester, phone);
  await tapText(tester, 'Aritz');
  await tapText(tester, _libro);
  expect(find.text('Editar regalo'), findsOneWidget);
}

/// Arrastra desde el borde izquierdo hacia la derecha, como el gesto de iOS.
Future<void> _edgeSwipe(WidgetTester tester) async {
  await tester.dragFrom(const Offset(4, 400), const Offset(220, 0));
  await settle(tester);
}

void main() {
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  group('iOS', () {
    screenTest('con cambios, el gesto pregunta y «Seguir editando» conserva '
        'lo escrito', (tester, phone) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      await _open(tester, phone);
      await tester.enterText(_title, 'Otro título');
      expect(find.byType(EdgeSwipeBack), findsOneWidget);
      await _edgeSwipe(tester);
      expect(find.text(_question), findsOneWidget);
      expect(_editor, findsOneWidget);
      await tapText(tester, 'Seguir editando');
      expect(find.text(_question), findsNothing);
      expect(_editor, findsOneWidget);
      expect(find.text('Otro título'), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    });

    screenTest('con cambios, «Descartar» cierra y no guarda nada', (
      tester,
      phone,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      await _open(tester, phone);
      await tester.enterText(_title, 'Otro título');
      await _edgeSwipe(tester);
      await tapText(tester, 'Descartar');
      expect(_editor, findsNothing);
      final titles = (await familyState(
        tester,
        phone,
      )).view.gifts.map((g) => g.title);
      expect(titles, contains(_libro));
      expect(titles, isNot(contains('Otro título')));
      debugDefaultTargetPlatformOverride = null;
    });

    screenTest('sin cambios, el gesto cierra sin preguntar', (
      tester,
      phone,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      await _open(tester, phone);
      await _edgeSwipe(tester);
      expect(find.text(_question), findsNothing);
      expect(_editor, findsNothing);
      debugDefaultTargetPlatformOverride = null;
    });

    screenTest('un arrastre corto o que no empieza en el borde no cierra', (
      tester,
      phone,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      await _open(tester, phone);
      await tester.dragFrom(const Offset(4, 400), const Offset(20, 0));
      await settle(tester);
      expect(_editor, findsOneWidget);
      await tester.dragFrom(const Offset(120, 120), const Offset(220, 0));
      await settle(tester);
      expect(_editor, findsOneWidget);
      expect(find.text(_question), findsNothing);
      debugDefaultTargetPlatformOverride = null;
    });
  });

  // Con la tarjeta centrada (iPad, iPhone apaisado) su borde queda lejos del de
  // la pantalla: desde el de la pantalla también pregunta (QA 1.0.16, N1).
  for (final (name, size) in const [
    ('iPad', Size(820, 1180)),
    ('iPad apaisado', Size(1180, 820)),
    ('iPhone apaisado', Size(844, 390)),
  ]) {
    for (final fromCard in const [false, true]) {
      screenTest(
        '$name: el gesto desde el borde de ${fromCard ? 'la tarjeta' : 'la '
                  'pantalla'} pregunta',
        (tester, phone) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
          await _open(tester, phone);
          await tester.enterText(_title, 'Otro título');
          await settle(tester);
          final card = tester.getRect(
            find.descendant(of: _editor, matching: find.byType(Scaffold)).first,
          );
          expect(card.left, greaterThan(EdgeSwipeBack.edgeWidth));
          await tester.dragFrom(
            Offset(fromCard ? card.left + 4 : 4, size.height / 2),
            const Offset(220, 0),
          );
          await settle(tester);
          expect(find.text(_question), findsOneWidget);
          expect(_editor, findsOneWidget);
          debugDefaultTargetPlatformOverride = null;
        },
        size: size,
      );
    }
  }

  screenTest('en Android no hay franja: lo cubre el gesto del sistema', (
    tester,
    phone,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await _open(tester, phone);
    await tester.enterText(_title, 'Otro título');
    // Arrastrar desde el borde no hace nada (no hay franja)...
    await _edgeSwipe(tester);
    expect(find.text(_question), findsNothing);
    expect(_editor, findsOneWidget);
    // ... y volver del sistema (el gesto o el botón) pregunta igual.
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text(_question), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
  });
}
