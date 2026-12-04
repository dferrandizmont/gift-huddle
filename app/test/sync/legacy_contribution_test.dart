import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/common_envelope_v4.dart';
import 'package:regalos/core/sync/device_keys.dart';
import 'package:regalos/core/sync/device_registry.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/legacy_contribution.dart';

const syncId = 'AAAAAAAAAAAAAAAAAAAAAA';
const requestId = 'AQEBAQEBAQEBAQEBAQEBAQ';
const sourceId =
    '2afa06a36d0435661ad821aadb988e8a49a23299003a84f8bb76026a073c4d3a';
const recordDigest = 'rryHJ7fF1Zi2tP1sRB0Cz5gEUPgMIOdlF7JY1bduLTc';

// Generated independently with Node crypto and zlib, in both common key modes.
const vectors = {
  CommonKeyMode.simple: (
    'BAQEBAQEBAQEBAQE',
    'q_iVGyToOOzFq63UJX9b7XIFHLs8fmpgYSBGvVHZywEyo4CytpJ4o7buWHoZqyjf_qo_R3rkhAOYchILTLa0f-1Dz19dBMHlgmxFBChLZ4JMCw1KgJUy2cQOtVjnsA5ZqfZYITSSvk_shsoU-Q8xz9C3dakphsr9AG1Q0THlgQ3F7_-r5erFydICJob2kNSVInt22McrSJLgIpvNfF0nlPX-G6ycXOnDvs1I_U9S1-IKiAi1IDIJgCaXAPCymWtHqHKP3CAf0mndx8jiY_uJJTtDr4ax2PHrBciU00mh4o0IFiNA6qgsD769-Yi3GNo',
    'HYbsTT42klSYRXCwAdjXLEo63WUnAJK6jn2qSY2sC2gElwX0HCtuWaBWkduYKA3wYF3Vf_5ya-J2jrGCSr5KAg',
    '8c88d7e1b5febfc912134015deee62524332dc16c604468926555682fdbb8245',
  ),
  CommonKeyMode.epoch: (
    'BQUFBQUFBQUFBQUF',
    'gK-JIm2plLMYOhxgGEn6p8o_oVxlRSDVHu5gLTMoMgE7X0roGFrEroW0lc04BgqplJD8FyKif7AH5fakoPtzjMY1FNvzAR5fJ0mA5MelLLYirSlFU-bdK2tN5elM2zlLuVTVfc9xkS5wtVBXGAAvUGdDWUrJIE8JR9jssQYGfuBOF-NhVoNutuSrQ4VMsdnAzPDScsEnvS2qUkPToZm00yKV8MqwJKCHB6IHzH4A6vDxv-OYgkD6qpMFbImaQBDbEhTEoqSImOEOqe-B_Fkw2_eAzNaDWfYkcFx7m9AaxkluSeFySZxsgl-TVK_OKNg',
    'dYDCMENlmSRPYOhY5N4q9MgWBaGNSmPJRhN2xFrc7s23s-b7Q0y9FJe5Iit9j9LuWG3k8gKmnLEz8sR1bL9PBA',
    '50166c6ba1b6775701facb3391587ebaf480f7765d428a4761cc224f759f2239',
  ),
};

void main() {
  late DeviceKeys keys;
  late DeviceRecord record;
  final entry = LegacyInventoryEntry(
    id: 'local',
    kind: 'edit',
    personId: 'nora',
    revision: 3,
    sha256: 'ab' * 32,
  );
  final inventory = LegacyInventory(
    listId: 'family',
    syncId: syncId,
    owner: 'leo',
    ownerRecord: recordDigest,
    revision: 7,
    entries: [entry],
  );
  final payload = LegacyContributionPayload(
    descriptor: inventory.descriptor(entry),
    records: const {
      'gifts': {
        'gift': {'deleted': true, 'hlc': '1:0:leo'},
      },
    },
    provenance: const [
      {'version': 7},
    ],
    seen: const {},
  );
  final secret = List.filled(32, 9);
  LegacyContributionHeader header(
    CommonKeyMode mode, {
    String request = requestId,
  }) => LegacyContributionHeader(
    listId: 'family',
    syncId: syncId,
    requestId: request,
    sourceId: sourceId,
    sourceRevision: 3,
    sourceSha256: entry.sha256,
    from: 'leo',
    fromRecord: recordDigest,
    mode: mode,
    kid: mode == CommonKeyMode.epoch ? 'cd' * 32 : null,
  );

  setUpAll(() async {
    keys = await DeviceKeys.fromSeedsForTesting(
      agreementSeed: List.filled(32, 1),
      signingSeed: List.filled(32, 2),
      serviceCredential: List.filled(32, 3),
    );
    record = await DeviceRecord.create(
      keys: keys,
      listId: 'family',
      deviceId: 'leo',
      personId: 'leo',
    );
    expect(record.digest, recordDigest);
  });

  test(
    'signed inventory matches the canonical vector and detects changes',
    () async {
      final signed = await SignedLegacyInventory.sign(
        inventory,
        record: record,
        signer: keys,
      );
      final json = signed.toJson();
      expect(
        json['sig'],
        'XQjzumsJfDvGNtuHM6oU7RFT1gKFc8n1A9E4qADtWOIhXKFc9w1bYZtI41PZQgxxo3gw4CyvpvxvE-KHNLZNDQ',
      );
      expect(await SignedLegacyInventory.fromJson(json).verify(record), isTrue);
      final changed = SignedLegacyInventory.fromJson({
        ...json,
        'inventory': {...inventory.toJson(), 'revision': 8},
      });
      expect(await changed.verify(record), isFalse);
      expect(legacyMigrationDigest(inventory.descriptor(entry)), sourceId);
    },
  );

  for (final MapEntry(key: mode, value: (nonce, ct, sig, digest))
      in vectors.entries) {
    test('opens the independent ${mode.name} vector', () async {
      final expected = header(mode);
      final envelope = LegacyContributionEnvelope.fromJson({
        'aad': encodeBase64Url(utf8.encode(canonicalJsonOf(expected.toJson()))),
        'nonce': nonce,
        'ct': ct,
        'sig': sig,
      });
      expect(envelope.sha256, digest);
      expect(
        (await envelope.open(
          expected: expected,
          record: record,
          commonSecret: secret,
        )).toJson(),
        payload.toJson(),
      );
    });
  }

  test(
    'seal round-trips with a fresh nonce and rejects tampering or rebinding',
    () async {
      final expected = header(CommonKeyMode.simple);
      Future<LegacyContributionEnvelope> seal() =>
          LegacyContributionEnvelope.seal(
            header: expected,
            payload: payload,
            commonSecret: secret,
            record: record,
            signer: keys,
          );
      final first = await seal();
      final second = await seal();
      expect(first.toJson()['nonce'], isNot(second.toJson()['nonce']));
      expect(
        (await first.open(
          expected: expected,
          record: record,
          commonSecret: secret,
        )).toJson(),
        payload.toJson(),
      );
      await expectLater(
        first.open(
          expected: expected,
          record: record,
          commonSecret: List.filled(32, 8),
        ),
        throwsA(isA<EnvelopeAuthException>()),
      );
      await expectLater(
        first.open(
          expected: header(CommonKeyMode.simple, request: syncId),
          record: record,
          commonSecret: secret,
        ),
        throwsA(isA<EnvelopeAuthException>()),
      );
      final json = first.toJson();
      final bytes = decodeBase64Url(json['ct'] as String)..[0] ^= 1;
      final tampered = LegacyContributionEnvelope.fromJson({
        ...json,
        'ct': encodeBase64Url(bytes),
      });
      await expectLater(
        tampered.open(expected: expected, record: record, commonSecret: secret),
        throwsA(isA<EnvelopeAuthException>()),
      );
      expect(
        () => LegacyContributionEnvelope.fromJson({
          ...json,
          'aad': encodeBase64Url(
            utf8.encode(' ${canonicalJsonOf(expected.toJson())}'),
          ),
        }),
        throwsFormatException,
      );
    },
  );
}
