import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/access_policy.dart';
import 'package:regalos/core/sync/family_candidate.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/legacy_surprise_conversion.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/protected_doc.dart';
import 'package:regalos/core/sync/protected_envelope.dart';
import 'package:regalos/features/sync/application/legacy_surprise_sources.dart';
import 'package:regalos/features/web_device/application/web_sync_engine.dart';

import 'fixtures/family_1010_migration.dart';

typedef Fixture = Family1010Migration;

const anchor = LegacySnapshotAnchor(
  listId: Fixture.listId,
  syncId: Fixture.syncId,
  etag: '"5"',
  version: 5,
  activeDevices: {'aritz-phone', 'nora-phone', 'leo-phone', 'aritz-web'},
);

Future<List<LegacySlotRow>> fixtureRows(Fixture family) async {
  final before = await family.aritz.phone.viewOf(
    family.registryBeforeRetirement,
  );
  return [
    for (final sealed in family.remoteSlots)
      LegacySlotRow(
        identity: (
          personId: sealed.header.personId,
          writer: sealed.header.writer,
          writerRecord: sealed == family.retiredSlot
              ? family.retiredSource.writerRecord
              : family.aritz.view.member(sealed.header.writer)!.recordDigest,
          epoch: sealed.header.epoch,
          kid: sealed.header.kid,
          revision: sealed.header.revision,
          sha256: sha256Hex(sealed.bytes),
        ),
        version: sealed == family.retiredSlot ? 1 : 4,
        isInbox: sealed == family.webInbox,
        bytes: sealed.bytes,
        downloadEtag: anchor.etag,
        historicalView: sealed == family.retiredSlot ? before : null,
        retirementVersion: sealed == family.retiredSlot ? 2 : null,
      ),
  ];
}

List<LegacyLocalSource> fixtureLocal(
  Legacy1010Device device,
  List<LegacySlotRow> rows,
) {
  final owner = device.phone.id;
  final record = device.view.member(owner)!.recordDigest;
  final receipt = device.adoptionReceipt;
  final retiredRow = rows.singleWhere((s) => s.retirementVersion != null);
  return [
    if (device.adoptedNora case final doc?)
      LegacyLocalSource(
        kind: LegacyLocalKind.scopeCopy,
        owner: owner,
        ownerRecord: record,
        personId: 'nora',
        id: 'adopted',
        revision: 1,
        doc: doc,
        receipt: receipt == null
            ? null
            : LegacyAdoptionReceipt(
                anchor: const LegacySnapshotAnchor(
                  listId: Fixture.listId,
                  syncId: Fixture.syncId,
                  etag: Fixture.retiredReceptionEtag,
                  version: 1,
                  activeDevices: {'aritz-phone', 'nora-phone', 'aritz-retired'},
                ),
                row: LegacySlotRow(
                  identity: (
                    personId: receipt.source.personId,
                    writer: receipt.source.writer,
                    writerRecord: receipt.source.writerRecord,
                    epoch: receipt.source.epoch,
                    kid: receipt.source.kid,
                    revision: receipt.source.revision,
                    sha256: receipt.source.sha256,
                  ),
                  version: 1,
                  isInbox: false,
                ),
                observer: owner,
                observerRecord: receipt.observerRecord,
                historicalView: retiredRow.historicalView!,
                seen: receipt.seen,
                copySha256: receipt.copySha256,
              ),
      ),
    if (device.localNora case final doc?)
      LegacyLocalSource(
        kind: LegacyLocalKind.edit,
        owner: owner,
        ownerRecord: record,
        personId: 'nora',
        id: 'local',
        revision: 1,
        doc: doc,
      ),
    if (device.overflowNora.isNotEmpty)
      LegacyLocalSource(
        kind: LegacyLocalKind.overflow,
        owner: owner,
        ownerRecord: record,
        personId: 'nora',
        id: 'overflow',
        revision: 1,
        doc: FamilyDoc(
          listId: Fixture.listId,
          collections: {
            Collections.gifts: {
              for (final gift in device.overflowNora) gift.id: gift,
            },
          },
        ),
      ),
    for (final queued in device.webQueue)
      LegacyLocalSource(
        kind: LegacyLocalKind.webQueue,
        owner: owner,
        ownerRecord: record,
        personId: 'leo',
        id: queued.id,
        revision: 1,
        doc: queued.delta,
        queue: queued,
        delivery: rows.singleWhere((s) => s.isInbox),
      ),
  ];
}

Future<Map<String, LegacySourceRead>> collectFixture(
  Fixture family,
  Legacy1010Device device,
  List<LegacySlotRow> rows, {
  List<LegacyLocalSource>? local,
}) => collectLegacySurpriseSources(
  anchor: anchor,
  view: device.view,
  actorId: device.phone.id,
  keyring: device.surpriseKeys,
  nowMillis: family.now.millisecondsSinceEpoch,
  common: LegacyCommonRow(
    format: 1,
    revision: 1,
    sha256: sha256Hex(family.commonV1),
    bytes: family.commonV1,
  ),
  familyKey: device.familyKey,
  rows: rows,
  local: local ?? fixtureLocal(device, rows),
);

void main() {
  late Fixture family;
  late List<LegacySlotRow> rows;
  setUpAll(() async {
    family = await Fixture.create();
    rows = await fixtureRows(family);
  });

  test(
    'cada lector abre su rama y todas las filas quedan en el inventario',
    () async {
      final id = rows
          .map((row) => legacySourceId(row.descriptor(anchor)))
          .toList();
      const yes = LegacySourceReadStatus.covered;
      const pending = LegacySourceReadStatus.unreadable;
      for (final (device, expected) in [
        (family.nora, [pending, pending, pending, pending, pending]),
        (family.aritz, [yes, pending, yes, yes, yes]),
        (family.leo, [pending, yes, pending, pending, pending]),
        (family.web, [pending, pending, pending, yes, yes]),
      ]) {
        final got = await collectFixture(family, device, rows);
        expect(
          id.map((key) => got[key]!.status),
          expected,
          reason: device.phone.id,
        );
        expect(
          got.values.where((r) => r.source?.kind == LegacySourceKind.common),
          hasLength(1),
        );
        if (device == family.nora) {
          expect(
            got.values
                .map((r) => r.source)
                .nonNulls
                .every((source) => source.kind == LegacySourceKind.common),
            isTrue,
          );
        }
      }
    },
  );

  test(
    'la recepción exacta recupera una fila caducada aun sin clave',
    () async {
      final orphaned = family.adoptionOnly.device;
      final retired = rows.singleWhere((row) => row.retirementVersion != null);
      final retained = [
        for (final row in rows)
          if (row != retired)
            row
          else
            LegacySlotRow(
              identity: row.identity,
              version: row.version,
              isInbox: false,
              retirementVersion: row.retirementVersion,
              historicalView: row.historicalView,
            ),
      ];
      final sourceId = legacySourceId(retired.descriptor(anchor));
      final local = fixtureLocal(orphaned, rows);
      final original = local.first;
      expect(original.receipt!.row.retirementVersion, isNull);
      for (final manifest in [
        retained,
        rows.where((row) => row != retired).toList(),
      ]) {
        final got = await collectFixture(
          family,
          orphaned,
          manifest,
          local: local,
        );
        expect(got[sourceId]?.status, LegacySourceReadStatus.covered);
        final conversion = convertLegacySurprises(
          listId: Fixture.listId,
          syncId: Fixture.syncId,
          sources: got.values.map((item) => item.source).nonNulls,
        );
        expect(
          conversion.doc.record(Collections.surprises, Fixture.retiredGiftId),
          isNotNull,
        );
        expect(
          conversion.coversSource(sourceId, reopened: conversion.doc),
          isTrue,
        );
      }
      final retiredAtReception = LegacySlotRow(
        identity: retired.identity,
        version: retired.version,
        isInbox: false,
        retirementVersion: original.receipt!.anchor.version,
        historicalView: retired.historicalView,
      );
      final tooLate = await collectFixture(family, orphaned, [
        retiredAtReception,
      ], local: local);
      expect(tooLate[sourceId]?.source?.proven, isNot(true));
      final bogus = LegacyLocalSource(
        kind: original.kind,
        owner: original.owner,
        ownerRecord: original.ownerRecord,
        personId: original.personId,
        id: original.id,
        revision: original.revision,
        doc: FamilyDoc.empty(Fixture.listId),
        receipt: original.receipt,
      );
      final changed = await collectFixture(
        family,
        orphaned,
        retained,
        local: [bogus],
      );
      expect(changed[sourceId]?.status, LegacySourceReadStatus.unreadable);
    },
  );

  test(
    'la cola web usa el ámbito acreditado para sus deltas parciales',
    () async {
      final web = family.web;
      const giftId = Fixture.inboxGiftId;
      const planId = 'leo-web-plan';
      final before = withClock(
        Clock.fixed(family.now),
        () => web.webQueue.single.delta.set(
          HlcClock(node: family.aritz.phone.id),
          Collections.wishPlans,
          planId,
          {
            'recipientId': 'leo',
            'sourceWishId': 'leo-wish',
            'claimantPersonId': 'aritz',
            'title': 'Mochila',
            'status': GiftStatus.decided.name,
          },
        ),
      );
      final edits = HlcClock(node: web.phone.id, last: before.maxStamp);
      final after = withClock(
        Clock.fixed(family.now),
        () => before
            .set(edits, Collections.gifts, giftId, {'title': 'Cometa azul'})
            .set(edits, Collections.wishPlans, planId, {
              'status': GiftStatus.bought.name,
            }),
      );
      final delta = webDelta(before, after);
      expect(delta.record(Collections.gifts, giftId)!.fields.keys, ['title']);
      expect(delta.record(Collections.wishPlans, planId)!.fields.keys, [
        'status',
      ]);
      final local = LegacyLocalSource(
        kind: LegacyLocalKind.webQueue,
        owner: web.phone.id,
        ownerRecord: web.view.member(web.phone.id)!.recordDigest,
        personId: 'leo',
        id: 'existing-records',
        revision: 1,
        doc: delta,
        queue: WebInboxEntry(id: 'existing-records', delta: delta),
      );
      final scope = rows.singleWhere(
        (s) => !s.isInbox && s.identity.personId == 'leo',
      );
      final h = family.leoScopeSlot.header;
      final key = web.surpriseKeys.keyFor(h.personId, h.epoch, h.kid)!;
      final sealed = await SealedSlot.seal(
        writerKeys: family.aritz.phone.keys,
        writer: h.writer,
        revision: h.revision,
        key: key,
        policy: h.policy,
        doc: before,
      );
      final scopeWithRecords = LegacySlotRow(
        identity: (
          personId: h.personId,
          writer: h.writer,
          writerRecord: scope.identity.writerRecord,
          epoch: h.epoch,
          kid: h.kid,
          revision: h.revision,
          sha256: sha256Hex(sealed.bytes),
        ),
        version: scope.version,
        isInbox: false,
        bytes: sealed.bytes,
        downloadEtag: anchor.etag,
      );
      final got = await collectFixture(
        family,
        web,
        [scopeWithRecords],
        local: [local],
      );
      final id = legacySourceId(local.descriptor(anchor));
      expect(got[id]?.status, LegacySourceReadStatus.covered);
      expect(
        got[legacySourceId(scopeWithRecords.descriptor(anchor))]?.status,
        LegacySourceReadStatus.covered,
      );
      final result = convertLegacySurprises(
        listId: Fixture.listId,
        syncId: Fixture.syncId,
        sources: got.values.map((item) => item.source).nonNulls,
      );
      expect(
        result.doc.record(Collections.surprises, giftId)?.fields,
        after.record(Collections.gifts, giftId)!.fields,
        reason: '${result.decisions[id]}',
      );
      expect(
        result.doc.record(Collections.wishPlans, planId)?.fields,
        after.record(Collections.wishPlans, planId)!.fields,
        reason: '${result.decisions[id]}',
      );
      expect(result.coversSource(id, reopened: result.doc), isTrue);
    },
  );

  test(
    'rechaza otro ETag, firma inválida y fila posterior al retiro',
    () async {
      final row = rows.first;
      final forged = Uint8List.fromList(row.bytes!);
      forged[forged.length - 1] ^= 1;
      final retired = rows.singleWhere((row) => row.retirementVersion != null);
      for (final invalid in [
        LegacySlotRow(
          identity: row.identity,
          version: row.version,
          isInbox: false,
          bytes: row.bytes,
          downloadEtag: '"4"',
        ),
        LegacySlotRow(
          identity: (
            personId: row.identity.personId,
            writer: row.identity.writer,
            writerRecord: row.identity.writerRecord,
            epoch: row.identity.epoch,
            kid: row.identity.kid,
            revision: row.identity.revision,
            sha256: sha256Hex(forged),
          ),
          version: row.version,
          isInbox: false,
          bytes: forged,
          downloadEtag: anchor.etag,
        ),
        LegacySlotRow(
          identity: retired.identity,
          version: retired.retirementVersion!,
          isInbox: false,
          bytes: retired.bytes,
          downloadEtag: anchor.etag,
          retirementVersion: retired.retirementVersion,
          historicalView: retired.historicalView,
        ),
      ]) {
        final got = await collectFixture(family, family.aritz, [
          invalid,
        ], local: []);
        final id = legacySourceId(invalid.descriptor(anchor));
        expect(got[id]?.status, LegacySourceReadStatus.rejected);
        expect(got[id]?.source, isNull);
      }
    },
  );

  test('RG 2 usa la candidata de su generación y revisa la ficha', () async {
    final common = LegacyCommonRow(
      format: 2,
      revision: 1,
      bytes: family.commonV2,
      sha256: sha256Hex(family.commonV2),
    );
    Future<LegacySourceReadStatus> read(FamilyKeyring? ring) async {
      final result = await collectLegacySurpriseSources(
        anchor: anchor,
        view: family.aritz.view,
        actorId: family.aritz.phone.id,
        keyring: SurpriseKeyring.empty,
        nowMillis: family.now.millisecondsSinceEpoch,
        common: common,
        familyKeyring: ring,
      );
      return result.values.single.status;
    }

    expect(await read(null), LegacySourceReadStatus.unreadable);
    expect(
      await read(FamilyKeyring.empty.withOwnCandidate(family.commonCandidate)),
      LegacySourceReadStatus.covered,
    );
  });
}
