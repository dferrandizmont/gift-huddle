// QA 1.0.17 (web, F1): para no volver a montar la cabecera, la caja se quedó
// siempre puesta con un `Align`, que ocupa todo el ancho y centra: el recuento
// y «Personas» salían a la derecha del nombre en la lista de cada persona.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/widgets/fold_box.dart';

void main() {
  const box = Key('contenido');

  Widget page(CrossAxisAlignment cross, Widget Function(Widget child) wrap) =>
      MaterialApp(
        home: Material(
          child: Column(
            crossAxisAlignment: cross,
            children: [
              const Text('Nora'),
              wrap(const _Content(key: box)),
              const Text('debajo'),
            ],
          ),
        ),
      );

  for (final cross in const [
    CrossAxisAlignment.start,
    CrossAxisAlignment.center,
    CrossAxisAlignment.end,
    CrossAxisAlignment.stretch,
  ]) {
    testWidgets('sin plegar o a medias, el contenido no cambia de sitio ni de '
        'ancho ($cross)', (tester) async {
      await tester.pumpWidget(page(cross, (child) => child));
      final plain = tester.getRect(find.byKey(box));
      final below = tester.getTopLeft(find.text('debajo'));

      final fold = AnimationController(vsync: tester);
      addTearDown(fold.dispose);
      await tester.pumpWidget(
        page(cross, (child) => FoldBox(folded: fold, child: child)),
      );
      expect(tester.getRect(find.byKey(box)), plain);
      expect(tester.getTopLeft(find.text('debajo')), below);

      fold.value = 0.5;
      await tester.pump();
      expect(tester.getRect(find.byKey(box)), plain);
      expect(tester.getSize(find.byType(FoldBox)).height, plain.height / 2);

      fold.value = 1;
      await tester.pump();
      expect(tester.getSize(find.byType(FoldBox)).height, 0);
    });
  }

  testWidgets('empezar y acabar de plegarse no vuelve a montar el contenido', (
    tester,
  ) async {
    final fold = AnimationController(vsync: tester);
    addTearDown(fold.dispose);
    await tester.pumpWidget(
      page(
        CrossAxisAlignment.start,
        (child) => FoldBox(folded: fold, child: child),
      ),
    );
    final state = tester.state(find.byKey(box));
    for (final v in const [0.2, 1.0, 0.0]) {
      fold.value = v;
      await tester.pump();
      expect(tester.state(find.byKey(box)), same(state));
    }
  });
}

class _Content extends StatefulWidget {
  const _Content({super.key});

  @override
  State<_Content> createState() => _ContentState();
}

class _ContentState extends State<_Content> {
  @override
  Widget build(BuildContext context) => const SizedBox(width: 120, height: 40);
}
