import 'dart:io' show Platform;

import 'package:flutter/services.dart';

const _channel = EventChannel('com.dferrandizmont.regalos/sync_connectivity');

Stream<bool> syncConnectivityEvents() {
  if (!Platform.isAndroid && !Platform.isIOS) return const Stream.empty();
  return _channel
      .receiveBroadcastStream()
      .where((event) => event is bool)
      .cast<bool>()
      .distinct();
}
