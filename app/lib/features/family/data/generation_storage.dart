import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'family_scoped_storage.dart' show isFlatStorageName;
import 'family_store.dart' show FamilyStoreUnavailable;
import 'storage.dart';

part 'legacy_family_storage.dart';

const confirmedEraseFile = 'family.confirmedErase';
const generationDirectoryQueueName = 'generations';

/// One atomic secure-store record selects the active namespace. The original
/// generation keeps its existing filenames; adopting it never copies secrets.
const generationDirectoryKey = 'family.generations';
const legacyFamilyNamespaceKey = 'family.legacyNamespace';

/// A claim is being installed: ordinary edits wait.
const recoveryRestoringKey = 'family.recoveryRestoring';
const renewalJournalEncryptionKey = 'family.renewalJournalKey';
const recoveryWorkspaceAgeFile = 'family.recoveryWorkspaceAge';

void checkGenerationId(String id) {
  if (id.length != 22 || !RegExp(r'^[A-Za-z0-9_-]{22}$').hasMatch(id)) {
    throw const FormatException('invalid generation id');
  }
}

Future<String> legacyFamilyPrefix(SecretStore secrets) async {
  final id = await secrets.read(legacyFamilyNamespaceKey);
  if (id == null) return '';
  checkGenerationId(id);
  return 'generation.$id.';
}

/// Whether the keychain lists a selector of the installed generation that has
/// just been read as absent. Then nobody can tell which one is installed.
bool installedGenerationUnknown(
  Set<String> keys,
  GenerationDirectory? directory,
  String legacyPrefix,
) =>
    directory == null &&
    (keys.contains(generationDirectoryKey) ||
        (legacyPrefix.isEmpty && keys.contains(legacyFamilyNamespaceKey)));

/// What the key store holds, or null if it is not one that can be listed.
/// Throws [FamilyStoreUnavailable] if it can and does not answer.
Future<Set<String>?> listedSecrets(SecretStore root) async {
  if (root is! ListableSecretStore) return null;
  try {
    return (await root.listKeys()).toSet();
  } on UnsupportedError {
    // A scoped view over a store that cannot be listed.
    return null;
  } on Object {
    throw const FamilyStoreUnavailable();
  }
}

/// Call before writing a selector where none was read: replacing one that is
/// there would leave its family out for good. An inventory that fails proves
/// nothing, so it does not block a first installation. [legacyPrefix] is the
/// one already read, when the caller is about to write it.
Future<void> requireNoUnreadSelector(
  SecretStore root, {
  String? legacyPrefix,
}) async {
  final Set<String> keys;
  try {
    keys = await listedSecrets(root) ?? const {};
  } on FamilyStoreUnavailable {
    return;
  }
  legacyPrefix ??= await legacyFamilyPrefix(root);
  if (installedGenerationUnknown(keys, null, legacyPrefix)) {
    throw const FamilyStoreUnavailable();
  }
}

/// [key] again after it read as missing, or null if the key store does not
/// hold it either. Listing makes the store forget the miss.
Future<String?> rereadSecret(SecretStore root, String key) async {
  final keys = await listedSecrets(root);
  if (keys == null || !keys.contains(key)) return null;
  return await root.read(key) ?? (throw const FamilyStoreUnavailable());
}

/// Only durable recovery material triggers an update. Ordinary document,
/// slot and transport counters are reconstructed by a full authenticated read.
Object? recoverySecretMaterial(String key, String? value) {
  if (value == null) return null;
  if (key == 'family.syncV2State') {
    final j = Map<String, Object?>.from(jsonDecode(value) as Map);
    return {
      for (final k in ['km', 'r', 'ur', 'ro', 'o', 'cf', 'cm', 'cmp', 'm'])
        if (j.containsKey(k)) k: j[k],
    };
  }
  return value;
}

bool isRecoveryMaterialSecret(String key) => const {
  'device.keys',
  'device.surpriseKeys',
  'family.key',
  'family.identity',
  'family.syncV2',
  'family.syncV2State',
  'family.commonKeysMarker',
  'family.commonFormatFloor',
  'family.commonKeyMode',
  'family.v1ProofKey',
  'family.legacyV1',
  'family.pendingV2',
  'family.selfPersonChange',
}.contains(key);

/// Local directory, deliberately independent of the renewal wire protocol.
class GenerationDirectory {
  GenerationDirectory({
    required this.active,
    required this.entries,
    this.activation = 0,
    this.storagePrefixes = const {},
    this.recoveryArchives = const {},
    this.recoveryRetained = const {},
    this.replacementDepartures = const {},
    this.unconfirmedReplacementDepartures = const {},
  });

  final String active;
  final int activation;

  /// Recovery installs into an independent namespace, then selects it atomically.
  final Map<String, String> storagePrefixes;

  /// Archive alias -> original syncId. These preserve a previous installation
  /// of the same generation; they do not imply a pending renewal journal.
  final Map<String, String> recoveryArchives;

  /// Families explicitly replaced by recovery are retained local data, not
  /// unfinished renewal destinations. They never block the active engine.
  final Set<String> recoveryRetained;

  /// Retained copies whose old server access still needs to be retired.
  final Set<String> replacementDepartures;

  /// The archived credential is already gone, but we could not hand off
  /// local changes or verify that its browsers were disconnected.
  final Set<String> unconfirmedReplacementDepartures;

  /// syncId -> {listId, legacy}. Entries are never removed automatically.
  final Map<String, ({String listId, bool legacy})> entries;

  String prefixFor(String id) =>
      storagePrefixes[id] ?? (entries[id]!.legacy ? '' : 'generation.$id.');

  static Future<GenerationDirectory?> read(SecretStore secrets) async {
    var raw = await secrets.read(generationDirectoryKey);
    if (raw == null) {
      if (await secrets.read(renewalJournalEncryptionKey) == null) return null;
      raw = await rereadSecret(secrets, generationDirectoryKey);
      if (raw == null) {
        throw const FormatException('generation directory missing');
      }
    }
    try {
      final json = jsonDecode(raw) as Map;
      if (json['v'] != 1) throw const FormatException();
      final active = json['active'] as String;
      final entries = <String, ({String listId, bool legacy})>{};
      for (final e in (json['entries'] as Map).entries) {
        final id = e.key as String;
        checkGenerationId(id);
        final value = e.value as Map;
        final listId = value['listId'] as String;
        if (listId.isEmpty || value['legacy'] is! bool) {
          throw const FormatException();
        }
        entries[id] = (listId: listId, legacy: value['legacy'] as bool);
      }
      if (!entries.containsKey(active) ||
          entries.values.where((e) => e.legacy).length > 1) {
        throw const FormatException();
      }
      final activation = json['activation'] ?? 0;
      if (activation is! int || activation < 0) throw const FormatException();
      final prefixes = Map<String, String>.from(
        json['storagePrefixes'] as Map? ?? {},
      );
      for (final e in prefixes.entries) {
        if (!entries.containsKey(e.key) ||
            (e.value.isNotEmpty &&
                !RegExp(r'^generation\.[A-Za-z0-9_-]{22}\.$')
                    .hasMatch(e.value))) {
          throw const FormatException();
        }
      }
      final archives = Map<String, String>.from(
        json['recoveryArchives'] as Map? ?? {},
      );
      final retained = (json['recoveryRetained'] as List? ?? [])
          .cast<String>()
          .toSet();
      final departures = (json['replacementDepartures'] as List? ?? [])
          .cast<String>()
          .toSet();
      final unconfirmed =
          (json['unconfirmedReplacementDepartures'] as List? ?? [])
              .cast<String>()
              .toSet();
      if (retained.contains(active) ||
          !entries.keys.toSet().containsAll(retained) ||
          !retained.containsAll(departures) ||
          !retained.containsAll(unconfirmed) ||
          departures.intersection(unconfirmed).isNotEmpty) {
        throw const FormatException();
      }
      for (final e in archives.entries) {
        if (e.key == active ||
            e.key == e.value ||
            !entries.containsKey(e.key) ||
            !entries.containsKey(e.value) ||
            entries[e.key]!.listId != entries[e.value]!.listId ||
            archives.containsKey(e.value)) {
          throw const FormatException();
        }
      }
      return GenerationDirectory(
        active: active,
        entries: entries,
        activation: activation,
        storagePrefixes: prefixes,
        recoveryArchives: archives,
        recoveryRetained: retained,
        replacementDepartures: departures,
        unconfirmedReplacementDepartures: unconfirmed,
      );
    } on Object {
      // A corrupt directory must never fall back to the old global files.
      throw const FormatException('generation directory damaged');
    }
  }

  Future<void> save(SecretStore secrets) => secrets.write(
    generationDirectoryKey,
    jsonEncode({
      'v': 1,
      'active': active,
      'activation': activation,
      'storagePrefixes': storagePrefixes,
      'recoveryArchives': recoveryArchives,
      'recoveryRetained': recoveryRetained.toList()..sort(),
      if (replacementDepartures.isNotEmpty)
        'replacementDepartures': replacementDepartures.toList()..sort(),
      if (unconfirmedReplacementDepartures.isNotEmpty)
        'unconfirmedReplacementDepartures':
            unconfirmedReplacementDepartures.toList()..sort(),
      'entries': {
        for (final e in entries.entries)
          e.key: {'listId': e.value.listId, 'legacy': e.value.legacy},
      },
    }),
  );
}

/// Shared in-process queues, including across reconstructed store instances.
/// Callers also hold the family/controller lock across installation and edits.
class GenerationStorageQueue {
  static final _queues = Expando<Map<String, GenerationStorageQueue>>();
  // Idle queues must not create or retain futures tied to another zone
  // (for example, across nested startup work or provider reconstruction).
  Future<void>? _tail;

  static GenerationStorageQueue on(SecretStore secrets, String name) {
    final root = secrets is GenerationSecretStore ? secrets.root : secrets;
    return (_queues[root] ??= {})[name] ??= GenerationStorageQueue();
  }

  Future<T> run<T>(Future<T> Function() task) {
    final previous = _tail;
    final result = previous == null
        ? Future<T>.microtask(task)
        : previous.then((_) => task());
    late final Future<void> tail;
    void release() {
      if (identical(_tail, tail)) _tail = null;
    }

    tail = result.then<void>(
      (_) => release(),
      onError: (Object _) => release(),
    );
    _tail = tail;
    return result;
  }
}

/// Roots whose recovery journal exists but cannot be read, see RecoveryStore.
/// Their `family.recoveryRestoring` mark names no operation, so it must not
/// turn a healthy family read-only. Never persisted: the mark stays on disk.
final _unreadableRecoveryJournals = Expando<bool>();

void noteRecoveryJournal(SecretStore root, {required bool readable}) =>
    _unreadableRecoveryJournals[root] = !readable;

/// null selects the active generation dynamically; a syncId pins a handle.
/// [inGeneration] pins the selector throughout a compound operation.
/// Before v2 adoption, the active handle reads the installed legacy namespace.
class GenerationSecretStore implements SecretStore {
  GenerationSecretStore(this.root, {this.syncId})
    : recoveryStaging = false,
      _provisional = false {
    if (syncId != null) checkGenerationId(syncId!);
  }

  GenerationSecretStore.pinned(
    this.root,
    String prefix, {
    this.recoveryStaging = false,
    bool provisional = false,
  }) : syncId = null,
       _provisional = provisional || recoveryStaging,
       _fixedPrefix = prefix {
    if ((prefix.isNotEmpty || _provisional) &&
        _workspacePrefix.firstMatch(prefix)?[0] != prefix) {
      throw const FormatException('invalid generation prefix');
    }
  }

  final bool recoveryStaging;
  final bool _provisional;
  bool get fixedNamespace => _fixedPrefix != null;

  final SecretStore root;
  final String? syncId;
  String? _fixedPrefix;

  static final _operationPrefixes = Object();

  /// Pin one namespace for an entire operation, including nested calls and
  /// other active handles on the same root store. Zones isolate concurrent
  /// operations; explicit generation handles keep their own namespace.
  Future<T> inGeneration<T>(Future<T> Function() task) async {
    final key = (root, _fixedPrefix ?? syncId);
    final prefixes =
        Zone.current[_operationPrefixes]
            as Map<(SecretStore, String?), String>? ??
        {};
    if (prefixes.containsKey(key)) return task();
    final selected = await prefix();
    final store = root;
    return runZoned(
      () => _provisional && store is _LegacySecretStore
          ? store._namespaces.inWorkspace(selected, task)
          : task(),
      zoneValues: {
        _operationPrefixes: {...prefixes, key: selected},
      },
    );
  }

  static SecretStore active(SecretStore secrets) =>
      secrets is GenerationSecretStore
      ? secrets
      : GenerationSecretStore(secrets);

  Future<bool> get managed async =>
      _fixedPrefix != null || await GenerationDirectory.read(root) != null;

  Future<String> prefix() async {
    if (_fixedPrefix != null) return _fixedPrefix!;
    final prefixes =
        Zone.current[_operationPrefixes]
            as Map<(SecretStore, String?), String>?;
    final pinned = prefixes?[(root, syncId)];
    if (pinned != null) return pinned;
    final directory = await GenerationDirectory.read(root);
    if (directory == null && syncId == null) return legacyFamilyPrefix(root);
    final id = syncId ?? directory?.active;
    final entry = directory?.entries[id];
    if (id == null || entry == null) {
      throw const FormatException('generation not registered');
    }
    return directory!.prefixFor(id);
  }

  @override
  Future<String?> read(String key) =>
      inGeneration(() async => root.read('${await prefix()}$key'));

  /// Checked when queued work actually executes, including writes through old
  /// handles. Reads remain available to a transferred installation.
  Future<void> assertWritable() => inGeneration(() async {
    if (!recoveryStaging &&
        _unreadableRecoveryJournals[root] != true &&
        await root.read('family.recoveryRestoring') == 'true') {
      throw StateError('recovery_in_progress');
    }
    final selected = await prefix();
    if (await root.read('${selected}family.transferred') == 'true') {
      throw StateError('transferred');
    }
  });

  @override
  Future<void> write(String key, String value) => inGeneration(() async {
    await assertWritable();
    if (isRecoveryMaterialSecret(key) &&
        jsonEncode(recoverySecretMaterial(key, await read(key))) !=
            jsonEncode(recoverySecretMaterial(key, value))) {
      await markRecoveryDirty();
    }
    await root.write('${await prefix()}$key', value);
  });

  /// Persist intent before changing recovery material, including queued writes.
  Future<void> markRecoveryDirty() => inGeneration(() async {
    final selected = await prefix();
    if (await root.read('${selected}family.recoveryConfigured') != 'true') {
      return;
    }
    await root.write(
      '${selected}family.recoveryDirty',
      '${DateTime.now().microsecondsSinceEpoch}:${Random.secure().nextInt(1 << 32)}',
    );
  });

  @override
  Future<void> delete(String key) => inGeneration(() async {
    await assertWritable();
    if (isRecoveryMaterialSecret(key) && await read(key) != null) {
      await markRecoveryDirty();
    }
    await root.delete('${await prefix()}$key');
  });
}

/// Files and secrets resolve through the same namespace selector. Local AES
/// keys are independent, so ciphertext copied across generations fails to open.
class GenerationFileStore implements FileStore {
  GenerationFileStore(this.root, this.secrets);
  final FileStore root;
  final GenerationSecretStore secrets;

  static FileStore active(FileStore files, SecretStore secrets) =>
      files is GenerationFileStore
      ? files
      : GenerationFileStore(
          files,
          GenerationSecretStore.active(secrets) as GenerationSecretStore,
        );

  @override
  Future<Uint8List?> read(String name) => secrets.inGeneration(
    () async => root.read('${await secrets.prefix()}$name'),
  );
  @override
  Future<void> writeAtomic(String name, Uint8List bytes) =>
      secrets.inGeneration(() async {
        await secrets.assertWritable();
        await root.writeAtomic('${await secrets.prefix()}$name', bytes);
      });

  @override
  Future<void> delete(String name) => secrets.inGeneration(() async {
    await secrets.assertWritable();
    await root.delete('${await secrets.prefix()}$name');
  });
}
