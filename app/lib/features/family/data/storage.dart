import 'dart:convert';
import 'dart:typed_data';

/// Almacenamiento seguro de claves y textos pequeños (Keystore en Android,
/// Keychain en iOS). Se abstrae para poder probar sin plugins.
abstract interface class SecretStore {
  /// Lee un valor, o `null` si no existe.
  Future<String?> read(String key);

  /// Guarda un valor.
  Future<void> write(String key, String value);

  /// Borra un valor (no falla si no existe).
  Future<void> delete(String key);
}

/// Ficheros privados de la app, por nombre.
abstract interface class FileStore {
  /// Lee un fichero, o `null` si no existe.
  Future<Uint8List?> read(String name);

  /// Escribe un fichero de forma atómica: nunca queda a medias.
  Future<void> writeAtomic(String name, Uint8List bytes);

  /// Borra un fichero (no falla si no existe).
  Future<void> delete(String name);
}

/// Revision of an atomically replaced file whose header changes on each write.
abstract interface class FileRevisionStore implements FileStore {
  /// Metadata and the first [headerLength] bytes, or null if absent.
  Future<Object?> readRevision(String name, {required int headerLength});
}

Future<Object?> readStorageRevision(
  FileStore store,
  String name, {
  required int headerLength,
}) async {
  if (store is FileRevisionStore) {
    return store.readRevision(name, headerLength: headerLength);
  }
  final bytes = await store.read(name);
  if (bytes == null) return null;
  return (bytes.length, base64Encode(bytes.take(headerLength).toList()));
}

/// Confirmed cryptographic erasure, including secrets unknown to this version.
abstract interface class ErasableSecretStore implements SecretStore {
  Future<void> eraseAllSecrets();
}

/// Remembers what it read, also that a name was not there.
abstract interface class CachedSecretStore implements SecretStore {
  /// Everything is read again from the keychain. «Try again» depends on it: a
  /// keychain that answered «nothing» once would keep answering it.
  Future<void> forgetReads();
}

/// Inventory of secure-storage names without exposing stored values.
abstract interface class ListableSecretStore implements SecretStore {
  Future<List<String>> listKeys();
}

/// Physical inventory without filtering names for family operations.
abstract interface class VerifiableSecretStore implements SecretStore {
  Future<bool> isPhysicallyEmpty();
}

/// Require a physical inventory after an installation-wide wipe.
Future<void> requireEmptySecretStore(SecretStore store) async {
  final empty = switch (store) {
    VerifiableSecretStore physical => await physical.isPhysicallyEmpty(),
    ListableSecretStore listable => (await listable.listKeys()).isEmpty,
    _ => false,
  };
  if (!empty) {
    throw StateError('secure storage could not be verified empty');
  }
}

/// Flat directory inventory independent of encrypted indexes.
abstract interface class ListableFileStore implements FileStore {
  Future<List<String>> listNames();
}
