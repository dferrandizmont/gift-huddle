import 'web_session_platform_stub.dart'
    if (dart.library.js_interop) 'web_session_platform_web.dart'
    as platform;

enum SessionLifecycle {
  hidden,
  visible,
  pagehide,
  pageshow,
  pageshowPersisted,
  activity,
  online,
}

abstract interface class SessionLease {
  /// Completes only once the exclusive lock really has been released.
  Future<void> release();
}

abstract interface class SessionTakeover {
  /// The exclusive vault lock, or null if the request was aborted.
  Future<SessionLease?> get granted;

  /// Cancels the pending lock request and withdraws the takeover notice.
  void abort();
}

abstract interface class SessionPlatform {
  bool get hidden;
  Stream<SessionLifecycle> get lifecycle;

  /// Each notice can be checked against the current browser lock queue.
  Stream<Future<bool> Function()> get takeoverRequests;
  Future<SessionLease?> acquire();
  SessionTakeover requestTakeover(Duration limit);
  Future<void> dispose();
}

SessionPlatform createSessionPlatform({String name = 'gift-huddle-vault'}) =>
    platform.createSessionPlatform(name);
