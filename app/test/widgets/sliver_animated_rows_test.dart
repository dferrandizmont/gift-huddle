// Las filas perezosas (`SliverAnimatedRows`): solo se construyen las que se
// ven y los cambios fuera de pantalla no dejan nada a medias.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/motion/animated_rows.dart';
import 'package:regalos/core/motion/highlight_flash.dart';

import '../helpers/pump_app.dart';

typedef _List = ({List<String> ids, Set<String> deleted});

class _Harness {
  _Harness(List<String> ids)
    : state = ValueNotifier<_List>((ids: ids, deleted: const {}));

  final ValueNotifier<_List> state;
  final ScrollController scroll = ScrollController();
  final HighlightSignal signal = HighlightSignal();
  final Set<String> built = <String>{};
  final List<String> gone = <String>[];

  void show(List<String> ids, {Set<String> deleted = const {}}) =>
      state.value = (ids: ids, deleted: deleted);

  Future<void> mount(WidgetTester tester, {bool? reduce}) async {
    addTearDown(state.dispose);
    addTearDown(scroll.dispose);
    addTearDown(signal.dispose);
    await pumpThemed(
      tester,
      ValueListenableBuilder<_List>(
        valueListenable: state,
        builder: (context, value, _) => CustomScrollView(
          controller: scroll,
          semanticChildCount: value.ids.length,
          slivers: [
            SliverAnimatedRows(
              deleted: value.deleted,
              onDeletedGone: gone.add,
              highlight: signal,
              rows: [
                for (final id in value.ids)
                  AnimatedRowItem.builder(
                    id: id,
                    builder: (_) {
                      built.add(id);
                      return HighlightFlash(
                        id: id,
                        signal: signal,
                        color: const Color(0xFF8888FF),
                        child: SizedBox(height: 50, child: Text(id)),
                      );
                    },
                  ),
              ],
            ),
          ],
        ),
      ),
      disableAnimations: reduce,
      surfaceSize: const Size(390, 600),
    );
  }
}

List<String> _ids(int n) => [for (var i = 0; i < n; i++) 'r$i'];

/// Lo que ocupa la fila [id] ahora (plegada o entera).
double _height(WidgetTester tester, String id) =>
    tester.getSize(find.byKey(ValueKey<String>(id))).height;

void main() {
  testWidgets('con 60 filas solo se construyen las que se ven', (tester) async {
    final list = _Harness(_ids(60));
    await list.mount(tester);
    expect(list.built.length, lessThan(25));
    expect(find.text('r0'), findsOneWidget);
    expect(find.text('r59', skipOffstage: false), findsNothing);
    // Desplazando se llega a todas.
    await tester.scrollUntilVisible(find.text('r59'), 400);
    expect(find.text('r59'), findsOneWidget);
    expect(_height(tester, 'r59'), 50);
  });

  testWidgets('borrar una fila sin construir la quita al momento', (
    tester,
  ) async {
    final list = _Harness(_ids(60));
    await list.mount(tester);
    list.show(_ids(60)..remove('r50'), deleted: const {'r50'});
    await tester.pump();
    await tester.pump();
    expect(list.gone, ['r50']);
    expect(tester.hasRunningAnimations, isFalse);
    await tester.scrollUntilVisible(find.text('r51'), 400);
    expect(find.text('r50', skipOffstage: false), findsNothing);
  });

  testWidgets('borrar una fila a la vista se sigue animando', (tester) async {
    final list = _Harness(_ids(60));
    await list.mount(tester);
    list.show(_ids(60)..remove('r2'), deleted: const {'r2'});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(_height(tester, 'r2'), inExclusiveRange(0, 50));
    expect(list.gone, isEmpty);
    await tester.pumpAndSettle();
    expect(find.text('r2'), findsNothing);
    expect(list.gone, ['r2']);
  });

  testWidgets('Deshacer a medias de un borrado la devuelve', (tester) async {
    final list = _Harness(_ids(60));
    await list.mount(tester);
    list.show(_ids(60)..remove('r2'), deleted: const {'r2'});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    list.show(_ids(60));
    await tester.pumpAndSettle();
    expect(_height(tester, 'r2'), 50);
    expect(list.gone, isEmpty);
  });

  testWidgets('una fila que sale de la vista a medias de irse se quita', (
    tester,
  ) async {
    final list = _Harness(_ids(60));
    await list.mount(tester);
    list.show(_ids(60)..remove('r2'), deleted: const {'r2'});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    list.scroll.jumpTo(1500);
    await tester.pump();
    await tester.pump();
    expect(list.gone, ['r2']);
    list.scroll.jumpTo(0);
    await tester.pumpAndSettle();
    expect(find.text('r2', skipOffstage: false), findsNothing);
  });

  testWidgets('la fila que llega a la vista se despliega', (tester) async {
    final list = _Harness(_ids(60));
    await list.mount(tester);
    list.show(_ids(60)..insert(2, 'new'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(_height(tester, 'new'), inExclusiveRange(0, 50));
    await tester.pumpAndSettle();
    expect(_height(tester, 'new'), 50);
  });

  testWidgets('la fila que llega fuera de pantalla entra ya entera', (
    tester,
  ) async {
    final list = _Harness(_ids(60));
    await list.mount(tester);
    list.show(_ids(60)..insert(40, 'new'));
    await tester.pump();
    await tester.pump();
    expect(tester.hasRunningAnimations, isFalse);
    list.scroll.jumpTo(40 * 50.0);
    await tester.pump();
    expect(_height(tester, 'new'), 50);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('quitar un filtro no construye toda la lista', (tester) async {
    final list = _Harness(['r0', 'r30', 'r59']);
    await list.mount(tester);
    list.built.clear();
    list.show(_ids(60));
    await tester.pump();
    expect(list.built.length, lessThan(60));
    await tester.pumpAndSettle();
    expect(_height(tester, 'r1'), 50);
    // Al revés, las que se van sin construir no se quedan saliendo.
    list.show(['r0', 'r59']);
    await tester.pumpAndSettle();
    expect(find.text('r1'), findsNothing);
    expect(find.text('r59'), findsOneWidget);
    expect(_height(tester, 'r59'), 50);
  });

  testWidgets('una fila que cambia de sitio se queda entera', (tester) async {
    final list = _Harness(_ids(60));
    await list.mount(tester);
    final moved = _ids(60)..remove('r1');
    list.show(moved..insert(5, 'r1'));
    await tester.pumpAndSettle();
    expect(_height(tester, 'r1'), 50);
    expect(
      tester.getTopLeft(find.text('r1')).dy,
      greaterThan(tester.getTopLeft(find.text('r5')).dy),
    );
    expect(list.gone, isEmpty);
  });

  for (final reduce in [false, true]) {
    testWidgets(
      'iluminar una fila sin construir lleva la lista hasta ella y brilla'
      '${reduce ? ' (Reducir movimiento)' : ''}',
      (tester) async {
        final list = _Harness(_ids(60));
        await list.mount(tester, reduce: reduce);
        expect(find.text('r50', skipOffstage: false), findsNothing);
        list.signal.highlight('r50');
        for (var i = 0; i < 16; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(find.text('r50').hitTestable(), findsOneWidget);
        final flash = tester.widgetList<ColoredBox>(
          find.ancestor(
            of: find.text('r50'),
            matching: find.byType(ColoredBox),
          ),
        );
        expect(flash.any((box) => box.color.a > 0), isTrue);
        await tester.pumpAndSettle();
        expect(find.text('r50').hitTestable(), findsOneWidget);
        // Y de vuelta arriba.
        list.signal.highlight('r3');
        await tester.pumpAndSettle();
        expect(find.text('r3').hitTestable(), findsOneWidget);
      },
    );
  }

  testWidgets('el lector de pantalla puede desplazarse por todas', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final list = _Harness(_ids(60));
    await list.mount(tester);
    final node = tester.getSemantics(find.byType(CustomScrollView));
    expect(node, isNotNull);
    final indexes = tester
        .widgetList<IndexedSemantics>(find.byType(IndexedSemantics))
        .map((w) => w.index)
        .toList();
    expect(indexes.take(3), [0, 1, 2]);
    expect(
      tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .semanticChildCount,
      60,
    );
    semantics.dispose();
  });
}
