import 'dart:convert';

import 'package:cryptography/dart.dart';
import 'package:clock/clock.dart';

import '../../../core/sync/device_keys.dart';
import '../../../core/sync/envelope.dart';
import '../../../core/sync/family_doc.dart';
import '../../../core/sync/recovery.dart';
import '../../../core/sync/recovery_locator.dart';
import '../../family/data/family_store.dart';
import '../../family/data/recovery_store.dart';
import '../data/recovery_transport.dart';
import '../data/sync_transport.dart' show SyncFailure, SyncTransportException;
import '../data/sync_transport_v2.dart';
import 'recovery_controller.dart';
import 'recovery_engine.dart';

enum RecoveryReadiness {
  absent,
  prepared,
  confirmationPending,
  updatePending,
  needsAttention,
  transferred,
}

class RecoveryStatus {
  const RecoveryStatus(
    this.readiness, {
    this.cause,
    this.phase,
    this.claimSent = false,
    this.installationTransferred = false,
    this.canDismissFailure = false,
    this.canCancel = true,
    this.postponed = false,
    this.retryAt,
  });
  final RecoveryReadiness readiness;
  final String? cause;
  final RecoveryPhase? phase;
  final bool claimSent;

  /// Gate for the installed family's read-only mode, independent of progress.
  final bool installationTransferred;

  /// A closed maintenance failure, safe to dismiss without resolving an intent.
  final bool canDismissFailure;

  /// Whether cancelling would stop anything. The app brings the copy up to date
  /// by itself, and one the family needs is not to be cancelled.
  final bool canCancel;

  /// The current copy lacks keys and its daily update limit has been reached.
  final bool postponed;
  final DateTime? retryAt;
  bool get hasPendingRestore => phase != null && phase != RecoveryPhase.active;
}

/// How many of the six copies a phone may save in a day (UTC) are for ordinary
/// changes. The others wait for a change of keys, which cannot.
const kOrdinaryRecoveryCopiesPerDay = 3;

/// From this many copies in a day on, changes of keys that come together wait
/// [_mergedKeysWait] to share one, so that the last one still fits.
const _mergeKeysAfter = 4;
const _mergedKeysWait = Duration(minutes: 10);

/// A wait this long is one of the server's daily limits, not a busy minute.
const _longWait = Duration(minutes: 10);

/// Caller holds the family lock. Exact ciphertext/CAS survive network failures;
/// no operation is prepared again after an ambiguous response.
class RecoveryMaintenance {
  RecoveryMaintenance({
    required this.store,
    required this.family,
    required this.exporter,
    required this.transport,
    required this.auth,
    this.minimumUpdateInterval = const Duration(hours: 4),
    DateTime Function()? now,
  }) : now = now ?? clock.now;
  final RecoveryStore store;
  final FamilyStore family;
  final RecoveryExporter exporter;
  final RecoveryTransport transport;
  final V2Auth auth;
  final Duration minimumUpdateInterval;
  final DateTime Function() now;
  String get sid => auth.syncId;

  int get _today => now().millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;

  /// Copies saved today, as far as this phone knows.
  int _savedToday(Map<String, Object?>? material) {
    final saved = material?['saved'];
    return saved is Map && saved['day'] == _today ? saved['copies'] as int : 0;
  }

  /// What is left of the wait the server asked for.
  Duration _wait(Map<String, Object?>? pending) {
    final until = (pending?['intent'] as Map?)?['retryAt'];
    if (until is! int) return Duration.zero;
    final left = Duration(milliseconds: until - now().millisecondsSinceEpoch);
    // A clock that was put back does not make the wait longer.
    return left.isNegative || left > const Duration(days: 1)
        ? Duration.zero
        : left;
  }

  static bool _isUpdate(Map<String, Object?>? pending) =>
      pending?['kind'] == RecoveryMaintenanceKind.update.name;

  static bool _awaitingRotation(Map<String, Object?>? pending) =>
      pending?['kind'] == RecoveryMaintenanceKind.rotate.name &&
      (pending?['intent'] as Map?)?['phase'] == 'awaitConfirmation';

  /// Whether new words waiting for the person already carry this phone's keys.
  /// The copy of the old words may lack them, or may not say which it has (an
  /// earlier version, a restored phone): that alone does not undo the change.
  Future<bool> _rotationHasKeys(Map<String, Object?>? pending) async =>
      _awaitingRotation(pending) &&
      await exporter.coversKeys(sid, (pending!['intent'] as Map)['keys']) !=
          false;

  /// Null unless the family has keys that its copy lacks: then, the least to
  /// wait before trying again. Until that copy is saved, the code alone may
  /// not open the list.
  Future<Duration?> missingKeysRetry() async {
    final pending = await store.readMaintenance(sid);
    if (pending != null && !_isUpdate(pending) && !_awaitingRotation(pending)) {
      return null;
    }
    final material = await store.readMaterial(sid);
    if (material == null ||
        material['retired'] == true ||
        await exporter.coversKeys(sid, material['keys']) != false ||
        await _rotationHasKeys(pending)) {
      return null;
    }
    return _isUpdate(pending) ? _wait(pending) : _mergeWait(material);
  }

  Future<Duration?> publicationRetry() async {
    final pending = await store.readMaintenance(sid);
    if (!const {'create', 'rotate'}.contains(pending?['kind'])) return null;
    final intent = pending!['intent'] as Map;
    if (intent['cause'] != null || intent['phase'] == 'awaitConfirmation') {
      return null;
    }
    return _wait(pending);
  }

  /// See [_mergeKeysAfter].
  Duration _mergeWait(Map<String, Object?> material) {
    final at = material['uploadedAt'];
    if (at is! int || _savedToday(material) < _mergeKeysAfter) {
      return Duration.zero;
    }
    final since = Duration(milliseconds: now().millisecondsSinceEpoch - at);
    return since.isNegative || since >= _mergedKeysWait
        ? Duration.zero
        : _mergedKeysWait - since;
  }

  Future<RecoveryStatus> status() async {
    if (await store.isTransferred(sid)) {
      return const RecoveryStatus(
        RecoveryReadiness.transferred,
        installationTransferred: true,
      );
    }
    final pending = await store.readMaintenance(sid);
    final material = await store.readMaterial(sid);
    if (pending != null) {
      final intent = pending['intent'] as Map;
      final cause = intent['cause'] as String?;
      if (!_isUpdate(pending)) {
        final wait = _wait(pending);
        if (wait > Duration.zero) {
          return RecoveryStatus(
            RecoveryReadiness.updatePending,
            cause: 'rate_limited',
            retryAt: DateTime.fromMillisecondsSinceEpoch(
              intent['retryAt'] as int,
            ),
          );
        }
        if (intent['phase'] == 'awaitConfirmation') {
          return const RecoveryStatus(
            RecoveryReadiness.confirmationPending,
            cause: 'rotation_confirmation_required',
          );
        }
        if (intent['phase'] == 'cleanup' &&
            intent['closeCause'] == null &&
            cause == null) {
          return const RecoveryStatus(
            RecoveryReadiness.updatePending,
            cause: 'cancellation_pending',
            canCancel: false,
          );
        }
        return RecoveryStatus(
          cause == null
              ? RecoveryReadiness.updatePending
              : RecoveryReadiness.needsAttention,
          cause: cause,
        );
      }
      final ready = await _ready(material);
      final failure = cause ?? await store.readFailure(sid);
      return RecoveryStatus(
        failure != null
            ? RecoveryReadiness.needsAttention
            : ready && material?['wordsConfirmed'] == true
            ? RecoveryReadiness.prepared
            : RecoveryReadiness.updatePending,
        cause: failure,
        canCancel: cause != null && ready,
        postponed: !ready && _wait(pending) > _longWait,
      );
    }
    final failure = await store.readFailure(sid);
    if (failure != null) {
      return RecoveryStatus(
        RecoveryReadiness.needsAttention,
        cause: failure,
        canDismissFailure: true,
      );
    }
    if (material == null || material['retired'] == true) {
      return const RecoveryStatus(RecoveryReadiness.absent);
    }
    // Older installations recorded no proof of the word check. Treat that
    // uncertainty as unconfirmed too, without invalidating their remote code.
    if (material['wordsConfirmed'] != true) {
      return const RecoveryStatus(RecoveryReadiness.confirmationPending);
    }
    return RecoveryStatus(
      await _ready(material)
          ? RecoveryReadiness.prepared
          : RecoveryReadiness.updatePending,
      canCancel: false,
    );
  }

  /// Whether the saved copy gives back the whole list. It does when nothing has
  /// changed, or when the changes are details that the list itself brings. A
  /// code made for another person is about to be withdrawn, so it is not ready.
  Future<bool> _ready(Map<String, Object?>? material) async {
    if (await family.recoveryDirty() == null) return true;
    final self = (await family.load())?.identity.selfRecipientId;
    if (material?['personId'] != self ||
        (await family.recoveryBlockers()).person) {
      return false;
    }
    return await exporter.coversKeys(sid, material?['keys']) == true;
  }

  Future<void> create(RecoveryCode code) async {
    await queueNewCode(code, rotate: false);
    await resume();
  }

  Future<void> queueNewCode(RecoveryCode code, {required bool rotate}) async {
    final existing = await store.readMaintenance(sid);
    if (existing != null) {
      if ((existing['intent'] as Map)['entropy'] ==
          encodeBase64Url(code.entropy)) {
        return;
      }
      throw StateError('maintenance already pending');
    }
    final material = await store.readMaterial(sid);
    if (!rotate && material != null && material['retired'] != true) {
      throw StateError('recovery already configured');
    }
    await family.configureRecovery();
    await _prepare(
      rotate ? RecoveryMaintenanceKind.rotate : RecoveryMaintenanceKind.create,
      code: code,
    );
  }

  Future<void> rotate(RecoveryCode code) async {
    await queueNewCode(code, rotate: true);
    await resume();
  }

  Future<void> retire() async {
    final material = await store.readMaterial(sid);
    if (material?['retired'] == true) return;
    final pending = await store.readMaintenance(sid);
    if (_isUpdate(pending)) {
      // The app started it by itself: it does not stand in the way.
      await store.supersedeWithRetirement(sid, {
        'phase': 'capture',
        'source': sid,
        'operationId': encodeBase64Url(secureRandomBytes(16)),
        'entropy': material!['entropy'],
        'old': material,
      });
    } else if (pending?['kind'] != RecoveryMaintenanceKind.retire.name) {
      await _prepare(RecoveryMaintenanceKind.retire);
    }
    await resume();
  }

  Future<void> cancel() async {
    final record = await store.readMaintenance(sid);
    if (record == null) {
      await store.dismissFailure(sid);
      return;
    }
    final intent = Map<String, Object?>.from(record['intent'] as Map);
    if (_isUpdate(record)) {
      final material = await store.readMaterial(sid);
      // Without this copy the code would not open the list.
      if (material == null || !await _ready(material)) return;
      await store.finishMaintenance(sid, {
        ...material,
        'postponedAt': now().millisecondsSinceEpoch,
      });
      return;
    }
    if (record['kind'] == RecoveryMaintenanceKind.rotate.name &&
        intent['request'] != null &&
        (intent['requiresConfirmation'] != true ||
            intent['confirmed'] == true)) {
      // A lost commit response must not restore obsolete material and discard
      // the only delivery of an already active code. Listing is read-only; if
      // it fails the exact intent and its withheld words remain retryable.
      final code = RecoveryCode(decodeBase64Url(intent['entropy'] as String));
      final locator = await deriveRecoveryLocator(code);
      final rows = await _listRecoveries();
      for (final row in rows) {
        if (row.deviceId == auth.deviceId &&
            row.recoveryId == locator.recoveryId) {
          if (row.revision != intent['revision']) {
            throw const RecoveryIncomplete('capsule_revision_mismatch');
          }
          await store.advanceMaintenance(sid, record, {
            ...intent,
            'phase': 'finish',
          });
          await resume();
          return;
        }
      }
    }
    if (record['kind'] == RecoveryMaintenanceKind.retire.name &&
        intent['request'] != null) {
      // A lost DELETE response must not restore material already retired remotely.
      final old = intent['old'] as Map;
      final rows = await _listRecoveries();
      if (!rows.any(
        (row) =>
            row.deviceId == auth.deviceId &&
            row.recoveryId == old['recoveryId'],
      )) {
        await store.advanceMaintenance(sid, record, {
          ...intent,
          'phase': 'retired',
        });
        await resume();
        return;
      }
    }
    if (record['kind'] == RecoveryMaintenanceKind.create.name &&
        intent['request'] != null) {
      await store.advanceMaintenance(sid, record, {
        ...intent,
        'phase': 'cleanup',
        'closeCause': null,
        'retryAt': null,
        'cause': null,
      });
      try {
        await resume();
      } on RecoveryTransportException catch (error) {
        if (!error.retryable) rethrow;
      } on SyncTransportException catch (error) {
        if (!const {
          SyncFailure.network,
          SyncFailure.server,
          SyncFailure.rateLimited,
        }.contains(error.failure)) {
          rethrow;
        }
      }
      return;
    }
    await store.closeMaintenance(sid, null);
  }

  /// Only remove this operation's unseen code, never another mobile's code.
  /// A failed cleanup keeps its durable phase so retry cannot create a clash.
  Future<void> _removeUnseenCreate(RecoveryLocator locator) async {
    final rows = await _listRecoveries();
    for (final row in rows) {
      if (row.deviceId == auth.deviceId &&
          row.recoveryId == locator.recoveryId) {
        final removed = await _send(
          RecoveryRequest(
            'DELETE',
            '/v2/lists/$sid/recoveries/${row.recoveryId}',
            headers: recoveryAuthHeaders(auth, row.revision),
          ),
        );
        _expect(removed, {204, 404});
      }
    }
  }

  Future<List<RecoveryMetadata>> _listRecoveries() async {
    final listed = await _send(
      RecoveryRequest(
        'GET',
        '/v2/lists/$sid/recoveries',
        headers: {'Authorization': auth.bearer},
      ),
    );
    _expect(listed, {200});
    final body = listed.body as Map;
    if (body['v'] != 2 || body['recoveries'] is! List) {
      throw const RecoveryIncomplete('invalid_response');
    }
    return (body['recoveries'] as List).map(RecoveryMetadata.fromJson).toList();
  }

  Future<void> _prepare(
    RecoveryMaintenanceKind kind, {
    RecoveryCode? code,
  }) async {
    await store.assertWritable(sid);
    final material = await store.readMaterial(sid);
    if (kind != RecoveryMaintenanceKind.create && material == null) {
      throw StateError('no recovery');
    }
    await store.prepareMaintenance(sid, kind, {
      'phase': 'capture',
      'source': sid,
      if (kind == RecoveryMaintenanceKind.rotate) 'requiresConfirmation': true,
      'operationId': encodeBase64Url(secureRandomBytes(16)),
      'entropy': code == null
          ? material!['entropy']
          : encodeBase64Url(code.entropy),
      'old': material,
    });
  }

  /// Called after sync, on startup and after reconnect. Dirty intent is written
  /// by the real stores before key/registry/context/credential changes.
  ///
  /// With [localEditsPending] the list has edits made after the round that has
  /// just finished. A capture would find them missing from the server and
  /// record a failure that is only an upload on its way, so it waits for the
  /// round those edits have already requested. A deletion that can still be
  /// undone waits in the same way.
  ///
  /// A change of keys goes out at once: only the phone that made the new key
  /// may have it, and then the code opens nothing without a new copy. The
  /// other changes come back with the list, so they wait their turn and leave
  /// room for the changes of keys in the server's daily limit.
  Future<void> maintain({bool localEditsPending = false}) async {
    Map<String, Object?>? pending;
    Map<String, Object?>? material;
    try {
      pending = await store.readMaintenance(sid);
      material = await store.readMaterial(sid);
    } on RecoveryJournalUnreadable {
      // Only what cannot wait repairs it on its own: until the old code is
      // gone nothing may be sent (another «Yo») or a removal is pending.
      if (!await _mustRetire()) rethrow;
      await store.replaceUnreadable(sid: sid);
    }
    if (material == null || material['retired'] == true) {
      if (pending != null) {
        await resume(localEditsPending: localEditsPending);
      } else if (await _mustRetire()) {
        await retireLostCodes();
      }
      return;
    }
    final identity = (await family.load())!.identity;
    if (identity.selfRecipientId != material['personId'] ||
        (await family.recoveryBlockers()).person) {
      if (pending?['kind'] == RecoveryMaintenanceKind.retire.name) {
        return resume();
      }
      final rotation = pending?['intent'] as Map?;
      if (pending?['kind'] == RecoveryMaintenanceKind.rotate.name &&
          const {'commit', 'finish'}.contains(rotation?['phase'])) {
        // A lost commit response can leave the replacement active.
        final candidate = RecoveryCode(
          decodeBase64Url(rotation!['entropy'] as String),
        );
        final candidateId = (await deriveRecoveryLocator(candidate)).recoveryId;
        final rows = await _listRecoveries();
        final active = rows
            .where(
              (row) =>
                  row.deviceId == auth.deviceId &&
                  row.recoveryId == candidateId,
            )
            .firstOrNull;
        if (active != null) {
          material = {
            ...material,
            'entropy': rotation['entropy'],
            'recoveryId': candidateId,
          };
        }
      }
      final code = RecoveryCode(decodeBase64Url(material['entropy'] as String));
      final locator = await deriveRecoveryLocator(code);
      // Even an ambiguously accepted update may have raised the capsule CAS.
      final current = await _send(
        RecoveryRequest(
          'GET',
          '/v2/recoveries/${locator.recoveryId}',
          headers: {'X-Recovery-Cap': locator.readCap},
        ),
      );
      if (current.status == 404) {
        await store.finishMaintenance(sid, {'retired': true});
        await family.finishRecoveryPersonInvalidation();
        return;
      }
      _expect(current, {200});
      final capsule = RecoveryCapsule.fromJson(current.body);
      final revision = peekRecoveryCapsule(capsule.bytes).revision;
      await store.supersedeWithRetirement(sid, {
        'phase': 'capture',
        'source': sid,
        'operationId': encodeBase64Url(secureRandomBytes(16)),
        'entropy': material['entropy'],
        'old': {...material, 'revision': revision},
      });
      await resume();
      return;
    }
    final coversKeys = await exporter.coversKeys(sid, material['keys']);
    if (_awaitingRotation(pending)) {
      if (coversKeys != false || await _rotationHasKeys(pending)) {
        final rows = await _listRecoveries();
        final current = rows
            .where((row) => row.deviceId == auth.deviceId)
            .firstOrNull;
        if (current?.recoveryId == material['recoveryId'] &&
            current?.revision == material['revision'] &&
            current?.state == RecoveryMetadataState.rotationPending) {
          return;
        }
      }
      // The PUT that refreshes the active copy cancels any remote candidate.
      await store.closeMaintenance(sid, 'recovery_rotation_cancelled');
      pending = null;
    }
    if (pending != null) {
      if (_isUpdate(pending) && _wait(pending) > Duration.zero) return;
      return resume(
        localEditsPending:
            localEditsPending || await exporter.hasPendingDeletes(sid),
      );
    }
    if (localEditsPending) return;
    final floor = await family.readCommonFormatFloor();
    final formatAdvanced = floor > (material['commonFormatFloor'] as int? ?? 2);
    final missingKeys = coversKeys == false;
    if (formatAdvanced || missingKeys || await family.recoveryDirty() != null) {
      if (missingKeys && _mergeWait(material) > Duration.zero) return;
      if (!formatAdvanced && !missingKeys) {
        final since = [
          for (final key in ['uploadedAt', 'postponedAt'])
            if (material[key] case final int at) at,
        ];
        if (since.any(
              (at) =>
                  now().millisecondsSinceEpoch - at <
                  minimumUpdateInterval.inMilliseconds,
            ) ||
            _savedToday(material) >= kOrdinaryRecoveryCopiesPerDay) {
          return;
        }
      }
      if (await exporter.hasPendingDeletes(sid)) return;
      await _prepare(RecoveryMaintenanceKind.update);
      await resume();
    }
  }

  Future<bool> _mustRetire() async =>
      await family.recoveryPersonInvalidationPending() ||
      await family.recoveryRemovalPending();

  /// Retires the codes that this phone has on the server when it no longer
  /// knows them, because its journal was lost. The entropy is not needed: the
  /// list names them and the credential of the device removes them. The
  /// pending marks are only cleared once the server has confirmed.
  Future<void> retireLostCodes() async {
    await _removeOwnCodes();
    await store.finishMaintenance(sid, {'retired': true});
    await family.finishRecoveryPersonInvalidation();
  }

  Future<void> _removeOwnCodes() async {
    for (var attempt = 0; ; attempt++) {
      var stale = false;
      for (final row in await _listRecoveries()) {
        if (row.deviceId != auth.deviceId) continue;
        final removed = await _send(
          RecoveryRequest(
            'DELETE',
            '/v2/lists/$sid/recoveries/${row.recoveryId}',
            headers: recoveryAuthHeaders(auth, row.revision),
          ),
        );
        stale |= removed.status == 412;
        _expect(removed, {204, 404, if (attempt < 2) 412});
      }
      if (!stale) return;
    }
  }

  Future<RecoveryResponse> _send(RecoveryRequest request) async {
    await store.assertWritable(sid);
    final r = await transport.send(request);
    if (r.status == 403 && r.error == 'credential_replaced') {
      if (request.headers['Authorization']?.startsWith('Bearer ') == true) {
        await store.markTransferred(sid);
      } else {
        throw RecoveryTransportException(r.status, 'invalid_response');
      }
    }
    return r;
  }

  void _expect(RecoveryResponse r, Set<int> expected) {
    if (!expected.contains(r.status)) {
      throw RecoveryTransportException(r.status, r.error ?? 'invalid_response');
    }
  }

  int _retryAt(RecoveryResponse response) {
    final seconds = int.tryParse(response.headers['retry-after'] ?? '');
    return now()
        .add(Duration(seconds: (seconds ?? 60).clamp(1, 86400)))
        .millisecondsSinceEpoch;
  }

  Future<void> resume({bool localEditsPending = false}) async {
    for (var step = 0; step < 8; step++) {
      final record = await store.readMaintenance(sid);
      if (record == null) return;
      final kind = RecoveryMaintenanceKind.values.byName(
        record['kind'] as String,
      );
      var intent = Map<String, Object?>.from(record['intent'] as Map);
      if (intent['phase'] != 'cleanup' && _wait(record) > Duration.zero) return;
      Future<void> advance(Map<String, Object?> fields) async {
        intent = {...intent, ...fields}..remove('cause');
        await store.advanceMaintenance(sid, record, intent);
      }

      final old = intent['old'] as Map?;
      final code = RecoveryCode(decodeBase64Url(intent['entropy'] as String));
      final locator = await deriveRecoveryLocator(code);
      try {
        switch (intent['phase']) {
          case 'cleanup':
            await _removeUnseenCreate(locator);
            await store.closeMaintenance(sid, intent['closeCause'] as String?);
            return;
          case 'capture':
            if (kind == RecoveryMaintenanceKind.retire) {
              await advance({
                'phase': 'send',
                'request': RecoveryRequest(
                  'DELETE',
                  '/v2/lists/$sid/recoveries/${old!['recoveryId']}',
                  headers: recoveryAuthHeaders(auth, old['revision'] as int),
                ).toJson(),
              });
              continue;
            }
            if (localEditsPending) return;
            final token = await family.recoveryDirty();
            final payload = await exporter.capture(sid);
            final fingerprint = encodeBase64Url(
              const DartSha256()
                  .hashSync(
                    utf8.encode(
                      canonicalJsonOf(recoveryMaterialSnapshot(payload)),
                    ),
                  )
                  .bytes,
            );
            if (kind == RecoveryMaintenanceKind.update &&
                old?['fingerprint'] == fingerprint) {
              await store.finishMaintenance(sid, {
                ...Map<String, Object?>.from(old!),
                'keys': recoveryKeyIds(payload),
              });
              await family.clearRecoveryDirty(token);
              return;
            }
            final rotating = kind == RecoveryMaintenanceKind.rotate;
            final revision = kind == RecoveryMaintenanceKind.create || rotating
                ? 1
                : (old!['revision'] as int) + 1;
            final capsule = await sealRecoveryCapsule(
              payload,
              code,
              revision: revision,
            );
            final body = <String, Object?>{
              'v': 2,
              if (!rotating) 'deviceId': auth.deviceId,
              'readVerifier': locator.readVerifier,
              'capsule': encodeBase64Url(capsule),
              if (rotating) ...{
                'operationId': intent['operationId'],
                'newRecoveryId': locator.recoveryId,
              },
            };
            final request = RecoveryRequest(
              rotating ? 'POST' : 'PUT',
              '/v2/lists/$sid/recoveries/${rotating ? old!['recoveryId'] : locator.recoveryId}${rotating ? '/rotation' : ''}',
              headers: {
                ...recoveryAuthHeaders(
                  auth,
                  kind == RecoveryMaintenanceKind.create
                      ? 0
                      : old!['revision'] as int,
                ),
                if (kind == RecoveryMaintenanceKind.create)
                  'X-Recovery-Operation': intent['operationId'] as String,
              },
              body: body,
            );
            await advance({
              'phase': 'send',
              'request': request.toJson(),
              'revision': revision,
              'fingerprint': fingerprint,
              'dirty': token,
              'personId': payload.personId,
              'commonFormatFloor': payload.commonFormatFloor,
              'keys': recoveryKeyIds(payload),
            });
          case 'send':
            final r = await _send(RecoveryRequest.fromJson(intent['request']));
            if (kind == RecoveryMaintenanceKind.create &&
                r.status == 409 &&
                r.error == 'recovery_exists' &&
                intent['clearedLost'] != true) {
              // This phone knows of no code of its own, so what is there
              // belongs to a journal it lost. One per device: the new one
              // takes its place.
              await _removeOwnCodes();
              await advance({'clearedLost': true});
              continue;
            }
            if (kind != RecoveryMaintenanceKind.retire && r.status == 429) {
              await advance({
                if (kind == RecoveryMaintenanceKind.update) 'phase': 'capture',
                'retryAt': _retryAt(r),
              });
              return;
            }
            if (kind == RecoveryMaintenanceKind.retire && r.status == 412) {
              // Re-list ownership, then re-read the authenticated capsule CAS.
              final listed = await _send(
                RecoveryRequest(
                  'GET',
                  '/v2/lists/$sid/recoveries',
                  headers: {'Authorization': auth.bearer},
                ),
              );
              _expect(listed, {200});
              final current = await _send(
                RecoveryRequest(
                  'GET',
                  '/v2/recoveries/${locator.recoveryId}',
                  headers: {'X-Recovery-Cap': locator.readCap},
                ),
              );
              if (current.status == 404) {
                await advance({'phase': 'retired'});
              } else {
                _expect(current, {200});
                final capsule = RecoveryCapsule.fromJson(current.body);
                final header = peekRecoveryCapsule(capsule.bytes);
                if (header.recoveryId != locator.recoveryId ||
                    current.headers['etag'] != '"${header.revision}"') {
                  throw const RecoveryIncomplete('capsule_verification_failed');
                }
                await openRecoveryCapsule(
                  capsule.bytes,
                  code,
                  expectedRevision: header.revision,
                );
                await advance({
                  'phase': 'capture',
                  'old': {...old!, 'revision': header.revision},
                });
              }
              continue;
            }
            // A replaced capsule has no write receipt: after an ambiguous
            // response verify the exact published bytes with GET.
            _expect(
              r,
              kind == RecoveryMaintenanceKind.retire
                  ? {204, 404}
                  : kind == RecoveryMaintenanceKind.update
                  ? {200, 412}
                  : {200, 201},
            );
            // Durable receipt precedes GET verification (or rotation commit).
            await advance({
              'phase': kind == RecoveryMaintenanceKind.retire
                  ? 'retired'
                  : 'verify',
              'receipt': r.toJson(),
            });
          case 'verify':
            final r = await _send(
              RecoveryRequest(
                'GET',
                '/v2/recoveries/${locator.recoveryId}',
                headers: {'X-Recovery-Cap': locator.readCap},
              ),
            );
            _expect(r, {200});
            final capsule = RecoveryCapsule.fromJson(r.body);
            final revision = intent['revision'] as int;
            final header = peekRecoveryCapsule(capsule.bytes);
            if (kind == RecoveryMaintenanceKind.update &&
                (header.revision != revision ||
                    encodeBase64Url(capsule.bytes) !=
                        RecoveryRequest.fromJson(intent['request'])
                            .body!['capsule'])) {
              if (header.recoveryId != locator.recoveryId ||
                  r.headers['etag'] != '"${header.revision}"') {
                throw const RecoveryIncomplete('capsule_verification_failed');
              }
              final opened = await openRecoveryCapsule(
                capsule.bytes,
                code,
                expectedRevision: header.revision,
              );
              if (opened.identity.syncId != sid ||
                  opened.identity.deviceId != auth.deviceId) {
                throw const RecoveryIncomplete('identity_changed');
              }
              await advance({
                'phase': 'capture',
                'old': {...old!, 'revision': header.revision},
              });
              continue;
            }
            if (header.recoveryId != locator.recoveryId ||
                header.revision != revision ||
                r.headers['etag'] != '"$revision"') {
              throw const RecoveryIncomplete('capsule_revision_mismatch');
            }
            final opened = await openRecoveryCapsule(
              capsule.bytes,
              code,
              expectedRevision: revision,
            );
            final expected = RecoveryRequest.fromJson(intent['request'])
                .body!['capsule'];
            if (encodeBase64Url(capsule.bytes) != expected ||
                opened.identity.syncId != sid) {
              throw const RecoveryIncomplete('capsule_verification_failed');
            }
            await advance({
              'phase': kind == RecoveryMaintenanceKind.rotate
                  ? 'awaitConfirmation'
                  : 'finish',
              if (kind == RecoveryMaintenanceKind.rotate)
                'requiresConfirmation': true,
            });
          case 'awaitConfirmation':
            return;
          case 'commit':
            if (intent['confirmed'] != true) {
              // Older builds could have sent a commit before showing the code.
              final rows = await _listRecoveries();
              final current = rows
                  .where((row) => row.deviceId == auth.deviceId)
                  .firstOrNull;
              if (current?.recoveryId == locator.recoveryId) {
                await advance({
                  'phase': 'finish',
                  'revision': current!.revision,
                });
              } else if (current?.recoveryId == old!['recoveryId'] &&
                  current!.state == RecoveryMetadataState.rotationPending) {
                await advance({
                  'phase': 'awaitConfirmation',
                  'requiresConfirmation': true,
                });
              } else {
                await store.closeMaintenance(
                  sid,
                  // With no copy left, the old words open nothing either.
                  current == null
                      ? 'recovery_retired'
                      : 'recovery_rotation_cancelled',
                  retired: current == null,
                );
              }
              continue;
            }
            final r = await _send(
              RecoveryRequest(
                'POST',
                '/v2/lists/$sid/recoveries/${old!['recoveryId']}/rotation/${intent['operationId']}/commit',
                headers: recoveryAuthHeaders(auth, old['revision'] as int),
                body: const {'v': 2},
              ),
            );
            if (r.status == 429) {
              await advance({'retryAt': _retryAt(r)});
              return;
            }
            _expect(r, {200});
            await advance({'phase': 'finish', 'commitReceipt': r.toJson()});
          case 'finish':
            await store.finishMaintenance(sid, {
              'entropy': intent['entropy'],
              'recoveryId': locator.recoveryId,
              'revision': intent['revision'],
              'fingerprint': intent['fingerprint'],
              'personId': intent['personId'],
              if (intent['commonFormatFloor'] case final int floor)
                'commonFormatFloor': floor,
              'uploadedAt': now().millisecondsSinceEpoch,
              'keys': ?intent['keys'],
              'saved': {
                'day': _today,
                'copies': _savedToday(old == null ? null : Map.from(old)) + 1,
              },
              if (kind == RecoveryMaintenanceKind.create ||
                  kind == RecoveryMaintenanceKind.rotate)
                'wordsConfirmed': intent['confirmed'] == true,
            });
            await family.clearRecoveryDirty(intent['dirty'] as String?);
            return;
          case 'retired':
            await store.finishMaintenance(sid, {'retired': true});
            await family.finishRecoveryPersonInvalidation();
            return;
          default:
            throw const FormatException('invalid maintenance phase');
        }
      } on RecoveryIncomplete catch (e) {
        if ((kind == RecoveryMaintenanceKind.create ||
                kind == RecoveryMaintenanceKind.rotate) &&
            intent['phase'] != 'cleanup') {
          if (kind == RecoveryMaintenanceKind.create &&
              intent['request'] != null) {
            await advance({'phase': 'cleanup', 'closeCause': e.code});
            continue;
          }
          await store.closeMaintenance(sid, e.code);
          return;
        }
        await store.advanceMaintenance(sid, record, {
          ...intent,
          'cause': e.code,
        });
        return;
      } on RecoveryTransportException catch (e) {
        if (e.code == 'credential_replaced' || e.retryable) rethrow;
        if (intent['phase'] == 'cleanup') {
          await store.advanceMaintenance(sid, record, {
            ...intent,
            'cause': e.code,
          });
          return;
        }
        if (kind == RecoveryMaintenanceKind.create &&
            intent['request'] != null &&
            !const {
              'unauthorized',
              'revoked',
              'mobile_required',
            }.contains(e.code)) {
          await advance({'phase': 'cleanup', 'closeCause': e.code});
          continue;
        }
        if (const {
              'recovery_rotation_expired',
              'recovery_rotation_cancelled',
              'recovery_retired',
              'not_found',
            }.contains(e.code) ||
            kind == RecoveryMaintenanceKind.create ||
            kind == RecoveryMaintenanceKind.rotate) {
          final candidateRead =
              kind == RecoveryMaintenanceKind.rotate &&
              intent['phase'] == 'verify';
          final retired =
              !candidateRead &&
              (e.code == 'recovery_retired' || e.code == 'not_found');
          await store.closeMaintenance(sid, e.code, retired: retired);
          if (retired && kind == RecoveryMaintenanceKind.retire) {
            await family.finishRecoveryPersonInvalidation();
          }
          return;
        }
        await store.advanceMaintenance(sid, record, {
          ...intent,
          'cause': e.code,
        });
        return;
      }
    }
  }
}

/// Counters protect the restored writer, but a full remote read refreshes them.
/// Changing ordinary data must not consume one of the capsule write slots.
Map<String, Object?> recoveryMaterialSnapshot(RecoveryCapsulePayload payload) {
  final j = payload.toJson();
  j['resume'] = {...payload.resume.toJson()}
    ..remove('versionFloor')
    ..remove('hlc')
    ..remove('slotRevisions');
  j['commonKeys'] = {...payload.commonKeys.toJson()}..remove('revision');
  return j;
}
