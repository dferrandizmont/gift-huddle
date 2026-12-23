// Una rama escondida no se vuelve a medir ni a construir cuando cambia el
// tamaño; sí con sus datos, y al volver a verse ya tiene el tamaño de ahora.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/motion/fading_branch_container.dart';

void main() {
  testWidgets('la rama escondida conserva su tamaño hasta que vuelve', (
    tester,
  ) async {
    final data = ValueNotifier<int>(0);
    addTearDown(data.dispose);
    final sizes = <(double, double)>[];
    var builds = 0;
    final hidden = Builder(
      builder: (context) {
        final window = MediaQuery.sizeOf(context).width;
        builds++;
        return LayoutBuilder(
          builder: (context, box) {
            sizes.add((window, box.maxWidth));
            return ValueListenableBuilder<int>(
              valueListenable: data,
              builder: (_, value, _) => Text('dato $value'),
            );
          },
        );
      },
    );
    const other = SizedBox.expand();
    Future<void> show(double width, int index) => tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: MediaQueryData(size: Size(width, 600)),
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              height: 600,
              child: FadingBranchContainer(
                currentIndex: index,
                children: [hidden, other],
              ),
            ),
          ),
        ),
      ),
    );

    await show(700, 0);
    expect(sizes, [(700.0, 700.0)]);
    await show(700, 1);
    for (final width in [650.0, 600.0, 550.0]) {
      await show(width, 1);
    }
    expect(sizes, [(700.0, 700.0)]);
    expect(builds, 1);

    // Los datos sí le llegan.
    data.value = 1;
    await tester.pump();
    expect(find.text('dato 1', skipOffstage: false), findsOneWidget);

    await show(550, 0);
    expect(sizes.last, (550.0, 550.0));
    expect(tester.getSize(find.byType(LayoutBuilder)).width, 550);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
