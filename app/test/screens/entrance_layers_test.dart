import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/app.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/motion/flat_fade.dart';
import 'package:regalos/core/motion/rolling_number.dart';

import '../helpers/screens.dart';

/// Las opacidades a medias que se pintan con capa fuera de pantalla, sin
/// contar las cifras que ruedan (un glifo cada una) ni la cabecera de Reparto
/// (con los nombres inclinados, que pisan la columna de al lado, funde con
/// capa: una por quien regala).
int _layeredFades(WidgetTester tester) {
  bool partial(double value) => value > 0 && value < 1;
  var count = 0;
  final fades = find.byWidgetPredicate(
    (w) => w is Opacity || w is FadeTransition || w is FlatFade,
  );
  for (final element in fades.evaluate()) {
    if (element.findAncestorWidgetOfExactType<RollingNumber>() != null ||
        element.findAncestorWidgetOfExactType<SliverPersistentHeader>() !=
            null) {
      continue;
    }
    final layered = switch (element.widget) {
      final Opacity w => partial(w.opacity),
      final FadeTransition w => partial(w.opacity.value),
      final FlatFade w =>
        partial(w.opacity.value) &&
            (element.renderObject! as RenderFlatFade).color == null,
      _ => false,
    };
    if (layered) {
      count++;
    }
  }
  return count;
}

/// Las veces que se pinta cada párrafo de [texts] mientras dura [body].
Future<Map<RenderObject, int>> _paintsDuring(
  Set<String> texts,
  Future<void> Function() body,
) async {
  final paints = <RenderObject, int>{};
  debugOnProfilePaint = (object) {
    if (object is RenderParagraph &&
        texts.contains(object.text.toPlainText())) {
      paints[object] = (paints[object] ?? 0) + 1;
    }
  };
  try {
    await body();
  } finally {
    debugOnProfilePaint = null;
  }
  return paints;
}

/// Cuántos [FlatFade] están a medias.
int _fading(WidgetTester tester) => tester
    .widgetList<FlatFade>(find.byType(FlatFade))
    .where((w) => w.opacity.value > 0 && w.opacity.value < 1)
    .length;

/// Deja pasar la entrada fotograma a fotograma, sin capas de opacidad; cuenta
/// los bloques que se ven fundiéndose.
Future<int> _watchEntrance(WidgetTester tester) async {
  var fading = 0;
  for (var i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 16));
    expect(_layeredFades(tester), 0, reason: 'fotograma $i');
    fading += _fading(tester);
  }
  await tester.pumpAndSettle();
  return fading;
}

void main() {
  screenTest('la entrada de Personas no usa capas de opacidad y pinta cada '
      'fila una vez', (tester, phone) async {
    await seedSample(tester, phone);
    var fading = 0;
    final paints = await _paintsDuring({'Aritz', 'Nora', 'Leo'}, () async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: phone.container,
          child: const RegalosApp(),
        ),
      );
      fading = await _watchEntrance(tester);
    });
    expect(fading, greaterThan(0));
    expect(paints, isNotEmpty);
    expect(paints.values, everyElement(1));
  });

  screenTest('la entrada de Ocasiones pinta cada fila, guirnalda incluida, '
      'una vez', (tester, phone) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    var fading = 0;
    final paints = await _paintsDuring({'Reyes', 'Navidad', 'Tió'}, () async {
      phone.container.read(routerProvider).go('/occasions');
      await tester.pump();
      fading = await _watchEntrance(tester);
    });
    expect(fading, greaterThan(0));
    // La guirnalda va en el mismo límite de repintado que su título.
    expect(paints, hasLength(3));
    expect(paints.values, everyElement(1));
  });

  screenTest('la entrada de Reparto no usa capas de opacidad por bloque ni por '
      'celda', (tester, phone) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    var fading = 0;
    final paints = await _paintsDuring({'Aritz', 'Nora', 'Leo'}, () async {
      phone.container.read(routerProvider).go('/family');
      await tester.pump();
      fading = await _watchEntrance(tester);
    });
    expect(fading, greaterThan(50));
    // Cada nombre se pinta al aparecer y al acabar su entrada, no en cada
    // fotograma.
    expect(paints, isNotEmpty);
    expect(paints.values, everyElement(lessThanOrEqualTo(2)));
  });
}
