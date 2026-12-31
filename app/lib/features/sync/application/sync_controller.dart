import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/platform/monotonic.dart';
import '../../../core/platform/task_runner.dart';
import '../../../core/prefs/family_preferences.dart';
import '../../../core/sync/common_envelope_v4.dart' show CommonKeyMode;
import '../../../core/sync/device_keys.dart' show constantTimeEquals;
import '../../../core/sync/device_registry.dart';
import '../../../core/sync/envelope.dart';
import '../../../core/sync/family_doc.dart';
import '../../../core/sync/hlc.dart';
import '../../../core/sync/pairing_v2.dart';
import '../../../core/sync/recovery.dart';
import '../../family/application/family_controller.dart';
import '../../family/application/remote_change.dart';
import '../../family/data/family_index.dart' show FamilyRemoteExit;
import '../../family/data/family_removal.dart'
    show familyRemovalJournalProvider, familyRemovalPendingProvider;
import '../../family/data/family_session.dart';
import '../../family/data/family_store.dart';
import '../../family/data/device_keys_store.dart';
import '../../family/data/generation_store.dart';
import '../../family/data/recovery_store.dart';
import '../../family/data/storage_providers.dart';
import '../../family/data/surprise_migration_journal.dart'
    show MigrationAttemptKind, MigrationAttemptResult;
import '../../family/domain/family_errors.dart';
import '../data/sync_config.dart';
import '../data/sync_connectivity.dart';
import '../data/sync_request_limits.dart';
import '../data/recovery_transport.dart';
import '../data/sync_transport.dart';
import '../data/sync_transport_common.dart'
    show SyncResponse, kMaxStoredRetryAfter;
import '../data/sync_transport_v2.dart';
import '../domain/sync_clock.dart';
import '../domain/sync_keys.dart';
import '../domain/sync_status.dart';
import 'app_sync_v2_local.dart';
import 'common_v2.dart' show commonReadable;
import 'common_v2_cutover.dart' show kCommonFormatLatest;
import 'surprise_migration.dart';
import 'family_device_actions.dart' as device_actions;
import 'family_devices.dart' show devicePersonIds;
import 'family_devices.dart'
    as family_devices
    show departFamily, EraseWebs, localView, queueDeviceRemoval;
import 'family_snapshot.dart';
import 'generation_v2.dart';
import 'giving_way.dart';
import 'identity_rules_provider.dart' show identityRulesProvider;
import 'migration_v2.dart';
import 'pairing_v2_controller.dart'
    show syncReconnectNeededProvider, ensureV2FamilyWithinLock;
import 'peer_connected.dart';
import 'sync_v2_engine.dart';
import 'stored_sync_v2_local.dart';
import 'v2_health.dart';
import 'v2_health_provider.dart' show v2HealthProvider;
import 'recovery_providers.dart';

/// Listas en las que la persona apagó la sincronización (preferencias). Por
/// defecto está encendida para cualquier lista.
const _offListsKey = 'sync.offLists';

/// Whether browsers and recovery from a replaced copy may still have access.
final replacementDeparturePendingProvider = FutureProvider<bool>((ref) async {
  final generations = ref.watch(generationStoreProvider);
  return (await generations.pendingReplacementDepartures(
    includeUnconfirmed: true,
  )).isNotEmpty;
});

/// Plazo de un 429 por familia, como `"<syncId>:<ms desde 1970>"`.
/// El syncId vacío corresponde a una familia v1.
const _rateLimitKeyPrefix = FamilyPreferences.rateLimitPrefix;

/// Listas cuyo QR de emparejar se enseñó en este móvil y que siguen esperando
/// al segundo móvil (preferencias): `"<ms desde 1970>:<listId>"`.
const _peerWaitKey = 'sync.peerWait';

/// Listas cuyo QR pudo llegar a otro móvil, aunque ya haya acabado el sondeo.
const _sharedQrKey = 'sync.sharedQr';

/// Lista v1 creada aquí que aún no pudo publicarse ni compartir su clave.
const _neverSharedKey = 'sync.neverShared';

/// La invitación viva de este móvil (preferencias), como JSON
/// `{"l": listId, "i": id de la invitación, "e": caduca, en ms}`. La escribe
/// y la borra `InviteHostController`; aquí solo se mira si sigue viva.
const kActiveInviteKey = 'sync.activeInvite';

/// Listas que este móvil, sin nadie emparejado, subió solo para poder
/// invitar (preferencias). Mientras la marca siga puesta y no haya ni segundo
/// móvil ni invitación viva, la copia del servidor sobra y hay que borrarla;
/// se quita al borrarla o al emparejarse.
const _inviteCopyKey = 'sync.inviteCopy';

/// v2: `syncId` de la lista que este móvil, solo, subió para un
/// emparejamiento que acabó sin nadie nuevo (preferencias). Mientras siga
/// puesta, la copia del servidor sobra: se borra y se reintenta al arrancar
/// y al volver a primer plano (revisión de la fase 2b, hallazgo 14).
const _v2InviteCopyKey = 'sync.v2InviteCopy';

/// The list whose last round could not send what changed here (preferences).
/// Written only then, and removed by the next round that confirms it.
const _unsentKey = 'sync.unsent';

/// La sincronización no está lista para lo que se pide (apagada, sin
/// servidor, sin red...). [status] dice por qué.
class SyncNotReadyException implements Exception {
  /// Crea el error.
  const SyncNotReadyException(this.status);

  /// El estado en ese momento.
  final SyncStatus status;

  @override
  String toString() => 'SyncNotReadyException($status)';
}

class _Stale implements Exception {
  const _Stale();
}

class _FirstUploadTooLarge implements Exception {
  const _FirstUploadTooLarge();
}

class _ConflictLoop implements Exception {
  const _ConflictLoop();
}

enum _SyncTrigger { requested, startup, automatic, watchPoll }

enum EraseRemoteDeparture { complete, unconfirmed, webUnconfirmed }

/// Sincroniza la familia de este móvil con el servidor (ADR 0002).
///
/// Ciclo: `GET` → abrir, fusionar y `clock.receive` → `PUT` con `baseVersion`;
/// ante un `409` fusiona lo que devuelve y reintenta. Sube tras cada cambio
/// local (con un retardo para agrupar), al arrancar y al volver a primer plano,
/// y mientras la app está delante escucha el WebSocket. Sin red guarda en
/// local y reintenta con espera creciente. La fusión entrante pasa por
/// `FamilyController.mergeCommon`, que va en la misma cola que las ediciones.
///
/// Recovery enables automatic sync for a single phone through the durable
/// `remoteSyncEnabled` flag, including after restoration and restart. Other
/// families wait for a second phone (`paired`) before uploading or opening
/// a WebSocket. The other exceptions are for connecting that second phone:
/// - crear una invitación sube la lista una vez ([readyCredentials]): el
///   servidor la necesita para invitar;
/// - tras enseñar el QR de emparejar ([expectPeer]) mira, solo con `GET`, si
///   el otro móvil ya ha subido su primera copia. Si esa consulta falla (sin
///   red, `5xx`, `429`) no hay reintentos con espera creciente ni nada en
///   segundo plano: vuelve a [SyncPhase.waitingForPeer] y mira en el siguiente
///   sondeo, mientras la app esté delante.
///
/// Los móviles que ya estaban emparejados sincronizan como siempre.
class SyncController extends Notifier<SyncStatus> {
  SyncTransport? _transport;
  Timer? _debounce;
  Timer? _retry;
  Timer? _writeRetry;
  ({String listId, String? syncId, Duration until, DateTime wallUntil})?
  _retryAfter;
  Timer? _watchRetry;
  Timer? _watchPoll;
  int _watchPollCount = 0;
  final _watchPollJitter = Random();
  Timer? _peerPoll;
  Timer? _migrationPoll;

  /// The next try to save the copy of the code when the family has keys that it
  /// lacks. After [_kCopyRetries] in a row it waits for another round.
  Timer? _copyRetry;
  int _copyRetries = 0;
  static const _kCopyRetries = 8;
  StreamSubscription<SyncEvent>? _watch;
  StreamSubscription<bool>? _connectivity;
  bool? _networkAvailable;
  bool _retryOnReconnect = false;
  _Lifecycle? _observer;

  bool _foreground = true;
  Future<void>? _running;
  VoidCallback? _interruptRound;
  VoidCallback? _interruptWatchPoll;
  Future<FamilyRemoteExit>? _stopping;
  bool _stoppingForRemoval = false;
  String? _removalSyncCheck;
  bool _departurePaused = false;
  Future<void>? _replacementDeparture;
  Timer? _replacementDepartureRetry;
  int _replacementDepartureFailures = 0;
  bool _again = false;
  int _remainingBatchWork = 0;
  bool _requestedAgain = false;

  /// Counts the document changes. A round compares it to know whether what it
  /// has just confirmed includes them all.
  int _documentChanges = 0;
  Object _session = Object();

  /// [_documentChanges] when a round last confirmed all of them.
  int _confirmedChanges = 0;

  /// The family is being closed: it sends what waits and nothing new starts.
  bool _leaving = false;

  /// The scheduled upload has a reason other than the document itself.
  bool _uploadBeyondDocument = false;

  /// The scheduled upload came due during a round, which may already cover it.
  bool _uploadDue = false;

  /// Time since the last upload scheduled with the shorter wait.
  final _sinceFirstDebounce = Stopwatch();
  int? _versionDuringSync;
  ({V2Auth auth, SurpriseMigrationConservation state})? _migrationConservation;
  bool _claimingRecovery = false;

  String? _listId;
  FamilyKey? _key;
  SyncCredentials? _auth;
  int? _version;
  String? _synced;
  bool _hasUploaded = false;
  int _failures = 0;

  /// Si la familia ya tenía otro móvil emparejado la última vez que se miró.
  bool _wasPaired = false;

  Future<void> _rememberingLocalList = Future<void>.value();
  Future<void> _deviceRemovalTail = Future<void>.value();
  int _queuedDeviceRemovals = 0;
  final _deviceRemovals = <String, Future<RegistryChange>>{};
  Future<void> _writingSharedQr = Future<void>.value();

  /// Si el ciclo en marcha puede subir aunque no haya segundo móvil: lo pide
  /// quien va a crear una invitación.
  bool _inviteUpload = false;

  /// Si hay una invitación a medio crear (la lista ya se ha pedido subir y la
  /// invitación aún no está guardada).
  bool _inviting = false;

  /// Si el ciclo en marcha solo mira (`GET`) si ha entrado el móvil que leyó
  /// el QR: este móvil no tiene a nadie emparejado ni va a invitar.
  bool _pollOnly = false;
  int _watchFailures = 0;

  /// Since the current WebSocket opened.
  Stopwatch? _watchOpen;

  /// The last WebSocket opened and dropped before [SyncTiming.watchStableAfter].
  /// The next one waits for its turn even if a round ends first: opening it
  /// asks for another round, and they would follow one another without a pause.
  bool _watchDropped = false;

  /// Si el WebSocket se cortó y al reabrirlo hay que ponerse al día.
  bool _catchUp = false;

  /// v2 (ADR 0004): las credenciales de este móvil en la lista v2 de la
  /// última vuelta, o null si la familia sigue en v1.
  V2Auth? _v2Auth;
  ({String syncId, int limit})? _slotBatch;

  /// v2: hay un emparejamiento en marcha y la lista tiene que subir aunque
  /// este móvil todavía esté solo.
  bool _v2Pairing = false;

  /// v2: si ya se ha mirado en esta sesión la copia v1 que queda.
  bool _legacyChecked = false;

  /// v2: credenciales activas en el servidor que el registro de este móvil
  /// no respalda (para que la fase 3 las revoque).
  List<String> unbackedCredentials = const [];

  /// v2: el servidor dice que esta generación ha cruzado un aviso de
  /// `capacity` (fase 3: proponer renovar).
  bool renewSuggested = false;

  /// v2: la familia ya está en v2 (la última vuelta lo vio).
  bool get isV2 => _v2Auth != null;

  FamilyController get _family => ref.read(familyControllerProvider.notifier);

  Future<T> _withLoadedFamilyLock<T>(Future<T> Function() action) async {
    // Loading the controller can take the lock to retire deleted scopes.
    await familySnapshot(ref);
    return ref.read(v2FamilyLockProvider).run(action);
  }

  SyncTiming get _timing => ref.read(syncTimingProvider);

  @override
  SyncStatus build() {
    final transport = ref.watch(syncTransportProvider);
    _transport = transport;
    if (transport == null) {
      return const SyncStatus.notConfigured();
    }
    ref.onDispose(_dispose);
    _observer = _Lifecycle(this);
    WidgetsBinding.instance.addObserver(_observer!);
    _connectivity = ref
        .read(syncConnectivityProvider)
        .listen(_onConnectivity, onError: (Object _) {});
    ref.listen<AsyncValue<FamilyState>>(familyControllerProvider, _onFamily);
    scheduleMicrotask(() {
      if (ref.mounted) {
        _onFamily(null, ref.read(familyControllerProvider));
      }
    });
    return const SyncStatus(SyncPhase.noFamily);
  }

  void _dispose() {
    _interruptRound?.call();
    unawaited(_connectivity?.cancel());
    _connectivity = null;
    _networkAvailable = null;
    _debounce?.cancel();
    _copyRetry?.cancel();
    _retry?.cancel();
    _writeRetry?.cancel();
    _watchRetry?.cancel();
    _watchPoll?.cancel();
    _migrationPoll?.cancel();
    _peerPoll?.cancel();
    _replacementDepartureRetry?.cancel();
    unawaited(_watch?.cancel());
    _watch = null;
    final observer = _observer;
    if (observer != null) {
      WidgetsBinding.instance.removeObserver(observer);
    }
  }

  // ------------------------------------------------------------- ajustes

  bool _isEnabled(String listId) {
    if (_removalSyncCheck == listId) return true;
    final off = ref.read(familyPreferencesProvider).getStringList(_offListsKey);
    return off == null || !off.contains(listId);
  }

  Future<void> _writeEnabled(String listId, bool enabled) async {
    final prefs = ref.read(familyPreferencesProvider);
    final off = {...?prefs.getStringList(_offListsKey)};
    if (enabled) {
      off.remove(listId);
    } else {
      off.add(listId);
    }
    await prefs.setStringList(_offListsKey, off.toList());
  }

  /// Tras emparejar otro móvil (en los dos lados): quien conecta dos móviles
  /// quiere que se sincronicen, así que si la lista de ahora tenía la
  /// sincronización apagada (p. ej. tras «Dejar de sincronizar») se vuelve a
  /// encender, y se hace una vuelta. Lee la lista de la familia, no `_listId`:
  /// en el invitado la familia acaba de cambiar.
  Future<void> resumeAfterPairing() =>
      _resumeAfterPairing(guestInstalled: false);

  /// Publishes local activation before the guest flow reports completion.
  Future<void> resumeAfterGuestPairing() =>
      _resumeAfterPairing(guestInstalled: true);

  Future<void> _resumeAfterPairing({required bool guestInstalled}) async {
    final listId = (await ref.read(familyControllerProvider.future))
        .identity
        ?.listId;
    if (!ref.mounted) return;
    if (listId != null && !_isEnabled(listId)) {
      await _writeEnabled(listId, true);
      if (!ref.mounted) return;
    }
    // A replacement may keep the same list and key. Its old authorization
    // status must stop applying as soon as the new credential is installed.
    if (listId != null &&
        listId == _listId &&
        (state.phase == SyncPhase.disabled ||
            (guestInstalled &&
                (state.phase == SyncPhase.removed ||
                    state.issue == SyncIssue.auth)))) {
      state = SyncStatus(SyncPhase.idle, lastSyncAt: state.lastSyncAt);
    }
    if (guestInstalled) {
      unawaited(syncNow());
    } else {
      await syncNow();
    }
  }

  void _pauseSync() {
    _claimingRecovery = true;
    _again = false;
    _resetSession();
  }

  /// Drain the old principal before an explicit claim.
  Future<void> suspendForRecovery() async {
    _pauseSync();
    await _running;
    await _rememberingLocalList;
    if (ref.mounted) _resetSession();
  }

  void finishRecoveryClaim() => _claimingRecovery = false;

  /// Before closing the family: it stops listening and sends what still waits,
  /// without letting a slow network hold the close longer than [patience].
  /// What is not confirmed is already on disk and goes out when the family
  /// opens again.
  Future<void> flushBeforeClose({
    Duration patience = const Duration(seconds: 2),
  }) async {
    _leaving = true;
    _closeWatch();
    if (_transport == null || !state.active) return;
    if (_debounce == null && _retry == null && _running == null) return;
    await syncNow().timeout(patience, onTimeout: () {});
    if (ref.mounted) await _noteUnsent();
  }

  bool _durablePending = false;

  bool get _markedUnsent =>
      _listId != null &&
      ref.read(familyPreferencesProvider).getString(_unsentKey) == _listId;

  /// Whether something that changed on this phone is not known to be on the
  /// server. Alone, or without synchronization, there is nowhere to send it.
  bool get hasUnsentChanges =>
      state.active &&
      state.phase != SyncPhase.waitingForPeer &&
      (_documentChanges != _confirmedChanges ||
          _markedUnsent ||
          _durablePending ||
          state.waitingForServiceTime ||
          state.uploadEligibleAt != null);

  /// Keeps the mark of what was not sent before the family is closed.
  Future<void> rememberUnsent() => _noteUnsent();

  /// A round ended without confirming what changed here.
  Future<void> _noteUnsent() async {
    final listId = _listId;
    if (listId == null || !hasUnsentChanges) return;
    ref.read(unsentChangesProvider.notifier).set(true);
    if (_markedUnsent) return;
    await ref.read(familyPreferencesProvider).setString(_unsentKey, listId);
  }

  bool _confirmedHere = false;

  /// Whether a round confirmed what this phone had since the family was opened,
  /// even if that round has not ended yet.
  bool get confirmedHere => _confirmedHere;

  /// A round confirmed the document as it was at [changes].
  void _noteSent(int changes) {
    _confirmedChanges = changes;
    _confirmedHere = true;
    if (!ref.mounted) return;
    ref.read(unsentChangesProvider.notifier).set(hasUnsentChanges);
    if (_markedUnsent && !_durablePending && changes == _documentChanges) {
      unawaited(ref.read(familyPreferencesProvider).remove(_unsentKey));
      ref.read(unsentChangesProvider.notifier).set(false);
    }
  }

  Future<({String? revision, bool journalPending})> _loadSyncRevision(
    FamilyStore store, {
    required bool shared,
    SyncIdentityV2? identity,
  }) async {
    final revision = await store.readSyncRevision();
    final journal = identity == null
        ? null
        : await store.readSurpriseMigrationJournal(identity);
    final fullInstalled = journal?.fullInstalled ?? false;
    final journalPending =
        journal?.attempts.values.any(
          (entry) =>
              entry.result == MigrationAttemptResult.pending &&
              (!fullInstalled ||
                  entry.kind != MigrationAttemptKind.contribution),
        ) ??
        false;
    final protectedPending =
        identity != null && await store.hasUnpublishedProtectedGifts();
    if (!ref.mounted) throw const _Stale();
    _durablePending =
        (shared && revision != confirmedSyncRevision) ||
        journalPending ||
        protectedPending;
    if (_durablePending) {
      ref.read(unsentChangesProvider.notifier).set(true);
    }
    return (revision: revision, journalPending: journalPending);
  }

  /// Completes a durable code removal while holding v2FamilyLockProvider.
  /// Returns true after retiring the remote list and selecting a local generation.
  ///
  /// With [givesWay], what it reads is given up when somebody waits for the
  /// family.
  Future<bool> finishRecoveryRemovalWithinLock({bool givesWay = false}) async {
    final store = ref.read(familyStoreProvider);
    final local = await AppSyncV2Local.load(ref);
    final wire = ref.read(syncV2TransportProvider);
    if (local == null || wire == null) throw SyncNotReadyException(state);
    final transport = givesWay
        ? givingWay(
            wire,
            ref.read(v2FamilyLockProvider),
            automaticRetirement: true,
          )
        : wire;
    final recovery = ref.read(recoveryStoreProvider);
    if ((await recovery.readMaterial(local.identity.syncId))?['retired'] !=
        true) {
      final pending = await recovery.readMaintenance(local.identity.syncId);
      if (pending == null || (pending['intent'] as Map)['cause'] != null) {
        await store.setRecoveryRemovalPending(false);
      }
      return false;
    }
    final auth = V2Auth(
      syncId: local.identity.syncId,
      deviceId: local.identity.deviceId,
      credential: local.keys.serviceCredential,
    );
    final engine = SyncV2Engine(
      transport: transport,
      local: local,
      readOnly: true,
    );
    for (var attempt = 0; attempt < 3; attempt++) {
      final got = await transport.getList(auth);
      if (got is V2GetOk) {
        final snapshot = got.snapshot;
        if (snapshot.devices.any(
          (d) => !d.revoked && d.deviceId != auth.deviceId,
        )) {
          await store.disableRemoteSync();
          await store.setRecoveryRemovalPending(false);
          return false;
        }
        if (!await engine.mergeSnapshotForRetirement(snapshot)) continue;
        final deleted = await transport.deleteList(
          auth,
          version: snapshot.version,
        );
        if (deleted is V2WriteStale) continue;
      }
      // A lost DELETE response is resolved by the next GET returning missing.
      final wasEpoch =
          await local.commonFormatFloor() == kCommonEnvelopeV4Version &&
          await local.commonKeyMode() == CommonKeyMode.epoch;
      _resetSession();
      _v2Auth = null;
      await startNewGenerationV2(
        ref,
        continueFamily: await _keepsPerson(),
        useSimpleCommonKey: wasEpoch,
      );
      if (ref.mounted) {
        ref.invalidate(localRegistryReadProvider);
        state = SyncStatus(
          SyncPhase.waitingForPeer,
          lastSyncAt: state.lastSyncAt,
        );
      }
      return true;
    }
    throw const SyncTransportException(
      SyncFailure.server,
      'removal contention',
    );
  }

  /// Retire an already synchronized copy once only this credential remains.
  /// Called under the family lock, after merging all observed server changes.
  /// Any uncertain membership, recovery or revocation keeps the remote copy.
  Future<bool> _retireUnsharedListWithinLock(
    AppSyncV2Local local,
    V2SyncOutcome outcome, {
    bool afterDeviceRemoval = false,
  }) async {
    // A round can publish registry or slot changes while the common is blocked.
    final commonStatus = outcome.commonStatus;
    final allowedRemovals = afterDeviceRemoval ? 1 : 0;
    if (_queuedDeviceRemovals > allowedRemovals ||
        outcome.published == null ||
        (commonStatus != null && !commonReadable(commonStatus)) ||
        outcome.hasOtherActiveCredential ||
        outcome.unpublishedProtected ||
        outcome.rejectedSlots > 0 ||
        outcome.frozenPeople.isNotEmpty) {
      return false;
    }
    try {
      final store = ref.read(familyStoreProvider);
      final pending = await local.readState();
      // Reusing the authenticated epoch copy lets the remaining phone invite
      // again. A new RG 4 generation can only be uploaded in simple mode.
      if (_v2Pairing ||
          _stopping != null ||
          await local.commonKeyMode() == CommonKeyMode.epoch ||
          !pending.created ||
          pending.version == null ||
          pending.pendingRevocations.isNotEmpty ||
          pending.pendingUnbackedRevocations.isNotEmpty ||
          pending.revocationOperations.isNotEmpty ||
          pending.ignoredSlots.values.any(
            (slot) => slot.reason == IgnoredSlotReason.unreadable,
          ) ||
          await store.remoteSyncEnabled() ||
          await store.recoveryActivationPending() ||
          await store.recoveryRemovalPending() ||
          await store.readRecoverySetup() != null ||
          await store.pendingInviteAcknowledgement() != null) {
        return false;
      }
      final recovery = ref.read(recoveryStoreProvider);
      final material = await recovery.readMaterial(local.identity.syncId);
      if ((material != null && material['retired'] != true) ||
          await recovery.readMaintenance(local.identity.syncId) != null) {
        return false;
      }
      final view = await (await local.registry()).viewFor(
        rules: identityRulesForCommonFormat(await local.commonFormatFloor()),
        me: local.identity.deviceId,
        mySigningKey: local.keys.publicKeys.signing,
        livePeople: const {},
      );
      if (view.pending.isNotEmpty || view.revokedByOthers) return false;
      final transport = givingWay(
        ref.read(syncV2TransportProvider)!,
        ref.read(v2FamilyLockProvider),
        automaticRetirement: true,
      );
      final auth = V2Auth(
        syncId: local.identity.syncId,
        deviceId: local.identity.deviceId,
        credential: local.keys.serviceCredential,
      );
      final got = await transport.getList(auth);
      if (_queuedDeviceRemovals > allowedRemovals ||
          _v2Pairing ||
          _stopping != null ||
          !_isEnabled(local.identity.listId)) {
        return false;
      }
      if (got is V2GetNotFound) return await _finishGoneV2WithinLock(local);
      // Do not delete updates we have not merged, or a newly approved peer.
      if (got is! V2GetOk ||
          got.snapshot.version != outcome.version ||
          got.snapshot.devices.any(
            (d) => !d.revoked && d.deviceId != auth.deviceId,
          )) {
        return false;
      }
      await store.savePendingAutomaticRetirement(
        syncId: auth.syncId,
        version: outcome.version,
      );
      if (_queuedDeviceRemovals > allowedRemovals ||
          _v2Pairing ||
          _stopping != null ||
          !_isEnabled(local.identity.listId)) {
        await store.savePendingAutomaticRetirement(syncId: auth.syncId);
        return false;
      }
      try {
        final deleted = await transport.deleteList(
          auth,
          version: outcome.version,
          automaticRetirement: true,
        );
        if (deleted is V2WriteStale) {
          await store.savePendingAutomaticRetirement(syncId: auth.syncId);
          return false;
        }
      } on V2AutomaticRetirementRejected {
        await store.savePendingAutomaticRetirement(syncId: auth.syncId);
        return false;
      }
      return await _finishGoneV2WithinLock(local);
    } on Object {
      // Cleanup must not change the result of a completed sync or revocation.
      // Keep persisted state so the next round can reconcile a lost response.
      return false;
    }
  }

  /// Enciende o apaga la sincronización de la lista de este móvil.
  Future<void> setEnabled(bool enabled) async {
    final listId = _listId;
    if (_transport == null || listId == null) {
      return;
    }
    await _writeEnabled(listId, enabled);
    if (!ref.mounted) return;
    if (enabled) {
      state = SyncStatus(SyncPhase.idle, lastSyncAt: state.lastSyncAt);
      await syncNow();
    } else {
      await _running;
      if (!ref.mounted) return;
      _resetSession();
      state = SyncStatus(SyncPhase.disabled, lastSyncAt: state.lastSyncAt);
    }
  }

  /// «Dejar de sincronizar»: borra la copia del servidor (`DELETE`) y apaga la
  /// sincronización. Lanza [SyncTransportException] si queda una operación
  /// remota por confirmar. Se puede reintentar con las mismas claves.
  ///
  /// Otro móvil de la familia que siga sincronizando volverá a subir la lista
  /// al ver el `404` o el cierre 4404 del WebSocket (ADR 0002, caducidad).
  ///
  /// En v2 (ADR 0004), con otros móviles en la familia, este móvil **sale de
  /// la familia** ([leaveFamily]): revoca su credencial y deja la lista a los
  /// demás, también desde «Borrar todo». Solo se borra la lista entera del
  /// servidor si este es el último móvil con acceso (hallazgo 2: borrarla con
  /// otros dentro los dejaba sin salida, porque su syncId no vuelve). Después
  /// este móvil estrena una generación propia sin otros móviles
  /// ([startNewGenerationV2]): para volver hay que conectarlo otra vez.
  ///
  /// Devuelve lo que se sabe del servidor: `confirmed` si respondió que este
  /// móvil ya no está, `none` si no había nada que dejar (nunca se compartió,
  /// o la lista pasó a otro móvil) y `pending` si no se llegó a preguntar o
  /// la familia cambió por el camino. Con `pending` no se puede borrar nada.
  ///
  /// The phone keeps its verified person after departure. A retry can check
  /// the service's receipt if the response was lost.
  Future<FamilyRemoteExit> stopSyncing() => _stop(beforeRemoval: false);

  /// Confirms pending changes before giving up access to a copy being erased.
  Future<FamilyRemoteExit> stopSyncingForRemoval() =>
      _stop(beforeRemoval: true);

  Future<FamilyRemoteExit> _stop({required bool beforeRemoval}) {
    final running = _stopping;
    if (running != null) {
      return _stoppingForRemoval == beforeRemoval
          ? running
          : Future.value(FamilyRemoteExit.pending);
    }
    _stoppingForRemoval = beforeRemoval;
    return _stopping = _stopWithEditGuard(beforeRemoval: beforeRemoval)
        .onError<FamilyStoreUnavailable>(
          (_, stack) => Error.throwWithStackTrace(
            const SyncTransportException(
              SyncFailure.protocol,
              'the key store did not answer',
            ),
            stack,
          ),
        )
        .whenComplete(() => _stopping = null);
  }

  Future<FamilyRemoteExit> _stopWithEditGuard({
    required bool beforeRemoval,
  }) async {
    if (!beforeRemoval) return _stopSyncing(beforeRemoval: false);
    final family = _family;
    var readyToErase = false;
    try {
      final result = await _stopSyncing(beforeRemoval: true);
      if (result == FamilyRemoteExit.pending || !ref.mounted) {
        return FamilyRemoteExit.pending;
      }
      final archives = await ref
          .read(generationStoreProvider)
          .pendingReplacementDepartures(includeUnconfirmed: true);
      readyToErase = archives.isEmpty;
      return readyToErase ? result : FamilyRemoteExit.pending;
    } finally {
      if (!readyToErase) family.pauseEditsForRemoval(false);
    }
  }

  /// Attempt remote departure for a confirmed local erase.
  /// Sync remains paused until the caller has erased local storage.
  /// [within] can shorten the wait, when it is shared with other groups.
  Future<EraseRemoteDeparture> stopSyncingForErase({Duration? within}) async {
    final transport = _transport;
    _pauseSync();
    if (transport == null) return EraseRemoteDeparture.complete;
    final limit = _timing.eraseRemoteTimeout;
    final timeout = within != null && within < limit ? within : limit;
    const expired = SyncTransportException(
      SyncFailure.network,
      'remote departure timed out',
    );
    var timedOut = false;
    void check() {
      if (timedOut || !ref.mounted) throw expired;
    }

    final pendingWebs = family_devices.EraseWebs();
    final archivedWebs = <String, family_devices.EraseWebs>{};
    var archivesChecked = false;
    var confirmed = false;
    try {
      final generations = ref.read(generationStoreProvider);
      Future<void> leaveArchived() async {
        await _loadArchivedWebs(generations, archivedWebs);
        archivesChecked = true;
        check();
        await _replacementDeparture;
        check();
        await _runReplacementDepartures(
          eraseCheck: check,
          archivedWebs: archivedWebs,
        );
      }

      Future<void> leave() async {
        await Future.wait([
          _leaveBeforeErase(transport, check, pendingWebs),
          leaveArchived(),
        ]);
        final remaining = await generations.pendingReplacementDepartures(
          includeUnconfirmed: true,
        );
        check();
        for (final id in remaining) {
          archivedWebs.putIfAbsent(id, family_devices.EraseWebs.new);
        }
        confirmed = remaining.isEmpty;
      }

      await leave().timeout(
        timeout,
        onTimeout: () {
          timedOut = true;
          _interruptRound?.call();
          throw expired;
        },
      );
    } on Object {
      // Local erase continues even when remote departure cannot be confirmed.
    }
    if (pendingWebs.mayRemain ||
        !archivesChecked ||
        archivedWebs.values.any((webs) => webs.mayRemain)) {
      return EraseRemoteDeparture.webUnconfirmed;
    }
    return confirmed
        ? EraseRemoteDeparture.complete
        : EraseRemoteDeparture.unconfirmed;
  }

  /// Whether a browser connected by this phone may still have access to the
  /// active or an archived copy of this group. Reads local storage only.
  Future<bool> hasKnownWebBeforeErase(FamilyDoc doc) =>
      hasKnownWebInStoredGroup(
        ref.read(familyStoreProvider),
        ref.read(generationStoreProvider),
        doc: doc,
      );

  /// Same local lookup for a closed group, without starting its sync engine.
  static Future<bool> hasKnownWebInStoredGroup(
    FamilyStore store,
    GenerationStore generations, {
    FamilyDoc? doc,
  }) async {
    if ((await _knownWebsBeforeErase(store, doc: doc)).isNotEmpty) {
      return true;
    }
    final archived = <String, family_devices.EraseWebs>{};
    await _loadArchivedWebs(generations, archived);
    return archived.values.any((webs) => webs.mayRemain);
  }

  static Future<void> _loadArchivedWebs(
    GenerationStore generations,
    Map<String, family_devices.EraseWebs> archived,
  ) async {
    final all = await generations.pendingReplacementDepartures(
      includeUnconfirmed: true,
    );
    for (final id in all) {
      final webs = archived.putIfAbsent(id, family_devices.EraseWebs.new);
      try {
        final departure = await generations.openReplacementDeparture(
          id,
          includeUnconfirmed: true,
        );
        if (departure != null) {
          webs.checked(await _knownWebsBeforeErase(departure.context.family));
        }
      } on Object {
        // This generation could still have a browser.
      }
    }
  }

  static Future<Set<String>> _knownWebsBeforeErase(
    FamilyStore store, {
    FamilyDoc? doc,
  }) async {
    if (await store.isTransferred()) return {};
    final storedDoc = doc ?? (await store.load())?.doc;
    if (storedDoc == null) throw StateError('group could not be checked');
    var local = await store.readLocalRegistry(storedDoc);
    if (!local.hasV2Identity) {
      await store.confirmMissingV2();
      local = await store.readLocalRegistry(storedDoc);
      if (!local.hasV2Identity &&
          syncProtocolOf(storedDoc) != kSyncProtocolV2) {
        return {};
      }
    }
    final view = local.snapshot?.view;
    if (view == null) throw StateError('registry could not be checked');
    final registry = view.registry;
    final webs = {
      for (final vouch in registry.vouches)
        if (vouch.by == view.me &&
            registry.recordByDigest(vouch.recordDigest)?.kind ==
                DeviceKind.web &&
            constantTimeEquals(
              view.self.signingKey,
              registry.recordByDigest(vouch.byRecord)?.keys.signing ?? const [],
            ))
          vouch.deviceId,
    };
    if (webs.isEmpty) return webs;
    try {
      final revoked = V2SyncState.fromJson(await store.readSyncV2State())
          .revokedWebCredentials;
      return webs.difference(revoked);
    } on Object {
      return webs;
    }
  }

  Future<void> _leaveBeforeErase(
    SyncTransport transport,
    void Function() check,
    family_devices.EraseWebs pendingWebs,
  ) async {
    final store = ref.read(familyStoreProvider);
    try {
      pendingWebs.checked(await _knownWebsBeforeErase(store));
    } on Object {
      // The server can still confirm what access remains.
    }
    // A request already on the wire must settle before remote deletion.
    await _running;
    await _stopping;
    check();
    final fam = await familySnapshot(ref);
    check();
    final identity = fam.identity;
    if (await store.isTransferred()) {
      pendingWebs.checked({});
      return;
    }
    if (identity == null) {
      pendingWebs.checked({});
      return;
    }
    var local = await AppSyncV2Local.load(ref);
    check();
    if (local == null) {
      // What reads as missing once can be there: then it leaves as such.
      await store.confirmMissingV2();
      check();
      local = await AppSyncV2Local.load(ref);
      check();
    }
    final v2Transport = ref.read(syncV2TransportProvider);
    if (local != null) {
      if (v2Transport == null) throw SyncNotReadyException(state);
      try {
        await _stopV2(
          local,
          v2Transport,
          beforeEraseRequest: check,
          pendingEraseWebs: pendingWebs,
        );
      } on V2ForbiddenException catch (error) {
        if (error.code != 'revoked' && error.code != 'credential_replaced') {
          rethrow;
        }
      }
      return;
    }
    if (syncProtocolOf(fam.doc) == kSyncProtocolV2) {
      // On the server with an identity that cannot be read: not v1.
      throw const SyncTransportException(
        SyncFailure.protocol,
        'the v2 identity is missing',
      );
    }
    final listId = identity.listId;
    if (!identity.paired &&
        !_inviting &&
        !_hasInviteCopy(listId) &&
        !_hasLiveInvite(listId) &&
        !_hasSharedQr(listId) &&
        _peerWaitSince(listId) == null &&
        await _neverShared(listId)) {
      return;
    }
    check();
    final auth = await _credentials();
    check();
    if (auth?.listId == listId) await transport.deleteList(auth!);
  }

  Future<FamilyRemoteExit> _stopSyncing({required bool beforeRemoval}) async {
    final transport = _transport;
    if (transport == null) return FamilyRemoteExit.pending;
    final patience = _timing.removalFlush;
    final elapsed = Stopwatch()..start();
    Duration remaining() => patience - elapsed.elapsed;
    String? removalSyncId;
    if (beforeRemoval) {
      // Share the deadline between a round already running and the explicit
      // attempt. Timing out exits this method before any remote departure.
      await retryReplacementDepartures().timeout(remaining());
      if ((await ref
              .read(generationStoreProvider)
              .pendingReplacementDepartures())
          .isNotEmpty) {
        return FamilyRemoteExit.pending;
      }
      await _running?.timeout(remaining());
      if (!ref.mounted) return FamilyRemoteExit.pending;
      await familySnapshot(ref).timeout(remaining());
      if (_family.hasPendingGiftDeleteWork) {
        await _family
            .flushPendingDeletes(expiredOnly: true)
            .timeout(remaining());
      }
      if (_family.hasPendingGiftDeleteWork) return FamilyRemoteExit.pending;
      _family.pauseEditsForRemoval(true);
      await _family.settleWrites().timeout(remaining());
      if (_family.hasPendingGiftDeleteWork) return FamilyRemoteExit.pending;
      final store = ref.read(familyStoreProvider);
      final old = await store.readSyncV2();
      final removal = await ref.read(familyRemovalJournalProvider)?.call();
      removalSyncId = removal?.syncId;
      if (old != null) await store.preserveGenerationForRemoval(old.syncId);
      final saved = old == null
          ? null
          : V2SyncState.fromJson(await store.readSyncV2State());
      await _loadSyncRevision(
        store,
        shared: saved == null
            ? (await familySnapshot(ref)).paired
            : saved.created || saved.createSent,
        identity: old,
      );
      final coverage = old == null
          ? null
          : await store.removalCoverage(old.syncId);
      if (removalSyncId != null &&
          removalSyncId != old?.syncId &&
          coverage == null &&
          saved?.created != true &&
          saved?.createSent != true) {
        return FamilyRemoteExit.pending;
      }
      if (old != null && await store.departureConfirmed(old.syncId)) {
        if (coverage == null ||
            await store.hasUnpublishedProtectedGifts() ||
            coverage != await store.removalContentDigest()) {
          return FamilyRemoteExit.pending;
        }
        _departurePaused = true;
        return FamilyRemoteExit.confirmed;
      }
      final listId = _listId;
      final restoreSync =
          listId != null &&
          !_isEnabled(listId) &&
          saved != null &&
          !await store.isTransferred() &&
          (saved.created || saved.createSent);
      if (restoreSync ||
          _debounce != null ||
          _uploadDue ||
          _retry != null ||
          hasUnsentChanges ||
          _durablePending ||
          await store.hasUnpublishedProtectedGifts()) {
        if (restoreSync) {
          // A removal can check an offline copy without changing the saved
          // sync preference, including if the process is interrupted.
          _removalSyncCheck = listId;
          state = SyncStatus(SyncPhase.idle, lastSyncAt: state.lastSyncAt);
        }
        try {
          await syncNow().timeout(remaining());
          if (restoreSync &&
              (!ref.mounted ||
                  state.phase != SyncPhase.synced ||
                  hasUnsentChanges)) {
            return FamilyRemoteExit.pending;
          }
        } finally {
          if (restoreSync) {
            _removalSyncCheck = null;
            if (ref.mounted) {
              _again = false;
              _resetSession();
              if (state.phase != SyncPhase.removed) {
                state = SyncStatus(
                  SyncPhase.disabled,
                  lastSyncAt: state.lastSyncAt,
                );
              }
            }
          }
        }
      }
      if (!ref.mounted ||
          hasUnsentChanges ||
          _durablePending ||
          await store.hasUnpublishedProtectedGifts()) {
        return FamilyRemoteExit.pending;
      }
    } else {
      await _running;
    }
    if (!ref.mounted) return FamilyRemoteExit.pending;
    final listId = _listId;
    if (listId == null) return FamilyRemoteExit.pending;
    final store = ref.read(familyStoreProvider);
    // A transferred installation is read-only. Its replacement owns the
    // online list, and a confirmed local erase can proceed directly.
    final transferred = await store.isTransferred();
    if (!ref.mounted) return FamilyRemoteExit.pending;
    if (transferred) {
      _stopTransferred();
      return FamilyRemoteExit.none;
    }
    var local = await AppSyncV2Local.load(ref);
    if (!ref.mounted) return FamilyRemoteExit.pending;
    if (local == null) {
      // «Nothing to leave» lets a group be erased: not with a key store that
      // does not answer.
      try {
        await store.confirmMissingV2();
      } on FamilyStoreUnavailable {
        return FamilyRemoteExit.pending;
      }
      if (!ref.mounted) return FamilyRemoteExit.pending;
      local = await AppSyncV2Local.load(ref);
      if (!ref.mounted) return FamilyRemoteExit.pending;
    }
    final v2 = local;
    final v2Transport = ref.read(syncV2TransportProvider);
    if (beforeRemoval && hasUnsentChanges) {
      await syncNow().timeout(remaining());
      if (!ref.mounted || hasUnsentChanges) return FamilyRemoteExit.pending;
    }
    if (v2 != null && v2Transport != null) {
      final wasOn = _isEnabled(listId);
      final before = state;
      final wasWatching = _watch != null || _watchRetry != null;
      final wasRetrying = _retry != null;
      final wasDebouncing = _debounce != null;
      final familyBefore = ref.read(familyControllerProvider).value;
      _departurePaused = true;
      Future<void> resume() async {
        _departurePaused = false;
        if (!wasOn || !ref.mounted) return;
        await _writeEnabled(listId, true);
        if (!ref.mounted) return;
        state = before;
        // Reconcile a possible self-departure over HTTP before reopening the
        // socket, whose revocation event cannot identify who requested it.
        final familyNow = ref.read(familyControllerProvider).value;
        if (wasDebouncing ||
            !identical(familyBefore?.doc, familyNow?.doc) ||
            familyBefore?.protectionRevision != familyNow?.protectionRevision) {
          _scheduleUpload();
        } else if (wasWatching || wasRetrying) {
          _scheduleRetry(_timing.backoffFor(1));
        }
      }

      var refused = false;
      try {
        if (beforeRemoval) {
          await _running?.timeout(remaining());
        } else {
          await _running;
        }
        if (!ref.mounted) return FamilyRemoteExit.pending;
        _resetSession();
        await _withLoadedFamilyLock(() async {
          await store.confirmGenerationReadable();
          if (!await store.departurePending(v2.identity.syncId) &&
              !await store.departureConfirmed(v2.identity.syncId)) {
            await store.savePendingAutomaticRetirement(
              syncId: v2.identity.syncId,
            );
          }
          // Who this phone belongs to is read again when it has already left:
          // find out now if that cannot be done. A damaged register does not
          // hold anybody in the group.
          try {
            await family_devices.localView(v2);
          } on FamilyStoreUnavailable {
            rethrow;
          } on Object {
            // The new generation starts without a person, as nothing was seen.
          }
        });
        await _stopV2(v2, v2Transport, beforeRemoval: beforeRemoval);
      } on Object catch (error, stack) {
        if (error is V2ForbiddenException &&
            error.code == 'credential_replaced') {
          // The rejected credential proves that this generation was claimed.
          // Persist that fact only if it is still the active generation.
          final rejectedSyncId = v2.identity.syncId;
          final rejectedCredential = v2.keys.serviceCredential;
          var moved = false;
          await ref.read(v2FamilyLockProvider).run(() async {
            final generations = ref.read(generationStoreProvider);
            final activeSyncId = await generations.activeSyncId();
            if (activeSyncId != null && activeSyncId != rejectedSyncId) return;
            final activeIdentity = await store.readSyncV2();
            final activeKeys = await ref.read(deviceKeysStoreProvider).read();
            if (activeIdentity?.syncId != rejectedSyncId ||
                activeKeys == null ||
                !constantTimeEquals(
                  activeKeys.serviceCredential,
                  rejectedCredential,
                )) {
              return;
            }
            // Keep the rejected generation's local copy intact.
            await store.markTransferred();
            moved = true;
            if (!ref.mounted) return;
            _stopTransferred();
          });
          _departurePaused = false;
          return moved && !beforeRemoval
              ? FamilyRemoteExit.none
              : FamilyRemoteExit.pending;
        }
        final failure = switch (error) {
          V2ForbiddenException(code: 'revoked') ||
          SyncTransportException(failure: SyncFailure.unauthorized) => null,
          V2ForbiddenException(:final code) ||
          V2RenewalConflictException(
            :final code,
          ) => SyncTransportException(SyncFailure.server, code),
          V2ListGoneException() => const SyncTransportException(
            SyncFailure.protocol,
            'list gone during departure',
          ),
          V2RollbackException() => const SyncTransportException(
            SyncFailure.protocol,
            'list rolled back during departure',
          ),
          _ => error,
        };
        if (failure != null) {
          await resume();
          Error.throwWithStackTrace(failure, stack);
        }
        final revocation =
            error is V2ForbiddenException && error.selfDeparture == true
            ? error
            : await _credentialRevocation(v2);
        refused = !await _confirmOwnDeparture(v2, revocation);
        if (beforeRemoval && refused) {
          await resume();
          return FamilyRemoteExit.pending;
        }
        if (refused && (revocation != null || error is V2ForbiddenException)) {
          await _withLoadedFamilyLock(() => _markRemoved(v2));
        }
      }
      if (!ref.mounted) return FamilyRemoteExit.pending;
      if (beforeRemoval) {
        try {
          if ((await store.readSyncV2())?.syncId != v2.identity.syncId ||
              !await v2.keysStillCurrent()) {
            await resume();
            return FamilyRemoteExit.pending;
          }
          final coverage = await store.removalCoverage(v2.identity.syncId);
          final changedGeneration =
              removalSyncId != null && removalSyncId != v2.identity.syncId;
          if (coverage == null
              ? changedGeneration || (await v2.readState()).created
              : coverage != await store.removalContentDigest()) {
            await resume();
            return FamilyRemoteExit.pending;
          }
          return FamilyRemoteExit.confirmed;
        } on Object {
          await resume();
          rethrow;
        }
      }
      if (!ref.mounted) return FamilyRemoteExit.confirmed;
      _v2Auth = null;
      // Bajo el cerrojo v2, como la migración y la instalación del invitado:
      // una vuelta que llegue a la vez (y que, al ver la lista borrada,
      // estrenaría otra) espera a que esta generación quede entera. Quien
      // llama aquí (Compartir, «Borrar todo») no tiene el cerrojo.
      try {
        await ref.read(v2FamilyLockProvider).run(() async {
          if (!ref.mounted) return;
          // This generation has left. The retired service has no v1 data.
          await _forgetLegacyV1(store);
          await store.saveV1ProofKey(null);
          if (!ref.mounted) return;
          final keepsPerson = await _keepsPerson(refused: refused);
          await _writeEnabled(listId, false);
          await startNewGenerationV2(
            ref,
            continueFamily: keepsPerson,
            keepLegacySecrets: keepsPerson,
          );
        });
      } on Object {
        // Out on the server, not finished here: the next round, or another
        // try, goes on from the mark.
        await resume();
        rethrow;
      }
      _departurePaused = false;
      if (ref.mounted) {
        state = SyncStatus(SyncPhase.disabled, lastSyncAt: before.lastSyncAt);
        ref.invalidate(localRegistryReadProvider);
        ref.invalidate(recoveryDepartureNoticeProvider);
      }
      return FamilyRemoteExit.confirmed;
    }
    // A v2 family whose identity cannot be read is not a v1 one: it may still
    // be on the server, so nothing is confirmed.
    final doc = (await familySnapshot(ref)).doc;
    if (!ref.mounted || _listId != listId) return FamilyRemoteExit.pending;
    if (syncProtocolOf(doc) == kSyncProtocolV2) return FamilyRemoteExit.pending;
    // La ausencia de un sondeo no prueba que el QR nunca se enseñara:
    // versiones anteriores borraban su fecha al caducar.
    final neverShared = !_wasPaired && await _neverShared(listId);
    if (!ref.mounted || _listId != listId) return FamilyRemoteExit.pending;
    if (neverShared &&
        !_wasPaired &&
        !_inviting &&
        !_hasInviteCopy(listId) &&
        !_hasLiveInvite(listId) &&
        !_hasSharedQr(listId) &&
        _peerWaitSince(listId) == null) {
      await setEnabled(false);
      await store.saveV1ProofKey(null);
      return FamilyRemoteExit.none;
    }
    // Primero se apaga, antes de pedir las credenciales: al borrar la lista
    // el servidor cierra el WebSocket con 4404 y, con la sincronización
    // encendida, se volvería a subir; y un ciclo que arranque desde aquí ya
    // la ve apagada y no sube nada después del `DELETE`.
    final before = state;
    // «Borrar todo» también pasa por aquí con la sincronización ya apagada:
    // si falla, se queda apagada como estaba.
    final wasEnabled = _isEnabled(listId);
    await _writeEnabled(listId, false);
    if (!ref.mounted) return FamilyRemoteExit.pending;
    final SyncCredentials? auth;
    try {
      auth = await _credentials();
    } on Object {
      if (wasEnabled && ref.mounted) {
        await _writeEnabled(listId, true);
      }
      rethrow;
    }
    if (!ref.mounted) return FamilyRemoteExit.pending;
    if (auth == null || _listId != listId) {
      if (wasEnabled) {
        await _writeEnabled(listId, true);
      }
      return FamilyRemoteExit.pending;
    }
    _resetSession();
    state = SyncStatus(SyncPhase.disabled, lastSyncAt: before.lastSyncAt);
    try {
      await transport.deleteList(auth);
    } on SyncTransportException {
      if (wasEnabled && ref.mounted) {
        await setEnabled(true);
      }
      rethrow;
    }
    await store.saveV1ProofKey(null);
    return FamilyRemoteExit.confirmed;
  }

  // ------------------------------------------- a la espera del segundo móvil

  void _rememberLocalList(String listId) {
    final secrets = ref.read(familyRootSecretStoreProvider);
    _rememberingLocalList = _rememberingLocalList.then((_) async {
      try {
        await secrets.write(_neverSharedKey, listId);
      } on Object {
        // Sin la marca, «Borrar todo» confirma el borrado con el servidor.
      }
    });
  }

  Future<bool> _neverShared(String listId) async {
    final secrets = ref.read(familyRootSecretStoreProvider);
    await _rememberingLocalList;
    try {
      return await secrets.read(_neverSharedKey) == listId;
    } on Object {
      return false;
    }
  }

  Future<void> _forgetLocalList(String listId) async {
    final secrets = ref.read(familyRootSecretStoreProvider);
    await _rememberingLocalList;
    if (await secrets.read(_neverSharedKey) == listId) {
      await secrets.delete(_neverSharedKey);
    }
  }

  bool _hasSharedQr(String listId) =>
      ref
          .read(familyPreferencesProvider)
          .getStringList(_sharedQrKey)
          ?.contains(listId) ??
      false;

  Future<void> _markQrShared(String listId) async {
    final prefs = ref.read(familyPreferencesProvider);
    final previousWrite = _writingSharedQr;
    final write = Completer<void>();
    _writingSharedQr = write.future;
    await previousWrite;
    try {
      final previous = prefs.getStringList(_sharedQrKey);
      final lists = {...?previous, listId};
      try {
        if (!await prefs.setStringList(_sharedQrKey, lists.toList())) {
          throw StateError('no se pudo guardar la señal del QR');
        }
      } on Object {
        // SharedPreferences cambia la caché antes de escribir en disco.
        try {
          if (previous == null) {
            await prefs.remove(_sharedQrKey);
          } else {
            await prefs.setStringList(_sharedQrKey, previous);
          }
        } on Object {
          // La caché ya se restauró. Se propaga el fallo de escritura original.
        }
        rethrow;
      }
    } finally {
      write.complete();
    }
  }

  /// Desde cuándo espera [listId] a que entre el móvil que leyó su QR.
  DateTime? _peerWaitSince(String listId) {
    final entries = ref
        .read(familyPreferencesProvider)
        .getStringList(_peerWaitKey);
    for (final entry in entries ?? const <String>[]) {
      final cut = entry.indexOf(':');
      if (cut > 0 && entry.substring(cut + 1) == listId) {
        final ms = int.tryParse(entry.substring(0, cut));
        return ms == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
      }
    }
    return null;
  }

  /// Si [listId] sigue esperando al móvil que leyó su QR.
  bool _awaitsPeer(String listId) {
    final since = _peerWaitSince(listId);
    return since != null && clock.now().difference(since) < _timing.peerWait;
  }

  /// Apunta que [listId] espera desde [since], o lo borra con `null`.
  Future<void> _writePeerWait(String listId, DateTime? since) async {
    // Una versión anterior solo guardaba la fecha del sondeo.
    if (since == null && _peerWaitSince(listId) != null) {
      await _markQrShared(listId);
      if (!ref.mounted) return;
    }
    final prefs = ref.read(familyPreferencesProvider);
    final entries = [
      for (final entry in prefs.getStringList(_peerWaitKey) ?? const <String>[])
        if (!entry.endsWith(':$listId')) entry,
      if (since != null) '${since.millisecondsSinceEpoch}:$listId',
    ];
    if (entries.isEmpty) {
      await prefs.remove(_peerWaitKey);
    } else {
      await prefs.setStringList(_peerWaitKey, entries);
    }
  }

  /// Este móvil acaba de enseñar su QR de emparejar.
  ///
  /// El QR no avisa de que lo han leído. Desde ahora, y durante
  /// [SyncTiming.peerWait], este móvil mira (solo `GET`) si el otro ya ha
  /// subido su primera copia: al verla queda emparejado y empieza a
  /// sincronizar. Mientras tanto sigue sin subir nada y sin WebSocket. No hace
  /// nada sin servidor, sin familia o si ya hay otro móvil emparejado.
  Future<void> expectPeer() async {
    if (_transport == null) return;
    final identity = (await familySnapshot(ref)).identity;
    if (identity == null || !ref.mounted) return;
    await _markQrShared(identity.listId);
    if (!ref.mounted) return;
    try {
      await _forgetLocalList(identity.listId);
    } on Object {
      // La marca persistente del QR basta para descartar el atajo local.
    }
    if (identity.paired || !ref.mounted) return;
    try {
      await _writePeerWait(identity.listId, clock.now());
    } on Object {
      // La señal del QR ya se guardó. El sondeo es de mejor esfuerzo.
      return;
    }
    if (ref.mounted) {
      unawaited(syncNow());
    }
  }

  /// Programa la siguiente consulta del sondeo, solo con la app delante y
  /// dentro de [SyncTiming.peerPollFor]. [atLeast] alarga la espera (el
  /// `Retry-After` de un `429`).
  void _schedulePeerPoll(String listId, {Duration? atLeast}) {
    _peerPoll?.cancel();
    _peerPoll = null;
    final since = _peerWaitSince(listId);
    if (!_foreground ||
        since == null ||
        clock.now().difference(since) >= _timing.peerPollFor) {
      return;
    }
    final every = _timing.peerPoll;
    final delay = atLeast != null && atLeast > every ? atLeast : every;
    _peerPoll = Timer(delay, () {
      _peerPoll = null;
      unawaited(syncNow());
    });
  }

  /// Si [listId] tiene puesta la marca de «subida solo para invitar».
  bool _hasInviteCopy(String listId) =>
      ref
          .read(familyPreferencesProvider)
          .getStringList(_inviteCopyKey)
          ?.contains(listId) ??
      false;

  /// Pone o quita la marca de «subida solo para invitar» de [listId].
  Future<void> _writeInviteCopy(String listId, bool pending) async {
    final prefs = ref.read(familyPreferencesProvider);
    final lists = {...?prefs.getStringList(_inviteCopyKey)};
    if (!(pending ? lists.add(listId) : lists.remove(listId))) {
      return;
    }
    if (lists.isEmpty) {
      await prefs.remove(_inviteCopyKey);
    } else {
      await prefs.setStringList(_inviteCopyKey, lists.toList()..sort());
    }
  }

  /// Si [listId] tiene una invitación viva (guardada y sin caducar).
  bool _hasLiveInvite(String listId) {
    final raw = ref.read(familyPreferencesProvider).getString(kActiveInviteKey);
    if (raw == null) {
      return false;
    }
    try {
      final json = jsonDecode(raw);
      return json is Map &&
          json['l'] == listId &&
          json['e'] is int &&
          clock.now().millisecondsSinceEpoch < (json['e'] as int);
    } on FormatException {
      return false;
    }
  }

  /// Quien invita avisa de que ha terminado de crear la invitación (guardada
  /// o fallida): hasta entonces no se da por sobrante la copia recién subida.
  void inviteSettled() => _inviting = false;

  /// Al arrancar y al volver a primer plano: si quedó en el servidor la copia
  /// de una invitación que ya no vive (caducó con la app cerrada, no se pudo
  /// borrar en su momento o falló al crearla), se borra ahora.
  void _sweepInviteCopy() {
    if (_claimingRecovery) return;
    final listId = _listId;
    if (listId != null &&
        !_v2Pairing &&
        ref.read(familyPreferencesProvider).getString(_v2InviteCopyKey) !=
            null) {
      unawaited(dropV2InviteCopy(onlyMarked: true));
    }
    if (listId == null ||
        _transport == null ||
        isV2 ||
        _inviting ||
        !_hasInviteCopy(listId) ||
        _hasLiveInvite(listId)) {
      return;
    }
    unawaited(dropInviteCopy());
  }

  /// Borra del servidor la copia cifrada que subió una invitación que acabó
  /// (caducada, rechazada, cancelada o fallida) sin emparejar a nadie: con un
  /// solo móvil no debe quedar nada allí. No hace nada si ya hay otro móvil
  /// emparejado, que es quien necesita esa copia.
  ///
  /// Antes de borrar mira (`GET` condicional) si lo que hay en el servidor
  /// sigue siendo lo que subió este móvil: si otro móvil ya ha escrito ahí, la
  /// lista es suya también y no se borra (revisión de seguridad, N7). Entre
  /// esa consulta y el borrado queda una ventana mínima que solo cierra el
  /// servidor con un `DELETE` condicional (fase 2b).
  ///
  /// No lanza: si el servidor no responde, la marca de pendiente se queda y
  /// se reintenta al arrancar o al volver a primer plano. Dos llamadas a la
  /// vez comparten un solo borrado.
  Future<void> dropInviteCopy() => _droppingCopy ??= _dropInviteCopy()
      .whenComplete(() => _droppingCopy = null);

  Future<void>? _droppingCopy;

  Future<void> _dropInviteCopy() async {
    final transport = _transport;
    if (transport == null) {
      return;
    }
    try {
      await _running;
      final session = _session;
      final identity = (await familySnapshot(ref)).identity;
      if (identity == null || !_sessionIsCurrent(session)) {
        return;
      }
      final listId = identity.listId;
      if (identity.paired) {
        await _writeInviteCopy(listId, false);
        return;
      }
      final auth = await _credentials();
      final key = _family.familyKey;
      if (auth == null || key == null) {
        return;
      }
      // Pendiente hasta que se confirme: si esto se corta, se reintenta.
      _checkSession(session);
      await _writeInviteCopy(listId, true);
      _checkSession(session);
      final got = await transport.getList(auth, ifNoneMatch: _version);
      _checkSession(session);
      switch (got) {
        case SyncGetNotFound():
          break;
        case SyncGetNotModified():
          await transport.deleteList(auth);
        case SyncGetOk():
          await _mergeEnvelope(got.envelope, key, listId, session);
          _version = got.version;
          if ((await familySnapshot(ref)).identity?.paired ?? false) {
            // Otro móvil ya usa esta lista: se queda, y se sincroniza.
            await _writeInviteCopy(listId, false);
            return;
          }
          _checkSession(session);
          await transport.deleteList(auth);
      }
      _checkSession(session);
      await _writeInviteCopy(listId, false);
    } on Object {
      return;
    }
    _version = null;
    _synced = null;
    _hasUploaded = false;
    if (ref.mounted && state.phase == SyncPhase.synced && !_wasPaired) {
      // Ya no hay nada en el servidor: vuelve a ser un solo móvil.
      state = SyncStatus(
        SyncPhase.waitingForPeer,
        lastSyncAt: state.lastSyncAt,
      );
    }
  }

  /// v2: un emparejamiento que ofrecía este móvil acabó sin nadie nuevo
  /// (cancelado, «No coinciden», caducado o fallido al aprobar). Si este
  /// móvil sigue solo en su registro, la lista que subió para invitar sobra
  /// en el servidor: se borra (`DELETE` condicional) y, como su `syncId` ya
  /// no vuelve, se estrena aquí una generación nueva sin subir nada
  /// (revisión de la fase 2b, hallazgo 14). Con otro móvil en el registro,
  /// o en el servidor, no se toca.
  ///
  /// No lanza: si falla (sin red), la marca se queda y se reintenta al
  /// arrancar y al volver a primer plano. [onlyMarked]: solo si la marca
  /// sigue puesta para la generación actual (el reintento).
  Future<void> dropV2InviteCopy({bool onlyMarked = false}) =>
      _droppingV2Copy ??= _dropV2InviteCopy(onlyMarked: onlyMarked)
          .whenComplete(() => _droppingV2Copy = null);

  Future<void>? _droppingV2Copy;

  /// The first upload of the round, that does not hold the family.
  Future<void>? _creating;

  /// Until the first upload that is on its way ends, however it does. Whoever
  /// is going to delete the list waits for it, because it could reach the
  /// server afterwards, and so does whoever is going to create it, to do it
  /// only once. Never with the family lock taken.
  Future<void> firstUploadSettled() async =>
      await _creating?.then<void>((_) {}, onError: (_, _) {});

  /// Persist before uploading: a killed invitation can be cleaned on next launch,
  /// including after the server has already expired its temporary copy.
  Future<void> markV2InviteCopy(String syncId) =>
      ref.read(familyPreferencesProvider).setString(_v2InviteCopyKey, syncId);

  Future<void> _dropV2InviteCopy({required bool onlyMarked}) async {
    final transport = ref.read(syncV2TransportProvider);
    if (transport == null) return;
    final prefs = ref.read(familyPreferencesProvider);
    var generationChanged = false;
    await firstUploadSettled();
    if (!ref.mounted) return;
    try {
      await _withLoadedFamilyLock(() async {
        // Otro emparejamiento ya ha empezado: la lista le hace falta.
        if (_v2Pairing || !ref.mounted) return;
        final local = await AppSyncV2Local.load(ref);
        final marked = prefs.getString(_v2InviteCopyKey);
        if (local == null ||
            (onlyMarked && marked != local.identity.syncId) ||
            await local.commonKeyMode() == CommonKeyMode.epoch) {
          await prefs.remove(_v2InviteCopyKey);
          return;
        }
        final me = local.identity.deviceId;
        final view = await (await local.registry()).viewFor(
          rules: identityRulesForCommonFormat(await local.commonFormatFloor()),
          me: me,
          mySigningKey: local.keys.publicKeys.signing,
          livePeople: const {},
        );
        final pending = await local.readState();
        if (view.paired ||
            await ref.read(familyStoreProvider).remoteSyncEnabled() ||
            await ref.read(familyStoreProvider).recoveryActivationPending() ||
            view.pending.isNotEmpty ||
            pending.pendingRevocations.isNotEmpty ||
            pending.revocationOperations.isNotEmpty) {
          await prefs.remove(_v2InviteCopyKey);
          return;
        }
        // Si ya estaba apuntada, un intento anterior pudo borrarla y cortarse
        // antes de estrenar generación: su `syncId` ya no vale.
        final retrying = marked == local.identity.syncId;
        // Apuntada antes de hablar con el servidor: si se corta, se reintenta.
        await prefs.setString(_v2InviteCopyKey, local.identity.syncId);
        final auth = V2Auth(
          syncId: local.identity.syncId,
          deviceId: me,
          credential: local.keys.serviceCredential,
        );
        var gone = false;
        for (var attempt = 0; attempt < 3 && !gone; attempt++) {
          final got = await transport.getList(auth);
          if (got is V2GetNotFound) {
            // Nunca llegó a subir: no hay nada que borrar ni generación que
            // estrenar.
            if (!retrying) {
              await prefs.remove(_v2InviteCopyKey);
              return;
            }
            gone = true;
          } else if (got is V2GetOk) {
            if (got.snapshot.devices.any(
              (d) => d.deviceId != me && !d.revoked,
            )) {
              // Otro móvil ya tiene credencial aquí: la lista es suya también.
              await prefs.remove(_v2InviteCopyKey);
              return;
            }
            final deleted = await transport.deleteList(
              auth,
              version: got.snapshot.version,
            );
            gone = deleted is! V2WriteStale;
          } else {
            return;
          }
        }
        if (!gone) return;
        _closeWatch();
        _v2Auth = null;
        await startNewGenerationV2(ref, continueFamily: true);
        generationChanged = true;
        await prefs.remove(_v2InviteCopyKey);
      });
    } on Object {
      return;
    }
    // Clearing an obsolete invitation marker leaves the registry unchanged.
    // Invalidating it can cancel an in-flight review read during startup.
    if (generationChanged && ref.mounted) {
      ref.invalidate(localRegistryReadProvider);
    }
  }

  // ---------------------------------------------------------- credenciales

  /// Las credenciales de la lista de este móvil, o `null` si no hay familia.
  Future<SyncCredentials?> credentials() => _credentials();

  Future<SyncCredentials?> _credentials() async {
    final fam = await familySnapshot(ref);
    final identity = fam.identity;
    final key = _family.familyKey;
    if (identity == null || key == null) {
      return null;
    }
    final cached = _auth;
    if (cached != null && cached.listId == identity.listId && _key == key) {
      return cached;
    }
    final auth = SyncCredentials(
      listId: identity.listId,
      syncId: await SyncKeys.syncId(key),
      authKey: await SyncKeys.authKey(key),
    );
    _auth = auth;
    _key = key;
    return auth;
  }

  /// Las credenciales de la lista, una vez que la lista ya está en el servidor
  /// y al día (para crear invitaciones). Lanza [SyncNotReadyException] si la
  /// sincronización está apagada, sin servidor o sin red.
  ///
  /// Invitar es justo para conectar el segundo móvil: aunque todavía no haya
  /// ninguno emparejado, aquí la lista sube (el servidor la necesita para
  /// crear la invitación). Lo que se edite después espera a que alguien entre.
  Future<SyncCredentials> readyCredentials() async {
    if (_transport == null || _listId == null || !state.active) {
      throw SyncNotReadyException(state);
    }
    // Desde aquí y hasta `inviteSettled` hay una invitación a medio crear.
    _inviting = true;
    final identity = (await familySnapshot(ref)).identity;
    if (identity != null && !identity.paired) {
      // Si después nadie entra, esta copia sobra: queda apuntada antes de
      // subirla, para que no se pierda de vista aunque la app se cierre.
      await _writeInviteCopy(identity.listId, true);
    }
    _inviteUpload = true;
    try {
      await syncNow();
    } finally {
      _inviteUpload = false;
    }
    final auth = await _credentials();
    if (auth == null || state.phase != SyncPhase.synced) {
      throw SyncNotReadyException(state);
    }
    return auth;
  }

  // ----------------------------------------------------------- disparadores

  void _onFamily(
    AsyncValue<FamilyState>? previous,
    AsyncValue<FamilyState> next,
  ) {
    final fam = next.value;
    if (fam == null) {
      return;
    }
    unawaited(ref.read(recoveryApplicationProvider.notifier).refresh());
    final listId = fam.identity?.listId;
    final key = _family.familyKey;
    final changedFamily =
        listId != _listId ||
        (listId != null && key != null && _key != null && _key != key);
    final paired = fam.identity?.paired ?? false;
    final becamePaired = paired && !_wasPaired;
    _wasPaired = paired;
    if (changedFamily) {
      _listId = listId;
      _confirmedChanges = _documentChanges;
      _durablePending = false;
      _resetSession();
      if (listId == null) {
        state = const SyncStatus(SyncPhase.noFamily);
        return;
      }
      // La carga inicial llega desde AsyncLoading. Las altas locales de v1
      // publican otra lista desde AsyncData y los invitados llegan emparejados.
      if (previous is AsyncData<FamilyState> &&
          previous.value.listId != listId &&
          !paired &&
          syncProtocolOf(fam.doc) == 1) {
        _rememberLocalList(listId);
      }
      if (!_isEnabled(listId)) {
        state = const SyncStatus(SyncPhase.disabled);
        unawaited(retryReplacementDepartures());
        unawaited(_resumeDisabledGeneration(listId));
        return;
      }
      state = const SyncStatus(SyncPhase.idle);
      unawaited(
        _startSync(
          trigger: previous?.value == null
              ? _SyncTrigger.startup
              : _SyncTrigger.requested,
        ),
      );
      _sweepInviteCopy();
      return;
    }
    if (listId == null ||
        state.phase == SyncPhase.disabled ||
        _claimingRecovery) {
      return;
    }
    if (becamePaired) {
      // Ya hay segundo móvil (leyó el QR, entró con la invitación o llegó un
      // fichero suyo): la sincronización empieza ya, sin el retardo.
      unawaited(syncNow());
      return;
    }
    final before = previous?.value?.doc;
    final beyondDocument =
        before == null ||
        previous?.value?.protectionRevision != fam.protectionRevision;
    if (beyondDocument || !identical(before, fam.doc)) {
      _scheduleUpload(beyondDocument: beyondDocument);
    }
  }

  void _scheduleUpload({bool beyondDocument = true}) {
    _documentChanges++;
    if (hasUnsentChanges) {
      ref.read(unsentChangesProvider.notifier).set(true);
    }
    _uploadBeyondDocument |= beyondDocument;
    final timing = _timing;
    final first = timing.firstDebounce;
    final alone =
        first != null &&
        _debounce == null &&
        !_uploadDue &&
        _running == null &&
        (!_sinceFirstDebounce.isRunning ||
            _sinceFirstDebounce.elapsed >= timing.firstDebounceEvery);
    if (alone) {
      _sinceFirstDebounce
        ..reset()
        ..start();
    }
    _debounce?.cancel();
    final evidenceChanged =
        ref.read(surpriseMigrationStatusProvider) ==
            SurpriseMigrationStatus.waitingForEvidence &&
        (beyondDocument || _running == null);
    final delay = evidenceChanged
        ? Duration.zero
        : (alone ? first : timing.debounce);
    _debounce = Timer(delay, () {
      _debounce = null;
      if (_running != null && !_uploadBeyondDocument) {
        _uploadDue = true;
      } else {
        unawaited(syncNow());
      }
    });
  }

  /// The round confirmed the local document as it is now, so the upload that
  /// its own merge or an edit made meanwhile had scheduled has nothing to send.
  void _dropCoveredUpload() {
    if (_uploadBeyondDocument) return;
    _debounce?.cancel();
    _debounce = null;
    _uploadDue = false;
  }

  void _resetSession() {
    _session = Object();
    _retryOnReconnect = false;
    _debounce?.cancel();
    _debounce = null;
    _uploadBeyondDocument = false;
    _uploadDue = false;
    _retry?.cancel();
    _retry = null;
    _writeRetry?.cancel();
    _writeRetry = null;
    _peerPoll?.cancel();
    _peerPoll = null;
    _migrationPoll?.cancel();
    _migrationPoll = null;
    _copyRetry?.cancel();
    _copyRetry = null;
    _copyRetries = 0;
    _migrationConservation = null;
    _versionDuringSync = null;
    _closeWatch();
    _version = null;
    _synced = null;
    _hasUploaded = false;
    _auth = null;
    _key = _family.familyKey;
    _failures = 0;
  }

  void _onConnectivity(bool available) {
    final previous = _networkAvailable;
    _networkAvailable = available;
    if (available && previous != available) {
      unawaited(retryReplacementDepartures());
    }
    if (previous == available || !state.active || _claimingRecovery) return;
    if (!available) {
      _retry?.cancel();
      _retry = null;
      _writeRetry?.cancel();
      _writeRetry = null;
      _migrationPoll?.cancel();
      _migrationPoll = null;
      _closeWatch();
      if (state.phase == SyncPhase.synced ||
          (state.phase == SyncPhase.idle && state.lastSyncAt != null)) {
        state = state.copyWith(phase: SyncPhase.offline);
      }
      return;
    }
    if (_foreground &&
        (previous == false || state.phase == SyncPhase.offline)) {
      _retryOnReconnect = _running != null;
      _catchUp = false;
      unawaited(syncNow());
    }
  }

  void _onForeground() {
    if (_leaving) return;
    _foreground = true;
    ref.read(syncRequestLimitsProvider).resume();
    if (_retryAfter case final wait?) {
      final wallDeadline = _elapsed + wait.wallUntil.difference(clock.now());
      if (wallDeadline < wait.until) {
        _retryAfter = (
          listId: wait.listId,
          syncId: wait.syncId,
          until: wallDeadline,
          wallUntil: wait.wallUntil,
        );
      }
    }
    unawaited(retryReplacementDepartures());
    // Somebody is looking: do not make them wait for the longest backoff.
    _watchFailures = 0;
    _watchDropped = false;
    _legacyChecked = false;
    _copyRetries = 0;
    if (state.active) {
      _retryOnReconnect = _running != null;
      _catchUp = false;
      unawaited(syncNow());
    } else if (state.phase == SyncPhase.disabled && _listId != null) {
      unawaited(_resumeDisabledGeneration(_listId!));
    }
    _sweepInviteCopy();
  }

  void _onBackground() {
    _foreground = false;
    _interruptWatchPoll?.call();
    _peerPoll?.cancel();
    _peerPoll = null;
    _migrationPoll?.cancel();
    _migrationPoll = null;
    _closeWatch();
    _retry?.cancel();
    _retry = null;
    _writeRetry?.cancel();
    _writeRetry = null;
    if (state.phase == SyncPhase.synced) {
      state = state.copyWith(phase: SyncPhase.idle);
    }
    if (!_wasPaired) {
      // Sin segundo móvil no hay nada que enviar: en segundo plano no queda
      // ni un reintento ni una consulta pendiente.
      _debounce?.cancel();
      _debounce = null;
      return;
    }
    // Lo pendiente sale ya: el sistema puede dormir la app en cualquier
    // momento.
    if (_debounce != null && state.active) {
      _debounce?.cancel();
      _debounce = null;
      unawaited(syncNow());
    }
  }

  // ------------------------------------------------------------------ ciclo

  /// Sincroniza ya y completa cuando acaba (sin lanzar errores: el resultado
  /// queda en el estado). Si hay un ciclo en marcha, pide otra vuelta y
  /// espera a que acabe.
  /// Privacy prompt state depends on the device and generation.
  Future<bool> needsSurpriseMigrationNotice() =>
      _withLoadedFamilyLock(() async {
        final local = await AppSyncV2Local.load(ref);
        if (local == null) return false;
        final view = await (await local.registry()).viewFor(
          rules: identityRulesForCommonFormat(await local.commonFormatFloor()),
          me: local.identity.deviceId,
          mySigningKey: local.keys.publicKeys.signing,
          livePeople: const {},
        );
        return view.selfApproved &&
            !view.revokedByOthers &&
            !SurpriseMigration.accepted(
              local,
              await local.readMigrationJournal(),
            );
      });

  /// Call after displaying the RG 4 privacy notice.
  Future<void> acceptSurpriseMigrationNotice() async {
    final local = await AppSyncV2Local.loadForNoticeAcceptance(ref);
    if (local == null) {
      // Con identidad v2 pero sin poder cargarla (p. ej. a mitad de un cambio
      // de generación), no consta la aceptación: la hoja enseña el error.
      if (await ref.read(familyStoreProvider).readSyncV2() != null) {
        throw StateError('Surprise notice acceptance could not be recorded');
      }
    } else {
      await SurpriseMigration.accept(local);
    }
    if (ref.mounted) {
      ref.invalidate(surpriseMigrationStatusProvider);
      unawaited(syncNow());
    }
  }

  Future<void> syncNow() => _startSync();

  /// Complete remote departure from retained copies of this group. Each
  /// engine uses the old generation's stores, independent of the active one.
  Future<void> retryReplacementDepartures() {
    if (!_foreground ||
        _leaving ||
        _claimingRecovery ||
        _networkAvailable == false ||
        _replacementDepartureRetry != null) {
      return Future.value();
    }
    return _replacementDeparture ??= _runReplacementDepartures().whenComplete(
      () => _replacementDeparture = null,
    );
  }

  Future<void> _runReplacementDepartures({
    void Function()? eraseCheck,
    Map<String, family_devices.EraseWebs>? archivedWebs,
  }) async {
    final transport = ref.read(syncV2TransportProvider);
    if (transport == null) return;
    final generations = ref.read(generationStoreProvider);
    final prefs = ref.read(familyPreferencesProvider);
    final requestLimits = ref.read(syncRequestLimitsProvider);
    var pending = false;
    Duration? retryAfter;
    void check() {
      if (eraseCheck != null) {
        eraseCheck();
      } else if (!ref.mounted ||
          !_foreground ||
          _leaving ||
          _claimingRecovery) {
        throw const FamilySessionClosedException();
      }
    }

    try {
      final departures = await generations.pendingReplacementDepartures();
      if (departures.isEmpty) return;
      for (final id in departures) {
        check();
        String? retryKey;
        try {
          final departure = await generations.openReplacementDeparture(id);
          if (departure == null) continue;
          final (context: source, :identity) = departure;
          retryKey =
              '${_rateLimitKeyPrefix}departure.${identity.syncId}.${identity.deviceId}';
          // A previous app build could have stopped under either archive
          // name. Honor and expire both, including the identity key.
          final retryKeys = {
            retryKey,
            '${_rateLimitKeyPrefix}departure.$id',
            '${_rateLimitKeyPrefix}departure.${identity.syncId}',
          };
          var remaining = Duration.zero;
          for (final key in retryKeys) {
            final wait = await requestLimits.familyWait(prefs, key);
            if (wait > remaining) remaining = wait;
          }
          check();
          if (remaining > Duration.zero) {
            pending = true;
            if (retryAfter == null || remaining > retryAfter) {
              retryAfter = remaining;
            }
            continue;
          }
          final saved = await source.family.load();
          final keys = await source.deviceKeys.read();
          if (saved == null ||
              keys == null ||
              identity.listId != saved.identity.listId ||
              identity.deviceId != saved.identity.node) {
            throw const FamilyStoreUnavailable();
          }
          var confirmed = true;
          if (!await source.family.isTransferred()) {
            final local = StoredSyncV2Local(
              store: source.family,
              deviceKeys: source.deviceKeys,
              identity: identity,
              keys: keys,
              familyKey: saved.key,
            );
            confirmed = await _departReplacement(
              requestLimits.forDeparture(
                transport,
                erasing: eraseCheck != null,
              ),
              local,
              check,
              eraseWebs: archivedWebs?.putIfAbsent(
                id,
                family_devices.EraseWebs.new,
              ),
            );
          } else {
            archivedWebs?[id]?.checked({});
          }
          check();
          await generations.completeReplacementDeparture(
            source,
            unconfirmed: !confirmed,
          );
          if (confirmed) archivedWebs?.remove(id);
        } on SyncTransportException catch (error) {
          pending = true;
          final received = error.retryAfter;
          final wait = received != null && received > kMaxStoredRetryAfter
              ? kMaxStoredRetryAfter
              : received;
          if (wait != null && (retryAfter == null || wait > retryAfter)) {
            retryAfter = wait;
          }
          if (error.failure == SyncFailure.rateLimited &&
              wait != null &&
              retryKey != null) {
            check();
            await requestLimits.rememberFamilyWait(prefs, retryKey, wait);
          }
        } on Object {
          pending = true;
        }
      }
    } on Object {
      pending = true;
    }
    if (!ref.mounted) return;
    ref.invalidate(replacementDeparturePendingProvider);
    if (eraseCheck != null) return;
    if (!pending) {
      _replacementDepartureFailures = 0;
      return;
    }
    final backoff = _timing.backoffFor(++_replacementDepartureFailures);
    final delay = retryAfter != null && retryAfter > backoff
        ? retryAfter
        : backoff;
    _replacementDepartureRetry = Timer(delay, () {
      _replacementDepartureRetry = null;
      unawaited(retryReplacementDepartures());
    });
  }

  Future<bool> _departReplacement(
    SyncV2Transport transport,
    StoredSyncV2Local local,
    void Function() check, {
    family_devices.EraseWebs? eraseWebs,
  }) async {
    final syncId = local.identity.syncId;
    final store = local.store;
    if (await store.departureConfirmed(syncId)) {
      return eraseWebs != null || !await store.hasUnpublishedProtectedGifts();
    }
    Future<bool> checkDenial(V2ForbiddenException denial) async {
      if (denial.code == 'credential_replaced') return true;
      if (denial.code == 'revoked') {
        if (denial.selfDeparture == false) return false;
        if (await store.departurePending(syncId)) return true;
        // The Worker can prove revocation without identifying who requested
        // it. Keep the archive as unconfirmed and stop retrying this access.
        if (denial.selfDeparture == null) return false;
      }
      throw denial;
    }

    var listGoneWithoutReceipt = false;
    try {
      final result = await family_devices.departFamily(
        transport: transport,
        local: local,
        publishLocal: eraseWebs == null,
        retireLocalName: false,
        check: check,
        beforeEraseRequest: eraseWebs == null ? null : check,
        pendingEraseWebs: eraseWebs,
        beforeDeparture: () async {
          if (eraseWebs == null && await store.hasUnpublishedProtectedGifts()) {
            throw const SyncTransportException(
              SyncFailure.protocol,
              'protected changes remain on this phone',
            );
          }
          await store.markDeparturePending(syncId);
        },
      );
      if (!result.gone && !result.confirmed) {
        throw const SyncTransportException(
          SyncFailure.protocol,
          'archived protected changes are still pending',
        );
      }
      listGoneWithoutReceipt = result.gone && !result.confirmed;
    } on V2ForbiddenException catch (denial) {
      if (!await checkDenial(denial)) return false;
    } on V2ListGoneException {
      listGoneWithoutReceipt = true;
    } on SyncTransportException catch (error) {
      if (error.failure != SyncFailure.unauthorized) rethrow;
      check();
      try {
        await transport.getMigration(
          V2Auth(
            syncId: syncId,
            deviceId: local.identity.deviceId,
            credential: local.keys.serviceCredential,
          ),
          version: 1,
        );
        rethrow;
      } on V2ForbiddenException catch (denial) {
        if (!await checkDenial(denial)) return false;
      } on V2ListGoneException {
        listGoneWithoutReceipt = true;
      }
    }
    check();
    if (eraseWebs == null &&
        (await store.hasUnpublishedProtectedGifts() ||
            (listGoneWithoutReceipt &&
                !await store.departurePending(syncId) &&
                (await local.readState()).created))) {
      return false;
    }
    await store.confirmDeparture(syncId);
    return true;
  }

  Future<void> _startSync({
    int? migrationVersion,
    _SyncTrigger trigger = _SyncTrigger.requested,
  }) {
    if (_claimingRecovery || _departurePaused) return Future<void>.value();
    unawaited(retryReplacementDepartures());
    final running = _running;
    if (running != null) {
      _again = true;
      _requestedAgain |= trigger == _SyncTrigger.requested;
      return running;
    }
    return _running = _loop(migrationVersion, trigger);
  }

  @visibleForTesting
  Future<void> waitForCurrentSync() async {
    // The provider starts its first round in a microtask when read on reopen.
    await Future<void>.value();
    await _running;
  }

  Future<void> _loop(int? migrationVersion, _SyncTrigger trigger) async {
    var ok = true;
    var drain = false;
    int? previousWork;
    var stalled = 0;
    try {
      do {
        _again = false;
        _remainingBatchWork = 0;
        _requestedAgain = false;
        _versionDuringSync = null;
        ok = await _once(migrationVersion: migrationVersion, trigger: trigger);
        final work = _remainingBatchWork;
        if (previousWork != null && work >= previousWork) {
          stalled++;
        } else {
          stalled = 0;
        }
        previousWork = work;
        drain = work > 0 && stalled < 2;
        if (work > 0 && !drain) _scheduleRetry(_timing.backoffFor(1));
        if (_retryOnReconnect) {
          _retryOnReconnect = false;
          final retryAt = _sessionRetryAt(_listId, _v2Auth?.syncId);
          if (!ok &&
              _foreground &&
              (state.phase == SyncPhase.offline ||
                  state.issue == SyncIssue.server) &&
              (retryAt == null || !clock.now().isBefore(retryAt))) {
            _again = true;
            ok = true;
          }
        }
        migrationVersion = null;
        trigger = _requestedAgain || _uploadDue
            ? _SyncTrigger.requested
            : _SyncTrigger.automatic;
      } while ((_again ||
              drain ||
              _uploadDue ||
              (_versionDuringSync != null &&
                  (_version == null || _versionDuringSync! > _version!))) &&
          ok &&
          ref.mounted &&
          !_claimingRecovery &&
          !_departurePaused);
    } on FamilySessionClosedException {
      // La familia se cerró a mitad del ciclo: no queda nada que contar.
    } finally {
      _running = null;
      if (!ok && ref.mounted) unawaited(_noteUnsent());
    }
  }

  /// Un ciclo completo. Devuelve `false` si falló.
  Future<bool> _once({
    int? migrationVersion,
    required _SyncTrigger trigger,
  }) async {
    if (_transport == null ||
        !ref.mounted ||
        _claimingRecovery ||
        _departurePaused ||
        (trigger == _SyncTrigger.watchPoll && !_foreground)) {
      return true;
    }
    _migrationPoll?.cancel();
    _migrationPoll = null;
    final uploadPending = _debounce != null;
    if (uploadPending) migrationVersion = null;
    _debounce?.cancel();
    _debounce = null;
    _uploadBeyondDocument = false;
    _uploadDue = false;
    _retry?.cancel();
    _retry = null;
    _peerPoll?.cancel();
    _peerPoll = null;
    final RecoveryJournal? restore;
    try {
      restore = await ref.read(recoveryStoreProvider).readRestore();
    } on FamilyStoreUnavailable {
      _fail(SyncIssue.unknown, retry: true);
      return false;
    }
    if (!ref.mounted) return true;
    if (restore != null && restore.phase != RecoveryPhase.active) {
      if (restore.phase == RecoveryPhase.needsAttention) {
        _fail(SyncIssue.unreadable);
        return false;
      }
      final RecoveryJournal? current;
      try {
        await resumeRecoveryBeforeFamily(ref);
        if (!ref.mounted) return true;
        current = await ref.read(recoveryStoreProvider).readRestore();
      } on FamilyStoreUnavailable {
        _fail(SyncIssue.unknown, retry: true);
        return false;
      }
      if (current?.phase != RecoveryPhase.active) {
        _fail(SyncIssue.server, retry: true);
        return false;
      }
      ref.invalidate(familyControllerProvider);
    }
    final SyncCredentials? auth;
    final FamilyKey? key;
    final FamilyState fam;
    try {
      fam = await familySnapshot(ref);
      auth = await _credentials();
      key = _family.familyKey;
    } on Object {
      _fail(SyncIssue.unknown);
      return false;
    }
    if (_claimingRecovery || !ref.mounted) return true;
    final identity = fam.identity;
    if (identity == null || auth == null || key == null) {
      state = const SyncStatus(SyncPhase.noFamily);
      return true;
    }
    if (!_isEnabled(identity.listId)) {
      state = SyncStatus(SyncPhase.disabled, lastSyncAt: state.lastSyncAt);
      return true;
    }
    final bool startsInCommonV4;
    try {
      // También la recuperación y la carga deben ver una generación completa:
      // el invitado puede estar sustituyendo la identidad y las claves.
      final local = await ref
          .read(familyControllerProvider.notifier)
          .withRecoveredSelfPersonChange(() async {
            await finishPendingV2(ref);
            var local = await AppSyncV2Local.load(ref);
            if (local == null &&
                await ref
                    .read(familyStoreProvider)
                    .recoveryActivationPending()) {
              local = await ensureV2FamilyWithinLock(ref);
              await ref.read(generationStoreProvider).adoptCurrent();
            }
            return local;
          });
      if (!ref.mounted) return true;
      if (local != null) {
        _pollOnly = false;
        final saved = await local.readState();
        await _loadSyncRevision(
          ref.read(familyStoreProvider),
          shared: saved.created || saved.createSent,
          identity: local.identity,
        );
        if (await _waitForRetry(local.identity.listId, local.identity.syncId)) {
          return false;
        }
        return await _onceV2(
          local,
          migrationVersion: migrationVersion,
          trigger: trigger,
          uploadPending: uploadPending,
        );
      }
      startsInCommonV4 =
          await ref.read(familyStoreProvider).readCommonFormatFloor() ==
          kCommonEnvelopeV4Version;
    } on Object {
      _fail(SyncIssue.unknown);
      return false;
    }
    if (!ref.mounted) return true;
    _v2Auth = null;
    if (startsInCommonV4 || syncProtocolOf(fam.doc) == kSyncProtocolV2) {
      // Una familia RG 4 local o un alta v2 interrumpida espera a que se
      // termine de preparar la identidad en el flujo de emparejamiento.
      _closeWatch();
      state = SyncStatus(
        SyncPhase.waitingForPeer,
        lastSyncAt: state.lastSyncAt,
      );
      return true;
    }
    final listId = identity.listId;
    // Solo sube quien ya tiene otro móvil emparejado o quien va a crear una
    // invitación. Quien enseñó su QR mira si el otro ha entrado, sin subir.
    final upload = identity.paired || _inviteUpload;
    _pollOnly = !upload;
    if (!upload && !_awaitsPeer(listId)) {
      // Un solo móvil: ni una petición. Al caducar solo se borra el sondeo.
      if (_peerWaitSince(listId) != null) {
        try {
          await _writePeerWait(listId, null);
        } on Object {
          // Se conserva la fecha caducada si falla guardar la señal del QR.
        }
        if (!ref.mounted) return true;
      }
      _closeWatch();
      state = SyncStatus(
        SyncPhase.waitingForPeer,
        lastSyncAt: state.lastSyncAt,
      );
      return true;
    }
    final store = ref.read(familyStoreProvider);
    final (:revision, :journalPending) = await _loadSyncRevision(
      store,
      shared: identity.paired,
    );
    if (await _waitForRetry(listId, null)) return false;
    if (upload && state.phase != SyncPhase.syncing) {
      state = state.copyWith(phase: SyncPhase.syncing);
    }
    final session = _session;
    bool current() => _sessionIsCurrent(session);
    try {
      final changes = _documentChanges;
      await _exchange(auth, key, identity, upload: upload, session: session);
      if (!current()) {
        return true;
      }
      _failures = 0;
      // What it merged is uploaded in the next round, that confirms it.
      if (upload &&
          !journalPending &&
          changes == _documentChanges &&
          await store.confirmSyncRevision(revision) &&
          current()) {
        _durablePending = false;
        _noteSent(changes);
      }
      final paired = (await familySnapshot(ref)).identity?.paired ?? false;
      if (!current()) return true;
      if (paired) {
        // Con un segundo móvil, la copia del servidor ya no sobra.
        await _writeInviteCopy(listId, false);
      }
      if (paired && _peerWaitSince(listId) != null) {
        // El otro móvil ya entró: la espera sobra.
        await _writePeerWait(listId, null);
        if (!identity.paired && ref.mounted) {
          // Lo ha visto este ciclo: el móvil que enseñó el QR lo dice.
          ref
              .read(peerConnectedProvider.notifier)
              .announce((await familySnapshot(ref)).identity?.peerName);
        }
      }
      if (!current()) return true;
      if (paired || upload) {
        ref.read(onSyncRoundConfirmedProvider)?.call();
        if (state.uploadEligibleAt != null) {
          ref.read(changesUnconfirmedProvider.notifier).set(false);
        }
        _recordSynced(clock.now());
      } else {
        state = SyncStatus(
          SyncPhase.waitingForPeer,
          lastSyncAt: state.lastSyncAt,
        );
        _schedulePeerPoll(listId);
      }
      // El WebSocket, solo con un segundo móvil.
      if (paired) {
        _ensureWatch();
      }
      return true;
    } on _Stale {
      return true;
    } on SyncTransportException catch (e) {
      if (!current()) return true;
      await _onTransportFailure(e, listId: listId);
    } on SyncUploadClockException catch (error) {
      if (!current()) return true;
      _waitForUploadClock(error);
      if (_wasPaired) _ensureWatch();
      await _noteUnsent();
      return true;
    } on HlcDriftException catch (error) {
      if (!current()) return true;
      _waitForRemoteClock(error.remote);
      if (_wasPaired) _ensureWatch();
      await _noteUnsent();
      return true;
    } on ImportClockDriftException catch (error) {
      _fail(SyncIssue.clockDrift);
      _scheduleClockRetry(clock.now().add(error.ahead - kMaxHlcDrift));
    } on EnvelopeTooLargeException {
      _fail(SyncIssue.tooLarge);
    } on EnvelopeException {
      _fail(SyncIssue.unreadable);
    } on _FirstUploadTooLarge {
      _fail(SyncIssue.firstUploadTooLarge);
    } on _ConflictLoop {
      _fail(SyncIssue.server, retry: true);
    } on Object {
      _fail(SyncIssue.unknown, retry: true);
    }
    return false;
  }

  // ------------------------------------------------------------------- v2

  /// v2: un emparejamiento empieza o acaba. Mientras dura, la lista sube
  /// aunque este móvil esté solo (el servidor la necesita para invitar).
  void setV2Pairing(bool pairing) => _v2Pairing = pairing;

  /// Una vuelta v2 (ADR 0004): instantánea atómica, reconciliación y subida
  /// condicional ([SyncV2Engine]). Con un solo móvil en el registro no habla
  /// con el servidor, salvo durante un emparejamiento o una revocación pendiente.
  Future<bool> _onceV2(
    AppSyncV2Local local, {
    int? migrationVersion,
    required _SyncTrigger trigger,
    required bool uploadPending,
  }) async {
    final wire = ref.read(syncV2TransportProvider);
    if (wire == null) {
      state = const SyncStatus(SyncPhase.notConfigured);
      return true;
    }
    final interrupted = Completer<void>();
    void interrupt() {
      if (!interrupted.isCompleted) interrupted.complete();
    }

    _interruptRound = interrupt;
    final polling = trigger == _SyncTrigger.watchPoll;
    if (polling) _interruptWatchPoll = interrupt;
    final listId = local.identity.listId;
    final syncId = local.identity.syncId;
    final transport = _roundTransport(
      wire,
      interrupted.future,
      listId: listId,
      syncId: syncId,
    );
    // For what is asked with the family lock taken.
    final briefly = givingWay(
      transport,
      ref.read(v2FamilyLockProvider),
      migration: true,
    );
    final auth = V2Auth(
      syncId: local.identity.syncId,
      deviceId: local.identity.deviceId,
      credential: local.keys.serviceCredential,
    );
    bool matchesAuth(V2Auth? previous) =>
        previous != null &&
        previous.syncId == auth.syncId &&
        previous.deviceId == auth.deviceId &&
        constantTimeEquals(previous.credential, auth.credential);

    bool revocationNoted() {
      if (!ref.mounted) throw const _Stale();
      return ref.read(_syncProjectionStateProvider).revokedDevice ==
          _projectionDevice(local.identity);
    }

    Future<bool> confirmedRemoved() async {
      if (revocationNoted()) return true;
      final saved = await local.readState();
      return revocationNoted() || (saved.health?.revokedByOthers ?? false);
    }

    var engineStarted = false;
    int? quietSince;
    ProjectionChange? projectionChange;
    void projectionWillChange(ProjectionChange change) {
      final previous = projectionChange;
      if (!ref.mounted ||
          (previous != null && change.index <= previous.index)) {
        return;
      }
      projectionChange = change;
      ref
          .read(_syncProjectionStateProvider.notifier)
          .startWrite(local.identity.listId, change);
    }

    void finishProjectionWrite() {
      final change = projectionChange;
      if (!ref.mounted || change == null) return;
      if (change != ProjectionChange.resealed) {
        ref.invalidate(localRegistryReadProvider);
        ref.invalidate(identityRulesProvider);
      }
      ref.read(_syncProjectionStateProvider.notifier).finishWrite();
      projectionChange = null;
    }

    Future<T> withinLock<T>(Future<T> Function() action) {
      if (!ref.mounted || _claimingRecovery || (polling && !_foreground)) {
        throw const _Stale();
      }
      return _family.withRecoveredSelfPersonChange(() async {
        if (!ref.mounted || _claimingRecovery) throw const _Stale();
        final current = await ref.read(familyStoreProvider).readSyncV2();
        if (!ref.mounted || _claimingRecovery) throw const _Stale();
        final sameKeys = await local.keysStillCurrent();
        if (!ref.mounted ||
            _claimingRecovery ||
            current?.syncId != auth.syncId ||
            current?.deviceId != auth.deviceId ||
            current?.listId != local.identity.listId ||
            _family.familyKey != local.familyKey ||
            !sameKeys ||
            !_isEnabled(local.identity.listId)) {
          throw const _Stale();
        }
        try {
          await _family.recoverProtectionWithinLock();
          return await action();
        } finally {
          finishProjectionWrite();
        }
      });
    }

    try {
      final writeWait = await _writeWait(listId, syncId);
      if (!ref.mounted) return true;
      _scheduleWriteRetry(writeWait);
      if (migrationVersion != null &&
          _version == migrationVersion &&
          matchesAuth(_v2Auth)) {
        final latest = await transport.getList(
          auth,
          ifNoneMatch: migrationVersion,
        );
        if (latest is V2GetNotModified) {
          final saved = await local.readState();
          if (saved.version == migrationVersion &&
              saved.pendingRevocations.isEmpty &&
              saved.pendingUnbackedRevocations.isEmpty &&
              saved.revocationOperations.isEmpty &&
              saved.deferred.isEmpty &&
              !saved.hasDueWebInboxRetry(clock.now()) &&
              (ref.read(surpriseMigrationStatusProvider) !=
                      SurpriseMigrationStatus.waitingForCapabilities ||
                  _migrationConservation?.state.completed == true) &&
              _debounce == null &&
              !_uploadDue &&
              !_again) {
            if (ref.read(surpriseMigrationStatusProvider).isWaiting) {
              _scheduleMigrationPoll(migrationVersion, saved);
            }
            if (state.phase == SyncPhase.idle ||
                state.phase == SyncPhase.synced) {
              _recordSynced(clock.now());
            }
            _ensureWatch();
            return true;
          }
        }
      }
      String? syncRevision;
      Duration? retryRecoveryRemoval;
      final engine = await withinLock(() async {
        _pollOnly = false;
        if (_v2Auth?.syncId != auth.syncId) {
          _closeWatch();
        }
        _v2Auth = auth;
        if (await ref.read(familyStoreProvider).isTransferred()) {
          _stopTransferred();
          return null;
        }
        final store = ref.read(familyStoreProvider);
        final acknowledgement = await store.pendingInviteAcknowledgement();
        if (acknowledgement != null) {
          try {
            if (acknowledgement['syncId'] == auth.syncId) {
              await briefly.releaseInviteCheckpoint(
                acknowledgement['inviteId']!,
                credential: local.keys.serviceCredential,
              );
            }
            await store.savePendingInviteAcknowledgement(null);
          } on V2ForbiddenException {
            // This credential belongs to an expired invitation, not necessarily
            // to an invalid list. It must not gate ordinary synchronization.
            await store.savePendingInviteAcknowledgement(null);
          } on SyncTransportException catch (error) {
            if (error.failure == SyncFailure.unauthorized) {
              await store.savePendingInviteAcknowledgement(null);
            }
            // Network/server/rate limits keep the receipt for a later round.
          }
        }
        if (await store.recoveryRemovalPending()) {
          try {
            if (await _retirePendingCode(store, auth.syncId)) return null;
          } on Object catch (error) {
            if (error is V2TransferredException ||
                (error is V2ForbiddenException &&
                    error.code == 'credential_replaced')) {
              rethrow;
            }
            if (error is SyncTransportException ||
                error is RecoveryTransportException) {
              await ref
                  .read(recoveryApplicationProvider.notifier)
                  .reportMaintenanceFailure(error);
            }
            if (error is RecoveryTransportException && error.retryable) {
              retryRecoveryRemoval = error.retryAfter ?? Duration.zero;
            } else if (error is SyncTransportException &&
                const {
                  SyncFailure.network,
                  SyncFailure.server,
                  SyncFailure.rateLimited,
                }.contains(error.failure)) {
              retryRecoveryRemoval = error.retryAfter ?? Duration.zero;
            }
            // Asked for and not confirmed: it stays pending. The rest of the
            // round goes on.
          }
        }
        final registry = await local.registry();
        final view = await registry.viewFor(
          rules: identityRulesForCommonFormat(await local.commonFormatFloor()),
          me: auth.deviceId,
          mySigningKey: local.keys.publicKeys.signing,
          livePeople: const {},
        );
        if (view.revokedByOthers) {
          await _markRemoved(local);
          return null;
        }
        final pending = await local.readState();
        if (pending.health?.revokedByOthers ?? false) {
          await _markRemoved(local);
          return null;
        }
        final retirementVersion = await store.pendingAutomaticRetirementVersion(
          auth.syncId,
        );
        if (retirementVersion != null) {
          final got = await briefly.getList(
            auth,
            ifNoneMatch: retirementVersion,
          );
          if (got is V2GetNotFound) throw const V2ListGoneException();
          // A newer version prevents a delayed conditional DELETE from
          // applying. With the same version, keep the intent through retries.
          if (got is V2GetOk && got.snapshot.version > retirementVersion) {
            await store.savePendingAutomaticRetirement(syncId: auth.syncId);
          }
        }
        if (!view.paired &&
            !await ref.read(familyStoreProvider).remoteSyncEnabled() &&
            !await ref.read(familyStoreProvider).recoveryActivationPending() &&
            !_v2Pairing &&
            pending.pendingRevocations.isEmpty &&
            pending.pendingUnbackedRevocations.isEmpty &&
            pending.revocationOperations.isEmpty) {
          if (!pending.created) {
            _closeWatch();
            state = SyncStatus(
              SyncPhase.waitingForPeer,
              lastSyncAt: state.lastSyncAt,
            );
            return null;
          }
          // A previously uploaded copy may have newer membership or content.
          // Merge it before considering retirement, even with no local peer.
        }
        final quietAtStartup =
            trigger == _SyncTrigger.startup &&
            pending.health?.formatPendingDevices.isNotEmpty == true &&
            pending.health?.selfFormatPending == false;
        // Until the cut to RG 4 ends, a round that nobody asked for says
        // nothing: with phones that open one after the other the cut takes
        // days, and the card would show «syncing» at every step.
        final migrationStatus = ref.read(surpriseMigrationStatusProvider);
        // A dropped socket takes «synced» away until a round checks again, and
        // that round says no more than it would have before the drop.
        final settled =
            state.phase == SyncPhase.synced ||
            (state.phase == SyncPhase.idle && state.lastSyncAt != null);
        final quietWhileWaiting =
            (trigger == _SyncTrigger.automatic || polling) &&
            (migrationStatus ==
                    SurpriseMigrationStatus.waitingForCapabilities ||
                migrationStatus == SurpriseMigrationStatus.waitingForEvidence ||
                (migrationStatus == SurpriseMigrationStatus.waiting &&
                    settled));
        if (quietAtStartup ||
            quietWhileWaiting ||
            (settled &&
                await local.commonFormatFloor() == kCommonEnvelopeV4Version)) {
          quietSince = ref.read(remoteChangeProvider);
        }
        if (quietSince == null &&
            state.phase != SyncPhase.syncing &&
            state.uploadEligibleAt == null) {
          state = state.copyWith(phase: SyncPhase.syncing);
        }
        final setup = await ref.read(familyStoreProvider).readRecoverySetup();
        if (setup != null) {
          final maintenance = await recoveryMaintenanceWithinLock(ref);
          if (maintenance != null) {
            await maintenance.queueNewCode(
              RecoveryCode(decodeBase64Url(setup['entropy'] as String)),
              rotate: setup['rotate'] as bool,
            );
            await ref.read(familyStoreProvider).clearRecoverySetup();
          }
        }
        if (!matchesAuth(_migrationConservation?.auth)) {
          _migrationConservation = (
            auth: auth,
            state: SurpriseMigrationConservation(),
          );
        }
        final engine = SyncV2Engine(
          transport: transport,
          lockedTransport: briefly,
          withinLock: withinLock,
          local: local.trackProjectionChanges(projectionWillChange),
          migrationConservation: _migrationConservation!.state,
          onProjectionChange: projectionWillChange,
          delayMigration: _timing.delayMigration,
          onLegacyUpload: quietAtStartup || (quietWhileWaiting && uploadPending)
              ? () {
                  if (quietSince != null && ref.mounted) {
                    quietSince = null;
                    state = state.copyWith(phase: SyncPhase.syncing);
                  }
                }
              : null,
          onSnapshotPrepared: () async {
            syncRevision = await store.readSyncRevision();
          },
          onConservationAfterUpload: () {
            if (ref.mounted && state.phase == SyncPhase.syncing) {
              quietSince = ref.read(remoteChangeProvider);
              _recordSynced(clock.now());
            }
          },
          slotBatchLimit: _slotBatch?.syncId == auth.syncId
              ? _slotBatch!.limit
              : kV2MaxSlotsPerPut,
          onSlotBatchReduced: (limit) =>
              _slotBatch = (syncId: auth.syncId, limit: limit),
        );
        final familyStore = ref.read(familyStoreProvider);
        if (await familyStore.recoveryPersonInvalidationPending()) {
          final failure = await _maintainRecoveryWithinLock();
          if (await familyStore.recoveryPersonInvalidationPending()) {
            // Nothing is sent until the old code is gone, and the person is
            // told: it used to stay idle, as if everything were up to date.
            throw failure ?? const V2RecoveryInvalidationPendingException();
          }
        }
        engineStarted = true;
        return engine;
      });
      if (engine == null) return true;
      await (_creating = engine.ensureCreated());
      final out = await engine.sync();
      return await withinLock(() async {
        if (await confirmedRemoved()) {
          await _markRemoved(local);
          return true;
        }
        final familyStore = ref.read(familyStoreProvider);
        if (await familyStore.recoveryActivationPending()) {
          await familyStore.enableRemoteSync();
          await familyStore.setRecoveryActivationPending(false);
        }
        final synced = out.syncedDoc;
        // Before RG 4 the document is not everything a round sends.
        final wholeList =
            out.remoteConfirmed == true &&
            await local.commonFormatFloor() >= kCommonEnvelopeV4Version;
        final changes = _documentChanges;
        final covered =
            synced != null && (await local.common()).sameContents(synced);
        if (wholeList && covered && changes == _documentChanges) {
          _dropCoveredUpload();
        }
        if (out.remoteConfirmed == true &&
            !out.morePending &&
            (synced == null || covered)) {
          final protectedPending =
              out.unpublishedProtected ||
              await familyStore.hasUnpublishedProtectedGifts();
          _durablePending |= protectedPending;
          if (covered &&
              (out.commonStatus == null || commonReadable(out.commonStatus!)) &&
              !out.slotsFull &&
              !out.writerSlotsFull &&
              !protectedPending &&
              out.frozenPeople.isEmpty) {
            final (:revision, :journalPending) = await _loadSyncRevision(
              familyStore,
              shared: true,
              identity: local.identity,
            );
            if (!journalPending &&
                revision == syncRevision &&
                await familyStore.confirmSyncRevision(
                  revision,
                  confirmedDoc: synced,
                )) {
              _durablePending = false;
            }
          }
          if (protectedPending) {
            await _noteUnsent();
          } else {
            _noteSent(changes);
          }
        }
        await _maintainRecoveryWithinLock(
          localEditsPending: synced != null && !covered,
          retryRemovalAfter: retryRecoveryRemoval,
        );
        if (!ref.mounted) return true;
        if (await _retireUnsharedListWithinLock(local, out)) return true;
        final watch = out.view.paired || await familyStore.remoteSyncEnabled();
        if (await confirmedRemoved()) {
          await _markRemoved(local);
          return true;
        }
        if (out.remoteConfirmed == true &&
            await familyStore.departurePending(auth.syncId)) {
          // The credential still works: that exit never reached the server.
          await familyStore.savePendingAutomaticRetirement(syncId: auth.syncId);
        }
        _version = out.version;
        unbackedCredentials = out.unbackedCredentials;
        renewSuggested = out.renewSuggested;
        if (out.morePending) {
          final saved = await local.readState();
          _remainingBatchWork =
              saved.deferred.length + saved.keyPackageOutbox.length;
        }
        _failures = 0;
        ref
            .read(surpriseMigrationStatusProvider.notifier)
            .set(out.migrationStatus);
        final confirmed = out.remoteConfirmed;
        if (confirmed != null) {
          ref.read(changesUnconfirmedProvider.notifier).set(!confirmed);
        }
        if (confirmed == true && out.published != null) {
          ref.read(onSyncRoundConfirmedProvider)?.call();
          final now = clock.now();
          final last = state.lastSyncAt;
          // Una vuelta en silencio sin novedades no repinta la tarjeta cada
          // vez, pero sí renueva la hora cuando ya tiene más de medio minuto:
          // «Sincronizado hace N min» cuenta desde la última vez que el
          // servidor confirmó, no desde el último cambio.
          if (quietSince == null ||
              state.phase != SyncPhase.synced ||
              out.uploaded ||
              quietSince != ref.read(remoteChangeProvider) ||
              last == null ||
              now.difference(last) >= const Duration(seconds: 30)) {
            _recordSynced(now);
          }
        } else {
          state = SyncStatus(SyncPhase.idle, lastSyncAt: state.lastSyncAt);
        }
        if (watch) {
          _ensureWatch();
          if (out.migrationStatus.isWaiting) {
            // Follow the cut even if its version event is lost.
            _scheduleMigrationPoll(out.version, await local.readState());
          }
          if (!_legacyChecked) {
            _legacyChecked = await _forgetLegacyV1IfReady(local);
          }
        }
        return true;
      });
    } on _Stale {
      return true;
    } on Object catch (error, stack) {
      try {
        final revocation =
            !revocationNoted() &&
                error is SyncTransportException &&
                error.failure == SyncFailure.unauthorized
            ? await _credentialRevocation(local, transport: transport)
            : null;
        return await withinLock(() async {
          if (revocationNoted()) {
            await _markRemoved(local);
            return true;
          }
          return _handleV2Failure(error, stack, local, revocation);
        });
      } on _Stale {
        return true;
      }
    } finally {
      _interruptRound = null;
      _interruptWatchPoll = null;
      interrupt();
      if (engineStarted && ref.mounted) ref.invalidate(v2HealthProvider);
    }
  }

  SyncV2Transport _roundTransport(
    SyncV2Transport wire,
    Future<void> interrupted, {
    required String listId,
    required String syncId,
  }) {
    // Only the plain client can be rebuilt. Another transport would lose what
    // it does of its own, and a route it serves would answer as a gone list.
    if (wire is! SyncV2Client || wire.runtimeType != SyncV2Client) return wire;
    final limited = ref.read(syncRequestLimitsProvider).wrap(wire);
    return SyncV2Client(
      base: wire.base,
      serverClock: wire.serverClock,
      openSocket: wire.openSocket,
      sendRequest: (method, uri, {body, headers = const {}}) async {
        if (!ref.mounted || _claimingRecovery) throw const _Stale();
        if (SyncRequestLimits.ordinaryWrite(method, uri, body)) {
          final wait = await _writeWait(listId, syncId);
          if (!ref.mounted || _claimingRecovery) throw const _Stale();
          if (wait > Duration.zero) {
            throw SyncWriteRateLimited(wait, alreadyStored: true);
          }
        }
        // A request already on the wire can finish after local erasure.
        return Future.any<SyncResponse>([
          limited.sendRequest(method, uri, body: body, headers: headers),
          interrupted.then<SyncResponse>((_) => throw const _Stale()),
        ]);
      },
    );
  }

  void _scheduleMigrationPoll(int version, V2SyncState saved) {
    if (!ref.mounted || !_foreground || _networkAvailable == false) return;
    final now = clock.now();
    final migration = ref.read(surpriseMigrationStatusProvider);
    final stableWait =
        (migration == SurpriseMigrationStatus.waitingForCapabilities ||
            migration == SurpriseMigrationStatus.waitingForEvidence) &&
        saved.deferred.isEmpty &&
        saved.pendingRevocations.isEmpty &&
        saved.pendingUnbackedRevocations.isEmpty &&
        saved.revocationOperations.isEmpty &&
        !saved.hasDueWebInboxRetry(now);
    var interval = stableWait
        ? _timing.capabilityWaitPoll
        : _timing.migrationPoll;
    for (final waited in saved.webInboxWait.values) {
      final remaining = Duration(
        milliseconds:
            waited[1] +
            kWebInboxRetry.inMilliseconds -
            now.millisecondsSinceEpoch,
      );
      if (remaining > Duration.zero && remaining < interval) {
        interval = remaining;
      }
    }
    _migrationPoll = Timer(interval, () {
      _migrationPoll = null;
      if (state.active) {
        unawaited(
          _startSync(
            migrationVersion: version,
            trigger: _SyncTrigger.automatic,
          ),
        );
      }
    });
  }

  Future<bool> _handleV2Failure(
    Object error,
    StackTrace stack,
    AppSyncV2Local local,
    V2ForbiddenException? revocation,
  ) async {
    try {
      Error.throwWithStackTrace(error, stack);
    } on SurpriseMigrationNoticeRequired {
      ref
          .read(surpriseMigrationStatusProvider.notifier)
          .set(SurpriseMigrationStatus.noticeRequired);
      state = SyncStatus(SyncPhase.idle, lastSyncAt: state.lastSyncAt);
      return true;
    } on V2TransferredException {
      _stopTransferred();
      return true;
    } on V2RevokedException {
      await _markRemoved(local);
      return true;
    } on V2ListGoneException {
      try {
        return await _finishGoneV2WithinLock(local);
      } on Object {
        _fail(SyncIssue.unknown, retry: true);
        return false;
      }
    } on V2RollbackException {
      _fail(SyncIssue.server, retry: true);
    } on V2GenerationFullException {
      // Para siempre en este syncId: hace falta renovar (fase 3).
      renewSuggested = true;
      _fail(SyncIssue.server);
    } on SyncTransportException catch (e) {
      if (e.failure == SyncFailure.unauthorized) {
        if (await _confirmOwnDeparture(local, revocation) &&
            await _finishOwnDeparture(local)) {
          return true;
        }
        if (revocation != null) {
          await _markRemoved(local);
          return true;
        }
        _fail(SyncIssue.auth, retry: true);
        return false;
      }
      await _onTransportFailure(
        e,
        listId: local.identity.listId,
        syncId: local.identity.syncId,
      );
    } on V2ForbiddenException catch (e) {
      if (e.code == 'revoked') {
        if (await _confirmOwnDeparture(local, e) &&
            await _finishOwnDeparture(local)) {
          return true;
        }
        await _markRemoved(local);
        return true;
      }
      if (e.code == 'credential_replaced') {
        await local.markSyncTransferred();
        _stopTransferred();
        return true;
      }
      _fail(SyncIssue.server, retry: true);
    } on RecoveryTransportException catch (e) {
      _fail(e.retryable ? SyncIssue.server : SyncIssue.unknown, retry: true);
    } on V2CommonUpdateRequired {
      _fail(SyncIssue.updateRequired);
    } on V2RenewalConflictException catch (e) {
      if (e.code == 'renewal_upgrade_required') {
        _fail(SyncIssue.updateRequired);
      } else {
        _fail(SyncIssue.unknown, retry: true);
      }
    } on V2CommonFormatException catch (e) {
      _fail(
        e.code == 'common_format_too_old'
            ? SyncIssue.updateRequired
            : SyncIssue.protocol,
      );
    } on SyncUploadTimeUnavailable {
      ref.read(changesUnconfirmedProvider.notifier).set(true);
      _fail(SyncIssue.server, retry: true);
      state = state.copyWith(waitingForServiceTime: true);
      await _noteUnsent();
      if (ref.mounted) _ensureWatch();
      return false;
    } on SyncUploadClockException catch (error) {
      _version = (await local.readState()).version ?? _version;
      if (!ref.mounted) return true;
      _waitForUploadClock(error);
      await _noteUnsent();
      if (!ref.mounted) return true;
      if (_wasPaired ||
          await ref.read(familyStoreProvider).remoteSyncEnabled()) {
        _ensureWatch();
      }
      return true;
    } on HlcDriftException catch (error) {
      _version = (await local.readState()).version ?? _version;
      if (!ref.mounted) return true;
      _waitForRemoteClock(error.remote);
      await _noteUnsent();
      if (!ref.mounted) return true;
      if (_wasPaired ||
          await ref.read(familyStoreProvider).remoteSyncEnabled()) {
        _ensureWatch();
      }
      return true;
    } on ImportClockDriftException catch (error) {
      _fail(SyncIssue.clockDrift);
      _scheduleClockRetry(clock.now().add(error.ahead - kMaxHlcDrift));
    } on EnvelopeTooLargeException {
      _fail(SyncIssue.tooLarge);
    } on EnvelopeException {
      _fail(SyncIssue.unreadable);
    } on Object {
      _fail(SyncIssue.unknown, retry: true);
    }
    return false;
  }

  // The generation store still requires an approved person in the registry.
  Future<bool> _keepsPerson({bool refused = false}) async {
    final store = ref.read(familyStoreProvider);
    await store.confirmGenerationReadable();
    return !refused && !await syncServiceRevoked(ref);
  }

  Future<bool> _confirmOwnDeparture(
    AppSyncV2Local local,
    V2ForbiddenException? revocation,
  ) async {
    final store = ref.read(familyStoreProvider);
    final sid = local.identity.syncId;
    if (await store.departureConfirmed(sid)) return true;
    // An older Worker does not say who asked: the pending departure decides.
    if (revocation == null ||
        revocation.selfDeparture == false ||
        !await store.departurePending(sid)) {
      return false;
    }
    await store.confirmDeparture(sid);
    return true;
  }

  // A cut can leave the preference set to "off" during the last local step
  // of either a confirmed departure or an approved rejoin.
  Future<void> _resumeDisabledGeneration(String listId) async {
    if (_stopping != null || _claimingRecovery) return;
    try {
      final store = ref.read(familyStoreProvider);
      final identity = await store.readSyncV2();
      if (identity == null || identity.listId != listId) return;
      if (!await store.departureConfirmed(identity.syncId)) {
        final acknowledgement = await store.pendingInviteAcknowledgement();
        if (acknowledgement?['syncId'] == identity.syncId &&
            await store.remoteSyncEnabled() &&
            ref.mounted &&
            _stopping == null &&
            (await store.readSyncV2())?.syncId == identity.syncId) {
          await resumeAfterPairing();
        }
        return;
      }
      await _withLoadedFamilyLock(() async {
        if (!ref.mounted || _stopping != null || _isEnabled(listId)) return;
        final local = await AppSyncV2Local.load(ref);
        if (local?.identity.syncId != identity.syncId) return;
        await _finishOwnDeparture(local!);
      });
    } on Object {
      // The durable receipt or acknowledgement remains for the next opening.
    }
  }

  // Finish a requested exit once the service confirms it or the copy is gone.
  Future<bool> _finishOwnDeparture(
    AppSyncV2Local local, {
    bool listGone = false,
  }) async {
    final store = ref.read(familyStoreProvider);
    final syncId = local.identity.syncId;
    if (!await store.departureConfirmed(syncId) &&
        !(listGone && await store.departurePending(syncId))) {
      return false;
    }
    // 1.1.0 recorded the group removal in the installation journal but
    // could have reached the receipt without marking the generation itself.
    if (ref.read(familyRemovalPendingProvider)?.call() == true ||
        await store.hasRemovalIntent(syncId)) {
      return true;
    }
    final keepsPerson = await _keepsPerson();
    if (!keepsPerson && !listGone) return false;
    // An exit in progress finishes by itself.
    if (_stopping != null || !ref.mounted) return true;
    _again = false;
    _resetSession();
    _v2Auth = null;
    final listId = local.identity.listId;
    // Off first, as in [_stopSyncing]: the new generation must not find a
    // synchronization to go on with.
    await _writeEnabled(listId, false);
    await _forgetLegacyV1(store);
    await store.saveV1ProofKey(null);
    try {
      await startNewGenerationV2(
        ref,
        continueFamily: keepsPerson,
        keepLegacySecrets: keepsPerson,
      );
    } on Object {
      // Still the old generation, and still marked: try again.
      if (!ref.mounted) return true;
      await _writeEnabled(local.identity.listId, true);
      _fail(SyncIssue.unknown, retry: true);
      return true;
    }
    if (!ref.mounted) return true;
    ref.invalidate(localRegistryReadProvider);
    ref.invalidate(recoveryDepartureNoticeProvider);
    state = SyncStatus(SyncPhase.disabled, lastSyncAt: state.lastSyncAt);
    return true;
  }

  // The migration route distinguishes revocation from an unknown credential.
  Future<V2ForbiddenException?> _credentialRevocation(
    AppSyncV2Local local, {
    SyncV2Transport? transport,
  }) async {
    final wire = transport ?? ref.read(syncV2TransportProvider);
    if (wire == null) return null;
    try {
      await wire
          .getMigration(
            V2Auth(
              syncId: local.identity.syncId,
              deviceId: local.identity.deviceId,
              credential: local.keys.serviceCredential,
            ),
            version: 1,
          )
          .timeout(const Duration(seconds: 10));
    } on V2ForbiddenException catch (error) {
      if (error.code == 'revoked') return error;
    } on Object {
      // An unavailable check proves nothing about the previous departure.
    }
    return null;
  }

  /// La lista ya no existe. Este móvil estrena la suya y conserva la
  /// identidad fija y la aceptación del aviso de sorpresas, salvo si consta
  /// que otros lo quitaron ([_keepsPerson]).
  Future<bool> _finishGoneV2WithinLock(AppSyncV2Local local) async {
    // Explicit departure waits for this round and handles the missing list.
    if (_stopping != null) return true;
    if (await _finishOwnDeparture(local, listGone: true)) return true;
    _resetSession();
    _v2Auth = null;
    await startNewGenerationV2(ref, continueFamily: await _keepsPerson());
    if (ref.mounted) {
      ref.invalidate(localRegistryReadProvider);
      state = SyncStatus(
        SyncPhase.waitingForPeer,
        lastSyncAt: state.lastSyncAt,
      );
    }
    return true;
  }

  /// Finishes a «remove code» that was asked for. True if the list stopped
  /// being synchronized with it.
  Future<bool> _retirePendingCode(FamilyStore store, String syncId) async {
    final maintenance = await recoveryMaintenanceWithinLock(
      ref,
      givesWay: true,
    );
    // Without recovery in this build nobody can answer for the code.
    if (maintenance == null) return false;
    final recovery = ref.read(recoveryStoreProvider);
    if (await recovery.hasUnreadableJournal()) await maintenance.maintain();
    final pending = await recovery.readMaintenance(syncId);
    final material = await recovery.readMaterial(syncId);
    if (material == null && pending == null) {
      await maintenance.retireLostCodes();
    } else if (material?['retired'] != true &&
        pending?['kind'] != RecoveryMaintenanceKind.retire.name) {
      // Cancelled: the code stays.
      await store.setRecoveryRemovalPending(false);
      return false;
    }
    await maintenance.retire();
    return finishRecoveryRemovalWithinLock(givesWay: true);
  }

  /// What failed, if anything did. It also reaches the recovery status.
  Future<Object?> _maintainRecoveryWithinLock({
    bool localEditsPending = false,
    Duration? retryRemovalAfter,
  }) async {
    Object? failure;
    try {
      await (await recoveryMaintenanceWithinLock(
        ref,
        givesWay: true,
      ))?.maintain(localEditsPending: localEditsPending);
      await ref.read(recoveryApplicationProvider.notifier).refresh();
    } on Object catch (error) {
      if (ref.mounted) {
        await ref
            .read(recoveryApplicationProvider.notifier)
            .reportMaintenanceFailure(error);
      }
      failure = error;
    }
    if (ref.mounted) {
      await _retryMissingCopyWithinLock(retryRemovalAfter: retryRemovalAfter);
    }
    return failure;
  }

  /// Retry a requested publication, or upkeep when the copy lacks keys.
  Future<bool> _retryMissingCopyWithinLock({
    bool now = false,
    Duration? retryRemovalAfter,
  }) async {
    _copyRetry?.cancel();
    _copyRetry = null;
    Duration? wait;
    Duration? publication;
    try {
      final maintenance = await recoveryMaintenanceWithinLock(ref);
      publication = await maintenance?.publicationRetry();
      if (retryRemovalAfter != null &&
          (publication == null || retryRemovalAfter > publication)) {
        publication = retryRemovalAfter;
      }
      wait = publication ?? await maintenance?.missingKeysRetry();
    } on Object {
      return false; // The upkeep reports it.
    }
    if (!ref.mounted) return false;
    if (wait == null) {
      _copyRetries = 0;
      return false;
    }
    if (now) return true;
    if (publication == null &&
        (_copyRetries >= _kCopyRetries || wait > const Duration(minutes: 15))) {
      return true; // The next round, or the next time the app opens.
    }
    final backoff = _timing.backoffFor(++_copyRetries);
    _copyRetry = Timer(wait > backoff ? wait : backoff, () {
      _copyRetry = null;
      if (state.active && _foreground) {
        unawaited(_startSync(trigger: _SyncTrigger.automatic));
      }
    });
    return true;
  }

  // The retired service has no copy to fetch or delete. A historical key
  // remains useful locally while a mobile that wrote in v1 can still rejoin
  // and prove it is bringing its own copy of this list.
  Future<bool> _forgetLegacyV1IfReady(AppSyncV2Local local) async {
    final store = ref.read(familyStoreProvider);
    try {
      final raw = await store.readLegacyV1();
      if (raw == null) return true;
      if (await local.commonFormatFloor() < kCommonFormatLatest) {
        final legacy = LegacyV1.fromJson(raw);
        if (!legacy.expiredAt(clock.now()) &&
            !v1WritersMigrated(
              known: legacy.nodes,
              registry: await local.registry(),
            )) {
          return false;
        }
      }
      await _forgetLegacyV1(store);
      return true;
    } on Object {
      return false;
    }
  }

  Future<void> _forgetLegacyV1(FamilyStore store) async {
    await store.saveLegacyV1(null);
    if (ref.mounted) ref.invalidate(syncReconnectNeededProvider);
  }

  /// v2: este móvil sale de la familia (revoca su propia credencial, retira
  /// sus slots y deja de sincronizar) sin borrar la lista para los demás.
  /// Lo local se queda. Lanza [SyncTransportException] si queda una
  /// operación remota por confirmar.
  Future<FamilyRemoteExit> leaveFamily() => stopSyncing();

  /// Runs one explicit device removal at a time, including relay publication.
  Future<T> serializeDeviceRemoval<T>(Future<T> Function() action) {
    _queuedDeviceRemovals++;
    final result = _deviceRemovalTail.then((_) => action()).whenComplete(() {
      _queuedDeviceRemovals--;
    });
    _deviceRemovalTail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  /// v2: quita el móvil [deviceId] de la familia (registro firmado y
  /// servidor) y devuelve los huérfanos que hay que confirmar (fase 3).
  /// Lanza [SyncNotReadyException] si la familia no está en v2. Va dentro del
  /// cerrojo v2, como una vuelta.
  ///
  /// [rememberOrphans] anota los huérfanos antes de guardar nada ni hablar
  /// con la red (ver `family_devices.removeDevice`). Si [selfWaitAccepted] es
  /// falso, N7 se comprueba dentro del mismo cerrojo que calcula y guarda la
  /// revocación, y si este móvil volvería a esperar aprobación lanza
  /// [device_actions.DeviceRemovalChangedException] sin cambiar nada.
  Future<RegistryChange> removeDevice(
    String deviceId, {
    Future<void> Function(List<KnownDevice> orphans)? rememberOrphans,
    bool selfWaitAccepted = true,
  }) => _deviceRemovals.putIfAbsent(
    deviceId,
    () =>
        serializeDeviceRemoval(
          () => _removeDevice(
            deviceId,
            rememberOrphans: rememberOrphans,
            selfWaitAccepted: selfWaitAccepted,
          ),
        ).whenComplete(() {
          _deviceRemovals.remove(deviceId);
        }),
  );

  Future<RegistryChange> _removeDevice(
    String deviceId, {
    required Future<void> Function(List<KnownDevice> orphans)? rememberOrphans,
    required bool selfWaitAccepted,
  }) async {
    await _running;
    try {
      final (v2, transport, change) = await _withLoadedFamilyLock(() async {
        final v2 = await AppSyncV2Local.load(ref);
        final transport = ref.read(syncV2TransportProvider);
        if (v2 == null || transport == null) {
          throw SyncNotReadyException(state);
        }
        if (!selfWaitAccepted &&
            (await device_actions.previewRemoval(
              local: v2,
              deviceId: deviceId,
            )).selfWouldWait) {
          throw const device_actions.DeviceRemovalChangedException();
        }
        final change = await family_devices.queueDeviceRemoval(
          local: v2,
          deviceId: deviceId,
          rememberOrphans: rememberOrphans,
        );
        return (v2, transport, change);
      });
      final outcome = await SyncV2Engine(
        transport: transport,
        local: v2,
        withinRoundLock: _withLoadedFamilyLock,
      ).sync();
      await _withLoadedFamilyLock(() async {
        await v2.assertSyncWritable();
        if (_queuedDeviceRemovals == 1 &&
            await _retireUnsharedListWithinLock(
              v2,
              outcome,
              afterDeviceRemoval: true,
            )) {
          return;
        }
        // The removal may have changed the keys: the copy of the code follows
        // at once, without the person waiting for it.
        if (await _retryMissingCopyWithinLock(now: true)) {
          unawaited(_startSync(trigger: _SyncTrigger.automatic));
        }
      });
      return change;
    } finally {
      if (ref.mounted) {
        ref.invalidate(localRegistryReadProvider);
        ref.invalidate(identityRulesProvider);
      }
    }
  }

  /// v2: qué pasaría al quitar [deviceId], sin hacerlo: si este móvil
  /// volvería a esperar aprobación (N7: es el único activo que aprobó su
  /// ficha actual) y qué huérfanos habría que confirmar. Lanza
  /// [SyncNotReadyException] si la familia no está en v2.
  Future<device_actions.RemovalPreview> previewRemoveDevice(
    String deviceId,
  ) async {
    if (_deviceRemovals.containsKey(deviceId)) {
      return const device_actions.RemovalPreview(
        selfWouldWait: false,
        orphans: [],
      );
    }
    await _running;
    return _withLoadedFamilyLock(() async {
      final v2 = await AppSyncV2Local.load(ref);
      if (v2 == null) throw SyncNotReadyException(state);
      return device_actions.previewRemoval(local: v2, deviceId: deviceId);
    });
  }

  /// v2: este móvil aprueba a [deviceId] (un pendiente, un huérfano, un
  /// escritor congelado o uno que nos avaló y cuelga de un revocado), uno a
  /// uno, y publica el registro. Solo la persona lo decide en la pantalla:
  /// nada aprueba en bloque. [recordDigest] es la ficha mostrada, para un
  /// huérfano que ya no sale en la vista (ver [device_actions.approveFamilyDevice]).
  /// Lanza [SyncNotReadyException] si la familia no está en v2 y
  /// [RegistryException] si ese móvil no se puede aprobar.
  Future<RegistryChange> approveDevice(
    String deviceId, {
    String? recordDigest,
  }) async {
    final transport = ref.read(syncV2TransportProvider);
    await _running;
    final RegistryChange change;
    try {
      change = await _family.withRecoveredSelfPersonChange(() async {
        final v2 = await AppSyncV2Local.load(ref);
        if (v2 == null || transport == null) {
          throw SyncNotReadyException(state);
        }
        return device_actions.approveFamilyDevice(
          local: v2,
          deviceId: deviceId,
          recordDigest: recordDigest,
        );
      });
    } finally {
      if (ref.mounted) ref.invalidate(localRegistryReadProvider);
    }
    if (ref.mounted) await syncNow();
    return change;
  }

  Future<void> _stopV2(
    AppSyncV2Local local,
    SyncV2Transport transport, {
    bool beforeRemoval = false,
    void Function()? beforeEraseRequest,
    family_devices.EraseWebs? pendingEraseWebs,
  }) async {
    final syncId = local.identity.syncId;
    final store = ref.read(familyStoreProvider);
    final recovery = ref.read(recoveryStoreProvider);
    final preserve = beforeEraseRequest == null;
    Future<T> withinRoundLock<T>(Future<T> Function() action) =>
        _withLoadedFamilyLock(() async {
          if ((await store.readSyncV2())?.syncId != syncId ||
              !await local.keysStillCurrent()) {
            await store.confirmGenerationReadable();
            throw const FamilySessionClosedException();
          }
          return action();
        });
    final result = await family_devices.departFamily(
      transport: ref
          .read(syncRequestLimitsProvider)
          .forDeparture(transport, erasing: beforeEraseRequest != null),
      local: local,
      withinRoundLock: withinRoundLock,
      publishLocal: beforeRemoval,
      retireLocalName: !beforeRemoval,
      check: () {
        if (!ref.mounted) throw const FamilySessionClosedException();
      },
      beforeEraseRequest: beforeEraseRequest,
      pendingEraseWebs: pendingEraseWebs,
      beforeDeparture: preserve
          ? () async {
              if ((await store.readSyncV2())?.syncId != syncId) {
                throw const FamilySessionClosedException();
              }
              if (beforeRemoval) {
                if (await store.hasUnpublishedProtectedGifts()) {
                  throw const SyncTransportException(
                    SyncFailure.protocol,
                    'protected changes remain on this phone',
                  );
                }
                await store.saveRemovalCoverage(syncId);
              }
              await store.markDeparturePending(syncId);
            }
          : null,
      beforeFinalRetirement: preserve
          ? () async {
              final material = await recovery.readMaterial(syncId);
              if (material != null && material['retired'] != true) {
                await recovery.recordDepartureWithRecovery(syncId);
              }
            }
          : null,
    );
    final pending = preserve && await store.departurePending(syncId);
    if (beforeRemoval &&
        !result.confirmed &&
        !pending &&
        (await local.readState()).created) {
      throw const SyncTransportException(
        SyncFailure.protocol,
        'cannot confirm unsent edits after the copy disappeared',
      );
    }
    if (preserve && (result.confirmed || (beforeRemoval && pending))) {
      await store.confirmDeparture(syncId);
    }
  }

  Duration get _elapsed => ref.read(monotonicNowProvider)();

  Future<Duration> _writeWait(String listId, String? syncId) async {
    final prefs = ref.read(familyPreferencesProvider);
    final limits = ref.read(syncRequestLimitsProvider);
    final key = '$_rateLimitKeyPrefix$listId';
    final prefix = '${syncId ?? ''}:';
    final legacy = await limits.familyWait(
      prefs,
      key,
      marker: '${prefix}write:',
    );
    final current = await limits.familyWait(
      prefs,
      '$key.write',
      marker: prefix,
    );
    return legacy > current ? legacy : current;
  }

  void _scheduleWriteRetry(Duration wait) {
    _writeRetry?.cancel();
    _writeRetry = null;
    if (wait <= Duration.zero ||
        !_foreground ||
        _claimingRecovery ||
        _networkAvailable == false) {
      return;
    }
    final session = _session;
    _writeRetry = Timer(wait, () async {
      _writeRetry = null;
      await _running;
      if (_sessionIsCurrent(session) &&
          _foreground &&
          _networkAvailable != false &&
          state.active) {
        unawaited(syncNow());
      }
    });
  }

  DateTime? _sessionRetryAt(String? listId, String? syncId, {DateTime? now}) {
    final retry = _retryAfter;
    return retry != null && retry.listId == listId && retry.syncId == syncId
        ? (now ?? clock.now()).add(retry.until - _elapsed)
        : null;
  }

  Future<bool> _waitForRetry(String listId, String? syncId) async {
    final now = clock.now();
    final prefs = ref.read(familyPreferencesProvider);
    final key = '$_rateLimitKeyPrefix$listId';
    final saved = prefs.getString(key);
    final prefix = '${syncId ?? ''}:';
    final millis = saved != null && saved.startsWith(prefix)
        ? int.tryParse(saved.substring(prefix.length))
        : null;
    final cap = now.add(kMaxStoredRetryAfter).millisecondsSinceEpoch;
    final retryAt = millis != null && millis > now.millisecondsSinceEpoch
        ? DateTime.fromMillisecondsSinceEpoch(millis > cap ? cap : millis)
        : null;
    final memory = _sessionRetryAt(listId, syncId, now: now);
    if (memory == null && millis != null && millis > cap) {
      await prefs.setString(key, '$prefix$cap');
      if (!ref.mounted) return true;
    }
    final until = memory != null && (retryAt == null || memory.isAfter(retryAt))
        ? memory
        : retryAt;
    if (until == null || !until.isAfter(now)) {
      _retryAfter = null;
      if (millis != null) {
        await prefs.remove(key);
        if (!ref.mounted) return true;
      }
      return false;
    }
    final remaining = until.difference(now);
    if (memory != until) {
      _retryAfter = (
        listId: listId,
        syncId: syncId,
        until: _elapsed + remaining,
        wallUntil: until,
      );
    }
    if (!_backToWaiting(wait: remaining)) {
      if (millis != null) {
        state = SyncStatus(
          SyncPhase.error,
          lastSyncAt: state.lastSyncAt,
          issue: SyncIssue.rateLimited,
          retryAt: until,
          uploadEligibleAt: state.uploadEligibleAt,
        );
      }
      _scheduleRetry(remaining);
    }
    return true;
  }

  /// Share the initial recovery bootstrap's Retry-After with later rounds.
  Future<void> recordCreationRateLimit(
    SyncIdentityV2 identity,
    SyncTransportException error,
  ) async {
    _pollOnly = false;
    await _onTransportFailure(
      error,
      listId: identity.listId,
      syncId: identity.syncId,
    );
  }

  Future<void> _onTransportFailure(
    SyncTransportException e, {
    required String listId,
    String? syncId,
  }) async {
    if (!ref.mounted) return;
    final received = e.retryAfter;
    final wait = received != null && received > kMaxStoredRetryAfter
        ? kMaxStoredRetryAfter
        : received;
    final writeOnly = e is SyncWriteRateLimited;
    if (wait != null && !writeOnly) {
      final now = clock.now();
      final until = now.add(wait);
      final previous = _sessionRetryAt(listId, syncId, now: now);
      if (previous == null || previous.isBefore(until)) {
        _retryAfter = (
          listId: listId,
          syncId: syncId,
          until: _elapsed + wait,
          wallUntil: until,
        );
      }
    }
    switch (e.failure) {
      case SyncFailure.network:
        if (_backToWaiting()) {
          return;
        }
        _failures++;
        state = state.copyWith(phase: SyncPhase.offline);
        _scheduleRetry(_timing.backoffFor(_failures));
      case SyncFailure.unauthorized:
        _fail(SyncIssue.auth);
      case SyncFailure.tooLarge:
        _fail(SyncIssue.tooLarge);
      case SyncFailure.rateLimited:
        final retryAt = wait != null && wait > Duration.zero
            ? (writeOnly
                  ? clock.now().add(wait)
                  : _sessionRetryAt(listId, syncId))
            : null;
        _fail(
          SyncIssue.rateLimited,
          retry: !writeOnly,
          wait: wait,
          retryAt: retryAt,
        );
        final prefs = ref.read(familyPreferencesProvider);
        final key = '$_rateLimitKeyPrefix$listId';
        final marker = '${syncId ?? ''}:';
        if (e is SyncWriteRateLimited) {
          if (!e.alreadyStored && wait != null && wait > Duration.zero) {
            await ref
                .read(syncRequestLimitsProvider)
                .rememberFamilyWait(prefs, '$key.write', wait, marker: marker);
          }
        } else if (retryAt != null) {
          await prefs.setString(
            key,
            '$marker${retryAt.millisecondsSinceEpoch}',
          );
        }
        if (writeOnly && ref.mounted) {
          final writeWait = await _writeWait(listId, syncId);
          if (!ref.mounted) return;
          _scheduleWriteRetry(writeWait);
          _scheduleWatchPoll();
        }
      case SyncFailure.server:
        _fail(SyncIssue.server, retry: true, wait: e.retryAfter);
      case SyncFailure.protocol:
        _fail(SyncIssue.protocol);
    }
  }

  void _fail(
    SyncIssue issue, {
    bool retry = false,
    Duration? wait,
    DateTime? retryAt,
  }) {
    if (!ref.mounted ||
        _claimingRecovery ||
        (retry && _backToWaiting(wait: wait))) {
      return;
    }
    state = SyncStatus(
      SyncPhase.error,
      lastSyncAt: state.lastSyncAt,
      issue: issue,
      retryAt: retryAt,
      uploadEligibleAt: state.uploadEligibleAt,
    );
    if (retry) {
      _failures++;
      final backoff = _timing.backoffFor(_failures);
      _scheduleRetry(wait != null && wait > Duration.zero ? wait : backoff);
    }
  }

  /// Un fallo pasajero (sin red, `5xx`, `429`) mientras este móvil, sin nadie
  /// emparejado, solo miraba si había entrado el que leyó su QR: no es «sin
  /// conexión» ni un error, porque no hay nada que enviar. Vuelve a
  /// [SyncPhase.waitingForPeer] sin reintentos con espera creciente; la
  /// siguiente consulta es la del sondeo, solo con la app delante. Devuelve
  /// `false` si no es el caso.
  bool _backToWaiting({Duration? wait}) {
    if (!_pollOnly || _wasPaired) {
      return false;
    }
    if (ref.mounted) {
      state = SyncStatus(
        SyncPhase.waitingForPeer,
        lastSyncAt: state.lastSyncAt,
      );
      final listId = _listId;
      if (listId != null) {
        _schedulePeerPoll(listId, atLeast: wait);
      }
    }
    return true;
  }

  void _recordSynced(DateTime at) {
    if (_claimingRecovery) return;
    state = _networkAvailable == false
        ? state.copyWith(phase: SyncPhase.offline)
        : SyncStatus(SyncPhase.synced, lastSyncAt: at);
  }

  void _scheduleRetry(Duration delay) {
    if (!_foreground || _claimingRecovery || _networkAvailable == false) return;
    _retry?.cancel();
    final session = _session;
    _retry = Timer(delay, () async {
      _retry = null;
      // A short Retry-After can elapse before the failed round lets go.
      // Queueing another pass inside that round would lose the retry.
      final running = _running;
      if (running != null) await running;
      if (!_sessionIsCurrent(session) ||
          !_foreground ||
          _retry != null ||
          _networkAvailable == false ||
          !state.active) {
        return;
      }
      unawaited(syncNow());
    });
  }

  void _waitForUploadClock(SyncUploadClockException error) {
    state = SyncStatus(
      SyncPhase.idle,
      lastSyncAt: state.lastSyncAt,
      uploadEligibleAt: error.eligibleAt,
    );
    ref.read(changesUnconfirmedProvider.notifier).set(true);
    _scheduleClockRetry(
      error.eligibleAt,
      localClockAhead: error.localClockAhead,
    );
  }

  void _waitForRemoteClock(Hlc stamp) {
    final eligibleAt = DateTime.fromMillisecondsSinceEpoch(
      stamp.eligibleAtMillis,
    );
    _fail(SyncIssue.clockDrift, retryAt: eligibleAt);
    _scheduleClockRetry(eligibleAt);
  }

  void _scheduleClockRetry(
    DateTime eligibleAt, {
    bool localClockAhead = false,
  }) {
    if (!_foreground || _claimingRecovery || _networkAvailable == false) return;
    final wire = ref.read(syncV2TransportProvider);
    DateTime boundedNow() {
      final wall = clock.now();
      final service = wire?.serviceStampTime;
      return service != null && service.isBefore(wall) ? service : wall;
    }

    final retryAfter = _sessionRetryAt(_listId, _v2Auth?.syncId);
    final remaining = localClockAhead
        ? const Duration(minutes: 1)
        : eligibleAt.difference(boundedNow());
    // Sample the clocks while waiting, without polling the service.
    const sample = Duration(minutes: 1);
    final serverWait = retryAfter?.difference(clock.now()) ?? Duration.zero;
    final wait = serverWait > remaining ? serverWait : remaining;
    _retry?.cancel();
    _retry = Timer(wait > sample ? sample : wait, () {
      _retry = null;
      final wall = clock.now();
      final reference = wire?.serviceStampTime ?? eligibleAt;
      if ((retryAfter?.isAfter(wall) ?? false) ||
          (localClockAhead
              ? wall.difference(reference) > kMaxHlcDrift
              : boundedNow().isBefore(eligibleAt))) {
        _scheduleClockRetry(eligibleAt, localClockAhead: localClockAhead);
      } else {
        unawaited(_startSync(trigger: _SyncTrigger.automatic));
      }
    });
  }

  bool _sessionIsCurrent(Object session) =>
      ref.mounted && !_claimingRecovery && session == _session;

  void _checkSession(Object session) {
    if (!_sessionIsCurrent(session)) throw const _Stale();
  }

  /// Baja, fusiona y sube. Con [upload] a `false` (un móvil que enseñó su QR
  /// y aún no tiene a nadie emparejado) solo baja: sube si lo que encuentra es
  /// la primera copia del otro móvil, que lo deja emparejado.
  Future<void> _exchange(
    SyncCredentials auth,
    FamilyKey key,
    FamilyIdentity identity, {
    required bool upload,
    required Object session,
  }) async {
    final transport = _transport!;
    final listId = identity.listId;
    var conflicts = 0;
    var needGet = true;
    var mayUpload = upload;
    while (true) {
      if (needGet) {
        final got = await transport.getList(auth, ifNoneMatch: _version);
        _checkSession(session);
        switch (got) {
          case SyncGetOk():
            await _mergeEnvelope(got.envelope, key, listId, session);
            _version = got.version;
          case SyncGetNotModified():
            break;
          case SyncGetNotFound():
            _version = null;
            _synced = null;
        }
        needGet = false;
      }
      if (!mayUpload) {
        final now = await familySnapshot(ref);
        if (now.identity?.listId != listId) {
          throw const _Stale();
        }
        if (!(now.identity?.paired ?? false)) {
          return;
        }
        mayUpload = true;
      }
      final doc = await _doc(listId);
      final canonical = doc.canonicalJson();
      if (_synced == canonical) {
        return;
      }
      SyncUploadClockException.checkDoc(doc, identity.node);
      final envelope = await _sealOffThread(doc, identity, key);
      _checkSession(session);
      await _forgetLocalList(listId);
      _checkSession(session);
      // Si la sincronización se apagó a mitad de ciclo («Dejar de
      // sincronizar», «Borrar todo»), este ciclo ya no sube: su `PUT` podría
      // llegar después del `DELETE` y dejar otra vez la lista en el servidor.
      if (!_isEnabled(listId)) {
        throw const _Stale();
      }
      final SyncPutResult put;
      try {
        SyncUploadClockException.checkDoc(doc, identity.node);
        put = await transport.putList(
          auth,
          baseVersion: _version,
          envelope: envelope,
        );
      } on SyncTransportException catch (e) {
        // El servidor admite como mucho 256 KiB en una primera subida.
        if (_version == null && e.failure == SyncFailure.tooLarge) {
          throw const _FirstUploadTooLarge();
        }
        rethrow;
      }
      _checkSession(session);
      switch (put) {
        case SyncPutOk():
          _version = put.version;
          _synced = canonical;
          _hasUploaded = true;
          return;
        case SyncPutConflict():
          if (++conflicts > _timing.maxConflicts) {
            throw const _ConflictLoop();
          }
          final merge = await _mergeEnvelope(
            put.envelope,
            key,
            listId,
            session,
          );
          _version = put.version;
          // No sobrescribir el `_synced = null` que marca la subida forzada
          // (cuando el sobre viene de otro móvil y aún no hemos subido).
          if (merge.same && !merge.forceUpload) {
            _synced = (await _doc(listId)).canonicalJson();
          }
        case SyncPutNotFound():
          if (++conflicts > _timing.maxConflicts) {
            throw const _ConflictLoop();
          }
          _version = null;
          _synced = null;
      }
    }
  }

  /// El documento actual, o `_Stale` si la familia cambió durante el ciclo.
  Future<FamilyDoc> _doc(String listId) async {
    final fam = await familySnapshot(ref);
    if (fam.identity?.listId != listId) {
      throw const _Stale();
    }
    return fam.doc;
  }

  /// Abre el sobre del servidor, lo fusiona con lo local y devuelve si lo
  /// fusionado es idéntico a lo que hay en el servidor (nada que subir) y si
  /// la subida forzada está activa.
  Future<({bool same, bool forceUpload})> _mergeEnvelope(
    Uint8List envelope,
    FamilyKey key,
    String listId,
    Object session,
  ) async {
    final fam = await familySnapshot(ref);
    final identity = fam.identity;
    await _doc(listId);
    final opened = await _openOffThread(envelope, key.bytes, listId);
    final FamilyDoc remote;
    try {
      remote = FamilyDoc.fromJson(opened.doc);
    } on FormatException {
      throw const EnvelopeFormatException('documento no válido');
    }
    final wasPaired = identity?.paired ?? false;
    final fromOther = identity != null && opened.fromNode != identity.node;
    _checkSession(session);
    HlcClock.checkDrift(
      remote.maxStamp,
      nowMillis: clock.now().millisecondsSinceEpoch,
    );
    await _family.mergeCommon(remote, fromNode: opened.fromNode);
    _checkSession(session);
    final merged = await _doc(listId);
    final same = merged.canonicalJson() == remote.canonicalJson();
    // El primer sobre de otro móvil marca el emparejado en este móvil; para
    // que el otro móvil también se entere (sobre todo por el servidor), este
    // sube su propio sobre aunque el documento no haya cambiado.
    final forceUpload = fromOther && (!_hasUploaded || !wasPaired);
    if (forceUpload) {
      _synced = null;
    } else if (same) {
      _synced = merged.canonicalJson();
    }
    return (same: same, forceUpload: forceUpload);
  }

  // -------------------------------------------------------------- WebSocket

  void _ensureWatch() {
    final auth = _auth;
    final transport = _transport;
    final v2Auth = _v2Auth;
    final listId = _listId;
    final v2 = ref.read(syncV2TransportProvider);
    if (!_foreground ||
        _leaving ||
        _watch != null ||
        _claimingRecovery ||
        _networkAvailable == false) {
      return;
    }
    if ((_watchDropped || _interruptWatchPoll != null) && _watchRetry != null) {
      return;
    }
    final retryAt = _sessionRetryAt(_listId, v2Auth?.syncId);
    if (retryAt != null && clock.now().isBefore(retryAt)) {
      return;
    }
    final Stream<SyncEvent> events;
    if (v2Auth != null && v2 != null) {
      events = v2.watch(v2Auth);
    } else if (auth != null && transport != null) {
      events = transport.watch(auth);
    } else {
      return;
    }
    _watchRetry?.cancel();
    _watchRetry = null;
    _watch = events.listen(
      (event) async {
        if (event is SyncOpenEvent) {
          // Si venía de un corte, se pide lo que se haya podido perder
          // mientras no escuchaba. La espera no se reinicia todavía: una red
          // que abre y corta enseguida pediría una vuelta cada segundo.
          _watchOpen = clock.stopwatch()..start();
          _watchPoll?.cancel();
          _watchPoll = null;
          _watchPollCount = 0;
          if (_catchUp && state.active) {
            _catchUp = false;
            unawaited(_startSync(trigger: _SyncTrigger.automatic));
          }
          return;
        }
        if (event is! SyncHelloEvent) _watchFailures = 0;
        if (event
            case SyncVersionEvent(:final version) ||
                SyncHelloEvent(:final version)) {
          if (_version == null || version > _version!) {
            if (_running == null) {
              unawaited(_startSync(trigger: _SyncTrigger.automatic));
            } else if (_versionDuringSync == null ||
                version > _versionDuringSync!) {
              _versionDuringSync = version;
            }
          }
        } else if (event is SyncTransferredEvent) {
          await ref.read(familyStoreProvider).markTransferred();
          if (!ref.mounted) return;
          _stopTransferred();
        } else if (event is SyncRevokedEvent) {
          // v2: han revocado este móvil. Deja de escuchar y de subir.
          if (v2Auth != null && listId != null) {
            noteSyncProjectionRevoked(
              ref,
              SyncIdentityV2(
                listId: listId,
                syncId: v2Auth.syncId,
                deviceId: v2Auth.deviceId,
              ),
            );
          }
          _closeWatch();
          await _withLoadedFamilyLock(() async {
            final local = await AppSyncV2Local.load(ref);
            if (local != null &&
                local.identity.syncId == v2Auth?.syncId &&
                local.identity.deviceId == v2Auth?.deviceId) {
              await _markRemoved(local);
            }
          });
        } else if (event is SyncGoneEvent && v2Auth != null) {
          // Confirm it over HTTP: only that answer starts a list of its own
          // here. Sync retries if the network is down.
          _closeWatch();
          unawaited(syncNow());
        } else if (event is SyncGoneEvent && state.active) {
          // La lista ya no está en el servidor: se vuelve a subir.
          _version = null;
          _synced = null;
          unawaited(syncNow());
        }
      },
      onError: (Object _) => _onWatchEnded(),
      onDone: _onWatchEnded,
      cancelOnError: true,
    );
  }

  void _onWatchEnded() {
    _watch = null;
    final open = _watchOpen?.elapsed;
    _watchOpen = null;
    if (!ref.mounted || !_foreground || !state.active) {
      return;
    }
    // The first failed connection also leaves us without live updates.
    if (open != null && state.phase == SyncPhase.synced) {
      state = state.copyWith(phase: SyncPhase.idle);
    }
    final stable = open != null && open >= _timing.watchStableAfter;
    _watchDropped = open != null && !stable;
    if (stable) _watchFailures = 0;
    _watchFailures++;
    _scheduleWatchPoll();
    _catchUp = true;
    _watchRetry?.cancel();
    final backoff = _timing.watchBackoffFor(_watchFailures);
    final retryAt = _sessionRetryAt(_listId, _v2Auth?.syncId);
    final remaining = retryAt?.difference(clock.now()) ?? Duration.zero;
    _watchRetry = Timer(remaining > backoff ? remaining : backoff, () {
      _watchRetry = null;
      _ensureWatch();
    });
  }

  void _scheduleWatchPoll() {
    if (_watchPoll != null ||
        _watchOpen != null ||
        !_foreground ||
        _leaving ||
        _departurePaused ||
        _networkAvailable == false ||
        !state.active) {
      return;
    }
    final intervals = _timing.watchPollIntervals;
    final base = intervals[_watchPollCount.clamp(0, intervals.length - 1)]
        .inMilliseconds;
    final delay = Duration(
      milliseconds: base + _watchPollJitter.nextInt(base ~/ 5 + 1),
    );
    final wait =
        _sessionRetryAt(_listId, _v2Auth?.syncId)?.difference(clock.now()) ??
        Duration.zero;
    _watchPoll = Timer(wait > delay ? wait : delay, () async {
      _watchPoll = null;
      if (!_foreground || _leaving || _departurePaused || !state.active) return;
      final session = _session;
      if (_running == null &&
          (_retry == null || state.uploadEligibleAt != null)) {
        _watchPollCount++;
        await _startSync(
          trigger: _SyncTrigger.watchPoll,
          migrationVersion: _writeRetry == null && hasUnsentChanges
              ? null
              : _version,
        );
      }
      if (_sessionIsCurrent(session)) _scheduleWatchPoll();
    });
  }

  void _stopTransferred() {
    _again = false;
    _resetSession();
    state = SyncStatus(SyncPhase.disabled, lastSyncAt: state.lastSyncAt);
    unawaited(ref.read(recoveryApplicationProvider.notifier).refresh());
  }

  /// Conserva el motivo también si el servicio cortó antes de bajar la firma.
  /// No renueva la generación: el aviso y la copia local sobreviven al cierre.
  Future<void> _markRemoved(AppSyncV2Local local) async {
    noteSyncProjectionRevoked(ref, local.identity);
    _again = false;
    _resetSession();
    _v2Auth = null;
    final saved = await local.readState();
    if (!(saved.health?.revokedByOthers ?? false)) {
      await local.saveState(
        saved.copyWith(
          health: V2Health.fromJson({
            ...?saved.health?.toJson(),
            'revoked': true,
            'revocationConfirmed': true,
          }),
        ),
      );
    }
    if (!ref.mounted) return;
    ref.invalidate(v2HealthProvider);
    state = SyncStatus(SyncPhase.removed, lastSyncAt: state.lastSyncAt);
  }

  void _closeWatch() {
    _watchPoll?.cancel();
    _watchPoll = null;
    _watchPollCount = 0;
    _watchRetry?.cancel();
    _watchRetry = null;
    _watchOpen = null;
    final watch = _watch;
    _watch = null;
    if (watch != null) {
      unawaited(watch.cancel());
    }
  }
}

class _Lifecycle with WidgetsBindingObserver {
  _Lifecycle(this._controller);

  final SyncController _controller;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        _controller._onForeground();
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        _controller._onBackground();
      case AppLifecycleState.inactive:
        break;
    }
  }
}

// ------------------------------------------------- cifrado fuera del hilo

class _Opened {
  const _Opened(this.fromNode, this.doc);

  final String fromNode;
  final Map<String, Object?> doc;
}

/// Descifra y descomprime fuera del hilo de la interfaz.
Future<_Opened> _openOffThread(
  Uint8List bytes,
  Uint8List keyBytes,
  String listId,
) => runTask(() async {
  final opened = await open(
    bytes,
    key: FamilyKey(keyBytes),
    expectedListId: listId,
  );
  return _Opened(opened.header.fromNode, opened.doc);
});

/// Comprime y cifra fuera del hilo de la interfaz.
Future<Uint8List> _sealOffThread(
  FamilyDoc doc,
  FamilyIdentity identity,
  FamilyKey key,
) {
  final json = doc.toJson();
  final listId = identity.listId;
  final node = identity.node;
  final at = doc.maxStamp?.pack() ?? '';
  final keyBytes = key.bytes;
  return runTask(
    () => seal(
      doc: json,
      listId: listId,
      fromNode: node,
      at: at,
      key: FamilyKey(keyBytes),
    ),
  );
}

typedef _SyncDevice = ({String listId, String syncId, String deviceId});

_SyncDevice _projectionDevice(SyncIdentityV2 identity) => (
  listId: identity.listId,
  syncId: identity.syncId,
  deviceId: identity.deviceId,
);
typedef SyncProjectionWrite = ({
  String? updatingList,
  (String, Object)? revision,
  Object authorizationRevision,
  Object accessRevision,
});
typedef _SyncProjectionState = ({
  SyncProjectionWrite write,
  _SyncDevice? revokedDevice,
});

class _SyncProjectionStatus extends Notifier<_SyncProjectionState> {
  @override
  _SyncProjectionState build() => (
    write: (
      updatingList: null,
      revision: null,
      authorizationRevision: Object(),
      accessRevision: Object(),
    ),
    revokedDevice: null,
  );

  void startWrite(String listId, ProjectionChange change) => state = (
    write: (
      updatingList: listId,
      revision: (listId, Object()),
      authorizationRevision: change == ProjectionChange.resealed
          ? state.write.authorizationRevision
          : Object(),
      accessRevision: change == ProjectionChange.access
          ? Object()
          : state.write.accessRevision,
    ),
    revokedDevice: state.revokedDevice,
  );

  void finishWrite() => state = (
    write: (
      updatingList: null,
      revision: state.write.revision,
      authorizationRevision: state.write.authorizationRevision,
      accessRevision: state.write.accessRevision,
    ),
    revokedDevice: state.revokedDevice,
  );

  void setRevoked(_SyncDevice device) =>
      state = (write: state.write, revokedDevice: device);
}

final _syncProjectionStateProvider =
    NotifierProvider<_SyncProjectionStatus, _SyncProjectionState>(
      _SyncProjectionStatus.new,
    );

/// A fresh projection waits for writes to finish. Only content-preserving
/// writes keep the authorization revision of the last verified snapshot, and
/// only those that cannot change who sees what keep the access revision.
final syncProjectionWriteProvider = Provider<SyncProjectionWrite>(
  (ref) =>
      ref.watch(_syncProjectionStateProvider.select((value) => value.write)),
);

void noteSyncProjectionRevoked(Ref ref, SyncIdentityV2 identity) {
  if (!ref.mounted) return;
  final device = _projectionDevice(identity);
  if (ref.read(_syncProjectionStateProvider).revokedDevice == device) return;
  ref.read(_syncProjectionStateProvider.notifier).setRevoked(device);
  ref.invalidate(localRegistryReadProvider);
}

/// The viewer whose last verified projection needs to be withdrawn immediately.
final syncProjectionRevokedViewerProvider = Provider<(String, String)?>((ref) {
  final device = ref.watch(
    _syncProjectionStateProvider.select((value) => value.revokedDevice),
  );
  return device == null ? null : (device.listId, device.deviceId);
});

/// A fresh read for commands already inside the family lock.
Future<bool> syncServiceRevoked(
  Ref ref, {
  bool inheritedSharedList = false,
}) async {
  final store = ref.read(familyStoreProvider);
  if (!store.supportsSecretScopes) return false;
  final identity = await store.readSyncV2();
  if (identity == null) return false;
  return await store.syncRevocationConfirmed() ||
      ref.read(_syncProjectionStateProvider).revokedDevice ==
          _projectionDevice(identity) ||
      (inheritedSharedList &&
          await ref
              .read(generationStoreProvider)
              .wasRevokedBeforeLocalReset(identity.syncId));
}

/// The service can confirm removal before this phone sees the signed record.
final syncProjectionRevokedProvider = FutureProvider<bool>((ref) async {
  final revokedDevice = ref.watch(
    _syncProjectionStateProvider.select((value) => value.revokedDevice),
  );
  final store = ref.read(familyStoreProvider);
  final inherited = ref.watch(
    familyControllerProvider.select(
      (state) => state.value?.identity?.inheritedSharedList == true,
    ),
  );
  final generations = ref.read(generationStoreProvider);
  final registry = await ref.watch(localRegistryReadProvider.future);
  final view = registry.snapshot?.view;
  if (!registry.hasV2Identity && revokedDevice == null) return false;
  if (view?.revokedByOthers == true) return true;
  final identity = await store.readSyncV2();
  if (identity == null) return view != null;
  if (view != null && identity.listId != view.listId) return true;
  if (_projectionDevice(identity) == revokedDevice) {
    return true;
  }
  return await store.syncRevocationConfirmed() ||
      (inherited &&
          await generations.wasRevokedBeforeLocalReset(identity.syncId));
});

/// Lectura compartida del registro local tras recuperar la operación pendiente.
///
/// Se vuelve a leer cuando cambia la autorización de la familia o se invalida
/// a mano al cambiar las entradas en una vuelta v2, quitar un móvil, salir o
/// terminar un emparejamiento.
final localRegistryReadProvider = FutureProvider<LocalRegistryRead>((
  ref,
) async {
  await ref.watch(
    familyControllerProvider.selectAsync(
      (family) => family.authorizationRevision,
    ),
  );
  final store = ref.read(familyStoreProvider);
  // Como AppSyncV2Local.load: sin identidad v2 no hay operación de
  // protección que recuperar, y entrar en la cola de la familia aquí
  // bloquea a quien ya la tiene (createFamily en v1).
  if (await store.readSyncV2() == null) {
    return (hasV2Identity: false, snapshot: null, viewError: null);
  }
  await ref
      .read(familyControllerProvider.notifier)
      .recoverProtectionWithinLock();
  final family = await familySnapshot(ref);
  return store.readLocalRegistry(family.doc);
}, retry: familyRetry);

/// Vista local usada para los datos de móviles y la proyección autorizada.
final localRegistryViewProvider = FutureProvider<RegistryView?>((ref) async {
  final registry = await ref.watch(localRegistryReadProvider.future);
  if (registry.viewError case final error?) throw error;
  return registry.snapshot?.view;
});

/// Las personas con un móvil activo en la familia (ADR 0004): no se pueden
/// archivar ni eliminar. En v2 salen del registro de móviles (también este
/// móvil); en v1, solo la persona de «Yo» de este móvil.
final devicePersonIdsProvider = FutureProvider<Set<String>>((ref) async {
  final fam = await ref.watch(familyControllerProvider.future);
  final self = fam.identity?.selfRecipientId;
  final view = await ref.watch(localRegistryViewProvider.future);
  if (view == null) return {?self};
  return devicePersonIds(view);
});

/// Si [recipientId] tiene un móvil activo en la familia.
final isDevicePersonProvider = FutureProvider.family<bool, String>(
  (ref, recipientId) async =>
      (await ref.watch(devicePersonIdsProvider.future)).contains(recipientId),
);

/// La sincronización de este móvil.
final syncControllerProvider = NotifierProvider<SyncController, SyncStatus>(
  SyncController.new,
);

/// Lets the phone clear a pending return after a confirmed sync round.
final onSyncRoundConfirmedProvider = Provider<void Function()?>((ref) => null);

/// User-facing migration signals contain no source or recipient metadata.
final surpriseMigrationStatusProvider =
    NotifierProvider<
      SurpriseMigrationStatusController,
      SurpriseMigrationStatus
    >(SurpriseMigrationStatusController.new);

/// Si quedan cambios visibles de este móvil pendientes de confirmar en RG 4.
final changesUnconfirmedProvider =
    NotifierProvider<ChangesUnconfirmedController, bool>(
      ChangesUnconfirmedController.new,
    );

/// Whether the last round could not send what changed on this phone. It says
/// nothing while a change is on its way.
final unsentChangesProvider = NotifierProvider<UnsentChangesController, bool>(
  UnsentChangesController.new,
);

class UnsentChangesController extends Notifier<bool> {
  @override
  bool build() {
    final listId = ref.watch(
      familyControllerProvider.select((s) => s.value?.identity?.listId),
    );
    return listId != null &&
        ref.read(familyPreferencesProvider).getString(_unsentKey) == listId;
  }

  void set(bool value) => state = value;
}

class ChangesUnconfirmedController extends Notifier<bool> {
  @override
  bool build() {
    ref.watch(
      familyControllerProvider.select((family) {
        final identity = family.value?.identity;
        return (identity?.listId, identity?.node, identity?.selfRecipientId);
      }),
    );
    return false;
  }

  void set(bool value) => state = value;
}

class SurpriseMigrationStatusController
    extends Notifier<SurpriseMigrationStatus> {
  @override
  SurpriseMigrationStatus build() {
    ref.watch(
      familyControllerProvider.select(
        (family) => family.value?.identity?.listId,
      ),
    );
    return SurpriseMigrationStatus.idle;
  }

  void set(SurpriseMigrationStatus status) => state = status;
}
