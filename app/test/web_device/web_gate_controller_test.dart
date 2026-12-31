import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/features/sync/data/sync_transport_v2.dart';
import 'package:regalos/features/sync/data/sync_transport.dart';
import 'package:regalos/features/sync/data/sync_transport_common.dart';
import 'package:regalos/features/web_device/data/guard_client.dart';
import 'package:regalos/features/web_device/application/web_session_platform.dart';
import 'package:regalos/features/sync/application/pairing_v2_flow.dart';
import 'package:regalos/features/sync/application/v2_family_lock.dart';
import 'package:regalos/features/web_device/application/vault_service.dart';
import 'package:regalos/features/web_device/application/web_gate_controller.dart';
import 'package:regalos/features/web_device/application/web_session_controller.dart';
import 'package:regalos/features/web_device/application/web_sync_engine.dart';
import 'package:regalos/features/web_device/data/vault_crypto.dart';
import 'package:regalos/features/web_device/data/vault_store.dart';
import 'package:regalos/features/web_device/presentation/web_gate_model.dart';

import 'test_support.dart';
import 'web_engine_support.dart';

class _GatedVaultStore extends MemoryVaultStore {
  Future<void> Function()? beforeTransaction;
  Future<void> Function()? afterWrite;

  @override
  Future<void> transaction(VaultState Function(VaultState) update) async {
    final before = beforeTransaction;
    beforeTransaction = null;
    if (before != null) await before();
    await super.transaction(update);
    final hook = afterWrite;
    afterWrite = null;
    await hook?.call();
  }
}

void main() {
  late WebHarness h;
  late FakeLockHub locks;
  late WebGateController gate;
  final events = <String>[];
  WebGateController controller(VaultService vault) => WebGateController(
    vault: vault,
    platform: FakeSessionPlatform(locks),
    transport: () => h.client,
    createContainer: (_) => events.add('create'),
    disposeContainer: () => events.add('dispose'),
    cancelTransport: () => events.add('cancel'),
  );
  void cooldown() {
    for (final s in h.worker.guard.guards.values) {
      s.nextAttemptAt = null;
    }
  }

  setUp(() async {
    h = WebHarness(store: _GatedVaultStore());
    await h.setup();
    h.engine.stop();
    h.vault.lock();
    locks = FakeLockHub();
    events.clear();
    gate = controller(h.vault);
    gate.addListener(() {
      if (gate.view is WebGateLocked) events.add('cover');
    });
    await gate.initialize();
  });
  tearDown(() async {
    await gate.close();
    h.guest.cancel();
  });

  Future<PairingV2Host> reachComparison() async {
    final host = await PairingV2Host.start(
      transport: h.client,
      local: h.phone,
      lock: V2FamilyLock(),
      web: gate.guest!.qr,
      guestPerson: 'nora',
    );
    await gate.checkPairing();
    await host.poll();
    await gate.checkPairing();
    return host;
  }

  Future<void> reachPin() async {
    final host = await reachComparison();
    await gate.confirmCode();
    await host.confirm(confirmedPersonId: 'nora');
    await gate.checkPairing();
    expect(gate.view, isA<WebGateChoosePin>());
  }

  test('online lifecycle event retries a network failure', () async {
    await gate.close();
    var offline = false;
    var reads = 0;
    final retried = Completer<void>();
    final socket = StreamController<SyncEvent>();
    final client = SyncV2Client(
      base: h.client.base,
      sendRequest: (method, uri, {body, headers = const {}}) {
        if (method == 'GET') {
          reads++;
          if (offline) {
            throw const SyncTransportException(SyncFailure.network, 'offline');
          }
          if (reads > 2 && !retried.isCompleted) retried.complete();
        }
        return h.worker.send(method, uri, body: body, headers: headers);
      },
      openSocket: (_, _) => socket.stream,
    );
    gate = WebGateController(
      vault: h.vault,
      platform: FakeSessionPlatform(locks),
      transport: () => client,
      createContainer: (_) {},
      disposeContainer: () {},
    );
    await gate.initialize();
    await gate.submitPin('123456');
    offline = true;
    await gate.engine!.requestSync();
    expect(reads, 2);
    offline = false;
    locks.platforms.last.life.add(SessionLifecycle.online);
    await retried.future.timeout(const Duration(seconds: 2));
    expect(reads, 3);
    expect(socket.hasListener, isTrue);
    gate.engine!.stop();
    await socket.close();
  });

  test(
    'returning to a visible session catches up a silently stale socket',
    () async {
      await gate.close();
      final sockets = <StreamController<SyncEvent>>[];
      var reads = 0;
      Completer<void>? reconnected;
      final client = SyncV2Client(
        base: Uri.parse('https://sync.test'),
        sendRequest: (method, uri, {body, headers = const {}}) {
          if (method == 'GET') reads++;
          return h.worker.send(method, uri, body: body, headers: headers);
        },
        openSocket: (_, _) {
          final socket = StreamController<SyncEvent>();
          sockets.add(socket);
          reconnected?.complete();
          return socket.stream;
        },
      );
      gate = WebGateController(
        vault: h.vault,
        platform: FakeSessionPlatform(locks),
        transport: () => client,
        createContainer: (_) {},
        disposeContainer: () {},
      );
      await gate.initialize();
      await gate.submitPin('123456');
      await gate.engine!.start();
      await gate.engine!.sync(); // Drain startup; no more explicit sync calls.
      expect(sockets, hasLength(1));
      final initialReads = reads;
      final platform = locks.platforms.last;
      platform.life.add(SessionLifecycle.hidden);
      expect(sockets.single.hasListener, isFalse);
      await h.publish(
        doc: h.phone.doc.set(h.phone.clock, Collections.gifts, 'gift', {
          'title': 'Libro',
        }),
      );
      // The browser can suspend a tab without delivering a socket close or
      // the version notification. Visibility must recover independently.
      expect(reads, initialReads);
      platform.life.add(SessionLifecycle.visible);
      Future<void> expectTitle(String title) async {
        final deadline = DateTime.now().add(const Duration(seconds: 2));
        while (gate.engine!.candidate!.record(
                  Collections.gifts,
                  'gift',
                )!['title'] !=
                title &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(
          gate.engine!.candidate!.record(Collections.gifts, 'gift')!['title'],
          title,
        );
      }

      await expectTitle('Libro');
      expect(sockets, hasLength(2));
      expect(reads, initialReads + 1);
      await h.publish(
        doc: h.phone.doc.set(h.phone.clock, Collections.gifts, 'gift', {
          'title': 'Cuento',
        }),
      );
      sockets.last.add(
        SyncVersionEvent(h.worker.versionOf(gate.engine!.auth.syncId)!),
      );
      await expectTitle('Cuento');
      // Ordinary close/retry must still work after replacing the old socket.
      final reconnection = Completer<void>();
      reconnected = reconnection;
      await sockets.last.close();
      await h.publish(
        doc: h.phone.doc.set(h.phone.clock, Collections.gifts, 'gift', {
          'title': 'Puzzle',
        }),
      );
      await reconnection.future.timeout(const Duration(seconds: 3));
      sockets.last.add(const SyncOpenEvent());
      await expectTitle('Puzzle');
      expect(sockets, hasLength(3));
      gate.engine!.stop();
      for (final socket in sockets) {
        await socket.close();
      }
    },
  );

  for (final phase in ['qr', 'comparison', 'pin']) {
    test(
      'BFCache during $phase aborts enrollment with no box and permits a new QR',
      () async {
        await gate.eraseComputer();
        final old = gate.guest!.qr.inviteId;
        if (phase == 'comparison') await reachComparison();
        if (phase == 'pin') await reachPin();
        final platform = locks.platforms.single;
        platform.life.add(SessionLifecycle.pagehide);
        platform.life.add(SessionLifecycle.pageshowPersisted);
        await Future<void>.delayed(Duration.zero);
        expect(gate.view, isA<WebGateConnectFailed>());
        expect(gate.guest, isNull);
        expect((await h.store.read()).current, isNull);
        await gate.restartPairing();
        expect(gate.view, isA<WebGateConnect>());
        expect(gate.guest!.qr.inviteId, isNot(old));
      },
    );
  }

  for (final route in ['prepare', 'commit']) {
    test(
      'cut after $route recovers according to the actual current or pending box',
      () async {
        await gate.eraseComputer();
        await reachPin();
        h.worker.tamper = (method, uri, response) {
          if (uri.path.endsWith('/$route')) {
            throw StateError('cut after $route');
          }
          return response;
        };
        await gate.choosePin('123456');
        h.worker.tamper = null;
        if (route == 'prepare') {
          expect((await h.store.read()).pending, isNull);
          expect(gate.view, isA<WebGateConnectFailed>());
          await gate.restartPairing();
          expect(gate.view, isA<WebGateConnect>());
        } else {
          expect((await h.store.read()).pending, isNotNull);
          expect(gate.view, isA<WebGateUnlock>());
          await gate.submitPin('123456');
          expect(gate.view, isA<WebGateOpen>());
          expect((await h.store.read()).pending, isNull);
        }
      },
    );
  }

  test('an approved enrollment is pending until it is written', () async {
    await gate.eraseComputer();
    expect(gate.enrollmentPending, isFalse, reason: 'nothing approved yet');
    await reachPin();
    expect(gate.enrollmentPending, isTrue, reason: 'choosing the PIN');
    await gate.choosePin('123456');
    expect(gate.view, isA<WebGateOpen>());
    expect(gate.enrollmentPending, isFalse, reason: 'identity written');
  });

  test('still pending when another tab holds the lock and the screen is "other tab"', () async {
    await gate.eraseComputer();
    await reachPin();
    // Another tab has the exclusive lock: the enrollment cannot start.
    final holder = FakeSessionPlatform(locks);
    final lease = await holder.acquire();
    expect(lease, isNotNull);
    await gate.choosePin('123456');
    expect(gate.view, isA<WebGateOtherTab>());
    expect(
      gate.enrollmentPending,
      isTrue,
      reason: 'approved but not written: a reload would lose it',
    );
    expect((await h.store.read()).pending, isNull);
    expect((await h.store.read()).current, isNull);
    await lease!.release();
    // Cancelling the pairing ends the protection.
    await gate.restartPairing();
    expect(gate.enrollmentPending, isFalse);
  });

  test(
    'pagehide during prepare before local write leaves an aborted enrollment',
    () async {
      await gate.eraseComputer();
      await gate.close();
      final prepared = Completer<void>();
      final resume = Completer<void>();
      final vault = VaultService(
        store: h.store,
        crypto: FastTestCrypto(),
        persist: () async => false,
        guard: GuardClient(
          base: Uri.parse('https://sync.test'),
          send: (method, uri, {body, headers = const {}}) async {
            final response = await h.worker.send(
              method,
              uri,
              body: body,
              headers: headers,
            );
            if (uri.path.endsWith('/prepare')) {
              prepared.complete();
              await resume.future;
            }
            return response;
          },
        ),
      );
      gate = controller(vault);
      await gate.initialize();
      await reachPin();
      final enrollment = gate.choosePin('123456');
      await prepared.future;
      locks.platforms.single.life.add(SessionLifecycle.pagehide);
      locks.platforms.single.life.add(SessionLifecycle.pageshowPersisted);
      resume.complete();
      await enrollment;
      await Future<void>.delayed(Duration.zero);
      expect((await h.store.read()).pending, isNull);
      expect(gate.view, isA<WebGateConnectFailed>());
      await gate.restartPairing();
      expect(gate.view, isA<WebGateConnect>());
    },
  );

  test('self-revocation 4401 before HTTP response still erases box and queue under the lease', () async {
    await gate.close();
    final revoked = Completer<void>();
    final responseAllowed = Completer<void>();
    final client = SyncV2Client(
      base: Uri.parse('https://sync.test'),
      openSocket: h.worker.socket,
      sendRequest: (method, uri, {body, headers = const {}}) async {
        final response = await h.worker.send(
          method,
          uri,
          body: body,
          headers: headers,
        );
        if (uri.path.endsWith('/revoke')) {
          revoked.complete();
          await responseAllowed.future;
        }
        return response;
      },
    );
    final vault = VaultService(
      store: h.store,
      guard: h.vault.guard,
      crypto: FastTestCrypto(),
      persist: () async => false,
      revokeSelf: (opened) async {
        final auth = V2Auth(
          syncId: opened.header.syncId,
          deviceId: opened.header.deviceId,
          credential: decodeBase64Url(opened.data['credential'] as String),
        );
        await client.revoke(auth, auth.deviceId);
      },
    );
    gate = WebGateController(
      vault: vault,
      platform: FakeSessionPlatform(locks),
      transport: () => client,
      createContainer: (_) {},
      disposeContainer: () {},
    );
    await gate.initialize();
    await gate.submitPin('123456');
    await gate.engine!.start();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(h.worker.watchers(vault.opened.header.syncId), 1);
    final before = gate.engine!.candidate!;
    await gate.engine!.save(
      before,
      before.set(
        HlcClock(node: 'web', last: before.maxStamp),
        Collections.gifts,
        'gift',
        {'title': 'Libro'},
      ),
    );
    final forgetting = gate.forgetComputer();
    await revoked.future;
    await Future<void>.delayed(Duration.zero);
    expect(vault.status, VaultStatus.open);
    expect(locks.owner, isNotNull);
    expect((await h.store.read()).current!.entries, hasLength(1));
    responseAllowed.complete();
    await forgetting;
    expect((await h.store.read()).current, isNull);
    expect((await h.store.read()).pending, isNull);
    expect(vault.status, VaultStatus.locked);
    expect(locks.owner, isNull);
    expect(gate.view, isA<WebGateConnect>());
  });

  test('wrong PIN yields a new unlock instance, retryAfter, suspension; never erases', () async {
    expect(gate.view, isA<WebGateUnlock>());
    final first = gate.view;
    await gate.submitPin('654321');
    expect(
      gate.view,
      isA<WebGateUnlock>()
          .having((v) => v.wrongPin, 'wrong', true)
          .having((v) => v.attemptsLeft, 'remaining', 9),
    );
    expect(identical(gate.view, first), isFalse);
    final second = gate.view;
    await gate.submitPin('654321');
    expect(
      gate.view,
      isA<WebGateUnlock>().having((v) => v.retryAfter, 'wait', isNotNull),
    );
    expect(identical(gate.view, second), isFalse);
    for (var i = 0; i < 9; i++) {
      cooldown();
      await gate.submitPin('654321');
    }
    expect(gate.view, isA<WebGateSuspended>());
    expect((await h.store.read()).current, isNotNull);
    expect(events, isNot(contains('create')));
    await gate.retry();
    expect(gate.view, isA<WebGateUnlock>());
  });

  test('a box whose integrity check fails after the right PIN shows WebGateDamaged, then erase reconnects', () async {
    // A queue entry the checkpoint never sealed: stateHash no longer matches.
    await h.store.transaction((state) {
      final current = state.current!;
      return VaultState(
        current: VaultSet(
          header: current.header,
          box: current.box,
          entries: {
            ...current.entries,
            'ghost': {'nonce': 'AA', 'ciphertext': 'AA', 'mac': 'AA'},
          },
          marks: current.marks,
        ),
      );
    });
    await gate.submitPin('123456');
    expect(gate.view, isA<WebGateDamaged>());
    expect(events, isNot(contains('create')));
    // The lock that follows the failure must not bring the PIN screen back.
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(gate.view, isA<WebGateDamaged>());
    expect((await h.store.read()).current, isNotNull);

    await gate.eraseComputer();
    expect((await h.store.read()).current, isNull);
    expect(gate.view, isA<WebGateConnect>());
  });

  test('a wrong PIN is still a wrong PIN, not damage', () async {
    await gate.submitPin('654321');
    expect(
      gate.view,
      isA<WebGateUnlock>().having((v) => v.wrongPin, 'wrong', true),
    );
  });

  test('no route reaches the guard: connection error, sent once', () async {
    var opens = 0;
    h.worker.tamper = (method, uri, response) {
      if (uri.path.endsWith('/open')) {
        opens++;
        throw const SyncTransportException(SyncFailure.network, 'blocked');
      }
      return response;
    };
    await gate.submitPin('123456');
    expect(opens, 1, reason: 'an unlock of uncertain outcome is not retried');
    expect(
      gate.view,
      isA<WebGateUnlock>()
          .having((v) => v.connectionError, 'connection', true)
          .having((v) => v.wrongPin, 'wrong', false),
    );
    expect(h.vault.status, VaultStatus.locked);

    h.worker.tamper = null;
    cooldown();
    await gate.submitPin('123456');
    expect(gate.view, isA<WebGateOpen>());
  });

  test(
    'a 503 leaves the vault locked and reports server unavailability',
    () async {
      var opens = 0;
      h.worker.tamper = (method, uri, response) {
        if (uri.path.endsWith('/open')) {
          opens++;
          return SyncResponse(503, const {}, Uint8List(0));
        }
        return response;
      };
      await gate.submitPin('123456');
      expect(opens, 1);
      expect(h.vault.status, VaultStatus.locked);
      expect(
        gate.view,
        isA<WebGateUnlock>()
            .having((v) => v.connectionError, 'connection', false)
            .having((v) => v.wrongPin, 'wrong PIN', false)
            .having((v) => v.serverUnavailable, 'server unavailable', true),
      );
      h.worker.tamper = null;
      cooldown();
      await gate.submitPin('123456');
      expect(gate.view, isA<WebGateOpen>());
    },
  );

  for (final (code, seconds) in [
    ('row_counter_unavailable', 5),
    ('storage_unavailable', 30),
  ]) {
    test('PIN unlock treats $code as temporary and keeps the vault', () async {
      var opens = 0;
      h.worker.tamper = (method, uri, response) {
        if (!uri.path.endsWith('/open')) return response;
        opens++;
        return SyncResponse(503, {
          'retry-after': '$seconds',
        }, utf8.encode('{"error":"$code"}'));
      };
      final before = (await h.store.read()).toJson();
      await gate.submitPin('123456');
      expect(opens, 1);
      expect(
        gate.view,
        isA<WebGateUnlock>()
            .having((v) => v.retryAfter, 'wait', Duration(seconds: seconds))
            .having((v) => v.serverUnavailable, 'server unavailable', true)
            .having((v) => v.wrongPin, 'wrong PIN', false),
      );
      expect(h.vault.status, VaultStatus.locked);
      expect((await h.store.read()).toJson(), before);
      h.worker.tamper = null;
      cooldown();
      await gate.submitPin('123456');
      expect(gate.view, isA<WebGateOpen>());
    });
  }

  test('a server error is not a connection error', () async {
    h.worker.tamper = (method, uri, response) {
      if (uri.path.endsWith('/open')) {
        throw const SyncTransportException(SyncFailure.server, '502');
      }
      return response;
    };
    await gate.submitPin('123456');
    expect(
      gate.view,
      isA<WebGateUnlock>().having(
        (v) => v.connectionError,
        'connection',
        false,
      ),
    );
  });

  test('open -> synchronous cover -> cancel -> dispose -> locked; no mobile container survives', () async {
    await gate.submitPin('123456');
    expect(gate.view, isA<WebGateOpen>());
    expect(events, contains('create'));
    events.clear();
    await gate.lock();
    expect(events.take(3), ['cover', 'cancel', 'dispose']);
    expect(gate.view, isA<WebGateUnlock>());
    expect(h.vault.status, VaultStatus.locked);
    expect(gate.engine, isNull);
  });

  for (final route in ['prepare', 'commit']) {
    for (final guardError in [false, true]) {
      test(
        'PIN change $route and cancel failure (guardError=$guardError) closes the session',
        () async {
          await gate.submitPin('123456');
          expect(gate.view, isA<WebGateOpen>());
          cooldown();
          events.clear();
          final failedRoutes = <String>[];
          h.worker.tamper = (method, uri, response) {
            if (uri.path.endsWith('/$route') || uri.path.endsWith('/cancel')) {
              failedRoutes.add(uri.pathSegments.last);
              if (guardError) throw const GuardException(GuardFailure.protocol);
              throw StateError('Network cut after ${uri.pathSegments.last}');
            }
            return response;
          };

          expect(
            await gate.changePin('123456', '654321'),
            WebPinChangeResult.failed,
          );
          expect(failedRoutes, [route, 'cancel']);
          expect(gate.view, isA<WebGateUnlock>());
          expect(gate.session.state, WebSessionState.bloqueada);
          expect(h.vault.status, VaultStatus.locked);
          expect(gate.engine, isNull);
          expect(locks.owner, isNull);
          expect(events.take(3), ['cover', 'cancel', 'dispose']);
          expect((await h.store.read()).pending, isNotNull);

          h.worker.tamper = null;
          cooldown();
          await gate.submitPin(route == 'commit' ? '654321' : '123456');
          expect(gate.view, isA<WebGateOpen>());
          expect((await h.store.read()).pending, isNull);
        },
      );
    }
  }

  test(
    'failed rotation while verifying the current PIN closes the session',
    () async {
      await gate.submitPin('123456');
      expect(gate.view, isA<WebGateOpen>());
      cooldown();
      events.clear();
      h.worker.guard.guards.values.single.mustRotate = true;
      h.worker.tamper = (method, uri, response) {
        if (uri.path.endsWith('/prepare')) throw StateError('Network cut');
        return response;
      };

      expect(
        await gate.changePin('123456', '654321'),
        WebPinChangeResult.failed,
      );
      expect(gate.view, isA<WebGateUnlock>());
      expect(gate.session.state, WebSessionState.bloqueada);
      expect(h.vault.status, VaultStatus.locked);
      expect(gate.engine, isNull);
      expect(locks.owner, isNull);
      expect(events.take(3), ['cover', 'cancel', 'dispose']);

      h.worker.tamper = null;
      cooldown();
      await gate.submitPin('123456');
      expect(gate.view, isA<WebGateOpen>());
      expect(h.worker.guard.guards.values.single.rotationRequired, isFalse);
    },
  );

  test(
    'a second tab never opens before the exclusive lease is released',
    () async {
      await gate.submitPin('123456');
      final vault2 = VaultService(
        store: h.store,
        guard: h.vault.guard,
        crypto: FastTestCrypto(),
        persist: () async => false,
      );
      final other = controller(vault2);
      addTearDown(other.close);
      await other.initialize();
      await other.submitPin('123456');
      expect(other.view, isA<WebGateOtherTab>());
      await other.useHere();
      cooldown();
      await other.submitPin('123456');
      expect(gate.view, isA<WebGateUnlock>());
      expect(other.view, isA<WebGateOpen>());
    },
  );

  Future<WebGateController> secondTab(
    FakeSessionClock clock, {
    SyncV2Client? client,
  }) async {
    final vault2 = VaultService(
      store: h.store,
      guard: h.vault.guard,
      crypto: FastTestCrypto(),
      persist: () async => false,
    );
    final other = WebGateController(
      vault: vault2,
      platform: FakeSessionPlatform(locks),
      transport: () => client ?? h.client,
      createContainer: (_) {},
      disposeContainer: () {},
      clock: clock,
    );
    addTearDown(other.close);
    await other.initialize();
    await other.submitPin('123456');
    expect(other.view, isA<WebGateOtherTab>());
    return other;
  }

  test('use here warns first and closes the owner after a valid PIN', () async {
    await gate.submitPin('123456');
    final other = await secondTab(FakeSessionClock());
    await other.useHere();
    expect(
      other.view,
      isA<WebGateUnlock>().having((v) => v.takeover, 'warns', true),
    );
    // Showing the PIN field did not close the first tab or its editor.
    expect(gate.view, isA<WebGateOpen>());
    expect(gate.session.state, WebSessionState.abierta);
    cooldown();
    await other.submitPin('123456');
    expect(gate.view, isA<WebGateUnlock>());
    expect(other.view, isA<WebGateOpen>());
  });

  test(
    'takeover recovers a second save while the first PUT is in flight',
    () async {
      await gate.submitPin('123456');
      final other = await secondTab(FakeSessionClock());
      final first = gate.engine!;
      final initialVersion = h.worker.versionOf(first.auth.syncId)!;
      final before = first.candidate!;
      final clock = HlcClock(node: first.auth.deviceId, last: before.maxStamp);
      final firstEdit = before.set(clock, Collections.gifts, 'gift', {
        'title': 'Libro',
      });
      await first.save(before, firstEdit);
      final receiving = Completer<void>();
      final release = Completer<void>();
      h.worker.beforePut = (_) async {
        h.worker.beforePut = null;
        receiving.complete();
        await release.future;
      };
      final sending = first.requestSync();
      try {
        await receiving.future;
        final next = first.candidate!;
        final saving = first.save(
          next,
          next.set(clock, Collections.gifts, 'gift', {'title': 'Telescopio'}),
        );
        expect(first.hasUnstoredChanges, isTrue);
        await saving.timeout(const Duration(seconds: 2));
        expect(first.hasUnstoredChanges, isFalse);
        final stored = await first.vault.store.read();
        expect(stored.current!.entries, hasLength(2));
        expect(
          jsonEncode(stored.current!.toJson()),
          isNot(contains('Telescopio')),
        );

        await other.useHere();
        cooldown();
        await other.submitPin('123456');
        expect(other.view, isA<WebGateOpen>());
        expect(gate.view, isA<WebGateUnlock>());
        expect(await other.engine!.queue.entries(), isEmpty);
        expect(
          (await h.remote()).record(Collections.gifts, 'gift')!['title'],
          'Telescopio',
        );
      } finally {
        release.complete();
        await sending;
      }
      expect(
        (await h.remote()).record(Collections.gifts, 'gift')!['title'],
        'Telescopio',
      );
      expect(await other.engine!.queue.entries(), isEmpty);
      expect(h.worker.versionOf(other.engine!.auth.syncId), initialVersion + 1);
    },
  );

  test('takeover waits for the current local save to finish', () async {
    await gate.submitPin('123456');
    final first = gate.engine!;
    final owner = locks.owner;
    final other = await secondTab(FakeSessionClock());
    final writing = Completer<void>();
    final completed = Completer<void>();
    final waiting = Completer<void>();
    other.addListener(() {
      if (other.view is WebGateTakeoverWait && !waiting.isCompleted) {
        waiting.complete();
      }
    });
    (h.store as _GatedVaultStore).afterWrite = () async {
      writing.complete();
      await completed.future;
    };
    final before = first.candidate!;
    final clock = HlcClock(node: first.auth.deviceId, last: before.maxStamp);
    final saved = first
        .save(
          before,
          before.set(clock, Collections.gifts, 'gift', {'title': 'Telescopio'}),
        )
        .then<Object?>((_) => null, onError: (Object error) => error);
    await writing.future;
    await other.useHere();
    cooldown();
    final takeover = other.submitPin('123456');
    try {
      await waiting.future;
      await Future<void>.delayed(Duration.zero);
      expect(locks.owner, same(owner));
      expect(first.hasUnstoredChanges, isTrue);
    } finally {
      completed.complete();
      await takeover;
    }
    expect(await saved, isNull);
    expect(other.view, isA<WebGateOpen>());
    expect(
      (await h.remote()).record(Collections.gifts, 'gift')!['title'],
      'Telescopio',
    );
  });

  test('takeover times out after the owner fails to save locally', () async {
    await gate.submitPin('123456');
    final first = gate.engine!;
    final owner = locks.owner;
    final time = FakeSessionClock();
    final other = await secondTab(time);
    await first.sync();
    final writing = Completer<void>();
    final fail = Completer<void>();
    final waiting = Completer<void>();
    other.addListener(() {
      if (other.view is WebGateTakeoverWait && !waiting.isCompleted) {
        waiting.complete();
      }
    });
    (h.store as _GatedVaultStore).beforeTransaction = () async {
      writing.complete();
      await fail.future;
      throw StateError('IndexedDB write failed');
    };
    final before = first.candidate!;
    final clock = HlcClock(node: first.auth.deviceId, last: before.maxStamp);
    final after = before.set(clock, Collections.gifts, 'gift', {
      'title': 'Telescopio',
    });
    final saved = first
        .save(before, after)
        .then<Object?>((_) => null, onError: (Object error) => error);
    await writing.future;
    await other.useHere();
    cooldown();
    final takeover = other.submitPin('123456');
    await waiting.future;
    fail.complete();
    try {
      expect(await saved, isA<StateError>());
      await Future<void>.delayed(Duration.zero);
      expect(locks.owner, same(owner));
      expect(gate.view, isA<WebGateOpen>());
    } finally {
      time.elapse(kWebTakeoverWait);
      await takeover;
    }
    expect(locks.owner, same(owner));
    expect(gate.view, isA<WebGateOpen>());
    expect(
      other.view,
      isA<WebGateOtherTab>().having((v) => v.timedOut, 'timed out', true),
    );

    await first.save(before, after);
    await other.useHere();
    cooldown();
    await other.submitPin('123456');
    expect(other.view, isA<WebGateOpen>());
    expect(
      (await h.remote()).record(Collections.gifts, 'gift')!['title'],
      'Telescopio',
    );
  });

  test('takeover waits for an undo queued behind the vault lock', () async {
    await gate.submitPin('123456');
    final first = gate.engine!;
    final owner = locks.owner;
    final other = await secondTab(FakeSessionClock());
    await first.sync();
    final before = first.candidate!;
    final clock = HlcClock(node: first.auth.deviceId, last: before.maxStamp);
    await first.save(
      before,
      before.delete(clock, Collections.gifts, 'gift'),
      undoGiftId: 'gift',
      publishAfter: DateTime.now().add(const Duration(minutes: 1)),
    );
    final busy = Completer<void>();
    final release = Completer<void>();
    final blocking = first.vault.serial(() async {
      busy.complete();
      await release.future;
    });
    await busy.future;
    final undo = first
        .undoGiftDelete('gift')
        .then<Object?>((result) => result, onError: (Object error) => error);
    await other.useHere();
    cooldown();
    final waiting = Completer<void>();
    other.addListener(() {
      if (other.view is WebGateTakeoverWait && !waiting.isCompleted) {
        waiting.complete();
      }
    });
    final takeover = other.submitPin('123456');
    try {
      await waiting.future;
      await Future<void>.delayed(Duration.zero);
      expect(locks.owner, same(owner));
      expect(first.hasUnstoredChanges, isTrue);
    } finally {
      release.complete();
      await blocking;
      await takeover;
    }
    expect(await undo, isTrue);
    expect(other.view, isA<WebGateOpen>());
    expect(await other.engine!.queue.entries(), isEmpty);
    expect(
      other.engine!.candidate!.record(Collections.gifts, 'gift')!.isDeleted,
      isFalse,
    );
  });

  test('takeover during PIN commit preserves the vault and queue', () async {
    await gate.close();
    final beforeCommit = Completer<void>();
    final allowCommit = Completer<void>();
    final afterCommit = Completer<void>();
    final deliverCommit = Completer<void>();
    addTearDown(() {
      if (!allowCommit.isCompleted) allowCommit.complete();
      if (!deliverCommit.isCompleted) deliverCommit.complete();
    });
    final vault = VaultService(
      store: h.store,
      guard: GuardClient(
        base: h.vault.guard.base,
        send: (method, uri, {body, headers = const {}}) async {
          final committing = uri.path.endsWith('/commit');
          if (committing) {
            beforeCommit.complete();
            await allowCommit.future;
          }
          final response = await h.worker.send(
            method,
            uri,
            body: body,
            headers: headers,
          );
          if (committing) {
            afterCommit.complete();
            await deliverCommit.future;
          }
          return response;
        },
      ),
      crypto: FastTestCrypto(),
    );
    gate = controller(vault);
    await gate.initialize();
    await gate.submitPin('123456');
    expect(gate.view, isA<WebGateOpen>());
    gate.engine!.stop();

    final delta = webDelta(
      h.phone.doc,
      h.phone.doc.delete(h.phone.clock, Collections.gifts, 'gift'),
    );
    final id = await gate.queue.add(
      delta,
      undoGiftId: 'gift',
      publishAfter: DateTime.now().add(const Duration(minutes: 5)),
    );
    final box = vault.opened.data;
    final other = await secondTab(FakeSessionClock());
    final waiting = Completer<void>();
    void onWaiting() {
      if (other.view is WebGateTakeoverWait) {
        other.removeListener(onWaiting);
        waiting.complete();
      }
    }

    other.addListener(onWaiting);
    locks.freezeTakeovers = true;
    cooldown();
    final changing = gate.changePin('123456', '654321');
    await beforeCommit.future;
    final both = await h.store.read();
    expect(both.current!.header['guardVersion'], 1);
    expect(both.pending!.header['guardVersion'], 2);

    await other.useHere();
    cooldown();
    final takingOver = other.submitPin('123456');
    await waiting.future; // The guard accepted version 1 while both sets exist.
    final remote = h.worker.guard.guards.values.single;
    expect(remote.current!.version, 1);
    expect(remote.pending!.version, 2);

    allowCommit.complete();
    await afterCommit.future;
    expect(remote.current!.version, 2);
    expect(
      equals(both.toJson()).matches((await h.store.read()).toJson(), {}),
      isTrue,
      reason: 'the first tab has yet to promote the pending set',
    );
    locks.delayedTakeovers.single();
    await takingOver;
    deliverCommit.complete();
    expect(await changing, WebPinChangeResult.failed);
    expect(
      equals(both.toJson()).matches((await h.store.read()).toJson(), {}),
      isTrue,
      reason: 'the stale authorization must preserve both sets',
    );
    expect(other.view, isA<WebGateUnlock>());
    expect(locks.owner, isNull);

    cooldown();
    await other.submitPin('654321');
    expect(other.view, isA<WebGateOpen>());
    expect(other.vault.opened.header.guardVersion, 2);
    expect(equals(box).matches(other.vault.opened.data, {}), isTrue);
    expect((await h.store.read()).pending, isNull);
    final entry = (await other.queue.entries()).single;
    expect(entry.id, id);
    expect(entry.delta.toJson(), delta.toJson());
  });

  test(
    'a wrong takeover PIN leaves the first tab and its editor open',
    () async {
      await gate.submitPin('123456');
      final other = await secondTab(FakeSessionClock());
      final editorSession = gate.engine;
      final owner = locks.owner;
      events.clear();
      await other.useHere();
      cooldown();
      await other.submitPin('654321');
      expect(
        other.view,
        isA<WebGateUnlock>()
            .having((v) => v.wrongPin, 'wrong PIN', true)
            .having((v) => v.takeover, 'takeover', true),
      );
      expect(locks.queuedTakeovers, 0);
      expect(locks.owner, same(owner));
      expect(gate.view, isA<WebGateOpen>());
      expect(gate.engine, same(editorSession));
      expect(other.vault.status, VaultStatus.locked);
      expect(events, isEmpty);
    },
  );

  for (final timeout in [false, true]) {
    test('a frozen owner stays open after takeover timeout=$timeout', () async {
      await gate.submitPin('123456');
      final owner = locks.owner;
      final clock = FakeSessionClock();
      final other = await secondTab(clock);
      locks.freezeTakeovers = true;
      final waiting = Completer<void>();
      other.addListener(() {
        if (other.view is WebGateTakeoverWait) waiting.complete();
      });
      await other.useHere();
      cooldown();
      final submitting = other.submitPin('123456');
      await waiting.future;
      expect(
        other.view,
        isA<WebGateTakeoverWait>().having(
          (v) => v.limit,
          'limit',
          kWebTakeoverWait,
        ),
      );
      if (timeout) {
        clock.elapse(kWebTakeoverWait);
      } else {
        await other.cancelTakeover();
      }
      await submitting;
      expect(locks.abortedTakeovers, 1);
      expect(
        other.view,
        isA<WebGateOtherTab>().having((v) => v.timedOut, 'timedOut', timeout),
      );
      events.clear();
      locks.delayedTakeovers.single();
      await Future<void>.delayed(Duration.zero);
      expect(gate.view, isA<WebGateOpen>());
      expect(locks.owner, same(owner));
      expect(events, isEmpty);
      gate.session.lock();
      await Future<void>.delayed(Duration.zero);
      expect(locks.owner, isNull);
    });
  }

  test(
    'takeover leaves the wait while the first sync is still in flight',
    () async {
      await gate.submitPin('123456');
      final reading = Completer<void>();
      final respond = Completer<void>();
      final client = SyncV2Client(
        base: Uri.parse('https://sync.test'),
        sendRequest: (method, uri, {body, headers = const {}}) async {
          if (method == 'GET' && !reading.isCompleted) {
            reading.complete();
            await respond.future;
          }
          return h.worker.send(method, uri, body: body, headers: headers);
        },
        openSocket: h.worker.socket,
      );
      final clock = FakeSessionClock();
      final other = await secondTab(clock, client: client);
      locks.releaseGate = Completer<void>();
      final waiting = Completer<void>();
      other.addListener(() {
        if (other.view is WebGateTakeoverWait) waiting.complete();
      });
      await other.useHere();
      cooldown();
      final submitting = other.submitPin('123456');
      await waiting.future;
      expect(other.view, isA<WebGateTakeoverWait>());
      locks.releaseGate!.complete();
      try {
        await reading.future;
        expect(locks.owner, same(other.session.platform));
        expect(other.view, isA<WebGateLocked>());
        clock.elapse(kWebTakeoverWait);
        expect(other.view, isA<WebGateLocked>());
      } finally {
        respond.complete();
      }
      await submitting;
      expect(other.view, isA<WebGateOpen>());
    },
  );

  test(
    'revocation keeps encrypted actions; reconnect requires explicit erase',
    () async {
      await gate.submitPin('123456');
      final engine = gate.engine!;
      final before = engine.candidate!;
      await engine.save(
        before,
        before.set(
          HlcClock(node: 'web', last: before.maxStamp),
          Collections.gifts,
          'gift',
          {'title': 'Libro'},
        ),
      );
      await h.client.revoke(h.phone.auth, h.guest.joined!.identity.deviceId);
      // The socket may still be starting; the read reaches the same disconnection.
      await engine.sync().catchError((Object _) {});
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        gate.view,
        isA<WebGateDisconnected>().having((v) => v.unsentChanges, 'saved', 1),
      );
      await gate.reconnect();
      expect(
        gate.view,
        isA<WebGateDisconnected>().having(
          (v) => v.confirmErase,
          'confirm',
          true,
        ),
      );
      expect((await h.store.read()).current!.entries, hasLength(1));
      await gate.eraseComputer();
      expect(gate.view, isA<WebGateConnect>());
      expect((await h.store.read()).current, isNull);
    },
  );

  test('an ambiguous guard response leaves the web paired', () async {
    var status = 404;
    h.worker.tamper = (method, uri, r) => uri.path.endsWith('/open')
        ? SyncResponse(
            status,
            const {},
            Uint8List.fromList(utf8.encode('<html>Not found</html>')),
          )
        : r;
    final before = (await h.store.read()).current!;
    for (final ambiguousStatus in [404, 410]) {
      status = ambiguousStatus;
      cooldown();
      await gate.submitPin('123456');
      expect(gate.view, isA<WebGateUnlock>());
      expect(h.vault.status, VaultStatus.locked);
      expect((await h.store.read()).current!.toJson(), before.toJson());
    }

    h.worker.tamper = null;
    cooldown();
    await gate.submitPin('123456');
    expect(gate.view, isA<WebGateOpen>());
  });

  test('resume with mobile credential unlocks a suspended web without replacing its guard', () async {
    final state = h.worker.guard.guards.values.single;
    state.suspended = true;
    final header = VaultHeader.fromJson((await h.store.read()).current!.header);
    final current = state.current;
    await gate.submitPin('123456');
    expect(gate.view, isA<WebGateSuspended>());
    await h.vault.guard.resume(header, h.phone.keys.serviceCredential);
    expect(state.current, same(current));
    await gate.retry();
    await gate.submitPin('123456');
    expect(gate.view, isA<WebGateOpen>());
  });

  test(
    'the real gate drives QR, comparison, name, PIN enrollment and open',
    () async {
      // Explicit erase is the only way from this existing identity to a new QR.
      await gate.eraseComputer();
      final web = gate.guest!;
      final host = await PairingV2Host.start(
        transport: h.client,
        local: h.phone,
        lock: V2FamilyLock(),
        web: web.qr,
        guestPerson: 'nora',
      );
      await gate.checkPairing();
      final answer = (await host.poll())!;
      await gate.checkPairing();
      expect(
        gate.view,
        isA<WebGateComparing>().having((v) => v.code, 'code', answer.code),
      );
      await gate.confirmCode();
      await host.confirm(confirmedPersonId: 'nora');
      await gate.checkPairing();
      expect(
        gate.view,
        isA<WebGateChoosePin>().having((v) => v.personName, 'name', 'Nora'),
      );
      await gate.choosePin('123456');
      expect(gate.view, isA<WebGateOpen>());
      expect(gate.engine!.status, WebSyncStatus.confirmed);
      expect(h.vault.opened.data['personId'], 'nora');
    },
  );

  test(
    'pre-offer Retry-After is a lower bound and cancellation discards the poll',
    () async {
      await gate.eraseComputer();
      h.worker.rateLimitNext = 120;
      await gate.checkPairing();
      expect(gate.view, isA<WebGateConnect>());
      // Honoured, but never more than 60 s (1.0.2).
      expect(gate.nextPairingPoll, const Duration(seconds: 60));
      await gate.rejectCode();
      expect(gate.nextPairingPoll, isNull);
    },
  );

  test(
    'code mismatch invalidates the in-memory identity without creating a vault',
    () async {
      await gate.eraseComputer();
      final old = gate.guest!.qr.inviteId;
      await gate.rejectCode();
      expect(
        gate.view,
        isA<WebGateConnectFailed>().having(
          (v) => v.reason,
          'reason',
          WebConnectFailure.codeMismatch,
        ),
      );
      await gate.restartPairing();
      expect(gate.guest!.qr.inviteId, isNot(old));
      expect((await h.store.read()).current, isNull);
    },
  );
}
