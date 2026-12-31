import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../family/data/family_index.dart';
import '../../sync/application/sync_controller.dart' show EraseRemoteDeparture;
import '../../family/data/family_index_migration.dart'
    show FamilyIndexPublication;

/// A group as the phone knows it without opening it (ADR 0012).
@immutable
class PhoneGroup {
  const PhoneGroup({
    required this.id,
    required this.name,
    this.leaving = false,
    this.seen,
  });

  factory PhoneGroup.of(FamilyIndexEntry entry) => PhoneGroup(
    id: entry.localFamilyId,
    name: entry.alias,
    leaving: entry.state != FamilyEntryState.ready,
    seen: entry.seen,
  );

  /// The `localFamilyId`.
  final String id;

  /// Private name. Empty while there has only been one group.
  final String name;

  /// Its removal was asked for and has not finished.
  final bool leaving;

  /// Its state when it was last left.
  final FamilySeen? seen;

  bool get broken => seen?.broken ?? false;

  @override
  bool operator ==(Object other) =>
      other is PhoneGroup &&
      other.id == id &&
      other.name == name &&
      other.leaving == leaving &&
      other.seen == seen;

  @override
  int get hashCode => Object.hash(id, name, leaving, seen);
}

/// Something that the group that has just opened has to say, once.
@immutable
sealed class GroupNotice {
  const GroupNotice(this.name);

  /// The group it talks about.
  final String name;
}

/// It has just been created and is the one on screen: it still has to be told
/// who this phone belongs to.
final class GroupAddedNotice extends GroupNotice {
  const GroupAddedNotice(super.name);
}

/// It was joined while something else was on screen, and is not open. Nobody
/// has chosen its name.
final class GroupJoinedNotice extends GroupNotice {
  const GroupJoinedNotice(super.name, {required this.id, this.again = false});

  /// Its `localFamilyId`: the name can change before anybody reads this.
  final String id;

  /// The app was closed before its name was chosen: it is asked again.
  final bool again;
}

/// The app was closed while a group was being joined, and it still needs that
/// somebody compares the code.
final class GroupJoinHalfwayNotice extends GroupNotice {
  const GroupJoinHalfwayNotice() : super('');
}

/// A group that was being joined ended without entering: the invitation is
/// gone. It never had a name that anybody chose.
final class GroupJoinLostNotice extends GroupNotice {
  const GroupJoinLostNotice() : super('');
}

/// It was left with changes that could not be sent.
final class GroupPendingNotice extends GroupNotice {
  const GroupPendingNotice(super.name, {this.id});

  final String? id;
}

/// It is no longer on this phone.
final class GroupRemovedNotice extends GroupNotice {
  const GroupRemovedNotice(super.name);
}

/// It could not be opened, and the one that was open stays.
final class GroupBrokenNotice extends GroupNotice {
  const GroupBrokenNotice(super.name);
}

/// The groups of this phone and which one is open.
@immutable
class PhoneGroups {
  const PhoneGroups({
    this.groups = const [],
    this.openId,
    this.reserved = 0,
    this.notice,
  });

  /// In the order in which they were added.
  final List<PhoneGroup> groups;

  /// Null while the only one is not in the index yet.
  final String? openId;

  /// Places of the additions and removals that have not finished.
  final int reserved;

  final GroupNotice? notice;

  bool get hasSeveral => groups.length > 1;

  PhoneGroups copyWith({
    List<PhoneGroup>? groups,
    String? openId,
    int? reserved,
  }) => PhoneGroups(
    groups: groups ?? this.groups,
    openId: openId ?? this.openId,
    reserved: reserved ?? this.reserved,
    notice: notice,
  );

  PhoneGroups withNotice(GroupNotice? notice) => PhoneGroups(
    groups: groups,
    openId: openId,
    reserved: reserved,
    notice: notice,
  );

  @override
  bool operator ==(Object other) =>
      other is PhoneGroups &&
      other.openId == openId &&
      other.reserved == reserved &&
      other.notice == notice &&
      listEquals(other.groups, groups);

  @override
  int get hashCode =>
      Object.hash(openId, reserved, notice, Object.hashAll(groups));
}

/// Lives in the installation; each family sees a mirror. Null where there is
/// no phone around the family (the web, a screen on its own).
class PhoneGroupsNotifier extends Notifier<PhoneGroups?> {
  @override
  PhoneGroups? build() => null;

  void set(PhoneGroups? next) => state = next;

  /// The interface already told it.
  void consumeNotice() {
    final now = state;
    if (now?.notice != null) state = now!.withNotice(null);
  }
}

final phoneGroupsProvider = NotifierProvider<PhoneGroupsNotifier, PhoneGroups?>(
  PhoneGroupsNotifier.new,
);

/// How a request about the groups ended.
enum GroupResult {
  done,

  /// Four already, counting the ones that are halfway in or out.
  full,

  /// Another group has that name.
  nameTaken,

  /// The group cannot be opened. The one that was open stays.
  broken,

  /// The operation could not finish. It can be retried.
  failed,
}

/// The group that was going to be removed because it did not open, opens: it
/// stays, with everything.
class GroupOpensAgain implements Exception {
  const GroupOpensAgain();
}

/// What the interface of the open family can ask the phone about the groups.
/// Null where there is no phone.
abstract interface class GroupActions {
  /// Whether another group can be added, and if not why.
  Future<FamilyIndexPublication> prepareToAdd();

  /// Adds an empty group called [name] and opens it. [currentName] is for the
  /// one there was, that until now needed none. With [selfName] the new group
  /// is born knowing whose this phone is in it.
  Future<GroupResult> create({
    required String name,
    String? currentName,
    required String deviceName,
    String? selfName,
  });

  Future<GroupResult> switchTo(String id);

  /// Tries [id] again with everything read anew, without leaving the open
  /// group: [GroupResult.done] if it opens, [GroupResult.broken] if not. With
  /// [search], the index is first made again from what is stored, if that can
  /// be done without guessing. Nothing is deleted.
  Future<GroupResult> check(String id, {bool search = false});

  Future<GroupResult> rename(String id, String name);

  /// Removes [id] from this phone, and only it. The caller has checked the
  /// owner and warned about what is lost. Throws `FamilyExitUnconfirmed` if
  /// the server did not confirm that the phone left. With [onlyIfBroken] it is
  /// the removal of one that did not open: it is tried once more first, looking
  /// for the groups again, with nothing in between, and if it opens nothing is
  /// removed and this throws [GroupOpensAgain].
  Future<void> remove(
    String id, {
    bool onlyHere = false,
    bool onlyIfBroken = false,
  });

  /// For an «Erase everything» already confirmed: takes this phone out of the
  /// groups that are not open, for a few seconds at most. What it could not
  /// confirm does not stop the erase.
  Future<EraseRemoteDeparture> leaveOthersForErase();

  /// No other group has anything open.
  Future<void> closeOthers();

  /// The groups that keep the list of a copy received from outside.
  Future<Set<String>> accepting(String listId);

  /// Hands [copy] to the group [id], opening it first if needed. The person
  /// has already confirmed the destination.
  Future<GroupResult> importInto(String id, Uint8List copy);
}

final groupActionsProvider = Provider<GroupActions?>((ref) => null);
