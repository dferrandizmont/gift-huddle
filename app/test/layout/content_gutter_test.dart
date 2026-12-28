import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/layout/content_gutter.dart';
import 'package:regalos/core/layout/content_width.dart';

// `ContentGutter` y lo que se apoya en él: el margen de la columna sale de
// las restricciones de la maquetación, no de un ancho heredado.

Widget _host(double width, Widget child) => Directionality(
  textDirection: TextDirection.ltr,
  child: Align(
    alignment: Alignment.topLeft,
    child: SizedBox(width: width, height: 600, child: child),
  ),
);

void main() {
  testWidgets('da el margen de cada lado y cero si la columna cabe', (
    tester,
  ) async {
    tester.view
      ..physicalSize = const Size(1400, 800)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final seen = <double>[];
    Widget gutter() => ContentGutter(
      maxWidth: 640,
      builder: (_, gutter) {
        seen.add(gutter);
        return const SizedBox.expand();
      },
    );
    await tester.pumpWidget(_host(390, gutter()));
    await tester.pumpWidget(_host(640, gutter()));
    await tester.pumpWidget(_host(720, gutter()));
    await tester.pumpWidget(_host(1200, gutter()));
    expect(seen, [0, 0, 40, 280]);
  });

  testWidgets('ContentListView: la lista ocupa todo el sitio y su contenido, '
      'la columna centrada', (tester) async {
    tester.view
      ..physicalSize = const Size(1400, 800)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Widget list() => ContentListView(
      maxWidth: 640,
      padding: const EdgeInsets.only(top: 8, bottom: 24),
      children: const [SizedBox(key: ValueKey('fila'), height: 40)],
    );
    final row = find.byKey(const ValueKey('fila'));

    await tester.pumpWidget(_host(390, list()));
    expect(tester.getRect(find.byType(ListView)).width, 390);
    expect(tester.getRect(row), const Rect.fromLTWH(0, 8, 390, 40));
    final state = tester.state(find.byType(Scrollable));

    await tester.pumpWidget(_host(1200, list()));
    expect(tester.getRect(find.byType(ListView)).width, 1200);
    expect(tester.getRect(row), const Rect.fromLTWH(280, 8, 640, 40));
    // El mismo árbol a cualquier ancho: la lista no pierde su posición.
    expect(tester.state(find.byType(Scrollable)), same(state));
  });

  testWidgets('ContentSliverView: los mismos márgenes que ContentListView', (
    tester,
  ) async {
    tester.view
      ..physicalSize = const Size(1400, 800)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Widget list() => ContentSliverView(
      maxWidth: 640,
      padding: const EdgeInsets.only(top: 8, bottom: 24),
      slivers: const [
        SliverToBoxAdapter(child: SizedBox(key: ValueKey('fila'), height: 40)),
        SliverToBoxAdapter(child: SizedBox(key: ValueKey('otra'), height: 600)),
      ],
    );
    final row = find.byKey(const ValueKey('fila'));

    await tester.pumpWidget(_host(390, list()));
    expect(tester.getRect(find.byType(CustomScrollView)).width, 390);
    expect(tester.getRect(row), const Rect.fromLTWH(0, 8, 390, 40));
    final state = tester.state<ScrollableState>(find.byType(Scrollable));
    // 8 + 40 + 600 + 24 en 600 de alto.
    expect(state.position.maxScrollExtent, 72);

    await tester.pumpWidget(_host(1200, list()));
    expect(tester.getRect(find.byType(CustomScrollView)).width, 1200);
    expect(tester.getRect(row), const Rect.fromLTWH(280, 8, 640, 40));
    expect(tester.state(find.byType(Scrollable)), same(state));
  });

  // El «+» bajo un cuerpo como el de las pantallas: zona segura y una columna
  // de 640. Devuelve el botón y los bordes de la columna.
  Future<(Rect button, Rect column)> fab(
    WidgetTester tester,
    Size size, {
    double cutout = 0,
    double buttonWidth = 56,
    TextDirection direction = TextDirection.ltr,
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1
      ..padding = FakeViewPadding(left: cutout)
      ..viewPadding = FakeViewPadding(left: cutout);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) =>
            Directionality(textDirection: direction, child: child!),
        home: Scaffold(
          floatingActionButtonLocation: const ContentFabLocation(640),
          floatingActionButton: ContentFloatingButton(
            child: SizedBox(
              key: const ValueKey<String>('fab'),
              width: buttonWidth,
              height: 56,
            ),
          ),
          body: const SafeArea(
            child: ContentWidth(
              maxWidth: 640,
              child: SizedBox.expand(key: ValueKey<String>('column')),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (
      tester.getRect(find.byKey(const ValueKey<String>('fab'))),
      tester.getRect(find.byKey(const ValueKey<String>('column'))),
    );
  }

  testWidgets('el «+» queda al borde de la columna y mide lo mismo', (
    tester,
  ) async {
    // Ventana de 1400: columna de 640 con 380 a cada lado.
    var (button, _) = await fab(tester, const Size(1400, 800));
    expect(button.right, 1400 - 380 - 16);
    expect(button.size, const Size(56, 56));

    (button, _) = await fab(tester, const Size(390, 800));
    expect(button.right, 390 - 16);
    expect(button.size, const Size(56, 56));
  });

  testWidgets('con la cámara a un lado, sigue la columna de la zona segura', (
    tester,
  ) async {
    final (button, column) = await fab(
      tester,
      const Size(1400, 800),
      cutout: 100,
    );
    expect(column.right, 100 + 330 + 640);
    expect(button.right, column.right - 16);
  });

  // QA 1.1.0 m2: un OnePlus 10 Pro tumbado, con la cámara a la izquierda, deja
  // 66 a cada lado de la columna y el botón mide 58.
  testWidgets('tumbado, sale de la columna si cabe entero en el margen', (
    tester,
  ) async {
    final (button, column) = await fab(
      tester,
      const Size(804, 360),
      cutout: 32,
      buttonWidth: 58,
    );
    expect(column.right, 738);
    expect(button.left, column.right + 4);
    expect(button.right, 804 - 4);
  });

  testWidgets('tumbado y con margen de sobra, a 16 de la columna', (
    tester,
  ) async {
    final (button, column) = await fab(tester, const Size(1000, 360));
    expect(button.left, column.right + 16);
  });

  testWidgets('tumbado y sin sitio al lado, se queda en la columna', (
    tester,
  ) async {
    // 31 a cada lado: no cabe.
    final (button, column) = await fab(tester, const Size(702, 360));
    expect(button.right, column.right - 16);
  });

  testWidgets('en un idioma de derecha a izquierda, al otro lado', (
    tester,
  ) async {
    final (button, column) = await fab(
      tester,
      const Size(804, 360),
      cutout: 32,
      buttonWidth: 58,
      direction: TextDirection.rtl,
    );
    expect(button.right, column.left - 4);
    expect(button.left, greaterThanOrEqualTo(0));
  });
}
