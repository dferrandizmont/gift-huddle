import 'dart:async';

import 'package:cryptography/cryptography.dart'
    show SecretBoxAuthenticationError;
import 'package:flutter/foundation.dart';

import '../../../core/sync/envelope.dart' show EnvelopeException;
import '../../../core/sync/pairing_v2.dart';
import '../../sync/application/invite_poll_pacer.dart';
import '../../sync/application/pairing_v2_flow.dart'
    show PairingV2VersionMismatchException, kWebPairingOrigin;
import '../../sync/data/sync_transport.dart';
import '../../sync/data/sync_transport_common.dart' show UnconfirmedWorkerError;
import '../../sync/data/sync_transport_v2.dart';
import '../data/guard_client.dart';
import '../presentation/web_gate_model.dart';
import 'legacy_queue_migration.dart';
import '../data/vault_store.dart';
import 'pending_queue.dart';
import 'vault_service.dart';
import 'web_pairing_guest.dart';
import 'web_session_controller.dart';
import 'web_session_platform.dart';
import 'web_sync_engine.dart';

/// The sealed box opened correctly (the guard accepted the PIN) but its
/// integrity check failed: a box from before the check, or an entry that was
/// deleted or altered in IndexedDB. Not a wrong PIN and not a network error.
class VaultDamagedException implements Exception {
  const VaultDamagedException(this.cause);
  final Object cause;
  @override
  String toString() => 'VaultDamagedException: $cause';
}

/// Real gate actions. UI only subscribes to [view]; providers containing family
/// plaintext are created/disposed by the session hooks, never the outer shell.
class WebGateController extends ChangeNotifier implements WebGateActions {
  WebGateController({
    required this.vault,
    required SessionPlatform platform,
    required this.transport,
    required this.createContainer,
    required this.disposeContainer,
    this.openBrowserStore,
    this.cancelTransport,
    this.withdrawInvite,
    this.candidateChanged,
    this.engineStateChanged,
    SessionClock? clock,
    this.pairingOrigin = kWebPairingOrigin,
    this.pairingWatchdog = const Duration(seconds: 30),
    this.pairingPacer,
    this.pairingNow,
    this.pairingElapsed,
  }) {
    queue = PendingQueue(vault);
    session = WebSessionController(
      platform: platform,
      clock: clock,
      cover: () => _publish(const WebGateLocked()),
      cancelWork: _cancelWork,
      disposeContainer: _disposeFamilyContainer,
      lockVault: vault.lock,
      pendingLocalSaves: () => engine?.pendingLocalSaves,
      hasFailedLocalSave: () => hasFailedLocalSave,
      pendingVaultWork: () => vault.pendingStoreWrite,
      prepareStore: openBrowserStore == null ? null : _prepareBrowserStore,
      unlockVault: (pin) => _openVault(() => vault.unlock(pin)),
      prepareTakeoverUnlock: (pin) async {
        final open = await _vaultAction(() => vault.prepareUnlock(pin));
        return () => _openVault(open);
      },
      createContainer: () {
        final next = engine!;
        if (!next.isCommonV4 || next.familyAccess == WebFamilyAccess.open) {
          _createFamilyContainer(next);
        }
      },
      onStateChanged: _sessionChanged,
      onTakeoverWait: (limit) => _publish(WebGateTakeoverWait(limit: limit)),
      onTakeoverGranted: () => _publish(const WebGateLocked()),
      onHidden: () => engine?.suspend(),
      onOnline: () => engine?.online(),
      secretsOpen: () => engine?.secretsOpen ?? false,
      onVisible: () {
        if (vault.status == VaultStatus.open) {
          unawaited(engine?.resume().catchError((Object _) {}));
        }
      },
    );
  }
  final VaultService vault;
  final Future<VaultStore> Function({int? version})? openBrowserStore;

  bool get _requiresVaultUpgrade =>
      openBrowserStore != null &&
      (vault.store.isClosed ||
          vault.store.schemaVersion < kCurrentVaultDbVersion);

  Future<void> _prepareBrowserStore() async {
    if (_requiresVaultUpgrade) {
      await vault.upgradeStore(
        () => openBrowserStore!(version: kCurrentVaultDbVersion),
      );
    }
  }

  final SyncV2Transport Function() transport;
  final void Function(WebSyncEngine) createContainer;
  final void Function() disposeContainer;
  final void Function()? cancelTransport, candidateChanged, engineStateChanged;
  final String pairingOrigin;
  final V2WithdrawInvite? withdrawInvite;

  /// Si un sondeo del emparejamiento no termina en este tiempo, el intento
  /// acaba en [WebConnectFailure.network] en vez de quedarse colgado.
  final Duration pairingWatchdog;

  /// La cadencia de cada emparejamiento (las pruebas la acortan); por
  /// defecto 1-2 s con el presupuesto por invitación.
  final InvitePollPacer Function()? pairingPacer;

  /// El reloj del emparejamiento (caducidad del QR); las pruebas lo mueven.
  final DateTime Function()? pairingNow;

  /// El reloj monótono de las esperas de cada emparejamiento (las pruebas lo
  /// mueven; por defecto, un `Stopwatch` por QR).
  final Duration Function()? pairingElapsed;
  late final PendingQueue queue;
  late final WebSessionController session;
  WebSyncEngine? engine;
  WebPairingGuest? guest;
  WebGateView view = const WebGateLocked();
  Timer? _poll;
  int _run = 0;
  bool _disposed = false;
  int unsentChanges = 0;
  bool _useHere = false;
  Duration? nextPairingPoll;
  Future<void>? _pairingCheck;

  /// Fallos pasajeros seguidos que permiten conservar el mismo QR.
  int _pairingFailures = 0;
  static const _pairingFailureTolerance = 2;
  bool _damaged = false;
  int _viewRevision = 0;
  bool _hasFamilyContainer = false;
  WebFamilyAccess? _shownFamilyAccess;
  WebFamilyAccess _disconnectedFamilyAccess = WebFamilyAccess.legacy;
  String? _shownPersonId;
  Set<String> _shownHiddenPeople = const {};
  Set<String> _shownOpenedPeople = const {};

  /// Family access can be closed while the PIN session continues syncing.
  WebFamilyAccess get familyAccess =>
      engine?.familyAccess ?? _disconnectedFamilyAccess;

  String? get familyPersonId =>
      familyAccess == WebFamilyAccess.open ? engine?.ownPersonId : null;

  bool get hasFailedLocalSave => engine?.hasFailedLocalSave == true;

  /// Si hay un emparejamiento aprobado cuya identidad aún solo está en
  /// memoria: el móvil ya lo aprobó pero no se ha escrito en este ordenador
  /// (se elige el PIN, se guarda o la escritura no pudo empezar porque otra
  /// pestaña tiene el candado). Es independiente de la pantalla que se vea:
  /// recargar ahora perdería el alta. Acaba al escribirse (la puerta suelta el
  /// emparejamiento) o al cancelarlo.
  bool get enrollmentPending => guest?.joined != null;

  bool get persistenceDenied => vault.persistenceGranted == false;
  int get lastUnlockFailedAttempts => vault.lastUnlockFailedAttempts;

  void _publish(WebGateView next) {
    if (_disposed) return;
    _viewRevision++;
    view = next;
    notifyListeners();
  }

  Future<void> initialize() async {
    final state = await vault.store.read();
    if (_disposed) return;
    if (state.current == null && state.pending == null) {
      session.state = WebSessionState.sinIdentidad;
      await restartPairing();
    } else {
      unsentChanges = (state.pending ?? state.current)!.entries.length;
      _publish(WebGateUnlock());
    }
  }

  void _sessionChanged() {
    if (_disposed) return;
    switch (session.state) {
      case WebSessionState.abierta:
        _showFamilyAccess();
      case WebSessionState.bloqueada:
        unawaited(_recoverIdentity());
      case WebSessionState.otraPestana:
        _publish(WebGateOtherTab(timedOut: session.takeoverTimedOut));
      case WebSessionState.suspendida:
        _publish(const WebGateSuspended());
      case WebSessionState.desconectada:
        _publish(WebGateDisconnected(unsentChanges: unsentChanges));
      case WebSessionState.sinIdentidad:
        unawaited(_recoverIdentity());
        break;
      case WebSessionState.desbloqueando:
        break;
    }
  }

  void _createFamilyContainer(WebSyncEngine current) {
    createContainer(current);
    _hasFamilyContainer = true;
  }

  void _disposeFamilyContainer() {
    _hasFamilyContainer = false;
    disposeContainer();
  }

  void _showFamilyAccess() {
    final current = engine!;
    final access = current.familyAccess;
    final person = familyPersonId;
    final hidden = current.screenHiddenPeople;
    final opened = current.secrets.openedPeople;
    final restricted =
        !_shownHiddenPeople.containsAll(hidden) ||
        _shownOpenedPeople.difference(opened).any(
          (id) =>
              !current.isCommonV4 ||
              current.screenView?.livePeople.contains(id) != false,
        );
    _shownHiddenPeople = hidden;
    _shownOpenedPeople = opened;
    if (access == _shownFamilyAccess &&
        person == _shownPersonId &&
        !restricted &&
        (view is WebGateOpen ||
            view is WebGateLocked ||
            view is WebGateDisconnected)) {
      return;
    }
    final personChanged = _shownPersonId != null && person != _shownPersonId;
    _shownFamilyAccess = access;
    _shownPersonId = person;
    if (access == WebFamilyAccess.legacy || access == WebFamilyAccess.open) {
      if ((personChanged || restricted) && _hasFamilyContainer) {
        _disposeFamilyContainer();
      }
      if (!_hasFamilyContainer) _createFamilyContainer(current);
      _publish(const WebGateOpen());
    } else {
      _publish(const WebGateLocked());
      if (_hasFamilyContainer) _disposeFamilyContainer();
      if (access == WebFamilyAccess.rePair) {
        unawaited(_showRepair().catchError((Object _) {}));
      }
    }
  }

  Future<void> _showRepair() async {
    final generation = session.generation;
    final stored = await vault.store.read();
    if (!session.accept(generation) || familyAccess != WebFamilyAccess.rePair) {
      return;
    }
    unsentChanges = (stored.pending ?? stored.current)?.entries.length ?? 0;
    _publish(WebGateDisconnected(unsentChanges: unsentChanges));
  }

  /// The durable box, including a pending enrollment, decides recovery. An
  /// enrollment interrupted before its local write has no identity to unlock.
  Future<void> _recoverIdentity() async {
    final generation = session.generation;
    final revision = _viewRevision;
    if (vault.store.isClosed && openBrowserStore != null) {
      await vault.upgradeStore(() => openBrowserStore!());
      if (_disposed || generation != session.generation) return;
    }
    final stored = await vault.store.read();
    if (_disposed ||
        generation != session.generation ||
        revision != _viewRevision) {
      return;
    }
    if (stored.current == null && stored.pending == null) {
      session.state = WebSessionState.sinIdentidad;
      _publish(const WebGateConnectFailed(WebConnectFailure.network));
    } else {
      session.state = WebSessionState.bloqueada;
      // A damaged box stays damaged: do not loop back to a PIN that cannot work.
      _publish(_damaged ? const WebGateDamaged() : WebGateUnlock());
    }
  }

  void _cancelWork() {
    _run++;
    _pairingCheck = null;
    _pairingFailures = 0;
    _poll?.cancel();
    _poll = null;
    nextPairingPoll = null;
    guest?.cancel(withdrawInvite: withdrawInvite);
    guest = null;
    engine?.stop();
    engine = null;
    _shownFamilyAccess = null;
    _shownPersonId = null;
    _shownHiddenPeople = const {};
    _shownOpenedPeople = const {};
    cancelTransport?.call();
  }

  Future<T> _vaultAction<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on FormatException catch (e) {
      throw VaultDamagedException(e);
    } on SecretBoxAuthenticationError catch (e) {
      throw VaultDamagedException(e);
    }
  }

  Future<void> _openVault(Future<OpenVault> Function() open) async {
    await _vaultAction(open);
    if (openBrowserStore != null) {
      await session.withVaultStoreLease(
        () => WebVaultUpgradeCoordinator.markOpenVault(vault, queue),
      );
    }
    await _prepareEngine();
  }

  Future<void> _prepareEngine() async {
    final captured = session.generation;
    var lastCandidateRevision = 0;
    late final WebSyncEngine next;
    next = WebSyncEngine(
      transport: transport(),
      isVisible: () => session.visible,
      vault: vault,
      queue: queue,
      onChanged: () {
        if (!session.accept(captured)) return;
        // M4: the idle lock follows the surprises as soon as they open. On
        // every change, without a remembered flag that could outlive a lock
        // (final review, B2).
        session.secretsChanged();
        if (!session.accept(captured)) return;
        if (session.state == WebSessionState.abierta) _showFamilyAccess();
        final revision = next.candidateRevision;
        final changed = revision != lastCandidateRevision;
        lastCandidateRevision = revision;
        if (_hasFamilyContainer) {
          engineStateChanged?.call();
          if (changed) candidateChanged?.call();
        }
      },
      onDisconnected: () {
        if (_disposed || captured != session.generation) return;
        _disconnectedFamilyAccess = engine!.familyAccess;
        session.disconnect();
        unawaited(_retained());
      },
    );
    _disconnectedFamilyAccess = WebFamilyAccess.legacy;
    engine = next;
    try {
      await next.sync();
    } on SyncTransportException {
      if (!next.isCommonV4) rethrow;
    } on EnvelopeException {
      if (!next.isCommonV4) rethrow;
    }
    if (captured != session.generation || vault.status != VaultStatus.open) {
      next.stop();
      throw StateError('Web session invalidated');
    }
  }

  Future<void> _retained({bool confirmErase = false}) async {
    final run = _run;
    final state = await vault.store.read();
    if (_disposed || run != _run) return;
    unsentChanges = (state.pending ?? state.current)?.entries.length ?? 0;
    _publish(
      WebGateDisconnected(
        unsentChanges: unsentChanges,
        confirmErase: confirmErase,
      ),
    );
  }

  void _startEngine() {
    final current = engine;
    if (current != null && session.state == WebSessionState.abierta) {
      unawaited(current.start(afterUnlock: true).catchError((Object _) {}));
    }
  }

  @override
  Future<void> submitPin(String pin) async {
    try {
      await session.unlock(pin, useHere: _useHere && !_requiresVaultUpgrade);
      _useHere = false;
      _startEngine();
    } on GuardException catch (e) {
      _guardError(e);
    } on VaultDamagedException {
      _damaged = true;
      _publish(const WebGateDamaged());
    } on SyncTransportException catch (e) {
      if (view is WebGateDisconnected) return;
      // Neither route reached the guard (ADR 0014): say so instead of clearing
      // the form in silence. The unlock is not retried on its own: its outcome
      // on the server is uncertain.
      _publish(
        e.failure == SyncFailure.network
            ? WebGateUnlock(takeover: _useHere, connectionError: true)
            : WebGateUnlock(),
      );
    } catch (_) {
      if (view is! WebGateDisconnected) _publish(WebGateUnlock());
    }
  }

  void _guardError(GuardException e) {
    if (e.disconnected) {
      vault.disconnect();
      session.disconnect();
      unawaited(_retained());
    } else if (e.failure == GuardFailure.suspended) {
      session.lock(next: WebSessionState.suspendida);
      session.state = WebSessionState.suspendida;
      _publish(const WebGateSuspended());
    } else {
      _publish(
        WebGateUnlock(
          takeover: _useHere,
          wrongPin: e.failure == GuardFailure.wrongPin,
          serverUnavailable: e.failure == GuardFailure.serverUnavailable,
          attemptsLeft: e.left,
          retryAfter: e.retryAfter,
        ),
      );
    }
  }

  @override
  Future<void> useHere() async {
    // Ask for the PIN afresh; no PIN is retained. The other tab is only asked
    // to let go after the guard accepts the PIN.
    if (session.state == WebSessionState.desconectada) {
      await _retained();
      return;
    }
    if (session.state == WebSessionState.sinIdentidad) {
      await restartPairing();
      return;
    }
    _useHere = !_requiresVaultUpgrade;
    _publish(WebGateUnlock(takeover: _useHere));
  }

  /// Gives up the wait for the other tab: back to "open in another tab".
  @override
  Future<void> cancelTakeover() async => session.cancelTakeover();

  @override
  Future<void> retry() async => _publish(WebGateUnlock());

  @override
  Future<void> restartPairing() async {
    if (vault.status == VaultStatus.open) {
      throw const WebOperationException('pairWhileOpen');
    }
    final existing = await vault.store.read();
    // Retained actions must never silently cross into a new family/identity.
    if (existing.current != null || existing.pending != null) {
      if (session.state == WebSessionState.desconectada) {
        await _retained();
      } else {
        session.state = WebSessionState.bloqueada;
        _publish(WebGateUnlock());
      }
      return;
    }
    _cancelWork();
    final run = _run;
    final next = await WebPairingGuest.create(
      transport: transport(),
      now: pairingNow,
      pacer: pairingPacer?.call(),
      elapsed: pairingElapsed,
    );
    if (_disposed || run != _run) {
      next.cancel();
      return;
    }
    guest = next;
    session.state = WebSessionState.sinIdentidad;
    _publish(WebGateConnect(url: next.qr.url(origin: pairingOrigin)));
    _schedule(run);
  }

  /// Programa el siguiente sondeo. [limited] aplica la espera de un 429 o
  /// de un fallo pasajero con [retryAfter]. [soon] pide el primer turno.
  void _schedule(
    int run, {
    bool limited = false,
    bool rateLimited = false,
    Duration? retryAfter,
    bool soon = false,
  }) {
    final next = guest;
    if (next == null || _disposed || run != _run) return;
    final pacer = next.pacer;
    Duration wait;
    if (rateLimited) {
      // Un 429 conserva su tope de 60 s aunque el código ya esté confirmado.
      wait = pacer.limited(retryAfter);
    } else if (next.confirmed && retryAfter != null) {
      wait = pacer.defer(retryAfter);
    } else if (limited) {
      wait = pacer.limited(retryAfter);
    } else {
      wait = soon ? pacer.soon() : next.pollDelay;
    }
    // Nunca más allá de la vida del QR: al acabarse, el siguiente sondeo
    // dice «caducado» en vez de esperar a un 429 largo.
    final left = next.remainingLifetime + const Duration(milliseconds: 10);
    if (wait > left) wait = left;
    _poll?.cancel();
    nextPairingPoll = wait;
    _poll = Timer(wait, () => _tick(run));
  }

  /// Lo que hace el temporizador: nunca deja un error suelto, y si ya hay un
  /// sondeo en marcha no lanza otro (ese programa el siguiente).
  void _tick(int run) {
    if (_disposed || run != _run || _pairingCheck != null) return;
    unawaited(
      checkPairing().catchError((Object _) {
        _pairingFailed(run, WebConnectFailure.rejected);
      }),
    );
  }

  /// Exposed for deterministic integration checks; production polls every
  /// 1–2 s with jitter. With a poll already running it waits for it and then
  /// polls again, so a caller always sees a poll that started after the call.
  Future<void> checkPairing() async {
    final running = _pairingCheck;
    if (running != null) {
      await running;
      if (_disposed) return;
    }
    final next = guest;
    if (next == null || _pairingCheck != null) return;
    final check = _check(next, _run);
    _pairingCheck = check;
    try {
      await check;
    } finally {
      if (identical(_pairingCheck, check)) _pairingCheck = null;
    }
  }

  Future<void> _check(WebPairingGuest next, int run) async {
    _poll?.cancel();
    _poll = null;
    // Mientras se compara solo se mira si el móvil sigue ahí: un corte o un
    // vigilante sueltos no deben tirar el emparejamiento.
    final comparing = next.comparing;
    bool tolerated({bool networkFailure = false, Duration? retryAfter}) {
      if ((!comparing && !networkFailure) ||
          _pairingFailures >= _pairingFailureTolerance) {
        return false;
      }
      _pairingFailures++;
      _schedule(run, limited: retryAfter != null, retryAfter: retryAfter);
      return true;
    }

    try {
      await next.poll().timeout(pairingWatchdog);
      if (_disposed || run != _run) return;
      _pairingFailures = 0;
      next.pacer.succeeded();
      if (next.joined != null) {
        if (view is! WebGateChoosePin) {
          _publish(WebGateChoosePin(personName: next.personName));
        }
        return;
      }
      _publishComparing(next);
      _schedule(run);
    } on TimeoutException {
      if (_disposed || run != _run || tolerated()) return;
      _pairingFailed(run, WebConnectFailure.network);
    } on InviteGoneException {
      _gone(run, next);
    } on PairingV2VersionMismatchException {
      // 1.0.7: el móvil tiene una versión anterior de la aplicación (su oferta
      // no lleva el protocolo de deseos) o al revés: no es un código distinto.
      _pairingFailed(run, WebConnectFailure.outdated);
    } on PairingException {
      _pairingFailed(run, WebConnectFailure.codeMismatch);
    } on UnconfirmedWorkerError catch (e) {
      _schedule(run, limited: e.retryAfter != null, retryAfter: e.retryAfter);
    } on SyncTransportException catch (e) {
      if (_disposed || run != _run) return;
      final transient =
          e.failure == SyncFailure.network || e.failure == SyncFailure.server;
      if (e.failure == SyncFailure.rateLimited ||
          (transient && next.confirmed && e.retryAfter != null)) {
        _schedule(
          run,
          limited: true,
          rateLimited: e.failure == SyncFailure.rateLimited,
          retryAfter: e.retryAfter,
        );
      } else if (e.failure == SyncFailure.unauthorized) {
        // 401/410 on the public invitation routes: it is no longer usable.
        _gone(run, next);
      } else if (transient &&
          tolerated(networkFailure: true, retryAfter: e.retryAfter)) {
        // El siguiente sondeo conserva el QR y la respuesta que ya se envió.
      } else {
        _pairingFailed(run, WebConnectFailure.network);
      }
    } catch (_) {
      _pairingFailed(run, WebConnectFailure.rejected);
    }
  }

  /// The invitation is gone: before the QR's lifetime the phone cancelled or
  /// deleted it; after it, it expired.
  void _gone(int run, WebPairingGuest next) => _pairingFailed(
    run,
    next.expired ? WebConnectFailure.expired : WebConnectFailure.cancelled,
  );

  /// Publishes the comparison only when it changes: once confirmed, the same
  /// code is never shown unconfirmed again.
  void _publishComparing(WebPairingGuest next) {
    final code = next.code;
    if (code == null) return;
    final current = view;
    final confirmed =
        next.confirmed ||
        (current is WebGateComparing &&
            current.code == code &&
            current.confirmed);
    if (current is WebGateComparing &&
        current.code == code &&
        current.confirmed == confirmed) {
      return;
    }
    _publish(WebGateComparing(code: code, confirmed: confirmed));
  }

  void _pairingFailed(int run, WebConnectFailure reason) {
    if (_disposed || run != _run) return;
    _cancelWork();
    _publish(WebGateConnectFailed(reason));
  }

  /// Existing comparison pane receives these callbacks. Approval alone never
  /// substitutes for the browser user's explicit numeric comparison.
  ///
  /// Returns at once: the confirmed comparison is published before it
  /// returns, and the approval is collected by the scheduled polls.
  Future<void> confirmCode() async {
    final next = guest;
    final run = _run;
    // Pulsar otra vez no cambia nada: ni la espera ya programada (que puede
    // ser la de un 429) ni el estado publicado.
    if (next == null || next.confirmed) return;
    try {
      next.confirmCode();
    } on InviteGoneException {
      _gone(run, next);
      return;
    } on PairingException {
      // No code yet (or cancelled): nothing to confirm.
      return;
    }
    _publishComparing(next);
    _schedule(run, soon: true);
  }

  Future<void> rejectCode() async =>
      _pairingFailed(_run, WebConnectFailure.codeMismatch);
  @override
  Future<void> choosePin(String pin) async {
    final next = guest;
    if (next?.joined == null) return;
    try {
      await session.enroll(pin, (value) async {
        await next!.enroll(vault, value);
        if (openBrowserStore != null) {
          await session.withVaultStoreLease(
            () => WebVaultUpgradeCoordinator.markOpenVault(vault, queue),
          );
        }
        await _prepareEngine();
      });
      if (session.state == WebSessionState.abierta) {
        guest = null;
        _startEngine();
      }
    } on GuardException catch (e) {
      await _recoverIdentity();
      if (session.state != WebSessionState.sinIdentidad) _guardError(e);
    } catch (_) {
      await _recoverIdentity();
    }
  }

  @override
  Future<void> reconnect() async {
    // The existing erase action includes explicit confirmation. Reconnecting
    // must never silently erase or move retained changes to a new identity.
    if (session.state == WebSessionState.abierta &&
        (familyAccess == WebFamilyAccess.rePair ||
            familyAccess == WebFamilyAccess.revoked)) {
      _disconnectedFamilyAccess = familyAccess;
      session.disconnect();
      await _retained(confirmErase: true);
      return;
    }
    _publish(
      WebGateDisconnected(unsentChanges: unsentChanges, confirmErase: true),
    );
  }

  @override
  Future<void> eraseComputer() async {
    final generation = session.generation;
    // A disconnected/locked tab has no session lease. Erasure still needs the
    // same Web Lock, so it cannot race another tab's queue or PIN transaction.
    final lease = await session.platform.acquire();
    if (_disposed || generation != session.generation) {
      await lease?.release();
      return;
    }
    if (lease == null) {
      _publish(const WebGateOtherTab());
      return;
    }
    try {
      _cancelWork();
      disposeContainer();
      await vault.forget(localOnly: true);
      session.state = WebSessionState.sinIdentidad;
      unsentChanges = 0;
      _disconnectedFamilyAccess = WebFamilyAccess.legacy;
      _damaged = false;
    } finally {
      await lease.release();
    }
    if (!_disposed) await restartPairing();
  }

  @override
  Future<void> lock() async {
    session.lock();
    await _recoverIdentity();
  }

  @override
  Future<WebPinChangeResult> changePin(String current, String next) async {
    if (session.state != WebSessionState.abierta) {
      return WebPinChangeResult.failed;
    }
    try {
      await vault.unlock(current);
      await vault.changePin(next);
      return WebPinChangeResult.changed;
    } on GuardException catch (e) {
      if (e.failure == GuardFailure.wrongPin) {
        return WebPinChangeResult.wrongCurrent;
      }
      if (vault.status != VaultStatus.open) {
        session.lock();
        await _recoverIdentity();
      }
      if (e.disconnected || e.failure == GuardFailure.suspended) _guardError(e);
      return WebPinChangeResult.failed;
    } catch (_) {
      if (vault.status != VaultStatus.open) {
        session.lock();
        await _recoverIdentity();
      }
      return WebPinChangeResult.failed;
    }
  }

  @override
  Future<void> forgetComputer() async {
    // Self-revocation closes the socket before HTTP can complete. Stop its
    // subscription first, without invalidating the vault or releasing the lease.
    _publish(const WebGateLocked());
    engine?.stop();
    engine = null;
    _disposeFamilyContainer();
    try {
      await vault.forget();
    } catch (_) {
      session.lock();
      await _recoverIdentity();
      rethrow;
    }
    session.lock(next: WebSessionState.sinIdentidad);
    session.state = WebSessionState.sinIdentidad;
    await restartPairing();
  }

  Future<void> close() async {
    _disposed = true;
    _cancelWork();
    await session.dispose();
    super.dispose();
  }
}
