import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/common_envelope_v4.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/exchange_file.dart';
import 'package:regalos/core/sync/family_candidate.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/family_envelope.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/wish_boundary.dart';

import 'family_key_harness.dart';
import 'protected_harness.dart';

// WebCrypto (HKDF, AES-GCM y Ed25519) y zlib deflateRaw, con las fichas y la
// candidata del vector ADR 0005. Documento vacío, revisión 7, clave simple
// 0x42 × 32 y nonces 0x33 × 12 (simple) y 0x34 × 12 (por época).
const _webSimple =
    'UkcEAF57ImwiOiJsaXN0LTEiLCJtIjowLCJyIjo3LCJzIjoiZmFtaWx5Iiwic2lkIjoiUVVKRFJF'
    'VkdSMGhKU2t0TVRVNVBVQSIsInYiOjQsInciOiJhcml0ei1waG9uZSJ9MzMzMzMzMzMzMzMzHAwL'
    'ueEkjOigIFMywtsVNcHfW7dJzzN6h6pWEKFcaixGYr07lygOq4_eRDflcA';
const _webEpoch =
    'UkcEASl7ImN0eCI6Ijk3MDJiYjJlZGY5MDIxOTk5MzdkMDQwM2E5ZjM5YjdjOTA2ODI4Y2E4Yjc3'
    'NGJkMjBkMWYxMDA4Mzk2MjMyZDgiLCJlIjoxLCJraWQiOiIxMjc1NTUyYjcxMDE5ZjQwYWU1NjY5'
    'ZjQwZjg1MjcyMTRjYzk5NGM2MWFlMTMzNDQ1YWI2YTBiY2VlMzhkZGYyIiwibCI6Imxpc3QtMSIs'
    'Im0iOjEsInIiOjcsInMiOiJmYW1pbHkiLCJzaWQiOiJRVUpEUkVWR1IwaEpTa3RNVFU1UFVBIiwi'
    'diI6NCwidyI6ImFyaXR6LXBob25lIiwid3IiOiJ0bGZHYlV3ZFRUN2RIVm9raHVBMmROQVlnOFd0'
    'MmtfY0RzRDFXUHNuM3BJIn00NDQ0NDQ0NDQ0NDS7WeuinqC0KGRM-V-ocNAi6ChRkAqMxKmgif2O'
    'xvglsQiLaRQ4hemZQHHDTteZyqbx_7GCtzNsy4Goe-W-PcVxe0nwI6e1sG6f_KLp8Is30kEh74Vv'
    'g-GgOY5RH-2J4ipQrIMNPsblG-SpNzy4Dw';

int _headerEnd(Uint8List bytes) => 5 + ((bytes[3] << 8) | bytes[4]);

Uint8List _replaceHeader(Uint8List bytes, String Function(String) edit) {
  final end = _headerEnd(bytes);
  final header = utf8.encode(edit(utf8.decode(bytes.sublist(5, end))));
  return Uint8List.fromList([
    ...bytes.take(3),
    header.length >> 8,
    header.length & 255,
    ...header,
    ...bytes.skip(end),
  ]);
}

void main() {
  final familyKey = FamilyKey(List.filled(32, 0x42));
  final simpleVector = decodeBase64Url(_webSimple);
  final epochVector = decodeBase64Url(_webEpoch);
  late Family family;
  late FamilyCandidate candidate;
  late FamilyKeyring keyring;

  setUpAll(() async {
    family = await Family.create();
    candidate = await candidateFor(family, family.view);
    keyring = FamilyKeyring.empty.withOwnCandidate(candidate);
  });

  List<int>? resolveWriter(String id, String record) {
    final writer = family.view.member(id);
    return writer?.recordDigest == record ? writer!.signingKey : null;
  }

  Future<OpenedCommonEnvelopeV4> openSimple(
    Uint8List bytes, {
    String listId = kListId,
    String syncId = kSync,
    String? writer,
    int? revision,
    FamilyDocPurpose purpose = FamilyDocPurpose.sync,
  }) => openCommonEnvelopeV4Simple(
    bytes,
    expectedListId: listId,
    expectedSyncId: syncId,
    expectedWriter: writer,
    expectedRevision: revision,
    familyKey: familyKey,
    purpose: purpose,
  );

  Future<OpenedCommonEnvelopeV4> openEpoch(
    Uint8List bytes, {
    FamilyKeyring? withKeys,
    FamilyWriterResolver? resolver,
  }) => openCommonEnvelopeV4Epoch(
    bytes,
    expectedListId: kListId,
    expectedSyncId: kSync,
    resolveWriter: resolver ?? resolveWriter,
    keyring: withKeys ?? keyring,
    purpose: FamilyDocPurpose.checkpoint,
  );

  test('abre los vectores WebCrypto con la misma API de móvil y web', () async {
    for (final (bytes, mode) in [
      (simpleVector, CommonKeyMode.simple),
      (epochVector, CommonKeyMode.epoch),
    ]) {
      expect(commonEnvelopeVersion(bytes), kCommonEnvelopeV4Version);
      final peeked = peekCommonEnvelopeV4(bytes, expectedMode: mode);
      expect(
        peeked.epoch?.kid,
        mode == CommonKeyMode.epoch ? candidate.kid : null,
      );
      final opened = await (mode == CommonKeyMode.simple
          ? openSimple(bytes, writer: family.aritz.id, revision: 7)
          : openEpoch(bytes));
      expect(opened.header.listId, kListId);
      expect(opened.header.syncId, kSync);
      expect(opened.header.mode, mode);
      expect(opened.header.version, 4);
      expect(opened.header.writer, family.aritz.id);
      expect(opened.header.revision, 7);
      expect(opened.doc.sameContents(FamilyDoc.empty(kListId)), isTrue);
      expect(
        opened.candidate?.kid,
        mode == CommonKeyMode.epoch ? candidate.kid : null,
      );
      expect(
        opened.header.epoch?.writerRecord,
        mode == CommonKeyMode.epoch ? family.view.self.recordDigest : null,
      );
    }
  });

  test('sella y abre el documento íntegro en ambos modos', () async {
    final c = clockOf(family.aritz.id, 50);
    final doc = FamilyDoc.empty(kListId)
        .set(c, Collections.surprises, 'g1', giftFields('nora', 'Cometa'))
        .set(c, Collections.wishPlans, 'p1', const {
          'recipientId': 'nora',
          'sourceWishId': 'w1',
          'claimantPersonId': 'aritz',
          'title': 'Mochila',
          'status': 'bought',
          'actualCents': 1200,
          'giverNote': 'Para Leo',
        })
        .delete(c, Collections.wishes, 'w1')
        .delete(c, Collections.surprises, 'g2')
        .delete(c, Collections.wishPlans, 'p2')
        .commonBoundary(format: 4, purpose: FamilyDocPurpose.restore);
    final simple = await sealCommonEnvelopeV4Simple(
      doc: doc,
      syncId: kSync,
      writer: family.aritz.id,
      revision: 0,
      familyKey: familyKey,
      purpose: FamilyDocPurpose.sync,
    );
    final epoch = await sealCommonEnvelopeV4Epoch(
      doc: doc,
      candidate: candidate,
      writer: family.view.self,
      revision: kMaxFamilyRevision,
      signer: family.aritz.keys,
      purpose: FamilyDocPurpose.restore,
    );
    expect((await openSimple(simple)).doc.sameContents(doc), isTrue);
    final opened = await openEpoch(epoch);
    expect(opened.doc.sameContents(doc), isTrue);
    expect(opened.header.revision, kMaxFamilyRevision);
  });

  test('RG 3 pertenece al fichero y RG 4 queda fuera de RG 1/3 y RX', () async {
    final doc = FamilyDoc.empty(kListId);
    final file = await seal(
      doc: doc.toJson(),
      listId: kListId,
      fromNode: family.aritz.id,
      at: '',
      key: familyKey,
      version: kFileEnvelopeVersion,
      pendingGiftTransfers: const {},
    );
    expect(peekHeader(file, acceptFileVersion: true).version, 3);
    expect(
      () => commonEnvelopeVersion(file),
      throwsA(isA<EnvelopeFormatException>()),
    );
    expect(() => peekHeader(file), throwsA(isA<EnvelopeFormatException>()));
    await expectLater(
      openSimple(file),
      throwsA(isA<EnvelopeFormatException>()),
    );
    await expectLater(openEpoch(file), throwsA(isA<EnvelopeFormatException>()));

    final rg2 = await sealFamilyEnvelope(
      doc: doc,
      candidate: candidate,
      writer: family.view.self,
      revision: 7,
      signer: family.aritz.keys,
    );
    final rx = ExchangeFile(
      listId: kListId,
      syncId: kSync,
      records: const [],
      packages: const [],
      common: rg2,
    ).encode();
    expect(ExchangeFile.parse(rx).common, rg2);
    for (final rg4 in [simpleVector, epochVector]) {
      expect(
        () => peekHeader(rg4, acceptFileVersion: true),
        throwsA(isA<EnvelopeFormatException>()),
      );
      final badRx = Uint8List.fromList([
        ...rx.take(rx.length - rg2.length),
        ...rg4,
      ]);
      expect(
        () => ExchangeFile.parse(badRx),
        throwsA(isA<EnvelopeFormatException>()),
      );
    }
  });

  test(
    'los selladores RG 1, RG 2 y RG 3 proyectan el documento íntegro',
    () async {
      final c = clockOf(family.aritz.id, 50);
      final doc = FamilyDoc.empty(kListId)
          .set(c, Collections.gifts, 'ordinary', giftFields('leo', 'Puzle'))
          .set(c, Collections.gifts, 'late', giftFields('nora', 'Mochila'))
          .set(c, 'futureCollection', 'x', {'title': 'Cometa'})
          .set(c, Collections.surprises, 's1', giftFields('nora', 'Bufanda'))
          .delete(c, Collections.surprises, 's2')
          .set(c, Collections.wishPlans, 'p1', {'giverNote': 'Para Leo'})
          .delete(c, Collections.wishPlans, 'p2');

      Future<Uint8List> sealSimple(int version, {Set<String>? pending}) => seal(
        doc: doc.toJson(),
        listId: kListId,
        fromNode: family.aritz.id,
        at: doc.maxStamp!.pack(),
        key: familyKey,
        version: version,
        pendingGiftTransfers: pending,
      );

      Future<Uint8List> sealEpoch({
        FamilyDocPurpose purpose = FamilyDocPurpose.sync,
        Set<String>? pending,
      }) => sealFamilyEnvelope(
        doc: doc,
        candidate: candidate,
        writer: family.view.self,
        revision: 7,
        signer: family.aritz.keys,
        purpose: purpose,
        pendingGiftTransfers: pending,
      );

      await expectLater(sealSimple(3), throwsA(isA<EnvelopeFormatException>()));
      await expectLater(
        sealEpoch(purpose: FamilyDocPurpose.exchange),
        throwsA(isA<EnvelopeFormatException>()),
      );
      for (final (bytes, isCopy) in [
        (await sealSimple(1), false),
        (
          await sealFamilyDoc(
            doc: doc,
            listId: kListId,
            fromNode: family.aritz.id,
            at: '',
            key: familyKey,
          ),
          false,
        ),
        (await sealEpoch(), false),
        (await sealSimple(3, pending: {'late'}), true),
      ]) {
        final FamilyDoc opened;
        if (bytes[2] == kFamilyEnvelopeVersion) {
          opened = (await openFamilyEnvelope(
            bytes,
            expectedListId: kListId,
            expectedSyncId: kSync,
            resolveWriter: resolveWriter,
            keyring: keyring,
          )).doc;
        } else {
          final envelope = await open(
            bytes,
            key: familyKey,
            expectedListId: kListId,
            acceptFileVersion: isCopy,
          );
          opened = FamilyDoc.fromJson(envelope.doc);
          if (isCopy) expect(envelope.header.at, opened.maxStamp!.pack());
        }
        expect(opened.collections, isNot(contains(Collections.surprises)));
        expect(opened.collections, isNot(contains(Collections.wishPlans)));
        expect(
          opened.record(Collections.gifts, 'ordinary')!.fields,
          doc.record(Collections.gifts, 'ordinary')!.fields,
        );
        expect(opened.record(Collections.gifts, 'late') == null, isCopy);
        expect(opened.record('futureCollection', 'x') == null, isCopy);
      }
    },
  );

  test(
    'el rechazo explícito conserva ambos orígenes en ambos órdenes',
    () async {
      const collection = Collections.surprises;
      const id = 'shared';
      final a = clockOf(family.aritz.id, 50);
      final b = clockOf(family.leo.id, 100);
      final empty = FamilyDoc.empty(kListId);
      final nora = empty
          .set(a, collection, id, giftFields('nora', 'Puzle'))
          .set(clockOf(family.aritz.id, 150), collection, id, {
            'title': 'Bufanda',
          });
      final leo = empty.set(b, collection, id, giftFields('leo', 'Cometa'));
      final later = clockOf(family.leo.id, 200);
      final newerLeo = leo.set(later, collection, id, giftFields('leo', 'Cometa'));
      expect(newerLeo.covers(nora), isFalse);
      for (final (left, right) in [(nora, leo), (leo, nora)]) {
        expect(left.covers(right), isFalse);
        await expectLater(
          Future<Uint8List>.sync(
            () => sealCommonEnvelopeV4Simple(
              doc: left.merge(right, rejectSurpriseRecipientConflicts: true),
              syncId: kSync,
              writer: family.aritz.id,
              revision: 7,
              familyKey: familyKey,
              purpose: FamilyDocPurpose.sync,
            ),
          ),
          throwsA(
            isA<SurpriseRecipientConflict>()
                .having(
                  (e) => e.left,
                  'left',
                  same(left.record(collection, id)),
                )
                .having(
                  (e) => e.right,
                  'right',
                  same(right.record(collection, id)),
                ),
          ),
        );
      }
      expect(
        () => nora.set(b, collection, id, {'recipientId': 'leo'}),
        throwsArgumentError,
      );
      final quarantined = nora.merge(leo);
      final roundTrip = await openSimple(
        await sealCommonEnvelopeV4Simple(
          doc: quarantined,
          syncId: kSync,
          writer: family.aritz.id,
          revision: 7,
          familyKey: familyKey,
          purpose: FamilyDocPurpose.sync,
        ),
      );
      expect(roundTrip.doc.sameContents(quarantined), isTrue);
      expect(roundTrip.doc.hasGiftRecipientConflict(id), isTrue);
      expect(
        roundTrip.doc.wishBoundary().record(Collections.surpriseConflicts, id),
        isNull,
      );
      final moved = nora
          .delete(later, collection, id)
          .set(later, collection, 'new', giftFields('leo', 'Bufanda'));
      for (final merged in [moved.merge(leo), leo.merge(moved)]) {
        final reopened = await openSimple(
          await sealCommonEnvelopeV4Simple(
            doc: merged,
            syncId: kSync,
            writer: family.aritz.id,
            revision: 7,
            familyKey: familyKey,
            purpose: FamilyDocPurpose.sync,
          ),
        );
        expect(reopened.doc.record(collection, id)!.isDeleted, isTrue);
        expect(reopened.doc.record(collection, id)!['title'], isNull);
        expect(reopened.doc.record(collection, 'new')!['recipientId'], 'leo');
      }
    },
  );

  test(
    'la generación fija el modo y la clave simple no abre modo por época',
    () async {
      await expectLater(
        openSimple(epochVector),
        throwsA(isA<EnvelopeFormatException>()),
      );
      await expectLater(
        openEpoch(simpleVector),
        throwsA(isA<EnvelopeFormatException>()),
      );
      await expectLater(
        openEpoch(epochVector, withKeys: FamilyKeyring.empty),
        throwsA(isA<EnvelopeMissingKeyException>()),
      );
      await expectLater(
        openEpoch(epochVector, resolver: (_, _) => null),
        throwsA(isA<EnvelopeUnknownWriterException>()),
      );
      await expectLater(
        openEpoch(
          epochVector,
          resolver: (_, _) => family.leo.keys.publicKeys.signing,
        ),
        throwsA(isA<EnvelopeAuthException>()),
      );
      await expectLater(
        sealCommonEnvelopeV4Epoch(
          doc: FamilyDoc.empty(kListId),
          candidate: candidate,
          writer: family.view.self,
          revision: 7,
          signer: family.leo.keys,
          purpose: FamilyDocPurpose.sync,
        ),
        throwsA(isA<EnvelopeFormatException>()),
      );
    },
  );

  test('contrasta lista, generación, escritor y revisión', () async {
    await expectLater(
      openSimple(simpleVector, listId: 'other'),
      throwsA(isA<EnvelopeWrongListException>()),
    );
    await expectLater(
      openSimple(simpleVector, syncId: kOtherSync),
      throwsA(isA<EnvelopeWrongListException>()),
    );
    await expectLater(
      openSimple(simpleVector, writer: 'leo-phone'),
      throwsA(isA<EnvelopeAuthException>()),
    );
    await expectLater(
      openSimple(simpleVector, revision: 8),
      throwsA(isA<EnvelopeAuthException>()),
    );
  });

  test('rechaza manipulaciones canónicas de cabecera y firma', () async {
    for (final (field, replacement) in [
      ('"l":"list-1"', '"l":"list-2"'),
      ('"sid":"$kSync"', '"sid":"$kOtherSync"'),
      ('"w":"aritz-phone"', '"w":"leo-phone"'),
      ('"r":7', '"r":8'),
    ]) {
      final edited = _replaceHeader(
        simpleVector,
        (h) => h.replaceFirst(field, replacement),
      );
      await expectLater(
        openSimple(
          edited,
          listId: field.startsWith('"l"') ? 'list-2' : kListId,
          syncId: field.startsWith('"sid"') ? kOtherSync : kSync,
        ),
        throwsA(isA<EnvelopeAuthException>()),
      );
    }
    final editedEpoch = _replaceHeader(
      epochVector,
      (h) => h.replaceFirst('"r":7', '"r":8'),
    );
    await expectLater(
      openEpoch(editedEpoch),
      throwsA(isA<EnvelopeAuthException>()),
    );
    final badSignature = Uint8List.fromList(epochVector);
    badSignature[badSignature.length - 1] ^= 1;
    await expectLater(
      openEpoch(badSignature),
      throwsA(isA<EnvelopeAuthException>()),
    );
  });

  test('la cabecera exige formato canónico y cotas', () async {
    for (final (field, replacement) in [
      ('"v":4', '"v":2'),
      ('"m":0', '"m":1'),
      ('"m":0', '"m":-0'),
      ('"r":7', '"r":7,"r":7'),
      ('"r":7', '"r":7.0'),
      ('"r":7', '"r":7e0'),
      ('"r":7', '"r":9007199254740992'),
      ('"r":7', '"r": 7'),
      ('"r":7', '"r":7,"extra":null'),
      ('"aritz-phone"', r'"aritz\u002dphone"'),
      ('{"l"', '\uFEFF{"l"'),
      ('"aritz-phone"', jsonEncode('x' * 1024)),
    ]) {
      final edited = _replaceHeader(
        simpleVector,
        (h) => h.replaceFirst(field, replacement),
      );
      await expectLater(
        openSimple(edited),
        throwsA(isA<EnvelopeFormatException>()),
      );
    }
    await expectLater(
      openEpoch(epochVector.sublist(0, _headerEnd(epochVector) + 60)),
      throwsA(isA<EnvelopeFormatException>()),
    );
  });

  test(
    'RG 4 rechaza finalidad pública y valida destino antes de sellar',
    () async {
      final bad = FamilyDoc.empty(kListId).set(
        clockOf(family.aritz.id, 30),
        Collections.gifts,
        'p1',
        {'sourceWishId': 'w1'},
      );
      Future<Uint8List> sealSimple(FamilyDoc doc, FamilyDocPurpose purpose) =>
          sealCommonEnvelopeV4Simple(
            doc: doc,
            syncId: kSync,
            writer: family.aritz.id,
            revision: 0,
            familyKey: familyKey,
            purpose: purpose,
          );
      await expectLater(
        sealSimple(bad, FamilyDocPurpose.sync),
        throwsA(isA<EnvelopeFormatException>()),
      );
      for (final purpose in [
        FamilyDocPurpose.publicCopy,
        FamilyDocPurpose.exchange,
      ]) {
        await expectLater(
          sealSimple(FamilyDoc.empty(kListId), purpose),
          throwsA(isA<EnvelopeFormatException>()),
        );
        await expectLater(
          openSimple(simpleVector, purpose: purpose),
          throwsA(isA<EnvelopeFormatException>()),
        );
      }
    },
  );
}
