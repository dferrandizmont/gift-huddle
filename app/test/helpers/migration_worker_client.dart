import 'dart:async';
import 'dart:typed_data';

import 'package:regalos/core/sync/device_registry.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/family_candidate.dart';
import 'package:regalos/core/sync/family_envelope.dart';
import 'package:regalos/core/sync/legacy_contribution.dart';
import 'package:regalos/core/sync/protected_envelope.dart';
import 'package:regalos/features/sync/data/sync_transport.dart';
import 'package:regalos/features/sync/data/sync_transport_v2.dart';

import 'fake_worker_v2.dart';

/// Migration metadata shared by the phones, over the ordinary fake worker.
class MigrationMetadata {
  final inventories = <String, SignedLegacyInventory>{};
  final requests = <String, V2MigrationRequest>{};
  final answers = <String, LegacyContributionEnvelope>{};

  /// Every manifest read answers that the list has moved on.
  bool stuck = false;
  String? listId;

  /// Names of the clients without a connection.
  final offline = <String>{};

  Future<void> Function(String client, String method, Uri uri)? beforeRequest;

  /// Manifest reads that answered stale: each one is a client that tried.
  int staleReads = 0;
  final _staleReads = <Completer<String>>[];

  /// A signal that completes with the client of the next stale manifest read.
  /// It never answers for a read that already happened.
  Future<String> staleRead() {
    final signal = Completer<String>();
    _staleReads.add(signal);
    return signal.future;
  }

  /// Records a stale manifest read by the client [name].
  void recordStaleRead(String name) {
    staleReads++;
    for (final signal in _staleReads) {
      if (!signal.isCompleted) signal.complete(name);
    }
    _staleReads.clear();
  }
}

/// A client of [FakeWorkerV2], which has no migration routes, that answers
/// them from [MigrationMetadata] with the same version as the list.
class MigrationWorkerClient extends SyncV2Client {
  MigrationWorkerClient(this.worker, this.m, String name)
    : clientName = name,
      super(
        base: Uri.parse('https://sync.test'),
        sendRequest: (method, uri, {body, headers = const {}}) async {
          await m.beforeRequest?.call(name, method, uri);
          if (m.offline.contains(name)) {
            throw const SyncTransportException(SyncFailure.network, 'offline');
          }
          return worker.send(method, uri, body: body, headers: headers);
        },
        openSocket: worker.socket,
      );
  final FakeWorkerV2 worker;
  final MigrationMetadata m;

  /// The name this client has in the tests.
  final String clientName;

  void bump(V2Auth auth) =>
      worker.setCommonForTesting(auth.syncId, worker.commonOf(auth.syncId));
  int now(V2Auth auth) => worker.versionOf(auth.syncId)!;
  bool stale(V2Auth auth, int version) => version != now(auth);

  DeviceRecord rec(String id, V2Snapshot s) =>
      ((s.registry! as Map)['records'] as List)
          .map(DeviceRecord.fromJson)
          .firstWhere((r) => r.deviceId == id);

  @override
  Future<V2MigrationResult<V2MigrationManifest>> getMigration(
    V2Auth auth, {
    required int version,
  }) async {
    if (stale(auth, version) || m.stuck) {
      m.recordStaleRead(clientName);
      return V2MigrationStale(now(auth));
    }
    final snap = (await super.getList(auth) as V2GetOk).snapshot;
    final listId = m.listId!;
    final slots = <V2MigrationRow>[];
    for (final ref in snap.slots) {
      final got = await super.getSlot(
        auth,
        version: snap.version,
        personId: ref.personId,
        deviceId: ref.deviceId,
      );
      if (got is! V2SlotOk) return V2MigrationStale(now(auth));
      final slot = SealedSlot.parse(got.data);
      slots.add(
        V2MigrationRow(
          source: V2MigrationSourceRef.fromDescriptor({
            'listId': listId,
            'syncId': auth.syncId,
            'kind': rec(ref.deviceId, snap).kind == DeviceKind.web
                ? 'inbox'
                : 'slot',
            'personId': ref.personId,
            'writer': ref.deviceId,
            'writerRecord': rec(ref.deviceId, snap).digest,
            'epoch': slot.header.epoch,
            'kid': slot.header.kid,
            'revision': slot.header.revision,
            'sha256': sha256Hex(slot.bytes),
          }),
          version: ref.version,
          available: true,
        ),
      );
    }
    final full = snap.minCommonFormat == 4;
    return V2MigrationOk(
      version,
      V2MigrationManifest(
        closed: full,
        common: full
            ? null
            : V2MigrationRow(
                source: V2MigrationSourceRef.fromDescriptor({
                  'listId': listId,
                  'syncId': auth.syncId,
                  'kind': 'common',
                  'format': snap.minCommonFormat,
                  'revision': snap.minCommonFormat == 1
                      ? 0
                      : peekFamilyEnvelope(snap.common).revision,
                  'sha256': sha256Hex(snap.common),
                }),
                available: true,
              ),
        slots: slots,
        inventories: [
          for (final i in m.inventories.values)
            V2MigrationInventoryStatus(i, stale: false),
        ],
        requests: m.requests.values.toList(),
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
    if (stale(auth, version)) {
      return V2MigrationStale(now(auth));
    }
    m.inventories[auth.deviceId] = inventory;
    bump(auth);
    return V2MigrationOk(now(auth), const V2MigrationReceipt());
  }

  @override
  Future<V2MigrationResult<V2MigrationReceipt>> putMigrationRequest(
    V2Auth auth, {
    required int version,
    required V2MigrationSourceRef source,
    required String assignedTo,
    required String assignedRecord,
  }) async {
    if (stale(auth, version)) {
      return V2MigrationStale(now(auth));
    }
    final snap = (await super.getList(auth) as V2GetOk).snapshot;
    final request = V2MigrationRequest(
      source: source,
      requestId: encodeBase64Url(Uint8List(16)..[15] = version % 256),
      requestedBy: auth.deviceId,
      requestedByRecord: rec(auth.deviceId, snap).digest,
      assignedTo: assignedTo,
      assignedRecord: assignedRecord,
    );
    m.requests[source.sourceId] = request;
    bump(auth);
    return V2MigrationOk(
      now(auth),
      V2MigrationReceipt(requestId: request.requestId),
    );
  }

  @override
  Future<V2MigrationResult<V2MigrationReceipt>> deleteMigrationRequest(
    V2Auth auth, {
    required int version,
    required String sourceId,
  }) async {
    if (stale(auth, version)) {
      return V2MigrationStale(now(auth));
    }
    m.requests.remove(sourceId);
    m.answers.remove(sourceId);
    bump(auth);
    return V2MigrationOk(now(auth), const V2MigrationReceipt());
  }

  @override
  Future<V2MigrationResult<LegacyContributionEnvelope>> getMigrationSource(
    V2Auth auth, {
    required int version,
    required V2MigrationRequest request,
  }) async {
    if (stale(auth, version)) {
      return V2MigrationStale(now(auth));
    }
    final answer = m.answers[request.source.sourceId];
    return answer == null
        ? const V2MigrationMissing()
        : V2MigrationOk(version, answer);
  }

  @override
  Future<V2MigrationResult<V2MigrationReceipt>> putMigrationSource(
    V2Auth auth, {
    required int version,
    required V2MigrationRequest request,
    required LegacyContributionEnvelope envelope,
  }) async {
    if (stale(auth, version)) {
      return V2MigrationStale(now(auth));
    }
    final id = request.source.sourceId;
    m.answers[id] = envelope;
    m.requests[id] = V2MigrationRequest(
      source: request.source,
      requestId: request.requestId,
      requestedBy: request.requestedBy,
      requestedByRecord: request.requestedByRecord,
      assignedTo: request.assignedTo,
      assignedRecord: request.assignedRecord,
      contributionSha256: envelope.sha256,
    );
    bump(auth);
    return V2MigrationOk(
      now(auth),
      V2MigrationReceipt(
        requestId: request.requestId,
        contributionSha256: envelope.sha256,
      ),
    );
  }

  @override
  Future<V2WriteResult> putList(
    V2Auth auth, {
    required int version,
    required V2SnapshotUpload body,
  }) async {
    if (body.migrationCoverageVersion == null) {
      return super.putList(auth, version: version, body: body);
    }
    if (stale(auth, version)) return V2WriteStale(now(auth));
    worker.setCommonForTesting(auth.syncId, body.common, minCommonFormat: 4);
    return V2WriteOk(now(auth));
  }
}
