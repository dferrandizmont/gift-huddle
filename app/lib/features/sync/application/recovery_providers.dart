import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/sync/recovery.dart';
import '../../../core/sync/envelope.dart';
import '../../../core/sync/device_registry.dart';
import '../data/sync_transport.dart';
import '../../family/application/family_controller.dart';
import '../../family/data/device_keys_store.dart';
import '../../family/data/family_store.dart';
import '../../family/data/generation_store.dart';
import '../../family/data/recovery_store.dart';
import '../../family/data/recovery_wordlist_loader.dart';
import '../../settings/application/erase_all.dart'
    show requireNoConfirmedErase, resumeConfirmedErase;
import '../../web_device/application/web_app_provider.dart';
import '../data/recovery_transport.dart';
import '../data/sync_config.dart';
import '../data/sync_request_limits.dart';
import '../data/sync_transport_common.dart';
import '../data/sync_transport_v2.dart';
import '../domain/sync_status.dart';
import 'app_sync_v2_local.dart';
import 'identity_rules_provider.dart' show identityRulesProvider;
import 'family_snapshot.dart';
import 'giving_way.dart';
import 'pairing_v2_controller.dart';
import 'recovery_controller.dart';
import 'recovery_engine.dart';
import 'recovery_maintenance.dart';
import 'surprise_migration.dart';
import 'sync_controller.dart';
import 'sync_v2_engine.dart';

export 'recovery_maintenance.dart' show RecoveryReadiness, RecoveryStatus;
export '../../family/data/recovery_store.dart' show RecoveryPhase;

final recoverySupportedProvider = Provider<bool>(
  (ref) =>
      !ref.watch(webAppProvider) &&
      ref.watch(familyStoreProvider).supportsRecovery,
);

final recoveryTransportProvider = Provider<RecoveryTransport?>((ref) {
  if (!ref.watch(recoverySupportedProvider)) return null;
  final base = ref.watch(syncTransportProvider);
  if (base is! BaseSyncTransport) return null;
  final limits = ref.watch(syncRequestLimitsProvider);
  return RecoveryClient(
    base: base.endpoint.base,
    sendRequest: (method, uri, {body, headers = const {}}) async {
      try {
        return await limits.send(
          base.send,
          method,
          uri,
          body: body,
          headers: headers,
        );
      } on SyncTransportException catch (error) {
        if (error.failure != SyncFailure.rateLimited) rethrow;
        throw RecoveryTransportException(
          429,
          'rate_limited',
          retryAfter: error.retryAfter,
        );
      }
    },
  );
});

final recoveryReaderProvider = Provider<RecoveryReader?>((ref) {
  if (!ref.watch(recoverySupportedProvider)) return null;
  final transport = ref.watch(syncV2TransportProvider);
  return transport == null
      ? null
      : EngineRecoveryReader(
          generations: ref.watch(generationStoreProvider),
          transport: transport,
        );
});

final recoveryControllerProvider = Provider<RecoveryController?>((ref) {
  if (!ref.watch(recoverySupportedProvider)) return null;
  final transport = ref.watch(recoveryTransportProvider);
  final reader = ref.watch(recoveryReaderProvider);
  if (transport == null || reader == null) return null;
  return RecoveryController(
    store: ref.watch(recoveryStoreProvider),
    generations: ref.watch(generationStoreProvider),
    transport: transport,
    reader: reader,
    onClaimSent: () {
      if (ref.mounted) {
        ref.read(recoveryApplicationProvider.notifier).reportClaimSent();
      }
    },
    onPhase: (phase) {
      if (ref.mounted) {
        ref.read(recoveryApplicationProvider.notifier).reportPhase(phase);
      }
    },
  );
});

/// Runs before FamilyController loads editable state. Uses only root stores and
/// the isolated reader; it cannot wait on FamilyController's own future.
Future<void> resumeRecoveryBeforeFamily(Ref ref) async {
  if (!ref.read(recoverySupportedProvider)) return;
  await resumeConfirmedErase(ref);
  final generations = ref.read(generationStoreProvider);
  await generations.recover();
  final store = ref.read(recoveryStoreProvider);
  final (restore: journal, :unreadable) = await store.inspect();
  if (unreadable) {
    // Its workspaces may still be needed by the repair. Nothing is swept, but
    // an older family must not open in the place of the installed one either.
    await generations.requireKnownGeneration();
    return;
  }
  await generations.pruneRecoveryWorkspaces(
    journal,
    clearGate: journal == null ? store.clearCompletedRestoreGate : null,
  );
  if (journal == null) return;
  if (journal.phase == RecoveryPhase.active) {
    await store.clearCompletedRestoreGate();
    return;
  }
  final controller = ref.read(recoveryControllerProvider);
  if (controller == null) return;
  try {
    await ref.read(v2FamilyLockProvider).run(() => controller.resume());
  } on Object {
    // Durable intent remains; the normal foreground/backoff path resumes it.
  }
}

/// With [givesWay], the upkeep that nobody asked for gives way to somebody who
/// waits for the family. Code creation and rotation keep their exclusive turn.
Future<RecoveryMaintenance?> recoveryMaintenanceWithinLock(
  Ref ref, {
  bool givesWay = false,
}) async {
  if (!ref.read(recoverySupportedProvider)) return null;
  final family = ref.read(familyStoreProvider);
  final identity = await family.readSyncV2();
  final keys = await ref.read(deviceKeysStoreProvider).read();
  var transport = ref.read(recoveryTransportProvider);
  var reader = ref.read(recoveryReaderProvider);
  if (identity == null || keys == null || transport == null || reader == null) {
    return null;
  }
  final store = ref.read(recoveryStoreProvider);
  // An unreadable journal does not say what was pending: the upkeep repairs it.
  if (givesWay &&
      (await store.hasUnreadableJournal() ||
          !const {'create', 'rotate'}.contains(
            (await store.readMaintenance(identity.syncId))?['kind'],
          ))) {
    final lock = ref.read(v2FamilyLockProvider);
    transport = RecoveryGivingWay(transport, lock);
    if (reader is EngineRecoveryReader) {
      reader = EngineRecoveryReader(
        generations: reader.generations,
        transport: givingWay(reader.transport, lock),
      );
    }
  }
  return RecoveryMaintenance(
    store: store,
    family: family,
    exporter: RecoveryExporter(ref.read(generationStoreProvider), reader),
    transport: transport,
    auth: V2Auth(
      syncId: identity.syncId,
      deviceId: identity.deviceId,
      credential: keys.serviceCredential,
    ),
  );
}

class RecoveryApplicationException implements Exception {
  const RecoveryApplicationException(
    this.code, {
    this.retryable = false,
    this.retryAt,
  });
  final String code;
  final bool retryable;
  final DateTime? retryAt;
}

/// Check under the family lock before changing family or pairing credentials.
Future<void> requireNoPendingRestore(Ref ref) async {
  if (!ref.read(recoverySupportedProvider)) return;
  await requireNoConfirmedErase(ref);
  final journal = await ref.read(recoveryStoreProvider).readRestore();
  if (journal != null && journal.phase != RecoveryPhase.active) {
    throw const RecoveryApplicationException('restore_pending');
  }
}

/// Deliberately returned by create/rotate only. Never put words/QR in provider
/// state; refresh/rebuild/restart cannot reveal an existing code.
class RecoveryCodeDisplay {
  RecoveryCodeDisplay(this.words, this.qrText);
  final List<String> words;
  final String qrText;
}

class RecoveryApplication extends Notifier<RecoveryStatus> {
  @override
  RecoveryStatus build() {
    if (ref.watch(recoverySupportedProvider)) {
      scheduleMicrotask(() {
        if (ref.mounted) unawaited(refresh());
      });
    }
    return const RecoveryStatus(RecoveryReadiness.absent);
  }

  void reportPhase(RecoveryPhase phase) {
    state = RecoveryStatus(
      RecoveryReadiness.updatePending,
      phase: phase,
      claimSent: phase == RecoveryPhase.locating ? false : state.claimSent,
      installationTransferred: state.installationTransferred,
    );
  }

  void reportClaimSent() {
    state = RecoveryStatus(
      state.readiness,
      cause: state.cause,
      phase: state.phase,
      claimSent: true,
      installationTransferred: state.installationTransferred,
      canDismissFailure: state.canDismissFailure,
    );
  }

  void _failure(
    RecoveryReadiness readiness,
    String cause, {
    DateTime? retryAt,
  }) {
    state = RecoveryStatus(
      readiness,
      cause: cause,
      retryAt: retryAt,
      phase: state.phase,
      claimSent: state.claimSent,
      installationTransferred:
          state.installationTransferred ||
          readiness == RecoveryReadiness.transferred,
    );
  }

  /// Only what [repairs] goes on with an unreadable journal.
  Future<T> _action<T>(
    Future<T> Function() task, {
    bool repairs = false,
  }) async {
    if (!ref.read(recoverySupportedProvider)) {
      throw const RecoveryApplicationException('not_configured');
    }
    try {
      if (!repairs &&
          await ref.read(recoveryStoreProvider).hasUnreadableJournal()) {
        throw const RecoveryJournalUnreadable();
      }
      return await task();
    } on RecoveryIncomplete catch (e) {
      _failure(RecoveryReadiness.needsAttention, e.code);
      throw RecoveryApplicationException(e.code);
    } on RecoverySourceException catch (e) {
      _failure(RecoveryReadiness.needsAttention, e.code);
      throw RecoveryApplicationException(e.code);
    } on SurpriseMigrationNoticeRequired {
      ref
          .read(surpriseMigrationStatusProvider.notifier)
          .set(SurpriseMigrationStatus.noticeRequired);
      throw const RecoveryApplicationException(
        'privacy_notice_required',
        retryable: true,
      );
    } on SyncTransportException catch (e) {
      final retryable = {
        SyncFailure.network,
        SyncFailure.server,
        SyncFailure.rateLimited,
      }.contains(e.failure);
      final wait = e.retryAfter;
      final retryAt = wait == null ? null : clock.now().add(wait);
      _failure(
        retryable
            ? RecoveryReadiness.updatePending
            : RecoveryReadiness.needsAttention,
        e.failure.name,
        retryAt: retryAt,
      );
      throw RecoveryApplicationException(
        e.failure.name,
        retryable: retryable,
        retryAt: retryAt,
      );
    } on V2TransferredException {
      _failure(RecoveryReadiness.transferred, 'transferred');
      throw const RecoveryApplicationException('transferred');
    } on V2ForbiddenException catch (e) {
      final cause = knownRecoveryServerCodes.contains(e.code)
          ? e.code
          : 'invalid_response';
      final transferred = cause == 'credential_replaced';
      _failure(
        transferred
            ? RecoveryReadiness.transferred
            : RecoveryReadiness.needsAttention,
        cause,
      );
      throw RecoveryApplicationException(cause);
    } on StateError catch (e) {
      throw RecoveryApplicationException(
        e.message == 'transferred' ? 'transferred' : 'operation_pending',
      );
    } on FamilyStoreUnavailable {
      // Neither the code nor the data are wrong: trying again can work.
      throw const RecoveryApplicationException('local_storage_unavailable');
    } on FormatException {
      throw const RecoveryApplicationException('unsupported_or_invalid_data');
    } on RecoveryException {
      throw const RecoveryApplicationException('invalid_code_or_capsule');
    } on RecoveryTransportException catch (e) {
      final retryable = e.retryable;
      final wait = e.retryAfter;
      final retryAt = wait == null ? null : clock.now().add(wait);
      _failure(
        e.code == 'credential_replaced'
            ? RecoveryReadiness.transferred
            : retryable
            ? RecoveryReadiness.updatePending
            : RecoveryReadiness.needsAttention,
        e.code,
        retryAt: retryAt,
      );
      throw RecoveryApplicationException(
        e.code,
        retryable: retryable,
        retryAt: retryAt,
      );
    } on RecoveryApplicationException {
      rethrow;
    } on Object {
      _failure(RecoveryReadiness.needsAttention, 'local_or_unsupported_state');
      throw const RecoveryApplicationException('local_or_unsupported_state');
    }
  }

  Future<RecoveryCodeDisplay> createCode() => _newCode(false);
  Future<RecoveryCodeDisplay> rotateCode() => _newCode(true);

  /// An unreadable journal is set aside with its key and recovery works again.
  /// In a family, its status then tells that the code has to be created anew.
  Future<void> _repairJournal() async {
    final store = ref.read(recoveryStoreProvider);
    if (!await store.hasUnreadableJournal()) return;
    final family = ref.read(familyStoreProvider);
    await store.replaceUnreadable(sid: (await family.readSyncV2())?.syncId);
  }

  Future<RecoveryCodeDisplay> _newCode(bool rotate) => _action(() async {
    if (ref.read(recoveryTransportProvider) == null ||
        ref.read(recoveryReaderProvider) == null) {
      throw const RecoveryApplicationException('not_configured');
    }
    final snapshot = await familySnapshot(ref);
    if (snapshot.identity?.inheritedSharedList == true &&
        await syncServiceRevoked(ref, inheritedSharedList: true)) {
      throw const RecoveryApplicationException('revoked');
    }
    final unfinished = await _finishNewCode(reopenRotation: rotate);
    if (unfinished != null) return unfinished;
    final code = RecoveryCode.generate();
    await ref.read(syncControllerProvider.notifier).firstUploadSettled();
    final lock = ref.read(v2FamilyLockProvider);
    var queued = false;
    try {
      final (local, engine, maintenance) = await lock.run(() async {
        final family = ref.read(familyStoreProvider);
        if (await family.readCommonFormatFloor() == kCommonEnvelopeV4Version) {
          // Before noting anything: nothing is sent until the person has
          // accepted how the surprises are kept.
          await _requireNotice(await ensureV2FamilyWithinLock(ref));
        }
        var existingIdentity = await family.readSyncV2();
        if (existingIdentity == null) {
          // Before noting the new code, that would be left half done.
          await family.confirmMissingV2();
          existingIdentity = await family.readSyncV2();
        }
        if (existingIdentity != null) {
          final journal = ref.read(recoveryStoreProvider);
          var pending = await journal.readMaintenance(existingIdentity.syncId);
          if (pending?['kind'] == RecoveryMaintenanceKind.update.name) {
            // The app started it by itself: it ends before the new code.
            await (await recoveryMaintenanceWithinLock(ref))?.resume();
            pending = await journal.readMaintenance(existingIdentity.syncId);
          }
          if (rotate && pending == null) {
            // The old words stay in use until the new ones are confirmed, so
            // their copy gets the family's present keys first.
            final maintenance = await recoveryMaintenanceWithinLock(ref);
            if (await maintenance?.missingKeysRetry() == Duration.zero) {
              await maintenance!.maintain();
              pending = await journal.readMaintenance(existingIdentity.syncId);
            }
            // That copy can have to wait: then so does the change.
            if (await maintenance?.missingKeysRetry() != null) {
              throw const RecoveryApplicationException('operation_pending');
            }
          }
          if (pending != null) {
            throw const RecoveryApplicationException('operation_pending');
          }
          final material = await journal.readMaterial(existingIdentity.syncId);
          final configured = material != null && material['retired'] != true;
          if (rotate && !configured) {
            throw const RecoveryApplicationException('not_configured');
          }
          if (!rotate && configured) {
            throw const RecoveryApplicationException('already_configured');
          }
        }
        // One owner of the non-reentrant lock, including v1 migration.
        if (await family.readRecoverySetup() != null) {
          throw const RecoveryApplicationException('setup_pending');
        }
        await family.prepareRecoveryCode(
          encodeBase64Url(code.entropy),
          rotate: rotate,
        );
        queued = true;
        await family.setRecoveryActivationPending(true);
        final local = await ensureV2FamilyWithinLock(ref);
        await ref.read(generationStoreProvider).adoptCurrent();
        await family.enableRemoteSync();
        final maintenance = (await recoveryMaintenanceWithinLock(ref))!;
        await maintenance.queueNewCode(code, rotate: rotate);
        await family.clearRecoverySetup();
        final transport = ref.read(syncV2TransportProvider);
        if (transport == null) {
          throw const RecoveryApplicationException('not_configured');
        }
        final engine = SyncV2Engine(
          transport: transport,
          local: local,
          withinRoundLock: lock.run,
        );
        try {
          await engine.ensureCreated();
        } on SyncTransportException catch (error) {
          if (error.failure == SyncFailure.rateLimited) {
            await ref
                .read(syncControllerProvider.notifier)
                .recordCreationRateLimit(local.identity, error);
          }
          rethrow;
        }
        return (local, engine, maintenance);
      });
      try {
        await engine.sync();
      } finally {
        if (ref.mounted) ref.invalidate(identityRulesProvider);
      }
      await lock.run(() async {
        await local.assertSyncWritable();
        final family = ref.read(familyStoreProvider);
        await family.setRecoveryActivationPending(false);
        await maintenance.resume();
        state = await maintenance.status();
        if (state.readiness != RecoveryReadiness.confirmationPending) {
          throw RecoveryApplicationException(
            state.cause ?? 'publication_pending',
            retryable: state.readiness == RecoveryReadiness.updatePending,
          );
        }
      });
      final display = await takeCreatedCode();
      if (display == null) {
        throw RecoveryApplicationException(
          state.cause ?? 'publication_pending',
        );
      }
      return display;
    } finally {
      if (queued && ref.mounted) {
        unawaited(
          ref.read(syncControllerProvider.notifier).resumeAfterPairing(),
        );
      }
    }
  });

  /// A list is not created until the person has accepted how the surprises are
  /// kept. One that already exists does not ask for it again here.
  Future<void> _requireNotice(AppSyncV2Local local) async {
    if (!(await local.readState()).created &&
        !SurpriseMigration.accepted(
          local,
          await local.readMigrationJournal(),
        )) {
      throw const SurpriseMigrationNoticeRequired();
    }
  }

  /// A code whose creation or change was cut short is finished instead of
  /// starting another one. Null if there is none.
  Future<RecoveryCodeDisplay?> _finishNewCode({
    required bool reopenRotation,
  }) async {
    final family = ref.read(familyStoreProvider);
    final identity = await family.readSyncV2();
    if (identity == null) return null;
    Future<bool> halfDone() async {
      final pending = await ref
          .read(recoveryStoreProvider)
          .readMaintenance(identity.syncId);
      return await family.readRecoverySetup() != null ||
          const {'create', 'rotate'}.contains(pending?['kind']);
    }

    if (await halfDone()) {
      if (await family.readCommonFormatFloor() == kCommonEnvelopeV4Version) {
        await ref.read(v2FamilyLockProvider).run(() async {
          final local = await AppSyncV2Local.load(ref);
          if (local != null) await _requireNotice(local);
        });
      }
      await ref.read(syncControllerProvider.notifier).syncNow();
      await refresh();
      final display = reopenRotation
          ? await _takeCreatedCode(reopenRotation: true)
          : await takeCreatedCode();
      if (display != null) return display;
      if (await family.recoveryActivationPending()) _checkCreationRateLimit();
      throw RecoveryApplicationException(
        state.cause ??
            (state.readiness == RecoveryReadiness.prepared
                ? 'already_configured'
                : 'publication_pending'),
        retryable: state.readiness == RecoveryReadiness.updatePending,
      );
    }
    return await hasCodeDisplay() ? takeCreatedCode() : null;
  }

  void _checkCreationRateLimit() {
    final sync = ref.read(syncControllerProvider);
    if (sync.issue != SyncIssue.rateLimited) return;
    const code = 'rateLimited';
    _failure(RecoveryReadiness.updatePending, code, retryAt: sync.retryAt);
    throw RecoveryApplicationException(
      code,
      retryable: true,
      retryAt: sync.retryAt,
    );
  }

  /// Probe before requesting PIN/biometrics; leaves the delivery untouched.
  Future<bool> hasCodeDisplay() async {
    if (!ref.read(recoverySupportedProvider)) return false;
    final identity = await ref.read(familyStoreProvider).readSyncV2();
    final store = ref.read(recoveryStoreProvider);
    return identity != null &&
        !await store.hasUnreadableJournal() &&
        await store.hasCodeDisplay(identity.syncId);
  }

  /// Consume only after the user has passed PIN/biometric verification.
  Future<RecoveryCodeDisplay?> takeCreatedCode() => _takeCreatedCode();

  Future<RecoveryCodeDisplay?> _takeCreatedCode({
    bool reopenRotation = false,
  }) async {
    if (!ref.read(recoverySupportedProvider)) return null;
    final wordlist = await loadRecoveryWordlist();
    final entropy = await ref.read(v2FamilyLockProvider).run(() async {
      final family = ref.read(familyStoreProvider);
      final identity = await family.readSyncV2();
      if (identity == null || (await family.recoveryBlockers()).person) {
        return null;
      }
      return ref
          .read(recoveryStoreProvider)
          .takeCodeDisplay(identity.syncId, reopenRotation: reopenRotation);
    });
    if (entropy == null) return null;
    final code = RecoveryCode(decodeBase64Url(entropy));
    await refresh();
    return RecoveryCodeDisplay(code.toWords(wordlist), code.toQrText());
  }

  /// Called after the word check succeeds (or a recovery file saved with the
  /// picker read back the same code), with this flow's one-time display.
  /// Throws `person_changed` when «Yo» changed since the code was installed
  /// (also while that invalidation is pending), like [confirmPossession].
  Future<void> confirmCreatedCode(RecoveryCodeDisplay display) => _action(
    () => _confirmCurrent(
      RecoveryCode.fromQrText(display.qrText),
      staleCode: 'operation_pending',
      fromDisplay: true,
    ),
  );

  /// ADR 0008: «Comprobar un fichero» (and any late confirmation from a
  /// recovery file). Confirms only when [code] is the current installed code;
  /// otherwise throws `not_current_code`. `wordsConfirmed` means «possession
  /// of the code verified», whatever proved it.
  Future<void> confirmPossession(RecoveryCode code) =>
      _action(() => _confirmCurrent(code, staleCode: 'not_current_code'));

  /// Under the family lock: same identity, current «Yo» equal to the person
  /// the code was installed for, no pending person invalidation, and the
  /// store's own checks (current E, not retired, not transferred).
  Future<void> _confirmCurrent(
    RecoveryCode code, {
    required String staleCode,
    bool fromDisplay = false,
  }) async {
    var committingRotation = false;
    try {
      await ref.read(v2FamilyLockProvider).run(() async {
        final family = ref.read(familyStoreProvider);
        final identity = await family.readSyncV2();
        if (identity == null) {
          throw const RecoveryApplicationException('not_configured');
        }
        if ((await family.recoveryBlockers()).person) {
          throw const RecoveryApplicationException('person_changed');
        }
        final self = await family.readSelfRecipient();
        final recovery = ref.read(recoveryStoreProvider);
        try {
          committingRotation = await recovery.confirmCode(
            identity.syncId,
            encodeBase64Url(code.entropy),
            checkPerson: true,
            personId: self,
            fromDisplay: fromDisplay,
          );
        } on StateError catch (e) {
          if (e.message == 'transferred') rethrow;
          if (e.message != 'person changed' &&
              fromDisplay &&
              await recovery.readFailure(identity.syncId) ==
                  'recovery_rotation_cancelled') {
            throw const RecoveryApplicationException(
              'recovery_rotation_cancelled',
            );
          }
          throw RecoveryApplicationException(
            e.message == 'person changed' ? 'person_changed' : staleCode,
          );
        }
        if (committingRotation) {
          final maintenance = (await recoveryMaintenanceWithinLock(ref))!;
          await maintenance.resume();
          state = await maintenance.status();
          if (state.cause case final cause?) {
            throw RecoveryApplicationException(
              cause,
              retryable: state.readiness == RecoveryReadiness.updatePending,
            );
          }
        }
        await _refresh();
      });
    } finally {
      if (committingRotation && ref.mounted) {
        unawaited(ref.read(syncControllerProvider.notifier).syncNow());
      }
    }
  }

  /// Advisory for the removal dialog. Includes web credentials. The operation
  /// rechecks the server under CAS. Falls back to known local access offline;
  /// never changes recovery status, resumes local work or queues a removal.
  Future<bool> removalStopsRemoteSync() async {
    var stops = true;
    try {
      if (!ref.read(recoverySupportedProvider)) return stops;
      final store = ref.read(familyStoreProvider);
      final identity = await store.readSyncV2();
      if (identity == null) return stops;
      final cached = V2SyncState.fromJson(await store.readSyncV2State());
      final departed = cached.health?.departedDevices ?? const <String>{};
      bool other(String id) =>
          id != identity.deviceId && !departed.contains(id);
      stops =
          !(cached.health?.unbackedCredentials.any(other) ?? false) &&
          !cached.pendingRevocations.any(other) &&
          !cached.pendingUnbackedRevocations.any(other);
      final keys = await ref.read(deviceKeysStoreProvider).read();
      if (keys == null) return stops;
      final registry = await store.readRegistry(
        anchor: RegistryAnchor(
          deviceId: identity.deviceId,
          signingKey: keys.publicKeys.signing,
        ),
      );
      if (registry != null) {
        final view = await registry.viewFor(
          rules: identityRulesForCommonFormat(
            await store.readCommonFormatFloor(),
          ),
          me: identity.deviceId,
          mySigningKey: keys.publicKeys.signing,
          // Only membership matters here, not surprise entitlements.
          livePeople: const {},
        );
        stops =
            stops &&
            !view.members.any(other) &&
            !view.pending.any((d) => other(d.deviceId)) &&
            !view.inactiveWebs.any((w) => other(w.deviceId));
      }
      final transport = ref.read(syncV2TransportProvider);
      if (transport == null) return stops;
      final got = await transport.getList(
        V2Auth(
          syncId: identity.syncId,
          deviceId: identity.deviceId,
          credential: keys.serviceCredential,
        ),
      );
      if (got is V2GetOk) {
        return !got.snapshot.devices.any(
          (d) => !d.revoked && d.deviceId != identity.deviceId,
        );
      }
      if (got is V2GetNotFound) return true;
    } on Object {
      // This preview is advisory, including when local data cannot be read.
    }
    return stops;
  }

  Future<void> retireCode() => _action(() async {
    final sync = ref.read(syncControllerProvider.notifier);
    await sync.suspendForRecovery();
    try {
      await ref.read(v2FamilyLockProvider).run(() async {
        final maintenance = await recoveryMaintenanceWithinLock(ref);
        if (maintenance == null) {
          throw const RecoveryApplicationException('not_configured');
        }
        await ref.read(familyStoreProvider).setRecoveryRemovalPending(true);
        await maintenance.retire();
        state = await maintenance.status();
        await sync.finishRecoveryRemovalWithinLock();
      });
    } finally {
      sync.finishRecoveryClaim();
      unawaited(sync.syncNow());
    }
  });

  /// Cancels maintenance, preserving the installed code unless a rotation
  /// already committed remotely. In that case, completes its one-time delivery
  /// ([hasCodeDisplay]/[takeCreatedCode]). Ambiguous creates are removed remotely.
  Future<void> cancelMaintenance() => _action(() async {
    await ref.read(v2FamilyLockProvider).run(() async {
      final maintenance = await recoveryMaintenanceWithinLock(ref);
      if (maintenance == null) {
        throw const RecoveryApplicationException('not_configured');
      }
      await maintenance.cancel();
      await _clearCancelledRemoval();
      state = await maintenance.status();
    });
    if (state.cause == 'cancellation_pending') {
      unawaited(ref.read(syncControllerProvider.notifier).syncNow());
    }
  });

  /// Dismiss a closed maintenance failure (see [RecoveryStatus.canDismissFailure]).
  /// Pending maintenance/restore must be resolved or cancelled first. Refreshes
  /// to absent/prepared according to the remaining installed material.
  Future<void> dismissFailure() => _action(() async {
    await ref.read(v2FamilyLockProvider).run(() async {
      await requireNoPendingRestore(ref);
      final identity = await ref.read(familyStoreProvider).readSyncV2();
      if (identity != null) {
        await ref.read(recoveryStoreProvider).dismissFailure(identity.syncId);
        await _clearCancelledRemoval();
      }
      await _refresh();
    });
  });

  Future<void> dismissDepartureNotice(String sid) async {
    await ref.read(recoveryStoreProvider).dismissDepartureWithRecovery(sid);
    if (ref.mounted) ref.invalidate(recoveryDepartureNoticeProvider);
  }

  Future<void> _clearCancelledRemoval() async {
    final family = ref.read(familyStoreProvider);
    final identity = await family.readSyncV2();
    if (identity == null) return;
    final recovery = ref.read(recoveryStoreProvider);
    final pending = await recovery.readMaintenance(identity.syncId);
    if (pending?['kind'] != RecoveryMaintenanceKind.retire.name &&
        (await recovery.readMaterial(identity.syncId))?['retired'] != true) {
      await family.setRecoveryRemovalPending(false);
    }
  }

  Future<void> refresh() async {
    try {
      await _refresh();
    } on Object {
      if (ref.mounted) {
        _failure(
          RecoveryReadiness.needsAttention,
          'local_or_unsupported_state',
        );
      }
    }
  }

  Future<void> _refresh() async {
    if (!ref.read(recoverySupportedProvider)) return;
    final transferred = await ref.read(familyStoreProvider).isTransferred();
    if (!ref.mounted) return;
    state = RecoveryStatus(
      state.readiness,
      cause: state.cause,
      phase: state.phase,
      claimSent: state.claimSent,
      installationTransferred: transferred,
      canDismissFailure: state.canDismissFailure,
      canCancel: state.canCancel,
      postponed: state.postponed,
      retryAt: state.retryAt,
    );
    final store = ref.read(recoveryStoreProvider);
    final journal = await store.readRestore();
    if (journal == null && await store.hasUnreadableJournal()) {
      throw const RecoveryJournalUnreadable();
    }
    if (!ref.mounted) return;
    if (journal != null && journal.phase != RecoveryPhase.active) {
      state = RecoveryStatus(
        journal.phase == RecoveryPhase.needsAttention
            ? RecoveryReadiness.needsAttention
            : RecoveryReadiness.updatePending,
        phase: journal.phase,
        cause: journal.data['reason'] as String?,
        claimSent: journal.claimSent,
        installationTransferred: transferred,
      );
      return;
    }
    if (transferred) {
      if (ref.mounted) {
        state = const RecoveryStatus(
          RecoveryReadiness.transferred,
          installationTransferred: true,
        );
      }
      return;
    }
    if (!ref.mounted) return;
    final maintenance = await recoveryMaintenanceWithinLock(ref);
    if (maintenance != null) {
      final next = await maintenance.status();
      if (ref.mounted) state = next;
    } else if (ref.mounted) {
      state = const RecoveryStatus(RecoveryReadiness.absent);
    }
  }

  /// Restores on an empty phone. With a family here, whichever it is, nothing
  /// starts (`has_family`): recovering next to it belongs to phase F of the
  /// ADR 0012. A restore already confirmed goes on from its journal.
  Future<void> restoreWords(String words) => _action(
    () async =>
        _restore(RecoveryCode.fromWords(words, await loadRecoveryWordlist())),
    repairs: true,
  );

  /// Same requirement as [restoreWords].
  Future<void> restoreQr(String text) =>
      _action(() => _restore(RecoveryCode.fromQrText(text)), repairs: true);

  /// ADR 0008: a recovery file gives the code E; from here it is exactly the
  /// words flow ([restoreWords]).
  Future<void> restoreCode(RecoveryCode code) =>
      _action(() => _restore(code), repairs: true);

  Future<void> _restore(RecoveryCode code) async {
    final controller = ref.read(recoveryControllerProvider);
    if (controller == null) {
      throw const RecoveryApplicationException('not_configured');
    }
    final sync = ref.read(syncControllerProvider.notifier);
    await sync.suspendForRecovery();
    late RecoveryJournal journal;
    try {
      journal = await ref.read(v2FamilyLockProvider).run(() async {
        await requireNoConfirmedErase(ref);
        if (await ref.read(familyStoreProvider).hasFamily()) {
          throw const RecoveryApplicationException('has_family');
        }
        await _repairJournal();
        return controller.start(code);
      });
    } on Object {
      // Resume the durable restore through the normal foreground/backoff path.
      sync.finishRecoveryClaim();
      unawaited(sync.syncNow());
      rethrow;
    }
    sync.finishRecoveryClaim();
    await _afterRestore(journal);
  }

  /// Discards local restore staging under the family lock. A confirmed remote
  /// claim is not undone; its retired installation stays read-only and can
  /// itself be recovered again using the code.
  Future<void> abandon() => _action(() async {
    final controller = ref.read(recoveryControllerProvider);
    final sync = ref.read(syncControllerProvider.notifier);
    await sync.suspendForRecovery();
    try {
      await ref
          .read(v2FamilyLockProvider)
          .run(
            () => controller == null
                ? RecoveryController.abandonLocal(
                    ref.read(recoveryStoreProvider),
                    ref.read(generationStoreProvider),
                  )
                : controller.abandon(),
          );
    } finally {
      sync.finishRecoveryClaim();
    }
    ref.invalidate(familyControllerProvider);
    await ref.read(familyControllerProvider.future);
    await refresh();
    unawaited(sync.resumeAfterPairing());
  });

  /// A maintenance failure belongs to recovery status, not the sync round.
  Future<void> reportMaintenanceFailure(Object error) async {
    try {
      await _action<void>(() => Future<void>.error(error));
    } on RecoveryApplicationException catch (e) {
      if (!e.retryable || !ref.mounted) return;
      // It goes on by itself: what is saved says whether the code is ready.
      await refresh();
      if (!ref.mounted || state.cause != null || state.hasPendingRestore) {
        return;
      }
      state = RecoveryStatus(
        state.readiness,
        cause: e.code,
        installationTransferred: state.installationTransferred,
        canCancel: state.canCancel,
        postponed: state.postponed,
        retryAt: state.retryAt,
      );
    }
  }

  Future<void> retry() => _action(() async {
    await ref.read(v2FamilyLockProvider).run(_repairJournal);
    final controller = ref.read(recoveryControllerProvider);
    final journal = await ref.read(recoveryStoreProvider).readRestore();
    if (controller != null &&
        journal != null &&
        journal.phase != RecoveryPhase.active) {
      final result = await ref
          .read(v2FamilyLockProvider)
          .run(() => controller.retryIncomplete());
      await _afterRestore(result);
    } else if (journal == null &&
        await ref.read(familyStoreProvider).load() == null) {
      // Going on by itself found that the code is gone and dropped the
      // restore: this phone is empty, so there is nothing to sync.
      state = const RecoveryStatus(
        RecoveryReadiness.needsAttention,
        cause: 'not_found',
      );
    } else {
      await ref.read(syncControllerProvider.notifier).syncNow();
      final failed = state.cause;
      await refresh();
      if (await ref.read(familyStoreProvider).recoveryActivationPending()) {
        _checkCreationRateLimit();
      }
      // The upkeep has just told why it could not go on, and what is saved
      // does not say it: it is still the reason why nothing has moved.
      if (ref.mounted &&
          failed != null &&
          state.cause == null &&
          state.readiness == RecoveryReadiness.updatePending) {
        state = RecoveryStatus(
          state.readiness,
          cause: failed,
          installationTransferred: state.installationTransferred,
          canCancel: state.canCancel,
          postponed: state.postponed,
          retryAt: state.retryAt,
        );
      }
    }
  }, repairs: true);

  Future<void> _afterRestore(RecoveryJournal journal) async {
    if (journal.phase == RecoveryPhase.active) {
      ref.invalidate(familyStoreProvider);
      ref.invalidate(deviceKeysStoreProvider);
      ref.invalidate(familyControllerProvider);
      await ref.read(familyControllerProvider.future);
      unawaited(ref.read(syncControllerProvider.notifier).resumeAfterPairing());
    }
    await refresh();
    if (journal.isUnavailableCodeOnEmptyPhone && ref.mounted) {
      state = const RecoveryStatus(
        RecoveryReadiness.needsAttention,
        cause: 'not_found',
      );
    }
  }
}

final recoveryApplicationProvider =
    NotifierProvider<RecoveryApplication, RecoveryStatus>(
      RecoveryApplication.new,
    );
final recoveryStatusProvider = Provider<RecoveryStatus>(
  (ref) => ref.watch(recoveryApplicationProvider),
);

/// The previous generation lost its remote code when this phone left.
final recoveryDepartureNoticeProvider = FutureProvider<String?>((ref) async {
  if (!ref.watch(recoverySupportedProvider)) return null;
  final store = ref.watch(familyStoreProvider);
  final recovery = ref.watch(recoveryStoreProvider);
  final departed = await recovery.readDepartureWithRecovery();
  return departed == (await store.readSyncV2())?.syncId ? null : departed;
});
