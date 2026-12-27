import 'storage.dart';
import 'storage_native.dart' show FlutterSecretStore;

export 'storage_native.dart' show createFileStore;

class _ListableFlutterSecretStore extends FlutterSecretStore
    implements ListableSecretStore {
  @override
  Future<List<String>> listKeys() => listPhysicalKeys();
}

SecretStore createSecretStore() => _ListableFlutterSecretStore();
