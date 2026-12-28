import 'dart:async';

import '../data/guard_client.dart';
import 'web_session_platform.dart';

enum WebSessionState {
  sinIdentidad,
  bloqueada,
  desbloqueando,
  abierta,
  suspendida,
  desconectada,
  otraPestana,
}

/// How long "use here" waits for the other tab to let go of the exclusive lock
/// before giving up: a frozen tab can keep the Web Lock for ever.
const Duration kWebTakeoverWait = Duration(seconds: 20);

/// Idle time before an open web session locks.
const Duration kWebIdleLock = Duration(minutes: 15);

/// Idle time before it locks while surprises are open (1.0.6, ADR 0009):
/// the shared family computer is the realistic threat.
const Duration kWebSecretsIdleLock = Duration(minutes: 5);

abstract interface class SessionClock {
  DateTime now();
  void Function() schedule(Duration delay, void Function() callback);
}

class RealSessionClock implements SessionClock {
  @override
  DateTime now() => DateTime.now();
  @override
  void Function() schedule(Duration delay, void Function() callback) {
    final timer = Timer(delay, callback);
    return timer.cancel;
  }
}

/// Content is covered synchronously, then cancellation and invalidation happen,
/// then the injected session container is disposed. Callbacks from HTTP, socket
/// and crypto must use [accept] or [guardCallback].
class WebSessionController {
  WebSessionController({
    required this.platform,
    required this.cover,
    required this.cancelWork,
    required this.disposeContainer,
    required this.lockVault,
    required this.unlockVault,
    required this.prepareTakeoverUnlock,
    required this.createContainer,
    SessionClock? clock,
    bool hasIdentity = true,
    this.prepareStore,
    this.onStateChanged,
    this.onTakeoverWait,
    this.onTakeoverGranted,
    this.onVisible,
    this.onHidden,
    this.onOnline,
    this.secretsOpen,
    this.pendingLocalSaves,
    this.hasFailedLocalSave,
    this.pendingVaultWork,
  }) : clock = clock ?? RealSessionClock(),
       state = hasIdentity
           ? WebSessionState.bloqueada
           : WebSessionState.sinIdentidad {
    _hidden = platform.hidden;
    if (_hidden) _hiddenAt = this.clock.now();
    _lifecycle = platform.lifecycle.listen(_onLifecycle);
    _takeovers = platform.takeoverRequests.listen((isPending) async {
      final lease = _lease;
      if (lease != null && await isPending() && identical(lease, _lease)) {
        while (identical(lease, _lease)) {
          final saving = pendingLocalSaves?.call();
          if (saving == null) {
            if (hasFailedLocalSave?.call() != true) lock();
            return;
          }
          await saving;
          if (!await isPending()) return;
        }
      }
    });
  }
  final SessionPlatform platform;
  final Future<void> Function()? prepareStore;
  final Future<void>? Function()? pendingLocalSaves;
  final bool Function()? hasFailedLocalSave;
  final Future<void>? Function()? pendingVaultWork;
  Future<void>? _preparingStore;
  Future<void>? _releasingLease;
  final void Function()? onStateChanged;

  /// Called when a takeover starts waiting for the other tab's lock, with the
  /// longest it will wait.
  final void Function(Duration limit)? onTakeoverWait;
  final void Function()? onTakeoverGranted;

  /// Called after visibility deadlines have been checked, only if still open.
  final void Function()? onVisible;
  final void Function()? onHidden;
  final void Function()? onOnline;

  /// Whether surprises are open in this session (1.0.6, ADR 0009): then the
  /// idle lock is [kWebSecretsIdleLock] instead of [kWebIdleLock].
  final bool Function()? secretsOpen;
  final SessionClock clock;

  Duration get _idleLimit =>
      secretsOpen?.call() == true ? kWebSecretsIdleLock : kWebIdleLock;
  final void Function() cover,
      cancelWork,
      disposeContainer,
      lockVault,
      createContainer;
  final Future<void> Function(String pin) unlockVault;
  final Future<Future<void> Function()> Function(String pin)
  prepareTakeoverUnlock;
  WebSessionState state;
  int generation = 0;
  bool _disposed = false;

  /// The last takeover gave up because the other tab never let go.
  bool takeoverTimedOut = false;
  void Function(bool timedOut)? _stopTakeover;
  SessionLease? _lease;
  late final StreamSubscription<SessionLifecycle> _lifecycle;
  late final StreamSubscription<Future<bool> Function()> _takeovers;
  void Function()? _timer;
  DateTime? _lastUse, _hiddenAt;
  bool _hidden = false;

  bool get visible => !_hidden && !platform.hidden;

  bool accept(int capturedGeneration) =>
      !_disposed &&
      capturedGeneration == generation &&
      state == WebSessionState.abierta;
  void Function(T) guardCallback<T>(void Function(T) callback) {
    final captured = generation;
    return (value) {
      if (accept(captured)) callback(value);
    };
  }

  /// `useHere` requests a takeover and queues for the real exclusive lock.
  /// Receiving a broadcast alone never grants access to the vault.
  Future<void> unlock(String pin, {bool useHere = false}) =>
      _open(pin, useHere: useHere);

  /// Keeps the lease through an IndexedDB upgrade or its marker transaction,
  /// including when a lifecycle event covers and locks the session mid-write.
  Future<T> withVaultStoreLease<T>(Future<T> Function() action) async {
    if (_lease == null) throw StateError('Vault store lease unavailable');
    final work = action();
    final completion = _preparingStore = work.then<void>(
      (_) {},
      onError: (Object _) {},
    );
    try {
      return await work;
    } finally {
      if (identical(_preparingStore, completion)) _preparingStore = null;
    }
  }

  /// Enrollment must take the same exclusive lock as unlocking, before any
  /// guard or IndexedDB write. It remains cancelable by lifecycle deadlines.
  Future<void> enroll(String pin, Future<void> Function(String) action) =>
      _open(pin, enrollment: action);

  Future<void> _open(
    String pin, {
    bool useHere = false,
    Future<void> Function(String)? enrollment,
  }) async {
    if (_disposed ||
        state == WebSessionState.desbloqueando ||
        state == WebSessionState.abierta) {
      return;
    }
    if (state == WebSessionState.desconectada ||
        state == WebSessionState.sinIdentidad && enrollment == null) {
      return;
    }
    state = WebSessionState.desbloqueando;
    final captured = ++generation;
    _lastUse = null;
    takeoverTimedOut = false;
    if (_hidden) _hiddenAt ??= clock.now();
    _arm();
    try {
      SessionLease? lease;
      var timedOut = false;
      Future<void> Function() openVault = () =>
          (enrollment ?? unlockVault)(pin);
      if (useHere) {
        openVault = await prepareTakeoverUnlock(pin);
        if (_disposed || captured != generation) return;
        if (_expired()) {
          lock();
          return;
        }
        final outcome = await _waitForLock();
        lease = outcome.lease;
        timedOut = outcome.timedOut;
      } else {
        lease = await platform.acquire();
      }
      if (_disposed || captured != generation) {
        await lease?.release();
        return;
      }
      if (_expired()) {
        await lease?.release();
        lock();
        return;
      }
      if (lease == null) {
        takeoverTimedOut = timedOut;
        state = WebSessionState.otraPestana;
        _timer?.call();
        onStateChanged?.call();
        return;
      }
      _lease = lease;
      if (useHere) onTakeoverGranted?.call();
      if (_disposed || captured != generation) return;
      final prepare = prepareStore;
      if (prepare != null) {
        await withVaultStoreLease(prepare);
        if (_disposed || captured != generation) return;
      }
      await openVault();
      if (_disposed || captured != generation) return;
      if (_expired()) {
        lock();
        return;
      }
      createContainer();
      state = WebSessionState.abierta;
      _lastUse = clock.now();
      _arm();
      onStateChanged?.call();
    } catch (e) {
      if (_disposed || captured != generation) return;
      lock();
      if (e is GuardException) {
        if (e.disconnected) state = WebSessionState.desconectada;
        if (e.failure == GuardFailure.suspended) {
          state = WebSessionState.suspendida;
        }
      }
      onStateChanged?.call();
      rethrow;
    }
  }

  /// Waits for the exclusive lock, at most [kWebTakeoverWait] and until
  /// [cancelTakeover]. A lock granted after giving up is released at once, so
  /// it never leaves this tab holding the vault.
  Future<({SessionLease? lease, bool timedOut})> _waitForLock() async {
    final request = platform.requestTakeover(kWebTakeoverWait);
    final stop = Completer<bool>();
    final deadline = clock.now().add(kWebTakeoverWait);
    void abort(bool timedOut) {
      if (stop.isCompleted) return;
      stop.complete(timedOut);
      request.abort();
    }

    _stopTakeover = abort;
    final cancelTimer = clock.schedule(kWebTakeoverWait, () => abort(true));
    try {
      onTakeoverWait?.call(kWebTakeoverWait);
      final first = await Future.any<Object?>([
        request.granted.then<Object?>((lease) => (lease,)),
        stop.future,
      ]);
      if (!clock.now().isBefore(deadline)) abort(true);
      if (!stop.isCompleted && first is (SessionLease?,)) {
        return (lease: first.$1, timedOut: false);
      }
      unawaited(
        request.granted.then<void>(
          (lease) => lease?.release(),
          onError: (_) {},
        ),
      );
      return (lease: null, timedOut: await stop.future);
    } finally {
      cancelTimer();
      if (identical(_stopTakeover, abort)) _stopTakeover = null;
    }
  }

  /// Gives up a takeover that is still waiting for the other tab: this tab
  /// goes back to "open in another tab" and no lock is kept.
  void cancelTakeover() => _stopTakeover?.call(false);

  /// Whether the lock running right now was set off by a press or a key, which
  /// Flutter may still be turning into a tap on the screen being closed.
  bool get lockingOnInput => _lockingOnInput;
  bool _lockingOnInput = false;

  void activity() {
    if (state != WebSessionState.abierta || _hidden) return;
    if (_expired()) {
      _lockingOnInput = true;
      try {
        lock();
      } finally {
        _lockingOnInput = false;
      }
      return;
    }
    _lastUse = clock.now();
    _arm();
  }

  /// The surprises opened or closed (M4 of the security review): the idle
  /// deadline is recomputed at once, so a session that showed surprises a few
  /// seconds after unlocking still locks at [kWebSecretsIdleLock].
  void secretsChanged() {
    if (!_active) return;
    if (_expired()) {
      lock();
    } else {
      _arm();
    }
  }

  bool _expired() {
    final now = clock.now();
    return (_lastUse != null && now.difference(_lastUse!) >= _idleLimit) ||
        (_hiddenAt != null &&
            now.difference(_hiddenAt!) >= const Duration(minutes: 5));
  }

  bool get _active =>
      state == WebSessionState.abierta ||
      state == WebSessionState.desbloqueando;

  void _arm() {
    _timer?.call();
    if (!_active) return;
    final now = clock.now();
    DateTime? deadline = _lastUse?.add(_idleLimit);
    if (_hiddenAt != null) {
      final hiddenDeadline = _hiddenAt!.add(const Duration(minutes: 5));
      if (deadline == null || hiddenDeadline.isBefore(deadline)) {
        deadline = hiddenDeadline;
      }
    }
    if (deadline == null) return;
    final captured = generation;
    _timer = clock.schedule(deadline.difference(now), () {
      if (_disposed || captured != generation || !_active) return;
      if (_expired()) {
        lock();
      } else {
        _arm();
      }
    });
  }

  void _onLifecycle(SessionLifecycle event) {
    switch (event) {
      case SessionLifecycle.online:
        if (state == WebSessionState.abierta && visible) onOnline?.call();
      case SessionLifecycle.pagehide:
      case SessionLifecycle.pageshow:
      case SessionLifecycle.pageshowPersisted:
        lock();
      case SessionLifecycle.hidden:
        _hidden = true;
        _hiddenAt ??= clock.now();
        if (state == WebSessionState.abierta) onHidden?.call();
        if (_active) {
          if (_expired()) {
            lock();
          } else {
            _arm();
          }
        }
      case SessionLifecycle.visible:
        final wasHidden = _hidden;
        _hidden = false;
        if (_active && _expired()) {
          lock();
        }
        _hiddenAt = null;
        _arm();
        if (wasHidden && state == WebSessionState.abierta) onVisible?.call();
      case SessionLifecycle.activity:
        activity();
    }
  }

  void lock({WebSessionState next = WebSessionState.bloqueada}) {
    if (_disposed) return;
    cover();
    cancelTakeover();
    // All cleanup still runs if one integration hook fails.
    try {
      cancelWork();
    } finally {
      generation++;
      _timer?.call();
      _timer = null;
      try {
        lockVault();
      } finally {
        try {
          disposeContainer();
        } finally {
          final lease = _lease;
          _lease = null;
          if (lease != null) {
            final preparing = _preparingStore;
            final writing = pendingVaultWork?.call();
            final pending = [?preparing, ?writing];
            _releasingLease = pending.isEmpty
                ? lease.release()
                : Future.wait(pending)
                      .whenComplete(lease.release)
                      .then<void>((_) {}, onError: (Object _) {});
            unawaited(_releasingLease);
          }
          if (state != WebSessionState.sinIdentidad &&
              state != WebSessionState.desconectada &&
              state != WebSessionState.suspendida) {
            state = next;
          }
          onStateChanged?.call();
        }
      }
    }
  }

  void disconnect() {
    lock(next: WebSessionState.desconectada);
    state = WebSessionState.desconectada;
  }

  Future<void> dispose() async {
    lock();
    _disposed = true;
    await _lifecycle.cancel();
    await _takeovers.cancel();
    await _releasingLease;
    await platform.dispose();
  }
}
