import 'package:clock/clock.dart';
import 'package:intl/intl.dart';

import '../../../core/platform/monotonic.dart';
import '../domain/sync_clock.dart';
import 'sync_transport.dart';

/// Time sampled from an uncached HTTP response from the sync service.
class HttpSyncClock {
  HttpSyncClock({MonotonicNow? elapsed, DateTime Function()? wallNow})
    : _elapsed = elapsed ?? systemMonotonicNow,
      _wallNow = wallNow ?? (() => clock.now());

  static final _format = DateFormat("EEE, dd MMM yyyy HH:mm:ss 'GMT'", 'en_US');
  static final _earliestDate = DateTime.utc(2020);
  static const _freshness = Duration(minutes: 5);
  static const _clockTolerance = Duration(seconds: 2);
  final MonotonicNow _elapsed;
  final DateTime Function() _wallNow;
  ({DateTime date, DateTime wall, Duration elapsed, bool delayed})? _sample;

  /// Estimates service time while both clocks agree on the elapsed time.
  /// If the device slept or its wall clock changed, a new sample is needed.
  DateTime? get stampNow {
    final sample = _sample;
    if (sample == null ||
        sample.delayed ||
        !_clocksAgree(sample.wall, sample.elapsed)) {
      return null;
    }
    return _estimatedServerNow;
  }

  DateTime? get serverNow => needsRefresh ? null : _estimatedServerNow;

  DateTime? get _estimatedServerNow {
    final sample = _sample;
    return sample?.date.add(_elapsed() - sample.elapsed);
  }

  /// Captures the send time in case the client sleeps awaiting the headers.
  void Function(int, Map<String, String>) startRequest() {
    final sentAt = _wallNow();
    return (status, headers) => observe(status, headers, sentAt: sentAt);
  }

  void observe(int status, Map<String, String> headers, {DateTime? sentAt}) {
    if (!(status >= 200 && status < 300 || status == 304 || status == 404)) {
      return;
    }
    final raw = headers['date'];
    if (raw == null || raw.length != 29 || (headers['age'] ?? '0') != '0') {
      return;
    }
    final wall = _wallNow();
    final date = _format.tryParseStrict(raw, true);
    if (date == null ||
        _format.format(date) != raw ||
        date.isBefore(_earliestDate)) {
      return;
    }
    final elapsed = _elapsed();
    final delayed =
        sentAt != null && wall.difference(sentAt).abs() >= _freshness;
    if (delayed && _sample != null) return;
    _sample = (date: date, wall: wall, elapsed: elapsed, delayed: delayed);
  }

  bool get needsRefresh {
    final sample = _sample;
    if (sample == null) return false;
    final elapsed = _elapsed() - sample.elapsed;
    // Both sleep and setting the clock forward can look like missing time.
    // A wall-clock jump calls for a new Date before an upload can be held.
    return sample.delayed ||
        elapsed >= _freshness ||
        !_clocksAgree(sample.wall, sample.elapsed);
  }

  bool _clocksAgree(DateTime wall, Duration elapsed) =>
      (_wallNow().difference(wall) - (_elapsed() - elapsed)).abs() <
      _clockTolerance;

  Future<void> checkUpload(
    void Function(DateTime? serverNow) check, {
    required Future<void> Function() refresh,
  }) async {
    var refreshed = false;
    while (true) {
      try {
        check(_estimatedServerNow);
        return;
      } on SyncUploadClockException {
        if (!needsRefresh) rethrow;
        check(null); // A rejection independent of Date needs no network retry.
        if (refreshed) {
          // A second delay goes through the usual connection retry.
          throw const SyncTransportException(
            SyncFailure.network,
            'referencia de hora agotada',
          );
        }
        await refresh();
        refreshed = true;
      }
    }
  }
}
