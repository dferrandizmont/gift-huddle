part of 'family_controller.dart';

/// An approved web can keep its person after the phone that vouched for it
/// changes person. Keep these recipients out of archive and delete actions.
Set<String> otherActiveDevicePeople(
  RegistryView? view, {
  String? excludingDevice,
}) => Set.unmodifiable({
  if (view != null)
    for (final id in view.members)
      if (id != (excludingDevice ?? view.me))
        if (view.member(id)!.personId case final String person) person,
});

ProtectedPersonReason protectionRegistryFailureReason(Object error) =>
    error is RegistryIdentityAmbiguousException
    ? ProtectedPersonReason.requesterAmbiguous
    : ProtectedPersonReason.registryUnavailable;

/// Request eligibility on the verified registry and the view built from it.
/// [candidateViews] shares candidate views across one evaluation.
Future<ProtectedPersonReason?> protectionRequestReason(
  VerifiedRegistry snapshot,
  String personId, {
  Map<String, Future<RegistryView>>? candidateViews,
}) async {
  final ProtectionRequestBlock? block;
  try {
    block = await protectionRequestBlock(
      registry: snapshot.registry,
      localView: snapshot.view,
      personId: personId,
      candidateViews: candidateViews,
    );
  } on Object catch (error) {
    return protectionRegistryFailureReason(error);
  }
  return switch (block) {
    null => null,
    ProtectionRequestBlock.registryUnavailable =>
      ProtectedPersonReason.registryUnavailable,
    ProtectionRequestBlock.notMobile => ProtectedPersonReason.requiresV2,
    ProtectionRequestBlock.recipientUnavailable =>
      ProtectedPersonReason.recipientUnavailable,
    ProtectionRequestBlock.requesterRevoked =>
      ProtectedPersonReason.requesterRevoked,
    ProtectionRequestBlock.requesterAmbiguous =>
      ProtectedPersonReason.requesterAmbiguous,
    ProtectionRequestBlock.requesterPending =>
      ProtectedPersonReason.requesterPending,
    ProtectionRequestBlock.noConfirmer => ProtectedPersonReason.noConfirmer,
  };
}

class _ProtectionContext {
  const _ProtectionContext(
    this.view,
    this.keys,
    this.slots,
    this.keyring, {
    this.registry,
    this.alone = false,
    this.ownHidden = const <String>{},
  });
  final RegistryView view;
  final DeviceKeys keys;
  final SlotSet slots;
  final SurpriseKeyring keyring;

  /// El registro verificado del que sale [view].
  final DeviceRegistry? registry;

  /// Excepción del móvil solo ([ownProtectionLifted]).
  final bool alone;

  /// Capa de pantalla ([ownHiddenPeople]).
  final Set<String> ownHidden;

  _ProtectionContext withKeyring(SurpriseKeyring next) => _ProtectionContext(
    view,
    keys,
    slots,
    next,
    registry: registry,
    alone: alone,
    ownHidden: ownHidden,
  );

  bool blocked(FamilyDoc doc, String person) => publicGiftsBlockedFor(
    common: doc,
    slots: slots,
    keyring: keyring,
    view: view,
    personId: person,
    alone: alone,
  );

  SurpriseKey requireKey(String person) {
    if (view.myPerson == person) {
      throw ProtectedPersonException(
        person,
        reason: ProtectedPersonReason.ownRequestsRestricted,
      );
    }
    if (!view.selfEntitled(person)) {
      throw ProtectedPersonException(
        person,
        reason: ProtectedPersonReason.noEntitlement,
      );
    }
    final key = keyring.sealingKeyFor(
      person,
      view.epoch,
      allowed: view.entitledDevices(person),
    );
    if (key == null) {
      throw ProtectedPersonException(
        person,
        reason: ProtectedPersonReason.missingEpochKey,
      );
    }
    return key;
  }

  Future<OpenedScope> open(String person) async {
    requireKey(person);
    final opened = await openScope(
      personId: person,
      slots: slots,
      keyring: keyring,
      view: view,
    );
    if (opened == null ||
        opened.unreadableWriters.isNotEmpty ||
        (slots.slotOf(person, view.me) != null &&
            !opened.parts.containsKey(view.me))) {
      throw ProtectedPersonException(
        person,
        reason: ProtectedPersonReason.unreadableSlot,
      );
    }
    return opened;
  }
}

/// Application actions use the v2 lock before the controller queue, in the
/// same order as sync. The UI imports family_controller.dart for this API.
extension PersonProtectionActions on FamilyController {
  Future<T> _protectionSerial<T>(Future<T> Function() action) =>
      _trackLocalWrite(() => _protectionSerialNow(action));

  Future<T> _protectionSerialNow<T>(Future<T> Function() action) async {
    await _current();
    return _protectionRef
        .read(v2FamilyLockProvider)
        .runSoon(
          () => _serial(() async {
            await _recoverProtection();
            if (await _usesCommonV4()) await _finishSelfPersonChange();
            await _resumeRecipientPurge();
            return action();
          }),
        );
  }

  Future<void> _recoverProtection() async {
    if (!await _store.recoverProtectionOperation()) return;
    final saved = await _store.load();
    if (saved == null) return;
    _adopt(saved.identity, saved.key, saved.doc);
    _protectionState = AsyncData(
      FamilyState(
        doc: saved.doc,
        identity: saved.identity,
        otherDevicePeople: await _readOtherActiveDevicePeople(saved.doc),
      ),
    );
  }

  /// Sync already holds the v2 lock. Also used before loading its local state.
  Future<void> recoverProtectionWithinLock() => _serial(_recoverProtection);

  Future<bool> _usesCommonV4() async {
    final active =
        _store.supportsSecretScopes &&
        await _selfPersonRules() == IdentityRules.common4;
    _commonV4ForDeleteNotices = active;
    return active;
  }

  /// La regla RG 4 de la familia cargada, también durante su primera proyección.
  bool get usesCommon4IdentityRules => _commonV4ForDeleteNotices;

  /// The floor of RG 4 is about to be saved: its identity rules apply to the
  /// lists from now on, without waiting for its first view.
  void noteCommonV4Rules() => _commonV4ForDeleteNotices = true;

  /// The floor could not be saved: this phone is still in the older format.
  void dropCommonV4Rules() => _commonV4ForDeleteNotices = false;

  /// The current mobile RG 4 projection, with pending deletes applied by
  /// default. A null result means this installation uses the legacy view.
  Future<PersonView?> currentPersonView() async {
    final current = await _current();
    if (!current.hasFamily || !await _usesCommonV4()) return null;
    return _personView(current.doc, applyPending: true);
  }

  /// A fresh local family can paint its filtered document during registry
  /// loading. The verified local read reuses it for the same document and
  /// identity.
  PersonView? initialLocalPersonView(FamilyState family) {
    final identity = family.identity;
    if (!usesCommon4IdentityRules ||
        identity == null ||
        identity.paired ||
        identity.inheritedSharedList ||
        identity.listId != family.doc.listId ||
        syncProtocolOf(family.doc) == kSyncProtocolV2) {
      return null;
    }
    return _personViews.project(
      family.doc,
      _localPersonEvidence(identity),
      pendingGiftIds: _pendingPersonViewGifts,
    );
  }

  PersonViewIdentity _localPersonEvidence(FamilyIdentity identity) =>
      PersonViewIdentity(
        state: PersonIdentityState.local,
        listId: identity.listId,
        personId: identity.selfRecipientId,
        ownHiddenPeople: identity.formerSelf,
        rules: IdentityRules.common4,
      );

  Set<String> _pendingPersonViewGifts(PersonView view) => {
    for (final entry in _pending.entries)
      for (final id in {entry.key, ?entry.value.publishedId})
        if (_visibleDeleteCollection(view, id, entry.key, entry.value) != null)
          id,
  };

  Future<PersonView> _personView(
    FamilyDoc doc, {
    bool applyPending = false,
    FamilyIdentity? identity,
    IdentityRules rules = IdentityRules.common4,
  }) async {
    final cache = _personViews;
    identity ??= (await _current()).identity;
    final common4 = rules == IdentityRules.common4;
    if (identity == null || identity.listId != doc.listId) {
      return cache.project(
        doc,
        PersonViewIdentity(state: PersonIdentityState.unknown, rules: rules),
      );
    }
    RegistryView? registry;
    var status = PersonIdentityState.unknown;
    final person = identity.selfRecipientId;
    try {
      final read = await _store.readLocalRegistry(doc);
      registry = common4
          ? (await _common4Registry(doc, read))?.view
          : read.snapshot?.view;
      if (read.hasV2Identity &&
          await syncServiceRevoked(
            _protectionRef,
            inheritedSharedList: identity.inheritedSharedList,
          )) {
        if (identical(cache, _personViews)) _personViews = PersonViewCache();
        return PersonView.fromDoc(
          doc,
          PersonViewIdentity(
            state: PersonIdentityState.revoked,
            personId: registry?.myPerson,
            localPersonId: person,
            ownHiddenPeople: identity.formerSelf,
            rules: rules,
          ),
        );
      }
      // An older reset can use ordinary gifts under a fresh local identity.
      final knownLocalHistory =
          common4 &&
          identity.formerSelf.isNotEmpty &&
          person != null &&
          registry?.livePeople.contains(person) == true;
      if ((common4 || identity.formerSelf.isEmpty) &&
          ((!identity.inheritedSharedList &&
                  !read.hasV2Identity &&
                  syncProtocolOf(doc) != kSyncProtocolV2) ||
              ((!identity.inheritedSharedList || knownLocalHistory) &&
                  registry != null &&
                  registry.self.kind == DeviceKind.mobile &&
                  registry.selfApproved &&
                  !registry.revokedByOthers &&
                  registry.myPerson == person &&
                  // With no other device ever, a recovery code of its own does
                  // not close the only copy of an older reset.
                  ((identity.inheritedSharedList &&
                          knownLocalHistory &&
                          registry.alone) ||
                      await _ownRecordNeverLeft(registry, identity))))) {
        status = PersonIdentityState.local;
      }
    } on RegistryIdentityAmbiguousException {
      status = PersonIdentityState.ambiguous;
    } on Object {
      // The persisted registry or its keys could not establish this identity.
      registry = null;
    }
    // A phone alone after leaving, or after everybody else left, still belongs
    // to the person its last group had approved: it goes on reading the secret
    // gifts of the others, and its own stay hidden.
    final continues =
        status == PersonIdentityState.local &&
        !identity.inheritedSharedList &&
        person != null &&
        identity.formerSelf.contains(person) &&
        registry?.livePeople.contains(person) == true;
    // An inherited list needs another mobile's admission to open surprises.
    final mobile =
        common4 &&
            (status != PersonIdentityState.local || continues) &&
            (!identity.inheritedSharedList ||
                registry?.admittedByActiveMobile == true)
        ? registry
        : null;
    final evidence =
        common4 && status == PersonIdentityState.local && !continues
        ? _localPersonEvidence(identity)
        : mobile != null
        ? PersonViewIdentity.mobile(
            registry: mobile,
            localPersonId: person,
            history: identity.formerSelf,
          )
        : common4
        ? PersonViewIdentity(
            state: status,
            personId: status == PersonIdentityState.local ? person : null,
            localPersonId: person,
            ownHiddenPeople: identity.formerSelf,
            rules: rules,
          )
        : _legacyMigrationIdentity(identity, registry, status);
    return cache.project(
      doc,
      evidence,
      pendingGiftIds: applyPending ? _pendingPersonViewGifts : null,
    );
  }

  PersonViewIdentity _legacyMigrationIdentity(
    FamilyIdentity identity,
    RegistryView? registry,
    PersonIdentityState status,
  ) {
    final person = identity.selfRecipientId;
    final approvedChange =
        registry?.approvedByActive == true &&
        registry?.myPerson == person &&
        registry?.selfApproved == true &&
        registry?.revokedByOthers == false;
    final history = approvedChange && !identity.inheritedSharedList
        ? const <String>{}
        : identity.formerSelf;
    final inherited = history.isNotEmpty && registry?.alone == true;
    final needsApproval =
        identity.inheritedSharedList && history.isEmpty && !approvedChange;
    if (registry != null &&
        status != PersonIdentityState.local &&
        !inherited &&
        !needsApproval) {
      return PersonViewIdentity.mobile(
        registry: registry,
        localPersonId: person,
        history: history,
      );
    }
    return PersonViewIdentity(
      state: history.isEmpty ? status : PersonIdentityState.historical,
      personId: status == PersonIdentityState.local ? person : null,
      localPersonId: person,
      ownHiddenPeople: history,
    );
  }

  Future<void> _saveCommonV4(FamilyState current, FamilyDoc next) async {
    if (identical(current.doc, next)) return;
    await _store.saveDoc(next);
    _protectionState = AsyncData(
      current._withPublicChanges(doc: _store.savedDoc(next)),
    );
  }

  Future<_ProtectionContext?> _protectionContext(FamilyDoc doc) async {
    if (!_store.supportsSecretScopes) return null;
    final registry = await _store.readVerifiedRegistry(doc);
    if (registry == null) return null;
    final identity = (await _current()).identity;
    final paired = identity?.paired ?? false;
    return _ProtectionContext(
      registry.view,
      registry.keys,
      await _store.readSlots(),
      await _protectionRef
          .read(deviceKeysStoreProvider)
          .readKeyring(doc.listId),
      registry: registry.registry,
      alone: ownProtectionLifted(view: registry.view, paired: paired),
      ownHidden: ownHiddenPeople(
        view: registry.view,
        selfRecipientId: identity?.selfRecipientId,
        paired: paired,
        formerSelf: identity?.formerSelf ?? const <String>{},
      ),
    );
  }

  Future<FamilyView> _authorizedView(
    FamilyDoc doc, {
    FamilyDoc? policySource,
    bool includePending = false,
  }) async {
    if (await _usesCommonV4()) {
      return (await _personView(
        doc,
        applyPending: !includePending,
      )).toFamilyView(includePlanGifts: false);
    }
    final effectiveDoc = policySource == null
        ? doc
        : FamilyDoc(
            listId: doc.listId,
            collections: {
              ...doc.collections,
              Collections.policies:
                  policySource.collections[Collections.policies] ?? const {},
            },
          );
    final ctx = await _protectionContext(effectiveDoc);
    if (ctx == null) {
      // 1.0.6: sin contexto de protección, la vista de los diálogos y
      // resúmenes sigue la misma regla que la pantalla. Un v2 sin registro
      // legible no enseña ningún regalo; un v1 oculta además los de la
      // persona de este móvil si está emparejado.
      final current = await _current();
      final identity = current.identity;
      if (_store.supportsSecretScopes &&
          (await _store.readSyncV2() != null ||
              syncProtocolOf(effectiveDoc) == kSyncProtocolV2)) {
        return FamilyView.fromDoc(_withoutGiftsFor(effectiveDoc, null));
      }
      final own = ownHiddenPeople(
        view: null,
        selfRecipientId: identity?.selfRecipientId,
        paired:
            (identity?.paired ?? false) || current.otherDevicePeople.isNotEmpty,
        formerSelf: identity?.formerSelf ?? const <String>{},
      );
      return FamilyView.fromDoc(
        _withoutGiftsFor(FamilyState._safeStateDoc(effectiveDoc), own),
      );
    }
    return (await _projectAuthorized(
      effectiveDoc,
      ctx,
      includePending: includePending,
    )).view;
  }

  // [doc] sin los regalos para [people], o sin ninguno con null.
  FamilyDoc _withoutGiftsFor(FamilyDoc doc, Set<String>? people) {
    if (people != null && people.isEmpty) return doc;
    return FamilyDoc(
      listId: doc.listId,
      collections: {
        ...doc.collections,
        Collections.gifts: {
          if (people != null)
            for (final e
                in doc.collections[Collections.gifts]?.entries ??
                    const <MapEntry<String, SyncRecord>>[])
              if (!people.contains(e.value['recipientId'])) e.key: e.value,
        },
      },
    );
  }

  Future<AuthorizedProjection> _projectAuthorized(
    FamilyDoc doc,
    _ProtectionContext ctx, {
    bool includePending = false,
  }) async {
    final allowSecrets = !await syncServiceRevoked(_protectionRef);
    final local = <String, FamilyDoc>{};
    for (final person in allowSecrets ? ctx.keyring.people : const <String>{}) {
      if (!ctx.view.selfEntitled(person)) continue;
      var scope = await _store.readScope(person);
      if (includePending) {
        final pending = await _store.readOverflow(person);
        if (pending.isNotEmpty) {
          final pendingDoc = _recordsDoc(doc.listId, pending);
          scope = scope?.merge(pendingDoc) ?? pendingDoc;
        }
      }
      if (scope != null) local[person] = scope;
    }
    Future<AuthorizedProjection> project({required bool allowSecrets}) =>
        _store.runFamilyTask(
          authorizedProjectionTask(
            common: doc,
            slots: ctx.slots,
            keyring: ctx.keyring,
            view: ctx.view,
            localScopes: local,
            ownPeople: ctx.ownHidden,
            alone: ctx.alone,
            allowSecretScopes: allowSecrets,
          ),
        );
    final projection = await project(allowSecrets: allowSecrets);
    if (allowSecrets && await syncServiceRevoked(_protectionRef)) {
      return project(allowSecrets: false);
    }
    return projection;
  }

  // Persist the common and authorized scope edits together so recovery can
  // replay them after an interrupted delete. For scopes without a current
  // sealing key, the local edits can be sealed when sync receives that key.
  Future<bool> _saveProtectedCascade(
    FamilyDoc before,
    FamilyDoc after,
    FamilyDoc Function(FamilyDoc, HlcClock) changeGifts,
  ) async {
    final ctx = await _protectionContext(before);
    if (ctx == null) return false;
    var slots = ctx.slots;
    final scopes = <String, Map<String, Object?>>{};
    for (final person in ctx.keyring.people) {
      if (after.record(Collections.recipients, person)?.isDeleted == true) {
        continue; // The entire local scope is retired once the common is saved.
      }
      final opened = await openScope(
        personId: person,
        slots: ctx.slots,
        keyring: ctx.keyring,
        view: ctx.view,
      );
      if (opened == null) continue;
      final scope = (await _store.readScope(person) ?? opened.doc).merge(
        opened.doc,
      );
      final pending = await _store.readOverflow(person);
      final withPending = scope.merge(_recordsDoc(before.listId, pending));
      final clock = HlcClock(
        node: ctx.view.me,
        last: _store.latestStoredStamp(withPending),
      );
      var changed = changeGifts(scope, clock);
      final changedPending = changeGifts(withPending, clock);
      if (identical(changed, scope) && identical(changedPending, withPending)) {
        continue;
      }
      // The cascade commits all scopes and the common together, so a plan
      // blocked by an older reader rejects the entire operation.
      if (_live(scope, ScopeCollections.wishPlans).any(
            (plan) => !identical(
              changed.record(ScopeCollections.wishPlans, plan.id),
              plan,
            ),
          ) &&
          !wishPlansAllowed([
            for (final device in ctx.view.entitledDevices(person))
              if (device != ctx.view.me) opened.parts[device],
          ])) {
        throw WishPlanError.devicesNeedUpdate;
      }
      final remaining = [
        for (final record in pending)
          if (changedPending.record(Collections.gifts, record.id)
              case final SyncRecord updated when !updated.isDeleted)
            updated,
      ];
      if (opened.unreadableWriters.isEmpty) {
        try {
          final published = await publishScope(
            slots: slots,
            opened: opened,
            view: ctx.view,
            writerKeys: ctx.keys,
            keyring: ctx.keyring,
            policy: opened.effective(publishedPolicy(before, person)),
            doc: changed,
            nowMillis: DateTime.now().millisecondsSinceEpoch,
          );
          final (next, rejected) = await slots.merge([
            published.slot,
          ], view: ctx.view);
          if (rejected == 0) {
            slots = next;
            changed = published.scope;
          }
        } on SlotPublishBlockedException {
          // Keep the authorized local edit until the scope can be sealed.
        }
      }
      scopes[person] = {
        'scope': changed.toJson(),
        'overflow': _recordsDoc(before.listId, remaining).toJson(),
      };
    }
    if (scopes.isEmpty) return false;
    await _commitProtectionScopes(after, slots, scopes);
    return true;
  }

  Future<void> _commitProtectionScopes(
    FamilyDoc after,
    SlotSet slots,
    Map<String, Map<String, Object?>> scopes,
  ) async {
    final first = scopes.entries.first;
    scopes.remove(first.key);
    await _store.saveProtectionOperation({
      'list': after.listId,
      'person': first.key,
      ...first.value,
      'common': after.toJson(),
      'slots': slots.toJson(),
      if (scopes.isNotEmpty) 'additionalScopes': scopes,
    });
    await _store.recoverProtectionOperation();
  }

  /// Activa la protección de una persona desde un móvil RG 4 acreditado.
  /// Legacy requests are confirmed via [activateProtection] or during sync.
  Future<void> requestProtection(String personId) async {
    try {
      await _protectionSerial(() async {
        final current = await _requireFamily();
        _store.requireMobileOperation('requestProtection');
        if (await _usesCommonV4()) {
          final view = await _personView(current.doc);
          final reason = !livePeopleOf(current.doc).contains(personId)
              ? ProtectedPersonReason.recipientUnavailable
              : view.hasApprovedIdentity
              ? null
              : view.canWrite
              ? ProtectedPersonReason.requiresV2
              : ProtectedPersonReason.noEntitlement;
          if (reason != null) {
            throw ProtectedPersonException(personId, reason: reason);
          }
          await _saveCommonV4(
            current,
            _transitionCommonV4(current.doc, personId, activate: true),
          );
          return;
        }
        final LocalRegistryRead registry;
        try {
          registry = await _store.readLocalRegistry(current.doc);
        } on RegistryException catch (error) {
          throw ProtectedPersonException(
            personId,
            reason: protectionRegistryFailureReason(error),
          );
        } on FamilyStoreException {
          throw ProtectedPersonException(
            personId,
            reason: ProtectedPersonReason.registryUnavailable,
          );
        } on DeviceKeysStoreException {
          throw ProtectedPersonException(
            personId,
            reason: ProtectedPersonReason.registryUnavailable,
          );
        }
        final snapshot = registry.snapshot;
        if (snapshot == null) {
          throw ProtectedPersonException(
            personId,
            reason:
                registry.hasV2Identity ||
                    syncProtocolOf(current.doc) == kSyncProtocolV2
                ? ProtectedPersonReason.registryUnavailable
                : ProtectedPersonReason.requiresV2,
          );
        }
        final reason = await protectionRequestReason(snapshot, personId);
        if (reason != null) {
          throw ProtectedPersonException(personId, reason: reason);
        }
        final slots = await _store.readSlots();
        final next = protection_policy.requestProtection(
          current.doc,
          _clock!,
          personId,
          authenticated: slots.authenticatedPolicy(personId, snapshot.view),
        );
        await _store.saveDoc(next);
        _protectionState = AsyncData(current.copyWith(doc: next));
      });
    } on ProtectedPersonException catch (error) {
      final ref = _protectionRef;
      if (error.reason == ProtectedPersonReason.registryUnavailable &&
          ref.mounted) {
        ref.container.invalidate(localRegistryReadProvider);
      }
      rethrow;
    }
  }

  Future<void> activateProtection(String personId) =>
      _protectionSerial(() => _transitionProtection(personId, true));

  /// Como [activateProtection], para quien ya tiene el cerrojo v2 (nunca
  /// [_protectionSerial] desde ahí: se bloquearía).
  Future<void> activateProtectionWithinLock(String personId) =>
      _serial(() async {
        await _recoverProtection();
        await _transitionProtection(personId, true);
      });

  /// QA 1.0.6, M1 (B1 y B2 de la revisión de seguridad): antes de estrenar una
  /// generación sin nadie, con la vista de la que se deja, quién podrá volver
  /// a sellarse ([planAloneRestore]). Para quien ya tiene el cerrojo v2. Sin
  /// registro legible o ante cualquier fallo, nada.
  Future<AloneRestorePlan> planAloneRestoreWithinLock() => _serial(() async {
    try {
      await _recoverProtection();
      final current = await _current();
      final identity = current.identity;
      if (identity == null || await syncServiceRevoked(_protectionRef)) {
        return AloneRestorePlan.none;
      }
      final ctx = await _protectionContext(current.doc);
      if (ctx == null) return AloneRestorePlan.none;
      // The new generation starts without the slots and the keys of this one.
      for (final person in ctx.slots.people) {
        try {
          await _keepOpenSlots(ctx, current.doc.listId, person);
        } on Object {
          // The others can still be copied.
        }
      }
      return planAloneRestore(
        view: ctx.view,
        held: {
          ...ctx.keyring.people,
          ...(await _store.readRecoveryScopes()).keys,
        },
        selfRecipientId: identity.selfRecipientId,
        formerSelf: identity.formerSelf,
      );
    } on Object {
      return AloneRestorePlan.none;
    }
  });

  /// Adds to the local copy of the surprises for [person] what this phone
  /// still opens in the sealed slots, before it loses the right, the keys or
  /// the slots. A round that stopped while it prepared the RG 4 cut leaves
  /// gifts that are nowhere else. Nothing is opened for the viewer's person.
  Future<void> _keepOpenSlots(
    _ProtectionContext ctx,
    String listId,
    String person,
  ) async {
    final opened = await openScope(
      personId: person,
      slots: ctx.slots,
      keyring: ctx.keyring,
      view: ctx.view,
    );
    if (opened == null ||
        opened.doc.collections.values.every((records) => records.isEmpty)) {
      return;
    }
    final saved = await _store.readScope(person) ?? FamilyDoc.empty(listId);
    final merged = saved.merge(opened.doc);
    if (!saved.sameContents(merged)) await _store.saveScope(person, merged);
  }

  /// QA 1.0.6, M1: ya estrenada la generación sin nadie, vuelve a sellar para
  /// este móvil, con una clave nueva cuya audiencia es solo él, las sorpresas
  /// de los demás que ya tenía en su copia local y que permite [plan]
  /// ([othersToRestoreWhenAlone]). Nunca las de su propia persona. Para quien
  /// ya tiene el cerrojo v2. De mejor esfuerzo y sin lanzar (B3): lo que no
  /// sale se arregla al volver a conectar otro móvil, como antes.
  Future<void> restoreOthersSecretsWhenAloneWithinLock(AloneRestorePlan plan) =>
      _serial(() async {
        if (plan.people.isEmpty) return;
        final Set<String> people;
        try {
          await _recoverProtection();
          final current = await _current();
          final identity = current.identity;
          if (identity == null) return;
          final ctx = await _protectionContext(current.doc);
          if (ctx == null) return;
          people = othersToRestoreWhenAlone(
            common: current.doc,
            view: ctx.view,
            slots: ctx.slots,
            keyring: ctx.keyring,
            localScopes: (await _store.readRecoveryScopes()).keys,
            paired: identity.paired,
            plan: plan,
          );
        } on Object {
          return;
        }
        for (final person in people.toList()..sort()) {
          try {
            await _transitionProtection(person, true);
          } on Object {
            continue;
          }
        }
      });

  /// Antes de invitar al móvil de [personId] (1.0.6), de mejor esfuerzo:
  /// pone en secreto sus regalos si este móvil tiene derecho y aún no lo
  /// están. No lanza: el intento que cuenta es [protectForPairingWithinLock].
  Future<void> protectBeforeInvite(String personId) async {
    try {
      await _protectionSerial(() async {
        final current = await _requireFamily();
        if (await _usesCommonV4()) {
          final view = await _personView(current.doc);
          if (view.hasApprovedIdentity &&
              !view.ownPeople.contains(personId) &&
              livePeopleOf(current.doc).contains(personId) &&
              !nothingToProtectFor(current.doc, personId)) {
            await _transitionProtection(personId, true);
          }
          return;
        }
        final ctx = await _protectionContext(current.doc);
        if (ctx == null ||
            ctx.view.myPerson == personId ||
            nothingToProtectFor(current.doc, personId) ||
            !ctx.view.selfEntitled(personId)) {
          return;
        }
        if (ctx.slots.authenticatedPolicy(personId, ctx.view)?.hideOwnGifts ==
                true &&
            publishedPolicy(current.doc, personId)?.hideOwnGifts == true) {
          return;
        }
        await _transitionProtection(personId, true);
      });
    } on ProtectedPersonException {
      // Lo vuelve a intentar antes de aprobar.
    } on SlotPublishBlockedException {
      // Igual.
    }
  }

  /// Antes de aprobar un móvil nuevo para [personId] (1.0.6), dentro del
  /// cerrojo v2 y con su ficha ya en el registro: pone en secreto los
  /// regalos para esa persona, para que el común que fija el checkpoint no
  /// lleve ninguno vivo. Si este móvil es de [personId] (conecta su segundo
  /// móvil) no hay a quién ocultar nada y no hace nada. Si no lo consigue,
  /// lanza [PairingProtectionException] y no se aprueba.
  Future<void> protectForPairingWithinLock(
    String personId,
  ) => _serial(() async {
    await _recoverProtection();
    final current = await _requireFamily();
    if (await _usesCommonV4()) {
      final view = await _personView(current.doc);
      if (!view.hasApprovedIdentity &&
          (!view.canWrite ||
              view.personId == null ||
              (await _store.readLocalRegistry(current.doc)).snapshot == null)) {
        throw PairingProtectionException(personId);
      }
      if (view.personId == personId ||
          nothingToProtectFor(current.doc, personId)) {
        return;
      }
      if (view.ownPeople.contains(personId) ||
          !livePeopleOf(current.doc).contains(personId)) {
        throw PairingProtectionException(personId);
      }
      final next = _transitionCommonV4(current.doc, personId, activate: true);
      if (!commonHidesGiftsFor(next, personId)) {
        throw PairingProtectionException(personId);
      }
      await _saveCommonV4(current, next);
      return;
    }
    final ctx = await _protectionContext(current.doc);
    if (ctx == null) throw PairingProtectionException(personId);
    if (ctx.view.myPerson == personId) return;
    // Quien solo regala no tiene regalos que ocultar.
    if (nothingToProtectFor(current.doc, personId)) return;
    if (ctx.slots.authenticatedPolicy(personId, ctx.view)?.hideOwnGifts !=
            true ||
        publishedPolicy(current.doc, personId)?.hideOwnGifts != true) {
      try {
        await _transitionProtection(personId, true);
      } on ProtectedPersonException {
        throw PairingProtectionException(personId);
      } on SlotPublishBlockedException {
        throw PairingProtectionException(personId);
      }
    }
    final latest = await _current();
    final after = await _protectionContext(latest.doc);
    final policy = after?.slots.authenticatedPolicy(personId, after.view);
    if (after == null ||
        policy?.hideOwnGifts != true ||
        publishedPolicy(latest.doc, personId)?.hideOwnGifts != true) {
      throw PairingProtectionException(personId);
    }
  });

  /// Call after the UI confirms that all past gifts will become public.
  Future<void> deactivateProtection(String personId) =>
      _protectionSerial(() => _transitionProtection(personId, false));

  Future<void> _transitionProtection(String person, bool activate) async {
    _store.requireMobileOperation('personProtection');
    final current = await _requireFamily();
    final commonV4 = await _usesCommonV4();
    final view = commonV4 ? await _personView(current.doc) : null;
    if (view != null) {
      if (!view.hasApprovedIdentity ||
          view.ownPeople.contains(person) ||
          !livePeopleOf(current.doc).contains(person)) {
        throw ProtectedPersonException(
          person,
          reason: ProtectedPersonReason.noEntitlement,
        );
      }
    }
    await _ensurePendingDeletesLoaded(current.identity!);
    if (!activate &&
        _pending.entries.any((entry) {
          final intent = entry.value;
          return intent.recipientId == person &&
              (view == null ||
                  _visibleDeleteCollection(
                        view,
                        intent.publishedId ?? entry.key,
                        entry.key,
                        intent,
                      ) !=
                      null);
        })) {
      // Publishing changes gift IDs. Wait for Undo or the durable tombstone
      // before deriving any replacement IDs.
      throw const GiftDeletionPendingException();
    }
    if (commonV4) {
      await _saveCommonV4(
        current,
        _transitionCommonV4(current.doc, person, activate: activate),
      );
      return;
    }
    var ctx = await _protectionContext(current.doc);
    if (ctx == null) {
      throw ProtectedPersonException(
        person,
        reason: ProtectedPersonReason.requiresV2,
      );
    }
    if (!ctx.view.selfEntitled(person)) {
      throw ProtectedPersonException(
        person,
        reason: ctx.view.myPerson == person
            ? ProtectedPersonReason.ownRequestsRestricted
            : ProtectedPersonReason.noEntitlement,
      );
    }
    SurpriseKeyShare? share;
    if (activate &&
        ctx.keyring.sealingKeyFor(
              person,
              ctx.view.epoch,
              allowed: ctx.view.entitledDevices(person),
            ) ==
            null) {
      share = await createSurpriseKey(
        personId: person,
        keyring: ctx.keyring,
        view: ctx.view,
        keys: ctx.keys,
      );
      ctx = ctx.withKeyring(share.keyring);
    }
    final key = ctx.requireKey(person);
    final opened = await ctx.open(person);
    if (!activate && opened.authenticatedPolicy == null) {
      throw ProtectedPersonException(
        person,
        reason: ProtectedPersonReason.protectionPending,
      );
    }
    var scope =
        (await _store.readScope(person) ?? FamilyDoc.empty(current.doc.listId))
            .merge(opened.doc);
    final pending = await _store.readOverflow(person);
    // Deactivation publishes the local leftovers too; none may silently stay
    // behind while the UI says all past gifts are now public.
    if (!activate) {
      scope = scope.merge(_recordsDoc(current.doc.listId, pending));
    }
    final scopeClock = HlcClock(
      node: ctx.view.me,
      last: _store.latestStoredStamp(scope),
    );
    final result = activate
        ? protection_model.activateProtection(
            common: current.doc,
            scope: scope,
            key: key,
            publicClock: _clock!,
            scopeClock: scopeClock,
            authenticated: opened.authenticatedPolicy,
          )
        : protection_model.deactivateProtection(
            common: current.doc,
            scope: scope,
            key: key,
            publicClock: _clock!,
            scopeClock: scopeClock,
            authenticated: opened.authenticatedPolicy,
          );
    var nextScope = result.scope;
    final capacityOverflow = <SyncRecord>[];
    if (activate) {
      // Activation is an editor action: reserve the reconciliation allowance
      // for late writes from older phones, not for the initial migration.
      final records = result.scope.collections[Collections.gifts] ?? const {};
      final live = records.values.where((r) => !r.isDeleted).toList()
        ..sort((a, b) => a.id.compareTo(b.id));
      // Gifts and wish plans share the pool: plans are never dropped, so
      // the gifts get what the plans leave (overflow stays local).
      final room = kMaxSurpriseGifts - liveWishPlans(result.scope);
      final excess = live.skip(room < 0 ? 0 : room).map((r) => r.id).toSet();
      capacityOverflow.addAll(live.where((r) => excess.contains(r.id)));
      // Keep every other scope collection (wish plans) as the transition
      // returned it: only the gifts over the interface cap move out.
      nextScope = FamilyDoc(
        listId: current.doc.listId,
        collections: {
          ...result.scope.collections,
          Collections.gifts: {
            for (final r in records.values)
              if (!excess.contains(r.id)) r.id: r,
          },
        },
      );
    }
    await _saveProtected(ctx, person, result.common, nextScope, result.policy, [
      ...(activate ? pending : <SyncRecord>[]),
      ...result.overflow,
      ...capacityOverflow,
    ], share: share);
  }

  FamilyDoc _transitionCommonV4(
    FamilyDoc doc,
    String person, {
    required bool activate,
  }) {
    final policy = publishedPolicy(doc, person);
    var next = doc;
    if (policy?.hideOwnGifts != activate) {
      final rev = policy?.rev ?? 0;
      next = writePublishedPolicy(
        next,
        _clock!,
        person,
        PolicyState(
          hideOwnGifts: activate,
          rev: rev < kMaxPolicyRev ? rev + 1 : rev,
        ),
      );
      if (identical(next, doc)) return doc;
    }
    final source = activate ? Collections.gifts : Collections.surprises;
    for (final record in _live(doc, source)) {
      if (record['recipientId'] != person ||
          doc.hasGiftRecipientConflict(record.id)) {
        continue;
      }
      if (activate) {
        final existing = next.record(Collections.surprises, record.id);
        // An existing tombstone or a conflicting recipient does not
        // establish that this ordinary record was transferred.
        if (existing != null && existing['recipientId'] != person) {
          continue;
        }
        next = _placeGift(next, Collections.surprises, record);
      } else {
        final published = _publishCommonV4Gift(next, record, person);
        if (identical(published, next)) continue;
        next = published;
      }
      next = next.delete(_clock!, source, record.id);
    }
    return next;
  }

  FamilyDoc _placeGift(FamilyDoc doc, String collection, SyncRecord record) =>
      doc.merge(
        FamilyDoc(
          listId: doc.listId,
          collections: {
            collection: {record.id: record},
          },
        ),
      );

  String _commonV4PublishedId(
    String listId,
    String person,
    String id,
    String salt,
  ) => publishedGiftId(
    listId: listId,
    personId: person,
    giftId: id,
    salt: salt,
    rev: 0,
  );

  FamilyDoc _publishCommonV4Gift(
    FamilyDoc doc,
    SyncRecord record,
    String person, {
    String? replacementId,
  }) {
    final id =
        replacementId ??
        _commonV4PublishedId(
          doc.listId,
          person,
          record.id,
          switch (record[kPublishSaltField]) {
            final String salt => salt,
            _ => '',
          },
        );
    if (doc.hasGiftRecipientConflict(id)) return doc;
    final existing = doc.record(Collections.gifts, id);
    if (existing != null &&
        !existing.isDeleted &&
        existing['recipientId'] != person) {
      return doc;
    }
    return _placeGift(
      doc,
      Collections.gifts,
      SyncRecord(
        id: id,
        fields: {
          for (final field in record.fields.entries)
            if (field.key != kPublishSaltField &&
                field.key != kMovedInField &&
                field.key != kWebNewField)
              field.key: field.value,
        },
      ),
    );
  }

  Future<GiftWriteResult> _writeCommonV4Gift(
    FamilyState current,
    Gift gift,
    Map<String, Object?> fields,
    Gift? original, {
    required String? giverPersonId,
    required int? reviewGeneration,
  }) async {
    final doc = current.doc;
    final view = await _personView(doc);
    if (!view.canWrite) return GiftWriteResult.giftUnavailable;
    if (doc.hasGiftRecipientConflict(gift.id)) {
      return GiftWriteResult.giftUnavailable;
    }
    final source = view.giftCollection(gift.id);
    final previous = view.giftRecord(gift.id);
    if (previous != null &&
        original != null &&
        previous['recipientId'] != original.recipientId) {
      return GiftWriteResult.giftUnavailable;
    }
    if (previous == null &&
        (original != null ||
            doc.collections[Collections.gifts]?.containsKey(gift.id) == true ||
            doc.collections[Collections.surprises]?.containsKey(gift.id) ==
                true)) {
      return GiftWriteResult.giftUnavailable;
    }
    final oldPerson = previous?['recipientId'] as String?;
    final person =
        fields['recipientId'] as String? ?? oldPerson ?? gift.recipientId;
    if (!livePeopleOf(doc).contains(person) ||
        (person != oldPerson && receivesNoGifts(doc, person))) {
      return GiftWriteResult.recipientUnavailable;
    }
    final registry = (await _store.readLocalRegistry(doc)).snapshot?.view;
    final hide =
        publishedPolicy(doc, person)?.hideOwnGifts ??
        (view.hasApprovedIdentity &&
            registry?.devicePeople.contains(person) == true);
    if (hide &&
        (!view.hasApprovedIdentity || view.ownPeople.contains(person))) {
      return GiftWriteResult.giftUnavailable;
    }
    final target =
        hide || (source == Collections.surprises && oldPerson == person)
        ? Collections.surprises
        : Collections.gifts;
    final (result, prepared) = _prepareGiftGiver(
      doc,
      person,
      fields,
      previous: previous,
      giverPersonId: giverPersonId,
      protected: target == Collections.surprises,
    );
    if (result != GiftWriteResult.saved) return result;

    var next = prepared;
    if (previous == null ||
        (source == target &&
            !(source == Collections.surprises && person != oldPerson))) {
      next = next.setChanged(_clock!, target, gift.id, fields);
    } else {
      final record =
          _placeGift(FamilyDoc.empty(doc.listId), Collections.gifts, previous)
              .setChanged(_clock!, Collections.gifts, gift.id, fields)
              .record(Collections.gifts, gift.id)!;
      final relocated =
          oldPerson != person &&
          (source == Collections.surprises || target == Collections.surprises);
      final id = relocated
          ? movedGiftId(
              listId: doc.listId,
              fromPerson: oldPerson!,
              giftId: gift.id,
              salt: previous[kPublishSaltField],
              toPerson: person,
            )
          : gift.id;
      if (doc.hasGiftRecipientConflict(id) ||
          doc.collections[target]?.containsKey(id) == true ||
          (id != gift.id && doc.collections[source]?.containsKey(id) == true)) {
        return GiftWriteResult.giftUnavailable;
      }
      next = next.delete(_clock!, source!, gift.id);
      if (target == Collections.surprises) {
        next = _placeGift(
          next,
          target,
          SyncRecord(
            id: id,
            fields: {
              for (final field in record.fields.entries)
                if (!relocated ||
                    (field.key != kPublishSaltField &&
                        field.key != kMovedInField &&
                        field.key != kWebNewField))
                  field.key: field.value,
            },
          ),
        );
      } else {
        next = _publishCommonV4Gift(next, record, person, replacementId: id);
      }
    }
    await _saveCommonV4(current, next);
    if (!identical(next, prepared)) {
      await _armReviewAfterSave(reviewGeneration, doc.listId);
    }
    return GiftWriteResult.saved;
  }

  FamilyDoc _recordsDoc(String list, Iterable<SyncRecord> records) => FamilyDoc(
    listId: list,
    collections: {
      Collections.gifts: {for (final r in records) r.id: r},
    },
  );

  // Resolve local edits against deletions before publishScope can compact
  // their tombstones. Keep complete, field-merged pending values otherwise.
  List<SyncRecord> _livePending(FamilyDoc scope, List<SyncRecord> pending) {
    final merged = scope.merge(_recordsDoc(scope.listId, pending));
    return [
      for (final id in pending.map((r) => r.id).toSet())
        if (!merged.record(Collections.gifts, id)!.isDeleted)
          merged.record(Collections.gifts, id)!,
    ];
  }

  Future<ProtectedPersonReason?> _saveProtected(
    _ProtectionContext ctx,
    String person,
    FamilyDoc common,
    FamilyDoc scope,
    PolicyState policy,
    List<SyncRecord> pending, {
    SurpriseKeyShare? share,
    SlotSet? preparedSlots,
    Map<String, Map<String, Object?>> additionalScopes = const {},
    String? deletedGiftId,
  }) async {
    final opened = await ctx.open(person);
    final resolvedPending = _livePending(scope.merge(opened.doc), pending);
    // All writes go into this phone's slot; nobody rewrites another writer.
    final result = await publishScope(
      slots: preparedSlots ?? ctx.slots,
      opened: opened,
      view: ctx.view,
      writerKeys: ctx.keys,
      keyring: ctx.keyring,
      policy: policy,
      doc: scope,
      nowMillis: DateTime.now().millisecondsSinceEpoch,
    );
    final (slots, rejected) = await (preparedSlots ?? ctx.slots).merge([
      result.slot,
    ], view: ctx.view);
    var reason = result.leftOut.isNotEmpty
        ? ProtectedPersonReason.blockFull
        : null;
    if (rejected != 0) reason = ProtectedPersonReason.slotsFull;
    final v2state = await _store.readSyncV2State();
    // slotVersions represents resources actually known at the service; local
    // padding slots cannot make a full writer look like a published one.
    final versions = v2state is Map ? v2state['s'] as Map? ?? {} : const {};
    final own = versions.keys
        .where((k) => (k as String).endsWith('/${ctx.view.me}'))
        .length;
    if (!versions.containsKey('$person/${ctx.view.me}')) {
      if (own >= kV2MaxSlotsPerWriter) {
        reason = ProtectedPersonReason.writerSlotsFull;
      }
      if (versions.length >= kMaxSlotsPerList) {
        reason = ProtectedPersonReason.slotsFull;
      }
    }
    final leftovers = _recordsDoc(common.listId, resolvedPending);
    await _store.saveProtectionOperation({
      'list': common.listId,
      'person': person,
      'epoch': ctx.view.epoch,
      'allowed': ctx.view.entitledDevices(person).toList(),
      'common': common.toJson(),
      'scope': result.scope.toJson(),
      'overflow': leftovers.toJson(),
      'slots': slots.toJson(),
      if (additionalScopes.isNotEmpty) 'additionalScopes': additionalScopes,
      if (share != null) 'keys': SurpriseKeyring([share.key]).toJson(),
      if (share != null) 'bundles': [for (final b in share.bundles) b.toJson()],
    });
    await _store.recoverProtectionOperation();
    final current = await _current();
    final tombstone = deletedGiftId == null
        ? null
        : result.scope.record(Collections.gifts, deletedGiftId);
    final sameAuthorization =
        tombstone?.isDeleted == true &&
        rejected == 0 &&
        policy == opened.authenticatedPolicy;
    if (deletedGiftId != null && _pendingDeleteId(deletedGiftId) != null) {
      _protectionRef.read(recentlyDeletedProvider.notifier).add(deletedGiftId);
    }
    _protectionState = AsyncData(
      current._copyWith(
        doc: common,
        protectionRevision: current.protectionRevision + 1,
        authorizationRevision: sameAuthorization
            ? current.authorizationRevision
            : null,
        protectedGiftTombstones: sameAuthorization
            ? {
                ...current.protectedGiftTombstones,
                person:
                    (current.protectedGiftTombstones[person] ??
                            FamilyDoc.empty(common.listId))
                        .merge(_recordsDoc(common.listId, [tombstone!])),
              }
            : null,
      ),
    );
    return reason;
  }

  Future<GiftWriteResult> _upsertProtectedAware(
    FamilyState current,
    _ProtectionContext ctx,
    Gift gift,
    Map<String, Object?> fields,
    Gift? original, {
    Set<String> confirmed = const {},
    String? giverPersonId,
    required int? reviewGeneration,
  }) async {
    var doc = current.doc;
    final previous = doc.record(Collections.gifts, gift.id);
    String? source;
    SyncRecord? secret;
    for (final person in ctx.keyring.people) {
      if (!ctx.view.selfEntitled(person)) continue;
      final scope = await openScope(
        personId: person,
        slots: ctx.slots,
        keyring: ctx.keyring,
        view: ctx.view,
      );
      final local = await _store.readScope(person);
      final record = await _localSecretRecord(
        doc.listId,
        person,
        gift.id,
        scope,
        local,
      );
      if (record != null) {
        source = person;
        secret = record;
        break;
      }
    }
    if ((secret ?? previous)?.isDeleted == true) {
      return GiftWriteResult.giftDeleted;
    }
    if (secret == null && original != null && previous == null) {
      return GiftWriteResult.giftUnavailable;
    }
    // An editor that did not change recipientId must preserve a remote move.
    // Authorization follows the record being written, never the stale form.
    final person =
        fields['recipientId'] as String? ??
        secret?['recipientId'] as String? ??
        previous?['recipientId'] as String? ??
        gift.recipientId;
    if (_isDeletedRecord(doc, Collections.recipients, person)) {
      return GiftWriteResult.recipientUnavailable;
    }
    final previousPerson = previous?['recipientId'];
    // Somebody moved the open gift to the viewer. Saying so would spoil the
    // surprise: it is just not available any more.
    if (original != null &&
        (ctx.ownHidden.contains(source) ||
            ctx.ownHidden.contains(previousPerson))) {
      return GiftWriteResult.giftUnavailable;
    }
    // Capa de pantalla (1.0.6): este móvil no escribe regalos para su
    // persona mientras esté acompañado, ni mueve los que no ve.
    for (final involved in {
      person,
      ?source,
      if (previousPerson is String) previousPerson,
    }) {
      if (ctx.ownHidden.contains(involved)) {
        throw ProtectedPersonException(
          involved,
          reason: ProtectedPersonReason.ownGiftsHidden,
        );
      }
    }
    final blocked = {
      person,
      ?source,
      if (previousPerson is String) previousPerson,
    }.where((involved) => ctx.blocked(doc, involved)).toList();
    for (final involved in blocked) {
      ctx.requireKey(involved);
    }
    final (result, prepared) = _prepareGiftGiver(
      doc,
      person,
      fields,
      previous: secret ?? previous,
      giverPersonId: giverPersonId,
      protected: source != null || blocked.isNotEmpty,
    );
    if (result != GiftWriteResult.saved) return result;
    for (final involved in blocked) {
      if (!confirmed.contains(involved) &&
          ctx.slots.authenticatedPolicy(involved, ctx.view)?.hideOwnGifts !=
              true) {
        // A cached key can make an editor writable while the activation is
        // still only requested. Confirm and move the old gifts before signing
        // that policy in the writer's slot.
        await _transitionProtection(involved, true);
        final latest = await _current();
        final refreshed = (await _protectionContext(latest.doc))!;
        return _upsertProtectedAware(
          latest,
          refreshed,
          gift,
          fields,
          original,
          confirmed: {...confirmed, involved},
          giverPersonId: giverPersonId,
          reviewGeneration: reviewGeneration,
        );
      }
    }
    doc = prepared;
    if (source != null && source != person) {
      return _relocateProtectedGift(
        current,
        ctx,
        source,
        person,
        fields,
        secret!,
        reviewGeneration: reviewGeneration,
      );
    }
    if (previousPerson is String &&
        previousPerson != person &&
        ctx.blocked(doc, previousPerson)) {
      ctx.requireKey(previousPerson);
      return _relocateProtectedGift(
        current,
        ctx,
        previousPerson,
        person,
        fields,
        previous!,
        reviewGeneration: reviewGeneration,
      );
    }
    if (!ctx.blocked(doc, person)) {
      if (previous?.isDeleted == true) {
        return GiftWriteResult.giftDeleted;
      }
      if (original != null && previous == null) {
        return GiftWriteResult.giftUnavailable;
      }
      final next = addPublicGift(
        common: doc,
        clock: _clock!,
        slots: ctx.slots,
        keyring: ctx.keyring,
        view: ctx.view,
        giftId: gift.id,
        fields: fields,
        alone: ctx.alone,
      );
      if (!identical(next, current.doc)) {
        await _store.saveDoc(next);
        _protectionState = AsyncData(current.copyWith(doc: next));
        if (!identical(next, prepared)) {
          await _armReviewAfterSave(reviewGeneration, doc.listId);
        }
      }
      return GiftWriteResult.saved;
    }
    ctx.requireKey(person);
    final opened = await ctx.open(person);
    var scope = (await _store.readScope(person) ?? FamilyDoc.empty(doc.listId))
        .merge(opened.doc);
    final pending = await _store.readOverflow(person);
    final pendingRecord = pending.where((r) => r.id == gift.id).firstOrNull;
    if (secret == null &&
        previous?.isDeleted == true &&
        pendingRecord == null) {
      return GiftWriteResult.giftDeleted;
    }
    if (original != null &&
        secret == null &&
        previous == null &&
        pendingRecord == null) {
      return GiftWriteResult.giftUnavailable;
    }
    final beforeEdit = scope;
    final secretClock = HlcClock(
      node: ctx.view.me,
      last: _store.latestStoredStamp(scope),
    );
    if (doc.maxStamp != null) secretClock.receive(doc.maxStamp!);
    if (previous != null && !previous.isDeleted) {
      scope = scope.merge(_recordsDoc(doc.listId, [previous]));
    }
    if (pendingRecord != null) {
      scope = scope.merge(_recordsDoc(doc.listId, [pendingRecord]));
    }
    var nextCommon = doc;
    if (previous != null && !previous.isDeleted) {
      nextCommon = doc.delete(_clock!, Collections.gifts, gift.id);
    }
    ProtectedPersonReason? failure;
    FamilyDoc candidate;
    try {
      candidate = addSurpriseGift(scope, secretClock, gift.id, fields);
      if (liveSurpriseGifts(candidate) > kMaxSurpriseGifts ||
          !scopeFitsInSlot(candidate, person)) {
        throw const SurpriseSlotFullException();
      }
    } on ProtectedEnvelopeException catch (error) {
      failure = error is SurpriseGiftTooLargeException
          ? ProtectedPersonReason.giftTooLarge
          : ProtectedPersonReason.blockFull;
      candidate = scope.setChanged(
        secretClock,
        Collections.gifts,
        gift.id,
        fields,
      );
    }
    if (failure != null) {
      final record = candidate.record(Collections.gifts, gift.id)!;
      // Keep the previous shared value in the slot and the complete edited
      // record locally until retry succeeds.
      await _saveProtected(
        ctx,
        person,
        nextCommon,
        beforeEdit,
        opened.effective(publishedPolicy(doc, person)),
        [...pending.where((r) => r.id != gift.id), record],
      );
      if (!identical(candidate, scope)) {
        await _armReviewAfterSave(reviewGeneration, doc.listId);
      }
      throw ProtectedPersonException(
        person,
        reason: failure,
        savedLocally: true,
      );
    }
    final reason = await _saveProtected(
      ctx,
      person,
      nextCommon,
      candidate,
      opened.effective(publishedPolicy(doc, person)),
      pending.where((r) => r.id != gift.id).toList(),
    );
    if (!identical(candidate, scope)) {
      await _armReviewAfterSave(reviewGeneration, doc.listId);
    }
    if (reason != null) {
      throw ProtectedPersonException(
        person,
        reason: reason,
        savedLocally: true,
      );
    }
    return GiftWriteResult.saved;
  }

  Future<GiftWriteResult> _relocateProtectedGift(
    FamilyState current,
    _ProtectionContext ctx,
    String source,
    String recipientId,
    Map<String, Object?> fields,
    SyncRecord record, {
    required int? reviewGeneration,
  }) async {
    final opened = await ctx.open(source);
    var scope = (await _store.readScope(source) ?? opened.doc).merge(
      opened.doc,
    );
    scope = scope.merge(_recordsDoc(current.doc.listId, [record]));
    final sourcePending = await _store.readOverflow(source);
    scope = scope.merge(
      _recordsDoc(
        current.doc.listId,
        sourcePending.where((r) => r.id == record.id),
      ),
    );
    if (scope.record(Collections.gifts, record.id)!.isDeleted) {
      return GiftWriteResult.giftDeleted;
    }
    final clock = HlcClock(
      node: ctx.view.me,
      last: _store.latestStoredStamp(scope),
    );
    if (current.doc.maxStamp != null) clock.receive(current.doc.maxStamp!);
    final edited = scope
        .setChanged(clock, Collections.gifts, record.id, fields)
        .record(Collections.gifts, record.id)!;
    // An id cannot be reused after a tombstone, including moves between two
    // secret scopes. All writers derive the same destination id and preserve
    // field stamps so concurrent edits still converge.
    final id = publishedGiftId(
      listId: current.doc.listId,
      personId: source,
      giftId: record.id,
      salt: '${record[kPublishSaltField] ?? ''}\u0000recipient:$recipientId',
      rev: opened.authenticatedPolicy?.rev ?? 0,
    );
    final moved = SyncRecord(
      id: id,
      fields: {
        for (final e in edited.fields.entries)
          if (e.key != kPublishSaltField && e.key != kMovedInField)
            e.key: e.value,
      },
    );
    var common = current.doc;
    if (common.record(Collections.gifts, record.id)?.isDeleted == false) {
      common = common.delete(_clock!, Collections.gifts, record.id);
    }
    var slots = ctx.slots;
    final additional = <String, Map<String, Object?>>{};
    ProtectedPersonReason? failure;
    if (ctx.blocked(common, recipientId)) {
      final target = recipientId;
      final targetOpened = await ctx.open(target);
      var targetScope = (await _store.readScope(target) ?? targetOpened.doc)
          .merge(targetOpened.doc);
      final candidate = targetScope.merge(_recordsDoc(common.listId, [moved]));
      final overflow = _livePending(
        targetScope,
        await _store.readOverflow(target),
      );
      if (liveSurpriseGifts(candidate) > kMaxSurpriseGifts ||
          surpriseRecordBytes(moved) > kMaxSurpriseGiftBytes ||
          !scopeFitsInSlot(candidate, target)) {
        overflow.add(moved);
        failure = surpriseRecordBytes(moved) > kMaxSurpriseGiftBytes
            ? ProtectedPersonReason.giftTooLarge
            : ProtectedPersonReason.blockFull;
      } else {
        targetScope = candidate;
      }
      final published = await publishScope(
        slots: slots,
        opened: targetOpened,
        view: ctx.view,
        writerKeys: ctx.keys,
        keyring: ctx.keyring,
        policy: targetOpened.effective(publishedPolicy(common, target)),
        doc: targetScope,
        nowMillis: DateTime.now().millisecondsSinceEpoch,
      );
      final merged = await slots.merge([published.slot], view: ctx.view);
      slots = merged.$1;
      if (merged.$2 != 0) failure = ProtectedPersonReason.slotsFull;
      additional[target] = {
        'scope': published.scope.toJson(),
        'overflow': _recordsDoc(common.listId, overflow).toJson(),
      };
    } else {
      // publicGiftsBlockedFor above is the same guard used by addPublicGift.
      common = common.merge(_recordsDoc(common.listId, [moved]));
      final stamp = common.maxStamp;
      if (stamp != null) _clock!.receive(stamp);
    }
    await _saveProtected(
      ctx,
      source,
      common,
      scope.delete(clock, Collections.gifts, record.id),
      opened.effective(publishedPolicy(current.doc, source)),
      sourcePending.where((r) => r.id != record.id).toList(),
      preparedSlots: slots,
      additionalScopes: additional,
    );
    await _armReviewAfterSave(reviewGeneration, common.listId);
    if (failure != null) {
      throw ProtectedPersonException(
        recipientId,
        reason: failure,
        savedLocally: true,
      );
    }
    return GiftWriteResult.saved;
  }

  /// Capacity leftovers stay local; retry never falls back to the common.
  Future<void> retryPendingProtectedGifts(String person) =>
      _protectionSerial(() => _retryPendingWithinLock(person));

  /// [retryPendingProtectedGifts] for whoever already holds the v2 lock (the
  /// reconciliation). With [onlyIfProgress], nothing is resealed unless at
  /// least one pending gift now fits.
  Future<bool> _retryPendingWithinLock(
    String person, {
    bool onlyIfProgress = false,
  }) async {
    final current = await _requireFamily();
    final ctx = await _protectionContext(current.doc);
    if (ctx == null) {
      throw ProtectedPersonException(
        person,
        reason: ProtectedPersonReason.requiresV2,
      );
    }
    final opened = await ctx.open(person);
    var scope =
        (await _store.readScope(person) ?? FamilyDoc.empty(current.doc.listId))
            .merge(opened.doc);
    final remaining = <SyncRecord>[];
    for (final record in _livePending(
      scope,
      await _store.readOverflow(person),
    )) {
      final candidate = scope.merge(_recordsDoc(current.doc.listId, [record]));
      if (liveSurpriseGifts(candidate) <= kMaxSurpriseGifts &&
          surpriseRecordBytes(record) <= kMaxSurpriseGiftBytes &&
          scopeFitsInSlot(candidate, person)) {
        scope = candidate;
      } else {
        remaining.add(record);
      }
    }
    if (onlyIfProgress &&
        remaining.length ==
            _livePending(scope, await _store.readOverflow(person)).length) {
      return false;
    }
    await _saveProtected(
      ctx,
      person,
      current.doc,
      scope,
      opened.effective(publishedPolicy(current.doc, person)),
      remaining,
    );
    return true;
  }

  Future<SyncRecord?> _secretGift(
    String id, {
    FamilyState? current,
    String? pendingRecipient,
  }) async {
    final family = current ?? await _requireFamily();
    final ctx = await _protectionContext(family.doc);
    if (ctx == null) {
      if (pendingRecipient != null &&
          (syncProtocolOf(family.doc) == kSyncProtocolV2 ||
              await _store.readSyncV2() != null)) {
        // A missing registry cannot confirm that a pending gift is gone.
        throw ProtectedPersonException(
          pendingRecipient,
          reason: ProtectedPersonReason.registryUnavailable,
        );
      }
      return null;
    }
    for (final person in ctx.keyring.people) {
      if (!ctx.view.selfEntitled(person)) continue;
      final opened = await openScope(
        personId: person,
        slots: ctx.slots,
        keyring: ctx.keyring,
        view: ctx.view,
      );
      if (opened == null) continue;
      final local = await _store.readScope(person);
      final record = await _localSecretRecord(
        family.doc.listId,
        person,
        id,
        opened,
        local,
      );
      if (record != null && !record.isDeleted) return record;
    }
    final public = family.doc.record(Collections.gifts, id);
    final person = public?['recipientId'];
    if (public != null &&
        !public.isDeleted &&
        person is String &&
        ctx.blocked(family.doc, person)) {
      ctx.requireKey(person);
      return public;
    }
    if (pendingRecipient != null &&
        !_isGone(family.doc, Collections.recipients, pendingRecipient) &&
        !_isAlive(family.doc, Collections.gifts, id) &&
        (ctx.blocked(family.doc, pendingRecipient) ||
            (await _localSecretRecord(
                  family.doc.listId,
                  pendingRecipient,
                  id,
                  null,
                  await _store.readScope(pendingRecipient),
                ))?.isDeleted ==
                false)) {
      // Check availability before deciding that a protected gift is gone.
      // A temporary loss of the key or a slot must leave the intent intact.
      await ctx.open(pendingRecipient);
    }
    return null;
  }

  /// Before RG 4: whether the common has moved the gift [id] to a person
  /// whose gifts this phone hides. Every action on it is answered as if it
  /// were gone, never with a reason that names that person.
  Future<bool> _movedOutOfSight(FamilyState current, String id) async {
    final record = current.doc.record(Collections.gifts, id);
    if (record == null || record.isDeleted) return false;
    final ctx = await _protectionContext(current.doc);
    return ctx != null && ctx.ownHidden.contains(record['recipientId']);
  }

  Future<SyncRecord?> _localSecretRecord(
    String listId,
    String person,
    String giftId,
    OpenedScope? opened,
    FamilyDoc? local,
  ) async {
    var scope = opened?.doc ?? FamilyDoc.empty(listId);
    if (local != null) scope = scope.merge(local);
    final pending = (await _store.readOverflow(person))
        .where((r) => r.id == giftId);
    if (pending.isNotEmpty) scope = scope.merge(_recordsDoc(listId, pending));
    return scope.record(Collections.gifts, giftId);
  }

  Future<bool> _deleteSecretGiftNow(
    String id, {
    FamilyState? current,
    String? pendingRecipient,
  }) async {
    final family = current ?? await _requireFamily();
    final record = await _secretGift(
      id,
      current: family,
      pendingRecipient: pendingRecipient,
    );
    if (record == null) return false;
    final ctx = (await _protectionContext(family.doc))!;
    final person = record['recipientId'] as String;
    final opened = await ctx.open(person);
    final scope = (await _store.readScope(person) ?? opened.doc).merge(
      opened.doc,
    );
    await _saveProtected(
      ctx,
      person,
      family.doc.record(Collections.gifts, id)?.isDeleted == false
          ? family.doc.delete(_clock!, Collections.gifts, id)
          : family.doc,
      scope.delete(
        HlcClock(node: ctx.view.me, last: _store.latestStoredStamp(scope)),
        Collections.gifts,
        id,
      ),
      opened.effective(publishedPolicy(family.doc, person)),
      (await _store.readOverflow(person)).where((r) => r.id != id).toList(),
      deletedGiftId: id,
    );
    return true;
  }

  Future<Map<String, GiftDeleteIntent>> _followRemoteGiftPublications(
    FamilyState current,
    FamilyDoc common,
  ) async {
    if (_pending.isEmpty) return {};
    if (await _usesCommonV4()) {
      final view = await _personView(common);
      if (!view.canWrite) return {};
      final followed = <String, GiftDeleteIntent>{};
      for (final MapEntry(key: id, value: intent) in _pending.entries) {
        if (view.ownPeople.contains(intent.recipientId)) continue;
        if (_commonV4GiftPublication(common, id, intent)
            case final published?) {
          followed[id] = intent.copyWith(publishedId: published);
        }
      }
      await _rememberGiftPublications(current.identity!, followed);
      return {};
    }
    final people = {
      for (final intent in _pending.values)
        if (publishedPolicy(common, intent.recipientId) case final policy?
            when intent.publishedId == null && !policy.hideOwnGifts)
          intent.recipientId: policy,
    };
    if (people.isEmpty) return {};
    final ctx = await _protectionContext(common);
    final awaitingPolicy = <String, GiftDeleteIntent>{};
    for (final MapEntry(key: person, value: policy) in people.entries) {
      final opened = ctx != null && ctx.view.selfEntitled(person)
          ? await openScope(
              personId: person,
              slots: ctx.slots,
              keyring: ctx.keyring,
              view: ctx.view,
            )
          : null;
      if (opened != null) {
        await _followGiftPublications(current.identity!, common, opened);
      }
      final authenticated = opened?.authenticatedPolicy;
      if (authenticated != policy) {
        // RX can carry a newer public policy while filtering its gifts
        // against the old signed scope. Keep possible publications pending
        // until that newer policy is authenticated.
        final matches = await _giftPublicationMatches(
          common,
          person,
          policy,
          opened,
          allowUnseenPublication:
              authenticated != null &&
              authenticated.hideOwnGifts &&
              authenticated.rev < policy.rev,
        );
        awaitingPolicy.addAll(matches);
      }
    }
    return awaitingPolicy;
  }

  String? _commonV4GiftPublication(
    FamilyDoc common,
    String id,
    GiftDeleteIntent intent,
  ) {
    if (intent.publishedId != null) return null;
    final sourceDeleted =
        common.record(Collections.surprises, id)?.isDeleted == true;
    // Exchange files omit private tombstones. A deactivation can still
    // be matched to the published ID of a known surprise.
    final deactivated =
        intent.commonCollection == Collections.surprises &&
        publishedPolicy(common, intent.recipientId)?.hideOwnGifts == false;
    if (!sourceDeleted && !deactivated) return null;
    final published = _commonV4PublishedId(
      common.listId,
      intent.recipientId,
      id,
      intent.publishSalt ?? '',
    );
    if (common.hasGiftRecipientConflict(published)) return null;
    // Protection may have been reactivated since the gift was published.
    for (final collection in [Collections.gifts, Collections.surprises]) {
      final record = common.record(collection, published);
      if (record != null && !record.isDeleted) {
        return record['recipientId'] == intent.recipientId ? published : null;
      }
    }
    return sourceDeleted && deactivated ? published : null;
  }

  Future<void> _followGiftPublications(
    FamilyIdentity identity,
    FamilyDoc common,
    OpenedScope opened,
  ) async {
    final person = opened.personId;
    final policy = opened.effective(publishedPolicy(common, person));
    if (policy.hideOwnGifts || policy != opened.authenticatedPolicy) return;
    await _rememberGiftPublications(
      identity,
      await _giftPublicationMatches(common, person, policy, opened),
    );
  }

  Future<void> _rememberGiftPublications(
    FamilyIdentity identity,
    Map<String, GiftDeleteIntent> followed,
  ) async {
    // Keep both IDs blocked in memory while Undo is waiting to be saved.
    final active = <String, GiftDeleteIntent>{};
    for (final entry in followed.entries) {
      if (_cancellingDeletes.contains(entry.key)) {
        _pending[entry.key] = entry.value;
      } else {
        active[entry.key] = entry.value;
      }
    }
    if (active.isEmpty) return;
    // Persist the correspondence before exposing the new public ID or
    // clearing its source record. The original timer continues to own it.
    await _savePendingDeletes(identity, additions: active);
    if (_protectionRef.mounted) _pending.addAll(active);
  }

  Future<Map<String, GiftDeleteIntent>> _giftPublicationMatches(
    FamilyDoc common,
    String person,
    PolicyState policy,
    OpenedScope? opened, {
    bool allowUnseenPublication = false,
  }) async {
    final pending = _pending.entries.where(
      (entry) =>
          entry.value.recipientId == person && entry.value.publishedId == null,
    );
    if (pending.isEmpty) return {};
    final local = await _store.readScope(person);
    final overflow = await _store.readOverflow(person);
    final followed = <String, GiftDeleteIntent>{};
    for (final entry in pending) {
      final id = entry.key;
      final intent = entry.value;
      final records = [
        local?.record(Collections.gifts, id),
        if (opened != null)
          for (final part in opened.parts.values)
            part.doc.record(Collections.gifts, id),
        ...overflow.where((record) => record.id == id),
      ];
      // Older two-field intentions have no salt. Use the private source
      // copies before reconciliation clears them or merges in a tombstone.
      final salts = {
        ?intent.publishSalt,
        for (final record in records)
          if (record != null && !record.isDeleted)
            switch (record[kPublishSaltField]) {
              final String salt => salt,
              _ => '',
            },
      };
      for (final salt in salts) {
        final publishedId = publishedGiftId(
          listId: common.listId,
          personId: person,
          giftId: id,
          salt: salt,
          rev: policy.rev,
        );
        final published = common.record(Collections.gifts, publishedId);
        if ((published == null && allowUnseenPublication) ||
            (published != null &&
                !published.isDeleted &&
                published['recipientId'] == person)) {
          followed[id] = intent.copyWith(publishedId: publishedId);
          break;
        }
      }
    }
    return followed;
  }

  /// Called by sync while it owns the lock, after reading the verified
  /// registry/slots. Confirms requests and moves late public gifts safely.
  Future<bool> reconcileProtectedPeopleWithinLock() => _serial(() async {
    await _recoverProtection();
    var changed = false;
    var current = await _requireFamily();
    await _ensurePendingDeletesLoaded(current.identity!);
    final awaitingPolicy = await _followRemoteGiftPublications(
      current,
      current.doc,
    );
    if (await _usesCommonV4()) {
      final view = await _personView(current.doc);
      if (!view.hasApprovedIdentity) return false;
      final registry = (await _store.readLocalRegistry(current.doc))
          .snapshot
          ?.view;
      if (registry == null) return false;
      final otherPeople = otherActiveDevicePeople(registry);
      if (!setEquals(otherPeople, current.otherDevicePeople)) {
        current = current._withPublicChanges(otherDevicePeople: otherPeople);
        _protectionState = AsyncData(current);
      }
      final policies = publishedPolicies(current.doc);
      var doc = current.doc;
      for (final person in {
        for (final entry in policies.entries)
          if (entry.value.hideOwnGifts) entry.key,
        for (final person in registry.devicePeople)
          if (!policies.containsKey(person) && !receivesNoGifts(doc, person))
            person,
      }) {
        if (!view.ownPeople.contains(person) &&
            livePeopleOf(doc).contains(person)) {
          doc = _transitionCommonV4(doc, person, activate: true);
        }
      }
      await _saveCommonV4(current, doc);
      return !identical(doc, current.doc);
    }
    final awaitingPeople = {
      for (final intent in awaitingPolicy.values) intent.recipientId,
    };
    var ctx = await _protectionContext(current.doc);
    if (ctx == null) return false;
    // 1.0.6: aprobada la ficha nueva, ya no hay persona de antes que ocultar.
    final identity = current.identity;
    if (identity != null &&
        identity.formerSelf.isNotEmpty &&
        ctx.view.selfApproved &&
        ctx.view.myPerson == identity.selfRecipientId) {
      final cleared = identity.withFormerSelf(const {});
      await _store.saveIdentity(cleared);
      current = current.copyWith(identity: cleared);
      _protectionState = AsyncData(current);
      ctx = await _protectionContext(current.doc);
      if (ctx == null) return false;
    }
    final otherPeople = otherActiveDevicePeople(ctx.view);
    if (otherPeople.length != current.otherDevicePeople.length ||
        !otherPeople.containsAll(current.otherDevicePeople)) {
      _protectionState = AsyncData(
        current._withPublicChanges(otherDevicePeople: otherPeople),
      );
    }
    // 1.0.6: toda persona con un dispositivo en la familia tiene sus regalos
    // en secreto. La activa cualquier móvil con derecho, sin esperar a que
    // nadie la pida; una desactivación firmada desde otro móvil se respeta
    // (ya hay registro de su política).
    for (final person in peopleToAutoProtect(
      current.doc,
      ctx.view,
      slots: ctx.slots,
    )) {
      try {
        await _transitionProtection(person, true);
        changed = true;
      } on ProtectedPersonException {
        // Sin clave o sin poder abrir el bloque: lo intenta la próxima vuelta
        // u otro móvil con derecho; mientras, la capa de pantalla oculta.
      } on SlotPublishBlockedException {
        // Igual.
      }
      ctx = await _protectionContext((await _current()).doc);
      if (ctx == null) return changed;
    }
    // La propia persona, si nadie lo ha hecho aún: pide la protección para
    // que la confirme un móvil con derecho (también uno 1.0.5, que confirma
    // solo). Sin nadie que pueda confirmarla no publica nada.
    if (await _requestOwnProtection(ctx!)) changed = true;
    for (final person in {
      ...publishedPolicies(current.doc).keys,
      ...ctx.keyring.people,
    }) {
      // Reconciliation could move the imported copy back into the scope and
      // replace the claimed policy before we can verify its correspondence.
      if (awaitingPeople.contains(person)) continue;
      if (!ctx!.view.selfEntitled(person)) continue;
      final common = (await _current()).doc;
      final policy = ctx.slots.authenticatedPolicy(person, ctx.view);
      if (ctx.blocked(common, person) &&
          (policy == null || !policy.hideOwnGifts)) {
        await _transitionProtection(person, true);
        changed = true;
      } else {
        final opened = await openScope(
          personId: person,
          slots: ctx.slots,
          keyring: ctx.keyring,
          view: ctx.view,
        );
        if (opened == null || opened.unreadableWriters.isNotEmpty) continue;
        final scope = (await _store.readScope(person) ?? opened.doc).merge(
          opened.doc,
        );
        final pending = await _store.readOverflow(person);
        final livePending = _livePending(scope, pending);
        final key = ctx.keyring.sealingKeyFor(
          person,
          ctx.view.epoch,
          allowed: ctx.view.entitledDevices(person),
        );
        if (key == null) {
          continue;
        }
        var result = reconcileProtection(
          common: common,
          scope: scope,
          opened: opened,
          key: key,
          publicClock: _clock!,
          scopeClock: HlcClock(
            node: ctx.view.me,
            last: _store.latestStoredStamp(scope),
          ),
        );
        final overflow = [...result.overflow];
        // The model bounds each batch. Finish all public batches before the
        // engine can send any common, including more than eight late gifts.
        while (result.policy.hideOwnGifts &&
            (result.common.collections[Collections.gifts]?.values ??
                    const <SyncRecord>[])
                .any((r) => !r.isDeleted && r['recipientId'] == person)) {
          result = reconcileProtection(
            common: result.common,
            scope: result.scope,
            opened: opened,
            key: key,
            publicClock: _clock!,
            scopeClock: HlcClock(
              node: ctx.view.me,
              last: result.scope.maxStamp,
            ),
          );
          overflow.addAll(result.overflow);
        }
        await _followGiftPublications(current.identity!, result.common, opened);
        if (result.common.canonicalJson() != common.canonicalJson() ||
            result.scope.canonicalJson() != scope.canonicalJson() ||
            _recordsDoc(common.listId, pending).canonicalJson() !=
                _recordsDoc(common.listId, livePending).canonicalJson()) {
          await _saveProtected(
            ctx,
            person,
            result.common,
            result.scope,
            result.policy,
            [...livePending, ...overflow],
          );
          changed = true;
        }
      }
      ctx = await _protectionContext((await _current()).doc);
    }
    // Lo que no cupo en el bloque y quedó guardado aquí (`saveOverflow`) se
    // vuelve a intentar solo, por si ahora cabe (otra versión con un tope
    // mayor, o se ha borrado algo). Sin avance no se vuelve a sellar nada.
    for (final person in ctx?.keyring.people ?? const <String>[]) {
      if (!ctx!.view.selfEntitled(person)) continue;
      if ((await _store.readOverflow(person)).isEmpty) continue;
      try {
        if (await _retryPendingWithinLock(person, onlyIfProgress: true)) {
          changed = true;
        }
      } on ProtectedPersonException {
        // Sigue pendiente; la hoja de pendientes lo explica.
      } on SlotPublishBlockedException {
        // Igual.
      }
    }
    for (final id in _pending.keys.toList()) {
      final intent = _pending[id];
      if (intent != null &&
          intent.publishedId != null &&
          !_cancellingDeletes.contains(id) &&
          !clock.now().isBefore(intent.expiresAt)) {
        await _finishPendingDelete(await _current(), id, intent);
        changed = true;
      }
    }
    return changed;
  });

  // ----------------------------------------------- deseos visibles (ADR 0010)

  /// Apunta un deseo para la persona de este móvil. Solo escribe en
  /// `wishes`; el autor sale del registro de móviles en este momento.
  Future<WishWrite> createOwnWish(VisibleWishPatch patch, {String? id}) =>
      _wishWrite(
        (doc, clock, ctx) => doc.createOwnWish(clock, ctx, patch, id: id),
        reviewGeneration: _reviewGeneration,
      );

  /// Sugiere un deseo visible para [recipientId] («Visible para ...»): lo
  /// crea quien lo apunta y desde entonces solo [recipientId] lo edita.
  Future<WishWrite> suggestVisibleWish(
    String recipientId,
    VisibleWishPatch patch, {
    String? id,
  }) => _wishWrite(
    (doc, clock, ctx) =>
        doc.suggestVisibleWish(clock, ctx, recipientId, patch, id: id),
    reviewGeneration: _reviewGeneration,
  );

  /// Cambia el contenido visible de un deseo. Solo su persona; otra recibe
  /// `notWishOwner` sin escribir nada.
  Future<WishWrite> editVisibleWish(String wishId, VisibleWishPatch patch) =>
      _wishWrite(
        (doc, clock, ctx) => doc.editVisibleWish(clock, ctx, wishId, patch),
        reviewGeneration: _reviewGeneration,
      );

  /// Quita un deseo de la lista de su persona. Los planes de otros siguen
  /// con la copia que cogieron.
  Future<WishWrite> removeWish(String wishId) =>
      _wishWrite((doc, clock, ctx) => doc.removeWish(clock, ctx, wishId));

  Future<WishWrite> _wishWrite(
    WishWrite Function(FamilyDoc doc, HlcClock clock, WishContext ctx) op, {
    int? reviewGeneration,
  }) => _protectionSerial(() async {
    final current = await _requireFamily();
    final doc = current.doc;
    final ctx = await _wishContext(current);
    final write = op(doc, _clock!, ctx);
    final commonV4 = await _usesCommonV4();
    if (write.ok && !identical(write.doc, doc)) {
      if (commonV4) {
        await _saveCommonV4(current, write.doc);
      } else {
        await _store.saveDoc(write.doc);
        _protectionState = AsyncData(
          current.copyWith(doc: _store.savedDoc(write.doc)),
        );
      }
      final id = write.wishId;
      if (reviewGeneration != null && id != null) {
        final record = write.doc.record(Collections.wishes, id);
        final wish = record == null ? null : Wish.fromRecord(record);
        if (wish != null) {
          await _armReviewAfterSave(reviewGeneration, doc.listId);
        }
      }
    }
    return commonV4 ? write.withDoc((await _personView(write.doc)).doc) : write;
  });

  /// El contexto de autor de este móvil, construido en el momento de escribir
  /// con el registro actual y la identidad de la familia (nada guardado de
  /// antes). Un móvil v2 sin registro legible no escribe deseos.
  Future<WishContext> _wishContext(FamilyState current) async {
    final doc = current.doc;
    if (await _usesCommonV4() && !(await _personView(doc)).canWrite) {
      return WishContext.singlePhone(
        identity: () => null,
        registry: () => null,
        livePeople: () => const {},
      );
    }
    final read = await _store.readLocalRegistry(doc);
    if (read.snapshot case final snapshot?) {
      return WishContext.device(
        view: () => snapshot.view,
        localKeys: snapshot.keys,
      );
    }
    final identity = current.identity;
    if (read.hasV2Identity || identity == null) {
      return WishContext.singlePhone(
        identity: () => null,
        registry: () => null,
        livePeople: () => const <String>{},
      );
    }
    final people = livePeopleOf(doc);
    return WishContext.singlePhone(
      identity: () => LocalWishIdentity(
        listId: identity.listId,
        selfRecipientId: identity.selfRecipientId,
        paired: identity.paired,
      ),
      registry: () => null,
      livePeople: () => people,
    );
  }

  // ------------------------------------------------ planes de deseos (ADR 0010)

  /// Coge el deseo [wishId] (ADR 0010): crea un plan en el bloque secreto de
  /// su persona, con la copia de lo visible ahora. Un reintento (con el mismo
  /// [planId], o sin él si ya hay un plan vivo de esta persona para ese
  /// deseo) no escribe otro. Una sola operación durable: el diario guarda el
  /// ámbito entero antes de exponerlo, así que un cierre a medias se
  /// reanuda sin duplicar.
  Future<WishPlanOutcome> claimWish(
    String wishId, {
    String? planId,
    String? giverId,
  }) => _protectionSerial(() async {
    final current = await _requireFamily();
    final view = await _usesCommonV4() ? await _personView(current.doc) : null;
    if (view?.hasApprovedIdentity == false) {
      return _planFailure(current.doc, WishPlanError.notEntitled);
    }
    final record = current.doc.record(Collections.wishes, wishId);
    final wish = view == null || record?.isDeleted == true
        ? record
        : view.doc.record(Collections.wishes, wishId);
    // A tombstone has no recipient: tell removed from missing before needing it.
    final recipient = wish?['recipientId'];
    if (wish == null || (!wish.isDeleted && recipient is! String)) {
      return _planFailure(current.doc, WishPlanError.wishNotFound);
    }
    if (wish.isDeleted) {
      return _planFailure(current.doc, WishPlanError.wishRemoved);
    }
    final id = planId ?? newWishPlanId();
    return _wishPlanWrite(
      recipient as String,
      (scope, clock, view, limits, common, v4) => scope.claimWish(
        clock,
        view,
        common,
        wishId,
        planId: id,
        giverId: giverId,
        limits: limits,
        commonFormat: v4,
      ),
      newPlanId: id,
    );
  });

  /// Ids of the live plans, in the scopes this device can open, that deleting
  /// [personId] (their recipient) or the givers [aliases] changes: the same
  /// rule `_cascadeGiftReferences` applies to them.
  Future<List<String>> _affectedPlanIds(
    FamilyDoc doc,
    String? personId,
    Set<String> aliases,
  ) async {
    if (await _usesCommonV4()) {
      final view = await _personView(doc);
      return [
        for (final record in view.doc.recordsIn(Collections.wishPlans))
          if ((personId != null && record['recipientId'] == personId) ||
              aliases.contains(record['giverId']))
            record.id,
      ]..sort();
    }
    final ctx = await _protectionContext(doc);
    if (ctx == null || await syncServiceRevoked(_protectionRef)) {
      return const <String>[];
    }
    final ids = <String>{};
    for (final person in ctx.keyring.people) {
      final opened = await openScope(
        personId: person,
        slots: ctx.slots,
        keyring: ctx.keyring,
        view: ctx.view,
      );
      if (opened == null) continue;
      final scope = (await _store.readScope(person) ?? opened.doc).merge(
        opened.doc,
      );
      for (final plan in scope.livePlans) {
        if ((personId != null && plan.recipientId == personId) ||
            (plan.giverId != null && aliases.contains(plan.giverId))) {
          ids.add(plan.planId);
        }
      }
    }
    if (await syncServiceRevoked(_protectionRef)) return const <String>[];
    return ids.toList()..sort();
  }

  WishPlanOutcome _planFailure(
    FamilyDoc doc,
    WishPlanError error, {
    ProtectedPersonReason? failure,
  }) => WishPlanOutcome(
    WishPlanWrite.failed(FamilyDoc.empty(doc.listId), error),
    failure: failure,
  );

  /// Cambia campos privados del plan [planId] de [person].
  Future<WishPlanOutcome> editWishPlan(
    String person,
    String planId,
    PrivatePlanPatch patch,
  ) => _protectionSerial(
    () => _wishPlanWrite(
      person,
      (scope, clock, view, limits, _, v4) => scope.editPlan(
        clock,
        view,
        planId,
        patch,
        limits: limits,
        commonFormat: v4,
      ),
      existingPlanId: planId,
    ),
  );

  /// Suelta el plan [planId] de [person]: lápida en el bloque.
  Future<WishPlanOutcome> releaseWishPlan(String person, String planId) =>
      _protectionSerial(
        () => _wishPlanWrite(
          person,
          (scope, clock, view, _, _, v4) =>
              scope.releasePlan(clock, view, planId, commonFormat: v4),
          existingPlanId: planId,
        ),
      );

  /// Borra el plan [planId] de [person]: lápida en el bloque.
  Future<WishPlanOutcome> deleteWishPlan(String person, String planId) =>
      _protectionSerial(
        () => _wishPlanWrite(
          person,
          (scope, clock, view, _, _, v4) =>
              scope.deletePlan(clock, view, planId, commonFormat: v4),
          existingPlanId: planId,
        ),
      );

  /// El plan [planId] de [person] pasa a ser un regalo sorpresa
  /// independiente; el deseo de [person] no se toca.
  Future<WishPlanOutcome> convertWishPlanToSurprise(
    String person,
    String planId, {
    required int year,
    String? occasionId,
    String? giftId,
  }) {
    final reviewGeneration = _reviewGeneration;
    return _protectionSerial(
      () => _wishPlanWrite(
        person,
        (scope, clock, view, limits, common, v4) => scope.convertPlanToSurprise(
          clock,
          view,
          planId,
          common: common,
          year: year,
          occasionId: occasionId,
          giftId: giftId,
          limits: limits,
          commonFormat: v4,
        ),
        existingPlanId: planId,
        reviewGeneration: reviewGeneration,
      ),
    );
  }

  /// Los deseos de [person] con el estado que les dan los planes, solo si
  /// este móvil puede abrir su bloque; si no, nada (la propia persona no ve
  /// ni cuenta ningún plan).
  Future<List<WishPlanRow>> wishPlanRows(String person) async {
    final current = await _requireFamily();
    if (await _usesCommonV4()) {
      return (await _personView(current.doc)).wishPlanRows(person);
    }
    final ctx = await _protectionContext(current.doc);
    if (ctx == null || !ctx.view.selfEntitled(person)) {
      return const <WishPlanRow>[];
    }
    final opened = await openScope(
      personId: person,
      slots: ctx.slots,
      keyring: ctx.keyring,
      view: ctx.view,
    );
    if (opened == null) return const <WishPlanRow>[];
    var scope = opened.doc;
    final local = await _store.readScope(person);
    if (local != null && opened.unreadableWriters.isEmpty) {
      scope = scope.merge(local);
    }
    return deriveWishPlanRows(
      common: current.doc,
      scope: scope,
      recipientId: person,
    );
  }

  Future<WishPlanOutcome> _wishPlanWrite(
    String person,
    WishPlanWrite Function(
      FamilyDoc scope,
      HlcClock scopeClock,
      RegistryView view,
      SlotLimits limits,
      FamilyDoc common,
      bool commonFormat,
    )
    op, {
    String? existingPlanId,
    String? newPlanId,
    int? reviewGeneration,
  }) async {
    _store.requireMobileOperation('wishPlans');
    final current = await _requireFamily();
    if (await _usesCommonV4()) {
      final doc = current.doc;
      final view = await _personView(doc);
      if (!view.hasApprovedIdentity || view.ownPeople.contains(person)) {
        return _planFailure(doc, WishPlanError.notEntitled);
      }
      if (existingPlanId != null &&
          view.doc.record(
                Collections.wishPlans,
                existingPlanId,
              )?['recipientId'] !=
              person) {
        return _planFailure(doc, WishPlanError.planNotFound);
      }
      if (newPlanId != null &&
          doc.collections[Collections.wishPlans]?.containsKey(newPlanId) ==
              true &&
          view.doc.record(Collections.wishPlans, newPlanId) == null) {
        return _planFailure(doc, WishPlanError.planIdInUse);
      }
      final registry = (await _store.readLocalRegistry(doc)).snapshot?.view;
      if (registry == null) return _planFailure(doc, WishPlanError.notEntitled);
      final write = op(doc, _clock!, registry, const SlotLimits(), doc, true);
      if (!write.ok) return _planFailure(doc, write.error!);
      await _saveCommonV4(current, write.scope);
      if (!identical(doc, write.scope)) {
        await _armReviewAfterSave(reviewGeneration, doc.listId);
      }
      return WishPlanOutcome(
        write.withScope((await _personView(write.scope)).doc),
      );
    }
    final ctx = await _protectionContext(current.doc);
    if (ctx == null) {
      return _planFailure(
        current.doc,
        WishPlanError.unavailable,
        failure: ProtectedPersonReason.requiresV2,
      );
    }
    final OpenedScope opened;
    try {
      opened = await ctx.open(person);
    } on ProtectedPersonException catch (error) {
      if (error.reason == ProtectedPersonReason.noEntitlement ||
          error.reason == ProtectedPersonReason.ownRequestsRestricted) {
        return _planFailure(current.doc, WishPlanError.notEntitled);
      }
      // Missing epoch key, unreadable slot...: a typed failure, not a throw.
      return _planFailure(
        current.doc,
        WishPlanError.unavailable,
        failure: error.reason,
      );
    }
    final scope =
        (await _store.readScope(person) ?? FamilyDoc.empty(current.doc.listId))
            .merge(opened.doc);
    final plan = existingPlanId == null
        ? null
        : scope.record(ScopeCollections.wishPlans, existingPlanId);
    if (plan != null &&
        !plan.isDeleted &&
        plan['claimantPersonId'] != ctx.view.myPerson) {
      return _planFailure(current.doc, WishPlanError.notClaimant);
    }
    // The scope clock only ever receives the public stamps; the public clock
    // never sees a scope stamp.
    final clock = HlcClock(
      node: ctx.view.me,
      last: _store.latestStoredStamp(scope),
    );
    final publicMax = current.doc.maxStamp;
    if (publicMax != null) {
      try {
        clock.receive(publicMax);
      } on HlcDriftException {
        // An unreasonable public stamp does not move the scope clock.
      }
    }
    // A plan only goes into a block that every other phone entitled to it
    // announces it understands (a 1.0.6 would reject the whole block, gifts
    // included): ADR 0010, security review A1.
    if (!wishPlansAllowed([
      for (final device in ctx.view.entitledDevices(person))
        if (device != ctx.view.me) opened.parts[device],
    ])) {
      return _planFailure(current.doc, WishPlanError.devicesNeedUpdate);
    }
    // The same limits publishScope will seal with: a plan that would not be
    // sealed is refused instead of staying out of the slot.
    final limits = SlotLimits(
      maxLive: slotGiftLimitFor([
        for (final device in ctx.view.entitledDevices(person))
          if (device != ctx.view.me) opened.parts[device],
      ]),
      seen: {
        for (final e in opened.parts.entries)
          if (e.key != ctx.view.me) e.key: e.value.header.version,
      },
    );
    final write = op(scope, clock, ctx.view, limits, current.doc, false);
    if (!write.ok || identical(write.scope, scope)) {
      return WishPlanOutcome(write);
    }
    final reason = await _saveProtected(
      ctx,
      person,
      current.doc,
      write.scope,
      opened.effective(publishedPolicy(current.doc, person)),
      await _store.readOverflow(person),
    );
    await _armReviewAfterSave(reviewGeneration, current.doc.listId);
    return WishPlanOutcome(write, pendingReason: reason);
  }

  Future<bool> _requestOwnProtection(_ProtectionContext ctx) async {
    final view = ctx.view;
    final mine = view.myPerson;
    final registry = ctx.registry;
    if (mine == null ||
        registry == null ||
        nothingToProtectFor((await _current()).doc, mine) ||
        view.self.kind != DeviceKind.mobile ||
        !view.selfApproved ||
        view.revokedByOthers ||
        !view.accompanied(mine)) {
      return false;
    }
    final current = await _current();
    if (current.doc.record(Collections.policies, mine) != null ||
        ctx.slots.authenticatedPolicy(mine, view) != null) {
      return false;
    }
    final reason = await protectionRequestReason((
      registry: registry,
      view: view,
      keys: ctx.keys,
    ), mine);
    if (reason != null) return false;
    final next = protection_policy.requestProtection(
      current.doc,
      _clock!,
      mine,
      authenticated: null,
    );
    if (identical(next, current.doc)) return false;
    await _store.saveDoc(next);
    _protectionState = AsyncData(current.copyWith(doc: next));
    return true;
  }
}

/// No se han podido poner en secreto los regalos de [personId] antes de
/// aprobar su móvil nuevo: no se aprueba (1.0.6).
class PairingProtectionException implements Exception {
  /// Crea el error.
  const PairingProtectionException(this.personId);

  /// La persona del móvil nuevo.
  final String personId;

  @override
  String toString() => 'PairingProtectionException';
}

/// El resultado de una operación sobre un plan de deseo: lo que dijo el
/// modelo y, si el cambio quedó guardado solo en este móvil (el bloque no
/// cabe o faltan plazas), por qué.
class WishPlanOutcome {
  /// Crea el resultado.
  const WishPlanOutcome(this.write, {this.pendingReason, this.failure});

  /// Con [WishPlanError.unavailable], por qué no se pudo abrir el bloque.
  final ProtectedPersonReason? failure;

  /// Lo que dijo el modelo.
  final WishPlanWrite write;

  /// Con cambio hecho, por qué solo quedó en local (null si ya está sellado).
  final ProtectedPersonReason? pendingReason;

  /// Si se hizo.
  bool get ok => write.ok;
}
