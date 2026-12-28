import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/lock/application/lock_controller.dart';
import 'package:regalos/features/lock/presentation/lock_screen.dart';

import '../helpers/memory_stores.dart';
import 'lock_gate_test.dart' show pumpGate, settle, typePin;

/// With the app locked, a keyboard must not reach the screen behind the PIN:
/// what is typed there could end up in an open form, and be synced.
void main() {
  testWidgets('with the app locked a keyboard does nothing behind the PIN', (
    tester,
  ) async {
    final phone = FakePhone();
    addTearDown(phone.dispose);
    await tester.runAsync(() async {
      await phone.container
          .read(familyControllerProvider.notifier)
          .createFamily(deviceName: 'A');
      final lock = phone.container.read(lockControllerProvider.notifier);
      await phone.container.read(lockControllerProvider.future);
      await lock.setPin('1234');
    });
    final text = TextEditingController();
    final node = FocusNode();
    addTearDown(text.dispose);
    addTearDown(node.dispose);
    var pressed = 0;
    await pumpGate(
      tester,
      phone,
      child: Scaffold(
        body: Column(
          children: [
            TextField(controller: text, focusNode: node),
            TextButton(onPressed: () => pressed++, child: const Text('Abajo')),
          ],
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'libro');
    await tester.pump();
    expect(node.hasFocus, isTrue);

    // The gate reads the lock again: it is what a cold start does.
    phone.container.invalidate(lockControllerProvider);
    await settle(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(LockScreen), findsOneWidget);
    expect(node.hasFocus, isFalse);
    expect(tester.testTextInput.hasAnyClients, isFalse);
    for (var i = 0; i < 12; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(node.hasFocus, isFalse, reason: 'Tab $i');
    }
    expect(pressed, 0);
    expect(text.text, 'libro');

    await typePin(tester, '1234');
    for (var i = 0; i < 100 && !node.hasFocus; i++) {
      await settle(tester);
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(LockScreen), findsNothing);
    expect(node.hasFocus, isTrue, reason: 'the keyboard goes back to the form');
    expect(tester.takeException(), isNull);
  });
}
