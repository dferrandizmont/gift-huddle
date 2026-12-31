import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/fresh_install.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/family/data/family_index.dart';
import 'package:regalos/features/family/data/family_index_migration.dart';
import 'package:regalos/features/family/data/family_manifest.dart';
import 'package:regalos/features/family/data/family_scoped_storage.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/data/generation_storage.dart';
import 'package:regalos/features/family/data/storage.dart';
import 'package:regalos/features/sync/application/v2_family_lock.dart';

import 'historical_family_data.dart';
import 'memory_stores.dart';

const kInheritedList = 'AAAAAAAAAAAAAAAAAAAAAg';
const kInheritedNode = 'AAAAAAAAAAAAAAAAAAAAAQ';
const kInheritedSync = 'AAAAAAAAAAAAAAAAAAAAAA';
const kWorkspaceId = 'BBBBBBBBBBBBBBBBBBBBBQ';
const kArchiveId = 'CCCCCCCCCCCCCCCCCCCCCA';

/// Every metadata of ADR 0012 on top of what 1.0.16 left.
const kIndexFiles = {...familyIndexTraces, '$familyIndexFile.tmp'};
const kIndexKeys = {
  familyManifestKey,
  familyIndexKey,
  familyOperationsKey,
  familyShadowIndexKey,
};

typedef StorageFault = void Function(String operation, String name);

/// A keychain that can fail, or be cut, before or after each step.
class FaultySecrets extends MemorySecretStore implements ListableSecretStore {
  StorageFault? fault;
  Future<List<String>> Function()? enumerate;

  /// Names that are there, and are listed, and read as if they were not.
  final Set<String> silent = {};

  /// What a real keychain takes for each read.
  Duration readDelay = Duration.zero;

  /// The keys that the real one remembers after the first read, like
  /// `FlutterSecretStore`: those take nothing.
  Set<String>? remembered;

  @override
  Future<List<String>> listKeys() async {
    fault?.call('list', '');
    if (enumerate case final list?) return list();
    return values.keys.toList();
  }

  @override
  Future<String?> read(String key) async {
    fault?.call('read', key);
    if (readDelay > Duration.zero && (remembered?.add(key) ?? true)) {
      await Future<void>.delayed(readDelay);
    }
    return silent.contains(key) ? null : super.read(key);
  }

  @override
  Future<void> write(String key, String value) async {
    fault?.call('before', key);
    await super.write(key, value);
    fault?.call('after', key);
  }

  @override
  Future<void> delete(String key) async {
    fault?.call('delete', key);
    await super.delete(key);
    fault?.call('deleted', key);
  }
}

class FaultyFiles extends MemoryFileStore {
  StorageFault? fault;
  Duration readDelay = Duration.zero;
  final Set<String> silentOnce = {};
  final Set<String> silent = {};

  @override
  Future<List<String>> listNames() async {
    fault?.call('list', '');
    return super.listNames();
  }

  @override
  Future<Uint8List?> read(String name) async {
    fault?.call('read', name);
    if (readDelay > Duration.zero) await Future<void>.delayed(readDelay);
    return silent.contains(name) || silentOnce.remove(name)
        ? null
        : super.read(name);
  }

  @override
  Future<void> writeAtomic(String name, Uint8List bytes) async {
    fault?.call('before', name);
    await super.writeAtomic(name, bytes);
    fault?.call('after', name);
  }

  @override
  Future<void> delete(String name) async {
    fault?.call('delete', name);
    await super.delete(name);
    fault?.call('deleted', name);
  }
}

/// How the previous versions could leave the only family.
enum InheritedLayout {
  root,
  namespace,
  managedRoot,
  managedGeneration,
  restored,
}

/// The stores of a phone that comes from a version with a single family.
class InheritedPhone {
  final secrets = FaultySecrets();
  final files = FaultyFiles();
  final lock = V2FamilyLock();

  FamilyStore get store => FamilyStore(
    secrets: secrets,
    files: files,
    deviceKeys: DeviceKeysStore(secrets),
  );

  FamilyIndexStore get index =>
      FamilyIndexStore(secrets: secrets, files: files);

  /// What the app does after its first frame. True if it is up to date.
  Future<bool> migrate({SecretStore? familyRoot}) async =>
      await publish(familyRoot: familyRoot) == FamilyIndexPublication.published;

  /// The same, with its answer.
  Future<FamilyIndexPublication> publish({SecretStore? familyRoot}) =>
      publishFamilyRoot(
        secrets: secrets,
        files: files,
        index: index,
        familyLock: lock,
        familyRoot: familyRoot,
      );

  /// What the repair does, at the request of the user.
  Future<void> rebuild() =>
      rebuildFamilyIndex(secrets: secrets, files: files, index: index);

  /// The stores of a new root of this phone.
  ({FamilyScopedSecretStore secrets, FamilyScopedFileStore files}) scoped(
    String localFamilyId,
  ) => (
    secrets: FamilyScopedSecretStore(secrets, localFamilyId),
    files: FamilyScopedFileStore(files, localFamilyId),
  );

  Future<FamilyIndex> readIndex() async =>
      (await index.read() as FamilyIndexValid).index;

  Future<Map<String, Object?>> open(String file, String key) =>
      FamilyMetadataCipher(
        file,
        key,
        secrets.values[key],
      ).open(files.files[file]!);

  Future<String> localId() async =>
      (await open(familyManifestFile, familyManifestKey))['localFamilyId']
          as String;

  void expectNoIndex() {
    expect(files.files.keys.where(kIndexFiles.contains), isEmpty);
    expect(secrets.values.keys.where(kIndexKeys.contains), isEmpty);
  }

  Map<String, Object?> snapshot({bool legacyOnly = false}) => {
    'secrets': {
      for (final entry in secrets.values.entries)
        if (!legacyOnly || !kIndexKeys.contains(entry.key))
          entry.key: entry.value,
    },
    'files': {
      for (final entry in files.files.entries)
        if (!legacyOnly || !kIndexFiles.contains(entry.key))
          entry.key: Uint8List.fromList(entry.value),
    },
  };
}

/// The legacy storage layouts used by the index publication tests.
Future<InheritedPhone> inheritedPhone(
  InheritedLayout layout, {
  bool v1016 = false,
  bool document = true,
  bool populated = false,
  String listId = kInheritedList,
  String? documentList,
}) async {
  final phone = InheritedPhone();
  final prefix = switch (layout) {
    InheritedLayout.root || InheritedLayout.managedRoot => '',
    InheritedLayout.namespace ||
    InheritedLayout.restored => 'generation.$kWorkspaceId.',
    InheritedLayout.managedGeneration => 'generation.$kInheritedSync.',
  };
  final localKey = Uint8List.fromList(List.filled(32, 7));
  phone.secrets.values.addAll({
    '${prefix}family.identity': jsonEncode({
      'listId': listId,
      'node': kInheritedNode,
      'deviceName': 'Aritz',
      'peerName': 'Nora',
      'paired': true,
      if (v1016) 'inheritedSharedList': true,
    }),
    '${prefix}family.key': encodeBase64Url(List.filled(32, 9)),
    if (document) '${prefix}family.localKey': encodeBase64Url(localKey),
    if (layout == InheritedLayout.namespace)
      legacyFamilyNamespaceKey: kWorkspaceId,
    if (layout != InheritedLayout.root && layout != InheritedLayout.namespace)
      '${prefix}family.syncV2': jsonEncode({
        'v': 2,
        'l': listId,
        'd': kInheritedNode,
        'sid': kInheritedSync,
      }),
    if (layout != InheritedLayout.root && layout != InheritedLayout.namespace)
      generationDirectoryKey: jsonEncode({
        'v': 1,
        'active': kInheritedSync,
        'entries': {
          kInheritedSync: {'listId': listId, 'legacy': prefix.isEmpty},
          if (layout == InheritedLayout.restored)
            kArchiveId: {'listId': listId, 'legacy': true},
        },
        if (layout == InheritedLayout.restored) ...{
          'storagePrefixes': {kInheritedSync: prefix},
          'recoveryArchives': {kArchiveId: kInheritedSync},
        },
      }),
  });
  phone.files.files[kInstallMarkerFileName] = Uint8List(0);
  phone.files.files['review.json'] = Uint8List.fromList([42, 0, 6]);
  if (document) {
    final stamp = populated
        ? '001798113600000-0000-$kInheritedNode'
        : '000000000000001-0000-$kInheritedNode';
    final collections = <String, Map<String, Object?>>{};
    void put(String collection, String id, Map<String, Object?> fields) {
      (collections[collection] ??= {})[id] = {
        for (final entry in fields.entries) entry.key: [entry.value, stamp],
      };
    }

    put('recipients', 'aritz', {
      'name': 'Aritz',
      'colorIndex': 0,
      'archived': false,
    });
    if (populated) {
      for (final (collection, id, fields) in historicalRecords) {
        put(collection, id, fields);
      }
      put('gifts', 'kite', historicalSurprise);
      put('gifts', 'discarded', {'deleted': true});
      put('wishes', 'skates', historicalWish);
      put('wishes', 'discarded-wish', {'deleted': true});
    }
    // RGD1 from both release commits: header, 12-byte nonce, JSON ciphertext
    // and 16-byte tag, with regalos-doc:v1 as associated data.
    final box = await AesGcm.with256bits().encrypt(
      utf8.encode(
        jsonEncode({
          'v': 1,
          'listId': documentList ?? listId,
          'c': collections,
        }),
      ),
      nonce: Uint8List(12),
      secretKey: SecretKey(localKey),
      aad: utf8.encode('regalos-doc:v1'),
    );
    phone.files.files['${prefix}family.doc'] = Uint8List.fromList([
      0x52,
      0x47,
      0x44,
      1,
      ...box.nonce,
      ...box.cipherText,
      ...box.mac.bytes,
    ]);
  }
  return phone;
}
