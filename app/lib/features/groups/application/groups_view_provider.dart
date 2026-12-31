import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/sync/pairing_v2.dart'
    show kSyncProtocolV2, syncProtocolOf;
import '../../family/application/family_controller.dart';
import '../../family/application/family_providers.dart';
import '../../sync/application/family_device_rows.dart';
import '../../sync/application/recovery_providers.dart';
import '../../sync/application/sync_controller.dart';
import '../../sync/domain/sync_status.dart';
import '../presentation/groups_view_data.dart';
import 'group_join.dart';
import 'group_live_state.dart';
import 'phone_groups.dart';

/// Whether there is more than one group on this phone. The only thing that a
/// phone with one asks.
final hasSeveralGroupsProvider = Provider<bool>(
  (ref) => ref.watch(phoneGroupsProvider.select((g) => g?.hasSeveral ?? false)),
);

/// The groups as the screens show them, or null where there are none to talk
/// about: the web, and a phone without a group.
///
/// With a single group nothing else is looked at. With several, the open one
/// says how it is now and the others how they were when they were left.
final groupsViewProvider = Provider<GroupsViewData?>((ref) {
  final phone = ref.watch(phoneGroupsProvider);
  if (phone == null) return null;
  final openId = phone.openId;
  if (openId == null || phone.groups.every((group) => group.id != openId)) {
    final hasFamily = ref.watch(
      familyStateProvider.select((state) => state?.hasFamily ?? false),
    );
    // Its place in the index is on its way.
    return hasFamily
        ? GroupsViewData(
            groups: const [GroupSummary(id: '', name: '')],
            openId: '',
            reservedSlots: phone.reserved,
          )
        : null;
  }
  return GroupsViewData(
    openId: openId,
    reservedSlots: phone.reserved,
    groups: [
      for (final group in phone.groups)
        if (group.id != openId)
          _closed(group)
        else if (phone.hasSeveral)
          _open(ref, group)
        else
          GroupSummary(id: group.id, name: group.name),
    ],
  );
});

GroupSummary _closed(PhoneGroup group) {
  final seen = group.seen;
  final recovery =
      GroupRecoveryState.values.asNameMap()[seen?.recovery] ??
      GroupRecoveryState.unchecked;
  final sync = GroupSyncState.values.asNameMap()[seen?.sync];
  return GroupSummary(
    id: group.id,
    name: group.name,
    sync: group.broken
        ? GroupSyncState.cannotOpen
        : group.leaving && sync != GroupSyncState.pendingChanges
        ? GroupSyncState.removalUnfinished
        : sync ?? GroupSyncState.upToDate,
    recovery: recovery,
    otherDevices: seen?.otherDevices,
    otherPhones: seen?.otherPhones,
  );
}

GroupSummary _open(Ref ref, PhoneGroup group) {
  final phase = ref.watch(syncControllerProvider.select((s) => s.phase));
  final rows = ref.watch(familyDeviceRowsProvider).value;
  final pendingDelete = ref.watch(pendingGiftDeleteWorkProvider);
  final unsent = ref.watch(unsentChangesProvider);
  final pending =
      pendingDelete ||
      unsent ||
      group.seen?.sync == GroupSyncState.pendingChanges.name;
  final sync = groupSyncState(phase, unsent: pending);
  return GroupSummary(
    id: group.id,
    name: group.name,
    sync: group.leaving
        ? pending
              ? GroupSyncState.pendingChanges
              : GroupSyncState.removalUnfinished
        : sync,
    recovery: groupRecoveryState(
      ref.watch(recoveryStatusProvider.select((s) => s.readiness)),
    ),
    otherDevices: rows == null
        ? sync == GroupSyncState.localOnly
              ? 0
              : null
        : rows.where((row) => !row.isSelf && !row.isInactiveWeb).length,
    otherPhones: rows?.where((row) => !row.isSelf && !row.isWeb).length,
  );
}

/// Whether this phone is out of the open group, with what it had still here: it
/// was removed, it stopped synchronizing, or the others went on to v2 without
/// it. Also while the server refuses its key without saying why: nothing is
/// cleaned up for that, but only an invitation can solve it. The way back is
/// an invitation of the same group.
final outOfOpenGroupProvider = Provider<bool>((ref) {
  final (phase, refused) = ref.watch(
    syncControllerProvider.select(
      (s) => (s.phase, s.phase == SyncPhase.error && s.issue == SyncIssue.auth),
    ),
  );
  if (phase == SyncPhase.removed || phase == SyncPhase.disabled || refused) {
    return true;
  }
  final family = ref.watch(familyControllerProvider).value;
  return (family?.identity?.paired ?? false) &&
      syncProtocolOf(family!.doc) != kSyncProtocolV2;
});

/// Whether another phone may be in the copy that the open group synchronizes,
/// so that connecting to another copy leaves it there without being told. False
/// only when this phone is out of the group, or its registry says that no other
/// phone is in it. A browser does not count: it hangs from a phone.
final openCopySharedProvider = Provider<bool>((ref) {
  if (ref.watch(outOfOpenGroupProvider)) return false;
  final rows = ref.watch(familyDeviceRowsProvider).value;
  // Not read yet, or it cannot be: it cannot be ruled out.
  return rows == null || rows.any((row) => !row.isSelf && !row.isWeb);
});

/// With [GroupJoinPhase.known]: whether this phone knows that it is no longer
/// connected to that group, so that connecting it again replaces what it has.
/// Of a closed group, what it knew when it was left.
final knownGroupDisconnectedProvider = Provider<bool>((ref) {
  final id = ref.watch(groupJoinProvider.select((join) => join.groupId));
  if (ref.watch(phoneGroupsProvider.select((g) => g?.openId)) != id) {
    return ref.watch(
          groupsViewProvider.select(
            (data) => data?.groups.any(
              (g) => g.id == id && g.sync == GroupSyncState.syncStopped,
            ),
          ),
        ) ??
        false;
  }
  if (!ref.watch(outOfOpenGroupProvider)) return false;
  // Left behind by the move to v2: what it has is merged, not replaced.
  final family = ref.watch(familyControllerProvider).value;
  return !(family?.identity?.paired ?? false) ||
      syncProtocolOf(family!.doc) == kSyncProtocolV2;
});

/// What can be done with an invitation for a group that is already here.
enum KnownGroupWay {
  /// It is the copy that this phone already synchronizes.
  open,

  /// This phone is out of the group, or alone in its copy while the invitation
  /// is for another one, where the other phone is now.
  reconnect,

  /// The person chooses, opening first: it cannot be told which copy it is, or
  /// it is another one and other phones may stay in this one.
  either,
}

/// With [GroupJoinPhase.known]. What decides is which copy the invitation
/// names, whatever this phone says about its synchronization (against an old
/// copy it can be up to date), and then whether it is alone in the one it has.
final knownGroupWayProvider = Provider<KnownGroupWay>((ref) {
  final (id, copy) = ref.watch(
    groupJoinProvider.select((join) => (join.groupId, join.copy)),
  );
  final isOpen = ref.watch(phoneGroupsProvider.select((g) => g?.openId)) == id;
  final (sync, transferred, others) = ref.watch(
    groupsViewProvider.select((data) {
      final group = data?.groups.where((g) => g.id == id).firstOrNull;
      return (group?.sync, group?.isTransferred ?? false, group?.otherPhones);
    }),
  );
  // Read-only here: its identity is in another phone.
  if (transferred) return KnownGroupWay.open;
  if (isOpen
      ? ref.watch(outOfOpenGroupProvider)
      : sync == GroupSyncState.syncStopped) {
    return KnownGroupWay.reconnect;
  }
  // Its own screens say what can be done with it.
  if (sync == GroupSyncState.cannotOpen ||
      sync == GroupSyncState.removalUnfinished) {
    return KnownGroupWay.open;
  }
  return switch (copy) {
    InvitedCopy.same => KnownGroupWay.open,
    // Of a closed one, what there was when it was left; null is not known.
    InvitedCopy.other
        when isOpen ? ref.watch(openCopySharedProvider) : others != 0 =>
      KnownGroupWay.either,
    InvitedCopy.other => KnownGroupWay.reconnect,
    InvitedCopy.unknown => KnownGroupWay.either,
  };
});
