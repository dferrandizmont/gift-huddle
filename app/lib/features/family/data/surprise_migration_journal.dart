import 'dart:convert';
import 'dart:typed_data';

import '../../../core/sync/device_keys.dart' show constantTimeEquals;
import '../../../core/sync/common_envelope_v4.dart';
import '../../../core/sync/envelope.dart';
import '../../../core/sync/family_candidate.dart'
    show decodeCanonicalBase64Url, isFamilyHash, isJsonInt, sha256Hex;
import '../../../core/sync/legacy_contribution.dart';
import '../../../core/sync/pairing_v2.dart' show SyncIdentityV2;
import '../../../core/sync/protected_envelope.dart';

enum MigrationCoverage { included, dominated, rejectedInbox }

enum MigrationAttemptKind { contribution, cutover, fullWrite }

enum MigrationAttemptResult { pending, uploaded, superseded }

// A migration can wait for coverage without accumulating unbounded local
// copies. Sources are left intact when the budget is exhausted.
const _maxPendingBytes = 32 * 1024 * 1024;
const kMaxMigrationJournalBytes = 64 * 1024 * 1024;

/// Identifies the exact revision eligible for a coverage acknowledgement.
typedef MigrationSourceKey = ({String sourceId, int revision, String sha256});

final class MigrationCoverageAck {
  const MigrationCoverageAck(this.confirmedVersion, this.outcome);

  final int confirmedVersion;
  final MigrationCoverage outcome;
}

final class SurpriseMigrationAttempt {
  SurpriseMigrationAttempt({
    required String id,
    required MigrationAttemptKind kind,
    required int version,
    required List<int> bytes,
    required Map<MigrationSourceKey, MigrationCoverage?> sources,
    MigrationAttemptResult result = MigrationAttemptResult.pending,
  }) : this.encoded(
         id: id,
         kind: kind,
         version: version,
         bytes: Uint8List.fromList(bytes),
         sources: sources,
         result: result,
       );

  /// [bytes] are newly encoded and ownership transfers to the journal.
  SurpriseMigrationAttempt.encoded({
    required this.id,
    required this.kind,
    required this.version,
    required Uint8List bytes,
    required Map<MigrationSourceKey, MigrationCoverage?> sources,
    this.result = MigrationAttemptResult.pending,
  }) : bytes = bytes.asUnmodifiableView(),
       sources = Map.unmodifiable(sources) {
    if (id.isEmpty ||
        !isJsonInt(version) ||
        bytes.isEmpty ||
        (kind == MigrationAttemptKind.contribution && sources.length != 1) ||
        (kind != MigrationAttemptKind.contribution &&
            sources.values.any((v) => v == null))) {
      throw const FormatException('Invalid surprise migration attempt');
    }
  }

  SurpriseMigrationAttempt._owned({
    required this.id,
    required this.kind,
    required this.version,
    required this.bytes,
    required this.sources,
    required this.result,
  });

  final String id;
  final MigrationAttemptKind kind;
  final int version;

  /// Complete request body, including the original sealed bytes.
  final Uint8List bytes;
  final Map<MigrationSourceKey, MigrationCoverage?> sources;
  final MigrationAttemptResult result;

  SurpriseMigrationAttempt _withResult(MigrationAttemptResult result) =>
      SurpriseMigrationAttempt._owned(
        id: id,
        kind: kind,
        version: version,
        bytes: bytes,
        sources: sources,
        result: result,
      );

  Map<String, Object?> _toJson() => {
    'id': id,
    'kind': kind.name,
    'version': version,
    'bytes': encodeBase64Url(bytes),
    'result': result.name,
    'sources': [
      for (final entry in sources.entries)
        {..._sourceJson(entry.key), 'coverage': entry.value?.name},
    ],
  };
}

/// Encrypted by FamilyStore. Apply changes inside one durable update before
/// sending any recorded request. A Worker receipt can update an attempt, but
/// only verified coverage can release the exact original.
final class SurpriseMigrationJournal {
  SurpriseMigrationJournal(this.identity);

  factory SurpriseMigrationJournal.fromJson(
    Object? value,
    SyncIdentityV2 identity,
  ) {
    if (value is! Map ||
        value['v'] != 1 ||
        value['listId'] != identity.listId ||
        value['syncId'] != identity.syncId ||
        value['deviceId'] != identity.deviceId) {
      throw const FormatException('Unexpected surprise migration journal');
    }
    final journal = SurpriseMigrationJournal(identity);
    if (value['fullInstalled'] == true) journal.markFullInstalled();
    if (value['plannedMetadata'] case final Map operation) {
      journal.planMetadata(Map<String, Object?>.from(operation));
    }
    final acceptance = value['privacyCredential'];
    if (acceptance != null) journal.acceptPrivacy(_string(acceptance));
    final mode = value['mode'];
    if (mode != null) {
      journal._previousMode = _enum(CommonKeyMode.values, mode);
    }
    if (value['inventory'] != null) {
      journal.stageInventory(
        SignedLegacyInventory.fromJson(value['inventory']),
      );
    }
    for (final entry in _rows(value['originals'])) {
      final key = _sourceKey(entry);
      if (journal._originals.containsKey(key)) {
        throw const FormatException('Duplicate migration original');
      }
      final bytes = _bytes(entry['bytes']);
      journal._reserve(bytes.length);
      journal._originals[key] = bytes.asUnmodifiableView();
      journal._pendingBytes += bytes.length;
    }
    for (final entry in _rows(value['sealedSources'] ?? const [])) {
      journal._readSealedSource(_sourceKey(entry), _bytes(entry['bytes']));
    }
    for (final entry in _rows(value['lateSources'] ?? const [])) {
      final key = _sourceKey(entry);
      if (!journal._originals.containsKey(key) || entry['descriptor'] is! Map) {
        throw const FormatException('Missing original for a late source');
      }
      journal._lateSources[key] = Map<String, Object?>.unmodifiable(
        entry['descriptor'] as Map,
      );
    }
    for (final entry in _rows(value['acknowledgements'])) {
      final key = _sourceKey(entry);
      if (journal._originals.containsKey(key) ||
          journal._acks.containsKey(key)) {
        throw const FormatException('Duplicate migration acknowledgement');
      }
      journal._acks[key] = MigrationCoverageAck(
        _version(entry['version']),
        _coverage(entry['outcome']),
      );
    }
    for (final entry in _rows(value['attempts'])) {
      final sources = <MigrationSourceKey, MigrationCoverage?>{};
      for (final source in _rows(entry['sources'])) {
        final key = _sourceKey(source);
        if (sources.containsKey(key)) {
          throw const FormatException('Duplicate migration attempt source');
        }
        sources[key] = source['coverage'] == null
            ? null
            : _coverage(source['coverage']);
      }
      final attempt = SurpriseMigrationAttempt.encoded(
        id: _string(entry['id']),
        kind: _enum(MigrationAttemptKind.values, entry['kind']),
        version: _version(entry['version']),
        bytes: _bytes(entry['bytes']),
        sources: sources,
        result: _enum(MigrationAttemptResult.values, entry['result']),
      );
      if (journal._attempts.containsKey(attempt.id) ||
          sources.keys.any(
            (key) =>
                !journal._originals.containsKey(key) &&
                !journal._acks.containsKey(key),
          )) {
        throw const FormatException('Invalid pending migration attempt');
      }
      journal._reserve(attempt.bytes.length);
      journal._attempts[attempt.id] = attempt;
      journal._pendingBytes += attempt.bytes.length;
    }
    return journal;
  }

  /// Clone mutable indexes for a recovery transaction. The payloads are
  /// already validated and their byte buffers are owned by the journal.
  SurpriseMigrationJournal copyFor(SyncIdentityV2 identity) {
    if (identity.listId != this.identity.listId ||
        identity.syncId != this.identity.syncId ||
        identity.deviceId != this.identity.deviceId) {
      throw const FormatException('Unexpected surprise migration journal');
    }
    return SurpriseMigrationJournal(identity)
      .._originals.addAll(_originals)
      .._sealedSources.addAll(_sealedSources)
      .._acks.addAll(_acks)
      .._attempts.addAll(_attempts)
      .._lateSources.addAll(_lateSources)
      .._pendingBytes = _pendingBytes
      .._inventory = _inventory
      .._privacyCredential = _privacyCredential
      .._previousMode = _previousMode
      .._fullInstalled = _fullInstalled
      .._plannedMetadata = _plannedMetadata;
  }

  final SyncIdentityV2 identity;
  final _originals = <MigrationSourceKey, Uint8List>{};
  final _sealedSources = <MigrationSourceKey, Uint8List>{};
  int _pendingBytes = 0;

  void _reserve(int length) {
    if (_pendingBytes + length > _maxPendingBytes) {
      throw const EnvelopeTooLargeException('Migration journal is full');
    }
  }

  Uint8List? sealedSource(MigrationSourceKey key) => _sealedSources[key];

  int get remainingPendingBytes => _maxPendingBytes - _pendingBytes;

  Set<MigrationSourceKey> get pinnedSources => {
    ..._lateSources.keys,
    for (final attempt in _attempts.values) ...attempt.sources.keys,
  };

  /// The caller proved these observations are covered by a confirmed slot.
  void discardSupersededObservations(Set<MigrationSourceKey> keys) {
    final pinned = pinnedSources;
    for (final key in keys.difference(pinned)) {
      _forgetSource(key);
    }
  }

  void _forgetSource(MigrationSourceKey key) {
    _pendingBytes -=
        (_originals.remove(key)?.length ?? 0) +
        (_sealedSources.remove(key)?.length ?? 0);
    _lateSources.remove(key);
  }

  /// Drop legacy contents that the new self must no longer hold.
  void purgePerson(String person) {
    final inventory = _inventory?.inventory;
    final removed = <MigrationSourceKey>{
      for (final entry in inventory?.entries ?? const <LegacyInventoryEntry>[])
        if (entry.personId == person)
          (
            sourceId: legacyMigrationDigest(inventory!.descriptor(entry)),
            revision: entry.revision,
            sha256: entry.sha256,
          ),
      for (final entry in _lateSources.entries)
        if (entry.value['personId'] == person) entry.key,
      for (final entry in _originals.entries)
        if (_isPersonOriginal(entry.value, person)) entry.key,
      for (final entry in _sealedSources.entries)
        if (_isPersonSlot(entry.value, person)) entry.key,
    };
    _attempts.removeWhere((_, attempt) {
      if (attempt.kind == MigrationAttemptKind.contribution &&
          !attempt.sources.keys.any(removed.contains)) {
        return false;
      }
      _pendingBytes -= attempt.bytes.length;
      return true;
    });
    for (final key in removed) {
      _forgetSource(key);
    }
    _plannedMetadata = null;
  }

  static bool _isPersonOriginal(Uint8List bytes, String person) {
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      return false;
    }
    if (json is! Map) return false;
    if (json['descriptor'] case final Map descriptor) {
      return descriptor['personId'] == person;
    }
    // Older staged copies may outlive their inventory entry.
    if (json['c'] case final Map collections) {
      return collections.values.whereType<Map>().any(
        (rows) => rows.values.whereType<Map>().any((fields) {
          final recipient = fields['recipientId'];
          return recipient is List &&
              recipient.isNotEmpty &&
              recipient.first == person;
        }),
      );
    }
    return false;
  }

  static bool _isPersonSlot(Uint8List bytes, String person) {
    try {
      return SealedSlot.parse(bytes).header.personId == person;
    } on ProtectedEnvelopeException {
      return true;
    }
  }

  /// Accepts the same owned buffer that was verified against [key] in the
  /// observation task. File decoding verifies the hash again.
  void retainVerifiedSealedSource(MigrationSourceKey key, Uint8List bytes) {
    if (_acks.containsKey(key) || _sealedSources.containsKey(key)) return;
    _reserve(bytes.length);
    _sealedSources[key] = bytes.asUnmodifiableView();
    _pendingBytes += bytes.length;
  }

  void _readSealedSource(MigrationSourceKey key, Uint8List bytes) {
    if (sha256Hex(bytes) != key.sha256) {
      throw const FormatException('Sealed source does not match the manifest');
    }
    retainVerifiedSealedSource(key, bytes);
  }

  final _acks = <MigrationSourceKey, MigrationCoverageAck>{};
  final _attempts = <String, SurpriseMigrationAttempt>{};
  SignedLegacyInventory? _inventory;
  String? _privacyCredential;
  final _lateSources = <MigrationSourceKey, Map<String, Object?>>{};
  CommonKeyMode? _previousMode;
  bool _fullInstalled = false;
  Map<String, Object?>? _plannedMetadata;

  void planMetadata(Map<String, Object?>? operation) {
    _plannedMetadata = operation == null ? null : Map.unmodifiable(operation);
  }

  bool get hasPlannedMetadata => _plannedMetadata != null;
  bool get fullInstalled => _fullInstalled;
  void markFullInstalled() => _fullInstalled = true;

  SignedLegacyInventory? get inventory => _inventory;

  /// Older clients recorded the authenticated mode here. FamilyStore adopts
  /// it into the generation's mode marker before rewriting the journal.
  CommonKeyMode? get previousMode => _previousMode;
  bool privacyAccepted(String credential) => _privacyCredential == credential;

  void acceptPrivacy(String credential) {
    if (!isFamilyHash(credential)) {
      throw const FormatException('Invalid credential digest');
    }
    _privacyCredential = credential;
  }

  Map<MigrationSourceKey, Map<String, Object?>> get lateSources =>
      Map.unmodifiable(_lateSources);
  bool hasLateSource(MigrationSourceKey key) => _lateSources.containsKey(key);

  void retainLateSource(
    MigrationSourceKey key,
    Map<String, Object?> descriptor,
    List<int> bytes,
  ) {
    if (_acks.containsKey(key)) return;
    retainOriginal(key, bytes);
    markLateSource(key, descriptor);
  }

  void markLateSource(MigrationSourceKey key, Map<String, Object?> descriptor) {
    if (_acks.containsKey(key)) return;
    if (!_originals.containsKey(key)) {
      throw StateError('Missing original for a late source');
    }
    _lateSources[key] = Map.unmodifiable(descriptor);
  }

  Map<MigrationSourceKey, Uint8List> get originals =>
      Map.unmodifiable(_originals);
  Uint8List? original(MigrationSourceKey key) => _originals[key];
  bool hasOriginal(MigrationSourceKey key) => _originals.containsKey(key);
  bool hasAcknowledgement(MigrationSourceKey key) => _acks.containsKey(key);
  Map<MigrationSourceKey, MigrationCoverageAck> get acknowledgements =>
      Map.unmodifiable(_acks);
  Map<String, SurpriseMigrationAttempt> get attempts =>
      Map.unmodifiable(_attempts);

  /// Stores the complete signed baseline for re-reading or resending after
  /// an uncertain response. A new baseline must advance the device revision.
  void stageInventory(SignedLegacyInventory signed) {
    final next = signed.inventory;
    if (next.listId != identity.listId ||
        next.syncId != identity.syncId ||
        next.owner != identity.deviceId) {
      throw StateError('Inventory belongs to another device or generation');
    }
    final previous = _inventory;
    if (previous != null && previous.inventory.revision >= next.revision) {
      if (legacyMigrationDigest(previous.toJson()) ==
          legacyMigrationDigest(signed.toJson())) {
        return;
      }
      throw StateError('Migration inventory revision must increase');
    }
    _inventory = signed;
    if (previous != null) {
      final retained = {
        for (final entry in next.entries)
          legacyMigrationDigest(next.descriptor(entry)),
      };
      final originals = _originals.keys.map((key) => key.sourceId).toSet();
      final pinned = pinnedSources;
      for (final entry in previous.inventory.entries) {
        if (entry.kind != 'scopeCopy' ||
            !originals.contains(entry.originSourceId)) {
          continue;
        }
        final sourceId = legacyMigrationDigest(previous.inventory.descriptor(entry));
        final key = (
          sourceId: sourceId,
          revision: entry.revision,
          sha256: entry.sha256,
        );
        if (!retained.contains(sourceId) && !pinned.contains(key)) {
          _forgetSource(key);
        }
      }
    }
  }

  void retainOriginal(MigrationSourceKey key, List<int> bytes) =>
      _retainOriginal(key, bytes, owned: false);

  /// Takes ownership of bytes that were encoded for this journal.
  void retainEncodedOriginal(MigrationSourceKey key, Uint8List bytes) =>
      _retainOriginal(key, bytes, owned: true);

  void _retainOriginal(
    MigrationSourceKey key,
    List<int> bytes, {
    required bool owned,
  }) {
    _sourceKey(_sourceJson(key));
    if (_acks.containsKey(key)) return;
    final old = _originals[key];
    if (old != null) {
      if (!constantTimeEquals(old, bytes)) {
        throw StateError('Conflicting migration original');
      }
      return;
    }
    _reserve(bytes.length);
    _originals[key] = (owned ? bytes as Uint8List : Uint8List.fromList(bytes))
        .asUnmodifiableView();
    _pendingBytes += bytes.length;
  }

  /// Persist originals and the operation together in the same store update.
  void prepareAttempt(SurpriseMigrationAttempt attempt) {
    final old = _attempts[attempt.id];
    if (old != null) {
      if (old.kind != attempt.kind ||
          old.version != attempt.version ||
          !constantTimeEquals(old.bytes, attempt.bytes) ||
          old.sources.length != attempt.sources.length ||
          old.sources.entries.any(
            (e) =>
                !attempt.sources.containsKey(e.key) ||
                attempt.sources[e.key] != e.value,
          )) {
        throw StateError('Conflicting migration attempt');
      }
      return;
    }
    if (attempt.result != MigrationAttemptResult.pending ||
        attempt.sources.keys.any(
          (key) =>
              !_originals.containsKey(key) &&
              (attempt.kind == MigrationAttemptKind.contribution ||
                  !_acks.containsKey(key)),
        )) {
      throw StateError('Missing original for migration attempt');
    }
    _reserve(attempt.bytes.length);
    _attempts[attempt.id] = attempt;
    _pendingBytes += attempt.bytes.length;
  }

  /// A later authenticated legacy snapshot rules out a successful earlier
  /// cut. Its request cannot be reused with the new ETag.
  void discardOlderCuts(int legacyVersion) {
    _attempts.removeWhere((_, attempt) {
      if (attempt.kind != MigrationAttemptKind.cutover ||
          attempt.version >= legacyVersion) {
        return false;
      }
      _pendingBytes -= attempt.bytes.length;
      return true;
    });
  }

  /// Obsolete request buffers can no longer be sent under a fresh manifest.
  void discardObsoleteContributions(Set<String> attempts) {
    _attempts.removeWhere((id, attempt) {
      if (attempt.kind != MigrationAttemptKind.contribution ||
          !attempts.contains(id)) {
        return false;
      }
      _pendingBytes -= attempt.bytes.length;
      return true;
    });
  }

  /// An authenticated newer version makes these conditional requests
  /// unusable. Keep every unresolved source for the new candidate.
  void discardOlderFullWrites(int confirmedVersion) {
    _attempts.removeWhere((_, attempt) {
      if (attempt.kind != MigrationAttemptKind.fullWrite ||
          attempt.version >= confirmedVersion) {
        return false;
      }
      _pendingBytes -= attempt.bytes.length;
      return true;
    });
  }

  /// The caller verified that the replacement covers these candidates at the
  /// same ETag. Release their request buffers while keeping pending originals.
  void replaceFullWrites(
    SurpriseMigrationAttempt replacement,
    Set<String> coveredAttempts,
  ) {
    discardCoveredFullWrites(
      replacement.version,
      {...coveredAttempts}..remove(replacement.id),
    );
    prepareAttempt(replacement);
  }

  void discardCoveredFullWrites(int version, Set<String> coveredAttempts) {
    _attempts.removeWhere((id, attempt) {
      if (attempt.kind != MigrationAttemptKind.fullWrite ||
          attempt.version != version ||
          !coveredAttempts.contains(id)) {
        return false;
      }
      _pendingBytes -= attempt.bytes.length;
      return true;
    });
  }

  /// An uploaded contribution remains available for coverage reconciliation.
  /// Mark an obsolete request or stale cut as superseded after rereading.
  void recordAttemptResult(String id, MigrationAttemptResult result) {
    final attempt = _attempts[id];
    if (attempt == null ||
        result == MigrationAttemptResult.pending ||
        (attempt.result == MigrationAttemptResult.superseded &&
            result != attempt.result)) {
      throw StateError('Invalid migration attempt result');
    }
    if (attempt.result != result) _attempts[id] = attempt._withResult(result);
  }

  /// Call only after opening the confirmed common and verifying coverage, or
  /// after authenticating the exact inbox rejection at [confirmedVersion].
  /// A [newlyObserved] source can be acknowledged before storing its original.
  void acknowledge(
    MigrationSourceKey key, {
    required int confirmedVersion,
    required MigrationCoverage outcome,
    bool newlyObserved = false,
  }) {
    _version(confirmedVersion);
    if (_acks.containsKey(key)) return;
    final original = _originals.remove(key);
    if (original == null && !newlyObserved) {
      throw StateError('Missing migration original for acknowledgement');
    }
    if (original == null) _sourceKey(_sourceJson(key));
    _pendingBytes -=
        (original?.length ?? 0) + (_sealedSources.remove(key)?.length ?? 0);
    _lateSources.remove(key);
    _acks[key] = MigrationCoverageAck(confirmedVersion, outcome);
    _attempts.removeWhere((_, attempt) {
      if (attempt.kind != MigrationAttemptKind.contribution ||
          !attempt.sources.containsKey(key)) {
        return false;
      }
      _pendingBytes -= attempt.bytes.length;
      return true;
    });
  }

  /// Call after opening the confirmed RG 4. Inbox rejections can acknowledge
  /// individual sources before the cut itself is confirmed.
  void confirmCut(String id, {required int confirmedVersion}) {
    _version(confirmedVersion);
    final attempt = _attempts[id];
    if (attempt == null) return;
    if (attempt.kind == MigrationAttemptKind.contribution ||
        confirmedVersion <= attempt.version ||
        !attempt.sources.keys.every(_acks.containsKey)) {
      throw StateError('Cutover coverage is still pending');
    }
    _attempts.remove(id);
    _pendingBytes -= attempt.bytes.length;
  }

  Map<String, Object?> _jsonFields() => {
    'v': 1,
    'listId': identity.listId,
    'syncId': identity.syncId,
    'deviceId': identity.deviceId,
    if (_inventory != null) 'inventory': _inventory!.toJson(),
    if (_fullInstalled) 'fullInstalled': true,
    'privacyCredential': ?_privacyCredential,
    'plannedMetadata': ?_plannedMetadata,
  };

  Map<String, Iterable<Map<String, Object?>>> _jsonRows() => {
    'originals': _originals.entries.map(
      (entry) => {
        ..._sourceJson(entry.key),
        'bytes': encodeBase64Url(entry.value),
      },
    ),
    if (_sealedSources.isNotEmpty)
      'sealedSources': _sealedSources.entries.map(
        (entry) => {
          ..._sourceJson(entry.key),
          'bytes': encodeBase64Url(entry.value),
        },
      ),
    if (_lateSources.isNotEmpty)
      'lateSources': _lateSources.entries.map(
        (entry) => {..._sourceJson(entry.key), 'descriptor': entry.value},
      ),
    'attempts': _attempts.values.map((attempt) => attempt._toJson()),
    'acknowledgements': _acks.entries.map(
      (entry) => {
        ..._sourceJson(entry.key),
        'version': entry.value.confirmedVersion,
        'outcome': entry.value.outcome.name,
      },
    ),
  };

  Map<String, Object?> toJson() => {
    ..._jsonFields(),
    for (final entry in _jsonRows().entries) entry.key: entry.value.toList(),
  };

  /// Encodes each row separately so the base64 strings for all pending
  /// sources and attempts never have to coexist in a JSON object or string.
  Uint8List encode({required int maxBytes}) {
    final bytes = BytesBuilder(copy: false);
    void append(String text) {
      final chunk = utf8.encode(text);
      if (bytes.length + chunk.length > maxBytes) {
        throw const EnvelopeTooLargeException('Migration journal is full');
      }
      bytes.add(chunk);
    }

    final fields = jsonEncode(_jsonFields());
    append(fields.substring(0, fields.length - 1));
    for (final entry in _jsonRows().entries) {
      append(',${jsonEncode(entry.key)}:[');
      var first = true;
      for (final row in entry.value) {
        if (!first) append(',');
        append(jsonEncode(row));
        first = false;
      }
      append(']');
    }
    append('}');
    return bytes.takeBytes();
  }
}

Map<String, Object?> _sourceJson(MigrationSourceKey key) => {
  'sourceId': key.sourceId,
  'revision': key.revision,
  'sha256': key.sha256,
};

MigrationSourceKey _sourceKey(Map value) {
  final id = value['sourceId'];
  final hash = value['sha256'];
  if (!isFamilyHash(id) || !isFamilyHash(hash)) {
    throw const FormatException('Invalid surprise migration source');
  }
  return (
    sourceId: id as String,
    revision: _version(value['revision']),
    sha256: hash as String,
  );
}

int _version(Object? value) {
  if (isJsonInt(value)) return value as int;
  throw const FormatException('Invalid surprise migration version');
}

String _string(Object? value) {
  if (value is String) return value;
  throw const FormatException('Invalid surprise migration string');
}

Uint8List _bytes(Object? value) {
  // An empty original can still attest a durable empty source.
  if (value == '') return Uint8List(0);
  return decodeCanonicalBase64Url(_string(value)) ??
      (throw const FormatException('Invalid surprise migration bytes'));
}

Iterable<Map> _rows(Object? value) {
  if (value is! List || value.any((row) => row is! Map)) {
    throw const FormatException('Invalid surprise migration rows');
  }
  return value.cast<Map>();
}

T _enum<T extends Enum>(List<T> values, Object? name) {
  for (final value in values) {
    if (value.name == name) return value;
  }
  throw const FormatException('Invalid surprise migration state');
}

MigrationCoverage _coverage(Object? value) =>
    _enum(MigrationCoverage.values, value);
