part of 'phone.dart';

/// Kept in the root of the group that is being joined, before the other phone
/// is told anything, until the group is in the index.
const _joinJournalSecret = 'join.pending';

/// Preference in the root of a group that was joined: the name that was
/// proposed for it, until it is opened. It goes with the group.
const _proposedName = 'groups.proposedName';

/// What reading an invitation can take.
const _offerPatience = Duration(seconds: 30);

/// What a join that was asked for needs to go on in another process: the exact
/// answer, the keys that it was made with and the code that was confirmed. All
/// of it in one secret, so that there is never half of it.
class _JoinJournal {
  _JoinJournal({
    required this.id,
    required this.inviteId,
    required this.offer,
    required this.answer,
    required this.person,
    required this.keys,
    required this.name,
    required this.deviceName,
    this.code,
  });

  /// Throws [FormatException] if it says nothing that can be used.
  static Future<_JoinJournal> parse(String id, String raw) async {
    try {
      final json = jsonDecode(raw) as Map;
      if (json['v'] != 1) throw const FormatException('join journal');
      return _JoinJournal(
        id: id,
        inviteId: json['invite'] as String,
        offer: json['offer'],
        answer: json['answer'],
        person: json['person'] as String?,
        keys: await DeviceKeys.fromJson(
          Map<String, Object?>.from(json['keys'] as Map),
        ),
        name: json['name'] as String,
        deviceName: json['device'] as String,
        code: json['code'] as String?,
      );
    } on TypeError {
      throw const FormatException('join journal');
    } on DeviceKeyException {
      throw const FormatException('join journal');
    }
  }

  /// The `localFamilyId` of the group that will be.
  final String id;
  final String inviteId;
  final Object? offer;
  final Object? answer;
  final String? person;
  final DeviceKeys keys;
  final String name;
  final String deviceName;

  /// Null until the person says that it is the same on both phones.
  String? code;

  String get root => 'families.$id.';

  String encode() => jsonEncode({
    'v': 1,
    'invite': inviteId,
    'offer': offer,
    'answer': answer,
    'person': ?person,
    'keys': keys.toJson(),
    'name': name,
    'device': deviceName,
    'code': ?code,
  });
}

/// Joining another group (ADR 0012, phase E).
///
/// It has a place reserved and a root of its own from the first moment, and
/// needs no container until there is something to install: the group on screen
/// goes on, changes or closes without it noticing. The journal is written
/// before the answer, so whatever the other phone approves can always be
/// collected, also after the app is closed. Until the answer exists there is
/// no journal, and what was reserved is deleted at the next start.
///
/// Its place is only given back when the server says that the invitation is
/// gone, or the person cancels: never by the clock.
class _PhoneJoin implements GroupJoinActions {
  _PhoneJoin(this._phone);

  final PhoneController _phone;

  int _run = 0;
  Timer? _timer;
  Completer<void>? _offerWake;
  int _watchers = 0;

  /// When nobody was left in front of it.
  DateTime _alone = clock.now();

  /// Attempts in a row that failed for something that is not the network.
  int _failures = 0;

  _JoinJournal? _journal;
  PairingV2Guest? _guest;
  InvitePollPacer? _pacer;

  /// The attempt whose request is on its way.
  int? _ticking;

  /// The answer may have been sent already: the server is asked before.
  bool _maybeSent = false;

  /// Everything of the group is on disk. Until somebody looks, [_maybeHere]
  /// says that a previous process could have left it so.
  bool _here = false;
  bool _maybeHere = false;

  /// «Erase everything» is on its way: what is on disk is about to go, and
  /// nothing of it is taken up again.
  bool _stopped = false;

  /// When the server last said that nobody had let this phone in yet.
  DateTime? _pendingAt;

  /// Cancelled, and what they had could not be deleted yet.
  final _dropped = <String>{};

  /// An invitation for a group that was being opened ([returnTo]).
  ({String id, GroupReturn back, DateTime at})? _back;

  /// The invitation that did not fit ([waiting]), and the group on screen
  /// then: with another one, its screen went without anybody closing it.
  ({GroupWaiting invitation, DateTime at, ProviderContainer? family})? _full;

  /// The network of the joins: no family, no storage.
  ProviderContainer? _network;

  GroupJoinState get _state => _phone.installation.read(groupJoinProvider);

  void _set(GroupJoinState next) {
    if (_phone._disposed) return;
    _phone.installation.read(groupJoinProvider.notifier).set(next);
  }

  bool _current(int run) => run == _run && !_phone._disposed;

  static String _codeOf(String step, Object error) =>
      '$step:${error is SyncTransportException ? error.failure.name : error.runtimeType}';

  T _online<T>(ProviderListenable<T> provider) =>
      (_network ??= ProviderContainer(
        overrides: [
          ..._phone.installation.sharedServices,
          ..._phone.familyOverrides,
        ],
      )).read(provider);

  void _hangUp() {
    final network = _network;
    _network = null;
    network?.dispose();
  }

  InvitePollPacer _newPacer(String inviteId) {
    final base = _online(syncTimingProvider).invitePoll;
    return InvitePollPacer(
      base: base,
      window: base * 60,
      shared: _online(invitePacesProvider),
      invite: inviteId,
      lasting: true,
    );
  }

  FamilyScopedSecretStore _secretsOf(String id) =>
      FamilyScopedSecretStore(_phone._secrets as ListableSecretStore, id);

  void _wakeOffer() {
    final wake = _offerWake;
    _offerWake = null;
    wake?.complete();
  }

  Future<PairingV2Offered?> _fetchOffer(
    int run,
    SyncV2Transport transport,
    String inviteId,
    InvitePollPacer pacer,
  ) async {
    while (_current(run)) {
      final wait = pacer.soon();
      if (wait > Duration.zero) {
        final wake = _offerWake = Completer<void>();
        _set(
          GroupJoinState(
            GroupJoinPhase.opening,
            retryAt: clock.now().add(wait),
          ),
        );
        await wake.future.timeout(wait, onTimeout: () {});
        if (identical(_offerWake, wake)) _offerWake = null;
        continue;
      }
      _set(const GroupJoinState(GroupJoinPhase.opening));
      if (!_current(run)) return null;
      try {
        final offered = await PairingV2Guest.fetchOffer(
          transport: transport,
          inviteId: inviteId,
          onRequest: pacer.sent,
        ).timeout(_offerPatience);
        pacer.succeeded();
        return offered;
      } on SyncTransportException catch (error) {
        if (error.failure != SyncFailure.rateLimited) rethrow;
        pacer.limited(error.retryAfter);
      }
    }
    return null;
  }

  // ------------------------------------------------------------- asking

  @override
  Future<void> begin(
    String inviteId, {
    required String name,
    String deviceName = '',
    bool asked = true,
  }) async {
    if (_journal case final journal?) {
      _set(_state.copyWith(otherInvitation: journal.inviteId != inviteId));
      return;
    }
    if (_stopped || _state.phase == GroupJoinPhase.opening) return;
    _back = null;
    final full = _full;
    _full = null;
    final run = ++_run;
    _failures = 0;
    _set(const GroupJoinState(GroupJoinPhase.opening));
    var step = 'config';
    try {
      final transport = _online(syncV2TransportProvider);
      if (transport == null) {
        return _finish(run, GroupJoinPhase.failed, notReady: true);
      }
      step = 'index';
      final publication = await _phone.publishIndex();
      if (!_current(run)) return;
      if (publication != FamilyIndexPublication.published) {
        _set(GroupJoinState(GroupJoinPhase.blocked, blocked: publication));
        return;
      }
      // Version, capacity and signature, before anything is written.
      step = 'offer';
      final pacer = _newPacer(inviteId);
      final offered = await _fetchOffer(run, transport, inviteId, pacer);
      if (offered == null || !_current(run)) return;
      final person = offered.got.guestPerson;
      if (!offered.offer.hostPicksPerson || person == null) {
        throw const PairingV2VersionMismatchException();
      }
      final keys = await DeviceKeys.generate();
      final guest = await PairingV2Guest.open(
        transport: transport,
        inviteId: inviteId,
        keys: keys,
        offered: offered,
        onRequest: pacer.sent,
        deviceIdFor: (_, _) => HlcClock.newNode(),
      );
      final answer = await guest.prepare(personId: person);
      final journal = _JoinJournal(
        id: encodeBase64Url(secureRandomBytes(16)),
        inviteId: inviteId,
        offer: offered.got.offer,
        answer: answer.answer.toJson(),
        person: person,
        keys: keys,
        name: normalizeGroupName(name),
        deviceName: deviceName.trim(),
      );
      step = 'reserve';
      final refused = await _phone._serial(
        () => _reserve(run, journal, offered.offer, asked: asked),
      );
      if (refused != null) {
        if (!_current(run)) return;
        if (refused.phase == GroupJoinPhase.full) {
          _full = (
            invitation: (
              inviteId: inviteId,
              deviceName: deviceName,
              asked: asked,
            ),
            // Asking for the same one again does not make it last longer.
            at: full != null && full.invitation.inviteId == inviteId
                ? full.at
                : clock.now(),
            family: _phone.families.current,
          );
        }
        _set(refused);
        return;
      }
      _guest = guest;
      _pacer = pacer;
      _pendingAt = null;
      _maybeSent = _maybeHere = _here = false;
      _set(const GroupJoinState(GroupJoinPhase.waitingCode));
      await _tick(run);
    } on TimeoutException {
      _finish(run, GroupJoinPhase.failed, notReady: true);
    } on InviteGoneException {
      _finish(run, GroupJoinPhase.gone);
    } on SyncTransportException catch (error) {
      _finish(
        run,
        GroupJoinPhase.failed,
        notReady: error.failure == SyncFailure.network,
        failureCode: _codeOf(step, error),
      );
    } on Object catch (error) {
      PhoneController._deferred(error);
      _finish(
        run,
        GroupJoinPhase.failed,
        versionMismatch: error is PairingV2VersionMismatchException,
        failureCode: _codeOf(step, error),
      );
    }
  }

  /// Takes the place and writes the journal, or says why not.
  Future<GroupJoinState?> _reserve(
    int run,
    _JoinJournal journal,
    PairingOffer offer, {
    required bool asked,
  }) async {
    final phone = _phone;
    final index = phone._index;
    final family = phone.families.current;
    const failed = GroupJoinState(GroupJoinPhase.failed);
    if (!_current(run)) return const GroupJoinState(GroupJoinPhase.cancelled);
    if (family == null ||
        phone._removing ||
        phone.state.stage != PhoneStage.open) {
      return failed;
    }
    final additions = (await index.operations()).additions;
    if (additions.isNotEmpty) await phone._clearAdditions(family, additions);
    // One that could not be read before came back: it goes first.
    if (!_current(run)) return const GroupJoinState(GroupJoinPhase.cancelled);
    final read = await index.read();
    if (read is! FamilyIndexValid) return failed;
    final here = read.index.entries
        .where((entry) => entry.listId == offer.listId)
        .firstOrNull;
    if (here != null) {
      return here.state == FamilyEntryState.erasing
          ? failed
          : GroupJoinState(
              GroupJoinPhase.known,
              groupId: here.localFamilyId,
              name: here.alias,
              copy: await _copyOf(here, offer.syncId),
            );
    }
    if (read.index.entries.length + phone._unfinished.length >= kMaxGroups) {
      return const GroupJoinState(GroupJoinPhase.full);
    }
    // Room was made meanwhile: nothing is answered until somebody asks.
    if (!asked) return const GroupJoinState(GroupJoinPhase.idle);
    try {
      await index.beginAddition(journal.root);
      phone._unfinished = {...phone._unfinished, journal.root};
      await _secretsOf(journal.id).write(_joinJournalSecret, journal.encode());
    } on Object {
      // It is noted, or not, and it has no journal that anybody will follow.
      await _drop(journal);
      rethrow;
    }
    if (!_current(run)) {
      await _drop(journal);
      return const GroupJoinState(GroupJoinPhase.cancelled);
    }
    _journal = journal;
    phone._tellGroups(read.index);
    return null;
  }

  /// Whether [offered], the copy that the signed offer names, is the one that
  /// the group in [entry] synchronizes. The open group says it itself; of
  /// another one the index knows, unless a change of its list was cut.
  Future<InvitedCopy> _copyOf(FamilyIndexEntry entry, String? offered) async {
    if (offered == null) return InvitedCopy.unknown;
    String? own;
    try {
      if (entry.root == _phone._root.name) {
        final family = _phone.families.current;
        own = (await family?.read(familyStoreProvider).readSyncV2())?.syncId;
      } else if (!(await _phone._index.operations()).changes.contains(
        entry.root,
      )) {
        own = entry.syncId;
      }
    } on Object catch (error) {
      PhoneController._deferred(error);
    }
    return own == null
        ? InvitedCopy.unknown
        : own == offered
        ? InvitedCopy.same
        : InvitedCopy.other;
  }

  // -------------------------------------------------------------- waiting

  /// Whether the journal in [root] has to go on: then nobody deletes it. With
  /// the list on screen and in the queue of the groups. Throws if it is there
  /// and cannot be read: what does not answer is not a reason to delete.
  Future<bool> keeps(String root) async {
    // About to be erased: neither followed nor deleted from here.
    if (_stopped || _journal?.root == root) return true;
    if (_dropped.contains(root) ||
        (await _phone._index.operations()).abandoned.contains(root)) {
      return false;
    }
    final id = root.substring('families.'.length, root.length - 1);
    final secrets = _secretsOf(id);
    final raw =
        await secrets.read(_joinJournalSecret) ??
        await rereadSecret(_phone._secrets, '$root$_joinJournalSecret');
    if (raw == null) return false;
    // Only one goes on at a time. The others keep their place.
    if (_stopped || _journal != null) return true;
    final _JoinJournal journal;
    try {
      journal = await _JoinJournal.parse(id, raw);
    } on FormatException {
      return _lost(root);
    }
    if (_stopped) return true;
    final transport = _online(syncV2TransportProvider);
    if (transport == null) return true;
    final pacer = _newPacer(journal.inviteId);
    final PairingV2Guest guest;
    try {
      guest = await PairingV2Guest.resume(
        transport: transport,
        inviteId: journal.inviteId,
        offer: journal.offer,
        answer: journal.answer,
        keys: journal.keys,
        assignedPerson: journal.person,
        sent: journal.code != null,
        code: journal.code,
        onRequest: pacer.sent,
      );
    } on PairingException {
      // Of a version that no longer means the same.
      return _lost(root);
    }
    // The erase may have been asked for while it was being read.
    if (_stopped || _journal != null) return true;
    // It goes before one that was being asked for right now.
    final asking = _state.phase == GroupJoinPhase.opening;
    final run = ++_run;
    _wakeOffer();
    _failures = 0;
    _pendingAt = null;
    _maybeSent = _maybeHere = true;
    _here = false;
    _journal = journal;
    _guest = guest;
    _pacer = pacer;
    _alone = clock.now();
    final pause = pacer.retryRemaining;
    _set(
      GroupJoinState(
        journal.code == null
            ? GroupJoinPhase.waitingCode
            : GroupJoinPhase.waitingApproval,
        code: journal.code,
        otherInvitation: asking,
        retryAt: pause > Duration.zero ? clock.now().add(pause) : null,
      ),
    );
    if (journal.code == null && _watchers == 0) {
      _phone._notice(const GroupJoinHalfwayNotice());
    }
    _schedule(run, wait: pacer.soon());
    return true;
  }

  /// What is kept in [root] cannot be followed. It is said once, because the
  /// other person may have let this phone in.
  Future<bool> _lost(String root) async {
    if (_stopped) return true;
    _dropped.add(root);
    _phone._notice(const GroupJoinLostNotice());
    _rest();
    await _phone._index.abandonAddition(root);
    return false;
  }

  /// Whether the other phone may show this one as connected when a join ends
  /// without entering. It is known if the server said it. If not, with the code
  /// confirmed nobody can tell, unless a moment ago it still had not happened.
  bool _maybeInList(PairingV2Guest guest, _JoinJournal journal) {
    if (guest.seenApproved) return true;
    if (journal.code == null) return false;
    final pending = _pendingAt;
    return pending == null ||
        clock.now().difference(pending).abs() > const Duration(minutes: 2);
  }

  /// Somebody waits in front of it, or not. Without anybody, a code that was
  /// confirmed is asked for at the same pace for a while, and then each minute;
  /// one that was not only needs to know, from time to time, that it is gone.
  Duration _pace(InvitePollPacer pacer) {
    final steady = pacer.steady();
    final Duration slow;
    if (_failures >= 10) {
      slow = pacer.base * 60;
    } else if (_watchers > 0) {
      return steady;
    } else if (_journal?.code == null) {
      slow = pacer.base * 300;
    } else if (clock.now().difference(_alone).abs() < pacer.base * 600) {
      return steady;
    } else {
      slow = pacer.base * 60;
    }
    return slow > steady ? slow : steady;
  }

  void _schedule(int run, {Duration? wait}) {
    if (!_current(run)) return;
    _timer?.cancel();
    // With the code on screen there is nothing to ask until it is answered.
    if (_state.phase == GroupJoinPhase.compare && _watchers > 0) return;
    _timer = Timer(
      wait ?? _pace(_pacer!),
      () => unawaited(_tick(run).catchError(PhoneController._deferred)),
    );
  }

  Future<void> _tick(int run) async {
    final guest = _guest;
    final journal = _journal;
    if (guest == null || journal == null || !_current(run) || _ticking == run) {
      return;
    }
    _ticking = run;
    _timer?.cancel();
    try {
      final pause = _pacer!.retryRemaining;
      if (pause > Duration.zero) {
        _again(run, wait: pause);
        return;
      }
      await _step(run, guest, journal);
    } finally {
      if (_ticking == run) _ticking = null;
    }
  }

  Future<void> _step(
    int run,
    PairingV2Guest guest,
    _JoinJournal journal,
  ) async {
    final phase = _state.phase;
    var step = 'code';
    var checkingAnswer = false;
    try {
      switch (phase) {
        case GroupJoinPhase.waitingCode:
          // An answer that may have arrived is asked for before it is sent
          // again: the server would say that somebody already answered.
          if (!guest.answered) {
            checkingAnswer = _maybeSent;
            final arrived = checkingAnswer && await guest.answerArrived();
            checkingAnswer = false;
            if (!arrived) {
              _maybeSent = true;
              await guest.answer(personId: journal.person);
            }
          }
          final code = await guest.code();
          if (!_current(run)) return;
          _pacer!.succeeded();
          if (code != null) {
            _set(GroupJoinState(GroupJoinPhase.compare, code: code));
          }
          return _again(run);
        case GroupJoinPhase.compare:
          await guest.ensureAlive();
          _pacer!.succeeded();
          return _again(run);
        case GroupJoinPhase.waitingApproval:
          step = 'approval';
          if (!_here && _maybeHere) {
            _here = await _phone._serial(() => _isWhole(journal));
            _maybeHere = false;
          }
          if (!_here) {
            final joined = await guest.finish();
            if (!_current(run)) return;
            _pacer!.succeeded();
            if (joined == null) return _again(run);
            step = 'install';
            _set(GroupJoinState(GroupJoinPhase.installing, code: journal.code));
            await _phone._serial(() => _install(run, journal, joined));
            if (!_current(run)) return;
            _here = true;
          }
          step = 'publish';
          _set(GroupJoinState(GroupJoinPhase.installing, code: journal.code));
          await _publish(run, journal, guest);
        default:
          return;
      }
    } on InviteGoneException {
      await _over(
        run,
        GroupJoinPhase.gone,
        leftover: _maybeInList(guest, journal),
      );
    } on InviteTakenException {
      await _over(run, GroupJoinPhase.gone);
    } on PairingV2VersionMismatchException {
      await _over(
        run,
        GroupJoinPhase.failed,
        versionMismatch: true,
        leftover: _maybeInList(guest, journal),
      );
    } on SyncTransportException catch (error) {
      if (!_current(run)) return;
      // The result and checkpoint reject a revoked guest's credential. A
      // failed answer submission does not establish that the guest got in.
      if (error.failure == SyncFailure.unauthorized &&
          (checkingAnswer || guest.answered) &&
          (step == 'code' || step == 'approval')) {
        await _over(run, GroupJoinPhase.gone);
        return;
      }
      final limited = error.failure == SyncFailure.rateLimited;
      final wait = limited ? _pacer!.limited(error.retryAfter) : null;
      _again(run, wait: wait, error: _codeOf(step, error), offline: !limited);
    } on Object catch (error) {
      PhoneController._deferred(error);
      if (!_current(run)) return;
      // Somebody in the middle, or an answer that is not of this offer: the
      // person has not trusted anything yet. After the approval it is kept:
      // what this phone could not do now it can do later.
      if (error is PairingException &&
          phase != GroupJoinPhase.waitingApproval) {
        await _over(
          run,
          GroupJoinPhase.failed,
          failureCode: _codeOf(step, error),
          leftover: guest.seenApproved,
        );
        return;
      }
      if (error is! V2FamilyBusy) _failures++;
      _again(run, error: _codeOf(step, error));
    }
  }

  /// Asks again later, saying meanwhile whether something is wrong.
  void _again(int run, {Duration? wait, String? error, bool offline = false}) {
    if (!_current(run)) return;
    if (error == null && wait == null) {
      _failures = 0;
      _pendingAt = clock.now();
    }
    final now = _state;
    final pause = _pacer!.retryRemaining;
    _set(
      GroupJoinState(
        now.phase == GroupJoinPhase.installing
            ? GroupJoinPhase.waitingApproval
            : now.phase,
        code: now.code,
        notReady: offline,
        otherInvitation: now.otherInvitation,
        failureCode: error,
        retryAt: pause > Duration.zero ? clock.now().add(pause) : null,
      ),
    );
    final pace = _pace(_pacer!);
    _schedule(run, wait: wait != null && wait > pace ? wait : pace);
  }

  @override
  void confirmCode() {
    final guest = _guest;
    final journal = _journal;
    if (guest == null ||
        journal == null ||
        _state.phase != GroupJoinPhase.compare) {
      return;
    }
    guest.confirmCode();
    final run = _run;
    final code = _state.code;
    _set(GroupJoinState(GroupJoinPhase.waitingApproval, code: code));
    unawaited(
      _phone
          ._serial(() async {
            if (!_current(run) || _journal != journal) return;
            journal.code = code;
            await _secretsOf(journal.id)
                .write(_joinJournalSecret, journal.encode());
          })
          .catchError((Object error) {
            // It is confirmed here. Another process would ask for it again.
            PhoneController._deferred(error);
          }),
    );
    _schedule(run);
  }

  // ----------------------------------------------------------- installing

  static final _whole = Provider<Future<bool> Function()>(
    (ref) =>
        () => joinedGroupIsWhole(ref),
  );

  static final _installer =
      Provider<Future<void> Function(PairingV2Joined, _JoinJournal)>(
        (ref) =>
            (joined, journal) => installJoinedGroup(
              ref,
              joined,
              keys: journal.keys,
              inviteId: journal.inviteId,
              deviceName: journal.deviceName,
            ),
      );

  /// The container of the group that is coming, next to the one on screen.
  Future<T> _inRoot<T>(
    _JoinJournal journal,
    Future<T> Function(ProviderContainer family, _Root root) task,
  ) async {
    final phone = _phone;
    await phone._finishLeaving();
    if (phone.state.stage != PhoneStage.open) {
      throw StateError('there is no group on screen');
    }
    final root = _Root(
      FamilyIndexEntry(
        localFamilyId: journal.id,
        root: journal.root,
        listId: '',
        alias: journal.name,
        node: '',
        syncId: null,
      ),
    );
    final family = phone.families
        .prepare(localFamilyId: journal.id, overrides: phone._overridesOf(root))
        .container;
    try {
      return await task(family, root);
    } finally {
      if (identical(phone.families.prepared, family)) {
        await phone.families.discardPrepared();
      }
    }
  }

  /// A cut between the installation and the index: there is nothing left to
  /// ask the server, that may no longer have it. Without files there was none.
  Future<bool> _isWhole(_JoinJournal journal) async {
    final files = FamilyScopedFileStore(
      _phone._files as ListableFileStore,
      journal.id,
    );
    if ((await files.listNames()).isEmpty) return false;
    return _inRoot(journal, (family, _) => family.read(_whole)());
  }

  Future<void> _install(
    int run,
    _JoinJournal journal,
    PairingV2Joined joined,
  ) async {
    if (!_current(run)) return;
    await _phone._remover.clearAddition(
      journal.root,
      except: const {_joinJournalSecret},
    );
    await _inRoot(
      journal,
      (family, _) => family.read(_installer)(joined, journal),
    );
  }

  /// The group in the index: from here on it exists. Counted, compared and
  /// named again, because the others may have changed meanwhile.
  Future<void> _publish(
    int run,
    _JoinJournal journal,
    PairingV2Guest guest,
  ) async {
    final phone = _phone;
    final outcome = await phone._serial<GroupJoinState?>(() async {
      if (!_current(run)) return null;
      final entry = await _inRoot(journal, (family, root) async {
        final identity = (await phone._answer(
          family,
          familyControllerProvider,
        )).identity!;
        await writeFamilyManifest(
          family.read(familyRootSecretStoreProvider),
          family.read(familyRootFileStoreProvider),
          FamilyManifest.of(
            localFamilyId: journal.id,
            listId: identity.listId,
            alias: journal.name,
          ),
        );
        return FamilyIndexEntry(
          localFamilyId: journal.id,
          root: journal.root,
          listId: identity.listId,
          alias: journal.name,
          node: identity.node,
          syncId: (await family.read(familyStoreProvider).readSyncV2())!.syncId,
        );
      });
      GroupJoinState? refused;
      FamilyIndexEntry? added;
      await _propose(journal.root, journal.name);
      final published = await phone._locked(
        () => phone._changeIndex((index) {
          // The write arrived, and its answer did not.
          added = index.entryOf(journal.root);
          if (added != null) return index;
          final same = index.entries
              .where((other) => other.listId == entry.listId)
              .firstOrNull;
          if (same != null) {
            refused = GroupJoinState(
              GroupJoinPhase.known,
              groupId: same.localFamilyId,
              name: same.alias,
              // The invitation is spent: it cannot connect anything again.
              copy: InvitedCopy.same,
            );
            return index;
          }
          if (index.entries.length >= kMaxGroups) {
            throw StateError('there is no place left');
          }
          added = entry.withAlias(_freeName(entry.alias, index));
          return index.put(added!);
        }),
      );
      if (added case final entry? when entry.alias != journal.name) {
        await _propose(journal.root, entry.alias);
      }
      if (published == null) throw StateError('no index');
      if (refused != null) return refused;
      _journal = null;
      _guest = null;
      phone._unfinished = {...phone._unfinished}..remove(journal.root);
      phone._tellGroups(published);
      return GroupJoinState(
        GroupJoinPhase.done,
        groupId: added!.localFamilyId,
        name: added!.alias,
      );
    });
    if (outcome == null || !_current(run)) return;
    if (outcome.phase == GroupJoinPhase.known) {
      // Somebody added the same list by another way meanwhile.
      await _over(run, GroupJoinPhase.known, leftover: true, known: outcome);
      return;
    }
    _run++;
    _timer?.cancel();
    if (_watchers > 0) {
      _set(outcome);
    } else {
      _set(const GroupJoinState(GroupJoinPhase.idle));
      phone._notice(GroupJoinedNotice(outcome.name, id: outcome.groupId!));
    }
    unawaited(
      phone
          ._serial(() => forget(journal.root))
          .catchError(PhoneController._deferred),
    );
    // The invitation is no longer needed. The group tells it again when it is
    // opened, if this does not arrive.
    unawaited(guest.releaseCheckpoint().whenComplete(_rest));
  }

  /// [name], or with a number behind if another group has it.
  static String _freeName(String name, FamilyIndex index) {
    final others = [for (final entry in index.entries) entry.alias];
    var free = name;
    for (var i = 2; groupNameProblem(free, others) != null; i++) {
      free = '$name $i';
    }
    return free;
  }

  // -------------------------------------------------------------- the end

  /// The journal and the note of a group that is already in the index.
  Future<void> forget(String root) async {
    await _phone._secrets.delete('$root$_joinJournalSecret');
    await _phone._index.endChange(root);
  }

  /// Nothing of it. First it is noted that nobody follows it, and then the
  /// journal goes: with either of the two, what cannot be deleted now is
  /// deleted by the next start.
  Future<void> _drop(_JoinJournal journal, {Future<void>? withdrawal}) async {
    final phone = _phone;
    final root = journal.root;
    _dropped.add(root);
    Future<void> step(Future<void> Function() action) async {
      try {
        await action();
      } on Object catch (error) {
        PhoneController._deferred(error);
      }
    }

    await step(() => phone._index.abandonAddition(root));
    await withdrawal;
    await step(() => _secretsOf(journal.id).delete(_joinJournalSecret));
    await step(() async {
      if ((await phone._index.operations()).additions.contains(root)) {
        await phone._remover.clearAddition(root);
      }
      phone._unfinished = {...phone._unfinished}..remove(root);
    });
    await phone._retell();
  }

  /// Ends one that had a place.
  Future<void> _over(
    int run,
    GroupJoinPhase phase, {
    bool leftover = false,
    bool versionMismatch = false,
    String? failureCode,
    GroupJoinState? known,
  }) async {
    if (!_current(run)) return;
    final journal = _journal;
    final guest = _guest;
    _run++;
    _timer?.cancel();
    _journal = null;
    _guest = null;
    _pacer = null;
    final end = GroupJoinState(
      phase,
      groupId: known?.groupId,
      name: known?.name ?? '',
      copy: known?.copy ?? InvitedCopy.unknown,
      leftoverDevice: leftover,
      versionMismatch: versionMismatch,
      failureCode: failureCode,
    );
    _set(_watchers > 0 ? end : const GroupJoinState(GroupJoinPhase.idle));
    // Nobody was in front, and the other person may think that it worked.
    if (_watchers == 0 && phase != GroupJoinPhase.cancelled) {
      _phone._notice(const GroupJoinLostNotice());
    }
    if (journal != null) {
      // The screen has already ended. Keep the network and journal until the
      // guest's bounded withdrawal gets its chance to reach the host.
      final withdrawal = phase == GroupJoinPhase.cancelled
          ? guest?.withdraw(answerMayHaveArrived: _maybeSent)
          : null;
      await _phone._serial(() => _drop(journal, withdrawal: withdrawal));
    }
    _rest();
  }

  /// Ends one that had not got to have a place.
  void _finish(
    int run,
    GroupJoinPhase phase, {
    bool notReady = false,
    bool versionMismatch = false,
    String? failureCode,
  }) {
    if (!_current(run)) return;
    _set(
      GroupJoinState(
        phase,
        notReady: notReady,
        versionMismatch: versionMismatch,
        failureCode: failureCode,
      ),
    );
    _rest();
  }

  /// Closes the network if nobody needs it.
  void _rest() {
    if (_phone._disposed) return;
    if (_journal == null && _state.phase != GroupJoinPhase.opening) _hangUp();
  }

  @override
  Future<void> cancel() async {
    if (!_state.canCancel) return;
    if (_journal != null) {
      // Confirmed here, the other phone can still let this one in.
      return _over(
        _run,
        GroupJoinPhase.cancelled,
        leftover:
            _state.phase == GroupJoinPhase.waitingApproval ||
            (_guest?.seenApproved ?? false),
      );
    }
    if (_state.phase != GroupJoinPhase.opening) return;
    _run++;
    _wakeOffer();
    _set(const GroupJoinState(GroupJoinPhase.cancelled));
    _rest();
  }

  @override
  Future<GroupResult> open({required String name, String? currentName}) async {
    final phone = _phone;
    final done = _state;
    final id = done.groupId;
    final current = phone._root;
    final currentId = current.entry?.localFamilyId;
    if (done.phase != GroupJoinPhase.done ||
        id == null ||
        (currentName != null && (currentId == null || currentId == id))) {
      return GroupResult.failed;
    }
    final alias = normalizeGroupName(name);
    return phone._groupActions._switching(alias, () async {
      if (!identical(phone._root, current) || !identical(_state, done)) {
        return GroupResult.failed;
      }
      final named = await phone._groupActions._rename({
        id: alias,
        if (currentName != null) currentId!: normalizeGroupName(currentName),
      }, requireManifests: true);
      if (named != GroupResult.done) return named;
      // The form leaves with the old group.
      _set(const GroupJoinState(GroupJoinPhase.idle));
      var opened = false;
      try {
        final result = await phone._switchTo(id);
        opened = result == GroupResult.done;
        if (opened) phone._notice(GroupAddedNotice(alias));
        return result;
      } finally {
        if (!opened && _state.phase == GroupJoinPhase.idle) _set(done);
      }
    });
  }

  // ------------------------------------------------------------- the name

  SharedPreferences get _prefs =>
      _phone.installation.read(sharedPreferencesProvider);

  /// Remembers that [name] is only a proposal. Without it, the name is not
  /// asked again after a cut, and nothing else is lost.
  Future<void> _propose(String root, String name) async {
    try {
      await _prefs.setString('$root$_proposedName', name);
    } on Object catch (error) {
      PhoneController._deferred(error);
    }
  }

  /// The group in [root] has been opened: there is nothing to ask.
  void named(String root) {
    if (root == inheritedFamilyRoot ||
        !_prefs.containsKey('$root$_proposedName')) {
      return;
    }
    unawaited(
      _prefs
          .remove('$root$_proposedName')
          .then<void>((_) {}, onError: PhoneController._deferred),
    );
  }

  /// The groups that are here, not open, and still called what was proposed.
  Iterable<PhoneGroup> get _unnamed {
    final told = _phone.installation.read(phoneGroupsProvider);
    return [
      for (final group in told?.groups ?? const <PhoneGroup>[])
        if (group.id != told!.openId &&
            _prefs.getString('families.${group.id}.$_proposedName') ==
                group.name)
          group,
    ];
  }

  /// The app was closed before a group that had just got in had a name: the
  /// person is told, once per start, with the way to choose it.
  void remindName() {
    if (_state.phase != GroupJoinPhase.idle) return;
    if (_unnamed.firstOrNull case final group?) {
      _phone._notice(GroupJoinedNotice(group.name, id: group.id, again: true));
    }
  }

  @override
  bool nameAgain(String id) {
    if (_stopped ||
        _journal != null ||
        _state.halfway ||
        _state.phase == GroupJoinPhase.opening) {
      return false;
    }
    final group = _unnamed.where((group) => group.id == id).firstOrNull;
    if (group == null) return false;
    _set(GroupJoinState(GroupJoinPhase.done, groupId: id, name: group.name));
    return true;
  }

  // ------------------------------------------------------------- the return

  /// Drops the return on lock, or after the named group syncs successfully.
  void forgetReturn([String? id]) {
    if (id == null || _back?.id == id) _back = null;
  }

  @override
  void returnTo(
    String id,
    String inviteId, {
    String deviceName = '',
    bool reconnect = false,
  }) => _back = (
    id: id,
    back: (inviteId: inviteId, deviceName: deviceName, reconnect: reconnect),
    at: clock.now(),
  );

  @override
  GroupReturn? returning(String id, {bool take = false}) {
    final kept = _back;
    if (kept == null) return null;
    if (clock.now().difference(kept.at).abs() > kExternalEntryLife) {
      _back = null;
      return null;
    }
    if (kept.id != id) return null;
    if (take) _back = null;
    return kept.back;
  }

  // ------------------------------------------------------------- the places

  @override
  GroupWaiting? waiting({bool take = false}) {
    final kept = _full;
    if (kept == null) return null;
    final expired = clock.now().difference(kept.at).abs() > kExternalEntryLife;
    if (take || expired) _full = null;
    return expired ? null : kept.invitation;
  }

  @override
  void nameWaiting(String deviceName) {
    final kept = _full;
    if (kept == null) return;
    _full = (
      invitation: (
        inviteId: kept.invitation.inviteId,
        deviceName: deviceName,
        asked: kept.invitation.asked,
      ),
      at: kept.at,
      family: kept.family,
    );
  }

  @override
  void watch() {
    _watchers++;
    if (_watchers == 1 && _guest != null) _schedule(_run, wait: _pacer!.soon());
  }

  @override
  void unwatch() {
    if (_watchers == 0) return;
    _watchers--;
    if (_watchers > 0) return;
    _alone = clock.now();
    final now = _state;
    if (now.halfway) {
      if (_guest != null && _timer?.isActive != true) _schedule(_run);
      return;
    }
    if (now.phase == GroupJoinPhase.opening) {
      _run++;
      _wakeOffer();
    }
    // Whoever closes it does not want it any more. The change of group that
    // makes room also takes the screen, and that is not to close it.
    if (now.phase == GroupJoinPhase.full &&
        identical(_full?.family, _phone.families.current)) {
      _full = null;
    }
    if (now.phase == GroupJoinPhase.done) {
      _phone._notice(GroupJoinedNotice(now.name, id: now.groupId!));
    }
    _set(const GroupJoinState(GroupJoinPhase.idle));
    _rest();
  }

  @override
  void goOn() {
    if (!_stopped) return;
    release();
    final phone = _phone;
    unawaited(
      phone
          ._serial(() async {
            final family = phone.families.current;
            if (_stopped ||
                family == null ||
                phone.state.stage != PhoneStage.open) {
              return;
            }
            await phone._clearAdditions(
              family,
              (await phone._index.operations()).additions,
            );
          })
          .catchError(PhoneController._deferred),
    );
  }

  /// The erase ended, or there was none: a join can be asked for again.
  void release() => _stopped = false;

  @override
  Future<bool> stopForErase() async {
    final mayBeApproved =
        _guest?.seenApproved == true ||
        _journal?.code != null ||
        _state.phase == GroupJoinPhase.waitingApproval;
    stop();
    if (mayBeApproved) return true;
    try {
      // The join may still be on disk awaiting its first read after startup.
      final operations = await _phone._index.operations();
      for (final root in operations.additions) {
        if (operations.abandoned.contains(root)) continue;
        final name = '$root$_joinJournalSecret';
        final raw =
            await _phone._secrets.read(name) ??
            await rereadSecret(_phone._secrets, name);
        if (raw != null && (jsonDecode(raw) as Map)['code'] != null) {
          return true;
        }
      }
    } on Object {
      // The server outcome cannot be established from an unreadable journal.
      return true;
    }
    return false;
  }

  @override
  void stop() {
    _stopped = true;
    _run++;
    _wakeOffer();
    _timer?.cancel();
    _journal = null;
    _guest = null;
    _pacer = null;
    _back = null;
    _full = null;
    _set(const GroupJoinState(GroupJoinPhase.idle));
    _hangUp();
  }
}
