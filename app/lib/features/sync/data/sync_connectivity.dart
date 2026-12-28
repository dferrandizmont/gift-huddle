import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'sync_connectivity_stub.dart'
    if (dart.library.io) 'sync_connectivity_native.dart';

/// Changes in the default network path. The Worker can still be unreachable.
final syncConnectivityProvider = Provider<Stream<bool>>(
  (ref) => syncConnectivityEvents(),
);
