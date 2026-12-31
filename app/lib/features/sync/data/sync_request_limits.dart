import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/platform/monotonic.dart';
import '../../../core/prefs/family_preferences.dart';
import '../../../core/prefs/shared_preferences_provider.dart';
import 'sync_transport.dart';
import 'sync_transport_common.dart';
import 'sync_transport_v2.dart';

final syncRequestLimitsProvider = Provider<SyncRequestLimits>((ref) {
  return SyncRequestLimits(
    ref.watch(sharedPreferencesProvider),
    ref.watch(monotonicNowProvider),
  );
});

enum _Route { read, write, departure, erasure, invitation, recovery }

/// A shared write pause still allows independent reads and departure.
class SyncWriteRateLimited extends SyncTransportException {
  const SyncWriteRateLimited(Duration wait, {this.alreadyStored = false})
    : super(SyncFailure.rateLimited, 'rate_limited', retryAfter: wait);

  final bool alreadyStored;
}

/// The Worker uses the same 429 for list, network and global quotas. Share
/// ambiguous waits between groups, within the category that was refused.
class SyncRequestLimits {
  SyncRequestLimits(this._prefs, this._elapsed);

  final SharedPreferences _prefs;
  final MonotonicNow _elapsed;
  final _deadlines = <_Route, Duration>{};
  final _familyDeadlines =
      <String, ({String saved, int wall, Duration until})>{};
  final _failures = <_Route, int>{};
  final _managed = Expando<SyncV2Client>();

  static String _key(_Route route) => 'sync.installationLimit.${route.name}';

  static _Route _category(
    String method,
    Uri uri,
    Object? body, {
    bool departing = false,
    bool erasing = false,
  }) {
    final parts = uri.pathSegments;
    if (parts.contains('invites')) return _Route.invitation;
    if (parts.contains('recoveries')) return _Route.recovery;
    if (method == 'DELETE' && parts.length == 3 && parts[1] == 'lists') {
      return _Route.erasure;
    }
    if (method == 'GET' && erasing) return _Route.erasure;
    if ((method == 'GET' && departing) ||
        uri.path.endsWith('/revoke') ||
        uri.path.endsWith('/withdraw') ||
        (uri.path.endsWith('/renewal') &&
            body is Map &&
            body['action'] == 'revoke')) {
      return _Route.departure;
    }
    return method == 'GET' ? _Route.read : _Route.write;
  }

  static bool ordinaryWrite(String method, Uri uri, Object? body) =>
      _category(method, uri, body) == _Route.write;

  /// Restore a family deadline once and use elapsed time until it expires.
  /// The cache survives closing and reopening a group in this installation.
  Future<Duration> familyWait(
    FamilyPreferences prefs,
    String key, {
    String marker = '',
  }) async {
    final name = '${prefs.prefix}$key';
    final saved = prefs.getString(key);
    if (saved == null || !saved.startsWith(marker)) {
      _familyDeadlines.remove(name);
      return Duration.zero;
    }
    final now = _elapsed();
    var remembered = _familyDeadlines[name];
    if (remembered?.saved != saved) {
      final deadline = int.tryParse(saved.substring(marker.length));
      if (deadline == null) return Duration.zero;
      final wall = clock.now();
      final remaining = Duration(
        milliseconds: deadline - wall.millisecondsSinceEpoch,
      );
      if (remaining > kMaxStoredRetryAfter) {
        final bounded =
            '$marker${wall.add(kMaxStoredRetryAfter).millisecondsSinceEpoch}';
        _familyDeadlines[name] = (
          saved: bounded,
          wall: wall.add(kMaxStoredRetryAfter).millisecondsSinceEpoch,
          until: now + kMaxStoredRetryAfter,
        );
        await prefs.setString(key, bounded);
        return kMaxStoredRetryAfter;
      }
      remembered = (saved: saved, wall: deadline, until: now + remaining);
      _familyDeadlines[name] = remembered;
    }
    final remaining = remembered!.until - now;
    if (remaining > Duration.zero) return remaining;
    if (await prefs.remove(key) && _familyDeadlines[name] == remembered) {
      _familyDeadlines.remove(name);
    }
    return Duration.zero;
  }

  Future<void> rememberFamilyWait(
    FamilyPreferences prefs,
    String key,
    Duration wait, {
    String marker = '',
  }) async {
    final now = _elapsed();
    if (wait <= await familyWait(prefs, key, marker: marker)) return;
    final bounded = wait > kMaxStoredRetryAfter ? kMaxStoredRetryAfter : wait;
    final wall = clock.now().add(bounded).millisecondsSinceEpoch;
    final saved = '$marker$wall';
    _familyDeadlines['${prefs.prefix}$key'] = (
      saved: saved,
      wall: wall,
      until: now + bounded,
    );
    await prefs.setString(key, saved);
  }

  Duration _remaining(_Route route) {
    final memory = _deadlines[route];
    if (memory != null) return memory - _elapsed();
    final until = _prefs.getInt(_key(route));
    if (until == null) return Duration.zero;
    final wait = Duration(
      milliseconds: until - clock.now().millisecondsSinceEpoch,
    );
    if (wait <= Duration.zero) return Duration.zero;
    final bounded = wait > kMaxStoredRetryAfter ? kMaxStoredRetryAfter : wait;
    _deadlines[route] = _elapsed() + bounded;
    return bounded;
  }

  void resume() {
    final now = clock.now().millisecondsSinceEpoch;
    final elapsed = _elapsed();
    for (final route in _deadlines.keys.toList()) {
      final until = _prefs.getInt(_key(route));
      if (until == null) continue;
      final wallDeadline = elapsed + Duration(milliseconds: until - now);
      if (wallDeadline < _deadlines[route]!) _deadlines[route] = wallDeadline;
    }
    // The stopwatch may stand still while the phone sleeps.
    for (final MapEntry(key: name, value: pause)
        in _familyDeadlines.entries.toList()) {
      final until = elapsed + Duration(milliseconds: pause.wall - now);
      if (until < pause.until) {
        _familyDeadlines[name] = (
          saved: pause.saved,
          wall: pause.wall,
          until: until,
        );
      }
    }
  }

  SyncV2Transport forDeparture(
    SyncV2Transport transport, {
    bool erasing = false,
  }) => transport is SyncV2Client && transport.runtimeType == SyncV2Client
      ? wrap(
          _managed[transport] ?? transport,
          departing: true,
          erasing: erasing,
        )
      : transport;

  SyncV2Client wrap(
    SyncV2Client client, {
    bool departing = false,
    bool erasing = false,
  }) {
    if (_managed[client] != null) return client;
    final wrapped = SyncV2Client(
      base: client.base,
      openSocket: client.openSocket,
      serverClock: client.serverClock,
      sendRequest: (method, uri, {body, headers = const {}}) => send(
        client.sendRequest,
        method,
        uri,
        body: body,
        headers: headers,
        departing: departing,
        erasing: erasing,
      ),
    );
    _managed[wrapped] = client;
    return wrapped;
  }

  Future<SyncResponse> send(
    V2Send request,
    String method,
    Uri uri, {
    Object? body,
    Map<String, String> headers = const {},
    bool departing = false,
    bool erasing = false,
  }) async {
    final route = _category(
      method,
      uri,
      body,
      departing: departing,
      erasing: erasing,
    );
    final remaining = _remaining(route);
    if (remaining > Duration.zero) {
      throw _rateLimit(route, remaining);
    }
    _deadlines.remove(route);
    final key = _key(route);
    if (_prefs.containsKey(key)) await _prefs.remove(key);
    final response = await request(method, uri, body: body, headers: headers);
    if (response.status != 429) {
      if (response.status < 400) _failures.remove(route);
      return response;
    }
    // A receipt without Retry-After stays in its generation's journal.
    // Only a service-supplied wait establishes a shared receipt pause.
    if (route == _Route.invitation &&
        uri.path.endsWith('/checkpoint') &&
        response.body.isEmpty &&
        response.retryAfter == null) {
      return response;
    }
    final Object? code;
    try {
      code = response.json()['error'];
    } on SyncTransportException {
      return _hold(route, response);
    }
    // These quotas explicitly belong to a particular resource.
    if (const {
      'too_many_records',
      'too_many_invites',
      'too_many_approvals',
      'too_many_checkpoints',
    }.contains(code)) {
      return response;
    }
    return _hold(route, response);
  }

  static SyncTransportException _rateLimit(_Route route, Duration wait) =>
      route == _Route.write
      ? SyncWriteRateLimited(wait)
      : SyncTransportException(
          SyncFailure.rateLimited,
          'rate_limited',
          retryAfter: wait,
        );

  Future<Never> _hold(_Route route, SyncResponse response) async {
    final failures = (_failures[route] ?? 0) + 1;
    _failures[route] = failures;
    final fallback = [5, 15, 45, 120, 300][(failures - 1).clamp(0, 4)];
    final received = response.retryAfter ?? Duration(seconds: fallback);
    final wait = received > kMaxStoredRetryAfter
        ? kMaxStoredRetryAfter
        : received;
    if (wait > _remaining(route)) {
      _deadlines[route] = _elapsed() + wait;
      await _prefs.setInt(
        _key(route),
        clock.now().add(wait).millisecondsSinceEpoch,
      );
    }
    throw _rateLimit(route, _remaining(route));
  }
}
