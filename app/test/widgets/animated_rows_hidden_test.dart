// En una pestaña oculta las filas no avanzan. Una que se iba y vuelve antes de
// haberse movido avisaba a su lista a mitad de construirse: aserción «!_dirty»
// y la pantalla rota (Móviles de la familia, iOS 1.0.18).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/motion/animated_rows.dart';

void main() {
  Widget app({
    required List<String> ids,
    required bool visible,
    required bool sliver,
    ValueChanged<String>? onGone,
  }) {
    final rows = [
      for (final id in ids) AnimatedRowItem(id: id, child: Text(id)),
    ];
    return MaterialApp(
      home: TickerMode(
        enabled: visible,
        child: Scaffold(
          body: sliver
              ? CustomScrollView(
                  slivers: [
                    SliverAnimatedRows(rows: rows, onDeletedGone: onGone),
                  ],
                )
              : AnimatedRows(rows: rows, onDeletedGone: onGone),
        ),
      ),
    );
  }

  for (final sliver in [false, true]) {
    final name = sliver ? 'en un sliver' : 'en una columna';
    testWidgets('$name: una fila se va y vuelve con la pestaña oculta', (
      tester,
    ) async {
      Future<void> show(List<String> ids, {required bool visible}) async {
        await tester.pumpWidget(
          app(ids: ids, visible: visible, sliver: sliver),
        );
        await tester.pump(const Duration(milliseconds: 500));
        expect(tester.takeException(), isNull, reason: '$ids $visible');
      }

      await show(['Aritz', 'Nora'], visible: true);
      await show(['Aritz', 'Nora'], visible: false);
      await show(['Aritz'], visible: false);
      await show(['Aritz', 'Nora'], visible: false);
      await show(['Aritz', 'Nora'], visible: true);
      await tester.pumpAndSettle();
      expect(find.text('Aritz'), findsOneWidget);
      expect(find.text('Nora'), findsOneWidget);

      // Y lo que se va después se sigue yendo.
      await show(['Aritz'], visible: true);
      await tester.pumpAndSettle();
      expect(find.text('Nora'), findsNothing);
    });

    testWidgets('$name: una fila llega y se va con la pestaña oculta', (
      tester,
    ) async {
      Future<void> show(List<String> ids, {required bool visible}) async {
        await tester.pumpWidget(
          app(ids: ids, visible: visible, sliver: sliver),
        );
        await tester.pump(const Duration(milliseconds: 500));
        expect(tester.takeException(), isNull, reason: '$ids $visible');
      }

      await show(['Aritz'], visible: false);
      await show(['Aritz', 'Leo'], visible: false);
      await show(['Aritz'], visible: false);
      await show(['Aritz'], visible: true);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Leo'), findsNothing);
    });
  }
}
