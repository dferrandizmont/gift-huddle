import '../data/recovery_transport.dart';
import '../data/sync_transport.dart';
import '../data/sync_transport_common.dart' show SyncResponse;
import '../data/sync_transport_v2.dart';
import 'v2_family_lock.dart';

/// What a round asks the server for with the family lock taken gives way to
/// the person: seen from the round, the network was cut.
///
/// Only for requests that can be repeated and do no harm if the server gets
/// them late, because giving one up does not take it back: reads, the receipt
/// of an invitation and the replacement of the recovery copy, which names the
/// revision it replaces. Deleting a list or a recovery code, or creating
/// anything, always waits for its answer.
const _gaveWay = SyncTransportException(
  SyncFailure.network,
  'somebody waits for the family',
);

/// [transport] for the requests made with [lock] taken.
SyncV2Transport givingWay(SyncV2Transport transport, V2FamilyLock lock) {
  if (transport is! SyncV2Client) return transport;
  return SyncV2Client(
    base: transport.base,
    openSocket: transport.openSocket,
    sendRequest: (method, uri, {body, headers = const {}}) {
      Future<SyncResponse> send() =>
          transport.sendRequest(method, uri, body: body, headers: headers);
      final receipt = method == 'DELETE' && uri.path.endsWith('/checkpoint');
      return method == 'GET' || receipt
          ? lock.whileNobodyWaits(send, gaveUp: _gaveWay)
          : send();
    },
  );
}

/// The same for the upkeep of the recovery copy.
class RecoveryGivingWay implements RecoveryTransport {
  const RecoveryGivingWay(this._transport, this._lock);

  final RecoveryTransport _transport;
  final V2FamilyLock _lock;

  @override
  Future<RecoveryResponse> send(RecoveryRequest request) {
    final replaces =
        request.method == 'PUT' &&
        !request.headers.containsKey('X-Recovery-Operation');
    return request.method == 'GET' || replaces
        ? _lock.whileNobodyWaits(
            () => _transport.send(request),
            gaveUp: _gaveWay,
          )
        : _transport.send(request);
  }
}
