/// Signed migration inventories and sealed contributions (ADR 0011).
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:cryptography/cryptography.dart';

import 'common_envelope_v4.dart' show CommonKeyMode;
import 'device_keys.dart';
import 'device_registry.dart' show DeviceRecord;
import 'envelope.dart';
import 'family_candidate.dart';
import 'family_doc.dart' show canonicalJsonOf;
import 'hkdf.dart';

const kLegacyInventoryBytes = 256 * 1024;
const kLegacyContributionAadBytes = 1024;
const _sourceDomain = 'gift-huddle-legacy-source-v1';
const _inventoryDomain = 'gift-huddle-legacy-inventory-v1';
final _sourcePrefix = [...utf8.encode(_sourceDomain), 0];
final _aes = AesGcm.with256bits();

String legacyMigrationDigest(Object? value) =>
    sha256Hex(utf8.encode(canonicalJsonOf(value)));

Map<String, Object?> _jsonObject(Object? value) {
  if (value is! Map<String, Object?>) {
    throw const FormatException('Expected a migration JSON object');
  }
  return value;
}

bool _sameFields(Map<String, Object?> a, Map<String, Object?> b) =>
    canonicalJsonOf(a) == canonicalJsonOf(b);

String _text(Object? value) {
  if (value is String) return value;
  throw const FormatException('Expected migration text');
}

int _revision(Object? value) {
  if (isJsonInt(value)) return value as int;
  throw const FormatException('Invalid migration revision');
}

Uint8List _binary(Object? value, {int? length}) =>
    decodeCanonicalBase64Url(_text(value), length: length) ??
    (throw const FormatException('Invalid migration base64url'));

final class LegacyInventoryEntry {
  LegacyInventoryEntry({
    required this.id,
    required this.kind,
    required this.personId,
    required this.revision,
    required this.sha256,
    this.originSourceId,
  }) {
    if (!kSyncIdPattern.hasMatch(id) ||
        !kSyncIdPattern.hasMatch(personId) ||
        !const {'edit', 'scopeCopy', 'overflow', 'webQueue'}.contains(kind) ||
        !isJsonInt(revision) ||
        !isFamilyHash(sha256) ||
        (originSourceId != null && !isFamilyHash(originSourceId!))) {
      throw const FormatException('Invalid legacy inventory entry');
    }
  }

  factory LegacyInventoryEntry.fromJson(Object? value) {
    final json = _jsonObject(value);
    final entry = LegacyInventoryEntry(
      id: _text(json['id']),
      kind: _text(json['kind']),
      personId: _text(json['personId']),
      revision: _revision(json['revision']),
      sha256: _text(json['sha256']),
      originSourceId: json.containsKey('originSourceId')
          ? _text(json['originSourceId'])
          : null,
    );
    if (!_sameFields(json, entry.toJson())) {
      throw const FormatException('Invalid legacy inventory entry fields');
    }
    return entry;
  }

  final String id;
  final String kind;
  final String personId;
  final int revision;
  final String sha256;
  final String? originSourceId;

  Map<String, Object?> toJson() => {
    'id': id,
    'kind': kind,
    'personId': personId,
    'revision': revision,
    'sha256': sha256,
    'originSourceId': ?originSourceId,
  };
}

final class LegacyInventory {
  LegacyInventory({
    required this.listId,
    required this.syncId,
    required this.owner,
    required this.ownerRecord,
    required this.revision,
    required Iterable<LegacyInventoryEntry> entries,
  }) : entries = List.unmodifiable(entries) {
    if (!kSyncIdPattern.hasMatch(listId) ||
        decodeCanonicalBase64Url(syncId, length: 16) == null ||
        !kSyncIdPattern.hasMatch(owner) ||
        !isRecordDigest(ownerRecord) ||
        !isJsonInt(revision) ||
        this.entries.map((e) => e.id).toSet().length != this.entries.length) {
      throw const FormatException('Invalid legacy inventory');
    }
  }

  factory LegacyInventory.fromJson(Object? value) {
    final json = _jsonObject(value);
    final entries = json['entries'];
    if (entries is! List) {
      throw const FormatException('Invalid legacy inventory entries');
    }
    final inventory = LegacyInventory(
      listId: _text(json['listId']),
      syncId: _text(json['syncId']),
      owner: _text(json['owner']),
      ownerRecord: _text(json['ownerRecord']),
      revision: _revision(json['revision']),
      entries: entries.map(LegacyInventoryEntry.fromJson),
    );
    if (!_sameFields(json, inventory.toJson())) {
      throw const FormatException('Invalid legacy inventory fields');
    }
    return inventory;
  }

  final String listId;
  final String syncId;
  final String owner;
  final String ownerRecord;
  final int revision;
  final List<LegacyInventoryEntry> entries;

  Map<String, Object?> toJson() => {
    'v': 1,
    'listId': listId,
    'syncId': syncId,
    'owner': owner,
    'ownerRecord': ownerRecord,
    'revision': revision,
    'entries': entries.map((entry) => entry.toJson()).toList(),
  };

  Map<String, Object?> descriptor(LegacyInventoryEntry entry) => {
    'listId': listId,
    'syncId': syncId,
    'owner': owner,
    'ownerRecord': ownerRecord,
    ...entry.toJson(),
  };

  List<int> get _message =>
      utf8.encode('$_inventoryDomain\u0000${canonicalJsonOf(toJson())}');

  bool _matches(DeviceRecord record) =>
      record.listId == listId &&
      record.deviceId == owner &&
      record.digest == ownerRecord;
}

final class SignedLegacyInventory {
  SignedLegacyInventory._(this.inventory, this._signature);

  factory SignedLegacyInventory.fromJson(Object? value) {
    final json = _jsonObject(value);
    if (json.length != 2) {
      throw const FormatException('Invalid signed legacy inventory');
    }
    return SignedLegacyInventory._(
      LegacyInventory.fromJson(json['inventory']),
      _binary(json['sig'], length: 64),
    );
  }

  final LegacyInventory inventory;
  final Uint8List _signature;

  static Future<SignedLegacyInventory> sign(
    LegacyInventory inventory, {
    required DeviceRecord record,
    required DeviceKeys signer,
  }) async {
    if (!inventory._matches(record) ||
        !constantTimeEquals(record.keys.signing, signer.publicKeys.signing)) {
      throw const EnvelopeAuthException('Inventory signer does not match');
    }
    final result = SignedLegacyInventory._(
      inventory,
      await signer.sign(inventory._message),
    );
    if (utf8.encode(canonicalJsonOf(result.toJson())).length >
        kLegacyInventoryBytes) {
      throw const EnvelopeTooLargeException('Legacy inventory too large');
    }
    return result;
  }

  /// The calling client supplies the record validated against its registry.
  Future<bool> verify(DeviceRecord record) async =>
      inventory._matches(record) &&
      await verifyDeviceSignature(
        message: inventory._message,
        signature: _signature,
        signingPublicKey: record.keys.signing,
      );

  Map<String, Object?> toJson() => {
    'inventory': inventory.toJson(),
    'sig': encodeBase64Url(_signature),
  };
}

final class LegacyContributionHeader {
  LegacyContributionHeader({
    required this.listId,
    required this.syncId,
    required this.requestId,
    required this.sourceId,
    required this.sourceRevision,
    required this.sourceSha256,
    required this.from,
    required this.fromRecord,
    required this.mode,
    this.kid,
  }) {
    if (!kSyncIdPattern.hasMatch(listId) ||
        decodeCanonicalBase64Url(syncId, length: 16) == null ||
        decodeCanonicalBase64Url(requestId, length: 16) == null ||
        !isFamilyHash(sourceId) ||
        !isJsonInt(sourceRevision) ||
        !isFamilyHash(sourceSha256) ||
        !kSyncIdPattern.hasMatch(from) ||
        !isRecordDigest(fromRecord) ||
        (mode == CommonKeyMode.simple
            ? kid != null
            : kid == null || !isFamilyHash(kid!))) {
      throw const FormatException('Invalid legacy contribution header');
    }
  }

  factory LegacyContributionHeader._parse(Uint8List bytes) {
    final text = utf8.decode(bytes);
    final json = _jsonObject(jsonDecode(text));
    final mode = switch (json['m']) {
      0 => CommonKeyMode.simple,
      1 => CommonKeyMode.epoch,
      _ => throw const FormatException('Invalid contribution key mode'),
    };
    final header = LegacyContributionHeader(
      listId: _text(json['l']),
      syncId: _text(json['sid']),
      requestId: _text(json['requestId']),
      sourceId: _text(json['sourceId']),
      sourceRevision: _revision(json['sourceRevision']),
      sourceSha256: _text(json['sourceSha256']),
      from: _text(json['from']),
      fromRecord: _text(json['fromRecord']),
      mode: mode,
      kid: json['kid'] == null ? null : _text(json['kid']),
    );
    if (canonicalJsonOf(header.toJson()) != text) {
      throw const FormatException('Noncanonical legacy contribution AAD');
    }
    return header;
  }

  final String listId;
  final String syncId;
  final String requestId;
  final String sourceId;
  final int sourceRevision;
  final String sourceSha256;
  final String from;
  final String fromRecord;
  final CommonKeyMode mode;
  final String? kid;

  Map<String, Object?> toJson() => {
    'l': listId,
    'sid': syncId,
    'requestId': requestId,
    'sourceId': sourceId,
    'sourceRevision': sourceRevision,
    'sourceSha256': sourceSha256,
    'from': from,
    'fromRecord': fromRecord,
    'm': mode.wireValue,
    'kid': kid,
    'v': 1,
  };

  bool _matches(DeviceRecord record) =>
      record.listId == listId &&
      record.deviceId == from &&
      record.digest == fromRecord;

  Future<SecretKey> _key(List<int> secret) {
    if (secret.length != 32) {
      throw const FormatException('Invalid contribution secret length');
    }
    return hkdfSha256(
      secretKey: SecretKey(secret),
      info: [..._sourcePrefix, ...ascii.encode(kid ?? '')],
    );
  }
}

/// Exact source material. The engine validates the provenance and the outcome
/// against the manifest and signed records after opening it.
final class LegacyContributionPayload {
  const LegacyContributionPayload({
    required this.descriptor,
    required this.records,
    required this.provenance,
    required this.seen,
    this.inboxOutcome,
  });

  factory LegacyContributionPayload._parse(Object? value) {
    final json = _jsonObject(value);
    final provenance = json['provenance'];
    if (provenance is! List) {
      throw const FormatException('Invalid contribution provenance');
    }
    final payload = LegacyContributionPayload(
      descriptor: _jsonObject(json['descriptor']),
      records: _jsonObject(json['records']),
      provenance: provenance.map(_jsonObject).toList(),
      seen: _jsonObject(json['seen']),
      inboxOutcome: json.containsKey('inboxOutcome')
          ? _jsonObject(json['inboxOutcome'])
          : null,
    );
    if (!_sameFields(json, payload.toJson())) {
      throw const FormatException('Invalid legacy contribution fields');
    }
    return payload;
  }

  final Map<String, Object?> descriptor;
  final Map<String, Object?> records;
  final List<Map<String, Object?>> provenance;
  final Map<String, Object?> seen;
  final Map<String, Object?>? inboxOutcome;

  Map<String, Object?> toJson() => {
    'descriptor': descriptor,
    'records': records,
    'provenance': provenance,
    'seen': seen,
    'inboxOutcome': ?inboxOutcome,
  };

  void _check(LegacyContributionHeader expected) {
    if (descriptor['listId'] != expected.listId ||
        descriptor['syncId'] != expected.syncId ||
        descriptor['revision'] != expected.sourceRevision ||
        descriptor['sha256'] != expected.sourceSha256 ||
        legacyMigrationDigest(descriptor) != expected.sourceId) {
      throw const EnvelopeAuthException('Contribution source does not match');
    }
  }
}

final class LegacyContributionEnvelope {
  LegacyContributionEnvelope._(this._aad, this._nonce, this._ct, this._sig) {
    if (_aad.length > kLegacyContributionAadBytes ||
        _aad.length + _nonce.length + _ct.length + _sig.length >
            kMaxEnvelopeBytes) {
      throw const EnvelopeTooLargeException('Legacy contribution too large');
    }
    if (_ct.length <= 16) {
      throw const FormatException('Missing legacy contribution ciphertext');
    }
  }

  factory LegacyContributionEnvelope.fromJson(Object? value) {
    final json = _jsonObject(value);
    if (json.length != 4) {
      throw const FormatException('Invalid legacy contribution envelope');
    }
    if (_text(json['aad']).length * 3 ~/ 4 > kLegacyContributionAadBytes ||
        (_text(json['aad']).length * 3 ~/ 4) +
                (_text(json['ct']).length * 3 ~/ 4) +
                12 +
                64 >
            kMaxEnvelopeBytes) {
      throw const EnvelopeTooLargeException('Legacy contribution too large');
    }
    final envelope = LegacyContributionEnvelope._(
      _binary(json['aad']),
      _binary(json['nonce'], length: 12),
      _binary(json['ct']),
      _binary(json['sig'], length: 64),
    );
    // Validate the canonical AAD before exposing the transport object.
    envelope.header;
    return envelope;
  }

  final Uint8List _aad;
  final Uint8List _nonce;
  final Uint8List _ct;
  final Uint8List _sig;

  /// Unauthenticated until [open] succeeds.
  late final LegacyContributionHeader header = LegacyContributionHeader._parse(
    _aad,
  );
  late final String sha256 = legacyMigrationDigest(toJson());

  Map<String, Object?> toJson() => {
    'aad': encodeBase64Url(_aad),
    'nonce': encodeBase64Url(_nonce),
    'ct': encodeBase64Url(_ct),
    'sig': encodeBase64Url(_sig),
  };

  static List<int> _message(List<int> aad, List<int> nonce, List<int> ct) =>
      (BytesBuilder(copy: false)
            ..add(_sourcePrefix)
            ..add(aad)
            ..add(nonce)
            ..add(ct))
          .takeBytes();

  static Future<LegacyContributionEnvelope> seal({
    required LegacyContributionHeader header,
    required LegacyContributionPayload payload,
    required List<int> commonSecret,
    required DeviceRecord record,
    required DeviceKeys signer,
  }) async {
    if (!header._matches(record) ||
        !constantTimeEquals(record.keys.signing, signer.publicKeys.signing)) {
      throw const EnvelopeAuthException('Contribution signer does not match');
    }
    payload._check(header);
    final aad = Uint8List.fromList(
      utf8.encode(canonicalJsonOf(header.toJson())),
    );
    final plain = utf8.encode(canonicalJsonOf(payload.toJson()));
    if (aad.length > kLegacyContributionAadBytes ||
        plain.length > kMaxPlainBytes) {
      throw const EnvelopeTooLargeException('Legacy contribution too large');
    }
    final compressed = Deflate(plain).getBytes();
    if (aad.length + 12 + compressed.length + 16 + 64 > kMaxEnvelopeBytes) {
      throw const EnvelopeTooLargeException('Legacy contribution too large');
    }
    final box = await _aes.encrypt(
      compressed,
      secretKey: await header._key(commonSecret),
      aad: aad,
    );
    final nonce = Uint8List.fromList(box.nonce);
    final ct = Uint8List.fromList([...box.cipherText, ...box.mac.bytes]);
    final sig = await signer.sign(_message(aad, nonce, ct));
    return LegacyContributionEnvelope._(aad, nonce, ct, sig);
  }

  /// [expected] and [record] come from the verified request and registry.
  /// [commonSecret] belongs to the validated mode and candidate in [expected].
  Future<LegacyContributionPayload> open({
    required LegacyContributionHeader expected,
    required DeviceRecord record,
    required List<int> commonSecret,
  }) async {
    if (!expected._matches(record) ||
        !_sameFields(header.toJson(), expected.toJson()) ||
        !await verifyDeviceSignature(
          message: _message(_aad, _nonce, _ct),
          signature: _sig,
          signingPublicKey: record.keys.signing,
        )) {
      throw const EnvelopeAuthException(
        'Invalid legacy contribution signature',
      );
    }
    final end = _ct.length - 16;
    final List<int> compressed;
    try {
      compressed = await _aes.decrypt(
        SecretBox(
          Uint8List.sublistView(_ct, 0, end),
          nonce: _nonce,
          mac: Mac(Uint8List.sublistView(_ct, end)),
        ),
        secretKey: await expected._key(commonSecret),
        aad: _aad,
      );
    } on SecretBoxAuthenticationError {
      throw const EnvelopeAuthException('Legacy contribution cannot be opened');
    }
    final text = utf8.decode(inflateWithLimit(Uint8List.fromList(compressed)));
    final payload = LegacyContributionPayload._parse(jsonDecode(text));
    if (canonicalJsonOf(payload.toJson()) != text) {
      throw const FormatException('Noncanonical legacy contribution content');
    }
    payload._check(expected);
    return payload;
  }
}
