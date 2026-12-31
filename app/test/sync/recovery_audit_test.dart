import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:clock/clock.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:regalos/core/platform/monotonic.dart';
import 'package:regalos/core/sync/access_policy.dart' show livePeopleOf;
import 'package:regalos/core/sync/common_envelope_v4.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/device_keys.dart';
import 'package:regalos/core/sync/device_registry.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/recovery.dart';
import 'package:regalos/core/sync/recovery_locator.dart';
import 'package:regalos/core/sync/wish_boundary.dart' show FamilyDocPurpose;
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/family/data/recovery_store.dart';
import 'package:regalos/features/family/data/generation_storage.dart';
import 'package:regalos/features/family/data/generation_store.dart';
import 'package:regalos/features/family/data/gift_delete_store.dart';
import 'package:regalos/features/recovery/presentation/recovery_problem.dart';
import 'package:regalos/features/settings/application/erase_all.dart';
import 'package:regalos/features/sync/application/app_sync_v2_local.dart'
    show AppSyncV2Local, v2FamilyLockProvider;
import 'package:regalos/features/sync/application/recovery_controller.dart';
import 'package:regalos/features/sync/application/recovery_engine.dart';
import 'package:regalos/features/sync/application/recovery_providers.dart';
import 'package:regalos/features/sync/application/pairing_v2_controller.dart';
import 'package:regalos/features/sync/application/surprise_migration.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/application/sync_v2_engine.dart';
import 'package:regalos/features/sync/application/migration_v2.dart';
import 'package:regalos/features/sync/application/v2_family_lock.dart';
import 'package:regalos/features/sync/application/v2_health.dart';
import 'package:regalos/features/sync/domain/sync_status.dart';
import 'package:regalos/features/sync/data/sync_endpoint.dart';
import 'package:regalos/features/sync/data/recovery_transport.dart';
import 'package:regalos/features/sync/data/sync_config.dart';
import 'package:regalos/features/sync/data/sync_transport.dart';
import 'package:regalos/features/sync/data/sync_transport_common.dart';
import 'package:regalos/features/sync/data/sync_transport_v2.dart';

import '../helpers/confirmed_replace.dart';
import '../helpers/fake_sync_server.dart';
import '../helpers/host_person.dart';
import '../helpers/legacy_family_fixture.dart';
import '../helpers/memory_stores.dart';
import '../helpers/pump_app.dart';
import '../helpers/unread_secret_store.dart';
import 'recovery_engine_test.dart' show RecoveryWorker;
import 'sync_harness.dart' show eventually, kFastTiming;

class AuditWorker extends RecoveryWorker {
  int puts = 0;
  String? failPut;
  Future<RecoveryResponse?> Function(RecoveryRequest)? intercept;
  Future<void> Function(String method, Uri uri)? beforeSyncRequest;
  Future<SyncResponse?> Function(String method, Uri uri)? interceptSync;

  @override
  Future<SyncResponse> syncSend(
    String method,
    Uri uri, {
    Object? body,
    Map<String, String> headers = const {},
  }) async {
    await beforeSyncRequest?.call(method, uri);
    final intercepted = await interceptSync?.call(method, uri);
    if (intercepted != null) return intercepted;
    return super.syncSend(method, uri, body: body, headers: headers);
  }

  @override
  Future<RecoveryResponse> send(RecoveryRequest request) async {
    final intercepted = await intercept?.call(request);
    if (intercepted != null) return intercepted;
    if (request.method == 'PUT') {
      puts++;
      if (failPut != null) {
        return RecoveryResponse(409, body: {'error': failPut});
      }
    }
    return super.send(request);
  }
}

/// Runs [beforeNext] ahead of a transaction, as an edit queued first would.
class _GapLock extends V2FamilyLock {
  Future<void> Function()? beforeNext;
  int skip = 0;

  @override
  Future<T> run<T>(Future<T> Function() transaction) {
    final before = beforeNext;
    if (before == null || skip-- > 0) return super.run(transaction);
    beforeNext = null;
    return before().then((_) => super.run(transaction));
  }
}

class _RetiredV1Transport extends BaseSyncTransport {
  _RetiredV1Transport() : super(SyncEndpoint.parse('https://sync.test')!);
  int requests = 0;

  @override
  Future<SyncResponse> send(
    String method,
    Uri uri, {
    SyncCredentials? auth,
    Object? body,
    Map<String, String> headers = const {},
  }) async {
    requests++;
    return SyncResponse(
      410,
      const {},
      Uint8List.fromList(utf8.encode('{"error":"gone"}')),
    );
  }

  @override
  Stream<SyncEvent> watch(SyncCredentials auth, {int? since}) =>
      const Stream.empty();

  @override
  void close() {}
}

class _FailingRecoveryFiles extends MemoryFileStore {
  bool failRead = false;

  @override
  Future<Uint8List?> read(String name) {
    if (failRead && name == recoveryJournalFile) {
      throw const FileSystemException('journal read failed');
    }
    return super.read(name);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AuditWorker w;
  late Directory temp;
  setUp(() {
    w = AuditWorker();
    temp = Directory.systemTemp.createTempSync('recovery-audit');
  });
  tearDown(() => temp.deleteSync(recursive: true));

  Future<FakePhone> phone({
    MemoryFileStore? files,
    MemorySecretStore? secrets,
    SyncTransport? v1,
    bool Function()? recoveryAvailable,
    V2FamilyLock? lock,
    MonotonicNow? monotonic,
  }) async {
    final p = FakePhone(
      temp: temp,
      monotonic: monotonic,
      files: files,
      secrets: secrets,
      prefs: await mockPrefs(),
      syncHost: null,
      extraOverrides: [
        syncHostProvider.overrideWithValue('sync.test'),
        syncTransportProvider.overrideWithValue(
          v1 ?? FakeSyncServer().connect(),
        ),
        syncV2TransportProvider.overrideWithValue(w.client),
        recoveryTransportProvider.overrideWith(
          (ref) => recoveryAvailable?.call() == false ? null : w,
        ),
        syncTimingProvider.overrideWithValue(kFastTiming),
        if (lock != null) v2FamilyLockProvider.overrideWithValue(lock),
      ],
    );
    addTearDown(p.dispose);
    p.container.read(syncControllerProvider);
    await p.container.read(familyControllerProvider.future);
    return p;
  }

  Future<void> create(FakePhone p) async {
    await p.container
        .read(familyControllerProvider.notifier)
        .createFamily(deviceName: 'Aritz');
    await acceptRg4PrivacyNotice(p);
  }

  /// Leaves [name] pending in the active generation, as a cut would.
  void mark(FakePhone p, String name) {
    final identity = p.secrets.values.keys.singleWhere(
      (key) => key.endsWith('family.syncV2'),
    );
    p.secrets.values[identity.replaceFirst('syncV2', name)] = 'true';
  }

  Future<void> edit(FakePhone p, int i) => p.container
      .read(familyControllerProvider.notifier)
      .upsertRecipient(
        Recipient(id: 'p$i', name: 'Leo', colorIndex: 0, archived: false),
      );

  test(
    'a creation quota stays distinguishable on retry and delays the PUT',
    () async {
      final p = await phone();
      await create(p);
      final app = p.container.read(recoveryApplicationProvider.notifier);
      final sync = p.container.read(syncControllerProvider.notifier);
      final now = DateTime.now();
      const wait = Duration(hours: 1);
      var attempts = 0;
      w.interceptSync = (method, uri) async {
        if (method == 'PUT' && uri.pathSegments.length == 3) {
          attempts++;
          return SyncResponse(429, {
            'retry-after': wait.inSeconds.toString(),
          }, Uint8List.fromList(utf8.encode('{"error":"rate_limited"}')));
        }
        return null;
      };

      await withClock(Clock.fixed(now), () async {
        final quota = isA<RecoveryApplicationException>()
            .having((error) => error.code, 'code', 'rateLimited')
            .having((error) => error.retryAt, 'retryAt', now.add(wait));
        await expectLater(app.createCode(), throwsA(quota));
        await sync.waitForCurrentSync();
        await expectLater(app.createCode(), throwsA(quota));
        await expectLater(app.retry(), throwsA(quota));
        expect(attempts, 1);
      });

      w.interceptSync = null;
      await withClock(Clock.fixed(now.add(wait)), () async {
        expect((await app.createCode()).words, hasLength(24));
      });
      expect(w.worker.createdLists, 1);
    },
  );

  test('creates a recovery code on cold start with a tombstone', () async {
    final p = await phone();
    await create(p);
    await edit(p, 1);
    final store = p.container.read(familyStoreProvider);
    final saved = (await store.load())!;
    await store.saveDoc(
      saved.doc.delete(
        HlcClock(node: saved.identity.node, last: saved.doc.maxStamp),
        Collections.recipients,
        'p1',
      ),
    );
    p.restart(temp: temp);

    final display = await p.container
        .read(recoveryApplicationProvider.notifier)
        .createCode()
        .timeout(const Duration(seconds: 10));

    expect(display.words, hasLength(24));
    final family = await p.container.read(familyControllerProvider.future);
    expect(family.doc.record(Collections.recipients, 'p1')!.isDeleted, isTrue);
  });

  test(
    'word confirmation is durable, local and bound to the displayed code',
    () async {
      final p = await phone();
      await create(p);
      final app = p.container.read(recoveryApplicationProvider.notifier);
      final display = await app.createCode();
      expect(
        p.container.read(recoveryStatusProvider).readiness,
        RecoveryReadiness.confirmationPending,
      );
      expect(await app.hasCodeDisplay(), isFalse);
      await app.refresh();
      expect(
        p.container.read(recoveryStatusProvider).readiness,
        RecoveryReadiness.confirmationPending,
      );
      await p.container
          .read(syncControllerProvider.notifier)
          .suspendForRecovery();
      w.offline = true;
      await app.confirmCreatedCode(display);
      await app.refresh();
      expect(
        p.container.read(recoveryStatusProvider).readiness,
        RecoveryReadiness.prepared,
      );
      w.offline = false;
      final next = await app.rotateCode();
      await expectLater(
        app.confirmCreatedCode(display),
        throwsA(isA<RecoveryApplicationException>()),
      );
      expect(
        p.container.read(recoveryStatusProvider).readiness,
        RecoveryReadiness.confirmationPending,
      );
      await app.confirmCreatedCode(next);
      expect(
        p.container.read(recoveryStatusProvider).readiness,
        RecoveryReadiness.prepared,
      );
    },
  );

  test('M1 retire offline then cancel does not delete on sync', () async {
    final p = await phone();
    await create(p);
    final app = p.container.read(recoveryApplicationProvider.notifier);
    await app.createCode();
    final store = p.container.read(familyStoreProvider);
    final sid = (await store.readSyncV2())!.syncId;
    final sync = p.container.read(syncControllerProvider.notifier);
    w.offline = true;
    await expectLater(
      app.retireCode(),
      throwsA(isA<RecoveryApplicationException>()),
    );
    await sync.suspendForRecovery();
    w.offline = false;
    await app.cancelMaintenance();
    expect(await store.recoveryRemovalPending(), isFalse);
    sync.finishRecoveryClaim();
    await sync.syncNow();
    expect(await store.recoveryRemovalPending(), isFalse);
    expect(w.worker.hasList(sid), isTrue);
    expect((await store.readSyncV2())!.syncId, sid);
    expect(
      p.container.read(recoveryStatusProvider).readiness,
      RecoveryReadiness.confirmationPending,
    );
  });

  for (final action in ['dismiss', 'sync']) {
    test('M1 stale closed retirement is cleared by $action', () async {
      final p = await phone();
      await create(p);
      final app = p.container.read(recoveryApplicationProvider.notifier);
      await app.createCode();
      final sync = p.container.read(syncControllerProvider.notifier);
      await sync.suspendForRecovery();
      final store = p.container.read(familyStoreProvider);
      final sid = (await store.readSyncV2())!.syncId;
      await store.setRecoveryRemovalPending(true);
      if (action == 'dismiss') {
        await app.dismissFailure();
        expect(await store.recoveryRemovalPending(), isFalse);
      }
      sync.finishRecoveryClaim();
      await sync.syncNow();
      expect(await store.recoveryRemovalPending(), isFalse);
      expect(w.worker.hasList(sid), isTrue);
    });
  }

  test(
    'M2 missing maintenance transport keeps the removal and syncs normally',
    () async {
      var available = true;
      final p = await phone(recoveryAvailable: () => available);
      await create(p);
      await p.container.read(recoveryApplicationProvider.notifier).createCode();
      final sync = p.container.read(syncControllerProvider.notifier);
      await sync.suspendForRecovery();
      final store = p.container.read(familyStoreProvider);
      await store.setRecoveryRemovalPending(true);
      available = false;
      p.container.invalidate(recoveryTransportProvider);
      sync.finishRecoveryClaim();
      await sync.syncNow();
      // Nobody can answer for the code: it was asked for, so it is remembered.
      expect(await store.recoveryRemovalPending(), isTrue);
      expect(p.container.read(syncControllerProvider).phase, SyncPhase.synced);
    },
  );

  test(
    'M2 permanent retirement failure keeps list and allows normal sync',
    () async {
      final p = await phone();
      await create(p);
      final app = p.container.read(recoveryApplicationProvider.notifier);
      await app.createCode();
      final store = p.container.read(familyStoreProvider);
      final sid = (await store.readSyncV2())!.syncId;
      final sync = p.container.read(syncControllerProvider.notifier);
      w.offline = true;
      await expectLater(
        app.retireCode(),
        throwsA(isA<RecoveryApplicationException>()),
      );
      await sync.suspendForRecovery();
      w.offline = false;
      w.intercept = (r) async => r.method == 'DELETE'
          ? RecoveryResponse(403, body: {'error': 'mobile_required'})
          : null;
      sync.finishRecoveryClaim();
      await sync.syncNow();
      expect(await store.recoveryRemovalPending(), isFalse);
      expect(w.worker.hasList(sid), isTrue);
      expect(p.container.read(syncControllerProvider).phase, SyncPhase.synced);
    },
  );

  test('M2 retirement after DELETE supersedes pending renewal with local generation', () async {
    useLegacyFamilyFormat();
    final p = await phone();
    await create(p);
    final app = p.container.read(recoveryApplicationProvider.notifier);
    await app.createCode();
    final store = p.container.read(familyStoreProvider);
    final old = (await store.readSyncV2())!.syncId;
    final generations = p.container.read(generationStoreProvider);
    await generations.prepare(operationId: encodeBase64Url(List.filled(16, 9)));
    final doc = (await store.load())!.doc.toJson();
    await app.retireCode();
    expect(w.worker.hasList(old), isFalse);
    expect((await store.readSyncV2())!.syncId, isNot(old));
    expect(await store.remoteSyncEnabled(), isFalse);
    expect(await store.recoveryRemovalPending(), isFalse);
    expect((await store.load())!.doc.toJson(), doc);
    expect(await generations.journal.read(), isNull);
    await p.container.read(syncControllerProvider.notifier).syncNow();
    expect(
      p.container.read(syncControllerProvider).phase,
      SyncPhase.waitingForPeer,
    );
    expect((await app.createCode()).words, hasLength(24));
  });

  // Without the service's own error code the answer comes from the network in
  // between: it settles nothing, so the acknowledgement waits for the next round.
  for (final (status, error) in [
    (401, 'unauthorized'),
    (403, 'forbidden'),
    (403, 'forbidden_role'),
    (403, null),
    (404, null),
    (404, 'not_found'),
    (429, 'rate_limited'),
    (0, null),
    (401, null),
  ]) {
    test(
      'B1 checkpoint acknowledgement $status (${error ?? 'no Worker error'}) '
      'never blocks normal sync',
      () async {
        var elapsed = Duration.zero;
        final p = await phone(monotonic: () => elapsed);
        await create(p);
        await p.container
            .read(recoveryApplicationProvider.notifier)
            .createCode();
        final sync = p.container.read(syncControllerProvider.notifier);
        await sync.suspendForRecovery();
        final store = p.container.read(familyStoreProvider);
        final sid = (await store.readSyncV2())!.syncId;
        final ack = {
          'syncId': sid,
          'inviteId': encodeBase64Url(List.filled(16, 8)),
        };
        await store.savePendingInviteAcknowledgement(ack);
        var normalGets = 0;
        w.interceptSync = (method, uri) async {
          if (uri.path.endsWith('/checkpoint')) {
            if (status == 0) {
              throw const SyncTransportException(
                SyncFailure.network,
                'offline',
              );
            }
            final body = error == null
                ? '<html>'
                : jsonEncode({'error': error});
            return SyncResponse(status, const {}, utf8.encode(body));
          }
          if (method == 'GET' && uri.path == '/v2/lists/$sid') normalGets++;
          return null;
        };
        sync.finishRecoveryClaim();
        await sync.syncNow();
        expect(normalGets, greaterThan(0));
        expect(
          p.container.read(syncControllerProvider).phase,
          SyncPhase.synced,
        );
        expect(
          await store.pendingInviteAcknowledgement(),
          error == null || status == 429 ? ack : isNull,
        );
        w.interceptSync = null;
        // Past the pause the service's 429 asks for.
        elapsed += const Duration(seconds: 6);
        await sync.syncNow();
        expect(await store.pendingInviteAcknowledgement(), isNull);
      },
    );
  }

  test('B5 retired v1 copy is forgotten without asking the server', () async {
    final v1 = _RetiredV1Transport();
    final p = await phone(v1: v1);
    await create(p);
    final store = p.container.read(familyStoreProvider);
    await p.container.read(recoveryApplicationProvider.notifier).createCode();
    final sync = p.container.read(syncControllerProvider.notifier);
    await sync.suspendForRecovery();
    await store.saveLegacyV1(
      LegacyV1(
        listId: 'old',
        key: await FamilyKey.generate(),
        since: DateTime.utc(2026),
        nodes: const {},
      ).toJson(),
    );
    WidgetsBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.paused,
    );
    WidgetsBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    sync.finishRecoveryClaim();
    await sync.syncNow();
    await eventually(
      () async => await store.readLegacyV1() == null,
      reason: 'retired v1 forgotten',
    );
    expect(v1.requests, 0);
    WidgetsBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.paused,
    );
    WidgetsBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    await sync.syncNow();
    expect(v1.requests, 0);
  });

  test(
    'privacy: enabling after stopping the only phone does not upload again',
    () async {
      final p = await phone();
      await create(p);
      await p.container.read(recoveryApplicationProvider.notifier).createCode();
      final sync = p.container.read(syncControllerProvider.notifier);
      await sync.stopSyncing();
      await sync.setEnabled(true);
      final store = p.container.read(familyStoreProvider);
      expect(await store.remoteSyncEnabled(), isFalse);
      expect(w.worker.hasList((await store.readSyncV2())!.syncId), isFalse);
      expect(
        p.container.read(syncControllerProvider).phase,
        SyncPhase.waitingForPeer,
      );
      await acceptRg4PrivacyNotice(p);
      await p.container.read(recoveryApplicationProvider.notifier).createCode();
      expect(w.worker.hasList((await store.readSyncV2())!.syncId), isTrue);
      expect(await store.remoteSyncEnabled(), isTrue);
    },
  );

  for (final role in ['device', 'web']) {
    test(
      'privacy: code removal keeps the list while another $role has access',
      () async {
        final p = await phone();
        await create(p);
        final app = p.container.read(recoveryApplicationProvider.notifier);
        await app.createCode();
        final store = p.container.read(familyStoreProvider);
        final sid = (await store.readSyncV2())!.syncId;
        w.worker.addCredentialForTesting(
          sid,
          'nora',
          Uint8List(32),
          role: role,
        );
        expect(await app.removalStopsRemoteSync(), isFalse);
        await app.retireCode();
        expect(w.worker.hasList(sid), isTrue);
        expect((await store.readSyncV2())!.syncId, sid);
        expect(await store.remoteSyncEnabled(), isFalse);
        expect(await store.recoveryRemovalPending(), isFalse);
        // The other credential leaves after code removal. The next round must
        // retire the old copy and select a local generation without uploading.
        await w.client.revoke(
          V2Auth(syncId: sid, deviceId: 'nora', credential: Uint8List(32)),
          'nora',
        );
        await p.container.read(syncControllerProvider.notifier).syncNow();
        expect(w.worker.hasList(sid), isFalse);
        expect((await store.readSyncV2())!.syncId, isNot(sid));
        expect(await store.remoteSyncEnabled(), isFalse);
        expect(
          p.container.read(syncControllerProvider).phase,
          SyncPhase.waitingForPeer,
        );
        final requests = <String>[];
        w.beforeSyncRequest = (method, uri) async => requests.add(method);
        await p.container.read(syncControllerProvider.notifier).syncNow();
        expect(requests, isEmpty);
      },
    );
  }

  test('privacy: create code, pair a phone, remove code, then remove the phone stays local', () async {
    final a = await phone();
    final b = await phone();
    await a.container
        .read(familyControllerProvider.notifier)
        .createFamily(deviceName: 'Aritz');
    // Choose the founding identity before publishing the first RG 4 common.
    await hostWithPerson(a, id: kGuestGiver);
    await acceptRg4PrivacyNotice(a);
    final recovery = a.container.read(recoveryApplicationProvider.notifier);
    await recovery.createCode();
    final store = a.container.read(familyStoreProvider);
    final sid = (await store.readSyncV2())!.syncId;
    // 1.0.6: los dos móviles, de quien solo regala: nadie protege a nadie, así
    // que al quitar el otro no quedan slots suyos que conservar.
    final host = a.container.read(pairingV2HostProvider.notifier);
    final guest = b.container.read(pairingV2GuestProvider.notifier);
    await host.start(guestPerson: kGuestGiver);
    final link = a.container.read(pairingV2HostProvider).link!;
    await guest.begin(link.substring(link.indexOf('#') + 1));
    await guest.choosePerson(null);
    await eventually(
      () =>
          a.container.read(pairingV2HostProvider).phase ==
              PairingV2HostPhase.compare &&
          b.container.read(pairingV2GuestProvider).phase ==
              PairingV2GuestPhase.compare,
      reason: 'both phones compare the pairing code',
    );
    guest.confirmCode();
    await host.confirm();
    await eventually(
      () =>
          b.container.read(pairingV2GuestProvider).phase ==
          PairingV2GuestPhase.done,
      reason: 'second phone installed',
    );
    final sync = a.container.read(syncControllerProvider.notifier);
    await sync.syncNow();
    await recovery.retireCode();
    expect(w.worker.hasList(sid), isTrue);
    expect(await store.remoteSyncEnabled(), isFalse);
    await edit(a, 7);
    await sync.syncNow();
    await b.container.read(syncControllerProvider.notifier).syncNow();
    expect(
      b.container
          .read(familyControllerProvider)
          .value!
          .fullView
          .recipients
          .any((r) => r.id == 'p7'),
      isTrue,
    );
    final peer = (await b.container.read(familyStoreProvider).readSyncV2())!;
    await sync.removeDevice(peer.deviceId);
    expect(w.worker.hasList(sid), isFalse);
    expect((await store.readSyncV2())!.syncId, isNot(sid));
    final requests = <String>[];
    w.beforeSyncRequest = (method, uri) async => requests.add(method);
    await sync.syncNow();
    expect(requests, isEmpty);
    expect(
      a.container.read(syncControllerProvider).phase,
      SyncPhase.waitingForPeer,
    );
  });

  for (final knownAccess in [
    'alone',
    'phone',
    'web',
    'inactiveWeb',
    'departed',
    'pending',
    'pendingUnbacked',
  ]) {
    test(
      'privacy: offline removal preview is read-only with $knownAccess',
      () async {
        final p = await phone();
        await create(p);
        final app = p.container.read(recoveryApplicationProvider.notifier);
        await app.createCode();
        await p.container
            .read(syncControllerProvider.notifier)
            .suspendForRecovery();
        final store = p.container.read(familyStoreProvider);
        final identity = (await store.readSyncV2())!;
        if (knownAccess == 'phone' ||
            knownAccess == 'departed' ||
            knownAccess == 'inactiveWeb') {
          final keys = (await p.container
              .read(deviceKeysStoreProvider)
              .read())!;
          final peerKeys = await DeviceKeys.generate();
          var registry = (await store.readRegistry())!;
          final owner = registry.records.singleWhere(
            (r) => r.deviceId == identity.deviceId,
          );
          final peer = await DeviceRecord.create(
            keys: peerKeys,
            listId: identity.listId,
            deviceId: 'nora-phone',
            personId: null,
          );
          registry = await registry.withRecord(peer);
          registry = await registry.withVouch(
            await Vouch.create(keys: keys, voucher: owner, record: peer),
          );
          if (knownAccess == 'inactiveWeb') {
            final web = await DeviceRecord.create(
              keys: await DeviceKeys.generate(),
              listId: identity.listId,
              deviceId: 'nora-web',
              personId: null,
              kind: DeviceKind.web,
            );
            registry = await registry.withRecord(web);
            registry = await registry.withVouch(
              await Vouch.create(keys: peerKeys, voucher: peer, record: web),
            );
            final view = await registry.viewFor(
              me: identity.deviceId,
              mySigningKey: keys.publicKeys.signing,
              livePeople: const {},
            );
            registry = (await revokeDevice(
              registry: registry,
              view: view,
              myKeys: keys,
              deviceId: peer.deviceId,
            )).registry;
            final removed = await registry.viewFor(
              me: identity.deviceId,
              mySigningKey: keys.publicKeys.signing,
              livePeople: const {},
            );
            expect(removed.members, [identity.deviceId]);
            expect(removed.pending, isEmpty);
            expect(removed.inactiveWebs.single.deviceId, web.deviceId);
          }
          await store.saveRegistry(registry);
        }
        final cached = V2SyncState.fromJson(await store.readSyncV2State());
        await store.saveSyncV2State(
          cached
              .copyWith(
                pendingRevocations: knownAccess == 'pending'
                    ? {'nora-phone'}
                    : {},
                pendingUnbackedRevocations: knownAccess == 'pendingUnbacked'
                    ? {'nora-web'}
                    : {},
                health: V2Health(
                  unbackedCredentials: knownAccess == 'web' ? ['nora-web'] : [],
                  departedDevices: knownAccess == 'departed'
                      ? ['nora-phone']
                      : [],
                ),
              )
              .toJson(),
        );
        final status = p.container.read(recoveryStatusProvider);
        final secretsBefore = jsonEncode(p.secrets.values);
        final filesBefore = jsonEncode(p.files.files);
        final changes = <RecoveryStatus>[];
        final sub = p.container.listen(recoveryApplicationProvider, (_, next) {
          changes.add(next);
        });
        addTearDown(sub.close);
        w.offline = true;
        expect(
          await app.removalStopsRemoteSync(),
          knownAccess == 'alone' || knownAccess == 'departed',
        );
        expect(changes, isEmpty);
        expect(p.container.read(recoveryStatusProvider), same(status));
        // Compare without ever printing stored keys or recovery material.
        expect(jsonEncode(p.secrets.values) == secretsBefore, isTrue);
        expect(jsonEncode(p.files.files) == filesBefore, isTrue);
      },
    );
  }

  for (final (responseStatus, workerError, stopsRemoteSync) in [
    (403, 'revoked', false),
    (404, 'not_found', true),
    (404, 'revoked', false),
  ]) {
    test(
      'privacy: removal preview $responseStatus ($workerError) leaves recovery prepared',
      () async {
        final p = await phone();
        await create(p);
        final app = p.container.read(recoveryApplicationProvider.notifier);
        await app.createCode();
        await p.container
            .read(syncControllerProvider.notifier)
            .suspendForRecovery();
        final store = p.container.read(familyStoreProvider);
        final cached = V2SyncState.fromJson(await store.readSyncV2State());
        await store.saveSyncV2State(
          cached
              .copyWith(health: V2Health(unbackedCredentials: ['nora-web']))
              .toJson(),
        );
        final status = p.container.read(recoveryStatusProvider);
        w.interceptSync = (_, _) async => SyncResponse(
          responseStatus,
          const {},
          Uint8List.fromList(utf8.encode(jsonEncode({'error': workerError}))),
        );
        expect(await app.removalStopsRemoteSync(), stopsRemoteSync);
        expect(p.container.read(recoveryStatusProvider), same(status));
        expect(status.readiness, RecoveryReadiness.confirmationPending);
      },
    );
  }

  test('privacy: interrupted list deletion resumes retirement without uploading again', () async {
    final p = await phone();
    await create(p);
    final app = p.container.read(recoveryApplicationProvider.notifier);
    await app.createCode();
    final store = p.container.read(familyStoreProvider);
    final sid = (await store.readSyncV2())!.syncId;
    var failDelete = true;
    w.beforeSyncRequest = (method, uri) async {
      if (method == 'DELETE' && uri.path == '/v2/lists/$sid' && failDelete) {
        throw const SyncTransportException(SyncFailure.network, 'offline');
      }
    };
    expect(await app.removalStopsRemoteSync(), isTrue);
    await expectLater(
      app.retireCode(),
      throwsA(isA<RecoveryApplicationException>()),
    );
    expect(await store.recoveryRemovalPending(), isTrue);
    expect(w.worker.hasList(sid), isTrue);
    failDelete = false;
    await p.container.read(syncControllerProvider.notifier).syncNow();
    await eventually(
      () async => !await store.recoveryRemovalPending(),
      reason: 'retirement resumed',
    );
    expect(w.worker.hasList(sid), isFalse);
    expect(await store.remoteSyncEnabled(), isFalse);
  });

  test('privacy: removing the only code retires the list and stays local after enabling', () async {
    useLegacyFamilyFormat();
    final p = await phone();
    await create(p);
    final app = p.container.read(recoveryApplicationProvider.notifier);
    await app.createCode();
    final store = p.container.read(familyStoreProvider);
    await edit(p, 1);
    final localDoc = (await store.load())!.doc;
    final scope = FamilyDoc.empty(localDoc.listId).set(
      HlcClock(node: (await store.load())!.identity.node),
      Collections.gifts,
      'gift1',
      {'title': 'Bufanda', 'recipientId': 'p1', 'status': 'idea', 'year': 2026},
    );
    await store.saveScope('p1', scope);
    final old = (await store.readSyncV2())!.syncId;
    expect(w.worker.hasList(old), isTrue);
    await app.retireCode();
    expect(w.worker.hasList(old), isFalse);
    expect(await store.remoteSyncEnabled(), isFalse);
    expect((await store.load())!.doc.toJson(), localDoc.toJson());
    expect((await store.readScope('p1'))!.toJson(), scope.toJson());
    final sync = p.container.read(syncControllerProvider.notifier);
    await sync.setEnabled(true);
    final fresh = (await store.readSyncV2())!.syncId;
    expect(w.worker.hasList(fresh), isFalse);
    expect(
      p.container.read(syncControllerProvider).phase,
      SyncPhase.waitingForPeer,
    );
  });

  Future<AppSyncV2Local> migrateToRg4Epoch(FakePhone p) async {
    final store = p.container.read(familyStoreProvider);
    final local = await p.container.read(FutureProvider(ensureV2Family).future);
    final lock = p.container.read(v2FamilyLockProvider);
    final engine = SyncV2Engine(
      transport: w.client,
      local: local,
      withinRoundLock: lock.run,
    );
    final old = local.identity.syncId;
    // The test relay has no migration inventory endpoint. Serve the result
    // of an RG 2 to RG 4 cutover signed with the original epoch key.
    await lock.run(() async {
      await store.raiseCommonFormatFloor(2);
      await engine.ensureCreated();
      await SurpriseMigration.accept(local);
      final common = await local.common();
      final doc = common.set(
        HlcClock(node: local.identity.deviceId, last: common.maxStamp),
        Collections.surprises,
        'aritz-gift',
        {
          'title': 'Bufanda',
          'recipientId': 'aritz',
          'status': 'idea',
          'surprise': true,
          'year': 2026,
        },
      );
      final view = await (await local.registry()).viewFor(
        me: local.identity.deviceId,
        mySigningKey: local.keys.publicKeys.signing,
        livePeople: livePeopleOf(common),
      );
      final keys = (await local.readCommonKeys())!;
      w.worker.setCommonForTesting(
        old,
        await sealCommonEnvelopeV4Epoch(
          doc: doc,
          candidate: keys.keyring.entry(keys.lastKid!)!.candidate,
          writer: view.self,
          revision: keys.revision + 1,
          signer: local.keys,
          purpose: FamilyDocPurpose.sync,
        ),
        minCommonFormat: kCommonEnvelopeV4Version,
      );
    });
    await engine.sync();
    expect(await store.readCommonKeyMode(), CommonKeyMode.epoch);
    return local;
  }

  test(
    'removing the only recovery code allows a new RG 4 invitation',
    () async {
      useLegacyFamilyFormat();
      final p = await phone();
      await create(p);
      await hostWithPerson(p);
      final local = await migrateToRg4Epoch(p);
      final old = local.identity.syncId;
      final store = p.container.read(familyStoreProvider);
      final app = p.container.read(recoveryApplicationProvider.notifier);
      final display = await app.createCode();
      final locator = await deriveRecoveryLocator(
        RecoveryCode.fromQrText(display.qrText),
      );
      final readCode = RecoveryRequest(
        'GET',
        '/v2/recoveries/${locator.recoveryId}',
        headers: {'X-Recovery-Cap': locator.readCap},
      );
      expect((await w.send(readCode)).status, 200);
      final before = (await store.load())!;
      expect(before.doc.record(Collections.surprises, 'aritz-gift'), isNotNull);
      expect(await app.removalStopsRemoteSync(), isTrue);

      await app.retireCode();

      expect(w.worker.hasList(old), isFalse);
      expect((await w.send(readCode)).status, 404);
      final fresh = (await store.readSyncV2())!.syncId;
      expect(fresh, isNot(old));
      expect(w.worker.hasList(fresh), isFalse);
      expect(await store.remoteSyncEnabled(), isFalse);
      expect(await store.readCommonFormatFloor(), kCommonEnvelopeV4Version);
      expect(await store.readCommonKeyMode(), CommonKeyMode.simple);
      final after = (await store.load())!;
      expect(after.key.toBase64Url() == before.key.toBase64Url(), isFalse);
      expect(after.doc.toJson(), before.doc.toJson());
      expect(after.identity.selfRecipientId, 'aritz');
      await p.container
          .read(syncControllerProvider.notifier)
          .waitForCurrentSync();
      final view = (await p.container
          .read(familyControllerProvider.notifier)
          .currentPersonView())!;
      expect(view.canWrite, isTrue);
      expect(view.ownPeople, contains('aritz'));
      expect(view.giftRecord('aritz-gift'), isNull);

      final host = p.container.read(pairingV2HostProvider.notifier);
      await host.start(guestPerson: kGuestGiver);
      expect(
        p.container.read(pairingV2HostProvider).phase,
        PairingV2HostPhase.waiting,
      );
      expect(w.worker.hasList(fresh), isTrue);
      expect(w.worker.hasList(old), isFalse);
      await host.cancel();
    },
  );

  for (final staleDelete in [false, true]) {
    test('pending recovery removal preserves the gift from the departing phone '
        '${staleDelete ? 'after a 412' : 'on the first attempt'}', () async {
      useLegacyFamilyFormat();
      final aritz = await phone();
      await create(aritz);
      await hostWithPerson(aritz);
      final family = aritz.container.read(familyControllerProvider.notifier);
      await family.upsertRecipient(
        const Recipient(
          id: 'nora',
          name: 'Nora',
          colorIndex: 1,
          archived: false,
        ),
      );
      final store = aritz.container.read(familyStoreProvider);
      final local = await migrateToRg4Epoch(aritz);
      final old = local.identity.syncId;
      final recovery = aritz.container.read(
        recoveryApplicationProvider.notifier,
      );
      await recovery.createCode();

      final nora = await phone();
      final host = aritz.container.read(pairingV2HostProvider.notifier);
      final guest = nora.container.read(pairingV2GuestProvider.notifier);
      await host.start(guestPerson: 'nora');
      final link = aritz.container.read(pairingV2HostProvider).link!;
      await guest.begin(link.substring(link.indexOf('#') + 1));
      await guest.choosePerson(null);
      await eventually(
        () =>
            aritz.container.read(pairingV2HostProvider).phase ==
                PairingV2HostPhase.compare &&
            nora.container.read(pairingV2GuestProvider).phase ==
                PairingV2GuestPhase.compare,
        reason: 'both phones compare the pairing code',
      );
      guest.confirmCode();
      await host.confirm();
      await eventually(
        () =>
            nora.container.read(pairingV2GuestProvider).phase ==
            PairingV2GuestPhase.done,
        reason: 'Nora’s phone has joined',
      );
      await acceptRg4PrivacyNotice(nora);

      final sync = aritz.container.read(syncControllerProvider.notifier);
      await sync.setEnabled(false);
      w.offline = true;
      await expectLater(
        recovery.retireCode(),
        throwsA(isA<RecoveryApplicationException>()),
      );
      expect(await store.recoveryRemovalPending(), isTrue);
      w.offline = false;

      const gift = Gift(
        id: 'nora-gift',
        recipientId: 'aritz',
        title: 'Libro',
        status: GiftStatus.idea,
        rawStatus: 'idea',
        surprise: true,
        year: 2026,
      );
      expect(
        await nora.container
            .read(familyControllerProvider.notifier)
            .upsertGift(gift),
        isTrue,
      );
      final noraSync = nora.container.read(syncControllerProvider.notifier);
      await noraSync.syncNow();
      final noraLocal = await nora.container.read(
        FutureProvider(ensureV2Family).future,
      );
      final published = peekCommonEnvelopeV4(
        w.worker.commonOf(old),
        expectedMode: CommonKeyMode.epoch,
      );
      expect(published.writer, noraLocal.identity.deviceId);
      Uint8List? concurrentCommon;
      if (staleDelete) {
        final common = await noraLocal.common();
        final updated = common.set(
          HlcClock(node: noraLocal.node, last: common.maxStamp),
          Collections.surprises,
          gift.id,
          {'title': 'Cuaderno'},
        );
        final view = await (await noraLocal.registry()).viewFor(
          rules: IdentityRules.common4,
          me: noraLocal.identity.deviceId,
          mySigningKey: noraLocal.keys.publicKeys.signing,
          livePeople: livePeopleOf(common),
        );
        final keys = (await noraLocal.readCommonKeys())!;
        concurrentCommon = await sealCommonEnvelopeV4Epoch(
          doc: updated,
          candidate: keys.keyring.entry(published.epoch!.kid)!.candidate,
          writer: view.self,
          revision: published.revision + 1,
          signer: noraLocal.keys,
          purpose: FamilyDocPurpose.sync,
        );
      }
      await noraSync.leaveFamily();
      expect(w.worker.devicesOf(old)[noraLocal.identity.deviceId], isTrue);
      expect(
        (await store.load())!.doc.record(Collections.surprises, gift.id),
        isNull,
      );

      var deletes = 0;
      final titlesBeforeDelete = <Object?>[];
      w.beforeSyncRequest = (method, uri) async {
        if (method != 'DELETE' || uri.path != '/v2/lists/$old') return;
        titlesBeforeDelete.add(
          (await store.load())!.doc.record(
            Collections.surprises,
            gift.id,
          )?['title'],
        );
        if (++deletes == 1 && concurrentCommon != null) {
          // Advance the actual relay version so the conditional DELETE fails.
          w.worker.setCommonForTesting(old, concurrentCommon);
        }
      };
      await sync.setEnabled(true);

      expect(
        titlesBeforeDelete,
        staleDelete ? ['Libro', 'Cuaderno'] : ['Libro'],
      );
      expect(w.worker.hasList(old), isFalse);
      expect(await store.recoveryRemovalPending(), isFalse);
      expect(await store.readCommonKeyMode(), CommonKeyMode.simple);
      expect((await store.readSyncV2())!.syncId, isNot(old));
      expect(
        (await store.load())!.doc.record(
          Collections.surprises,
          gift.id,
        )?['title'],
        staleDelete ? 'Cuaderno' : 'Libro',
      );
    });
  }

  test(
    'A3 terminal refusal releases intent and a new create delivers words',
    () async {
      final p = await phone();
      await create(p);
      w.failPut = 'recovery_limit';
      final app = p.container.read(recoveryApplicationProvider.notifier);
      await expectLater(
        app.createCode(),
        throwsA(isA<RecoveryApplicationException>()),
      );
      expect(await app.takeCreatedCode(), isNull);
      expect(p.container.read(recoveryStatusProvider).cause, 'recovery_limit');
      w.failPut = null;
      final display = await app.createCode();
      expect(display.words, hasLength(24));
      expect(await app.takeCreatedCode(), isNull);
    },
  );

  for (final action in ['create', 'createWith', 'joinV1', 'installV2']) {
    test(
      'ALTA-1 pending locating restore rejects $action with typed error',
      () async {
        final p = await phone();
        final family = p.container.read(familyControllerProvider.notifier);
        final store = p.container.read(recoveryStoreProvider);
        await store.saveRestore(
          RecoveryJournal(
            operationId: encodeBase64Url(List.filled(16, 7)),
            phase: RecoveryPhase.locating,
            data: {'entropy': encodeBase64Url(RecoveryCode.generate().entropy)},
          ),
        );
        Future<void> run() async {
          switch (action) {
            case 'create':
              await family.createFamily(deviceName: 'Aritz');
            case 'createWith':
              await family.createFamilyWith(deviceName: 'Aritz', region: 'ES');
            case 'joinV1':
              await family.joinFamily(
                payload: PairingPayload(
                  listId: 'other',
                  key: await FamilyKey.generate(),
                  deviceName: 'Nora',
                ),
              );
            case 'installV2':
              await family.installV2(
                listId: 'other',
                node: 'other-phone',
                key: await FamilyKey.generate(),
                doc: FamilyDoc.empty('other'),
              );
          }
        }

        await expectLater(
          run(),
          throwsA(
            isA<RecoveryApplicationException>().having(
              (e) => e.code,
              'code',
              'restore_pending',
            ),
          ),
        );
        expect(await p.container.read(familyStoreProvider).load(), isNull);
      },
    );
  }

  test(
    'BAJA-2 pending restore fails guest begin without escaping its future',
    () async {
      final p = await phone();
      await p.container
          .read(recoveryStoreProvider)
          .saveRestore(
            RecoveryJournal(
              operationId: encodeBase64Url(List.filled(16, 7)),
              phase: RecoveryPhase.locating,
              data: {
                'entropy': encodeBase64Url(RecoveryCode.generate().entropy),
              },
            ),
          );
      await p.container.read(pairingV2GuestProvider.notifier).begin('invite');
      final guest = p.container.read(pairingV2GuestProvider);
      expect(guest.phase, PairingV2GuestPhase.failed);
      expect(guest.failureCode, 'restore_pending');
      expect(await p.container.read(familyStoreProvider).load(), isNull);
      expect(p.secrets.values['device.keys'], isNull);
    },
  );

  test(
    'N-3 journal read failure preserves freshly detected transferred gate',
    () async {
      final files = _FailingRecoveryFiles();
      final p = await phone(files: files);
      await create(p);
      final app = p.container.read(recoveryApplicationProvider.notifier);
      await app.createCode();
      await app.refresh();
      expect(
        p.container.read(recoveryStatusProvider).installationTransferred,
        isFalse,
      );
      await p.container
          .read(syncControllerProvider.notifier)
          .suspendForRecovery();
      await p.container.read(familyStoreProvider).markTransferred();
      files.failRead = true;
      await app.refresh();
      final status = p.container.read(recoveryStatusProvider);
      expect(status.cause, 'local_or_unsupported_state');
      expect(status.installationTransferred, isTrue);
      files.failRead = false;
      await app.refresh();
      expect(
        p.container.read(recoveryStatusProvider).readiness,
        RecoveryReadiness.transferred,
      );
    },
  );

  for (final fails in [false, true]) {
    test(
      'M-A real restore phases preserve transferred gate (failure=$fails)',
      () async {
        final p = await phone();
        await create(p);
        final app = p.container.read(recoveryApplicationProvider.notifier);
        final display = await app.createCode();
        await p.container
            .read(syncControllerProvider.notifier)
            .suspendForRecovery();
        final sid =
            (await p.container.read(familyStoreProvider).readSyncV2())!.syncId;
        await p.container.read(recoveryStoreProvider).markTransferred(sid);
        await app.refresh();
        expect(
          p.container.read(recoveryStatusProvider).readiness,
          RecoveryReadiness.transferred,
        );
        expect(
          p.container.read(recoveryStatusProvider).installationTransferred,
          isTrue,
        );
        final phases = <RecoveryPhase>[];
        final lostGate = <RecoveryPhase>[];
        final sub = p.container.listen(recoveryStatusProvider, (_, next) {
          if (next.phase != null && next.phase != RecoveryPhase.active) {
            phases.add(next.phase!);
            if (!next.installationTransferred) lostGate.add(next.phase!);
          }
        });
        addTearDown(sub.close);
        if (fails) {
          w.intercept = (r) async => r.path.endsWith('/claim')
              ? throw const SyncTransportException(
                  SyncFailure.network,
                  'offline',
                )
              : null;
          await expectLater(
            resumeConfirmedReplace(
              p.container,
              RecoveryCode.fromQrText(display.qrText),
            ),
            throwsA(isA<RecoveryApplicationException>()),
          );
          await p.container
              .read(syncControllerProvider.notifier)
              .suspendForRecovery();
          await app.refresh();
          expect(
            p.container.read(recoveryStatusProvider).installationTransferred,
            isTrue,
          );
          expect(p.container.read(recoveryStatusProvider).claimSent, isTrue);
        } else {
          await resumeConfirmedReplace(
            p.container,
            RecoveryCode.fromQrText(display.qrText),
          );
          expect(
            (await p.container.read(recoveryStoreProvider).readRestore())!
                .phase,
            RecoveryPhase.active,
          );
          expect(
            p.container.read(recoveryStatusProvider).installationTransferred,
            isFalse,
          );
        }
        expect(lostGate, isEmpty);
        expect(phases, contains(RecoveryPhase.verified));
      },
    );
  }

  test(
    'M-B terminal failure can be dismissed without a pending operation',
    () async {
      final p = await phone();
      await create(p);
      final app = p.container.read(recoveryApplicationProvider.notifier);
      w.failPut = 'recovery_limit';
      await expectLater(
        app.createCode(),
        throwsA(isA<RecoveryApplicationException>()),
      );
      expect(
        p.container.read(recoveryStatusProvider).readiness,
        RecoveryReadiness.needsAttention,
      );
      expect(
        p.container.read(recoveryStatusProvider).canDismissFailure,
        isTrue,
      );
      await app.dismissFailure();
      expect(
        p.container.read(recoveryStatusProvider).readiness,
        RecoveryReadiness.absent,
      );
      expect(
        p.container.read(recoveryStatusProvider).canDismissFailure,
        isFalse,
      );
      final sid =
          (await p.container.read(familyStoreProvider).readSyncV2())!.syncId;
      expect(
        await p.container.read(recoveryStoreProvider).readFailure(sid),
        isNull,
      );
    },
  );

  test(
    'M-B dismissing a closed rotation failure preserves unconfirmed words',
    () async {
      final p = await phone();
      await create(p);
      final app = p.container.read(recoveryApplicationProvider.notifier);
      await app.createCode();
      await p.container
          .read(syncControllerProvider.notifier)
          .suspendForRecovery();
      final sid =
          (await p.container.read(familyStoreProvider).readSyncV2())!.syncId;
      final store = p.container.read(recoveryStoreProvider);
      final old = await store.readMaterial(sid);
      w.intercept = (r) async => r.path.endsWith('/rotation')
          ? RecoveryResponse(409, body: {'error': 'recovery_limit'})
          : null;
      await expectLater(
        app.rotateCode(),
        throwsA(isA<RecoveryApplicationException>()),
      );
      expect(
        p.container.read(recoveryStatusProvider).canDismissFailure,
        isTrue,
      );
      await app.dismissFailure();
      expect(
        p.container.read(recoveryStatusProvider).readiness,
        RecoveryReadiness.confirmationPending,
      );
      expect(await store.readMaterial(sid), old);
      expect(await app.hasCodeDisplay(), isFalse);
    },
  );

  test('M-B cancelling ambiguous creation cleans remote code and permits another create', () async {
    final p = await phone();
    await create(p);
    final app = p.container.read(recoveryApplicationProvider.notifier);
    w.intercept = (r) async =>
        r.method == 'GET' && r.path.startsWith('/v2/recoveries/')
        ? RecoveryResponse(503)
        : null;
    await expectLater(
      app.createCode(),
      throwsA(isA<RecoveryApplicationException>()),
    );
    await p.container
        .read(syncControllerProvider.notifier)
        .suspendForRecovery();
    final sid =
        (await p.container.read(familyStoreProvider).readSyncV2())!.syncId;
    final store = p.container.read(recoveryStoreProvider);
    final pending = await store.readMaintenance(sid);
    expect(pending, isNotNull);
    await expectLater(
      app.dismissFailure(),
      throwsA(isA<RecoveryApplicationException>()),
    );
    expect(await store.readMaintenance(sid), pending);
    w.intercept = null;
    await app.cancelMaintenance();
    expect(
      p.container.read(recoveryStatusProvider).readiness,
      RecoveryReadiness.absent,
    );
    expect(await store.readFailure(sid), isNull);
    expect(await app.hasCodeDisplay(), isFalse);
    expect((await app.createCode()).words, hasLength(24));
  });

  test(
    'BAJA-1 provider cancellation preserves a confirmed and committed rotation',
    () async {
      final p = await phone();
      await create(p);
      final app = p.container.read(recoveryApplicationProvider.notifier);
      await app.createCode();
      await p.container
          .read(syncControllerProvider.notifier)
          .suspendForRecovery();
      w.intercept = (r) async {
        if (!r.path.endsWith('/commit')) return null;
        expect((await w.recoveries.send(r)).status, 200);
        throw const SyncTransportException(
          SyncFailure.network,
          'lost response',
        );
      };
      final next = await app.rotateCode();
      await expectLater(
        app.confirmCreatedCode(next),
        throwsA(isA<RecoveryApplicationException>()),
      );
      await app.cancelMaintenance();
      expect(
        p.container.read(recoveryStatusProvider).readiness,
        RecoveryReadiness.prepared,
      );
      expect(await app.hasCodeDisplay(), isFalse);
    },
  );

  test('MEDIA-2 display probe does not consume pending words', () async {
    final p = await phone();
    await create(p);
    final app = p.container.read(recoveryApplicationProvider.notifier);
    w.intercept = (r) async =>
        r.method == 'GET' && r.path.startsWith('/v2/recoveries/')
        ? RecoveryResponse(503)
        : null;
    await expectLater(
      app.createCode(),
      throwsA(isA<RecoveryApplicationException>()),
    );
    expect(await app.hasCodeDisplay(), isFalse);
    w.intercept = null;
    await app.retry();
    expect(await app.hasCodeDisplay(), isTrue);
    expect(await app.hasCodeDisplay(), isTrue);
    expect((await app.takeCreatedCode())?.words, hasLength(24));
    expect(await app.hasCodeDisplay(), isFalse);
  });

  test('ALTA-1 abandoning locating clears pending status without v2', () async {
    final p = await phone();
    final app = p.container.read(recoveryApplicationProvider.notifier);
    await p.container
        .read(recoveryStoreProvider)
        .saveRestore(
          RecoveryJournal(
            operationId: encodeBase64Url(List.filled(16, 7)),
            phase: RecoveryPhase.locating,
            data: {'entropy': encodeBase64Url(RecoveryCode.generate().entropy)},
          ),
        );
    await app.refresh();
    expect(p.container.read(recoveryStatusProvider).hasPendingRestore, isTrue);
    await app.abandon();
    final status = p.container.read(recoveryStatusProvider);
    expect(status.hasPendingRestore, isFalse);
    expect(status.readiness, RecoveryReadiness.absent);
    await create(p);
    expect(await p.container.read(familyStoreProvider).load(), isNotNull);
  });

  test('MEDIA-3 status preserves claimSent even in needsAttention', () async {
    final p = await phone();
    final app = p.container.read(recoveryApplicationProvider.notifier);
    final store = p.container.read(recoveryStoreProvider);
    for (final sent in [false, true]) {
      await store.saveRestore(
        RecoveryJournal(
          operationId: encodeBase64Url(List.filled(16, 7)),
          phase: RecoveryPhase.needsAttention,
          data: {'reason': 'different_family', 'claimSent': sent},
        ),
      );
      await app.refresh();
      final status = p.container.read(recoveryStatusProvider);
      expect(status.claimSent, sent);
      expect(status.hasPendingRestore, isTrue);
    }
  });

  test(
    'MEDIA-3 lost claim response exposes claimSent before refresh',
    () async {
      final owner = await phone();
      await create(owner);
      final display = await owner.container
          .read(recoveryApplicationProvider.notifier)
          .createCode();
      final p = await phone();
      w.intercept = (r) async => r.path.endsWith('/claim')
          ? throw const SyncTransportException(SyncFailure.network, 'offline')
          : null;
      final app = p.container.read(recoveryApplicationProvider.notifier);
      await expectLater(
        app.restoreQr(display.qrText),
        throwsA(isA<RecoveryApplicationException>()),
      );
      final status = p.container.read(recoveryStatusProvider);
      expect(status.claimSent, isTrue);
      expect(status.hasPendingRestore, isTrue);
      expect(
        (await p.container.read(recoveryStoreProvider).readRestore())!
            .claimSent,
        isTrue,
      );
      await p.container
          .read(syncControllerProvider.notifier)
          .suspendForRecovery();
      await owner.container
          .read(syncControllerProvider.notifier)
          .suspendForRecovery();
    },
  );

  test(
    'MEDIA-4 provider cancels maintenance without consuming installed code',
    () async {
      final p = await phone();
      await create(p);
      final app = p.container.read(recoveryApplicationProvider.notifier);
      await app.createCode();
      final identity = (await p.container
          .read(familyStoreProvider)
          .readSyncV2())!;
      final store = p.container.read(recoveryStoreProvider);
      final material = (await store.readMaterial(identity.syncId))!;
      await store.prepareMaintenance(
        identity.syncId,
        RecoveryMaintenanceKind.update,
        {'old': material, 'entropy': material['entropy'], 'phase': 'capture'},
      );
      await app.cancelMaintenance();
      expect(await store.readMaintenance(identity.syncId), isNull);
      // It is not prepared again at once.
      expect(await store.readMaterial(identity.syncId), {
        ...material,
        'postponedAt': isA<int>(),
      });
    },
  );

  test('M1 ordinary edits do not upload another capsule', () async {
    final p = await phone();
    await create(p);
    await p.container.read(recoveryApplicationProvider.notifier).createCode();
    for (var i = 0; i < 4; i++) {
      final store = p.container.read(familyStoreProvider);
      final before = V2SyncState.fromJson(await store.readSyncV2State())
          .version!;
      await edit(p, i);
      await eventually(
        () async =>
            V2SyncState.fromJson(await store.readSyncV2State()).version! >
            before,
      );
    }
    expect(w.puts, 1);
  });

  test('A2 erase adopted family and pending restore, restart, create and restore again', () async {
    final p = await phone();
    await create(p);
    final display = await p.container
        .read(recoveryApplicationProvider.notifier)
        .createCode();
    // A restore that 1.0.16 could leave pending next to a family.
    await p.container
        .read(recoveryStoreProvider)
        .saveRestore(
          RecoveryJournal(
            operationId: 'BBBBBBBBBBBBBBBBBBBBBQ',
            phase: RecoveryPhase.needsAttention,
            data: const {},
          ),
        );
    await p.container.read(eraseAllProvider).eraseLocal();
    expect(
      p.files.files.keys.where(
        (k) =>
            k.startsWith('family.') ||
            k.startsWith('generation.') ||
            k.startsWith('recovery.read.'),
      ),
      isEmpty,
    );
    expect(p.secrets.values, isEmpty);
    p.restart(temp: temp);
    expect(
      (await p.container.read(familyControllerProvider.future)).hasFamily,
      isFalse,
    );
    await create(p);
    await p.container.read(eraseAllProvider).eraseLocal();
    p.restart(temp: temp);
    p.container.read(syncControllerProvider);
    await p.container.read(familyControllerProvider.future);
    await p.container
        .read(recoveryApplicationProvider.notifier)
        .restoreQr(display.qrText);
    expect(
      (await p.container.read(recoveryStoreProvider).readRestore())!.phase,
      RecoveryPhase.active,
    );
  });

  test(
    'A1 unknown code can be abandoned and existing family stays editable',
    () async {
      final p = await phone();
      await create(p);
      await p.container.read(recoveryApplicationProvider.notifier).createCode();
      final app = p.container.read(recoveryApplicationProvider.notifier);
      await resumeConfirmedReplace(p.container, RecoveryCode.generate());
      expect(p.secrets.values['family.recoveryRestoring'], isNull);
      expect(
        (await p.container.read(recoveryStoreProvider).readRestore())!.phase,
        RecoveryPhase.needsAttention,
      );
      await app.abandon();
      expect(
        await p.container.read(recoveryStoreProvider).readRestore(),
        isNull,
      );
      await edit(p, 1);
      expect(
        (await p.container.read(familyStoreProvider).load())!.doc.record(
          'recipients',
          'p1',
        ),
        isNotNull,
      );
    },
  );

  test(
    'A1 empty phone abandons stuck journal and restores the correct code',
    () async {
      final original = await phone();
      await create(original);
      final display = await original.container
          .read(recoveryApplicationProvider.notifier)
          .createCode();
      final empty = await phone();
      final app = empty.container.read(recoveryApplicationProvider.notifier);
      await app.restoreQr(RecoveryCode.generate().toQrText());
      await app.abandon();
      await app.restoreQr(display.qrText);
      expect(
        (await empty.container.read(recoveryStoreProvider).readRestore())!
            .phase,
        RecoveryPhase.active,
      );
      // Once is enough: now there is a family here.
      await expectLater(
        app.restoreQr(display.qrText),
        throwsA(isA<RecoveryApplicationException>()),
      );
      expect(
        (await empty.container.read(recoveryStoreProvider).readRestore())!
            .phase,
        RecoveryPhase.active,
      );
      expect(
        await empty.container.read(familyStoreProvider).isTransferred(),
        isFalse,
      );
    },
  );

  for (final (damage, breakJournal) in <(String, void Function(FakePhone))>[
    ('without its key', (p) => p.secrets.values.remove(recoveryJournalKey)),
    (
      'damaged',
      (p) => p.files.files[recoveryJournalFile] = Uint8List.fromList(
        List.filled(40, 1),
      ),
    ),
  ]) {
    test('A2 unreadable journal ($damage) is kept, the family opens and only '
        'recovery stops', () async {
      final p = await phone();
      await create(p);
      final app0 = p.container.read(recoveryApplicationProvider.notifier);
      await app0.createCode();
      p.dispose();
      final goodJournal = p.files.files[recoveryJournalFile]!;
      final goodKey = p.secrets.values[recoveryJournalKey];
      breakJournal(p);
      p.secrets.values['family.recoveryRestoring'] = 'true';
      final journal = p.files.files[recoveryJournalFile];
      final key = p.secrets.values[recoveryJournalKey];
      void untouched() {
        expect(p.files.files[recoveryJournalFile], journal);
        expect(p.secrets.values[recoveryJournalKey], key);
        expect(p.secrets.values['family.recoveryRestoring'], 'true');
      }

      p.restart(temp: temp);
      expect(
        (await p.container.read(familyControllerProvider.future)).hasFamily,
        isTrue,
      );
      untouched();
      // The family keeps working and syncing.
      await edit(p, 1);
      await p.container.read(syncControllerProvider.notifier).syncNow();
      expect(p.container.read(syncControllerProvider).phase, SyncPhase.synced);
      untouched();

      // Recovery does not, and nothing in it replaces the journal.
      final app = p.container.read(recoveryApplicationProvider.notifier);
      expect(await app.hasCodeDisplay(), isFalse);
      for (final action in <Future<void> Function()>[
        app.createCode,
        app.rotateCode,
        app.retireCode,
        app.cancelMaintenance,
        app.dismissFailure,
        app.abandon,
      ]) {
        await expectLater(
          action(),
          throwsA(
            isA<RecoveryApplicationException>().having(
              (e) => e.code,
              'code',
              'local_or_unsupported_state',
            ),
          ),
        );
      }
      await app.refresh();
      expect(
        p.container.read(recoveryStatusProvider).readiness,
        RecoveryReadiness.needsAttention,
      );
      untouched();

      p.restart(temp: temp);
      final again = await p.container.read(familyControllerProvider.future);
      expect(again.doc.record('recipients', 'p1'), isNotNull);
      untouched();

      // Once it can be read again, its mark rules again.
      p.files.files[recoveryJournalFile] = goodJournal;
      p.secrets.values[recoveryJournalKey] = goodKey!;
      await p.container.read(recoveryStoreProvider).readRestore();
      await expectLater(edit(p, 2), throwsStateError);
    });

    test('unreadable journal ($damage): trying again repairs it, says that the '
        'code is lost and a new one takes its place', () async {
      final p = await phone();
      await create(p);
      await p.container.read(recoveryApplicationProvider.notifier).createCode();
      expect(w.recoveries.liveIds, hasLength(1));
      final lost = w.recoveries.liveIds.single;
      p.dispose();
      breakJournal(p);
      final journal = p.files.files[recoveryJournalFile];
      p.restart(temp: temp);
      await p.container.read(familyControllerProvider.future);
      final app = p.container.read(recoveryApplicationProvider.notifier);
      await app.retry();
      expect(
        p.container.read(recoveryStatusProvider).cause,
        recoveryJournalReplaced,
      );
      expect(
        p.files.files.values,
        anyElement(orderedEquals(journal!)),
        reason: 'its copy',
      );
      expect(w.recoveries.liveIds, [lost], reason: 'nothing else is touched');
      await edit(p, 2);

      await app.createCode();
      expect(w.recoveries.liveIds, hasLength(1));
      expect(w.recoveries.liveIds.single, isNot(lost));
    });

    test('unreadable journal ($damage): changing «Yo» does not stop sync in '
        'silence, and the old code is retired', () async {
      final p = await phone();
      await create(p);
      await p.container.read(recoveryApplicationProvider.notifier).createCode();
      p.dispose();
      breakJournal(p);
      mark(p, 'recoveryPersonInvalidation');
      p.restart(temp: temp);
      await p.container.read(familyControllerProvider.future);
      final sync = p.container.read(syncControllerProvider.notifier);
      w.intercept = (r) async => r.method == 'DELETE'
          ? throw const SyncTransportException(SyncFailure.network, 'offline')
          : null;
      await sync.syncNow();
      // Told to the person: it used to stay idle, as if it were up to date.
      expect(p.container.read(syncControllerProvider).phase, SyncPhase.offline);
      expect(w.recoveries.liveIds, hasLength(1));
      w.intercept = null;
      await sync.syncNow();
      expect(p.container.read(syncControllerProvider).phase, SyncPhase.synced);
      expect(w.recoveries.liveIds, isEmpty);
      expect(
        await p.container
            .read(familyStoreProvider)
            .recoveryPersonInvalidationPending(),
        isFalse,
      );
    });

    test('unreadable journal ($damage): a pending «remove code» is not '
        'forgotten', () async {
      final p = await phone();
      await create(p);
      await p.container.read(recoveryApplicationProvider.notifier).createCode();
      p.dispose();
      breakJournal(p);
      mark(p, 'recoveryRemovalPending');
      p.restart(temp: temp);
      await p.container.read(familyControllerProvider.future);
      expect(
        await p.container.read(familyStoreProvider).recoveryRemovalPending(),
        isTrue,
      );
      await p.container.read(syncControllerProvider.notifier).syncNow();
      expect(w.recoveries.liveIds, isEmpty);
      expect(
        await p.container.read(familyStoreProvider).recoveryRemovalPending(),
        isFalse,
      );
    });
  }

  test('with a family here no code is claimed, whatever it is', () async {
    final a = await phone();
    await create(a);
    final display = await a.container
        .read(recoveryApplicationProvider.notifier)
        .createCode();
    final b = await phone();
    await create(b);
    final files = Map.of(b.files.files);
    var requests = 0;
    w.intercept = (r) async {
      requests++;
      return null;
    };
    final code = RecoveryCode.fromQrText(display.qrText);
    for (final p in [a, b]) {
      final app = p.container.read(recoveryApplicationProvider.notifier);
      for (final restore in <Future<void> Function()>[
        () => app.restoreWords(display.words.join(' ')),
        () => app.restoreQr(display.qrText),
        () => app.restoreCode(code),
      ]) {
        await expectLater(
          restore(),
          throwsA(
            isA<RecoveryApplicationException>().having(
              (e) => e.code,
              'code',
              'has_family',
            ),
          ),
        );
      }
    }
    expect(requests, 0);
    expect(b.files.files, files);
    expect(await b.container.read(recoveryStoreProvider).readRestore(), isNull);
  });

  test('A2 a selector that reads as missing does not blame the code', () async {
    final a = await phone();
    await create(a);
    final display = await a.container
        .read(recoveryApplicationProvider.notifier)
        .createCode();
    final secrets = UnreadSecretStore();
    final b = await phone(secrets: secrets);
    secrets.values[generationDirectoryKey] = '{}';
    secrets.unread[generationDirectoryKey] = kAlways;
    Object? error;
    try {
      await b.container
          .read(recoveryApplicationProvider.notifier)
          .restoreQr(display.qrText);
    } on RecoveryApplicationException catch (e) {
      error = e;
    }
    final problem = recoveryProblemOfException(
      error! as RecoveryApplicationException,
    );
    expect(recoveryProblemAllowsRetry(problem), isTrue);
    expect(recoveryProblemAllowsOtherCode(problem), isFalse);
  });

  test(
    'B4 a v1 family is not replaced and the reader rejects invalid ids',
    () async {
      useLegacyFamilyFormat();
      final p = await phone();
      await create(p);
      await expectLater(
        p.container
            .read(recoveryApplicationProvider.notifier)
            .restoreQr(RecoveryCode.generate().toQrText()),
        throwsA(
          isA<RecoveryApplicationException>().having(
            (e) => e.code,
            'code',
            'has_family',
          ),
        ),
      );
      expect(
        () => p.container
            .read(generationStoreProvider)
            .recoveryReader('../escape'),
        throwsFormatException,
      );
    },
  );

  test(
    'M1 recovery maintenance network failure does not fail ordinary sync',
    () async {
      final p = await phone();
      await create(p);
      await p.container.read(recoveryApplicationProvider.notifier).createCode();
      final family = p.container.read(familyStoreProvider);
      final sid = (await family.readSyncV2())!.syncId;
      final recovery = p.container.read(recoveryStoreProvider);
      final old = (await recovery.readMaterial(sid))!;
      await recovery.finishMaintenance(sid, {...old, 'uploadedAt': 0});
      await family.saveIdentity(
        (await family.load())!.identity.copyWith(deviceName: 'Nora'),
      );
      final before = V2SyncState.fromJson(await family.readSyncV2State())
          .version!;
      w.intercept = (_) async =>
          throw const SyncTransportException(SyncFailure.network, 'offline');
      await edit(p, 1);
      await eventually(
        () async =>
            V2SyncState.fromJson(await family.readSyncV2State()).version! >
            before,
      );
      // The version moves in the middle of the round and the maintenance runs
      // at its end.
      await eventually(
        () => p.container.read(recoveryStatusProvider).cause == 'network',
        reason: 'the maintenance failure',
      );
      // The round still looks at the keys of the copy before it ends.
      await eventually(
        () =>
            p.container.read(syncControllerProvider).phase == SyncPhase.synced,
        reason: 'an ordinary round that ends well',
      );
      expect(await recovery.readMaintenance(sid), isNotNull);
    },
  );

  for (final undone in [true, false]) {
    test('M1 a deletion that can be undone is not an incomplete copy '
        '(${undone ? 'undone' : 'deleted'})', () async {
      final p = await phone();
      await create(p);
      await hostWithPerson(p);
      final family = p.container.read(familyControllerProvider.notifier);
      await edit(p, 1);
      expect(
        await family.upsertGift(
          Gift(
            id: 'gift',
            recipientId: 'p1',
            title: 'Libro',
            status: GiftStatus.idea,
            rawStatus: 'idea',
            surprise: false,
            year: 2026,
          ),
        ),
        isTrue,
      );
      final app = p.container.read(recoveryApplicationProvider.notifier);
      await app.confirmCreatedCode(await app.createCode());
      final sync = p.container.read(syncControllerProvider.notifier);
      await sync.waitForCurrentSync();
      final store = p.container.read(familyStoreProvider);
      final sid = (await store.readSyncV2())!.syncId;
      final recovery = p.container.read(recoveryStoreProvider);
      await recovery.finishMaintenance(sid, {
        ...(await recovery.readMaterial(sid))!,
        'uploadedAt': 0,
      });
      await store.saveIdentity(
        (await store.load())!.identity.copyWith(deviceName: 'Nora'),
      );
      final causes = <String?>{};
      final subscription = p.container.listen(
        recoveryStatusProvider,
        (_, next) => causes.add(next.cause),
      );
      addTearDown(subscription.close);

      expect(await family.deleteGiftWithUndo('gift'), isTrue);
      await sync.syncNow();
      final waiting = p.container.read(recoveryStatusProvider);
      // Only the name of the phone is behind: the code is ready.
      expect(waiting.readiness, RecoveryReadiness.prepared);
      expect(waiting.cause, isNull);
      expect(await recovery.readMaintenance(sid), isNull);

      if (undone) {
        expect(await family.undoDeleteGift('gift'), isTrue);
        await sync.syncNow();
      }
      await eventually(
        () async =>
            (await recovery.readMaterial(sid))!['uploadedAt'] != 0 &&
            await store.recoveryDirty() == null,
        reason: 'the capsule update',
      );
      expect(causes, everyElement(isNull));
    });
  }

  test('M1 a deletion that never finishes is reported', () async {
    final p = await phone();
    await create(p);
    final app = p.container.read(recoveryApplicationProvider.notifier);
    await app.confirmCreatedCode(await app.createCode());
    final sync = p.container.read(syncControllerProvider.notifier);
    await sync.waitForCurrentSync();
    final store = p.container.read(familyStoreProvider);
    final sid = (await store.readSyncV2())!.syncId;
    final identity = (await store.load())!.identity;
    final exporter = RecoveryExporter(
      p.container.read(generationStoreProvider),
      p.container.read(recoveryReaderProvider)!,
    );
    final expiresAt = DateTime.now();
    await p.container.read(giftDeleteStoreProvider).save(identity, {
      'gift': GiftDeleteIntent(expiresAt: expiresAt, recipientId: 'p1'),
    });
    Future<bool> waitsAfter(Duration time) => withClock(
      Clock.fixed(expiresAt.add(time)),
      () => exporter.hasPendingDeletes(sid),
    );
    expect(await waitsAfter(const Duration(seconds: -7)), isTrue);
    expect(await waitsAfter(const Duration(seconds: 59)), isTrue);
    expect(await waitsAfter(const Duration(minutes: 1)), isFalse);
    expect(await waitsAfter(const Duration(days: 3)), isFalse);
    await expectLater(
      exporter.capture(sid),
      throwsA(
        isA<RecoveryIncomplete>().having(
          (e) => e.code,
          'code',
          'local_resources_pending',
        ),
      ),
    );
  });

  for (final pending in [false, true]) {
    test('M1 an edit after the round waits for its upload '
        '(${pending ? 'pending' : 'new'} update)', () async {
      final lock = _GapLock();
      final p = await phone(lock: lock);
      await create(p);
      final app = p.container.read(recoveryApplicationProvider.notifier);
      await app.confirmCreatedCode(await app.createCode());
      final sync = p.container.read(syncControllerProvider.notifier);
      await sync.waitForCurrentSync();
      final family = p.container.read(familyStoreProvider);
      final sid = (await family.readSyncV2())!.syncId;
      final recovery = p.container.read(recoveryStoreProvider);
      final old = (await recovery.readMaterial(sid))!;
      await recovery.finishMaintenance(sid, {...old, 'uploadedAt': 0});
      await family.saveIdentity(
        (await family.load())!.identity.copyWith(deviceName: 'Nora'),
      );
      Future<Never> offline() async =>
          throw const SyncTransportException(SyncFailure.network, 'offline');
      // The first transaction after the request applies this snapshot. The next
      // one closes the round, and [action] gets there before it.
      void beforeRoundCloses(Future<void> Function() action) {
        var asked = false;
        w.interceptSync = (method, uri) async {
          if (method == 'GET' && uri.path == '/v2/lists/$sid' && !asked) {
            asked = true;
            lock
              ..skip = 1
              ..beforeNext = action;
          }
          return null;
        };
      }

      if (pending) {
        // An update that could not even read the list it has to describe.
        beforeRoundCloses(() async => w.interceptSync = (_, _) => offline());
        await sync.syncNow();
        expect(lock.beforeNext, isNull);
        final intent = (await recovery.readMaintenance(sid))!['intent'] as Map;
        expect(intent['phase'], 'capture');
        expect(p.container.read(recoveryStatusProvider).cause, 'network');
      }

      final causes = <String?>{};
      final subscription = p.container.listen(
        recoveryStatusProvider,
        (_, next) => causes.add(next.cause),
      );
      addTearDown(subscription.close);
      final before = w.worker.versionOf(sid)!;
      beforeRoundCloses(() async {
        await edit(p, 1);
        // From here on nothing can be uploaded.
        w.interceptSync = (method, _) async =>
            method == 'PUT' ? await offline() : null;
      });
      await sync.syncNow();
      expect(lock.beforeNext, isNull);
      expect(w.worker.versionOf(sid), before, reason: 'nothing uploaded yet');

      await app.refresh();
      final waiting = p.container.read(recoveryStatusProvider);
      // Only the name of the phone is behind: the code is ready.
      expect(waiting.readiness, RecoveryReadiness.prepared);
      expect(waiting.cause, isNull);

      w.interceptSync = null;
      await sync.syncNow();
      await eventually(
        () async => (await recovery.readMaintenance(sid)) == null,
        reason: 'the capsule update',
      );
      expect(w.worker.versionOf(sid), greaterThan(before));
      expect((await recovery.readMaterial(sid))!['uploadedAt'], isNot(0));
      expect(await family.recoveryDirty(), isNull);
      expect(causes, isNot(contains('local_resources_pending')));
    });
  }
}
