import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/common_envelope_v4.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/legacy_surprise_conversion.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/protected_doc.dart';
import 'package:regalos/core/sync/protected_envelope.dart';
import 'package:regalos/core/sync/wish_boundary.dart';
import 'package:regalos/core/sync/wish_plan.dart';

import 'fixtures/family_1010_migration.dart';
import 'legacy_surprise_sources_test.dart' show collectFixture, fixtureRows;
import 'protected_harness.dart';

typedef Fixture = Family1010Migration;

void main() {
  late Fixture family;
  late List<LegacyOpenedSource> sources;
  late LegacyOpenedSource common;
  late LegacyOpenedSource aritz;
  late LegacyOpenedSource adopted;
  late LegacyOpenedSource inbox;
  late LegacyOpenedSource queue;
  setUpAll(() async {
    family = await Fixture.create();
    final rows = await fixtureRows(family);
    final collected = await Future.wait([
      for (final device in [family.nora, family.aritz, family.leo, family.web])
        collectFixture(family, device, rows),
    ]);
    sources = [
      for (final result in collected)
        ...result.values.map((r) => r.source).nonNulls,
    ];
    common = sources.firstWhere((s) => s.kind == LegacySourceKind.common);
    aritz = sources.firstWhere(
      (s) => s.slot?.writer == family.aritz.phone.id && s.personId == 'nora',
    );
    adopted = sources.singleWhere((s) => s.kind == LegacySourceKind.adopted);
    inbox = sources.firstWhere((s) => s.kind == LegacySourceKind.inbox);
    queue = sources.singleWhere((s) => s.kind == LegacySourceKind.queue);
  });

  LegacySurpriseConversion convert(
    Iterable<LegacyOpenedSource> input, {
    FamilyDoc? confirmed,
  }) => convertLegacySurprises(
    listId: Fixture.listId,
    syncId: Fixture.syncId,
    sources: input,
    confirmed: confirmed,
  );

  test('converting a late legacy reservation preserves only its deletion', () {
    final deleted = common.doc.delete(
      HlcClock(node: family.aritz.phone.id, last: common.doc.maxStamp),
      Collections.recipients,
      'nora',
    );
    final late = convert([aritz], confirmed: deleted);
    final independentlyDeleted = common.doc.delete(
      HlcClock(node: family.leo.phone.id, last: deleted.maxStamp),
      Collections.recipients,
      'nora',
    );
    final record = late.doc.record(Collections.wishPlans, Fixture.aritzPlanId);
    expect(record?.isDeleted, isTrue);
    expect(record!.hasTombstoneContent, isFalse);
    final otherOrder = convert([
      aritz,
    ], confirmed: deleted.merge(independentlyDeleted));
    expect(
      otherOrder.doc.record(Collections.wishPlans, Fixture.aritzPlanId)?.fields,
      record.fields,
    );
    expect(
      convert([aritz], confirmed: late.doc).doc.sameContents(late.doc),
      isTrue,
    );
  });

  test(
    'unión canónica, segunda pasada y cobertura del documento reabierto',
    () async {
      final first = convert(sources);
      final reversed = convert(sources.reversed);
      final repeated = convert([...sources, ...sources], confirmed: first.doc);
      expect(reversed.doc.canonicalJson(), first.doc.canonicalJson());
      expect(reversed.decisions, first.decisions);
      expect(repeated.doc.canonicalJson(), first.doc.canonicalJson());
      expect(first.pendingSourceIds, isEmpty);
      final bytes = await sealCommonEnvelopeV4Simple(
        doc: first.doc,
        syncId: Fixture.syncId,
        writer: family.aritz.phone.id,
        revision: 1,
        familyKey: family.aritz.familyKey,
        purpose: FamilyDocPurpose.sync,
      );
      final reopened = (await openCommonEnvelopeV4Simple(
        bytes,
        expectedListId: Fixture.listId,
        expectedSyncId: Fixture.syncId,
        familyKey: family.aritz.familyKey,
        purpose: FamilyDocPurpose.sync,
      )).doc;
      expect(
        sources.every(
          (s) => first.coversSource(s.sourceId, reopened: reopened),
        ),
        isTrue,
      );
      expect(first.coversSource(aritz.sourceId, reopened: common.doc), isFalse);
      expect(
        first.doc.record(Collections.surprises, Fixture.inboxGiftId)?['title'],
        'Cometa',
      );
      expect(
        first.doc.record(Collections.surprises, Fixture.localGiftId)?['title'],
        'Cuaderno',
      );
      expect(
        first.doc.record(
          Collections.surprises,
          Fixture.leoBranchGiftId,
        )?['title'],
        'Bicicleta',
      );
    },
  );

  test('Nora no recibe sus sorpresas como regalos visibles', () async {
    final rows = await fixtureRows(family);
    final collected = await collectFixture(family, family.nora, rows);
    final nora = convert(collected.values.map((r) => r.source).nonNulls);
    expect(nora.doc.recordsIn(Collections.surprises), isEmpty);
    final full = convert(sources).doc;
    expect(
      full
          .recordsIn(Collections.surprises)
          .any(
            (record) => !record.isDeleted && record['recipientId'] == 'nora',
          ),
      isTrue,
    );
    expect(
      full
          .recordsIn(Collections.gifts)
          .where(
            (record) => !record.isDeleted && record['recipientId'] == 'nora',
          ),
      isEmpty,
    );
    expect(
      full.record(Collections.wishes, Fixture.doubleWishId)?['title'],
      'Libro',
    );
  });

  test('un cambio tardío a Nora mantiene el regalo confirmado', () {
    const id = 'late-public-gift';
    final confirmed = common.doc.set(
      clockOf('aritz', 1),
      Collections.gifts,
      id,
      giftFields('aritz', 'Cometa'),
    );
    final late = LegacyOpenedSource(
      sourceId: 'late-common',
      syncId: Fixture.syncId,
      kind: LegacySourceKind.common,
      doc: FamilyDoc.empty(Fixture.listId).set(
        clockOf('leo', 2),
        Collections.gifts,
        id,
        {'recipientId': 'nora', 'title': 'Cuaderno'},
      ),
    );

    final result = convert([late, aritz], confirmed: confirmed);
    expect(
      result.doc.record(Collections.gifts, id)?.fields,
      confirmed.record(Collections.gifts, id)!.fields,
    );
    expect(result.doc.record(Collections.surprises, id), isNull);
    expect(result.pendingSourceIds, contains(late.sourceId));
    expect(result.coversSource(late.sourceId, reopened: result.doc), isFalse);
  });

  for (final (legacyName, commonName, id) in [
    (Collections.gifts, Collections.surprises, Fixture.movedGiftId),
    (Collections.wishPlans, Collections.wishPlans, Fixture.aritzPlanId),
  ]) {
    test('aparta una lápida de otro ámbito en $commonName', () {
      final leoScope = sources.firstWhere(
        (s) => s.kind == LegacySourceKind.slot && s.personId == 'leo',
      );
      final tombstone = LegacyOpenedSource(
        sourceId: 'foreign-tombstone',
        syncId: Fixture.syncId,
        kind: LegacySourceKind.slot,
        personId: leoScope.personId,
        slot: leoScope.slot,
        doc: FamilyDoc.empty(Fixture.listId)
            .delete(clockOf('aritz', 3), legacyName, id),
      );
      final result = convert([common, aritz, tombstone]);
      expect(result.doc.record(commonName, id), isNull);
      for (final source in [aritz, tombstone]) {
        expect(
          result.decisions[source.sourceId],
          contains((
            collection: commonName,
            id: id,
            outcome: LegacyRecordOutcome.ambiguous,
          )),
        );
        expect(
          result.coversSource(source.sourceId, reopened: result.doc),
          isFalse,
        );
      }

      final confirmed = convert([common, aritz]).doc;
      final late = convert([tombstone], confirmed: confirmed);
      expect(
        late.doc.record(commonName, id)?.fields,
        confirmed.record(commonName, id)!.fields,
      );
      expect(late.pendingSourceIds, {tombstone.sourceId});
    });
  }

  test('traslado, borrado secreto, copia dominada y dos reservas', () {
    final result = convert(sources);
    for (final id in [Fixture.movedGiftId, Fixture.overflowGiftId]) {
      expect(result.doc.record(Collections.gifts, id)?.isDeleted, isTrue);
      expect(result.doc.record(Collections.surprises, id)?.isDeleted, isFalse);
      expect(
        result.decisions.values
            .expand((d) => d)
            .where(
              (d) => d.id == id && d.outcome == LegacyRecordOutcome.transferred,
            ),
        isNotEmpty,
      );
    }
    final moved = aritz.doc.record(Collections.gifts, Fixture.movedGiftId)!;
    expect(
      result.doc.record(Collections.surprises, moved.id)!.fields,
      moved.fields,
    );
    expect(result.doc.record(Collections.gifts, Fixture.deletedGiftId), isNull);
    expect(
      result.doc
          .record(Collections.surprises, Fixture.deletedGiftId)
          ?.isDeleted,
      isTrue,
    );
    expect(
      result.decisions[aritz.sourceId],
      contains((
        collection: Collections.surprises,
        id: Fixture.deletedGiftId,
        outcome: LegacyRecordOutcome.deleted,
      )),
    );
    expect(
      result.decisions[adopted.sourceId]!.single.outcome,
      LegacyRecordOutcome.dominated,
    );
    final plans = result.doc
        .recordsIn(Collections.wishPlans)
        .map((r) => WishPlan.fromCommonRecord(r, common: result.doc)!)
        .toList();
    expect(
      plans
          .where((p) => p.sourceWishId == Fixture.doubleWishId)
          .map((p) => p.planId),
      unorderedEquals([Fixture.aritzPlanId, Fixture.leoPlanId]),
    );
    expect(
      result.doc.record(Collections.wishes, Fixture.removedWishId)?.isDeleted,
      isTrue,
    );
    expect(
      plans.singleWhere((p) => p.planId == Fixture.removedWishPlanId).title,
      'Mochila',
    );
  });

  test('aparta ausencia tras compactación y destinatarios en conflicto', () {
    final retired = sources.firstWhere(
      (s) => s.slot?.writer == family.retired.phone.id,
    );
    final identity = retired.slot!;
    final witness = LegacyOpenedSource(
      sourceId: 'witness',
      syncId: Fixture.syncId,
      kind: LegacySourceKind.slot,
      doc: aritz.doc,
      personId: 'nora',
      slot: aritz.slot,
      seen: {identity.writer: SlotVersion(identity.epoch, identity.revision)},
    );
    final conflict = LegacyOpenedSource(
      sourceId: 'conflict',
      syncId: Fixture.syncId,
      kind: LegacySourceKind.local,
      personId: 'leo',
      doc: FamilyDoc.empty(Fixture.listId).set(
        clockOf('leo', 1),
        Collections.gifts,
        Fixture.movedGiftId,
        giftFields('leo', 'Cometa'),
      ),
    );
    final result = convert([common, retired, adopted, witness, conflict]);
    for (final (source, id) in [
      (retired, Fixture.retiredGiftId),
      (conflict, Fixture.movedGiftId),
    ]) {
      expect(result.doc.record(Collections.surprises, id), isNull);
      expect(
        result.decisions[source.sourceId],
        contains((
          collection: Collections.surprises,
          id: id,
          outcome: LegacyRecordOutcome.ambiguous,
        )),
      );
      expect(
        result.coversSource(source.sourceId, reopened: result.doc),
        isFalse,
      );
    }
  });

  test('una recepción posterior evita resucitar una copia compactada', () {
    final original = adopted.slot!;
    final newer = LegacyOpenedSource(
      sourceId: 'compacted-adoption',
      syncId: Fixture.syncId,
      kind: LegacySourceKind.adopted,
      personId: adopted.personId,
      slot: (
        personId: original.personId,
        writer: original.writer,
        writerRecord: original.writerRecord,
        epoch: original.epoch,
        kid: original.kid,
        revision: original.revision + 1,
        sha256: 'compacted-slot',
      ),
      rowVersion: adopted.rowVersion! + 1,
      doc: FamilyDoc.empty(Fixture.listId),
    );
    final alone = convert([common, adopted]);
    expect(
      alone.doc.record(Collections.surprises, Fixture.retiredGiftId)?.isDeleted,
      isFalse,
    );
    final result = convert([common, adopted, newer]);
    expect(
      result.doc.record(Collections.surprises, Fixture.retiredGiftId),
      isNull,
    );
    expect(result.pendingSourceIds, {adopted.sourceId});
    expect(
      result.coversSource(adopted.sourceId, reopened: result.doc),
      isFalse,
    );
  });

  test('una lápida ordinaria sin prueba no autoriza el traslado', () {
    final delta = FamilyDoc.empty(Fixture.listId).set(
      clockOf('aritz', 1),
      Collections.gifts,
      Fixture.movedGiftId,
      giftFields('nora', 'Puzzle'),
    );
    final copy = LegacyOpenedSource(
      sourceId: 'unproven-move',
      syncId: Fixture.syncId,
      kind: LegacySourceKind.local,
      personId: 'nora',
      doc: delta,
    );
    final result = convert([common, copy]);
    expect(
      result.doc.record(Collections.gifts, Fixture.movedGiftId)?.isDeleted,
      isTrue,
    );
    expect(
      result.doc.record(Collections.surprises, Fixture.movedGiftId),
      isNull,
    );
    expect(result.pendingSourceIds, {copy.sourceId});
  });

  test('publicar conserva el ID de la revisión y sal originales', () {
    final oldKey = family.aritz.surpriseKeys.keyFor(
      'nora',
      aritz.slot!.epoch,
      aritz.slot!.kid,
    )!;
    final original = aritz.doc.record(Collections.gifts, Fixture.movedGiftId)!;
    final publication = deactivateProtection(
      common: common.doc,
      scope: aritz.doc,
      key: oldKey,
      authenticated: aritz.policy,
      publicClock: clockOf('aritz', 2),
      scopeClock: clockOf('aritz', 2),
    );
    final id = publishedGiftId(
      listId: Fixture.listId,
      personId: 'nora',
      giftId: original.id,
      salt: original[kPublishSaltField]! as String,
      rev: publication.policy.rev,
    );
    final result = convert([
      LegacyOpenedSource(
        sourceId: 'published-common',
        syncId: Fixture.syncId,
        kind: LegacySourceKind.common,
        doc: publication.common,
      ),
      LegacyOpenedSource(
        sourceId: 'published-scope',
        syncId: Fixture.syncId,
        kind: LegacySourceKind.slot,
        doc: publication.scope,
        personId: 'nora',
        policy: publication.policy,
      ),
      aritz,
    ]).doc;
    expect(
      result.record(Collections.gifts, id)?.fields,
      publication.common.record(Collections.gifts, id)?.fields,
    );
    expect(result.record(Collections.gifts, id)?[kPublishSaltField], isNull);
    expect(
      result.record(Collections.surprises, original.id)?.isDeleted,
      isTrue,
    );
  });

  LegacyOpenedSource rejectingInbox() {
    final delivery = inbox.slot!;
    final revision = SlotVersion(delivery.epoch, delivery.revision);
    final base = sources.firstWhere(
      (s) => s.kind == LegacySourceKind.slot && s.personId == 'leo',
    );
    return LegacyOpenedSource(
      sourceId: base.sourceId,
      syncId: Fixture.syncId,
      kind: base.kind,
      doc: base.doc,
      personId: base.personId,
      slot: base.slot,
      rowVersion: inbox.rowVersion! + 1,
      writerPersonId: 'aritz',
      seen: {delivery.writer: revision},
      rejectedInboxes: {delivery.writer: revision},
    );
  }

  test('x exacto conserva el rechazo de la fila y de la cola web', () {
    final acknowledgement = rejectingInbox();
    final result = convert([common, acknowledgement, inbox, queue]);
    expect(result.rejectedSourceIds, {inbox.sourceId, queue.sourceId});
    for (final source in [inbox, queue]) {
      expect(
        result.decisions[source.sourceId]!.single.outcome,
        LegacyRecordOutcome.rejected,
      );
      expect(
        result.coversSource(source.sourceId, reopened: result.doc),
        isTrue,
      );
    }
    expect(
      result.doc.record(Collections.surprises, Fixture.inboxGiftId),
      isNull,
    );
    final withoutKey = LegacyOpenedSource(
      sourceId: inbox.sourceId,
      syncId: Fixture.syncId,
      kind: inbox.kind,
      personId: inbox.personId,
      slot: inbox.slot,
      rowVersion: inbox.rowVersion,
      doc: FamilyDoc.empty(Fixture.listId),
      proven: false,
      web: inbox.web,
    );
    final reopened = convert([common, acknowledgement, withoutKey]);
    expect(reopened.rejectedSourceIds, {inbox.sourceId});
    expect(
      reopened.coversSource(inbox.sourceId, reopened: reopened.doc),
      isTrue,
    );
  });

  for (final differsInKid in [false, true]) {
    test(
      'un x ambiguo deja pendientes fila y cola (${differsInKid ? 'kid' : 'huella'})',
      () {
        final delivery = inbox.slot!;
        final other = LegacyOpenedSource(
          sourceId: 'other-delivery',
          syncId: Fixture.syncId,
          kind: LegacySourceKind.inbox,
          doc: inbox.doc,
          personId: inbox.personId,
          slot: (
            personId: delivery.personId,
            writer: delivery.writer,
            writerRecord: delivery.writerRecord,
            epoch: delivery.epoch,
            kid: differsInKid ? 'other-key' : delivery.kid,
            revision: delivery.revision,
            sha256: differsInKid ? delivery.sha256 : 'other-digest',
          ),
          rowVersion: inbox.rowVersion,
          web: inbox.web,
        );
        final result = convert([common, rejectingInbox(), inbox, other, queue]);
        expect(
          result.doc.record(Collections.surprises, Fixture.inboxGiftId),
          isNull,
        );
        expect(result.pendingSourceIds, {
          inbox.sourceId,
          other.sourceId,
          queue.sourceId,
        });
        expect(result.rejectedSourceIds, isEmpty);
        for (final source in [inbox, other, queue]) {
          expect(
            result.coversSource(source.sourceId, reopened: result.doc),
            isFalse,
          );
        }
      },
    );
  }

  test('rechaza mezclar fuentes de dos generaciones de la misma lista', () {
    expect(
      () => convert([
        common,
        LegacyOpenedSource(
          sourceId: 'another-generation',
          syncId: 'another-generation',
          kind: LegacySourceKind.common,
          doc: common.doc,
        ),
      ]),
      throwsArgumentError,
    );
  });

  test('s sin ps no confirma un buzón de planes', () {
    final plan = aritz.doc.record(Collections.wishPlans, Fixture.aritzPlanId)!;
    final scope = FamilyDoc.empty(Fixture.listId);
    final delta = FamilyDoc(
      listId: Fixture.listId,
      collections: {
        Collections.wishPlans: {plan.id: plan},
      },
    );
    final webId = inbox.slot!.writer;
    final delivery = (
      personId: 'nora',
      writer: webId,
      writerRecord: inbox.slot!.writerRecord,
      epoch: aritz.slot!.epoch,
      kid: aritz.slot!.kid,
      revision: 1,
      sha256: inbox.slot!.sha256,
    );
    final opened = OpenedSlot(
      header: SlotHeader(
        listId: Fixture.listId,
        personId: delivery.personId,
        writer: webId,
        epoch: delivery.epoch,
        kid: delivery.kid,
        revision: delivery.revision,
        policy: aritz.policy!,
      ),
      doc: buildWebInbox(
        personId: 'nora',
        scope: scope,
        webPersonId: 'aritz',
        entries: [
          WebInboxEntry(id: 'queued-plan', delta: delta, newPlans: {plan.id}),
        ],
      ).doc,
      seen: const {},
    );
    final pending = LegacyOpenedSource(
      sourceId: 'inbox-with-plan',
      syncId: Fixture.syncId,
      kind: LegacySourceKind.inbox,
      personId: 'nora',
      doc: opened.doc,
      slot: delivery,
      rowVersion: 2,
      web: LegacyWebSource(
        webId: webId,
        webPersonId: 'aritz',
        nowMillis: family.now.millisecondsSinceEpoch,
        requiredScopeSources: {'witness'},
        tombstoneBudget: 10,
        slot: opened,
      ),
    );
    final version = SlotVersion(delivery.epoch, delivery.revision);
    LegacyOpenedSource witness({required bool withPlans}) => LegacyOpenedSource(
      sourceId: 'witness',
      syncId: Fixture.syncId,
      kind: LegacySourceKind.slot,
      personId: 'nora',
      writerPersonId: 'aritz',
      rowVersion: 3,
      slot: aritz.slot,
      doc: scope,
      seen: {webId: version},
      planInboxSeen: {if (withPlans) webId: version},
    );
    final old = convert([common, witness(withPlans: false), pending]);
    expect(old.doc.record(Collections.wishPlans, plan.id)?.fields, plan.fields);
    final acknowledged = convert([common, witness(withPlans: true), pending]);
    expect(acknowledged.doc.record(Collections.wishPlans, plan.id), isNull);
    expect(
      acknowledged.coversSource(pending.sourceId, reopened: acknowledged.doc),
      isFalse,
    );
  });
}
