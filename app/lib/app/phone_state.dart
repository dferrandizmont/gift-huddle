import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/lock/application/lock_controller.dart';
import '../features/lock/application/lock_gate_state.dart';

/// Where the start of the phone is.
enum PhoneStage {
  /// Finding out whether this is an update or a new installation. Until then
  /// nobody may read a secret, not even the lock.
  recognizing,

  /// iOS installation recognition or its verified keychain wipe must retry.
  installationPending,

  /// Reading the index and loading the family, covered.
  opening,

  /// The family, or the first use, is on screen (behind the lock, if any).
  open,

  /// «Erase everything» was confirmed and could not finish.
  eraseIncomplete,

  /// What is stored cannot be opened. Nothing has been deleted.
  repair,
}

/// Why the phone cannot open its family.
enum PhoneRepair {
  /// The index has authority and is missing, unreadable, or does not match
  /// what the roots hold. Rebuilding it can solve it.
  familyIndex,

  /// The family is there and does not load.
  family,

  /// Its removal was confirmed and could not finish.
  removal,

  /// There is no family, and the journal of a half recovery cannot be read.
  recovery,
}

class PhoneState {
  const PhoneState({
    this.stage = PhoneStage.recognizing,
    this.family,
    this.repair,
    this.gate = (
      loading: true,
      hasFamily: false,
      recoveryHeld: false,
      error: null,
    ),
  });

  final PhoneStage stage;

  /// The container to mount, or null.
  final ProviderContainer? family;
  final PhoneRepair? repair;

  /// The last thing the open family told the gate.
  final FamilyGateStatus gate;
}

class PhoneStateNotifier extends Notifier<PhoneState> {
  @override
  PhoneState build() => const PhoneState();

  void set(PhoneState next) => state = next;

  /// «Try again» on the cover. Set by whoever starts the phone.
  void Function() retry = () {};
}

final phoneStateProvider = NotifierProvider<PhoneStateNotifier, PhoneState>(
  PhoneStateNotifier.new,
);

/// A change of group on its way. While it lasts nothing can be touched, and
/// only if it takes long enough to be noticed something says it.
@immutable
class PhoneSwitch {
  const PhoneSwitch({required this.name, this.leavingName, this.shown = false});

  final String name;

  /// Null if there is nothing left of the other one.
  final String? leavingName;
  final bool shown;
}

class PhoneSwitchNotifier extends Notifier<PhoneSwitch?> {
  @override
  PhoneSwitch? build() => null;

  void set(PhoneSwitch? next) => state = next;
}

final phoneSwitchProvider = NotifierProvider<PhoneSwitchNotifier, PhoneSwitch?>(
  PhoneSwitchNotifier.new,
);

/// The gate of the installation. It fails closed: while loading, and if the
/// lock cannot be read. With a PIN it locks at once, without waiting for the
/// family.
LockGateContent phoneGateContent(Ref ref) {
  final phone = ref.watch(
    phoneStateProvider.select((s) => (stage: s.stage, gate: s.gate)),
  );
  if (phone.stage == PhoneStage.recognizing) return LockGateContent.loading;
  if (phone.stage == PhoneStage.installationPending) {
    return LockGateContent.error;
  }
  if (phone.stage == PhoneStage.eraseIncomplete) {
    return LockGateContent.eraseIncomplete;
  }
  final open = phone.stage == PhoneStage.open;
  return lockGateContent(
    lock: ref.watch(lockControllerProvider),
    familyLoading:
        phone.stage == PhoneStage.opening || (open && phone.gate.loading),
    hasFamily: open && phone.gate.hasFamily,
    recoveryHeld: phone.gate.recoveryHeld,
  );
}
