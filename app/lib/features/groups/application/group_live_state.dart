import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../family/data/family_index.dart' show FamilySeen;
import '../../sync/application/family_device_rows.dart';
import '../../sync/application/recovery_providers.dart';
import '../../sync/application/sync_controller.dart';
import '../../sync/domain/sync_status.dart';
import '../presentation/groups_view_data.dart';

/// How the synchronization of the open group is told.
GroupSyncState groupSyncState(SyncPhase phase, {required bool unsent}) =>
    switch (phase) {
      SyncPhase.disabled || SyncPhase.removed => GroupSyncState.syncStopped,
      SyncPhase.notConfigured ||
      SyncPhase.noFamily ||
      SyncPhase.waitingForPeer => GroupSyncState.localOnly,
      _ when unsent => GroupSyncState.pendingChanges,
      _ => GroupSyncState.upToDate,
    };

GroupRecoveryState groupRecoveryState(RecoveryReadiness readiness) =>
    switch (readiness) {
      RecoveryReadiness.absent => GroupRecoveryState.missing,
      RecoveryReadiness.prepared => GroupRecoveryState.ready,
      RecoveryReadiness.confirmationPending ||
      RecoveryReadiness.updatePending => GroupRecoveryState.unchecked,
      RecoveryReadiness.needsAttention => GroupRecoveryState.needsAttention,
      RecoveryReadiness.transferred => GroupRecoveryState.transferred,
    };

/// What the phone remembers of a group that it leaves. It only reads what its
/// screens had already loaded.
FamilySeen seenOf(
  ProviderContainer family, {
  required bool unsent,
  FamilySeen? before,
}) {
  final rows = family.exists(familyDeviceRowsProvider)
      ? family.read(familyDeviceRowsProvider).value
      : null;
  return FamilySeen(
    sync: family.exists(syncControllerProvider)
        ? groupSyncState(
            family.read(syncControllerProvider).phase,
            unsent: unsent,
          ).name
        : before?.sync,
    recovery: family.exists(recoveryStatusProvider)
        ? groupRecoveryState(family.read(recoveryStatusProvider).readiness).name
        : before?.recovery,
    otherDevices: rows == null
        ? before?.otherDevices
        : rows.where((row) => !row.isSelf && !row.isInactiveWeb).length,
    otherPhones: rows == null
        ? before?.otherPhones
        : rows.where((row) => !row.isSelf && !row.isWeb).length,
  );
}
