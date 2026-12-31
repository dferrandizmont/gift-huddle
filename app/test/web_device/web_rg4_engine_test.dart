import 'dart:async';
import 'dart:io' show HttpDate;
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:cryptography/cryptography.dart' show SecretKey;
import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/domain/occasion_edition.dart';
import 'package:regalos/core/sync/access_policy.dart' show SurpriseKey;
import 'package:regalos/core/sync/common_envelope_v4.dart';
import 'package:regalos/core/sync/device_keys.dart';
import 'package:regalos/core/sync/device_registry.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/family_candidate.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/family_envelope.dart';
import 'package:regalos/core/sync/family_key_bundle.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/key_bundle.dart';
import 'package:regalos/core/sync/legacy_contribution.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/pairing_v2.dart' show kSyncProtocolV2;
import 'package:regalos/core/sync/protected_envelope.dart';
import 'package:regalos/core/sync/renewal_protocol.dart';
import 'package:regalos/core/sync/wish.dart';
import 'package:regalos/core/sync/wish_boundary.dart';
import 'package:regalos/core/sync/wish_plan.dart';
import 'package:regalos/features/sync/application/common_v2.dart';
import 'package:regalos/features/sync/data/http_sync_clock.dart';
import 'package:regalos/features/sync/data/sync_transport.dart';
import 'package:regalos/features/sync/data/sync_transport_common.dart';
import 'package:regalos/features/sync/data/sync_transport_v2.dart';
import 'package:regalos/features/web_device/application/legacy_queue_migration.dart';
import 'package:regalos/features/web_device/application/pending_queue.dart';
import 'package:regalos/features/web_device/application/vault_service.dart';
import 'package:regalos/features/web_device/application/web_gate_controller.dart';
import 'package:regalos/features/web_device/application/web_common.dart';
import 'package:regalos/features/web_device/application/web_secrets.dart';
import 'package:regalos/features/web_device/application/web_sync_engine.dart';
import 'package:regalos/features/web_device/application/web_upload_clock.dart';
import 'package:regalos/features/web_device/data/guard_client.dart';
import 'package:regalos/features/web_device/data/vault_crypto.dart';
import 'package:regalos/features/web_device/data/vault_store.dart';
import 'package:regalos/features/web_device/data/web_family_store.dart';
import 'package:regalos/features/web_device/presentation/web_gate_model.dart';

import 'fake_guard_server.dart';
import 'test_support.dart';

const String _kListId = 'fam-rg4';
const String _kSyncId = 'AAAAAAAAAAAAAAAAAAAAAA';
const String _kRequestId = 'AQEBAQEBAQEBAQEBAQEBAQ';
const _otherNoraPhone = V2Device(
  deviceId: 'nora-other-phone',
  revoked: false,
  commonFormat: 4,
);

class _Rg4FakeTransport extends SyncV2Client {
  _Rg4FakeTransport(DateTime Function() wallNow)
    : super(
        base: Uri.parse('https://sync.example'),
        sendRequest: (_, _, {body, headers = const {}}) =>
            throw StateError('Unexpected HTTP request'),
        serverClock: HttpSyncClock(
          elapsed: () => Duration.zero,
          wallNow: wallNow,
        ),
      );

  DateTime? serverTime;
  int version = 1;
  int minCommonFormat = 1;
  late Uint8List common;
  late Map<String, Object?> registry;
  List<Map<String, Object?>> keyPackages = const [];
  List<V2SlotRef> slots = const [];
  List<V2Device> devices = const [];

  final Map<String, Uint8List> slotBytes = {};
  Future<void> Function()? beforeGetSlot;
  void Function()? afterAnnounceCommonFormat;
  final List<int> announcedFormats = [];
  int putCommonCalls = 0;
  int putWebSlotCalls = 0;
  final getListValidators = <int?>[];
  Future<void> Function(int?)? beforeGetListReturns;
  bool rejectListCredential = false;
  Stream<SyncEvent> events = const Stream.empty();

  bool failNextPutCommon = false;
  bool loseResponseOnNextPutCommon = false;

  bool migrationClosed = false;
  int migrationReads = 0;
  int inventoryWrites = 0;
  bool loseNextInventoryResponse = false;
  final staleInventories = <String>{};
  bool failNextContribution = false;
  final contributionAttempts = <LegacyContributionEnvelope>[];

  final Map<String, SignedLegacyInventory> inventories = {};
  final List<V2MigrationRequest> requests = [];
  final Map<String, LegacyContributionEnvelope> contributions = {};

  V2Snapshot snapshot() => V2Snapshot(
    version: version,
    common: Uint8List.fromList(common),
    registry: registry,
    keyPackages: List<Map<String, Object?>>.from(keyPackages),
    slots: List<V2SlotRef>.from(slots),
    devices: List<V2Device>.from(devices),
    minCommonFormat: minCommonFormat,
    slotCapacitySupported: true,
  );

  @override
  Future<V2GetResult> getList(
    V2Auth auth, {
    int? ifNoneMatch,
    bool requireWorkerError = true,
  }) async {
    getListValidators.add(ifNoneMatch);
    if (rejectListCredential) {
      throw const SyncTransportException(SyncFailure.unauthorized, 'revoked');
    }
    final result = ifNoneMatch == version
        ? const V2GetNotModified()
        : V2GetOk(snapshot());
    serverClock!.observe(result is V2GetNotModified ? 304 : 200, {
      if (serverTime case final date?) 'date': HttpDate.format(date),
    });
    final beforeReturn = beforeGetListReturns;
    if (beforeReturn != null) await beforeReturn(ifNoneMatch);
    return result;
  }

  @override
  Future<V2WriteResult> putCommon(
    V2Auth auth, {
    required int version,
    required Uint8List common,
  }) async {
    putCommonCalls++;
    if (failNextPutCommon) {
      failNextPutCommon = false;
      throw const SyncTransportException(SyncFailure.network, 'network cut');
    }
    if (version != this.version) return V2WriteStale(this.version);
    this.common = Uint8List.fromList(common);
    this.version++;
    if (loseResponseOnNextPutCommon) {
      loseResponseOnNextPutCommon = false;
      throw const SyncTransportException(SyncFailure.network, 'response lost');
    }
    return V2WriteOk(this.version);
  }

  @override
  Future<V2WriteResult> putWebSlot(
    V2Auth auth, {
    required int version,
    required String personId,
    required int commonFormat,
    required Uint8List? data,
  }) async {
    putWebSlotCalls++;
    if (minCommonFormat >= kCommonEnvelopeV4Version) {
      throw const SyncTransportException(
        SyncFailure.protocol,
        'legacy_slot_closed',
      );
    }
    if (version != this.version) return V2WriteStale(this.version);
    final key = '$personId/${auth.deviceId}';
    if (data == null) {
      slotBytes.remove(key);
      slots = slots.where((r) => r.key != key).toList();
    } else {
      slotBytes[key] = Uint8List.fromList(data);
      this.version++;
      slots = [
        ...slots.where((r) => r.key != key),
        V2SlotRef(
          personId: personId,
          deviceId: auth.deviceId,
          version: this.version,
        ),
      ];
      return V2WriteOk(this.version);
    }
    this.version++;
    return V2WriteOk(this.version);
  }

  @override
  Future<V2SlotResult> getSlot(
    V2Auth auth, {
    required int version,
    required String personId,
    required String deviceId,
  }) async {
    await beforeGetSlot?.call();
    if (version != this.version) return const V2SlotStale();
    final key = '$personId/$deviceId';
    final bytes = slotBytes[key];
    if (bytes == null) return const V2SlotMissing();
    final ref = slots.firstWhere((r) => r.key == key);
    return V2SlotOk(version: version, slotVersion: ref.version, data: bytes);
  }

  @override
  Future<int> announceCommonFormat(V2Auth auth, int format) async {
    announcedFormats.add(format);
    devices = [
      for (final d in devices)
        if (d.deviceId == auth.deviceId)
          V2Device(
            deviceId: d.deviceId,
            revoked: d.revoked,
            approvedBy: d.approvedBy,
            role: d.role,
            commonFormat: format,
            slotCapacity: d.slotCapacity,
          )
        else
          d,
    ];
    version++;
    afterAnnounceCommonFormat?.call();
    return version;
  }

  /// Code of the 403 that answers the migration manifest, if any.
  String? migrationDenied;

  @override
  Future<V2MigrationResult<V2MigrationManifest>> getMigration(
    V2Auth auth, {
    required int version,
  }) async {
    migrationReads++;
    if (migrationDenied case final code?) throw V2ForbiddenException(code);
    if (version != this.version) return V2MigrationStale(this.version);
    return V2MigrationOk(
      version,
      V2MigrationManifest(
        closed: migrationClosed,
        common: null,
        slots: const [],
        inventories: [
          for (final inv in inventories.values)
            V2MigrationInventoryStatus(
              inv,
              stale: staleInventories.contains(inv.inventory.owner),
            ),
        ],
        requests: List<V2MigrationRequest>.from(requests),
        cancelledInboxes: const [],
      ),
    );
  }

  @override
  Future<V2MigrationResult<V2MigrationReceipt>> putMigrationInventory(
    V2Auth auth, {
    required int version,
    required SignedLegacyInventory inventory,
  }) async {
    inventoryWrites++;
    if (version != this.version) return V2MigrationStale(this.version);
    inventories[auth.deviceId] = inventory;
    staleInventories.remove(auth.deviceId);
    this.version++;
    if (loseNextInventoryResponse) {
      loseNextInventoryResponse = false;
      throw V2MigrationResponseLost(
        version,
        const SyncTransportException(SyncFailure.network, 'response lost'),
      );
    }
    return V2MigrationOk(this.version, const V2MigrationReceipt());
  }

  @override
  Future<V2MigrationResult<V2MigrationReceipt>> putMigrationSource(
    V2Auth auth, {
    required int version,
    required V2MigrationRequest request,
    required LegacyContributionEnvelope envelope,
  }) async {
    if (version != this.version) return V2MigrationStale(this.version);
    contributionAttempts.add(envelope);
    if (failNextContribution) {
      failNextContribution = false;
      throw const SyncTransportException(SyncFailure.network, 'network cut');
    }
    contributions[request.source.sourceId] = envelope;
    for (var i = 0; i < requests.length; i++) {
      if (requests[i].source.sourceId == request.source.sourceId) {
        requests[i] = V2MigrationRequest(
          source: requests[i].source,
          requestId: requests[i].requestId,
          requestedBy: requests[i].requestedBy,
          requestedByRecord: requests[i].requestedByRecord,
          assignedTo: requests[i].assignedTo,
          assignedRecord: requests[i].assignedRecord,
          contributionSha256: envelope.sha256,
        );
      }
    }
    this.version++;
    return V2MigrationOk(
      this.version,
      V2MigrationReceipt(
        requestId: request.requestId,
        contributionSha256: envelope.sha256,
      ),
    );
  }

  @override
  Stream<SyncEvent> watch(V2Auth auth) => events;

  // Unused SyncV2Transport routes for these engine tests.
  @override
  Future<V2RenewalSnapshot> getRenewal(V2Auth auth) =>
      throw UnimplementedError();
  @override
  Future<RenewalLogPage> getRenewalLogPage(
    V2Auth auth, {
    required String operationId,
    required String head,
    required int after,
  }) => throw UnimplementedError();
  @override
  Future<V2WriteResult> putRenewal(
    V2Auth auth, {
    required int version,
    required Map<String, Object?> command,
  }) => throw UnimplementedError();
  @override
  Future<V2WriteResult> createList(V2Auth auth, V2SnapshotUpload body) =>
      throw UnimplementedError();
  @override
  Future<V2WriteResult> putList(
    V2Auth auth, {
    required int version,
    required V2SnapshotUpload body,
  }) => throw UnimplementedError();
  @override
  Future<V2WriteResult> deleteList(
    V2Auth auth, {
    required int version,
    bool automaticRetirement = false,
    bool requireWorkerError = true,
  }) => throw UnimplementedError();
  @override
  Future<V2MigrationResult<V2MigrationReceipt>> putMigrationRequest(
    V2Auth auth, {
    required int version,
    required V2MigrationSourceRef source,
    required String assignedTo,
    required String assignedRecord,
  }) => throw UnimplementedError();
  @override
  Future<V2MigrationResult<V2MigrationReceipt>> deleteMigrationRequest(
    V2Auth auth, {
    required int version,
    required String sourceId,
  }) => throw UnimplementedError();
  @override
  Future<V2MigrationResult<LegacyContributionEnvelope>> getMigrationSource(
    V2Auth auth, {
    required int version,
    required V2MigrationRequest request,
  }) => throw UnimplementedError();
  @override
  Future<int> announceSlotCapacity(V2Auth auth) => throw UnimplementedError();
  @override
  Future<int> revoke(V2Auth auth, String deviceId, {int? ifVersion}) =>
      throw UnimplementedError();
  @override
  Future<InviteTicket> createInvite(
    V2Auth auth,
    Map<String, Object?> offer, {
    String? inviteId,
    String? guestPerson,
  }) => throw UnimplementedError();
  @override
  Future<V2InviteState> getInvite(V2Auth auth, String inviteId) =>
      throw UnimplementedError();
  @override
  Future<void> revealInvite(
    V2Auth auth,
    String inviteId,
    Map<String, Object?> reveal,
  ) => throw UnimplementedError();
  @override
  Future<V2WriteResult> approveInvite(
    V2Auth auth,
    String inviteId, {
    required int version,
    required Map<String, Object?> package,
    String role = 'device',
    V2CheckpointClaim? checkpoint,
  }) => throw UnimplementedError();
  @override
  Future<void> deleteInvite(V2Auth auth, String inviteId) =>
      throw UnimplementedError();
  @override
  Future<V2InviteOffer> getOffer(String inviteId, {bool allowNotYet = false}) =>
      throw UnimplementedError();
  @override
  Future<void> answerInvite(
    String inviteId, {
    required Map<String, Object?> answer,
    required Uint8List verifier,
  }) => throw UnimplementedError();
  @override
  Future<V2InviteWithdrawal> withdrawInvite(
    String inviteId, {
    required Uint8List credential,
  }) => throw UnimplementedError();
  @override
  Future<V2InviteOutcome> pollInviteResult(
    String inviteId, {
    required Uint8List credential,
  }) => throw UnimplementedError();
  @override
  Future<V2InviteCheckpoint?> getInviteCheckpoint(
    String inviteId, {
    required Uint8List credential,
  }) => throw UnimplementedError();
  @override
  Future<void> releaseInviteCheckpoint(
    String inviteId, {
    required Uint8List credential,
  }) => throw UnimplementedError();
}

class _RewriteQueue extends PendingQueue {
  _RewriteQueue(super.vault);

  Future<void> Function()? beforeRewrite;

  @override
  Future<void> rewriteAtomic({
    Set<String> rememberBlockedPeople = const {},
    void Function()? check,
    required ({
      Map<String, PendingEntry?> entries,
      Map<String, Object> acknowledgements,
      VaultJson? data,
    })
    Function(List<PendingEntry> entries, VaultJson data)
    plan,
  }) async {
    final hook = beforeRewrite;
    beforeRewrite = null;
    await hook?.call();
    await super.rewriteAtomic(
      plan: plan,
      rememberBlockedPeople: rememberBlockedPeople,
      check: check,
    );
  }
}

class _CountingVaultCrypto extends FastTestCrypto {
  int opens = 0;
  int queueOpens = 0;

  @override
  Future<Object?> open(
    VaultJson box,
    SecretKey key,
    VaultHeader header,
    String kind, [
    String id = '',
  ]) {
    if (kind == 'queue') queueOpens++;
    return super.open(box, key, header, kind, id);
  }

  @override
  Future<({VaultJson data, int counter})> openSet(
    VaultSet set,
    SecretKey key,
    VaultHeader header,
  ) {
    opens++;
    return super.openSet(set, key, header);
  }
}

class _CountingWebSyncEngine extends WebSyncEngine {
  _CountingWebSyncEngine({
    required super.transport,
    required super.vault,
    required super.queue,
    super.now,
    super.uploadNow,
    super.monotonicNow,
    super.isVisible,
    super.onChanged,
  });

  int savedCommonReads = 0;

  @override
  Future<FamilyDoc> savedCommon() {
    savedCommonReads++;
    return super.savedCommon();
  }
}

class _BackupClock {
  static const interval = Duration(seconds: 60);
  final _time = FakeAsync();
  Completer<void>? _rescheduled;

  Future<void> run(Future<void> Function() body) => runZoned(
    body,
    zoneSpecification: ZoneSpecification(
      createTimer: (_, parent, zone, delay, callback) {
        if (delay != interval) return parent.createTimer(zone, delay, callback);
        _rescheduled?.complete();
        _rescheduled = null;
        return _time.run((_) => Timer(delay, zone.bindCallback(callback)));
      },
    ),
  );

  Future<void> refresh({bool expectNext = true}) async {
    final next = _rescheduled = expectNext ? Completer<void>() : null;
    _time.elapse(interval);
    if (next != null) {
      await next.future.timeout(const Duration(seconds: 5));
    } else {
      await Future<void>.delayed(Duration.zero);
    }
  }
}

class _Rg4Fixture {
  late DateTime time;
  Duration elapsed = Duration.zero;

  void advance(Duration duration) {
    time = time.add(duration);
    elapsed += duration;
  }

  late FamilyKey familyKey;
  late DeviceKeys noraPhoneKeys;
  late DeviceKeys aritzPhoneKeys;
  late DeviceKeys webNoraKeys;
  late DeviceRecord noraPhoneRec;
  late DeviceRecord aritzPhoneRec;
  late DeviceRecord webNoraRec;
  late DeviceRegistry registry;
  late RegistryView noraPhoneView;
  late _Rg4FakeTransport transport;
  late MemoryVaultStore store;
  late FakeGuardServer guardServer;
  late VaultService vault;
  late _RewriteQueue queue;
  late _CountingWebSyncEngine engine;
  late WebFamilyStore familyStore;
  final crypto = _CountingVaultCrypto();
  int changedCount = 0;
  DateTime Function()? _uploadNow;

  Future<void> setUp({
    bool startInRg4 = false,
    bool acceptPrivacy = true,
    CommonKeyMode mode = CommonKeyMode.simple,
    FamilyDoc? initialDoc,
    String? pairingPerson = 'nora',
  }) async {
    time = DateTime.utc(2026, 12, 2, 12);
    familyKey = await FamilyKey.generate();
    noraPhoneKeys = await DeviceKeys.generate();
    aritzPhoneKeys = await DeviceKeys.generate();
    webNoraKeys = await DeviceKeys.generate();
    noraPhoneRec = await DeviceRecord.create(
      keys: noraPhoneKeys,
      listId: _kListId,
      deviceId: 'nora-phone',
      personId: pairingPerson,
    );
    aritzPhoneRec = await DeviceRecord.create(
      keys: aritzPhoneKeys,
      listId: _kListId,
      deviceId: 'aritz-phone',
      personId: 'aritz',
    );
    webNoraRec = await DeviceRecord.create(
      keys: webNoraKeys,
      listId: _kListId,
      deviceId: 'web-nora',
      personId: 'nora',
      kind: DeviceKind.web,
    );
    registry =
        await (await (await (await (await DeviceRegistry.empty(_kListId)
                            .withRecord(noraPhoneRec))
                        .withRecord(aritzPhoneRec))
                    .withRecord(webNoraRec))
                .withVouch(
                  await Vouch.create(
                    keys: noraPhoneKeys,
                    voucher: noraPhoneRec,
                    record: aritzPhoneRec,
                  ),
                ))
            .withVouch(
              await Vouch.create(
                keys: noraPhoneKeys,
                voucher: noraPhoneRec,
                record: webNoraRec,
              ),
            );
    registry = await registry.withVouch(
      await Vouch.create(
        keys: aritzPhoneKeys,
        voucher: aritzPhoneRec,
        record: noraPhoneRec,
      ),
    );
    noraPhoneView = await registry.viewFor(
      me: 'nora-phone',
      mySigningKey: noraPhoneKeys.publicKeys.signing,
      livePeople: const {'aritz', 'nora', 'leo'},
    );

    final clock = HlcClock(node: 'aritz-phone');
    final doc =
        initialDoc ??
        FamilyDoc.empty(_kListId)
            .set(clock, Collections.meta, 'protocol', {
              'protocol': kSyncProtocolV2,
            })
            .set(clock, Collections.recipients, 'aritz', {
              'name': 'Aritz',
              'colorIndex': 0,
              'archived': false,
            })
            .set(clock, Collections.recipients, 'nora', {
              'name': 'Nora',
              'colorIndex': 1,
              'archived': false,
            })
            .set(clock, Collections.recipients, 'leo', {
              'name': 'Leo',
              'colorIndex': 2,
              'archived': false,
            })
            .set(clock, Collections.policies, 'aritz', {
              'hideOwnGifts': false,
              'rev': 1,
            })
            .set(clock, Collections.policies, 'leo', {
              'hideOwnGifts': true,
              'rev': 1,
            })
            .set(clock, Collections.policies, 'nora', {
              'hideOwnGifts': true,
              'rev': 1,
            })
            .set(clock, Collections.wishes, 'w-leo', {
              'recipientId': 'leo',
              'authorPersonId': 'leo',
              'title': 'Bicicleta',
              'suggested': false,
              'year': 2026,
            });

    transport = _Rg4FakeTransport(() => _uploadNow?.call() ?? DateTime.now())
      ..registry = registry.toJson()
      ..devices = const [
        V2Device(deviceId: 'nora-phone', revoked: false, commonFormat: 4),
        V2Device(deviceId: 'aritz-phone', revoked: false, commonFormat: 4),
        V2Device(
          deviceId: 'web-nora',
          revoked: false,
          role: 'web',
          approvedBy: 'nora-phone',
          commonFormat: 2,
        ),
      ];

    CommonKeyState? installedKeys;
    if (startInRg4) {
      transport.minCommonFormat = kCommonEnvelopeV4Version;
      if (mode == CommonKeyMode.simple) {
        transport.common = await sealCommonEnvelopeV4Simple(
          doc: doc,
          syncId: _kSyncId,
          writer: 'aritz-phone',
          revision: 1,
          familyKey: familyKey,
          purpose: FamilyDocPurpose.sync,
        );
      } else {
        final cand = await _makeEpochCandidate();
        final pkgWeb = (await FamilyKeyBundle.seal(
          sender: noraPhoneKeys,
          view: noraPhoneView,
          syncId: _kSyncId,
          toDevice: 'web-nora',
          candidate: cand,
        )).toJson();
        final pkgAritz = (await FamilyKeyBundle.seal(
          sender: noraPhoneKeys,
          view: noraPhoneView,
          syncId: _kSyncId,
          toDevice: 'aritz-phone',
          candidate: cand,
        )).toJson();
        transport.keyPackages = [pkgWeb, pkgAritz];
        transport.common = await sealCommonEnvelopeV4Epoch(
          doc: doc,
          candidate: cand,
          writer: noraPhoneView.member('nora-phone')!,
          revision: 1,
          signer: noraPhoneKeys,
          purpose: FamilyDocPurpose.sync,
        );
        installedKeys = CommonKeyState(
          keyring: FamilyKeyring.empty.withReceivedCandidate(
            cand,
            from: 'nora-phone',
            fromRecord: noraPhoneRec.digest,
            sealable: (c) => c.sealableIn(noraPhoneView, syncId: _kSyncId),
          ),
          revision: 1,
          lastKid: cand.kid,
        );
      }
    } else {
      transport.minCommonFormat = 1;
      transport.common = await seal(
        doc: doc.wishBoundary().toJson(),
        listId: _kListId,
        fromNode: 'aritz-phone',
        at: '2026-12-02T12:00:00Z',
        key: familyKey,
      );
    }

    store = MemoryVaultStore(schemaVersion: kCurrentVaultDbVersion);
    guardServer = FakeGuardServer(now: () => time);
    guardServer
            .credentials['Bearer ${encodeBase64Url(webNoraKeys.serviceCredential)}'] =
        FakeGuardCredential(_kSyncId, 'web-nora', 'web');
    vault = VaultService(
      store: store,
      guard: GuardClient(
        base: Uri.parse('https://example.test'),
        send: (method, uri, {body, headers = const {}}) =>
            guardServer.send(method, uri, body: body, headers: headers),
      ),
      crypto: crypto,
      persist: () async => true,
    );
    queue = _RewriteQueue(vault);

    final baseData = <String, Object?>{
      'listId': _kListId,
      'personId': 'nora',
      'credential': encodeBase64Url(webNoraKeys.serviceCredential),
      'deviceKeys': webNoraKeys.toJson(),
      'familyKey': familyKey.toBase64Url(),
      'roots': [
        rootJson(
          RegistryAnchor(
            deviceId: 'nora-phone',
            signingKey: noraPhoneKeys.publicKeys.signing,
          ),
        ),
      ],
      'snapshot': snapshotJson(transport.snapshot()),
      'registryLocal': registry.toLocalStoreJson(),
      kWebVaultSchemaField: kWebVaultSchemaV2,
      if (startInRg4 && acceptPrivacy) kWebRg4PrivacyAcceptedField: true,
    };
    final installedData = startInRg4
        ? await webCommonInstall(
            baseData,
            commonFormat: kCommonEnvelopeV4Version,
            commonKeys: installedKeys,
            common: doc,
            keys: webNoraKeys,
            deviceId: 'web-nora',
            registry: registry,
            root: RegistryAnchor(
              deviceId: 'nora-phone',
              signingKey: noraPhoneKeys.publicKeys.signing,
            ),
            syncId: _kSyncId,
            commonMode: mode,
          )
        : baseData;

    await vault.enroll(
      pin: '123456',
      syncId: _kSyncId,
      deviceId: 'web-nora',
      data: installedData,
    );
    openEngine();
  }

  void openEngine({
    bool Function()? isVisible,
    void Function()? onChanged,
    DateTime Function()? uploadNow,
  }) {
    _uploadNow = uploadNow;
    engine = _CountingWebSyncEngine(
      transport: transport,
      vault: vault,
      queue: queue,
      now: () => time,
      monotonicNow: () => elapsed,
      uploadNow: uploadNow,
      isVisible: isVisible,
      onChanged: () {
        changedCount++;
        onChanged?.call();
      },
    );
    familyStore = WebFamilyStore(vault, engine);
  }

  Future<DeviceRegistry> withAnotherNoraPhone(
    DeviceRegistry registry, {
    required bool vouchesForWeb,
  }) async {
    final keys = await DeviceKeys.generate();
    final record = await DeviceRecord.create(
      keys: keys,
      listId: _kListId,
      deviceId: _otherNoraPhone.deviceId,
      personId: 'nora',
    );
    return registry.withDeclarations(
      records: [record],
      vouches: [
        await Vouch.create(
          keys: aritzPhoneKeys,
          voucher: aritzPhoneRec,
          record: record,
        ),
        await Vouch.create(keys: keys, voucher: record, record: aritzPhoneRec),
        if (vouchesForWeb)
          await Vouch.create(keys: keys, voucher: record, record: webNoraRec),
      ],
    );
  }

  Future<FamilyCandidate> _makeEpochCandidate({int seed = 7}) =>
      FamilyCandidate.create(
        listId: _kListId,
        syncId: _kSyncId,
        epochNumber: noraPhoneView.epoch,
        epochContext: epochContextOf(noraPhoneView, syncId: _kSyncId),
        creator: 'nora-phone',
        creatorRecord: noraPhoneRec.digest,
        audience: [
          for (final id in noraPhoneView.members)
            AudienceMember(id, noraPhoneView.member(id)!.recordDigest),
        ],
        secret: Uint8List.fromList(List<int>.filled(32, seed)),
        creatorKeys: noraPhoneKeys,
      );

  Future<FamilyDoc> openRemoteRg4Simple() async {
    final opened = await openCommonEnvelopeV4Simple(
      transport.common,
      expectedListId: _kListId,
      expectedSyncId: _kSyncId,
      familyKey: familyKey,
      purpose: FamilyDocPurpose.sync,
    );
    return opened.doc;
  }

  Future<void> publishRemoteRg4Simple(FamilyDoc doc, {int revision = 2}) async {
    transport.minCommonFormat = kCommonEnvelopeV4Version;
    transport.common = await sealCommonEnvelopeV4Simple(
      doc: doc,
      syncId: _kSyncId,
      writer: 'aritz-phone',
      revision: revision,
      familyKey: familyKey,
      purpose: FamilyDocPurpose.sync,
    );
    transport.version++;
  }
}

void main() {
  test(
    'queue repair follows local order even if Date estimates go backwards',
    () {
      final time = DateTime.utc(2026, 12, 28).millisecondsSinceEpoch;
      final first = repairWebStamp(time, node: 'web');
      final second = repairWebStamp(time - 1000, node: 'web', after: first);
      expect(second.millis, first.millis);
      expect(second.counter, first.counter + 1);
    },
  );

  Future<_Rg4Fixture> openAt(DateTime wall, DateTime server) async {
    final f = _Rg4Fixture();
    await f.setUp(startInRg4: true);
    f.engine.stop();
    f.time = wall;
    f.transport.serverTime = server;
    f.openEngine(uploadNow: () => f.time);
    addTearDown(f.engine.stop);
    return f;
  }

  Future<void> writeWish(
    _Rg4Fixture f,
    String title, {
    String id = 'clock-order',
    bool create = false,
  }) async {
    final patch = VisibleWishPatch(title: title, year: 2026);
    final result = await withClock(
      Clock.fixed(f.time),
      () => create
          ? f.engine.createOwnWish(patch, id: id)
          : f.engine.editOwnWish(id, patch),
    );
    expect(result.ok, isTrue);
  }

  Future<SyncRecord?> remoteWish(
    _Rg4Fixture f, [
    String id = 'clock-order',
  ]) async => (await f.openRemoteRg4Simple()).record(Collections.wishes, id);

  test(
    'an unseen newer stamp still orders the next edit on a slow computer',
    () async {
      final truth = DateTime.now();
      final f = await openAt(truth, truth);
      f.engine.stop();
      f.vault.lock();
      ProviderContainer? container;
      Future<void>? lastReload;
      final gate = WebGateController(
        vault: f.vault,
        platform: FakeSessionPlatform(FakeLockHub()),
        transport: () => f.transport,
        createContainer: (engine) => container = ProviderContainer(
          retry: familyRetry,
          overrides: [
            familyStoreProvider.overrideWithValue(
              WebFamilyStore(f.vault, engine),
            ),
          ],
        ),
        disposeContainer: () {
          container?.dispose();
          container = null;
        },
        candidateChanged: () => lastReload = container
            ?.read(familyControllerProvider.notifier)
            .reloadStoredCandidate(),
      );
      addTearDown(gate.close);
      final slow = Clock(
        () => DateTime.now().subtract(const Duration(minutes: 2)),
      );
      await withClock(slow, () async {
        await gate.initialize();
        await gate.submitPin('123456');
        final family = container!.read(familyControllerProvider.notifier);
        await container!.read(familyControllerProvider.future);
        await gate.engine!.requestSync();
        await lastReload;

        // The phone, on time, renames Leo and puts the name back.
        var remote = await f.openRemoteRg4Simple();
        final phone = HlcClock(node: 'aritz-phone', last: remote.maxStamp);
        withClock(const Clock(), () {
          for (final name in ['Leon', 'Leo']) {
            remote = remote.set(phone, Collections.recipients, 'leo', {
              'name': name,
            });
          }
        });
        await f.publishRemoteRg4Simple(remote);
        await gate.engine!.requestSync();
        await lastReload;

        final leo = container!
            .read(familyControllerProvider)
            .requireValue
            .fullView
            .recipientsById['leo']!;
        await family.upsertRecipient(
          Recipient(
            id: 'leo',
            name: 'Leo dos',
            colorIndex: leo.colorIndex,
            archived: false,
          ),
        );
        expect(
          gate.engine!.candidate!.record(
            Collections.recipients,
            'leo',
          )?['name'],
          'Leo dos',
        );
      });
    },
  );

  test(
    'offline saves project 10, 20 and 40 edits without reopening the queue',
    () async {
      final f = await openAt(DateTime.now(), DateTime.now());
      var history = await f.openRemoteRg4Simple();
      final clock = HlcClock(node: 'nora-phone', last: history.maxStamp);
      for (var year = 2018; year <= 2025; year++) {
        for (var item = 0; item < 15; item++) {
          history = history.set(clock, Collections.wishes, 'wish-$year-$item', {
            'recipientId': 'nora',
            'authorPersonId': 'nora',
            'title': 'Libro $item',
            'suggested': false,
            'year': year,
          });
        }
      }
      await f.publishRemoteRg4Simple(history);
      f.engine.stop();
      f.vault.lock();
      ProviderContainer? container;
      Future<void>? lastReload;
      var reloads = 0;
      final gate = WebGateController(
        vault: f.vault,
        platform: FakeSessionPlatform(FakeLockHub()),
        transport: () => f.transport,
        createContainer: (engine) {
          container = ProviderContainer(
            retry: familyRetry,
            overrides: [
              familyStoreProvider.overrideWithValue(
                WebFamilyStore(
                  f.vault,
                  engine,
                  onSaved: () => unawaited(engine.requestSync()),
                ),
              ),
            ],
          );
        },
        disposeContainer: () {
          container?.dispose();
          container = null;
        },
        candidateChanged: () {
          reloads++;
          lastReload = container!
              .read(familyControllerProvider.notifier)
              .reloadStoredCandidate();
        },
      );
      var closed = false;
      addTearDown(() async {
        if (!closed) await gate.close();
      });
      await gate.initialize();
      await gate.submitPin('123456');
      expect(gate.view, isA<WebGateOpen>());
      await container!.read(familyControllerProvider.future);
      final family = container!.read(familyControllerProvider.notifier);
      f.transport.beforeGetListReturns = (_) async {
        throw const SyncTransportException(
          SyncFailure.network,
          'cut',
          retryAfter: Duration(hours: 1),
        );
      };
      await gate.engine!.requestSync();
      await lastReload;
      final previousReloads = reloads;
      f.crypto.queueOpens = 0;
      final counts = <int>[];
      final times = <int>[];
      final watch = Stopwatch()..start();
      for (var i = 1; i <= 40; i++) {
        expect(
          await family.upsertGift(
            Gift(
              id: 'offline-$i',
              title: 'Libro $i',
              recipientId: 'leo',
              status: GiftStatus.idea,
              rawStatus: 'idea',
              surprise: false,
              year: 2026,
            ),
          ),
          isTrue,
        );
        await lastReload;
        expect(
          gate.engine!.personView!.giftRecord('offline-$i')?['title'],
          'Libro $i',
        );
        if (i == 10 || i == 20 || i == 40) {
          counts.add(f.crypto.queueOpens);
          times.add(watch.elapsedMilliseconds);
        }
      }
      debugPrintSynchronously(
        'Queue entry opens after 10, 20, 40 offline edits: $counts',
      );
      debugPrintSynchronously(
        'Elapsed milliseconds for 10, 20, 40 offline edits: $times',
      );
      expect(counts, everyElement(lessThanOrEqualTo(1)));
      expect(reloads - previousReloads, 40);
      f.store.beforeWrite = () => throw StateError('Storage unavailable');
      try {
        await expectLater(
          withClock(
            Clock.fixed(f.time),
            () => gate.engine!.createOwnWish(
              const VisibleWishPatch(title: 'Tren', year: 2026),
              id: 'failed',
            ),
          ),
          throwsA(isA<WebOperationException>()),
        );
        expect(
          gate.engine!.publicDoc?.record(Collections.wishes, 'failed'),
          isNull,
        );
        expect(gate.engine!.hasFailedLocalSave, isTrue);
      } finally {
        f.store.beforeWrite = null;
      }
      final latest = gate.engine!.publicStamp;
      closed = true;
      await gate.close();
      f.advance(const Duration(seconds: 6));
      await f.vault.unlock('123456');
      expect(await PendingQueue(f.vault).entries(), hasLength(40));
      f.openEngine(uploadNow: () => f.time);
      f.transport.beforeGetListReturns = null;
      f.transport.failNextPutCommon = true;
      await f.engine.requestSync();
      expect((await f.familyStore.load())!.doc, isNotNull);
      expect(f.familyStore.latestStoredStamp(f.engine.candidate!), latest);
      expect(await f.queue.entries(), hasLength(40));
      f.engine.stop();
      f.vault.lock();
      f.advance(const Duration(seconds: 6));
      await f.vault.unlock('123456');
      f.openEngine(uploadNow: () => f.time);
      addTearDown(f.engine.stop);
      await f.engine.sync();
      final remote = await f.openRemoteRg4Simple();
      for (var i = 1; i <= 40; i++) {
        expect(
          remote.record(Collections.surprises, 'offline-$i')?['title'],
          'Libro $i',
        );
      }
      expect(remote.record(Collections.wishes, 'failed'), isNull);
      expect(remote.record(Collections.wishes, 'wish-2018-0')?['year'], 2018);
      expect(await f.queue.entries(), isEmpty);
    },
  );

  for (final dated in [false, true]) {
    test(
      'a later phone edit beats a held edit after a fast phone (dated: $dated)',
      () async {
        final truth = DateTime.now();
        final f = await openAt(truth, truth);
        await f.engine.sync();
        await writeWish(f, 'Libro', create: true);
        await f.engine.sync();
        final doc = await f.openRemoteRg4Simple();
        final fast = withClock(
          Clock.fixed(truth.add(const Duration(minutes: 5))),
          () => doc.set(
            HlcClock(node: 'nora-phone', last: doc.maxStamp),
            Collections.wishes,
            'clock-order',
            {'title': 'Tren'},
          ),
        );
        final webTime = truth.add(const Duration(minutes: 1));
        f.time = webTime.add(const Duration(days: 3));
        f.transport.serverTime = webTime;
        await f.publishRemoteRg4Simple(fast);
        await f.engine.sync();
        expect(f.engine.activity, WebSyncActivity.clockAhead);
        // A jump of this computer's clock leaves no usable reference.
        if (!dated) f.time = f.time.add(const Duration(seconds: 3));
        await writeWish(f, 'Muñeca');
        expect(
          (await f.queue.entries()).single.clockEditMillis,
          dated ? greaterThan(0) : 0,
        );

        final phoneTime = truth.add(const Duration(minutes: 2));
        final later = withClock(
          Clock.fixed(phoneTime),
          () => fast.set(
            HlcClock(node: 'nora-phone', last: fast.maxStamp),
            Collections.wishes,
            'clock-order',
            {'title': 'Bicicleta'},
          ),
        );
        await f.publishRemoteRg4Simple(later);
        f.time = phoneTime;
        f.transport.serverTime = phoneTime;
        await f.engine.sync();

        final title = (await remoteWish(f))!.field('title')!;
        expect(
          title,
          later.record(Collections.wishes, 'clock-order')!.field('title'),
        );
        expect(await f.queue.entries(), isEmpty);
      },
    );
  }

  test(
    'a held edit follows an offline edit in the same field on upgrade',
    () async {
      final truth = DateTime.now();
      final f = await openAt(truth, truth);
      await f.engine.sync();
      f.time = truth.add(const Duration(days: 2));
      expect(f.transport.serverNow, isNull);
      await writeWish(f, 'Primero', create: true);
      final first = (await f.queue.entries()).single;
      expect(first.clockEditMillis, isNull);

      f.time = f.time.add(const Duration(days: 3));
      await writeWish(f, 'Segundo');
      f.time = truth.add(const Duration(days: 2, minutes: 1));
      f.transport.serverTime = f.time;
      await f.engine.sync();

      final title = (await remoteWish(f))!.field('title')!;
      expect(title.value, 'Segundo');
      expect(title.stamp, greaterThan(first.delta.maxStamp!));
      expect(await f.queue.entries(), isEmpty);
    },
  );

  test('an undated edition budget overrides the base when its year becomes current', () async {
    final truth = DateTime.now();
    final f = await openAt(truth, truth);
    await f.engine.sync();
    final doc = await f.openRemoteRg4Simple();
    final initial = withClock(
      Clock.fixed(truth),
      () => doc.set(
        HlcClock(node: 'aritz-phone', last: doc.maxStamp),
        Collections.occasions,
        'occasion',
        {
          'kind': 'custom',
          'name': 'Fiesta',
          'month': 1,
          'day': 5,
          'recurring': true,
          'archived': false,
          Occasion.budgetField: 1000,
        },
      ),
    );
    await f.publishRemoteRg4Simple(initial);
    await f.engine.sync();
    f.time = truth.add(const Duration(days: 3));
    expect(f.transport.serverNow, isNull);
    final before = f.engine.candidate!;
    final year = truth.year + 1;
    await withClock(
      Clock.fixed(f.time),
      () => f.engine.save(
        before,
        before.set(
          f.engine.newPublicClock(),
          Collections.occasions,
          'occasion',
          {Occasion.budgetFieldFor(year): 2000},
        ),
      ),
    );
    f.time = truth.add(const Duration(minutes: 1));
    f.transport.serverTime = f.time;
    await f.engine.sync();
    final remote = await f.openRemoteRg4Simple();
    final occasion = Occasion.fromRecord(
      remote.record(Collections.occasions, 'occasion')!,
    )!;
    expect(occasion.budgetCentsFor(year, current: false), 2000);
    expect(occasion.budgetCentsFor(year, current: true), 2000);
    expect(await f.queue.entries(), isEmpty);
  });

  test(
    'an undated gift move retries after a recipient conflict clears',
    () async {
      final truth = DateTime.now();
      final f = await openAt(truth, truth);
      await f.engine.sync();
      final doc = await f.openRemoteRg4Simple();
      const id = 'clock-move';
      const gift = {
        'title': 'Tren',
        'year': 2026,
        'status': 'idea',
        'archived': false,
      };
      final phone = HlcClock(node: 'aritz-phone', last: doc.maxStamp);
      final initial = doc.set(phone, Collections.surprises, id, {
        ...gift,
        'recipientId': 'leo',
        'surprise': true,
      });
      final conflict = initial.set(phone, Collections.gifts, id, {
        ...gift,
        'recipientId': 'aritz',
        'surprise': false,
      });
      await f.publishRemoteRg4Simple(initial);
      f.time = truth.add(const Duration(days: 3));
      await f.engine.sync();
      expect(f.engine.activity, WebSyncActivity.clockAhead);
      // A jump of this computer's clock leaves no usable reference.
      f.time = f.time.add(const Duration(seconds: 3));
      final before = f.engine.candidate!;
      await withClock(
        Clock.fixed(f.time),
        () => f.engine.save(
          before,
          before.set(f.engine.newPublicClock(), Collections.gifts, id, {
            'recipientId': 'aritz',
          }),
        ),
      );
      expect((await f.queue.entries()).single.clockEditMillis, 0);

      await f.publishRemoteRg4Simple(conflict);
      f.time = f.time.add(const Duration(minutes: 1));
      f.elapsed += const Duration(seconds: 10);
      await f.engine.sync();
      final aside = (await f.queue.entries()).single;
      expect(aside.setAside, isTrue);
      expect(aside.clockEditMillis, 0);
      expect(f.engine.giftMoveConflictCount, 1);

      f.time = truth.add(const Duration(minutes: 2));
      f.transport.serverTime = f.time;
      await f.engine.sync();
      expect((await f.queue.entries()).single.setAside, isTrue);
      expect(f.engine.giftMoveConflictCount, 1);

      await f.publishRemoteRg4Simple(initial);
      await f.engine.sync();
      final remote = await f.openRemoteRg4Simple();
      expect(remote.record(Collections.surprises, id)!.isDeleted, isTrue);
      expect(
        remote
            .recordsIn(Collections.gifts)
            .where((r) => r['recipientId'] == 'aritz')
            .single['title'],
        'Tren',
      );
      expect(await f.queue.entries(), isEmpty);
      expect(f.engine.setAsideCount, 0);
    },
  );

  test(
    'a held edit replaces the fast phone value visible at save time',
    () async {
      final truth = DateTime.now();
      final f = await openAt(truth, truth);
      await f.engine.sync();
      await writeWish(f, 'Libro', create: true);
      await f.engine.sync();
      final doc = await f.openRemoteRg4Simple();
      final phoneTime = truth.add(const Duration(minutes: 5));
      final phone = withClock(
        Clock.fixed(phoneTime),
        () => doc.set(
          HlcClock(node: 'aritz-phone', last: doc.maxStamp),
          Collections.wishes,
          'clock-order',
          {'title': 'Tren'},
        ),
      );
      await f.publishRemoteRg4Simple(phone);
      f.time = truth.add(const Duration(days: 3));
      await f.engine.sync();
      expect(
        f.engine.publicDoc!.record(Collections.wishes, 'clock-order')!['title'],
        'Tren',
      );

      f.advance(const Duration(minutes: 1));
      f.transport.serverTime = truth.add(const Duration(minutes: 1));
      await f.engine.sync();
      await writeWish(f, 'Muñeca');
      final old = (await remoteWish(f))!.field('title')!.stamp;
      f.time = truth.add(const Duration(minutes: 2));
      f.transport.serverTime = f.time;
      await f.engine.sync();

      final title = (await remoteWish(f))!.field('title')!;
      expect(title.value, 'Muñeca');
      expect(title.stamp.millis, old.millis);
      expect(title.stamp.counter, old.counter + 1);
      expect(await f.queue.entries(), isEmpty);
      expect(f.engine.setAsideCount, 0);
    },
  );

  for (final publishFirst in [false, true]) {
    test(
      'a held edit replaces an in-range web edit (published: $publishFirst)',
      () async {
        final truth = DateTime.now();
        final f = await openAt(truth, truth);
        await f.engine.sync();
        f.time = truth.add(const Duration(hours: 20));
        await f.engine.sync();
        await writeWish(f, 'Primero', create: true);
        final first = (await f.queue.entries()).single.delta.maxStamp!;
        if (publishFirst) await f.engine.sync();

        f.time = truth.add(const Duration(days: 3));
        f.transport.serverTime = truth.add(const Duration(minutes: 1));
        await f.engine.sync();
        await writeWish(f, 'Segundo');
        f.time = truth.add(const Duration(minutes: 2));
        f.transport.serverTime = f.time;
        await f.engine.sync();

        final title = (await remoteWish(f))!.field('title')!;
        expect(title.value, 'Segundo');
        expect(title.stamp.millis, first.millis);
        expect(title.stamp.counter, first.counter + 1);
        expect(await f.queue.entries(), isEmpty);
      },
    );
  }

  test(
    'common keeps the later phone title when web time is corrected',
    () async {
      final truth = DateTime.now();
      final f = await openAt(truth, truth);
      final doc = await f.openRemoteRg4Simple();
      const id = 'clock-conflict';
      const gone = 'clock-deleted';
      const gift = {
        'recipientId': 'leo',
        'title': 'Puzle',
        'year': 2026,
        'status': 'idea',
        'surprise': true,
      };
      final initial = withClock(Clock.fixed(truth), () {
        final phone = HlcClock(node: 'aritz-phone', last: doc.maxStamp);
        return doc
            .set(phone, Collections.surprises, id, gift)
            .set(phone, Collections.surprises, gone, gift);
      });
      await f.publishRemoteRg4Simple(initial);
      await f.engine.sync();
      final webTime = truth.add(const Duration(seconds: 10));
      f.time = webTime.add(const Duration(days: 3));
      f.transport.serverTime = webTime;
      await f.engine.sync();
      Future<void> webSet(String id, Map<String, Object?> fields) async {
        final before = f.engine.candidate!;
        await withClock(
          Clock.fixed(f.time),
          () => f.engine.save(
            before,
            before.set(
              f.engine.newPublicClock(),
              Collections.gifts,
              id,
              fields,
            ),
          ),
        );
      }

      await webSet(id, {'title': 'Libro', 'status': 'decided'});
      expect(
        f.engine.candidate!.record(Collections.gifts, id)?['status'],
        'decided',
      );
      await webSet(gone, {'title': 'Libro'});
      await webSet('clock-created', gift);
      await f.engine.sync();
      expect(f.engine.activity, WebSyncActivity.clockAhead);
      expect(f.transport.putCommonCalls, 0);

      // The second web edit inherits the HLC from before this clock change.
      final secondTime = webTime.add(const Duration(seconds: 10));
      f.time = secondTime.add(const Duration(days: 2));
      f.transport.serverTime = secondTime;
      await f.engine.sync();
      await webSet(id, {'status': 'bought'});
      final phoneTime = secondTime.add(const Duration(seconds: 10));
      final phoneEdit = withClock(Clock.fixed(phoneTime), () {
        final phone = HlcClock(node: 'aritz-phone', last: initial.maxStamp);
        return initial
            .set(phone, Collections.surprises, id, {'title': 'Tren'})
            .delete(phone, Collections.surprises, gone);
      });
      await f.publishRemoteRg4Simple(phoneEdit);
      f.engine.stop();
      f.vault.lock();
      await f.vault.unlock('123456');
      f.elapsed = Duration.zero;
      f.transport.serverClock!.observe(200, {});
      f.time = phoneTime.add(const Duration(seconds: 10));
      f.transport.serverTime = f.time;
      f.openEngine(uploadNow: () => f.time);
      addTearDown(f.engine.stop);
      await f.engine.sync();
      final remote = await f.openRemoteRg4Simple();
      final result = remote.record(Collections.surprises, id)!;
      expect(result['title'], 'Tren');
      expect(result['status'], 'bought');
      expect(
        result.field('status')!.stamp,
        lessThan(result.field('title')!.stamp),
      );
      expect(remote.record(Collections.surprises, gone)!.isDeleted, isTrue);
      expect(remote.record(Collections.surprises, gone)!['title'], isNull);
      expect(
        remote.record(Collections.surprises, 'clock-created')?['title'],
        'Puzle',
      );
      expect(
        f.engine.candidate!.record(Collections.gifts, id)?['title'],
        'Tren',
      );
      expect(await f.queue.entries(), isEmpty);
    },
  );

  for (final phoneNewer in [false, true]) {
    test(
      'slow clock preserves the edited field in the common (mobile stamp: $phoneNewer)',
      () async {
        final truth = DateTime.now();
        final f = await openAt(truth, truth);
        await f.engine.sync();
        await writeWish(f, 'Libro', create: true);
        await f.engine.sync();
        if (phoneNewer) {
          final doc = await f.openRemoteRg4Simple();
          await f.publishRemoteRg4Simple(
            doc.set(
              HlcClock(node: 'aritz-phone', last: doc.maxStamp),
              Collections.wishes,
              'clock-order',
              {'title': 'Bufanda'},
            ),
          );
          await f.engine.sync();
        }
        final published = (await remoteWish(f))!.field('title')!;
        expect(
          published.stamp.node,
          phoneNewer ? 'aritz-phone' : f.engine.auth.deviceId,
        );

        f.time = truth.subtract(const Duration(days: 3));
        await writeWish(f, 'Tren');
        await f.engine.sync();
        final changed = (await remoteWish(f))!.field('title')!;
        expect(changed.value, 'Tren');
        expect(changed.stamp, greaterThan(published.stamp));
        expect(f.engine.activity, WebSyncActivity.idle);
        expect(await f.queue.entries(), isEmpty);
      },
    );
  }

  for (final measureWhileHeld in [false, true]) {
    test(
      'an offline edit recovers with a Date estimate or the saved floor (measured: $measureWhileHeld)',
      () async {
        final truth = DateTime.now();
        final f = await openAt(truth, truth);
        await f.engine.sync();
        await writeWish(f, 'Libro', create: true);
        await f.engine.sync();
        final old = (await remoteWish(f))!.field('title')!.stamp;

        f.transport.serverClock!.observe(200, {});
        f.time = truth.add(const Duration(days: 3, seconds: 10));
        await writeWish(f, 'Tren');
        if (measureWhileHeld) {
          f.advance(const Duration(seconds: 10));
          f.transport.serverTime = truth.add(const Duration(seconds: 20));
          await f.engine.sync();
          expect(f.engine.activity, WebSyncActivity.clockAhead);
        }

        // Simulate sleep with a paused monotonic clock and a corrected wall.
        f.time = truth.add(const Duration(hours: 8));
        f.transport.serverTime = f.time;
        await f.engine.sync();
        final title = (await remoteWish(f))!.field('title')!;
        expect(title.value, 'Tren');
        if (!measureWhileHeld) {
          expect(title.stamp.millis, old.millis);
          expect(title.stamp.counter, old.counter + 1);
        }
        expect(await f.queue.entries(), isEmpty);
        expect(f.engine.setAsideCount, 0);
      },
    );
  }

  test(
    'a new wish made with an expired Date uploads after clock correction',
    () async {
      final truth = DateTime.now();
      final f = await openAt(truth, truth);
      await f.engine.sync();
      f.time = truth.add(const Duration(days: 3));
      expect(f.transport.serverNow, isNull);
      await writeWish(f, 'Tren', create: true);

      f.time = truth.add(const Duration(minutes: 6));
      f.transport.serverTime = f.time;
      await f.engine.sync();
      expect((await remoteWish(f))?['title'], 'Tren');
      expect(f.engine.setAsideCount, 0);
      expect(await f.queue.entries(), isEmpty);
    },
  );

  test('a dated follow-up uploads with the undated wish it edits', () async {
    final truth = DateTime.now();
    final f = await openAt(truth, truth);
    await f.engine.sync();
    f.time = truth.add(const Duration(days: 3));
    expect(f.transport.serverNow, isNull);
    await writeWish(f, 'Tren', create: true);

    f.time = truth.add(const Duration(minutes: 6));
    f.transport.serverTime = f.time;
    f.transport.serverClock!.observe(200, {'date': HttpDate.format(f.time)});
    await writeWish(f, 'Muñeca');
    await f.engine.sync();
    expect((await remoteWish(f))?['title'], 'Muñeca');
    expect(await f.queue.entries(), isEmpty);
    expect(f.engine.setAsideCount, 0);
  });

  test(
    'a wish saved after an offline clock correction survives reload',
    () async {
      final truth = DateTime.now();
      final f = await openAt(truth.add(const Duration(days: 3)), truth);
      await f.engine.sync();
      expect(f.engine.activity, WebSyncActivity.clockAhead);
      f.time = truth.add(const Duration(minutes: 6));
      expect(f.transport.serverNow, isNull);
      await writeWish(f, 'Tren', create: true);

      f.engine.stop();
      f.vault.lock();
      await f.vault.unlock('123456');
      f.transport.serverTime = f.time;
      f.openEngine(uploadNow: () => f.time);
      addTearDown(f.engine.stop);
      await f.engine.sync();
      expect((await remoteWish(f))?['title'], 'Tren');
      expect(await f.queue.entries(), isEmpty);
      expect(f.engine.setAsideCount, 0);
    },
  );

  test(
    'a correct offline stamp survives two syncs with the wall clock ahead',
    () async {
      final truth = DateTime.now();
      final f = await openAt(truth, truth);
      await f.engine.sync();
      f.advance(const Duration(minutes: 6));
      expect(f.transport.serverNow, isNull);
      await writeWish(f, 'Tren', create: true);
      final original = (await f.queue.entries()).single.delta.maxStamp;

      f.time = f.time.add(const Duration(days: 3));
      f.transport.serverTime = truth.add(const Duration(minutes: 7));
      await f.engine.sync();
      expect(f.engine.activity, WebSyncActivity.clockAhead);
      f.advance(const Duration(minutes: 1));
      await f.engine.sync();
      expect(f.engine.activity, WebSyncActivity.clockAhead);

      f.time = truth.add(const Duration(minutes: 10));
      f.transport.serverTime = f.time;
      await f.engine.sync();
      final title = (await remoteWish(f))!.field('title')!;
      expect(title.value, 'Tren');
      expect(title.stamp, original);
      expect(await f.queue.entries(), isEmpty);
      expect(f.engine.setAsideCount, 0);
    },
  );

  test('slow clock with its own latest stamp can add another wish', () async {
    final truth = DateTime.now().add(const Duration(days: 5));
    final f = await openAt(truth, truth);
    await f.engine.sync();
    await writeWish(f, 'Libro', create: true);
    await f.engine.sync();
    expect((await remoteWish(f))?['title'], 'Libro');

    f.time = truth.subtract(const Duration(days: 4));
    await writeWish(f, 'Tren', id: 'clock-second', create: true);
    await f.engine.sync();
    expect((await remoteWish(f, 'clock-second'))?['title'], 'Tren');
    expect(f.engine.activity, WebSyncActivity.idle);
    expect(await f.queue.entries(), isEmpty);
  });

  test(
    'an edit after correcting the clock wins over the previous queued edit',
    () async {
      final truth = DateTime.now();
      final f = await openAt(truth.add(const Duration(days: 3)), truth);
      await f.engine.sync();
      await writeWish(f, 'Libro', create: true);
      await f.engine.sync();
      expect(f.engine.activity, WebSyncActivity.clockAhead);
      expect(f.transport.putCommonCalls, 0);

      f.time = truth.add(const Duration(seconds: 30));
      await writeWish(f, 'Tren');
      expect(
        f.engine.publicDoc?.record(Collections.wishes, 'clock-order')?['title'],
        'Tren',
      );
      await f.engine.sync();
      expect((await remoteWish(f))?['title'], 'Tren');
      expect(f.engine.activity, WebSyncActivity.idle);
      expect(await f.queue.entries(), isEmpty);
      expect(f.transport.putCommonCalls, 1);
    },
  );

  test(
    'a network cut before the clock hold does not delay edits after correction',
    () async {
      final truth = DateTime.now();
      final f = await openAt(truth.add(const Duration(days: 3)), truth);
      f.transport.beforeGetListReturns = (_) async {
        f.transport.beforeGetListReturns = null;
        throw const SyncTransportException(SyncFailure.network, 'cut');
      };
      await f.engine.requestSync();
      expect(f.engine.activity, WebSyncActivity.offline);
      f.advance(const Duration(seconds: 6));
      f.transport.serverTime = truth.add(const Duration(seconds: 6));
      await f.engine.sync();
      expect(f.engine.activity, WebSyncActivity.clockAhead);
      await writeWish(f, 'Libro', create: true);
      f.time = f.transport.serverTime!;
      await f.engine.sync();
      expect((await remoteWish(f))?['title'], 'Libro');
      expect(f.engine.activity, WebSyncActivity.idle);
      expect(await f.queue.entries(), isEmpty);
    },
  );

  test('Date protects a clock already a year ahead at startup', () async {
    final truth = DateTime.now();
    final f = await openAt(truth.add(const Duration(days: 365)), truth);
    await f.engine.sync();
    await writeWish(f, 'Libro', create: true);
    await f.engine.sync();
    expect(f.engine.activity, WebSyncActivity.clockAhead);
    expect(await remoteWish(f), isNull);
    expect(await f.queue.entries(), hasLength(1));
    expect(f.transport.putCommonCalls, 0);
    f.time = truth;
    await f.engine.sync();
    expect((await remoteWish(f))?['title'], 'Libro');
    expect(await f.queue.entries(), isEmpty);
    expect(f.transport.putCommonCalls, 1);
  });

  test(
    'a future Date does not authorize stamps beyond the local bound',
    () async {
      final wall = DateTime.now().add(const Duration(hours: 1));
      final f = await openAt(wall, wall.add(const Duration(days: 365)));
      await f.engine.sync();
      final before = f.engine.publicDoc!;
      final after = withClock(
        Clock.fixed(wall.add(const Duration(days: 3))),
        () => before.set(
          f.engine.newPublicClock(),
          Collections.recipients,
          'leo',
          {'colorIndex': 5},
        ),
      );
      await f.engine.save(before, after);
      await f.engine.sync();
      final remote = (await f.openRemoteRg4Simple())
          .record(Collections.recipients, 'leo')!
          .field('colorIndex')!;
      expect(remote.value, 5);
      expect(
        remote.stamp.millis,
        lessThanOrEqualTo(wall.add(kMaxHlcDrift).millisecondsSinceEpoch),
      );
      expect(await f.queue.entries(), isEmpty);
    },
  );

  test(
    'Retry-After keeps its duration when the wall clock is corrected',
    () async {
      final truth = DateTime.now();
      final f = await openAt(truth.add(const Duration(days: 3)), truth);
      await f.engine.sync();
      await writeWish(f, 'Libro', create: true);
      f.transport.beforeGetListReturns = (_) async {
        f.transport.beforeGetListReturns = null;
        throw const SyncTransportException(
          SyncFailure.rateLimited,
          'wait',
          retryAfter: Duration(seconds: 90),
        );
      };
      await expectLater(
        f.engine.sync(),
        throwsA(isA<SyncTransportException>()),
      );
      final readCount = f.transport.getListValidators.length;
      expect(f.transport.putCommonCalls, 0);
      f.time = truth;
      await f.engine.sync();
      expect(f.transport.getListValidators, hasLength(readCount));
      f.advance(const Duration(seconds: 89));
      f.transport.serverTime = f.time;
      await f.engine.sync();
      expect(f.transport.getListValidators, hasLength(readCount));
      f.advance(const Duration(seconds: 1));
      f.transport.serverTime = f.time;
      await f.engine.sync();
      expect(f.transport.putCommonCalls, 1);
      expect((await remoteWish(f))?['title'], 'Libro');
      expect(await f.queue.entries(), isEmpty);
      expect(f.engine.activity, WebSyncActivity.idle);
    },
  );

  test('a lost PUT followed by a clock change confirms once and preserves the next edit', () async {
    final truth = DateTime.now();
    final f = await openAt(truth, truth);
    await f.engine.sync();
    await writeWish(f, 'Libro', create: true);
    f.transport.loseResponseOnNextPutCommon = true;
    await f.engine.requestSync();
    expect(f.transport.putCommonCalls, 1);
    expect(await f.queue.entries(), hasLength(1));
    expect(f.engine.activity, WebSyncActivity.offline);

    f.advance(const Duration(seconds: 6));
    f.transport.serverTime = f.time;
    f.time = f.time.subtract(const Duration(days: 3));
    await f.engine.sync();
    expect((await remoteWish(f))?['title'], 'Libro');
    expect(f.transport.putCommonCalls, 1);
    expect(await f.queue.entries(), isEmpty);
    await writeWish(f, 'Tren');
    await f.engine.sync();
    expect((await remoteWish(f))?['title'], 'Tren');
    expect(f.transport.putCommonCalls, 2);
    expect(await f.queue.entries(), isEmpty);
  });

  test(
    'the clock hold polls conditionally and shows offline after a failed read',
    () async {
      final truth = DateTime.now();
      final f = await openAt(truth.add(const Duration(days: 3)), truth);
      await f.engine.sync();
      expect(f.engine.activity, WebSyncActivity.clockAhead);
      final version = f.engine.version;
      f.transport.getListValidators.clear();
      await writeWish(f, 'Libro', create: true);
      await f.engine.requestSync();
      await f.engine.requestSync();
      expect(f.transport.getListValidators, isEmpty);

      f.advance(const Duration(seconds: 16));
      f.transport.beforeGetListReturns = (_) async {
        f.transport.beforeGetListReturns = null;
        throw const SyncTransportException(SyncFailure.network, 'cut');
      };
      await f.engine.requestSync();
      expect(f.transport.getListValidators, [version]);
      expect(f.engine.activity, WebSyncActivity.offline);

      f.advance(const Duration(seconds: 6));
      f.transport.serverTime = truth.add(const Duration(seconds: 22));
      await f.engine.requestSync();
      expect(f.transport.getListValidators, [version, version]);
      expect(f.engine.activity, WebSyncActivity.clockAhead);

      f.time = f.transport.serverTime!;
      await f.engine.sync();
      expect(f.transport.getListValidators, [version, version, version, null]);
      expect(f.engine.activity, WebSyncActivity.idle);
      expect((await remoteWish(f))?['title'], 'Libro');
    },
  );

  test('clock hold spaces out repeated forbidden reads and recovers', () async {
    final truth = DateTime.now();
    final held = truth.add(const Duration(days: 3));
    final f = await openAt(held, truth);
    await f.engine.sync();
    expect(f.engine.activity, WebSyncActivity.clockAhead);
    await writeWish(f, 'Libro', create: true);

    final events = StreamController<SyncEvent>();
    f.transport.events = events.stream;
    addTearDown(() => unawaited(events.close()));
    final outer = Zone.current;
    final timers = FakeAsync();
    const interval = Duration(seconds: 15);
    final delays = <Duration>[];
    Completer<void>? nextPoll;
    Future<void> run(Future<void> Function() body) => runZoned(
      body,
      zoneSpecification: ZoneSpecification(
        createTimer: (_, parent, zone, delay, callback) {
          if (delay > interval) {
            return parent.createTimer(zone, delay, callback);
          }
          delays.add(delay);
          nextPoll?.complete();
          nextPoll = null;
          return timers.run((_) => Timer(delay, zone.bindCallback(callback)));
        },
      ),
    );

    await run(() => f.engine.start(afterUnlock: true));
    events.add(const SyncOpenEvent());
    events.add(SyncHelloEvent(f.engine.version));
    await outer.run(() => Future<void>.delayed(Duration.zero));
    f.transport.getListValidators.clear();
    f.transport.beforeGetListReturns = (_) async {
      throw const V2ForbiddenException('forbidden_role');
    };

    f.advance(interval + const Duration(seconds: 1));
    await run(f.engine.requestSync);
    expect(f.transport.getListValidators, hasLength(1));
    expect(delays.last, interval);
    f.advance(interval);
    final rescheduled = nextPoll = Completer<void>();
    timers.elapse(interval);
    await outer.run(
      () => rescheduled.future.timeout(const Duration(seconds: 5)),
    );
    expect(f.transport.getListValidators, hasLength(2));
    expect(delays.last, interval);
    f.transport.beforeGetListReturns = null;
    f.time = truth.add(interval * 3);
    f.transport.serverTime = f.time;
    f.elapsed += interval;
    timers.elapse(interval);
    // Join the automatic read and let its publish and receipt finish.
    await f.engine.requestSync();
    expect(f.engine.activity, WebSyncActivity.idle);
    expect((await remoteWish(f))?['title'], 'Libro');
    expect(await f.queue.entries(), isEmpty);
  });

  test('a slow wall clock preserves an existing gift edited through FamilyController', () async {
    final truth = DateTime.now();
    final f = await openAt(truth, truth);
    await f.engine.sync();
    final container = ProviderContainer(
      retry: familyRetry,
      overrides: [familyStoreProvider.overrideWithValue(f.familyStore)],
    );
    addTearDown(container.dispose);
    await container.read(familyControllerProvider.future);
    final controller = container.read(familyControllerProvider.notifier);
    await withClock(Clock.fixed(f.time), () async {
      expect(
        await controller.upsertGift(
          const Gift(
            id: 'clock-gift',
            title: 'Libro',
            recipientId: 'leo',
            status: GiftStatus.idea,
            rawStatus: 'idea',
            surprise: false,
            year: 2026,
          ),
        ),
        isTrue,
      );
    });
    await f.engine.sync();
    final old = (await f.openRemoteRg4Simple()).record(
      Collections.surprises,
      'clock-gift',
    )!;
    expect(old['status'], 'idea');

    f.time = truth.subtract(const Duration(days: 3));
    await withClock(Clock.fixed(f.time), () async {
      await controller.reloadStoredCandidate();
      expect(
        await controller.setGiftStatus('clock-gift', GiftStatus.bought),
        isTrue,
      );
    });
    await f.engine.sync();
    final updated = (await f.openRemoteRg4Simple()).record(
      Collections.surprises,
      'clock-gift',
    )!;
    expect(updated['status'], 'bought');
    expect(
      updated.field('status')!.stamp,
      greaterThan(old.field('status')!.stamp),
    );
    expect(await f.queue.entries(), isEmpty);
  });

  test(
    'undo remains available for a gift deleted during a clock hold',
    () async {
      final truth = DateTime.now();
      final f = await openAt(truth, truth);
      final doc = await f.openRemoteRg4Simple();
      await f.publishRemoteRg4Simple(
        doc.set(
          HlcClock(node: 'aritz-phone', last: doc.maxStamp),
          Collections.surprises,
          'clock-undo',
          {
            'recipientId': 'leo',
            'title': 'Libro',
            'year': 2026,
            'status': 'idea',
            'surprise': true,
          },
        ),
      );
      await f.engine.sync();
      f.time = truth.add(const Duration(days: 3));
      await f.engine.sync();
      final container = ProviderContainer(
        retry: familyRetry,
        overrides: [familyStoreProvider.overrideWithValue(f.familyStore)],
      );
      addTearDown(container.dispose);
      await container.read(familyControllerProvider.future);
      final controller = container.read(familyControllerProvider.notifier);
      await withClock(Clock.fixed(f.time), () async {
        expect(await controller.deleteGiftWithUndo('clock-undo'), isTrue);
        await f.engine.sync();
        expect(f.engine.activity, WebSyncActivity.clockAhead);
        expect(f.transport.putCommonCalls, 0);
        expect(
          f.engine.candidate!.record(Collections.gifts, 'clock-undo'),
          isNull,
        );
      });
      final deleteStamp = (await f.queue.entries()).single.delta.maxStamp!;
      expect(f.engine.publicStamp, deleteStamp);

      f.time = truth.add(const Duration(seconds: 2));
      f.transport.serverTime = f.time;
      await writeWish(f, 'Tren', create: true);
      expect(
        (await f.queue.entries()).last.delta.maxStamp,
        greaterThan(deleteStamp),
      );
      await f.engine.sync();
      expect(f.engine.activity, WebSyncActivity.idle);
      expect(f.transport.putCommonCalls, 1);
      expect((await remoteWish(f))?['title'], 'Tren');
      expect(await f.engine.undoGiftDelete('clock-undo'), isTrue);
      await f.engine.sync();
      expect(await f.queue.entries(), isEmpty);
      expect(
        (await f.openRemoteRg4Simple())
            .record(Collections.surprises, 'clock-undo')
            ?.isDeleted,
        isFalse,
      );
      expect(f.transport.putCommonCalls, 1);
    },
  );

  for (final reload in [false, true]) {
    test(
      'RG 4 holds edits when opened three days ahead (reload: $reload)',
      () async {
        final f = _Rg4Fixture();
        await f.setUp(startInRg4: true);
        final correctTime = DateTime.now();
        var wall = correctTime.add(const Duration(days: 3));
        f.transport.serverTime = correctTime;
        f.engine.stop();
        f.openEngine(uploadNow: () => wall);
        addTearDown(() => f.engine.stop());
        await f.engine.sync();
        expect(f.engine.activity, WebSyncActivity.clockAhead);
        final initial = await f.openRemoteRg4Simple();
        final putCount = f.transport.putCommonCalls;

        final before = f.engine.candidate!;
        final futureClock = HlcClock(
          node: f.engine.auth.deviceId,
          last: Hlc(
            millis: wall.millisecondsSinceEpoch,
            counter: 0,
            node: f.engine.auth.deviceId,
          ),
        );
        final after = before.set(futureClock, Collections.gifts, 'clock-gift', {
          'recipientId': 'leo',
          'title': 'Bufanda',
          'year': 2026,
          'status': 'idea',
          'archived': false,
          'surprise': false,
        });
        await f.engine.save(before, after);
        final wish = await withClock(
          Clock.fixed(wall),
          () => f.engine.createOwnWish(
            const VisibleWishPatch(title: 'Libro', year: 2026),
            id: 'clock-wish',
          ),
        );
        expect(wish.ok, isTrue);
        await f.engine.sync();
        expect(f.engine.activity, WebSyncActivity.clockAhead);
        expect(f.transport.putCommonCalls, putCount);
        expect((await f.queue.entries()).length, 2);

        if (reload) {
          f.engine.stop();
          f.vault.lock();
          await f.vault.unlock('123456');
          f.transport.serverClock!.observe(200, {});
          f.openEngine(uploadNow: () => wall);
          expect(f.engine.activity, WebSyncActivity.clockAhead);
          await f.engine.sync();
          expect(f.engine.activity, WebSyncActivity.clockAhead);
          expect(f.transport.putCommonCalls, putCount);
        }

        final phoneChange = initial.set(
          HlcClock(node: 'aritz-phone', last: initial.maxStamp),
          Collections.recipients,
          'aritz',
          {'colorIndex': 5},
        );
        await f.publishRemoteRg4Simple(phoneChange);
        await f.engine.sync();
        expect(f.transport.putCommonCalls, putCount);
        expect(
          f.engine.candidate!.record(
            Collections.recipients,
            'aritz',
          )?['colorIndex'],
          5,
        );

        wall = correctTime;
        await f.engine.sync();
        expect(f.engine.activity, WebSyncActivity.idle);
        expect(await f.queue.entries(), isEmpty);
        final remote = await f.openRemoteRg4Simple();
        final gift =
            remote.record(Collections.gifts, 'clock-gift') ??
            remote.record(Collections.surprises, 'clock-gift');
        expect(gift?['title'], 'Bufanda');
        expect(
          remote.record(Collections.wishes, 'clock-wish')?['title'],
          'Libro',
        );
        expect(
          remote.maxStamp!.millis,
          lessThan(wall.add(kMaxHlcDrift).millisecondsSinceEpoch),
        );
        expect(
          f.engine.newPublicClock().now().millis,
          lessThan(wall.add(kMaxHlcDrift).millisecondsSinceEpoch),
        );
        await f.engine.sync();
        expect(f.transport.putCommonCalls, putCount + 1);
      },
    );

    test('RG 4 sends after three days asleep (reload: $reload)', () async {
      final f = _Rg4Fixture();
      await f.setUp(startInRg4: true);
      var wall = DateTime.now();
      f.transport.serverTime = wall;
      f.engine.stop();
      final activities = <WebSyncActivity>[];
      void openEngine() => f.openEngine(
        uploadNow: () => wall,
        onChanged: () => activities.add(f.engine.activity),
      );
      openEngine();
      addTearDown(() => f.engine.stop());
      await f.engine.sync();
      final puts = f.transport.putCommonCalls;
      f.transport.getListValidators.clear();

      wall = wall.add(const Duration(days: 3));
      f.transport.serverTime = wall;
      if (reload) {
        f.engine.stop();
        f.vault.lock();
        await f.vault.unlock('123456');
        f.transport.serverClock!.observe(200, {});
        openEngine();
        await f.engine.sync(); // The unlock flow opens the list before editing.
      }

      final wish = await withClock(
        Clock.fixed(wall),
        () => f.engine.createOwnWish(
          const VisibleWishPatch(title: 'Libro', year: 2026),
          id: 'after-sleep',
        ),
      );
      expect(wish.ok, isTrue);
      await f.engine.sync();
      expect(f.engine.activity, WebSyncActivity.idle);
      expect(f.transport.putCommonCalls, puts + 1);
      expect(f.transport.getListValidators, [if (reload) null, null, null]);
      expect(activities, isNot(contains(WebSyncActivity.clockAhead)));
      expect(await f.queue.entries(), isEmpty);
      expect(
        (await f.openRemoteRg4Simple()).record(
          Collections.wishes,
          'after-sleep',
        )?['title'],
        'Libro',
      );
    });
  }

  test('RG 4 refreshes Date if the tab sleeps after the read', () async {
    final f = _Rg4Fixture();
    await f.setUp(startInRg4: true);
    var wall = DateTime.now();
    f.transport.serverTime = wall;
    f.engine.stop();
    f.openEngine(uploadNow: () => wall);
    addTearDown(f.engine.stop);
    await f.engine.sync();
    final puts = f.transport.putCommonCalls;
    final version = f.transport.version;
    f.transport.getListValidators.clear();

    f.transport.beforeGetListReturns = (_) async {
      f.transport.beforeGetListReturns = null;
      wall = wall.add(const Duration(days: 3));
      f.transport.serverTime = wall;
    };
    expect(
      (await f.engine.createOwnWish(
        const VisibleWishPatch(title: 'Libro', year: 2026),
        id: 'after-read',
      )).ok,
      isTrue,
    );
    await f.engine.sync();
    expect(f.engine.activity, WebSyncActivity.idle);
    expect(f.transport.putCommonCalls, puts + 1);
    expect(f.transport.getListValidators, [null, version, null]);
    expect(await f.queue.entries(), isEmpty);
  });

  for (final hasDate in [false, true]) {
    test(
      hasDate ? 'RG 4 sends with a slow clock' : 'RG 4 sends without Date',
      () async {
        final f = _Rg4Fixture();
        await f.setUp(startInRg4: true);
        final correct = DateTime.now();
        var wall = correct;
        f.transport.serverTime = hasDate ? correct : null;
        f.engine.stop();
        f.openEngine(uploadNow: () => wall);
        addTearDown(f.engine.stop);
        await f.engine.sync();
        final puts = f.transport.putCommonCalls;

        wall = correct.add(Duration(days: hasDate ? -3 : 3));
        expect(
          (await withClock(
            Clock.fixed(wall),
            () => f.engine.createOwnWish(
              const VisibleWishPatch(title: 'Libro', year: 2026),
              id: 'wall-offset',
            ),
          )).ok,
          isTrue,
        );
        await f.engine.sync();
        expect(f.engine.activity, WebSyncActivity.idle);
        expect(f.transport.putCommonCalls, puts + 1);
        expect(await f.queue.entries(), isEmpty);
      },
    );
  }

  test('RG 4 uploads undated queued creations even after their stamps become eligible', () async {
    final f = _Rg4Fixture();
    await f.setUp(startInRg4: true);
    final t = DateTime.now();
    f.engine.stop();
    f.time = t.add(const Duration(days: 3));
    f.transport.serverTime = t;
    f.openEngine(uploadNow: () => f.time);
    addTearDown(f.engine.stop);
    await f.engine.sync();
    expect(f.engine.activity, WebSyncActivity.clockAhead);
    final future = HlcClock(
      node: f.engine.auth.deviceId,
      last: Hlc(
        millis: t.add(const Duration(days: 3)).millisecondsSinceEpoch,
        counter: 0,
        node: f.engine.auth.deviceId,
      ),
    );
    for (final name in ['Bufanda', 'Libro']) {
      await f.queue.add(
        FamilyDoc.empty(_kListId).set(future, Collections.gifts, 'nora-gift', {
          'recipientId': 'aritz',
          'title': name,
          'year': 2026,
          'status': 'idea',
          'archived': false,
          'surprise': false,
        }),
        commonV4: true,
        newGifts: {if (name == 'Bufanda') 'nora-gift'},
        giftPeople: {
          'nora-gift': ['aritz'],
        },
      );
    }

    f.time = t.add(const Duration(days: 4));
    f.transport.serverTime = f.time;
    await f.engine.sync();
    expect(f.engine.activity, WebSyncActivity.idle);
    expect(await f.queue.entries(), isEmpty);
    expect(f.engine.setAsideCount, 0);
    final remote = await f.openRemoteRg4Simple();
    final gift = remote.record(Collections.gifts, 'nora-gift');
    expect(gift?['title'], 'Libro');
    expect(
      gift!.field('title')!.stamp.millis,
      lessThan(t.millisecondsSinceEpoch),
    );
    await f.engine.sync();
    expect(f.transport.putCommonCalls, 1);
  });

  test(
    'a 1.0.20 queue repairs against the saved snapshot before the new GET',
    () async {
      final truth = DateTime.now();
      final f = await openAt(truth, truth);
      await f.engine.sync();
      final initial = await f.openRemoteRg4Simple();
      final future = truth.add(const Duration(days: 3)).millisecondsSinceEpoch;
      final old = initial
          .record(Collections.recipients, 'leo')!
          .field('name')!
          .stamp;
      final unseenTime = truth.add(const Duration(minutes: 5));
      final incoming = withClock(
        Clock.fixed(unseenTime),
        () => initial.set(
          HlcClock(node: 'aritz-phone', last: initial.maxStamp),
          Collections.recipients,
          'leo',
          {'colorIndex': 7},
        ),
      );
      final web = HlcClock(
        node: f.engine.auth.deviceId,
        last: Hlc(millis: future, counter: 0, node: f.engine.auth.deviceId),
      );
      // Older queue entries carried neither clock metadata nor a hold flag.
      await f.queue.add(
        FamilyDoc.empty(_kListId)
            .set(web, Collections.recipients, 'leo', {
              'name': 'Leo',
              'colorIndex': 5,
            })
            .set(web, Collections.gifts, 'legacy-new-gift', {
              'recipientId': 'aritz',
              'title': 'Tren',
              'year': 2026,
              'status': 'idea',
              'archived': false,
              'surprise': false,
            }),
        commonV4: true,
        newGifts: const {'legacy-new-gift'},
        giftPeople: const {
          'legacy-new-gift': ['aritz'],
        },
      );
      await f.publishRemoteRg4Simple(incoming);
      f.transport.beforeGetListReturns = (_) async {
        f.transport.beforeGetListReturns = null;
        // The new snapshot arrives before sleep invalidates its Date sample.
        f.time = truth.add(const Duration(minutes: 6));
      };
      await f.engine.sync();
      expect(f.engine.activity, WebSyncActivity.clockAhead);
      f.transport.serverTime = f.time;
      await f.engine.sync();

      final remote = await f.openRemoteRg4Simple();
      final leo = remote.record(Collections.recipients, 'leo')!;
      expect(leo.field('name')!.stamp.millis, old.millis);
      expect(leo.field('name')!.stamp.counter, old.counter + 1);
      expect(leo['colorIndex'], 7);
      expect(
        remote.record(Collections.gifts, 'legacy-new-gift')?['title'],
        'Tren',
      );
      expect(await f.queue.entries(), isEmpty);
      expect(f.engine.setAsideCount, 0);
    },
  );

  test(
    'unlock startup retries a confirmed registry with a missing common key',
    () async {
      final f = _Rg4Fixture();
      await f.setUp(startInRg4: true, mode: CommonKeyMode.epoch);
      addTearDown(f.engine.stop);
      final doc = await f.engine.savedCommon();
      final rotated = await f._makeEpochCandidate(seed: 8);
      f.transport
        ..keyPackages = []
        ..common = await sealCommonEnvelopeV4Epoch(
          doc: doc,
          candidate: rotated,
          writer: f.noraPhoneView.self,
          revision: 2,
          signer: f.noraPhoneKeys,
          purpose: FamilyDocPurpose.sync,
        );
      f.transport.version++;
      await f.engine.sync();
      expect(f.engine.status, WebSyncStatus.confirmed);
      expect(f.engine.commonStatus, RemoteCommonStatus.missingKey);

      f.transport.keyPackages = [
        for (final to in [f.webNoraRec.deviceId, f.aritzPhoneRec.deviceId])
          (await FamilyKeyBundle.seal(
            sender: f.noraPhoneKeys,
            view: f.noraPhoneView,
            syncId: _kSyncId,
            toDevice: to,
            candidate: rotated,
          )).toJson(),
      ];
      f.transport.version++;
      f.transport.getListValidators.clear();
      await f.engine.start(afterUnlock: true);
      expect(f.transport.getListValidators, [null]);
      expect(f.engine.commonStatus, RemoteCommonStatus.opened);
      expect(webCommonKeys(f.vault.opened.data).lastKid, rotated.kid);
    },
  );

  group('RG 4 backup refresh', () {
    late _Rg4Fixture f;
    late _BackupClock clock;
    late StreamController<SyncEvent> events;

    Future<void> setup({CommonKeyMode mode = CommonKeyMode.simple}) async {
      f = _Rg4Fixture();
      clock = _BackupClock();
      events = StreamController<SyncEvent>.broadcast();
      addTearDown(events.close);
      await f.setUp(startInRg4: true, mode: mode);
      f.transport.events = events.stream;
      addTearDown(() => f.engine.stop());
    }

    Future<void> start() async {
      await f.engine.start();
      expect(f.engine.status, WebSyncStatus.confirmed);
      expect(f.engine.familyAccess, WebFamilyAccess.open);
      expect(f.engine.commonHeld, isFalse);
      f.transport.getListValidators.clear();
    }

    FamilyDoc gift(
      FamilyDoc doc,
      HlcClock clock,
      String id,
      String person, {
      bool secret = false,
    }) =>
        doc.set(clock, secret ? Collections.surprises : Collections.gifts, id, {
          'recipientId': person,
          'title': 'Libro',
          'status': 'idea',
          'year': 2026,
          'archived': false,
          'surprise': secret,
        });

    test(
      '304 preserves the projection and box without opening the vault',
      () async {
        await setup();
        await clock.run(() async {
          await start();
          await f.engine.sync();
          expect(f.transport.getListValidators, [null]);
          f.transport.getListValidators.clear();
          final version = f.engine.version;
          final open = f.vault.opened;
          final projection = f.engine.personView;
          final candidate = f.engine.candidate;
          final opens = f.crypto.opens;
          final commonReads = f.engine.savedCommonReads;
          var writes = 0;
          f.store.beforeWrite = () => writes++;

          await clock.refresh();
          expect(f.transport.getListValidators, [version]);
          expect(f.crypto.opens, opens);
          expect(f.engine.savedCommonReads, commonReads);
          expect(writes, 0);
          expect(f.vault.opened, same(open));
          expect(f.engine.personView, same(projection));
          expect(f.engine.candidate, same(candidate));
        });
      },
    );

    test(
      '200 installs one response and keeps deletions and own surprises hidden',
      () async {
        await setup();
        await clock.run(() async {
          var doc = await f.openRemoteRg4Simple();
          final edits = HlcClock(node: 'aritz-phone', last: doc.maxStamp);
          doc = gift(doc, edits, 'old', 'aritz');
          await f.publishRemoteRg4Simple(doc);
          await start();
          final version = f.engine.version;
          expect(
            f.engine.candidate!.record(Collections.gifts, 'old'),
            isNotNull,
          );

          doc = doc.delete(edits, Collections.gifts, 'old');
          doc = gift(doc, edits, 'own-secret', 'nora', secret: true);
          doc = gift(doc, edits, 'other-secret', 'leo', secret: true);
          await f.publishRemoteRg4Simple(doc, revision: 3);
          await clock.refresh();

          expect(f.transport.getListValidators, [version]);
          expect(f.engine.version, version + 1);
          expect(
            f.engine.personView!.doc.record(
              Collections.surprises,
              'other-secret',
            ),
            isNotNull,
          );
          expect(
            f.engine.personView!.doc.record(
              Collections.surprises,
              'own-secret',
            ),
            isNull,
          );
          expect(f.engine.candidate!.record(Collections.gifts, 'old'), isNull);
          final installed = await f.engine.savedCommon();
          expect(installed.record(Collections.gifts, 'old')?.isDeleted, isTrue);
          expect(
            installed.record(Collections.surprises, 'own-secret'),
            isNotNull,
          );
        });
      },
    );

    test('a conditional 401 disconnects and clears protected data', () async {
      await setup();
      await clock.run(() async {
        final doc = await f.openRemoteRg4Simple();
        await f.publishRemoteRg4Simple(
          gift(
            doc,
            HlcClock(node: 'aritz-phone', last: doc.maxStamp),
            'private',
            'leo',
            secret: true,
          ),
        );
        await start();
        final version = f.engine.version;
        expect(
          f.engine.personView!.doc.record(Collections.surprises, 'private'),
          isNotNull,
        );
        f.transport.rejectListCredential = true;

        await clock.refresh(expectNext: false);
        expect(f.transport.getListValidators, [version]);
        expect(f.engine.familyAccess, WebFamilyAccess.revoked);
        expect(f.engine.personView, isNull);
        expect(f.engine.candidate, isNull);
        expect(f.vault.status, VaultStatus.disconnected);
      });
    });

    test(
      'a protected session uses a full read after it loses its pairing mobile',
      () async {
        await setup();
        await clock.run(() async {
          await start();
          final version = f.engine.version;
          f.transport.devices = [
            for (final device in f.transport.devices)
              if (device.deviceId == f.noraPhoneRec.deviceId)
                V2Device(deviceId: device.deviceId, revoked: true)
              else
                device,
          ];
          f.transport.version++;
          await clock.refresh();
          expect(f.transport.getListValidators, [version]);
          expect(f.engine.familyAccess, WebFamilyAccess.revoked);
          expect(f.engine.personView, isNull);

          f.transport.getListValidators.clear();
          await clock.refresh();
          expect(f.transport.getListValidators, [null]);
          expect(f.engine.personView, isNull);
        });
      },
    );

    for (final concurrent in [false, true]) {
      test(
        'backup publishes a queued edit (concurrent: $concurrent)',
        () async {
          await setup();
          await clock.run(() async {
            await start();
            final version = f.engine.version;
            final before = f.engine.candidate!;
            final after = gift(
              before,
              f.engine.newPublicClock(),
              'local',
              'aritz',
            );
            final entered = Completer<void>();
            final release = Completer<void>();
            if (concurrent) {
              f.transport.beforeGetListReturns = (validator) async {
                f.transport.beforeGetListReturns = null;
                entered.complete();
                await release.future;
              };
            } else {
              await f.familyStore.saveDoc(after);
            }
            final refresh = clock.refresh();
            if (concurrent) {
              try {
                await entered.future.timeout(const Duration(seconds: 5));
                await f.familyStore.saveDoc(after);
              } finally {
                release.complete();
              }
            }
            await refresh;

            final requests = f.transport.getListValidators;
            if (concurrent) {
              expect(requests.first, version);
              expect(requests.skip(1), everyElement(isNull));
            } else {
              expect(requests, [null, null]);
            }
            expect(f.transport.putCommonCalls, 1);
            expect(await f.queue.entries(), isEmpty);
            final remote = await f.openRemoteRg4Simple();
            expect(
              remote.record(Collections.gifts, 'local')?['title'],
              'Libro',
            );
          });
        },
      );
    }

    test(
      'the complete path repairs a linked giver from a conditional 200',
      () async {
        await setup();
        await clock.run(() async {
          await start();
          final version = f.engine.version;
          final doc = await f.openRemoteRg4Simple();
          final stale = doc.set(
            HlcClock(node: 'aritz-phone', last: doc.maxStamp),
            Collections.givers,
            'linked',
            {
              'name': 'Nora',
              'colorIndex': 9,
              'householdPays': true,
              'archived': false,
              Giver.recipientIdField: 'aritz',
            },
          );
          await f.publishRemoteRg4Simple(stale);
          await clock.refresh();
          expect(f.transport.getListValidators, [version, null]);
          expect(f.transport.putCommonCalls, 1);
          final remote = await f.openRemoteRg4Simple();
          expect(remote.record(Collections.givers, 'linked')?['name'], 'Aritz');
          expect(await f.queue.entries(), isEmpty);
          f.transport.getListValidators.clear();
          await clock.refresh();
          expect(f.transport.getListValidators, [version + 2]);
          expect(f.transport.putCommonCalls, 1);
        });
      },
    );

    test('a conditional 200 opens the new epoch candidate', () async {
      await setup(mode: CommonKeyMode.epoch);
      await clock.run(() async {
        await start();
        final version = f.engine.version;
        final doc = await f.engine.savedCommon();
        final next = gift(
          doc,
          HlcClock(node: 'nora-phone', last: doc.maxStamp),
          'rotated',
          'aritz',
        );
        final removed = f.aritzPhoneRec.deviceId;
        final change = await revokeDevice(
          registry: f.registry,
          view: f.noraPhoneView,
          myKeys: f.noraPhoneKeys,
          deviceId: removed,
        );
        final view = await change.registry.viewFor(
          me: f.noraPhoneRec.deviceId,
          mySigningKey: f.noraPhoneKeys.publicKeys.signing,
          livePeople: f.noraPhoneView.livePeople,
          rules: IdentityRules.common4,
        );
        expect(view.epoch, greaterThan(f.noraPhoneView.epoch));
        final rotated = await FamilyCandidate.generate(
          view,
          keys: f.noraPhoneKeys,
          syncId: _kSyncId,
        );
        final package = await FamilyKeyBundle.seal(
          sender: f.noraPhoneKeys,
          view: view,
          syncId: _kSyncId,
          toDevice: f.webNoraRec.deviceId,
          candidate: rotated,
        );
        f.transport
          ..registry = change.registry.toJson()
          ..devices = [
            for (final device in f.transport.devices)
              if (device.deviceId == removed)
                V2Device(deviceId: removed, revoked: true, commonFormat: 4)
              else
                device,
          ]
          ..keyPackages = [package.toJson()]
          ..common = await sealCommonEnvelopeV4Epoch(
            doc: next,
            candidate: rotated,
            writer: view.self,
            revision: version + 1,
            signer: f.noraPhoneKeys,
            purpose: FamilyDocPurpose.sync,
          );
        f.transport.version++;

        await clock.refresh();
        expect(f.transport.getListValidators, [version]);
        expect(f.engine.commonStatus, RemoteCommonStatus.opened);
        expect(f.engine.commonHeld, isFalse);
        expect(webCommonKeys(f.vault.opened.data).lastKid, rotated.kid);
        expect(
          f.engine.candidate!.record(Collections.gifts, 'rotated')?['title'],
          'Libro',
        );
      });
    });

    test('hidden tabs skip backups and resume with a full read', () async {
      await setup();
      var visible = true;
      f.openEngine(isVisible: () => visible);
      await clock.run(() async {
        await start();
        visible = false;
        f.engine.suspend();
        await clock.refresh(expectNext: false);
        expect(f.transport.getListValidators, isEmpty);

        visible = true;
        await f.engine.resume();
        expect(f.transport.getListValidators, [null]);
        f.transport.getListValidators.clear();
        await clock.refresh();
        expect(f.transport.getListValidators, [f.engine.version]);
      });
    });
  });

  test(
    'mailbox PUT and removal explicitly use the current common format',
    () async {
      final bodies = <Map<String, Object?>>[];
      final client = SyncV2Client(
        base: Uri.parse('https://example.test'),
        sendRequest: (method, uri, {body, headers = const {}}) async {
          expect(method, 'PUT');
          expect(uri.path, '/v2/lists/$_kSyncId/slots/leo/web-nora');
          expect(headers['If-Match'], '"7"');
          bodies.add(Map<String, Object?>.from(body as Map));
          return SyncResponse(200, const {
            'etag': '"8"',
          }, Uint8List.fromList('{"version":8}'.codeUnits));
        },
      );
      final auth = V2Auth(
        syncId: _kSyncId,
        deviceId: 'web-nora',
        credential: Uint8List(32),
      );
      await client.putWebSlot(
        auth,
        version: 7,
        personId: 'leo',
        commonFormat: 1,
        data: Uint8List.fromList([1, 2, 3]),
      );
      await client.putWebSlot(
        auth,
        version: 7,
        personId: 'leo',
        commonFormat: 2,
        data: null,
      );
      expect(bodies, [
        {'data': 'AQID', 'commonFormat': 1},
        {'data': null, 'commonFormat': 2},
      ]);
    },
  );

  test('offline private creation and edit survive conversion and a lost PUT response', () async {
    final f = _Rg4Fixture();
    await f.setUp();
    await f.familyStore.acceptRg4PrivacyNotice();
    final initial = await f.engine.savedCommon();
    final clock = HlcClock(node: 'web-nora', last: initial.maxStamp);
    final created = FamilyDoc.empty(_kListId)
        .set(clock, Collections.gifts, 'g-late', {
          'recipientId': 'leo',
          'title': 'Initial',
          'status': 'idea',
          'year': 2026,
          'archived': false,
          'surprise': true,
        });
    final updated = created.set(clock, Collections.gifts, 'g-late', {
      'title': 'Edited',
    });
    final ids = [
      await f.queue.add(
        created,
        inboxPerson: 'leo',
        newGifts: const {'g-late'},
        giftPeople: const {
          'g-late': ['leo'],
        },
      ),
      await f.queue.add(
        webDelta(created, updated),
        inboxPerson: 'leo',
        giftPeople: const {
          'g-late': ['leo'],
        },
      ),
    ];
    await f.publishRemoteRg4Simple(initial, revision: 2);
    f.transport.loseResponseOnNextPutCommon = true;
    await expectLater(f.engine.sync(), throwsA(isA<SyncTransportException>()));
    final pending = await f.queue.entries();
    expect(pending.map((e) => e.id), orderedEquals(ids));
    expect(
      pending.every((e) => e.commonV4 && e.migrationSource != null),
      isTrue,
    );
    expect(
      (await f.openRemoteRg4Simple()).record(
        Collections.surprises,
        'g-late',
      )?['title'],
      'Edited',
    );

    f.advance(const Duration(seconds: 10));
    await f.engine.sync();
    expect(await f.queue.entries(), isEmpty);
    final marks = await f.vault.crypto.open(
      (await f.store.read()).current!.marks!,
      f.vault.opened.key,
      f.vault.opened.header,
      'blocked',
    ) as Map;
    final acks = marks['acks'] as Map;
    for (final entry in pending) {
      expect(
        acks[entry.id],
        allOf(
          containsPair('sourceId', entry.migrationSource!['sourceId']),
          containsPair('revision', entry.queueRevision),
          containsPair('sha256', entry.migrationSource!['sha256']),
          containsPair('version', f.transport.version),
        ),
      );
    }
  });

  test('a change set aside before the cut never holds it back, and a move goes out after it', () async {
    final f = _Rg4Fixture();
    await f.setUp();
    await f.familyStore.acceptRg4PrivacyNotice();
    final initial = await f.engine.savedCommon();
    final clock = HlcClock(node: 'aritz-phone', last: initial.maxStamp);
    final remote = initial.set(clock, Collections.surprises, 's-moved', {
      'recipientId': 'leo',
      'title': 'Microscopio',
      'status': 'idea',
      'year': 2026,
      'archived': false,
      'surprise': true,
    });
    final aside = await f.queue.add(
      FamilyDoc.empty(_kListId)
          .set(clock, Collections.gifts, 's-moved', {'recipientId': 'aritz'}),
      giftPeople: const {
        's-moved': ['leo', 'aritz'],
      },
      setAside: true,
    );
    // Nobody can answer for a change that never leaves this browser.
    final other = await f.queue.add(
      FamilyDoc.empty(_kListId)
          .set(clock, Collections.gifts, 'other', {'title': 'Edit'}),
      giftPeople: const {
        'other': ['leo'],
      },
      setAside: true,
    );
    await f.engine.sync();
    expect(f.engine.setAsideCount, 2);
    final declared = f.transport.inventories['web-nora']!.inventory.entries;
    expect(declared, isEmpty);
    expect((await f.queue.entries()).map((e) => e.id), [aside, other]);

    await f.publishRemoteRg4Simple(remote, revision: 2);
    await f.engine.sync();
    final after = await f.openRemoteRg4Simple();
    expect(after.record(Collections.surprises, 's-moved')!.isDeleted, isTrue);
    final moved = [
      for (final collection in [Collections.gifts, Collections.surprises])
        for (final record in after.recordsIn(collection))
          if (record['title'] == 'Microscopio')
            (collection, record['recipientId']),
    ];
    // Aritz shows their gifts in this family.
    expect(moved, [(Collections.gifts, 'aritz')]);
    expect(f.engine.setAsideCount, 1);
    expect((await f.queue.entries()).map((e) => e.id), [other]);
  });

  test('late return with no authenticated mailbox result keeps the sent revision pending', () async {
    final f = _Rg4Fixture();
    await f.setUp();
    final initial = await f.engine.savedCommon();
    final clock = HlcClock(node: 'web-nora', last: initial.maxStamp);
    final id = await f.queue.add(
      FamilyDoc.empty(_kListId).set(clock, Collections.gifts, 'g-sent', {
        'recipientId': 'leo',
        'title': 'Sent while offline',
        'status': 'idea',
        'year': 2026,
        'archived': false,
        'surprise': true,
      }),
      inboxPerson: 'leo',
      newGifts: const {'g-sent'},
    );
    await f.vault.saveData({
      ...f.vault.opened.data,
      kWebRg4PrivacyAcceptedField: true,
      kWebInboxField: encodeWebInboxHistory({
        'leo': [
          WebInboxRecord(epoch: 1, revision: 3, ids: {id}),
        ],
      }),
    });
    f.engine.stop();
    f.vault.lock();
    await f.publishRemoteRg4Simple(initial, revision: 2);
    await f.vault.unlock('123456');
    f.openEngine();

    await f.engine.sync();
    expect(f.transport.putCommonCalls, 0);
    expect((await f.queue.entries()).single.id, id);
    expect((await f.queue.entries()).single.commonV4, isFalse);
    expect(f.vault.opened.data, contains(kWebInboxField));
    expect(
      (await f.openRemoteRg4Simple()).record(Collections.surprises, 'g-sent'),
      isNull,
    );
  });

  test(
    'Undo committed immediately before the cutover transaction stays undone',
    () async {
      final f = _Rg4Fixture();
      await f.setUp();
      await f.familyStore.acceptRg4PrivacyNotice();
      final initial = await f.engine.savedCommon();
      final clock = HlcClock(node: 'web-nora', last: initial.maxStamp);
      final remote = initial.set(clock, Collections.surprises, 's-undo', {
        'recipientId': 'leo',
        'title': 'Gift',
        'year': 2026,
        'status': 'idea',
        'archived': false,
        'surprise': true,
      });
      final due = f.time.add(const Duration(seconds: 5));
      await f.queue.add(
        FamilyDoc.empty(_kListId).delete(clock, Collections.gifts, 's-undo'),
        inboxPerson: 'leo',
        giftPeople: const {
          's-undo': ['leo'],
        },
        undoGiftId: 's-undo',
        publishAfter: due,
      );
      f.queue.beforeRewrite = () async {
        expect(await f.queue.undoGiftDelete('s-undo', f.time), isTrue);
      };
      await f.publishRemoteRg4Simple(remote, revision: 2);
      await f.engine.sync();
      f.time = due.add(const Duration(seconds: 1));
      await f.engine.sync();
      expect(await f.queue.entries(), isEmpty);
      expect(f.transport.putCommonCalls, 0);
      expect(
        (await f.openRemoteRg4Simple())
            .record(Collections.surprises, 's-undo')
            ?.isDeleted,
        isFalse,
      );
    },
  );

  test('hidden gift IDs and queued edits with stale permissions cannot be published', () async {
    final f = _Rg4Fixture();
    await f.setUp(startInRg4: true);
    final initial = await f.openRemoteRg4Simple();
    final clock = HlcClock(node: 'nora-phone', last: initial.maxStamp);
    Map<String, Object?> gift(String person) => {
      'recipientId': person,
      'title': 'Gift',
      'year': 2026,
      'status': 'idea',
      'archived': false,
      'surprise': true,
    };
    final remote = initial
        .set(clock, Collections.surprises, 's-hidden', gift('nora'))
        .set(clock, Collections.gifts, 'g-stale', {
          ...gift('leo'),
          'surprise': false,
        });
    await f.publishRemoteRg4Simple(remote, revision: 2);
    await f.engine.sync();
    final visible = f.engine.candidate!;
    await expectLater(
      f.engine.save(
        visible,
        visible.set(
          f.engine.newPublicClock(),
          Collections.gifts,
          's-hidden',
          gift('leo'),
        ),
      ),
      throwsA(isA<WebOperationException>()),
    );
    expect(await f.queue.entries(), isEmpty);

    await f.engine.save(
      visible,
      visible.set(f.engine.newPublicClock(), Collections.gifts, 'g-stale', {
        'title': 'Offline edit',
      }),
    );
    // The full common now contains another recipient for the same ID.
    final switched = remote.set(clock, Collections.gifts, 'g-stale', {
      'recipientId': 'nora',
    });
    await f.publishRemoteRg4Simple(switched, revision: 3);
    await f.engine.sync();
    expect(f.transport.putCommonCalls, 0);
    // It is dropped like the edit of a deleted gift: saying anything else would
    // give away that the gift is now for the person of this browser.
    expect(await f.queue.entries(), isEmpty);
    expect(
      (await f.openRemoteRg4Simple()).record(
        Collections.gifts,
        'g-stale',
      )?['title'],
      'Gift',
    );
  });

  test('direct RG 4 join waits for durable privacy acceptance before a full common PUT', () async {
    final f = _Rg4Fixture();
    await f.setUp(startInRg4: true, acceptPrivacy: false);
    await f.engine.sync();
    final initial = await f.openRemoteRg4Simple();
    final clock = HlcClock(node: 'nora-phone', last: initial.maxStamp);
    final remote = initial.set(clock, Collections.surprises, 's-hidden', {
      'recipientId': 'nora',
      'title': 'Hidden',
      'year': 2026,
      'status': 'idea',
      'archived': false,
      'surprise': true,
    });
    await f.publishRemoteRg4Simple(remote, revision: 2);
    await f.engine.sync();
    expect(f.familyStore.rg4PrivacyNoticeRequired, isTrue);
    final before = f.engine.candidate!;
    await f.engine.save(
      before,
      before.set(f.engine.newPublicClock(), Collections.recipients, 'leo', {
        'colorIndex': 3,
      }),
    );
    await f.engine.sync();
    expect(await f.queue.entries(), hasLength(1));
    expect(f.transport.putCommonCalls, 0);
    await f.familyStore.acceptRg4PrivacyNotice();
    f.engine.stop();
    f.vault.lock();
    await f.vault.unlock('123456');
    f.openEngine();
    await f.engine.sync();
    expect(f.familyStore.rg4PrivacyNoticeRequired, isFalse);
    expect(await f.queue.entries(), isEmpty);
    expect(f.transport.putCommonCalls, 1);
    expect(
      (await f.openRemoteRg4Simple()).record(
        Collections.surprises,
        's-hidden',
      )?['title'],
      'Hidden',
    );
  });

  test('before cutover: privacy notice gates capability 4, publishes signed inventory and answers webQueue contribution request', () async {
    final f = _Rg4Fixture();
    await f.setUp(startInRg4: false);

    // Before acceptance: notice required (even without surprises), capability 4 NOT announced.
    expect(f.engine.rg4PrivacyNoticeAccepted, isFalse);
    expect(f.engine.rg4PrivacyNoticeRequired, isTrue);
    expect(f.familyStore.rg4PrivacyNoticeRequired, isTrue);
    await f.engine.sync();
    expect(f.transport.announcedFormats, isNot(contains(4)));
    expect(f.transport.inventories, isEmpty);

    // Queue a legacy webQueue entry before cutover.
    final clock = HlcClock(node: 'web-nora');
    final delta = FamilyDoc.empty(_kListId).set(
      clock,
      Collections.gifts,
      'g-queued',
      {'recipientId': 'leo', 'title': 'Monopatin'},
    );
    final entryId = await f.queue.add(
      delta,
      inboxPerson: 'leo',
      newGifts: const {'g-queued'},
      giftPeople: const {
        'g-queued': ['leo'],
      },
    );

    // Accept privacy notice -> announces capability 4 and publishes signed inventory.
    await f.familyStore.acceptRg4PrivacyNotice();
    expect(f.engine.rg4PrivacyNoticeAccepted, isTrue);
    expect(f.engine.rg4PrivacyNoticeRequired, isFalse);
    await f.engine.sync();
    expect(f.transport.announcedFormats, contains(4));
    final signedInv = f.transport.inventories['web-nora'];
    expect(signedInv, isNotNull);
    expect(signedInv!.inventory.entries, hasLength(1));
    final invEntry = signedInv.inventory.entries.single;
    expect(invEntry.id, entryId);
    expect(invEntry.kind, 'webQueue');
    expect(invEntry.personId, 'leo');

    // Finalizer requests this webQueue entry -> web seals and uploads contribution!
    final sourceRef = V2MigrationSourceRef.fromDescriptor(
      signedInv.inventory.descriptor(invEntry),
    );
    V2MigrationRequest requestFrom(String record) => V2MigrationRequest(
      source: sourceRef,
      requestId: _kRequestId,
      requestedBy: 'aritz-phone',
      requestedByRecord: record,
      assignedTo: 'web-nora',
      assignedRecord: f.webNoraRec.digest,
    );
    f.transport.requests.add(requestFrom(f.noraPhoneRec.digest));
    f.transport.version++;
    await f.engine.sync();
    expect(f.transport.contributionAttempts, isEmpty);
    f.transport.requests[0] = requestFrom(f.aritzPhoneRec.digest);
    f.transport.version++;
    f.transport.failNextContribution = true;
    await expectLater(f.engine.sync(), throwsA(isA<SyncTransportException>()));
    final original = f.transport.contributionAttempts.single.toJson();
    f.engine.stop();
    f.vault.lock();
    await f.vault.unlock('123456');
    f.openEngine();
    await f.engine.sync();
    expect(f.transport.contributionAttempts, hasLength(2));
    expect(f.transport.contributionAttempts.last.toJson(), original);
    final contribution = f.transport.contributions[sourceRef.sourceId];
    expect(contribution, isNotNull);
    final expectedHeader = LegacyContributionHeader(
      listId: _kListId,
      syncId: _kSyncId,
      requestId: _kRequestId,
      sourceId: sourceRef.sourceId,
      sourceRevision: sourceRef.revision,
      sourceSha256: sourceRef.sha256,
      from: 'web-nora',
      fromRecord: f.webNoraRec.digest,
      mode: CommonKeyMode.simple,
    );
    final opened = await contribution!.open(
      expected: expectedHeader,
      record: f.webNoraRec,
      commonSecret: f.familyKey.bytes,
    );
    expect(opened.records['delta'], isA<Map>());
  });

  test('before cutover: a browser the service does not count in yet still opens after a reload', () async {
    final f = _Rg4Fixture();
    await f.setUp(startInRg4: false);
    await f.familyStore.acceptRg4PrivacyNotice();
    f.transport.migrationDenied = 'migration_not_authorized';
    await f.engine.sync();
    expect(f.transport.migrationReads, greaterThan(0));

    // Reload: a new engine over the same vault, with the PIN.
    f.engine.stop();
    f.vault.lock();
    await f.vault.unlock('123456');
    f.openEngine();
    await f.engine.sync();
    expect(f.engine.status, WebSyncStatus.confirmed);
    expect(f.transport.inventories, isEmpty);

    // Once the service counts it in, the inventory goes out.
    f.transport.migrationDenied = null;
    f.transport.version++;
    await f.engine.sync();
    expect(f.transport.inventories['web-nora'], isNotNull);
  });

  test(
    'legacy web reuses its confirmed inventory only in the same session',
    () async {
      final f = _Rg4Fixture();
      await f.setUp(startInRg4: false);
      await f.familyStore.acceptRg4PrivacyNotice();
      f.transport.loseNextInventoryResponse = true;
      await f.engine.sync();
      expect(f.transport.inventoryWrites, 1);
      expect(f.transport.inventories['web-nora']!.inventory.entries, isEmpty);
      final initialReads = f.transport.migrationReads;
      expect(initialReads, greaterThanOrEqualTo(2));
      await f.engine.sync();
      expect(f.transport.migrationReads, initialReads);
      expect(f.transport.inventoryWrites, 1);

      final id = await f.queue.add(
        FamilyDoc.empty(_kListId).set(
          HlcClock(node: 'web-nora'),
          Collections.gifts,
          'g-inventory',
          {'title': 'A surprise'},
        ),
        inboxPerson: 'leo',
      );
      await f.engine.sync();
      expect(f.transport.inventoryWrites, 2);
      expect(
        f.transport.inventories['web-nora']!.inventory.entries.single.id,
        id,
      );

      await f.queue.ack(id, confirmation: f.transport.version);
      await f.engine.sync();
      expect(f.transport.inventoryWrites, 3);
      expect(f.transport.inventories['web-nora']!.inventory.entries, isEmpty);
      final confirmedReads = f.transport.migrationReads;
      await f.engine.sync();
      expect(f.transport.migrationReads, confirmedReads);

      f.engine.stop();
      f.vault.lock();
      await f.vault.unlock('123456');
      f.openEngine();
      await f.engine.sync();
      expect(f.transport.migrationReads, confirmedReads + 1);
      expect(f.transport.inventoryWrites, 3);
    },
  );

  test(
    'legacy web republishes a stale inventory after a remote version change',
    () async {
      final f = _Rg4Fixture();
      await f.setUp(startInRg4: false);
      await f.familyStore.acceptRg4PrivacyNotice();
      await f.engine.sync();
      const owner = 'web-nora';
      final initial = f.transport.inventories[owner]!.inventory;
      final reads = f.transport.migrationReads;
      expect(initial.entries, isEmpty);
      expect(f.transport.inventoryWrites, 1);
      await f.engine.sync();
      expect(f.transport.migrationReads, reads);

      f.transport.staleInventories.add(owner);
      f.transport.version++;
      await f.engine.sync();
      expect(f.transport.migrationReads, greaterThan(reads));
      expect(f.transport.inventoryWrites, 2);
      expect(f.transport.staleInventories, isEmpty);
      final republished = f.transport.inventories[owner]!.inventory;
      expect(republished.revision, greaterThan(initial.revision));
      expect(republished.entries, isEmpty);
      final confirmedReads = f.transport.migrationReads;
      await f.engine.sync();
      expect(f.transport.migrationReads, confirmedReads);
      expect(f.transport.inventoryWrites, 2);
    },
  );

  test(
    'inventory includes undoable encrypted sources, not the set aside ones',
    () async {
      final f = _Rg4Fixture();
      await f.setUp();
      final initial = await f.engine.savedCommon();
      final clock = HlcClock(node: 'web-nora', last: initial.maxStamp);
      final delta = FamilyDoc.empty(_kListId)
          .set(clock, Collections.gifts, 'g-inventory', {'title': 'Pending'});
      final ids = [
        await f.queue.add(delta, kind: PendingKind.privateScope),
        await f.queue.add(delta, inboxPerson: 'leo', setAside: true),
        await f.queue.add(
          delta,
          inboxPerson: 'leo',
          undoGiftId: 'g-inventory',
          publishAfter: f.time.add(const Duration(minutes: 1)),
        ),
      ];
      await f.familyStore.acceptRg4PrivacyNotice();
      await f.engine.sync();
      final inventory = f.transport.inventories['web-nora']!.inventory;
      // The unclassified one was set aside by the first reading of the queue.
      expect(inventory.entries.map((entry) => entry.id), [ids.last]);
      for (final entry in inventory.entries) {
        f.transport.requests.add(
          V2MigrationRequest(
            source: V2MigrationSourceRef.fromDescriptor(
              inventory.descriptor(entry),
            ),
            requestId: _kRequestId,
            requestedBy: 'aritz-phone',
            requestedByRecord: f.aritzPhoneRec.digest,
            assignedTo: 'web-nora',
            assignedRecord: f.webNoraRec.digest,
          ),
        );
      }
      await f.engine.sync();
      expect(f.transport.contributionAttempts, isEmpty);
      expect(
        (await f.queue.entries()).map((entry) => entry.id),
        orderedEquals(ids),
      );
      f.engine.stop();
    },
  );

  test('RG 4 simple mode: preserves hidden foreign surprises/plans/tombstones, emits zero signal on hidden changes for Nora, and publishes web edits directly', () async {
    final f = _Rg4Fixture();
    final phoneClock = HlcClock(node: 'aritz-phone');
    var initial = FamilyDoc.empty(_kListId)
        .set(phoneClock, Collections.meta, 'protocol', {
          'protocol': kSyncProtocolV2,
        })
        .set(phoneClock, Collections.recipients, 'aritz', {
          'name': 'Aritz',
          'colorIndex': 0,
          'archived': false,
        })
        .set(phoneClock, Collections.recipients, 'nora', {
          'name': 'Nora',
          'colorIndex': 1,
          'archived': false,
        })
        .set(phoneClock, Collections.recipients, 'leo', {
          'name': 'Leo',
          'colorIndex': 2,
          'archived': false,
        })
        .set(phoneClock, Collections.policies, 'aritz', {
          'hideOwnGifts': false,
          'rev': 1,
        })
        .set(phoneClock, Collections.policies, 'leo', {
          'hideOwnGifts': true,
          'rev': 1,
        })
        .set(phoneClock, Collections.policies, 'nora', {
          'hideOwnGifts': true,
          'rev': 1,
        })
        // Hidden surprise for Nora (web's own person) + tombstone!
        .set(phoneClock, Collections.surprises, 's-for-nora', {
          'recipientId': 'nora',
          'title': 'Anillo secreto',
          'status': 'idea',
          'year': 2026,
          'archived': false,
          'surprise': true,
        })
        .delete(phoneClock, Collections.surprises, 's-dead-nora')
        .set(phoneClock, Collections.wishes, 'w-nora', {
          'recipientId': 'nora',
          'authorPersonId': 'nora',
          'title': 'Camara',
          'suggested': false,
          'year': 2026,
        })
        .set(phoneClock, Collections.wishPlans, 'p-for-nora', {
          'recipientId': 'nora',
          'sourceWishId': 'w-nora',
          'claimantPersonId': 'aritz',
          'title': 'Camara',
          'status': 'decided',
        })
        .set(phoneClock, Collections.wishes, 'w-leo', {
          'recipientId': 'leo',
          'authorPersonId': 'leo',
          'title': 'Bicicleta',
          'suggested': false,
          'year': 2026,
        });

    await f.setUp(startInRg4: true, initialDoc: initial);
    await f.engine.sync();

    expect(f.engine.isCommonV4, isTrue);
    expect(f.familyStore.isCommonV4, isTrue);
    expect(f.engine.secrets.isOpen, isTrue);
    expect(f.engine.secrets.state, WebSecretsState.open);
    expect(f.familyStore.personView, isNotNull);
    expect(f.familyStore.personView!.hasApprovedIdentity, isTrue);
    // Nora's own surprise and wish plan are strictly invisible in PersonView & WebFamilyStore!
    expect(
      f.familyStore.personView!.doc.record(Collections.surprises, 's-for-nora'),
      isNull,
    );
    expect(
      f.familyStore.personView!.doc.record(Collections.wishPlans, 'p-for-nora'),
      isNull,
    );
    expect(f.engine.wishPlanRows('nora'), isEmpty);
    final loaded = (await f.familyStore.load())!;
    expect(loaded.doc.record(Collections.gifts, 's-for-nora'), isNull);

    // Aritz adds another hidden surprise for Nora -> ZERO visible signal (onChanged not fired!).
    final countBeforeHidden = f.changedCount;
    initial = initial.set(phoneClock, Collections.surprises, 's-for-nora-2', {
      'recipientId': 'nora',
      'title': 'Bolso secreto',
      'status': 'bought',
      'year': 2026,
      'archived': false,
      'surprise': true,
    });
    await f.publishRemoteRg4Simple(initial, revision: 2);
    await f.engine.sync();
    expect(f.changedCount, countBeforeHidden);

    // Aritz adds a visible surprise for Leo -> DOES fire onChanged!
    initial = initial.set(phoneClock, Collections.surprises, 's-for-leo', {
      'recipientId': 'leo',
      'title': 'Lego',
      'status': 'idea',
      'year': 2026,
      'archived': false,
      'surprise': true,
    });
    await f.publishRemoteRg4Simple(initial, revision: 3);
    await f.engine.sync();
    expect(f.changedCount, greaterThan(countBeforeHidden));
    expect(
      f.engine.candidate!.record(Collections.gifts, 's-for-leo')!['title'],
      'Lego',
    );

    // Web creates a new surprise for Leo (goes to Collections.surprises),
    // a public gift for Aritz (hideOwnGifts: false -> Collections.gifts),
    // an own wish for Nora, and claims Leo's wish directly into RG 4!
    final beforeEdit = f.engine.candidate!;
    final webClock = f.engine.newPublicClock();
    final afterEdit = beforeEdit
        .set(webClock, Collections.gifts, 'g-leo-new', {
          'recipientId': 'leo',
          'title': 'Patinete',
          'status': 'idea',
          'year': 2026,
          'archived': false,
          'surprise': true,
        })
        .set(webClock, Collections.gifts, 'g-aritz-pub', {
          'recipientId': 'aritz',
          'title': 'Libro',
          'status': 'idea',
          'year': 2026,
          'archived': false,
          'surprise': false,
        });
    await f.familyStore.saveDoc(afterEdit);
    final ownWish = await f.engine.createOwnWish(
      const VisibleWishPatch(title: 'Tetera', year: 2026),
      id: 'w-nora-2',
    );
    expect(ownWish.ok, isTrue);
    final claim = await f.engine.claimWish('w-leo', planId: 'p-leo-nora');
    expect(claim.ok, isTrue);
    final editedPlan = await f.engine.editPlan(
      'leo',
      'p-leo-nora',
      const PrivatePlanPatch(store: 'Tienda', status: GiftStatus.bought),
    );
    expect(editedPlan.ok, isTrue);
    expect(f.engine.wishPlanRows('leo').single.plans, hasLength(1));

    await f.engine.sync();
    expect(f.transport.putWebSlotCalls, 0);
    expect(await f.queue.entries(), isEmpty);

    // Verify remote RG 4 common has ALL web edits in exact collections AND
    // preserved ALL hidden foreign surprises, plans, and tombstones untouched!
    final remote = await f.openRemoteRg4Simple();
    expect(
      remote.record(Collections.surprises, 'g-leo-new')!['title'],
      'Patinete',
    );
    expect(remote.record(Collections.gifts, 'g-leo-new'), isNull);
    expect(remote.record(Collections.gifts, 'g-aritz-pub')!['title'], 'Libro');
    expect(remote.record(Collections.wishes, 'w-nora-2')!['title'], 'Tetera');
    expect(
      remote.record(Collections.wishPlans, 'p-leo-nora')!['claimantPersonId'],
      'nora',
    );
    expect(
      remote.record(Collections.wishPlans, 'p-leo-nora')!['store'],
      'Tienda',
    );
    // Release the plan directly in RG 4 -> tombstoned in Collections.wishPlans!
    final released = await f.engine.releasePlan('leo', 'p-leo-nora');
    expect(released.ok, isTrue);
    await f.engine.sync();
    expect(
      (await f.openRemoteRg4Simple())
          .record(Collections.wishPlans, 'p-leo-nora')!
          .isDeleted,
      isTrue,
    );
    // Hidden foreign data preserved intact!
    expect(
      remote.record(Collections.surprises, 's-for-nora')!['title'],
      'Anillo secreto',
    );
    expect(
      remote.record(Collections.surprises, 's-for-nora-2')!['title'],
      'Bolso secreto',
    );
    expect(
      remote.record(Collections.surprises, 's-dead-nora')!.isDeleted,
      isTrue,
    );
    expect(
      remote.record(Collections.wishPlans, 'p-for-nora')!['claimantPersonId'],
      'aritz',
    );
  });

  group('RG 4 screen during a read', () {
    for (final change in [
      'identity',
      'identity with hidden tab',
      'pairing phone',
      'permission',
      'refresh',
    ]) {
      test('$change leaves only the permitted projection on screen', () async {
        final f = _Rg4Fixture();
        await f.setUp(startInRg4: true);
        f.engine.stop();
        var visible = true;
        final observed = <(WebFamilyAccess, bool, String, bool)>[];
        (WebFamilyAccess, bool, String, bool) screen() => (
          f.engine.familyAccess,
          f.engine.screenView != null,
          (f.engine.writableSecretPeople.toList()..sort()).join(','),
          f.engine.personView?.doc.record(
                Collections.surprises,
                'secret-leo',
              ) !=
              null,
        );
        f.openEngine(
          isVisible: () => visible,
          onChanged: () => observed.add(screen()),
        );
        addTearDown(f.engine.stop);
        var doc = await f.openRemoteRg4Simple();
        final clock = HlcClock(node: 'aritz-phone', last: doc.maxStamp);
        doc = doc.set(clock, Collections.surprises, 'secret-leo', {
          'recipientId': 'leo',
          'title': 'Tren',
          'status': 'idea',
          'year': 2026,
          'surprise': true,
        });
        await f.publishRemoteRg4Simple(doc);
        await f.engine.sync();
        expect(screen(), (WebFamilyAccess.open, true, 'aritz,leo', true));
        observed.clear();

        final remote = f.transport;
        if (change.startsWith('identity')) {
          remote.registry = (await changePerson(
            registry: f.registry,
            view: f.noraPhoneView,
            myKeys: f.noraPhoneKeys,
            personId: 'leo',
          )).registry.toJson();
        } else if (change == 'pairing phone') {
          remote.devices = [
            for (final device in remote.devices)
              if (device.deviceId == f.noraPhoneRec.deviceId)
                V2Device(deviceId: device.deviceId, revoked: true)
              else
                device,
          ];
        } else if (change == 'permission') {
          doc = doc.delete(clock, Collections.recipients, 'nora');
        } else {
          doc = doc.set(clock, Collections.surprises, 'secret-leo', {
            'title': 'Libro',
          });
        }
        await f.publishRemoteRg4Simple(doc, revision: 3);
        final goodCommon = remote.common;
        if (change == 'identity') {
          // The registry can be verified even when the common is unreadable.
          remote.common = Uint8List.fromList(goodCommon);
          remote.common[remote.common.length - 1] ^= 1;
          await expectLater(f.engine.sync(), throwsA(isA<EnvelopeException>()));
          expect(observed.first, (WebFamilyAccess.checking, false, '', false));
          expect(f.engine.personView, isNull);
          remote.common = goodCommon;
        } else {
          final atPersist = Completer<void>();
          final release = Completer<void>();
          f.queue.beforeRewrite = () async {
            atPersist.complete();
            await release.future;
            if (change == 'pairing phone') {
              throw StateError('IndexedDB write failed');
            }
          };
          final syncing = f.engine.sync().then<Object?>(
            (_) => null,
            onError: (Object error) => error,
          );
          await atPersist.future;
          try {
            if (change == 'refresh') {
              expect(screen(), (WebFamilyAccess.open, true, 'aritz,leo', true));
            } else {
              expect(screen().$1, isNot(WebFamilyAccess.open));
              expect(screen().$2, isFalse);
              expect(screen().$3, isEmpty);
              expect(f.engine.personView, isNull);
              expect(f.engine.candidate, isNull);
            }
            if (change == 'identity with hidden tab') {
              visible = false;
              f.engine.suspend();
            }
          } finally {
            release.complete();
            await syncing;
          }
          if (change == 'pairing phone') {
            expect(await syncing, isA<StateError>());
          }
        }
        if (change == 'refresh') {
          expect(observed, isNotEmpty);
          expect(observed.every((view) => view.$2 && view.$4), isTrue);
          expect(
            f.engine.personView!.giftRecord('secret-leo')?['title'],
            'Libro',
          );
          return;
        }
        expect(f.engine.screenView, isNull);
        expect(f.engine.writableSecretPeople, isEmpty);
        expect(f.engine.personView, isNull);
        expect(f.engine.candidate, isNull);
        expect(
          observed.every((view) => !view.$2 && view.$3.isEmpty && !view.$4),
          isTrue,
        );
        visible = true;
        f.advance(const Duration(minutes: 10));
        await f.engine.sync();
        if (change.startsWith('identity')) {
          expect(f.engine.familyAccess, WebFamilyAccess.open);
          expect(f.engine.screenView, isNotNull);
          expect(f.engine.ownPersonId, 'leo');
          expect(f.engine.writableSecretPeople, {'aritz'});
          expect(f.engine.personView!.giftRecord('secret-leo'), isNull);
        } else {
          expect(
            f.engine.familyAccess,
            change == 'permission'
                ? WebFamilyAccess.noPerson
                : WebFamilyAccess.revoked,
          );
          expect(f.engine.screenView, isNull);
          expect(f.engine.personView, isNull);
        }
      });
    }

    test('deleting another person keeps the open editor container', () async {
      final f = _Rg4Fixture();
      await f.setUp(startInRg4: true, acceptPrivacy: false);
      f.engine.stop();
      f.vault.lock();
      var containers = 0;
      var disposals = 0;
      final gate = WebGateController(
        vault: f.vault,
        platform: FakeSessionPlatform(FakeLockHub()),
        transport: () => f.transport,
        createContainer: (_) => containers++,
        disposeContainer: () => disposals++,
      );
      addTearDown(gate.close);
      await gate.initialize();
      await gate.submitPin('123456');
      expect(gate.view, isA<WebGateOpen>());
      final before = (containers, disposals);
      final engine = gate.engine!;
      expect(engine.writableSecretPeople, {'aritz', 'leo'});

      final doc = await f.openRemoteRg4Simple();
      final clock = HlcClock(node: 'aritz-phone', last: doc.maxStamp);
      final renamed = doc.set(clock, Collections.recipients, 'leo', {
        'name': 'Leo',
        'colorIndex': 3,
      });
      await f.publishRemoteRg4Simple(renamed);
      await engine.sync();
      expect((containers, disposals), before);
      await f.publishRemoteRg4Simple(
        renamed.delete(clock, Collections.recipients, 'leo'),
        revision: 3,
      );
      await engine.sync();
      expect(gate.view, isA<WebGateOpen>());
      expect(engine.writableSecretPeople, {'aritz'});
      expect((containers, disposals), before);
    });
  });

  test(
    'RG 4 inherits the pairing mobile and retains its privacy history',
    () async {
      final f = _Rg4Fixture();
      await f.setUp(startInRg4: true);
      addTearDown(f.engine.stop);
      var doc = await f.openRemoteRg4Simple();
      final clock = HlcClock(node: 'aritz-phone', last: doc.maxStamp);
      for (final (person, title) in [('nora', 'Libro'), ('leo', 'Tren')]) {
        doc = doc
            .set(clock, Collections.surprises, 'secret-$person', {
              'recipientId': person,
              'title': title,
              'status': 'idea',
              'year': 2026,
              'surprise': true,
            })
            .set(clock, Collections.wishes, 'wish-$person', {
              'recipientId': person,
              'authorPersonId': person,
              'title': title,
              'suggested': false,
              'year': 2026,
            })
            .set(clock, Collections.wishPlans, 'plan-$person', {
              'recipientId': person,
              'sourceWishId': 'wish-$person',
              'claimantPersonId': 'aritz',
              'title': title,
              'status': 'decided',
            });
      }
      await f.publishRemoteRg4Simple(doc);
      await f.engine.sync();
      final initial = f.familyStore.personView!;
      expect(initial.hasApprovedIdentity, isTrue);
      expect(
        initial.doc.record(Collections.surprises, 'secret-leo'),
        isNotNull,
      );
      expect(initial.doc.record(Collections.wishPlans, 'plan-leo'), isNotNull);

      final oldWish = await f.engine.createOwnWish(
        const VisibleWishPatch(title: 'Libro', year: 2026),
        id: 'queued-nora',
      );
      expect(oldWish.ok, isTrue);
      var registry = (await changePerson(
        registry: f.registry,
        view: f.noraPhoneView,
        myKeys: f.noraPhoneKeys,
        personId: 'leo',
      )).registry;
      final next = registry.records.singleWhere(
        (record) =>
            record.deviceId == f.noraPhoneRec.deviceId && record.seq == 2,
      );
      for (final approved in [false, true]) {
        if (approved) {
          registry = await registry.withVouch(
            await Vouch.create(
              keys: f.aritzPhoneKeys,
              voucher: f.aritzPhoneRec,
              record: next,
            ),
          );
        }
        final phoneView = await registry.viewFor(
          me: f.noraPhoneRec.deviceId,
          mySigningKey: f.noraPhoneKeys.publicKeys.signing,
          livePeople: const {'aritz', 'nora', 'leo'},
        );
        expect(phoneView.selfApproved, approved);
        f.transport.registry = registry.toJson();
        f.transport.version++;
        final beforeChange = f.changedCount;
        await f.engine.sync();
        expect(
          f.changedCount,
          approved ? beforeChange : greaterThan(beforeChange),
        );
        expect(f.engine.familyAccess, WebFamilyAccess.open);
        expect(f.engine.status, WebSyncStatus.confirmed);
        expect(f.engine.ownPersonId, 'leo');
        expect(await f.familyStore.readSelfRecipient(), 'leo');
        expect(f.familyStore.writableSecretPeople, {'aritz'});
        final author = (await f.engine.wishContext())!
            .resolve(_kListId)
            .author!;
        expect(author.personId, 'leo');
        expect(author.deviceId, 'web-nora');

        expect(
          f.engine.screenView!.registry.vouches.any(
            (vouch) => vouch.recordDigest == next.digest,
          ),
          approved,
        );
        final view = f.familyStore.personView!;
        expect(view.ownPeople, containsAll(['nora', 'leo']));
        for (final person in ['nora', 'leo']) {
          expect(
            view.doc.record(Collections.surprises, 'secret-$person'),
            isNull,
          );
          expect(
            view.doc.record(Collections.wishPlans, 'plan-$person'),
            isNull,
          );
          expect(f.engine.wishPlanRows(person), isEmpty);
        }
      }
      f.engine.stop();
      f.vault.lock();
      await f.vault.unlock('123456');
      f.openEngine();
      addTearDown(f.engine.stop);
      await f.engine.sync();
      expect(f.engine.familyAccess, WebFamilyAccess.open);
      expect(f.engine.ownPersonId, 'leo');
      final queued = (await f.queue.entries()).single;
      expect(queued.setAside, isTrue);
      expect(queued.delta.record(Collections.wishes, 'queued-nora'), isNotNull);
      final inheritedWish = await f.engine.createOwnWish(
        const VisibleWishPatch(title: 'Tren', year: 2026),
        id: 'queued-leo',
      );
      expect(inheritedWish.ok, isTrue);
      await f.engine.sync();
      final common = await f.openRemoteRg4Simple();
      expect(common.record(Collections.wishes, 'queued-nora'), isNull);
      expect(
        common.record(Collections.wishes, 'queued-leo')?['authorPersonId'],
        'leo',
      );
      expect(
        peekCommonEnvelopeV4(
          f.transport.common,
          expectedMode: CommonKeyMode.simple,
        ).writer,
        'web-nora',
      );

      // A second mobile can also recognize the web in the signed registry.
      registry = await f.withAnotherNoraPhone(registry, vouchesForWeb: true);
      f.transport.registry = registry.toJson();
      f.transport.devices = [...f.transport.devices, _otherNoraPhone];
      f.transport.version++;
      await f.engine.sync();
      expect(f.engine.status, WebSyncStatus.confirmed);
      expect(f.engine.secrets.state, WebSecretsState.open);
      expect(f.engine.ownPersonId, 'leo');
      expect(f.engine.personView!.ownPeople, containsAll(['nora', 'leo']));
      expect(f.engine.personView!.hasApprovedIdentity, isTrue);
    },
  );

  test('RG 4 closes when the pairing mobile loses its credential', () async {
    final f = _Rg4Fixture();
    await f.setUp(startInRg4: true);
    addTearDown(f.engine.stop);
    await f.engine.sync();
    expect(f.engine.secrets.view?.me, f.noraPhoneRec.deviceId);
    final heldContext = (await f.engine.wishContext())!;

    f.transport.devices = [
      for (final device in f.transport.devices)
        if (device.deviceId == f.noraPhoneRec.deviceId)
          V2Device(deviceId: device.deviceId, revoked: true)
        else
          device,
    ];
    f.transport.version++;
    await f.engine.sync();
    expect(f.engine.view!.member(f.noraPhoneRec.deviceId), isNotNull);
    expect(f.engine.familyAccess, WebFamilyAccess.revoked);
    expect(f.engine.personView, isNull);
    expect(heldContext.resolve(_kListId).ok, isFalse);

    final registry = await f.withAnotherNoraPhone(
      f.registry,
      vouchesForWeb: true,
    );
    f.transport.registry = registry.toJson();
    f.transport.version++;
    await f.engine.sync();
    expect(f.engine.familyAccess, WebFamilyAccess.revoked);

    f.transport.devices = [...f.transport.devices, _otherNoraPhone];
    f.transport.version++;
    await f.engine.sync();
    expect(f.engine.familyAccess, WebFamilyAccess.revoked);
    expect(f.engine.secrets.view, isNull);
    expect(f.engine.personView, isNull);
  });

  test('RG 4 recovers the QR mobile with two other possible roots', () async {
    final f = _Rg4Fixture();
    await f.setUp(startInRg4: true);
    addTearDown(f.engine.stop);
    final registry = await f.withAnotherNoraPhone(
      f.registry,
      vouchesForWeb: true,
    );
    f.transport
      ..registry = registry.toJson()
      ..devices = [...f.transport.devices, _otherNoraPhone];
    f.transport.version++;
    final oldBox = Map<String, Object?>.of(f.vault.opened.data)
      ..remove(kWebPairingMobileField)
      ..['roots'] = [
        rootJson(
          RegistryAnchor(
            deviceId: f.aritzPhoneRec.deviceId,
            signingKey: f.aritzPhoneRec.keys.signing,
          ),
        ),
        rootJson(f.noraPhoneView.anchor),
      ];
    await f.vault.saveData(oldBox);
    await f.engine.sync();
    expect(f.engine.view?.me, 'aritz-phone');
    expect(f.engine.secrets.view?.me, 'nora-phone');
    expect(f.engine.ownPersonId, 'nora');
    final deviceView = await f.familyStore.readDevicePersonView(
      f.engine.candidate!,
    );
    expect(deviceView?.myPerson, 'nora');
    expect(
      f.vault.opened.data[kWebPairingMobileField],
      rootJson(f.noraPhoneView.anchor),
    );
    f.engine.stop();
    f.vault.lock();
    await f.vault.unlock('123456');
    expect(
      f.vault.opened.data[kWebPairingMobileField],
      rootJson(f.noraPhoneView.anchor),
    );
  });

  test(
    'RG 4 asks to pair again when an old box has only a later signed link',
    () async {
      final f = _Rg4Fixture();
      await f.setUp(startInRg4: true);
      final later = await f.withAnotherNoraPhone(
        f.registry,
        vouchesForWeb: true,
      );
      final registry = await DeviceRegistry.fromJsonVerified({
        ...later.toJson(),
        'vouches': [
          for (final vouch in later.vouches)
            if (vouch.deviceId != f.webNoraRec.deviceId ||
                vouch.by != f.noraPhoneRec.deviceId)
              vouch.toJson(),
        ],
      }, anchor: f.noraPhoneView.anchor);
      f.transport
        ..registry = registry.toJson()
        ..devices = [...f.transport.devices, _otherNoraPhone];
      f.transport.version++;
      await f.vault.saveData(
        Map<String, Object?>.of(f.vault.opened.data)
          ..remove(kWebPairingMobileField)
          ..['registryLocal'] = registry.toLocalStoreJson(),
      );
      await f.queue.add(
        FamilyDoc.empty(_kListId).set(
          HlcClock(node: 'web-nora'),
          Collections.givers,
          'aritz',
          {'name': 'Aritz'},
        ),
        commonV4: true,
      );
      final queuedIds = (await f.queue.entries())
          .map((entry) => entry.id)
          .toList();
      f.engine.stop();
      f.vault.lock();
      final gate = WebGateController(
        vault: f.vault,
        platform: FakeSessionPlatform(FakeLockHub()),
        transport: () => f.transport,
        createContainer: (_) => fail('A closed web must not mount the family'),
        disposeContainer: () {},
      );
      addTearDown(gate.close);
      await gate.initialize();
      await gate.submitPin('123456');
      expect(gate.view, isNot(isA<WebGateOpen>()));
      expect(gate.familyAccess, WebFamilyAccess.rePair);
      expect(f.vault.opened.data[kWebPairingMobileField], isNull);
      expect((await f.queue.entries()).map((entry) => entry.id), queuedIds);
      expect(f.transport.putCommonCalls, 0);
      await gate.reconnect();
      expect(
        gate.view,
        isA<WebGateDisconnected>()
            .having((v) => v.confirmErase, 'confirmErase', true)
            .having((v) => v.unsentChanges, 'unsentChanges', queuedIds.length),
      );
      expect(
        (await f.store.read()).current!.entries.keys,
        containsAll(queuedIds),
      );
    },
  );

  for (final mode in CommonKeyMode.values) {
    test(
      'RG 4 ${mode.name} opens once the QR mobile chooses a person',
      () async {
        final f = _Rg4Fixture();
        await f.setUp(startInRg4: true, mode: mode, pairingPerson: null);
        f.engine.stop();
        f.vault.lock();
        WebSyncEngine? mounted;
        final gate = WebGateController(
          vault: f.vault,
          platform: FakeSessionPlatform(FakeLockHub()),
          transport: () => f.transport,
          createContainer: (engine) => mounted = engine,
          disposeContainer: () => mounted = null,
        );
        addTearDown(gate.close);
        await gate.initialize();
        await gate.submitPin('123456');
        expect(gate.view, isA<WebGateLocked>());
        expect(gate.familyAccess, WebFamilyAccess.noPerson);
        final engine = gate.engine!;
        expect(mounted, isNull);
        expect(await engine.wishContext(), isNull);
        expect(engine.secrets.writablePeople, isEmpty);

        final root = await f.registry.viewFor(
          me: f.noraPhoneRec.deviceId,
          mySigningKey: f.noraPhoneRec.keys.signing,
          livePeople: f.noraPhoneView.livePeople,
          rules: IdentityRules.common4,
        );
        final selected = await changePerson(
          registry: f.registry,
          view: root,
          myKeys: f.noraPhoneKeys,
          personId: 'leo',
        );
        f.transport.registry = selected.registry.toJson();
        f.transport.version++;
        await engine.sync();
        expect(gate.view, isA<WebGateOpen>());
        expect(gate.familyAccess, WebFamilyAccess.open);
        expect(gate.familyPersonId, 'leo');
        expect(mounted, same(engine));

        final removed = mode == CommonKeyMode.simple
            ? f.noraPhoneRec.deviceId
            : f.webNoraRec.deviceId;
        f.transport.devices = [
          for (final device in f.transport.devices)
            if (device.deviceId == removed)
              V2Device(deviceId: removed, revoked: true, role: device.role)
            else
              device,
        ];
        f.transport.version++;
        await engine.sync();
        expect(
          gate.view,
          mode == CommonKeyMode.simple
              ? isA<WebGateLocked>()
              : isA<WebGateDisconnected>(),
        );
        expect(gate.familyAccess, WebFamilyAccess.revoked);
        expect(mounted, isNull);
        expect(engine.personView, isNull);
      },
    );
  }

  for (final format in [kSimpleEnvelopeVersion, kFamilyEnvelopeVersion]) {
    test(
      'RG $format asks for reconnection when a mobile only recognizes the web',
      () async {
        final f = _Rg4Fixture();
        await f.setUp();
        addTearDown(f.engine.stop);
        if (format == kFamilyEnvelopeVersion) {
          final opened = await open(
            f.transport.common,
            key: f.familyKey,
            expectedListId: _kListId,
          );
          final candidate = await f._makeEpochCandidate();
          f.transport
            ..keyPackages = [
              (await FamilyKeyBundle.seal(
                sender: f.noraPhoneKeys,
                view: f.noraPhoneView,
                syncId: _kSyncId,
                toDevice: f.webNoraRec.deviceId,
                candidate: candidate,
              )).toJson(),
            ]
            ..common = await sealFamilyEnvelope(
              doc: FamilyDoc.fromJson(opened.doc),
              candidate: candidate,
              writer: f.noraPhoneView.member(f.aritzPhoneRec.deviceId)!,
              revision: 1,
              signer: f.aritzPhoneKeys,
            )
            ..minCommonFormat = format;
        }
        await f.engine.sync();
        expect(f.engine.secrets.state, WebSecretsState.open);

        var registry = (await changePerson(
          registry: f.registry,
          view: f.noraPhoneView,
          myKeys: f.noraPhoneKeys,
          personId: 'leo',
        )).registry;
        final changed = registry.records.singleWhere(
          (r) => r.deviceId == f.noraPhoneRec.deviceId && r.seq == 2,
        );
        registry = await registry.withVouch(
          await Vouch.create(
            keys: f.aritzPhoneKeys,
            voucher: f.aritzPhoneRec,
            record: changed,
          ),
        );
        registry = await f.withAnotherNoraPhone(registry, vouchesForWeb: false);
        f.transport
          ..registry = registry.toJson()
          ..devices = [...f.transport.devices, _otherNoraPhone]
          ..keyPackages = [];
        for (final slots in [
          const <V2SlotRef>[],
          const [
            V2SlotRef(personId: 'leo', deviceId: 'aritz-phone', version: 1),
          ],
        ]) {
          f.transport.slots = slots;
          f.transport.version++;
          await f.engine.sync();
          expect(f.engine.view!.member(f.webNoraRec.deviceId), isNotNull);
          expect(f.engine.secrets.state, WebSecretsState.reconnect);
        }
      },
    );
  }

  test(
    'RG 1 keeps the previous screen identity while a slot download waits',
    () async {
      final f = _Rg4Fixture();
      await f.setUp();
      addTearDown(f.engine.stop);
      await f.engine.sync();
      final screen = f.engine.screenView;
      final history = f.engine.phonePeople;
      expect(screen, isNotNull);
      expect(history, {'nora'});

      final view = f.noraPhoneView;
      final key = SurpriseKey.generate(
        'leo',
        view.epoch,
        audience: view.entitledDevices('leo'),
      );
      final bundle = await KeyBundle.sealSurpriseKeyForOwnWeb(
        sender: f.noraPhoneKeys,
        view: view,
        toDevice: f.webNoraRec.deviceId,
        key: key,
      );
      final entered = Completer<void>();
      final release = Completer<void>();
      f.transport
        ..keyPackages = [bundle.toJson()]
        ..slots = [
          const V2SlotRef(personId: 'leo', deviceId: 'aritz-phone', version: 1),
        ]
        ..beforeGetSlot = () async {
          entered.complete();
          await release.future;
        };
      f.transport.version++;
      final read = f.engine.sync();
      try {
        await entered.future.timeout(const Duration(seconds: 5));
        expect(f.engine.screenView, same(screen));
        expect(f.engine.phonePeople, same(history));
      } finally {
        release.complete();
        await read;
      }
      expect(f.engine.screenView, isNot(same(screen)));
      expect(f.engine.phonePeople, history);
    },
  );

  for (final secondVoucher in [false, true]) {
    test(
      'RG 4 stays closed after the original mobile is removed (another signed link: $secondVoucher)',
      () async {
        final f = _Rg4Fixture();
        await f.setUp(startInRg4: true);
        addTearDown(() => f.engine.stop());
        final initial = await f.openRemoteRg4Simple();
        final clock = HlcClock(node: 'aritz-phone', last: initial.maxStamp);
        const gift = {
          'recipientId': 'leo',
          'title': 'Tren',
          'status': 'idea',
          'surprise': false,
          'year': 2026,
        };
        final doc = initial.set(clock, Collections.gifts, 'ordinary-leo', gift);
        final registry = secondVoucher
            ? await f.withAnotherNoraPhone(f.registry, vouchesForWeb: true)
            : f.registry;
        f.transport.registry = registry.toJson();
        await f.publishRemoteRg4Simple(doc);
        await f.engine.sync();
        expect(
          f.engine.personView!.doc.record(Collections.gifts, 'ordinary-leo'),
          isNotNull,
        );

        final phone = await registry.viewFor(
          me: f.noraPhoneRec.deviceId,
          mySigningKey: f.noraPhoneKeys.publicKeys.signing,
          livePeople: f.noraPhoneView.livePeople,
        );
        final pending = (await changePerson(
          registry: registry,
          view: phone,
          myKeys: f.noraPhoneKeys,
          personId: 'leo',
        )).registry;
        final root = await pending.viewFor(
          me: f.aritzPhoneRec.deviceId,
          mySigningKey: f.aritzPhoneKeys.publicKeys.signing,
          livePeople: f.noraPhoneView.livePeople,
        );
        final removed = (await revokeDevice(
          registry: pending,
          view: root,
          myKeys: f.aritzPhoneKeys,
          deviceId: f.noraPhoneRec.deviceId,
        )).registry;
        // Keep an older recognition by Aritz, but simulate the bounded registry
        // dropping the vouch signed by the removed phone. The second Nora
        // phone, if present, still vouches in the registry without a credential.
        final recognized = await removed.withVouch(
          await Vouch.create(
            keys: f.aritzPhoneKeys,
            voucher: f.aritzPhoneRec,
            record: f.webNoraRec,
          ),
          anchor: root.anchor,
        );
        final pruned = await DeviceRegistry.fromJsonVerified({
          ...recognized.toJson(),
          'vouches': [
            for (final vouch in recognized.vouches)
              if (vouch.recordDigest != f.webNoraRec.digest ||
                  vouch.by != f.noraPhoneRec.deviceId)
                vouch.toJson(),
          ],
        }, anchor: root.anchor);
        f.engine.stop();
        await f.vault.saveData({
          ...f.vault.opened.data,
          'roots': [rootJson(root.anchor)],
          'registryLocal': pruned.toLocalStoreJson(),
        });
        f.openEngine();
        f.transport
          ..registry = pruned.toJson()
          ..devices = [
            for (final device in f.transport.devices)
              if (device.deviceId != f.noraPhoneRec.deviceId) device,
          ];
        f.transport.version++;
        await f.engine.sync();
        expect(f.engine.view?.me, f.aritzPhoneRec.deviceId);
        expect(f.engine.familyAccess, WebFamilyAccess.revoked);
        expect(f.engine.personView, isNull);
        expect(await f.familyStore.load(), isNull);

        await f.publishRemoteRg4Simple(
          doc.set(clock, Collections.gifts, 'late-ordinary-leo', gift),
          revision: 3,
        );
        await f.engine.sync();
        expect(
          (await f.engine.savedCommon()).record(
            Collections.gifts,
            'late-ordinary-leo',
          ),
          isNotNull,
        );
        expect(f.engine.personView, isNull);
      },
    );
  }

  test(
    'RG 4 PIN unlock keeps the family covered after removing the QR mobile',
    () async {
      final f = _Rg4Fixture();
      await f.setUp(startInRg4: true);
      var doc = await f.openRemoteRg4Simple();
      final clock = HlcClock(node: 'aritz-phone', last: doc.maxStamp);
      Map<String, Object?> gift(String person) => {
        'recipientId': person,
        'title': 'Tren',
        'status': 'idea',
        'surprise': false,
        'year': 2026,
      };
      doc = doc
          .set(clock, Collections.gifts, 'ordinary-nora', gift('nora'))
          .set(clock, Collections.gifts, 'ordinary-leo', gift('leo'))
          .set(clock, Collections.surprises, 'secret-for-leo', {
            ...gift('leo'),
            'surprise': true,
          })
          .set(clock, Collections.wishPlans, 'plan-for-leo', {
            'recipientId': 'leo',
            'sourceWishId': 'w-leo',
            'claimantPersonId': 'aritz',
            'title': 'Bicicleta',
            'status': 'decided',
          });
      await f.publishRemoteRg4Simple(doc);
      await f.engine.sync();
      final before = f.engine.personView!.doc;
      expect(before.record(Collections.gifts, 'ordinary-leo'), isNotNull);
      expect(before.record(Collections.surprises, 'secret-for-leo'), isNotNull);
      expect(before.record(Collections.wishPlans, 'plan-for-leo'), isNotNull);
      final data = f.vault.opened.data;
      await f.vault.saveData({
        ...data,
        'roots': [rootJson(f.noraPhoneView.anchor)],
      });
      f.engine.stop();
      f.vault.lock();

      final pending = (await changePerson(
        registry: f.registry,
        view: f.noraPhoneView,
        myKeys: f.noraPhoneKeys,
        personId: 'leo',
      )).registry;
      final reviewer = await pending.viewFor(
        me: f.aritzPhoneRec.deviceId,
        mySigningKey: f.aritzPhoneKeys.publicKeys.signing,
        livePeople: f.noraPhoneView.livePeople,
      );
      final removal = await revokeDevice(
        registry: pending,
        view: reviewer,
        myKeys: f.aritzPhoneKeys,
        deviceId: f.noraPhoneRec.deviceId,
      );
      f.transport.registry = removal.registry.toJson();
      f.transport.version++;

      WebSyncEngine? unlocked;
      final gate = WebGateController(
        vault: f.vault,
        platform: FakeSessionPlatform(FakeLockHub()),
        transport: () => f.transport,
        createContainer: (engine) => unlocked = engine,
        disposeContainer: () => unlocked = null,
      );
      addTearDown(gate.close);
      await gate.initialize();
      expect(gate.view, isA<WebGateUnlock>());
      await gate.submitPin('123456');
      expect(gate.view, isA<WebGateLocked>());
      expect(gate.familyAccess, WebFamilyAccess.revoked);
      expect(unlocked, isNull);
      expect(gate.engine!.personView, isNull);

      await f.publishRemoteRg4Simple(
        doc.set(clock, Collections.gifts, 'late-ordinary-leo', gift('leo')),
        revision: 3,
      );
      await gate.engine!.sync();
      expect(gate.view, isA<WebGateLocked>());
      expect(gate.engine!.personView, isNull);
    },
  );

  test('RG 4 hidden legacy material does not show a pending edit', () async {
    final f = _Rg4Fixture();
    await f.setUp(startInRg4: true);
    await f.engine.sync();
    final visibleStamp = f.engine.publicStamp;
    await f.queue.add(
      FamilyDoc.empty(_kListId).set(
        HlcClock(node: 'nora-phone', last: visibleStamp),
        Collections.gifts,
        'hidden-for-nora',
        {'recipientId': 'nora', 'title': 'Bufanda'},
      ),
      kind: PendingKind.privateScope,
      inboxPerson: 'nora',
    );
    await f.engine.sync();
    expect(await f.queue.entries(), hasLength(1));
    expect(f.engine.ownChangesUnconfirmed, isFalse);
    expect(f.engine.activity, WebSyncActivity.idle);
    expect(f.engine.setAsideCount, 0);
    final stored = await f.familyStore.load();
    expect(f.familyStore.latestStoredStamp(stored!.doc), visibleStamp);
  });

  test('RG 4 network loss during publish keeps entry until reopened confirmed RG 4 covers it; Undo delete on surprise survives and publishes on expiry', () async {
    final f = _Rg4Fixture();
    final phoneClock = HlcClock(node: 'aritz-phone');
    final initial = FamilyDoc.empty(_kListId)
        .set(phoneClock, Collections.meta, 'protocol', {
          'protocol': kSyncProtocolV2,
        })
        .set(phoneClock, Collections.recipients, 'aritz', {
          'name': 'Aritz',
          'colorIndex': 0,
          'archived': false,
        })
        .set(phoneClock, Collections.recipients, 'nora', {
          'name': 'Nora',
          'colorIndex': 1,
          'archived': false,
        })
        .set(phoneClock, Collections.recipients, 'leo', {
          'name': 'Leo',
          'colorIndex': 2,
          'archived': false,
        })
        .set(phoneClock, Collections.surprises, 's-leo', {
          'recipientId': 'leo',
          'title': 'Tambor',
          'status': 'idea',
          'year': 2026,
          'archived': false,
          'surprise': true,
        });
    await f.setUp(startInRg4: true, initialDoc: initial);
    await f.engine.sync();

    // Network response lost after PUT commits: entry stays in queue until next confirmed GET.
    final before = f.engine.candidate!;
    await f.familyStore.saveDoc(
      before.set(f.engine.newPublicClock(), Collections.gifts, 's-leo', {
        'title': 'Tambor grande',
      }),
    );
    f.transport.loseResponseOnNextPutCommon = true;
    await f.engine.requestSync();
    // Not yet acknowledged before re-reading confirmed RG 4!
    expect(await f.queue.entries(), hasLength(1));
    expect(f.engine.activity, WebSyncActivity.offline);
    expect(f.engine.ownChangesUnconfirmed, isTrue);

    // Next sync re-reads confirmed RG 4 covering the delta and acknowledges without re-PUTting.
    final putsBeforeRecovery = f.transport.putCommonCalls;
    f.advance(const Duration(seconds: 10));
    await f.engine.sync();
    expect(await f.queue.entries(), isEmpty);
    expect(f.engine.ownChangesUnconfirmed, isFalse);
    expect(f.transport.putCommonCalls, putsBeforeRecovery);

    // Undo delete on surprise: hidden immediately, not published before deadline,
    // published to Collections.surprises after expiry!
    final beforeDel = f.engine.candidate!;
    await f.familyStore.saveGiftDeleteIntent(
      beforeDel,
      beforeDel.delete(f.engine.newPublicClock(), Collections.gifts, 's-leo'),
      's-leo',
      const Duration(seconds: 7),
    );
    expect(f.engine.candidate!.record(Collections.gifts, 's-leo'), isNull);
    await f.engine.sync();
    expect(
      (await f.openRemoteRg4Simple())
          .record(Collections.surprises, 's-leo')!
          .isDeleted,
      isFalse,
    );
    f.time = f.time.add(const Duration(seconds: 8));
    await f.engine.sync();
    expect(
      (await f.openRemoteRg4Simple())
          .record(Collections.surprises, 's-leo')!
          .isDeleted,
      isTrue,
    );
    expect(await f.queue.entries(), isEmpty);
  });

  test('cutover from RG 1 to RG 4 reconciles rejected inbox once and publishes unsent inbox to RG 4 surprises', () async {
    final f = _Rg4Fixture();
    await f.setUp(startInRg4: false);
    await f.engine.sync();

    // Queue two legacy inbox entries: one rejected by x[web], one never answered.
    final webClock = HlcClock(node: 'web-nora');
    final rejectedId = await f.queue.add(
      FamilyDoc.empty(_kListId).set(webClock, Collections.gifts, 'g-rej', {
        'recipientId': 'leo',
        'title': 'Rechazado',
      }),
      inboxPerson: 'leo',
      newGifts: const {'g-rej'},
      giftPeople: const {
        'g-rej': ['leo'],
      },
    );
    await f.queue.add(
      FamilyDoc.empty(_kListId).set(webClock, Collections.gifts, 'g-unsent', {
        'recipientId': 'leo',
        'title': 'Sin respuesta',
        'status': 'idea',
        'year': 2026,
        'archived': false,
        'surprise': true,
      }),
      inboxPerson: 'leo',
      newGifts: const {'g-unsent'},
      giftPeople: const {
        'g-unsent': ['leo'],
      },
    );
    await f.vault.saveData({
      ...f.vault.opened.data,
      kWebInboxField: encodeWebInboxHistory({
        'leo': [
          WebInboxRecord(epoch: 1, revision: 1, ids: {rejectedId}),
        ],
      }),
      kWebInboxOutcomesField: encodeWebInboxOutcomes({
        'leo': const [
          WebInboxOutcome(
            phoneDeviceId: 'nora-phone',
            seen: SlotVersion(1, 1),
            rejected: SlotVersion(1, 1),
            wishPlansCapable: true,
          ),
        ],
      }),
    });

    await f.familyStore.acceptRg4PrivacyNotice();
    // Server cuts over to RG 4 simple mode.
    final currentDoc = await f.engine.savedCommon();
    await f.publishRemoteRg4Simple(currentDoc, revision: 2);
    await f.engine.sync();

    expect(f.engine.isCommonV4, isTrue);
    expect(f.transport.putWebSlotCalls, 0);
    expect(f.engine.discardedSecretCount, 1);
    final rejected = (await f.queue.entries()).single;
    expect(rejected.id, rejectedId);
    expect(rejected.setAside, isTrue);

    final remote = await f.openRemoteRg4Simple();
    expect(remote.record(Collections.surprises, 'g-rej'), isNull);
    expect(remote.record(Collections.gifts, 'g-rej'), isNull);
    expect(
      remote.record(Collections.surprises, 'g-unsent')!['title'],
      'Sin respuesta',
    );
    expect(remote.record(Collections.gifts, 'g-unsent'), isNull);

    // Re-syncing never double-counts discardedSecretCount (reconciled once!).
    await f.engine.sync();
    expect(f.engine.discardedSecretCount, 1);
  });

  test(
    'RG 4 epoch: a retirement survives the capability announcement and reopen',
    () async {
      final f = _Rg4Fixture();
      await f.setUp(startInRg4: true, mode: CommonKeyMode.epoch);
      const otherWeb = V2Device(
        deviceId: 'web-aritz',
        revoked: false,
        role: 'web',
        approvedBy: 'aritz-phone',
        commonFormat: 4,
      );
      final otherRecord = await DeviceRecord.create(
        keys: await DeviceKeys.generate(),
        listId: _kListId,
        deviceId: otherWeb.deviceId,
        personId: 'aritz',
        kind: DeviceKind.web,
      );
      final registry = await f.registry.withDeclarations(
        records: [otherRecord],
        vouches: [
          await Vouch.create(
            keys: f.aritzPhoneKeys,
            voucher: f.aritzPhoneRec,
            record: otherRecord,
          ),
        ],
      );
      final doc = await f.engine.savedCommon();
      Future<FamilyCandidate> publishCandidate({
        Set<String> retired = const {},
      }) async {
        final view = await registry.viewFor(
          me: f.noraPhoneRec.deviceId,
          mySigningKey: f.noraPhoneKeys.publicKeys.signing,
          livePeople: const {'aritz', 'nora', 'leo'},
          rules: IdentityRules.common4,
          retiredWebCredentials: retired,
        );
        final candidate = await FamilyCandidate.generate(
          view,
          keys: f.noraPhoneKeys,
          syncId: _kSyncId,
        );
        final packages = [
          for (final id in view.members)
            if (id != view.me)
              (await FamilyKeyBundle.seal(
                sender: f.noraPhoneKeys,
                view: view,
                syncId: _kSyncId,
                toDevice: id,
                candidate: candidate,
              )).toJson(),
        ];
        f.transport
          ..keyPackages = packages
          ..common = await sealCommonEnvelopeV4Epoch(
            doc: doc,
            candidate: candidate,
            writer: view.self,
            revision: f.transport.version + 1,
            signer: f.noraPhoneKeys,
            purpose: FamilyDocPurpose.sync,
          );
        f.transport.version++;
        return candidate;
      }

      final activeDevices = [...f.transport.devices, otherWeb];
      f.transport
        ..registry = registry.toJson()
        ..devices = activeDevices;
      final old = await publishCandidate();
      expect(old.audienceOf(otherWeb.deviceId), isNotNull);
      await f.engine.sync();
      expect(f.engine.commonHeld, isFalse);

      // The relay reports the result of "Forget this computer" while
      // it still serves the common encrypted for both computers. It then
      // clears the retirement on the read after the capability announcement.
      final announced = f.transport.announcedFormats.length;
      f.transport.devices = [
        for (final device in activeDevices)
          if (device.deviceId == f.webNoraRec.deviceId)
            V2Device(
              deviceId: device.deviceId,
              revoked: false,
              role: 'web',
              approvedBy: device.approvedBy,
              commonFormat: 2,
            )
          else if (device.deviceId == otherWeb.deviceId)
            V2Device(deviceId: otherWeb.deviceId, revoked: true, role: 'web')
          else
            device,
      ];
      f.transport.afterAnnounceCommonFormat = () {
        f.transport.devices = [
          for (final device in f.transport.devices)
            if (device.deviceId == otherWeb.deviceId) otherWeb else device,
        ];
        f.transport.afterAnnounceCommonFormat = null;
      };
      f.transport.version++;
      final before = f.engine.candidate!;
      await f.familyStore.saveDoc(
        before.set(f.engine.newPublicClock(), Collections.gifts, 's-epoch', {
          'recipientId': 'leo',
          'title': 'Microscopio',
          'status': 'idea',
          'year': 2026,
          'archived': false,
          'surprise': true,
        }),
      );
      await f.engine.sync();
      expect(f.transport.putCommonCalls, 0);
      expect(f.engine.commonHeld, isTrue);
      expect(f.transport.announcedFormats.skip(announced), [4]);
      expect(await f.queue.entries(), hasLength(1));

      f.engine.stop();
      f.vault.lock();
      await f.vault.unlock('123456');
      f.openEngine();
      f.transport.version++;
      await f.engine.sync();
      expect(f.engine.commonHeld, isTrue);
      expect(f.transport.putCommonCalls, 0);

      final rotated = await publishCandidate(retired: {otherWeb.deviceId});
      expect(rotated.audienceOf(otherWeb.deviceId), isNull);
      await f.engine.sync();
      expect(f.engine.commonHeld, isFalse);
      expect(f.transport.putCommonCalls, 1);
      expect(await f.queue.entries(), isEmpty);
      final header = peekCommonEnvelopeV4(
        f.transport.common,
        expectedMode: CommonKeyMode.epoch,
      );
      expect(header.writer, f.webNoraRec.deviceId);
      expect(header.epoch!.kid, rotated.kid);
      f.engine.stop();
    },
  );

  test('RG 4 epoch mode: opens, publishes with distributed candidate, and holds queue when distribution is missing', () async {
    final f = _Rg4Fixture();
    await f.setUp(startInRg4: true, mode: CommonKeyMode.epoch);
    await f.engine.sync();

    expect(f.engine.isCommonV4, isTrue);
    expect(f.engine.commonMode, CommonKeyMode.epoch);
    expect(f.engine.commonStatus, RemoteCommonStatus.opened);
    expect(f.engine.commonHeld, isFalse);

    // Remove aritz-phone's delivery package -> web holds edit encrypted without publishing!
    final savedPackages = List<Map<String, Object?>>.from(
      f.transport.keyPackages,
    );
    f.transport.keyPackages = [
      for (final p in savedPackages)
        if (p['to'] == 'web-nora') p,
    ];
    final before = f.engine.candidate!;
    await f.familyStore.saveDoc(
      before.set(f.engine.newPublicClock(), Collections.gifts, 's-epoch', {
        'recipientId': 'leo',
        'title': 'Microscopio',
        'status': 'idea',
        'year': 2026,
        'archived': false,
        'surprise': true,
      }),
    );
    final putsBefore = f.transport.putCommonCalls;
    await f.engine.sync();
    expect(f.engine.commonHeld, isTrue);
    expect(f.transport.putCommonCalls, putsBefore);
    expect(await f.queue.entries(), hasLength(1));

    // Restore distribution -> web publishes RG 4 epoch common cleanly!
    f.transport.keyPackages = savedPackages;
    await f.engine.sync();
    expect(f.engine.commonHeld, isFalse);
    expect(f.transport.putCommonCalls, putsBefore + 1);
    expect(await f.queue.entries(), isEmpty);
    expect(
      peekCommonEnvelopeV4(
        f.transport.common,
        expectedMode: CommonKeyMode.epoch,
      ).writer,
      'web-nora',
    );
  });
}
