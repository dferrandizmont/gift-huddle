import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'web_session_platform.dart';

SessionPlatform createSessionPlatform(String name, {web.LockManager? locks}) =>
    _BrowserSessionPlatform(name, locks: locks);

class _Lease implements SessionLease {
  _Lease(this.hold, this.released);
  final Completer<JSAny?> hold;
  final Future<JSAny?> released;
  @override
  Future<void> release() async {
    if (!hold.isCompleted) hold.complete(null);
    await released;
  }
}

class _Takeover implements SessionTakeover {
  final controller = web.AbortController();
  _Lease? marker;
  @override
  late final Future<SessionLease?> granted;

  @override
  void abort() {
    controller.abort();
    unawaited(marker?.release());
  }
}

class _BrowserSessionPlatform implements SessionPlatform {
  _BrowserSessionPlatform(this.name, {web.LockManager? locks})
    : locks = locks ?? web.window.navigator.locks,
      channel = web.BroadcastChannel(name) {
    void listen(
      web.EventTarget target,
      String name,
      void Function(web.Event) callback,
    ) {
      final listener = callback.toJS;
      target.addEventListener(name, listener);
      _remove.add(() => target.removeEventListener(name, listener));
    }

    listen(
      web.document,
      'visibilitychange',
      (_) => _life.add(
        web.document.hidden
            ? SessionLifecycle.hidden
            : SessionLifecycle.visible,
      ),
    );
    listen(web.window, 'pagehide', (_) => _life.add(SessionLifecycle.pagehide));
    listen(web.window, 'online', (_) => _life.add(SessionLifecycle.online));
    listen(
      web.window,
      'pageshow',
      (event) => _life.add(
        (event as web.PageTransitionEvent).persisted
            ? SessionLifecycle.pageshowPersisted
            : SessionLifecycle.pageshow,
      ),
    );
    for (final event in ['pointerdown', 'keydown', 'input', 'wheel']) {
      listen(web.document, event, (_) => _life.add(SessionLifecycle.activity));
    }
    listen(channel, 'message', (event) {
      final data = (event as web.MessageEvent).data;
      if (!data.isA<JSString>()) return;
      final parts = (data as JSString).toDart.split(':');
      if (parts.length != 3 || parts[0] != 'use-here') return;
      final deadline = int.tryParse(parts[1]);
      if (deadline == null) return;
      final marker = _markerName(parts[2]);
      _takeover.add(() => _isPending(marker, deadline));
    });
  }
  final String name;
  final web.LockManager locks;
  final web.BroadcastChannel channel;
  final _life = StreamController<SessionLifecycle>.broadcast(sync: true);
  final _takeover = StreamController<Future<bool> Function()>.broadcast(
    sync: true,
  );
  final _remove = <void Function()>[];
  final _requests = <web.AbortController>{};
  final _leases = <_Lease>{};
  bool _disposed = false;
  @override
  bool get hidden => web.document.hidden;
  @override
  Stream<SessionLifecycle> get lifecycle => _life.stream;
  @override
  Stream<Future<bool> Function()> get takeoverRequests => _takeover.stream;

  String _markerName(String id) => '$name:takeover:$id';

  Future<bool> _isPending(String marker, int deadline) async {
    bool expired() => DateTime.now().millisecondsSinceEpoch >= deadline;
    if (_disposed || expired()) return false;
    try {
      final snapshot = await locks.query().toDart;
      if (_disposed || expired()) return false;
      return snapshot.held.toDart.any(
        (held) =>
            held.name == marker &&
            snapshot.pending.toDart.any(
              (pending) =>
                  pending.name == name && pending.clientId == held.clientId,
            ),
      );
    } on Object {
      return false;
    }
  }

  @override
  SessionTakeover requestTakeover(Duration limit) {
    final request = _Takeover();
    final id = web.window.crypto.randomUUID();
    final deadline = DateTime.now().add(limit).millisecondsSinceEpoch;
    request.granted = _queueTakeover(request, id, deadline);
    return request;
  }

  Future<SessionLease?> _queueTakeover(
    _Takeover request,
    String id,
    int deadline,
  ) async {
    // The marker is browser-owned and vanishes on abort or tab close. A
    // queued broadcast alone cannot ask the owner to close its editor.
    final marker = await _acquire(_markerName(id));
    if (marker == null) return null;
    request.marker = marker;
    try {
      if (_disposed || request.controller.signal.aborted) return null;
      final acquiring = _acquire(name, abort: request.controller);
      channel.postMessage('use-here:$deadline:$id'.toJS);
      return await acquiring;
    } finally {
      unawaited(marker.release());
    }
  }

  @override
  Future<SessionLease?> acquire() => _acquire(name);

  Future<_Lease?> _acquire(
    String lockName, {
    web.AbortController? abort,
  }) async {
    if (_disposed) throw StateError('Platform disposed');
    final granted = Completer<_Lease?>();
    final hold = Completer<JSAny?>();
    if (abort != null) _requests.add(abort);
    late Future<JSAny?> released;
    _Lease? acquired;
    released = locks
        .request(
          lockName,
          abort != null
              ? web.LockOptions(signal: abort.signal)
              : web.LockOptions(ifAvailable: true),
          ((web.Lock? lock) {
            _requests.remove(abort);
            if (lock == null || _disposed || abort?.signal.aborted == true) {
              granted.complete(null);
              return Future<JSAny?>.value(null).toJS;
            }
            final lease = _Lease(hold, released);
            acquired = lease;
            _leases.add(lease);
            granted.complete(lease);
            return hold.future.toJS;
          }).toJS,
        )
        .toDart;
    unawaited(
      released.then(
        (_) {
          _requests.remove(abort);
          _leases.remove(acquired);
        },
        onError: (Object error) {
          _requests.remove(abort);
          if (!granted.isCompleted) {
            if (abort?.signal.aborted == true) {
              granted.complete(null);
            } else {
              granted.completeError(StateError('Web Lock unavailable'));
            }
          }
        },
      ),
    );
    return granted.future;
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    for (final remove in _remove) {
      remove();
    }
    for (final abort in _requests.toList()) {
      abort.abort();
    }
    for (final lease in _leases.toList()) {
      await lease.release();
    }
    channel.close();
    await _life.close();
    await _takeover.close();
  }
}
