import 'dart:typed_data';

import 'family_session.dart';
import 'storage.dart';

/// [inner] while [session] is open. Whoever keeps a store after its family
/// was closed (a request that answers late, a queued transaction) can no
/// longer read or write through it.
///
/// It offers the same optional capabilities as [inner], because the callers
/// decide by type what they can list, compare or erase.
SecretStore sessionSecretStore(FamilySession session, SecretStore inner) =>
    switch (inner) {
      ErasableSecretStore() && ListableSecretStore() =>
        _ErasableListableSecrets(session, inner),
      ErasableSecretStore() => _ErasableSecrets(session, inner),
      ListableSecretStore() => _ListableSecrets(session, inner),
      _ => _Secrets(session, inner),
    };

/// Like [sessionSecretStore], for files.
FileStore sessionFileStore(FamilySession session, FileStore inner) =>
    switch (inner) {
      ListableFileStore() && FileRevisionStore() => _ListableRevisionFiles(
        session,
        inner,
      ),
      ListableFileStore() => _ListableFiles(session, inner),
      FileRevisionStore() => _RevisionFiles(session, inner),
      _ => _Files(session, inner),
    };

class _Secrets implements SecretStore {
  _Secrets(this._session, this._inner);

  final FamilySession _session;
  final SecretStore _inner;

  @override
  Future<String?> read(String key) => _session.run(() => _inner.read(key));

  @override
  Future<void> write(String key, String value) =>
      _session.run(() => _inner.write(key, value));

  @override
  Future<void> delete(String key) => _session.run(() => _inner.delete(key));
}

mixin _Listing on _Secrets implements ListableSecretStore {
  @override
  Future<List<String>> listKeys() =>
      _session.run((_inner as ListableSecretStore).listKeys);
}

mixin _Erasing on _Secrets implements ErasableSecretStore {
  @override
  Future<void> eraseAllSecrets() =>
      _session.run((_inner as ErasableSecretStore).eraseAllSecrets);
}

class _ListableSecrets = _Secrets with _Listing;
class _ErasableSecrets = _Secrets with _Erasing;
class _ErasableListableSecrets = _Secrets with _Listing, _Erasing;

class _Files implements FileStore {
  _Files(this._session, this._inner);

  final FamilySession _session;
  final FileStore _inner;

  @override
  Future<Uint8List?> read(String name) => _session.run(() => _inner.read(name));

  @override
  Future<void> writeAtomic(String name, Uint8List bytes) =>
      _session.run(() => _inner.writeAtomic(name, bytes));

  @override
  Future<void> delete(String name) => _session.run(() => _inner.delete(name));
}

mixin _ListingFiles on _Files implements ListableFileStore {
  @override
  Future<List<String>> listNames() =>
      _session.run((_inner as ListableFileStore).listNames);
}

mixin _Revisions on _Files implements FileRevisionStore {
  @override
  Future<Object?> readRevision(String name, {required int headerLength}) =>
      _session.run(
        () => (_inner as FileRevisionStore).readRevision(
          name,
          headerLength: headerLength,
        ),
      );
}

class _ListableFiles = _Files with _ListingFiles;
class _RevisionFiles = _Files with _Revisions;
class _ListableRevisionFiles = _Files with _ListingFiles, _Revisions;
