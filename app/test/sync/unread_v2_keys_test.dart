// The v2 identity and the keys of the phone can read as missing although the
// key store holds them. Taking that for «not in v2 yet» made a new identity
// over the one that the rest of the family knows.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/family/data/family_index.dart'
    show FamilyRemoteExit;
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/data/generation_storage.dart';
import 'package:regalos/features/family/data/generation_store.dart';
import 'package:regalos/features/sync/application/generation_v2.dart';
import 'package:regalos/features/sync/application/migration_v2.dart';
import 'package:regalos/features/sync/application/pairing_v2_controller.dart';
import 'package:regalos/features/sync/application/recovery_providers.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/data/sync_config.dart';

import '../helpers/fake_sync_server.dart';
import '../helpers/host_person.dart';
import '../helpers/legacy_family_fixture.dart';
import '../helpers/memory_stores.dart';
import '../helpers/pump_app.dart';
import '../helpers/unread_secret_store.dart';
import 'recovery_engine_test.dart' show RecoveryWorker;
import 'sync_harness.dart' show kFastTiming;

const _names = ['family.syncV2', kDeviceKeysSecret];
const _kept = ['family.key', ..._names];

/// Like the native store: what read as missing is remembered as missing until
/// the next inventory.
class _RememberingStore extends UnreadSecretStore {
  final _missed = <String>{};

  @override
  Future<String?> read(String key) async {
    if (_missed.contains(key)) return null;
    final value = await super.read(key);
    if (value == null) _missed.add(key);
    return value;
  }

  @override
  Future<void> write(String key, String value) {
    _missed.remove(key);
    return super.write(key, value);
  }

  @override
  Future<List<String>> listKeys() async {
    final keys = await super.listKeys();
    _missed.removeWhere(keys.contains);
    return keys;
  }
}

final _ensureV2 = Provider<Future<Object?>>((ref) => ensureV2Family(ref));
final _finishPending = Provider<Future<Object?>>((ref) => finishPendingV2(ref));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late RecoveryWorker worker;
  late _RememberingStore secrets;
  late FakePhone phone;

  Future<FakePhone> open(UnreadSecretStore secrets) async {
    final phone = FakePhone(
      secrets: secrets,
      prefs: await mockPrefs(),
      syncHost: null,
      extraOverrides: [
        syncHostProvider.overrideWithValue('sync.test'),
        invitationOriginProvider.overrideWithValue(''),
        syncTransportProvider.overrideWithValue(FakeSyncServer().connect()),
        syncV2TransportProvider.overrideWithValue(worker.client),
        recoveryTransportProvider.overrideWithValue(worker),
        syncTimingProvider.overrideWithValue(kFastTiming),
      ],
    );
    addTearDown(phone.dispose);
    phone.container.read(syncControllerProvider);
    await phone.container.read(familyControllerProvider.future);
    return phone;
  }

  Future<void> createFamily(FakePhone phone) async {
    await phone.container
        .read(familyControllerProvider.notifier)
        .createFamily(deviceName: 'Pixel');
    await hostWithPerson(phone);
  }

  setUp(() async {
    worker = RecoveryWorker();
    secrets = _RememberingStore();
    phone = await open(secrets);
  });

  /// The names of the installed generation, whatever its namespace is.
  Future<List<String>> physical(List<String> names) async {
    final prefix = await (GenerationSecretStore.active(
      secrets,
    ) as GenerationSecretStore).prefix();
    return [for (final name in names) '$prefix$name'];
  }

  Future<Map<String, String?>> keys() async => {
    for (final name in await physical(_kept)) name: secrets.values[name],
  };

  Future<void> silence(int times) async {
    for (final name in await physical(_names)) {
      expect(secrets.values, contains(name));
      secrets.unread[name] = times;
    }
  }

  Future<String> listOnServer() async {
    final store = phone.container.read(familyStoreProvider);
    final syncId = (await store.readSyncV2())!.syncId;
    expect(worker.worker.hasList(syncId), isTrue);
    return syncId;
  }

  PairingV2HostState hostState() => phone.container.read(pairingV2HostProvider);
  Future<void> invite() => phone.container
      .read(pairingV2HostProvider.notifier)
      .start(guestPerson: kGuestGiver);
  RecoveryApplication recovery() =>
      phone.container.read(recoveryApplicationProvider.notifier);

  for (final directory in [false, true]) {
    group(directory ? 'with a directory' : 'without a directory', () {
      late Map<String, String?> before;

      setUp(() async {
        await createFamily(phone);
        await acceptRg4PrivacyNotice(phone);
        if (directory) {
          await phone.container.read(generationStoreProvider).adoptCurrent();
        }
        expect(secrets.values.containsKey(generationDirectoryKey), directory);
        before = await keys();
        expect(before.values, everyElement(isNotNull));
      });

      test('Invite: missing once goes unnoticed', () async {
        await silence(1);
        await invite();
        expect(await keys(), before);
        expect(hostState().phase, PairingV2HostPhase.waiting);
      });

      test('Invite: it says that it failed, and works later', () async {
        await silence(kAlways);
        await invite();
        expect(hostState().phase, PairingV2HostPhase.failed);
        expect(hostState().failureCode, 'migration:FamilyStoreUnavailable');
        expect(await keys(), before);

        secrets.unread.clear();
        await invite();
        expect(hostState().phase, PairingV2HostPhase.waiting);
        expect(await keys(), before);
      });

      test('Delete everything: missing once still leaves the server', () async {
        await invite();
        final syncId = await listOnServer();
        await silence(1);
        expect(
          await phone.container
              .read(syncControllerProvider.notifier)
              .stopSyncingForErase(),
          EraseRemoteDeparture.complete,
        );
        expect(worker.worker.hasList(syncId), isFalse);
      });

      test('an identity lost for good is not taken for a list that never '
          'left the phone', () async {
        await invite();
        final syncId = await listOnServer();
        for (final name in await physical(['family.syncV2'])) {
          secrets.values.remove(name);
        }
        final sync = phone.container.read(syncControllerProvider.notifier);
        expect(await sync.stopSyncing(), FamilyRemoteExit.pending);
        expect(
          await sync.stopSyncingForErase(),
          EraseRemoteDeparture.webUnconfirmed,
          reason: 'without the v2 identity, browser access cannot be checked',
        );
        expect(worker.worker.hasList(syncId), isTrue);
      });

      test('Invite without inventory changes nothing', () async {
        await silence(kAlways);
        secrets.failsToList = true;
        await invite();
        expect(hostState().phase, PairingV2HostPhase.failed);
        expect(await keys(), before);
      });

      test('recovery code: missing once goes unnoticed', () async {
        await silence(1);
        expect((await recovery().createCode()).words, hasLength(24));
        expect(await keys(), before);
      });

      test('recovery code: it says that it failed, and works later', () async {
        await silence(kAlways);
        await expectLater(
          recovery().createCode(),
          throwsA(
            isA<RecoveryApplicationException>().having(
              (e) => e.code,
              'code',
              'local_storage_unavailable',
            ),
          ),
        );
        expect(await keys(), before);

        secrets.unread.clear();
        expect((await recovery().createCode()).words, hasLength(24));
        expect(await keys(), before);
      });

      // With a directory, that change has its own journal.
      if (!directory) {
        test('a new generation left half done keeps the keys', () async {
          final store = phone.container.read(familyStoreProvider);
          final device = (await physical([kDeviceKeysSecret])).single;
          await store.savePendingV2((await PendingV2.fresh()).toJson());
          await silence(kAlways);
          await expectLater(
            phone.container.refresh(_finishPending),
            throwsA(isA<Exception>()),
          );
          expect(await keys(), before);

          secrets.unread.clear();
          await secrets.listKeys();
          await phone.container.refresh(_finishPending);
          expect(secrets.values[device], before[device]);
        });
      }

      test('opening an invitation keeps the keys', () async {
        final other = await open(UnreadSecretStore());
        await createFamily(other);
        await acceptRg4PrivacyNotice(other);
        await other.container
            .read(pairingV2HostProvider.notifier)
            .start(guestPerson: kGuestGiver);
        final link = other.container.read(pairingV2HostProvider).link!;
        final id = link.substring(link.indexOf('#') + 1);
        final guest = phone.container.read(pairingV2GuestProvider.notifier);
        PairingV2GuestState state() =>
            phone.container.read(pairingV2GuestProvider);

        await silence(kAlways);
        await guest.begin(id);
        expect(state().phase, PairingV2GuestPhase.failed);
        expect(await keys(), before);

        secrets.unread.clear();
        await secrets.listKeys();
        await guest.begin(id);
        expect(state().phase, PairingV2GuestPhase.confirmReplace);
        expect(await keys(), before);
      });
    });
  }

  group('a family that is not in v2 yet', () {
    for (final legacy in [false, true]) {
      test('${legacy ? 'from an older version' : 'created here'}: '
          'its first invitation works', () async {
        if (legacy) useLegacyFamilyFormat();
        await createFamily(phone);
        for (final name in _names) {
          expect(secrets.values, isNot(contains(name)));
        }
        if (!legacy) await acceptRg4PrivacyNotice(phone);
        await invite();
        expect(hostState().phase, PairingV2HostPhase.waiting);
        for (final name in _names) {
          expect(secrets.values, contains(name));
        }
      });
    }

    test('it only takes the inventory while it has no v2', () async {
      await createFamily(phone);
      secrets.lists = 0;
      await phone.container.refresh(_ensureV2);
      expect(secrets.lists, lessThanOrEqualTo(2));
      secrets.lists = 0;
      await phone.container.refresh(_ensureV2);
      expect(secrets.lists, 0);
    });
  });
}
