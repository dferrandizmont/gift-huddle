part of 'family_controller.dart';

extension MobileDeliveryWrites on FamilyController {
  Future<Object?> writeDeliveryBatch(DeliveryBatch batch) {
    if (!_protectionRef.mounted || batch.ids.isEmpty) return Future.value();
    return _protectionSerial(() async {
      if (!_protectionRef.mounted) return null;
      final current = await _current();
      final identity = current.identity;
      if (identity == null) return null;
      if (await syncServiceRevoked(
        _protectionRef,
        inheritedSharedList: identity.inheritedSharedList,
      )) {
        return null;
      }
      final doc = current.doc;
      final v4 = await _usesCommonV4();
      final personView = v4 ? await _personView(doc, applyPending: true) : null;
      if (personView?.canWrite == false) return null;
      final context = v4 ? null : await _protectionContext(doc);
      final registry = v4
          ? (await _store.readLocalRegistry(doc)).snapshot?.view
          : context?.view;
      if (registry?.revokedByOthers == true) return null;
      final own = {
        identity.selfRecipientId,
        registry?.myPerson,
        ...identity.formerSelf,
        ...?personView?.ownPeople,
        ...?context?.ownHidden,
      };
      final actor = (
        identity,
        v4,
        personView?.personId,
        personView?.hasApprovedIdentity,
        registry?.self.recordDigest,
        registry?.epoch,
        registry?.selfApproved,
        (own.whereType<String>().toList()..sort()).join('\n'),
      );
      final projection = context == null
          ? null
          : await _projectAuthorized(doc, context);
      Object access(Iterable<DeliveryStamp> writes) => (
        actor,
        canonicalJsonOf({
          for (final write in writes)
            write.person: [
              v4
                  ? publishedPolicy(doc, write.person)?.hideOwnGifts
                  : projection?.policies[write.person]?.hideOwnGifts,
              projection?.openedScopes[write.person]?.unreadableWriters.isEmpty,
              if (context != null)
                context.keyring.sealingKeyFor(
                      write.person,
                      context.view.epoch,
                      allowed: context.view.entitledDevices(write.person),
                    ) !=
                    null,
            ],
        }),
      );
      if (batch.access != null &&
          batch.access != access(batch.previous.values)) {
        return null;
      }

      final view =
          personView?.toFamilyView(includeArchived: true) ??
          projection?.view.withArchived ??
          (await _authorizedView(doc)).withArchived;
      final common = <DeliveryTarget>[];
      final scopes = <String, List<DeliveryTarget>>{};
      for (final gift in view.allGifts) {
        final id = gift.id;
        if (!batch.ids.contains(id) ||
            own.contains(gift.recipientId) ||
            current.hiddenGiftIds.contains(id) ||
            await _giftEditBlocked(current, id)) {
          continue;
        }
        final plan = view.planGiftIds.contains(id);
        if (plan && batch.carry) continue;
        final collection = plan
            ? Collections.wishPlans
            : personView?.giftCollection(id) ?? Collections.gifts;
        final secret = projection?.secretGiftIds.contains(id) == true;
        final targets = secret
            ? scopes.putIfAbsent(gift.recipientId, () => [])
            : common;
        if (secret || doc.record(collection, id)?.isDeleted == false) {
          targets.add((collection: collection, id: id));
        }
      }

      if (common.isEmpty && scopes.isEmpty) return null;
      await _store.assertWritable();
      final today = clock.now();
      final next = batch.apply(
        doc,
        _clock!.node,
        common,
        today: today,
        stampNow: _editTime,
        registry: registry,
        commonV4: v4,
        visiblePlanIds: view.planGiftIds,
      );
      for (final target in common) {
        final stamp = batch.written[target.id]?.stamp;
        if (stamp != null && stamp > _clock!.last) {
          // Our own write: never refused, even if the phone's date was ahead.
          _clock = _makeEditClock(node: _clock!.node, last: stamp);
        }
      }
      if (context == null || scopes.isEmpty) {
        await _saveCommonV4(current, next);
        return access(batch.written.values);
      }
      var slots = context.slots;
      final saved = <String, Map<String, Object?>>{};
      for (final entry in scopes.entries) {
        final person = entry.key;
        final OpenedScope opened;
        try {
          opened = await context.open(person);
        } on ProtectedPersonException {
          continue;
        }
        final scope = projection!.scopeDocs[person];
        if (scope == null) continue;
        final readers = [
          for (final device in context.view.entitledDevices(person))
            if (device != context.view.me) opened.parts[device],
        ];
        final plansAllowed = wishPlansAllowed(readers);
        final changed = batch.apply(
          scope,
          context.view.me,
          entry.value.where(
            (target) =>
                (target.collection != Collections.wishPlans || plansAllowed) &&
                scope.record(target.collection, target.id)?.isDeleted == false,
          ),
          today: today,
          stampNow: _editTime,
          registry: context.view,
          privateScope: true,
          limits: SlotLimits(
            maxLive: slotGiftLimitFor(readers),
            seen: {
              for (final part in opened.parts.entries)
                if (part.key != context.view.me)
                  part.key: part.value.header.version,
            },
          ),
          common: doc,
          visiblePlanIds: view.planGiftIds,
        );
        if (identical(changed, scope)) continue;
        final published = await publishScope(
          slots: slots,
          opened: opened,
          view: context.view,
          writerKeys: context.keys,
          keyring: context.keyring,
          policy: opened.effective(publishedPolicy(doc, person)),
          doc: changed,
          nowMillis: _editTime().millisecondsSinceEpoch,
        );
        final (merged, rejected) = await slots.merge([
          published.slot,
        ], view: context.view);
        if (rejected == 0) slots = merged;
        final pending = await _store.readOverflow(person);
        saved[person] = {
          // Keep the full edit locally if sealing could not fit the slot.
          'scope':
              (rejected == 0 && published.leftOut.isEmpty
                      ? published.scope
                      : changed)
                  .toJson(),
          'overflow': _recordsDoc(doc.listId, pending).toJson(),
        };
      }
      if (saved.isEmpty) {
        await _saveCommonV4(current, next);
      } else {
        await _commitProtectionScopes(next, slots, saved);
        _protectionState = AsyncData(
          current._copyWith(
            doc: next,
            protectionRevision: current.protectionRevision + 1,
          ),
        );
      }
      return access(batch.written.values);
    });
  }

  Future<void> writeDeliveryBudget(EditionKey edition, int? cents) =>
      _protectionSerial(() async {
        final current = await _requireFamily();
        if (await syncServiceRevoked(_protectionRef) ||
            (await _usesCommonV4() &&
                !(await _personView(current.doc)).canWrite)) {
          return;
        }
        await _saveCommonV4(
          current,
          writeEditionBudget(current.doc, _clock!, edition, cents, clock.now()),
        );
      });
}
