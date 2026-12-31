import 'package:clock/clock.dart';

import 'access_policy.dart';
import 'device_keys.dart' show constantTimeEquals;
import 'device_registry.dart';
import 'family_doc.dart';
import 'model.dart';
import 'wish.dart';
import 'wish_boundary.dart' show kWishPlanOnlyFields;
import 'wish_plan.dart';

enum PersonIdentityState {
  local,
  approved,
  unknown,
  ambiguous,
  pending,
  revoked,
  transitioning,
  historical,
  webApproved,
  webUnapproved,
}

/// Identity evidence for this generation. A local choice cannot open data
/// inherited from a shared generation.
final class PersonViewIdentity {
  const PersonViewIdentity({
    required this.state,
    this.listId,
    this.personId,
    this.localPersonId,
    this.ownHiddenPeople = const {},
    this.rules = IdentityRules.legacy,
    bool? hideCurrentOwn,
  });

  factory PersonViewIdentity.mobile({
    required RegistryView registry,
    required String? localPersonId,
    Set<String> history = const {},
  }) {
    final person = registry.myPerson;
    if (registry.rules == IdentityRules.common4) {
      final state = switch (registry) {
        _ when registry.selfRevoked => PersonIdentityState.revoked,
        _
            when registry.self.kind == DeviceKind.mobile &&
                registry.selfApproved &&
                person != null &&
                registry.livePeople.contains(person) =>
          PersonIdentityState.approved,
        _ => PersonIdentityState.unknown,
      };
      return _common4(
        registry,
        state: state,
        localPersonId: localPersonId,
        history: history,
      );
    }
    final state = switch (registry) {
      _ when registry.selfRevoked => PersonIdentityState.revoked,
      _ when registry.revokedByOthers => PersonIdentityState.ambiguous,
      _ when registry.self.kind != DeviceKind.mobile =>
        PersonIdentityState.unknown,
      _
          when !registry.selfApproved ||
              (!registry.approvedByActive && !registry.aloneAmongLiveMobiles) =>
        PersonIdentityState.pending,
      _ when person != localPersonId => PersonIdentityState.transitioning,
      _ when person == null || !registry.livePeople.contains(person) =>
        PersonIdentityState.unknown,
      _ => PersonIdentityState.approved,
    };
    return PersonViewIdentity(
      state: state,
      listId: registry.listId,
      personId: person,
      localPersonId: localPersonId,
      ownHiddenPeople: {
        ...history,
        if (state != PersonIdentityState.approved)
          for (final record in registry.registry.records)
            if (record.deviceId == registry.me) ?record.personId,
      },
    );
  }

  /// [root] is the verified registry view of the mobile that paired this web.
  factory PersonViewIdentity.web({
    required RegistryView root,
    required String webDeviceId,
    String? localPersonId,
    Set<String> rootHistory = const {},
  }) {
    if (root.rules == IdentityRules.common4) {
      return _common4(
        root,
        state: root.ownWebs().any((web) => web.deviceId == webDeviceId)
            ? PersonIdentityState.webApproved
            : PersonIdentityState.webUnapproved,
        localPersonId: localPersonId,
        history: rootHistory,
      );
    }
    final person = root.member(webDeviceId)?.personId;
    final state = switch (root) {
      _
          when !root.selfRevoked &&
              !root.revokedByOthers &&
              !root.revoked.contains(webDeviceId) &&
              !root.explicitlyRevoked.contains(webDeviceId) &&
              person != null &&
              (localPersonId == null || localPersonId == person) &&
              (root.approvedByActive || root.aloneAmongLiveMobiles) &&
              root.ownWebs().any((web) => web.deviceId == webDeviceId) =>
        PersonIdentityState.webApproved,
      _ => PersonIdentityState.webUnapproved,
    };
    return PersonViewIdentity(
      state: state,
      listId: root.listId,
      personId: person,
      localPersonId: localPersonId,
      ownHiddenPeople: {
        ...rootHistory,
        ?root.myPerson,
        if (state != PersonIdentityState.webApproved)
          for (final record in root.registry.records)
            if (record.deviceId == root.me || record.deviceId == webDeviceId)
              ?record.personId,
      },
    );
  }

  /// The people of the earlier records of the device of [mobile], whose gifts
  /// RG 4 never shows there again.
  static Set<String> formerPeopleOf(RegistryView mobile) {
    final self = mobile.self;
    return {
      for (final record in mobile.registry.records)
        if (record.deviceId == self.deviceId &&
            record.kind == self.kind &&
            record.digest != self.recordDigest &&
            constantTimeEquals(record.keys.signing, self.signingKey))
          ?record.personId,
    };
  }

  static PersonViewIdentity _common4(
    RegistryView mobile, {
    required PersonIdentityState state,
    required String? localPersonId,
    required Set<String> history,
  }) {
    final self = mobile.self;
    final former = {...history, ...formerPeopleOf(mobile)};
    return PersonViewIdentity(
      state: state,
      listId: mobile.listId,
      personId: self.personId,
      localPersonId: localPersonId,
      ownHiddenPeople: {...former, ?self.personId},
      rules: mobile.rules,
    );
  }

  final PersonIdentityState state;
  final String? listId;
  final String? personId;
  final String? localPersonId;
  final Set<String> ownHiddenPeople;
  final IdentityRules rules;

  PersonViewIdentity _frozen() => PersonViewIdentity(
    state: state,
    listId: listId,
    personId: personId,
    localPersonId: localPersonId,
    ownHiddenPeople: Set.unmodifiable(ownHiddenPeople),
    rules: rules,
  );

  /// Whether both open the same view. [PersonViewCache] relies on it: compare
  /// here, and copy in [_frozen], every field that [PersonView.fromDoc] reads.
  bool sameEvidence(PersonViewIdentity other) =>
      state == other.state &&
      listId == other.listId &&
      personId == other.personId &&
      localPersonId == other.localPersonId &&
      rules == other.rules &&
      _sameSet(ownHiddenPeople, other.ownHiddenPeople);
}

/// Keeps the latest projection after the caller has verified the evidence.
final class PersonViewCache {
  ({FamilyDoc doc, PersonViewIdentity evidence, int year, PersonView view})?
  _base;
  ({Set<String> hiddenGiftIds, PersonView view})? _pending;

  PersonView project(
    FamilyDoc doc,
    PersonViewIdentity evidence, {
    Set<String> Function(PersonView)? pendingGiftIds,
  }) {
    final year = clock.now().year;
    final previous = _base;
    final PersonView view;
    if (previous != null &&
        identical(previous.doc, doc) &&
        previous.year == year &&
        previous.evidence.sameEvidence(evidence)) {
      view = previous.view;
    } else {
      view = PersonView.fromDoc(doc, evidence);
      _base = (doc: doc, evidence: evidence._frozen(), year: year, view: view);
      _pending = null;
    }

    if (pendingGiftIds == null) return view;
    final hiddenGiftIds = pendingGiftIds(view);
    if (hiddenGiftIds.isEmpty) {
      _pending = null;
      return view;
    }
    final pending = _pending;
    if (pending != null && _sameSet(pending.hiddenGiftIds, hiddenGiftIds)) {
      return pending.view;
    }
    final filtered = view._withoutGifts(hiddenGiftIds);
    _pending = (hiddenGiftIds: Set.unmodifiable(hiddenGiftIds), view: filtered);
    return filtered;
  }
}

/// An RG 4 view for one identity. Use the original document for storage and
/// merge. [doc] contains only records admitted to this view.
final class PersonView {
  PersonView._(
    this.doc,
    this.canWrite,
    this.hasApprovedIdentity,
    this.personId,
    this.ownPeople,
  );

  factory PersonView.mobile(
    FamilyDoc full, {
    required RegistryView registry,
    required String? localPersonId,
    Set<String> history = const {},
    Set<String> hiddenGiftIds = const {},
  }) => PersonView.fromDoc(
    full,
    PersonViewIdentity.mobile(
      registry: registry,
      localPersonId: localPersonId,
      history: history,
    ),
    hiddenGiftIds: hiddenGiftIds,
  );

  /// [pairingMobile] is the verified view of the mobile selected at pairing.
  factory PersonView.web(
    FamilyDoc full, {
    required RegistryView pairingMobile,
    required String webDeviceId,
    String? localPersonId,
    Set<String> rootHistory = const {},
    Set<String> hiddenGiftIds = const {},
  }) => PersonView.fromDoc(
    full,
    PersonViewIdentity.web(
      root: pairingMobile,
      webDeviceId: webDeviceId,
      localPersonId: localPersonId,
      rootHistory: rootHistory,
    ),
    hiddenGiftIds: hiddenGiftIds,
  );

  factory PersonView.fromDoc(
    FamilyDoc full,
    PersonViewIdentity evidence, {
    Set<String> hiddenGiftIds = const {},
  }) {
    final identity = evidence.listId == null || evidence.listId == full.listId
        ? evidence
        : PersonViewIdentity(
            state: PersonIdentityState.unknown,
            rules: evidence.rules,
          );
    final common4 = identity.rules == IdentityRules.common4;
    if (common4) full = full.reconcileGiftRelocations();
    final people = livePeopleOf(full);
    final person = identity.personId;
    final local =
        identity.state == PersonIdentityState.local &&
        (common4 || identity.ownHiddenPeople.isEmpty);
    final approved =
        (identity.state == PersonIdentityState.approved ||
            identity.state == PersonIdentityState.webApproved) &&
        person != null &&
        people.contains(person) &&
        (common4 ||
            identity.localPersonId == null ||
            identity.localPersonId == person);
    final own = {...identity.ownHiddenPeople, ?person, ?identity.localPersonId};
    final currentOwn = {?person, ?identity.localPersonId};
    final canSeeOrdinary =
        approved ||
        local ||
        (!common4 &&
            identity.state != PersonIdentityState.webApproved &&
            identity.state != PersonIdentityState.webUnapproved &&
            identity.ownHiddenPeople.isNotEmpty);
    final gifts = <String, SyncRecord>{};
    final surprises = <String, SyncRecord>{};
    for (final record in full.recordsIn(Collections.gifts)) {
      final recipient = record['recipientId'];
      if (!canSeeOrdinary ||
          record.isDeleted ||
          recipient is! String ||
          !people.contains(recipient) ||
          (!approved && !local && own.contains(recipient)) ||
          (own.contains(recipient) &&
              (common4 ||
                  !currentOwn.contains(recipient) ||
                  (publishedPolicy(full, recipient)?.hideOwnGifts ??
                      !local))) ||
          hiddenGiftIds.contains(record.id) ||
          full.hasGiftRecipientConflict(record.id) ||
          record.fields.keys.any(kWishPlanOnlyFields.contains) ||
          Gift.fromRecord(record) == null) {
        continue;
      }
      gifts[record.id] = record;
    }
    if (approved) {
      for (final record in full.recordsIn(Collections.surprises)) {
        if (_visibleSurprise(full, record, own, hiddenGiftIds) != null) {
          surprises[record.id] = record;
          gifts.remove(record.id);
        }
      }
    }
    final wishes = <String, SyncRecord>{};
    if (!common4 || local || approved) {
      for (final record in full.normalizedWishes().recordsIn(
        Collections.wishes,
      )) {
        if (Wish.fromRecord(record) case final Wish wish
            when people.contains(wish.recipientId) &&
                validateWishRecord(record) == null) {
          wishes[record.id] = record;
        }
      }
    }
    final plans = <String, SyncRecord>{};
    if (approved) {
      for (final record in full.recordsIn(Collections.wishPlans)) {
        if (own.contains(record['recipientId'])) continue;
        final plan = WishPlan.fromCommonRecord(record, common: full);
        if (plan == null) continue;
        final source = full.record(Collections.wishes, plan.sourceWishId);
        if (!wishes.containsKey(plan.sourceWishId)) {
          if (plan.claimantPersonId != person ||
              (source != null && !source.isDeleted)) {
            continue;
          }
          if (source != null) wishes[source.id] = source.scrubbed();
        }
        if (source?.isDeleted == true && plan.claimantPersonId != person) {
          continue;
        }
        plans[record.id] = record;
      }
    }
    return PersonView._(
      FamilyDoc(
        listId: full.listId,
        collections: {
          for (final collection in [
            Collections.recipients,
            Collections.givers,
            Collections.occasions,
          ])
            collection: _orderedRecords({
              for (final record in full.recordsIn(collection))
                record.id: record.scrubbed(),
            }),
          Collections.gifts: _orderedRecords(gifts),
          Collections.surprises: _orderedRecords(surprises),
          Collections.wishes: _orderedRecords(wishes),
          Collections.wishPlans: _orderedRecords(plans),
        },
      ),
      approved || local,
      approved,
      approved || local ? person : null,
      Set.unmodifiable(own),
    );
  }

  final FamilyDoc doc;
  final bool canWrite;
  final bool hasApprovedIdentity;
  final String? personId;
  final Set<String> ownPeople;

  PersonView _withoutGifts(Set<String> ids) => PersonView._(
    FamilyDoc(
      listId: doc.listId,
      collections: {
        ...doc.collections,
        for (final collection in [Collections.gifts, Collections.surprises])
          collection: {
            for (final entry in doc.collections[collection]!.entries)
              if (!ids.contains(entry.key)) entry.key: entry.value,
          },
      },
    ),
    canWrite,
    hasApprovedIdentity,
    personId,
    ownPeople,
  );

  static Gift? _visibleSurprise(
    FamilyDoc full,
    SyncRecord record,
    Set<String> own,
    Set<String> hiddenGiftIds,
  ) {
    final recipient = record['recipientId'];
    if (recipient is! String ||
        full.record(Collections.recipients, recipient)?.isDeleted != false ||
        own.contains(recipient) ||
        hiddenGiftIds.contains(record.id) ||
        full.hasGiftRecipientConflict(record.id) ||
        record.fields.keys.any(kWishPlanOnlyFields.contains)) {
      return null;
    }
    return Gift.fromRecord(record);
  }

  /// Applies the surprise filter to a queued record outside the common.
  Gift? visiblePendingSurprise(
    FamilyDoc full,
    SyncRecord record, {
    required String scope,
    required Set<String> hiddenGiftIds,
  }) {
    if (!hasApprovedIdentity ||
        full.listId != doc.listId ||
        record['recipientId'] != scope) {
      return null;
    }
    // The local copy cannot override a different recipient in the common.
    for (final collection in [Collections.gifts, Collections.surprises]) {
      final common = full.record(collection, record.id);
      if (common != null &&
          !common.isDeleted &&
          common['recipientId'] != scope) {
        return null;
      }
    }
    return _visibleSurprise(full, record, ownPeople, hiddenGiftIds);
  }

  /// Resolves IDs only within the projection, including ordinary late gifts.
  String? giftCollection(String id) {
    if (doc.record(Collections.surprises, id) != null) {
      return Collections.surprises;
    }
    return doc.record(Collections.gifts, id) == null ? null : Collections.gifts;
  }

  SyncRecord? giftRecord(String id) => switch (giftCollection(id)) {
    final String collection => doc.record(collection, id),
    null => null,
  };

  List<WishPlanRow> wishPlanRows(String recipientId) =>
      !hasApprovedIdentity || ownPeople.contains(recipientId)
      ? const []
      : deriveWishPlanRows(common: doc, scope: doc, recipientId: recipientId);

  /// A copied reservation whose source has yet to arrive has no wish link.
  static bool sourceUncertain(WishPlanRow row) =>
      row.wish == null && row.state != WishPlanState.removedFromList;

  ({int year, FamilyView view})? _defaultFamilyView;
  ({int year, ({FamilyDoc doc, Set<String> planGiftIds}) parts})?
  _defaultViewDocument;

  FamilyView toFamilyView({
    int? year,
    bool includeArchived = false,
    int? currentYear,
    bool includePlanGifts = true,
  }) {
    final resolvedYear = currentYear ?? clock.now().year;
    final useCache = year == null && !includeArchived && includePlanGifts;
    final cached = _defaultFamilyView;
    if (useCache && cached?.year == resolvedYear) return cached!.view;

    final parts = viewDocument(
      currentYear: resolvedYear,
      includePlanGifts: includePlanGifts,
    );
    final view = FamilyView.fromDoc(
      parts.doc,
      year: year,
      includeArchived: includeArchived,
      plansByWish: _plansByWish,
      planGiftIds: parts.planGiftIds,
    );
    if (useCache) _defaultFamilyView = (year: resolvedYear, view: view);
    return view;
  }

  /// The projection as one document with ordinary gifts, surprises and
  /// reservations seen as gifts together in `gifts`. Intended for painting
  /// only: it never contains a record this identity cannot see.
  ({FamilyDoc doc, Set<String> planGiftIds}) viewDocument({
    int? currentYear,
    bool includePlanGifts = true,
  }) {
    final resolvedYear = currentYear ?? clock.now().year;
    final cached = _defaultViewDocument;
    if (includePlanGifts && cached?.year == resolvedYear) return cached!.parts;
    final parts = _buildViewDocument(resolvedYear, includePlanGifts);
    if (includePlanGifts) {
      _defaultViewDocument = (year: resolvedYear, parts: parts);
    }
    return parts;
  }

  ({FamilyDoc doc, Set<String> planGiftIds}) _buildViewDocument(
    int currentYear,
    bool includePlanGifts,
  ) {
    final ordinary = doc.collections[Collections.gifts]!;
    final surprises = doc.collections[Collections.surprises]!;
    if (surprises.isEmpty && (!includePlanGifts || _plansByWish.isEmpty)) {
      return (doc: doc, planGiftIds: const {});
    }
    final gifts = {...ordinary, ...surprises};
    final planGiftIds = <String>{};
    final planGroups = includePlanGifts
        ? _plansByWish.values
        : const <List<WishPlan>>[];
    for (final plans in planGroups) {
      for (final plan in plans) {
        if (gifts.containsKey(plan.planId)) continue;
        final source = doc.record(Collections.wishes, plan.sourceWishId);
        final wish = source == null ? null : Wish.fromRecord(source);
        final schedule = plan.scheduleFor(wish, currentYear);
        final gift = plan.toGiftForAuthorizedView(
          year: schedule.year,
          occasionId: schedule.occasionId,
        );
        final record = doc.record(Collections.wishPlans, plan.planId)!;
        final stamp = record.field('title')!.stamp;
        gifts[plan.planId] = SyncRecord(
          id: plan.planId,
          fields: {
            for (final field in gift.toFields().entries)
              field.key: FieldValue(
                value: field.value,
                stamp: planFieldStamp(record, field.key) ?? stamp,
              ),
          },
        );
        planGiftIds.add(plan.planId);
      }
    }
    return (
      doc: FamilyDoc(
        listId: doc.listId,
        collections: {
          ...doc.collections,
          Collections.gifts: _orderedRecords(gifts),
        },
      ),
      planGiftIds: Set<String>.unmodifiable(planGiftIds),
    );
  }

  /// The reservations this identity may read, by wish id.
  Map<String, List<WishPlan>> get plansByWish => _plansByWish;

  late final Map<String, List<WishPlan>> _plansByWish = () {
    final plans = <String, List<WishPlan>>{};
    for (final plan in doc.readLivePlans(common: doc)) {
      plans.putIfAbsent(plan.sourceWishId, () => []).add(plan);
    }
    return Map<String, List<WishPlan>>.unmodifiable({
      for (final entry in plans.entries)
        entry.key: List<WishPlan>.unmodifiable(entry.value),
    });
  }();

  /// Compares observable values, including reservation source state, without
  /// comparing clocks, hidden IDs, or unrelated tombstones.
  bool sameVisibleContents(
    PersonView other, {
    int? currentYear,
    int? otherCurrentYear,
  }) =>
      doc.listId == other.doc.listId &&
      canWrite == other.canWrite &&
      hasApprovedIdentity == other.hasApprovedIdentity &&
      personId == other.personId &&
      _sameSet(ownPeople, other.ownPeople) &&
      _sameList(_surpriseIds, other._surpriseIds) &&
      sameFamilyView(
        toFamilyView(currentYear: currentYear),
        other.toFamilyView(currentYear: otherCurrentYear),
      ) &&
      _sameList(_removedSources, other._removedSources);

  late final List<String> _surpriseIds = doc
      .collections[Collections.surprises]!
      .keys
      .toList();

  late final List<String> _removedSources = [
    for (final record in doc.recordsIn(Collections.wishes))
      if (record.isDeleted) record.id,
  ]..sort();

  /// Also usable when comparing a projected RG 1/2 family view.
  static bool sameFamilyView(FamilyView a, FamilyView b) =>
      identical(a, b) ||
      (_sameList(a.withArchived.recipients, b.withArchived.recipients) &&
          _sameList(a.allGivers, b.allGivers) &&
          _sameList(a.occasions, b.occasions) &&
          _sameList(a.allGifts, b.allGifts) &&
          _sameTimes(a.allGifts, b.allGifts) &&
          _sameList(a.allVisibleWishes, b.allVisibleWishes) &&
          a.planGiftIds.length == b.planGiftIds.length &&
          a.planGiftIds.containsAll(b.planGiftIds) &&
          _planValues(a) == _planValues(b));

  static String _planValues(FamilyView family) => canonicalJsonOf({
    for (final entry in family.plansByWish.entries)
      entry.key: {
        for (final plan in entry.value)
          plan.planId: [
            plan.recipientId,
            plan.claimantPersonId,
            plan.title,
            plan.size,
            plan.url,
            plan.reservedYear,
            plan.reservedOccasionId,
            plan.giverId,
            plan.status.name,
            plan.plannedCents,
            plan.actualCents,
            plan.store,
            plan.purchaseUrl,
            plan.giverNote,
          ],
      },
  });
}

Map<String, SyncRecord> _orderedRecords(Map<String, SyncRecord> records) => {
  for (final id in records.keys.toList()..sort()) id: records[id]!,
};

/// The times of a gift place it in a year and are not part of its equality.
bool _sameTimes(List<Gift> a, List<Gift> b) {
  if (identical(a, b)) return true;
  for (var i = 0; i < a.length; i++) {
    if (a[i].times != b[i].times) return false;
  }
  return true;
}

bool _sameList<T>(List<T> a, List<T> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (!identical(a[i], b[i]) && a[i] != b[i]) return false;
  }
  return true;
}

bool _sameSet<T>(Set<T> a, Set<T> b) =>
    a.length == b.length && a.containsAll(b);
