import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals, mapEquals;

import '../../../core/sync/envelope.dart' show decodeBase64Url;
import 'family_manifest.dart';
import 'generation_storage.dart' show rereadSecret;
import 'storage.dart';

/// The encrypted index of the families of this phone (ADR 0012). It decides
/// which root is opened. It only has authority once [familyIndexActiveFile]
/// exists: before that, a cut publication must not be taken for a verdict.
const familyIndexFile = 'family.index';
const familyIndexKey = 'family.indexKey';
const familyIndexActiveFile = 'family.index.active';

/// What was started and not yet published: list changes and removals. Apart
/// from the index, so that losing one never turns half an operation into a
/// usable family.
const familyOperationsFile = 'family.operations';
const familyOperationsKey = 'family.operationsKey';

/// Left by phase A, that never reached a store. Nobody reads it.
const familyShadowIndexFile = 'family.index.shadow';
const familyShadowIndexKey = 'family.index.shadowKey';

/// Queue of the changes of list of a root (`GenerationStorageQueue`).
const familyListQueueName = 'familyShadow';

/// Files that prove that this installation has or had a family.
const familyIndexTraces = [
  familyIndexFile,
  familyIndexActiveFile,
  familyOperationsFile,
  familyShadowIndexFile,
  familyManifestFile,
];

/// The root of the family that existed before there were several: its names
/// have no prefix.
const inheritedFamilyRoot = '';

final _familyRoot = RegExp(r'^families\.([A-Za-z0-9_-]{22})\.');

/// The root to which a physical name belongs, or null for the inherited one.
String? familyRootOfName(String name) => _familyRoot.firstMatch(name)?[0];

enum FamilyEntryState {
  ready,

  /// Its removal was confirmed and the phone has not left the family yet. It
  /// is still whole.
  deleting,

  /// Nothing else has to be asked: what is left of it is deleted, with the
  /// noted inventory or with a new one.
  erasing,
}

/// What was last known of a family when it was left, to tell its state without
/// opening it. It decides nothing: what cannot be read is as if it were not
/// there.
class FamilySeen {
  const FamilySeen({
    this.sync,
    this.recovery,
    this.otherDevices,
    int? otherPhones,
    this.broken = false,
  }) : otherPhones = otherPhones ?? (otherDevices == 0 ? 0 : null);

  static FamilySeen? fromJson(Object? json) {
    if (json is! Map) return null;
    final others = json['otherDevices'];
    final phones = json['otherPhones'];
    return FamilySeen(
      sync: json['sync'] is String ? json['sync'] as String : null,
      recovery: json['recovery'] is String ? json['recovery'] as String : null,
      otherDevices: others is int && others >= 0 ? others : null,
      otherPhones: phones is int && phones >= 0 ? phones : null,
      broken: json['broken'] == true,
    );
  }

  /// Names of `GroupSyncState` and `GroupRecoveryState`.
  final String? sync;
  final String? recovery;
  final int? otherDevices;

  /// How many of them are phones. Null when it is not known, as in what 1.1.0
  /// noted, which counted browsers with them.
  final int? otherPhones;

  /// The last attempt to open it failed.
  final bool broken;

  Map<String, Object?> toJson() => {
    'sync': ?sync,
    'recovery': ?recovery,
    'otherDevices': ?otherDevices,
    'otherPhones': ?otherPhones,
    if (broken) 'broken': true,
  };

  @override
  bool operator ==(Object other) =>
      other is FamilySeen &&
      other.sync == sync &&
      other.recovery == recovery &&
      other.otherDevices == otherDevices &&
      other.otherPhones == otherPhones &&
      other.broken == broken;

  @override
  int get hashCode =>
      Object.hash(sync, recovery, otherDevices, otherPhones, broken);
}

class FamilyIndexEntry {
  const FamilyIndexEntry({
    required this.localFamilyId,
    required this.root,
    required this.listId,
    required this.alias,
    required this.node,
    required this.syncId,
    this.state = FamilyEntryState.ready,
    this.seen,
  });

  /// An inherited family with a new local id.
  factory FamilyIndexEntry.inherited({
    required String listId,
    required String node,
    required String? syncId,
  }) {
    final manifest = FamilyManifest(listId);
    return FamilyIndexEntry(
      localFamilyId: manifest.localFamilyId,
      root: inheritedFamilyRoot,
      listId: listId,
      alias: manifest.alias,
      node: node,
      syncId: syncId,
    );
  }

  factory FamilyIndexEntry.fromJson(Map<String, Object?> json) {
    final identity = json['identity'] as Map;
    final entry = FamilyIndexEntry(
      localFamilyId: json['localFamilyId'] as String,
      root: json['root'] as String,
      listId: json['listId'] as String,
      alias: json['alias'] as String,
      node: identity['node'] as String,
      syncId: identity['syncId'] as String?,
      state: FamilyEntryState.values.byName(json['state'] as String),
      seen: FamilySeen.fromJson(json['seen']),
    );
    if (entry.localFamilyId.length != 22 ||
        decodeBase64Url(entry.localFamilyId).length != 16 ||
        entry.listId.isEmpty ||
        entry.node.isEmpty ||
        (entry.root != inheritedFamilyRoot &&
            entry.root != 'families.${entry.localFamilyId}.')) {
      throw const FormatException('invalid family index entry');
    }
    return entry;
  }

  final String localFamilyId;
  final String root;
  final String listId;
  final String alias;
  final String node;
  final String? syncId;
  final FamilyEntryState state;
  final FamilySeen? seen;

  FamilyIndexEntry withState(FamilyEntryState state) => _with(state: state);
  FamilyIndexEntry withAlias(String alias) => _with(alias: alias);
  FamilyIndexEntry withSeen(FamilySeen seen) => _with(seen: seen);

  FamilyIndexEntry _with({
    FamilyEntryState? state,
    String? alias,
    FamilySeen? seen,
  }) => FamilyIndexEntry(
    localFamilyId: localFamilyId,
    root: root,
    listId: listId,
    alias: alias ?? this.alias,
    node: node,
    syncId: syncId,
    state: state ?? this.state,
    seen: seen ?? this.seen,
  );

  Map<String, Object?> toJson() => {
    'localFamilyId': localFamilyId,
    'root': root,
    'listId': listId,
    'alias': alias,
    'identity': {'node': node, 'syncId': ?syncId},
    'state': state.name,
    'seen': ?seen?.toJson(),
  };
}

class FamilyIndex {
  FamilyIndex({required this.selected, required this.entries}) {
    final ids = {for (final entry in entries) entry.localFamilyId};
    if (ids.length != entries.length ||
        {for (final entry in entries) entry.root}.length != entries.length ||
        {for (final entry in entries) entry.listId}.length != entries.length ||
        (selected != null && !ids.contains(selected))) {
      throw const FormatException('invalid family index');
    }
  }

  factory FamilyIndex.fromJson(Map<String, Object?> json) {
    if (json['v'] != 1) throw const FormatException('unsupported family index');
    try {
      return FamilyIndex(
        selected: json['selected'] as String?,
        entries: [
          for (final entry in json['entries'] as List)
            FamilyIndexEntry.fromJson(Map<String, Object?>.from(entry as Map)),
        ],
      );
    } on TypeError {
      throw const FormatException('invalid family index');
    } on ArgumentError {
      throw const FormatException('invalid family index');
    }
  }

  final String? selected;
  final List<FamilyIndexEntry> entries;

  FamilyIndexEntry? get selectedEntry =>
      entries.where((entry) => entry.localFamilyId == selected).firstOrNull ??
      entries.firstOrNull;

  FamilyIndexEntry? entryOf(String root) =>
      entries.where((entry) => entry.root == root).firstOrNull;

  /// With [entry] in the place of the one that had its root, or added.
  FamilyIndex put(FamilyIndexEntry entry) {
    final replaced = entryOf(entry.root);
    return FamilyIndex(
      selected: selected == null || selected == replaced?.localFamilyId
          ? entry.localFamilyId
          : selected,
      entries: [
        for (final old in entries) identical(old, replaced) ? entry : old,
        if (replaced == null) entry,
      ],
    );
  }

  /// The same families, with [localFamilyId] as the one to open.
  FamilyIndex select(String localFamilyId) =>
      FamilyIndex(selected: localFamilyId, entries: entries);

  /// Without [root]. Another family takes the selection, if there is one.
  FamilyIndex without(String root) {
    final rest = [
      for (final entry in entries)
        if (entry.root != root) entry,
    ];
    return FamilyIndex(
      selected: rest.any((entry) => entry.localFamilyId == selected)
          ? selected
          : rest.firstOrNull?.localFamilyId,
      entries: rest,
    );
  }

  Map<String, Object?> toJson() => {
    'v': 1,
    'selected': selected,
    'entries': [for (final entry in entries) entry.toJson()],
  };
}

/// What the disk says about the index. A read that fails is never «absent».
sealed class FamilyIndexRead {
  const FamilyIndexRead();
}

/// There has never been one with authority in this phone.
final class FamilyIndexAbsent extends FamilyIndexRead {
  const FamilyIndexAbsent();
}

final class FamilyIndexValid extends FamilyIndexRead {
  const FamilyIndexValid(this.index);

  final FamilyIndex index;
}

/// It has authority and cannot be read, or its key is gone.
final class FamilyIndexUnreadable extends FamilyIndexRead {
  const FamilyIndexUnreadable(this.cause);

  final Object cause;
}

/// How far the removal of a family went (`FamilyRemover`).
enum FamilyRemovalPhase { remote, local }

/// What was decided about the copy of the family outside this phone.
enum FamilyRemoteExit {
  /// Still to be confirmed.
  pending,

  /// The server confirmed that this phone left.
  confirmed,

  /// The user removes it only here, after a second warning.
  skipped,

  /// There was nothing to leave, or the list moved to another phone.
  none,
}

class FamilyRemoval {
  const FamilyRemoval({
    required this.localFamilyId,
    required this.root,
    required this.listId,
    required this.syncId,
    this.phase = FamilyRemovalPhase.remote,
    this.remote = FamilyRemoteExit.pending,
    this.secrets = const [],
    this.files = const [],
  });

  factory FamilyRemoval.fromJson(Map<String, Object?> json) => FamilyRemoval(
    localFamilyId: json['localFamilyId'] as String,
    root: json['root'] as String,
    listId: json['listId'] as String,
    syncId: json['syncId'] as String?,
    phase: FamilyRemovalPhase.values.byName(json['phase'] as String),
    remote: FamilyRemoteExit.values.byName(json['remote'] as String),
    secrets: (json['secrets'] as List).cast<String>().toList(),
    files: (json['files'] as List).cast<String>().toList(),
  );

  final String localFamilyId;
  final String root;
  final String listId;
  final String? syncId;
  final FamilyRemovalPhase phase;
  final FamilyRemoteExit remote;

  /// Inventory of relative names taken before the first deletion: afterwards
  /// the inherited root could no longer prove that they were its own.
  final List<String> secrets;
  final List<String> files;

  /// A leftover of another family that had the same root says nothing of this.
  bool isOf(FamilyIndexEntry entry) =>
      root == entry.root &&
      localFamilyId == entry.localFamilyId &&
      listId == entry.listId;

  FamilyRemoval local(
    FamilyRemoteExit remote, {
    List<String> secrets = const [],
    List<String> files = const [],
  }) => FamilyRemoval(
    localFamilyId: localFamilyId,
    root: root,
    listId: listId,
    syncId: syncId,
    phase: FamilyRemovalPhase.local,
    remote: remote,
    secrets: secrets,
    files: files,
  );

  Map<String, Object?> toJson() => {
    'localFamilyId': localFamilyId,
    'root': root,
    'listId': listId,
    'syncId': ?syncId,
    'phase': phase.name,
    'remote': remote.name,
    'secrets': secrets,
    'files': files,
  };
}

/// What was pending exists and cannot be read.
class FamilyOperationsUnreadable implements Exception {
  const FamilyOperationsUnreadable();
}

class FamilyOperations {
  const FamilyOperations({
    this.changes = const {},
    this.additions = const {},
    this.abandoned = const {},
    this.removals = const {},
  });

  factory FamilyOperations.fromJson(Map<String, Object?> json) {
    if (json['v'] != 1) throw const FormatException('unsupported operations');
    try {
      return FamilyOperations(
        changes: (json['changes'] as List).cast<String>().toSet(),
        additions: ((json['additions'] as List?) ?? const [])
            .cast<String>()
            .toSet(),
        abandoned: ((json['abandoned'] as List?) ?? const [])
            .cast<String>()
            .toSet(),
        removals: {
          for (final raw in json['removals'] as List)
            if (FamilyRemoval.fromJson(Map<String, Object?>.from(raw as Map))
                case final removal)
              removal.root: removal,
        },
      );
    } on TypeError {
      throw const FormatException('invalid family operations');
    } on ArgumentError {
      throw const FormatException('invalid family operations');
    }
  }

  /// Roots whose list is being created, replaced or removed: until the index
  /// is published again, the difference between the two has an explanation.
  final Set<String> changes;

  /// New roots being created. Each one holds a place of the phone and, until
  /// the index has it, what it stores is nobody's: it can be deleted.
  final Set<String> additions;

  /// The [additions] that somebody gave up: whatever is left in them is
  /// deleted, and no join goes on from there.
  final Set<String> abandoned;

  /// By root.
  final Map<String, FamilyRemoval> removals;

  bool get isEmpty => changes.isEmpty && additions.isEmpty && removals.isEmpty;

  FamilyOperations _with({
    Set<String>? changes,
    Set<String>? additions,
    Set<String>? abandoned,
    Map<String, FamilyRemoval>? removals,
  }) => FamilyOperations(
    changes: changes ?? this.changes,
    additions: additions ?? this.additions,
    abandoned: abandoned ?? this.abandoned,
    removals: removals ?? this.removals,
  );

  Map<String, Object?> toJson() => {
    'v': 1,
    'changes': changes.toList()..sort(),
    if (additions.isNotEmpty) 'additions': additions.toList()..sort(),
    if (abandoned.isNotEmpty) 'abandoned': abandoned.toList()..sort(),
    'removals': [for (final removal in removals.values) removal.toJson()],
  };
}

/// Reads and writes the index and the operations on the physical stores of the
/// installation. One instance per phone: it serializes the changes. It keeps
/// nothing in memory, so «Erase everything» leaves nothing behind here.
class FamilyIndexStore {
  FamilyIndexStore({required this.secrets, required this.files});

  final SecretStore secrets;
  final FileStore files;
  Future<void> _tail = Future<void>.value();

  Future<T> _serial<T>(Future<T> Function() task) {
    final result = _tail.then((_) => task());
    _tail = result.then((_) {}, onError: (_, _) {});
    return result;
  }

  /// Two small files and one key, at the same time.
  Future<FamilyIndexRead> read() async {
    final bytes = files.read(familyIndexFile);
    final mark = files.read(familyIndexActiveFile);
    final key = secrets.read(familyIndexKey);
    // Whatever fails, nobody is left waiting for the others.
    await Future.wait<Object?>([
      for (final read in <Future<Object?>>[bytes, mark, key])
        read.then<Object?>((_) => null, onError: (_, _) => null),
    ]);
    try {
      if (await mark == null) return const FamilyIndexAbsent();
      final raw = await bytes;
      if (raw == null) throw const FormatException('family index missing');
      return FamilyIndexValid(
        FamilyIndex.fromJson(
          await FamilyMetadataCipher(
            familyIndexFile,
            familyIndexKey,
            await key ?? await rereadSecret(secrets, familyIndexKey),
          ).open(raw),
        ),
      );
    } on Object catch (error) {
      return FamilyIndexUnreadable(error);
    }
  }

  /// Writes the index and gives it authority. The mark goes last: until then
  /// the roots rule. The trace of phase A has nothing left to say.
  ///
  /// [repaired] is for an index that cannot be read and that its repair, asked
  /// for by the user, has made again from the roots: see [metadataKeyToWrite].
  Future<void> publish(FamilyIndex index, {bool repaired = false}) =>
      _serial(() async {
        await _write(
          familyIndexFile,
          familyIndexKey,
          index.toJson(),
          replaceUnread: repaired,
        );
        if (await files.read(familyIndexActiveFile) == null) {
          await files.writeAtomic(familyIndexActiveFile, Uint8List(0));
        }
        if (await files.read(familyShadowIndexFile) != null) {
          await files.delete(familyShadowIndexFile);
        }
        if (await secrets.read(familyShadowIndexKey) != null) {
          await secrets.delete(familyShadowIndexKey);
        }
      });

  /// Throws if there are operations that cannot be read.
  Future<FamilyOperations> operations() => _serial(_operations);

  Future<FamilyOperations> _operations() async {
    final bytes = await files.read(familyOperationsFile);
    if (bytes == null) return const FamilyOperations();
    // A store that fails is not a damaged file: its error goes through, also
    // if it says «nothing» of a key that it lists. What is noted here (a
    // removal, an addition) must not be taken for lost and written over.
    final key =
        await secrets.read(familyOperationsKey) ??
        await rereadSecret(secrets, familyOperationsKey);
    try {
      return FamilyOperations.fromJson(
        await FamilyMetadataCipher(
          familyOperationsFile,
          familyOperationsKey,
          key,
        ).open(bytes),
      );
    } on Object {
      throw const FamilyOperationsUnreadable();
    }
  }

  /// Before a root changes its list. Without an index with authority the
  /// inherited root has nothing to contradict and nothing is written. A new
  /// root cannot start without one: nobody would know that it exists, and it
  /// throws before anything of it is stored.
  Future<void> beginChange(String root) => _serial(() async {
    if (await files.read(familyIndexActiveFile) == null) {
      if (root == inheritedFamilyRoot) return;
      throw StateError('a new family needs the index');
    }
    await _update(
      (old) => old._with(changes: {...old.changes, root}),
      replaceUnreadable: true,
    );
  });

  /// Before anything of a new [root] is stored. Unlike [beginChange], what is
  /// noted and cannot be read stops it: it could name another addition.
  Future<void> beginAddition(String root) => _serial(() async {
    if (root == inheritedFamilyRoot || familyRootOfName(root) != root) {
      throw ArgumentError.value(root, 'root');
    }
    if (await files.read(familyIndexActiveFile) == null) {
      throw StateError('a new family needs the index');
    }
    await _update(
      (old) => old._with(
        changes: {...old.changes, root},
        additions: {...old.additions, root},
      ),
    );
  });

  /// The addition of [root] will not go on, whatever is left of it. Written
  /// before anything is deleted, so that a deletion that fails is finished by
  /// the next start and does not bring it back.
  Future<void> abandonAddition(String root) => _serial(() async {
    if (await files.read(familyOperationsFile) == null) return;
    await _update(
      (old) => old.additions.contains(root)
          ? old._with(abandoned: {...old.abandoned, root})
          : old,
    );
  });

  /// The index already tells the list of [root].
  Future<void> endChange(String root) => _serial(() async {
    if (await files.read(familyOperationsFile) == null) return;
    await _update(
      (old) => old._with(
        changes: {...old.changes}..remove(root),
        additions: {...old.additions}..remove(root),
        abandoned: {...old.abandoned}..remove(root),
      ),
    );
  });

  Future<void> saveRemoval(FamilyRemoval removal) => _serial(
    () => _update(
      (old) => old._with(removals: {...old.removals, removal.root: removal}),
      // The index says that it is being deleted and what was noted is lost:
      // the user asks again and the inventory is taken anew.
      replaceUnreadable: true,
    ),
  );

  Future<void> closeRemoval(String root) => _serial(
    () => _update(
      (old) => old._with(
        changes: {...old.changes}..remove(root),
        additions: {...old.additions}..remove(root),
        abandoned: {...old.abandoned}..remove(root),
        removals: {...old.removals}..remove(root),
      ),
    ),
  );

  Future<void> _update(
    FamilyOperations Function(FamilyOperations old) change, {
    bool replaceUnreadable = false,
  }) async {
    FamilyOperations old;
    var damaged = false;
    try {
      old = await _operations();
    } on FamilyOperationsUnreadable {
      if (!replaceUnreadable) rethrow;
      old = const FamilyOperations();
      damaged = true;
    }
    final next = change(old);
    if (!damaged && _same(old, next)) return;
    if (next.isEmpty) {
      // The file first: a key without a file means nothing.
      await files.delete(familyOperationsFile);
      return;
    }
    await _write(familyOperationsFile, familyOperationsKey, next.toJson());
  }

  bool _same(FamilyOperations a, FamilyOperations b) =>
      listEquals(a.changes.toList()..sort(), b.changes.toList()..sort()) &&
      listEquals(a.additions.toList()..sort(), b.additions.toList()..sort()) &&
      listEquals(a.abandoned.toList()..sort(), b.abandoned.toList()..sort()) &&
      mapEquals(
        {for (final e in a.removals.entries) e.key: jsonEncode(e.value)},
        {for (final e in b.removals.entries) e.key: jsonEncode(e.value)},
      );

  /// Key and then file. A key that is lost or damaged is replaced: what it
  /// opened is about to be overwritten.
  Future<void> _write(
    String file,
    String keyName,
    Map<String, Object?> json, {
    bool replaceUnread = false,
  }) async => FamilyMetadataCipher(
    file,
    keyName,
    await metadataKeyToWrite(
      secrets,
      files,
      file,
      keyName,
      replaceUnread: replaceUnread,
    ),
  ).write(secrets, files, json);
}
