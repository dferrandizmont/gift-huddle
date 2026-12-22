import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/widgets/screen_header.dart';

import '../helpers/pump_app.dart';

// La flecha de volver se alinea con la línea del título, también cuando el
// subtítulo ocupa varias líneas (Presupuesto).

const _multiline =
    'Previsto 1.250 € · gastado 980 € · queda 270 € entre todas las '
    'personas y ocasiones de esta familia, con lo comprado hasta hoy';

Future<({double arrow, double title})> _centers(
  WidgetTester tester, {
  String? subtitle,
  String? eyebrow = 'Ocasiones',
  double textScale = 1,
}) async {
  await pumpThemed(
    tester,
    SingleChildScrollView(
      child: ScreenHeader(
        eyebrow: eyebrow,
        title: 'Presupuesto',
        subtitle: subtitle,
        backLabel: 'Volver a Ocasiones',
        onBack: () {},
      ),
    ),
    textScale: textScale,
  );
  final arrow = tester.getCenter(find.byType(InkResponse)).dy;
  final title = tester.getCenter(find.text('Presupuesto')).dy;
  return (arrow: arrow, title: title);
}

void main() {
  testWidgets('con un subtítulo de varias líneas, la flecha sigue al título', (
    tester,
  ) async {
    final c = await _centers(tester, subtitle: _multiline);
    expect(
      find.text(_multiline).evaluate().isNotEmpty &&
          tester.getSize(find.text(_multiline)).height > 40,
      isTrue,
      reason: 'el subtítulo ocupa varias líneas',
    );
    expect((c.arrow - c.title).abs(), lessThan(3));
  });

  testWidgets('con un subtítulo de una línea, igual que siempre', (
    tester,
  ) async {
    final c = await _centers(tester, subtitle: 'Previsto 1.250 €');
    expect((c.arrow - c.title).abs(), lessThan(3));
  });

  testWidgets('con letra algo grande y varias líneas, también', (tester) async {
    final c = await _centers(tester, subtitle: _multiline, textScale: 1.3);
    expect((c.arrow - c.title).abs(), lessThan(4));
  });

  testWidgets('sin subtítulo no cambia: la flecha va centrada con el título', (
    tester,
  ) async {
    final c = await _centers(tester, eyebrow: null);
    expect((c.arrow - c.title).abs(), lessThan(1));
  });
}
