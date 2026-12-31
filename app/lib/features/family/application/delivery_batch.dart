import '../../../core/sync/device_registry.dart';
import '../../../core/sync/family_doc.dart';
import '../../../core/sync/hlc.dart';
import '../../../core/sync/model.dart';
import '../../../core/sync/protected_envelope.dart';
import '../../../core/sync/wish.dart';
import '../../../core/sync/wish_plan.dart';
import '../domain/next_occasion.dart';
import '../domain/occasion_edition.dart';

typedef DeliveryTarget = ({String collection, String id});
typedef DeliveryStamp = ({String person, String status, Hlc stamp});
typedef DeliverySelection = ({
  String recipientId,
  String? occasionId,
  EditionKey? edition,
  DateTime? celebration,
  GiftStatus status,
});

DeliverySelection deliverySelectionOf(Gift gift, Occasion? occasion) {
  final edition = editionOf(gift, occasion);
  return (
    recipientId: gift.recipientId,
    occasionId: gift.occasionId,
    edition: edition,
    celebration: occasion == null || edition == null
        ? null
        : celebrationIn(occasion, edition.year),
    status: gift.status,
  );
}

Gift _deliveryPlanGift(WishPlan plan, FamilyDoc common, DateTime today) {
  final source = common.record(Collections.wishes, plan.sourceWishId);
  final schedule = plan.scheduleFor(
    source == null ? null : Wish.fromRecord(source),
    today.year,
  );
  return plan.toGiftForAuthorizedView(
    year: schedule.year,
    occasionId: schedule.occasionId,
  );
}

bool matchesDeliveryReview(
  SyncRecord record,
  String collection,
  FamilyDoc common,
  DateTime today,
  DeliverySelection? reviewed, {
  required bool Function(WishPlan) hasConflict,
}) {
  final Gift? gift;
  if (collection == Collections.wishPlans) {
    final plan = WishPlan.fromRecord(record, common: common);
    if (plan == null || hasConflict(plan)) return false;
    gift = _deliveryPlanGift(plan, common, today);
  } else {
    gift = Gift.fromRecord(record);
  }
  if (gift == null || gift.status == GiftStatus.delivered) return false;
  final recipient = common.record(Collections.recipients, gift.recipientId);
  if (recipient?.isDeleted == true || recipient?['archived'] == true) {
    return false;
  }
  final occasionId = gift.occasionId;
  final occasionRecord = occasionId == null
      ? null
      : common.record(Collections.occasions, occasionId);
  final occasion = occasionRecord == null
      ? null
      : Occasion.fromRecord(occasionRecord);
  return occasion?.archived != true &&
      occasionRecord?.isDeleted != true &&
      reviewed == deliverySelectionOf(gift, occasion);
}

Set<(String, String)> _conflictingClaims(
  FamilyDoc doc,
  FamilyDoc common,
  Set<String>? visiblePlanIds,
) {
  final seen = <(String, String)>{};
  final conflicts = <(String, String)>{};
  for (final plan in doc.readLivePlans(common: common)) {
    if (visiblePlanIds != null && !visiblePlanIds.contains(plan.planId)) {
      continue;
    }
    final wish = (plan.recipientId, plan.sourceWishId);
    if (!seen.add(wish)) conflicts.add(wish);
  }
  return conflicts;
}

/// One operation, evaluated only against records admitted by the caller.
class DeliveryBatch {
  DeliveryBatch(this.ids, {this.carry = false, this.reviewed = const {}})
    : access = null,
      previous = const {};

  DeliveryBatch.undo(this.access, this.previous)
    : ids = previous.keys.toSet(),
      reviewed = const {},
      carry = false;

  final Set<String> ids;
  final bool carry;
  final Object? access;
  final Map<String, DeliveryStamp> previous;
  final Map<String, DeliverySelection> reviewed;
  final written = <String, DeliveryStamp>{};
  int kept = 0;

  FamilyDoc apply(
    FamilyDoc doc,
    String node,
    Iterable<DeliveryTarget> targets, {
    required DateTime today,
    DateTime Function()? stampNow,
    RegistryView? registry,
    bool commonV4 = false,
    bool privateScope = false,
    SlotLimits limits = const SlotLimits(),
    FamilyDoc? common,
    Set<String>? visiblePlanIds,
  }) {
    final old = <String, String>{};
    final changes =
        <({String collection, String id, Map<String, Object?> fields})>[];
    var trial = doc;
    // Only admitted targets may move the clock across the date boundary.
    final field = carry ? 'occasionId' : 'status';
    Hlc? last;
    final eligible = <DeliveryTarget>[];
    final schedule = common ?? doc;
    late final conflicts = _conflictingClaims(doc, schedule, visiblePlanIds);
    for (final target in targets) {
      final record = doc.record(target.collection, target.id);
      if (record == null) continue;
      if (!carry &&
          access == null &&
          !matchesDeliveryReview(
            record,
            target.collection,
            schedule,
            today,
            reviewed[target.id],
            hasConflict: (plan) =>
                conflicts.contains((plan.recipientId, plan.sourceWishId)),
          )) {
        continue;
      }
      eligible.add(target);
      final stamp = record.field(field)?.stamp;
      if (stamp != null && (last == null || stamp > last)) last = stamp;
    }
    final clock = HlcClock(node: node, last: last, physicalNow: stampNow);
    for (final (:collection, :id) in eligible) {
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
  var historical = doc;
  if (current && occasion.recurring) {
    historical = _preservePriorBudget(doc, record!, occasion, year);
  }
  return historical.set(clock, Collections.occasions, id, {
    if (current) Occasion.budgetField: value,
    Occasion.budgetFieldFor(year): value,
  });
}

FamilyDoc _preservePriorBudget(
  FamilyDoc doc,
  SyncRecord record,
  Occasion occasion,
  int year,
) {
  final before = Occasion.budgetFieldBefore(year);
  final previous = Occasion.budgetFieldFor(year - 1);
  const missing = FieldValue(
    value: null,
    stamp: Hlc(millis: 0, counter: 0, node: 'budget'),
  );
  final base = record.field(Occasion.budgetField);
  final prior = occasion.budgetValueFor(year - 1, current: false);
  final annual = record.field(previous);
  final frozen = {
    if (record.field(before) == null) before: base ?? missing,
    if (annual == null)
      previous: inheritedAnnualBudget(prior ?? base ?? missing)
    else if (base != null && identical(prior, base))
      previous: base,
  };
  if (frozen.isEmpty) return doc;
  return FamilyDoc(
    listId: doc.listId,
    collections: {
      ...doc.collections,
      Collections.occasions: {
        ...doc.collections[Collections.occasions]!,
        record.id: SyncRecord(
          id: record.id,
          fields: {...record.fields, ...frozen},
        ),
      },
    },
  );
}

FamilyDoc writeCurrentEditionBudget(
  FamilyDoc doc,
  HlcClock clock,
  String id,
  int? cents,
  DateTime today,
) {
  final record = doc.record(Collections.occasions, id);
  if (record == null || record.isDeleted) return doc;
  final occasion = Occasion.fromRecord(record);
  final year = occasion == null ? null : currentEditionYear(occasion, today);
  if (year != null) {
    return writeEditionBudget(
      doc,
      clock,
      (occasionId: id, year: year),
      cents,
      today,
    );
  }
  // Some older one-off occasions have no year.
  return doc.set(clock, Collections.occasions, id, {
    Occasion.budgetField: Occasion.checkedBudgetCents(cents),
  });
}
