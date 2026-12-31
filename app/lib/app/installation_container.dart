import 'package:flutter/widgets.dart' show Widget;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override, ProviderListenable;
import 'package:shared_preferences/shared_preferences.dart';

import '../core/motion/haptics.dart';
import '../core/platform/document_exchange.dart';
import '../core/platform/link_source.dart';
import '../core/platform/monotonic.dart';
import '../core/prefs/shared_preferences_provider.dart';
import '../features/family/data/family_index.dart';
import '../features/family/data/family_session_provider.dart';
import '../features/family/data/secure_wipe.dart';
import '../features/family/data/storage_providers.dart';
import '../features/groups/application/group_join.dart';
import '../features/groups/application/phone_groups.dart';
import '../features/lock/application/lock_controller.dart';
import '../features/lock/application/lock_gate_state.dart';
import '../features/lock/data/biometrics.dart';
import '../features/lock/data/pin_vault.dart';
import '../features/review/application/review_providers.dart';
import '../features/review/data/local_review_preferences.dart';
import '../features/settings/application/appearance_provider.dart';
import '../features/settings/application/erase_all.dart'
    show installationEraseProvider;
import '../features/settings/application/installation_erase.dart';
import '../features/settings/application/locale_provider.dart';
import '../features/sync/application/invite_paces.dart';
import '../features/sync/application/invite_paces_provider.dart';
import '../features/sync/data/sync_connectivity.dart';
import '../features/sync/data/sync_request_limits.dart';
import '../features/tour/application/tour_state.dart';
import 'external_inbox.dart';
import 'phone_state.dart';

/// The index of the families of this phone.
final familyIndexStoreProvider = Provider<FamilyIndexStore>(
  (ref) => FamilyIndexStore(
    secrets: ref.watch(secretStoreProvider),
    files: ref.watch(fileStoreProvider),
  ),
);

/// What opens the app from outside, until a family can take it.
final externalInboxProvider = Provider<ExternalInbox>((ref) {
  final inbox = ExternalInbox(
    links: ref.watch(linkSourceProvider),
    exchange: ref.watch(documentExchangeProvider),
  );
  ref.onDispose(inbox.dispose);
  return inbox;
});

/// A provider that does not belong to the installation was read from it.
class NotAnInstallationProviderError extends Error {
  /// Creates the error for [provider].
  NotAnInstallationProviderError(this.provider);

  /// What was read.
  final Object provider;

  @override
  String toString() =>
      'NotAnInstallationProviderError: $provider was read from the '
      'installation container. Everything belongs to a family unless it is '
      'listed in InstallationContainer: read it from the container of the '
      'open family (FamilySessions).';
}

class _Service<T> {
  const _Service(this.provider);

  final Provider<T> provider;

  Override sharedFrom(InstallationContainer installation) =>
      provider.overrideWithValue(installation.read(provider));
}

/// The only container of the installation (ADR 0012): what exists once per
/// phone, whichever family is open.
///
/// It denies by default. Only the providers listed here can be built in it;
/// any other one, also a provider added tomorrow that nobody classified,
/// throws [NotAnInstallationProviderError], both when it is read directly and
/// when a listed provider reaches it. The Riverpod container never leaves this
/// class, so [read] cannot be bypassed.
class InstallationContainer {
  /// Creates the container. [overrides] replaces services in the tests.
  InstallationContainer({List<Override> overrides = const []}) {
    _container = ProviderContainer(
      // Plain services: a failure is a wiring mistake, not something to retry.
      retry: (_, _) => null,
      observers: [_guard],
      overrides: [
        familySessionProvider.overrideWith(
          (ref) => throw NotAnInstallationProviderError(familySessionProvider),
        ),
        lockGateContentProvider.overrideWith(phoneGateContent),
        lockSecretsReadyProvider.overrideWith(
          (ref) => ref.watch(
            phoneStateProvider.select(
              (state) => switch (state.stage) {
                PhoneStage.recognizing ||
                PhoneStage.installationPending ||
                PhoneStage.eraseIncomplete => false,
                _ => true,
              },
            ),
          ),
        ),
        lockGateRetryProvider.overrideWith(
          (ref) =>
              () => ref.read(phoneStateProvider.notifier).retry(),
        ),
        ...overrides,
      ],
    );
  }

  /// Handed as they are to every family: they are safe to share because they
  /// hold no family data. PIN, attempts and biometrics, the review history,
  /// the preferences and the sweep of the whole phone, which must survive the
  /// family that asks for it.
  static final List<_Service<Object?>> _services = [
    _Service<SharedPreferences>(sharedPreferencesProvider),
    _Service<MonotonicNow>(monotonicNowProvider),
    _Service<PinVault>(pinVaultProvider),
    _Service<BiometricAuthenticator>(biometricAuthenticatorProvider),
    _Service<SecureStorageWipe>(secureStorageWipeProvider),
    _Service(tempDirectoryProvider),
    _Service<LocalReviewPreferences>(localReviewPreferencesProvider),
    _Service<ReviewVisibility>(reviewVisibilityProvider),
    _Service<TourSeen>(tourSeenProvider),
    _Service<InstallationErase>(installationEraseProvider),
    _Service<InvitePaces>(invitePacesProvider),
    _Service<SyncRequestLimits>(syncRequestLimitsProvider),
    _Service<Stream<bool>>(syncConnectivityProvider),
  ];

  /// The physical keychain and directory. A family never gets them directly,
  /// only through its session (`FamilySessions`).
  static final Set<Object> _allowed = {
    for (final service in _services) service.provider,
    syncConnectivityEventsProvider,
    secretStoreProvider,
    fileStoreProvider,
    familyIndexStoreProvider,
    // A family only sees what the inbox delivers.
    linkSourceProvider,
    documentExchangeProvider,
    externalInboxProvider,
    phoneStateProvider,
    phoneStateProvider.notifier,
    phoneSwitchProvider,
    phoneSwitchProvider.notifier,
    // Names that only live in this phone, seen through a mirror.
    phoneGroupsProvider,
    phoneGroupsProvider.notifier,
    groupJoinProvider,
    groupJoinProvider.notifier,
    // A family sees them through its mirrors (`installation_mirrors.dart`).
    lockControllerProvider,
    lockControllerProvider.notifier,
    lockControllerProvider.future,
    lockSecretsReadyProvider,
    lockGateContentProvider,
    lockGateRetryProvider,
    biometricKindProvider,
    appearanceProvider,
    appearanceProvider.notifier,
    localeProvider,
    localeProvider.notifier,
    hapticsEnabledProvider,
    hapticsEnabledProvider.notifier,
    hapticsProvider,
  };

  final _guard = _InstallationGuard();
  late final ProviderContainer _container;

  /// Reads an installation provider. Any other one throws.
  T read<T>(ProviderListenable<T> provider) {
    if (!_allowed.contains(provider)) {
      throw NotAnInstallationProviderError(provider);
    }
    return _guard.whileReading(() => _container.read(provider));
  }

  /// Follows an installation provider from the container of a family.
  ProviderSubscription<T> listen<T>(
    ProviderListenable<T> provider,
    void Function(T? previous, T next) listener,
  ) {
    if (!_allowed.contains(provider)) {
      throw NotAnInstallationProviderError(provider);
    }
    return _guard.whileReading(() => _container.listen(provider, listener));
  }

  /// After «Erase everything»: the lock and the preferences are read again.
  void reloadState() => _container
    ..invalidate(lockControllerProvider)
    ..invalidate(appearanceProvider)
    ..invalidate(localeProvider)
    ..invalidate(hapticsEnabledProvider);

  /// Mounts what surrounds the families: the lock and the repair.
  Widget scope({required Widget child}) =>
      UncontrolledProviderScope(container: _container, child: child);

  /// The overrides that hand the shared services to a family container.
  List<Override> get sharedServices => [
    for (final service in _services) service.sharedFrom(this),
  ];

  /// Closes the container. The app never does: it lives as long as the process.
  void dispose() => _container.dispose();
}

final class _InstallationGuard extends ProviderObserver {
  bool _reading = false;

  /// Never cleared: a provider is announced only the first time it is built,
  /// so a second read of the same service would go unnoticed.
  Object? _foreign;

  T whileReading<T>(T Function() read) {
    _reading = true;
    try {
      final value = read();
      final foreign = _foreign;
      if (foreign != null) throw NotAnInstallationProviderError(foreign);
      return value;
    } finally {
      _reading = false;
    }
  }

  @override
  void didAddProvider(ProviderObserverContext context, Object? value) {
    final provider = context.provider;
    if (InstallationContainer._allowed.contains(provider)) return;
    if (_reading) {
      _foreign ??= provider;
    } else {
      // Reached later, from a service that kept its `Ref`: nobody is waiting
      // for [whileReading], so it goes to the zone as an uncaught error.
      throw NotAnInstallationProviderError(provider);
    }
  }
}
