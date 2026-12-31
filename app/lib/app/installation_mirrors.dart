import 'dart:async';

import 'package:flutter/material.dart' show Locale, ThemeMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;

import '../core/motion/haptics.dart';
import '../core/theme/app_color.dart';
import '../features/groups/application/group_join.dart';
import '../features/groups/application/phone_groups.dart';
import '../features/lock/application/lock_controller.dart';
import '../features/lock/application/lock_gate_state.dart';
import '../features/lock/data/pin_vault.dart';
import '../features/settings/application/appearance_provider.dart';
import '../features/settings/application/erase_all.dart'
    show reloadInstallationStateProvider;
import '../features/settings/application/locale_provider.dart';
import 'installation_container.dart';

/// The state of the installation as a family sees it (ADR 0012): the lock, the
/// language, the theme and the vibrations live once per phone and survive the
/// family. The providers of a family container with the same name only repeat
/// what the installation says and pass on what they are asked.
List<Override> installationMirrors(InstallationContainer installation) => [
  lockControllerProvider.overrideWith(() => _LockMirror(installation)),
  appearanceProvider.overrideWith(() => _AppearanceMirror(installation)),
  localeProvider.overrideWith(() => _LocaleMirror(installation)),
  hapticsEnabledProvider.overrideWith(() => _HapticsMirror(installation)),
  phoneGroupsProvider.overrideWith(() => _GroupsMirror(installation)),
  groupJoinProvider.overrideWith(() => _JoinMirror(installation)),
  lockGateContentProvider.overrideWith((ref) {
    final link = installation.listen(
      lockGateContentProvider,
      (_, _) => ref.invalidateSelf(),
    );
    ref.onDispose(link.close);
    return installation.read(lockGateContentProvider);
  }),
  reloadInstallationStateProvider.overrideWith(
    (ref) => () {
      installation.reloadState();
      // Now, and not with the next notification: whoever asks right after an
      // erase must not find the PIN that has just gone.
      ref
        ..invalidate(lockControllerProvider)
        ..invalidate(appearanceProvider)
        ..invalidate(localeProvider)
        ..invalidate(hapticsEnabledProvider);
    },
  ),
];

class _LockMirror extends LockController {
  _LockMirror(this._installation);

  final InstallationContainer _installation;

  LockController get _lock =>
      _installation.read(lockControllerProvider.notifier);

  @override
  FutureOr<AppLockState> build() {
    final link = _installation.listen<AsyncValue<AppLockState>>(
      lockControllerProvider,
      (_, next) => state = next,
    );
    ref.onDispose(link.close);
    final now = _installation.read(lockControllerProvider);
    if (now case AsyncData(isLoading: false, :final value)) return value;
    return _installation.read(lockControllerProvider.future);
  }

  @override
  Future<void> setPin(String pin) => _lock.setPin(pin);
  @override
  Future<PinCheck> changePin(String oldPin, String newPin) =>
      _lock.changePin(oldPin, newPin);
  @override
  Future<void> skipSetup() => _lock.skipSetup();
  @override
  Future<PinCheck> disable(String pin) => _lock.disable(pin);
  @override
  Future<void> reset() => _lock.reset();
  @override
  Future<PinCheck> unlock(String pin) => _lock.unlock(pin);
  @override
  bool takeAutoBiometric() => _lock.takeAutoBiometric();
  @override
  Future<bool> unlockWithBiometrics(String reason) =>
      _lock.unlockWithBiometrics(reason);
  @override
  Future<bool> confirmWithBiometrics(String reason) =>
      _lock.confirmWithBiometrics(reason);
  @override
  Future<bool> setBiometrics(bool enabled, {required String reason}) =>
      _lock.setBiometrics(enabled, reason: reason);
  @override
  Future<bool> biometricsAvailable() => _lock.biometricsAvailable();
  @override
  Future<void> lockNow() => _lock.lockNow();
  @override
  void appPaused() => _lock.appPaused();
  @override
  void appResumed() => _lock.appResumed();
}

class _AppearanceMirror extends AppearanceNotifier {
  _AppearanceMirror(this._installation);

  final InstallationContainer _installation;

  AppearanceNotifier get _appearance =>
      _installation.read(appearanceProvider.notifier);

  @override
  AppearanceSettings build() {
    final link = _installation.listen<AppearanceSettings>(
      appearanceProvider,
      (_, next) => state = next,
    );
    ref.onDispose(link.close);
    return _installation.read(appearanceProvider);
  }

  @override
  void setDesign(AppDesign design) => _appearance.setDesign(design);
  @override
  void setColor(AppColor color) => _appearance.setColor(color);
  @override
  void setCustomColor(int rgb) => _appearance.setCustomColor(rgb);
  @override
  void setThemeMode(ThemeMode mode) => _appearance.setThemeMode(mode);
  @override
  void setOccasionThemes({required bool enabled}) =>
      _appearance.setOccasionThemes(enabled: enabled);
}

class _GroupsMirror extends PhoneGroupsNotifier {
  _GroupsMirror(this._installation);

  final InstallationContainer _installation;

  @override
  PhoneGroups? build() {
    final link = _installation.listen<PhoneGroups?>(
      phoneGroupsProvider,
      (_, next) => state = next,
    );
    ref.onDispose(link.close);
    return _installation.read(phoneGroupsProvider);
  }

  @override
  void set(PhoneGroups? next) =>
      _installation.read(phoneGroupsProvider.notifier).set(next);
  @override
  void consumeNotice() =>
      _installation.read(phoneGroupsProvider.notifier).consumeNotice();
}

class _JoinMirror extends GroupJoinNotifier {
  _JoinMirror(this._installation);

  final InstallationContainer _installation;

  @override
  GroupJoinState build() {
    final link = _installation.listen<GroupJoinState>(
      groupJoinProvider,
      (_, next) => state = next,
    );
    ref.onDispose(link.close);
    return _installation.read(groupJoinProvider);
  }

  @override
  void set(GroupJoinState next) =>
      _installation.read(groupJoinProvider.notifier).set(next);
}

class _LocaleMirror extends LocaleNotifier {
  _LocaleMirror(this._installation);

  final InstallationContainer _installation;

  @override
  Locale? build() {
    final link = _installation.listen<Locale?>(
      localeProvider,
      (_, next) => state = next,
    );
    ref.onDispose(link.close);
    return _installation.read(localeProvider);
  }

  @override
  void setLocale(Locale? locale) =>
      _installation.read(localeProvider.notifier).setLocale(locale);
}

class _HapticsMirror extends HapticsEnabledNotifier {
  _HapticsMirror(this._installation);

  final InstallationContainer _installation;

  @override
  bool build() {
    final link = _installation.listen<bool>(
      hapticsEnabledProvider,
      (_, next) => state = next,
    );
    ref.onDispose(link.close);
    return _installation.read(hapticsEnabledProvider);
  }

  @override
  void set({required bool enabled}) =>
      _installation.read(hapticsEnabledProvider.notifier).set(enabled: enabled);
}
