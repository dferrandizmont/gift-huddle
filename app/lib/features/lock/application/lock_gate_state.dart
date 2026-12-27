import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../family/application/family_controller.dart';
import '../../family/data/family_store.dart' show FamilyStoreUnavailable;
import 'lock_controller.dart';

/// Content that LockGate must show over the app, excluding lifecycle privacy.
enum LockGateContent {
  none,
  loading,
  error,

  /// The list is there but cannot be read now. Damage that lasts does not
  /// cover the app: Settings must stay within reach to erase or restore.
  familyUnavailable,
  setup,
  locked,
}

/// Shared by the lock UI and external navigation so a pending PIN without a
/// family never blocks onboarding. Recovery can defer the PIN setup screen.
LockGateContent lockGateContent({
  required AsyncValue<FamilyState> family,
  required AsyncValue<AppLockState> lock,
  required bool recoveryHeld,
  bool replacingFamily = false,
}) {
  if (family.isLoading || lock.isLoading) return LockGateContent.loading;
  if (lock.hasError) return LockGateContent.error;
  if (!family.hasValue && family.error is FamilyStoreUnavailable) {
    return LockGateContent.familyUnavailable;
  }
  final current = lock.value;
  // «Sustituir y unirme» pasa un momento sin familia entre borrar la lista y
  // instalar la nueva: no es un primer uso y el bloqueo sigue valiendo (M1).
  final hasFamily = family.value?.hasFamily == true || replacingFamily;
  if (!hasFamily || current == null || !current.enabled) {
    return LockGateContent.none;
  }
  if (current.needsSetup) {
    return recoveryHeld ? LockGateContent.none : LockGateContent.setup;
  }
  return current.locked ? LockGateContent.locked : LockGateContent.none;
}
