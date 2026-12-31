import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/prefs/family_preferences.dart';
import 'package:regalos/features/sync/data/sync_request_limits.dart';
import 'package:regalos/features/sync/data/sync_transport.dart';
import 'package:regalos/features/sync/data/sync_transport_common.dart';
import 'package:regalos/features/sync/data/sync_transport_v2.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final rateLimited = throwsA(
    isA<SyncTransportException>().having(
      (error) => error.failure,
      'failure',
      SyncFailure.rateLimited,
    ),
  );
  const first = '/v2/lists/aritz';
  const second = '/v2/lists/leo';
  const checkpoint = '/v2/invites/nora/checkpoint';

  test(
    'invitation and read pauses leave another group free to depart',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final base = Uri.parse('https://sync.test');
      final refused = {('DELETE', checkpoint), ('GET', first)};
      final wire = SyncV2Client(
        base: base,
        sendRequest: (method, uri, {body, headers = const {}}) async {
          if (refused.remove((method, uri.path))) {
            return SyncResponse(429, {
              'retry-after': '60',
            }, utf8.encode('{"error":"rate_limited"}'));
          }
          return SyncResponse(200, {}, utf8.encode('{}'));
        },
      );
      final before = SyncRequestLimits(prefs, () => Duration.zero).wrap(wire);
      await expectLater(
        before.sendRequest('DELETE', base.resolve(checkpoint)),
        rateLimited,
      );
      await expectLater(
        before.sendRequest('GET', base.resolve(first)),
        rateLimited,
      );
      final restarted = SyncRequestLimits(prefs, () => Duration.zero);
      final normal = restarted.wrap(wire);
      final departure = restarted.forDeparture(normal) as SyncV2Client;
      await expectLater(
        normal.sendRequest('GET', base.resolve(second)),
        rateLimited,
      );
      expect(
        (await departure.sendRequest('GET', base.resolve(second))).status,
        200,
      );
      expect(
        (await departure.sendRequest(
          'POST',
          base.resolve('$second/revoke'),
        )).status,
        200,
      );
      expect(
        (await departure.sendRequest('DELETE', base.resolve(second))).status,
        200,
      );
      refused.add(('POST', '$second/revoke'));
      await expectLater(
        departure.sendRequest('POST', base.resolve('$second/revoke')),
        rateLimited,
      );
      final erasure =
          restarted.forDeparture(normal, erasing: true) as SyncV2Client;
      expect(
        (await erasure.sendRequest('GET', base.resolve(second))).status,
        200,
      );
      await expectLater(
        normal.sendRequest('DELETE', base.resolve(checkpoint)),
        rateLimited,
      );
    },
  );

  test('sleep counts towards the shared recovery pause', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    var now = DateTime.utc(2026, 12, 30, 12);
    await withClock(Clock(() => now), () async {
      final limits = SyncRequestLimits(prefs, () => const Duration(seconds: 1));
      final base = Uri.parse('https://sync.test');
      var limited = true;
      var requests = 0;
      Future<SyncResponse> respond(
        String method,
        Uri uri, {
        Object? body,
        Map<String, String> headers = const {},
      }) async {
        requests++;
        if (limited) {
          limited = false;
          return SyncResponse(429, {
            'retry-after': '60',
          }, utf8.encode('{"error":"rate_limited"}'));
        }
        return SyncResponse(200, {}, utf8.encode('{}'));
      }

      await expectLater(
        limits.send(respond, 'PUT', base.resolve('$first/recoveries/nora')),
        rateLimited,
      );
      await expectLater(
        limits.send(respond, 'PUT', base.resolve('$second/recoveries/leo')),
        rateLimited,
      );
      expect(requests, 1);
      expect(
        (await limits.send(respond, 'PUT', base.resolve(second))).status,
        200,
      );
      now = now.add(const Duration(seconds: 61));
      limits.resume();
      expect(
        (await limits.send(
          respond,
          'PUT',
          base.resolve('$second/recoveries/leo'),
        )).status,
        200,
      );
      expect(requests, 3);
    });
  });

  test('sleep counts towards the pause of one group', () async {
    SharedPreferences.setMockInitialValues({});
    final shared = await SharedPreferences.getInstance();
    final prefs = FamilyPreferences(shared);
    var now = DateTime.utc(2026, 12, 30, 12);
    await withClock(Clock(() => now), () async {
      // The stopwatch stands still for as long as the phone sleeps.
      final limits = SyncRequestLimits(shared, () => Duration.zero);
      const key = 'sync.rateLimit.aritz.write';
      const marker = '7:write:';
      await limits.rememberFamilyWait(
        prefs,
        key,
        const Duration(hours: 1),
        marker: marker,
      );
      now = now.add(const Duration(minutes: 20));
      limits.resume();
      expect(
        await limits.familyWait(prefs, key, marker: marker),
        const Duration(minutes: 40),
      );
      now = now.add(const Duration(hours: 2));
      limits.resume();
      expect(
        await limits.familyWait(prefs, key, marker: marker),
        Duration.zero,
      );
      expect(prefs.getString(key), isNull);
    });
  });
}
