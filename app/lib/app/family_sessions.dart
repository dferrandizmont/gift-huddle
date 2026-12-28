import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;

import '../core/platform/document_exchange.dart';
import '../core/platform/link_source.dart';
import '../core/prefs/family_preferences.dart';
import '../core/prefs/shared_preferences_provider.dart';
import '../features/family/application/family_controller.dart';
import '../features/family/data/family_index.dart';
import '../features/family/data/family_scoped_storage.dart';
import '../features/family/data/family_session.dart';
import '../features/family/data/family_session_provider.dart';
import '../features/family/data/session_storage.dart';
import '../features/family/data/storage.dart';
import '../features/family/data/storage_providers.dart';
import '../features/sync/application/pairing_v2_controller.dart'
    show pairingV2HostProvider;
import '../features/sync/application/sync_controller.dart';
import '../features/sync/domain/sync_status.dart' show SyncPhase;
import 'external_inbox.dart';
import 'installation_container.dart';
import 'installation_mirrors.dart';

/// How long a close waits for withdrawal or a delete flush.
const _closePatience = Duration(seconds: 2);

/// One opening of one family: its container and what has to be closed with it.
class OpenFamily {
  OpenFamily._(this.root, this.container, this._session, this._inbox);

  /// `families.<id>.`, or empty for the inherited one.
  final String root;
  final ProviderContainer container;
  final FamilySession _session;
  final FamilyInbox _inbox;

  final _hurry = Completer<void>();
  Future<bool>? _closing;
}

/// Owner of the open families (ADR 0012): opens their containers and closes
/// them.
///
/// Each opening gets an independent [ProviderContainer], without a parent: with
/// one, a provider without overrides would resolve in the parent and share its
/// state between families. What belongs to the installation is handed over
/// explicitly.
///
/// One family is the open one, [current], and only it can be mounted, receive
/// what comes from outside or be told to synchronize. While the phone goes from
/// one to another there can be a second container: the one that is being loaded
/// before it is shown, and then the one that has just been left, that finishes
/// behind with its own credentials. `PhoneController` decides which ones.
/// An installation erase can also load groups briefly in parallel to leave.
class FamilySessions {
  /// Creates the owner over [installation].
  FamilySessions(this.installation);

  /// What the families share.
  final InstallationContainer installation;

  OpenFamily? _current;
  OpenFamily? _prepared;
  OpenFamily? _leaving;
  final _departures = <OpenFamily>{};
  Future<void>? _closing;

  /// The container of the open family, or null.
  ProviderContainer? get current => _current?.container;

  /// The container of the family that is loaded next to it, or null.
  ProviderContainer? get prepared => _prepared?.container;

  /// Opens the family and returns its container, to be mounted with an
  /// `UncontrolledProviderScope`. The previous one must be closed.
  ///
  /// [localFamilyId] selects its root, `families.<id>.`; null is the inherited
  /// one, whose names have no prefix. Either way the root sits on the physical
  /// stores of the installation seen through the session, so closing it stops
  /// every handle, also the ones that a root created for itself.
  ///
  /// [overrides] adds substitutions in the tests; the services of the
  /// installation are replaced in [installation] instead.
  ProviderContainer open({
    String? localFamilyId,
    List<Override> overrides = const [],
  }) {
    if (_current != null ||
        _prepared != null ||
        _leaving != null ||
        _closing != null) {
      throw StateError('close the open family first');
    }
    final family = _current = _create(localFamilyId, overrides);
    installation.read(externalInboxProvider).giveTo(family._inbox);
    return family.container;
  }

  /// Loads another family next to the open one, that stays as it is. Nothing
  /// from outside reaches it until [swap].
  OpenFamily prepare({
    String? localFamilyId,
    List<Override> overrides = const [],
  }) {
    if (_prepared != null || _leaving != null || _closing != null) {
      throw StateError('another family is on its way');
    }
    if (_current?.root == _rootOf(localFamilyId)) {
      throw StateError('that family is already open');
    }
    return _prepared = _create(localFamilyId, overrides);
  }

  /// The prepared family becomes the open one. The one that was open has to be
  /// closed with [closeLeft], once its tree is not mounted.
  void swap() {
    final next = _prepared;
    if (next == null) throw StateError('no family is prepared');
    final inbox = installation.read(externalInboxProvider);
    final left = _current;
    if (left != null) inbox.release(left._inbox);
    _leaving = left;
    _prepared = null;
    _current = next;
    inbox.giveTo(next._inbox);
  }

  /// Closes the family that was prepared and will not be opened.
  Future<void> discardPrepared() async {
    final family = _prepared;
    if (family == null) return;
    await _closeOne(family, drain: false);
    if (identical(_prepared, family)) _prepared = null;
  }

  /// Closes the family that [swap] left behind. It answers whether everything
  /// that this phone changed in it is on the server, as far as is known.
  Future<bool> closeLeft({bool drain = true, bool wasPending = false}) async {
    final family = _leaving;
    if (family == null) return true;
    final sent = await _closeOne(family, drain: drain, wasPending: wasPending);
    if (identical(_leaving, family)) _leaving = null;
    return sent;
  }

  /// Somebody waits for the family that was left to be closed: what it still
  /// wants to send goes out the next time it opens.
  void hurryLeft() {
    final family = _leaving;
    if (family != null && !family._hurry.isCompleted) family._hurry.complete();
  }

  static String _rootOf(String? localFamilyId) =>
      localFamilyId == null ? inheritedFamilyRoot : 'families.$localFamilyId.';

  /// Gives a confirmed installation erase a short-lived container for one
  /// other group's credentials. It never becomes a session on screen.
  Future<T> withDeparture<T>({
    required String? localFamilyId,
    required List<Override> overrides,
    required Duration within,
    required Future<T> Function(ProviderContainer) leave,
  }) async {
    final family = _create(localFamilyId, overrides);
    _departures.add(family);
    try {
      return await leave(family.container).timeout(within);
    } finally {
      await _closeOne(family, drain: false);
      _departures.remove(family);
    }
  }

  OpenFamily _create(String? localFamilyId, List<Override> overrides) {
    final session = FamilySession();
    final root = _rootOf(localFamilyId);
    final outside = installation.read(externalInboxProvider).forFamily();
    final secrets = sessionSecretStore(
      session,
      installation.read(secretStoreProvider),
    );
    final files = sessionFileStore(
      session,
      installation.read(fileStoreProvider),
    );
    final container = ProviderContainer(
      retry: familyRetry,
      overrides: [
        ...installation.sharedServices,
        ...installationMirrors(installation),
        linkSourceProvider.overrideWithValue(outside.links),
        documentExchangeProvider.overrideWithValue(outside.exchange),
        beforeFamilyListChangeProvider.overrideWithValue(
          () => installation.read(familyIndexStoreProvider).beginChange(root),
        ),
        familySessionProvider.overrideWithValue(session),
        // The inherited root is built over these two (`storage_providers`).
        secretStoreProvider.overrideWithValue(secrets),
        fileStoreProvider.overrideWithValue(files),
        familyPreferencesProvider.overrideWith(
          (ref) => FamilyPreferences(
            ref.watch(sharedPreferencesProvider),
            prefix: root,
            closed: () => session.isClosed,
          ),
        ),
        if (localFamilyId != null) ...[
          familyRootSecretStoreProvider.overrideWithValue(
            FamilyScopedSecretStore(
              secrets as ListableSecretStore,
              localFamilyId,
            ),
          ),
          familyRootFileStoreProvider.overrideWithValue(
            FamilyScopedFileStore(files as ListableFileStore, localFamilyId),
          ),
        ],
        ...overrides,
      ],
    );
    return OpenFamily._(root, container, session, outside);
  }

  /// Closes everything. Unmount the tree of the open family first.
  ///
  /// The edits already asked for reach the disk and what waits to be sent gets
  /// one short attempt. Then it disposes the container (timers, listeners,
  /// transports) and refuses its late answers, which can no longer read or
  /// write: for the data, the same as the process ending at that point.
  /// Completes when another family can be opened.
  ///
  /// Without [drain] nothing is sent nor awaited: what is there could not be
  /// opened.
  Future<void> close({bool drain = true}) =>
      _closing ??= _close(drain).whenComplete(() {
        _closing = null;
      });

  Future<void> _close(bool drain) async {
    final current = _current;
    _current = null;
    // Its edits are not lost: at most they wait to be sent.
    hurryLeft();
    await Future.wait([
      if (current != null) _closeOne(current, drain: drain),
      discardPrepared(),
      closeLeft(),
      for (final family in _departures.toList())
        _closeOne(family, drain: false),
    ]);
  }

  Future<bool> _closeOne(
    OpenFamily family, {
    required bool drain,
    bool wasPending = false,
  }) => family._closing ??= () async {
    installation.read(externalInboxProvider).release(family._inbox);
    final sent = !drain || await _drain(family, wasPending: wasPending);
    family.container.dispose();
    await family._session.close();
    return sent;
  }();

  Future<bool> _drain(OpenFamily open, {required bool wasPending}) async {
    final container = open.container;
    try {
      if (container.exists(pairingV2HostProvider)) {
        final host = container.read(pairingV2HostProvider.notifier);
        await Future.any([
          host.withdraw().timeout(_closePatience, onTimeout: () {}),
          open._hurry.future,
        ]);
      }
      if (!container.exists(familyControllerProvider)) return true;
      final family = container.read(familyControllerProvider.notifier);
      await family.settleWrites();
      if (family.needsGiftDeleteFlush) {
        final flushed = await Future.any([
          family.flushPendingDeletes(expiredOnly: true).then((_) => true),
          open._hurry.future.then((_) => false),
        ]).timeout(_closePatience, onTimeout: () => false);
        if (!flushed) return false;
      }
      if (!container.exists(syncControllerProvider)) {
        return !wasPending && !family.hasPendingGiftDeleteWork;
      }
      final sync = container.read(syncControllerProvider.notifier);
      await Future.any([sync.flushBeforeClose(), open._hurry.future]);
      // A round that merged something, or an edit made meanwhile.
      await family.settleWrites();
      // Closed in a hurry, no round is left to write it down.
      await sync.rememberUnsent();
      return !family.hasPendingGiftDeleteWork &&
          !sync.hasUnsentChanges &&
          (!wasPending ||
              sync.confirmedHere ||
              container.read(syncControllerProvider).phase == SyncPhase.synced);
    } on Object {
      return false;
    }
  }
}
