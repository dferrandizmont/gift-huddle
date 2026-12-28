import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/sync/envelope.dart' show decodeBase64Url, encodeBase64Url;
import 'family_store.dart' show FamilyIdentity;
import 'generation_storage.dart';
import 'storage.dart';
import 'storage_providers.dart';

class GiftDeleteIntent {
  const GiftDeleteIntent({
    required this.expiresAt,
    required this.recipientId,
    this.publishSalt,
    this.publishedId,
    this.commonCollection,
  });

  final DateTime expiresAt;
  final String recipientId;
  final String? publishSalt;
  final String? publishedId;
  final String? commonCollection;

  GiftDeleteIntent copyWith({DateTime? expiresAt, String? publishedId}) =>
      GiftDeleteIntent(
        expiresAt: expiresAt ?? this.expiresAt,
        recipientId: recipientId,
        publishSalt: publishSalt,
        publishedId: publishedId ?? this.publishedId,
        commonCollection: commonCollection,
      );
}

/// The journal might still contain valid intentions. Retry before using an
/// empty journal or replacing the on-disk copy.
class GiftDeleteJournalUnavailable implements Exception {
  const GiftDeleteJournalUnavailable();
}

final giftDeleteStoreProvider = Provider<GiftDeleteStore>(
  (ref) => GiftDeleteStore(
    ref.watch(activeGenerationSecretsProvider),
    ref.watch(activeGenerationFilesProvider),
  ),
);

/// Local intentions stay in the installed generation and never enter a sync
/// document. Publication metadata is encrypted with the rest of the journal.
class GiftDeleteStore {
  GiftDeleteStore(SecretStore secrets, FileStore files)
    : _secrets = GenerationSecretStore.active(secrets) as GenerationSecretStore,
      _files = GenerationFileStore.active(files, secrets);

  final GenerationSecretStore _secrets;
  final FileStore _files;
  static final _aes = AesGcm.with256bits();

  String _name(FamilyIdentity identity) {
    final scope = utf8.encode(jsonEncode([identity.listId, identity.node]));
    final hash = const DartSha256().hashSync(scope);
    return 'family.giftDeletes.${encodeBase64Url(hash.bytes)}';
  }

  Future<Map<String, GiftDeleteIntent>> read(FamilyIdentity identity) =>
      _secrets.inGeneration(() async {
        final name = _name(identity);
        final bytes = await _readBytes(name);
        if (bytes == null) return {};
        return _decode(name, bytes, await _readKey());
      });

  Future<Uint8List?> _readBytes(String name) async {
    try {
      return await _files.read(name);
    } on Object {
      throw const GiftDeleteJournalUnavailable();
    }
  }

  // Use the device-local document key, so clearing the family also erases
  // access to any journal left by an interrupted reset.
  Future<SecretKey> _readKey() async {
    try {
      final raw = await _secrets.read('family.localKey');
      if (raw != null) {
        final bytes = decodeBase64Url(raw);
        if (bytes.length == 32) return SecretKey(bytes);
      }
    } on Object {
      // The key store could not supply a usable key.
    }
    throw const GiftDeleteJournalUnavailable();
  }

  Future<Map<String, GiftDeleteIntent>> _decode(
    String name,
    Uint8List bytes,
    SecretKey key,
  ) async {
    if (bytes.length >= 28) {
      try {
        final plain = await _aes.decrypt(
          SecretBox.fromConcatenation(bytes, nonceLength: 12, macLength: 16),
          secretKey: key,
          aad: utf8.encode(name),
        );
        final json = jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
        return json.map((id, raw) {
          final item = raw as List;
          if (item.length < 2 || item.length > 5) {
            throw const FormatException('invalid gift deletion intent');
          }
          return MapEntry(
            id,
            GiftDeleteIntent(
              expiresAt: DateTime.fromMillisecondsSinceEpoch(item[0] as int),
              recipientId: item[1] as String,
              publishSalt: item.length > 2 ? item[2] as String? : null,
              publishedId: item.length > 3 ? item[3] as String? : null,
              commonCollection: item.length > 4 ? item[4] as String? : null,
            ),
          );
        });
      } on SecretBoxAuthenticationError {
        // The key was readable and the ciphertext failed authentication.
      } on FormatException {
        // The decrypted payload has an invalid format.
      } on TypeError {
        // The decrypted payload has an invalid schema.
      } on ArgumentError {
        // The deadline is outside the supported DateTime range.
      } on Object {
        throw const GiftDeleteJournalUnavailable();
      }
    }
    try {
      await _files.delete(name);
    } on Object {
      // Confirmed corruption does not prevent the family from opening.
    }
    return {};
  }

  Future<void> save(
    FamilyIdentity identity,
    Map<String, GiftDeleteIntent> intents,
  ) => _secrets.inGeneration(() async {
    final name = _name(identity);
    final previous = await _readBytes(name);
    final key = await _readKey();
    if (previous != null) await _decode(name, previous, key);
    final box = await _aes.encrypt(
      utf8.encode(
        jsonEncode({
          for (final entry in intents.entries)
            entry.key: [
              entry.value.expiresAt.millisecondsSinceEpoch,
              entry.value.recipientId,
              if (entry.value.publishSalt != null ||
                  entry.value.publishedId != null ||
                  entry.value.commonCollection != null)
                entry.value.publishSalt,
              if (entry.value.publishedId != null ||
                  entry.value.commonCollection != null)
                entry.value.publishedId,
              if (entry.value.commonCollection != null)
                entry.value.commonCollection,
            ],
        }),
      ),
      secretKey: key,
      aad: utf8.encode(name),
    );
    await _files.writeAtomic(name, box.concatenation());
  });

  Future<void> clear(FamilyIdentity identity) => _files.delete(_name(identity));
}
