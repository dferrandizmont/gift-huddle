// A family that joined over v1 lives in its own namespace with no generation
// directory. The startup sweep of temporary workspaces must never take it.
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/data/generation_storage.dart';

import '../helpers/memory_stores.dart';
import '../helpers/pump_app.dart' show mockPrefs;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a v1 join survives restarts long after the workspace limit', () async {
    final phone = FakePhone(prefs: await mockPrefs());
    addTearDown(phone.dispose);
    final joined = DateTime(2026, 12, 5);
    await withClock(Clock.fixed(joined), () async {
      final family = phone.container.read(familyControllerProvider.notifier);
      await phone.container.read(familyControllerProvider.future);
      await family.joinFamily(
        payload: PairingPayload(
          listId: 'lista',
          key: FamilyKey.fromBase64Url(
            base64Url.encode(List.filled(32, 3)).replaceAll('=', ''),
          ),
          deviceName: 'Nora',
        ),
        deviceName: 'Leo',
      );
      await family.upsertRecipient(
        const Recipient(
          id: 'aritz',
          name: 'Aritz',
          colorIndex: 0,
          archived: false,
        ),
      );
    });
    final prefix = await legacyFamilyPrefix(phone.secrets);
    expect(prefix, startsWith('generation.'));
    for (final day in [1, 29, 32, 64, 400]) {
      phone.restart();
      await withClock(Clock.fixed(joined.add(Duration(days: day))), () async {
        final state = await phone.container.read(
          familyControllerProvider.future,
        );
        expect(state.hasFamily, isTrue, reason: 'day $day');
        expect(state.hasData, isTrue, reason: 'day $day');
        expect(
          phone.files.files.keys,
          isNot(contains('$prefix$recoveryWorkspaceAgeFile')),
        );
      });
    }
  });
}
