import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'family_index.dart';
import 'family_index_migration.dart' show FamilyIndexPublication;
import 'family_scoped_storage.dart';
import 'generation_storage.dart';
import 'storage.dart';

/// The phone did not get to know whether it left the family on the server.
/// The intent is saved and the family stays whole, to try again.
class FamilyExitUnconfirmed implements Exception {
  const FamilyExitUnconfirmed(this.cause);

  final Object cause;

  @override
  String toString() => 'FamilyExitUnconfirmed: $cause';
}

/// Something of the family could not be deleted. It is tried again.
class FamilyRemovalIncomplete implements Exception {
  const FamilyRemovalIncomplete([this.cause]);

  final Object? cause;

  @override
  String toString() => 'FamilyRemovalIncomplete: $cause';
}

/// Removes one family from this phone (ADR 0012) and never anything else: not
/// the PIN, the mark of the installation, the index, another root, nor a file
/// whose owner is not certain.
///
/// Every step is written down before the next one, so that a cut at any point
/// is finished later without asking the server twice:
///
/// 1. The intent, and the entry of the index as `deleting`.
/// 2. The exit from the server, through the way that already existed. Its
///    answer is saved while the credentials still exist, and the entry goes
///    to `erasing`.
/// 3. The inventory, taken while the root can still prove what is its own.
/// 4. The deletion: generations first, then the root; the selectors that say
///    which generation is which, and the manifest, last.
/// 5. The preferences, a new look at the root, the index and the intent.
class FamilyRemover {
  FamilyRemover({
    required this.secrets,
    required this.files,
    required this.index,
    required this.clearPreferences,
  });

  /// Physical stores of the installation.
  final SecretStore secrets;
  final FileStore files;
  final FamilyIndexStore index;
  final Future<void> Function(String root) clearPreferences;

  /// Gives an entry to an inherited family that was never published, so that
  /// its removal can be told apart from a loss.
  Future<FamilyIndexEntry> adopt({
    required String listId,
    required String node,
    required String? syncId,
  }) async {
    final read = await index.read();
    if (read is FamilyIndexUnreadable) {
      throw FamilyRemovalIncomplete(read.cause);
    }
    final base = read is FamilyIndexValid
        ? read.index
        : FamilyIndex(selected: null, entries: const []);
    final entry = FamilyIndexEntry.inherited(
      listId: listId,
      node: node,
      syncId: syncId,
    );
    // The change first: with authority and a cut here, it explains itself.
    await index.publish(base.put(entry));
    return entry;
  }

  /// Steps 1 and 2. [exit] is null when there is nothing to leave: the copy
  /// was transferred and its replacement owns the list. It answers what is
  /// known of the server, and `pending` if that is nothing: only a real
  /// answer, or [onlyHere], lets the family be erased.
  Future<void> leave(
    FamilyIndexEntry entry, {
    required Future<FamilyRemoteExit> Function()? exit,
    Future<String?> Function()? activeSyncId,
    bool onlyHere = false,
  }) async {
    if (await isDecided(entry)) return;
    var removal =
        await _removalOf(entry) ??
        _newRemoval(entry, syncId: await activeSyncId?.call());
    await index.saveRemoval(removal);
    await _mark(entry, FamilyEntryState.deleting);
    var outcome = FamilyRemoteExit.none;
    if (onlyHere) {
      outcome = FamilyRemoteExit.skipped;
    } else if (exit != null) {
      try {
        outcome = await exit();
      } on Object catch (error, stack) {
        Error.throwWithStackTrace(FamilyExitUnconfirmed(error), stack);
      }
      if (outcome == FamilyRemoteExit.pending) {
        throw const FamilyExitUnconfirmed('the server was not asked');
      }
    }
    removal = removal.local(outcome);
    await index.saveRemoval(removal);
    await _mark(entry, FamilyEntryState.erasing);
  }

  /// Whether there is nothing left to ask about [entry]: until then nothing is
  /// deleted. Either of the two marks is enough, so that losing the operations
  /// does not leave half a family without a way out.
  Future<bool> isDecided(FamilyIndexEntry entry) async =>
      entry.state == FamilyEntryState.erasing ||
      (entry.state == FamilyEntryState.deleting &&
          (await _removalOf(entry))?.phase == FamilyRemovalPhase.local);

  FamilyRemoval _newRemoval(FamilyIndexEntry entry, {String? syncId}) =>
      FamilyRemoval(
        localFamilyId: entry.localFamilyId,
        root: entry.root,
        listId: entry.listId,
        syncId: syncId ?? entry.syncId,
      );

  Future<void> _mark(FamilyIndexEntry entry, FamilyEntryState state) async {
    final read = await index.read();
    if (read is! FamilyIndexValid) {
      throw FamilyRemovalIncomplete(
        read is FamilyIndexUnreadable ? read.cause : 'no index',
      );
    }
    final current = read.index.entryOf(entry.root);
    if (current?.localFamilyId != entry.localFamilyId) {
      throw const FamilyRemovalIncomplete('another family');
    }
    if (current!.state == state) return;
    await index.publish(read.index.put(current.withState(state)));
  }

  /// Steps 3 to 5, with no container of the family open.
  Future<void> resume(FamilyIndexEntry entry) async {
    if (!await isDecided(entry)) {
      throw const FamilyRemovalIncomplete('the exit is not decided');
    }
    try {
      final noted = await _removalOf(entry);
      final saved = noted?.phase == FamilyRemovalPhase.local
          ? noted!
          : _newRemoval(entry).local(FamilyRemoteExit.none);
      await _mark(entry, FamilyEntryState.erasing);
      await _sweep(entry, saved);
      await clearPreferences(entry.root);
      if (await index.read() case FamilyIndexValid(index: final current)) {
        await index.publish(current.without(entry.root));
      } else {
        throw const FormatException('family index');
      }
      await index.closeRemoval(entry.root);
    } on Object catch (error, stack) {
      Error.throwWithStackTrace(FamilyRemovalIncomplete(error), stack);
    }
  }

  /// Deletes what a creation that was cut left in [root]. Only what is noted
  /// as such, and that no index knows: it never became a group. The secrets
  /// in [except] stay, and with them its place: it is going to start again.
  Future<void> clearAddition(
    String root, {
    Set<String> except = const {},
  }) async {
    final read = await index.read();
    if (read is! FamilyIndexValid ||
        read.index.entryOf(root) != null ||
        familyRootOfName(root) != root ||
        !(await index.operations()).additions.contains(root)) {
      throw const FamilyRemovalIncomplete('not an unfinished addition');
    }
    final physicalSecrets = secrets;
    final physicalFiles = files;
    if (physicalSecrets is! ListableSecretStore ||
        physicalFiles is! ListableFileStore) {
      throw StateError('the storage cannot be listed');
    }
    final id = root.substring('families.'.length, root.length - 1);
    final own = _ScopedRoot(
      FamilyScopedSecretStore(physicalSecrets, id),
      FamilyScopedFileStore(physicalFiles, id),
    );
    final found = await own.names();
    for (final name in found.files..sort(_generationsFirst)) {
      await files.delete('$root$name');
    }
    for (final name in found.secrets..sort(_generationsFirst)) {
      if (!except.contains(name)) await secrets.delete('$root$name');
    }
    final left = await own.names();
    if (left.files.isNotEmpty ||
        left.secrets.any((name) => !except.contains(name))) {
      throw const FamilyRemovalIncomplete('names left');
    }
    await clearPreferences(root);
    if (except.isEmpty) await index.endChange(root);
  }

  Future<FamilyRemoval?> _removalOf(FamilyIndexEntry entry) async {
    try {
      final noted = (await index.operations()).removals[entry.root];
      return noted != null && noted.isOf(entry) ? noted : null;
    } on FamilyOperationsUnreadable {
      return null;
    }
  }

  Future<void> _sweep(FamilyIndexEntry entry, FamilyRemoval saved) async {
    final root = _Root.of(entry, secrets, files);
    // What was noted, checked again, and what the root recognises now.
    final found = await root.names();
    final ownSecrets = {
      ...saved.secrets.where((name) => root.owns(name, file: false)),
      ...found.secrets,
    };
    final ownFiles = {
      ...saved.files.where((name) => root.owns(name, file: true)),
      ...found.files,
    };
    await index.saveRemoval(
      saved.local(
        saved.remote,
        secrets: ownSecrets.toList()..sort(),
        files: ownFiles.toList()..sort(),
      ),
    );
    for (final name in ownFiles.toList()..sort(_generationsFirst)) {
      await files.delete('${entry.root}$name');
    }
    for (final name in ownSecrets.toList()..sort(_generationsFirst)) {
      await secrets.delete('${entry.root}$name');
    }
    final left = await root.names();
    if (left.secrets.isNotEmpty || left.files.isNotEmpty) {
      throw const FamilyRemovalIncomplete('names left');
    }
  }
}

/// Order of deletion of the names of a root.
int _generationsFirst(String a, String b) {
  int rank(String name) => switch (name) {
    _ when name.startsWith('generation.') => 0,
    _ when name.startsWith('recovery.read.') => 0,
    generationDirectoryKey || legacyFamilyNamespaceKey => 2,
    'family.manifest' => 3,
    'family.manifestKey' => 4,
    _ => 1,
  };
  final byRank = rank(a).compareTo(rank(b));
  return byRank != 0 ? byRank : a.compareTo(b);
}

/// The names of a root, always relative to it.
abstract class _Root {
  static _Root of(
    FamilyIndexEntry entry,
    SecretStore secrets,
    FileStore files,
  ) {
    if (secrets is! ListableSecretStore || files is! ListableFileStore) {
      throw StateError('the storage cannot be listed');
    }
    if (entry.root == inheritedFamilyRoot) {
      return _InheritedRoot(LegacyFamilyStorage(secrets, files));
    }
    return _ScopedRoot(
      FamilyScopedSecretStore(secrets, entry.localFamilyId),
      FamilyScopedFileStore(files, entry.localFamilyId),
    );
  }

  bool owns(String name, {required bool file});
  Future<({List<String> secrets, List<String> files})> names();
}

class _InheritedRoot implements _Root {
  _InheritedRoot(this._storage);
  final LegacyFamilyStorage _storage;

  @override
  bool owns(String name, {required bool file}) =>
      LegacyFamilyStorage.knows(name, file: file);

  @override
  Future<({List<String> secrets, List<String> files})> names() async {
    final secrets = await _storage.secrets.listKeys();
    // The directory says which generations are its own. If it is there and does
    // not answer, they would be left behind for ever.
    if (await GenerationDirectory.read(_storage.secrets) == null) {
      await requireNoUnreadSelector(_storage.secrets);
    }
    return (secrets: secrets, files: await _storage.files.listNames());
  }
}

class _ScopedRoot implements _Root {
  _ScopedRoot(this._secrets, this._files);
  final FamilyScopedSecretStore _secrets;
  final FamilyScopedFileStore _files;

  @override
  bool owns(String name, {required bool file}) =>
      isFlatStorageName(name) && !name.startsWith('families');

  @override
  Future<({List<String> secrets, List<String> files})> names() async =>
      (secrets: await _secrets.listKeys(), files: await _files.listNames());
}

/// Brings the index of the phone up to date and says how it ended, or null
/// where there is no phone around the family. Before adding another one.
final familyIndexPublicationProvider =
    Provider<Future<FamilyIndexPublication> Function()?>((ref) => null);

/// Removes the open family from this phone, or null where there is no phone
/// around it (the web, a screen on its own). With `onlyHere`, without waiting
/// for the server.
final familyRemovalProvider = Provider<Future<void> Function({bool onlyHere})?>(
  (ref) => null,
);

/// Whether the installation still has to decide the removal of this group.
final familyRemovalPendingProvider = Provider<bool Function()?>((ref) => null);

/// The generation recorded before the family's first remote removal attempt.
final familyRemovalJournalProvider =
    Provider<Future<FamilyRemoval?> Function()?>((ref) => null);
