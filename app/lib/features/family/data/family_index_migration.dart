import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../../app/fresh_install.dart';
import '../../../core/sync/envelope.dart' show FamilyKey, decodeBase64Url;
import '../../../core/sync/pairing_v2.dart' show SyncIdentityV2;
import '../../sync/application/v2_family_lock.dart';
import 'family_index.dart';
import 'family_manifest.dart';
import 'family_scoped_storage.dart';
import 'family_store.dart';
import 'generation_storage.dart';
import 'recovery_store.dart';
import 'renewal_journal_store.dart';
import 'storage.dart';

/// Changes of the identity that the family itself resumes. What is pending
/// about its copies outside (codes, invitations, a transferred list) does not
/// count: it can last for ever, the index does not tell it, and whatever
/// changes the list notes it first (`FamilyIndexStore.beginChange`).
const _scopedMarkers = ['family.selfPersonChange', 'family.pendingV2'];

final _generation = RegExp(r'^generation\.[A-Za-z0-9_-]{22}\.');

/// How the publication of the index ended. Everything but [published] and
/// [noFamily] leaves the phone as it was: its family opens the same, and
/// another one cannot be added until it is solved.
enum FamilyIndexPublication {
  published,

  /// There is nothing to publish: the first family does not need the index.
  noFamily,

  /// Its identity is changing (a restore, a renewal). It ends on its own, with
  /// network, and then it is published.
  operation,

  /// The phone keeps the document of another family that nobody claims, or the
  /// index cannot be opened. It does not solve itself.
  otherData,

  /// The parts of the family do not agree. It does not solve itself.
  damaged,

  /// The storage did not answer. Worth another try.
  unavailable,
}

/// Why a root cannot be told in the index.
class _Unclear extends FormatException {
  const _Unclear(this.reason) : super('unclear family root');

  final FamilyIndexPublication reason;
}

typedef _Source = ({
  String? directory,
  String? namespace,
  String? activeSyncId,
  String? directoryListId,
  String? identity,
  String? familyKey,
  String? syncIdentity,
  String? localKey,
  Uint8List? document,
});

/// What a root holds, once its keys, identity and document agree.
typedef FamilyRootIdentity = ({String listId, String node, String? syncId});

/// Inspects a root, the inherited one unless [localFamilyId] says another,
/// and, when it holds one coherent family with its identity settled, writes
/// its manifest and publishes the index. If not, it says why, the phone goes
/// on without index and it is tried again.
///
/// It never modifies what is already there and makes no requests. [secrets]
/// and [files] are the physical stores; [familyRoot] shares the queues of the
/// open family and [openListId] is its list: no other one is published. A root
/// with a prefix is only brought up to date: whoever creates it adds it.
Future<FamilyIndexPublication> publishFamilyRoot({
  required SecretStore secrets,
  required FileStore files,
  required FamilyIndexStore index,
  required V2FamilyLock familyLock,
  SecretStore? familyRoot,
  String? openListId,
  String? localFamilyId,
  Duration? patience,
}) async {
  if (kIsWeb ||
      secrets is! ListableSecretStore ||
      files is! ListableFileStore) {
    return FamilyIndexPublication.unavailable;
  }
  final inherited = localFamilyId == null;
  final rootName = inherited ? inheritedFamilyRoot : 'families.$localFamilyId.';
  final physicalSecrets = secrets;
  final physicalFiles = files;
  if (!inherited) {
    secrets = FamilyScopedSecretStore(physicalSecrets, localFamilyId);
    files = FamilyScopedFileStore(physicalFiles, localFamilyId);
  }
  final own = secrets;
  final ownFiles = files;
  try {
    // Before the inventory, that can take long: a family replaced meanwhile
    // has to be noticed. What does not add up may only be a key that does not
    // answer, and the inventory tells.
    _Source? source;
    try {
      source = await _inspect(own, ownFiles, inherited: inherited);
      await _identityOf(source);
    } on _Unclear catch (error) {
      if (error.reason == FamilyIndexPublication.operation) rethrow;
      source = null;
    } on FormatException {
      source = null;
    } on FamilyStoreException {
      source = null;
    }
    // A native inventory can stall. Keep it outside all family queues. It also
    // corrects what was remembered as absent.
    final physicalKeys = (await physicalSecrets.listKeys().timeout(
      const Duration(seconds: 2),
    )).toSet();
    final keys = inherited
        ? physicalKeys
        : {
            for (final key in physicalKeys)
              if (key.startsWith(rootName)) key.substring(rootName.length),
          };
    final before =
        source ??
        await _inspect(own, ownFiles, listedKeys: keys, inherited: inherited);
    final identity = await _identityOf(before);
    if (openListId != null && identity.listId != openListId) {
      return FamilyIndexPublication.operation;
    }
    // Same order as generation activation and document edits. Authentication
    // of the potentially large legacy document happens outside these queues.
    final root = familyRoot ?? own;
    return await familyLock.runSoon(
      () => GenerationStorageQueue.on(root, generationDirectoryQueueName).run(
        () => GenerationStorageQueue.on(root, familyListQueueName).run(
          () => GenerationStorageQueue.on(root, 'family.doc').run(() async {
            final current = await _inspect(
              own,
              ownFiles,
              listedKeys: keys,
              inherited: inherited,
            );
            if (!_sameSource(before, current)) {
              return FamilyIndexPublication.operation;
            }
            final read = await index.read();
            if (!inherited &&
                (read is! FamilyIndexValid ||
                    read.index.entryOf(rootName) == null)) {
              return FamilyIndexPublication.otherData;
            }
            // An index with only this family would hide the others for ever.
            if (read is! FamilyIndexValid &&
                (physicalKeys.any((name) => familyRootOfName(name) != null) ||
                    (await physicalFiles.listNames()).any(
                      (name) => familyRootOfName(name) != null,
                    ))) {
              return FamilyIndexPublication.otherData;
            }
            // Other families could be in an index that does not answer. It is
            // only replaced when its repair asked for it.
            if (read is FamilyIndexUnreadable &&
                !(await index.operations()).changes.contains(
                  inheritedFamilyRoot,
                )) {
              return FamilyIndexPublication.otherData;
            }
            final base = read is FamilyIndexValid
                ? read.index
                : FamilyIndex(selected: null, entries: const []);
            // Two roots cannot be of the same list.
            if (base.entries.any(
              (e) => e.root != rootName && e.listId == identity.listId,
            )) {
              return FamilyIndexPublication.damaged;
            }
            final entry = await _writeManifest(
              own,
              ownFiles,
              identity,
              known: base.entryOf(rootName),
              root: rootName,
              // With several, a family without a name could not be told apart.
              keepAlias: base.entries.length > 1,
            );
            final next = base.put(entry);
            if (read is! FamilyIndexValid ||
                jsonEncode(base.toJson()) != jsonEncode(next.toJson())) {
              await index.publish(
                next,
                repaired: read is FamilyIndexUnreadable,
              );
            }
            await index.endChange(rootName);
            return FamilyIndexPublication.published;
          }),
        ),
      ),
      within: patience,
    );
  } on V2FamilyBusy {
    rethrow;
  } on _Unclear catch (error) {
    return error.reason;
  } on FormatException {
    return FamilyIndexPublication.damaged;
  } on FamilyStoreUnavailable {
    return FamilyIndexPublication.unavailable;
  } on FamilyStoreException {
    return FamilyIndexPublication.damaged;
  } on Object {
    if (kDebugMode) debugPrint('Family index deferred');
    return FamilyIndexPublication.unavailable;
  }
}

/// Rebuilds the index from the roots, at the request of the user. Every root
/// has to be whole: with one that is not, two that claim the same list, or a
/// read that fails, it throws and publishes nothing. One whose removal was
/// already decided does not have to be whole: it stays as `erasing`, to finish.
///
/// No family may be open. A phone that only has the inherited root does not
/// need the proof: that root is told apart by its names, and the family itself
/// checks it when it opens. Its change is noted and the index follows.
Future<void> rebuildFamilyIndex({
  required ListableSecretStore secrets,
  required ListableFileStore files,
  required FamilyIndexStore index,
}) async {
  final names = (await files.listNames()).toSet();
  final keys = (await secrets.listKeys()).toSet();
  final roots = {
    for (final name in [...names, ...keys]) ?familyRootOfName(name),
  };
  final read = await index.read();
  if (roots.isEmpty &&
      (read is! FamilyIndexValid ||
          read.index.entries.every((e) => e.root == inheritedFamilyRoot)) &&
      !await _isHalfErasedAlone(secrets, files, index, read, names)) {
    await index.beginChange(inheritedFamilyRoot);
    return;
  }

  // Unreadable operations could name a half removal: it throws.
  final operations = await index.operations();
  final entries = <FamilyIndexEntry>[];
  final erasing = <FamilyIndexEntry>[];
  Future<bool> isHalfErased(String root) async {
    final entry = await _halfErased(
      secrets,
      files,
      root,
      known: read is FamilyIndexValid ? read.index.entryOf(root) : null,
      removal: operations.removals[root],
      names: names,
    );
    if (entry != null) erasing.add(entry);
    return entry != null;
  }

  if (await isHalfErased(inheritedFamilyRoot)) {
    // Its removal goes on.
  } else if (names.contains(familyManifestFile) ||
      names.contains(kFamilyDocFileName) ||
      keys.contains(generationDirectoryKey) ||
      keys.contains(legacyFamilyNamespaceKey) ||
      keys.contains('family.identity')) {
    final identity = await _identityOf(
      await _inspect(secrets, files, listedKeys: keys),
    );
    entries.add(
      await _writeManifest(
        secrets,
        files,
        identity,
        known: read is FamilyIndexValid
            ? read.index.entryOf(inheritedFamilyRoot)
            : null,
      ),
    );
  }
  for (final root in roots) {
    if (await isHalfErased(root)) continue;
    final id = root.substring('families.'.length, root.length - 1);
    final scopedSecrets = FamilyScopedSecretStore(secrets, id);
    final scopedFiles = FamilyScopedFileStore(files, id);
    final bytes = await scopedFiles.read(familyManifestFile);
    // An addition that did not get as far as its manifest is not a family yet.
    if (bytes == null && operations.additions.contains(root)) continue;
    if (bytes == null) throw const FormatException('family without manifest');
    final manifest = FamilyManifest.fromJson(
      await (await FamilyMetadataCipher.prepare(
        scopedSecrets,
        familyManifestFile,
        familyManifestKey,
        allowMissingKey: false,
      )).open(bytes),
    );
    final identity = await _identityOf(
      await _inspect(
        scopedSecrets,
        scopedFiles,
        listedKeys: {
          for (final key in keys)
            if (key.startsWith(root)) key.substring(root.length),
        },
        inherited: false,
      ),
    );
    if (manifest.localFamilyId != id || manifest.listId != identity.listId) {
      throw const FormatException('family does not match its manifest');
    }
    final known = read is FamilyIndexValid ? read.index.entryOf(root) : null;
    entries.add(
      FamilyIndexEntry(
        localFamilyId: id,
        root: root,
        listId: identity.listId,
        alias: known?.alias ?? manifest.alias,
        node: identity.node,
        syncId: identity.syncId,
        seen: known?.seen,
      ),
    );
  }
  final previous = read is FamilyIndexValid ? read.index.selected : null;
  await index.publish(
    FamilyIndex(
      selected: entries.any((e) => e.localFamilyId == previous)
          ? previous
          : null,
      entries: [
        for (final entry in entries)
          switch (operations.removals[entry.root]) {
            final removal? when removal.isOf(entry) => entry.withState(
              removal.phase == FamilyRemovalPhase.local
                  ? FamilyEntryState.erasing
                  : FamilyEntryState.deleting,
            ),
            _ => entry,
          },
        // The last ones: a family that is whole opens before.
        ...erasing,
      ],
    ),
    repaired: read is FamilyIndexUnreadable,
  );
}

/// The only family of the phone, half erased: it must not open again. What
/// cannot be told is left for the family itself to say when it opens.
Future<bool> _isHalfErasedAlone(
  ListableSecretStore secrets,
  FileStore files,
  FamilyIndexStore index,
  FamilyIndexRead read,
  Set<String> names,
) async {
  try {
    return await _halfErased(
          secrets,
          files,
          inheritedFamilyRoot,
          known: read is FamilyIndexValid
              ? read.index.entryOf(inheritedFamilyRoot)
              : null,
          removal: (await index.operations()).removals[inheritedFamilyRoot],
          names: names,
        ) !=
        null;
  } on Object {
    return false;
  }
}

/// The entry of a root whose deletion was decided and not finished, or null if
/// it has to be treated as a family. A note alone does not decide: it could be
/// the leftover of another family that had the same root. Either the index
/// says it, or the manifest, that is deleted after the documents, is the one
/// of the note, or there is no document left to lose.
Future<FamilyIndexEntry?> _halfErased(
  ListableSecretStore secrets,
  FileStore files,
  String root, {
  required FamilyIndexEntry? known,
  required FamilyRemoval? removal,
  required Set<String> names,
}) async {
  if (known?.state == FamilyEntryState.erasing) return known;
  if (removal == null ||
      removal.phase != FamilyRemovalPhase.local ||
      (known != null && !removal.isOf(known))) {
    return null;
  }
  final hasDocument = names.any(
    (name) =>
        name.startsWith(root) &&
        (root != inheritedFamilyRoot || familyRootOfName(name) == null) &&
        name.endsWith(kFamilyDocFileName),
  );
  if (hasDocument) {
    final bytes = await files.read('$root$familyManifestFile');
    if (bytes == null) return null;
    final manifest = FamilyManifest.fromJson(
      await FamilyMetadataCipher(
        familyManifestFile,
        familyManifestKey,
        await secrets.read('$root$familyManifestKey'),
      ).open(bytes),
    );
    if (manifest.localFamilyId != removal.localFamilyId ||
        manifest.listId != removal.listId) {
      return null;
    }
  } else {
    // Another family without document yet would still have its identity.
    final own = root == inheritedFamilyRoot
        ? secrets
        : FamilyScopedSecretStore(secrets, removal.localFamilyId);
    // One that is there and does not answer is not deleted for it.
    final directory = await GenerationDirectory.read(own);
    if (directory == null) await requireNoUnreadSelector(own);
    final prefix =
        directory?.prefixFor(directory.active) ?? await legacyFamilyPrefix(own);
    final identityKey = '${prefix}family.identity';
    final raw =
        await own.read(identityKey) ?? await rereadSecret(own, identityKey);
    if (raw != null && (jsonDecode(raw) as Map)['listId'] != removal.listId) {
      return null;
    }
  }
  return FamilyIndexEntry(
    localFamilyId: removal.localFamilyId,
    root: root,
    listId: removal.listId,
    alias: '',
    // Nobody asks who this phone was in a family that is being deleted.
    node: removal.localFamilyId,
    syncId: removal.syncId,
    state: FamilyEntryState.erasing,
  );
}

/// Whether the inherited root keeps a document or a directory of generations,
/// whatever the family itself could load. Without them the phone is empty.
///
/// A keychain that lost everything no longer says which generation was the
/// installed one: any of them with a document counts, unless its age says that
/// it is a temporary workspace. [emptyByIndex] is for an index that answers
/// and has no such family: then what is left there is not one.
///
/// 1.0.16 left that age in the generation that it recovered with a code. The
/// journal still says that it was activated, also without the selector that
/// named it, and what the journal cannot answer counts as data.
Future<bool> hasInheritedFamilyData(
  SecretStore secrets,
  FileStore files,
  Set<String> names, {
  bool emptyByIndex = false,
}) async {
  if (names.contains(kFamilyDocFileName) ||
      await secrets.read(generationDirectoryKey) != null) {
    return true;
  }
  final prefix = await legacyFamilyPrefix(secrets);
  if (names.contains('$prefix$kFamilyDocFileName')) return true;
  if (emptyByIndex) return false;
  if (_unclaimedDocuments(names).isNotEmpty) return true;
  // The one installed by 1.0.16 can still have the age of when it was
  // temporary: a selector that is listed and does not answer names it.
  if (secrets is! ListableSecretStore ||
      !names.any(
        (name) =>
            _generation.hasMatch(name) && name.endsWith(kFamilyDocFileName),
      )) {
    return false;
  }
  final keys = await secrets.listKeys();
  if (keys.contains(generationDirectoryKey) ||
      keys.contains(legacyFamilyNamespaceKey)) {
    return true;
  }
  final (:restore, :unreadable) = await RecoveryStore(
    secrets: secrets,
    files: files,
  ).inspect();
  return unreadable ||
      (restore?.phase == RecoveryPhase.active &&
          names.contains(
            'generation.${restore!.operationId}.$kFamilyDocFileName',
          ));
}

/// The generations with a document that are not temporary workspaces.
Iterable<String> _unclaimedDocuments(Set<String> names) => {
  for (final name in names)
    if (_generation.firstMatch(name)?[0] case final prefix?
        when name == '$prefix$kFamilyDocFileName' &&
            !names.contains('$prefix$recoveryWorkspaceAgeFile'))
      prefix,
};

/// The family of [source]. It throws if its parts do not agree.
Future<FamilyRootIdentity> _identityOf(_Source source) async {
  const damaged = _Unclear(FamilyIndexPublication.damaged);
  if (source.identity == null || source.familyKey == null) throw damaged;
  final identity = FamilyIdentity.fromJson(
    Map<String, Object?>.from(jsonDecode(source.identity!) as Map),
  );
  FamilyKey.fromBase64Url(source.familyKey!);
  final sync = source.syncIdentity == null
      ? null
      : SyncIdentityV2.fromJson(jsonDecode(source.syncIdentity!));
  if ((source.directoryListId != null &&
          source.directoryListId != identity.listId) ||
      (sync != null &&
          (sync.listId != identity.listId ||
              sync.deviceId != identity.node ||
              (source.activeSyncId != null &&
                  source.activeSyncId != sync.syncId)))) {
    throw damaged;
  }
  final key = source.localKey;
  if (key != null && decodeBase64Url(key).length != 32) throw damaged;
  final document = source.document;
  if (document != null) {
    if (key == null ||
        await FamilyStore.authenticateShadowDocument(document, key) !=
            identity.listId) {
      throw damaged;
    }
  } else if (source.directory != null) {
    throw damaged;
  }
  return (
    listId: identity.listId,
    node: identity.node,
    syncId: sync?.syncId ?? source.activeSyncId,
  );
}

/// What a root holds. It throws [_Unclear] if its identity is not settled.
Future<_Source> _inspect(
  SecretStore secrets,
  ListableFileStore files, {
  Set<String> listedKeys = const {},
  bool inherited = true,
}) async {
  const changing = _Unclear(FamilyIndexPublication.operation);
  final names = (await files.listNames()).toSet();
  if ((inherited && !names.contains(kInstallMarkerFileName)) ||
      names.contains(confirmedEraseFile)) {
    throw changing;
  }

  final directoryRaw = await secrets.read(generationDirectoryKey);
  final directory = await GenerationDirectory.read(secrets);
  final namespace = directory == null
      ? await secrets.read(legacyFamilyNamespaceKey)
      : null;
  if (namespace != null) checkGenerationId(namespace);
  if (installedGenerationUnknown(
    listedKeys,
    directory,
    namespace == null ? '' : 'generation.$namespace.',
  )) {
    throw const _Unclear(FamilyIndexPublication.unavailable);
  }
  final prefix = directory != null
      ? directory.prefixFor(directory.active)
      : namespace == null
      ? ''
      : 'generation.$namespace.';

  // A key that is listed and reads as missing says nothing of the family.
  const silent = _Unclear(FamilyIndexPublication.unavailable);
  if (await secrets.read(recoveryRestoringKey) != null ||
      await RenewalJournalStore(secrets: secrets, files: files).read() !=
          null ||
      await RecoveryStore(secrets: secrets, files: files).isRestoring()) {
    throw changing;
  }
  for (final marker in _scopedMarkers) {
    if (await secrets.read('$prefix$marker') != null) throw changing;
    if (listedKeys.contains('$prefix$marker')) throw silent;
  }
  if (listedKeys.contains(recoveryRestoringKey)) throw silent;
  // Gift deletion and surprise migration journals remain owned by their
  // engines. They can persist after completion and the shadow never uses them.
  // A temporary file is a write that was cut: what it replaced is still good.
  if (names.contains('${prefix}family.protection')) throw changing;
  final registered = {
    prefix,
    if (directory != null)
      for (final id in directory.entries.keys) directory.prefixFor(id),
  };
  // The document of an unregistered generation could be a family that this
  // keychain no longer knows. A temporary workspace is not.
  if (_unclaimedDocuments(names).any((p) => !registered.contains(p))) {
    throw const _Unclear(FamilyIndexPublication.otherData);
  }

  final data = await FamilyStore.readShadowSource(secrets, files, prefix);
  if (data.missing.any((name) => listedKeys.contains('$prefix$name')) ||
      (data.document == null && names.contains('$prefix$kFamilyDocFileName'))) {
    throw silent;
  }
  final active = directory?.active;
  return (
    directory: directoryRaw,
    namespace: namespace,
    activeSyncId: active,
    directoryListId: directory?.entries[active]?.listId,
    identity: data.identity,
    familyKey: data.familyKey,
    syncIdentity: data.syncIdentity,
    localKey: data.localKey,
    document: data.document,
  );
}

bool _sameSource(_Source source, _Source current) =>
    source.directory == current.directory &&
    source.namespace == current.namespace &&
    source.activeSyncId == current.activeSyncId &&
    source.directoryListId == current.directoryListId &&
    source.identity == current.identity &&
    source.familyKey == current.familyKey &&
    source.syncIdentity == current.syncIdentity &&
    source.localKey == current.localKey &&
    listEquals(source.document, current.document);

/// Writes the manifest of a new root, or the private name that has just been
/// given to a family. The index goes first and decides: this copy only serves
/// to rebuild it.
Future<void> writeFamilyManifest(
  SecretStore secrets,
  FileStore files,
  FamilyManifest manifest,
) async {
  await FamilyMetadataCipher(
    familyManifestFile,
    familyManifestKey,
    await metadataKeyToWrite(
      secrets,
      files,
      familyManifestFile,
      familyManifestKey,
    ),
  ).write(secrets, files, manifest.toJson());
}

/// The manifest of a root and its entry. The root is known by its names, so
/// it cannot be mistaken for another: a manifest that is stale, or that cannot
/// be opened any more, is written again, with the id and the private name that
/// the index knew if there is one.
Future<FamilyIndexEntry> _writeManifest(
  SecretStore secrets,
  FileStore files,
  FamilyRootIdentity identity, {
  required FamilyIndexEntry? known,
  String root = inheritedFamilyRoot,
  bool keepAlias = false,
}) async {
  // A keychain that fails, or that does not answer for a key that it lists,
  // must not pass for a lost key: the family would get another id.
  final key = await metadataKeyToWrite(
    secrets,
    files,
    familyManifestFile,
    familyManifestKey,
  );
  final bytes = await files.read(familyManifestFile);
  FamilyManifest? manifest;
  try {
    if (bytes != null && key != null) {
      manifest = FamilyManifest.fromJson(
        await FamilyMetadataCipher(
          familyManifestFile,
          familyManifestKey,
          key,
        ).open(bytes),
      );
    }
  } on Object {
    manifest = null;
  }
  final sameList = known != null && known.listId == identity.listId;
  // The names of a root with a prefix carry its id: another list in it is
  // still the same root.
  final sameId = sameList || (known != null && root != inheritedFamilyRoot);
  if (manifest == null ||
      manifest.listId != identity.listId ||
      (sameId &&
          (known.localFamilyId != manifest.localFamilyId ||
              known.alias != manifest.alias))) {
    final next = FamilyManifest(identity.listId);
    manifest = FamilyManifest.of(
      localFamilyId: sameId ? known.localFamilyId : next.localFamilyId,
      listId: identity.listId,
      alias: sameId || keepAlias ? known?.alias ?? '' : next.alias,
    );
    await FamilyMetadataCipher(
      familyManifestFile,
      familyManifestKey,
      key,
    ).write(secrets, files, manifest.toJson());
  }
  return FamilyIndexEntry(
    localFamilyId: manifest.localFamilyId,
    root: root,
    listId: manifest.listId,
    alias: manifest.alias,
    node: identity.node,
    syncId: identity.syncId,
    state: sameList ? known.state : FamilyEntryState.ready,
    seen: sameList ? known.seen : null,
  );
}
