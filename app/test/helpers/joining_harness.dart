import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/self_person_gate.dart';
import 'package:regalos/features/groups/application/group_join.dart';
import 'package:regalos/features/groups/application/phone_groups.dart';
import 'package:regalos/features/sync/application/pairing_v2_controller.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/data/sync_config.dart';

import '../sync/sync_harness.dart' show eventually;
import 'groups_harness.dart';
import 'host_person.dart' show acceptRg4PrivacyNotice;
import 'memory_stores.dart';
import 'phone_harness.dart';
import 'pump_app.dart';

/// The secret with which a join goes on after the app is closed.
const kJoinJournal = 'join.pending';

/// The network of [worker], with invitations by QR code and link.
List<Override> joiningOverrides(GroupsWorker worker) => [
  ...worker.overrides,
  invitationOriginProvider.overrideWithValue(''),
  pairingV2AvailableProvider.overrideWithValue(true),
];

/// Another phone, that lets in the one of [guest]: its list has Aritz, that is
/// its own person, and Nora.
class HostPhone {
  HostPhone._(this.phone);

  static Future<HostPhone> start(GroupsWorker worker) async {
    final phone = FakePhone(
      prefs: await mockPrefs(),
      syncHost: null,
      extraOverrides: joiningOverrides(worker),
    );
    addTearDown(phone.dispose);
    phone.container.read(syncControllerProvider);
    await phone.container.read(familyControllerProvider.future);
    final family = phone.container.read(familyControllerProvider.notifier);
    await family.createFamily(deviceName: 'Aritz');
    for (final name in ['Aritz', 'Nora']) {
      await family.upsertRecipient(
        Recipient(id: 'h-$name', name: name, colorIndex: 0, archived: false),
      );
    }
    await phone.container.read(selfPersonGateActionsProvider).choose('h-Aritz');
    await acceptRg4PrivacyNotice(phone);
    return HostPhone._(phone);
  }

  final FakePhone phone;

  FamilyState get family =>
      phone.container.read(familyControllerProvider).value!;
  String get listId => family.identity!.listId;
  PairingV2HostState get state => phone.container.read(pairingV2HostProvider);
  PairingV2HostController get pairing =>
      phone.container.read(pairingV2HostProvider.notifier);
  Set<String> get people => {
    for (final p in family.fullView.recipients) p.name,
  };

  /// A new invitation: its id, as a QR code or a link gives it.
  Future<String> invite({String person = 'h-Nora'}) async {
    await pairing.start(guestPerson: person);
    final link = state.link!;
    return link.substring(link.indexOf('#') + 1);
  }

  Future<void> compares() => eventually(
    () => state.phase == PairingV2HostPhase.compare,
    reason: 'the host: ${state.phase} ${state.failureCode}',
  );

  /// «They match», on this phone.
  Future<void> approve() async {
    await compares();
    await pairing.confirm();
    expect(state.phase, PairingV2HostPhase.done, reason: state.failureCode);
  }
}

extension JoiningOnPhone on PhoneHarness {
  GroupJoinState get joining => installation.read(groupJoinProvider);
  GroupJoinActions get join => phone.join;

  Future<void> joinReaches(GroupJoinPhase phase, {Duration? within}) =>
      eventually(
        () => joining.phase == phase,
        timeout: within ?? const Duration(seconds: 10),
        reason: '$phase: ${joining.phase} ${joining.failureCode}',
      );

  /// With somebody in front of the screen.
  Future<void> ask(String invite, {String name = 'Nuevo'}) async {
    join.watch();
    await join.begin(invite, name: name, deviceName: 'Pixel');
  }

  /// From the invitation to the group in the index, not open.
  Future<String> joinFrom(HostPhone host, {String name = 'Nuevo'}) async {
    await ask(await host.invite(), name: name);
    await joinReaches(GroupJoinPhase.compare);
    await host.compares();
    expect(joining.code, host.state.code);
    join.confirmCode();
    await host.approve();
    await joinReaches(GroupJoinPhase.done);
    return joining.groupId!;
  }

  /// Joins the selected family of another installation and opens it here.
  Future<void> joinOpenGroup(
    PhoneHarness source, {
    required String guestPerson,
  }) async {
    final host = source.family.read(pairingV2HostProvider.notifier);
    await host.start(guestPerson: guestPerson);
    final invitation = source.family.read(pairingV2HostProvider).link!;
    await ask(invitation.split('#').last);
    await joinReaches(GroupJoinPhase.compare);
    await eventually(
      () =>
          source.family.read(pairingV2HostProvider).phase ==
          PairingV2HostPhase.compare,
    );
    expect(joining.code, source.family.read(pairingV2HostProvider).code);
    join.confirmCode();
    await host.confirm();
    await joinReaches(GroupJoinPhase.done);
    expect(await actions.switchTo(joining.groupId!), GroupResult.done);
    await family
        .read(syncControllerProvider.notifier)
        .acceptSurpriseMigrationNotice();
  }

  /// Nothing is left of any join: no place, no note, no name in the disk that
  /// is not of a group of the index.
  Future<void> nothingHalfway({String? reason}) async {
    await quiet();
    final index = await stores.readIndex();
    expect(told.reserved, 0, reason: reason);
    expect((await stores.index.operations()).isEmpty, isTrue, reason: reason);
    expect(
      {
        for (final name in bytes().keys)
          ?RegExp(r'families\.([A-Za-z0-9_-]{22})\.').firstMatch(name)?[0],
      },
      {
        for (final entry in index.entries)
          if (entry.root.isNotEmpty) entry.root,
      },
      reason: reason,
    );
    expect(
      bytes().keys.where((name) => name.endsWith(kJoinJournal)),
      isEmpty,
      reason: reason,
    );
  }

  /// What the group [id] has when it is opened.
  Future<({String listId, Set<String> people, String? self})> look(
    String id,
  ) async {
    expect(await actions.switchTo(id), GroupResult.done);
    await settled();
    return (
      listId: opened.identity!.listId,
      people: people,
      self: opened.identity!.selfRecipientId,
    );
  }
}
