import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/gifts/presentation/gift_editor_screen.dart';

import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';

Future<void> openEditor(
  WidgetTester tester,
  FakePhone phone,
  String occasion,
) async {
  await seedSample(tester, phone);
  await pumpRegalos(tester, phone);
  openGiftEditor(
    tester.element(find.byType(Scaffold).last),
    occasionId: occasion,
    recipientId: 'aritz',
  );
  await settle(tester);
}

void main() {
  setUpAll(loadInter);
  screenTest('el editor dice el año si la ocasión es la del que viene', (
    tester,
    phone,
  ) async {
    await openEditor(tester, phone, 'seed-kings');
    expect(find.text('Reyes 2027'), findsOneWidget);
  });

  screenTest('y no lo dice si es la de este año', (tester, phone) async {
    await openEditor(tester, phone, 'seed-tio');
    expect(find.text('Tió'), findsWidgets);
    expect(find.textContaining('Tió 20'), findsNothing);
  });
}
