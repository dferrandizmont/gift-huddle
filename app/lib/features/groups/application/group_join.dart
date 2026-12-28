import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../family/data/family_index_migration.dart'
    show FamilyIndexPublication;
import 'phone_groups.dart';

/// Where joining another group is (ADR 0012, phase E). It belongs to the
/// phone and not to the group on screen, that stays as it is.
enum GroupJoinPhase {
  /// Nothing on its way.
  idle,

  /// Reading the invitation. Nothing is reserved yet.
  opening,

  /// The place is taken and the other phone has been asked. Its part of the
  /// code has not arrived.
  waitingCode,

  /// Whether the code is the one of the other phone.
  compare,

  /// It is. The other phone has to let this one in.
  waitingApproval,

  /// It has, and the group is being written down. It cannot be cancelled.
  installing,

  /// The group is on this phone, with a proposed name, and not open.
  done,

  /// The list of the invitation is already here: [GroupJoinState.groupId].
  known,

  /// Four groups already, counting the ones that are halfway in or out.
  full,

  /// The groups of this phone cannot be told apart for now
  /// ([GroupJoinState.blocked]).
  blocked,

  /// The person said that the codes do not match, or that they do not want to.
  cancelled,

  /// The invitation expired, was cancelled, or another phone used it.
  gone,

  failed,
}

/// Whether an invitation for a group that is already here lets in to the copy
/// that this phone synchronizes. The list is the same in both, but each time
/// that somebody starts again without the others there is another copy of it.
enum InvitedCopy {
  /// The very same one.
  same,

  /// Another one: this phone does not see what is written there.
  other,

  /// The invitation, or this phone, does not say it.
  unknown,
}

@immutable
class GroupJoinState {
  const GroupJoinState(
    this.phase, {
    this.code,
    this.groupId,
    this.name = '',
    this.blocked,
    this.notReady = false,
    this.versionMismatch = false,
    this.leftoverDevice = false,
    this.otherInvitation = false,
    this.failureCode,
    this.retryAt,
    this.copy = InvitedCopy.unknown,
  });

  final GroupJoinPhase phase;

  /// With [GroupJoinPhase.known].
  final InvitedCopy copy;

  /// The six digits, from [GroupJoinPhase.compare] on.
  final String? code;

  /// The group that was added, or that was already here.
  final String? groupId;

  /// Its private name.
  final String name;

  /// Why another group cannot be added.
  final FamilyIndexPublication? blocked;

  /// The server does not answer. While there is something on its way it is
  /// asked again.
  final bool notReady;

  /// One of the two phones needs an update.
  final bool versionMismatch;

  /// It ended after the other phone had let this one in: it still sees it.
  final bool leftoverDevice;

  /// Another invitation was asked for with this one halfway: only this one
  /// goes on, until it ends or is cancelled.
  final bool otherInvitation;

  /// For a diagnosis: without names, identifiers or keys.
  final String? failureCode;

  /// Earliest retry while invitation requests are paused.
  final DateTime? retryAt;

  /// It holds one of the places of the phone.
  bool get halfway => switch (phase) {
    GroupJoinPhase.waitingCode ||
    GroupJoinPhase.compare ||
    GroupJoinPhase.waitingApproval ||
    GroupJoinPhase.installing => true,
    _ => false,
  };

  bool get canCancel => phase != GroupJoinPhase.installing;

  GroupJoinState copyWith({
    bool? notReady,
    bool? otherInvitation,
    String? failureCode,
  }) => GroupJoinState(
    phase,
    code: code,
    groupId: groupId,
    name: name,
    blocked: blocked,
    notReady: notReady ?? this.notReady,
    versionMismatch: versionMismatch,
    leftoverDevice: leftoverDevice,
    otherInvitation: otherInvitation ?? this.otherInvitation,
    failureCode: failureCode ?? this.failureCode,
    retryAt: retryAt,
    copy: copy,
  );
}

/// Lives in the installation; each family sees a mirror.
class GroupJoinNotifier extends Notifier<GroupJoinState> {
  @override
  GroupJoinState build() => const GroupJoinState(GroupJoinPhase.idle);

  void set(GroupJoinState next) => state = next;
}

final groupJoinProvider = NotifierProvider<GroupJoinNotifier, GroupJoinState>(
  GroupJoinNotifier.new,
);

/// An invitation with which a group that is already here can be connected
/// again, and the name that the person wrote for this phone. With [reconnect]
/// it was asked for; if not, it is only for a phone that turns out to be out.
typedef GroupReturn = ({String inviteId, String deviceName, bool reconnect});

/// An invitation that found the four places taken. With [asked] the person had
/// pressed to join; if not, the limit was said before they could, and they are
/// still to be asked.
typedef GroupWaiting = ({String inviteId, String deviceName, bool asked});

/// What a screen can ask about joining another group. The group on screen can
/// change, or the app close, and it goes on: [groupJoinProvider] says where.
abstract interface class GroupJoinActions {
  /// Asks to enter with the invitation [inviteId] of a QR code or a link.
  /// [name] is what the group will be called on this phone until somebody
  /// chooses; it does not travel. [deviceName] does, and it is the one that
  /// the person wrote for this group. Not [asked] when nobody has pressed to
  /// join yet: the invitation is only read to know whether it fits.
  Future<void> begin(
    String inviteId, {
    required String name,
    String deviceName = '',
    bool asked = true,
  });

  /// The code is the one that the other phone shows.
  void confirmCode();

  /// They do not match, or the person does not want to go on. Nothing of it is
  /// left on this phone.
  Future<void> cancel();

  /// From [GroupJoinPhase.done]: gives the group its [name], and one to the
  /// group there was if it had none, and opens it.
  Future<GroupResult> open({required String name, String? currentName});

  /// The group [id] got in and nobody has chosen its name yet: back to
  /// [GroupJoinPhase.done], where the names are asked for. False if there is
  /// nothing to ask, or another one is on its way.
  bool nameAgain(String id);

  /// The invitation [inviteId] is for the group [id], that is on this phone
  /// and not open. If once it is open it turns out that this phone is out of
  /// it, or with [reconnect] in any case, [returning] gives the invitation back
  /// to connect it again.
  void returnTo(
    String id,
    String inviteId, {
    String deviceName = '',
    bool reconnect = false,
  });

  /// What [returnTo] kept for the group [id], for a few minutes. With [take],
  /// only once.
  GroupReturn? returning(String id, {bool take = false});

  /// The invitation that ended in [GroupJoinPhase.full], for a few minutes and
  /// while nobody closes its screen or asks for another one. It outlives the
  /// group on screen, that can be the one removed to make room. With [take],
  /// only once.
  GroupWaiting? waiting({bool take = false});

  /// The name that this phone takes with the invitation that [waiting] keeps,
  /// when the limit was said before anybody was asked for it.
  void nameWaiting(String deviceName);

  /// A screen shows it: it is asked for at the pace of somebody who waits, and
  /// how it ends is told there.
  void watch();

  /// The screen is gone. What is halfway goes on; the rest is forgotten.
  void unwatch();

  /// «Erase everything»: nothing of it writes from now on, and what is noted
  /// on disk is not taken up again until the erase ends or [goOn].
  void stop();

  /// Stops the join and says whether the host may still list this phone.
  Future<bool> stopForErase();

  /// The erase that called [stop] did not happen: what was halfway goes on.
  void goOn();
}

/// Null where there is no phone around the family.
final groupJoinActionsProvider = Provider<GroupJoinActions?>((ref) => null);
