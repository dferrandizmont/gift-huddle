// Fluidez de las listas de regalos: solo se construyen las filas que se ven y
// cada una se pinta una vez durante su entrada.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/widgets/gift_row.dart';
import 'package:regalos/core/widgets/status_checkbox.dart';

import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart' show FakePhone;
import '../helpers/screens.dart';

/// El título del regalo de relleno [i]: en orden alfabético, el de su número.
String _title(int i) => 'Regalo ${i.toString().padLeft(2, '0')}';

Future<void> _seed(WidgetTester tester, FakePhone phone) async {
  await seedSample(tester, phone);
  await tester.runAsync(() async {
    for (var i = 0; i < 60; i++) {
      await familyOf(phone).upsertGift(
        Gift(
          id: 'bulk$i',
          recipientId: 'nora',
          title: _title(i),
          giverId: 'us',
          occasionId: 'seed-kings',
          status: GiftStatus.idea,
          rawStatus: 'idea',
          surprise: false,
          year: 2026,
        ),
      );
    }
  });
  await pumpRegalos(tester, phone);
}

/// Cuántas veces se pinta cada texto mientras dura [body].
Future<Map<String, int>> _paintsDuring(Future<void> Function() body) async {
  final paints = <String, int>{};
  debugOnProfilePaint = (object) {
    if (object is RenderParagraph) {
      final text = object.text.toPlainText();
      paints[text] = (paints[text] ?? 0) + 1;
    }
  };
  try {
    await body();
  } finally {
    debugOnProfilePaint = null;
  }
  return paints;
}

/// Un fotograma cada 16 ms durante la entrada de una pantalla.
Future<void> _entrance(WidgetTester tester) async {
  for (var i = 0; i < 75; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

void main() {
  setUpAll(loadInter);

  screenTest('la lista de una persona con 60 regalos no construye los 60', (
    tester,
    phone,
  ) async {
    await _seed(tester, phone);
    await tapText(tester, 'Nora');
    expect(
      find.byType(GiftRow, skipOffstage: false).evaluate().length,
      inExclusiveRange(2, 30),
    );
    expect(find.text(_title(59), skipOffstage: false), findsNothing);
    // Y se llega hasta el último desplazando.
    await tester.scrollUntilVisible(
      find.text(_title(59)),
      400,
      scrollable: find
          .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.text(_title(59)), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  screenTest('las filas de la persona se pintan una vez durante la entrada', (
    tester,
    phone,
  ) async {
    await _seed(tester, phone);
    final paints = await _paintsDuring(() async {
      await tester.tap(find.text('Nora').first);
      await _entrance(tester);
    });
    // Una cabecera de sección y una fila de regalo: sin su capa propia se
    // repintarían en cada fotograma de la entrada.
    expect(paints['25 dic'], 1);
    expect(paints[_title(1)], 1);
    await settle(tester);
  });

  screenTest('los bloques de la ocasión se pintan una vez durante la entrada', (
    tester,
    phone,
  ) async {
    await _seed(tester, phone);
    await tapLabel(tester, 'Ocasiones');
    final paints = await _paintsDuring(() async {
      await tester.tap(find.text('Reyes 2027').first);
      await _entrance(tester);
    });
    expect(paints['Por persona'], 1);
    expect(paints['Aritz'], 1);
    await settle(tester);
    // Las 60 ideas quedan muy abajo: sus filas no se han construido.
    expect(
      find.byType(StatusCheckbox, skipOffstage: false).evaluate().length,
      lessThan(30),
    );
    expect(tester.takeException(), isNull);
  });
}
