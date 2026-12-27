import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/family/data/storage_native.dart';

import 'memory_stores.dart';

/// A FakePhone store that exercises the native Dart adapter and counts only
/// reads that reach the platform channel.
class FakeKeychain extends MemorySecretStore {
  FakeKeychain() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, _handleCall);
    addTearDown(() async {
      await eraseAllSecrets();
      messenger.setMockMethodCallHandler(_channel, null);
    });
  }

  static const _channel = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );
  final _store = FlutterSecretStore();
  final reads = <String, int>{};
  Future<void> Function(MethodCall)? beforeCall;

  /// Keys that the platform answers as missing although it holds them.
  final unread = <String>{};

  Future<Object?> _handleCall(MethodCall call) async {
    await beforeCall?.call(call);
    switch (call.method) {
      case 'read':
        final key = call.arguments['key'] as String;
        reads.update(key, (count) => count + 1, ifAbsent: () => 1);
        return unread.contains(key) ? null : await super.read(key);
      case 'readAll':
        return Map.of(values);
      case 'write':
        await super.write(
          call.arguments['key'] as String,
          call.arguments['value'] as String,
        );
        return null;
      case 'delete':
        await super.delete(call.arguments['key'] as String);
        return null;
      case 'deleteAll':
        await super.eraseAllSecrets();
        return null;
      default:
        throw MissingPluginException(call.method);
    }
  }

  @override
  Future<String?> read(String key) => _store.read(key);

  @override
  Future<void> write(String key, String value) => _store.write(key, value);

  @override
  Future<void> delete(String key) => _store.delete(key);

  @override
  Future<void> eraseAllSecrets() => _store.eraseAllSecrets();
}
