import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'sync_connectivity_stub.dart'
    if (dart.library.io) 'sync_connectivity_native.dart';

/// Platform events before they are shared across family containers.
final syncConnectivityEventsProvider = Provider<Stream<bool> Function()>(
  (ref) => syncConnectivityEvents,
);

/// Changes in the default network path. The Worker can still be unreachable.
final syncConnectivityProvider = Provider<Stream<bool>>((ref) {
  final events = ref.watch(syncConnectivityEventsProvider);
  final changes = StreamController<bool>.broadcast();
  StreamSubscription<bool>? native;
  bool? latest;
  ref.onDispose(() {
    unawaited(native?.cancel());
    unawaited(changes.close());
  });
  return Stream<bool>.multi((listener) {
    if (latest case final value?) listener.add(value);
    final subscription = changes.stream.listen(
      listener.add,
      onError: listener.addError,
      onDone: listener.close,
    );
    listener.onCancel = subscription.cancel;
    if (!changes.isClosed) {
      native ??= events().listen(
        (available) {
          latest = available;
          changes.add(available);
        },
        onError: changes.addError,
        onDone: changes.close,
      );
    }
  }, isBroadcast: true);
});
