import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../../../core/sync/device_keys.dart' show secureRandomBytes;
import '../../../core/sync/envelope.dart' show decodeBase64Url, encodeBase64Url;
import 'generation_storage.dart' show rereadSecret;
import 'storage.dart';

const familyManifestFile = 'family.manifest';
const familyManifestKey = 'family.manifestKey';

/// The legacy manifest lives at the family root, outside its generations.
class FamilyManifest {
  FamilyManifest(this.listId)
    : localFamilyId = encodeBase64Url(secureRandomBytes(16)),
      alias = '';

  FamilyManifest.of({
    required this.localFamilyId,
    required this.listId,
    required this.alias,
  });

  FamilyManifest.fromJson(Map<String, Object?> json)
    : localFamilyId = json['localFamilyId'] as String,
      listId = json['listId'] as String,
      alias = json['alias'] as String {
    if (json['v'] != 1 ||
        localFamilyId.length != 22 ||
        decodeBase64Url(localFamilyId).length != 16 ||
        listId.isEmpty) {
      throw const FormatException('invalid family manifest');
    }
  }

  final String localFamilyId;
  final String listId;
  // An empty alias means the user has not selected a private name.
  final String alias;

  Map<String, Object?> toJson() => {
    'v': 1,
    'localFamilyId': localFamilyId,
    'listId': listId,
    'alias': alias,
  };
}

/// The key to write [file] again, or null for a new one. Only a key that is
/// really gone, or damaged, is replaced: with a new one over a key that the
/// store lists and does not answer, a cut before the file is written would
/// lose what is there. Throws `FamilyStoreUnavailable` then.
///
/// [replaceUnread] is for a repair that somebody asked for and that has
/// already proven everything that it writes.
Future<String?> metadataKeyToWrite(
  SecretStore secrets,
  FileStore files,
  String file,
  String keyName, {
  bool replaceUnread = false,
}) async {
  var raw = await secrets.read(keyName);
  // Without a file there is nothing that the old key could open.
  if (raw == null && !replaceUnread && await files.read(file) != null) {
    raw = await rereadSecret(secrets, keyName);
  }
  try {
    return raw != null && decodeBase64Url(raw).length == 32 ? raw : null;
  } on FormatException {
    return null;
  }
}

/// Versioned AES-GCM envelope. The physical file name provides domain
/// separation, in addition to the independent key for each metadata file.
class FamilyMetadataCipher {
  FamilyMetadataCipher(this.file, this.keyName, this.encodedKey);

  final String file;
  final String keyName;
  final String? encodedKey;
  static final _aes = AesGcm.with256bits();

  static Future<FamilyMetadataCipher> prepare(
    SecretStore secrets,
    String file,
    String keyName, {
    required bool allowMissingKey,
  }) async {
    final key = await secrets.read(keyName);
    if (key == null ? !allowMissingKey : decodeBase64Url(key).length != 32) {
      throw const FormatException('invalid family metadata key');
    }
    return FamilyMetadataCipher(file, keyName, key);
  }

  List<int> get _aad => utf8.encode('gifthuddle:$file:v1');

  Future<Map<String, Object?>> open(Uint8List bytes) async {
    if (bytes.length < 29 || bytes.first != 1 || encodedKey == null) {
      throw const FormatException('invalid family metadata');
    }
    final macStart = bytes.length - 16;
    final plain = await _aes.decrypt(
      SecretBox(
        Uint8List.sublistView(bytes, 13, macStart),
        nonce: Uint8List.sublistView(bytes, 1, 13),
        mac: Mac(Uint8List.sublistView(bytes, macStart)),
      ),
      secretKey: SecretKey(decodeBase64Url(encodedKey!)),
      aad: _aad,
    );
    final json = jsonDecode(utf8.decode(plain));
    if (json is! Map<String, Object?>) {
      throw const FormatException('invalid family metadata JSON');
    }
    return json;
  }

  Future<void> write(
    SecretStore secrets,
    FileStore files,
    Map<String, Object?> json,
  ) async {
    final raw = encodedKey ?? encodeBase64Url(secureRandomBytes(32));
    final box = await _aes.encrypt(
      utf8.encode(jsonEncode(json)),
      secretKey: SecretKey(decodeBase64Url(raw)),
      aad: _aad,
    );
    if (encodedKey == null) await secrets.write(keyName, raw);
    await files.writeAtomic(
      file,
      Uint8List.fromList([
        1,
        ...box.nonce,
        ...box.cipherText,
        ...box.mac.bytes,
      ]),
    );
  }
}
