// What a phone keeps when it stops syncing on its own (ADR 0004, «Salir de la
// familia y quitar un móvil»): a new RG 4 family, Leo with secret gifts and no
// phone, and Nora joined by link.
@Timeout(Duration(minutes: 2))
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/person_view.dart';
import 'package:regalos/core/sync/wish.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/data/generation_storage.dart'
    show generationDirectoryKey;
import 'package:regalos/features/family/data/generation_store.dart';
import 'package:regalos/features/sync/application/app_sync_v2_local.dart';
import 'package:regalos/features/sync/application/pairing_v2_controller.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/application/v2_health.dart';
import 'package:regalos/features/sync/data/sync_config.dart';
import 'package:regalos/features/sync/data/sync_transport_v2.dart';
import 'package:regalos/features/sync/data/sync_transport.dart';
import 'package:regalos/features/sync/data/sync_transport_common.dart';
import 'package:regalos/features/sync/domain/sync_status.dart';
import 'package:regalos/features/sync/invites/invite_link.dart';

import '../helpers/fake_sync_server.dart';
import '../helpers/fake_worker_v2.dart';
import '../helpers/host_person.dart';
import '../helpers/memory_stores.dart';
import '../helpers/pump_app.dart';
import '../helpers/unread_secret_store.dart';
import 'sync_harness.dart';

final _local = FutureProvider(AppSyncV2Local.load);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeSyncServer v1;
  late FakeWorkerV2 worker;

  /// Runs instead of the answer of the server, after it has done its work.
  void Function(String method, Uri uri)? afterRequest;
  final requests = <String>[];
  Future<SyncResponse> send(
    String method,
    Uri uri, {
    Object? body,
    Map<String, String> headers = const {},
  }) async {
    requests.add('$method ${uri.path}');
    final response = await worker.send(
      method,
      uri,
      body: body,
      headers: headers,
    );
    afterRequest?.call(method, uri);
    return response;
  }

  setUp(() {
    afterRequest = null;
    requests.clear();
    v1 = FakeSyncServer();
    worker = FakeWorkerV2();
  });

  Future<FakePhone> phone({MemorySecretStore? secrets}) async {
    final p = FakePhone(
      prefs: await mockPrefs(),
      secrets: secrets,
      syncHost: null,
      extraOverrides: [
        syncHostProvider.overrideWithValue(kTestHost),
        invitationOriginProvider.overrideWithValue(''),
        syncTransportProvider.overrideWithValue(v1.connect()),
        syncV2TransportProvider.overrideWithValue(
          SyncV2Client(
            base: Uri.parse('https://sync.test'),
            sendRequest: send,
            openSocket: worker.socket,
          ),
        ),
        syncTimingProvider.overrideWithValue(kFastTiming),
      ],
    );
    addTearDown(p.dispose);
    p.container.read(syncControllerProvider);
    await p.container.read(familyControllerProvider.future);
    return p;
  }

  FamilyController family(FakePhone p) =>
      p.container.read(familyControllerProvider.notifier);
  SyncController sync(FakePhone p) =>
      p.container.read(syncControllerProvider.notifier);
  FamilyStore store(FakePhone p) => p.container.read(familyStoreProvider);

  Future<void> connect(
    FakePhone a,
    FakePhone b, {
    required String person,
    bool replace = false,
  }) async {
    await acceptRg4PrivacyNotice(a);
    final host = a.container.read(pairingV2HostProvider.notifier);
    await host.start(guestPerson: person);
    final link = a.container.read(pairingV2HostProvider).link!;
    final guest = b.container.read(pairingV2GuestProvider.notifier);
    await guest.begin(inviteIdFromUri(link, kTestHost)!);
    if (replace) await guest.confirmReplace();
    await eventually(
      () =>
          a.container.read(pairingV2HostProvider).phase ==
              PairingV2HostPhase.compare &&
          b.container.read(pairingV2GuestProvider).phase ==
              PairingV2GuestPhase.compare,
      reason: 'both show the code',
    );
    await host.confirm();
    await host.confirmPerson();
    guest.confirmCode();
    await eventually(
      () =>
          b.container.read(pairingV2GuestProvider).phase ==
          PairingV2GuestPhase.done,
      reason: 'the guest is in',
    );
    host.dismiss();
    await acceptRg4PrivacyNotice(b);
  }

  Future<void> add(FakePhone p, String id, String person, bool secret) async {
    expect(
      await family(p).upsertGift(
        Gift(
          id: id,
          recipientId: person,
          title: id,
          status: GiftStatus.idea,
          rawStatus: 'idea',
          surprise: secret,
          year: 2026,
        ),
      ),
      isTrue,
    );
  }

  /// The gifts on screen, and `plan:` with each wish that somebody took.
  Future<Set<String>> seen(FakePhone p) async {
    final PersonView view = (await family(p).currentPersonView())!;
    return {
      for (final wish in view.plansByWish.keys) 'plan:$wish',
      for (final collection in [Collections.gifts, Collections.surprises])
        for (final record in view.doc.recordsIn(collection)) record.id,
    };
  }

  /// Aritz created the family; Nora joined. Both see every gift for Leo, and
  /// each one's own gifts stay hidden from them.
  Future<(FakePhone, FakePhone)> pair({MemorySecretStore? guest}) async {
    final a = await phone();
    await family(a).createFamily(deviceName: 'Aritz');
    for (final (id, name, color) in [
      ('aritz', 'Aritz', 0),
      ('nora', 'Nora', 1),
      ('leo', 'Leo', 2),
    ]) {
      await family(a).upsertRecipient(
        Recipient(id: id, name: name, colorIndex: color, archived: false),
      );
    }
    await family(a).setSelfRecipient('aritz');
    await acceptRg4PrivacyNotice(a);
    final b = await phone(secrets: guest);
    await connect(a, b, person: 'nora');
    await family(a).activateProtection('leo');
    await add(a, 'leo-by-aritz', 'leo', true);
    await add(a, 'nora-by-aritz', 'nora', true);
    await sync(a).syncNow();
    await sync(b).syncNow();
    await add(b, 'leo-by-nora', 'leo', true);
    await add(b, 'aritz-by-nora', 'aritz', true);
    // Each one wishes for something and the other one takes it.
    for (final (p, id) in [(a, 'aritz-wish'), (b, 'nora-wish')]) {
      final write = await family(p).createOwnWish(
        const VisibleWishPatch(title: 'Bicicleta', year: 2026),
        id: id,
      );
      expect(write.ok, isTrue, reason: '${write.error}');
      await sync(p).syncNow();
    }
    await sync(a).syncNow();
    expect((await family(a).claimWish('nora-wish')).ok, isTrue);
    expect((await family(b).claimWish('aritz-wish')).ok, isTrue);
    await sync(b).syncNow();
    await sync(a).syncNow();
    await sync(b).syncNow();
    return (a, b);
  }

  const aritzSees = {
    'leo-by-aritz',
    'leo-by-nora',
    'nora-by-aritz',
    'plan:nora-wish',
  };
  const noraSees = {
    'leo-by-aritz',
    'leo-by-nora',
    'aritz-by-nora',
    'plan:aritz-wish',
  };

  /// The person of the phone, fixed: nobody is asked «Who are you?» and
  /// nobody can pick another name.
  Future<void> expectStillOf(FakePhone p, String person) async {
    final identity = (await store(p).load())!.identity;
    expect(identity.selfRecipientId, person);
    expect(identity.inheritedSharedList, isFalse);
    expect(await family(p).readSelfPersonSelection(), (
      canChoose: false,
      fixed: true,
    ));
    await expectLater(
      family(p).answerWhoAreYou('leo'),
      throwsA(isA<SelfPersonFixedException>()),
    );
  }

  Future<void> expectClosed(FakePhone p) async {
    expect(await seen(p), isEmpty);
    expect((await store(p).load())!.identity.inheritedSharedList, isTrue);
  }

  Future<String> syncIdOf(FakePhone p) async =>
      (await store(p).readSyncV2())!.syncId;

  /// Aritz removes the phone of Nora and the list stays on the server, as with
  /// any third phone in the family.
  Future<void> remove(FakePhone a, FakePhone b) async {
    sync(a).setV2Pairing(true);
    await sync(a).removeDevice((await store(b).readSyncV2())!.deviceId);
    expect(worker.hasList(await syncIdOf(a)), isTrue);
  }

  Future<void> reopen(FakePhone p) async {
    p.restart();
    p.container.read(syncControllerProvider);
    await p.container.read(familyControllerProvider.future);
  }

  for (final (name, creator) in [('Nora joined', false), ('creator', true)]) {
    test('stop syncing ($name): it reads what it read, with the same person, '
        'and still hides its own', () async {
      final (a, b) = await pair();
      final p = creator ? a : b;
      final sees = creator ? aritzSees : noraSees;
      final person = creator ? 'aritz' : 'nora';
      expect(await seen(p), sees);
      final old = await syncIdOf(p);

      await sync(p).stopSyncing();

      expect(await syncIdOf(p), isNot(old));
      expect(
        p.container.read(syncControllerProvider).phase,
        SyncPhase.disabled,
      );
      expect(await seen(p), sees);
      await expectStillOf(p, person);
      await reopen(p);
      expect(await seen(p), sees);
      await expectStillOf(p, person);

      // Alone, it goes on adding and editing for Leo, in secret.
      await add(p, 'later', 'leo', true);
      expect(await seen(p), {...sees, 'later'});
      final doc = (await store(p).load())!.doc;
      expect(doc.record(Collections.surprises, 'later'), isNotNull);
      expect(doc.record(Collections.gifts, 'later'), isNull);
      // And never for its own person.
      expect(
        await family(p).upsertGiftResult(
          Gift(
            id: 'own',
            recipientId: person,
            title: 'own',
            status: GiftStatus.idea,
            rawStatus: 'idea',
            surprise: true,
            year: 2026,
          ),
        ),
        GiftWriteResult.giftUnavailable,
      );
    });
  }

  for (final departure in ['removes the other', 'the other leaves']) {
    test('the phone that stays ($departure) goes on reading, also with what '
        '1.0.17 left saved', () async {
      final (a, b) = await pair();
      final old = await syncIdOf(a);
      if (departure == 'removes the other') {
        await sync(a).removeDevice((await store(b).readSyncV2())!.deviceId);
      } else {
        await sync(b).stopSyncing();
        await sync(a).syncNow();
      }
      expect(await syncIdOf(a), isNot(old));
      // Exactly what 1.0.11-1.0.17 saved here: its own person, in the history
      // too. Opening the app with it is all that an update does.
      final identity = (await store(a).load())!.identity;
      expect(identity.toJson()..removeWhere((k, _) => k == 'node'), {
        'listId': identity.listId,
        'deviceName': 'Aritz',
        'peerName': null,
        'paired': false,
        'selfRecipientId': 'aritz',
        'formerSelf': ['aritz'],
      });
      expect(await seen(a), aritzSees);
      await reopen(a);
      expect(await seen(a), aritzSees);
      await expectStillOf(a, 'aritz');
      await add(a, 'later', 'leo', true);
      expect(await seen(a), {...aritzSees, 'later'});
    });
  }

  test('a phone that others removed is closed, and a name picked there opens '
      'nothing, not even after inviting and cancelling', () async {
    final (a, b) = await pair();
    await remove(a, b);
    // It finds out when it asks to stop.
    await sync(b).stopSyncing();
    await expectClosed(b);
    await family(b).answerWhoAreYou('leo');
    expect(await seen(b), isEmpty);
    await acceptRg4PrivacyNotice(b);
    final host = b.container.read(pairingV2HostProvider.notifier);
    await host.start(guestPerson: 'aritz');
    await host.cancel();
    await sync(b).dropV2InviteCopy(onlyMarked: true);
    await expectClosed(b);
  });

  test('a phone that knows it was removed is closed when it stops', () async {
    final (a, b) = await pair();
    await remove(a, b);
    await sync(b).syncNow();
    expect(b.container.read(syncControllerProvider).phase, SyncPhase.removed);
    await sync(b).stopSyncing();
    await expectClosed(b);
  });

  /// The list disappears from the server, as when it expires.
  Future<void> expire(FakePhone p) async {
    final id = (await store(p).readSyncV2())!;
    await worker.client().deleteList(
      V2Auth(
        syncId: id.syncId,
        deviceId: id.deviceId,
        credential: (await p.container.read(deviceKeysStoreProvider).read())!
            .serviceCredential,
      ),
      version: worker.versionOf(id.syncId)!,
    );
    expect(worker.hasList(id.syncId), isFalse);
  }

  for (final how in ['round', 'reopening', 'stop']) {
    test('a list that is gone ($how): each phone keeps its person and what it '
        'read', () async {
      final (a, b) = await pair();
      final old = await syncIdOf(a);
      await expire(a);
      for (final (p, person, sees) in [
        (a, 'aritz', aritzSees),
        (b, 'nora', noraSees),
      ]) {
        if (how == 'reopening') await reopen(p);
        if (how == 'stop') {
          await sync(p).stopSyncing();
        } else {
          await sync(p).syncNow();
        }
        await eventually(
          () async => await syncIdOf(p) != old,
          reason: 'a list of its own',
        );
        await sync(p).waitForCurrentSync();
        expect(await store(p).remoteSyncEnabled(), isFalse);
        expect(worker.hasList(await syncIdOf(p)), isFalse);
        expect(await seen(p), sees);
        await expectStillOf(p, person);
        await reopen(p);
        expect(await seen(p), sees);
      }
    });
  }

  for (final how in ['round', 'reopening', 'stop']) {
    test('a phone that knew it was removed stays closed when the list is gone '
        '($how)', () async {
      final (a, b) = await pair();
      await remove(a, b);
      await sync(b).syncNow();
      // The server may say only «not accepted» for a while.
      await store(b).load();
      final local = await b.container.read(_local.future);
      final state = await local!.readState();
      await local.saveState(
        state.copyWith(
          health: V2Health.fromJson({
            ...?state.health?.toJson(),
            'revoked': true,
            'revocationConfirmed': true,
          }),
        ),
      );
      await expire(a);
      if (how == 'reopening') await reopen(b);
      if (how == 'stop') {
        await sync(b).stopSyncing();
        expect((await store(b).load())!.identity.inheritedSharedList, isTrue);
      } else {
        await sync(b).syncNow();
        expect(
          b.container.read(syncControllerProvider).phase,
          SyncPhase.removed,
        );
      }
      expect(await seen(b), isEmpty);
    });
  }

  test('removed while the app was closed: it knows as soon as it opens, and '
      'a refusal that does not say so removes nobody', () async {
    final (a, b) = await pair();
    b.container.dispose();
    b.restart();
    b.container.read(syncControllerProvider);
    await b.container.read(familyControllerProvider.future);
    // Any 401 at all, also to the question of whether it was revoked.
    worker.tamper = (method, uri, response) => SyncResponse(
      401,
      const {'content-type': 'application/json'},
      Uint8List.fromList(utf8.encode('{"error":"unauthorized"}')),
    );
    await sync(b).syncNow();
    expect(b.container.read(syncControllerProvider).issue, SyncIssue.auth);
    expect(await seen(b), noraSees);
    worker.tamper = null;
    await sync(b).syncNow();
    expect(b.container.read(syncControllerProvider).phase, SyncPhase.synced);

    b.container.dispose();
    sync(a).setV2Pairing(true);
    await sync(a).removeDevice(
      worker.devicesOf(await syncIdOf(a)).keys.singleWhere(
        (id) =>
            id !=
            a.container.read(familyControllerProvider).value!.identity!.node,
      ),
    );
    b.restart();
    b.container.read(syncControllerProvider);
    await b.container.read(familyControllerProvider.future);
    await sync(b).syncNow();
    expect(b.container.read(syncControllerProvider).phase, SyncPhase.removed);
    expect(await seen(b), isEmpty);
  });

  test('accepted risk (ADR 0011): removed while offline and the list gone '
      'before it came back, it keeps the old picture and never its own '
      'gifts nor anything new', () async {
    final (a, b) = await pair();
    b.container.dispose();
    final old = await syncIdOf(a);
    await sync(a).removeDevice(
      worker
          .devicesOf(old)
          .keys
          .singleWhere(
            (id) =>
                id !=
                a.container
                    .read(familyControllerProvider)
                    .value!
                    .identity!
                    .node,
          ),
    );
    expect(worker.hasList(old), isFalse);
    await add(a, 'new-leo', 'leo', true);
    await add(a, 'new-nora', 'nora', true);
    b.restart();
    b.container.read(syncControllerProvider);
    await b.container.read(familyControllerProvider.future);
    await sync(b).syncNow();
    await sync(b).waitForCurrentSync();
    expect(await syncIdOf(b), isNot(old));
    expect(await seen(b), noraSees);
    await expectStillOf(b, 'nora');
  });

  test('both stop: the copy is deleted with the last changes kept, and joining '
      'again neither repeats nor opens anything', () async {
    final (a, b) = await pair();
    final old = await syncIdOf(a);
    await add(b, 'last', 'leo', true);
    await sync(b).syncNow();
    await sync(b).stopSyncing();
    expect(worker.hasList(old), isTrue);
    await sync(a).stopSyncing();
    expect(worker.hasList(old), isFalse);
    expect(await seen(a), {...aritzSees, 'last'});
    expect(await seen(b), {...noraSees, 'last'});

    await family(a).deleteGift('leo-by-nora');
    await add(b, 'only-here', 'leo', true);
    await connect(a, b, person: 'nora', replace: true);
    await sync(a).syncNow();
    await sync(b).syncNow();
    expect(await seen(a), {...aritzSees, 'last'}..remove('leo-by-nora'));
    expect(await seen(b), {...noraSees, 'last'}..remove('leo-by-nora'));
    for (final p in [a, b]) {
      final doc = (await store(p).load())!.doc;
      expect(
        doc.recordsIn(Collections.gifts).where((r) => !r.isDeleted),
        isEmpty,
        reason: 'nothing protected in the open part of the list',
      );
    }
  });

  test('joining again after leaving does not bring back what the others '
      'deleted meanwhile', () async {
    final (a, b) = await pair();
    await sync(b).stopSyncing();
    await family(a).deleteGift('leo-by-nora');
    await connect(a, b, person: 'nora', replace: true);
    await sync(b).syncNow();
    await sync(a).syncNow();
    expect(await seen(a), {...aritzSees}..remove('leo-by-nora'));
    expect(await seen(b), {...noraSees}..remove('leo-by-nora'));
  });

  for (final doubt in ['a recovery code', 'a phone the server does not name']) {
    test('the copy is not deleted with $doubt', () async {
      final (a, b) = await pair();
      final old = await syncIdOf(a);
      await sync(b).stopSyncing();
      if (doubt == 'a recovery code') {
        await store(a).configureRecovery();
      } else {
        worker.forgetRevokedForTesting(old);
      }
      await sync(a).stopSyncing();
      expect(worker.hasList(old), isTrue);
      expect(await seen(a), aritzSees);
    });
  }

  for (final again in ['round', 'stop']) {
    test('an exit whose answer was lost ends as an exit, not as a removal '
        '($again)', () async {
      final (_, b) = await pair();
      final old = await syncIdOf(b);
      afterRequest = (method, uri) {
        if (!uri.path.endsWith('/revoke')) return;
        afterRequest = null;
        throw const SyncTransportException(SyncFailure.network, 'lost');
      };
      await expectLater(
        sync(b).stopSyncing(),
        throwsA(isA<SyncTransportException>()),
      );
      expect(await syncIdOf(b), old);
      if (again == 'round') {
        await sync(b).syncNow();
      } else {
        await sync(b).stopSyncing();
      }
      await eventually(
        () async =>
            await syncIdOf(b) != old &&
            b.container.read(syncControllerProvider).phase ==
                SyncPhase.disabled,
        reason: 'the exit is finished',
      );
      await sync(b).waitForCurrentSync();
      expect(
        b.container.read(syncControllerProvider).phase,
        SyncPhase.disabled,
      );
      expect(await seen(b), noraSees);
      await expectStillOf(b, 'nora');
    });
  }

  test(
    'an exit that never reached the server does not cover a later removal',
    () async {
      final (a, b) = await pair();
      worker.offline = true;
      await expectLater(
        sync(b).stopSyncing(),
        throwsA(isA<SyncTransportException>()),
      );
      worker.offline = false;
      await sync(b).syncNow();
      expect(await store(b).departurePending(await syncIdOf(b)), isFalse);
      await remove(a, b);
      await sync(b).stopSyncing();
      await expectClosed(b);
    },
  );

  test('the app killed while it leaves: opening it again finishes with the '
      'same person and everything', () async {
    final secrets = _CutSecrets();
    final (_, b) = await pair(guest: secrets);
    final old = await syncIdOf(b);
    // The new generation is ready and the app dies before switching to it.
    secrets.cut = true;
    await expectLater(sync(b).stopSyncing(), throwsA(isA<StateError>()));
    expect(secrets.cut, isFalse);
    b.restart();
    await b.container.read(generationStoreProvider).recover();
    await b.container.read(familyControllerProvider.future);
    expect(await syncIdOf(b), isNot(old));
    expect(await seen(b), noraSees);
    expect((await store(b).load())!.identity.formerSelf, {'nora'});
    await expectStillOf(b, 'nora');
  });

  test('a silent key store stops the exit before the server hears of it, and '
      'nothing is lost', () async {
    final secrets = UnreadSecretStore();
    final (_, b) = await pair(guest: secrets);
    final old = await syncIdOf(b);
    for (final key in ['family.commonFormatFloor', 'family.syncV2State']) {
      final name = secrets.values.keys.singleWhere(
        (k) => k.endsWith(key) && secrets.values[k] != null,
      );
      requests.clear();
      secrets.unread[name] = kAlways;
      await expectLater(
        sync(b).stopSyncing(),
        throwsA(isA<SyncTransportException>()),
      );
      secrets.unread.clear();
      expect(requests.where((r) => r.endsWith('/revoke')), isEmpty);
    }
    expect(await syncIdOf(b), old);
    await reopen(b);
    expect(await seen(b), noraSees);
  });

  test('a key store that goes silent after the server accepted the exit: it is '
      'finished later with everything', () async {
    final secrets = UnreadSecretStore();
    final (_, b) = await pair(guest: secrets);
    final old = await syncIdOf(b);
    afterRequest = (method, uri) {
      if (uri.path.endsWith('/revoke')) secrets.silent = true;
    };
    await expectLater(
      sync(b).stopSyncing(),
      throwsA(isA<SyncTransportException>()),
    );
    afterRequest = null;
    secrets.silent = false;
    expect(await syncIdOf(b), old);
    await reopen(b);
    await sync(b).syncNow();
    await eventually(
      () async => await syncIdOf(b) != old,
      reason: 'the exit is finished',
    );
    expect(await seen(b), noraSees);
    await expectStillOf(b, 'nora');
  });
}

/// Fails the write that activates another generation, once.
class _CutSecrets extends MemorySecretStore {
  bool cut = false;
  String? _active;

  @override
  Future<void> write(String key, String value) async {
    if (key == generationDirectoryKey) {
      final active = (jsonDecode(value) as Map)['active'] as String?;
      if (cut && _active != null && active != _active) {
        cut = false;
        throw StateError('cut');
      }
      _active = active;
    }
    await super.write(key, value);
  }
}
