// Which requests give way to somebody who waits for the family, and which
// ones never do.
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/features/sync/application/giving_way.dart';
import 'package:regalos/features/sync/application/v2_family_lock.dart';
import 'package:regalos/features/sync/data/recovery_transport.dart';
import 'package:regalos/features/sync/data/sync_transport.dart';
import 'package:regalos/features/sync/data/sync_transport_common.dart'
    show SyncResponse;
import 'package:regalos/features/sync/data/sync_transport_v2.dart';

void main() {
  test('a request gives way only to who is in front of the screen, and only '
      'after a while', () async {
    final lock = V2FamilyLock();
    Future<String> ask(Future<String> answer) =>
        lock.run(() => lock.whileNobodyWaits(() => answer, gaveUp: 'gave up'));
    // Quick enough: nobody notices.
    final quick = ask(
      Future.delayed(const Duration(milliseconds: 200), () => 'answer'),
    );
    expect(await lock.runSoon(() async => 'edit'), 'edit');
    expect(await quick, 'answer');
    // Work of the phone itself waits as long as it takes.
    final slow = ask(
      Future.delayed(const Duration(milliseconds: 1500), () => 'answer'),
    );
    await lock.run(() async {});
    expect(await slow, 'answer');
    // Somebody waits: this request and the next ones of the same work.
    final given = <Object>[];
    final work = lock.run(() async {
      for (var i = 0; i < 3; i++) {
        try {
          await lock.whileNobodyWaits(
            () => Completer<void>().future,
            gaveUp: 'gave up',
          );
        } on String catch (error) {
          given.add(error);
        }
      }
    });
    final watch = Stopwatch()..start();
    await lock.runSoon(() async {});
    expect(watch.elapsed, lessThan(const Duration(milliseconds: 1600)));
    await work;
    expect(given, hasLength(3));
    expect(await ask(Future.value('again')), 'again');
    // Its own errors are its own.
    await expectLater(
      lock.run(
        () => lock.whileNobodyWaits<void>(
          () async => throw StateError('broken'),
          gaveUp: 'gave up',
        ),
      ),
      throwsStateError,
    );
  });

  /// Whether [ask] ends while the server does not answer and somebody waits.
  Future<bool> gaveUp(
    V2FamilyLock lock,
    Completer<void> network,
    Future<Object?> Function() ask,
  ) async {
    Object? failure;
    var ended = false;
    final work = lock.run(() async {
      try {
        await ask();
      } on Object catch (error) {
        failure = error;
      }
      ended = true;
    });
    final person = lock.runSoon(() async {});
    await Future<void>.delayed(V2FamilyLock.patience * 1.5);
    final given = ended;
    if (given) {
      expect((failure! as SyncTransportException).failure, SyncFailure.network);
    }
    network.complete();
    await work;
    await person;
    return given;
  }

  final id = encodeBase64Url(List.filled(16, 7));
  final auth = V2Auth(syncId: id, deviceId: id, credential: Uint8List(32));

  <String, (bool, Future<Object?> Function(SyncV2Transport))>{
    'reading the list': (true, (t) => t.getList(auth)),
    'the receipt of an invitation': (
      true,
      (t) async {
        await t.releaseInviteCheckpoint(id, credential: Uint8List(32));
        return null;
      },
    ),
    'deleting the list': (false, (t) => t.deleteList(auth, version: 1)),
    'retiring the list': (
      false,
      (t) => t.deleteList(auth, version: 1, automaticRetirement: true),
    ),
    'removing a phone or anything that is sent': (
      false,
      (t) => t.announceCommonFormat(auth, 4),
    ),
  }.forEach((name, request) {
    test(
      '$name ${request.$1 ? 'gives way' : 'waits for its answer'}',
      () async {
        final lock = V2FamilyLock();
        final network = Completer<void>();
        final transport = givingWay(
          SyncV2Client(
            base: Uri.parse('https://sync.test'),
            sendRequest: (method, uri, {body, headers = const {}}) async {
              await network.future;
              return SyncResponse(404, const {}, Uint8List(0));
            },
          ),
          lock,
        );
        expect(
          await gaveUp(lock, network, () => request.$2(transport)),
          request.$1,
        );
      },
    );
  });

  <String, (bool, RecoveryRequest)>{
    'reading the copy': (true, RecoveryRequest('GET', '/v2/recoveries/x')),
    'replacing the copy': (
      true,
      RecoveryRequest(
        'PUT',
        '/v2/lists/x/recoveries/y',
        headers: const {'If-Match': '"3"'},
      ),
    ),
    'creating a code': (
      false,
      RecoveryRequest(
        'PUT',
        '/v2/lists/x/recoveries/y',
        headers: const {'If-Match': '"0"', 'X-Recovery-Operation': 'z'},
      ),
    ),
    'changing the code': (
      false,
      RecoveryRequest('POST', '/v2/lists/x/recoveries/y/rotation'),
    ),
    'removing the code': (
      false,
      RecoveryRequest('DELETE', '/v2/lists/x/recoveries/y'),
    ),
  }.forEach((name, request) {
    test(
      '$name ${request.$1 ? 'gives way' : 'waits for its answer'}',
      () async {
        final lock = V2FamilyLock();
        final network = Completer<void>();
        final transport = RecoveryGivingWay(_Hanging(network.future), lock);
        expect(
          await gaveUp(lock, network, () => transport.send(request.$2)),
          request.$1,
        );
      },
    );
  });
}

class _Hanging implements RecoveryTransport {
  _Hanging(this._network);

  final Future<void> _network;

  @override
  Future<RecoveryResponse> send(RecoveryRequest request) async {
    await _network;
    return RecoveryResponse(204);
  }
}
