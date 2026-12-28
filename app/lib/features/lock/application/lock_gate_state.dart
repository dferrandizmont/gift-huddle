import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../family/application/family_controller.dart';
import '../../family/data/family_store.dart' show FamilyStoreUnavailable;
import '../../recovery/application/recovery_hold.dart';
import '../../settings/application/installation_erase.dart';
import '../../sync/application/replace_join_hold.dart';
import 'lock_controller.dart';

/// Content that LockGate must show over the app, excluding lifecycle privacy.
enum LockGateContent {
  none,
  loading,

  /// The state of the lock could not be read.
  error,

  /// «Erase everything» could not finish.
  eraseIncomplete,

  /// The list is there but cannot be read now. Damage that lasts does not
  /// cover the app: Settings must stay within reach to erase or restore. On
  /// the phone the repair says it (`PhoneRepair.family`).
  familyUnavailable,
  setup,
  locked,
}

/// Shared by the lock UI and external navigation. The PIN belongs to the phone:
/// once it is set it locks whatever happens with the family (missing, damaged
/// or being removed). Only creating it waits for a family, and recovery can
/// defer that screen.
LockGateContent lockGateContent({
  required AsyncValue<AppLockState> lock,
  required bool familyLoading,
  required bool hasFamily,
  required bool recoveryHeld,
  bool eraseIncomplete = false,
  bool familyUnavailable = false,
}) {
  // With half an erase nobody gets in, and its PIN may be gone: the only thing
  // to do is to finish it, and that shows nothing.
  if (eraseIncomplete) return LockGateContent.eraseIncomplete;
  if (lock.isLoading) return LockGateContent.loading;
  if (lock.hasError) return LockGateContent.error;
  final current = lock.requireValue;
  if (current.enabled && current.pinSet && current.locked) {
    return LockGateContent.locked;
  }
  if (familyLoading) return LockGateContent.loading;
  if (familyUnavailable) return LockGateContent.familyUnavailable;
  if (current.needsSetup && hasFamily && !recoveryHeld) {
    return LockGateContent.setup;
  }
  return LockGateContent.none;
}

/// What the open family tells the gate.
typedef FamilyGateStatus = ({
  bool loading,
  bool hasFamily,
  bool recoveryHeld,
  Object? error,
});

final familyGateStatusProvider = Provider<FamilyGateStatus>((ref) {
  final family = ref.watch(familyControllerProvider);
  final hold = ref.watch(recoveryHoldProvider);
  // «Sustituir y unirme» pasa un momento sin familia entre borrar la lista y
  // instalar la nueva: no es un primer uso y el bloqueo sigue valiendo (M1).
  final replacing = ref.watch(replaceJoinHoldProvider);
  void changed() => ref.invalidateSelf();
  hold.addListener(changed);
  replacing.addListener(changed);
  ref.onDispose(() {
    hold.removeListener(changed);
    replacing.removeListener(changed);
  });
  return (
    loading: family.isLoading || family.retrying,
    hasFamily: family.value?.hasFamily == true || replacing.value,
    recoveryHeld: hold.value,
    error: family.hasError ? family.error : null,
  );
});

/// What covers the app. On the phone, the gate of the installation decides
/// (`InstallationContainer`) and the families see the same answer.
final lockGateContentProvider = Provider<LockGateContent>((ref) {
  final family = ref.watch(familyGateStatusProvider);
  return lockGateContent(
    lock: ref.watch(lockControllerProvider),
    familyLoading: family.loading,
    hasFamily: family.hasFamily,
    recoveryHeld: family.recoveryHeld,
    eraseIncomplete: family.error is ConfirmedEraseIncomplete,
    familyUnavailable:
        !family.hasFamily && family.error is FamilyStoreUnavailable,
  );
});

/// «Try again» on the cover. The list and the lock come from the same key
/// store: what one could not read, the other may have read wrong. The lock is
/// always read again, so it asks for the PIN.
final lockGateRetryProvider = Provider<void Function()>(
  (ref) => () {
    ref.invalidate(lockControllerProvider);
    final family = ref.read(familyControllerProvider);
    if (family.error is FamilyStoreUnavailable ||
        family.error is ConfirmedEraseIncomplete ||
        (family.hasError && !family.hasValue)) {
      ref.invalidate(familyControllerProvider);
    }
  },
);
