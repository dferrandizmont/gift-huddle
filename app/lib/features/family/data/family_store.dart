import 'dart:convert';
import 'dart:developer' show Timeline, TimelineTask;
import 'dart:math';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart' show DartSha256;
import 'package:flutter/foundation.dart' show kIsWeb, listEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/platform/task_runner.dart';
import '../../../core/sync/device_keys.dart' show DeviceKeys, kSyncIdPattern;
import '../../../core/sync/device_registry.dart';
import '../../../core/sync/access_policy.dart';
import '../../../core/sync/common_envelope_v4.dart' show CommonKeyMode;
import '../../../core/sync/envelope.dart';
import '../../../core/sync/family_doc.dart';
import '../../../core/sync/hlc.dart';
import '../../../core/sync/model.dart' show Collections;
import '../../../core/sync/pairing_v2.dart' show SyncIdentityV2;
import '../../../core/sync/protected_doc.dart' show SlotSet;
import 'device_keys_store.dart';
import 'family_index.dart';
import 'generation_storage.dart';
import 'storage.dart';
import 'storage_providers.dart';
import 'surprise_migration_journal.dart';

const _identityKey = 'family.identity';
const _familyKeyKey = 'family.key';
const _localKeyKey = 'family.localKey';
const _docFile = 'family.doc';
const _syncRevisionKey = 'family.syncRevision';
const confirmedSyncRevision = 'confirmed';
const _registryFile = 'family.registry';
const _slotsFile = 'family.slots';
const _commonKeysFile = 'family.commonkeys';
const _retainedCommonsFile = 'family.retainedcommons';
const _surpriseMigrationFile = 'family.surpriseMigration';
const _surpriseMigrationFilesKey = 'family.surpriseMigrationFiles';
const _scopePeopleKey = 'family.scopePeople';
const _syncV2Key = 'family.syncV2';
const _syncV2StateKey = 'family.syncV2State';
const _pendingAutomaticRetirementKey = 'family.pendingAutomaticRetirement';
const _removalCoverageKey = 'family.removalCoverage';
const _departureMark = 'leaving';
const _confirmedDepartureMark = 'left';
const _legacyV1Key = 'family.legacyV1';
const _v1ProofKey = 'family.v1ProofKey';
const _pendingV2Key = 'family.pendingV2';
const _orphansKey = 'family.orphans';
const _selfPersonChangeKey = 'family.selfPersonChange';
const _pairingPendingGuestKey = 'family.pairingPendingGuest';
const _commonKeysMarkerKey = 'family.commonKeysMarker';
const _commonFormatFloorKey = 'family.commonFormatFloor';
const _commonKeyModeKey = 'family.commonKeyMode';
const _retainedPendingKey = 'family.retainedPending';
const _recoverySlotManifest = 'family.recoverySlotManifest';
const _legacyRecoverySlotCache = 'family.recoverySlotCache';
const _recoveryBootstrapFile = 'family.recoveryBootstrap';
const _magic = [0x52, 0x47, 0x44, 0x01]; // "RGD" + versión 1

/// Lo que vale una marca de formato mínimo que no se entiende: el formato 2
/// (el más alto que conoce esta versión).
const int kCommonFormatFloorUnknown = 2;
const _nonceLength = 12;
const _macLength = 16;
final _aad = utf8.encode('regalos-doc:v1');
final _slotsAad = utf8.encode('regalos-slots:v1');

typedef _SlotsCache = ({
  String namespace,
  String? identity,
  Hash keyFingerprint,
  Object revision,
  Future<SlotSet> slots,
});

/// No se puede leer lo guardado (clave local perdida, fichero dañado...).
class FamilyStoreException implements Exception {
  /// Crea el error.
  const FamilyStoreException(this.message);

  /// Qué ha pasado.
  final String message;

  @override
  String toString() => 'FamilyStoreException: $message';
}

/// The key store holds something of the family that it has just read as
/// missing. Nothing is damaged: reading again can work.
class FamilyStoreUnavailable extends FamilyStoreException {
  const FamilyStoreUnavailable() : super('el almacén seguro no responde');
}

/// Quién es este móvil dentro de la familia.
class FamilyIdentity {
  /// Crea la identidad.
  const FamilyIdentity({
    required this.listId,
    required this.node,
    required this.deviceName,
    this.peerName,
    this.paired = false,
    this.selfRecipientId,
    this.formerSelf = const <String>{},
    this.inheritedSharedList = false,
  });

  /// Lee la identidad. Lanza [FormatException] si no es válida.
  factory FamilyIdentity.fromJson(Map<String, Object?> json) {
    final listId = json['listId'];
    final node = json['node'];
    final deviceName = json['deviceName'];
    if (listId is! String ||
        listId.isEmpty ||
        node is! String ||
        node.isEmpty ||
        deviceName is! String) {
      throw const FormatException('identidad no válida');
    }
    final peer = json['peerName'];
    final self = json['selfRecipientId'];
    final former = json['formerSelf'];
    return FamilyIdentity(
      listId: listId,
      node: node,
      deviceName: deviceName,
      peerName: peer is String ? peer : null,
      paired: json['paired'] == true,
      inheritedSharedList: json['inheritedSharedList'] == true,
      selfRecipientId: self is String && self.isNotEmpty ? self : null,
      formerSelf: {
        if (former is List)
          for (final id in former)
            if (id is String && id.isNotEmpty) id,
      },
    );
  }

  /// Id de la lista de la familia.
  final String listId;

  /// Id de este dispositivo en el reloj lógico.
  final String node;

  /// Nombre de este móvil.
  final String deviceName;

  /// Nombre del otro móvil, si este se unió por QR.
  final String? peerName;

  /// Si ya hay otro móvil emparejado.
  final bool paired;

  /// «Yo»: el id estable de la persona dueña de este móvil, o null si no se
  /// ha elegido. Es local: nunca va al documento compartido, y nunca guarda
  /// el nombre ni el texto «Yo» (ADR 0004). Elegirla no da permisos.
  final String? selfRecipientId;

  /// Personas de las que fue este móvil. En RG 4 se conservan al heredar
  /// un común compartido y se guardan en la cápsula personal de recuperación.
  /// En los formatos anteriores se ocultan hasta aprobar el cambio y se
  /// purgan al estrenar una generación local.
  final Set<String> formerSelf;

  /// La generación local conserva datos de un común RG 4 compartido.
  final bool inheritedSharedList;

  /// Copia con cambios.
  FamilyIdentity copyWith({
    String? peerName,
    bool? paired,
    String? deviceName,
  }) => FamilyIdentity(
    listId: listId,
    node: node,
    deviceName: deviceName ?? this.deviceName,
    peerName: peerName ?? this.peerName,
    paired: paired ?? this.paired,
    selfRecipientId: selfRecipientId,
    formerSelf: formerSelf,
    inheritedSharedList: inheritedSharedList,
  );

  /// Copia con otra persona de «Yo» (null la quita).
  FamilyIdentity withSelfRecipient(String? recipientId) => FamilyIdentity(
    listId: listId,
    node: node,
    deviceName: deviceName,
    peerName: peerName,
    paired: paired,
    selfRecipientId: recipientId,
    formerSelf: formerSelf,
    inheritedSharedList: inheritedSharedList,
  );

  /// Copia con otras personas anteriores ([formerSelf]).
  FamilyIdentity withFormerSelf(Set<String> people) => FamilyIdentity(
    listId: listId,
    node: node,
    deviceName: deviceName,
    peerName: peerName,
    paired: paired,
    selfRecipientId: selfRecipientId,
    formerSelf: Set.unmodifiable(people),
    inheritedSharedList: inheritedSharedList,
  );

  /// A JSON.
  Map<String, Object?> toJson() => <String, Object?>{
    'listId': listId,
    'node': node,
    'deviceName': deviceName,
    'peerName': peerName,
    'paired': paired,
    if (selfRecipientId != null) 'selfRecipientId': selfRecipientId,
    if (formerSelf.isNotEmpty) 'formerSelf': formerSelf.toList()..sort(),
    if (inheritedSharedList) 'inheritedSharedList': true,
  };
}

/// Todo lo que se guarda de una familia.
class StoredFamily {
  /// Crea el conjunto.
  const StoredFamily({
    required this.identity,
    required this.key,
    required this.doc,
  });

  /// Identidad de este móvil.
  final FamilyIdentity identity;

  /// Clave de la familia.
  final FamilyKey key;

  /// El documento.
  final FamilyDoc doc;
}

typedef VerifiedRegistry = ({
  DeviceRegistry registry,
  RegistryView view,
  DeviceKeys keys,
});

typedef LocalRegistryRead = ({
  bool hasV2Identity,
  VerifiedRegistry? snapshot,
  RegistryException? viewError,
});

/// Guardado local de la familia.
///
/// El documento va cifrado (AES-256-GCM) en un fichero privado con una clave
/// local distinta de la de la familia; esa clave, la identidad y la clave de
/// la familia van en el almacén seguro del sistema.
class FamilyStore {
  /// Crea el guardado sobre [secrets] y [files]. [deviceKeys] tiene que ser
  /// el mismo guardado de claves que usa el resto de la app: sus escrituras
  /// van en una sola cola, y con dos instancias purgar el llavero podría
  /// pisarse con guardarlo (revisión de seguridad, N5).
  /// [runDocumentTask] también ejecuta proyecciones de la familia y se puede
  /// sustituir en pruebas con reloj simulado.
  FamilyStore({
    required SecretStore secrets,
    required FileStore files,
    required this._deviceKeys,
    this._beforeListChange,
    this._runDocumentTask = runTask,
  }) : _secrets = GenerationSecretStore.active(secrets),
       _files = GenerationFileStore.active(files, secrets);

  final SecretStore _secrets;
  final FileStore _files;
  final DeviceKeysStore _deviceKeys;
  final Future<T> Function<T>(Future<T> Function()) _runDocumentTask;
  static final _aes = AesGcm.with256bits();
  _SlotsCache? _slotsCache;
  (int, String)? _loadedActivation;
  Hlc? _recoveryHlc;

  Future<(int, String)> _activation() async {
    final root = (_secrets as GenerationSecretStore).root;
    final directory = await GenerationDirectory.read(root);
    return directory == null
        ? (0, await legacyFamilyPrefix(root))
        : (directory.activation, directory.prefixFor(directory.active));
  }

  Future<T> _inGeneration<T>(Future<T> Function() task) =>
      (_secrets as GenerationSecretStore).inGeneration(task);

  /// Ejecuta un cálculo sobre datos de familia ya leídos.
  Future<T> runFamilyTask<T>(Future<T> Function() task) =>
      _runDocumentTask(task);

  /// Raw inputs for the shadow migration. Read the original bytes with a
  /// fixed prefix and never invoke load() or the local key generator.
  static Future<
    ({
      String? identity,
      String? familyKey,
      String? syncIdentity,
      String? localKey,
      Uint8List? document,

      /// The names, without prefix, of the keys that read as missing.
      Set<String> missing,
    })
  >
  readShadowSource(SecretStore secrets, FileStore files, String prefix) async {
    final identity = await secrets.read('$prefix$_identityKey');
    final familyKey = await secrets.read('$prefix$_familyKeyKey');
    final syncIdentity = await secrets.read('$prefix$_syncV2Key');
    final localKey = await secrets.read('$prefix$_localKeyKey');
    return (
      identity: identity,
      familyKey: familyKey,
      syncIdentity: syncIdentity,
      localKey: localKey,
      document: await files.read('$prefix$_docFile'),
      missing: {
        if (identity == null) _identityKey,
        if (familyKey == null) _familyKeyKey,
        if (syncIdentity == null) _syncV2Key,
        if (localKey == null) _localKeyKey,
      },
    );
  }

  static Future<String> authenticateShadowDocument(
    Uint8List document,
    String localKey,
  ) async => (await runTask(_readDocTask(document, localKey))).listId;

  /// What the key store holds in this namespace, consulted only when a read
  /// finds nothing. Null if it cannot be listed.
  Future<Set<String>?> _listedKeys() async {
    try {
      return await listedSecrets((_secrets as GenerationSecretStore).root) ??
          const {};
    } on FamilyStoreUnavailable {
      return null;
    }
  }

  /// [key] again after it read as missing, or null if it really is.
  Future<String?> _readListed(String key, Set<String>? keys) async {
    if (keys == null) throw const FamilyStoreUnavailable();
    final prefix = await (_secrets as GenerationSecretStore).prefix();
    if (!keys.contains('$prefix$key')) return null;
    return await _secrets.read(key) ?? (throw const FamilyStoreUnavailable());
  }

  /// The saved identity, or null if there is no family. A document left
  /// without an identity that the key store still lists, or a selector it has
  /// failed to read, is a family that cannot be read now.
  Future<String?> _readIdentity() async {
    final raw = await _secrets.read(_identityKey);
    final scoped = _secrets as GenerationSecretStore;
    if (raw != null || scoped.recoveryStaging) return raw;
    final hasDoc = await _files.read(_docFile) != null;
    final selects = !scoped.fixedNamespace && scoped.syncId == null;
    if (!hasDoc && !selects) return null;
    final keys = await _listedKeys();
    if (selects && keys != null) {
      final directory = await GenerationDirectory.read(scoped.root);
      final legacyPrefix = await legacyFamilyPrefix(scoped.root);
      if (installedGenerationUnknown(keys, directory, legacyPrefix) ||
          // It answers now, but this load looked in another namespace.
          (directory?.prefixFor(directory.active) ?? legacyPrefix) !=
              await scoped.prefix()) {
        throw const FamilyStoreUnavailable();
      }
    }
    return hasDoc ? _readListed(_identityKey, keys) : null;
  }

  /// Lee lo guardado, o `null` si es el primer arranque.
  ///
  /// Lanza [FamilyStoreException] si hay datos pero no se pueden leer.
  Future<StoredFamily?> load() => _inGeneration(() async {
    final activation = await _activation();
    if (_loadedActivation != activation) _slotsCache = null;
    _loadedActivation = activation;
    if (!await isTransferred()) await finishSelfPersonChange();
    return _readStoredFamily();
  });

  Future<StoredFamily?> _readStoredFamily() async {
    final rawIdentity = await _readIdentity();
    if (rawIdentity == null) {
      return null;
    }
    final FamilyIdentity identity;
    try {
      final json = jsonDecode(rawIdentity) as Map;
      identity = FamilyIdentity.fromJson(Map<String, Object?>.from(json));
    } catch (_) {
      throw const FamilyStoreException('identidad dañada');
    }
    final rawKey =
        await _secrets.read(_familyKeyKey) ??
        await _readListed(_familyKeyKey, await _listedKeys());
    if (rawKey == null) {
      throw const FamilyStoreException('falta la clave de la familia');
    }
    final FamilyKey key;
    try {
      key = FamilyKey.fromBase64Url(rawKey);
    } catch (_) {
      throw const FamilyStoreException('clave de la familia dañada');
    }
    final bytes = await _files.read(_docFile);
    if (bytes == null) {
      if (await _generationManaged()) {
        throw const FamilyStoreException('falta el documento de la generación');
      }
      final files = _files as GenerationFileStore;
      final root = files.root;
      if (root is ListableFileStore &&
          (await root.listNames()).contains(
            '${await files.secrets.prefix()}$_docFile',
          )) {
        throw const FamilyStoreException('no se pudo leer el documento');
      }
    }
    var doc = FamilyDoc.empty(identity.listId);
    if (bytes != null) {
      final localKey =
          await _secrets.read(_localKeyKey) ??
          await _readListed(_localKeyKey, await _listedKeys());
      if (localKey == null) {
        throw const FamilyStoreException('falta la clave local');
      }
      final read = await _runDocumentTask(_readDocTask(bytes, localKey));
      if (read.listId != identity.listId) {
        throw const FamilyStoreException('documento de otra lista');
      }
      doc = read;
    }
    return StoredFamily(identity: identity, key: key, doc: doc);
  }

  /// Guarda el documento (cifrado y atómico) por orden de llamada.
  Future<void> saveDoc(FamilyDoc doc) =>
      GenerationStorageQueue.on(_secrets, _docFile).run(
        // Take the turn before resolving the prefix, in the caller's zone.
        () => _inGeneration(() => _saveDoc(doc)),
      );

  Future<void> _saveDoc(FamilyDoc doc) async {
    await assertWritable();
    final selector = _secrets as GenerationSecretStore;
    if (selector.syncId == null && !selector.fixedNamespace) {
      final activation = await _activation();
      if (_loadedActivation != null && _loadedActivation != activation) {
        throw StateError('active generation changed; reload the family');
      }
      _loadedActivation ??= activation;
    }
    final rawIdentity = await _secrets.read(_identityKey);
    if (await _generationManaged() &&
        rawIdentity != null &&
        (jsonDecode(rawIdentity) as Map)['listId'] != doc.listId) {
      throw const FamilyStoreException('documento de otra generación');
    }
    await assertWritable();
    final keyBytes = decodeBase64Url(await _localKey());
    final bytes = await _runDocumentTask(_encodeDocTask(doc, keyBytes));
    await _markSyncWrite();
    await _files.writeAtomic(_docFile, bytes);
  }

  Future<void> _markSyncWrite() =>
      _secrets.write(_syncRevisionKey, 'pending:${HlcClock.newNode()}');

  /// This marker is written before the common or an auxiliary scope changes.
  /// A cut between the two writes leaves a conservative pending revision.
  Future<String?> readSyncRevision() =>
      _inGeneration(() => _secrets.read(_syncRevisionKey));

  Future<bool> confirmSyncRevision(
    String? expected, {
    FamilyDoc? confirmedDoc,
  }) => GenerationStorageQueue.on(_secrets, _docFile).run(
    () => _inGeneration(() async {
      final current = await _secrets.read(_syncRevisionKey);
      if (current != expected) return false;
      if (current != confirmedSyncRevision) {
        // A common-only edit can use its own queue during an RG 4 round.
        // Compare the file under the same queue as its pending revision.
        if (confirmedDoc != null &&
            (await load())?.doc.sameContents(confirmedDoc) != true) {
          return false;
        }
        await _secrets.write(_syncRevisionKey, confirmedSyncRevision);
      }
      return true;
    }),
  );

  /// Web persists undo intents before acknowledging the action. Native keeps
  /// its existing in-memory undo lifecycle.
  bool get durableGiftDeletes => false;

  /// Restricted adapters own their storage and never run mobile recovery.
  bool get supportsRecovery => true;
  bool get rebuildClockFromStoredStamp => false;
  Future<void> saveGiftDeleteIntent(
    FamilyDoc before,
    FamilyDoc after,
    String id,
    Duration window,
  ) => throw UnsupportedError('durableGiftDeletes');
  Future<bool> undoGiftDeleteIntent(String id) =>
      throw UnsupportedError('durableGiftDeletes');

  /// A restricted adapter may retain an action apart from the visible candidate.
  /// Native saves always display precisely the document requested.
  FamilyDoc savedDoc(FamilyDoc requested) => requested;

  /// Cascades must include gifts hidden by an undoable deletion.
  Future<FamilyDoc> cascadeDoc(FamilyDoc displayed) async => displayed;

  /// Saves a cascade relative to its live input, including indirect writes.
  Future<void> saveCascadeDoc(FamilyDoc before, FamilyDoc after) =>
      saveDoc(after);

  /// Includes the web queue's HLCs even for actions excluded from its candidate.
  Hlc? latestStoredStamp(FamilyDoc doc) {
    final stamp = doc.maxStamp;
    return _recoveryHlc != null && (stamp == null || _recoveryHlc! > stamp)
        ? _recoveryHlc
        : stamp;
  }

  /// Rejected by the web adapter before mobile-only operations expose data.
  void requireMobileOperation(String operation) {}

  Future<void> _writeEncrypted(
    String file,
    List<int> aad,
    List<int> plain,
  ) async {
    await assertWritable();
    if (file == _registryFile || file == _commonKeysFile) {
      Object? material(Object? raw) {
        if (raw is! Map || file != _commonKeysFile) return raw;
        return Map<String, Object?>.from(raw)
          ..remove('r')
          ..remove('b');
      }

      if (canonicalJsonOf(material(await _readEncrypted(file, aad))) !=
          canonicalJsonOf(material(jsonDecode(utf8.decode(plain))))) {
        await (_secrets as GenerationSecretStore).markRecoveryDirty();
      }
    }
    final localKey = await _localKey();
    await _files.writeAtomic(
      file,
      await _encrypt(plain, decodeBase64Url(localKey), aad),
    );
  }

  /// Lo guardado en [file] ya descifrado (JSON), o null si no existe.
  Future<Object?> _readEncrypted(
    String file,
    List<int> aad, {
    bool allowDifferentAad = false,
  }) async {
    final bytes = await _files.read(file);
    if (bytes == null) return null;
    final localKey =
        await _secrets.read(_localKeyKey) ??
        await _readListed(_localKeyKey, await _listedKeys());
    if (localKey == null) {
      throw const FamilyStoreException('falta la clave local');
    }
    return _decrypt(bytes, localKey, aad, allowDifferentAad: allowDifferentAad);
  }

  // ------------------------------------------- sorpresas y registro (ADR 0004)

  static List<int> _scopeAad(String kind, String personId) =>
      utf8.encode('regalos-$kind:v1:$personId');

  static String _scopeFile(String kind, String personId) {
    if (!kSyncIdPattern.hasMatch(personId)) {
      throw const FamilyStoreException('persona no válida');
    }
    return 'family.$kind.$personId';
  }

  Future<Set<String>> _scopePeople() async {
    final raw = await _secrets.read(_scopePeopleKey);
    if (raw == null) return <String>{};
    try {
      // Older writes could register an invalid ID before rejecting its path.
      return (jsonDecode(raw) as List)
          .cast<String>()
          .where(kSyncIdPattern.hasMatch)
          .toSet();
    } catch (_) {
      throw const FamilyStoreException('índice de ámbitos dañado');
    }
  }

  Future<void> _rememberScopePerson(String personId) async {
    final people = await _scopePeople();
    if (people.add(personId)) {
      await _secrets.write(
        _scopePeopleKey,
        jsonEncode(people.toList()..sort()),
      );
    }
  }

  Future<FamilyDoc?> _readScopeFile(String kind, String personId) async {
    final bytes = await _files.read(_scopeFile(kind, personId));
    if (bytes == null) return null;
    final localKey = await _secrets.read(_localKeyKey);
    if (localKey == null) {
      throw const FamilyStoreException('falta la clave local');
    }
    return _runDocumentTask(
      _readDocTask(bytes, localKey, aad: _scopeAad(kind, personId)),
    );
  }

  Future<void> _writeScopeFile(
    String kind,
    String personId,
    FamilyDoc doc,
  ) async {
    final file = _scopeFile(kind, personId);
    await assertWritable();
    await _rememberScopePerson(personId);
    final key = decodeBase64Url(await _localKey());
    final bytes = await _runDocumentTask(
      _encodeDocTask(doc, key, aad: _scopeAad(kind, personId)),
    );
    await GenerationStorageQueue.on(_secrets, _docFile).run(() async {
      await _markSyncWrite();
      await _files.writeAtomic(file, bytes);
    });
  }

  /// Guarda la copia local, cifrada, del ámbito de sorpresas de [personId]
  /// (la instantánea acumulativa de este móvil).
  Future<void> saveScope(String personId, FamilyDoc scope) =>
      _inGeneration(() => _writeScopeFile('scope', personId, scope));

  /// La copia local del ámbito de sorpresas de [personId], o null.
  Future<FamilyDoc?> readScope(String personId) =>
      _inGeneration(() async => _readScopeFile('scope', personId));

  /// The original stores stay distinct because overflow proves a transfer.
  Future<Map<String, ({FamilyDoc? scope, FamilyDoc? overflow})>>
  readLegacyMigrationScopes() => _inGeneration(
    () async => {
      for (final person in await _scopePeople())
        person: (
          scope: await _readScopeFile('scope', person),
          overflow: await _readScopeFile('overflow', person),
        ),
    },
  );

  /// Complete local scopes for recovery union, including locally queued bytes.
  Future<Map<String, FamilyDoc>> readRecoveryScopes() =>
      _inGeneration(() async {
        final result = <String, FamilyDoc>{};
        for (final person in await _scopePeople()) {
          var scope = await readScope(person);
          final overflow = await _readScopeFile('overflow', person);
          if (overflow != null) scope = scope?.merge(overflow) ?? overflow;
          if (scope != null) result[person] = scope;
        }
        return result;
      });

  /// Guarda en este móvil, cifrados, los regalos que la protección quitó del
  /// documento común y no cupieron en el bloque secreto
  /// (`ProtectionTransition.overflow`): se suman a los que ya hubiera, para
  /// que su contenido no se pierda (revisión de seguridad, N2 y N4).
  Future<void> saveOverflow(String personId, List<SyncRecord> records) =>
      _inGeneration(() async {
        if (records.isEmpty) return;
        final previous =
            await _readScopeFile('overflow', personId) ??
            FamilyDoc.empty(await _listId());
        final merged = previous.merge(
          FamilyDoc(
            listId: previous.listId,
            collections: {
              Collections.gifts: {for (final r in records) r.id: r},
            },
          ),
        );
        await _writeScopeFile('overflow', personId, merged);
      });

  /// Los regalos guardados con [saveOverflow] para [personId].
  Future<List<SyncRecord>> readOverflow(String personId) =>
      _inGeneration(() async {
        final doc = await _readScopeFile('overflow', personId);
        final gifts = doc?.collections[Collections.gifts] ?? const {};
        return [for (final id in gifts.keys.toList()..sort()) gifts[id]!];
      });

  /// Reads the entire local overflow from one family generation.
  Future<Map<String, List<SyncRecord>>> readPendingOverflow() => _inGeneration(
    () async => {
      for (final person in (await _scopePeople()).toList()..sort())
        person: await readOverflow(person),
    },
  );

  /// Replaces the local pending set after a successful retry, without leaving
  /// tombstones that would prevent another capacity retry of the same id.
  Future<void> replaceOverflow(String personId, List<SyncRecord> records) =>
      _inGeneration(() async {
        await _writeScopeFile(
          'overflow',
          personId,
          FamilyDoc(
            listId: await _listId(),
            collections: {
              Collections.gifts: {for (final r in records) r.id: r},
            },
          ),
        );
      });

  /// Called under the family v2 lock, after verifying the exact original
  /// against a confirmed RG 4 common. An intervening change stays queued.
  Future<void> clearConfirmedMigrationOverflow(
    String person,
    FamilyDoc original,
  ) => _inGeneration(() async {
    final current = await _readScopeFile('overflow', person);
    if (current != null &&
        await _runDocumentTask(
          taskWith((
            current,
            original,
          ), (docs) => docs.$1.sameContents(docs.$2)),
        )) {
      await assertWritable();
      await _files.delete(_scopeFile('overflow', person));
    }
  });

  /// One encrypted write-ahead record. Callers hold the family v2 lock and
  /// controller queue until recovery has finished; no intermediate common is
  /// eligible for sync. This is local storage, not a wire format.
  Future<void> saveProtectionOperation(Map<String, Object?> operation) =>
      _inGeneration(
        () async => _writeEncrypted(
          'family.protection',
          utf8.encode('regalos-protection:v1'),
          utf8.encode(jsonEncode(operation)),
        ),
      );

  Future<bool> recoverProtectionOperation() async {
    // The external durable gift queue (web adapter) owns its encrypted
    // candidate and journal. It never uses this mobile filesystem.
    if (!supportsSecretScopes) return false;
    return _inGeneration(_recoverProtectionOperation);
  }

  Future<bool> _recoverProtectionOperation() async {
    final raw = await _readEncrypted(
      'family.protection',
      utf8.encode('regalos-protection:v1'),
    );
    if (raw == null) return false;
    // Validate everything that identifies the list before the first write.
    final installed = await _readStoredFamily();
    final op = Map<String, Object?>.from(raw as Map);
    final listId = installed?.identity.listId;
    const wrongList = FamilyStoreException(
      'operación de protección de otra lista',
    );
    if (listId == null || op['list'] != listId) {
      throw wrongList;
    }
    FamilyDoc operationDoc(Object? json) {
      final doc = FamilyDoc.fromJson(Map<String, Object?>.from(json as Map));
      if (doc.listId != listId) throw wrongList;
      return doc;
    }

    final common = operationDoc(op['common']);
    final person = op['person'] as String;
    final mainScope = operationDoc(op['scope']);
    List<SyncRecord> operationOverflow(Object? json) =>
        operationDoc(json).collections[Collections.gifts]!.values.toList();
    final mainOverflow = operationOverflow(op['overflow']);
    final additional = Map<String, Map>.from(
      op['additionalScopes'] as Map? ?? const {},
    );
    final scopes = {
      for (final entry in additional.entries)
        entry.key: (
          doc: operationDoc(entry.value['scope']),
          overflow: operationOverflow(entry.value['overflow']),
        ),
    };
    final slots = SlotSet.fromLocalStoreJson(op['slots']);
    if (slots.all.any((slot) => slot.header.listId != listId)) throw wrongList;
    // Outbox before keys; replaying is idempotent even after a partial write.
    if (op['keys'] != null) {
      final state = Map<String, Object?>.from(
        await readSyncV2State() as Map? ?? {},
      );
      final bundles = <String, Object?>{};
      for (final b in [...?state['o'] as List?, ...?op['bundles'] as List?]) {
        bundles[jsonEncode(b)] = b;
      }
      state['o'] = bundles.values.toList();
      await saveSyncV2State(state);
      final added = SurpriseKeyring.fromJson(op['keys']);
      await _deviceKeys.updateKeyring(listId, (current) {
        var merged = current;
        for (final key in added.keys) {
          merged = merged.withKey(
            key,
            registryEpoch: op['epoch'] as int,
            allowed: (op['allowed'] as List).cast<String>(),
          );
        }
        return merged;
      });
    }
    await saveScope(person, mainScope);
    for (final entry in scopes.entries) {
      await saveScope(entry.key, entry.value.doc);
      await replaceOverflow(entry.key, entry.value.overflow);
    }
    await replaceOverflow(person, mainOverflow);
    await saveSlots(slots);
    final state = Map<String, Object?>.from(
      await readSyncV2State() as Map? ?? {},
    );
    state['p'] = {...?state['p'] as List?, person, ...scopes.keys}.toList();
    await saveSyncV2State(state);
    await saveDoc(common);
    await _files.delete('family.protection');
    return true;
  }

  /// The external gift queue already guards and projects its public candidate;
  /// it cannot open mobile surprise storage. Existing adapters advertise that
  /// queue through durableGiftDeletes.
  bool get supportsSecretScopes => !durableGiftDeletes;

  /// Only the web (1.0.6, ADR 0009): the people whose surprises it has open
  /// in this session, or null when it opens none (then nothing changes).
  Set<String>? get openedSecretPeople => null;

  /// Only the web: the opened people whose surprises it can also change
  /// (through the inbox its phone collects).
  Set<String> get writableSecretPeople => const <String>{};

  /// Only the web (final review, M1): people the screen layer also hides,
  /// because the phone that connected the web was of them.
  Set<String> get screenExtraHiddenPeople => const <String>{};

  /// Only the web: gifts with changes waiting for its phone.
  Set<String> get pendingSecretGiftIds => const <String>{};

  /// Borra de este móvil la copia local del ámbito de [personId] y lo que
  /// hubiera guardado con [saveOverflow].
  Future<void> deleteScope(String personId, {void Function()? beforeDelete}) =>
      _inGeneration(() async {
        final scope = _scopeFile('scope', personId);
        final overflow = _scopeFile('overflow', personId);
        if (beforeDelete != null &&
            (await _files.read(scope) != null ||
                await _files.read(overflow) != null)) {
          beforeDelete();
        }
        await _files.delete(scope);
        await _files.delete(overflow);
      });

  /// A saved recipient tombstone retires the entire scope, including records
  /// whose recipient field is absent. Keep revision floors before removing
  /// any sealed copies. Safe to replay after an interrupted write.
  Future<void> purgeDeletedRecipientScopes(FamilyDoc common) async {
    if (!supportsSecretScopes) return;
    final deleted = {
      for (final record
          in common.collections[Collections.recipients]?.values ??
              const <SyncRecord>[])
        if (record.isDeleted && kSyncIdPattern.hasMatch(record.id)) record.id,
    };
    if (deleted.isEmpty) return;
    await _inGeneration(() async {
      if (await _storedListId() != common.listId) return;
      final slots = await readSlots();
      final retained = slots.withoutPeople(deleted);
      if (!identical(retained, slots)) {
        await raiseRecoveryRevisionFloors({
          for (final slot in slots.all)
            if (deleted.contains(slot.header.personId))
              '${slot.header.personId}/${slot.header.writer}':
                  slot.header.revision,
        });
        await saveSlots(retained);
      }
      for (final person in (await _scopePeople()).intersection(deleted)) {
        await deleteScope(person);
      }
    });
  }

  Future<String> _listId() async {
    final listId = await _storedListId();
    if (listId == null) throw const FamilyStoreException('no hay familia');
    return listId;
  }

  Future<String?> _storedListId() async {
    final raw = await _secrets.read(_identityKey);
    if (raw == null) return null;
    try {
      return FamilyIdentity.fromJson(
        Map<String, Object?>.from(jsonDecode(raw) as Map),
      ).listId;
    } catch (_) {
      throw const FamilyStoreException('identidad dañada');
    }
  }

  /// Guarda el registro de móviles (cifrado con la clave local: no es
  /// secreto, pero así nadie lo cambia en el disco).
  Future<void> saveRegistry(DeviceRegistry registry) => _inGeneration(
    () async => _writeEncrypted(
      _registryFile,
      utf8.encode('regalos-registry:v1'),
      utf8.encode(jsonEncode(registry.toLocalStoreJson())),
    ),
  );

  /// El registro de móviles guardado, o null. Las fichas se vuelven a
  /// comprobar al leer. Con [anchor] (el de la vista de este móvil, si ya la
  /// tiene: `RegistryView.anchor`), lo que no quepa se ajusta igual que al
  /// fusionar, desalojando antes lo que no está enlazado con él (segunda
  /// revisión, N8).
  Future<DeviceRegistry?> readRegistry({RegistryAnchor? anchor}) =>
      _inGeneration(() async {
        final json = await _readEncrypted(
          _registryFile,
          utf8.encode('regalos-registry:v1'),
        );
        if (json == null) return null;
        try {
          return await DeviceRegistry.fromLocalStoreJson(json, anchor: anchor);
        } on RegistryException {
          throw const FamilyStoreException('registro de móviles dañado');
        }
      });

  /// Captures the persisted registry for revalidation across an unlocked PUT.
  /// Each atomic write reencrypts it, so a change requires reconciliation.
  Future<Future<bool> Function()> captureRegistryRevision() =>
      _inGeneration(() async {
        final scope = _secrets as GenerationSecretStore;
        final prefix = await scope.prefix();
        final key = await _secrets.read(_localKeyKey);
        final bytes = await _files.read(_registryFile);
        final original = bytes == null ? null : Uint8List.fromList(bytes);
        return () => _inGeneration(() async {
          return await scope.prefix() == prefix &&
              await _secrets.read(_localKeyKey) == key &&
              listEquals(await _files.read(_registryFile), original);
        });
      });

  /// Loads the signed registry and its view anchored to this device and list.
  Future<VerifiedRegistry?> readVerifiedRegistry(FamilyDoc doc) async =>
      (await readLocalRegistry(doc)).snapshot;

  /// Verified membership used to protect people from archive and deletion.
  Future<RegistryView?> readDevicePersonView(FamilyDoc doc) async =>
      (await readVerifiedRegistry(doc))?.view;

  /// Distinguishes a v1 installation from a v2 identity missing its registry.
  Future<LocalRegistryRead> readLocalRegistry(FamilyDoc doc) =>
      supportsSecretScopes
      ? _inGeneration(() => _readLocalRegistry(doc))
      : _readLocalRegistry(doc);

  Future<LocalRegistryRead> _readLocalRegistry(FamilyDoc doc) async {
    final v2 = await readSyncV2();
    if (v2 == null) {
      return (hasV2Identity: false, snapshot: null, viewError: null);
    }
    const unavailable = (hasV2Identity: true, snapshot: null, viewError: null);
    if (v2.listId != doc.listId) return unavailable;
    final keys = await _deviceKeys.read();
    if (keys == null) return unavailable;
    final signing = keys.publicKeys.signing;
    final registry = await readRegistry(
      anchor: RegistryAnchor(deviceId: v2.deviceId, signingKey: signing),
    );
    if (registry == null) {
      return (
        hasV2Identity: true,
        snapshot: null,
        viewError: const RegistryException('este móvil no está en el registro'),
      );
    }
    if (registry.listId != doc.listId) return unavailable;
    final view = await registry.viewFor(
      rules: identityRulesForCommonFormat(await readCommonFormatFloor()),
      me: v2.deviceId,
      mySigningKey: signing,
      livePeople: livePeopleOf(doc),
    );
    return (
      hasV2Identity: true,
      snapshot: (registry: registry, view: view, keys: keys),
      viewError: null,
    );
  }

  /// Guarda los slots de sorpresas (ya verificados) que tiene este móvil.
  Future<void> saveSlots(SlotSet slots) => _inGeneration(() async {
    _slotsCache = null;
    try {
      await assertWritable();
      final localKey = await _localKey();
      await _files.writeAtomic(
        _slotsFile,
        await _runDocumentTask(taskWith((slots, localKey), _encodeSlots)),
      );
    } finally {
      _slotsCache = null;
    }
  });

  /// Los slots guardados con [saveSlots] (vacío si no hay).
  Future<SlotSet> readSlots() => _inGeneration(() async {
    final selector = _secrets as GenerationSecretStore;
    final root = (_files as GenerationFileStore).root;
    final readRevision = root is FileRevisionStore
        ? () async => root.readRevision(
            '${await selector.prefix()}$_slotsFile',
            headerLength: _magic.length + _nonceLength,
          )
        : null;
    final bytes = readRevision == null ? await _files.read(_slotsFile) : null;
    final fileRevision = readRevision == null ? null : await readRevision();
    if (bytes == null && fileRevision == null) {
      _slotsCache = null;
      return SlotSet.empty;
    }
    // El nonce nuevo de cada escritura identifica el fichero incluso si lo
    // sustituyó otra instancia con el mismo tamaño y fecha de modificación.
    final namespace = await selector.prefix();
    final identity = await _secrets.read(_identityKey);
    final localKey = await _secrets.read(_localKeyKey);
    if (localKey == null) {
      _slotsCache = null;
      throw const FamilyStoreException('falta la clave local');
    }
    final keyFingerprint = const DartSha256().hashSync(utf8.encode(localKey));
    // Los almacenes sin metadatos de fichero usan una huella del contenido.
    final Object revision =
        fileRevision ??
        (bytes!.length <= 64 * 1024
            ? const DartSha256().hashSync(bytes)
            : await _runDocumentTask(taskWith(bytes, _slotFingerprint)));
    final cached = _slotsCache;
    if (cached != null &&
        cached.namespace == namespace &&
        cached.identity == identity &&
        cached.keyFingerprint == keyFingerprint &&
        cached.revision == revision) {
      return cached.slots;
    }
    late final Future<SlotSet> slots;
    void invalidate() {
      if (identical(_slotsCache?.slots, slots)) _slotsCache = null;
    }

    Future<SlotSet> load() async {
      final snapshot = await _files.read(_slotsFile);
      // Una escritura entre la consulta y la lectura invalida esta
      // entrada, aunque la lectura sí devuelva un fichero completo.
      if (await readRevision!() != revision) invalidate();
      if (snapshot == null) return SlotSet.empty;
      return _runDocumentTask(taskWith((snapshot, localKey), _decodeSlots));
    }

    slots = bytes == null
        ? load()
        : _runDocumentTask(taskWith((bytes, localKey), _decodeSlots));
    final entry = (
      namespace: namespace,
      identity: identity,
      keyFingerprint: keyFingerprint,
      revision: revision,
      slots: slots,
    );
    _slotsCache = entry;
    try {
      return await entry.slots;
    } on Object {
      invalidate();
      rethrow;
    }
  });

  static Hash _slotFingerprint(Uint8List bytes) =>
      const DartSha256().hashSync(bytes);

  static Future<Uint8List> _encodeSlots((SlotSet, String) input) => _encrypt(
    JsonUtf8Encoder().convert(input.$1.toJson()),
    decodeBase64Url(input.$2),
    _slotsAad,
  );

  static Future<SlotSet> _decodeSlots((Uint8List, String) input) async {
    final json = await _decrypt(
      input.$1,
      input.$2,
      _slotsAad,
      decodeUtf8Json: true,
    );
    if (json == null) return SlotSet.empty;
    try {
      return SlotSet.fromLocalStoreJson(json);
    } catch (_) {
      throw const FamilyStoreException('slots de sorpresas dañados');
    }
  }

  /// Guarda lo que recuerda el ciclo de la clave común (ADR 0005, B3):
  /// llavero común, intención de reparto y revisión, en una sola escritura
  /// atómica cifrada con la clave local. JSON opaco para el almacén.
  Future<void> saveCommonKeys(Map<String, Object?> json) => _inGeneration(
    () async => _writeEncrypted(
      _commonKeysFile,
      utf8.encode('regalos-commonkeys:v1'),
      utf8.encode(jsonEncode(json)),
    ),
  );

  /// Lo guardado con [saveCommonKeys], o null.
  Future<Object?> readCommonKeys() => _inGeneration(
    () async =>
        _readEncrypted(_commonKeysFile, utf8.encode('regalos-commonkeys:v1')),
  );

  /// Durable recovery floors, consumed by the 5.4 publisher before allocating
  /// a new revision. Unlike slot caches they survive removal of a slot.
  Future<({Map<String, int> slots, Hlc? hlc})> readRecoveryRevisionFloors() =>
      _inGeneration(() async {
        final raw = await _readEncrypted(
          'family.recoveryFloors',
          utf8.encode('gift-huddle-recovery-floors-v1'),
        );
        if (raw == null) return (slots: <String, int>{}, hlc: null);
        final j = raw as Map;
        if (j['v'] != 1) throw const FormatException('invalid recovery floors');
        final slots = <String, int>{};
        for (final e in (j['slots'] as Map).entries) {
          final id = e.key as String;
          final n = e.value;
          if (id.split('/').length != 2 ||
              !id.split('/').every(kSyncIdPattern.hasMatch) ||
              n is! int ||
              n < 0 ||
              n > 0x1fffffffffffff) {
            throw const FormatException('invalid recovery floors');
          }
          slots[id] = n;
        }
        _recoveryHlc = j['hlc'] == null ? null : Hlc.parse(j['hlc'] as String);
        return (slots: slots, hlc: _recoveryHlc);
      });

  Future<void> raiseRecoveryRevisionFloors(
    Map<String, int> slots, {
    Hlc? hlc,
  }) => _inGeneration(
    () => GenerationStorageQueue.on(_secrets, 'recoveryFloors').run(() async {
      final old = await readRecoveryRevisionFloors();
      final merged = {...old.slots};
      for (final e in slots.entries) {
        if (e.key.split('/').length != 2 ||
            !e.key.split('/').every(kSyncIdPattern.hasMatch) ||
            e.value < 0 ||
            e.value > 0x1fffffffffffff) {
          throw const FormatException('invalid recovery floor');
        }
        merged[e.key] = max(merged[e.key] ?? 0, e.value);
      }
      final stamp = old.hlc == null
          ? hlc
          : hlc == null || old.hlc! > hlc
          ? old.hlc
          : hlc;
      await _writeEncrypted(
        'family.recoveryFloors',
        utf8.encode('gift-huddle-recovery-floors-v1'),
        utf8.encode(
          jsonEncode({'v': 1, 'slots': merged, 'hlc': stamp?.pack()}),
        ),
      );
    }),
  );

  Future<bool> remoteSyncEnabled() => _inGeneration(
    () async => await _secrets.read('family.remoteSyncEnabled') == 'true',
  );

  /// El móvil nuevo que se está aprobando ahora (1.0.6): se apunta antes de
  /// guardar su ficha y se quita cuando la aprobación entra o el invitado ya
  /// está revocado. Si queda tras un cierre, la siguiente vuelta lo revoca.
  Future<void> savePairingPendingGuest(String? deviceId) => _inGeneration(
    () => deviceId == null
        ? _secrets.delete(_pairingPendingGuestKey)
        : _secrets.write(_pairingPendingGuestKey, deviceId),
  );

  /// Ver [savePairingPendingGuest].
  Future<String?> readPairingPendingGuest() =>
      _inGeneration(() => _secrets.read(_pairingPendingGuestKey));

  /// Si se ha configurado la recuperación (código o copia) en esta
  /// generación: entonces su ficha ya ha salido del móvil.
  Future<bool> recoveryConfigured() => _inGeneration(
    () async => await _secrets.read('family.recoveryConfigured') == 'true',
  );

  /// Capture before load(), which can finish a person-change journal.
  Future<({bool person, bool protection, bool resources})> recoveryBlockers() =>
      _inGeneration(() async {
        final pendingRetained = await _pendingRetained();
        var resources =
            (await readOrphans()).isNotEmpty || pendingRetained.isNotEmpty;
        if (pendingRetained.isEmpty) {
          final retained = await readRetainedCommons();
          resources |=
              retained is List &&
              retained.any((r) => r is Map && r['b'] == true);
        }
        return (
          person:
              await _secrets.read(_selfPersonChangeKey) != null ||
              await _secrets.read('family.recoveryPersonInvalidation') ==
                  'true',
          protection: await _files.read('family.protection') != null,
          resources: resources,
        );
      });

  Future<void> configureRecovery() =>
      _inGeneration(() => _secrets.write('family.recoveryConfigured', 'true'));
  Future<String?> recoveryDirty() =>
      _inGeneration(() => _secrets.read('family.recoveryDirty'));
  Future<void> clearRecoveryDirty(String? expected) => _inGeneration(() async {
    if (await _secrets.read('family.recoveryDirty') == expected) {
      await _secrets.delete('family.recoveryDirty');
    }
  });
  Future<void> finishRecoveryPersonInvalidation() =>
      _inGeneration(() => _secrets.delete('family.recoveryPersonInvalidation'));
  Future<void> setRecoveryActivationPending(bool value) => _inGeneration(
    () => value
        ? _secrets.write('family.recoveryActivation', 'true')
        : _secrets.delete('family.recoveryActivation'),
  );
  Future<bool> recoveryActivationPending() => _inGeneration(
    () async => await _secrets.read('family.recoveryActivation') == 'true',
  );

  Future<void> prepareRecoveryCode(String entropy, {required bool rotate}) =>
      _inGeneration(
        () => _secrets.write(
          'family.recoverySetup',
          jsonEncode({'entropy': entropy, 'rotate': rotate}),
        ),
      );
  Future<Map<String, Object?>?> readRecoverySetup() => _inGeneration(() async {
    final raw = await _secrets.read('family.recoverySetup');
    return raw == null
        ? null
        : Map<String, Object?>.from(jsonDecode(raw) as Map);
  });
  Future<void> clearRecoverySetup() =>
      _inGeneration(() => _secrets.delete('family.recoverySetup'));
  Future<Object?> readLegacyRecoverySlotCache() => _inGeneration(
    () => _readEncrypted(
      _legacyRecoverySlotCache,
      utf8.encode('recovery-slot-cache-v1'),
    ),
  );

  Future<void> clearLegacyRecoverySlotCache() =>
      _inGeneration(() => _files.delete(_legacyRecoverySlotCache));

  static String _recoverySlotFile(String ref) {
    final hash = const DartSha256().hashSync(utf8.encode(ref));
    return 'family.recoverySlot.${encodeBase64Url(hash.bytes)}';
  }

  Future<Set<String>> _recoverySlotFiles() async {
    final raw = await _readEncrypted(
      _recoverySlotManifest,
      utf8.encode('recovery-slot-manifest-v1'),
    );
    return raw == null ? {} : (raw as List).cast<String>().toSet();
  }

  Future<bool> hasRecoverySlotProgress() => _inGeneration(
    () async =>
        (await _recoverySlotFiles()).isNotEmpty ||
        await _files.read(_legacyRecoverySlotCache) != null,
  );

  Future<Uint8List?> readRecoverySlotBlock(String ref, int version) =>
      _inGeneration(() async {
        final file = _recoverySlotFile(ref);
        try {
          final raw = await _readEncrypted(
            file,
            utf8.encode('recovery-slot-v1:$ref'),
          );
          if (raw == null) return null;
          if (raw is Map && raw['version'] == version) {
            final bytes = raw['bytes'];
            if (bytes is String) return decodeBase64Url(bytes);
          }
        } on FamilyStoreException {
          // A damaged cache entry can be downloaded again.
        } on FormatException {
          // The encoded cache bytes are invalid.
        }
        await _files.delete(file);
        return null;
      });

  Future<void> saveRecoverySlotBlock(
    String ref,
    int version,
    Uint8List bytes,
  ) => GenerationStorageQueue.on(_secrets, 'recoverySlotCache').run(
    () => _inGeneration(() async {
      final file = _recoverySlotFile(ref);
      final files = await _recoverySlotFiles();
      if (files.add(file)) {
        // Record the filename first so cleanup can always locate it. A
        // block counts as downloaded only when its atomic file exists.
        await _writeEncrypted(
          _recoverySlotManifest,
          utf8.encode('recovery-slot-manifest-v1'),
          utf8.encode(jsonEncode(files.toList())),
        );
      }
      await _writeEncrypted(
        file,
        utf8.encode('recovery-slot-v1:$ref'),
        utf8.encode(
          jsonEncode({'version': version, 'bytes': encodeBase64Url(bytes)}),
        ),
      );
    }),
  );

  Future<Object?> readRecoveryBootstrap(String syncId) =>
      _inGeneration(() async {
        final raw = await _readEncrypted(
          _recoveryBootstrapFile,
          utf8.encode('recovery-bootstrap-v1'),
        );
        if (raw is! Map) return raw;
        final owner = raw['syncId'];
        if (owner == null && await recoveryActivationPending()) return raw;
        return owner == syncId ? raw : null;
      });

  Future<void> saveRecoveryBootstrap(
    String syncId,
    Map<String, Object?> upload,
  ) => _inGeneration(
    () => _writeEncrypted(
      _recoveryBootstrapFile,
      utf8.encode('recovery-bootstrap-v1'),
      utf8.encode(jsonEncode({...upload, 'syncId': syncId})),
    ),
  );

  Future<void> clearRecoveryBootstrap() =>
      _inGeneration(() => _files.delete(_recoveryBootstrapFile));

  Future<void> enableRemoteSync() => _inGeneration(() async {
    await assertWritable();
    await _secrets.write('family.remoteSyncEnabled', 'true');
  });

  Future<Map<String, String>?> pendingInviteAcknowledgement() =>
      _inGeneration(() async {
        final raw = await _secrets.read('family.pendingInviteAcknowledgement');
        return raw == null
            ? null
            : Map<String, String>.from(jsonDecode(raw) as Map);
      });

  Future<void> savePendingInviteAcknowledgement(Map<String, String>? value) =>
      _inGeneration(() async {
        if (value == null) {
          await _secrets.delete('family.pendingInviteAcknowledgement');
        } else {
          await _secrets.write(
            'family.pendingInviteAcknowledgement',
            jsonEncode(value),
          );
        }
      });

  Future<void> disableRemoteSync() => _inGeneration(() async {
    await assertWritable();
    await _secrets.delete('family.remoteSyncEnabled');
  });

  /// Source version of an automatic DELETE that may still need confirmation.
  Future<int?> pendingAutomaticRetirementVersion(String syncId) =>
      _inGeneration(() async {
        final value = await _secrets.read(_pendingAutomaticRetirementKey);
        final prefix = '$syncId:';
        return value != null && value.startsWith(prefix)
            ? int.tryParse(value.substring(prefix.length))
            : null;
      });

  Future<void> savePendingAutomaticRetirement({
    required String syncId,
    int? version,
  }) => _inGeneration(() async {
    if (version == null) {
      final pending = await _secrets.read(_pendingAutomaticRetirementKey);
      if (pending != null &&
          pending.startsWith('$syncId:') &&
          pending != '$syncId:$_confirmedDepartureMark') {
        await _secrets.delete(_pendingAutomaticRetirementKey);
      }
    } else {
      await _secrets.write(_pendingAutomaticRetirementKey, '$syncId:$version');
    }
  });

  /// Whether this phone requested departure without a confirmed answer.
  Future<bool> departurePending(String syncId) => _inGeneration(
    () async =>
        await _secrets.read(_pendingAutomaticRetirementKey) ==
        '$syncId:$_departureMark',
  );

  /// Written before the request. It shares the key of the automatic
  /// retirement: the two never wait at the same time, and both are cleared
  /// with [savePendingAutomaticRetirement].
  Future<void> markDeparturePending(String syncId) => _inGeneration(
    () => _secrets.write(
      _pendingAutomaticRetirementKey,
      '$syncId:$_departureMark',
    ),
  );

  /// Whether the service confirmed this phone's own departure.
  Future<bool> departureConfirmed(String syncId) => _inGeneration(
    () async =>
        await _secrets.read(_pendingAutomaticRetirementKey) ==
        '$syncId:$_confirmedDepartureMark',
  );

  Future<void> confirmDeparture(String syncId) => _inGeneration(() async {
    if ((await readSyncV2())?.syncId != syncId) return;
    await _secrets.write(
      _pendingAutomaticRetirementKey,
      '$syncId:$_confirmedDepartureMark',
    );
  });

  /// The editable contents checked before a removal request reached the wire.
  Future<String?> removalCoverage(String syncId) async {
    final saved = await _readRemovalIntent(syncId);
    return saved == '' ? null : saved;
  }

  Future<String?> _readRemovalIntent(String syncId) => _inGeneration(() async {
    final saved =
        await _secrets.read(_removalCoverageKey) ??
        await _readListed(_removalCoverageKey, await _listedKeys());
    final prefix = '$syncId:';
    return saved != null && saved.startsWith(prefix)
        ? saved.substring(prefix.length)
        : null;
  });

  /// Keep an interrupted removal in its original generation even if the
  /// server confirms a revocation before we can verify its contents.
  Future<void> preserveGenerationForRemoval(String syncId) => _inGeneration(
    () async {
      if (await _readRemovalIntent(syncId) == null) {
        if ((await readSyncV2())?.syncId != syncId) {
          throw const FamilyStoreException('the group changed during removal');
        }
        await _secrets.write(_removalCoverageKey, '$syncId:');
      }
    },
  );

  Future<bool> hasRemovalIntent(String syncId) async =>
      await _readRemovalIntent(syncId) != null;

  Future<String> removalContentDigest() => _inGeneration(() async {
    final family = await load();
    if (family == null) throw const FamilyStoreException('no family to remove');
    final scopes = await readLegacyMigrationScopes();
    final contents = [
      family.identity.toJson(),
      family.doc.toJson(),
      for (final person in scopes.keys.toList()..sort())
        [
          person,
          scopes[person]!.scope?.toJson(),
          scopes[person]!.overflow?.toJson(),
        ],
    ];
    return encodeBase64Url(
      const DartSha256().hashSync(utf8.encode(jsonEncode(contents))).bytes,
    );
  });

  /// Both overflow and an incomplete legacy slot can leave gifts on this phone.
  Future<bool> hasUnpublishedProtectedGifts() async {
    final sync = await readSyncV2State();
    return (sync is Map && sync['unpublishedProtected'] == true) ||
        (await readPendingOverflow()).values.any(
          (records) => records.isNotEmpty,
        );
  }

  Future<void> saveRemovalCoverage(String syncId) => _inGeneration(() async {
    if ((await readSyncV2())?.syncId != syncId) {
      throw const FamilyStoreException('the group changed during removal');
    }
    await _secrets.write(
      _removalCoverageKey,
      '$syncId:${await removalContentDigest()}',
    );
  });

  /// Whether this generation has a durable revocation from the service.
  Future<bool> syncRevocationConfirmed() async {
    final sync = await readSyncV2State();
    final health = sync is Map ? sync['health'] : null;
    return health is Map &&
        health['revoked'] == true &&
        health['revocationConfirmed'] == true;
  }

  Future<bool> recoveryRemovalPending() => _inGeneration(
    () async => await _secrets.read('family.recoveryRemovalPending') == 'true',
  );

  Future<void> setRecoveryRemovalPending(bool pending) =>
      _inGeneration(() async {
        await assertWritable();
        if (pending) {
          await _secrets.write('family.recoveryRemovalPending', 'true');
        } else {
          await _secrets.delete('family.recoveryRemovalPending');
        }
      });

  Future<bool> isTransferred() => _inGeneration(() async {
    return await _secrets.read('family.transferred') == 'true';
  });

  Future<void> markTransferred() => _inGeneration(() async {
    final scoped = _secrets as GenerationSecretStore;
    final identity = await readSyncV2();
    if (identity == null) {
      throw StateError('transferred requires a v2 identity');
    }
    await scoped.root.write(
      '${await scoped.prefix()}family.transferred',
      'true',
    );
  });

  /// Call when queued work executes, while holding the family lock.
  Future<void> assertWritable() async {
    await (_secrets as GenerationSecretStore).assertWritable();
  }

  /// Guarda los comunes remotos retenidos sin fusionar (JSON opaco) y borra
  /// los bytes que se escribieron para un retenido que no ha entrado en el
  /// índice (ver [saveRetainedBytes]).
  Future<void> saveRetainedCommons(List<Object?> json) =>
      _inGeneration(() async {
        await _writeEncrypted(
          _retainedCommonsFile,
          utf8.encode('regalos-retainedcommons:v1'),
          utf8.encode(jsonEncode(json)),
        );
        await _dropOrphanBytes(_hashesOf(json));
      });

  /// Lo guardado con [saveRetainedCommons], o null. Antes borra los bytes
  /// huérfanos de un cierre entre escribirlos y apuntarlos en el índice.
  Future<Object?> readRetainedCommons() => _inGeneration(() async {
    final raw = await _readEncrypted(
      _retainedCommonsFile,
      utf8.encode('regalos-retainedcommons:v1'),
    );
    await _dropOrphanBytes(_hashesOf(raw));
    return raw;
  });

  static Set<String> _hashesOf(Object? index) => {
    if (index is List)
      for (final e in index)
        if (e is Map && e['h'] is String && e['b'] == true) e['h'] as String,
  };

  /// Los hashes cuyos bytes se están escribiendo (diario en el almacén
  /// seguro): el almacén de ficheros no se puede listar, así que un fichero
  /// de retenido solo se escribe después de apuntarlo aquí.
  Future<Set<String>> _pendingRetained() async {
    final raw = await _secrets.read(_retainedPendingKey);
    if (raw == null) return {};
    try {
      final list = jsonDecode(raw);
      if (await _generationManaged() &&
          (list is! List ||
              list.any(
                (h) => h is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(h),
              ))) {
        throw const FormatException('diario de retenidos dañado');
      }
      return {
        if (list is List)
          for (final h in list)
            if (h is String) h,
      };
    } on FormatException {
      if (await _generationManaged()) {
        throw const FamilyStoreException('diario de retenidos dañado');
      }
      return {};
    }
  }

  Future<void> _dropOrphanBytes(Set<String> indexed) async {
    final pending = await _pendingRetained();
    if (pending.isEmpty) return;
    for (final hash in pending.difference(indexed)) {
      await _files.delete(_retainedBytesFile(hash));
    }
    await _secrets.delete(_retainedPendingKey);
  }

  /// Si ya se guardó alguna vez la clave común (marca en el almacén seguro):
  /// sin ella, que falte `family.commonkeys` no es un primer arranque.
  Future<bool> commonKeysMarked() => _inGeneration(
    () async => await _secrets.read(_commonKeysMarkerKey) != null,
  );

  /// Pone la marca de [commonKeysMarked].
  Future<void> markCommonKeys() =>
      _inGeneration(() async => _secrets.write(_commonKeysMarkerKey, '1'));

  /// Borra el estado de la clave común y su marca (B7: un invitado que entra
  /// sin el corte no hereda un llavero de un intento anterior).
  Future<void> clearCommonKeys() => _inGeneration(() async {
    if (await _generationManaged() &&
        (await commonKeysMarked() ||
            await _files.read(_commonKeysFile) != null)) {
      throw const FamilyStoreException(
        'llavero referenciado por una generación',
      );
    }
    await _files.delete(_commonKeysFile);
    await _secrets.delete(_commonKeysMarkerKey);
  });

  /// Deshace lo que escribió una instalación de emparejamiento que se cortó
  /// antes del documento (B7, B2): el llavero común y su marca, el estado de
  /// la sincronización v2 y el registro. La identidad y el documento no se
  /// tocan (no llegaron a escribirse).
  Future<void> discardPairingInstall() => _inGeneration(() async {
    await clearCommonKeys();
    await _secrets.delete(_syncV2StateKey);
    await _files.delete(_registryFile);
  });

  /// La marca irreversible del formato mínimo del común de esta familia
  /// (ADR 0005, B4), en el almacén seguro y fuera del documento, del estado
  /// de la sincronización y de las copias: 1 si no hay. Una marca que no se
  /// entiende cuenta como la más alta conocida (nunca se rebaja por un
  /// fallo de lectura).
  Future<int> readCommonFormatFloor() => _inGeneration(() async {
    final raw = await _secrets.read(_commonFormatFloorKey);
    if (raw == null) return 1;
    final n = int.tryParse(raw);
    return n == null || n < 2 ? kCommonFormatFloorUnknown : n;
  });

  /// Sube la marca de [readCommonFormatFloor] a [format]; nunca la baja.
  Future<void> raiseCommonFormatFloor(int format) => _inGeneration(() async {
    if (format <= await readCommonFormatFloor()) return;
    await _secrets.write(_commonFormatFloorKey, '$format');
  });

  /// Modo de clave autenticado y persistido para esta generación en RG 4
  /// (ADR 0011), o null si todavía no se conoce o no se reconoce.
  Future<CommonKeyMode?> readCommonKeyMode({
    bool persistFallback = true,
  }) => _inGeneration(() async {
    final raw = await _secrets.read(_commonKeyModeKey);
    if (raw == '${CommonKeyMode.simple.wireValue}') return CommonKeyMode.simple;
    if (raw == '${CommonKeyMode.epoch.wireValue}') return CommonKeyMode.epoch;
    if (raw != null ||
        await readCommonFormatFloor() != kCommonEnvelopeV4Version) {
      return null;
    }
    final sync = await readSyncV2();
    if (sync == null) return null;
    final mode = (await readSurpriseMigrationJournal(sync)).previousMode;
    if (mode != null && persistFallback) {
      await _secrets.write(_commonKeyModeKey, '${mode.wireValue}');
    }
    return mode;
  });

  /// Persiste el modo de clave autenticado de esta generación en RG 4
  /// (ADR 0011). Nunca rebaja del modo por época al modo simple.
  Future<void> saveCommonKeyMode(CommonKeyMode mode) => _inGeneration(() async {
    final current = await readCommonKeyMode();
    if (current == mode) return;
    if (current == CommonKeyMode.epoch && mode == CommonKeyMode.simple) {
      throw const FamilyStoreException(
        'no se puede rebajar el modo de clave de la generación',
      );
    }
    await _secrets.write(_commonKeyModeKey, '${mode.wireValue}');
  });

  static String _retainedBytesFile(String hash) {
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(hash)) {
      throw const FamilyStoreException('común retenido no válido');
    }
    return 'family.retained.$hash';
  }

  static List<int> _retainedAad(String hash) =>
      utf8.encode('regalos-retainedcommon:v1:$hash');

  /// Guarda los bytes de un común retenido en su propio fichero cifrado.
  /// Primero lo apunta en el diario: si se cierra antes de que el índice lo
  /// recoja, la próxima lectura o escritura del índice lo borra.
  Future<void> saveRetainedBytes(String hash, Uint8List bytes) =>
      _inGeneration(() async {
        final file = _retainedBytesFile(hash);
        final pending = await _pendingRetained();
        if (pending.add(hash)) {
          await _secrets.write(
            _retainedPendingKey,
            jsonEncode(pending.toList()..sort()),
          );
        }
        await assertWritable();
        final localKey = await _localKey();
        await _files.writeAtomic(
          file,
          await _runDocumentTask(
            taskWith((bytes, localKey, _retainedAad(hash)), _encodeRetained),
          ),
        );
      });

  /// Los bytes de un común retenido, o null.
  Future<Uint8List?> readRetainedBytes(String hash) => _inGeneration(() async {
    final bytes = await _files.read(_retainedBytesFile(hash));
    if (bytes == null) return null;
    final localKey = await _secrets.read(_localKeyKey);
    if (localKey == null) {
      throw const FamilyStoreException('falta la clave local');
    }
    return _runDocumentTask(
      taskWith((bytes, localKey, _retainedAad(hash)), _decodeRetained),
    );
  });

  static Future<Uint8List> _encodeRetained(
    (Uint8List, String, List<int>) input,
  ) => _encrypt(
    JsonUtf8Encoder().convert(encodeBase64Url(input.$1)),
    decodeBase64Url(input.$2),
    input.$3,
  );

  static Future<Uint8List> _decodeRetained(
    (Uint8List, String, List<int>) input,
  ) async {
    final raw = await _decrypt(
      input.$1,
      input.$2,
      input.$3,
      decodeUtf8Json: true,
    );
    if (raw is! String) {
      throw const FamilyStoreException('común retenido dañado');
    }
    return decodeBase64Url(raw);
  }

  /// Borra los bytes de un común retenido.
  Future<void> deleteRetainedBytes(String hash) =>
      _inGeneration(() async => _files.delete(_retainedBytesFile(hash)));

  /// Los hashes de todos los ficheros de retenidos: los del índice y los del
  /// diario (huérfanos de un cierre a medias).
  Future<Set<String>> _retainedHashes() async {
    final all = await _pendingRetained();
    try {
      all.addAll(
        _hashesOf(
          await _readEncrypted(
            _retainedCommonsFile,
            utf8.encode('regalos-retainedcommons:v1'),
          ),
        ),
      );
    } on FamilyStoreException {
      // Sin la clave local, solo los del diario.
    }
    return all;
  }

  /// Si hay una familia guardada en la generación activa. Solo lee: no
  /// termina cambios pendientes ni reanuda nada (a diferencia de [load]).
  Future<bool> hasFamily() =>
      _inGeneration(() async => await _readIdentity() != null);

  /// Whether the installation of a v2 family in this place ended: its identity
  /// and its list are here, and nothing is left pending. A key store that says
  /// «nothing» of something it holds is not an answer: it throws
  /// [FamilyStoreUnavailable].
  Future<bool> isInstalledWhole() => _inGeneration(() async {
    if (await _readIdentity() == null) return false;
    Future<String?> read(String name) async =>
        await _secrets.read(name) ??
        await _readListed(name, await _listedKeys());
    return await read(_syncV2Key) != null && await read(_pendingV2Key) == null;
  });

  /// La persona de «Yo» guardada, o null (también sin familia).
  /// Las personas anteriores de la identidad guardada
  /// ([FamilyIdentity.formerSelf]).
  Future<Set<String>> readFormerSelf() => _inGeneration(() async {
    final raw = await _secrets.read(_identityKey);
    if (raw == null) return const <String>{};
    try {
      final json = jsonDecode(raw) as Map;
      return FamilyIdentity.fromJson(Map<String, Object?>.from(json))
          .formerSelf;
    } catch (_) {
      throw const FamilyStoreException('identidad dañada');
    }
  });

  Future<String?> readSelfRecipient() => _inGeneration(() async {
    final raw = await _secrets.read(_identityKey);
    if (raw == null) return null;
    try {
      final json = jsonDecode(raw) as Map;
      return FamilyIdentity.fromJson(Map<String, Object?>.from(json))
          .selfRecipientId;
    } catch (_) {
      throw const FamilyStoreException('identidad dañada');
    }
  });

  /// Guarda la persona de «Yo» (null la quita) en la identidad guardada.
  ///
  /// En RG 1/2 purga también las claves, la copia del ámbito y sus acuses.
  /// En RG 4 la proyección aplica la privacidad y la migración todavía puede
  /// necesitar ese material. Lanza [FamilyStoreException] si no hay familia.
  Future<void> saveSelfRecipient(String? recipientId) =>
      _inGeneration(() async {
        final raw = await _secrets.read(_identityKey);
        if (raw == null) {
          throw const FamilyStoreException('no hay familia');
        }
        final FamilyIdentity identity;
        try {
          identity = FamilyIdentity.fromJson(
            Map<String, Object?>.from(jsonDecode(raw) as Map),
          );
        } catch (_) {
          throw const FamilyStoreException('identidad dañada');
        }
        if (await readCommonFormatFloor() >= kCommonEnvelopeV4Version) {
          await saveIdentity(identity.withSelfRecipient(recipientId));
          return;
        }
        if (recipientId != null) {
          final state = await readSyncV2State();
          if (state is Map && state['ps'] is Map) {
            final prefix = '$recipientId/';
            final preserved = Map<String, Object?>.from(state['ps'] as Map);
            final before = preserved.length;
            preserved.removeWhere((id, _) => id.startsWith(prefix));
            if (preserved.length != before) {
              // Invalida primero la marca: un cierre durante la purga no
              // puede dejar un slot marcado sin la copia que acreditaba.
              await saveSyncV2State({
                ...Map<String, Object?>.from(state),
                'ps': preserved,
              });
            }
          }
        }
        // El almacén de claves recuerda la persona de «Yo»: desde ahora no
        // guarda claves suyas, tampoco de un llavero leído antes (hallazgo 11).
        await _deviceKeys.purgePerson(recipientId);
        if (recipientId != null) {
          await deleteScope(recipientId);
          final sync = await readSyncV2();
          if (sync != null) {
            await updateSurpriseMigrationJournal(
              sync,
              (journal) => journal.purgePerson(recipientId),
              removeOwnedLegacyCopy: true,
            );
          }
        }
        await saveIdentity(identity.withSelfRecipient(recipientId));
      });

  /// Intención en el almacén seguro antes de cambiar documento, identidad o
  /// registro. [commonChange] lleva la persona nueva y su política, con sus
  /// marcas definitivas. Una familia local aún no tiene [registry].
  ///
  /// Con [replaceRegistry] (móvil solo cuya ficha nunca ha salido de aquí,
  /// 1.0.6) el registro guardado se sustituye por [registry] en vez de
  /// fusionarse: la ficha nueva vuelve a ser la primera y no necesita
  /// aprobación.
  Future<void> prepareSelfPersonChange({
    required String? personId,
    required DeviceRegistry? registry,
    required List<Map<String, Object?>> orphans,
    bool replaceRegistry = false,
    String? formerSelf,
    Set<String> formerPeople = const {},
    FamilyDoc? commonChange,
  }) => _inGeneration(() async {
    if (await _secrets.read('family.recoveryConfigured') == 'true') {
      await _secrets.write('family.recoveryPersonInvalidation', 'true');
    }
    final identity = await readSyncV2();
    if (identity != null) {
      final scoped = _secrets as GenerationSecretStore;
      final workspace = GenerationSecretStore.pinned(
        scoped.root,
        'recovery.read.${identity.syncId}.',
        recoveryStaging: true,
      );
      await FamilyStore(
        secrets: workspace,
        files: GenerationFileStore(
          (_files as GenerationFileStore).root,
          workspace,
        ),
        deviceKeys: DeviceKeysStore(workspace),
      ).clearRecoveryWorkspace();
    }
    await _secrets.write(
      _selfPersonChangeKey,
      jsonEncode({
        'scope': await orphanScope(),
        'person': personId,
        if (identity == null) 'local': await _localSelfPersonScope(),
        if (registry != null) 'registry': registry.toJson(),
        if (commonChange != null) 'commonChange': commonChange.toJson(),
        'orphans': orphans,
        if (replaceRegistry) 'replace': true,
        'former': ?formerSelf,
        if (formerPeople.isNotEmpty) 'history': formerPeople.toList()..sort(),
      }),
    );
  });

  /// Recuperación idempotente al arrancar, antes de exponer la familia.
  /// La persona y su política se fusionan antes de guardar la identidad y
  /// publicar la ficha. RG 1/2 conserva el orden de purga y de publicación.
  /// Devuelve false si no había intención, para no invalidar vistas en carga
  /// durante una vuelta ordinaria sin recuperación.
  Future<bool> finishSelfPersonChange({
    void Function(FamilyDoc)? onCommonChange,
  }) => GenerationStorageQueue.on(
    _secrets,
    _selfPersonChangeKey,
  ).run(() => _inGeneration(() => _finishSelfPersonChange(onCommonChange)));

  Future<bool> _finishSelfPersonChange(
    void Function(FamilyDoc)? onCommonChange,
  ) async {
    final raw = await _secrets.read(_selfPersonChangeKey);
    if (raw == null) return false;
    await _readStoredFamily();
    final pending = jsonDecode(raw) as Map;
    final scope = await orphanScope();
    final matches = scope != null
        ? pending['scope'] == scope
        : pending['local'] != null &&
              pending['local'] == await _localSelfPersonScope();
    if (!matches) {
      await _secrets.delete(_selfPersonChangeKey);
      return true;
    }
    final identity = await readSyncV2();
    RegistryAnchor? anchor;
    DeviceRegistry? operation;
    if (identity != null) {
      final keys = await _deviceKeys.read();
      if (keys == null) {
        throw const FamilyStoreException('faltan claves del móvil');
      }
      anchor = RegistryAnchor(
        deviceId: identity.deviceId,
        signingKey: keys.publicKeys.signing,
      );
      operation = await DeviceRegistry.fromJsonVerified(
        pending['registry'],
        anchor: anchor,
      );
    }
    final common = switch (pending['commonChange']) {
      final Map change => await _mergeSelfPersonDocument(
        FamilyDoc.fromJson(Map<String, Object?>.from(change)),
      ),
      _ => null,
    };
    await saveSelfRecipient(pending['person'] as String?);
    final history = {
      if (pending['former'] case final String former when former.isNotEmpty)
        former,
      if (pending['history'] case final List people)
        ...people.whereType<String>(),
    };
    if (history.isNotEmpty) {
      final raw = await _secrets.read(_identityKey);
      if (raw != null) {
        final identity = FamilyIdentity.fromJson(
          Map<String, Object?>.from(jsonDecode(raw) as Map),
        );
        if (!identity.formerSelf.containsAll(history)) {
          await saveIdentity(
            identity.withFormerSelf({...identity.formerSelf, ...history}),
          );
        }
      }
    }
    if (operation != null) {
      final remembered = {
        for (final o in await readOrphans()) o['d']: o,
        for (final o in pending['orphans'] as List)
          (o as Map)['d']: Map<String, Object?>.from(o),
      };
      await saveOrphans(remembered.values.toList());
      final registry = pending['replace'] == true
          ? null
          : await readRegistry(anchor: anchor!);
      await saveRegistry(
        registry == null
            ? operation
            : await registry.merge(operation, anchor: anchor!),
      );
    }
    await _secrets.delete(_selfPersonChangeKey);
    if (common != null) onCommonChange?.call(common);
    return true;
  }

  Future<String?> _localSelfPersonScope() async {
    final raw = await _secrets.read(_identityKey);
    if (raw == null) return null;
    final identity = jsonDecode(raw) as Map;
    return '${identity['listId']}/${identity['node']}';
  }

  Future<FamilyDoc> _mergeSelfPersonDocument(FamilyDoc change) =>
      GenerationStorageQueue.on(_secrets, _docFile).run(() async {
        final bytes = await _files.read(_docFile);
        final key = await _secrets.read(_localKeyKey);
        if (bytes == null || key == null) {
          throw const FamilyStoreException('falta el documento de la familia');
        }
        final doc = await _runDocumentTask(_readDocTask(bytes, key));
        if (doc.listId != change.listId) {
          throw const FamilyStoreException('documento de otra generación');
        }
        final next = doc.merge(change);
        if (!doc.sameContents(next)) await _saveDoc(next);
        return next;
      });

  /// La identidad v2 de este móvil (ADR 0004), o null si sigue en v1. Una
  /// identidad guardada que no se entiende es un error: nunca se vuelve a v1
  /// en silencio.
  Future<SyncIdentityV2?> readSyncV2() => _inGeneration(() async {
    final raw = await _secrets.read(_syncV2Key);
    if (raw == null) return null;
    try {
      return SyncIdentityV2.fromJson(jsonDecode(raw));
    } on FormatException {
      throw const FamilyStoreException('identidad v2 dañada');
    }
  });

  /// Reads the v2 identity and the keys of this phone again when they seemed
  /// not to be there, before anything new takes their place. Throws
  /// [FamilyStoreUnavailable] if the key store holds them and does not answer,
  /// or cannot say it.
  Future<void> confirmMissingV2() =>
      _confirmMissing(const [_syncV2Key, kDeviceKeysSecret]);

  /// The same for all that decides what a phone keeps when it starts a
  /// generation of its own: each of these has a meaning when it is missing, and
  /// a silent key store must not be taken for it.
  Future<void> confirmGenerationReadable() => _confirmMissing(const [
    _syncV2Key,
    kDeviceKeysSecret,
    _syncV2StateKey,
    _commonFormatFloorKey,
    _commonKeyModeKey,
    _pendingAutomaticRetirementKey,
    _removalCoverageKey,
    'family.recoveryConfigured',
    'family.recoveryActivation',
    'family.recoverySetup',
  ]);

  Future<void> _confirmMissing(List<String> names) => _inGeneration(() async {
    final missing = [
      for (final name in names)
        if (await _secrets.read(name) == null) name,
    ];
    if (missing.isEmpty) return;
    final keys = await _listedKeys();
    for (final name in missing) {
      await _readListed(name, keys);
    }
  });

  /// Guarda la identidad v2.
  Future<void> saveSyncV2(SyncIdentityV2 identity) => _inGeneration(() async {
    final scoped = _secrets as GenerationSecretStore;
    final directory = await GenerationDirectory.read(scoped.root);
    if (directory != null && !scoped.recoveryStaging) {
      final entry = directory.entries[identity.syncId];
      if (entry == null ||
          identity.listId != entry.listId ||
          await scoped.prefix() !=
              (directory.storagePrefixes[identity.syncId] ??
                  (entry.legacy ? '' : 'generation.${identity.syncId}.'))) {
        throw const FamilyStoreException('identidad de otra generación');
      }
    }
    if (directory == null) {
      // An unadopted generation is replaced in the same storage namespace.
      final retirement = await _secrets.read(_pendingAutomaticRetirementKey);
      if (retirement != null && !retirement.startsWith('${identity.syncId}:')) {
        await _secrets.delete(_pendingAutomaticRetirementKey);
      }
    }
    await _secrets.write(_syncV2Key, jsonEncode(identity.toJson()));
  });

  /// Lo que recuerda la sincronización v2 entre vueltas (JSON opaco para
  /// el almacén), o null.
  Future<Object?> readSyncV2State() => _inGeneration(() async {
    final raw = await _secrets.read(_syncV2StateKey);
    if (raw == null) return null;
    try {
      return jsonDecode(raw);
    } on FormatException {
      if (await _generationManaged()) {
        throw const FamilyStoreException('estado de generación dañado');
      }
      return null;
    }
  });

  /// Guarda lo que recuerda la sincronización v2.
  Future<void> saveSyncV2State(Map<String, Object?> json) => _inGeneration(
    () async => _secrets.write(_syncV2StateKey, jsonEncode(json)),
  );

  Future<SurpriseMigrationJournal> readSurpriseMigrationJournal(
    SyncIdentityV2 identity,
  ) => _inGeneration(
    () async => (await _readSurpriseMigrationJournal(identity)).journal,
  );

  /// Performs a serialized read-modify-write with a single atomic replacement.
  /// Await this before sending a contribution or attempting the cut.
  Future<void> updateSurpriseMigrationJournal(
    SyncIdentityV2 identity,
    void Function(SurpriseMigrationJournal) edit, {
    SurpriseMigrationJournal? recovered,
    bool removeOwnedLegacyCopy = false,
  }) => _inGeneration(
    () => GenerationStorageQueue.on(_secrets, _surpriseMigrationFile).run(
      () async {
        final (journal: current, legacy: legacy) =
            await _readSurpriseMigrationJournal(identity);
        final journal = recovered?.copyFor(identity) ?? current;
        if (journal.previousMode case final mode?) {
          await saveCommonKeyMode(mode);
        }
        edit(journal);
        final file = _surpriseMigrationDeviceFile(identity);
        final files = await _surpriseMigrationDeviceFiles();
        if (files.add(file)) {
          await _secrets.write(
            _surpriseMigrationFilesKey,
            jsonEncode(files.toList()),
          );
        }
        await assertWritable();
        final localKey = await _localKey();
        await _files.writeAtomic(
          file,
          await _runDocumentTask(
            _encodeMigrationJournalTask(
              journal,
              localKey,
              _surpriseMigrationAad(identity),
            ),
          ),
        );
        if (legacy ||
            (removeOwnedLegacyCopy &&
                await _readMigrationJournalFile(
                      _surpriseMigrationFile,
                      _surpriseMigrationAad(identity),
                      identity,
                      allowDifferentAad: true,
                    ) !=
                    null)) {
          await _files.delete(_surpriseMigrationFile);
        }
      },
    ),
  );

  Future<({SurpriseMigrationJournal journal, bool legacy})>
  _readSurpriseMigrationJournal(SyncIdentityV2 identity) async {
    final stored = await readSyncV2();
    if (stored?.syncId != identity.syncId ||
        stored?.listId != identity.listId ||
        stored?.deviceId != identity.deviceId) {
      throw const FamilyStoreException(
        'diario de otra generación o dispositivo',
      );
    }
    final aad = _surpriseMigrationAad(identity);
    final journal = await _readMigrationJournalFile(
      _surpriseMigrationDeviceFile(identity),
      aad,
      identity,
    );
    if (journal != null) return (journal: journal, legacy: false);
    // The old filename is shared. Only its authenticated owner can adopt it.
    final legacy = await _readMigrationJournalFile(
      _surpriseMigrationFile,
      aad,
      identity,
      allowDifferentAad: true,
    );
    return legacy == null
        ? (journal: SurpriseMigrationJournal(identity), legacy: false)
        : (journal: legacy, legacy: true);
  }

  Future<SurpriseMigrationJournal?> _readMigrationJournalFile(
    String file,
    List<int> aad,
    SyncIdentityV2 identity, {
    bool allowDifferentAad = false,
  }) async {
    final bytes = await _files.read(file);
    if (bytes == null) return null;
    if (bytes.length > kMaxMigrationJournalBytes) {
      throw const EnvelopeTooLargeException('Migration journal is full');
    }
    final localKey = await _secrets.read(_localKeyKey);
    if (localKey == null) {
      throw const FamilyStoreException('falta la clave local');
    }
    return _runDocumentTask(
      _decodeMigrationJournalTask(
        bytes,
        localKey,
        aad,
        identity,
        allowDifferentAad,
      ),
    );
  }

  static Future<SurpriseMigrationJournal?> Function()
  _decodeMigrationJournalTask(
    Uint8List bytes,
    String localKey,
    List<int> aad,
    SyncIdentityV2 identity,
    bool allowDifferentAad,
  ) => () async {
    final json = await _decrypt(
      bytes,
      localKey,
      aad,
      allowDifferentAad: allowDifferentAad,
      decodeUtf8Json: true,
    );
    return json == null
        ? null
        : SurpriseMigrationJournal.fromJson(json, identity);
  };

  static Future<Uint8List> Function() _encodeMigrationJournalTask(
    SurpriseMigrationJournal journal,
    String localKey,
    List<int> aad,
  ) => () async {
    final bytes = journal.encode(
      maxBytes:
          kMaxMigrationJournalBytes - _magic.length - _nonceLength - _macLength,
    );
    return _encrypt(bytes, decodeBase64Url(localKey), aad);
  };

  static String _surpriseMigrationDeviceFile(SyncIdentityV2 identity) {
    final hash = const DartSha256().hashSync(_surpriseMigrationAad(identity));
    return '$_surpriseMigrationFile.${encodeBase64Url(hash.bytes)}';
  }

  Future<Set<String>> _surpriseMigrationDeviceFiles() async {
    final raw = await _secrets.read(_surpriseMigrationFilesKey);
    return raw == null ? <String>{} : Set<String>.from(jsonDecode(raw) as List);
  }

  static List<int> _surpriseMigrationAad(SyncIdentityV2 identity) =>
      utf8.encode(
        jsonEncode([
          'regalos-surprise-migration:v1',
          identity.listId,
          identity.syncId,
          identity.deviceId,
        ]),
      );

  /// A qué lista y generación v2 pertenecen los móviles sueltos guardados:
  /// `listId/syncId` de la identidad v2 de ahora, o null si no hay. Salir de
  /// la familia y volver a crearla deja el mismo `listId` pero otro `syncId`.
  Future<String?> orphanScope() => _inGeneration(() async {
    final id = await readSyncV2();
    return id == null ? null : '${id.listId}/${id.syncId}';
  });

  /// Los móviles sueltos tras quitar otro, pendientes de confirmar uno a uno
  /// (cada uno con su id de móvil y la ficha que se enseñó), cifrados en el
  /// almacén seguro. Solo valen para la lista y la generación v2 actuales: si
  /// no hay identidad v2 o es otra, se olvidan.
  Future<List<Map<String, Object?>>> readOrphans() => _inGeneration(() async {
    final raw = await _secrets.read(_orphansKey);
    if (raw == null) return const [];
    try {
      final json = jsonDecode(raw);
      final scope = await orphanScope();
      if (json is Map && scope != null && json['l'] == scope) {
        final items = json['o'];
        if (items is List) {
          if (await _generationManaged() && items.any((item) => item is! Map)) {
            throw const FormatException('móviles pendientes dañados');
          }
          return [
            for (final item in items)
              if (item is Map) Map<String, Object?>.from(item),
          ];
        }
      }
    } on Object {
      // Ilegible o de otra lista: se olvida.
    }
    if (await _generationManaged()) {
      throw const FamilyStoreException(
        'móviles pendientes de otra generación o dañados',
      );
    }
    await _secrets.delete(_orphansKey);
    return const [];
  });

  /// Guarda (o con una lista vacía borra) los móviles sueltos pendientes.
  Future<void> saveOrphans(List<Map<String, Object?>> orphans) =>
      _inGeneration(() async {
        final scope = await orphanScope();
        if (orphans.isEmpty || scope == null) {
          await _secrets.delete(_orphansKey);
          return;
        }
        await _secrets.write(
          _orphansKey,
          jsonEncode(<String, Object?>{'l': scope, 'o': orphans}),
        );
      });

  /// La identidad histórica de v1 tras migrar, para enlazar copias locales
  /// anteriores de la misma lista (JSON opaco), o null.
  Future<Object?> readLegacyV1() => _inGeneration(() async {
    final raw = await _secrets.read(_legacyV1Key);
    if (raw == null) return null;
    try {
      return jsonDecode(raw);
    } on FormatException {
      if (await _generationManaged()) {
        throw const FamilyStoreException('archivo v1 dañado');
      }
      return null;
    }
  });

  /// Guarda (o con null borra) lo que queda de v1.
  Future<void> saveLegacyV1(Map<String, Object?>? json) => _inGeneration(
    () async => json == null
        ? _secrets.delete(_legacyV1Key)
        : _secrets.write(_legacyV1Key, jsonEncode(json)),
  );

  /// La clave v1 de un móvil que migró sin estar emparejado en v1 (JSON
  /// opaco `{"l": lista, "k": clave}`), o null. Solo sirve para que sus
  /// invitaciones prueben la clave v1 (hallazgo 6), sin llevar el registro
  /// de los móviles que escribieron antes de migrar.
  Future<Object?> readV1ProofKey() => _inGeneration(() async {
    final raw = await _secrets.read(_v1ProofKey);
    if (raw == null) return null;
    try {
      return jsonDecode(raw);
    } on FormatException {
      if (await _generationManaged()) {
        throw const FamilyStoreException('clave histórica dañada');
      }
      return null;
    }
  });

  /// Guarda (o con null borra) la clave v1 para las pruebas.
  Future<void> saveV1ProofKey(Map<String, Object?>? json) => _inGeneration(
    () async => json == null
        ? _secrets.delete(_v1ProofKey)
        : _secrets.write(_v1ProofKey, jsonEncode(json)),
  );

  /// La generación v2 a medio instalar (clave de la familia y `syncId` que
  /// se van a usar, JSON opaco), o null. Se escribe antes de tocar el
  /// documento o la clave y se borra al guardar la identidad v2: una
  /// migración o una renovación que se corta se termina con lo mismo, nunca
  /// con la clave que había (hallazgo 7).
  Future<Object?> readPendingV2() => _inGeneration(() async {
    final raw = await _secrets.read(_pendingV2Key);
    if (raw == null) return null;
    try {
      return jsonDecode(raw);
    } on FormatException {
      if (await _generationManaged()) {
        throw const FamilyStoreException('instalación pendiente dañada');
      }
      return null;
    }
  });

  /// Guarda (o con null borra) la generación v2 a medio instalar.
  Future<void> savePendingV2(Map<String, Object?>? json) =>
      _inGeneration(() async {
        if (json != null && await _generationManaged()) {
          if (json['reset'] == true ||
              (json['sid'] != null &&
                  json['sid'] != (await readSyncV2())?.syncId)) {
            throw const FamilyStoreException(
              'usa el diario para cambiar de generación',
            );
          }
        }
        if (json == null) {
          await _secrets.delete(_pendingV2Key);
        } else {
          await _secrets.write(_pendingV2Key, jsonEncode(json));
        }
      });

  /// Guarda solo la identidad.
  Future<void> saveIdentity(FamilyIdentity identity) => _inGeneration(() async {
    _slotsCache = null;
    await _secrets.write(_identityKey, jsonEncode(identity.toJson()));
  });

  // Phase A snapshots use the same queue as changes to the root identity.
  Future<T> _withListLifecycle<T>(Future<T> Function() task) {
    final selector = _secrets as GenerationSecretStore;
    if (kIsWeb || selector.fixedNamespace || selector.syncId != null) {
      return task();
    }
    return GenerationStorageQueue.on(
      selector.root,
      familyListQueueName,
    ).run(task);
  }

  /// Guarda una familia entera. La identidad va la última: es la que hace
  /// que la familia exista.
  Future<void> saveFamily(StoredFamily family) =>
      _withListLifecycle(() => _inGeneration(() => _saveFamily(family)));

  Future<void> _saveFamily(StoredFamily family) async {
    if (await _generationManaged()) {
      final rawIdentity = await _secrets.read(_identityKey);
      final key = await _secrets.read(_familyKeyKey);
      final previous = rawIdentity == null
          ? null
          : FamilyIdentity.fromJson(
              Map<String, Object?>.from(jsonDecode(rawIdentity) as Map),
            );
      if ((key != null && key != family.key.toBase64Url()) ||
          (previous != null &&
              (previous.listId != family.identity.listId ||
                  previous.node != family.identity.node))) {
        throw const FamilyStoreException(
          'instala la identidad en otra generación',
        );
      }
    }
    if (await _replacesList(family.identity.listId)) {
      await _announceListChange();
    }
    await saveDoc(family.doc);
    await _secrets.write(_familyKeyKey, family.key.toBase64Url());
    await saveIdentity(family.identity);
  }

  Future<bool> _replacesList(String listId) async {
    final selector = _secrets as GenerationSecretStore;
    if (kIsWeb || selector.fixedNamespace || selector.syncId != null) {
      return false;
    }
    try {
      final raw = await _secrets.read(_identityKey);
      return raw == null || (jsonDecode(raw) as Map)['listId'] != listId;
    } on FormatException {
      // The former list cannot be told any more: the new one is another.
      return true;
    } on TypeError {
      return true;
    }
  }

  /// Lets the index of the installation note that this root is about to hold
  /// another list, or none (ADR 0012). If it cannot, nothing changes.
  final Future<void> Function()? _beforeListChange;

  Future<void> _announceListChange() async => _beforeListChange?.call();

  /// Stages a legacy join in a fresh namespace. A single pointer selects the
  /// new identity, its document and the destination's implicit format floor 1.
  Future<void> installLegacyFamily(StoredFamily family) async {
    requireMobileOperation('replaceFamily');
    final selector = _secrets as GenerationSecretStore;
    await selector.assertWritable();
    if (selector.fixedNamespace ||
        selector.syncId != null ||
        await GenerationDirectory.read(selector.root) != null) {
      throw const FamilyStoreException(
        'instala la identidad en otra generación',
      );
    }
    await requireNoUnreadSelector(selector.root);
    final id = SyncIdentityV2.newSyncId();
    final prefix = 'generation.$id.';
    final secrets = GenerationSecretStore.pinned(
      selector.root,
      prefix,
      provisional: true,
    );
    final destination = FamilyStore(
      secrets: secrets,
      files: GenerationFileStore((_files as GenerationFileStore).root, secrets),
      deviceKeys: DeviceKeysStore(secrets),
      runDocumentTask: _runDocumentTask,
    );
    await destination.saveFamily(family);
    await _withListLifecycle(() async {
      if (await _replacesList(family.identity.listId)) {
        await _announceListChange();
      }
      await selector.root.write(legacyFamilyNamespaceKey, id);
    });
    _loadedActivation = (0, prefix);
    _slotsCache = null;
  }

  /// Borra todo lo guardado, incluida la clave local y las claves del
  /// móvil y de sorpresas (son de esta familia). Primero los secretos y la
  /// identidad al final: si se corta a medias no quedan secretos huérfanos.
  /// Rechaza generaciones conservadas. La instalación coordina «Borrar todo».
  Future<void> clear() => _withListLifecycle(() => _inGeneration(_clear));

  Future<void> _clear() async {
    if (await _generationManaged()) {
      throw const FamilyStoreException(
        'generación conservada para recuperación',
      );
    }
    final selector = _secrets as GenerationSecretStore;
    if (!selector.fixedNamespace && selector.syncId == null) {
      await _announceListChange();
    }
    _slotsCache = null;
    await _files.delete('family.protection');
    // Los bytes de los comunes retenidos, antes de perder la clave local que
    // abre su índice.
    for (final hash in await _retainedHashes()) {
      await _files.delete(_retainedBytesFile(hash));
    }
    await _secrets.delete(_retainedPendingKey);
    for (final key in [
      _pairingPendingGuestKey,
      _pendingAutomaticRetirementKey,
      _syncRevisionKey,
      'family.remoteSyncEnabled',
      'family.recoveryRemovalPending',
      'family.pendingInviteAcknowledgement',
      'family.recoveryConfigured',
      'family.recoveryDirty',
      'family.recoverySetup',
      'family.recoveryActivation',
      'family.recoveryPersonInvalidation',
    ]) {
      await _secrets.delete(key);
    }
    await clearRecoveryBootstrap();
    for (final file in await _recoverySlotFiles()) {
      await _files.delete(file);
    }
    await _files.delete(_recoverySlotManifest);
    await _files.delete(_legacyRecoverySlotCache);
    await _files.delete('family.recoveryFloors');
    await _deviceKeys.clear();
    await _secrets.delete(_familyKeyKey);
    await _secrets.delete(_legacyV1Key);
    await _secrets.delete(_v1ProofKey);
    await _secrets.delete(_pendingV2Key);
    await _secrets.delete(_orphansKey);
    await _secrets.delete(_syncV2StateKey);
    await _secrets.delete(_selfPersonChangeKey);
    await _secrets.delete(_commonKeysMarkerKey);
    await _secrets.delete(_commonFormatFloorKey);
    await _secrets.delete(_commonKeyModeKey);
    await _secrets.delete(_syncV2Key);
    await _secrets.delete(_localKeyKey);
    for (final person in await _scopePeople()) {
      await deleteScope(person);
    }
    await _secrets.delete(_scopePeopleKey);
    await _files.delete(_slotsFile);
    await _files.delete(_commonKeysFile);
    await _files.delete(_retainedCommonsFile);
    await _files.delete(_surpriseMigrationFile);
    for (final file in await _surpriseMigrationDeviceFiles()) {
      await _files.delete(file);
    }
    await _secrets.delete(_surpriseMigrationFilesKey);
    await _files.delete(_registryFile);
    await _files.delete(_docFile);
    await _secrets.delete(_identityKey);
  }

  Future<({Set<String> secrets, Set<String> files})> _eraseInventory({
    required bool readIndexes,
  }) => _inGeneration(() async {
    final prefix = await (_secrets as GenerationSecretStore).prefix();
    final people = readIndexes ? await _scopePeople() : const <String>{};
    final hashes = readIndexes ? await _retainedHashes() : const <String>{};
    final recoverySlots = readIndexes
        ? await _recoverySlotFiles()
        : const <String>{};
    final migrationFiles = readIndexes
        ? await _surpriseMigrationDeviceFiles()
        : const <String>{};
    return (
      secrets: {
        for (final key in [
          _identityKey,
          _familyKeyKey,
          _localKeyKey,
          _scopePeopleKey,
          _syncV2Key,
          _syncV2StateKey,
          _syncRevisionKey,
          _legacyV1Key,
          _v1ProofKey,
          _pendingV2Key,
          _orphansKey,
          _selfPersonChangeKey,
          _pairingPendingGuestKey,
          _pendingAutomaticRetirementKey,
          _commonKeysMarkerKey,
          _commonFormatFloorKey,
          _commonKeyModeKey,
          _retainedPendingKey,
          _surpriseMigrationFilesKey,
          'family.remoteSyncEnabled',
          'family.recoveryRemovalPending',
          'family.pendingInviteAcknowledgement',
          'family.recoveryConfigured',
          'family.recoveryDirty',
          'family.recoverySetup',
          'family.recoveryActivation',
          'family.recoveryPersonInvalidation',
          'family.transferred',
          kDeviceKeysSecret,
          kSurpriseKeysSecret,
        ])
          '$prefix$key',
      },
      files: {
        for (final name in [
          _docFile,
          _registryFile,
          _slotsFile,
          _commonKeysFile,
          _retainedCommonsFile,
          _surpriseMigrationFile,
          ...migrationFiles,
          'family.recoveryFloors',
          _recoveryBootstrapFile,
          _legacyRecoverySlotCache,
          ...recoverySlots,
          _recoverySlotManifest,
          'family.protection',
          for (final person in people) ...[
            _scopeFile('scope', person),
            _scopeFile('overflow', person),
          ],
          for (final hash in hashes) _retainedBytesFile(hash),
        ])
          '$prefix$name',
      },
    );
  });

  Future<bool> _generationManaged() =>
      (_secrets as GenerationSecretStore).managed;

  Future<void> touchRecoveryWorkspace() => _inGeneration(() async {
    final scoped = _secrets as GenerationSecretStore;
    if (!scoped.recoveryStaging) throw StateError('not recovery staging');
    await _files.writeAtomic(
      recoveryWorkspaceAgeFile,
      Uint8List.fromList(utf8.encode('${clock.now().millisecondsSinceEpoch}')),
    );
  });

  /// Erase an isolated reader/staging namespace, never an installed family.
  /// Root writes bypass gates intentionally: cleanup must work after a claim.
  Future<void> clearRecoveryWorkspace() => _inGeneration(() async {
    final scoped = _secrets as GenerationSecretStore;
    if (!scoped.recoveryStaging) throw StateError('not recovery staging');
    final prefix = await scoped.prefix();
    final directory = await GenerationDirectory.read(scoped.root);
    final installed = await legacyFamilyPrefix(scoped.root);
    if (prefix == installed) return;
    final rootSecrets = scoped.root;
    final listed = rootSecrets is ListableSecretStore
        ? (await rootSecrets.listKeys()).toSet()
        : null;
    // A selector that is there and reads as absent could be naming this one.
    if (listed != null &&
        (prefix.startsWith('generation.')
            ? installedGenerationUnknown(listed, directory, installed)
            : directory == null && listed.contains(generationDirectoryKey))) {
      return;
    }
    if (directory != null &&
        directory.entries.keys.any(
          (id) =>
              (directory.storagePrefixes[id] ??
                  (directory.entries[id]!.legacy ? '' : 'generation.$id.')) ==
              prefix,
        )) {
      return;
    }
    final rootFiles = (_files as GenerationFileStore).root;
    // In a listable store the prefix identifies every temporary file, even
    // if the local encryption key or an inventory is corrupt.
    final inventory = await _eraseInventory(
      readIndexes: rootFiles is! ListableFileStore,
    );
    final files = {...inventory.files};
    if (rootFiles is ListableFileStore) {
      files.addAll(
        (await rootFiles.listNames()).where((n) => n.startsWith(prefix)),
      );
    }
    final secrets = {
      ...inventory.secrets,
      ...?listed?.where((n) => n.startsWith(prefix)),
    };
    final ageFile = '$prefix$recoveryWorkspaceAgeFile';
    files.remove(ageFile);
    for (final file in files) {
      await rootFiles.delete(file);
    }
    for (final key in secrets) {
      await rootSecrets.delete(key);
    }
    await rootFiles.delete(ageFile);
  });

  Future<bool> recoveryPersonInvalidationPending() => _inGeneration(
    () async =>
        await _secrets.read('family.recoveryPersonInvalidation') != null,
  );

  Future<String> _localKey() async {
    // An existing key is immutable within the pinned generation. Only its
    // creation needs the shared queue, with a second read under the lock.
    final existing = await _secrets.read(_localKeyKey);
    if (existing != null) return existing;
    return GenerationStorageQueue.on(_secrets, 'familyLocalKey').run(() async {
      final existing = await _secrets.read(_localKeyKey);
      if (existing != null) {
        return existing;
      }
      // A temporary workspace starts empty and only its own code writes it.
      final keys = (_secrets as GenerationSecretStore).recoveryStaging
          ? const <String>{}
          : await _listedKeys();
      if (keys != null) {
        final listed = await _readListed(_localKeyKey, keys);
        if (listed != null) return listed;
      }
      // Without an identity, what an interrupted first save left is nobody's.
      if (await _generationManaged() ||
          keys == null ||
          await _secrets.read(_identityKey) != null ||
          await _readListed(_identityKey, keys) != null) {
        for (final file in [
          _docFile,
          _registryFile,
          _slotsFile,
          _commonKeysFile,
          _retainedCommonsFile,
          _surpriseMigrationFile,
          ...await _surpriseMigrationDeviceFiles(),
          'family.protection',
          for (final person in await _scopePeople()) ...[
            _scopeFile('scope', person),
            _scopeFile('overflow', person),
          ],
        ]) {
          if (await _files.read(file) != null) {
            throw const FamilyStoreException(
              'falta la clave local de la generación',
            );
          }
        }
      }
      final random = Random.secure();
      final fresh = encodeBase64Url(
        List<int>.generate(32, (_) => random.nextInt(256)),
      );
      await _secrets.write(_localKeyKey, fresh);
      return fresh;
    });
  }

  // Estas funciones solo capturan datos copiables, sin los almacenes ni la zona
  // que fija la generación. El documento contiene campos JSON y relojes lógicos.
  static Future<Uint8List> Function() _encodeDocTask(
    FamilyDoc doc,
    Uint8List keyBytes, {
    List<int>? aad,
  }) =>
      () => _encrypt(utf8.encode(doc.canonicalJson()), keyBytes, aad ?? _aad);

  static Future<FamilyDoc> Function() _readDocTask(
    Uint8List bytes,
    String localKey, {
    List<int>? aad,
  }) => () async {
    try {
      final json = await _decrypt(
        bytes,
        localKey,
        aad ?? _aad,
        decodeUtf8Json: true,
      );
      return FamilyDoc.fromJson(Map<String, Object?>.from(json as Map));
    } on FormatException catch (e) {
      throw FamilyStoreException('documento dañado: ${e.message}');
    }
  };

  static Future<Uint8List> _encrypt(
    List<int> plain,
    Uint8List keyBytes,
    List<int> aad,
  ) async {
    final box = await _aes.encrypt(
      plain,
      secretKey: SecretKey(keyBytes),
      aad: aad,
    );
    final out = BytesBuilder(copy: false)
      ..add(_magic)
      ..add(box.nonce)
      ..add(box.cipherText)
      ..add(box.mac.bytes);
    return out.takeBytes();
  }

  static Future<Object?> _decrypt(
    Uint8List bytes,
    String localKey,
    List<int> aad, {
    bool allowDifferentAad = false,
    bool decodeUtf8Json = false,
  }) async {
    if (bytes.length < _magic.length + _nonceLength + _macLength) {
      throw const FamilyStoreException('documento truncado');
    }
    for (var i = 0; i < _magic.length; i++) {
      if (bytes[i] != _magic[i]) {
        throw const FamilyStoreException('documento no reconocido');
      }
    }
    final nonceEnd = _magic.length + _nonceLength;
    final macStart = bytes.length - _macLength;
    try {
      final timeline = TimelineTask()
        ..start(
          'FamilyStore._decrypt AES-GCM',
          arguments: {'algorithm': _aes.runtimeType.toString()},
        );
      final List<int> plain;
      try {
        plain = await _aes.decrypt(
          SecretBox(
            Uint8List.sublistView(bytes, nonceEnd, macStart),
            nonce: Uint8List.sublistView(bytes, _magic.length, nonceEnd),
            mac: Mac(Uint8List.sublistView(bytes, macStart)),
          ),
          secretKey: SecretKey(decodeBase64Url(localKey)),
          aad: aad,
        );
      } finally {
        timeline.finish();
      }
      Timeline.startSync('FamilyStore._decrypt JSON');
      try {
        return decodeUtf8Json
            ? utf8.decoder.fuse(json.decoder).convert(plain)
            : jsonDecode(utf8.decode(plain));
      } finally {
        Timeline.finishSync();
      }
    } on SecretBoxAuthenticationError {
      if (allowDifferentAad) return null;
      throw const FamilyStoreException(
        'no se puede descifrar el documento (clave local perdida)',
      );
    } on FormatException catch (e) {
      throw FamilyStoreException('documento dañado: ${e.message}');
    }
  }
}

/// El guardado de la familia, sobre los almacenes de la app.
final familyStoreProvider = Provider<FamilyStore>(
  (ref) => FamilyStore(
    secrets: ref.watch(activeGenerationSecretsProvider),
    files: ref.watch(activeGenerationFilesProvider),
    beforeListChange: ref.watch(beforeFamilyListChangeProvider),
    deviceKeys: ref.watch(deviceKeysStoreProvider),
  ),
);
