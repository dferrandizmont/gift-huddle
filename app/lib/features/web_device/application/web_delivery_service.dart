part of 'web_sync_engine.dart';

/// The changes between two documents, one record at a time.
Iterable<(String, String, FamilyDoc)> _oneByOne(
  FamilyDoc before,
  FamilyDoc after,
) sync* {
  if (identical(before, after)) return;
  final delta = webDelta(before, after);
  for (final MapEntry(key: collection, value: records)
      in delta.collections.entries) {
    for (final MapEntry(key: id, value: record) in records.entries) {
      yield (
        collection,
        id,
        FamilyDoc(
          listId: delta.listId,
          collections: {
            collection: {id: record},
          },
        ),
      );
    }
  }
}

bool _allowsReviewedDelivery(
  PendingEntry entry,
  FamilyDoc scope,
  FamilyDoc common,
  DateTime today,
) {
  final reviewed = entry.reviewedDelivery;
  if (reviewed == null) return true;
  for (final MapEntry(key: collection, value: records)
      in entry.delta.collections.entries) {
    for (final record in records.values) {
      if (record['status'] != GiftStatus.delivered.name) continue;
      final current = scope.record(collection, record.id);
      return current != null &&
          matchesDeliveryReview(
            current,
            collection,
            common,
            today,
            reviewed,
            hasConflict: (plan) => scope
                .readLivePlans(common: common)
                .any(
                  (other) =>
                      other.planId != plan.planId &&
                      other.sourceWishId == plan.sourceWishId &&
                      other.recipientId == plan.recipientId,
                ),
          );
    }
  }
  return false;
}

extension WebDeliveryWrites on WebSyncEngine {
  Future<Object?> writeDeliveryBatch(DeliveryBatch batch) async {
    if (_stopped || vault.status != VaultStatus.open || batch.ids.isEmpty) {
      return null;
    }
    try {
      return await _localSave((g) async {
        final displayed = candidate;
        if (displayed == null || status == WebSyncStatus.disconnected) {
          return null;
        }
        final commonV4 = isCommonV4;
        final pv = personView;
        if (commonV4 &&
            (familyAccess != WebFamilyAccess.open || pv?.canWrite != true)) {
          return null;
        }
        final hidden = {
          ...screenHiddenPeople,
          ownPersonId,
          screenView?.myPerson,
        };
        final registry = secrets.view;
        final writable = writableSecretPeople;
        final actor = (
          g,
          listId,
          auth.deviceId,
          familyAccess,
          ownPersonId,
          screenView?.self.recordDigest,
          registry?.epoch,
          secretsOpen,
          (hidden.whereType<String>().toList()..sort()).join('\n'),
          (writable.toList()..sort()).join('\n'),
        );
        final before = pv?.doc ?? displayed;
        final blocked = commonV4
            ? const <String>{}
            : await queue.blockedPeople();
        _check(g);
        Object access(Iterable<DeliveryStamp> writes) => (
          actor,
          canonicalJsonOf({
            for (final write in writes)
              write.person: [
                blocked.contains(write.person),
                publishedPolicy(
                  _publicationCandidate ?? before,
                  write.person,
                )?.hideOwnGifts,
              ],
          }),
        );
        if (batch.access != null &&
            batch.access != access(batch.previous.values)) {
          return null;
        }
        final common = <DeliveryTarget>[];
        final private = <(String, bool), List<DeliveryTarget>>{};
        for (final id in batch.ids) {
          final ordinary = commonV4
              ? pv!.giftRecord(id)
              : displayed.record(Collections.gifts, id);
          if (ordinary?.isDeleted == true) continue;
          final gift = ordinary == null ? null : Gift.fromRecord(ordinary);
          if (gift != null) {
            final person = gift.recipientId;
            if (hidden.contains(person)) continue;
            final collection = pv?.giftCollection(id) ?? Collections.gifts;
            final target = (collection: collection, id: id);
            if (!commonV4 && secretGiftIds.contains(id)) {
              if (writable.contains(person)) {
                (private[(person, false)] ??= []).add(target);
              }
            } else if (!blocked.contains(person) &&
                before.record(collection, id)?.isDeleted == false) {
              common.add(target);
            }
            continue;
          }
          if (batch.carry || registry == null) continue;
          if (commonV4) {
            final plan = before.record(Collections.wishPlans, id);
            final person = plan?['recipientId'];
            if (plan?.isDeleted == false &&
                person is String &&
                !hidden.contains(person) &&
                writable.contains(person)) {
              common.add((collection: Collections.wishPlans, id: id));
            }
          } else {
            for (final person in writable) {
              if (hidden.contains(person) || !wishPlansAllowedFor(person)) {
                continue;
              }
              final plan = scopeDocFor(person)
                  ?.record(Collections.wishPlans, id);
              if (plan?.isDeleted == false && plan?['recipientId'] == person) {
                (private[(person, true)] ??= []).add((
                  collection: Collections.wishPlans,
                  id: id,
                ));
                break;
              }
            }
          }
        }

        final today = now();
        final stampClock = Clock.fixed(_uploadNow());
        final entries = <PendingEntry>[];
        final scopes = <String, FamilyDoc>{};
        final after = withClock(
          stampClock,
          () => batch.apply(
            before,
            auth.deviceId,
            common,
            today: today,
            registry: registry,
            commonV4: commonV4,
            visiblePlanIds: pv?.viewDocument().planGiftIds,
          ),
        );
        // One entry per gift, all stored at once: a gift that somebody deletes
        // before this is sent must not hold back the others.
        for (final (collection, id, delta) in _oneByOne(before, after)) {
          final previous = before.record(collection, id)!;
          final plan = collection == Collections.wishPlans;
          entries.add(
            PendingEntry(
              '',
              delta,
              commonV4: commonV4,
              reviewedDelivery: batch.reviewed[id],
              giftPeople: {
                if (!plan) id: [previous['recipientId'] as String],
              },
              giftSourceSalts: {
                if (!plan)
                  if (previous[kPublishSaltField] case final String salt)
                    id: salt,
              },
            ),
          );
        }
        for (final MapEntry(key: (person, _), value: targets)
            in private.entries) {
          final scope = scopeDocFor(person);
          if (scope == null) continue;
          scopes[person] = scope;
          final after = withClock(
            stampClock,
            () => batch.apply(
              scope,
              auth.deviceId,
              targets.where(
                (t) => scope.record(t.collection, t.id)?.isDeleted == false,
              ),
              today: today,
              registry: registry,
              privateScope: true,
              common: displayed,
            ),
          );
          for (final (collection, id, delta) in _oneByOne(scope, after)) {
            entries.add(
              PendingEntry(
                '',
                delta,
                kind: PendingKind.privateScope,
                inboxPerson: person,
                reviewedDelivery: batch.reviewed[id],
                giftPeople: {
                  if (collection == Collections.gifts) id: [person],
                },
              ),
            );
          }
        }
        if (entries.isEmpty) return access(batch.written.values);
        await _storeLocalChange(
          entries.expand(
            (entry) => _localWriteTargets(
              entry.inboxPerson == null ? before : scopes[entry.inboxPerson]!,
              entry.delta,
            ),
          ),
          () => _addLocalEntries(entries, before, scopes: scopes),
        );
        _check(g);
        await _candidate(g);
        return access(batch.written.values);
      });
    } on StateError {
      if (_stopped || vault.status != VaultStatus.open) {
        batch.written.clear();
        batch.kept = 0;
        return null;
      }
      rethrow;
    }
  }

  Future<bool> writeDeliveryBudget(EditionKey edition, int? cents) =>
      _localSave((g) async {
        final before = candidate;
        if (before == null ||
            status == WebSyncStatus.disconnected ||
            (isCommonV4 &&
                (familyAccess != WebFamilyAccess.open ||
                    personView?.canWrite != true))) {
          return false;
        }
        final after = writeEditionBudget(
          before,
          newPublicClock(),
          edition,
          cents,
          now(),
        );
        if (identical(before, after)) return false;
        await _save(g, before, after);
        return true;
      });
}
