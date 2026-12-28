import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/sync/data/sync_connectivity.dart';

import '../helpers/phone_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'two family containers share the native stream and its latest value',
    () async {
      const name = 'com.dferrandizmont.regalos/sync_connectivity';
      const channel = EventChannel(name);
      const codec = StandardMethodCodec();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(const MethodChannel(name), (
        call,
      ) async {
        calls.add(call.method);
        return null;
      });
      addTearDown(
        () =>
            messenger.setMockMethodCallHandler(const MethodChannel(name), null),
      );
      Future<void> signal(bool available) async {
        await messenger.handlePlatformMessage(
          name,
          codec.encodeSuccessEnvelope(available),
          null,
        );
        await Future<void>.delayed(Duration.zero);
      }

      final phone = PhoneHarness();
      await phone.boot(
        installationOverrides: [
          syncConnectivityEventsProvider.overrideWithValue(
            () => channel.receiveBroadcastStream().cast<bool>(),
          ),
        ],
      );
      addTearDown(phone.kill);
      final families = phone.phone.families;
      final first = <bool>[];
      final second = <bool>[];
      Provider<void> listenTo(List<bool> seen) => Provider((ref) {
        final sub = ref.read(syncConnectivityProvider).listen(seen.add);
        ref.onDispose(() => unawaited(sub.cancel()));
      });
      families.open().read(listenTo(first));
      await signal(false);
      expect(first, [false]);

      families
          .prepare(localFamilyId: 'AAAAAAAAAAAAAAAAAAAAAA')
          .container
          .read(listenTo(second));
      await Future<void>.delayed(Duration.zero);
      expect(second, [false]);
      expect(calls, ['listen']);

      families.swap();
      await families.closeLeft(drain: false);
      await signal(true);
      expect(first, [false]);
      expect(second, [false, true]);
      expect(calls, ['listen']);
      await phone.kill();
      expect(calls, ['listen', 'cancel']);
    },
  );
}
