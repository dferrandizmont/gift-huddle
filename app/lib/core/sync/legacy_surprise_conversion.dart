/// Conversion of authenticated 1.0.10 material into an RG 4 candidate.
library;

import 'access_policy.dart';
import 'envelope.dart' show kCommonEnvelopeV4Version;
import 'family_doc.dart';
import 'model.dart';
import 'protected_doc.dart';
import 'protected_envelope.dart';
import 'wish_boundary.dart';
import 'wish_plan.dart';

enum LegacySourceKind { common, slot, adopted, local, overflow, inbox, queue }

typedef LegacySlotIdentity = ({
  String personId,
  String writer,
  String writerRecord,
  int epoch,
  String kid,
  int revision,
  String sha256,
});

/// Bytes and provenance have already been checked by the reader. A local
/// copy without proof can participate in comparisons, but cannot add fields.
class LegacyOpenedSource {
  const LegacyOpenedSource({
    required this.sourceId,
    required this.syncId,
    required this.kind,
    required this.doc,
    this.personId,
    this.slot,
    this.rowVersion,
    this.seen = const {},
    this.policy,
    this.writerPersonId,
    this.planInboxSeen = const {},
    this.rejectedInboxes = const {},
    this.proven = true,
    this.web,
  });

  final String sourceId;
  final String syncId;
  final LegacySourceKind kind;
  final FamilyDoc doc;
  final String? personId;
  final LegacySlotIdentity? slot;
  final int? rowVersion;
  final Map<String, SlotVersion> seen;
  final PolicyState? policy;
  final String? writerPersonId;
  final Map<String, SlotVersion> planInboxSeen;
  final Map<String, SlotVersion> rejectedInboxes;
  final bool proven;
  final LegacyWebSource? web;
}

/// For a queued action, [delivery] is the exact delivery from authenticated local
/// history when one exists. Unsent actions have their original entry only.
class LegacyWebSource {
  const LegacyWebSource({
    required this.webId,
    required this.webPersonId,
    required this.nowMillis,
    required this.requiredScopeSources,
    required this.tombstoneBudget,
    this.slot,
    this.entry,
    this.queueRevision,
    this.delivery,
    this.deliveryRowVersion,
    this.plansAllowed = true,
  });

  final String webId;
  final String webPersonId;
  final int nowMillis;
  final Set<String> requiredScopeSources;
  final int tombstoneBudget;
  final OpenedSlot? slot;
  final WebInboxEntry? entry;
  final int? queueRevision;
  final LegacySlotIdentity? delivery;
  final int? deliveryRowVersion;
  final bool plansAllowed;
}

enum LegacyRecordOutcome {
  dominated,
  covered,
  deleted,
  transferred,
  rejected,
  ambiguous,
}

typedef LegacyRecordDecision = ({
  String collection,
  String id,
  LegacyRecordOutcome outcome,
});

class LegacySurpriseConversion {
  LegacySurpriseConversion._(
    this.doc,
    this.decisions,
    this.pendingSourceIds,
    this.rejectedSourceIds,
  );

  /// Complete internal document. UI and notifications consume PersonView.
  final FamilyDoc doc;
  final Map<String, List<LegacyRecordDecision>> decisions;
  final Set<String> pendingSourceIds;
  final Set<String> rejectedSourceIds;

  /// Sources whose validated data or terminal outcome survived conversion.
  /// The cut still requires the manifest, a confirmed envelope and an acuse.
  bool coversSource(String sourceId, {required FamilyDoc reopened}) {
    final source = decisions[sourceId];
    if (source == null ||
        pendingSourceIds.contains(sourceId) ||
        reopened.listId != doc.listId) {
      return false;
    }
    for (final decision in source) {
      if (decision.outcome == LegacyRecordOutcome.ambiguous) return false;
      if (decision.outcome == LegacyRecordOutcome.rejected) continue;
      final expected = doc.record(decision.collection, decision.id);
      if (expected == null) return false;
      final actual = reopened.record(decision.collection, decision.id);
      if (expected.isDeleted && actual?.isDeleted != true) return false;
      if (!_covers(reopened.listId, decision.collection, actual, expected)) {
        return false;
      }
      if (decision.outcome == LegacyRecordOutcome.transferred) {
        final public = doc.record(Collections.gifts, decision.id);
        final actualPublic = reopened.record(Collections.gifts, decision.id);
        if (public == null ||
            actualPublic?.isDeleted != true ||
            !_covers(doc.listId, Collections.gifts, actualPublic, public)) {
          return false;
        }
      }
    }
    return true;
  }
}

typedef _RecordKey = (String collection, String id);
typedef _Candidate = (LegacyOpenedSource source, SyncRecord record);

/// Order independent. Pass the original sources again to reconcile a
/// previously quarantined record. [confirmed] is an optional RG 4 base for
/// late edits. Use the same authenticated inventory across readers.
LegacySurpriseConversion convertLegacySurprises({
  required String listId,
  required String syncId,
  required Iterable<LegacyOpenedSource> sources,
  FamilyDoc? confirmed,
  Iterable<String> inventoriedScopes = const [],
}) {
  final input = sources.toList()
    ..sort((a, b) => a.sourceId.compareTo(b.sourceId));
  if (input.any(
        (source) =>
            source.sourceId.isEmpty ||
            source.syncId != syncId ||
            source.doc.listId != listId,
      ) ||
      (confirmed != null && confirmed.listId != listId)) {
    throw ArgumentError(
      'Legacy source has an invalid ID or belongs to a different generation',
    );
  }
  if (confirmed != null) {
    input.add(
      LegacyOpenedSource(
        sourceId: '',
        syncId: syncId,
        kind: LegacySourceKind.common,
        doc: confirmed,
      ),
    );
  }
  final decisions = <String, Map<_RecordKey, LegacyRecordOutcome>>{
    for (final source in input) source.sourceId: {},
  };
  final pending = <String>{};
  final rejected = <String>{};
  void decide(
    LegacyOpenedSource source,
    _RecordKey key,
    LegacyRecordOutcome outcome,
  ) {
    if (source.sourceId.isEmpty) return;
    final entries = decisions[source.sourceId]!;
    if ((entries[key]?.index ?? -1) < outcome.index) entries[key] = outcome;
    if (outcome == LegacyRecordOutcome.ambiguous) pending.add(source.sourceId);
  }

  final private = <_RecordKey, List<_Candidate>>{};
  final ordinary = <_RecordKey, List<_Candidate>>{};
  final policies = <String, PolicyState>{};
  final publicationRevisions = <String, Set<int>>{};
  final scopedPeople = {...inventoriedScopes};
  for (final source in input) {
    if (source.web != null) continue;
    if (!source.proven &&
        source.doc.collections.values.every((r) => r.isEmpty)) {
      pending.add(source.sourceId);
    }
    final isCommon = source.kind == LegacySourceKind.common;
    final policy = source.policy;
    final person = source.personId;
    if (person != null) scopedPeople.add(person);
    if (source.proven && policy != null && person != null) {
      policies.update(person, (p) => p.max(policy), ifAbsent: () => policy);
      if (!policy.hideOwnGifts) {
        publicationRevisions.putIfAbsent(person, () => {}).add(policy.rev);
      }
    }
    final doc = isCommon && source.sourceId.isNotEmpty
        ? source.doc.wishBoundary()
        : source.doc;
    for (final collection in source.doc.collections.entries) {
      for (final id in collection.value.keys) {
        if (doc.record(collection.key, id) == null) {
          decide(source, (collection.key, id), LegacyRecordOutcome.ambiguous);
        }
      }
    }
    for (final entry in doc.collections.entries) {
      final name = !isCommon && entry.key == Collections.gifts
          ? Collections.surprises
          : entry.key;
      final isPrivate =
          name == Collections.surprises || name == Collections.wishPlans;
      for (final record in entry.value.values) {
        final key = (name, record.id);
        if (!isCommon && !isPrivate) {
          decide(source, key, LegacyRecordOutcome.ambiguous);
          continue;
        }
        (isPrivate ? private : ordinary).putIfAbsent(key, () => []).add((
          source,
          record,
        ));
      }
    }
  }
  final out = <String, Map<String, SyncRecord>>{};
  void put(_RecordKey key, SyncRecord record) =>
      out.putIfAbsent(key.$1, () => {})[key.$2] = record;

  for (final entry in ordinary.entries) {
    final trusted = entry.value.where((item) => item.$1.proven).toList();
    if (trusted.isEmpty) {
      for (final (source, _) in entry.value) {
        decide(source, entry.key, LegacyRecordOutcome.ambiguous);
      }
      continue;
    }
    final record = _mergeRecords(listId, trusted.map((item) => item.$2));
    put(entry.key, record);
    for (final (source, original) in entry.value) {
      decide(source, entry.key, switch ((
        _covers(listId, entry.key.$1, record, original),
        record.isDeleted,
        source.proven,
      )) {
        (false, _, _) => LegacyRecordOutcome.ambiguous,
        (_, _, false) => LegacyRecordOutcome.dominated,
        (_, true, _) => LegacyRecordOutcome.deleted,
        _ => LegacyRecordOutcome.covered,
      });
    }
  }

  final common = FamilyDoc(listId: listId, collections: out);
  final apart = <_RecordKey>{};
  for (final entry in private.entries) {
    final key = entry.key;
    final records = entry.value;
    final candidates = records
        .where(
          (item) =>
              item.$1.proven &&
              item.$2.id.isNotEmpty &&
              (key.$1 != Collections.surprises ||
                  !item.$2.fields.keys.any(kWishPlanOnlyFields.contains)),
        )
        .toList();
    final live = candidates.where((item) => !item.$2.isDeleted).toList();
    // A scrubbed tombstone still belongs to the authenticated scope it came
    // from. A matching record ID alone cannot authorize a deletion.
    final recipients = <String>{
      for (final (source, record) in candidates) ...[
        ?(source.slot?.personId ?? source.personId),
        if (record['recipientId'] case final String recipient) recipient,
      ],
    };
    final recipientConflict = recipients.length > 1;
    final deletedRecipient =
        key.$1 == Collections.wishPlans &&
        recipients.length == 1 &&
        _personDeleted(common, recipients.single);
    final terminal =
        deletedRecipient || candidates.any((item) => item.$2.isDeleted);
    final public = key.$1 == Collections.surprises
        ? common.record(Collections.gifts, key.$2)
        : null;
    final transfer =
        public?.isDeleted == true &&
        live.any(
          (item) =>
              item.$1.kind == LegacySourceKind.overflow ||
              item.$1.sourceId.isEmpty ||
              ((item.$1.kind == LegacySourceKind.slot ||
                      item.$1.kind == LegacySourceKind.adopted) &&
                  (item.$2[kMovedInField] == true ||
                      item.$2[kPublishSaltField] is String)),
        );
    final conflict = _conflictingIdentity(key.$1, live.map((item) => item.$2));
    final eligible = recipientConflict
        ? <_Candidate>[]
        : terminal
        ? candidates
        : live.where((item) {
            final (source, record) = item;
            return !conflict &&
                (public == null || transfer) &&
                !_possiblyCompacted(source, key, input) &&
                (source.sourceId.isEmpty ||
                    key.$1 != Collections.surprises ||
                    !_hasLegacyPublication(
                      record,
                      common,
                      publicationRevisions,
                    )) &&
                (_validPrivateRecord(key.$1, record, source.personId, common) ||
                    (source.kind == LegacySourceKind.local &&
                        !record.fields.containsKey('recipientId')));
          }).toList();

    var merged = eligible.isEmpty
        ? null
        : _mergeRecords(listId, [
            for (final item in eligible) item.$2,
            if (deletedRecipient)
              SyncRecord(
                id: key.$2,
                fields: {kDeletedField: derivedPlanDeletion},
              ),
          ]);
    if (merged != null &&
        !merged.isDeleted &&
        (!_validPrivateRecord(key.$1, merged, null, common) ||
            eligible.any(
              (item) =>
                  item.$1.personId != null &&
                  item.$1.personId != merged!['recipientId'],
            ))) {
      eligible.clear();
      merged = null;
    }
    merged ??= confirmed?.record(key.$1, key.$2);
    if (merged != null) put(key, merged);
    if (public != null &&
        !public.isDeleted &&
        confirmed?.record(Collections.gifts, key.$2)?.isDeleted != false) {
      out[Collections.gifts]!.remove(key.$2);
      for (final (source, _) in ordinary[(Collections.gifts, key.$2)]!) {
        decide(source, (
          Collections.gifts,
          key.$2,
        ), LegacyRecordOutcome.ambiguous);
      }
    }

    for (final item in records) {
      final (source, record) = item;
      final covered = _covers(listId, key.$1, merged, record);
      final scope = source.slot?.personId ?? source.personId;
      final compatible =
          !recipientConflict &&
          (scope == null || recipients.isEmpty || recipients.contains(scope)) &&
          (record.isDeleted ||
              merged?.isDeleted == true ||
              !_conflictingIdentity(key.$1, [record, ?merged]));
      final eligibleSource = eligible.contains(item);
      final outcome = !compatible || (!eligibleSource && !covered)
          ? LegacyRecordOutcome.ambiguous
          : terminal
          ? LegacyRecordOutcome.deleted
          : !eligibleSource ||
                (source.kind == LegacySourceKind.adopted &&
                    eligible.any(
                      (other) =>
                          other.$1.kind == LegacySourceKind.slot &&
                          _covers(listId, key.$1, other.$2, record),
                    ))
          ? LegacyRecordOutcome.dominated
          : transfer
          ? LegacyRecordOutcome.transferred
          : LegacyRecordOutcome.covered;
      if (outcome == LegacyRecordOutcome.ambiguous) apart.add(key);
      decide(source, key, outcome);
    }
  }

  // A late public copy for a protected person is never emitted as ordinary.
  for (final record in common.recordsIn(Collections.gifts)) {
    final person = record['recipientId'];
    if (record.isDeleted || person is! String) continue;
    if (!effectivePolicy(
      published: publishedPolicy(common, person),
      authenticated: policies[person],
      failClosed: scopedPeople.contains(person),
    ).hideOwnGifts) {
      continue;
    }
    final key = (Collections.gifts, record.id);
    final previous = confirmed?.record(Collections.gifts, record.id);
    if (previous == null) {
      out[Collections.gifts]!.remove(record.id);
    } else {
      put(key, previous);
    }
    for (final (source, original) in ordinary[key]!) {
      if (!_covers(listId, Collections.gifts, previous, original)) {
        decide(source, key, LegacyRecordOutcome.ambiguous);
      }
    }
  }

  _convertInboxes(
    listId: listId,
    common: common,
    input: input,
    apart: apart,
    pending: pending,
    rejected: rejected,
    out: out,
    decide: decide,
  );
  return LegacySurpriseConversion._(
    FamilyDoc(listId: listId, collections: out).commonBoundary(
      format: kCommonEnvelopeV4Version,
      purpose: FamilyDocPurpose.sync,
    ),
    Map.unmodifiable({
      for (final entry in decisions.entries)
        if (entry.key.isNotEmpty)
          entry.key: List<LegacyRecordDecision>.unmodifiable(
            (entry.value.keys.toList()..sort((a, b) {
                  final order = a.$1.compareTo(b.$1);
                  return order == 0 ? a.$2.compareTo(b.$2) : order;
                }))
                .map(
                  (key) => (
                    collection: key.$1,
                    id: key.$2,
                    outcome: entry.value[key]!,
                  ),
                ),
          ),
    }),
    Set.unmodifiable(pending),
    Set.unmodifiable(rejected),
  );
}

bool _hasLegacyPublication(
  SyncRecord record,
  FamilyDoc common,
  Map<String, Set<int>> revisions,
) {
  final person = record['recipientId'];
  if (person is! String) return false;
  final salt = record[kPublishSaltField];
  return (revisions[person] ?? const <int>{}).any(
    (rev) =>
        common.record(
          Collections.gifts,
          publishedGiftId(
            listId: common.listId,
            personId: person,
            giftId: record.id,
            salt: salt is String ? salt : '',
            rev: rev,
          ),
        ) !=
        null,
  );
}

bool _possiblyCompacted(
  LegacyOpenedSource source,
  _RecordKey key,
  List<LegacyOpenedSource> input,
) {
  final slot = source.slot;
  if (slot == null) return false;
  final version = SlotVersion(slot.epoch, slot.revision);
  final legacyName = key.$1 == Collections.surprises
      ? Collections.gifts
      : key.$1;
  return input.any((other) {
    final next = other.slot;
    if (!other.proven ||
        (other.kind != LegacySourceKind.slot &&
            other.kind != LegacySourceKind.adopted) ||
        next == null ||
        next.personId != slot.personId ||
        other.doc.record(legacyName, key.$2) != null) {
      return false;
    }
    final successor =
        next.writer == slot.writer &&
        next.writerRecord == slot.writerRecord &&
        SlotVersion(next.epoch, next.revision).compareTo(version) > 0;
    // Older readers didn't encode the kid in seen. A mark can flag a
    // possible compaction, but cannot establish a deletion or coverage.
    final seen = other.seen[slot.writer];
    return successor || (seen != null && seen.compareTo(version) >= 0);
  });
}

bool _conflictingIdentity(String collection, Iterable<SyncRecord> records) {
  final fields = collection == Collections.wishPlans
      ? const ['recipientId', 'sourceWishId', 'claimantPersonId']
      : const ['recipientId'];
  return fields.any(
    (field) =>
        records
            .where((r) => r.fields.containsKey(field))
            .map((r) => r[field])
            .toSet()
            .length >
        1,
  );
}

bool _personDeleted(FamilyDoc common, String person) =>
    common.record(Collections.recipients, person)?.isDeleted == true;

bool _validPrivateRecord(
  String name,
  SyncRecord record,
  String? personId,
  FamilyDoc common,
) {
  final target = record['recipientId'];
  if (record.id.isEmpty ||
      target is! String ||
      target.isEmpty ||
      (personId != null && target != personId)) {
    return false;
  }
  return name == Collections.wishPlans
      ? WishPlan.fromCommonRecord(record, common: common) != null
      : Gift.fromRecord(record) != null &&
            common.record(Collections.recipients, target)?.isDeleted == false &&
            !record.fields.keys.any(kWishPlanOnlyFields.contains);
}

FamilyDoc _one(String listId, String name, SyncRecord record) => FamilyDoc(
  listId: listId,
  collections: {
    name: {record.id: record},
  },
);

SyncRecord _mergeRecords(String listId, Iterable<SyncRecord> records) {
  var doc = FamilyDoc.empty(listId);
  for (final record in records) {
    doc = doc.merge(_one(listId, Collections.gifts, record));
  }
  return doc.recordsIn(Collections.gifts).single;
}

bool _covers(
  String listId,
  String name,
  SyncRecord? actual,
  SyncRecord expected,
) {
  if (actual == null) return false;
  // The caller verifies the scope of a legacy delta. Compare its fields
  // without requiring it to repeat the recipient of the reconstructed gift.
  final collection =
      name == Collections.surprises &&
          !expected.fields.containsKey('recipientId')
      ? Collections.gifts
      : name;
  return _one(
    listId,
    collection,
    actual,
  ).covers(_one(listId, collection, expected.scrubbed()));
}

void _convertInboxes({
  required String listId,
  required FamilyDoc common,
  required List<LegacyOpenedSource> input,
  required Set<_RecordKey> apart,
  required Set<String> pending,
  required Set<String> rejected,
  required Map<String, Map<String, SyncRecord>> out,
  required void Function(
    LegacyOpenedSource source,
    _RecordKey key,
    LegacyRecordOutcome outcome,
  )
  decide,
}) {
  final collected = {
    for (final source in input.where((s) => s.proven && s.web == null))
      source.sourceId,
  };
  final processed = <String>{};
  final tombstones = <String, int>{};
  // Signed inboxes precede offline actions, ordered by exact writer revision.
  final webSources = input.where((source) => source.web != null).toList()
    ..sort((a, b) {
      final ak = a.web!.delivery ?? a.slot;
      final bk = b.web!.delivery ?? b.slot;
      final byKind = a.kind.index.compareTo(b.kind.index);
      if (byKind != 0) return byKind;
      if (a.kind == LegacySourceKind.queue) {
        final byWriter = a.web!.webId.compareTo(b.web!.webId);
        if (byWriter != 0) return byWriter;
        final byQueue = (a.web!.queueRevision ?? 0).compareTo(
          b.web!.queueRevision ?? 0,
        );
        if (byQueue != 0) return byQueue;
      }
      final byEpoch = (ak?.epoch ?? 0).compareTo(bk?.epoch ?? 0);
      if (byEpoch != 0) return byEpoch;
      final byRev = (ak?.revision ?? 0).compareTo(bk?.revision ?? 0);
      if (byRev != 0) return byRev;
      final byId = a.sourceId.compareTo(b.sourceId);
      if (byId != 0) return byId;
      if (a.proven != b.proven) return a.proven ? -1 : 1;
      final aw = a.web!;
      final bw = b.web!;
      if (aw.plansAllowed != bw.plansAllowed) return aw.plansAllowed ? 1 : -1;
      final byBudget = aw.tombstoneBudget.compareTo(bw.tombstoneBudget);
      return byBudget == 0 ? aw.nowMillis.compareTo(bw.nowMillis) : byBudget;
    });
  for (final source in webSources) {
    if (!processed.add(source.sourceId)) continue;
    final web = source.web!;
    final person = source.personId!;
    final delivery = web.delivery ?? source.slot;
    final history = delivery == null
        ? (ambiguous: false, acknowledgements: const <LegacyOpenedSource>[])
        : _inboxHistory(input, source, delivery);
    final version = delivery == null
        ? null
        : SlotVersion(delivery.epoch, delivery.revision);
    final wasRejected = history.acknowledgements.any(
      (s) => s.rejectedInboxes[web.webId] == version,
    );
    final changes = <(_RecordKey, SyncRecord)>[
      for (final name in kScopeCollectionNames)
        for (final record in source.doc.recordsIn(name))
          (
            (
              name == Collections.gifts ? Collections.surprises : name,
              record.id,
            ),
            _cleanInboxRecord(record),
          ),
    ];
    if (wasRejected) {
      rejected.add(source.sourceId);
      for (final (key, _) in changes) {
        decide(source, key, LegacyRecordOutcome.rejected);
      }
      continue;
    }
    final original = web.slot;
    if (history.ambiguous ||
        !source.proven ||
        (original != null &&
            validateWebInbox(original, nowMillis: web.nowMillis) != null)) {
      pending.add(source.sourceId);
      for (final (key, _) in changes) {
        decide(source, key, LegacyRecordOutcome.ambiguous);
      }
      continue;
    }

    final complete = collected.containsAll(web.requiredScopeSources);
    final scope = FamilyDoc(
      listId: listId,
      collections: {
        for (final name in kScopeCollectionNames)
          name: {
            for (final record
                in (out[name == Collections.gifts
                            ? Collections.surprises
                            : name]
                        ?.values ??
                    const <SyncRecord>[]))
              if (record.isDeleted || record['recipientId'] == person)
                record.id: record,
          },
      },
    );
    final candidates = <String, Map<String, SyncRecord>>{};
    final deletedRecipient = _personDeleted(common, person);
    for (final (key, record) in changes) {
      final current = out[key.$1]?[key.$2];
      final samePerson =
          current == null ||
          current.isDeleted ||
          current['recipientId'] == person;
      final covered = samePerson && _covers(listId, key.$1, current, record);
      final acknowledged = history.acknowledgements.any(
        (s) =>
            key.$1 != Collections.wishPlans ||
            s.planInboxSeen[web.webId] == version,
      );
      if (key.$1 == Collections.wishPlans &&
          deletedRecipient &&
          samePerson &&
          !apart.contains(key) &&
          (record['recipientId'] == null || record['recipientId'] == person)) {
        out.putIfAbsent(key.$1, () => {})[key.$2] = _mergeRecords(listId, [
          ?current,
          record,
          SyncRecord(id: key.$2, fields: {kDeletedField: derivedPlanDeletion}),
        ]);
        decide(source, key, LegacyRecordOutcome.deleted);
      } else if (current?.isDeleted == true) {
        decide(source, key, LegacyRecordOutcome.deleted);
      } else if (covered) {
        decide(source, key, LegacyRecordOutcome.dominated);
      } else if (!source.proven ||
          !complete ||
          acknowledged ||
          apart.contains(key) ||
          !samePerson ||
          (key.$1 == Collections.surprises &&
              current == null &&
              common.record(Collections.gifts, key.$2) != null)) {
        decide(source, key, LegacyRecordOutcome.ambiguous);
      } else {
        final name = key.$1 == Collections.surprises
            ? Collections.gifts
            : key.$1;
        candidates.putIfAbsent(name, () => {})[key.$2] = source.doc.record(
          name,
          key.$2,
        )!;
      }
    }
    if (candidates.isEmpty) continue;

    var delta = FamilyDoc(listId: listId, collections: candidates);
    final queued = web.entry;
    if (queued != null) {
      delta = buildWebInbox(
        personId: person,
        scope: scope,
        entries: [
          WebInboxEntry(
            id: queued.id,
            delta: delta,
            newGifts: queued.newGifts,
            newPlans: queued.newPlans,
          ),
        ],
        webPersonId: web.webPersonId,
        plansAllowed: web.plansAllowed,
      ).doc;
    }
    final opened = OpenedSlot(
      header:
          original?.header ??
          SlotHeader(
            listId: listId,
            personId: person,
            epoch: 0,
            writer: web.webId,
            revision: 0,
            policy: PolicyState.initial,
            kid: '',
          ),
      doc: delta,
      seen: const {},
      foreignRecords: original?.foreignRecords ?? 0,
    );
    final result = absorbWebInbox(
      scope: scope,
      inbox: opened,
      nowMillis: web.nowMillis,
      tombstoneBudget: web.tombstoneBudget - (tombstones[web.webPersonId] ?? 0),
      webPersonId: web.webPersonId,
      common: common,
      plansAllowed: web.plansAllowed,
    );
    for (final entry in candidates.entries) {
      final name = entry.key == Collections.gifts
          ? Collections.surprises
          : entry.key;
      for (final original in entry.value.values) {
        final key = (name, original.id);
        final merged = result.scope.record(entry.key, original.id);
        final record = _cleanInboxRecord(original);
        if (result.rejected != null ||
            result.waiting ||
            merged == null ||
            !_covers(listId, name, merged, record) ||
            (!merged.isDeleted &&
                !_validPrivateRecord(name, merged, person, common))) {
          decide(source, key, LegacyRecordOutcome.ambiguous);
          continue;
        }
        out.putIfAbsent(name, () => {})[merged.id] = merged;
        decide(
          source,
          key,
          merged.isDeleted
              ? LegacyRecordOutcome.deleted
              : LegacyRecordOutcome.covered,
        );
      }
    }
    tombstones.update(
      web.webPersonId,
      (count) => count + result.tombstones,
      ifAbsent: () => result.tombstones,
    );
  }
}

({bool ambiguous, List<LegacyOpenedSource> acknowledgements}) _inboxHistory(
  List<LegacyOpenedSource> input,
  LegacyOpenedSource source,
  LegacySlotIdentity delivery,
) {
  final ambiguous = input
      .map((s) => s.web?.delivery ?? s.slot)
      .nonNulls
      .any(
        (other) =>
            other.writer == delivery.writer &&
            other.personId == delivery.personId &&
            other.epoch == delivery.epoch &&
            other.revision == delivery.revision &&
            other != delivery,
      );
  if (ambiguous) return (ambiguous: true, acknowledgements: const []);
  final deliveredAt = source.web!.deliveryRowVersion ?? source.rowVersion;
  if (deliveredAt == null) {
    return (ambiguous: false, acknowledgements: const []);
  }
  final version = SlotVersion(delivery.epoch, delivery.revision);
  return (
    ambiguous: false,
    acknowledgements: input
        .where(
          (s) =>
              s.proven &&
              s.kind == LegacySourceKind.slot &&
              s.personId == delivery.personId &&
              s.writerPersonId == source.web!.webPersonId &&
              s.rowVersion != null &&
              s.rowVersion! > deliveredAt &&
              s.seen[delivery.writer] == version,
        )
        .toList(),
  );
}

SyncRecord _cleanInboxRecord(SyncRecord record) => SyncRecord(
  id: record.id,
  fields: {
    for (final field in record.fields.entries)
      if (field.key != kWebNewField &&
          field.key != kMovedInField &&
          field.key != kPublishSaltField)
        field.key: field.value,
  },
);
