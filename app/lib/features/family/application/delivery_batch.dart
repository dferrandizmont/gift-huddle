import '../../../core/sync/device_registry.dart';
import '../../../core/sync/family_doc.dart';
import '../../../core/sync/hlc.dart';
import '../../../core/sync/model.dart';
import '../../../core/sync/protected_envelope.dart';
import '../../../core/sync/wish_plan.dart';
import '../domain/next_occasion.dart';
import '../domain/occasion_edition.dart';

typedef DeliveryTarget = ({String collection, String id});
typedef DeliveryStamp = ({String person, String status, Hlc stamp});

/// One operation, evaluated only against records admitted by the caller.
class DeliveryBatch {
  DeliveryBatch(this.ids, {this.carry = false})
    : access = null,
      previous = const {};

  DeliveryBatch.undo(this.access, this.previous)
    : ids = previous.keys.toSet(),
      carry = false;

  final Set<String> ids;
  final bool carry;
  final Object? access;
  final Map<String, DeliveryStamp> previous;
  final written = <String, DeliveryStamp>{};
  int kept = 0;

  FamilyDoc apply(
    FamilyDoc doc,
    String node,
    Iterable<DeliveryTarget> targets, {
    required DateTime today,
    RegistryView? registry,
    bool commonV4 = false,
    bool privateScope = false,
    SlotLimits limits = const SlotLimits(),
    FamilyDoc? common,
  }) {
    final old = <String, String>{};
    final changes =
        <({String collection, String id, Map<String, Object?> fields})>[];
    var trial = doc;
    // Hidden records must never move a delivery across the date boundary.
    final field = carry ? 'occasionId' : 'status';
    Hlc? last;
    for (final target in targets) {
      final stamp = doc
          .record(target.collection, target.id)
          ?.field(field)
          ?.stamp;
      if (stamp != null && (last == null || stamp > last)) last = stamp;
    }
    final clock = HlcClock(node: node, last: last);
    for (final (:collection, :id) in targets) {
      final record = doc.record(collection, id)!;
      final plan = collection == Collections.wishPlans;
      if (plan &&
          (carry ||
              registry == null ||
              record['claimantPersonId'] != registry.myPerson)) {
        continue;
      }
      if (carry) {
        final gift = Gift.fromRecord(record);
        final occasionId = gift?.occasionId;
        if (gift == null ||
            gift.status != GiftStatus.idea ||
            occasionId == null) {
          continue;
        }
        final occasionRecord = (common ?? doc).record(
          Collections.occasions,
          occasionId,
        );
        final occasion = occasionRecord == null
            ? null
            : Occasion.fromRecord(occasionRecord);
        if (occasion == null || !occasion.recurring) {
          continue;
        }
        final edition = editionOf(gift, occasion);
        final next = nextDateOf(occasion, today);
        if (edition == null || next == null || edition.year >= next.year) {
          continue;
        }
        changes.add((
          collection: collection,
          id: id,
          fields: {'occasionId': occasionId},
        ));
        continue;
      }
      final status = record.field('status');
      if (status == null || status.value is! String) continue;
      final undo = previous[id];
      if (undo != null && undo.stamp != status.stamp) {
        if (status.stamp > undo.stamp) kept++;
        continue;
      }
      if (undo == null && status.value == GiftStatus.delivered.name) continue;
      final value = undo?.status ?? GiftStatus.delivered.name;
      if (plan) {
        // Same claimant, field and capacity validation as WishService.editPlan.
        final write = trial.editPlan(
          clock,
          registry!,
          id,
          PrivatePlanPatch(status: GiftStatus.fromName(value)),
          commonFormat: commonV4,
          limits: limits,
        );
        if (!write.ok) continue;
        trial = write.scope;
      }
      old[id] = status.value as String;
      changes.add((collection: collection, id: id, fields: {'status': value}));
    }
    // Carry deliberately writes the same value with a fresh stamp.
    final next = doc.setTogether(clock, changes);
    for (final (:collection, :id, :fields) in changes) {
      final record = next.record(collection, id)!;
      if (privateScope && surpriseRecordBytes(record) > kMaxSurpriseGiftBytes) {
        continue;
      }
      written[id] = (
        person: record['recipientId'] as String,
        status: old[id] ?? '',
        stamp: record.field(fields.keys.single)!.stamp,
      );
    }
    if (!privateScope ||
        changes.every((change) => written.containsKey(change.id))) {
      return next;
    }
    // A longer clock node can push an existing record over the old wire cap.
    return doc.merge(
      FamilyDoc(
        listId: doc.listId,
        collections: {
          for (final collection in {
            for (final change in changes) change.collection,
          })
            collection: {
              for (final change in changes)
                if (change.collection == collection &&
                    written.containsKey(change.id))
                  change.id: next.record(collection, change.id)!,
            },
        },
      ),
    );
  }
}

FamilyDoc writeEditionBudget(
  FamilyDoc doc,
  HlcClock clock,
  EditionKey edition,
  int? cents,
  DateTime today,
) {
  final value = Occasion.checkedBudgetCents(cents);
  final id = edition.occasionId;
  if (id == null) return doc;
  final record = doc.record(Collections.occasions, id);
  final occasion = record == null ? null : Occasion.fromRecord(record);
  if (occasion == null) return doc;
  final year = edition.year;
  if (celebrationIn(occasion, year) == null ||
      (!occasion.recurring && year != occasion.year)) {
    return doc;
  }
  final current = currentEditionYear(occasion, today) == year;
  final previous = Occasion.budgetFieldFor(year - 1);
  return doc.set(clock, Collections.occasions, id, {
    if (current && occasion.recurring && record!.field(previous) == null)
      previous: occasion.budgetCents,
    if (current) Occasion.budgetField: value,
    Occasion.budgetFieldFor(year): value,
  });
}
