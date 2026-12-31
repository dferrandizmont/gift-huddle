import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/phone_state.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/self_person_gate.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/data/recovery_store.dart';
import 'package:regalos/features/groups/application/phone_groups.dart';
import 'package:regalos/features/sync/application/app_sync_v2_local.dart';
import 'package:regalos/features/sync/application/pairing_v2_controller.dart'
    show ensureV2FamilyWithinLock;
import 'package:regalos/features/sync/application/pairing_v2_flow.dart';
import 'package:regalos/features/sync/application/recovery_providers.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/data/http_sync_clock.dart';
import 'package:regalos/features/sync/data/recovery_transport.dart';
import 'package:regalos/features/sync/data/sync_config.dart';
import 'package:regalos/features/sync/data/sync_endpoint.dart';
import 'package:regalos/features/sync/data/sync_transport.dart';
import 'package:regalos/features/sync/data/sync_transport_common.dart'
    show BaseSyncTransport, SyncResponse;
import 'package:regalos/features/sync/data/sync_transport_v2.dart';
import 'package:regalos/features/web_device/application/web_pairing_guest.dart';

import '../sync/sync_harness.dart' show eventually, kFastTiming, kTestHost;
import 'fake_sync_server.dart';
import 'fake_worker_v2.dart';
import 'phone_harness.dart';

/// One request as the server saw it.
typedef SeenRequest = ({String method, String path, String? credential});

/// The first upload of a list, that creates it.
bool isFirstUpload(String method, String path, Map<String, String> headers) =>
    method == 'PUT' && headers['If-Match'] == '"0"';

/// The upload of a recovery copy.
bool isRecoveryUpload(
  String method,
  String path,
  Map<String, String> headers,
) => method == 'PUT' && path.contains('/recoveries/');

/// The server of every group, that writes down who asks for what. Its answers
/// wait while [hold] is not null: all of them, or only the ones that [holds]
/// says.
class GroupsWorker extends FakeWorkerV2 {
  GroupsWorker({this.timing = kFastTiming, this.v1});

  final SyncTiming timing;

  /// What answers to v1, or a server that still has it.
  final SyncTransport? v1;
  final List<SeenRequest> requests = [];
  Completer<void>? hold;
  bool Function(String method, String path, Map<String, String> headers)? holds;
  int waiting = 0;

  /// What waits is the request, that the server has not seen yet.
  bool holdRequests = false;

  /// Lists (`syncId`) that cannot be reached.
  final Set<String> unreachable = {};

  /// The next request to a path that ends so is answered with a 429.
  (String end, int seconds)? limitNext;
  String? limitMethod;
  HttpSyncClock? serverClock;
  String? failNextGet;
  SyncResponse? Function(String method, Uri uri)? replaceResponse;

  /// The network answers again, also to what was waiting.
  void release() {
    final held = hold;
    hold = null;
    if (held != null && !held.isCompleted) held.complete();
  }

  Future<void> _held(
    String method,
    String path,
    Map<String, String> headers,
  ) async {
    final held = hold;
    if (held == null || !(holds?.call(method, path, headers) ?? true)) return;
    waiting++;
    await held.future;
  }

  Future<RecoveryResponse> _recovery(RecoveryRequest request) async {
    if (offline) {
      throw const SyncTransportException(SyncFailure.network, 'offline');
    }
    Future<void> held() => _held(request.method, request.path, request.headers);
    if (holdRequests) await held();
    final response = await sendRecovery(request);
    if (!holdRequests) await held();
    return response;
  }

  Future<RecoveryResponse> sendRecovery(RecoveryRequest request) =>
      recoveries.send(request);

  SyncV2Client get recorded => SyncV2Client(
    base: Uri.parse('https://sync.test'),
    sendRequest: (method, uri, {body, headers = const {}}) async {
      requests.add((
        method: method,
        path: uri.path,
        credential: headers['Authorization'] ?? headers['authorization'],
      ));
      if (holdRequests) await _held(method, uri.path, headers);
      if (replaceResponse?.call(method, uri) case final response?) {
        return response;
      }
      if (unreachable.any(uri.path.contains)) {
        throw const SyncTransportException(SyncFailure.network, 'unreachable');
      }
      if (failNextGet case final path?
          when method == 'GET' && uri.path == path) {
        failNextGet = null;
        throw const SyncTransportException(SyncFailure.network, 'offline');
      }
      if (limitNext case (final end, final wait)
          when uri.path.endsWith(end) &&
              (limitMethod == null || limitMethod == method)) {
        limitNext = null;
        // Answered here: `rateLimitNext` is read after a delay, so another
        // request in flight could take the 429 instead of this one.
        return SyncResponse(429, {
          'retry-after': '$wait',
        }, utf8.encode('{"error":"rate_limited"}'));
      }
      final response = await send(method, uri, body: body, headers: headers);
      if (!holdRequests) await _held(method, uri.path, headers);
      return response;
    },
    openSocket: socket,
    serverClock: serverClock,
  );

  List<Override> get overrides => [
    syncHostProvider.overrideWithValue(kTestHost),
    syncTransportProvider.overrideWithValue(v1 ?? FakeSyncServer().connect()),
    syncV2TransportProvider.overrideWithValue(recorded),
    recoveryTransportProvider.overrideWithValue(_RecoveryDoor(_recovery)),
    syncTimingProvider.overrideWithValue(timing),
  ];
}

/// The real server has no v1: its edge answers `/v1/*` with a page of its own.
class EdgeWithoutV1 extends BaseSyncTransport {
  EdgeWithoutV1() : super(SyncEndpoint.parse('https://sync.test')!);

  final List<String> requests = [];

  @override
  Future<SyncResponse> send(
    String method,
    Uri uri, {
    SyncCredentials? auth,
    Object? body,
    Map<String, String> headers = const {},
  }) async {
    requests.add('$method ${uri.path}');
    return SyncResponse(403, const {
      'content-type': 'text/html; charset=UTF-8',
    }, utf8.encode('<!DOCTYPE html><html>Sorry, you have been blocked</html>'));
  }

  @override
  Stream<SyncEvent> watch(SyncCredentials auth) => const Stream.empty();

  @override
  void close() {}
}

class _RecoveryDoor implements RecoveryTransport {
  _RecoveryDoor(this._send);

  final Future<RecoveryResponse> Function(RecoveryRequest request) _send;

  @override
  Future<RecoveryResponse> send(RecoveryRequest request) => _send(request);
}

extension GroupsOnPhone on PhoneHarness {
  GroupActions get actions => phone.groups;
  PhoneGroups get told => installation.read(phoneGroupsProvider)!;
  String get openId => told.openId!;
  FamilyController get controller =>
      family.read(familyControllerProvider.notifier);
  FamilyState get opened => family.read(familyControllerProvider).value!;
  Set<String> get people => {
    for (final p in opened.fullView.recipients)
      if (!p.archived) p.name,
  };

  /// The queue is empty and nothing is open behind.
  Future<void> quiet() async {
    for (var i = 0; i < 4; i++) {
      await phone.published;
      await actions.closeOthers();
    }
  }

  Future<void> addPerson(String name, {String? id}) =>
      controller.upsertRecipient(
        Recipient(id: id ?? name, name: name, colorIndex: 0, archived: false),
      );

  /// A phone with «Casa», open, with Aritz in it.
  Future<void> firstGroup() async {
    await start();
    expect(state.stage, PhoneStage.open);
    await createFamily();
    await addPerson('Aritz');
    await phone.published;
  }

  Future<String> addGroup(String name, {String? currentName}) async {
    expect(
      await actions.create(
        name: name,
        currentName: currentName,
        deviceName: 'Pixel',
      ),
      GroupResult.done,
    );
    await quiet();
    return openId;
  }

  /// The open group has a recovery code whose copy is more than four hours
  /// old and no longer says the truth: the next round replaces it.
  Future<void> outdateRecoveryCopy() async {
    final recovery = family.read(recoveryApplicationProvider.notifier);
    await recovery.confirmCreatedCode(await recovery.createCode());
    await family.read(syncControllerProvider.notifier).waitForCurrentSync();
    final store = family.read(familyStoreProvider);
    final journal = family.read(recoveryStoreProvider);
    final syncId = (await store.readSyncV2())!.syncId;
    await journal.finishMaintenance(syncId, {
      ...(await journal.readMaterial(syncId))!,
      'uploadedAt': 0,
    });
    await store.saveIdentity(
      (await store.load())!.identity.copyWith(deviceName: 'Nora'),
    );
  }

  /// Makes the open group synchronize, as one with more phones would.
  Future<String> connect() async {
    final syncId = await startConnecting();
    await family.read(syncControllerProvider.notifier).syncNow();
    await eventually(
      () => !family.read(syncControllerProvider.notifier).hasUnsentChanges,
      timeout: const Duration(seconds: 5),
      reason: 'the first upload: ${family.read(syncControllerProvider)}',
    );
    await phone.published;
    return syncId;
  }

  Future<String> linkBrowser(GroupsWorker worker) async {
    final person = opened.fullView.recipients.single.id;
    await family.read(selfPersonGateActionsProvider).choose(person);
    final local = (await family.read(
      FutureProvider(AppSyncV2Local.load).future,
    ))!;
    final client = worker.client();
    final web = await WebPairingGuest.create(transport: client);
    final host = await PairingV2Host.start(
      transport: client,
      local: local,
      lock: family.read(v2FamilyLockProvider),
      web: web.qr,
      guestPerson: person,
    );
    await web.poll();
    final answered = (await host.poll())!;
    await web.poll();
    expect(web.code, answered.code);
    web.confirmCode();
    await host.confirm(confirmedPersonId: person);
    await web.poll();
    return web.joined!.identity.deviceId;
  }

  /// The same, without waiting for its first upload.
  Future<String> startConnecting() async {
    final syncId = await family.read(
      Provider(
        (ref) => ref.read(v2FamilyLockProvider).run(() async {
          final local = await ensureV2FamilyWithinLock(ref);
          await ref.read(familyStoreProvider).enableRemoteSync();
          return local.identity.syncId;
        }),
      ),
    );
    final sync = family.read(syncControllerProvider.notifier);
    await sync.acceptSurpriseMigrationNotice();
    return syncId;
  }
}
