// Los editores a pantalla completa con las animaciones del sistema quitadas
// (QA 1.0.16, M2): se abrían bajo la barra de estado, con el título detrás del
// reloj y la flecha de cerrar sin responder.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/gifts/presentation/gift_editor_screen.dart';
import 'package:regalos/features/gifts/presentation/wish_editor.dart';

import '../helpers/screens.dart';

void main() {
  final editors = <String, (String, Future<Object?> Function(BuildContext))>{
    'regalo nuevo': (
      'Nuevo regalo',
      (context) => openGiftEditor(context, recipientId: 'aritz'),
    ),
    'deseo': (
      'Nuevo deseo',
      (context) => openWishEditor(context, recipientId: 'aritz'),
    ),
  };

  /// Vertical y apaisado, cada uno con su barra de estado y su teclado.
  const layouts = <(Size, double, double)>[
    (Size(390, 844), 48, 300),
    (Size(844, 390), 24, 200),
  ];

  void setTopInset(WidgetTester tester, double top, {double keyboard = 0}) {
    tester.view
      ..padding = FakeViewPadding(top: top)
      ..viewPadding = FakeViewPadding(top: top)
      ..viewInsets = FakeViewPadding(bottom: keyboard);
  }

  Finder close() => find.bySemanticsLabel('Cerrar');

  /// El título y la flecha quedan enteros bajo la barra de estado, sin contar
  /// el margen dos veces, también con el teclado abierto; y la flecha cierra.
  Future<void> check(
    WidgetTester tester,
    String title,
    double top, {
    required bool reduce,
    required double keyboard,
  }) async {
    final titleFinder = find.text(title);
    expect(titleFinder, findsOneWidget);
    expect(tester.takeException(), isNull);
    final inset = tester.getRect(titleFinder).top;
    final button = tester.getRect(close()).top;
    expect(inset, greaterThanOrEqualTo(top));
    expect(button, greaterThanOrEqualTo(top));

    setTopInset(tester, 0);
    await tester.pump();
    // Sin barra de estado sube justo lo que mide: el margen se cuenta una vez.
    // Con animaciones la hoja deja además sus 12 px.
    expect(inset - tester.getRect(titleFinder).top, top);
    expect(button - tester.getRect(close()).top, top);

    setTopInset(tester, top, keyboard: keyboard);
    await tester.pump();
    expect(tester.getRect(titleFinder).top, inset);
    expect(tester.getRect(close()).top, button);
    expect(tester.takeException(), isNull);

    setTopInset(tester, top);
    await tester.pump();
    expect(close().hitTestable(), findsOneWidget);
    await tester.tap(close());
    await settle(tester);
    expect(titleFinder, findsNothing);
  }

  for (final (size, top, keyboard) in layouts) {
    for (final reduce in [true, false]) {
      final label =
          '${size.width.round()}×${size.height.round()}, '
          '${reduce ? 'sin animaciones' : 'con animaciones'}';

      Future<void> start(WidgetTester tester, dynamic phone) async {
        if (reduce) {
          tester.platformDispatcher.accessibilityFeaturesTestValue =
              const FakeAccessibilityFeatures(disableAnimations: true);
        }
        setTopInset(tester, top);
        await seedSample(tester, phone);
        await pumpRegalos(tester, phone);
      }

      for (final MapEntry(key: name, value: (title, open)) in editors.entries) {
        screenTest('$name bajo la barra de estado ($label)', (
          tester,
          phone,
        ) async {
          await start(tester, phone);
          unawaited(open(tester.element(find.byType(Scaffold).first)));
          await settle(tester);
          await check(tester, title, top, reduce: reduce, keyboard: keyboard);
        }, size: size);
      }

      screenTest('editar un regalo bajo la barra de estado ($label)', (
        tester,
        phone,
      ) async {
        await start(tester, phone);
        final state = await familyState(tester, phone);
        final gift = state.view.gifts.firstWhere(
          (g) => g.recipientId == 'aritz',
        );
        unawaited(
          openGiftEditor(
            tester.element(find.byType(Scaffold).first),
            gift: gift,
          ),
        );
        await settle(tester);
        await check(
          tester,
          'Editar regalo',
          top,
          reduce: reduce,
          keyboard: keyboard,
        );
      }, size: size);
    }
  }
}
