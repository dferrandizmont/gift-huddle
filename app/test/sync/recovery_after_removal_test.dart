// What the recovery code that somebody keeps on paper gives back after phones
// are removed from the family, and what the app says of its copy meanwhile.
@Timeout(Duration(minutes: 2))
library;

import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/access_policy.dart' show livePeopleOf;
import 'package:regalos/core/sync/common_envelope_v4.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/wish_boundary.dart' show FamilyDocPurpose;
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/protection_providers.dart';
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/data/recovery_store.dart';
import 'package:regalos/features/sync/application/app_sync_v2_local.dart';
import 'package:regalos/features/sync/application/pairing_v2_controller.dart';
import 'package:regalos/features/recovery/presentation/recovery_problem.dart';
import 'package:regalos/features/sync/application/recovery_maintenance.dart';
import 'package:regalos/features/sync/application/recovery_providers.dart';
import 'package:regalos/features/sync/application/surprise_migration.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/application/sync_v2_engine.dart';
import 'package:regalos/features/sync/data/recovery_transport.dart';
import 'package:regalos/features/sync/data/sync_config.dart';
import 'package:regalos/features/sync/data/sync_transport_common.dart';
import 'package:regalos/features/sync/data/sync_transport_v2.dart';

import '../helpers/fake_sync_server.dart';
import '../helpers/host_person.dart';
import '../helpers/legacy_family_fixture.dart';
import '../helpers/memory_recovery_transport.dart';
import '../helpers/memory_stores.dart';
import '../helpers/pump_app.dart';
import 'recovery_engine_test.dart' show RecoveryWorker;
import 'sync_harness.dart' show eventually, kFastTiming;

/// The server: it forgets the copies of the phones that are removed and takes
/// six copies a day from each phone.
class _Worker extends RecoveryWorker {
  /// Its limits per minute are not what is tested.
  int _minutes = 0;
  late final _recoveries = MemoryRecoveryTransport(
    now: () => clock.now().add(Duration(minutes: _minutes++)),
  );
  @override
  MemoryRecoveryTransport get recoveries => _recoveries;

  /// The copies it has taken, by phone. Emptied by a new day.
  final copies = <String, int>{};
  int get total => copies.values.fold(0, (sum, n) => sum + n);

  /// What was asked to save a copy, whatever the answer.
  int asked = 0;
  bool noCopies = false;
  bool limitReads = false;
  static final _noMoreToday = RecoveryResponse(
    429,
    body: {'error': 'rate_limited'},
    headers: {'retry-after': '36000'},
  );
  final requests = <String>[];

  @override
  Future<SyncResponse> syncSend(
    String method,
    Uri uri, {
    Object? body,
    Map<String, String> headers = const {},
  }) async {
    requests.add('$method ${uri.pathSegments.skip(3).join('/')}');
    return super.syncSend(method, uri, body: body, headers: headers);
  }

  @override
  Future<RecoveryResponse> send(RecoveryRequest request) async {
    requests.add('${request.method} copy');
    if (limitReads &&
        request.method == 'GET' &&
        request.path.startsWith('/v2/recoveries/')) {
      return RecoveryResponse(
        429,
        body: {'error': 'rate_limited'},
        headers: {'retry-after': '60'},
      );
    }
    // A change of code is a copy too for the real server. It does not name the
    // phone, so here it is refused once any of them has none left.
    if (request.path.endsWith('/rotation') &&
        copies.values.any((n) => n >= 6)) {
      return _noMoreToday;
    }
    if (request.method != 'PUT') return super.send(request);
    asked++;
    if (noCopies) throw const RecoveryTransportException(503, 'unavailable');
    final device = request.body!['deviceId'] as String;
    if ((copies[device] ?? 0) >= 6) {
      return _noMoreToday;
    }
    final answer = await super.send(request);
    if (answer.status < 300) copies[device] = (copies[device] ?? 0) + 1;
    return answer;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Worker w;
  late Directory temp;
  late Duration later;
  setUp(() {
    // The day has just begun for the server, so each test is within one day.
    final now = DateTime.now().toUtc();
    later = DateTime.utc(now.year, now.month, now.day + 1).difference(now);
    w = _Worker();
    temp = Directory.systemTemp.createTempSync('recovery-removal');
  });
  tearDown(() => temp.deleteSync(recursive: true));

  Future<FakePhone> phone() async {
    final p = FakePhone(
      temp: temp,
      prefs: await mockPrefs(),
      syncHost: null,
      extraOverrides: [
        syncHostProvider.overrideWithValue('sync.test'),
        invitationOriginProvider.overrideWithValue(''),
        syncTransportProvider.overrideWithValue(FakeSyncServer().connect()),
        syncV2TransportProvider.overrideWithValue(w.client),
        recoveryTransportProvider.overrideWithValue(w),
        syncTimingProvider.overrideWithValue(kFastTiming),
      ],
    );
    addTearDown(p.dispose);
    p.container.read(syncControllerProvider);
    await p.container.read(familyControllerProvider.future);
    return p;
  }

  SyncController sync(FakePhone p) =>
      p.container.read(syncControllerProvider.notifier);
  FamilyController family(FakePhone p) =>
      p.container.read(familyControllerProvider.notifier);
  RecoveryApplication app(FakePhone p) =>
      p.container.read(recoveryApplicationProvider.notifier);
  RecoveryStore journal(FakePhone p) => p.container.read(recoveryStoreProvider);
  FamilyStore store(FakePhone p) => p.container.read(familyStoreProvider);

  Future<String> contents(FakePhone p) async =>
      (await store(p).load())!.doc.canonicalJson();

  Future<String> idOf(FakePhone p) async =>
      (await store(p).readSyncV2())!.deviceId;

  Future<RecoveryCodeDisplay> code(FakePhone p) async {
    final display = await app(p).createCode();
    await app(p).confirmCreatedCode(display);
    await sync(p).waitForCurrentSync();
    return display;
  }

  Future<void> gift(FakePhone p, String id, {bool surprise = false}) async {
    expect(
      await family(p).upsertGift(
        Gift(
          id: id,
          recipientId: 'nora',
          title: 'Regalo $id',
          status: GiftStatus.idea,
          rawStatus: 'idea',
          surprise: surprise,
          year: 2026,
        ),
      ),
      isTrue,
    );
  }

  /// [guest] enters the family of [host] as the phone of [person].
  Future<void> connect(
    FakePhone host,
    FakePhone guest, {
    String person = kGuestGiver,
  }) async {
    final offer = host.container.read(pairingV2HostProvider.notifier);
    final answer = guest.container.read(pairingV2GuestProvider.notifier);
    PairingV2HostState hosting() => host.container.read(pairingV2HostProvider);
    await offer.start(guestPerson: person);
    expect(hosting().phase, PairingV2HostPhase.waiting);
    final link = hosting().link!;
    await answer.begin(link.substring(link.indexOf('#') + 1));
    await eventually(
      () =>
          hosting().phase == PairingV2HostPhase.compare &&
          guest.container.read(pairingV2GuestProvider).phase ==
              PairingV2GuestPhase.compare,
      reason: 'both compare the code',
    );
    answer.confirmCode();
    await offer.confirm();
    await eventually(
      () =>
          guest.container.read(pairingV2GuestProvider).phase ==
          PairingV2GuestPhase.done,
      reason: 'the guest is in',
    );
    offer.dismiss();
    await acceptRg4PrivacyNotice(guest);
    // The two halves of the test server.
    final identity = (await store(guest).readSyncV2())!;
    final keys = (await guest.container.read(deviceKeysStoreProvider).read())!;
    w.deviceSids[identity.deviceId] = identity.syncId;
    await w.recoveries.register(
      V2Auth(
        syncId: identity.syncId,
        deviceId: identity.deviceId,
        credential: keys.serviceCredential,
      ),
    );
    await sync(host).syncNow();
    await sync(guest).syncNow();
  }

  /// A family that comes from the versions with a key for each epoch.
  Future<void> toEpoch(FakePhone p) async {
    final local = await p.container.read(FutureProvider(ensureV2Family).future);
    final lock = p.container.read(v2FamilyLockProvider);
    final engine = SyncV2Engine(
      transport: w.client,
      local: local,
      withinRoundLock: lock.run,
    );
    await lock.run(() async {
      await store(p).raiseCommonFormatFloor(2);
      await engine.ensureCreated();
      await SurpriseMigration.accept(local);
      final common = await local.common();
      final view = await (await local.registry()).viewFor(
        me: local.identity.deviceId,
        mySigningKey: local.keys.publicKeys.signing,
        livePeople: livePeopleOf(common),
      );
      final keys = (await local.readCommonKeys())!;
      w.worker.setCommonForTesting(
        local.identity.syncId,
        await sealCommonEnvelopeV4Epoch(
          doc: common.set(
            HlcClock(node: local.identity.deviceId, last: common.maxStamp),
            Collections.surprises,
            'first',
            {
              'title': 'Bufanda',
              'recipientId': 'nora',
              'status': 'idea',
              'surprise': true,
              'year': 2026,
            },
          ),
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
  }

  /// Aritz's phone, that starts a family with Nora in it.
  Future<FakePhone> founder(CommonKeyMode mode) async {
    if (mode == CommonKeyMode.epoch) useLegacyFamilyFormat();
    final a = await phone();
    await family(a).createFamily(deviceName: 'Aritz');
    await hostWithPerson(a);
    await family(a).upsertRecipient(
      const Recipient(id: 'nora', name: 'Nora', colorIndex: 2, archived: false),
    );
    if (mode == CommonKeyMode.epoch) {
      await toEpoch(a);
    } else {
      await acceptRg4PrivacyNotice(a);
    }
    await sync(a).syncNow();
    expect(await store(a).readCommonKeyMode(), mode);
    return a;
  }

  /// What a new phone gets with the code on paper.
  Future<FakePhone> restore(RecoveryCodeDisplay display) async {
    final p = await phone();
    await app(p).restoreQr(display.qrText);
    await sync(p).waitForCurrentSync();
    return p;
  }

  RecoveryStatus status(FakePhone p) =>
      p.container.read(recoveryStatusProvider);

  Future<RecoveryStatus> fresh(FakePhone p) async {
    await app(p).refresh();
    return status(p);
  }

  Future<Map<String, Object?>> material(FakePhone p) async =>
      (await journal(p).readMaterial((await store(p).readSyncV2())!.syncId))!;

  /// Its phone is lost: it does nothing else.
  Future<void> lose(FakePhone p) => sync(p).suspendForRecovery();

  /// Whether the copy has every key the family uses, with no help of a round.
  Future<bool> covers(FakePhone p) async =>
      await store(p).recoveryDirty() == null ||
      await p.container.read(_missing.future) == null;

  void testIn(String name, Future<void> Function(CommonKeyMode mode) body) {
    for (final mode in CommonKeyMode.values) {
      test(
        '${mode.name}: $name',
        () =>
            withClock(Clock(() => DateTime.now().add(later)), () => body(mode)),
      );
    }
  }

  for (final (name, removals) in [('one phone', 1), ('two in a row', 2)]) {
    for (final others in [false, true]) {
      testIn('the code on paper gives back everything after removing $name, '
          '${others ? 'with another in the family' : 'the last ones'}', (
        mode,
      ) async {
        final a = await founder(mode);
        await gift(a, 'before', surprise: true);
        await sync(a).syncNow();
        // The usual order: first the code, then the phones.
        final paper = await code(a);
        FakePhone? c;
        RecoveryCodeDisplay? paperC;
        if (others) {
          c = await phone();
          await connect(a, c);
          paperC = await code(c);
        }
        for (var i = 0; i < removals; i++) {
          if (others && i > 0) {
            // Another day: with two phones the copies of one may not be enough.
            later += const Duration(days: 1);
            w.copies.clear();
          }
          final b = await phone();
          await connect(a, b, person: 'nora');
          await sync(a).waitForCurrentSync();
          expect(status(a).readiness, RecoveryReadiness.prepared);
          later += const Duration(minutes: 30);
          await sync(a).removeDevice(await idOf(b));
          // Nobody does anything else: the removal takes the copy with it.
          await sync(a).waitForCurrentSync();
          if (others && !await covers(a)) {
            // Both phones made a key at once and theirs was chosen: with so
            // many copies in a day, that one waits a little.
            expect(status(a).readiness, RecoveryReadiness.updatePending);
            later += const Duration(minutes: 11);
            await sync(a).syncNow();
          }
          expect(await covers(a), isTrue);
          expect(status(a).readiness, RecoveryReadiness.prepared);
          later += const Duration(minutes: 30);
          await gift(a, 'after-$i', surprise: true);
          await gift(a, 'plain-$i');
          await sync(a).syncNow();
        }
        final whole = await contents(a);
        expect(whole, contains('Regalo after-${removals - 1}'));
        // Per change of keys, one copy; a simple key never changes.
        final copies = w.copies[await idOf(a)];
        if (mode == CommonKeyMode.simple) {
          expect(copies, 1);
        } else if (others) {
          expect(copies, inInclusiveRange(2, 6));
        } else {
          expect(copies, 1 + 2 * removals);
        }
        await lose(a);
        final n = await restore(paper);
        expect(await contents(n), whole);
        expect(status(n).readiness, RecoveryReadiness.prepared);
        if (paperC != null) {
          await lose(c!);
          expect(await contents(await restore(paperC)), whole);
        }
        // And the recovered phone can be lost too.
        await lose(n);
        expect(await contents(await restore(paper)), whole);
      });
    }
  }

  testIn('the code comes first and a phone joins later: it is ready, and '
      'there is nothing to cancel', (mode) async {
    final a = await founder(mode);
    final paper = await code(a);
    final before = w.requests.length;
    final b = await phone();
    await connect(a, b, person: 'nora');
    await sync(a).waitForCurrentSync();
    expect(w.requests.length, greaterThan(before));
    expect((await fresh(a)).readiness, RecoveryReadiness.prepared);
    expect(w.total, mode == CommonKeyMode.simple ? 1 : 2);
    // The round that follows asks for nothing about the copy.
    w.requests.clear();
    await sync(a).syncNow();
    expect(w.requests.where((r) => r.endsWith('copy')), isEmpty);
    final whole = await contents(a);
    await lose(a);
    await lose(b);
    expect(await contents(await restore(paper)), whole);
  });

  testIn('closing the app right after the removal: the copy goes out when it '
      'opens again', (mode) async {
    final a = await founder(mode);
    final paper = await code(a);
    final b = await phone();
    await connect(a, b, person: 'nora');
    await sync(a).waitForCurrentSync();
    final saved = w.total;
    w.noCopies = true;
    await sync(a).removeDevice(await idOf(b));
    // Until there is a copy it does not say that the code is ready.
    expect(
      (await fresh(a)).readiness,
      mode == CommonKeyMode.simple
          ? RecoveryReadiness.prepared
          : RecoveryReadiness.updatePending,
    );
    expect(status(a).canCancel, isFalse);
    await lose(a);
    a.restart(temp: temp);
    w.noCopies = false;
    a.container.read(syncControllerProvider);
    await a.container.read(familyControllerProvider.future);
    await eventually(() => covers(a), reason: 'the copy after opening');
    await sync(a).waitForCurrentSync();
    expect(w.total, saved + (mode == CommonKeyMode.simple ? 0 : 1));
    expect((await fresh(a)).readiness, RecoveryReadiness.prepared);
    final whole = await contents(a);
    await lose(a);
    expect(await contents(await restore(paper)), whole);
  });

  testIn('with the app open, the copy that failed is tried again by itself', (
    mode,
  ) async {
    final a = await founder(mode);
    await code(a);
    final b = await phone();
    await connect(a, b, person: 'nora');
    await sync(a).waitForCurrentSync();
    w.noCopies = true;
    await sync(a).removeDevice(await idOf(b));
    await sync(a).waitForCurrentSync();
    w.noCopies = false;
    await eventually(() => covers(a), reason: 'the copy by itself');
  });

  testIn('a family of 1.0.17 that is already in the gap closes it on opening', (
    mode,
  ) async {
    final a = await founder(mode);
    final paper = await code(a);
    final b = await phone();
    await connect(a, b, person: 'nora');
    await sync(a).waitForCurrentSync();
    w.noCopies = true;
    await sync(a).removeDevice(await idOf(b));
    await lose(a);
    // 1.0.17 waited four hours, with nothing noted.
    final sid = (await store(a).readSyncV2())!.syncId;
    if (await journal(a).readMaintenance(sid) != null) {
      await journal(a).closeMaintenance(sid, null);
    }
    await journal(a).finishMaintenance(
      sid,
      {...await material(a)}
        ..remove('keys')
        ..remove('saved'),
    );
    expect(await store(a).recoveryDirty(), isNotNull);
    a.restart(temp: temp);
    w.noCopies = false;
    final saved = w.total;
    a.container.read(syncControllerProvider);
    await a.container.read(familyControllerProvider.future);
    await eventually(() => w.total > saved, reason: 'the copy on opening');
    await eventually(() => covers(a), reason: 'the copy is noted');
    await sync(a).waitForCurrentSync();
    await sync(a).syncNow();
    expect(w.total, saved + 1);
    final whole = await contents(a);
    await lose(a);
    expect(await contents(await restore(paper)), whole);
  });

  testIn('the phone that was off covers the new key with only syncing', (
    mode,
  ) async {
    final a = await founder(mode);
    await code(a);
    final c = await phone();
    await connect(a, c);
    final paperC = await code(c);
    final b = await phone();
    await connect(a, b, person: 'nora');
    await sync(c).syncNow();
    await lose(c);
    await sync(a).removeDevice(await idOf(b));
    await sync(a).waitForCurrentSync();
    await lose(a);
    sync(c).finishRecoveryClaim();
    await sync(c).syncNow();
    expect(await covers(c), isTrue);
    expect((await fresh(c)).readiness, RecoveryReadiness.prepared);
    final whole = await contents(c);
    await lose(c);
    expect(await contents(await restore(paperC)), whole);
  });

  for (final others in [false, true]) {
    test(
      'a family of 1.0.9 not migrated yet: the surprises come back after a '
      'removal, ${others ? 'with another phone that is off' : 'alone'}',
      () async {
        await withClock(Clock(() => DateTime.now().add(later)), () async {
          useLegacyFamilyFormat();
          final a = await phone();
          await family(a).createFamily(deviceName: 'Aritz');
          await hostWithPerson(a);
          await family(a).upsertRecipient(
            const Recipient(
              id: 'nora',
              name: 'Nora',
              colorIndex: 2,
              archived: false,
            ),
          );
          final paper = await code(a);
          FakePhone? c;
          if (others) {
            c = await phone();
            await connect(a, c);
          }
          final b = await phone();
          await connect(a, b, person: 'nora');
          await gift(a, 'with', surprise: true);
          await sync(a).syncNow();
          if (c != null) {
            await sync(c).syncNow();
            await lose(c);
          }
          w.noCopies = true;
          await sync(a).removeDevice(await idOf(b));
          await gift(a, 'after', surprise: true);
          await sync(a).syncNow();
          await sync(a).waitForCurrentSync();
          expect(await store(a).readCommonFormatFloor(), 1);
          Future<Set<String>> seen(FakePhone p) async {
            final view = await p.container.read(
              authorizedProjectionProvider.future,
            );
            return {
              for (final m in RegExp(
                'Regalo [a-z]+',
              ).allMatches(view!.doc.canonicalJson()))
                m[0]!,
            };
          }

          expect(await seen(a), {'Regalo with', 'Regalo after'});
          expect((await fresh(a)).readiness, RecoveryReadiness.updatePending);
          // Closed before the copy could go out, and opened again.
          await lose(a);
          a.restart(temp: temp);
          w.noCopies = false;
          a.container.read(syncControllerProvider);
          await a.container.read(familyControllerProvider.future);
          await eventually(() => covers(a), reason: 'the copy after opening');
          await sync(a).waitForCurrentSync();
          expect((await fresh(a)).readiness, RecoveryReadiness.prepared);
          await lose(a);
          final n = await restore(paper);
          expect(await seen(n), {'Regalo with', 'Regalo after'});
        });
      },
    );
  }

  test('changes of keys that come together share a copy, and the last one '
      'still fits in the day', () async {
    await withClock(Clock(() => DateTime.now().add(later)), () async {
      final a = await founder(CommonKeyMode.epoch);
      final paper = await code(a);
      for (var i = 0; i < 4; i++) {
        final b = await phone();
        await connect(a, b, person: 'nora');
        await sync(a).removeDevice(await idOf(b));
        await sync(a).waitForCurrentSync();
      }
      // Eight changes of keys in a row.
      expect(w.copies[await idOf(a)], 4);
      expect((await fresh(a)).readiness, RecoveryReadiness.updatePending);
      expect(status(a).postponed, isFalse);
      later += const Duration(minutes: 11);
      await sync(a).syncNow();
      expect(w.copies[await idOf(a)], 5);
      expect((await fresh(a)).readiness, RecoveryReadiness.prepared);
      final whole = await contents(a);
      await lose(a);
      expect(await contents(await restore(paper)), whole);
    });
  });

  test('with no copies left today it says so, asks for nothing more and goes '
      'on the next day', () async {
    await withClock(Clock(() => DateTime.now().add(later)), () async {
      final a = await founder(CommonKeyMode.epoch);
      final paper = await code(a);
      final id = await idOf(a);
      w.copies[id] = 6;
      final b = await phone();
      await connect(a, b, person: 'nora');
      await sync(a).waitForCurrentSync();
      final shown = await fresh(a);
      expect(shown.readiness, RecoveryReadiness.updatePending);
      expect(shown.postponed, isTrue);
      expect(shown.canCancel, isFalse);
      final asked = w.asked;
      for (var i = 0; i < 3; i++) {
        await gift(a, 'more-$i');
        await sync(a).syncNow();
      }
      expect(w.asked, asked);
      // Cancelling would leave the family without the copy that it needs.
      await app(a).cancelMaintenance();
      expect(status(a).readiness, RecoveryReadiness.updatePending);
      await sync(a).removeDevice(await idOf(b));
      await sync(a).waitForCurrentSync();
      expect(w.asked, asked);
      later += const Duration(hours: 11);
      w.copies.clear();
      await sync(a).syncNow();
      expect(w.copies[id], 1);
      expect((await fresh(a)).readiness, RecoveryReadiness.prepared);
      final whole = await contents(a);
      await lose(a);
      expect(await contents(await restore(paper)), whole);
    });
  });

  test('changing the code too many times in a day says so, not that there is '
      'no connection, and the old words go on working', () async {
    final a = await founder(CommonKeyMode.simple);
    final paper = await code(a);
    w.copies[await idOf(a)] = 6;
    await expectLater(
      app(a).rotateCode(),
      throwsA(
        isA<RecoveryApplicationException>().having(
          recoveryProblemOfException,
          'what the screen says',
          RecoveryProblem.tooMany,
        ),
      ),
    );
    expect(recoveryProblemOf(status(a).cause), RecoveryProblem.tooMany);
    expect(status(a).retryAt, isNotNull);
    expect(status(a).postponed, isFalse);
    // Trying again the same day gives the same reason.
    await app(a).retry();
    expect(recoveryProblemOf(status(a).cause), RecoveryProblem.tooMany);
    final asked = w.requests.where((r) => r == 'POST copy').length;
    await expectLater(
      app(a).rotateCode(),
      throwsA(
        isA<RecoveryApplicationException>().having(
          recoveryProblemOfException,
          'what Continue says',
          RecoveryProblem.tooMany,
        ),
      ),
    );
    expect(w.requests.where((r) => r == 'POST copy').length, asked);
    await lose(a);
    expect((await restore(paper)).container, isNotNull);
  });

  test('the last phone merges before leaving with a recovery code', () async {
    final a = await founder(CommonKeyMode.simple);
    final paper = await code(a);
    final b = await phone();
    await connect(a, b);
    await sync(a).waitForCurrentSync();
    await sync(a).suspendForRecovery();
    await gift(b, 'Last change');
    await sync(b).syncNow();
    await sync(b).leaveFamily();
    Future<Object?> lastChange() async =>
        (await store(a).load())!.doc.record(Collections.gifts, 'Last change');
    expect(await lastChange(), isNull);
    expect(
      await a.container.read(recoveryDepartureNoticeProvider.future),
      isNull,
    );

    await sync(a).leaveFamily();
    expect(await lastChange(), isNotNull);
    final syncId = w.deviceSids.values.first;
    expect(w.worker.hasList(syncId), isFalse);
    expect(
      await a.container.read(recoveryDepartureNoticeProvider.future),
      syncId,
    );
    a.restart(temp: temp);
    expect(
      await a.container.read(recoveryDepartureNoticeProvider.future),
      syncId,
    );
    await app(a).dismissDepartureNotice(syncId);
    expect(
      await a.container.read(recoveryDepartureNoticeProvider.future),
      isNull,
    );
    final restoring = await phone();
    await app(restoring).restoreQr(paper.qrText);
    expect(status(restoring).cause, 'not_found');
  });

  test('a restore that has to wait says until when', () async {
    final a = await founder(CommonKeyMode.simple);
    final paper = await code(a);
    final n = await phone();
    w.limitReads = true;
    await expectLater(
      app(n).restoreQr(paper.qrText),
      throwsA(
        isA<RecoveryApplicationException>()
            .having((e) => e.code, 'code', 'rate_limited')
            .having((e) => e.retryAt, 'retryAt', isNotNull),
      ),
    );
    expect(status(n).retryAt, isNotNull);

    // The code is deleted and the phone goes on by itself: trying again says
    // so instead of saying that the list is back.
    await app(a).retireCode();
    w.limitReads = false;
    await n.container
        .read(v2FamilyLockProvider)
        .run(() => n.container.read(recoveryControllerProvider)!.resume());
    expect(await n.container.read(recoveryStoreProvider).readRestore(), isNull);
    await app(n).retry();
    expect(status(n).readiness, RecoveryReadiness.needsAttention);
    expect(status(n).cause, 'not_found');
    expect(await store(n).load(), isNull);
  });

  test('a deleted code does not leave onboarding blocked', () async {
    final a = await founder(CommonKeyMode.simple);
    final paper = await code(a);
    await app(a).retireCode();
    final newPhone = await phone();
    await app(newPhone).restoreQr(paper.qrText);
    expect(status(newPhone).cause, 'not_found');
    expect(status(newPhone).hasPendingRestore, isFalse);
    await family(newPhone).createFamily(deviceName: 'Leo');
    expect((await store(newPhone).load())!.identity.deviceName, 'Leo');
  });

  test(
    'ordinary changes wait their turn and leave room for the keys',
    () async {
      await withClock(Clock(() => DateTime.now().add(later)), () async {
        // Early in the day of the server, so that all of it is one day.
        final now = DateTime.now().toUtc();
        later = DateTime.utc(now.year, now.month, now.day + 1).difference(now);
        final a = await founder(CommonKeyMode.epoch);
        final paper = await code(a);
        Future<void> rename(String name) async {
          await store(a).saveIdentity(
            (await store(a).load())!.identity.copyWith(deviceName: name),
          );
          await sync(a).syncNow();
        }

        final id = await idOf(a);
        await rename('Leo');
        expect(w.copies[id], 1);
        // Only the name of the phone is behind: the code is ready.
        expect(await store(a).recoveryDirty(), isNotNull);
        expect((await fresh(a)).readiness, RecoveryReadiness.prepared);
        for (var i = 0; i < 5; i++) {
          later += const Duration(hours: 4, minutes: 1);
          await rename('Leo $i');
        }
        expect(w.copies[id], kOrdinaryRecoveryCopiesPerDay);
        expect((await fresh(a)).readiness, RecoveryReadiness.prepared);
        final b = await phone();
        await connect(a, b, person: 'nora');
        await sync(a).waitForCurrentSync();
        expect(w.copies[id], kOrdinaryRecoveryCopiesPerDay + 1);
        expect(await covers(a), isTrue);
        await lose(a);
        expect((await restore(paper)).container, isNotNull);
      });
    },
  );

  test('keys that cannot be read: it says nothing is ready and saves '
      'nothing out of turn', () async {
    final a = await founder(CommonKeyMode.epoch);
    await code(a);
    final b = await phone();
    await connect(a, b, person: 'nora');
    await sync(a).waitForCurrentSync();
    await store(a).saveIdentity(
      (await store(a).load())!.identity.copyWith(deviceName: 'Leo'),
    );
    final files = a.files.files;
    final name = files.keys.singleWhere((n) => n.contains('commonkeys'));
    final keys = files.remove(name)!;
    final before = await material(a);
    final asked = w.asked;
    expect((await fresh(a)).readiness, RecoveryReadiness.updatePending);
    expect(w.asked, asked);
    expect(jsonEncode(await material(a)), jsonEncode(before));
    files[name] = keys;
    expect((await fresh(a)).readiness, RecoveryReadiness.prepared);
  });

  testIn('a code made for another person is not ready', (mode) async {
    final a = await founder(mode);
    await code(a);
    await store(a).saveIdentity(
      (await store(a).load())!.identity.copyWith(deviceName: 'Leo'),
    );
    expect((await fresh(a)).readiness, RecoveryReadiness.prepared);
    final sid = (await store(a).readSyncV2())!.syncId;
    await journal(a)
        .finishMaintenance(sid, {...await material(a), 'personId': 'other'});
    expect((await fresh(a)).readiness, RecoveryReadiness.updatePending);
  });

  testIn('changing or removing the code goes on with a copy half done', (
    mode,
  ) async {
    final a = await founder(mode);
    final old = await code(a);
    Future<void> half() async {
      final sid = (await store(a).readSyncV2())!.syncId;
      await journal(a).finishMaintenance(sid, {
        ...{...await material(a)}..remove('saved'),
        'uploadedAt': 0,
      });
      w.noCopies = true;
      await store(a).saveIdentity(
        (await store(
          a,
        ).load())!.identity.copyWith(deviceName: 'Leo ${w.asked}'),
      );
      await sync(a).syncNow();
      expect(await journal(a).readMaintenance(sid), isNotNull);
      w.noCopies = false;
      expect((await fresh(a)).readiness, RecoveryReadiness.prepared);
    }

    await half();
    final paper = await app(a).rotateCode();
    await app(a).confirmCreatedCode(paper);
    await sync(a).waitForCurrentSync();
    await half();
    final whole = await contents(a);
    await app(a).retireCode();
    expect(status(a).readiness, RecoveryReadiness.absent);
    for (final gone in [old, paper]) {
      expect(status(await restore(gone)).cause, 'not_found');
    }
    expect(await contents(a), whole);
  });

  testIn('the removed phone gets nothing with what it knew', (mode) async {
    final a = await founder(mode);
    await code(a);
    final b = await phone();
    await connect(a, b, person: 'nora');
    final paperB = await code(b);
    final identity = (await store(b).readSyncV2())!;
    final keys = (await b.container.read(deviceKeysStoreProvider).read())!;
    final auth = V2Auth(
      syncId: identity.syncId,
      deviceId: identity.deviceId,
      credential: keys.serviceCredential,
    );
    final known = jsonEncode(await store(b).readCommonKeys());
    await lose(b);
    await sync(a).removeDevice(identity.deviceId);
    await gift(a, 'after', surprise: true);
    await sync(a).syncNow();
    final copies = await w.send(
      RecoveryRequest(
        'GET',
        '/v2/lists/${identity.syncId}/recoveries',
        headers: {'Authorization': auth.bearer},
      ),
    );
    expect((copies.status, copies.error), (403, 'revoked'));
    await expectLater(w.client.getList(auth), throwsA(anything));
    final n = await restore(paperB);
    expect(status(n).cause, 'not_found');
    expect(await store(n).load(), isNull);
    if (mode == CommonKeyMode.epoch) {
      final header = peekCommonEnvelopeV4(
        w.worker.commonOf(identity.syncId),
        expectedMode: mode,
      );
      expect(known, isNot(contains(header.epoch!.kid)));
    }
  });
}

final _missing = FutureProvider.autoDispose<Duration?>(
  (ref) async => (await recoveryMaintenanceWithinLock(ref))?.missingKeysRetry(),
);
