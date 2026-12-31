// What a phone keeps when it stops syncing on its own (ADR 0004, «Salir de la
// familia y quitar un móvil»): a new RG 4 family, Leo with secret gifts and no
// phone, and Nora joined by link.
@Timeout(Duration(minutes: 2))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/platform/document_exchange.dart';
import 'package:regalos/core/sync/common_envelope_v4.dart';
import 'package:regalos/core/sync/device_keys.dart';
import 'package:regalos/core/sync/device_registry.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/person_view.dart';
import 'package:regalos/core/sync/wish.dart';
import 'package:regalos/core/sync/wish_boundary.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/person_view_provider.dart';
import 'package:regalos/features/family/application/protection_providers.dart';
import 'package:regalos/features/family/application/self_recipient_provider.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/data/generation_storage.dart'
    show confirmedEraseFile, generationDirectoryKey;
import 'package:regalos/features/family/data/generation_store.dart';
import 'package:regalos/features/family/data/recovery_store.dart';
import 'package:regalos/features/lock/application/lock_controller.dart';
import 'package:regalos/features/settings/application/erase_all.dart';
import 'package:regalos/features/sharing/application/share_service.dart';
import 'package:regalos/features/sync/application/app_sync_v2_local.dart';
import 'package:regalos/features/sync/application/family_devices.dart'
    show localView;
import 'package:regalos/features/sync/application/family_device_rows.dart';
import 'package:regalos/features/sync/application/pairing_v2_controller.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/application/v2_health_provider.dart';
import 'package:regalos/features/sync/data/sync_config.dart';
import 'package:regalos/features/sync/data/sync_transport_v2.dart';
import 'package:regalos/features/sync/data/sync_transport.dart';
import 'package:regalos/features/sync/data/sync_transport_common.dart';
import 'package:regalos/features/sync/domain/sync_status.dart';
import 'package:regalos/features/sync/invites/invite_link.dart';

import '../helpers/fake_document_exchange.dart';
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
  Future<void> Function(String method, Uri uri)? beforeRequest;
  final requests = <String>[];
  Future<SyncResponse> send(
    String method,
    Uri uri, {
    Object? body,
    Map<String, String> headers = const {},
  }) async {
    requests.add('$method ${uri.path}');
    final before = beforeRequest;
    if (before != null) await before(method, uri);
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
    beforeRequest = null;
    requests.clear();
    v1 = FakeSyncServer();
    worker = FakeWorkerV2();
  });

  Future<FakePhone> phone({
    MemorySecretStore? secrets,
    SyncTiming timing = kFastTiming,
  }) async {
    final p = FakePhone(
      prefs: await mockPrefs(),
      secrets: secrets,
      syncHost: null,
      extraOverrides: [
        documentExchangeProvider.overrideWithValue(FakeDocumentExchange()),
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
        syncTimingProvider.overrideWithValue(timing),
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
  Future<(FakePhone, FakePhone)> pair({
    MemorySecretStore? guest,
    SyncTiming guestTiming = kFastTiming,
  }) async {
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
    final b = await phone(secrets: guest, timing: guestTiming);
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

  Future<void> oldLocalReset(FakePhone p) async {
    await sync(p).suspendForRecovery();
    await p.container.read(generationStoreProvider).startLocalGeneration();
    await reopen(p);
  }

  test('a departed phone only appears in incomplete departures', () async {
    final (a, b) = await pair();
    final id = (await store(b).readSyncV2())!.deviceId;
    sync(a).setV2Pairing(true);
    await sync(b).stopSyncing();
    await sync(a).syncNow();
    final health = await a.container.read(v2HealthProvider.future);
    expect(health.departedDevices, contains(id));
    final rows = (await a.container.read(familyDeviceRowsProvider.future))!;
    expect(rows.map((row) => row.deviceId), isNot(contains(id)));
  });

  test('repeating a removal in progress does not report a failure', () async {
    final (a, b) = await pair();
    final id = (await store(b).readSyncV2())!.deviceId;
    final old = await syncIdOf(a);
    sync(a).setV2Pairing(true);
    final reached = Completer<void>();
    final resume = Completer<void>();
    afterRequest = (method, uri) {
      if (method == 'POST' && uri.path.endsWith('/revoke')) {
        reached.complete();
        afterRequest = null;
        beforeRequest = (method, uri) async {
          if (method == 'GET' && uri.path.endsWith('/$old')) {
            beforeRequest = null;
            await resume.future;
          }
        };
      }
    };
    final first = sync(a).removeDevice(id);
    await reached.future.timeout(const Duration(seconds: 10));
    final second = sync(a).removeDevice(id);
    resume.complete();
    await Future.wait([first, second]);
  });

  test('a removed phone keeps its person label after reopening', () async {
    final (a, b) = await pair();
    await remove(a, b);
    await sync(b).syncNow();
    await reopen(b);
    expect(await seen(b), isEmpty);
    await b.container.read(syncProjectionRevokedProvider.future);
    await b.container.read(personViewProvider.future);
    await b.container.read(selfPersonSelectionProvider.future);
    expect(b.container.read(selfRecipientIdProvider), 'nora');
  });

  test('two removals in progress both complete', () async {
    final (a, b) = await pair();
    final c = await phone();
    await connect(a, c, person: 'leo');
    final sid = await syncIdOf(a);
    final bId = (await store(b).readSyncV2())!.deviceId;
    final cId = (await store(c).readSyncV2())!.deviceId;
    sync(a).setV2Pairing(true);
    final reached = Completer<void>();
    final resume = Completer<void>();
    beforeRequest = (method, uri) async {
      if (method != 'POST' || !uri.path.endsWith('/revoke')) return;
      beforeRequest = null;
      reached.complete();
      await resume.future;
    };
    final first = sync(a).removeDevice(bId);
    await reached.future.timeout(const Duration(seconds: 10));
    final second = sync(a).removeDevice(cId);
    resume.complete();
    await Future.wait([first, second]);
    expect(worker.devicesOf(sid)[bId], isTrue);
    expect(worker.devicesOf(sid)[cId], isTrue);
  });

  test(
    'an old local reset can choose a person and use ordinary gifts',
    () async {
      final (a, b) = await pair();
      await family(a).upsertRecipient(
        const Recipient(
          id: 'ordinary-person',
          name: 'Leo',
          colorIndex: 3,
          archived: false,
        ),
      );
      await add(a, 'ordinary', 'ordinary-person', false);
      await add(a, 'deleted', 'ordinary-person', false);
      await family(a).deleteGift('deleted');
      await sync(a).syncNow();
      await sync(b).syncNow();
      expect(await seen(b), {...noraSees, 'ordinary'});
      final sourceId = await syncIdOf(b);
      await oldLocalReset(b);
      final source = await b.container
          .read(generationStoreProvider)
          .open(sourceId);
      expect(await source.family.departureConfirmed(sourceId), isFalse);
      final saved = (await store(b).load())!;
      expect(saved.identity.inheritedSharedList, isTrue);
      expect(saved.identity.formerSelf, {'nora'});
      expect(
        saved.doc.record(Collections.surprises, 'aritz-by-nora'),
        isNotNull,
      );
      expect(
        saved.doc.record(Collections.surprises, 'nora-by-aritz'),
        isNotNull,
      );
      expect(saved.doc.recordsIn(Collections.wishPlans), isNotEmpty);
      expect(await seen(b), isEmpty);
      expect(await family(b).readSelfPersonSelection(), (
        canChoose: true,
        fixed: false,
      ));
      expect(
        await family(b).answerWhoAreYou('aritz'),
        ChangeSelfPersonResult.accepted,
      );
      expect(await seen(b), {'ordinary'});
      expect(
        (await family(b).currentPersonView())!.hasApprovedIdentity,
        isFalse,
      );
      await add(b, 'local', 'ordinary-person', false);
      expect(await seen(b), {'ordinary', 'local'});
      expect(
        (await store(
          b,
        ).load())!.doc.record(Collections.gifts, 'deleted')!.isDeleted,
        isTrue,
      );
      await reopen(b);
      expect(await seen(b), {'ordinary', 'local'});
      await b.container.read(personViewProvider.future);
      await eventually(
        () => b.container.read(giftsReadStateProvider) == GiftsReadState.ready,
      );
      // A recovery code of its own does not close the only copy.
      await store(b).configureRecovery();
      await reopen(b);
      expect(await seen(b), {'ordinary', 'local'});
      expect((await family(b).readSelfPersonSelection()).fixed, isTrue);
      expect(
        (await family(b).currentPersonView())!.hasApprovedIdentity,
        isFalse,
      );

      final bytes = await b.container
          .read(shareServiceProvider)
          .buildEnvelope();
      final opened = await open(
        bytes,
        key: family(b).familyKey!,
        expectedListId: saved.identity.listId,
        acceptFileVersion: true,
      );
      final exported = FamilyDoc.fromJson(opened.doc);
      expect(exported.recordsIn(Collections.surprises), isEmpty);
      expect(exported.recordsIn(Collections.wishPlans), isEmpty);
      expect(exported.record(Collections.gifts, 'local')?['title'], 'local');
      expect(exported.record(Collections.gifts, 'deleted')?.isDeleted, isTrue);
      await connect(b, await phone(), person: 'leo');
      expect(await seen(b), isNot(contains('nora-by-aritz')));
    },
  );

  test('a phone alone that once was of somebody else keeps its secrets with a '
      'recovery code', () async {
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
    await add(a, 'secret', 'leo', true);
    final identity = (await store(a).load())!.identity;
    expect(identity.inheritedSharedList, isFalse);
    // The history an earlier version keeps after a change of person.
    await store(a).saveIdentity(identity.withFormerSelf({'nora'}));
    await store(a).configureRecovery();
    await reopen(a);
    expect((await family(a).currentPersonView())!.hasApprovedIdentity, isTrue);
    expect(await seen(a), {'secret'});
  });

  for (final timeout in [false, true]) {
    test(
      'erase reports an unconfirmed web after ${timeout ? 'timeout' : 'blocked handoff'}',
      () async {
        final (a, b) = await pair(
          guestTiming: timeout
              ? const SyncTiming(
                  debounce: Duration(hours: 1),
                  eraseRemoteTimeout: Duration(seconds: 1),
                  invitePoll: Duration(milliseconds: 30),
                  inviteHostPoll: Duration(milliseconds: 30),
                )
              : kFastTiming,
        );
        await sync(a).suspendForRecovery();
        await sync(b).suspendForRecovery();
        final local = (await b.container.read(_local.future))!;
        final sid = local.identity.syncId;
        final mobileId = local.identity.deviceId;
        final registry = await local.registry();
        final owner = registry.recordByDigest(
          (await localView(local)).self.recordDigest,
        )!;
        final webKeys = await DeviceKeys.generate();
        final web = await DeviceRecord.create(
          keys: webKeys,
          listId: local.identity.listId,
          deviceId: 'nora-web',
          personId: 'nora',
          kind: DeviceKind.web,
        );
        await local.saveRegistry(
          await registry.withDeclarations(
            records: [web],
            vouches: [
              await Vouch.create(keys: local.keys, voucher: owner, record: web),
            ],
          ),
        );
        worker.addCredentialForTesting(
          sid,
          web.deviceId,
          webKeys.serviceCredential,
          approvedBy: mobileId,
          role: 'web',
        );
        expect(await local.commonKeyMode(), CommonKeyMode.simple);
        final old = await local.common();
        final stamp = HlcClock(node: web.deviceId, last: old.maxStamp);
        final edited = old
            .set(stamp, Collections.recipients, 'leo', {'colorIndex': 6})
            .delete(stamp, Collections.surprises, 'leo-by-aritz');
        final webCommon = await sealCommonEnvelopeV4Simple(
          doc: edited,
          syncId: sid,
          writer: web.deviceId,
          revision: worker.versionOf(sid)! + 1,
          familyKey: local.familyKey,
          purpose: FamilyDocPurpose.sync,
        );
        worker.setCommonForTesting(sid, webCommon, minCommonFormat: 4);
        final snapshotRequested = Completer<void>();
        final release = Completer<void>();
        if (timeout) {
          beforeRequest = (method, uri) async {
            if (method == 'GET' && uri.path == '/v2/lists/$sid') {
              if (!snapshotRequested.isCompleted) snapshotRequested.complete();
              await release.future;
            }
          };
          addTearDown(() {
            if (!release.isCompleted) release.complete();
          });
        }

        final erasing = b.container.read(eraseAllProvider).erase();
        if (timeout) {
          await snapshotRequested.future.timeout(const Duration(seconds: 5));
          // If the app closed right now, reopening would mention the web.
          final marker = await b.container
              .read(installationEraseProvider)
              .files
              .read(confirmedEraseFile);
          expect(utf8.decode(marker!), contains('"left":"web"'));
        }
        final result = await erasing;
        release.complete();
        expect(result, EraseAllResult.webUnconfirmed);
        expect((await family(b).future).hasFamily, isFalse);
        expect(worker.devicesOf(sid)[mobileId], isFalse);
        expect(worker.devicesOf(sid)[web.deviceId], isFalse);
        expect(worker.commonOf(sid), webCommon);
      },
    );
  }

  test(
    'an archived departure receipt restores the verified person and PIN',
    () async {
      final (_, b) = await pair();
      await b.container.read(lockControllerProvider.notifier).setPin('1234');
      final sourceId = await syncIdOf(b);
      await sync(b).suspendForRecovery();
      final generations = b.container.read(generationStoreProvider);
      await generations.startLocalGeneration();
      final local = (await store(b).load())!;
      final clock = HlcClock(
        node: local.identity.node,
        last: local.doc.maxStamp,
      );
      await store(
        b,
      ).saveDoc(local.doc.delete(clock, Collections.surprises, 'leo-by-aritz'));
      await (await generations.open(sourceId)).family
          .confirmDeparture(sourceId);
      await reopen(b);
      await expectStillOf(b, 'nora');
      expect(await seen(b), noraSees.difference({'leo-by-aritz'}));
      expect(
        (await store(
          b,
        ).load())!.doc.record(Collections.surprises, 'leo-by-aritz')?.isDeleted,
        isTrue,
      );
      final lock = await b.container.read(lockControllerProvider.future);
      expect(lock.pinSet, isTrue);
      expect(lock.locked, isTrue);
      await b.container.read(lockControllerProvider.notifier).unlock('1234');
      expect(b.container.read(lockControllerProvider).value!.locked, isFalse);
    },
  );

  test('a lost departure request cannot hide a later removal', () async {
    final (a, b) = await pair();
    beforeRequest = (method, uri) async {
      if (!uri.path.endsWith('/revoke')) return;
      beforeRequest = null;
      throw const SyncTransportException(SyncFailure.network, 'lost request');
    };
    await expectLater(
      sync(b).stopSyncing(),
      throwsA(isA<SyncTransportException>()),
    );
    await sync(b).suspendForRecovery();
    await remove(a, b);
    sync(b).finishRecoveryClaim();
    await sync(b).syncNow();
    expect(b.container.read(syncControllerProvider).phase, SyncPhase.removed);
    expect(await seen(b), isEmpty);
  });

  test(
    'a list that disappears during deletion leaves no departure receipt',
    () async {
      final (a, b) = await pair();
      final old = await syncIdOf(a);
      sync(a).setV2Pairing(true);
      await sync(b).stopSyncing();
      beforeRequest = (method, uri) async {
        if (method == 'DELETE' && uri.path.endsWith('/$old')) {
          beforeRequest = null;
          worker.expireListForTesting(old);
        }
      };
      await sync(a).stopSyncing();
      final generations = a.container.read(generationStoreProvider);
      final source = await generations.open(old);
      expect(await source.family.departureConfirmed(old), isFalse);
      expect(await seen(a), aritzSees);
    },
  );

  test('an own web cannot verify a name picked on an inherited list', () async {
    final (_, b) = await pair();
    await sync(b).suspendForRecovery();
    await b.container.read(generationStoreProvider).startLocalGeneration();
    await reopen(b);
    await family(b).answerWhoAreYou('leo');
    final local = (await b.container.read(_local.future))!;
    final registry = await local.registry();
    final own = registry.records.reduce((a, b) => a.seq > b.seq ? a : b);
    final web = await DeviceRecord.create(
      keys: await DeviceKeys.generate(),
      listId: own.listId,
      deviceId: 'leo-web',
      personId: 'leo',
      kind: DeviceKind.web,
    );
    await local.saveRegistry(
      await (await registry.withRecord(web)).withVouch(
        await Vouch.create(keys: local.keys, voucher: own, record: web),
      ),
    );
    expect(await seen(b), isEmpty);
    expect((await family(b).currentPersonView())!.hasApprovedIdentity, isFalse);
  });

  test('removing the recovery code cannot reopen a revoked person', () async {
    final (a, b) = await pair();
    await remove(a, b);
    await sync(b).syncNow();
    expect(b.container.read(syncControllerProvider).phase, SyncPhase.removed);
    final old = await syncIdOf(b);
    worker.expireListForTesting(old);
    await b.container
        .read(recoveryStoreProvider)
        .closeMaintenance(old, null, retired: true);
    expect(
      await b.container
          .read(v2FamilyLockProvider)
          .run(sync(b).finishRecoveryRemovalWithinLock),
      isTrue,
    );
    await expectClosed(b);
  });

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

  test('a phone that others removed stays closed after an old local reset '
      'even with a previously chosen name', () async {
    final (a, b) = await pair();
    await remove(a, b);
    await sync(b).syncNow();
    expect(await store(b).syncRevocationConfirmed(), isTrue);
    await sync(b).stopSyncing();
    await expectClosed(b);
    expect((await family(b).readSelfPersonSelection()).canChoose, isFalse);
    await expectLater(
      family(b).answerWhoAreYou('leo'),
      throwsA(isA<SelfPersonFixedException>()),
    );

    // Older builds let a name be picked in the new generation.
    final local = (await b.container.read(_local.future))!;
    await local.saveRegistry(
      (await changePerson(
        registry: await local.registry(),
        view: await localView(local),
        myKeys: local.keys,
        personId: 'leo',
      )).registry,
    );
    final saved = (await store(b).load())!;
    await store(b).saveIdentity(saved.identity.withSelfRecipient('leo'));
    await reopen(b);
    await expectClosed(b);
    expect((await family(b).currentPersonView())!.canWrite, isFalse);
    await acceptRg4PrivacyNotice(b);
    final host = b.container.read(pairingV2HostProvider.notifier);
    await host.start(guestPerson: 'aritz');
    expect(
      b.container.read(pairingV2HostProvider).phase,
      PairingV2HostPhase.failed,
    );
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

  test('an archived signed removal closes an old local reset', () async {
    final (a, b) = await pair();
    await sync(b).suspendForRecovery();
    final localA = (await a.container.read(_local.future))!;
    final localB = (await b.container.read(_local.future))!;
    final change = await revokeDevice(
      registry: await localA.registry(),
      view: await localView(localA),
      myKeys: localA.keys,
      deviceId: localB.identity.deviceId,
    );
    await localB.saveRegistry(change.registry);
    expect(await store(b).syncRevocationConfirmed(), isFalse);
    await oldLocalReset(b);
    expect(
      await b.container.read(syncProjectionRevokedProvider.future),
      isTrue,
    );
    expect((await family(b).readSelfPersonSelection()).canChoose, isFalse);
    await expectClosed(b);
  });

  /// The list disappears from the server, as when it expires.
  Future<void> expire(FakePhone p) async {
    final id = (await store(p).readSyncV2())!;
    worker.expireListForTesting(id.syncId);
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
    worker.tamper = (method, uri, response) => SyncResponse(401, const {
      'content-type': 'application/json',
    }, Uint8List.fromList(utf8.encode('{"error":"unauthorized"}')));
    await sync(b).syncNow();
    expect(b.container.read(syncControllerProvider).issue, SyncIssue.auth);
    expect(await seen(b), noraSees);
    worker.tamper = null;
    await sync(b).syncNow();
    expect(b.container.read(syncControllerProvider).phase, SyncPhase.synced);

    b.container.dispose();
    sync(a).setV2Pairing(true);
    await sync(a).removeDevice(
      worker
          .devicesOf(await syncIdOf(a))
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
    test('the final exit preserves local gifts with $doubt', () async {
      final (a, b) = await pair();
      final old = await syncIdOf(a);
      // Aritz writes last: a list signed by a phone that the service does not
      // name is refused, and the real service never forgets one.
      await add(a, 'last', 'leo', true);
      await sync(a).syncNow();
      await sync(a).suspendForRecovery();
      await sync(b).stopSyncing();
      if (doubt == 'a recovery code') {
        await store(a).configureRecovery();
      } else {
        worker.forgetRevokedForTesting(old);
      }
      expect(worker.hasList(old), isTrue);
      var deletions = 0;
      worker.tamper = (method, uri, reply) {
        if (method == 'DELETE' && uri.path.endsWith('/$old')) deletions++;
        return reply;
      };
      await sync(a).stopSyncing();
      expect(deletions, doubt == 'a recovery code' ? 1 : 0);
      expect(worker.hasList(old), isFalse);
      expect(await seen(a), {...aritzSees, 'last'});
    });
  }

  for (final (again, silent) in [
    ('round', false),
    ('stop', false),
    ('round', true),
    ('stop', true),
  ]) {
    test('an exit whose answer was lost ends as an exit, not as a removal '
        '($again${silent ? ', older Worker' : ''})', () async {
      final (_, b) = await pair();
      final old = await syncIdOf(b);
      worker.silentDepartures = silent;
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

  test(
    'a confirmed exit finishes after a cut before local preparation',
    () async {
      final (_, nora) = await pair();
      final local = (await nora.container.read(_local.future))!;
      final old = local.identity.syncId;
      await sync(nora).setEnabled(false);
      await store(nora).markDeparturePending(old);
      await worker.client().revoke(
        V2Auth(
          syncId: old,
          deviceId: local.identity.deviceId,
          credential: local.keys.serviceCredential,
        ),
        local.identity.deviceId,
      );
      await store(nora).confirmDeparture(old);

      await reopen(nora);
      await eventually(
        () async => await syncIdOf(nora) != old,
        reason: 'the confirmed exit is finished locally',
      );
      await reopen(nora);
      expect(await syncIdOf(nora), isNot(old));
      expect(await seen(nora), noraSees);
      await expectStillOf(nora, 'nora');
    },
  );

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
