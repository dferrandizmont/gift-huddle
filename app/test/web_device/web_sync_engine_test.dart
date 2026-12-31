import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/device_registry.dart';
import 'package:regalos/core/sync/device_keys.dart';
import 'package:regalos/core/sync/key_bundle.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/protected_doc.dart'
    show ProtectedPersonException, ProtectedPersonReason;
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/data/storage_providers.dart';
import 'package:regalos/features/sync/application/family_devices.dart'
    as devices;
import 'package:regalos/features/sync/application/recovery_providers.dart';
import 'package:regalos/features/sync/data/sync_config.dart';
import 'package:regalos/features/sync/data/sync_transport_v2.dart';
import 'package:regalos/features/sync/data/sync_transport_common.dart';
import 'package:regalos/features/sync/data/sync_transport.dart';
import 'package:regalos/features/sync/application/sync_v2_engine.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/web_device/application/web_sync_controller.dart';
import 'package:regalos/features/web_device/application/web_sync_engine.dart';
import 'package:regalos/features/web_device/application/web_pending_work.dart';
import 'package:regalos/features/web_device/data/web_family_store.dart';

import '../helpers/fake_worker_v2.dart' show kSlotBodyBytesForTesting;
import '../sync/v2_harness.dart';
import 'web_engine_support.dart';

FamilyDoc edit(FamilyDoc doc, String person, {String id = 'gift'}) => doc.set(
  HlcClock(node: 'web-edit', last: doc.maxStamp),
  Collections.gifts,
  id,
  {'recipientId': person, 'title': 'Libro'},
);

// Vault futures created during setup belong to the outer zone. Fake timers
// still control all engine deadlines, while microtasks run in their real zones.
class _FakeTimerClock {
  _FakeTimerClock(this.time, this.outer);
  final FakeAsync time;
  final Zone outer;
  DateTime now() => DateTime.utc(2026).add(time.elapsed);
  Future<void> elapse(Duration duration) async {
    time.elapse(duration);
    await outer.run(() => Future<void>.delayed(Duration.zero));
    time.elapse(Duration.zero);
    await outer.run(() => Future<void>.delayed(Duration.zero));
  }

  int get nonPeriodicTimerCount => time.nonPeriodicTimerCount;
  int get periodicTimerCount => time.periodicTimerCount;
}

Future<void> _withFakeTimers(Future<void> Function(_FakeTimerClock) body) {
  final outer = Zone.current;
  return fakeAsync(
    (time) => runZoned(
      () => body(_FakeTimerClock(time, outer)),
      zoneSpecification: ZoneSpecification(
        scheduleMicrotask: (self, parent, zone, callback) {
          outer.scheduleMicrotask(zone.bindCallback(callback));
        },
      ),
    ),
  );
}

void main() {
  late WebHarness h;
  late SyncResponse snapshot;
  setUp(() async {
    h = WebHarness();
    await h.setup();
    snapshot = await h.worker.send(
      'GET',
      h.client.base.resolve('/v2/lists/$kV2Sync'),
      headers: {
        'Authorization': 'Bearer ${encodeBase64Url(h.engine.auth.credential)}',
      },
    );
  });
  tearDown(() => h.close());

  test('a remote sync repairs linked giver copies only once', () async {
    final stale = h.phone.doc.set(h.phone.clock, Collections.givers, 'giver', {
      'name': 'Nora',
      'colorIndex': 9,
      'householdPays': true,
      'archived': false,
      Giver.recipientIdField: 'aritz',
    });
    await h.publish(doc: stale);
    final before = h.worker.versionOf(kV2Sync)!;
    expect(await h.queue.entries(), isEmpty);

    await h.engine.sync();
    final repaired = (await h.remote()).record(Collections.givers, 'giver')!;
    expect(repaired['name'], 'Aritz');
    expect(repaired['colorIndex'], isNot(9));
    expect(
      repaired.field('householdPays'),
      stale.record(Collections.givers, 'giver')!.field('householdPays'),
    );
    expect(h.worker.versionOf(kV2Sync), before + 1);

    await h.engine.sync();
    expect(h.worker.versionOf(kV2Sync), before + 1);
    expect(await h.queue.entries(), isEmpty);
  });

  test('a rename queued during a read wins over linked giver repair', () async {
    final stale = h.phone.doc.set(h.phone.clock, Collections.givers, 'giver', {
      'name': 'Nora',
      'colorIndex': 9,
      'householdPays': true,
      'archived': false,
      Giver.recipientIdField: 'aritz',
    });
    await h.publish(doc: stale);
    late final WebSyncEngine engine;
    var queued = false;
    Future<void>? saving;
    engine = WebSyncEngine(
      transport: h.client,
      vault: h.vault,
      queue: h.queue,
      commonV2Ready: false,
      onChanged: () {
        final before = engine.candidate;
        if (queued || before == null) return;
        queued = true;
        final clock = HlcClock(
          node: engine.auth.deviceId,
          last: before.maxStamp,
        );
        saving = engine.save(
          before,
          before
              .set(clock, Collections.recipients, 'aritz', {'name': 'Aritz 2'})
              .set(clock, Collections.givers, 'giver', {'name': 'Aritz 2'}),
        );
      },
    );
    addTearDown(engine.stop);
    await engine.sync();
    await saving;
    final remote = await h.remote();
    expect(remote.record(Collections.recipients, 'aritz')!['name'], 'Aritz 2');
    expect(remote.record(Collections.givers, 'giver')!['name'], 'Aritz 2');
  });

  test('a live socket gets only one backup read per 60 idle seconds', () async {
    await _withFakeTimers((time) async {
      final notices = StreamController<SyncEvent>();
      var reads = 0;
      final engine = WebSyncEngine(
        transport: SyncV2Client(
          base: h.client.base,
          sendRequest: (method, uri, {body, headers = const {}}) {
            if (method == 'GET' && uri.path == '/v2/lists/$kV2Sync') reads++;
            return Future.value(snapshot);
          },
          openSocket: (_, _) => notices.stream,
        ),
        vault: h.vault,
        queue: h.queue,
        commonV2Ready: false,
        now: time.now,
        monotonicNow: () => time.time.elapsed,
      );
      engine.start();
      await time.elapse(Duration.zero);
      notices.add(const SyncOpenEvent());
      await time.elapse(Duration.zero);
      final initial = reads;
      expect(initial, greaterThan(0));
      await time.elapse(const Duration(seconds: 30));
      notices.add(const SyncAliveEvent());
      await time.elapse(const Duration(seconds: 29));
      expect(reads, initial);
      await time.elapse(const Duration(seconds: 1));
      expect(reads, initial + 1);
      await time.elapse(const Duration(seconds: 60));
      expect(reads, initial + 2);
      engine.stop();
      notices.close();
      await time.elapse(const Duration(minutes: 5));
      expect(reads, initial + 2);
      expect(time.nonPeriodicTimerCount + time.periodicTimerCount, 0);
    });
  });

  test('a socket that opens and drops waits longer each time', () async {
    await _withFakeTimers((time) async {
      final sockets = <StreamController<SyncEvent>>[];
      final engine = WebSyncEngine(
        transport: SyncV2Client(
          base: h.client.base,
          sendRequest: (method, uri, {body, headers = const {}}) =>
              Future.value(snapshot),
          openSocket: (_, _) {
            final socket = StreamController<SyncEvent>();
            sockets.add(socket);
            return socket.stream;
          },
        ),
        vault: h.vault,
        queue: h.queue,
        commonV2Ready: false,
        now: time.now,
        monotonicNow: () => time.time.elapsed,
      );
      Future<void> drop() async {
        sockets.last.add(const SyncOpenEvent());
        await time.elapse(const Duration(milliseconds: 100));
        sockets.last.close();
        await time.elapse(Duration.zero);
      }

      engine.start();
      await time.elapse(Duration.zero);
      for (final seconds in [1, 2, 5, 15, 30, 30]) {
        final before = sockets.length;
        await drop();
        await time.elapse(Duration(milliseconds: seconds * 1000 - 200));
        expect(sockets, hasLength(before), reason: 'before $seconds s');
        await time.elapse(const Duration(milliseconds: 200));
        expect(sockets, hasLength(before + 1), reason: 'after $seconds s');
      }

      // The network of the browser comes back: no wait.
      await drop();
      var opened = sockets.length;
      engine.online();
      await time.elapse(Duration.zero);
      expect(sockets, hasLength(opened + 1));

      // A connection that lasts starts from the shortest wait again.
      await drop();
      await time.elapse(const Duration(seconds: 1));
      sockets.last.add(const SyncOpenEvent());
      await time.elapse(Duration.zero);
      await time.elapse(const Duration(seconds: 30));
      opened = sockets.length;
      sockets.last.close();
      await time.elapse(Duration.zero);
      await time.elapse(const Duration(seconds: 1));
      expect(sockets, hasLength(opened + 1));

      engine.stop();
      for (final socket in sockets) {
        socket.close();
      }
      await time.elapse(const Duration(minutes: 5));
      expect(time.nonPeriodicTimerCount + time.periodicTimerCount, 0);
    });
  });

  test('online cancels long network backoff once', () async {
    await _withFakeTimers((time) async {
      var reads = 0;
      var offline = true;
      final sockets = <StreamController<SyncEvent>>[];
      final engine = WebSyncEngine(
        transport: SyncV2Client(
          base: h.client.base,
          sendRequest: (method, uri, {body, headers = const {}}) {
            reads++;
            if (offline) {
              throw const SyncTransportException(
                SyncFailure.network,
                'offline',
              );
            }
            return Future.value(snapshot);
          },
          openSocket: (_, _) {
            final socket = StreamController<SyncEvent>();
            sockets.add(socket);
            return socket.stream;
          },
        ),
        vault: h.vault,
        queue: h.queue,
        commonV2Ready: false,
        now: time.now,
        monotonicNow: () => time.time.elapsed,
      );
      engine.start();
      await time.elapse(Duration.zero);
      for (final seconds in [5, 15, 45, 120]) {
        await time.elapse(Duration(seconds: seconds));
      }
      expect(reads, 5);
      offline = false;
      engine.online();
      engine.online();
      await time.elapse(const Duration(milliseconds: 100));
      expect(reads, 6);
      expect(sockets, hasLength(1));
      sockets.last.add(const SyncOpenEvent());
      await time.elapse(Duration.zero);
      expect(reads, 7);
      engine.online();
      await time.elapse(Duration.zero);
      expect(sockets, hasLength(1));
      engine.stop();
      for (final socket in sockets) {
        socket.close();
      }
      await time.elapse(Duration.zero);
    });
  });

  test(
    'failed online read followed by resume socket open keeps retry',
    () async {
      await _withFakeTimers((time) async {
        var reads = 0;
        var offline = true;
        final sockets = <StreamController<SyncEvent>>[];
        final engine = WebSyncEngine(
          transport: SyncV2Client(
            base: h.client.base,
            sendRequest: (method, uri, {body, headers = const {}}) {
              reads++;
              if (offline) {
                throw const SyncTransportException(
                  SyncFailure.network,
                  'offline',
                );
              }
              return Future.value(snapshot);
            },
            openSocket: (_, _) {
              final socket = StreamController<SyncEvent>();
              sockets.add(socket);
              return socket.stream;
            },
          ),
          vault: h.vault,
          queue: h.queue,
          commonV2Ready: false,
          now: time.now,
          monotonicNow: () => time.time.elapsed,
        );
        engine.start();
        await time.elapse(Duration.zero);
        engine.resume();
        await time.elapse(Duration.zero);
        engine.online();
        await time.elapse(Duration.zero);
        expect(reads, 2);
        sockets.last.add(const SyncOpenEvent());
        await time.elapse(Duration.zero);
        expect(reads, 3);
        offline = false;
        await time.elapse(const Duration(seconds: 5));
        expect(reads, 4);
        engine.stop();
        for (final socket in sockets) {
          socket.close();
        }
        await time.elapse(Duration.zero);
      });
    },
  );

  test('socket opens and online preserve server failure progression', () async {
    await _withFakeTimers((time) async {
      var reads = 0;
      final notices = StreamController<SyncEvent>();
      final engine = WebSyncEngine(
        transport: SyncV2Client(
          base: h.client.base,
          sendRequest: (method, uri, {body, headers = const {}}) {
            reads++;
            throw const SyncTransportException(SyncFailure.server, 'server');
          },
          openSocket: (_, _) => notices.stream,
        ),
        vault: h.vault,
        queue: h.queue,
        commonV2Ready: false,
        now: time.now,
        monotonicNow: () => time.time.elapsed,
      );
      engine.start();
      await time.elapse(Duration.zero);
      await time.elapse(const Duration(seconds: 5));
      expect(reads, 2);
      engine.online();
      notices.add(const SyncOpenEvent());
      await time.elapse(const Duration(seconds: 15));
      expect(reads, 3);
      await time.elapse(const Duration(seconds: 44));
      expect(reads, 3);
      await time.elapse(const Duration(seconds: 1));
      expect(reads, 4);
      engine.stop();
      notices.close();
      await time.elapse(Duration.zero);
    });
  });

  for (final covered in [false, true]) {
    test('hello during the opening read (already covered: $covered)', () async {
      await _withFakeTimers((time) async {
        final notices = StreamController<SyncEvent>();
        final openingRead = Completer<SyncResponse>();
        var reads = 0;
        final engine = WebSyncEngine(
          transport: SyncV2Client(
            base: h.client.base,
            sendRequest: (method, uri, {body, headers = const {}}) async {
              if (method == 'GET' && uri.path == '/v2/lists/$kV2Sync') {
                switch (++reads) {
                  case 1:
                    return snapshot;
                  case 2:
                    return openingRead.future;
                }
              }
              return h.worker.send(method, uri, body: body, headers: headers);
            },
            openSocket: (_, _) => notices.stream,
          ),
          vault: h.vault,
          queue: h.queue,
          commonV2Ready: false,
          now: time.now,
          monotonicNow: () => time.time.elapsed,
        );
        addTearDown(engine.stop);
        await engine.start();
        final initial = engine.version;
        expect(reads, 1);

        // Outside the fake clock: sealing waits on real work.
        Future<void> publishGift(String id, String title) => time.outer.run(
          () => h.publish(
            doc: h.phone.doc.set(h.phone.clock, Collections.gifts, id, {
              'recipientId': 'nora',
              'title': title,
              'status': 'idea',
              'surprise': false,
              'year': 2026,
            }),
          ),
        );
        await publishGift('changed', 'Libro');
        Future<SyncResponse> snapshotNow() => time.outer.run(
          () => h.worker.send(
            'GET',
            h.client.base.resolve('/v2/lists/$kV2Sync'),
            headers: {'Authorization': engine.auth.bearer},
          ),
        );
        final firstWrite = await snapshotNow();
        await publishGift('latest', 'Bufanda');
        final latest = h.worker.versionOf(kV2Sync)!;
        expect(latest, initial + 2);

        notices.add(const SyncOpenEvent());
        await time.elapse(Duration.zero);
        expect(reads, 2);
        notices
          ..add(SyncHelloEvent(latest))
          ..add(SyncHelloEvent(latest - 1));
        await time.elapse(Duration.zero);
        expect(reads, 2);
        openingRead.complete(covered ? await snapshotNow() : firstWrite);
        await time.elapse(Duration.zero);
        expect(engine.version, latest);
        expect(
          Gift.fromRecord(
            engine.candidate!.record(Collections.gifts, 'latest')!,
          )?.title,
          'Bufanda',
        );
        expect(reads, covered ? 2 : 3);

        notices
          ..add(SyncHelloEvent(latest))
          ..add(SyncHelloEvent(latest - 1));
        await time.elapse(Duration.zero);
        expect(reads, covered ? 2 : 3);
        engine.stop();
        await notices.close();
      });
    });
  }

  for (final greeting in ['current', 'newer', 'missing']) {
    test('unlock sync with a $greeting greeting', () async {
      await _withFakeTimers((time) async {
        final notices = StreamController<SyncEvent>();
        var reads = 0;
        final engine = WebSyncEngine(
          transport: SyncV2Client(
            base: h.client.base,
            sendRequest: (method, uri, {body, headers = const {}}) {
              if (method == 'GET' && uri.path == '/v2/lists/$kV2Sync') reads++;
              return h.worker.send(method, uri, body: body, headers: headers);
            },
            openSocket: (_, _) => notices.stream,
          ),
          vault: h.vault,
          queue: h.queue,
          commonV2Ready: false,
          now: time.now,
          monotonicNow: () => time.time.elapsed,
        );
        addTearDown(engine.stop);
        // Outside the fake clock: the worker answers on a real timer.
        await time.outer.run(engine.sync);
        final initial = engine.version;
        expect(initial, greaterThan(0));
        expect(reads, 1);

        if (greeting != 'current') {
          await time.outer.run(
            () => h.publish(
              doc: h.phone.doc.set(
                h.phone.clock,
                Collections.gifts,
                'startup-change',
                {
                  'recipientId': 'nora',
                  'title': 'Libro',
                  'status': 'idea',
                  'year': 2026,
                  'surprise': false,
                },
              ),
            ),
          );
          expect(h.worker.versionOf(kV2Sync), greaterThan(initial));
        }
        await engine.start(afterUnlock: true);
        notices.add(const SyncOpenEvent());
        await time.elapse(Duration.zero);
        expect(reads, 1);

        if (greeting != 'missing') {
          notices.add(SyncHelloEvent(h.worker.versionOf(kV2Sync)!));
          await time.elapse(Duration.zero);
          expect(reads, greeting == 'current' ? 1 : 2);
        }
        await time.elapse(const Duration(seconds: 3));
        expect(reads, greeting == 'current' ? 1 : 2);
        expect(engine.version, h.worker.versionOf(kV2Sync));
        if (greeting != 'current') {
          expect(
            engine.candidate!.record(
              Collections.gifts,
              'startup-change',
            )?['title'],
            'Libro',
          );
        }
        engine.stop();
        await notices.close();
      });
    });
  }

  test(
    'unlock startup still reads after a hidden preflight skipped its GET',
    () async {
      final notices = StreamController<SyncEvent>.broadcast();
      var visible = false;
      var reads = 0;
      final engine = WebSyncEngine(
        transport: SyncV2Client(
          base: h.client.base,
          sendRequest: (method, uri, {body, headers = const {}}) async {
            reads++;
            return snapshot;
          },
          openSocket: (_, _) => notices.stream,
        ),
        vault: h.vault,
        queue: h.queue,
        commonV2Ready: false,
        isVisible: () => visible,
      );
      addTearDown(() async {
        engine.stop();
        await notices.close();
      });
      await engine.sync();
      expect(reads, 0);
      visible = true;
      await engine.start(afterUnlock: true);
      expect(reads, 1);
      expect(engine.status, WebSyncStatus.confirmed);
    },
  );

  test(
    'unlock recovery honors backoff after an initial read failure',
    () async {
      await _withFakeTimers((time) async {
        final notices = StreamController<SyncEvent>();
        var reads = 0;
        final engine = WebSyncEngine(
          transport: SyncV2Client(
            base: h.client.base,
            sendRequest: (method, uri, {body, headers = const {}}) async {
              switch (++reads) {
                case 1:
                  throw const SyncTransportException(
                    SyncFailure.network,
                    'cut',
                  );
                case 2:
                  throw const SyncTransportException(
                    SyncFailure.rateLimited,
                    'wait',
                    retryAfter: Duration(seconds: 12),
                  );
                default:
                  return snapshot;
              }
            },
            openSocket: (_, _) => notices.stream,
          ),
          vault: h.vault,
          queue: h.queue,
          commonV2Ready: false,
          now: time.now,
          monotonicNow: () => time.time.elapsed,
        );
        addTearDown(engine.stop);
        await expectLater(
          engine.sync(),
          throwsA(isA<SyncTransportException>()),
        );
        expect(engine.version, 0);
        await engine.start(afterUnlock: true);
        expect(reads, 1);
        notices.add(const SyncOpenEvent());
        await time.elapse(Duration.zero);
        expect(reads, 2);
        notices.add(SyncHelloEvent(h.worker.versionOf(kV2Sync)!));
        await time.elapse(const Duration(seconds: 11));
        expect(reads, 2);
        await time.elapse(const Duration(seconds: 1));
        expect(reads, 3);
        expect(engine.status, WebSyncStatus.confirmed);
        engine.stop();
        await notices.close();
      });
    },
  );

  test(
    'short greetings keep backoff and socket stability uses elapsed time',
    () async {
      await _withFakeTimers((time) async {
        final sockets = <StreamController<SyncEvent>>[];
        var wallOffset = Duration.zero;
        final engine = WebSyncEngine(
          transport: SyncV2Client(
            base: h.client.base,
            sendRequest: (_, _, {body, headers = const {}}) async => snapshot,
            openSocket: (_, _) {
              final socket = StreamController<SyncEvent>();
              sockets.add(socket);
              return socket.stream;
            },
          ),
          vault: h.vault,
          queue: h.queue,
          commonV2Ready: false,
          now: () => time.now().add(wallOffset),
          monotonicNow: () => time.time.elapsed,
        );
        addTearDown(engine.stop);
        await engine.start();

        for (final seconds in [1, 2, 5, 15, 30]) {
          final opened = sockets.length;
          sockets.last
            ..add(const SyncOpenEvent())
            ..add(SyncHelloEvent(engine.version));
          await time.elapse(const Duration(milliseconds: 500));
          wallOffset += const Duration(hours: 1);
          await sockets.last.close();
          await time.elapse(Duration.zero);
          await time.elapse(Duration(seconds: seconds, milliseconds: -1));
          expect(sockets, hasLength(opened));
          await time.elapse(const Duration(milliseconds: 1));
          expect(sockets, hasLength(opened + 1));
        }

        sockets.last
          ..add(const SyncOpenEvent())
          ..add(SyncHelloEvent(engine.version));
        await time.elapse(Duration.zero);
        await time.elapse(const Duration(seconds: 30));
        wallOffset = const Duration(days: -1);
        await sockets.last.close();
        await time.elapse(Duration.zero);
        expect(sockets, hasLength(6));
        await time.elapse(const Duration(seconds: 1));
        expect(sockets, hasLength(7));
        engine.stop();
        await sockets.last.close();
      });
    },
  );

  test(
    'socket reopening clears network backoff and resets sync failures',
    () async {
      await _withFakeTimers((time) async {
        var reads = 0;
        var offline = true;
        final notices = StreamController<SyncEvent>();
        final engine = WebSyncEngine(
          transport: SyncV2Client(
            base: h.client.base,
            sendRequest: (method, uri, {body, headers = const {}}) {
              reads++;
              if (offline) {
                throw const SyncTransportException(
                  SyncFailure.network,
                  'offline',
                );
              }
              return Future.value(snapshot);
            },
            openSocket: (_, _) => notices.stream,
          ),
          vault: h.vault,
          queue: h.queue,
          commonV2Ready: false,
          now: time.now,
          monotonicNow: () => time.time.elapsed,
        );
        engine.start();
        await time.elapse(Duration.zero);
        await time.elapse(const Duration(seconds: 5));
        expect(reads, 2);
        notices.add(const SyncOpenEvent());
        await time.elapse(Duration.zero);
        expect(reads, 3);
        offline = false;
        await time.elapse(const Duration(seconds: 4));
        expect(reads, 3);
        await time.elapse(const Duration(seconds: 1));
        expect(reads, 4);
        engine.stop();
        notices.close();
        await time.elapse(Duration.zero);
      });
    },
  );

  test(
    'backup never queues behind a slow sync and stops with the session',
    () async {
      await _withFakeTimers((time) async {
        final notices = StreamController<SyncEvent>();
        final release = Completer<void>();
        var hold = false;
        var reads = 0;
        final engine = WebSyncEngine(
          transport: SyncV2Client(
            base: h.client.base,
            sendRequest: (method, uri, {body, headers = const {}}) async {
              if (method == 'GET' && uri.path == '/v2/lists/$kV2Sync') {
                reads++;
                if (hold) await release.future;
              }
              return Future.value(snapshot);
            },
            openSocket: (_, _) => notices.stream,
          ),
          vault: h.vault,
          queue: h.queue,
          commonV2Ready: false,
          now: time.now,
          monotonicNow: () => time.time.elapsed,
        );
        engine.start();
        await time.elapse(Duration.zero);
        final initial = reads;
        await time.elapse(const Duration(seconds: 59));
        hold = true;
        engine.sync();
        await time.elapse(Duration.zero);
        expect(reads, initial + 1);
        await time.elapse(const Duration(minutes: 3));
        expect(reads, initial + 1);
        hold = false;
        release.complete();
        await time.elapse(Duration.zero);
        await time.elapse(const Duration(seconds: 59));
        expect(reads, initial + 1);
        await time.elapse(const Duration(seconds: 1));
        expect(reads, initial + 2);
        engine.stop();
        notices.close();
        await time.elapse(const Duration(minutes: 3));
        expect(reads, initial + 2);
        expect(time.nonPeriodicTimerCount + time.periodicTimerCount, 0);
      });
    },
  );

  test('hidden tab performs no backup, socket-event or retry GET', () async {
    await _withFakeTimers((time) async {
      var visible = true;
      var reads = 0;
      var fail = false;
      final notices = StreamController<SyncEvent>();
      final engine = WebSyncEngine(
        transport: SyncV2Client(
          base: h.client.base,
          sendRequest: (method, uri, {body, headers = const {}}) {
            if (method == 'GET') reads++;
            if (fail) {
              throw const SyncTransportException(
                SyncFailure.network,
                'offline',
              );
            }
            return Future.value(snapshot);
          },
          openSocket: (_, _) => notices.stream,
        ),
        vault: h.vault,
        queue: h.queue,
        commonV2Ready: false,
        now: time.now,
        monotonicNow: () => time.time.elapsed,
        isVisible: () => visible,
      );
      engine.start();
      await time.elapse(Duration.zero);
      final initial = reads;
      visible = false;
      notices.add(const SyncOpenEvent());
      notices.add(const SyncVersionEvent(999));
      await time.elapse(const Duration(minutes: 3));
      expect(reads, initial);
      visible = true;
      fail = true;
      engine.requestSync();
      await time.elapse(Duration.zero);
      expect(reads, initial + 1);
      visible = false;
      await time.elapse(const Duration(minutes: 3));
      expect(reads, initial + 1);
      engine.stop();
      notices.close();
      await time.elapse(Duration.zero);
      expect(time.nonPeriodicTimerCount + time.periodicTimerCount, 0);
    });
  });

  for (final failure in [SyncFailure.network, SyncFailure.rateLimited]) {
    test('direct sync retries $failure and restores the idle backup', () async {
      await _withFakeTimers((time) async {
        final notices = StreamController<SyncEvent>();
        var reads = 0;
        var fail = false;
        final engine = WebSyncEngine(
          transport: SyncV2Client(
            base: h.client.base,
            sendRequest: (method, uri, {body, headers = const {}}) async {
              reads++;
              if (fail) {
                throw SyncTransportException(
                  failure,
                  'offline',
                  retryAfter: failure == SyncFailure.rateLimited
                      ? const Duration(seconds: 90)
                      : null,
                );
              }
              return snapshot;
            },
            openSocket: (_, _) => notices.stream,
          ),
          vault: h.vault,
          queue: h.queue,
          commonV2Ready: false,
          now: time.now,
          monotonicNow: () => time.time.elapsed,
        );
        engine.start();
        await time.elapse(Duration.zero);
        expect(reads, 1);
        fail = true;
        Object? error;
        engine.sync().catchError((Object e) {
          error = e;
        });
        await time.elapse(Duration.zero);
        expect(error, isA<SyncTransportException>());
        expect(reads, 2);
        final delay = failure == SyncFailure.rateLimited ? 90 : 5;
        await time.elapse(Duration(seconds: delay - 1));
        expect(reads, 2);
        await time.elapse(const Duration(seconds: 1));
        expect(reads, 3);
        // The automatic retry consumes the next backoff step only once.
        fail = false;
        final nextDelay = failure == SyncFailure.rateLimited ? 90 : 15;
        await time.elapse(Duration(seconds: nextDelay - 1));
        expect(reads, 3);
        await time.elapse(const Duration(seconds: 1));
        expect(reads, 4);
        await time.elapse(const Duration(seconds: 59));
        expect(reads, 4);
        await time.elapse(const Duration(seconds: 1));
        expect(reads, 5);
        engine.stop();
        notices.close();
        await time.elapse(const Duration(minutes: 5));
        expect(reads, 5);
        expect(time.nonPeriodicTimerCount + time.periodicTimerCount, 0);
      });
    });
  }

  test(
    'hidden tab skips a GET queued while visible and resumes once',
    () async {
      await _withFakeTimers((time) async {
        var visible = true;
        var reads = 0;
        var hold = false;
        final release = Completer<void>();
        final sockets = <StreamController<SyncEvent>>[];
        final engine = WebSyncEngine(
          transport: SyncV2Client(
            base: h.client.base,
            sendRequest: (method, uri, {body, headers = const {}}) async {
              reads++;
              if (hold) await release.future;
              return snapshot;
            },
            openSocket: (_, _) {
              final socket = StreamController<SyncEvent>();
              sockets.add(socket);
              return socket.stream;
            },
          ),
          vault: h.vault,
          queue: h.queue,
          commonV2Ready: false,
          now: time.now,
          monotonicNow: () => time.time.elapsed,
          isVisible: () => visible,
        );
        engine.start();
        await time.elapse(Duration.zero);
        expect(reads, 1);
        hold = true;
        engine.sync();
        await time.elapse(Duration.zero);
        expect(reads, 2);
        engine.requestSync(); // Waits in _serial behind the held response.
        await time.elapse(Duration.zero);
        visible = false;
        engine.suspend();
        expect(sockets.single.hasListener, isFalse);
        hold = false;
        release.complete();
        await time.elapse(const Duration(minutes: 4));
        engine.sync();
        engine.requestSync();
        await time.elapse(Duration.zero);
        expect(reads, 2);
        expect(sockets, hasLength(1));
        visible = true;
        engine.resume();
        await time.elapse(Duration.zero);
        expect(sockets, hasLength(2));
        expect(reads, 3);
        sockets.last.add(const SyncOpenEvent());
        await time.elapse(Duration.zero);
        expect(reads, 3);
        engine.stop();
        for (final socket in sockets) {
          socket.close();
        }
        await time.elapse(const Duration(minutes: 5));
        expect(time.nonPeriodicTimerCount + time.periodicTimerCount, 0);
      });
    },
  );

  test(
    'Retry-After survives queued reads, hide/show and socket versions',
    () async {
      await _withFakeTimers((time) async {
        var visible = true;
        var reads = 0;
        var limited = false;
        final release = Completer<void>();
        final sockets = <StreamController<SyncEvent>>[];
        final errors = <Object>[];
        final engine = WebSyncEngine(
          transport: SyncV2Client(
            base: h.client.base,
            sendRequest: (method, uri, {body, headers = const {}}) async {
              reads++;
              if (limited) {
                limited = false;
                await release.future;
                return SyncResponse(429, {'retry-after': '90'}, Uint8List(0));
              }
              return snapshot;
            },
            openSocket: (_, _) {
              final socket = StreamController<SyncEvent>();
              sockets.add(socket);
              return socket.stream;
            },
          ),
          vault: h.vault,
          queue: h.queue,
          commonV2Ready: false,
          now: time.now,
          monotonicNow: () => time.time.elapsed,
          isVisible: () => visible,
          onError: errors.add,
        );
        engine.start();
        await time.elapse(Duration.zero);
        expect(reads, 1);
        limited = true;
        engine.requestSync();
        await time.elapse(Duration.zero);
        expect(reads, 2);
        engine.requestSync(); // Already queued when the first GET fails.
        await time.elapse(Duration.zero);
        release.complete();
        await time.elapse(Duration.zero);
        expect(errors, hasLength(1));
        expect(errors.single, isA<SyncTransportException>());
        expect(reads, 2);

        visible = false;
        engine.suspend();
        await time.elapse(const Duration(seconds: 1));
        visible = true;
        engine.resume();
        await time.elapse(Duration.zero);
        engine.online();
        await time.elapse(Duration.zero);
        sockets.last.add(const SyncOpenEvent());
        sockets.last.add(const SyncVersionEvent(999));
        engine.sync();
        engine.requestSync();
        await time.elapse(Duration.zero);
        expect(reads, 2);
        expect(time.nonPeriodicTimerCount, 1);
        await time.elapse(const Duration(seconds: 60));
        expect(reads, 2);
        sockets.last.add(const SyncVersionEvent(999));
        await time.elapse(const Duration(seconds: 28));
        expect(reads, 2);
        expect(time.nonPeriodicTimerCount, 1);
        await time.elapse(const Duration(seconds: 1));
        expect(reads, 3); // A single GET at the original 90-second deadline.
        await time.elapse(Duration.zero);
        expect(reads, 3);
        engine.requestSync(); // Success cleared the deadline.
        await time.elapse(Duration.zero);
        expect(reads, 4);
        engine.stop();
        for (final socket in sockets) {
          socket.close();
        }
        await time.elapse(const Duration(minutes: 5));
        expect(reads, 4);
        expect(time.nonPeriodicTimerCount + time.periodicTimerCount, 0);
      });
    },
  );

  test('a list that is too large is not sent again every minute', () async {
    await _withFakeTimers((time) async {
      var reads = 0;
      final notices = StreamController<SyncEvent>();
      final engine = WebSyncEngine(
        transport: SyncV2Client(
          base: h.client.base,
          sendRequest: (method, uri, {body, headers = const {}}) {
            if (method == 'GET') reads++;
            throw const SyncTransportException(
              SyncFailure.tooLarge,
              'too_large',
            );
          },
          openSocket: (_, _) => notices.stream,
        ),
        vault: h.vault,
        queue: h.queue,
        commonV2Ready: false,
        now: time.now,
        monotonicNow: () => time.time.elapsed,
      );
      engine.start();
      await time.elapse(Duration.zero);
      final initial = reads;
      expect(initial, greaterThan(0));
      await time.elapse(const Duration(minutes: 10));
      expect(reads, initial);
      unawaited(engine.requestSync());
      await time.elapse(Duration.zero);
      expect(reads, greaterThan(initial));
      engine.stop();
      await notices.close();
    });
  });

  test('errors back off and respect Retry-After for every request', () async {
    await _withFakeTimers((time) async {
      var reads = 0;
      var failure = SyncFailure.network;
      var fail = false;
      final notices = StreamController<SyncEvent>();
      final engine = WebSyncEngine(
        transport: SyncV2Client(
          base: h.client.base,
          sendRequest: (method, uri, {body, headers = const {}}) {
            if (method == 'GET') reads++;
            if (fail) {
              throw SyncTransportException(
                failure,
                'offline',
                retryAfter: failure == SyncFailure.rateLimited
                    ? const Duration(seconds: 90)
                    : null,
              );
            }
            return Future.value(snapshot);
          },
          openSocket: (_, _) => notices.stream,
        ),
        vault: h.vault,
        queue: h.queue,
        commonV2Ready: false,
        now: time.now,
        monotonicNow: () => time.time.elapsed,
      );
      engine.start();
      await time.elapse(Duration.zero);
      final initial = reads;
      fail = true;
      await time.elapse(const Duration(seconds: 60));
      expect(reads, initial + 1);
      await time.elapse(const Duration(seconds: 4));
      expect(reads, initial + 1);
      await time.elapse(const Duration(seconds: 1));
      expect(reads, initial + 2);
      await time.elapse(const Duration(seconds: 14));
      expect(reads, initial + 2);
      await time.elapse(const Duration(seconds: 1));
      expect(reads, initial + 3);
      fail = false;
      engine.requestSync();
      await time.elapse(Duration.zero);
      expect(reads, initial + 3);
      await time.elapse(const Duration(seconds: 44));
      expect(reads, initial + 3);
      await time.elapse(const Duration(seconds: 1));
      expect(reads, initial + 4);
      await time.elapse(const Duration(seconds: 59));
      expect(reads, initial + 4);
      fail = true;
      failure = SyncFailure.rateLimited;
      await time.elapse(const Duration(seconds: 1));
      expect(reads, initial + 5);
      await time.elapse(const Duration(seconds: 89));
      expect(reads, initial + 5);
      await time.elapse(const Duration(seconds: 1));
      expect(reads, initial + 6);
      engine.stop();
      notices.close();
      await time.elapse(const Duration(minutes: 5));
      expect(reads, initial + 6);
      expect(time.nonPeriodicTimerCount + time.periodicTimerCount, 0);
    });
  });

  test('a version received during an older GET queues another read', () async {
    final notices = StreamController<SyncEvent>();
    final arrived = Completer<void>();
    final release = Completer<void>();
    final changed = Completer<void>();
    var hold = false;
    late final WebSyncEngine engine;
    engine = WebSyncEngine(
      transport: SyncV2Client(
        base: h.client.base,
        sendRequest: (method, uri, {body, headers = const {}}) async {
          final response = await h.worker.send(
            method,
            uri,
            body: body,
            headers: headers,
          );
          if (hold && method == 'GET' && uri.path == '/v2/lists/$kV2Sync') {
            hold = false;
            arrived.complete();
            await release.future;
          }
          return response;
        },
        openSocket: (_, _) => notices.stream,
      ),
      vault: h.vault,
      queue: h.queue,
      commonV2Ready: false,
      refreshInterval: const Duration(hours: 1),
      onChanged: () {
        if (!changed.isCompleted &&
            engine.candidate?.record(Collections.gifts, 'gift')?['title'] ==
                'Libro') {
          changed.complete();
        }
      },
    );
    addTearDown(() async {
      engine.stop();
      await notices.close();
    });
    await engine.start();
    hold = true;
    final reading = engine.requestSync();
    await arrived.future;
    h.phone.doc = h.phone.doc.set(h.phone.clock, Collections.gifts, 'gift', {
      'title': 'Libro',
    });
    await SyncV2Engine(transport: h.client, local: h.phone).sync();
    notices.add(SyncVersionEvent(h.worker.versionOf(kV2Sync)!));
    await Future<void>.delayed(Duration.zero);
    release.complete();
    await reading;
    await changed.future.timeout(const Duration(seconds: 2));
    expect(engine.version, h.worker.versionOf(kV2Sync));
  });
  test('web startup and recovery providers never access mobile stores or transports', () async {
    final c = ProviderContainer(
      overrides: [
        familyStoreProvider.overrideWithValue(
          WebFamilyStore(h.vault, h.engine),
        ),
        secretStoreProvider.overrideWith(
          (ref) => throw StateError('mobile secrets'),
        ),
        fileStoreProvider.overrideWith(
          (ref) => throw StateError('mobile files'),
        ),
        syncTransportProvider.overrideWith(
          (ref) => throw StateError('mobile transport'),
        ),
        syncV2TransportProvider.overrideWith(
          (ref) => throw StateError('mobile v2 transport'),
        ),
      ],
    );
    addTearDown(c.dispose);
    final family = await c.read(familyControllerProvider.future);
    expect(family.hasFamily, isTrue);
    final verified = await c
        .read(familyStoreProvider)
        .readVerifiedRegistry(family.doc);
    expect(verified?.view.me, family.identity!.node);
    expect(verified?.view.self.kind, DeviceKind.web);
    expect(c.read(recoveryTransportProvider), isNull);
    expect(c.read(recoveryReaderProvider), isNull);
    expect(c.read(recoveryControllerProvider), isNull);
    final probe = FutureProvider<void>((ref) async {
      await resumeRecoveryBeforeFamily(ref);
      expect(await recoveryMaintenanceWithinLock(ref), isNull);
    });
    await c.read(probe.future);
    final recovery = c.read(recoveryApplicationProvider.notifier);
    await recovery.refresh();
    expect(await recovery.takeCreatedCode(), isNull);
    for (final action in [
      recovery.createCode,
      recovery.rotateCode,
      recovery.retireCode,
      recovery.abandon,
      recovery.retry,
    ]) {
      await expectLater(
        action(),
        throwsA(
          isA<RecoveryApplicationException>().having(
            (e) => e.code,
            'code',
            'not_configured',
          ),
        ),
      );
    }
    expect(c.read(recoveryStatusProvider).readiness, RecoveryReadiness.absent);
    h.vault.lock();
    await expectLater(
      c.read(familyStoreProvider).assertWritable(),
      throwsStateError,
    );
  });

  test('unverifiable registry preserves pinned roots and local history for a later good snapshot', () async {
    final roots = jsonEncode(h.vault.opened.data['roots']);
    final local = jsonEncode(h.vault.opened.data['registryLocal']);
    final bad = Map<String, Object?>.from(h.phone.reg.toJson())
      ..['l'] = 'BBBBBBBBBBBBBBBBBBBBBB';
    await h.publish(registry: bad);
    await h.engine.sync();
    expect(h.engine.status, WebSyncStatus.pending);
    expect(jsonEncode(h.vault.opened.data['roots']), roots);
    expect(jsonEncode(h.vault.opened.data['registryLocal']), local);
    await h.publish();
    await h.engine.sync();
    expect(h.engine.status, WebSyncStatus.confirmed);
    expect(h.engine.hasRoots, isTrue);
  });

  test('UI receives the candidate when its whole action is set aside; mobile actions throw', () async {
    await h.publish(
      doc: h.phone.doc.set(h.phone.clock, Collections.policies, 'nora', {
        'hideOwnGifts': false,
      }),
    );
    await h.engine.sync();
    final store = WebFamilyStore(h.vault, h.engine);
    final c = ProviderContainer(
      overrides: [
        familyStoreProvider.overrideWithValue(store),
        syncControllerProvider.overrideWith(() => WebSyncController(h.engine)),
      ],
    );
    addTearDown(c.dispose);
    await c.read(familyControllerProvider.future);
    await c
        .read(familyControllerProvider.notifier)
        .upsertGift(
          const Gift(
            id: 'gift',
            recipientId: 'nora',
            title: 'Libro',
            status: GiftStatus.idea,
            rawStatus: 'idea',
            surprise: false,
            year: 2026,
          ),
        );
    expect(
      c
          .read(familyControllerProvider)
          .value!
          .doc
          .record(Collections.gifts, 'gift'),
      isNull,
    );
    expect(
      (await h.remote()).record(Collections.gifts, 'gift')?['title'],
      'Bufanda',
    );
    expect((await h.queue.entries()).single.setAside, isTrue);
    final reopenedStore = WebFamilyStore(h.vault, h.engine);
    final stored = (await reopenedStore.load())!;
    expect(
      reopenedStore.latestStoredStamp(stored.doc),
      (await h.queue.entries()).single.delta.maxStamp,
    );
    final sync = c.read(syncControllerProvider.notifier);
    await expectLater(
      sync.leaveFamily(),
      throwsA(isA<WebOperationException>()),
    );
    await expectLater(
      sync.removeDevice('aritz-phone'),
      throwsA(isA<WebOperationException>()),
    );
    await expectLater(
      sync.readyCredentials(),
      throwsA(isA<WebOperationException>()),
    );
  });

  test('original recipient remains checked after a remote move removed it from the gift', () async {
    final before = h.engine.candidate!;
    await h.engine.save(
      before,
      before.setChanged(
        HlcClock(node: 'web', last: before.maxStamp),
        Collections.gifts,
        'gift',
        {'title': 'Libro'},
      ),
    );
    var remote = h.phone.doc.set(h.phone.clock, Collections.gifts, 'gift', {
      'recipientId': 'leo',
    });
    remote = remote.set(h.phone.clock, Collections.policies, 'nora', {
      'hideOwnGifts': false,
    });
    await h.publish(doc: remote);
    await h.engine.sync();
    expect((await h.queue.entries()).single.setAside, isTrue);
    expect(h.worker.calls['PUT common'], isNull);
  });

  test('slots disappearing never remove a durable blocked mark, even after reopening', () async {
    final out = BytesBuilder()
      ..add([0x47, 0x48, 0x53, 0x02])
      ..add(List.filled(29, 0));
    for (final id in [kV2List, 'nora', 'aritz-phone']) {
      out
        ..addByte(id.length)
        ..add(ascii.encode(id));
    }
    out.add(List.filled(kSlotBodyBytesForTesting, 0));
    await h.publish(
      slots: [
        V2SlotChange(
          personId: 'nora',
          deviceId: 'aritz-phone',
          data: out.takeBytes(),
        ),
      ],
    );
    await h.engine.sync();
    expect(await h.queue.blockedPeople(), contains('nora'));
    await h.publish(
      slots: [
        const V2SlotChange(
          personId: 'nora',
          deviceId: 'aritz-phone',
          data: null,
        ),
      ],
    );
    await h.engine.sync();
    final before = h.engine.candidate!;
    await h.engine.save(before, edit(before, 'nora'));
    await h.engine.sync();
    expect((await h.queue.entries()).single.setAside, isTrue);
    expect(h.worker.calls['PUT common'], isNull);
    expect(h.worker.slotVersions(kV2Sync), isEmpty);
    h.vault.lock();
    await h.vault.unlock('123456');
    expect(await h.queue.blockedPeople(), contains('nora'));
  });

  test(
    'revoked first root switches to an already pinned active mobile',
    () async {
      final keys = await DeviceKeys.generate();
      final b = await DeviceRecord.create(
        keys: keys,
        listId: kV2List,
        deviceId: 'nora-phone',
        personId: 'nora',
      );
      final a = h.phone.record;
      final w = h.phone.reg.records.firstWhere((r) => r.kind == DeviceKind.web);
      var registry = await h.phone.reg.withDeclarations(
        records: [b],
        vouches: [
          await Vouch.create(keys: h.phone.keys, voucher: a, record: b),
          await Vouch.create(keys: keys, voucher: b, record: a),
          await Vouch.create(keys: keys, voucher: b, record: w),
        ],
        anchor: (await h.phone.view()).anchor,
      );
      h.worker.addCredentialForTesting(
        kV2Sync,
        b.deviceId,
        keys.serviceCredential,
      );
      await h.publish(registry: registry.toJson());
      await h.engine.sync();
      expect((h.vault.opened.data['roots'] as List).length, 2);
      final revocation = await Revocation.create(
        keys: keys,
        by: b,
        deviceId: a.deviceId,
      );
      registry = await registry.withRevocation(
        revocation,
        anchor: RegistryAnchor(
          deviceId: b.deviceId,
          signingKey: keys.publicKeys.signing,
        ),
      );
      await h.publish(registry: registry.toJson());
      await h.engine.sync();
      expect(h.engine.status, WebSyncStatus.confirmed);
      expect(h.engine.view!.me, 'nora-phone');
      expect(
        (h.vault.opened.data['roots'] as List).single['deviceId'],
        'nora-phone',
      );
    },
  );

  test('new signed web record without a mobile vouch is pending and does not upload', () async {
    final original = h.engine.candidate!;
    await h.engine.save(original, edit(original, 'nora'));
    final record = await DeviceRecord.create(
      keys: h.guest.keys,
      listId: kV2List,
      deviceId: h.guest.joined!.identity.deviceId,
      personId: 'leo',
      seq: 2,
      kind: DeviceKind.web,
    );
    final reg = await h.phone.reg.withRecord(
      record,
      anchor: (await h.phone.view()).anchor,
    );
    await h.publish(registry: reg.toJson());
    await h.engine.sync();
    expect(h.engine.status, WebSyncStatus.pending);
    expect(h.worker.calls['PUT common'], isNull);
    expect(await h.queue.entries(), hasLength(1));
  });

  test('removing a pending phone preserves its identified web until explicit removal', () async {
    final sponsor = h.phone;
    final webId = h.engine.auth.deviceId;
    final reviewer = await MemoryV2Phone.create(
      'nora-phone',
      'nora',
      7,
      familyKey: sponsor.familyKey,
      doc: sponsor.doc,
    );
    await vouchAll([sponsor, reviewer]);
    h.worker.addCredentialForTesting(
      kV2Sync,
      reviewer.identity.deviceId,
      reviewer.keys.serviceCredential,
    );
    await h.publish();
    await h.engine.sync();
    sponsor.reg = (await changePerson(
      registry: sponsor.reg,
      view: await sponsor.view(),
      myKeys: sponsor.keys,
      personId: 'nora',
    )).registry;
    await h.publish();
    reviewer.reg = sponsor.reg;
    final pending = await reviewer.view();
    expect(pending.member(webId), isNull);
    expect(
      pending.pending.map((d) => d.deviceId),
      contains(sponsor.identity.deviceId),
    );

    V2SyncOutcome? outcome;
    await devices.removeDevice(
      transport: h.client,
      local: reviewer,
      deviceId: sponsor.identity.deviceId,
      onSynced: (result) => outcome = result,
    );
    final after = await reviewer.view();
    expect(after.device(webId), isNull);
    expect(outcome!.unbackedCredentials, isNot(contains(webId)));
    expect(h.worker.devicesOf(kV2Sync)[webId], isFalse);
    final row = (await devices.familyDeviceRows(after))
        .singleWhere((r) => r.deviceId == webId);
    expect(row.isWeb, isTrue);
    expect(row.isInactiveWeb, isTrue);
    expect(row.personId, h.webPerson);

    await devices.removeDevice(
      transport: h.client,
      local: reviewer,
      deviceId: webId,
    );
    expect(h.worker.devicesOf(kV2Sync)[webId], isTrue);
    expect((await reviewer.view()).inactiveWebs, isEmpty);
  });

  test(
    'applies only a valid family key package directed to this web',
    () async {
      final nextKey = await FamilyKey.generate();
      final bundle = await KeyBundle.sealFamilyKey(
        sender: h.phone.keys,
        view: await h.phone.view(),
        toDevice: h.guest.joined!.identity.deviceId,
        epoch: (await h.phone.view()).epoch,
        familyKey: nextKey,
      );
      final bytes = await seal(
        doc: h.phone.doc.toJson(),
        listId: kV2List,
        fromNode: 'aritz-phone',
        at: '2026-11-13T12:00:00Z',
        key: nextKey,
      );
      await h.client.putList(
        h.phone.auth,
        version: h.worker.versionOf(kV2Sync)!,
        body: V2SnapshotUpload(
          common: bytes,
          registry: h.phone.reg.toJson(),
          keyPackages: [bundle.toJson()],
        ),
      );
      await h.engine.sync();
      expect(h.vault.opened.data['familyKey'], nextKey.toBase64Url());
      expect(h.engine.candidate!.canonicalJson(), h.phone.doc.canonicalJson());
    },
  );

  test('only PUT common; no registry, packages or slots; remote snapshot and real ack', () async {
    final reg = jsonEncode(h.worker.registryOf(kV2Sync));
    final puts = h.worker.calls['PUT list'];
    final before = h.engine.candidate!;
    await h.engine.save(before, edit(before, 'nora'));
    expect(await h.queue.entries(), hasLength(1));
    expect((h.vault.opened.data['snapshot'] as Map)['common'], isNotNull);
    expect(
      (await h.remote()).record(Collections.gifts, 'gift')!['title'],
      'Bufanda',
    );
    await h.engine.sync();
    expect(
      (await h.remote()).record(Collections.gifts, 'gift')!['title'],
      'Libro',
    );
    expect(await h.queue.entries(), isEmpty);
    expect(h.worker.calls['PUT list'], puts);
    expect(h.worker.calls['PUT common'], 1);
    expect(jsonEncode(h.worker.registryOf(kV2Sync)), reg);
    expect(h.worker.slotVersions(kV2Sync), isEmpty);
  });

  test('a second save is durable while the first PUT is in flight', () async {
    final before = h.engine.candidate!;
    await h.engine.save(before, edit(before, 'nora'));
    final arrived = Completer<void>();
    final release = Completer<void>();
    h.worker.beforePut = (_) async {
      arrived.complete();
      await release.future;
    };
    final sending = h.engine.sync();
    await arrived.future;
    final next = h.engine.candidate!;
    final saving = h.engine.save(next, edit(next, 'nora', id: 'second'));
    try {
      await saving.timeout(
        const Duration(seconds: 2),
        onTimeout: () => fail('The local save waited for the pending PUT'),
      );
      expect(await h.queue.entries(), hasLength(2));
    } finally {
      h.worker.beforePut = null;
      release.complete();
      await sending;
      await saving;
    }
  });

  test('requests during a read share a single follow-up read', () async {
    final arrived = Completer<void>();
    final release = Completer<void>();
    var reads = 0;
    final engine = WebSyncEngine(
      transport: SyncV2Client(
        base: h.client.base,
        sendRequest: (method, uri, {body, headers = const {}}) async {
          if (method == 'GET' &&
              uri.path == '/v2/lists/$kV2Sync' &&
              ++reads == 1) {
            arrived.complete();
            await release.future;
          }
          return h.worker.send(method, uri, body: body, headers: headers);
        },
      ),
      vault: h.vault,
      queue: h.queue,
      commonV2Ready: false,
    );
    addTearDown(engine.stop);
    final first = engine.sync();
    await arrived.future;
    final rest = List.generate(5, (_) => engine.requestSync());
    release.complete();
    await Future.wait([first, ...rest]);
    expect(reads, 2);
  });

  test('stopping clears confirmed status with the projection', () async {
    await h.engine.sync();
    expect(h.engine.status, WebSyncStatus.confirmed);
    h.engine.stop();
    expect(h.engine.status, isNot(WebSyncStatus.confirmed));
    expect(h.engine.candidate, isNull);
  });

  test('a failed local write can be distinguished and retried', () async {
    final before = h.engine.candidate!;
    h.store.beforeWrite = () => throw StateError('Storage unavailable');
    try {
      final saving = h.engine.save(before, edit(before, 'nora'));
      expect(h.engine.hasUnstoredChanges, isTrue);
      await expectLater(
        saving,
        throwsA(
          isA<WebOperationException>().having(
            (e) => e.operation,
            'operation',
            'localSaveFailed',
          ),
        ),
      );
      expect(h.engine.hasUnstoredChanges, isFalse);
      expect(await h.queue.entries(), isEmpty);
    } finally {
      h.store.beforeWrite = null;
    }
    await h.engine.save(before, edit(before, 'nora'));
    await h.engine.sync();
    expect(await h.queue.entries(), isEmpty);
    expect(h.worker.calls['PUT common'], 1);
  });

  test('a corrected draft clears only its own quota failure', () async {
    final work = WebPendingWork();
    final container = ProviderContainer(
      overrides: [
        familyStoreProvider.overrideWithValue(
          WebFamilyStore(h.vault, h.engine),
        ),
        syncControllerProvider.overrideWith(() => WebSyncController(h.engine)),
        webPendingWorkProvider.overrideWithValue(work),
      ],
    );
    addTearDown(container.dispose);
    await container.read(familyControllerProvider.future);
    final family = container.read(familyControllerProvider.notifier);
    Future<GiftWriteResult> revise(String id, String title) =>
        family.upsertGiftResult(
          Gift(
            id: id,
            recipientId: 'nora',
            title: title,
            status: GiftStatus.idea,
            rawStatus: 'idea',
            surprise: false,
            year: 2026,
          ),
        );
    var savingFirst = true;
    var savingSecond = false;
    final first = work.register(() => savingFirst);
    final second = work.register(() => savingSecond);
    h.store.beforeWrite = () => throw StateError('Storage unavailable');
    final saveError = isA<WebOperationException>().having(
      (error) => error.operation,
      'operation',
      'localSaveFailed',
    );
    try {
      await expectLater(revise('new-gift', 'Libro'), throwsA(saveError));
      expect(h.engine.hasFailedLocalSave, isTrue);
      savingFirst = false;
      savingSecond = true;
      await expectLater(revise('second-gift', 'Abrigo'), throwsA(saveError));
    } finally {
      h.store.beforeWrite = null;
    }
    savingFirst = true;
    savingSecond = false;
    expect(await revise('corrected-gift', 'Tren'), GiftWriteResult.saved);
    expect(h.engine.hasFailedLocalSave, isTrue, reason: 'second draft failed');
    work.unregister(second);
    expect(h.engine.hasFailedLocalSave, isFalse);
    expect(await h.queue.entries(), hasLength(1));
    work.unregister(first);
    await h.engine.sync();
    expect(await h.queue.entries(), isEmpty);
    final remote = await h.remote();
    expect(remote.record(Collections.gifts, 'new-gift'), isNull);
    expect(remote.record(Collections.gifts, 'second-gift'), isNull);
    expect(
      remote.record(Collections.gifts, 'corrected-gift')?['title'],
      'Tren',
    );
  });

  test('saving a gift in its editor clears a failed status change', () async {
    final work = WebPendingWork();
    final container = ProviderContainer(
      overrides: [
        familyStoreProvider.overrideWithValue(
          WebFamilyStore(h.vault, h.engine),
        ),
        syncControllerProvider.overrideWith(() => WebSyncController(h.engine)),
        webPendingWorkProvider.overrideWithValue(work),
      ],
    );
    addTearDown(container.dispose);
    await container.read(familyControllerProvider.future);
    final family = container.read(familyControllerProvider.notifier);
    h.store.beforeWrite = () => throw StateError('Storage unavailable');
    await expectLater(
      family.setGiftStatus('gift', GiftStatus.bought),
      throwsA(isA<WebOperationException>()),
    );
    expect(h.engine.hasFailedLocalSave, isTrue);
    h.store.beforeWrite = null;
    final editor = work.register(() => true);
    expect(
      await family.upsertGiftResult(
        const Gift(
          id: 'gift',
          title: 'Bufanda',
          recipientId: 'nora',
          status: GiftStatus.bought,
          rawStatus: 'bought',
          surprise: false,
          year: 2026,
        ),
      ),
      GiftWriteResult.saved,
    );
    expect(h.engine.hasFailedLocalSave, isFalse);
    expect(
      h.engine.candidate!.record(Collections.gifts, 'gift')?['status'],
      'bought',
    );
    work.unregister(editor);
  });

  for (final tombstone in [false, true]) {
    test(
      'policy false or tombstone blocks an entire action ($tombstone)',
      () async {
        var doc = h.phone.doc.set(h.phone.clock, Collections.policies, 'nora', {
          'hideOwnGifts': false,
        });
        if (tombstone) {
          doc = doc.delete(h.phone.clock, Collections.policies, 'nora');
        }
        await h.publish(doc: doc);
        await h.engine.sync();
        final before = h.engine.candidate!;
        var next = edit(before, 'nora');
        next = next.set(
          HlcClock(node: 'web-edit', last: next.maxStamp),
          Collections.occasions,
          'occasion',
          {'name': 'Invierno'},
        );
        await h.engine.save(before, next);
        final revision = await h.queue.currentRevision();
        expect((await h.queue.entries()).single.queueRevision, revision);
        await h.engine.sync();
        final entries = await h.queue.entries();
        expect(entries.single.setAside, isTrue);
        expect(entries.single.queueRevision, revision);
        expect(
          h.engine.candidate!.record(Collections.occasions, 'occasion'),
          isNull,
        );
        expect(h.worker.calls['PUT common'], isNull);
        expect(await h.queue.blockedPeople(), contains('nora'));
        h.engine.stop();
        h.vault.lock();
        await h.vault.unlock('123456');
        expect((await h.queue.entries()).single.queueRevision, revision);
      },
    );
  }

  test('before RG 4, moving a gift to a blocked person or away from one is refused, never queued', () async {
    Future<void> refused(FamilyDoc before, String person, String blocked) =>
        expectLater(
          h.engine.save(before, edit(before, person)),
          throwsA(
            isA<ProtectedPersonException>()
                .having((e) => e.personId, 'person', blocked)
                .having((e) => e.savedLocally, 'saved', isFalse)
                .having(
                  (e) => e.reason,
                  'reason',
                  ProtectedPersonReason.webUseMobile,
                ),
          ),
        );
    await h.publish(
      doc: h.phone.doc.set(h.phone.clock, Collections.policies, 'leo', {
        'hideOwnGifts': false,
      }),
    );
    await h.engine.sync();
    final beforeProtection = h.engine.candidate!;
    await refused(beforeProtection, 'leo', 'leo');
    // Now the old person is blocked; moving out must not launder its contents.
    await h.publish(
      doc: h.phone.doc.set(h.phone.clock, Collections.policies, 'nora', {
        'hideOwnGifts': false,
      }),
    );
    await h.engine.sync();
    await refused(beforeProtection, 'aritz', 'nora');
    expect(await h.queue.entries(), isEmpty);
    expect(h.engine.setAsideCount, 0);
    expect(h.engine.candidate!.record(Collections.gifts, 'gift'), isNull);
    expect(
      (await h.remote()).record(Collections.gifts, 'gift')?['recipientId'],
      'nora',
    );
  });

  test(
    '412 with a new protection reconstructs without the whole pending action',
    () async {
      final before = h.engine.candidate!;
      await h.engine.save(before, edit(before, 'nora'));
      h.worker.beforePut = (_) async {
        await h.publish(
          doc: h.phone.doc.set(h.phone.clock, Collections.policies, 'nora', {
            'hideOwnGifts': false,
          }),
        );
      };
      await h.engine.sync();
      expect((await h.queue.entries()).single.setAside, isTrue);
      expect(
        h.worker.calls['PUT common'],
        1,
        reason: 'only the stale attempt, never a retry with gift',
      );
      expect(
        (await h.remote()).record(Collections.gifts, 'gift')!['title'],
        'Bufanda',
      );
    },
  );

  test('no roots is pending and cannot publish', () async {
    await h.vault.saveData({...h.vault.opened.data, 'roots': <Object?>[]});
    final before = h.engine.candidate!;
    await h.engine.save(before, edit(before, 'nora'));
    await h.engine.sync();
    expect(h.engine.status, WebSyncStatus.pending);
    expect(h.worker.calls['PUT common'], isNull);
    expect(await h.queue.entries(), hasLength(1));
  });

  test('registry revocation disconnects without deleting encrypted pending changes', () async {
    final before = h.engine.candidate!;
    await h.engine.save(before, edit(before, 'nora'));
    final change = await revokeDevice(
      registry: h.phone.reg,
      view: await h.phone.view(),
      myKeys: h.phone.keys,
      deviceId: h.guest.joined!.identity.deviceId,
    );
    await h.publish(registry: change.registry.toJson());
    await h.engine.sync();
    expect(h.engine.status, WebSyncStatus.disconnected);
    expect((await h.store.read()).current!.entries, hasLength(1));
    expect(h.worker.calls['PUT common'], isNull);
  });

  test('socket 4401 disconnects; callbacks after stop never publish', () async {
    await h.engine.start();
    final before = h.engine.candidate!;
    await h.engine.save(before, edit(before, 'nora'));
    await h.client.revoke(h.phone.auth, h.guest.joined!.identity.deviceId);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(h.engine.status, WebSyncStatus.disconnected);
    expect((await h.store.read()).current!.entries, hasLength(1));
  });

  test(
    'network cut after PUT retains delta until a real confirmed receipt',
    () async {
      final before = h.engine.candidate!;
      await h.engine.save(before, edit(before, 'nora'));
      h.worker.tamper = (method, uri, response) {
        if (method == 'PUT' && uri.path.endsWith('/common')) {
          throw StateError('cut after write');
        }
        return response;
      };
      await expectLater(h.engine.sync(), throwsStateError);
      expect(await h.queue.entries(), hasLength(1));
      h.worker.tamper = null;
      await h.engine.sync();
      expect(await h.queue.entries(), isEmpty);
    },
  );

  test('a committed large web PUT with a lost response is sent once', () async {
    final before = h.engine.candidate!;
    final random = Random(23);
    final notes = base64Encode(
      List.generate(96 * 1024, (_) => random.nextInt(256)),
    );
    final after = before.set(
      HlcClock(node: h.engine.auth.deviceId, last: before.maxStamp),
      Collections.gifts,
      'gift',
      {'notes': notes},
    );
    await h.engine.save(before, after);
    var lost = false;
    h.worker.tamper = (method, uri, response) {
      if (!lost && method == 'PUT' && uri.path.endsWith('/common')) {
        expect(response.status, 200);
        lost = true;
        throw const SyncTransportException(
          SyncFailure.network,
          'lost response',
        );
      }
      return response;
    };
    await h.engine.sync();
    expect(lost, isTrue);
    expect(h.worker.calls['PUT common'], 1);
    expect(
      (await h.remote()).record(Collections.gifts, 'gift')!['notes'],
      notes,
    );
    expect(await h.queue.entries(), isEmpty);
  });

  group('activity (status line hint)', () {
    test('idle when nothing waits; uploading while admitted entries are '
        'unconfirmed; idle again once acked', () async {
      expect(h.engine.activity, WebSyncActivity.idle);
      final before = h.engine.candidate!;
      await h.engine.save(before, edit(before, 'nora'));
      expect(h.engine.activity, WebSyncActivity.uploading);
      h.worker.tamper = (method, uri, response) {
        if (method == 'PUT' && uri.path.endsWith('/common')) {
          throw StateError('cut after write');
        }
        return response;
      };
      await expectLater(h.engine.sync(), throwsStateError);
      expect(h.engine.activity, WebSyncActivity.uploading);
      h.worker.tamper = null;
      await h.engine.sync();
      expect(h.engine.activity, WebSyncActivity.idle);
    });

    test('a network failure reads offline and clears on the next success; '
        'onChanged fires on each change', () async {
      var changes = 0;
      final start = DateTime.utc(2026);
      var instant = start;
      final engine = WebSyncEngine(
        transport: h.client,
        vault: h.vault,
        queue: h.queue,
        onChanged: () => changes++,
        now: () => instant,
        monotonicNow: () => instant.difference(start),
      );
      addTearDown(engine.stop);
      h.worker.offline = true;
      await engine.requestSync();
      expect(engine.activity, WebSyncActivity.offline);
      expect(changes, 1);
      h.worker.offline = false;
      instant = instant.add(const Duration(seconds: 5));
      await engine.requestSync();
      expect(engine.activity, WebSyncActivity.idle);
      expect(changes, greaterThanOrEqualTo(2));
    });

    test('a revoked list is disconnected, never offline', () async {
      await h.client.revoke(h.phone.auth, h.guest.joined!.identity.deviceId);
      await h.engine.sync().catchError((Object _) {});
      expect(h.engine.status, WebSyncStatus.disconnected);
      expect(h.engine.activity, isNot(WebSyncActivity.offline));
    });

    for (final (label, responseBody, contentType, disconnected, fallback) in [
      ('revoked', '{"error":"revoked"}', 'application/json', true, false),
      (
        'replacement',
        '{"error":"credential_replaced"}',
        'application/json',
        true,
        false,
      ),
      (
        'fallback revoked',
        '{"error":"revoked"}',
        'application/json',
        true,
        true,
      ),
      ('HTML 403', '<html>Blocked</html>', 'text/html', false, false),
    ]) {
      test(
        'capability announcement handles $label after a good read',
        () async {
          if (!fallback) await h.client.announceCommonFormat(h.engine.auth, 2);
          h.engine.stop();
          final formats = <Object?>[];
          final engine = WebSyncEngine(
            transport: SyncV2Client(
              base: h.client.base,
              sendRequest: (method, uri, {body, headers = const {}}) {
                if (!uri.path.endsWith('/capability')) {
                  return h.worker.send(
                    method,
                    uri,
                    body: body,
                    headers: headers,
                  );
                }
                formats.add((body as Map)['commonFormat']);
                if (fallback && formats.length == 1) {
                  return Future.value(
                    SyncResponse(
                      400,
                      const {},
                      Uint8List.fromList(
                        utf8.encode('{"error":"common_format_unsupported"}'),
                      ),
                    ),
                  );
                }
                return Future.value(
                  SyncResponse(403, {
                    'content-type': contentType,
                  }, Uint8List.fromList(utf8.encode(responseBody))),
                );
              },
              openSocket: (_, _) => const Stream.empty(),
            ),
            vault: h.vault,
            queue: h.queue,
            commonV2Ready: true,
          );
          addTearDown(engine.stop);
          await engine.acceptRg4PrivacyNotice();
          final id = await h.queue.add(
            edit(FamilyDoc.empty(kV2List), 'nora', id: 'queued'),
            setAside: true,
          );
          final queued = (await h.store.read()).current!.entries[id];
          await engine.sync();
          if (disconnected) {
            expect(engine.status, WebSyncStatus.disconnected);
            expect(engine.candidate, isNull);
          } else {
            expect(engine.status, WebSyncStatus.confirmed);
            expect(engine.candidate, isNotNull);
          }
          expect(formats, fallback ? [4, 2] : [4]);
          expect((await h.store.read()).current!.entries, {id: queued});
        },
      );
    }

    for (final (label, body, contentType) in [
      ('HTML 403', '<html>Blocked</html>', 'text/html'),
      ('unknown 403', '{"error":"edge_denied"}', 'application/json'),
    ]) {
      test('$label retries a queued edit at Retry-After', () async {
        final socket = StreamController<SyncEvent>();
        final errors = <Object>[];
        final engine = WebSyncEngine(
          transport: SyncV2Client(
            base: h.client.base,
            sendRequest: h.worker.send,
            openSocket: (_, _) => socket.stream,
          ),
          vault: h.vault,
          queue: h.queue,
          onError: errors.add,
        );
        addTearDown(() {
          engine.stop();
          unawaited(socket.close());
        });
        await engine.sync();
        await engine.start(afterUnlock: true);
        socket.add(const SyncOpenEvent());
        socket.add(SyncHelloEvent(engine.version));
        await Future<void>.delayed(Duration.zero);
        final before = engine.candidate!;
        await engine.save(before, edit(before, 'nora'));
        final elapsed = Stopwatch()..start();
        final retried = Completer<Duration>();
        var reads = 0;
        h.worker.tamper = (method, uri, response) {
          if (method != 'GET' || uri.path != '/v2/lists/$kV2Sync') {
            return response;
          }
          if (++reads != 1) {
            if (!retried.isCompleted) retried.complete(elapsed.elapsed);
            return response;
          }
          return SyncResponse(403, {
            'content-type': contentType,
            'retry-after': '6',
          }, Uint8List.fromList(utf8.encode(body)));
        };
        await engine.requestSync();
        expect(engine.status, isNot(WebSyncStatus.disconnected));
        expect(await h.queue.entries(), hasLength(1));
        expect(
          errors.single,
          isA<SyncTransportException>()
              .having((e) => e.failure, 'failure', SyncFailure.server)
              .having(
                (e) => e.retryAfter,
                'retry after',
                const Duration(seconds: 6),
              ),
        );
        expect(
          await retried.future.timeout(const Duration(seconds: 10)),
          greaterThanOrEqualTo(const Duration(seconds: 6)),
        );
        for (var i = 0; i < 50 && (await h.queue.entries()).isNotEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(await h.queue.entries(), isEmpty);
      });
    }

    test('a refused action still leaves a backup read scheduled', () async {
      final socket = StreamController<SyncEvent>();
      final refreshed = Completer<void>();
      final errors = <Object>[];
      final engine = WebSyncEngine(
        transport: SyncV2Client(
          base: h.client.base,
          sendRequest: h.worker.send,
          openSocket: (_, _) => socket.stream,
        ),
        vault: h.vault,
        queue: h.queue,
        onError: errors.add,
        refreshInterval: const Duration(milliseconds: 100),
      );
      addTearDown(() {
        engine.stop();
        unawaited(socket.close());
      });
      await engine.sync();
      await engine.start(afterUnlock: true);
      var attempts = 0;
      h.worker.tamper = (method, uri, response) {
        if (method != 'GET' || uri.path != '/v2/lists/$kV2Sync') {
          return response;
        }
        if (++attempts == 1) {
          return SyncResponse(
            403,
            const {},
            Uint8List.fromList(utf8.encode('{"error":"forbidden_role"}')),
          );
        }
        if (!refreshed.isCompleted) refreshed.complete();
        return response;
      };
      await engine.requestSync();
      expect(errors.single, isA<V2ForbiddenException>());
      await refreshed.future.timeout(const Duration(seconds: 2));
    });

    test('HTML during sync preserves pairing and retries before a Worker 404 '
        'disconnects the web', () async {
      final start = DateTime.utc(2026);
      var instant = start;
      final engine = WebSyncEngine(
        transport: h.client,
        vault: h.vault,
        queue: h.queue,
        now: () => instant,
        monotonicNow: () => instant.difference(start),
      );
      addTearDown(engine.stop);
      final header = h.vault.opened.header;
      final path = '/v2/lists/${header.syncId}';
      var attempts = 0;
      h.worker.tamper = (method, uri, r) {
        if (method != 'GET' || uri.path != path) return r;
        attempts++;
        return SyncResponse(
          attempts == 2 ? 410 : 404,
          const {},
          Uint8List.fromList(
            utf8.encode(
              attempts < 3 ? '<html>Not found</html>' : '{"error":"not_found"}',
            ),
          ),
        );
      };
      await engine.requestSync();
      expect(engine.status, isNot(WebSyncStatus.disconnected));
      expect(h.vault.opened.header.syncId, header.syncId);
      expect(h.vault.opened.header.deviceId, header.deviceId);
      expect(attempts, 1);
      await engine.requestSync();
      expect(attempts, 1, reason: 'waits before retrying');

      instant = instant.add(const Duration(seconds: 5));
      await engine.requestSync();
      expect(attempts, 2);
      expect(engine.status, isNot(WebSyncStatus.disconnected));
      expect(h.vault.opened.header.deviceId, header.deviceId);

      instant = instant.add(const Duration(seconds: 15));
      await engine.requestSync();
      expect(attempts, 3);
      expect(engine.status, WebSyncStatus.disconnected);
    });
  });

  test(
    'cancellation during encryption/network cannot publish or ack late',
    () async {
      final before = h.engine.candidate!;
      await h.engine.save(before, edit(before, 'nora'));
      final arrived = Completer<void>(), release = Completer<void>();
      h.worker.beforePut = (_) async {
        arrived.complete();
        await release.future;
      };
      final sync = h.engine.sync();
      await arrived.future;
      h.engine.stop();
      h.vault.lock();
      release.complete();
      await expectLater(sync, throwsStateError);
      expect((await h.store.read()).current!.entries, hasLength(1));
    },
  );

  test('FamilyController deletion indirects become one delta and UI sees candidate', () async {
    final doc = h.phone.doc
        .set(h.phone.clock, Collections.occasions, 'winter', {
          'name': 'Invierno',
        })
        .set(h.phone.clock, Collections.gifts, 'gift', {
          'occasionId': 'winter',
        });
    await h.publish(doc: doc);
    await h.engine.sync();
    final store = WebFamilyStore(h.vault, h.engine);
    final container = ProviderContainer(
      overrides: [familyStoreProvider.overrideWithValue(store)],
    );
    addTearDown(container.dispose);
    await container.read(familyControllerProvider.future);
    await container
        .read(familyControllerProvider.notifier)
        .deleteOccasion('winter');
    final entries = await h.queue.entries();
    expect(entries, hasLength(1));
    expect(
      entries.single.delta.record(Collections.occasions, 'winter')!.isDeleted,
      isTrue,
    );
    expect(
      entries.single.delta.record(Collections.gifts, 'gift')!.fields.keys,
      ['occasionId'],
    );
    expect(
      entries.single.delta.record(Collections.gifts, 'gift')!['occasionId'],
      isNull,
    );
    await expectLater(
      store.saveSelfRecipient('nora'),
      throwsA(isA<WebOperationException>()),
    );
    await expectLater(store.clear(), throwsA(isA<WebOperationException>()));
    expect(
      () => container.read(familyControllerProvider.notifier).familyKey,
      throwsA(isA<WebOperationException>()),
    );
  });
}
