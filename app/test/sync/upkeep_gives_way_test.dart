// What a round asks the server for with the family taken does not make a
// person wait: the edit is written, and the upkeep ends later.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/recovery.dart';
import 'package:regalos/core/sync/recovery_locator.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/data/recovery_store.dart';
import 'package:regalos/features/sync/application/app_sync_v2_local.dart'
    show v2FamilyLockProvider;
import 'package:regalos/features/sync/application/recovery_providers.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/application/v2_family_lock.dart';
import 'package:regalos/features/sync/data/recovery_transport.dart';
import 'package:regalos/features/sync/data/sync_config.dart';
import 'package:regalos/features/sync/data/sync_transport.dart';
import 'package:regalos/features/sync/domain/sync_status.dart';

import '../helpers/fake_sync_server.dart';
import '../helpers/host_person.dart';
import '../helpers/memory_stores.dart';
import '../helpers/pump_app.dart';
import 'recovery_audit_test.dart' show AuditWorker;
import 'sync_harness.dart' show eventually, kFastTiming;

/// A second of patience and some margin for a busy machine.
const _prompt = Duration(milliseconds: 2500);

/// Knows whether somebody has the family.
class _WatchedLock extends V2FamilyLock {
  bool taken = false;

  @override
  Future<T> run<T>(Future<T> Function() transaction) => super.run(() async {
    taken = true;
    try {
      return await transaction();
    } finally {
      taken = false;
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AuditWorker w;
  late Directory temp;
  late _WatchedLock lock;
  late Completer<void> network;
  setUp(() {
    w = AuditWorker();
    temp = Directory.systemTemp.createTempSync('upkeep-gives-way');
    lock = _WatchedLock();
    network = Completer<void>();
  });
  tearDown(() {
    if (!network.isCompleted) network.complete();
    temp.deleteSync(recursive: true);
  });

  Future<FakePhone> phone() async {
    final p = FakePhone(
      temp: temp,
      prefs: await mockPrefs(),
      syncHost: null,
      extraOverrides: [
        syncHostProvider.overrideWithValue('sync.test'),
        syncTransportProvider.overrideWithValue(FakeSyncServer().connect()),
        syncV2TransportProvider.overrideWithValue(w.client),
        recoveryTransportProvider.overrideWithValue(w),
        syncTimingProvider.overrideWithValue(kFastTiming),
        v2FamilyLockProvider.overrideWithValue(lock),
      ],
    );
    addTearDown(p.dispose);
    p.container.read(syncControllerProvider);
    await p.container.read(familyControllerProvider.future);
    await p.container
        .read(familyControllerProvider.notifier)
        .createFamily(deviceName: 'Aritz');
    await acceptRg4PrivacyNotice(p);
    return p;
  }

  SyncController sync(FakePhone p) =>
      p.container.read(syncControllerProvider.notifier);
  RecoveryApplication app(FakePhone p) =>
      p.container.read(recoveryApplicationProvider.notifier);
  FamilyStore store(FakePhone p) => p.container.read(familyStoreProvider);
  RecoveryStore journal(FakePhone p) => p.container.read(recoveryStoreProvider);
  Future<String> sidOf(FakePhone p) async =>
      (await store(p).readSyncV2())!.syncId;

  Future<void> edit(FakePhone p, String id) => p.container
      .read(familyControllerProvider.notifier)
      .upsertRecipient(
        Recipient(id: id, name: 'Leo', colorIndex: 0, archived: false),
      );

  Future<bool> written(FakePhone p, String id) async =>
      (await store(p).load())!.doc.record(Collections.recipients, id) != null;

  Future<void> promptly(Future<void> Function() task) async {
    final watch = Stopwatch()..start();
    await task().timeout(
      const Duration(seconds: 6),
      onTimeout: () => fail('it waits for the network'),
    );
    expect(watch.elapsed, lessThan(_prompt));
  }

  /// A phone with a confirmed code.
  Future<(FakePhone, RecoveryCodeDisplay)> withCode() async {
    final p = await phone();
    final display = await app(p).createCode();
    await app(p).confirmCreatedCode(display);
    await sync(p).waitForCurrentSync();
    return (p, display);
  }

  /// Its copy is more than four hours old and no longer says the truth.
  Future<void> outdate(FakePhone p) async {
    final sid = await sidOf(p);
    await journal(p).finishMaintenance(sid, {
      ...(await journal(p).readMaterial(sid))!,
      'uploadedAt': 0,
    });
    await store(p).saveIdentity(
      (await store(p).load())!.identity.copyWith(deviceName: 'Nora'),
    );
  }

  /// What somebody who types the words now gets from the server.
  Future<RecoveryCapsulePayload> copyOf(RecoveryCodeDisplay display) async {
    final code = RecoveryCode.fromQrText(display.qrText);
    final locator = await deriveRecoveryLocator(code);
    final answer = await w.recoveries.send(
      RecoveryRequest(
        'GET',
        '/v2/recoveries/${locator.recoveryId}',
        headers: {'X-Recovery-Cap': locator.readCap},
      ),
    );
    expect(answer.status, 200);
    final capsule = RecoveryCapsule.fromJson(answer.body);
    return openRecoveryCapsule(
      capsule.bytes,
      code,
      expectedRevision: peekRecoveryCapsule(capsule.bytes).revision,
    );
  }

  Future<void> upToDate(FakePhone p, RecoveryCodeDisplay display) async {
    final sid = await sidOf(p);
    await eventually(
      () async =>
          await journal(p).readMaintenance(sid) == null &&
          await store(p).recoveryDirty() == null,
      timeout: const Duration(seconds: 10),
      reason: 'the recovery copy',
    );
    expect((await copyOf(display)).deviceName, 'Nora');
    expect((await journal(p).readMaterial(sid))!['uploadedAt'], isNot(0));
    await app(p).refresh();
    expect(
      p.container.read(recoveryStatusProvider).readiness,
      RecoveryReadiness.prepared,
    );
  }

  for (final lost in ['request', 'answer']) {
    test('an edit does not wait for the recovery copy, survives closing the '
        'app and the copy ends up right (the $lost hangs)', () async {
      final (p, display) = await withCode();
      await outdate(p);
      var hung = 0;
      w.intercept = (request) async {
        if (request.method != 'PUT' || network.isCompleted) return null;
        hung++;
        final answer = lost == 'answer'
            ? await w.recoveries.send(request)
            : null;
        await network.future;
        return answer;
      };
      unawaited(sync(p).syncNow());
      await eventually(() => hung > 0, reason: 'the upload of the copy');
      await promptly(() => edit(p, 'leo'));
      // Closed at once, with the network still hanging.
      p.restart(temp: temp);
      expect(await written(p, 'leo'), isTrue);
      network.complete();
      p.container.read(syncControllerProvider);
      await p.container.read(familyControllerProvider.future);
      await sync(p).syncNow();
      await upToDate(p, display);
      expect(await written(p, 'leo'), isTrue);
      expect(p.container.read(syncControllerProvider).phase, SyncPhase.synced);
    });
  }

  test('an edit does not wait while the list is read for the recovery copy, '
      'and the round it asks for ends the copy', () async {
    final (p, display) = await withCode();
    await outdate(p);
    var hung = 0;
    w.interceptSync = (method, uri) async {
      if (method == 'GET' && lock.taken && !network.isCompleted) {
        hung++;
        await network.future;
      }
      return null;
    };
    unawaited(sync(p).syncNow());
    await eventually(() => hung > 0, reason: 'the reading for the copy');
    await promptly(() => edit(p, 'leo'));
    network.complete();
    // Nobody asks for anything else: the edit is enough.
    await upToDate(p, display);
  });

  test('constant editing on a slow network postpones the copy; the previous '
      'one stays whole, and the new one goes out on stopping', () async {
    final (p, display) = await withCode();
    await outdate(p);
    Future<void> slow() => Future.delayed(const Duration(milliseconds: 1700));
    w
      ..beforeSyncRequest = ((_, _) => slow())
      ..intercept = (request) async {
        await slow();
        return null;
      };
    unawaited(sync(p).syncNow());
    final watch = Stopwatch()..start();
    var slowest = Duration.zero;
    var edits = 0;
    while (watch.elapsed < const Duration(seconds: 20)) {
      final one = Stopwatch()..start();
      await edit(p, 'leo${edits++}');
      if (one.elapsed > slowest) slowest = one.elapsed;
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    expect(slowest, lessThan(_prompt));
    // Always one that opens, the old or the new one.
    expect((await copyOf(display)).deviceName, anyOf('Aritz', 'Nora'));
    final sid = await sidOf(p);
    await eventually(
      () async =>
          await journal(p).readMaintenance(sid) == null &&
          await store(p).recoveryDirty() == null,
      timeout: const Duration(seconds: 60),
      reason: 'the copy, with nobody asking for it',
    );
    w
      ..beforeSyncRequest = null
      ..intercept = null;
    await upToDate(p, display);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('an edit in the middle of every attempt, on a slow network, only '
      'postpones the copy', () async {
    final (p, display) = await withCode();
    await outdate(p);
    var asked = 0;
    Future<void> slow() async {
      if (lock.taken) asked++;
      await Future<void>.delayed(const Duration(seconds: 3));
    }

    w
      ..beforeSyncRequest = ((_, _) => slow())
      ..intercept = (request) async {
        await slow();
        return null;
      };
    unawaited(sync(p).syncNow());
    var slowest = Duration.zero;
    for (var i = 0; i < 5; i++) {
      final before = asked;
      await eventually(() => asked > before, reason: 'attempt $i');
      final one = Stopwatch()..start();
      await edit(p, 'leo$i');
      if (one.elapsed > slowest) slowest = one.elapsed;
      expect((await copyOf(display)).deviceName, anyOf('Aritz', 'Nora'));
    }
    expect(slowest, lessThan(_prompt));
    final sid = await sidOf(p);
    await eventually(
      () async =>
          await journal(p).readMaintenance(sid) == null &&
          await store(p).recoveryDirty() == null,
      timeout: const Duration(seconds: 90),
      reason: 'the copy, with nobody asking for it',
    );
    w
      ..beforeSyncRequest = null
      ..intercept = null;
    await upToDate(p, display);
  }, timeout: const Timeout(Duration(minutes: 4)));

  test('a normal round asks for nothing with the family taken', () async {
    final (p, _) = await withCode();
    final taken = <String>[];
    void note(String method, String path) {
      if (lock.taken) taken.add('$method ${path.split('/').skip(2).join('/')}');
    }

    w
      ..beforeSyncRequest = ((method, uri) async => note(method, uri.path))
      ..intercept = (request) async {
        note(request.method, request.path);
        return null;
      };
    for (var i = 0; i < 3; i++) {
      await edit(p, 'leo$i');
      await sync(p).syncNow();
    }
    expect(taken, isEmpty);
    // Out of date, but less than four hours old: it still waits.
    await store(p).saveIdentity(
      (await store(p).load())!.identity.copyWith(deviceName: 'Leo'),
    );
    await edit(p, 'leo3');
    await sync(p).syncNow();
    expect(taken, isEmpty);
    await outdate(p);
    await sync(p).syncNow();
    expect(taken, isNotEmpty);
    taken.clear();
    await edit(p, 'leo4');
    await sync(p).syncNow();
    expect(taken, isEmpty);
  });

  test('the receipt of an invitation gives way, and is sent later', () async {
    final (p, _) = await withCode();
    final receipt = {
      'syncId': await sidOf(p),
      'inviteId': encodeBase64Url(List.filled(16, 8)),
    };
    await store(p).savePendingInviteAcknowledgement(receipt);
    var asked = 0;
    w.interceptSync = (method, uri) async {
      if (!uri.path.endsWith('/checkpoint')) return null;
      asked++;
      if (!network.isCompleted) await network.future;
      return null;
    };
    unawaited(sync(p).syncNow());
    await eventually(() => asked > 0, reason: 'the receipt');
    await promptly(() => edit(p, 'leo'));
    expect(await store(p).pendingInviteAcknowledgement(), receipt);
    network.complete();
    await sync(p).syncNow();
    expect(asked, greaterThan(1));
    expect(await store(p).pendingInviteAcknowledgement(), isNull);
  });

  test('a code that is being created is never given up', () async {
    final p = await phone();
    final sent = <String>[];
    w.intercept = (request) async {
      sent.add(request.method);
      if (request.method == 'PUT' && !network.isCompleted) {
        await network.future;
      }
      return null;
    };
    final creating = app(p).createCode();
    await eventually(() => sent.contains('PUT'), reason: 'the new code');
    final editing = edit(p, 'leo');
    await Future<void>.delayed(V2FamilyLock.patience * 2);
    expect(sent.where((method) => method == 'PUT'), hasLength(1));
    network.complete();
    expect((await creating).words, hasLength(24));
    await editing;
    expect(sent.where((method) => method == 'PUT'), hasLength(1));
    expect(await written(p, 'leo'), isTrue);
  });

  test('a code left halfway is ended by a round, that does not give it up '
      'either', () async {
    final p = await phone();
    w.intercept = (request) async => request.method == 'PUT'
        ? throw const SyncTransportException(SyncFailure.network, 'offline')
        : null;
    await expectLater(
      app(p).createCode(),
      throwsA(isA<RecoveryApplicationException>()),
    );
    await sync(p).waitForCurrentSync();
    var puts = 0;
    w.intercept = (request) async {
      if (request.method == 'PUT') {
        puts++;
        await network.future;
      }
      return null;
    };
    unawaited(sync(p).syncNow());
    await eventually(() => puts > 0, reason: 'the code left halfway');
    final editing = edit(p, 'leo');
    await Future<void>.delayed(V2FamilyLock.patience * 2);
    network.complete();
    await editing;
    await sync(p).waitForCurrentSync();
    expect(puts, 1);
    expect(await app(p).hasCodeDisplay(), isTrue);
  });

  test('an edit that cuts a pending removal of the code does not forget it: '
      'the next round ends it', () async {
    final (p, _) = await withCode();
    final sid = await sidOf(p);
    w.offline = true;
    await expectLater(
      app(p).retireCode(),
      throwsA(isA<RecoveryApplicationException>()),
    );
    await sync(p).waitForCurrentSync();
    w.offline = false;
    var hung = 0;
    w.interceptSync = (method, uri) async {
      if (!network.isCompleted && uri.path == '/v2/lists/$sid') {
        hung++;
        await network.future;
      }
      return null;
    };
    unawaited(sync(p).syncNow());
    await eventually(() => hung > 0, reason: 'the list to retire');
    await promptly(() => edit(p, 'leo'));
    expect(await store(p).recoveryRemovalPending(), isTrue);
    expect((await journal(p).readMaterial(sid))!['retired'], isTrue);
    expect(w.worker.hasList(sid), isTrue);
    expect(await sidOf(p), sid);
    network.complete();
    // Nobody asks for it again.
    await eventually(
      () async => !await store(p).recoveryRemovalPending(),
      timeout: const Duration(seconds: 10),
      reason: 'the end of the removal',
    );
    await sync(p).waitForCurrentSync();
    expect(w.worker.hasList(sid), isFalse);
    expect(await sidOf(p), isNot(sid));
    expect(await written(p, 'leo'), isTrue);
  });

  test('removing the code is never given up halfway: it is gone, and so is '
      'the list', () async {
    final (p, _) = await withCode();
    final sid = await sidOf(p);
    w.offline = true;
    await expectLater(
      app(p).retireCode(),
      throwsA(isA<RecoveryApplicationException>()),
    );
    await sync(p).waitForCurrentSync();
    w.offline = false;
    final deletes = <String>[];
    w
      ..intercept = (request) async {
        if (request.method == 'DELETE') {
          deletes.add('code');
          await network.future;
        }
        return null;
      }
      ..interceptSync = (method, uri) async {
        if (method == 'DELETE') deletes.add('list');
        return null;
      };
    unawaited(sync(p).syncNow());
    await eventually(() => deletes.isNotEmpty, reason: 'the removal');
    final editing = edit(p, 'leo');
    await Future<void>.delayed(V2FamilyLock.patience * 2);
    expect(deletes, ['code']);
    network.complete();
    await editing;
    await eventually(
      () async => !await store(p).recoveryRemovalPending(),
      timeout: const Duration(seconds: 10),
      reason: 'the end of the removal',
    );
    expect(deletes, ['code', 'list']);
    expect(w.worker.hasList(sid), isFalse);
    expect(await written(p, 'leo'), isTrue);
  });

  test('a removal of the code that was on its way when the person cancelled '
      'it leaves no code that only the phone believes in', () async {
    final (p, display) = await withCode();
    w.offline = true;
    await expectLater(
      app(p).retireCode(),
      throwsA(isA<RecoveryApplicationException>()),
    );
    await sync(p).waitForCurrentSync();
    w.offline = false;
    var deletes = 0;
    w.intercept = (request) async {
      // The server has not seen it yet.
      if (request.method == 'DELETE') {
        deletes++;
        await network.future;
      }
      return null;
    };
    unawaited(sync(p).syncNow());
    await eventually(() => deletes > 0, reason: 'the removal');
    // One behind the other, before any other round.
    final editing = edit(p, 'leo');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final cancelling = app(p)
        .cancelMaintenance()
        .then<void>((_) {}, onError: (_, _) {});
    await Future<void>.delayed(V2FamilyLock.patience * 2);
    network.complete();
    await editing;
    await cancelling;
    await sync(p).waitForCurrentSync();
    // What was on its way has landed by now.
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final code = RecoveryCode.fromQrText(display.qrText);
    final locator = await deriveRecoveryLocator(code);
    final answer = await w.recoveries.send(
      RecoveryRequest(
        'GET',
        '/v2/recoveries/${locator.recoveryId}',
        headers: {'X-Recovery-Cap': locator.readCap},
      ),
    );
    final material = await journal(p).readMaterial(await sidOf(p));
    expect(
      material != null && material['retired'] != true,
      answer.status == 200,
      reason: 'the phone and the server agree: ${answer.status}',
    );
    expect(await written(p, 'leo'), isTrue);
  });
}
