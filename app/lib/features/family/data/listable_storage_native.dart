import 'storage.dart';
import 'storage_native.dart' show FlutterSecretStore, kSecureStorage;

export 'storage_native.dart' show createFileStore;

class _ListableFlutterSecretStore extends FlutterSecretStore
    implements ListableSecretStore {
  @override
  Future<List<String>> listKeys() async =>
      (await kSecureStorage.readAll()).keys.toList();
}

SecretStore createSecretStore() => _ListableFlutterSecretStore();
