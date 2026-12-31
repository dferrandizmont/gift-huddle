part of 'phone.dart';

/// How long a change of group can go without saying anything.
const _switchPatience = Duration(milliseconds: 250);

/// What a group has to load before it is given up.
const _loadPatience = Duration(seconds: 20);

/// And once it has failed: enough for a storage that stumbled to be asked
/// again. `future` alone would wait for a retry that never comes while nobody
/// listens, with somebody in front of a screen that does not answer.
const _retryPatience = Duration(milliseconds: 800);

/// What the group that is open has to let go of the phone. Its requests give
/// way before (`V2FamilyLock.patience`); if even so it does not, the group
/// stays open and the screen is free again, with nothing lost.
const _leavePatience = Duration(seconds: 2);

/// What an erase from the repair gives, in all, to the groups that open for
/// them to leave the server. It was already confirmed: it does not stop.
const _eraseLeavePatience = Duration(seconds: 10);

/// Past [_eraseLeavePatience], for a group that is closing to say how it went.
const _eraseGrace = Duration(seconds: 1);

/// [_leavePatience], among everything that is waited for in one change.
class _Patience {
  final _spent = Stopwatch()..start();

  /// Throws [TimeoutException].
  Future<void> wait(Future<void> work) {
    final left = _leavePatience - _spent.elapsed;
    return work.timeout(left.isNegative ? Duration.zero : left);
  }
}

/// The groups of the phone (ADR 0012, phase D), always in the queue of
/// [PhoneController._serial].
///
/// The group that is entered is loaded next to the one on screen, that stays
/// whole until the other can take its place in a single frame. So a group that
/// does not open changes nothing, and nobody waits for the network: the one
/// that was left finishes behind, with its own credentials.
extension _Groups on PhoneController {
  PhoneGroupsNotifier get _told =>
      installation.read(phoneGroupsProvider.notifier);

  /// Tells the interface what the index says. Nothing is read for it.
  void _tellGroups(FamilyIndex? index) {
    if (_disposed) return;
    if (index == null) {
      _told.set(const PhoneGroups());
      return;
    }
    final listed = [
      for (final entry in index.entries)
        if (entry.state != FamilyEntryState.erasing) entry,
    ];
    _told.set(
      PhoneGroups(
        groups: [for (final entry in listed) PhoneGroup.of(entry)],
        openId: _entry?.localFamilyId,
        reserved:
            index.entries.length -
            listed.length +
            _unfinished.where((root) => index.entryOf(root) == null).length,
        notice: installation.read(phoneGroupsProvider)?.notice,
      ),
    );
  }

  /// After something that may have stopped halfway.
  Future<void> _retell() async {
    try {
      final read = await _index.read();
      if (read is FamilyIndexValid) _tellGroups(read.index);
    } on Object catch (error) {
      PhoneController._deferred(error);
    }
  }

  void _notice(GroupNotice notice) {
    if (_disposed ||
        (notice.name.isEmpty &&
            notice is! GroupJoinLostNotice &&
            notice is! GroupJoinHalfwayNotice)) {
      return;
    }
    final now = installation.read(phoneGroupsProvider);
    if (now != null) _told.set(now.withNotice(notice));
  }

  /// Under the lock of the open family, like its publications: «Erase
  /// everything» holds it too, and an index must not appear behind it.
  ///
  /// Whoever asks occupies the queue of [PhoneController._serial]: if the lock
  /// does not come within [_leavePatience], [task] never runs and this throws
  /// [V2FamilyBusy].
  Future<T> _locked<T>(Future<T> Function() task) {
    final family = families.current;
    if (family == null) throw StateError('no family is open');
    return family
        .read(v2FamilyLockProvider)
        .runSoon(task, within: _leavePatience);
  }

  /// What is written in the index about a group that was left, or is left to
  /// delete of one. It waits for the open family outside the queue, in the
  /// order in which it was asked: nobody has to wait for it.
  void _afterwards(Future<void> Function() task) {
    _remembering = _remembering
        .then((_) async {
          while (!_disposed) {
            final family = families.current;
            if (family == null) return;
            await family.read(v2FamilyLockProvider).run(() async {});
            try {
              return await _serial(task);
            } on V2FamilyBusy {
              // Somebody else took the lock first.
            }
          }
        })
        .catchError(PhoneController._deferred);
  }

  /// Changes the index if it can be read, and only if something changes.
  Future<FamilyIndex?> _changeIndex(
    FamilyIndex Function(FamilyIndex index) change,
  ) async {
    final read = await _index.read();
    if (read is! FamilyIndexValid) return null;
    final next = change(read.index);
    if (!identical(next, read.index)) await _index.publish(next);
    return next;
  }

  /// The open group is the one of the next start.
  Future<void> _select() => _locked(_reselect);

  Future<void> _reselect() async {
    final index = await _changeIndex((index) {
      final id = _entry?.localFamilyId;
      return id == null ||
              index.selected == id ||
              index.entries.every((entry) => entry.localFamilyId != id)
          ? index
          : index.select(id);
    });
    if (index != null) _tellGroups(index);
  }

  /// What additions that were cut left. With the list already on screen, and
  /// in the queue where they are made: no creation can be on its way. Joining a
  /// group that the other phone may have approved goes on (`_PhoneJoin.keeps`):
  /// it is told apart from the rest before anything is deleted.
  Future<void> _clearAdditions(
    ProviderContainer family,
    Set<String> additions,
  ) async {
    _unfinished = additions;
    for (final root in additions) {
      try {
        final index = await _index.read();
        if (index is! FamilyIndexValid) return;
        if (index.index.entryOf(root) != null) {
          // It did become a group: only its note was left behind.
          if (root != _root.name) await join.forget(root);
        } else if (await join.keeps(root)) {
          continue;
        } else {
          await family
              .read(v2FamilyLockProvider)
              .runSoon(
                () => _remover.clearAddition(root),
                within: _leavePatience,
              );
        }
        _unfinished = {..._unfinished}..remove(root);
      } on Object catch (error) {
        PhoneController._deferred(error);
      }
    }
    await _retell();
  }

  /// Nothing can be touched from now on; and if it takes long enough to be
  /// noticed, something says so.
  void _startSwitch(String name, {String? leavingName}) {
    final told = installation.read(phoneSwitchProvider.notifier);
    told.set(PhoneSwitch(name: name, leavingName: leavingName));
    _switchNotice?.cancel();
    _switchNotice = Timer(
      _switchPatience,
      () => told.set(
        PhoneSwitch(name: name, leavingName: leavingName, shown: true),
      ),
    );
  }

  void _endSwitch() {
    _switchNotice?.cancel();
    _switchNotice = null;
    if (!_disposed) installation.read(phoneSwitchProvider.notifier).set(null);
  }

  /// Until the previous change has nothing open.
  Future<void> _finishLeaving() {
    families.hurryLeft();
    return _behind;
  }

  /// What [provider] answers in [family], or its error without waiting for
  /// every retry.
  Future<T> _answer<T>(
    ProviderContainer family,
    ProviderListenable<AsyncValue<T>> provider,
  ) {
    final answer = Completer<T>();
    Timer? giveUp;
    final subscription = family.listen(provider, (_, now) {
      if (answer.isCompleted) return;
      if (now case AsyncData(:final value) when !now.isLoading) {
        answer.complete(value);
      } else if (now.hasError) {
        giveUp ??= Timer(_retryPatience, () {
          if (!answer.isCompleted) {
            answer.completeError(now.error!, now.stackTrace);
          }
        });
      }
    }, fireImmediately: true);
    return answer.future.timeout(_loadPatience).whenComplete(() {
      giveUp?.cancel();
      subscription.close();
    });
  }

  /// Opens the container of a group next to the one on screen and waits until
  /// its first frame has everything. Null if it does not open; nothing of it
  /// is left open then.
  Future<_Root?> _load(FamilyIndexEntry entry) async {
    await _finishLeaving();
    final root = _Root(entry);
    final family = families
        .prepare(
          localFamilyId: root.localFamilyId,
          overrides: _overridesOf(root),
        )
        .container;
    try {
      final state = await _answer(family, familyControllerProvider);
      final listId = state.identity?.listId;
      if (listId == null ||
          (listId != entry.listId &&
              !(await _index.operations()).changes.contains(entry.root))) {
        throw const FormatException('the group is not the one of the index');
      }
      await _answer(
        family,
        personViewProvider,
      ).then<void>((_) {}, onError: (_, _) {});
      return root;
    } on Object catch (error) {
      PhoneController._deferred(error);
      if (identical(families.prepared, family)) {
        await families.discardPrepared();
      }
      return null;
    }
  }

  /// The group that was loaded takes the place of the open one, in a single
  /// frame and without passing through the cover.
  ProviderContainer _swapTo(_Root next) {
    final opening = ++_opening;
    for (final subscription in _subscriptions) {
      subscription.close();
    }
    _subscriptions.clear();
    FocusManager.instance.primaryFocus?.unfocus();
    PaintingBinding.instance.imageCache.clear();
    _halfRemoved = const [];
    _handover = null;
    _root = next;
    final before = families.current;
    if (before != null && before.exists(incomingShareProvider)) {
      installation
          .read(externalInboxProvider)
          .giveBack(before.read(incomingShareProvider.notifier).takeWaiting());
    }
    families.swap();
    final family = families.current!;
    _set(
      PhoneState(
        stage: PhoneStage.open,
        family: family,
        gate: family.read(familyGateStatusProvider),
      ),
    );
    final now = installation.read(phoneGroupsProvider);
    if (now != null) {
      _told.set(now.copyWith(openId: next.entry!.localFamilyId));
    }
    // Whoever has opened it has seen how it is called.
    join.named(next.name);
    _follow(opening, family);
    _updateInbox();
    _schedulePublication(family);
    return family;
  }

  /// The group that was left finishes behind: what waited to be sent gets one
  /// short attempt, and its container is closed.
  void _closeBehind({bool drain = true, FamilySeen? seen}) {
    _behind = _unmounted().then(
      (_) => families.closeLeft(
        drain: drain,
        wasPending: seen?.sync == GroupSyncState.pendingChanges.name,
      ),
    );
  }

  /// Remembers how [before] was left, and corrects it when [behind] knows
  /// whether everything was sent.
  void _rememberLeft(_Root before, FamilySeen seen, Future<bool> behind) {
    _afterwards(() => _changeSeen(before, seen));
    unawaited(
      behind
          .then((sent) {
            if (_disposed) return;
            if (seen.sync == null ||
                seen.sync == GroupSyncState.localOnly.name ||
                seen.sync == GroupSyncState.syncStopped.name) {
              return;
            }
            if (!sent) {
              _notice(
                GroupPendingNotice(
                  before.entry?.alias ?? '',
                  id: before.entry?.localFamilyId,
                ),
              );
            }
            final pending = seen.sync == GroupSyncState.pendingChanges.name;
            if (sent && !pending) return;
            _afterwards(
              () => _changeSeen(
                before,
                FamilySeen(
                  sync: sent
                      ? GroupSyncState.upToDate.name
                      : GroupSyncState.pendingChanges.name,
                  recovery: seen.recovery,
                  otherDevices: seen.otherDevices,
                  otherPhones: seen.otherPhones,
                ),
              ),
            );
          })
          .catchError(PhoneController._deferred),
    );
  }

  /// Writes, with the open group as the selected one, how [root] was left.
  Future<void> _changeSeen(_Root root, FamilySeen seen) async {
    try {
      final index = await _locked(
        () => _changeIndex((index) {
          final entry = index.entryOf(root.name);
          final open = _entry?.localFamilyId;
          var next = index;
          if (entry != null &&
              entry.localFamilyId == root.entry?.localFamilyId &&
              entry.seen != seen) {
            next = next.put(entry.withSeen(seen));
          }
          if (open != null &&
              next.selected != open &&
              next.entries.any((entry) => entry.localFamilyId == open)) {
            next = next.select(open);
          }
          return next;
        }),
      );
      if (index != null) {
        _tellGroups(index);
        if (seen.sync == GroupSyncState.upToDate.name) {
          final now = installation.read(phoneGroupsProvider);
          if (now?.notice case GroupPendingNotice(:final id)
              when id == root.entry?.localFamilyId) {
            _told.consumeNotice();
          }
        }
      }
    } on V2FamilyBusy {
      rethrow;
    } on Object catch (error) {
      PhoneController._deferred(error);
    }
  }

  Future<GroupResult> _switchTo(String id) async {
    final family = families.current;
    final read = await _index.read();
    final before = _root;
    if (family == null ||
        state.stage != PhoneStage.open ||
        _removing ||
        read is! FamilyIndexValid) {
      return GroupResult.failed;
    }
    if (before.entry?.localFamilyId == id) return GroupResult.done;
    final entry = read.index.entries
        .where((entry) => entry.localFamilyId == id)
        .firstOrNull;
    if (entry == null || entry.state == FamilyEntryState.erasing) {
      return GroupResult.failed;
    }
    FamilySeen seenAs({required bool broken}) => _flagged(entry, broken);
    // A key store that answered «nothing» would keep answering it.
    final shown = installation.read(phoneGroupsProvider)?.groups;
    if ((entry.seen?.broken ?? false) ||
        (shown?.any((group) => group.id == id && group.broken) ?? false)) {
      await _rereadSecrets();
    }
    final controller = family.read(familyControllerProvider.notifier);
    var patience = _Patience();
    await patience.wait(_pairingSettled(family));
    await patience.wait(controller.settleWrites());
    await patience.wait(_finishLeaving());
    final next = await _load(entry);
    if (next == null) {
      _tellGroups(read.index.put(entry.withSeen(seenAs(broken: true))));
      _notice(GroupBrokenNotice(entry.alias));
      _afterwards(() => _changeSeen(_Root(entry), seenAs(broken: true)));
      return GroupResult.broken;
    }
    // Something received or edited meanwhile.
    patience = _Patience();
    try {
      await patience.wait(controller.settleWrites());
    } on TimeoutException {
      await families.discardPrepared();
      rethrow;
    }
    if (_disposed || state.stage != PhoneStage.open) {
      await families.discardPrepared();
      return GroupResult.failed;
    }
    final seen = _seenNow(before, family);
    final told = installation.read(phoneGroupsProvider);
    _swapTo(next);
    _closeBehind(seen: seen);
    final behind = _behind;
    // The index comes after the new list is on screen.
    _rememberLeft(before, seen, behind);
    // What was told, that may be still on its way to the index.
    if (told?.groups.any((group) => group.id == id && group.broken) ?? false) {
      _tellGroups(read.index.put(entry.withSeen(seenAs(broken: false))));
      _afterwards(() => _changeSeen(next, seenAs(broken: false)));
    }
    return GroupResult.done;
  }

  /// Giving access to another phone, or connecting this one again, is not cut
  /// by leaving the group. An invitation that nobody has been let in with is
  /// withdrawn when it closes (`FamilySessions`).
  Future<void> _pairingSettled(ProviderContainer family) async {
    if (family.exists(pairingV2HostProvider)) {
      await family.read(pairingV2HostProvider.notifier).approvalSettled();
    }
    if (family.exists(pairingV2GuestProvider)) {
      await family.read(pairingV2GuestProvider.notifier).installSettled();
    }
  }

  FamilySeen _flagged(FamilyIndexEntry entry, bool broken) => FamilySeen(
    sync: entry.seen?.sync,
    recovery: entry.seen?.recovery,
    otherDevices: entry.seen?.otherDevices,
    otherPhones: entry.seen?.otherPhones,
    broken: broken,
  );

  /// Whether [id] opens, with everything read anew: asked before removing a
  /// group that did not, and by «Look for the groups again», that with
  /// [search] first makes the index again from what is stored. The open group
  /// stays, and nothing is deleted.
  Future<GroupResult> _check(String id, {required bool search}) async {
    if (state.stage != PhoneStage.open || _removing) return GroupResult.failed;
    return _probe(id, search: search);
  }

  /// The try itself, for [_check] and for the removal of one that did not
  /// open, that asks in its own turn of the queue.
  Future<GroupResult> _probe(String id, {required bool search}) async {
    await _rereadSecrets();
    if (search) await _searchBeside();
    final read = await _index.read();
    if (read is! FamilyIndexValid) return GroupResult.failed;
    if (_entry?.localFamilyId == id) return GroupResult.done;
    final entry = read.index.entries
        .where((entry) => entry.localFamilyId == id)
        .firstOrNull;
    if (entry == null || entry.state == FamilyEntryState.erasing) {
      return GroupResult.failed;
    }
    final opens = await _load(entry) != null;
    if (opens) await families.discardPrepared();
    final seen = _flagged(entry, !opens);
    _tellGroups(read.index.put(entry.withSeen(seen)));
    _afterwards(() => _changeSeen(_Root(entry), seen));
    return opens ? GroupResult.done : GroupResult.broken;
  }

  /// Before removing [id] because it did not open. Throws [GroupOpensAgain] if
  /// it opens, and [StateError] if that cannot be told: in neither case is
  /// anything erased.
  Future<void> _refuseIfItOpens(String id) async {
    final read = await _index.read();
    final entry = read is FamilyIndexValid
        ? read.index.entries
              .where((entry) => entry.localFamilyId == id)
              .firstOrNull
        : null;
    // A removal that was already decided only has to finish.
    if (entry != null &&
        entry.root != _root.name &&
        await _remover.isDecided(entry)) {
      return;
    }
    switch (await _probe(id, search: true)) {
      case GroupResult.broken:
        return;
      case GroupResult.done:
        throw const GroupOpensAgain();
      default:
        throw StateError('it cannot be told whether the group opens');
    }
  }

  /// The index, made again from the roots, under the lock of the open family
  /// so that nothing publishes meanwhile. All or nothing: with a root that is
  /// not whole it stays as it was.
  Future<void> _searchBeside() async {
    final secrets = _secrets;
    final files = _files;
    if (secrets is! ListableSecretStore || files is! ListableFileStore) return;
    try {
      await _locked(
        () => rebuildFamilyIndex(secrets: secrets, files: files, index: _index),
      );
    } on V2FamilyBusy {
      rethrow;
    } on Object catch (error) {
      PhoneController._deferred(error);
      return;
    }
    final read = await _index.read();
    if (read is! FamilyIndexValid) return;
    _root.entry = read.index.entryOf(_root.name) ?? _root.entry;
    _tellGroups(read.index);
  }

  FamilySeen _seenNow(
    _Root root,
    ProviderContainer family, {
    bool retainPending = true,
  }) {
    final seen = _savedSeen(root);
    final sync = family.exists(syncControllerProvider)
        ? family.read(syncControllerProvider)
        : null;
    return seenOf(
      family,
      unsent:
          family
              .read(familyControllerProvider.notifier)
              .hasPendingGiftDeleteWork ||
          (sync != null &&
              family.read(syncControllerProvider.notifier).hasUnsentChanges) ||
          (retainPending &&
              sync?.phase != SyncPhase.synced &&
              !(sync != null &&
                  family.read(syncControllerProvider.notifier).confirmedHere) &&
              seen?.sync == GroupSyncState.pendingChanges.name),
      before: seen,
    );
  }

  FamilySeen? _savedSeen(_Root root) =>
      installation
          .read(phoneGroupsProvider)
          ?.groups
          .where((g) => g.id == root.entry?.localFamilyId)
          .firstOrNull
          ?.seen ??
      root.entry?.seen;

  void _clearSentGroupWork(_Root root, {bool confirmed = false}) {
    final family = families.current;
    if (_disposed || !identical(root, _root) || family == null) return;
    bool settled() =>
        identical(family, families.current) &&
        (confirmed ||
            family.read(syncControllerProvider).phase == SyncPhase.synced) &&
        _seenNow(root, family, retainPending: false).sync ==
            GroupSyncState.upToDate.name;
    if (_savedSeen(root)?.sync != GroupSyncState.pendingChanges.name ||
        !settled()) {
      return;
    }
    _afterwards(() async {
      if (settled()) {
        await _changeSeen(root, _seenNow(root, family, retainPending: false));
      }
    });
  }

  /// After [removed] was decided: another group takes its place and the
  /// deletion goes on behind. False if there is no other that opens.
  Future<bool> _openInsteadOf(FamilyIndexEntry removed) async {
    final read = await _index.read();
    if (read is! FamilyIndexValid) return false;
    final others = [
      for (final entry in read.index.entries)
        if (entry.root != removed.root &&
            entry.state != FamilyEntryState.erasing)
          entry,
    ];
    if (others.isEmpty) return false;
    _startSwitch(others.first.alias);
    try {
      for (final entry in others) {
        final next = await _load(entry);
        if (next == null) continue;
        _swapTo(next);
        _notice(GroupRemovedNotice(removed.alias));
        _tellGroups(
          read.index.put(removed.withState(FamilyEntryState.erasing)),
        );
        _closeBehind(drain: false);
        unawaited(
          _serial(() async {
            await _behind;
            await _endRemoval(removed.root);
          }).catchError(PhoneController._deferred),
        );
        return true;
      }
      return false;
    } finally {
      _endSwitch();
    }
  }

  /// Deletes a group whose removal was decided. If the open one is busy, as
  /// soon as it is not; if it fails, the next start tries again.
  Future<void> _endRemoval(String root) async {
    try {
      await _finishRemoval(root);
    } on V2FamilyBusy {
      _afterwards(() => _finishRemoval(root));
    } on Object catch (error) {
      PhoneController._deferred(error);
    }
  }

  /// As the index has it.
  Future<void> _finishRemoval(String root) => _locked(() async {
    final read = await _index.read();
    final entry = read is FamilyIndexValid ? read.index.entryOf(root) : null;
    if (entry == null || !await _remover.isDecided(entry)) return;
    await _remover.resume(entry);
    await _reselect();
  });

  /// Removes a group that is not open. The one on screen stays.
  Future<void> _removeOther(String id, {required bool onlyHere}) async {
    final read = await _index.read();
    final entry = read is FamilyIndexValid
        ? read.index.entries
              .where((entry) => entry.localFamilyId == id)
              .firstOrNull
        : null;
    if (entry == null) throw StateError('no such group');
    if (entry.root == _root.name) throw StateError('the group is open');
    // It can be the one that has just been left.
    await _finishLeaving();
    if (!await _remover.isDecided(entry)) {
      try {
        if (onlyHere) {
          await _remover.leave(entry, exit: null, onlyHere: true);
        } else {
          await _removeOtherFromServer(entry);
        }
      } finally {
        await _retell();
      }
    }
    _notice(GroupRemovedNotice(entry.alias));
    await _endRemoval(entry.root);
  }

  /// Confirms departure for a group that is not on screen.
  Future<void> _removeOtherFromServer(FamilyIndexEntry entry) async {
    if (await _load(entry) == null) {
      throw const FamilyExitUnconfirmed('the group does not open');
    }
    final family = families.prepared!;
    try {
      final store = family.read(familyStoreProvider);
      if (await store.isTransferred()) {
        await _remover.leave(entry, exit: null);
        return;
      }
      final sync = family.listen(syncControllerProvider, (_, _) {});
      // It learns of its family in a microtask.
      await Future<void>.delayed(Duration.zero);
      try {
        final controller = family.read(syncControllerProvider.notifier);
        await _remover.leave(
          entry,
          activeSyncId: () async => (await store.readSyncV2())?.syncId,
          exit: controller.stopSyncingForRemoval,
        );
      } finally {
        sync.close();
      }
    } finally {
      // Whoever got tired of waiting may have closed it, and opened another.
      if (identical(families.prepared, family)) {
        await families.discardPrepared();
      }
    }
  }

  /// Takes the phone out of every group that is not on screen, for an «Erase
  /// everything» that is already confirmed: one that does not open, or does not
  /// answer, does not stop the others nor the erase. Says what is not known.
  Future<EraseRemoteDeparture> _leaveOthersForErase({
    bool includeCurrent = false,
  }) async {
    final spent = Stopwatch()..start();
    try {
      await _finishLeaving();
      final read = await _index.read();
      if (read is! FamilyIndexValid) return EraseRemoteDeparture.webUnconfirmed;
      final departures = await Future.wait([
        for (final entry in read.index.entries)
          if (includeCurrent || entry.root != _root.name)
            _leaveForErase(entry, spent),
      ]);
      if (departures.contains(EraseRemoteDeparture.webUnconfirmed)) {
        return EraseRemoteDeparture.webUnconfirmed;
      }
      if (departures.contains(EraseRemoteDeparture.unconfirmed)) {
        return EraseRemoteDeparture.unconfirmed;
      }
      return EraseRemoteDeparture.complete;
    } on Object catch (error) {
      PhoneController._deferred(error);
      return EraseRemoteDeparture.webUnconfirmed;
    }
  }

  Future<EraseRemoteDeparture> _leaveForErase(
    FamilyIndexEntry entry,
    Stopwatch spent,
  ) async {
    try {
      if (await _remover.isDecided(entry)) return EraseRemoteDeparture.complete;
      final time = _eraseLeavePatience - spent.elapsed;
      if (time <= Duration.zero || _disposed) {
        return EraseRemoteDeparture.webUnconfirmed;
      }
      final root = _Root(entry);
      return await families.withDeparture(
        localFamilyId: root.localFamilyId,
        overrides: _overridesOf(root),
        within: time + _eraseGrace,
        leave: (family) async {
          final state = await _answer(family, familyControllerProvider);
          final listId = state.identity?.listId;
          if (listId == null ||
              (listId != entry.listId &&
                  !(await _index.operations()).changes.contains(entry.root))) {
            return EraseRemoteDeparture.webUnconfirmed;
          }
          final sync = family.read(syncControllerProvider.notifier);
          final rest = _eraseLeavePatience - spent.elapsed;
          return await sync.stopSyncingForErase(
            within: rest.isNegative ? Duration.zero : rest,
          );
        },
      );
    } on Object catch (error) {
      PhoneController._deferred(error);
      return EraseRemoteDeparture.webUnconfirmed;
    }
  }

  // ------------------------------------------------------------- outside

  /// A copy whose destination was confirmed, once its group is open and
  /// nothing covers it.
  void _deliverHandover() {
    final handover = _handover;
    if (handover == null) return;
    final expired =
        clock.now().difference(handover.at).abs() > kExternalEntryLife;
    if (expired || _entry?.localFamilyId != handover.id) {
      _handover = null;
      return;
    }
    if (!_canReceive()) return;
    _handover = null;
    unawaited(
      families.current!
          .read(incomingShareProvider.notifier)
          .importConfirmed(handover.copy),
    );
  }
}

class _PhoneGroupActions implements GroupActions {
  _PhoneGroupActions(this._phone);

  final PhoneController _phone;

  Future<GroupResult> _try(Future<GroupResult> Function() task) async {
    try {
      return await _phone._serial(task);
    } on Object catch (error) {
      PhoneController._deferred(error);
      return GroupResult.failed;
    }
  }

  @override
  Future<FamilyIndexPublication> prepareToAdd() => _phone.publishIndex();

  @override
  Future<GroupResult> create({
    required String name,
    String? currentName,
    required String deviceName,
    String? selfName,
  }) => _switching(
    normalizeGroupName(name),
    () => _create(name, currentName, deviceName, selfName),
  );

  Future<GroupResult> _create(
    String name,
    String? currentName,
    String deviceName,
    String? selfName,
  ) async {
    final phone = _phone;
    final index = phone._index;
    final left = phone.families.current;
    final before = phone._root;
    final read = await index.read();
    final open = before.entry;
    if (left == null ||
        open == null ||
        phone._removing ||
        phone.state.stage != PhoneStage.open ||
        read is! FamilyIndexValid ||
        read.index.entryOf(before.name) == null) {
      return GroupResult.failed;
    }
    // Unreadable operations could name another addition: it throws.
    final additions = (await index.operations()).additions;
    if (additions.isNotEmpty) await phone._clearAdditions(left, additions);
    if (read.index.entries.length + phone._unfinished.length >= kMaxGroups) {
      return GroupResult.full;
    }
    final alias = normalizeGroupName(name);
    final openAlias = currentName == null
        ? open.alias
        : normalizeGroupName(currentName);
    if (openAlias.isEmpty || alias.isEmpty) return GroupResult.failed;
    if (groupNameProblem(alias, [
          openAlias,
          for (final entry in read.index.entries)
            if (entry.root != open.root) entry.alias,
        ]) !=
        null) {
      return GroupResult.nameTaken;
    }
    final patience = _Patience();
    await patience.wait(
      left.read(familyControllerProvider.notifier).settleWrites(),
    );
    await patience.wait(phone._finishLeaving());
    final id = encodeBase64Url(secureRandomBytes(16));
    final root = 'families.$id.';
    await _Patience().wait(phone._pairingSettled(left));
    // First its reservation: from here a cut leaves nothing but its note.
    await index.beginAddition(root);
    phone._unfinished = {...phone._unfinished, root};
    final next = await _build(id, root, alias, deviceName, selfName);
    if (next == null) return GroupResult.failed;
    FamilyIndex published;
    try {
      published = await phone._locked(() async {
        final now = await index.read();
        if (now is! FamilyIndexValid) throw StateError('no index');
        var old = now.index.entryOf(open.root)!.withAlias(openAlias);
        if (phone._seenNow(before, left) case final seen
            when seen.sync == GroupSyncState.pendingChanges.name) {
          old = old.withSeen(seen);
        }
        final both = now.index.put(old).put(next.entry!).select(id);
        await index.publish(both);
        return both;
      });
    } on Object {
      // The write may have arrived. If so the group exists; if not, nothing.
      final now = await index.read();
      if (now is! FamilyIndexValid || now.index.entryOf(root) == null) {
        await _undo(root);
        return GroupResult.failed;
      }
      published = now.index;
    }
    phone._unfinished = {...phone._unfinished}..remove(root);
    before.entry = open.withAlias(openAlias);
    final seen = phone._seenNow(before, left);
    // The two of them before the change: what depends on there being several
    // (what comes from outside asks) never sees only one.
    phone
      .._tellGroups(published)
      .._swapTo(next)
      .._closeBehind(seen: seen)
      .._notice(GroupAddedNotice(alias));
    final behind = phone._behind;
    unawaited(
      phone
          ._serial(() => index.endChange(root))
          .catchError(PhoneController._deferred),
    );
    phone._rememberLeft(before, seen, behind);
    // Only serves to rebuild the index.
    if (openAlias != open.alias) {
      phone._afterwards(() => _writeAlias(before.entry!, openAlias));
    }
    return GroupResult.done;
  }

  /// The new family, whole on disk and loaded, with its manifest.
  Future<_Root?> _build(
    String id,
    String root,
    String alias,
    String deviceName,
    String? selfName,
  ) async {
    final phone = _phone;
    final holder = _Root(
      FamilyIndexEntry(
        localFamilyId: id,
        root: root,
        listId: '',
        alias: alias,
        node: '',
        syncId: null,
      ),
    );
    try {
      final family = phone.families
          .prepare(localFamilyId: id, overrides: phone._overridesOf(holder))
          .container;
      final controller = family.read(familyControllerProvider.notifier);
      if ((await phone._answer(family, familyControllerProvider)).hasFamily) {
        throw StateError('the new root is not empty');
      }
      await controller.createFamily(deviceName: deviceName);
      if (selfName != null && selfName.trim().isNotEmpty) {
        try {
          await controller.createSelfPerson(selfName);
        } on Object catch (error) {
          // The group exists without a person: it is asked, as before, when
          // it opens.
          PhoneController._deferred(error);
        }
      }
      final identity = family.read(familyControllerProvider).value!.identity!;
      holder.entry = FamilyIndexEntry(
        localFamilyId: id,
        root: root,
        listId: identity.listId,
        alias: alias,
        node: identity.node,
        syncId: null,
      );
      await writeFamilyManifest(
        family.read(familyRootSecretStoreProvider),
        family.read(familyRootFileStoreProvider),
        FamilyManifest.of(
          localFamilyId: id,
          listId: identity.listId,
          alias: alias,
        ),
      );
      await phone
          ._answer(family, personViewProvider)
          .then<void>((_) {}, onError: (_, _) {});
      return holder;
    } on Object catch (error) {
      PhoneController._deferred(error);
      await _undo(root);
      return null;
    }
  }

  /// Nothing of an addition that did not get to be. If it cannot be deleted
  /// now, its note lets the next start do it.
  Future<void> _undo(String root) async {
    await _phone.families.discardPrepared();
    try {
      await _phone._remover.clearAddition(root);
      _phone._unfinished = {..._phone._unfinished}..remove(root);
    } on Object catch (error) {
      PhoneController._deferred(error);
    }
  }

  @override
  Future<GroupResult> switchTo(String id) {
    if (id == _phone._entry?.localFamilyId) {
      return Future.value(GroupResult.done);
    }
    final told = _phone.installation.read(phoneGroupsProvider);
    final name = told?.groups.where((group) => group.id == id).firstOrNull;
    return _switching(name?.name ?? '', () => _phone._switchTo(id));
  }

  @override
  Future<GroupResult> check(String id, {bool search = false}) {
    final told = _phone.installation.read(phoneGroupsProvider);
    final name = told?.groups.where((group) => group.id == id).firstOrNull;
    return _switching(
      name?.name ?? '',
      () => _phone._check(id, search: search),
      leaving: false,
    );
  }

  /// From the very first moment nothing can be touched, also while it waits
  /// for its turn. One change at a time.
  Future<GroupResult> _switching(
    String name,
    Future<GroupResult> Function() task, {
    bool leaving = true,
  }) async {
    if (_phone.installation.read(phoneSwitchProvider) != null) {
      return GroupResult.failed;
    }
    _phone._startSwitch(
      name,
      leavingName: leaving ? _phone._entry?.alias : null,
    );
    try {
      return await _try(task);
    } finally {
      _phone._endSwitch();
    }
  }

  @override
  Future<GroupResult> rename(String id, String name) =>
      _try(() => _rename({id: normalizeGroupName(name)}));

  Future<GroupResult> _rename(
    Map<String, String> aliases, {
    bool requireManifests = false,
  }) async {
    final phone = _phone;
    if (aliases.values.any((alias) => alias.isEmpty)) return GroupResult.failed;
    return phone._locked(() async {
      var result = GroupResult.failed;
      var manifests = <FamilyIndexEntry>[];
      FamilyIndex? updated;
      try {
        updated = await phone._changeIndex((index) {
          final entries = [
            for (final entry in index.entries)
              if (aliases[entry.localFamilyId] case final alias?
                  when alias != entry.alias)
                entry.withAlias(alias)
              else
                entry,
          ];
          final named = entries
              .where((entry) => aliases.containsKey(entry.localFamilyId))
              .toList();
          if (named.length != aliases.length ||
              named.any((entry) => entry.state == FamilyEntryState.erasing)) {
            return index;
          }
          for (final entry in named) {
            if (groupNameProblem(entry.alias, [
                  for (final other in entries)
                    if (other.localFamilyId != entry.localFamilyId) other.alias,
                ]) !=
                null) {
              result = GroupResult.nameTaken;
              return index;
            }
          }
          result = GroupResult.done;
          final changed = [
            for (var i = 0; i < entries.length; i++)
              if (!identical(entries[i], index.entries[i])) entries[i],
          ];
          manifests = requireManifests ? named : changed;
          return changed.isEmpty
              ? index
              : FamilyIndex(selected: index.selected, entries: entries);
        });
      } on Object catch (error) {
        PhoneController._deferred(error);
        // A write can be reported as failed after it reached disk.
        final read = await phone._index.read();
        if (read is FamilyIndexValid &&
            result == GroupResult.done &&
            manifests.every((entry) {
              final saved = read.index.entryOf(entry.root);
              return saved?.localFamilyId == entry.localFamilyId &&
                  saved?.alias == entry.alias;
            })) {
          updated = read.index;
        }
      }
      if (updated == null) return GroupResult.failed;
      final active = phone._entry;
      if (active != null && aliases.containsKey(active.localFamilyId)) {
        final named = updated.entryOf(active.root);
        if (named?.localFamilyId == active.localFamilyId) phone._entry = named;
      }
      phone._tellGroups(updated);
      var manifestFailed = false;
      for (final entry in manifests) {
        try {
          await _saveAlias(entry);
        } on Object catch (error) {
          PhoneController._deferred(error);
          manifestFailed = true;
        }
      }
      return requireManifests && manifestFailed ? GroupResult.failed : result;
    });
  }

  /// The copy of the name in the manifest, that only serves to rebuild. Never
  /// in a group that is no longer there.
  Future<void> _writeAlias(FamilyIndexEntry entry, String alias) =>
      _phone._locked(() async {
        final read = await _phone._index.read();
        final now = read is FamilyIndexValid
            ? read.index.entryOf(entry.root)
            : null;
        if (now == null ||
            now.localFamilyId != entry.localFamilyId ||
            now.alias != alias ||
            now.state == FamilyEntryState.erasing) {
          return;
        }
        await _saveAlias(now);
      });

  Future<void> _saveAlias(FamilyIndexEntry entry) {
    final secrets = _phone._secrets;
    final files = _phone._files;
    final scoped = entry.root != inheritedFamilyRoot;
    return writeFamilyManifest(
      scoped
          ? FamilyScopedSecretStore(
              secrets as ListableSecretStore,
              entry.localFamilyId,
            )
          : secrets,
      scoped
          ? FamilyScopedFileStore(
              files as ListableFileStore,
              entry.localFamilyId,
            )
          : files,
      FamilyManifest.of(
        localFamilyId: entry.localFamilyId,
        listId: entry.listId,
        alias: entry.alias,
      ),
    );
  }

  @override
  Future<void> remove(
    String id, {
    bool onlyHere = false,
    bool onlyIfBroken = false,
  }) async {
    final phone = _phone;
    if (phone._removing) throw StateError('already being removed');
    phone._setRemoving(true);
    try {
      // Which one is open is only known when its turn comes.
      await phone._serial(() async {
        // In this same turn: nothing fits between the try and the erase.
        if (onlyIfBroken) await phone._refuseIfItOpens(id);
        await (id == phone._entry?.localFamilyId
            ? phone._removeOpenFamily(onlyHere)
            : phone._removeOther(id, onlyHere: onlyHere));
      });
    } finally {
      phone._setRemoving(false);
    }
  }

  @override
  Future<EraseRemoteDeparture> leaveOthersForErase() =>
      _phone._serial(_phone._leaveOthersForErase);

  @override
  Future<void> closeOthers() => _phone._serial(_phone._finishLeaving);

  @override
  Future<Set<String>> accepting(String listId) async {
    final read = await _phone._index.read();
    return {
      if (read is FamilyIndexValid)
        for (final entry in read.index.entries)
          if (entry.listId == listId && entry.state != FamilyEntryState.erasing)
            entry.localFamilyId,
    };
  }

  @override
  Future<GroupResult> importInto(String id, Uint8List copy) async {
    final result = await switchTo(id);
    if (result != GroupResult.done) return result;
    _phone
      .._handover = (id: id, copy: copy, at: clock.now())
      .._updateInbox();
    return result;
  }
}
