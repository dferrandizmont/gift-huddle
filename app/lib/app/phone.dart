import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart'
    show ValueListenable, ValueNotifier, debugPrint, kDebugMode;
import 'package:flutter/scheduler.dart' show SchedulerPhase;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override, ProviderListenable;
import 'package:shared_preferences/shared_preferences.dart';

import '../core/prefs/family_preferences.dart';
import '../core/prefs/shared_preferences_provider.dart';
import '../core/sync/device_keys.dart'
    show DeviceKeyException, DeviceKeys, secureRandomBytes;
import '../core/sync/envelope.dart' show encodeBase64Url;
import '../core/sync/hlc.dart' show HlcClock;
import '../core/sync/pairing_v2.dart' show PairingException, PairingOffer;
import '../features/family/application/family_controller.dart';
import '../features/family/application/person_view_provider.dart';
import '../features/family/data/family_index.dart';
import '../features/family/data/family_index_migration.dart';
import '../features/family/data/family_manifest.dart';
import '../features/family/data/family_removal.dart';
import '../features/family/data/family_scoped_storage.dart';
import '../features/family/data/family_store.dart';
import '../features/family/data/generation_storage.dart';
import '../features/family/data/generation_store.dart';
import '../features/family/data/recovery_store.dart';
import '../features/family/data/secure_wipe.dart';
import '../features/family/data/storage.dart';
import '../features/family/data/storage_providers.dart';
import '../features/groups/application/group_join.dart';
import '../features/groups/application/group_live_state.dart';
import '../features/groups/application/phone_groups.dart';
import '../features/groups/presentation/groups_view_data.dart'
    show GroupSyncState, groupNameProblem, kMaxGroups, normalizeGroupName;
import '../features/lock/application/lock_controller.dart';
import '../features/lock/application/lock_gate_state.dart';
import '../features/recovery/presentation/recovery_file_parts.dart'
    show recoveryFileRestoringProvider;
import '../features/settings/application/erase_all.dart'
    show
        EraseAllResult,
        installationErasedProvider,
        installationEraseInterruptedProvider,
        installationEraseProvider,
        otherGroupsHaveKnownWebBeforeEraseProvider;
import '../features/settings/application/installation_erase.dart';
import '../features/sharing/application/incoming_share.dart';
import '../features/sync/application/app_sync_v2_local.dart'
    show v2FamilyLockProvider;
import '../features/sync/application/invite_paces_provider.dart';
import '../features/sync/application/invite_poll_pacer.dart';
import '../features/sync/application/pairing_v2_controller.dart'
    show
        installJoinedGroup,
        joinedGroupIsWhole,
        pairingV2GuestProvider,
        pairingV2HostProvider;
import '../features/sync/application/pairing_v2_flow.dart'
    show
        PairingV2Guest,
        PairingV2Joined,
        PairingV2Offered,
        PairingV2VersionMismatchException;
import '../features/sync/application/sync_controller.dart';
import '../features/sync/application/v2_family_lock.dart' show V2FamilyBusy;
import '../features/sync/application/recovery_file_flow.dart';
import '../features/sync/data/sync_config.dart'
    show syncTimingProvider, syncV2TransportProvider;
import '../features/sync/data/sync_routes.dart';
import '../features/sync/data/sync_transport.dart'
    show
        InviteGoneException,
        InviteTakenException,
        SyncFailure,
        SyncTransportException;
import '../features/sync/data/sync_transport_v2.dart' show SyncV2Transport;
import '../features/sync/domain/sync_status.dart' show SyncPhase;
import '../features/sync/invites/incoming_invite.dart';
import 'external_inbox.dart';
import 'family_sessions.dart';
import 'fresh_install.dart';
import 'installation_container.dart';
import 'phone_state.dart';
import 'root_navigator.dart';

part 'phone_groups.dart';
part 'phone_join.dart';

/// A root and what the index says of its family. Each container keeps its own:
/// what one of them asks is never answered with another family.
class _Root {
  _Root([this.entry]) : name = entry?.root ?? inheritedFamilyRoot;

  final String name;
  FamilyIndexEntry? entry;

  String? get localFamilyId =>
      name == inheritedFamilyRoot ? null : entry!.localFamilyId;
}

/// The start of the phone and the owner of what is open (ADR 0012, phase C).
///
/// Order: recognise the installation, finish a confirmed erase, read the lock
/// and the index at the same time, open the family that the index says and
/// check that they agree. The family loads covered, as it always did: the PIN
/// is a door, not a key, and loading behind it is what makes the unlock
/// immediate. Nothing is shown and nothing from outside is delivered until the
/// gate opens. Whatever does not agree ends in the repair, never in a deletion.
class PhoneController with WidgetsBindingObserver {
  PhoneController(
    this.installation, {
    this.familyOverrides = const [],
    this._afterFrame = _nextFrame,
  }) : families = FamilySessions(installation) {
    installation.read(phoneStateProvider.notifier).retry = () =>
        unawaited(retry());
  }

  final InstallationContainer installation;
  final FamilySessions families;

  /// Substitutions of the tests, for every family that is opened.
  final List<Override> familyOverrides;

  /// Completes once what has just been set is painted.
  final Future<void> Function() _afterFrame;

  static Future<void> _nextFrame() {
    final done = Completer<void>();
    WidgetsBinding.instance
      ..addPostFrameCallback((_) => done.complete())
      ..ensureVisualUpdate();
    return done.future;
  }

  final _subscriptions = <ProviderSubscription<Object?>>[];
  ProviderSubscription<LockGateContent>? _gate;
  bool _disposed = false;

  /// The root that is open, and what the index said about its family.
  _Root _root = _Root();
  FamilyIndexEntry? get _entry => _root.entry;
  set _entry(FamilyIndexEntry? entry) => _root.entry = entry;

  /// The group that somebody asked to open instead of the selected one.
  String? _preferred;

  /// What is done with the groups, one thing at a time.
  late final _groupActions = _PhoneGroupActions(this);
  GroupActions get groups => _groupActions;
  late final join = _PhoneJoin(this);
  Timer? _switchNotice;

  /// Until the container that was left is closed.
  Future<bool> _behind = Future.value(true);

  /// Additions that were cut, as far as is known.
  Set<String> _unfinished = const {};
  ({String id, Uint8List copy, DateTime at})? _handover;
  bool _hasIndex = false;

  /// An index that is there and does not answer: nobody can say which family
  /// is the installed one.
  bool _indexUnknown = false;

  /// The other families whose removal was cut, to finish after the list.
  List<FamilyIndexEntry> _halfRemoved = const [];

  /// In the background, and until the lock has decided on the way back.
  bool _away = false;

  /// While it is being removed, the index belongs to the removal.
  bool _removing = false;

  /// Bumped with every opening: late answers of the previous one are ignored.
  int _opening = 0;
  Future<void> _publishing = Future<void>.value();

  /// What is still to be written about the groups that were left (`_afterwards`).
  Future<void> _remembering = Future<void>.value();
  FamilyIndexPublication? _publication;

  FamilyIndexStore get _index => installation.read(familyIndexStoreProvider);
  ExternalInbox get _inbox => installation.read(externalInboxProvider);
  SecretStore get _secrets => installation.read(secretStoreProvider);
  FileStore get _files => installation.read(fileStoreProvider);

  PhoneState get state => installation.read(phoneStateProvider);
  void _set(PhoneState next) {
    if (_disposed) return;
    installation.read(phoneStateProvider.notifier).set(next);
  }

  /// From the start of the process until there is something to show. It never
  /// throws: whatever fails has its own state.
  Future<void> start() async {
    final prefs = installation.read(sharedPreferencesProvider);
    // El host de reserva que funcionó se recuerda 30 minutos entre arranques.
    SyncRoutes.useStore(PrefsSyncRouteStore(prefs));
    WidgetsBinding.instance.addObserver(this);
    _away = !_isForeground(WidgetsBinding.instance.lifecycleState);
    // Links and files wait in memory from the very first moment.
    _inbox
      ..mayDeliver = _canReceive
      ..start();
    _gate ??= installation.listen(lockGateContentProvider, _onGateContent);
    await _recognizeAndOpen();
  }

  Future<void> _recognizeAndOpen() async {
    // iPhone, primer arranque tras instalar: el llavero sobrevive a
    // desinstalar la app y se vacía aquí, antes de que nada lea una clave.
    // A pending erase is looked for at the same time: it is another file.
    final erasing = _erasePending();
    final recognition = await recognizeInstallation(
      prefs: installation.read(sharedPreferencesProvider),
      files: _files,
      wipeSecureStorage: () async {
        await installation.read(secureStorageWipeProvider)();
        await requireEmptySecretStore(_secrets);
      },
    );
    final pendingErase = await erasing;
    if (_disposed) return;
    if (recognition == InstallationRecognition.pending) {
      _set(const PhoneState(stage: PhoneStage.installationPending));
      return;
    }
    await _open(erasing: pendingErase);
    await _sayErased();
  }

  /// What a completed erase leaves to be said over the first use. It stays
  /// pending until dismissed.
  ValueListenable<EraseNotice?> get eraseNotice => _eraseNotice;
  final ValueNotifier<EraseNotice?> _eraseNotice = ValueNotifier(null);

  /// Copies that the platform could not receive. They can be opened again
  /// from their original location. This count has no file or group data.
  ValueListenable<int> get incomingFileRejections => _inbox.fileRejections;

  int takeIncomingFileRejections() {
    final count = _inbox.fileRejections.value;
    _inbox.fileRejections.value = 0;
    return count;
  }

  Future<void> acknowledgeEraseNotice(EraseNotice notice) async {
    if (_disposed) return;
    final erase = installation.read(installationEraseProvider);
    await erase.acknowledgeNotice(notice);
    if (!_disposed && _eraseNotice.value == notice) _eraseNotice.value = null;
  }

  Future<void> _sayErased({EraseNotice? fallback}) async {
    if (_disposed || state.stage == PhoneStage.eraseIncomplete) return;
    try {
      final notice = await installation
          .read(installationEraseProvider)
          .readNotice();
      if (!_disposed) _eraseNotice.value = notice ?? fallback;
    } on Object {
      // The just-finished erase can still report its result in this process.
      if (!_disposed) _eraseNotice.value ??= fallback;
    }
  }

  /// «Try again» on the cover and in the repair: everything is read anew. A
  /// lock that could not be read does not touch the family that is open.
  Future<void> retry() async {
    if (installation.read(installationEraseProvider).departing) return;
    if (state.stage == PhoneStage.recognizing) return;
    if (state.stage == PhoneStage.installationPending) {
      _set(const PhoneState());
      await _recognizeAndOpen();
      return;
    }
    if (state.stage != PhoneStage.eraseIncomplete) await _rereadSecrets();
    if (state.stage case PhoneStage.eraseIncomplete || PhoneStage.repair) {
      await _closeFamily(drain: false);
      await _open();
      await _sayErased();
    }
  }

  /// A keychain that answered «nothing» by mistake is asked again, and so is
  /// the lock, that reads from the same place: a PIN that seemed not to be there
  /// must not let anybody in when the list is back. One that has been typed in
  /// is not asked for twice, nor is anything read again if the owner turned the
  /// lock off.
  Future<void> _rereadSecrets() async {
    if (_secrets case final CachedSecretStore secrets) {
      await secrets.forgetReads();
    }
    final lock = installation.read(lockControllerProvider);
    if (lock.hasError || (lock.value?.needsSetup ?? true)) {
      installation.reloadState();
    }
  }

  Future<void> _closeFamily({bool drain = true}) async {
    _opening++;
    for (final subscription in _subscriptions) {
      subscription.close();
    }
    _subscriptions.clear();
    await families.close(drain: drain);
    _behind = Future.value(true);
  }

  /// Whoever cannot tell goes through the resume, that will say why.
  Future<bool> _erasePending() => installation
      .read(installationEraseProvider)
      .isPending
      .then((pending) => pending, onError: (_, _) => true);

  Future<void> _open({bool? erasing}) async {
    final opening = ++_opening;
    // A confirmed erase goes before any secret is read.
    try {
      if ((erasing ?? await _erasePending()) &&
          await installation.read(installationEraseProvider).resume()) {
        installation.reloadState();
      }
    } on ConfirmedEraseIncomplete {
      _set(const PhoneState(stage: PhoneStage.eraseIncomplete));
      return;
    } on Object {
      // The disk did not answer about the erase: nothing can be opened.
      _set(const PhoneState(stage: PhoneStage.eraseIncomplete));
      return;
    }
    if (_disposed || opening != _opening) return;
    // No erase is left halfway. What is noted is read anew.
    _unfinished = const {};
    join.release();
    // From here on the lock can be read, at the same time as the index.
    _set(const PhoneState(stage: PhoneStage.opening));
    unawaited(
      installation
          .read(lockControllerProvider.future)
          .then<void>((_) {}, onError: (_, _) {}),
    );
    final PhoneRepair? repair;
    try {
      repair = await _choose(await _index.read());
    } on Object {
      if (opening == _opening) _repair(PhoneRepair.familyIndex);
      return;
    }
    if (_disposed || opening != _opening) return;
    if (repair != null) {
      _repair(repair);
      return;
    }
    _mount(opening);
  }

  /// Which root is opened, in [_entry], or why none can be.
  Future<PhoneRepair?> _choose(FamilyIndexRead read) async {
    _root = _Root();
    _hasIndex = read is FamilyIndexValid;
    _indexUnknown = read is FamilyIndexUnreadable;
    _halfRemoved = const [];
    if (read is! FamilyIndexValid) _tellGroups(null);
    switch (read) {
      case FamilyIndexValid(:final index):
        var entry =
            index.entries
                .where((entry) => entry.localFamilyId == _preferred)
                .firstOrNull ??
            index.selectedEntry;
        if (entry == null) {
          _tellGroups(index);
          return null;
        }
        // Without an answer from the server nothing is deleted: the family is
        // still whole and its removal can be asked again.
        if (await _remover.isDecided(entry)) {
          // With another group on the phone, that one opens and the deletion
          // goes on behind it.
          final other = index.entries
              .where((other) => other.state == FamilyEntryState.ready)
              .firstOrNull;
          if (other != null) {
            _preferred = other.localFamilyId;
            entry = other;
          }
        }
        if (entry.state != FamilyEntryState.ready &&
            await _remover.isDecided(entry)) {
          _root = _Root(entry);
          _tellGroups(index);
          try {
            await _remover.resume(entry);
          } on Object {
            return PhoneRepair.removal;
          }
          return _choose(await _index.read());
        }
        final root = entry.root;
        _root = _Root(entry);
        _halfRemoved = [
          for (final other in index.entries)
            if (other.root != root && other.state != FamilyEntryState.ready)
              other,
        ];
        _tellGroups(index);
        return null;
      case FamilyIndexAbsent():
        // An update, or a phone that never had a family: the inherited root
        // speaks for itself. New roots cannot exist without an index.
        return await _hasNewRoots() ? PhoneRepair.familyIndex : null;
      case FamilyIndexUnreadable():
        // Only somebody who asked for it goes on without it.
        final operations = await _index.operations();
        return operations.changes.contains(inheritedFamilyRoot) &&
                !await _hasNewRoots()
            ? null
            : PhoneRepair.familyIndex;
    }
  }

  Future<List<String>> _names() async => switch (_files) {
    final ListableFileStore files => files.listNames(),
    _ => throw StateError('the storage cannot be listed'),
  };

  Future<bool> _hasNewRoots() async =>
      (await _names()).any((name) => familyRootOfName(name) != null);

  void _repair(PhoneRepair repair) =>
      _set(PhoneState(stage: PhoneStage.repair, repair: repair));

  /// The navigator of the open family, once it is on screen.
  NavigatorState? shownNavigator() =>
      families.current?.read(rootNavigationProvider).key.currentState;

  /// What a family can ask the phone.
  List<Override> _overridesOf(_Root root) => [
    familyRemovalProvider.overrideWithValue(removeOpenFamily),
    familyRemovalPendingProvider.overrideWithValue(
      () => root.entry?.state == FamilyEntryState.deleting,
    ),
    familyRemovalJournalProvider.overrideWithValue(() async {
      final entry = root.entry;
      if (entry == null) return null;
      final saved = (await _index.operations()).removals[entry.root];
      return saved != null && saved.isOf(entry) ? saved : null;
    }),
    familyIndexPublicationProvider.overrideWithValue(publishIndex),
    groupActionsProvider.overrideWithValue(groups),
    groupJoinActionsProvider.overrideWithValue(join),
    onIncomingCopyRejectedProvider.overrideWithValue(
      _inbox.recordFileRejection,
    ),
    otherGroupsHaveKnownWebBeforeEraseProvider.overrideWithValue(
      () => _storedGroupsHaveKnownWeb(exceptRoot: root.name),
    ),
    onSyncRoundConfirmedProvider.overrideWithValue(() {
      if (root.entry case final entry?) join.forgetReturn(entry.localFamilyId);
      _clearSentGroupWork(root, confirmed: true);
    }),
    installationErasedProvider.overrideWithValue(_afterErase),
    installationEraseInterruptedProvider.overrideWithValue(
      () => _abandon(const PhoneState(stage: PhoneStage.eraseIncomplete)),
    ),
    shownNavigatorProvider.overrideWithValue(shownNavigator),
    installedListProvider.overrideWithValue(
      (listId) => root.entry == null
          ? !_hasIndex && !_indexUnknown
          : root.entry!.listId == listId,
    ),
    ...familyOverrides,
  ];

  void _mount(int opening) {
    final family = families.open(
      localFamilyId: _root.localFamilyId,
      overrides: _overridesOf(_root),
    );
    _set(PhoneState(stage: PhoneStage.opening, family: family));
    _follow(opening, family);
  }

  /// Only the open family is listened to, receives and synchronizes.
  void _follow(int opening, ProviderContainer family) {
    _subscriptions
      ..add(
        family.listen<FamilyGateStatus>(familyGateStatusProvider, (_, _) {
          // The container of the family is flushed while its tree is built,
          // and what listens to the phone is above that tree.
          if (WidgetsBinding.instance.schedulerPhase ==
              SchedulerPhase.persistentCallbacks) {
            scheduleMicrotask(() => _onGate(opening, family));
          } else {
            _onGate(opening, family);
          }
        }, fireImmediately: true),
      )
      ..add(
        family.listen<(String?, String?)>(
          familyControllerProvider.select(
            (s) => (s.value?.identity?.listId, s.value?.identity?.node),
          ),
          (_, _) {
            if (state.stage == PhoneStage.open) _schedulePublication(family);
          },
        ),
      );
    // Empieza a escuchar los ficheros .regalos y enlaces que abren la app.
    family.read(incomingShareProvider);
    // Empieza a escuchar los enlaces de invitación a distancia.
    family.read(incomingInviteProvider);
    // Arranca la sincronización (si hay servidor configurado y familia).
    family.read(syncControllerProvider);
    final root = _root;
    _subscriptions.add(
      family.listen<bool>(pendingGiftDeleteWorkProvider, (was, pending) {
        if (was == true && !pending) _clearSentGroupWork(root);
      }),
    );
  }

  void _onGate(int opening, ProviderContainer family) {
    if (_disposed || opening != _opening) return;
    final gate = family.read(familyGateStatusProvider);
    final now = state;
    if (gate.error is ConfirmedEraseIncomplete && !gate.loading) {
      // The same cover, now without the family that asked for the erase.
      unawaited(_abandon(const PhoneState(stage: PhoneStage.eraseIncomplete)));
      return;
    }
    if (gate.error != null && !gate.loading) {
      unawaited(
        _abandon(
          const PhoneState(
            stage: PhoneStage.repair,
            repair: PhoneRepair.family,
          ),
        ),
      );
      return;
    }
    if (now.stage == PhoneStage.open) {
      _set(PhoneState(stage: PhoneStage.open, family: family, gate: gate));
      return;
    }
    if (gate.loading || now.stage != PhoneStage.opening) return;
    // The family has loaded. When it is the one of the index, which is every
    // normal start, there is nothing else to read.
    final identity = family.read(familyControllerProvider).value?.identity;
    if (identity != null &&
        (_entry?.listId == identity.listId || (_entry == null && !_hasIndex))) {
      _settle(family);
      return;
    }
    unawaited(_explain(opening, family, identity?.listId));
  }

  Future<void> _abandon(PhoneState next) async {
    _opening++;
    _set(next);
    await _unmounted();
    await _closeFamily(drain: false);
  }

  /// The tree of the family goes before its container. In the background there
  /// are no frames, and nothing is painted either.
  Future<void> _unmounted() => Future.any([
    _afterFrame(),
    Future<void>.delayed(const Duration(milliseconds: 500)),
  ]);

  void _settle(ProviderContainer family) {
    if (family.read(familyGateStatusProvider).hasFamily) _confirmNoPin();
    _set(
      PhoneState(
        stage: PhoneStage.open,
        family: family,
        gate: family.read(familyGateStatusProvider),
      ),
    );
    _updateInbox();
    _schedulePublication(family);
    if (_halfRemoved.isNotEmpty) _scheduleRemovals(family);
    join.remindName();
    if (_preferred != null) {
      _preferred = null;
      unawaited(_serial(_select).catchError(_deferred));
    }
  }

  /// A family whose phone has neither a PIN nor the decision of not having one
  /// is rare: its owner closed the app at that step. It can also be a key
  /// store that answered «nothing» and lists again by now, so the lock is read
  /// once more before anybody is let in to create a PIN.
  void _confirmNoPin() {
    final lock = installation.read(lockControllerProvider);
    if (!lock.isLoading) {
      if (lock.value?.needsSetup ?? false) installation.reloadState();
      return;
    }
    final opening = _opening;
    unawaited(
      installation.read(lockControllerProvider.future).then<void>((lock) {
        if (_disposed || opening != _opening || !lock.needsSetup) return;
        installation.reloadState();
      }, onError: (_, _) {}),
    );
  }

  /// The family and the index do not say the same. It is fine if a change of
  /// list was on its way, or if the phone is proven to be empty.
  Future<void> _explain(
    int opening,
    ProviderContainer family,
    String? listId,
  ) async {
    PhoneRepair? repair;
    try {
      final changing = (await _index.operations()).changes.contains(_root.name);
      if (listId != null) {
        repair = changing ? null : PhoneRepair.familyIndex;
      } else {
        repair = await _emptyPhone(
          family,
          expected: _entry != null && !changing,
        );
      }
    } on Object {
      repair = PhoneRepair.familyIndex;
    }
    if (_disposed || opening != _opening || state.stage != PhoneStage.opening) {
      return;
    }
    if (repair == null) {
      _settle(family);
    } else {
      await _abandon(PhoneState(stage: PhoneStage.repair, repair: repair));
    }
  }

  /// Null if there is really nothing: the first use can start.
  Future<PhoneRepair?> _emptyPhone(
    ProviderContainer family, {
    required bool expected,
  }) async {
    final recovery = family.read(recoveryStoreProvider);
    final (:restore, :unreadable) = await recovery.inspect();
    if (restore != null && restore.phase != RecoveryPhase.active) {
      // An addition on its way: the app already offers to go on with it.
      return null;
    }
    if (unreadable) return PhoneRepair.recovery;
    if (expected) return PhoneRepair.familyIndex;
    return await hasInheritedFamilyData(
          _secrets,
          _files,
          (await _names()).toSet(),
          emptyByIndex: _hasIndex && _entry == null,
        )
        ? PhoneRepair.family
        : null;
  }

  // --------------------------------------------------------------- index

  /// Whatever changes the index or the groups, one thing after another.
  Future<T> _serial<T>(Future<T> Function() task) {
    final result = _publishing.then((_) => task());
    _publishing = result.then<void>((_) {}, onError: (_, _) {});
    return result;
  }

  /// What was not written now is written the next time.
  static void _deferred(Object error) {
    if (kDebugMode) debugPrint('Groups deferred: ${error.runtimeType}');
  }

  /// After the first frame, and one at a time.
  void _schedulePublication(ProviderContainer family) {
    final opening = _opening;
    _publishing = Future.wait([_publishing, _afterFrame()]).then((_) async {
      if (_disposed || _removing || opening != _opening) return;
      try {
        _publication = await _publish(family);
      } on V2FamilyBusy {
        _publication = FamilyIndexPublication.unavailable;
        _publishWhenFree(family, opening);
      } on Object {
        // It does not stop the family. The change stays noted, and it is
        // tried again with the next one or at the next start.
        _publication = FamilyIndexPublication.unavailable;
      }
    });
  }

  /// Somebody had the family in their hands: it waits for them outside the
  /// queue, where nobody waits for it.
  void _publishWhenFree(ProviderContainer family, int opening) {
    unawaited(
      family.read(v2FamilyLockProvider).run(() async {}).then((_) {
        if (_disposed || _removing || opening != _opening) return;
        _schedulePublication(family);
      }),
    );
  }

  /// Tries to bring the index up to date now and says how it ended. Another
  /// family can only be added with `published`; the other answers say what is
  /// missing (`FamilyIndexPublication`).
  Future<FamilyIndexPublication> publishIndex() async {
    final family = families.current;
    if (family == null || state.stage != PhoneStage.open) {
      return FamilyIndexPublication.unavailable;
    }
    _publication = null;
    _schedulePublication(family);
    await _publishing;
    return _publication ?? FamilyIndexPublication.unavailable;
  }

  /// Finishes the removals of other families that were cut. With the list
  /// already on screen, in the queue of the publications and, like them, never
  /// at the same time as «Erase everything».
  void _scheduleRemovals(ProviderContainer family) {
    final opening = _opening;
    _publishing = _publishing.then((_) async {
      for (final entry in _halfRemoved) {
        if (_disposed || _removing || opening != _opening) return;
        await _endRemoval(entry.root);
      }
    });
  }

  /// Waits for the publications already asked for.
  @visibleForTesting
  Future<void> get published => Future.wait([_publishing, _remembering]);

  Future<FamilyIndexPublication> _publish(ProviderContainer family) async {
    final root = _root.name;
    final store = family.read(familyStoreProvider);
    if (!await store.hasFamily()) {
      // A root with a prefix keeps its place, and the change that emptied it
      // stays noted: only its removal takes it out of the index.
      if (root == inheritedFamilyRoot) await _publishEmpty(family, store);
      return FamilyIndexPublication.noFamily;
    }
    final identity = family.read(familyControllerProvider).value?.identity;
    if (identity == null) return FamilyIndexPublication.unavailable;
    if (_entry case final entry?
        when entry.listId == identity.listId && entry.node == identity.node) {
      final syncId = (await store.readSyncV2())?.syncId;
      // One small file, almost always absent. A change that was noted and did
      // not happen, or whose end was cut, must not excuse the next surprise.
      if (syncId == null || syncId == entry.syncId) {
        final operations = await _index.operations();
        if (operations.additions.isNotEmpty) {
          await _clearAdditions(family, operations.additions);
        }
        if (!operations.changes.contains(root)) {
          return FamilyIndexPublication.published;
        }
      }
    }
    final publication = await publishFamilyRoot(
      secrets: _secrets,
      files: _files,
      index: _index,
      familyLock: family.read(v2FamilyLockProvider),
      familyRoot: family.read(familyRootSecretStoreProvider),
      openListId: identity.listId,
      localFamilyId: _root.localFamilyId,
      patience: _leavePatience,
    );
    if (publication == FamilyIndexPublication.published) {
      if (await _index.read() case FamilyIndexValid(:final index)) {
        _entry = index.entryOf(root);
        _hasIndex = true;
        _indexUnknown = false;
        _tellGroups(index);
      }
      // A join that was cut goes on also when the first thing of the start was
      // to write the index.
      final additions = (await _index.operations()).additions;
      if (additions.isNotEmpty) await _clearAdditions(family, additions);
    }
    return publication;
  }

  /// The family left through one of the ways the app already had. Only with
  /// that change noted and the root really empty.
  Future<void> _publishEmpty(ProviderContainer family, FamilyStore store) {
    final root = family.read(familyRootSecretStoreProvider);
    // The same queues as creating a family: neither sees the other half done.
    return family
        .read(v2FamilyLockProvider)
        .runSoon(
          within: _leavePatience,
          () =>
              GenerationStorageQueue.on(root, generationDirectoryQueueName).run(
                () => GenerationStorageQueue.on(root, familyListQueueName).run(
                  () async {
                    final read = await _index.read();
                    if (read is! FamilyIndexValid) {
                      // «Erase everything» took it, or there never was one.
                      if (read is FamilyIndexAbsent) {
                        _entry = null;
                        _hasIndex = false;
                      }
                      return;
                    }
                    if (read.index.entryOf(inheritedFamilyRoot) == null) {
                      _entry = null;
                      return;
                    }
                    if (!(await _index.operations()).changes.contains(
                          inheritedFamilyRoot,
                        ) ||
                        await _secrets.read('family.identity') != null ||
                        await rereadSecret(_secrets, 'family.identity') !=
                            null ||
                        await hasInheritedFamilyData(
                          _secrets,
                          _files,
                          (await _names()).toSet(),
                        )) {
                      return;
                    }
                    await _index.publish(
                      read.index.without(inheritedFamilyRoot),
                    );
                    await _index.endChange(inheritedFamilyRoot);
                    _entry = null;
                    _tellGroups(read.index.without(inheritedFamilyRoot));
                  },
                ),
              ),
        );
  }

  // -------------------------------------------------------------- repair

  /// Rebuilds the index from what is stored. Throws if it cannot be done
  /// without guessing: everything stays as it was.
  Future<void> rebuildIndex() async {
    await _closeFamily(drain: false);
    await _publishing;
    await _rereadSecrets();
    final secrets = _secrets;
    final files = _files;
    if (secrets is! ListableSecretStore || files is! ListableFileStore) {
      throw StateError('the storage cannot be listed');
    }
    await rebuildFamilyIndex(secrets: secrets, files: files, index: _index);
    await _open();
  }

  /// Sets aside the journal of a half recovery that nobody can read, so that
  /// the phone can start again. Its bytes and its key are kept.
  Future<void> startRecoveryAgain() async {
    await _closeFamily(drain: false);
    await _rereadSecrets();
    final root = LegacyFamilyStorage(_secrets, _files);
    await RecoveryStore(
      secrets: root.secrets,
      files: root.files,
    ).replaceUnreadable();
    await _open();
  }

  /// Whether a PIN that seemed not to be there when the phone started is back:
  /// then it covers the app, and nothing goes on without it. The gate is only
  /// moved in that case, because it takes the repair off the screen.
  Future<bool> lockIsBack() async {
    final lock = installation.read(lockControllerProvider);
    if (!lock.isLoading && !(lock.value?.needsSetup ?? true)) return false;
    try {
      final notifier = installation.read(lockControllerProvider.notifier);
      if (!await notifier.hasPin()) return false;
    } on Object {
      // Nobody can tell now: the lock says it.
    }
    installation.reloadState();
    return true;
  }

  /// «Erase everything» without a family to ask: the sweep of the phone. The
  /// groups that do open leave the server first, if it answers. Says what the
  /// server did not confirm, or null if the sweep is still unfinished.
  Future<EraseAllResult?> eraseAll() async {
    final erase = installation.read(installationEraseProvider);
    final several = installation.read(phoneGroupsProvider)?.hasSeveral ?? false;
    final web = await _storedGroupsHaveKnownWeb();
    final result = await erase.leaveBeforeSweep(
      () async {
        final joinUnconfirmed = await join.stopForErase();
        await _closeFamily(drain: false);
        await _publishing;
        final departure = await _leaveOthersForErase(includeCurrent: true);
        return EraseAllResult.of([departure], joinUnconfirmed: joinUnconfirmed);
      },
      ifCut: (web: web, several: several),
      after: (result) => result.notice(several: several),
    );
    try {
      await erase.confirm();
    } on Object {
      // Leave the marker available for a retry, including if reading it fails.
      if (await _erasePending()) {
        _set(const PhoneState(stage: PhoneStage.eraseIncomplete));
        return null;
      }
    }
    installation.reloadState();
    await _open();
    await _sayErased(fallback: result.notice(several: several));
    return result;
  }

  Future<bool> _storedGroupsHaveKnownWeb({String? exceptRoot}) async {
    const patience = Duration(seconds: 1);
    Future<bool> lookup() async {
      final read = await _index.read();
      if (read is! FamilyIndexValid) return true;
      Future<bool> scan(FamilyIndexEntry entry) async {
        try {
          final root = _Root(entry);
          return await families.withDeparture(
            localFamilyId: root.localFamilyId,
            overrides: _overridesOf(root),
            within: patience,
            leave: (family) => SyncController.hasKnownWebInStoredGroup(
              family.read(familyStoreProvider),
              family.read(generationStoreProvider),
            ),
          );
        } on Object {
          return true;
        }
      }

      final scanned = await Future.wait([
        for (final entry in read.index.entries)
          if (entry.state != FamilyEntryState.erasing &&
              entry.root != exceptRoot)
            scan(entry),
      ]);
      return scanned.contains(true);
    }

    try {
      return await lookup().timeout(patience, onTimeout: () => true);
    } on Object {
      return true;
    }
  }

  // ------------------------------------------------------------- removal

  FamilyRemover get _remover => FamilyRemover(
    secrets: _secrets,
    files: _files,
    index: _index,
    clearPreferences: (root) => FamilyPreferences(
      installation.read(sharedPreferencesProvider),
      prefix: root,
    ).clear(),
  );

  /// Removes the open family from this phone, and only it: the PIN, the
  /// language and the other families stay. The caller has already checked the
  /// owner and warned about what is lost.
  ///
  /// First the phone leaves the family on the server. If that is not
  /// confirmed it throws, with the intent saved, and the family stays: it can
  /// be asked again, or with [onlyHere] after a second warning. From then on
  /// it is local, and an interruption is finished at the next start.
  Future<void> removeOpenFamily({bool onlyHere = false}) async {
    if (_removing) throw StateError('already being removed');
    _setRemoving(true);
    final asked = _root;
    try {
      await _serial(() {
        // A change of group was on its way: this is not the one that was
        // confirmed.
        if (!identical(_root, asked)) throw StateError('another one is open');
        return _removeOpenFamily(onlyHere);
      });
    } finally {
      _setRemoving(false);
    }
  }

  Future<void> _removeOpenFamily(bool onlyHere) async {
    final family = families.current;
    if (family == null) throw StateError('no family is open');
    var entry = _entry;
    if (entry == null) {
      // Never published (a transferred copy, for instance): its removal needs
      // an entry, or a cut would leave half a family without explanation.
      final identity = family.read(familyControllerProvider).value?.identity;
      if (identity == null) throw StateError('no family is open');
      entry = await _remover.adopt(
        listId: identity.listId,
        node: identity.node,
        syncId: (await family.read(familyStoreProvider).readSyncV2())?.syncId,
      );
      _entry = entry;
      _hasIndex = true;
    }
    final transferred = await family.read(familyStoreProvider).isTransferred();
    try {
      await _remover.leave(
        entry,
        onlyHere: onlyHere,
        activeSyncId: onlyHere
            ? null
            : () async =>
                  (await family.read(familyStoreProvider).readSyncV2())?.syncId,
        exit: transferred
            ? null
            : family
                  .read(syncControllerProvider.notifier)
                  .stopSyncingForRemoval,
      );
    } on Object {
      try {
        final saved = (await _index.operations()).removals[entry.root];
        if (saved != null &&
            saved.isOf(entry) &&
            saved.phase == FamilyRemovalPhase.remote) {
          family
              .read(familyControllerProvider.notifier)
              .pauseEditsForRemoval(false);
        }
      } on FamilyOperationsUnreadable {
        // A decision may already be durable. Keep edits paused until we know.
      }
      rethrow;
    } finally {
      await _retell();
    }
    if (await _openInsteadOf(entry)) return;
    _opening++;
    _set(const PhoneState(stage: PhoneStage.opening));
    await _unmounted();
    await _closeFamily(drain: false);
    await _open();
  }

  // -------------------------------------------------------------- outside

  void _onGateContent(LockGateContent? before, LockGateContent now) {
    _updateInbox();
    if (now != LockGateContent.locked || before == LockGateContent.locked) {
      return;
    }
    join.forgetReturn();
    final family = families.current;
    if (family == null) return;
    // What came from outside and was not taken yet does not survive the lock,
    // nor does an open recovery file. A restore under way goes on: its journal
    // is already written.
    if (family.exists(incomingInviteProvider)) {
      family.read(incomingInviteProvider.notifier).consume();
    }
    if (family.exists(recoveryFileProvider) &&
        !family.read(recoveryFileRestoringProvider)) {
      family.read(recoveryFileProvider.notifier).clear();
    }
  }

  static bool _isForeground(AppLifecycleState? state) => switch (state) {
    AppLifecycleState.paused ||
    AppLifecycleState.hidden ||
    AppLifecycleState.detached => false,
    // Null: the platform has not said anything yet, or never does.
    null || AppLifecycleState.inactive || AppLifecycleState.resumed => true,
  };

  /// The system hands over the link that brings the app back before saying
  /// that it is back, and only then does the lock decide. Until that, what
  /// comes in waits.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_isForeground(state)) {
      _away = true;
      _updateInbox();
    } else if (state == AppLifecycleState.resumed && _away) {
      // After every other observer, the lock among them.
      scheduleMicrotask(() {
        if (WidgetsBinding.instance.lifecycleState != state) return;
        _away = false;
        _updateInbox();
      });
    }
  }

  bool _canReceive() =>
      !_disposed &&
      !_away &&
      !_removing &&
      state.stage == PhoneStage.open &&
      installation.read(lockGateContentProvider) == LockGateContent.none;

  /// What comes from outside waits: it would open over the notice of the
  /// removal, in a group that may be about to go.
  void _setRemoving(bool removing) {
    _removing = removing;
    _updateInbox();
  }

  void _updateInbox() {
    if (_disposed) return;
    _inbox.isOpen = _canReceive();
    _deliverHandover();
  }

  /// «Erase everything» asked for from a family. The inherited root starts
  /// again where it is; another root no longer exists.
  Future<void> _afterErase(EraseNotice? notice) async {
    _tellGroups(null);
    if (_root.name == inheritedFamilyRoot) {
      // Nothing that was reading before the sweep ends after this.
      await _publishing;
      _unfinished = const {};
      join.release();
    } else {
      _opening++;
      _set(const PhoneState(stage: PhoneStage.opening));
      await _unmounted();
      await _closeFamily(drain: false);
      await _publishing;
      await _open();
    }
    await _sayErased(fallback: notice);
  }

  /// Opens another group when the one that was open cannot be: from the
  /// repair, that says so.
  Future<void> openOther(String id) async {
    if (state.stage != PhoneStage.repair) return;
    await _closeFamily(drain: false);
    await _rereadSecrets();
    _preferred = id;
    await _open();
  }

  /// Only the tests: the app lives as long as the process.
  Future<void> dispose() async {
    WidgetsBinding.instance.removeObserver(this);
    _switchNotice?.cancel();
    join.stop();
    await _closeFamily();
    _disposed = true;
    _gate?.close();
  }
}
