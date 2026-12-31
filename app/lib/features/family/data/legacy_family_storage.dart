part of 'generation_storage.dart';

/// One pair of handles shares the namespace authority of the installed family.
class LegacyFamilyStorage {
  LegacyFamilyStorage(SecretStore secrets, FileStore files)
    : this._(_LegacyNamespaces(secrets, files));

  LegacyFamilyStorage._(_LegacyNamespaces namespaces)
    : secrets = _LegacySecretStore(namespaces),
      files = _LegacyFileStore(namespaces);

  final ListableSecretStore secrets;
  final ListableFileStore files;

  /// Whether [name] is one that the inherited family writes. It says nothing
  /// about the owner of a generation, which only the stores above check.
  static bool knows(String name, {required bool file}) =>
      _LegacyNamespaces._known(name, file: file);
}

final _workspacePrefix = RegExp(
  r'^(generation|recovery\.read)\.([A-Za-z0-9_-]{22})\.',
);

const _legacySecretNames = {
  generationDirectoryKey,
  legacyFamilyNamespaceKey,
  renewalJournalEncryptionKey,
  'device.keys',
  'device.surpriseKeys',
  'sync.neverShared',
  'family.manifestKey',
  'family.identity',
  'family.key',
  'family.localKey',
  'family.scopePeople',
  'family.syncV2',
  'family.syncV2State',
  'family.syncRevision',
  'family.legacyV1',
  'family.v1ProofKey',
  'family.pendingV2',
  'family.orphans',
  'family.selfPersonChange',
  'family.pairingPendingGuest',
  'family.pendingAutomaticRetirement',
  'family.removalCoverage',
  'family.commonKeysMarker',
  'family.commonFormatFloor',
  'family.commonKeyMode',
  'family.retainedPending',
  'family.surpriseMigrationFiles',
  'family.remoteSyncEnabled',
  'family.recoveryRemovalPending',
  'family.pendingInviteAcknowledgement',
  'family.recoveryConfigured',
  'family.recoveryDirty',
  'family.recoverySetup',
  'family.recoveryActivation',
  'family.recoveryPersonInvalidation',
  'family.recoveryRestoring',
  'family.recoveryJournalKey',
  'family.transferred',
};

const _legacyFileNames = {
  'family.doc',
  'family.registry',
  'family.slots',
  'family.commonkeys',
  'family.retainedcommons',
  'family.surpriseMigration',
  'family.protection',
  'family.recoverySlotManifest',
  'family.recoverySlotCache',
  'family.recoveryBootstrap',
  'family.recoveryFloors',
  'family.manifest',
  'family.renewalJournal',
  'family.recoveryJournal',
  recoveryWorkspaceAgeFile,
};

/// Key of a recovery journal set aside by its repair.
final _legacySecretPatterns = RegExp(
  r'^family\.recoveryJournalKeptKey\.[0-9a-f]{64}$',
);

final _legacyFilePatterns = RegExp(
  r'^family\.(?:(?:scope|overflow)\.[A-Za-z0-9_-]{1,128}'
  r'|(?:giftDeletes|recoverySlot|surpriseMigration)\.[A-Za-z0-9_-]{43}'
  r'|(?:retained|recoveryJournalKept)\.[0-9a-f]{64})$',
);

class _LegacyNamespaces {
  _LegacyNamespaces(this.secrets, this.files);

  final SecretStore secrets;
  final FileStore files;
  final _workspace = Object();

  Future<T> inWorkspace<T>(String prefix, Future<T> Function() task) {
    final match = _workspacePrefix.firstMatch(prefix);
    if (match == null || match[0] != prefix) {
      throw const FormatException('invalid temporary workspace');
    }
    return runZoned(task, zoneValues: {_workspace: prefix});
  }

  Future<Set<String>> _registered() async {
    final directory = await GenerationDirectory.read(secrets);
    return {
      if (directory != null)
        for (final id in directory.entries.keys) directory.prefixFor(id),
    };
  }

  Future<bool> _owns(String prefix, Set<String> registered) async {
    if (prefix == Zone.current[_workspace] || registered.contains(prefix)) {
      return true;
    }
    if (prefix.startsWith('generation.')) {
      if (prefix == await legacyFamilyPrefix(secrets)) return true;
    }
    final age = await files.read('$prefix$recoveryWorkspaceAgeFile');
    if (age != null) {
      final timestamp = int.tryParse(utf8.decode(age, allowMalformed: true));
      if (timestamp != null && timestamp >= 0) return true;
    }
    // Older readers saved their device credential before their first file.
    return prefix.startsWith('recovery.read.') &&
        await secrets.read('${prefix}device.keys') != null;
  }

  static bool _known(String name, {required bool file}) {
    if (!isFlatStorageName(name)) return false;
    var relative = name.substring(_workspacePrefix.firstMatch(name)?.end ?? 0);
    if (!file) {
      return _legacySecretNames.contains(relative) ||
          _legacySecretPatterns.hasMatch(relative);
    }
    if (relative.endsWith('.tmp')) {
      relative = relative.substring(0, relative.length - '.tmp'.length);
    }
    return _legacyFileNames.contains(relative) ||
        _legacyFilePatterns.hasMatch(relative);
  }

  Future<String> checked(String name, {required bool file}) async {
    if (_known(name, file: file)) {
      final prefix = _workspacePrefix.firstMatch(name)?[0];
      if (prefix == null ||
          prefix == Zone.current[_workspace] ||
          await _owns(prefix, await _registered())) {
        return name;
      }
    }
    throw const FormatException('name outside legacy family storage');
  }

  Future<List<String>> filter(List<String> names, {required bool file}) async {
    final owned = <String, bool>{};
    Set<String>? registered;
    final result = <String>[];
    for (final name in names) {
      if (!_known(name, file: file)) continue;
      final prefix = _workspacePrefix.firstMatch(name)?[0];
      if (prefix == null || prefix == Zone.current[_workspace]) {
        result.add(name);
        continue;
      }
      registered ??= await _registered();
      if (owned[prefix] ??= await _owns(prefix, registered)) result.add(name);
    }
    return result;
  }
}

class _LegacySecretStore implements ListableSecretStore {
  _LegacySecretStore(this._namespaces);
  final _LegacyNamespaces _namespaces;

  @override
  Future<String?> read(String key) async =>
      _namespaces.secrets.read(await _namespaces.checked(key, file: false));

  @override
  Future<void> write(String key, String value) async => _namespaces.secrets
      .write(await _namespaces.checked(key, file: false), value);

  @override
  Future<void> delete(String key) async =>
      _namespaces.secrets.delete(await _namespaces.checked(key, file: false));

  @override
  Future<List<String>> listKeys() async {
    final store = _namespaces.secrets;
    if (store is! ListableSecretStore) {
      throw UnsupportedError('secret store cannot be enumerated');
    }
    return _namespaces.filter(await store.listKeys(), file: false);
  }
}

class _LegacyFileStore implements ListableFileStore, FileRevisionStore {
  _LegacyFileStore(this._namespaces);
  final _LegacyNamespaces _namespaces;

  @override
  Future<Uint8List?> read(String name) async =>
      _namespaces.files.read(await _namespaces.checked(name, file: true));

  @override
  Future<void> writeAtomic(String name, Uint8List bytes) async => _namespaces
      .files
      .writeAtomic(await _namespaces.checked(name, file: true), bytes);

  @override
  Future<void> delete(String name) async =>
      _namespaces.files.delete(await _namespaces.checked(name, file: true));

  @override
  Future<Object?> readRevision(
    String name, {
    required int headerLength,
  }) async => readStorageRevision(
    _namespaces.files,
    await _namespaces.checked(name, file: true),
    headerLength: headerLength,
  );

  @override
  Future<List<String>> listNames() async {
    final store = _namespaces.files;
    if (store is! ListableFileStore) {
      throw UnsupportedError('file store cannot be enumerated');
    }
    return _namespaces.filter(await store.listNames(), file: true);
  }
}
