// The PIN is what protects the list. A key store that answers «nothing» for a
// while must never pass for «no PIN» or «no failed attempts».
import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/lock/application/lock_controller.dart';
import 'package:regalos/features/lock/data/pin_vault.dart';
import 'package:regalos/features/lock/presentation/lock_screen.dart';
import 'package:regalos/features/lock/presentation/pin_setup_screen.dart';

import '../helpers/memory_stores.dart';
import '../helpers/unread_secret_store.dart';
import 'lock_gate_test.dart' show pumpGate, settleUntil, typePin;

const _pin = 'lock.pin';
const _config = 'lock.config';
const _throttle = 'lock.throttle';

void main() {
  late UnreadSecretStore secrets;
  late FakePhone phone;

  setUp(() {
    secrets = UnreadSecretStore();
    phone = FakePhone(secrets: secrets);
  });
  tearDown(() => phone.dispose());

  LockController lock() =>
      phone.container.read(lockControllerProvider.notifier);
  Future<AppLockState> state() =>
      phone.container.read(lockControllerProvider.future);
  Future<void> createFamily() => phone.container
      .read(familyControllerProvider.notifier)
      .createFamily(deviceName: 'Pixel');
  Future<void> withPin() async {
    await createFamily();
    await lock().setPin('4821');
  }

  Matcher unavailable() => throwsA(isA<Exception>());

  group('a cold start', () {
    for (final (name, silence, recover) in [
      (
        'the whole key store',
        () => secrets.silent = true,
        () => secrets.silent = false,
      ),
      (
        'only the PIN',
        () => secrets.unread[_pin] = kAlways,
        () => secrets.unread.clear(),
      ),
    ]) {
      testWidgets('$name reads as missing: Retry asks for the PIN', (
        tester,
      ) async {
        await tester.runAsync(withPin);
        silence();
        phone.restart();
        await pumpGate(tester, phone);
        await settleUntil(tester, find.text('Reintentar'));
        expect(find.text('LA APP'), findsNothing);
        expect(find.byType(PinSetupScreen), findsNothing);

        await tester.tap(find.text('Reintentar'));
        await tester.pump();
        await settleUntil(tester, find.text('Reintentar'));

        recover();
        await tester.tap(find.text('Reintentar'));
        await tester.pump();
        await settleUntil(tester, find.byType(LockScreen));
        expect(find.byType(PinSetupScreen), findsNothing);
        expect(find.text('LA APP'), findsNothing);
      });
    }

    testWidgets('only the family reads as missing: the PIN is asked for before '
        'saying it, and by Retry', (tester) async {
      await tester.runAsync(withPin);
      secrets.unread['family.identity'] = kAlways;
      phone.restart();
      await pumpGate(tester, phone);
      // The PIN belongs to the phone, whatever happens with the family.
      await settleUntil(tester, find.byType(LockScreen));
      await typePin(tester, '4821');
      await settleUntil(
        tester,
        find.text('No se ha podido leer la lista de este móvil'),
      );
      secrets.unread.clear();
      await tester.tap(find.text('Reintentar'));
      await tester.pump();
      await settleUntil(tester, find.byType(LockScreen));
    });
  });

  test('a PIN that reads as missing once goes unnoticed', () async {
    await withPin();
    secrets.unread[_pin] = 1;
    phone.restart();
    final loaded = await state();
    expect(loaded.pinSet, isTrue);
    expect(loaded.locked, isTrue);
  });

  test('without inventory a family is never left without its PIN', () async {
    await withPin();
    secrets
      ..silent = true
      ..failsToList = true;
    phone.restart();
    await expectLater(state(), unavailable());
  });

  for (final failsToList in [false, true]) {
    test('a new install is not locked out '
        '(${failsToList ? 'without' : 'with'} inventory)', () async {
      secrets.failsToList = failsToList;
      final fresh = await state();
      expect(fresh.pinSet, isFalse);
      expect(fresh.locked, isFalse);
      await withPin();
      phone.restart();
      expect((await state()).locked, isTrue);
      expect(await lock().unlock('4821'), isA<PinOk>());
    });

    test('a PIN never created, or removed by its owner, is not missed '
        '(${failsToList ? 'without' : 'with'} inventory)', () async {
      await createFamily();
      await lock().skipSetup();
      secrets
        ..failsToList = failsToList
        ..lists = 0;
      phone.restart();
      expect((await state()).pinSet, isFalse);
      expect((await state()).locked, isFalse);

      await lock().setPin('4821');
      expect(await lock().disable('4821'), isA<PinOk>());
      secrets.lists = 0;
      phone.restart();
      expect((await state()).pinSet, isFalse);
      expect((await state()).needsSetup, isFalse);
      expect(secrets.lists, 0);
    });
  }

  test('a family that has not decided about the PIN is still asked', () async {
    await createFamily();
    phone.restart();
    expect((await state()).needsSetup, isTrue);
  });

  test(
    'settings that read as missing keep the lock, without biometrics',
    () async {
      await withPin();
      await lock().setBiometrics(true, reason: 'r');
      secrets.unread[_config] = 1;
      phone.restart();
      final loaded = await state();
      expect(loaded.locked, isTrue);
      expect(loaded.biometrics, isFalse);
    },
  );

  group('failed attempts', () {
    final start = DateTime(2026, 12, 23, 10);

    Future<void> failFive() async {
      await withPin();
      await lock().lockNow();
      for (var i = 0; i < kPinFreeAttempts; i++) {
        await lock().unlock('0000');
      }
      expect((await state()).waitUntil, isNotNull);
    }

    test('that read as missing at startup do not give new ones', () async {
      await withClock(Clock.fixed(start), () async {
        await failFive();
        final before = Map.of(secrets.values);
        secrets.unread[_throttle] = kAlways;
        phone.restart();
        await expectLater(state(), unavailable());
        expect(secrets.values, before);

        secrets.unread.clear();
        phone.container.invalidate(lockControllerProvider);
        expect((await state()).waitUntil, isNotNull);
        expect(await lock().unlock('4821'), isA<PinLockedOut>());
      });
    });

    test('that read as missing later do not give new ones', () async {
      await withClock(Clock.fixed(start), () async {
        await failFive();
        final before = Map.of(secrets.values);
        secrets.unread[_throttle] = kAlways;
        expect(await lock().unlock('4821'), isNot(isA<PinOk>()));
        expect(phone.container.read(lockControllerProvider).hasError, isTrue);
        expect(secrets.values, before);

        secrets.unread.clear();
        phone.container.invalidate(lockControllerProvider);
        expect((await state()).locked, isTrue);
        expect(await lock().unlock('4821'), isA<PinLockedOut>());
      });
    });
  });

  test('a PIN that reads as missing while it is checked asks again', () async {
    await withPin();
    await lock().lockNow();
    secrets.unread[_pin] = kAlways;
    expect(await lock().unlock('4821'), isNot(isA<PinOk>()));
    expect(phone.container.read(lockControllerProvider).hasError, isTrue);
    secrets.unread.clear();
    phone.container.invalidate(lockControllerProvider);
    expect((await state()).locked, isTrue);
    expect(await lock().unlock('4821'), isA<PinOk>());
  });

  test('a key store that never writes does not shut the owner out', () async {
    final stuck = _NoWrites();
    final old = FakePhone(secrets: stuck);
    addTearDown(old.dispose);
    await old.container
        .read(familyControllerProvider.notifier)
        .createFamily(deviceName: 'Pixel');
    await old.container.read(lockControllerProvider.notifier).setPin('4821');
    stuck.values.remove(_throttle);
    stuck.writes = false;
    old.restart();
    final loaded = await old.container.read(lockControllerProvider.future);
    expect(loaded.locked, isTrue);
    final check = await old.container
        .read(lockControllerProvider.notifier)
        .unlock('4821');
    expect(check, isA<PinOk>());
  });

  test('nor does one that stops writing after a wrong PIN', () async {
    final stuck = _NoWrites();
    final old = FakePhone(secrets: stuck);
    addTearDown(old.dispose);
    final lock = old.container.read(lockControllerProvider.notifier);
    await lock.setPin('4821');
    await lock.lockNow();
    expect(await lock.unlock('0000'), isA<PinWrong>());
    final noted = stuck.values[_throttle];
    stuck.writes = false;
    expect(await lock.unlock('4821'), isA<PinOk>());
    expect(stuck.values[_throttle], noted);
  });

  test('wrong PINs that cannot be written count all the same', () async {
    var now = DateTime(2026, 12, 23, 10);
    await withClock(Clock(() => now), () async {
      final stuck = _NoWrites();
      final old = FakePhone(secrets: stuck);
      addTearDown(old.dispose);
      final lock = old.container.read(lockControllerProvider.notifier);
      await lock.setPin('4821');
      await lock.lockNow();
      stuck.writes = false;
      for (var i = 1; i <= kPinFreeAttempts; i++) {
        final check = await lock.unlock('0000');
        expect(check, isA<PinWrong>().having((c) => c.failures, 'failures', i));
      }
      expect(await lock.unlock('4821'), isA<PinLockedOut>());
      final state = await old.container.read(lockControllerProvider.future);
      expect(state.waitUntil, isNotNull);
      expect(state.locked, isTrue);

      // Reading the lock again does not forgive them.
      old.container.invalidate(lockControllerProvider);
      expect(
        (await old.container.read(lockControllerProvider.future)).waitUntil,
        isNotNull,
      );
      expect(await lock.unlock('4821'), isA<PinLockedOut>());

      now = now.add(kPinFirstWait + const Duration(seconds: 1));
      expect(await lock.unlock('4821'), isA<PinOk>());
      await lock.lockNow();
      expect(
        await lock.unlock('0000'),
        isA<PinWrong>().having((c) => c.failures, 'failures', 1),
      );
    });
  });

  testWidgets('Retry also reads again a family that failed for good', (
    tester,
  ) async {
    await tester.runAsync(withPin);
    secrets.breaks = true;
    phone.restart();
    await pumpGate(tester, phone);
    await settleUntil(tester, find.text('Reintentar'));
    secrets.breaks = false;
    await tester.tap(find.text('Reintentar'));
    await tester.pump();
    await settleUntil(tester, find.byType(LockScreen));
    final family = await tester.runAsync(
      () => phone.container.read(familyControllerProvider.future),
    );
    expect(family!.hasFamily, isTrue);
  });

  test('normal use never takes the inventory', () async {
    await withPin();
    // A phone that comes from a version without a record of zero failures.
    secrets.values.remove(_throttle);
    phone.restart();
    await state();
    expect(await lock().unlock('4821'), isA<PinOk>());

    secrets.lists = 0;
    for (var i = 0; i < 2; i++) {
      phone.restart();
      expect((await state()).locked, isTrue);
      expect(await lock().unlock('0000'), isA<PinWrong>());
      expect(await lock().unlock('4821'), isA<PinOk>());
    }
    expect(secrets.lists, 0);
  });
}

class _NoWrites extends UnreadSecretStore {
  bool writes = true;

  @override
  Future<void> write(String key, String value) {
    if (!writes) throw StateError('read-only key store');
    return super.write(key, value);
  }
}
