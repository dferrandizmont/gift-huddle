// Reparto en una tablet en vertical: las filas crecen para llenar el alto. En
// el móvil y en horizontal la rejilla no cambia, y con mucha gente tampoco.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/family/presentation/reparto_grid.dart';

import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';
import '../helpers/tablet.dart';
import 'family_grid_tablet_test.dart' show cellOf;
import 'family_grid_test.dart' show openFamily;

Future<Size> _cell(
  WidgetTester tester,
  FakePhone phone, {
  int extra = 0,
}) async {
  await seedSample(tester, phone);
  await tester.runAsync(() async {
    for (var i = 0; i < extra; i++) {
      await familyOf(phone).upsertRecipient(
        Recipient(
          id: 'more$i',
          name: 'Persona ${i + 1}',
          colorIndex: i % 6,
          archived: false,
        ),
      );
    }
  });
  await pumpRegalos(tester, phone);
  await openFamily(tester);
  return tester.getSize(cellOf('aritz', 'us'));
}

void main() {
  screenTest('tablet en vertical: las celdas crecen y siguen siendo celdas', (
    tester,
    phone,
  ) async {
    final cell = await _cell(tester, phone);
    expect(cell.height, greaterThan(90));
    expect(cell.height, lessThanOrEqualTo(RepartoLayout.portraitCellMax));
    expect(
      cell.height,
      lessThanOrEqualTo(cell.width * RepartoLayout.portraitCellAspect),
    );
    expect(tester.takeException(), isNull);
  }, size: kTabletPortrait);

  screenTest(
    'tablet en vertical con letra grande: nada desborda',
    (tester, phone) async {
      final cell = await _cell(tester, phone);
      expect(cell.height, greaterThan(90));
      expect(tester.takeException(), isNull);
    },
    size: kTabletPortrait,
    textScale: 2,
  );

  screenTest('tablet en vertical con mucha gente: las celdas no crecen', (
    tester,
    phone,
  ) async {
    final cell = await _cell(tester, phone, extra: 30);
    expect(cell.height, lessThan(70));
  }, size: kTabletPortrait);

  screenTest('móvil: la rejilla como siempre', (tester, phone) async {
    final cell = await _cell(tester, phone);
    // Seis que regalan: en el móvil va en compacto, con celdas de 44.
    expect(cell.height, 44);
  }, size: kPhoneSize);

  screenTest('tablet en horizontal: la rejilla como siempre', (
    tester,
    phone,
  ) async {
    final cell = await _cell(tester, phone);
    expect(cell.height, lessThanOrEqualTo(56 * RepartoLayout.maxScale));
  }, size: kTabletLandscape);
}
