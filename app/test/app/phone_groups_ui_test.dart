// ADR 0012, phase D: the groups on screen, with the whole app and its storage.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:regalos/app/phone_app.dart';
import 'package:regalos/app/phone_repair_screen.dart';
import 'package:regalos/app/root_navigator.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/layout/window_class.dart';
import 'package:regalos/core/widgets/desktop_add_gift_button.dart';
import 'package:regalos/core/widgets/regalos_snack_bar.dart';
import 'package:regalos/features/family/data/generation_storage.dart'
    show confirmedEraseFile;
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/data/family_index.dart';
import 'package:regalos/features/family/presentation/reparto_grid.dart';
import 'package:regalos/features/gifts/presentation/add_gift_button.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/gifts/presentation/gift_editor_screen.dart';
import 'package:regalos/features/gifts/presentation/person_list_screen.dart';
import 'package:regalos/features/groups/application/group_join.dart';
import 'package:regalos/features/groups/application/phone_groups.dart';
import 'package:regalos/features/groups/presentation/group_manage_screens.dart';
import 'package:regalos/features/groups/presentation/group_selector.dart';
import 'package:regalos/features/groups/presentation/group_switching_view.dart';
import 'package:regalos/features/lock/application/lock_controller.dart';
import 'package:regalos/features/sharing/application/incoming_share.dart'
    show onIncomingCopyRejectedProvider;
import 'package:regalos/features/lock/application/lock_gate_state.dart';
import 'package:regalos/features/onboarding/presentation/onboarding_screen.dart';
import 'package:regalos/features/people/presentation/people_screen.dart';
import 'package:regalos/features/recovery/presentation/transferred_gate.dart';
import 'package:regalos/features/lock/presentation/lock_screen.dart';
import 'package:regalos/features/settings/application/erase_all.dart';
import 'package:regalos/features/settings/application/installation_erase.dart'
    show pendingEraseNoticeFile;
import 'package:regalos/features/settings/presentation/erase_all_dialog.dart';
import 'package:regalos/features/settings/presentation/pin_verify_screen.dart';
import 'package:regalos/features/sharing/presentation/join_qr_screen.dart'
    show JoinQrScreen, scannerBuilderProvider;
import 'package:regalos/features/sharing/application/share_service.dart';
import 'package:regalos/features/sync/application/recovery_providers.dart';
import 'package:regalos/features/sync/application/pairing_v2_controller.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/application/app_sync_v2_local.dart'
    show v2FamilyLockProvider;
import 'package:regalos/features/sync/domain/sync_status.dart';
import 'package:regalos/features/sync/presentation/join_invite_screen.dart';
import 'package:regalos/features/sync/presentation/who_are_you_gate.dart';
import 'package:regalos/l10n/app_localizations.dart';
import 'package:regalos/l10n/app_localizations_es.dart';

import '../helpers/groups_harness.dart';
import '../helpers/inherited_phone.dart';
import '../helpers/joining_harness.dart';
import '../helpers/phone_harness.dart';
import '../lock/lock_tablet_test.dart' show typePin;

final AppLocalizations es = AppLocalizationsEs();

/// What is said before leaving a copy that other phones are in.
const kLeavesShared =
    'Esta invitación es de otra copia de este grupo. Si te conectas a ella, '
    'este móvil dejará la que tiene ahora: quien siga en esa no verá lo que '
    'cambies aquí.';

/// The app on screen. Storage answers in real time and the frames are pumped.
class _Screen {
  _Screen(this.tester, this.phone);

  final WidgetTester tester;
  final PhoneHarness phone;

  /// What each frame has to respect.
  void Function()? everyFrame;

  Future<void> settle([int frames = 30]) async {
    for (var i = 0; i < frames; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 4)),
      );
      await tester.pump(const Duration(milliseconds: 40));
      everyFrame?.call();
    }
  }

  /// A slow machine only takes more turns: it stops as soon as [done] holds.
  Future<void> until(bool Function() done, {String? reason}) async {
    for (var i = 0; i < 200 && !done(); i++) {
      await settle(10);
    }
    expect(done(), isTrue, reason: '$reason. On screen: $texts');
    await settle();
  }

  Future<void> tapText(String text) async {
    final found = find.text(text).hitTestable();
    if (found.evaluate().isEmpty) {
      await tester.ensureVisible(find.text(text).last);
      await settle(5);
    }
    await tester.tap(find.text(text).hitTestable().last);
    await settle();
  }

  /// A new process, painted from its first moment.
  Future<void> launch() async {
    await tester.runAsync(phone.boot);
    await tester.pumpWidget(PhoneApp(phone: phone.phone));
    await tester.runAsync(() async => unawaited(phone.phone.start()));
    await until(() => phone.gate == LockGateContent.locked, reason: 'the lock');
    // The keypad has its own tests; answered without holding up the frames.
    await tester.runAsync(
      () async => unawaited(
        phone.installation
            .read(lockControllerProvider.notifier)
            .unlock(kHarnessPin),
      ),
    );
    await settle();
  }

  Future<void> close() async {
    everyFrame = null;
    await tester.pumpWidget(const SizedBox());
    var closed = false;
    await tester.runAsync(
      () async => unawaited(phone.kill().then((_) => closed = true)),
    );
    for (var i = 0; i < 100 && !closed; i++) {
      await settle(5);
    }
    expect(closed, isTrue, reason: 'the phone does not close');
    await tester.pump(const Duration(seconds: 2));
  }

  Future<void> answerPin() async {
    await typePin(tester, kHarnessPin);
    await settle(5);
    if (shows(es.pinContinue)) await tapText(es.pinContinue);
    await settle();
  }

  String get texts =>
      '${phone.state.stage.name}/${phone.gate.name}: '
      '${find.byType(Text).evaluate().map((e) => (e.widget as Text).data)}';

  bool shows(String text) => find.text(text).evaluate().isNotEmpty;
}

/// The index with the list of [id] wrong: the group is whole, but does not open
/// until it is looked for again.
Future<void> misname(PhoneHarness phone, String id) async {
  final index = await phone.stores.readIndex();
  final entry = index.entries.singleWhere((e) => e.localFamilyId == id);
  await phone.stores.index.publish(
    index.put(
      FamilyIndexEntry(
        localFamilyId: id,
        root: entry.root,
        listId: 'another-list',
        alias: entry.alias,
        node: entry.node,
        syncId: entry.syncId,
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<_Screen> open(
    WidgetTester tester, {
    Future<void> Function(PhoneHarness phone)? before,
    Future<void> Function()? closed,
    void Function(InheritedPhone stores)? stored,
    GroupsWorker? worker,
    List<Override>? overrides,
  }) async {
    tester.view
      ..physicalSize = const Size(420, 900)
      ..devicePixelRatio = 1;
    tester.platformDispatcher.localesTestValue = const [Locale('es', 'ES')];
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    overrides ??= worker?.overrides ?? const <Override>[];
    // What was there from before is prepared without a screen.
    final earlier = PhoneHarness(familyOverrides: overrides);
    await tester.runAsync(() async {
      await earlier.firstGroup();
      await before?.call(earlier);
      await earlier.setPin();
      await earlier.quiet();
      await earlier.kill();
      await closed?.call();
      stored?.call(earlier.stores);
    });
    final phone = PhoneHarness(
      stores: earlier.stores,
      painted: true,
      familyOverrides: overrides,
    );
    final screen = _Screen(tester, phone);
    await screen.launch();
    await screen.until(
      () => find.byType(PeopleListPane).evaluate().isNotEmpty,
      reason: 'the list',
    );
    addTearDown(screen.close);
    return screen;
  }

  Future<void> primos(PhoneHarness phone) async {
    await phone.addGroup('Primos', currentName: 'Casa');
    await phone.addPerson('Nora');
  }

  Future<void> settings(_Screen screen) => screen.tapText(es.navSettings);

  testWidgets('with one group the app is as it was, and Settings offers '
      'another', (tester) async {
    final screen = await open(tester);
    expect(find.byType(GroupNameButton), findsNothing);
    expect(find.byType(GroupNameLabel), findsNothing);
    await settings(screen);
    expect(screen.shows(es.groupsAddTitle), isTrue);
    await tester.ensureVisible(find.text(es.eraseAllTitle));
    await screen.settle(5);
    expect(screen.shows(es.eraseAllHint), isTrue);
    expect(screen.shows(es.groupsManageTitle), isFalse);
    expect(screen.shows(es.groupsSettingsSwitch), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('copies that could not be received are said once', (tester) async {
    final screen = await open(tester);
    final phone = screen.phone;
    final reject = phone.family.read(onIncomingCopyRejectedProvider)!;
    reject();
    reject();
    await screen.settle();
    expect(screen.shows('Vuelve a abrir las copias'), isTrue);
    expect(
      screen.shows(
        'No se han podido recibir 2 copias. Ábrelas otra vez desde donde te '
        'llegaron.',
      ),
      isTrue,
    );
    await screen.tapText(es.actionUnderstood);
    expect(screen.shows('Vuelve a abrir las copias'), isFalse);
    expect(phone.phone.incomingFileRejections.value, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a copy refused while locked is said after the PIN', (
    tester,
  ) async {
    final screen = await open(tester);
    final phone = screen.phone;
    final reject = phone.family.read(onIncomingCopyRejectedProvider)!;
    await tester.runAsync(
      () async => phone.installation
          .read(lockControllerProvider.notifier)
          .lockNow(),
    );
    await screen.settle();
    reject();
    await screen.settle();
    expect(screen.shows('Vuelve a abrir la copia'), isFalse);
    await tester.runAsync(
      () async => unawaited(
        phone.installation
            .read(lockControllerProvider.notifier)
            .unlock(kHarnessPin),
      ),
    );
    await screen.until(
      () => screen.shows('Vuelve a abrir la copia'),
      reason: 'the notice after unlocking',
    );
  });

  testWidgets('adds the second one naming both, and opens it empty', (
    tester,
  ) async {
    final screen = await open(tester);
    await settings(screen);
    await screen.tapText(es.groupsAddTitle);
    await screen.tapText(es.groupsCreateEmpty);
    expect(screen.shows(es.groupsNameBothTitle), isTrue);
    await tester.enterText(
      find.byKey(const ValueKey('groups-current-name')),
      'Casa',
    );
    await tester.enterText(
      find.byKey(const ValueKey('groups-new-name')),
      'Primos',
    );
    await tester.enterText(
      find.byKey(const ValueKey('groups-self-name')),
      'Leo',
    );
    await screen.settle(5);
    await screen.tapText(es.groupsCreateNamed('Primos'));
    await screen.until(
      () => phoneHasSeveral(screen.phone),
      reason: 'the second group',
    );
    expect(find.byType(PeopleListPane), findsOneWidget);
    expect(find.byType(GroupNameButton), findsOneWidget);
    expect(screen.shows('Primos'), isTrue);
    expect(screen.shows('Aritz'), isFalse);
    expect(screen.phone.people, {'Leo'});
    expect(screen.shows(es.groupsAddedNotice('Primos')), isTrue);
    expect(screen.phone.opened.identity!.deviceName, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a second group asks who you are before it exists, and it can '
      'be cancelled', (tester) async {
    final screen = await open(tester);
    await settings(screen);
    await screen.tapText(es.groupsAddTitle);
    await screen.tapText(es.groupsCreateEmpty);
    await tester.enterText(
      find.byKey(const ValueKey('groups-new-name')),
      'Primos',
    );
    await screen.settle(5);
    await screen.tapText(es.actionCancel);
    expect(find.byKey(const ValueKey('groups-new-name')), findsNothing);
    expect(screen.phone.told.groups, hasLength(1));
    expect(screen.phone.people, {'Aritz'});

    await screen.tapText(es.groupsAddTitle);
    await screen.tapText(es.groupsCreateEmpty);
    await tester.enterText(
      find.byKey(const ValueKey('groups-new-name')),
      'Primos',
    );
    await tester.enterText(
      find.byKey(const ValueKey('groups-self-name')),
      'Leo',
    );
    await screen.settle(5);
    await screen.tapText(es.groupsCreateNamed('Primos'));
    await screen.until(
      () => phoneHasSeveral(screen.phone),
      reason: 'the second group',
    );
    await screen.settle(5);
    // Ya se sabe quién es: nada de «¿Quién eres tú?» sin vuelta atrás.
    expect(find.byType(SelfPersonRequiredPage), findsNothing);
    expect(screen.phone.people, {'Leo'});
    expect(tester.takeException(), isNull);
  });

  testWidgets('a failed creation has already closed the naming sheet', (
    tester,
  ) async {
    final screen = await open(tester);
    await settings(screen);
    await screen.tapText(es.groupsAddTitle);
    await screen.tapText(es.groupsCreateEmpty);
    await tester.enterText(
      find.byKey(const ValueKey('groups-current-name')),
      'Casa',
    );
    await tester.enterText(
      find.byKey(const ValueKey('groups-self-name')),
      'Leo',
    );
    final field = find.byKey(const ValueKey('groups-new-name'));
    await tester.enterText(field, 'Primos');
    await screen.settle(5);
    final editor = find.descendant(
      of: field,
      matching: find.byType(EditableText),
    );
    final node = tester.widget<EditableText>(editor).focusNode;
    expect(node.hasFocus, isTrue);
    final held = Completer<void>();
    await tester.runAsync(() async {
      unawaited(
        screen.phone.family.read(v2FamilyLockProvider).run(() => held.future),
      );
    });
    try {
      await screen.tapText(es.groupsCreateNamed('Primos'));
      expect(node.hasFocus, isFalse);
      expect(tester.testTextInput.hasAnyClients, isFalse);
      await screen.until(() => screen.shows(es.groupsActionFailed));
      expect(screen.phone.told.groups, hasLength(1));
      expect(field, findsNothing);
      expect(tester.testTextInput.hasAnyClients, isFalse);
    } finally {
      held.complete();
    }
  });

  testWidgets('switches from People: each frame has one group, whole', (
    tester,
  ) async {
    final screen = await open(tester, before: primos);
    expect(screen.shows('Nora'), isTrue);
    var blank = 0;
    screen.everyFrame = () {
      final home = screen.shows('Aritz');
      final cousins = screen.shows('Nora');
      expect(home && cousins, isFalse, reason: 'two groups in one frame');
      if (!home && !cousins) blank++;
    };
    await screen.tapText('Primos');
    expect(screen.shows(es.groupsSheetTitle), isTrue);
    await screen.tapText('Casa');
    await screen.until(() => screen.shows('Aritz'));
    expect(blank, 0, reason: 'a frame without any list');
    expect(find.byType(GroupSwitchingView), findsNothing);
    expect(screen.phone.people, {'Aritz'});
    expect(tester.takeException(), isNull);
  });

  testWidgets('the notice, its «Undo» and the search of a group stay in it', (
    tester,
  ) async {
    var undone = 0;
    final screen = await open(
      tester,
      before: (phone) async {
        await primos(phone);
        await phone.controller.upsertGift(
          const Gift(
            id: 'g1',
            recipientId: 'Nora',
            title: 'Un libro',
            status: GiftStatus.idea,
            rawStatus: 'idea',
            surprise: false,
            year: 2026,
          ),
        );
      },
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('people-gift-search-button')),
    );
    await screen.settle();
    await tester.enterText(find.byType(TextField), 'libro');
    await screen.settle();
    expect(find.textContaining('Un libro', findRichText: true), findsWidgets);
    showRegalosSnackBar(
      tester.element(find.byType(PeopleListPane)),
      SnackBar(
        content: const Text('Un libro, borrado'),
        action: SnackBarAction(label: 'Deshacer', onPressed: () => undone++),
      ),
    );
    await screen.settle(10);
    expect(screen.shows('Un libro, borrado'), isTrue);
    final casa = screen.phone.told.groups.first.id;
    await tester.runAsync(() async {
      unawaited(screen.phone.actions.switchTo(casa));
    });
    await screen.until(() => screen.shows('Aritz'));
    expect(find.byType(TextField), findsNothing);
    expect(screen.shows('Un libro, borrado'), isFalse);
    expect(screen.shows('Deshacer'), isFalse);
    expect(find.textContaining('libro', findRichText: true), findsNothing);
    expect(undone, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('says that it is changing only if it takes long, and nothing '
      'can be touched meanwhile', (tester) async {
    final screen = await open(tester, before: primos);
    await screen.until(() => screen.shows('Nora'));
    final home = screen.phone.told.groups.first.id;
    screen.phone.secrets.readDelay = const Duration(milliseconds: 40);
    screen.phone.files.readDelay = const Duration(milliseconds: 40);
    var said = false;
    screen.everyFrame = () {
      if (find.byType(GroupSwitchingView).evaluate().isEmpty) return;
      said = true;
      expect(screen.shows(es.groupsSwitchingTitle('Casa')), isTrue);
    };
    GroupResult? result;
    await tester.runAsync(() async {
      unawaited(
        screen.phone.actions.switchTo(home).then((value) => result = value),
      );
    });
    await tester.pump();
    expect(find.byType(GroupSwitchingView), findsNothing);
    expect(screen.shows('Nora'), isTrue, reason: screen.texts);
    await tester.tap(find.text('Primos'), warnIfMissed: false);
    expect(await tester.binding.handlePopRoute(), isTrue);
    await screen.settle(3);
    expect(screen.shows(es.groupsSheetTitle), isFalse);
    await screen.until(() => screen.shows('Aritz'));
    expect(result, GroupResult.done);
    expect(said, isTrue);
    expect(find.byType(GroupSwitchingView), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('removes the open one after the warning and the PIN', (
    tester,
  ) async {
    final screen = await open(tester, before: primos, worker: GroupsWorker());
    await settings(screen);
    await screen.tapText(es.groupsManageTitle);
    expect(find.byType(GroupsManageScreen), findsOneWidget);
    await screen.tapText('Primos');
    expect(find.byType(GroupDetailScreen), findsOneWidget);
    await screen.tapText(es.groupsRemoveRow);
    expect(screen.shows(es.groupsRemoveTitle('Primos')), isTrue);
    await screen.tapText(es.groupsRemoveConfirm('Primos'));
    expect(find.byType(PinVerifyScreen), findsOneWidget);
    expect(screen.phone.told.groups, hasLength(2), reason: 'not before');
    await screen.answerPin();
    await screen.until(() => screen.shows('Aritz'));
    expect(screen.phone.told.groups, hasLength(1));
    expect(find.byType(GroupNameButton), findsNothing);
    expect(screen.shows(es.groupsRemovedNotice('Primos')), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('without network it is kept, or removed here after a second '
      'warning', (tester) async {
    final worker = GroupsWorker();
    final screen = await open(
      tester,
      worker: worker,
      before: (phone) async {
        await primos(phone);
        await phone.connect();
      },
    );
    worker.offline = true;
    await settings(screen);
    await screen.tapText(es.groupsManageTitle);
    await screen.tapText('Primos');
    Future<void> remove() async {
      await screen.tapText(es.groupsRemoveRow);
      await screen.tapText(es.groupsRemoveConfirm('Primos'));
      await screen.answerPin();
      await screen.until(() => screen.shows(es.groupsOfflineTitle));
    }

    await remove();
    await screen.tapText(es.groupsOfflineLater);
    expect(screen.phone.told.groups, hasLength(2));
    expect(screen.phone.people, {'Nora'}, reason: 'it is still whole');

    await remove();
    await screen.tapText(es.groupsOfflineLocal);
    expect(screen.shows(es.groupsLocalOnlyTitle), isTrue);
    expect(screen.phone.told.groups, hasLength(2));
    await screen.tapText(es.groupsLocalOnlyConfirm);
    await screen.until(() => screen.shows('Aritz'));
    expect(screen.phone.told.groups, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('one that does not open is removed from this phone alone, with '
      'no talk of the server', (tester) async {
    final screen = await open(
      tester,
      before: (phone) async {
        final casa = phone.openId;
        await primos(phone);
        final cousins = phone.openId;
        expect(await phone.actions.switchTo(casa), GroupResult.done);
        await phone.quiet();
        phone.stores.secrets.values.remove('families.$cousins.family.localKey');
        expect(await phone.actions.switchTo(cousins), GroupResult.broken);
        await phone.quiet();
      },
    );
    await settings(screen);
    await screen.tapText(es.groupsManageTitle);
    await screen.tapText('Primos');
    await screen.tapText(es.groupsRemoveRow);
    await screen.tapText(es.groupsRemoveConfirm('Primos'));
    await screen.answerPin();
    await screen.until(
      () =>
          screen.shows(es.groupsOfflineTitle) ||
          screen.phone.told.groups.length == 1,
    );
    expect(screen.shows(es.groupsOfflineTitle), isFalse);
    expect(screen.phone.told.groups, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  /// «Casa» open and «Primos», whose key is taken away: [key] puts it back.
  Future<(_Screen, void Function())> withBroken(WidgetTester tester) async {
    late String name;
    late String value;
    final screen = await open(
      tester,
      before: (phone) async {
        final casa = phone.openId;
        await primos(phone);
        final cousins = phone.openId;
        expect(await phone.actions.switchTo(casa), GroupResult.done);
        await phone.quiet();
        name = 'families.$cousins.family.localKey';
        value = phone.stores.secrets.values.remove(name)!;
        expect(await phone.actions.switchTo(cousins), GroupResult.broken);
        await phone.quiet();
      },
    );
    return (screen, () => screen.phone.stores.secrets.values[name] = value);
  }

  Future<void> detailOfPrimos(_Screen screen) async {
    await settings(screen);
    await screen.tapText(es.groupsManageTitle);
    await screen.tapText('Primos');
  }

  testWidgets('one that does not open says what can be done, and looking for '
      'it again deletes nothing', (tester) async {
    final (screen, giveBack) = await withBroken(tester);
    await detailOfPrimos(screen);
    expect(screen.shows(es.groupsOpenThis), isFalse);
    expect(screen.shows(es.groupsStopSync), isFalse);
    await screen.tapText(es.groupsSeeProblem);
    expect(screen.shows(es.groupsBrokenTitle('Primos')), isTrue);
    expect(screen.shows(es.groupsBrokenBody), isTrue);
    await screen.tapText(es.groupsBrokenRecover);
    expect(screen.shows(es.groupsRecoverNothingReplaced), isTrue);
    expect(screen.shows(es.groupsRecoverStep3('Primos')), isTrue);
    await screen.tapText(es.actionClose);

    await screen.tapText(es.groupsSearchAgain);
    await screen.until(() => screen.shows(es.groupsStillBroken));
    expect(screen.shows(es.groupsBrokenTitle('Primos')), isTrue);
    expect(screen.phone.told.groups, hasLength(2));

    giveBack();
    await screen.tapText(es.groupsSearchAgain);
    await screen.until(() => screen.shows(es.groupsSearched));
    expect(screen.shows(es.groupsBrokenTitle('Primos')), isFalse);
    expect(screen.shows(es.groupsOpenThis), isTrue);
    expect(screen.phone.told.groups.last.broken, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('choosing in the selector one that does not open shows what can '
      'be done, and «Try again» opens it', (tester) async {
    final (screen, giveBack) = await withBroken(tester);
    await tester.tap(
      find.descendant(
        of: find.byType(GroupNameButton),
        matching: find.text('Casa'),
      ),
    );
    await screen.settle();
    await screen.tapText('Primos');
    await screen.until(() => screen.shows(es.groupsBrokenTitle('Primos')));
    expect(screen.phone.told.openId, isNot(screen.phone.told.groups.last.id));
    giveBack();
    await screen.tapText(es.lockRetry);
    await screen.until(() => screen.shows('Nora'));
    expect(screen.shows(es.groupsBrokenTitle('Primos')), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('before offering to remove one that does not open it is tried '
      'again, and if it opens nothing is removed', (tester) async {
    final (screen, giveBack) = await withBroken(tester);
    await detailOfPrimos(screen);
    giveBack();
    await screen.tapText(es.groupsRemoveRow);
    await screen.until(() => screen.shows(es.groupsOpensAgain('Primos')));
    expect(screen.shows(es.groupsRemoveConfirm('Primos')), isFalse);
    expect(screen.shows(es.groupsOpenThis), isTrue);
    expect(screen.phone.told.groups, hasLength(2));
    expect(tester.takeException(), isNull);
  });

  Future<void> brokenFromSelector(_Screen screen, String open) async {
    await screen.tester.tap(
      find.descendant(
        of: find.byType(GroupNameButton),
        matching: find.text(open),
      ),
    );
    await screen.settle();
    await screen.tapText('Primos');
    await screen.until(() => screen.shows(es.groupsBrokenTitle('Primos')));
  }

  testWidgets('the screen of one that does not open removes that group, never '
      'everything', (tester) async {
    // Three, so that after removing there are still several.
    final screen = await open(
      tester,
      before: (phone) async {
        await primos(phone);
        final cousins = phone.openId;
        await phone.addGroup('Amigos');
        await phone.quiet();
        phone.stores.secrets.values.remove('families.$cousins.family.localKey');
        expect(await phone.actions.switchTo(cousins), GroupResult.broken);
        await phone.quiet();
      },
    );
    await brokenFromSelector(screen, 'Amigos');
    expect(screen.shows(es.eraseAllTitle), isFalse);
    await screen.tapText(es.groupsRemoveRow);
    await screen.until(() => screen.shows(es.groupsRemoveConfirm('Primos')));
    await screen.tapText(es.groupsRemoveConfirm('Primos'));
    expect(find.byType(PinVerifyScreen), findsOneWidget);
    expect(screen.phone.told.groups, hasLength(3), reason: 'not before');
    await screen.answerPin();
    await screen.until(() => screen.phone.told.groups.length == 2);
    expect(screen.shows(es.groupsBrokenTitle('Primos')), isFalse);
    expect(find.byType(GroupNameButton), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('removing from its screen one that opens again removes nothing '
      'and leaves the screen', (tester) async {
    final (screen, giveBack) = await withBroken(tester);
    await brokenFromSelector(screen, 'Casa');
    giveBack();
    await screen.tapText(es.groupsRemoveRow);
    await screen.until(() => screen.shows(es.groupsOpensAgain('Primos')));
    expect(screen.shows(es.groupsBrokenTitle('Primos')), isFalse);
    expect(screen.shows(es.groupsRemoveConfirm('Primos')), isFalse);
    expect(screen.phone.told.groups, hasLength(2));
    expect(tester.takeException(), isNull);
  });

  for (final size in const [Size(915, 412), Size(800, 360)]) {
    testWidgets(
      'in landscape ${size.width.toInt()}×${size.height.toInt()} with '
      'text twice as big, «Try again» shows without scrolling',
      (tester) async {
        final (screen, _) = await withBroken(tester);
        await brokenFromSelector(screen, 'Casa');
        tester.view.physicalSize = size;
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        await screen.settle();
        final retry = tester.getRect(
          find.widgetWithText(FilledButton, es.lockRetry),
        );
        expect(retry.bottom, lessThanOrEqualTo(size.height), reason: '$retry');
        expect(retry.top, greaterThanOrEqualTo(0), reason: '$retry');
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('one that only the index has wrong is found again before '
      'offering to remove it', (tester) async {
    final screen = await open(
      tester,
      before: (phone) async {
        final casa = phone.openId;
        await primos(phone);
        final cousins = phone.openId;
        expect(await phone.actions.switchTo(casa), GroupResult.done);
        await phone.quiet();
        await misname(phone, cousins);
        expect(await phone.actions.switchTo(cousins), GroupResult.broken);
        await phone.quiet();
      },
    );
    await detailOfPrimos(screen);
    await screen.tapText(es.groupsRemoveRow);
    await screen.until(
      () =>
          screen.shows(es.groupsOpensAgain('Primos')) ||
          screen.shows(es.groupsRemoveConfirm('Primos')),
    );
    expect(screen.shows(es.groupsRemoveConfirm('Primos')), isFalse);
    expect(screen.shows(es.groupsOpenThis), isTrue);
    expect(screen.phone.told.groups, hasLength(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('one that opens again between the warning and the PIN is not '
      'erased', (tester) async {
    final (screen, giveBack) = await withBroken(tester);
    await brokenFromSelector(screen, 'Casa');
    await screen.tapText(es.groupsRemoveRow);
    await screen.until(() => screen.shows(es.groupsRemoveConfirm('Primos')));
    await screen.tapText(es.groupsRemoveConfirm('Primos'));
    expect(find.byType(PinVerifyScreen), findsOneWidget);
    giveBack();
    await screen.answerPin();
    await screen.until(
      () =>
          screen.shows(es.groupsOpensAgain('Primos')) ||
          screen.phone.told.groups.length == 1,
    );
    expect(screen.phone.told.groups, hasLength(2));
    expect(screen.shows(es.groupsOpensAgain('Primos')), isTrue);
    expect(screen.shows(es.groupsBrokenTitle('Primos')), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('with very large text the person header takes no extra line', (
    tester,
  ) async {
    final screen = await open(tester, before: primos);
    Future<void> person() async {
      await screen.tapText('Nora');
      await screen.until(
        () => find.byType(PersonListScreen).evaluate().isNotEmpty,
      );
    }

    await person();
    expect(find.byType(GroupNameLabel), findsOneWidget);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    await screen.settle();
    expect(find.byType(GroupNameLabel), findsNothing);
    // Where «People» was: beside the way back.
    expect(
      find.descendant(
        of: find.byType(PersonListScreen),
        matching: find.text('Primos'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('data of nobody closes the way to another group, and says that '
      'this one goes on', (tester) async {
    final screen = await open(
      tester,
      // An update from a version without index, with a document of nobody.
      stored: (stores) {
        stores.files.files
          ..removeWhere((name, _) => name.startsWith('family.index'))
          ..['generation.$kWorkspaceId.family.doc'] = Uint8List(3);
        stores.secrets.values.removeWhere(
          (name, _) => name.startsWith('family.index'),
        );
      },
    );
    await settings(screen);
    await screen.tapText(es.groupsAddTitle);
    await screen.tapText(es.groupsCreateEmpty);
    expect(screen.shows(es.groupsNameBothTitle), isFalse);
    expect(screen.shows(es.groupsAddBlockedTitle), isTrue);
    await screen.tapText(es.actionClose);
    expect(screen.phone.people, {'Aritz'});
    expect(tester.takeException(), isNull);
  });

  testWidgets('without the PIN nothing is removed', (tester) async {
    final screen = await open(tester, before: primos);
    await settings(screen);
    await screen.tapText(es.groupsManageTitle);
    await screen.tapText('Casa');
    await screen.tapText(es.groupsRemoveRow);
    await screen.tapText(es.groupsRemoveConfirm('Casa'));
    expect(find.byType(PinVerifyScreen), findsOneWidget);
    expect(await tester.binding.handlePopRoute(), isTrue);
    await screen.settle();
    expect(find.byType(PinVerifyScreen), findsNothing);
    expect(screen.phone.told.groups, hasLength(2));
    expect(screen.phone.told.groups.any((g) => g.leaving), isFalse);
  });

  group('a copy from outside', () {
    /// A copy of the open list, made by it.
    Future<List<int>> copyOf(PhoneHarness phone) =>
        phone.family.read(shareServiceProvider).buildEnvelope();

    testWidgets('asks, and goes to the group that was confirmed', (
      tester,
    ) async {
      late List<int> copy;
      final screen = await open(
        tester,
        before: (phone) async {
          await phone.addPerson('Leo');
          copy = await copyOf(phone);
          await phone.controller.deleteRecipient('Leo');
          await primos(phone);
        },
      );
      final phone = screen.phone;
      final cousins = phone.openId;
      Future<void> send() async {
        await tester.runAsync(() async {
          unawaited(phone.exchange.receive!(Uint8List.fromList(copy)));
        });
        await screen.settle();
      }

      await send();
      expect(screen.shows(es.groupsImportTitle), isTrue);
      expect(screen.shows(es.groupsImportNotOpen('Casa')), isTrue);
      // Cancelled: nothing has moved.
      await screen.tapText(es.actionCancel);
      expect(phone.openId, cousins);
      expect(phone.people, {'Nora'});

      await send();
      await screen.tapText(es.groupsImportConfirm('Casa'));
      await screen.until(() => screen.shows(es.incomingTitle));
      expect(phone.openId, isNot(cousins));
      expect(phone.people, isNot(contains('Nora')));
      expect(tester.takeException(), isNull);
    });

    testWidgets('is asked over «moved to another phone»', (tester) async {
      late List<int> copy;
      final screen = await open(
        tester,
        worker: GroupsWorker(),
        before: (phone) async {
          await phone.addPerson('Leo');
          copy = await copyOf(phone);
          await phone.controller.deleteRecipient('Leo');
          await primos(phone);
          await phone.connect();
        },
      );
      final phone = screen.phone;
      final cousins = phone.openId;
      await tester.runAsync(() async {
        await phone.family.read(familyStoreProvider).markTransferred();
        await phone.family.read(recoveryApplicationProvider.notifier).refresh();
      });
      await screen.until(
        () => find.byType(TransferredScreen).evaluate().isNotEmpty,
      );
      await tester.runAsync(() async {
        unawaited(phone.exchange.receive!(Uint8List.fromList(copy)));
      });
      await screen.settle();
      expect(find.text(es.groupsImportTitle).hitTestable(), findsOneWidget);
      await screen.tapText(es.groupsImportConfirm('Casa'));
      await screen.until(() => screen.shows(es.incomingTitle));
      expect(phone.openId, isNot(cousins));
      expect(phone.people, isNot(contains('Nora')));
      expect(tester.takeException(), isNull);
    });

    testWidgets('two at once are asked about one after the other', (
      tester,
    ) async {
      late List<int> copy;
      final screen = await open(
        tester,
        before: (phone) async {
          copy = await copyOf(phone);
          await primos(phone);
        },
      );
      await tester.runAsync(() async {
        for (var i = 0; i < 2; i++) {
          await screen.phone.exchange.receive!(Uint8List.fromList(copy));
        }
      });
      for (var i = 0; i < 2; i++) {
        await screen.until(() => screen.shows(es.groupsImportTitle));
        await screen.tapText(es.actionCancel);
        await screen.settle();
      }
      expect(screen.shows(es.groupsImportTitle), isFalse);
      expect(screen.phone.people, {'Nora'});
      expect(tester.takeException(), isNull);
    });

    testWidgets('of no group is refused, and waits until nothing is open', (
      tester,
    ) async {
      late List<int> copy;
      final screen = await open(
        tester,
        before: (phone) async {
          await primos(phone);
          final other = PhoneHarness();
          await other.firstGroup();
          copy = await copyOf(other);
          await other.kill();
        },
      );
      final phone = screen.phone;
      await tester.tap(find.byType(AddGiftButton));
      await screen.settle();
      expect(find.byType(GiftEditorScreen), findsOneWidget);
      await tester.runAsync(() async {
        unawaited(phone.exchange.receive!(Uint8List.fromList(copy)));
      });
      await screen.settle();
      expect(screen.shows(es.groupsImportNoneTitle), isFalse);
      expect(find.byType(GiftEditorScreen), findsOneWidget);
      await tester.binding.handlePopRoute();
      await screen.until(() => screen.shows(es.groupsImportNoneTitle));
      await screen.tapText(es.actionClose);
      expect(phone.people, {'Nora'});
      expect(phone.outsideEvents.length, lessThanOrEqualTo(1));
    });
  });

  group('an invitation', () {
    /// With the origin of the app, that its links have to carry.
    List<Override> withLinks(GroupsWorker worker) => [
      ...worker.overrides,
      pairingV2AvailableProvider.overrideWithValue(true),
    ];

    /// The other phone, with its invitation, as a link gives it.
    Future<(HostPhone, String)> invited(
      WidgetTester tester,
      GroupsWorker worker,
    ) async => (await tester.runAsync(() async {
      final host = await HostPhone.start(worker);
      final link = 'https://gifthuddle.app/i#${await host.invite()}';
      worker.requests.clear();
      return (host, link);
    }))!;

    /// What is asked by who is invited.
    Iterable<String> asked(GroupsWorker worker) => [
      for (final r in worker.requests)
        if (r.path.startsWith('/v2/invites/')) '${r.method} ${r.path}',
    ];

    testWidgets('with the app locked waits for the PIN and asks first; then '
        'the group is added, named and opened', (tester) async {
      final worker = GroupsWorker();
      final (host, link) = await invited(tester, worker);
      final screen = await open(
        tester,
        worker: worker,
        overrides: withLinks(worker),
      );
      await tester.runAsync(() async => unawaited(screen.phone.lockAgain()));
      await screen.until(() => screen.phone.gate == LockGateContent.locked);
      screen.phone.links.controller.add(link);
      await screen.settle();
      expect(find.byType(JoinInviteScreen), findsNothing);
      await tester.runAsync(
        () async => unawaited(
          screen.phone.installation
              .read(lockControllerProvider.notifier)
              .unlock(kHarnessPin),
        ),
      );
      await screen.until(
        () => find.byType(JoinInviteScreen).evaluate().isNotEmpty,
        reason: 'the invitation',
      );
      expect(screen.shows(es.groupJoinInvitedTitle), isTrue);
      expect(screen.shows(es.groupJoinInvitedBody), isTrue);
      expect(asked(worker), isEmpty);

      await screen.tapText(es.joinInviteAsk);
      await screen.until(() => screen.shows(es.pairingV2Match));
      expect(screen.phone.people, {'Aritz'});
      await screen.tapText(es.pairingV2Match);
      await tester.runAsync(
        () async => unawaited(host.compares().then((_) => host.approve())),
      );
      await screen.until(() => screen.shows(es.groupsJoinedTitle));
      await tester.enterText(
        find.byKey(const ValueKey('groups-current-name')),
        'Casa',
      );
      await tester.enterText(
        find.byKey(const ValueKey('groups-new-name')),
        'Primos',
      );
      await screen.settle(5);
      await screen.tapText(es.groupsSaveAndOpen);
      await screen.until(() => screen.shows('Nora'), reason: 'the new group');
      expect(find.byType(JoinInviteScreen), findsNothing);
      expect(screen.phone.told.groups.map((g) => g.name), ['Casa', 'Primos']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('read with the camera from a phone with a group, adds it '
        'apart', (tester) async {
      final worker = GroupsWorker();
      final (host, link) = await invited(tester, worker);
      late ValueChanged<String> scan;
      final screen = await open(
        tester,
        before: primos,
        worker: worker,
        overrides: [
          ...withLinks(worker),
          scannerBuilderProvider.overrideWithValue((context, onCode) {
            scan = onCode;
            return const SizedBox.expand();
          }),
        ],
      );
      await screen.tapText('Primos');
      await screen.tapText(es.groupsJoin);
      await screen.tapText(es.devicesScanTitle);
      await screen.until(
        () => find.byType(JoinQrScreen).evaluate().isNotEmpty,
        reason: 'the camera',
      );
      expect(screen.shows(es.groupJoinSheetHint), isTrue);
      await tester.enterText(find.byType(TextField), 'Pixel');
      scan(link);
      await screen.until(
        () => screen.shows(es.pairingV2Match),
        reason: 'the code to compare',
      );
      expect(screen.shows(es.groupReconnectOther), isFalse);
      expect(screen.phone.people, {'Nora'});
      await screen.tapText(es.pairingV2Match);
      await tester.runAsync(
        () async => unawaited(host.compares().then((_) => host.approve())),
      );
      await screen.until(() => screen.shows(es.groupsJoinedTitle));
      expect(tester.takeException(), isNull);
    });

    testWidgets('halfway, its screen can be left and come back to', (
      tester,
    ) async {
      final worker = GroupsWorker();
      final (_, link) = await invited(tester, worker);
      final (_, other) = await invited(tester, worker);
      final screen = await open(
        tester,
        before: primos,
        worker: worker,
        overrides: withLinks(worker),
      );
      screen.phone.links.controller.add(link);
      await screen.until(() => screen.shows(es.groupJoinInvitedTitle));
      await screen.tapText(es.joinInviteAsk);
      await screen.until(() => screen.shows(es.pairingV2Match));
      await tester.binding.handlePopRoute();
      await screen.settle();
      expect(find.byType(JoinInviteScreen), findsNothing);
      await screen.tapText('Primos');
      await screen.tapText(es.groupsJoin);
      await screen.until(() => screen.shows(es.pairingV2Match));
      await tester.binding.handlePopRoute();
      await screen.settle();
      // Another invitation does not take its place.
      worker.requests.clear();
      screen.phone.links.controller.add(other);
      await screen.until(() => screen.shows(es.groupJoinOneAtATime));
      expect(
        asked(worker).where((r) => r.contains(other.split('#').last)),
        isEmpty,
      );
      await screen.tapText(es.pairingV2NoMatch);
      await screen.until(() => screen.shows(es.pairingV2GuestCancelled));
      expect(screen.phone.told.reserved, 0);
      expect(screen.phone.people, {'Nora'});
      expect(tester.takeException(), isNull);
    });

    /// A phone that was closed waiting for the code: it says so once open.
    Future<_Screen> halfway(
      WidgetTester tester, {
      bool connected = false,
    }) async {
      final worker = GroupsWorker();
      final (_, link) = await invited(tester, worker);
      final screen = await open(
        tester,
        worker: worker,
        overrides: withLinks(worker),
        before: (phone) async {
          if (connected) await phone.connect();
          await phone.ask(link.split('#').last);
          phone.join.unwatch();
        },
      );
      await screen.until(() => screen.shows(es.groupJoinHalfwayNotice));
      return screen;
    }

    for (final (label, size, scale) in const [
      ('a phone', Size(420, 900), 1.0),
      ('320 dp with text at 2x', Size(320, 640), 2.0),
      ('landscape with text at 2x', Size(844, 390), 2.0),
      ('a small landscape with text at 2x', Size(640, 360), 2.0),
    ]) {
      testWidgets('the notice of a code left to compare covers no button, on '
          '$label', (tester) async {
        final screen = await halfway(tester);
        tester.view.physicalSize = size;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        await screen.settle();
        expect(tester.takeException(), isNull);
        // The app has the room below it: nothing of it is under the notice.
        final notice = find.text(es.groupJoinHalfwayNotice);
        final below = tester.getRect(find.byType(Navigator).first).top;
        final box = find.ancestor(of: notice, matching: find.byType(Material));
        expect(below, greaterThanOrEqualTo(tester.getRect(box.first).bottom));
        expect(find.text(es.groupJoinContinue).hitTestable(), findsOneWidget);

        await screen.tapText(es.navSettings);
        final erase = find.text(es.eraseAllTitle);
        await tester.ensureVisible(erase);
        await screen.settle();
        expect(erase.hitTestable(), findsOneWidget);
        await tester.tap(erase);
        await screen.settle();
        expect(find.text(es.eraseAllConfirmTitle), findsOneWidget);
        await screen.tapText(es.actionCancel);
        expect(tester.takeException(), isNull);

        // It is still there, and takes to the code.
        await screen.tapText(es.groupJoinContinue);
        await screen.until(
          () => find.byType(JoinInviteScreen).evaluate().isNotEmpty,
        );
        expect(notice, findsNothing);
        expect(tester.takeException(), isNull);
      });
    }

    /// What a screen reader goes through, in its order.
    List<String> read(WidgetTester tester) => [
      for (final node in tester.semantics.simulatedAccessibilityTraversal())
        node.getSemanticsData().label,
    ];

    testWidgets('a screen reader reads the notice first, once, and its button '
        'takes to the code', (tester) async {
      final semantics = tester.ensureSemantics();
      final screen = await halfway(tester);
      final notice = find.semantics.byLabel(es.groupJoinHalfwayNotice);
      final action = find.semantics.byLabel(es.groupJoinContinue);
      expect(read(tester).take(2), [
        es.groupJoinHalfwayNotice,
        es.groupJoinContinue,
      ]);
      // The screen below is read after it.
      expect(read(tester), contains(es.navSettings));
      expect(notice, findsOne);
      expect(notice.evaluate().single, containsSemantics(isLiveRegion: true));
      expect(
        action.evaluate().single,
        containsSemantics(
          isButton: true,
          isEnabled: true,
          isFocusable: true,
          hasTapAction: true,
        ),
      );
      // The same node with the same words: nothing is announced again.
      final announced = notice.evaluate().single.id;
      await screen.tapText(es.navSettings);
      expect(notice.evaluate().single.id, announced, reason: 'another screen');
      // Turned round, with other letters: the button goes beside or below.
      for (final (size, scale) in const [
        (Size(844, 390), 1.0),
        (Size(320, 640), 2.0),
        (Size(420, 900), 1.0),
      ]) {
        tester.view.physicalSize = size;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        await screen.settle();
        expect(
          notice.evaluate().single.id,
          announced,
          reason: '$size at $scale',
        );
      }
      expect(
        read(tester).where((label) => label == es.groupJoinHalfwayNotice),
        hasLength(1),
      );

      tester.semantics.tap(action);
      await screen.until(
        () => find.byType(JoinInviteScreen).evaluate().isNotEmpty,
      );
      expect(notice, findsNothing);
      expect(tester.takeException(), isNull);
      semantics.dispose();
    });

    for (final sheet in [false, true]) {
      testWidgets('with a ${sheet ? 'sheet' : 'dialog'} open the notice is '
          'still read and tapped, and what is behind it is not', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        final screen = await halfway(tester);
        await screen.tapText(es.navSettings);
        expect(read(tester), contains(es.navPeople));
        final below = tester.element(find.byType(Scaffold).first);
        unawaited(
          sheet
              ? showModalBottomSheet<void>(
                  context: below,
                  useRootNavigator: true,
                  builder: (_) => const Text('open on top'),
                )
              : showDialog<void>(
                  context: below,
                  builder: (_) => const Dialog(child: Text('open on top')),
                ),
        );
        await screen.settle();
        final labels = read(tester);
        expect(labels.take(2), [
          es.groupJoinHalfwayNotice,
          es.groupJoinContinue,
        ]);
        expect(labels, contains('open on top'));
        for (final behind in [es.navPeople, es.navSettings]) {
          expect(labels, isNot(contains(behind)));
        }
        // Seen and touched: the veil does not reach it.
        expect(find.text(es.groupJoinContinue).hitTestable(), findsOneWidget);
        tester.semantics.tap(find.semantics.byLabel(es.groupJoinContinue));
        await screen.until(
          () => find.byType(JoinInviteScreen).evaluate().isNotEmpty,
        );
        expect(tester.takeException(), isNull);
        semantics.dispose();
      });
    }

    for (final (label, size) in const [
      ('a phone', Size(420, 900)),
      ('a tablet', Size(1280, 800)),
    ]) {
      testWidgets('with a keyboard the button of the notice is reached with '
          'Tab, on $label', (tester) async {
        final screen = await halfway(tester);
        tester.view.physicalSize = size;
        await screen.settle();
        final button = find.widgetWithText(TextButton, es.groupJoinContinue);
        bool focused() {
          final context = FocusManager.instance.primaryFocus?.context;
          if (context == null) return false;
          return find
              .descendant(
                of: button,
                matching: find.byElementPredicate((e) => e == context),
              )
              .evaluate()
              .isNotEmpty;
        }

        final visited = <String>[];
        for (var i = 0; i < 60 && !focused(); i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await screen.settle(2);
          visited.add('${FocusManager.instance.primaryFocus}');
        }
        expect(focused(), isTrue, reason: visited.join('\n'));
        // On it goes to the screen, and back from there.
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await screen.settle(2);
        expect(focused(), isFalse);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await screen.settle(2);
        expect(focused(), isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await screen.until(
          () => find.byType(JoinInviteScreen).evaluate().isNotEmpty,
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('the notice of a code left to compare is not over the lock, '
        'and goes once the code is compared', (tester) async {
      final screen = await halfway(tester);
      await tester.runAsync(() async => unawaited(screen.phone.lockAgain()));
      await screen.until(() => screen.phone.gate == LockGateContent.locked);
      expect(screen.shows(es.groupJoinHalfwayNotice), isFalse);
      await tester.runAsync(
        () async => unawaited(
          screen.phone.installation
              .read(lockControllerProvider.notifier)
              .unlock(kHarnessPin),
        ),
      );
      await screen.until(() => screen.shows(es.groupJoinHalfwayNotice));
      await screen.until(
        () => screen.phone.joining.phase == GroupJoinPhase.compare,
      );
      expect(screen.shows(es.groupJoinHalfwayNotice), isTrue);
      await tester.runAsync(() async => screen.phone.join.confirmCode());
      await screen.until(() => !screen.shows(es.groupJoinHalfwayNotice));
      expect(tester.takeException(), isNull);
    });

    testWidgets('the notice of a code left to compare goes with «Erase '
        'everything»', (tester) async {
      final screen = await halfway(tester);
      await tester.runAsync(
        () async =>
            unawaited(screen.phone.family.read(eraseAllProvider).eraseLocal()),
      );
      await screen.until(
        () => find.byType(OnboardingScreen).evaluate().isNotEmpty,
      );
      expect(screen.shows(es.groupJoinHalfwayNotice), isFalse);
      expect(tester.takeException(), isNull);
    });

    Future<void> lock(WidgetTester tester, _Screen screen) async {
      await tester.runAsync(() async => unawaited(screen.phone.lockAgain()));
      await screen.until(() => screen.phone.gate == LockGateContent.locked);
    }

    Future<void> unlock(WidgetTester tester, _Screen screen) async {
      await tester.runAsync(
        () async => unawaited(
          screen.phone.installation
              .read(lockControllerProvider.notifier)
              .unlock(kHarnessPin),
        ),
      );
      await screen.until(() => screen.phone.gate == LockGateContent.none);
    }

    testWidgets('with the app locked a keyboard does nothing behind the PIN', (
      tester,
    ) async {
      final screen = await halfway(tester);
      await tester.tap(find.byType(AddGiftButton));
      await screen.settle();
      final title = find.byType(EditableText).first;
      await tester.enterText(title, 'libro');
      await screen.settle(5);
      final node = tester.widget<EditableText>(title).focusNode;
      expect(node.hasFocus, isTrue);

      await lock(tester, screen);
      expect(tester.testTextInput.hasAnyClients, isFalse);
      final app = screen.phone.family
          .read(rootNavigationProvider)
          .key
          .currentContext;
      for (var i = 0; i < 20; i++) {
        var behind = false;
        FocusManager.instance.primaryFocus?.context?.visitAncestorElements((e) {
          behind = identical(e, app);
          return !behind;
        });
        expect(behind, isFalse, reason: 'Tab $i');
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await screen.settle(1);
      }

      await unlock(tester, screen);
      expect(find.text('libro'), findsOneWidget);
      expect(node.hasFocus, isTrue);
      expect(tester.testTextInput.hasAnyClients, isTrue);
      await tester.enterText(title, 'libro grande');
      await screen.settle(5);
      expect(find.text('libro grande'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the iOS privacy cover returns focus to the gift editor', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final screen = await halfway(tester);
      await tester.tap(find.byType(AddGiftButton));
      await screen.settle();
      final title = find.byType(EditableText).first;
      await tester.enterText(title, 'libro');
      await screen.settle(5);
      final node = tester.widget<EditableText>(title).focusNode;
      expect(node.hasFocus, isTrue);
      try {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await screen.settle(5);
        expect(node.hasFocus, isFalse);
        expect(tester.testTextInput.hasAnyClients, isFalse);
      } finally {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      }
      await screen.settle();
      expect(node.hasFocus, isTrue);
      expect(tester.testTextInput.hasAnyClients, isTrue);
    });

    testWidgets('the notice of a code left to compare is not over «moved to '
        'another phone»', (tester) async {
      final screen = await halfway(tester, connected: true);
      await tester.runAsync(() async {
        await screen.phone.family.read(familyStoreProvider).markTransferred();
        await screen.phone.family
            .read(recoveryApplicationProvider.notifier)
            .refresh();
      });
      await screen.until(
        () => find.byType(TransferredScreen).evaluate().isNotEmpty,
      );
      expect(screen.shows(es.groupJoinHalfwayNotice), isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('opened while one of the four is being removed, nobody has '
        'asked for it: nothing is answered and its form waits', (tester) async {
      final worker = GroupsWorker();
      final (_, link) = await invited(tester, worker);
      final screen = await open(
        tester,
        worker: worker,
        overrides: withLinks(worker),
        before: (phone) async {
          await primos(phone);
          await phone.addGroup('Trabajo');
          await phone.addGroup('Amigos');
        },
      );
      expect(screen.phone.told.groups, hasLength(4));
      final id = screen.phone.told.groups[1].id;
      await tester.runAsync(
        () async => unawaited(screen.phone.actions.remove(id)),
      );
      screen.phone.links.controller.add(link);
      await screen.until(() => screen.phone.told.groups.length == 3);
      await screen.until(() => screen.shows(es.joinInviteAsk));
      expect(asked(worker).where((r) => r.startsWith('POST')), isEmpty);
      expect(screen.phone.told.reserved, 0);

      await screen.tapText(es.joinInviteAsk);
      await screen.until(() => screen.shows(es.pairingV2Match));
      expect(asked(worker).where((r) => r.endsWith('/answer')), hasLength(1));
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'opened while the open one is being removed and the server does '
      'not answer, the notice of the removal still closes',
      (tester) async {
        final worker = GroupsWorker();
        final (_, link) = await invited(tester, worker);
        final screen = await open(
          tester,
          worker: worker,
          overrides: withLinks(worker),
          before: (phone) async {
            await primos(phone);
            await phone.connect();
          },
        );
        await settings(screen);
        await screen.tapText(es.groupsManageTitle);
        await screen.tapText('Primos');
        worker
          ..hold = Completer<void>()
          ..holdRequests = true
          ..waiting = 0;
        await screen.tapText(es.groupsRemoveRow);
        await screen.tapText(es.groupsRemoveConfirm('Primos'));
        await screen.answerPin();
        await screen.until(
          () => worker.waiting > 0 && screen.shows(es.groupsRemoving('Primos')),
        );
        screen.phone.links.controller.add(link);
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }

        worker
          ..offline = true
          ..release();
        await screen.until(() => !screen.shows(es.groupsRemoving('Primos')));
        worker.offline = false;
        // The invitation was not lost, and what has to be decided is under it.
        await screen.until(() => screen.shows(es.joinInviteAsk));
        await tester.binding.handlePopRoute();
        await screen.until(() => screen.shows(es.groupsOfflineTitle));
        await screen.tapText(es.groupsOfflineLater);
        expect(screen.phone.told.groups, hasLength(2));
        expect(screen.phone.people, {'Nora'}, reason: 'it is still whole');
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('of a group that is here offers to open it', (tester) async {
      final worker = GroupsWorker();
      late HostPhone host;
      final screen = await open(
        tester,
        worker: worker,
        overrides: withLinks(worker),
        before: (phone) async {
          host = await HostPhone.start(worker);
          final casa = phone.openId;
          await phone.look(await phone.joinFrom(host, name: 'Primos'));
          phone.join.unwatch();
          final sync = phone.family.read(syncControllerProvider.notifier);
          await sync.acceptSurpriseMigrationNotice();
          await sync.syncNow();
          await phone.look(casa);
        },
      );
      expect(screen.phone.people, {'Aritz'});
      final invite = await tester.runAsync(host.invite);
      screen.phone.links.controller.add('https://gifthuddle.app/i#$invite');
      await screen.until(() => screen.shows(es.groupJoinInvitedTitle));
      await screen.tapText(es.joinInviteAsk);
      await screen.until(() => screen.shows(es.groupJoinKnown));
      expect(screen.shows(es.groupReconnectTitle), isFalse);
      await screen.tapText(es.groupsOpenNamed('Primos'));
      await screen.until(() => screen.shows('Nora'), reason: 'it opens');
      expect(find.byType(JoinInviteScreen), findsNothing);
      expect(screen.phone.told.groups, hasLength(2));
      // Again, now with it open and in step.
      final again = await tester.runAsync(host.invite);
      screen.phone.links.controller.add('https://gifthuddle.app/i#$again');
      await screen.until(() => screen.shows(es.groupJoinInvitedTitle));
      await screen.tapText(es.joinInviteAsk);
      await screen.until(() => screen.shows(es.groupJoinKnown));
      await screen.settle();
      expect(screen.shows(es.groupsOpenNamed('Primos')), isTrue);
      expect(screen.shows(es.groupReconnectTitle), isFalse);
      expect(tester.takeException(), isNull);
    });

    /// Two groups, «Casa» open with a gift half written, and a link of the
    /// other one arriving from outside.
    Future<_Screen> writing(WidgetTester tester) async {
      final worker = GroupsWorker();
      late HostPhone host;
      final screen = await open(
        tester,
        worker: worker,
        overrides: withLinks(worker),
        before: (phone) async {
          host = await HostPhone.start(worker);
          final casa = phone.openId;
          await phone.look(await phone.joinFrom(host, name: 'Primos'));
          phone.join.unwatch();
          final sync = phone.family.read(syncControllerProvider.notifier);
          await sync.acceptSurpriseMigrationNotice();
          await sync.syncNow();
          await phone.look(casa);
        },
      );
      await tester.tap(find.byType(AddGiftButton));
      await screen.settle();
      await tester.enterText(find.byType(EditableText).first, 'Cometa');
      await screen.settle(5);
      final invite = await tester.runAsync(host.invite);
      screen.phone.links.controller.add('https://gifthuddle.app/i#$invite');
      await screen.until(() => screen.shows(es.inviteUnsavedTitle));
      expect(find.byType(JoinInviteScreen), findsNothing);
      return screen;
    }

    Iterable<String> titles(_Screen screen) => [
      for (final gift
          in screen.phone.family
                  .read(familyControllerProvider)
                  .value
                  ?.fullView
                  .allGifts ??
              const <Gift>[])
        gift.title,
    ];

    /// Accepts the invitation and opens the group it is of.
    Future<void> openPrimos(_Screen screen) async {
      await screen.until(() => screen.shows(es.groupJoinInvitedTitle));
      await screen.tapText(es.joinInviteAsk);
      await screen.until(() => screen.shows(es.groupJoinKnown));
      await screen.tapText(es.groupsOpenNamed('Primos'));
      await screen.until(() => screen.shows('Nora'), reason: 'it opens');
    }

    testWidgets('over a half written gift asks first; keeping on leaves the '
        'text and the invitation waits for the editor to close', (
      tester,
    ) async {
      final screen = await writing(tester);
      expect(screen.shows(es.inviteUnsavedBody), isTrue);
      await screen.tapText(es.giftKeepEditing);
      expect(screen.shows(es.inviteUnsavedTitle), isFalse);
      expect(find.byType(JoinInviteScreen), findsNothing);
      expect(find.text('Cometa'), findsOneWidget);
      // Opening something over the editor does not ask again.
      await screen.tapText(es.giftNoOccasion);
      expect(screen.shows(es.inviteUnsavedTitle), isFalse);
      await tester.binding.handlePopRoute();
      await screen.settle();
      await screen.tapText(es.actionSave);
      await screen.until(
        () => find.byType(JoinInviteScreen).evaluate().isNotEmpty,
        reason: 'the invitation that waited',
      );
      await openPrimos(screen);
      expect(titles(screen), isNot(contains('Cometa')));
      expect(tester.takeException(), isNull);
    });

    testWidgets('over a half written gift, saving keeps it in the group it was '
        'written in', (tester) async {
      final screen = await writing(tester);
      await screen.tapText(es.actionSave);
      await screen.until(
        () => find.byType(JoinInviteScreen).evaluate().isNotEmpty,
        reason: 'the invitation',
      );
      expect(find.byType(GiftEditorScreen), findsNothing);
      expect(titles(screen), contains('Cometa'));
      await openPrimos(screen);
      expect(titles(screen), isNot(contains('Cometa')));
      expect(tester.takeException(), isNull);
    });

    testWidgets('over a half written gift, discarding closes it and opens the '
        'invitation', (tester) async {
      final screen = await writing(tester);
      await screen.tapText(es.actionDiscard);
      await screen.until(
        () => find.byType(JoinInviteScreen).evaluate().isNotEmpty,
        reason: 'the invitation',
      );
      expect(find.byType(GiftEditorScreen), findsNothing);
      expect(titles(screen), isNot(contains('Cometa')));
      expect(tester.takeException(), isNull);
    });

    /// Whether the code of the join is what somebody sees and can touch.
    bool codeOnTop(_Screen screen) {
      final top = screen.phone.family.read(rootNavigationProvider).observer;
      final code = find.text(es.pairingV2Match).hitTestable();
      return code.evaluate().isNotEmpty &&
          identical(ModalRoute.of(code.evaluate().first), top.topRoute);
    }

    for (final (label, name) in [('open', 'Amigos'), ('other', 'Primos')]) {
      testWidgets('with four groups waits, and comes to the front once the '
          '$label one is removed', (tester) async {
        final worker = GroupsWorker();
        final (_, link) = await invited(tester, worker);
        final screen = await open(
          tester,
          worker: worker,
          overrides: withLinks(worker),
          before: (phone) async {
            await primos(phone);
            await phone.addGroup('Trabajo');
            await phone.addGroup('Amigos');
          },
        );
        expect(screen.phone.told.groups, hasLength(4));
        screen.phone.links.controller.add(link);
        // Said at once, with nothing to ask for that could not be.
        await screen.until(() => screen.shows(es.groupsLimitTitle(4)));
        expect(screen.shows(es.groupJoinInvitedTitle), isTrue);
        expect(screen.shows(es.groupsLimitHint(4)), isTrue);
        expect(screen.shows(es.joinInviteAsk), isFalse);
        expect(screen.shows(es.groupJoinAdded), isFalse);
        // The name of this phone, that the other one will see, is still asked.
        await tester.enterText(find.byType(TextField), 'Móvil de Leo');
        await screen.tapText(es.groupsManage);
        expect(screen.phone.join.waiting()?.deviceName, 'Móvil de Leo');
        await tester.tap(
          find.byKey(
            ValueKey<String>(
              'groups-manage-'
              '${screen.phone.told.groups.singleWhere((g) => g.name == name).id}',
            ),
          ),
        );
        await screen.settle();
        await screen.tapText(es.groupsRemoveRow);
        await screen.tapText(es.groupsRemoveConfirm(name));
        await screen.answerPin();
        await screen.until(
          () => screen.phone.told.groups.length == 3,
          reason: 'the removal',
        );
        // Nothing had been asked for yet: its form comes back, with the name,
        // and waits for the button.
        await screen.until(
          () => screen.shows(es.joinInviteAsk),
          reason: 'the form',
        );
        await screen.settle(60);
        expect(find.byType(JoinInviteScreen), findsOneWidget);
        expect(find.widgetWithText(TextField, 'Móvil de Leo'), findsOneWidget);
        expect(screen.phone.joining.phase, GroupJoinPhase.idle);
        expect(screen.phone.told.reserved, 0);
        await screen.tapText(es.joinInviteAsk);
        await screen.until(() => codeOnTop(screen), reason: 'the code');
        expect(screen.phone.told.reserved, 1);
        expect(
          screen.phone.told.groups
              .singleWhere((g) => g.id == screen.phone.openId)
              .name,
          name == 'Amigos' ? isNot('Amigos') : 'Amigos',
        );

        // It was once: whoever leaves it is where they were, and stays there.
        await tester.binding.handlePopRoute();
        await screen.settle(60);
        expect(find.byType(JoinInviteScreen), findsNothing);
        expect(find.byType(GroupsManageScreen), findsNothing);
        expect(find.byType(PeopleListPane).hitTestable(), findsOneWidget);
        expect(screen.phone.joining.phase, GroupJoinPhase.compare);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('with four groups, one that had been asked for goes on by '
        'itself once there is room', (tester) async {
      final worker = GroupsWorker();
      final (_, link) = await invited(tester, worker);
      late ValueChanged<String> scan;
      final screen = await open(
        tester,
        worker: worker,
        overrides: [
          ...withLinks(worker),
          scannerBuilderProvider.overrideWithValue((context, onCode) {
            scan = onCode;
            return const SizedBox.expand();
          }),
        ],
        before: (phone) async {
          await primos(phone);
          await phone.addGroup('Trabajo');
          await phone.addGroup('Amigos');
        },
      );
      // With the name written, reading the code is asking to join.
      final context = tester.element(find.byType(PeopleListPane));
      unawaited(GoRouter.of(context).push('/join'));
      await screen.until(() => find.byType(JoinQrScreen).evaluate().isNotEmpty);
      await tester.enterText(find.byType(TextField), 'Móvil de Leo');
      await screen.settle(5);
      scan(link);
      await screen.until(() => screen.shows(es.groupsLimitTitle(4)));
      final id = screen.phone.told.groups[1].id;
      await tester.runAsync(
        () async => unawaited(screen.phone.actions.remove(id)),
      );
      await screen.until(() => codeOnTop(screen), reason: 'the code');
      expect(screen.phone.told.reserved, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'with four groups, once its screen is closed it waits no more',
      (tester) async {
        final worker = GroupsWorker();
        final (_, link) = await invited(tester, worker);
        final screen = await open(
          tester,
          worker: worker,
          overrides: withLinks(worker),
          before: (phone) async {
            await primos(phone);
            await phone.addGroup('Trabajo');
            await phone.addGroup('Amigos');
          },
        );
        screen.phone.links.controller.add(link);
        await screen.until(() => screen.shows(es.groupsLimitTitle(4)));
        await tester.binding.handlePopRoute();
        await screen.settle();
        expect(find.byType(JoinInviteScreen), findsNothing);
        final id = screen.phone.told.groups[1].id;
        await tester.runAsync(
          () async => unawaited(screen.phone.actions.remove(id)),
        );
        await screen.until(() => screen.phone.told.groups.length == 3);
        await screen.settle(60);
        expect(find.byType(JoinInviteScreen), findsNothing);
        expect(screen.phone.joining.phase, GroupJoinPhase.idle);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('with four groups, an invitation of one that is here offers to '
        'open it, not the limit', (tester) async {
      final worker = GroupsWorker();
      late HostPhone host;
      final screen = await open(
        tester,
        worker: worker,
        overrides: withLinks(worker),
        before: (phone) async {
          host = await HostPhone.start(worker);
          final casa = phone.openId;
          await phone.look(await phone.joinFrom(host, name: 'Primos'));
          phone.join.unwatch();
          final sync = phone.family.read(syncControllerProvider.notifier);
          await sync.acceptSurpriseMigrationNotice();
          await sync.syncNow();
          await phone.look(casa);
          await phone.addGroup('Trabajo', currentName: 'Casa');
          await phone.addGroup('Amigos');
          await phone.look(casa);
        },
      );
      expect(screen.phone.told.groups, hasLength(4));
      final invite = await tester.runAsync(host.invite);
      screen.phone.links.controller.add('https://gifthuddle.app/i#$invite');
      await screen.until(() => screen.shows(es.groupJoinKnown));
      expect(screen.shows(es.groupsLimitTitle(4)), isFalse);
      expect(screen.shows(es.groupsOpenNamed('Primos')), isTrue);
      expect(tester.takeException(), isNull);
    });

    /// In a group of two that is not the same copy any more: the other phone
    /// took this one out of it while it was closed ([removed]), or left and
    /// came back. A new invitation has to connect them again.
    for (final (removed, isOpen, camera) in [
      (true, true, false),
      (true, false, true),
      (false, true, true),
      (false, false, false),
    ]) {
      testWidgets('connects two phones again when the other one '
          '${removed ? 'removed this one while it was closed' : 'stopped syncing and turned it on'}, '
          'with the group ${isOpen ? 'open' : 'closed'}, '
          'by ${camera ? 'QR code' : 'link'}', (tester) async {
        final worker = GroupsWorker();
        late HostPhone host;
        late String node;
        late String casa;
        late String primos;
        late ValueChanged<String> scan;
        final screen = await open(
          tester,
          worker: worker,
          overrides: [
            ...withLinks(worker),
            scannerBuilderProvider.overrideWithValue((context, onCode) {
              scan = onCode;
              return const SizedBox.expand();
            }),
          ],
          before: (phone) async {
            casa = phone.openId;
            host = await HostPhone.start(worker);
            primos = await phone.joinFrom(host, name: 'Primos');
            await phone.look(primos);
            phone.join.unwatch();
            final sync = phone.family.read(syncControllerProvider.notifier);
            await sync.acceptSurpriseMigrationNotice();
            await sync.syncNow();
            node = phone.opened.identity!.node;
            if (!isOpen) await phone.look(casa);
          },
          closed: () async {
            final sync = host.phone.container.read(
              syncControllerProvider.notifier,
            );
            await sync.syncNow();
            if (removed) {
              await sync.removeDevice(node);
            } else {
              await sync.stopSyncing();
              await sync.setEnabled(true);
            }
          },
        );
        expect(screen.phone.openId, isOpen ? primos : casa);
        final others = (await tester.runAsync(
          () async => screen.phone.bytes(
            where: (n) => !n.startsWith('families.') && !n.contains('family.i'),
          ),
        ))!;
        final link =
            'https://gifthuddle.app/i#${await tester.runAsync(host.invite)}';
        if (camera) {
          final context = tester.element(find.byType(PeopleListPane));
          unawaited(GoRouter.of(context).push('/join'));
          await screen.until(
            () => find.byType(JoinQrScreen).evaluate().isNotEmpty,
          );
          scan(link);
          await screen.until(
            () => find.byType(JoinInviteScreen).evaluate().isNotEmpty,
          );
        } else {
          screen.phone.links.controller.add(link);
          await screen.until(() => screen.shows(es.groupJoinInvitedTitle));
        }
        await screen.tapText(es.joinInviteAsk);
        await screen.until(
          () =>
              screen.shows(es.groupReconnectTitle) ||
              screen.shows(es.groupsOpenNamed('Primos')),
        );
        expect(screen.shows(es.groupReconnectTitle), isTrue);
        // Open, it has synchronized and knows that it is out or alone. Closed,
        // the last that it knows is that the other phone was there: what it
        // says has to be true also if it was removed.
        expect(screen.shows(es.groupsOpenNamed('Primos')), !isOpen);
        expect(
          find.textContaining(kLeavesShared),
          isOpen ? findsNothing : findsOneWidget,
        );
        // The one that removed it was left alone and took that copy away:
        // from here a removal cannot be told from starting again.
        expect(screen.shows(es.groupJoinKnownDisconnected), isFalse);
        await screen.tapText(es.groupReconnectTitle);
        // What a group says once, the first time that it is seen open.
        if (screen.shows(es.actionUnderstood)) {
          await screen.tapText(es.actionUnderstood);
        }
        // Without a name for this phone it is asked for first.
        if (screen.shows(es.joinInviteAsk)) {
          await screen.tapText(es.joinInviteAsk);
        }
        await screen.until(
          () => find.textContaining(es.joinConflictTitle).evaluate().isNotEmpty,
        );
        expect(screen.phone.openId, primos);
        // Once it has been opened it is known that nobody else is in its copy.
        expect(find.textContaining(kLeavesShared), findsNothing);
        await screen.tapText(es.joinReplace);
        expect(find.byType(PinVerifyScreen), findsOneWidget);
        await screen.answerPin();
        await screen.until(() => screen.shows(es.pairingV2Match));
        await screen.tapText(es.pairingV2Match);
        await tester.runAsync(
          () async => unawaited(host.compares().then((_) => host.approve())),
        );
        await screen.until(() => screen.shows(es.joinDoneTitle));
        expect(screen.phone.openId, primos);
        expect(screen.phone.told.groups.map((g) => g.id), [casa, primos]);
        expect(screen.phone.people, {'Aritz', 'Nora'});
        expect(screen.phone.opened.identity!.selfRecipientId, 'h-Nora');
        // They are in the same copy again.
        Future<void> together() async {
          await host.phone.container
              .read(familyControllerProvider.notifier)
              .upsertRecipient(
                const Recipient(
                  id: 'h-Leo',
                  name: 'Leo',
                  colorIndex: 0,
                  archived: false,
                ),
              );
          await host.phone.container
              .read(syncControllerProvider.notifier)
              .syncNow();
          await screen.phone.family
              .read(syncControllerProvider.notifier)
              .syncNow();
        }

        // Without holding up the frames, that the phone waits for.
        await tester.runAsync(() async => unawaited(together()));
        await screen.until(
          () => screen.phone.people.contains('Leo'),
          reason: '${screen.phone.family.read(syncControllerProvider)}',
        );
        expect(
          screen.phone.bytes(
            where: (n) => !n.startsWith('families.') && !n.contains('family.i'),
          ),
          others,
          reason: 'the other group',
        );
        expect(tester.takeException(), isNull);
      });
    }

    for (final isOpen in [true, false]) {
      testWidgets('with a third phone still in its copy, an invitation for '
          'another one offers to open first and says what is left, with the '
          'group ${isOpen ? 'open' : 'closed'}', (tester) async {
        final worker = GroupsWorker();
        late HostPhone host;
        late PhoneHarness third;
        late String casa;
        late String primos;
        late String theirs;
        final screen = await open(
          tester,
          worker: worker,
          overrides: withLinks(worker),
          before: (phone) async {
            casa = phone.openId;
            host = await HostPhone.start(worker);
            primos = await phone.joinFrom(host, name: 'Primos');
            await phone.look(primos);
            phone.join.unwatch();
            final sync = phone.family.read(syncControllerProvider.notifier);
            await sync.acceptSurpriseMigrationNotice();
            await sync.syncNow();
            third = PhoneHarness(familyOverrides: joiningOverrides(worker));
            await third.start();
            await third.createFamily();
            theirs = await third.joinFrom(host, name: 'Primos');
            await third.look(theirs);
            third.join.unwatch();
            final other = third.family.read(syncControllerProvider.notifier);
            await other.acceptSurpriseMigrationNotice();
            await other.syncNow();
            await sync.syncNow();
            await phone.quiet();
            if (!isOpen) await phone.look(casa);
          },
          closed: () async {
            final sync = host.phone.container.read(
              syncControllerProvider.notifier,
            );
            await sync.syncNow();
            await sync.stopSyncing();
            await sync.setEnabled(true);
            await third.family.read(syncControllerProvider.notifier).syncNow();
          },
        );
        addTearDown(() => tester.runAsync(third.kill));
        if (isOpen) {
          // It learns that the one that invites left: the third one stays.
          await tester.runAsync(
            () async => unawaited(
              screen.phone.family
                  .read(syncControllerProvider.notifier)
                  .syncNow(),
            ),
          );
          await screen.settle(60);
        }

        Future<String> copy() async => (await tester.runAsync(
          () async =>
              (await screen.phone.family
                      .read(familyStoreProvider)
                      .readSyncV2())!
                  .syncId,
        ))!;

        Future<void> invited() async {
          final link =
              'https://gifthuddle.app/i#${await tester.runAsync(host.invite)}';
          screen.phone.links.controller.add(link);
          await screen.until(() => screen.shows(es.groupJoinInvitedTitle));
          worker.requests.clear();
          await screen.tapText(es.joinInviteAsk);
          await screen.until(
            () =>
                screen.shows(es.groupReconnectTitle) ||
                screen.shows(es.groupsOpenNamed('Primos')),
          );
          await screen.settle();
          // Both ways, opening first, and what connecting would leave.
          expect(screen.shows(es.groupsOpenNamed('Primos')), isTrue);
          expect(screen.shows(es.groupReconnectTitle), isTrue);
          expect(
            tester.getTopLeft(find.text(es.groupsOpenNamed('Primos'))).dy,
            lessThan(tester.getTopLeft(find.text(es.groupReconnectTitle)).dy),
          );
          expect(find.textContaining(kLeavesShared), findsOneWidget);
          expect(find.textContaining(es.groupJoinKnownOut), findsNothing);
        }

        // Connecting is chosen: it is said again before the PIN.
        await invited();
        await screen.tapText(es.groupReconnectTitle);
        if (screen.shows(es.actionUnderstood)) {
          await screen.tapText(es.actionUnderstood);
        }
        if (screen.shows(es.joinInviteAsk)) {
          await screen.tapText(es.joinInviteAsk);
        }
        await screen.until(() => screen.shows(es.joinConflictTitle));
        expect(find.textContaining(kLeavesShared), findsOneWidget);
        expect(find.byType(PinVerifyScreen), findsNothing);
        final shared = await copy();
        await screen.tapText(es.actionCancel);
        // Back to the form, and out of it.
        Navigator.of(
          tester.element(find.byType(JoinInviteScreen)),
          rootNavigator: true,
        ).popUntil((route) => route.isFirst);
        await screen.settle();
        expect(await copy(), shared);

        // Opening changes nothing.
        await invited();
        await screen.tapText(es.groupsOpenNamed('Primos'));
        await screen.until(
          () => find.byType(JoinInviteScreen).evaluate().isEmpty,
          reason: 'it opens',
        );
        expect(screen.phone.openId, primos);
        expect(await copy(), shared);
        expect(
          worker.requests.where((r) => r.path.endsWith('/answer')),
          isEmpty,
        );
        // The third phone goes on synchronizing with this one.
        await tester.runAsync(() async {
          unawaited(() async {
            await third.family
                .read(familyControllerProvider.notifier)
                .upsertRecipient(
                  const Recipient(
                    id: 'h-Leo',
                    name: 'Leo',
                    colorIndex: 0,
                    archived: false,
                  ),
                );
            await third.family.read(syncControllerProvider.notifier).syncNow();
            await screen.phone.family
                .read(syncControllerProvider.notifier)
                .syncNow();
          }());
        });
        await screen.until(
          () => screen.phone.people.contains('Leo'),
          reason: '${screen.phone.family.read(syncControllerProvider)}',
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('of the open group, that this phone was taken out of, offers '
        'to connect it again', (tester) async {
      final worker = GroupsWorker();
      late HostPhone host;
      final screen = await open(
        tester,
        worker: worker,
        overrides: withLinks(worker),
        before: (phone) async {
          host = await HostPhone.start(worker);
          await phone.look(await phone.joinFrom(host, name: 'Primos'));
          phone.join.unwatch();
          final sync = phone.family.read(syncControllerProvider.notifier);
          await sync.acceptSurpriseMigrationNotice();
          await sync.syncNow();
          await host.phone.container
              .read(syncControllerProvider.notifier)
              .removeDevice(phone.opened.identity!.node);
          await sync.syncNow();
          await phone.quiet();
        },
      );
      await screen.until(
        () =>
            screen.phone.family.read(syncControllerProvider).phase ==
            SyncPhase.removed,
      );
      final invite = await tester.runAsync(host.invite);
      screen.phone.links.controller.add('https://gifthuddle.app/i#$invite');
      await screen.until(() => screen.shows(es.groupJoinInvitedTitle));
      await screen.tapText(es.joinInviteAsk);
      await screen.until(() => screen.shows(es.groupReconnectTitle));
      expect(screen.shows(es.groupJoinKnownDisconnected), isTrue);
      expect(find.textContaining(kLeavesShared), findsNothing);
      // Changed here after it was taken out: it was never sent.
      await tester.runAsync(
        () async => unawaited(
          screen.phone.family
              .read(familyControllerProvider.notifier)
              .upsertRecipient(
                const Recipient(
                  id: 'p-Leo',
                  name: 'Leo',
                  colorIndex: 0,
                  archived: false,
                ),
              ),
        ),
      );
      await screen.until(() => screen.phone.people.contains('Leo'));
      await screen.tapText(es.groupReconnectTitle);
      await screen.tapText(es.joinInviteAsk);
      await screen.until(() => screen.shows(es.joinConflictTitle));
      expect(find.textContaining(kLeavesShared), findsNothing);
      expect(screen.phone.told.groups, hasLength(2));
      expect(screen.phone.people, {'Aritz', 'Nora', 'Leo'});
      // It goes on, and what the text said is what happens: replaced.
      await screen.tapText(es.joinReplace);
      await screen.answerPin();
      await screen.until(() => screen.shows(es.pairingV2Match));
      await screen.tapText(es.pairingV2Match);
      await tester.runAsync(
        () async => unawaited(host.compares().then((_) => host.approve())),
      );
      await screen.until(() => screen.shows(es.joinDoneTitle));
      expect(screen.phone.people, {'Aritz', 'Nora'});
      expect(tester.takeException(), isNull);
    });

    /// A phone with two groups that was taken out of «Primos», knows it and
    /// is looking at the other one.
    Future<(_Screen, String)> takenOut(
      WidgetTester tester,
      Size size, {
      List<Override> more = const [],
    }) async {
      final worker = GroupsWorker();
      late String primos;
      final screen = await open(
        tester,
        worker: worker,
        overrides: [...withLinks(worker), ...more],
        before: (phone) async {
          final casa = phone.openId;
          final host = await HostPhone.start(worker);
          primos = await phone.joinFrom(host, name: 'Primos');
          await phone.look(primos);
          phone.join.unwatch();
          final sync = phone.family.read(syncControllerProvider.notifier);
          await sync.acceptSurpriseMigrationNotice();
          await sync.syncNow();
          await host.phone.container
              .read(syncControllerProvider.notifier)
              .removeDevice(phone.opened.identity!.node);
          await sync.syncNow();
          await phone.quiet();
          await phone.look(casa);
        },
      );
      tester.view.physicalSize = size;
      await screen.settle();
      return (screen, primos);
    }

    /// Nothing that says that there are no gifts, or offers to add one.
    void saysNothing(_Screen screen) {
      expect(
        find.textContaining(
          RegExp(
            '${es.giftCount(0)}|${es.giftsEmptyTitle('')}|'
            '${es.occasionNoGiftsYet}|${es.occasionNoGifts}',
          ),
        ),
        findsNothing,
        reason: screen.texts,
      );
      expect(find.byType(FloatingActionButton), findsNothing);
      expect(find.byType(DesktopAddGiftButton), findsNothing);
    }

    for (final (label, size) in const [
      ('a phone', Size(420, 900)),
      ('a tablet', Size(900, 1600)),
    ]) {
      testWidgets('of a group that this phone was taken out of, opened on '
          '$label, never says that there are no gifts', (tester) async {
        final (screen, primos) = await takenOut(tester, size);
        screen.everyFrame = () {
          if (screen.phone.openId != primos || !screen.shows('Primos')) return;
          saysNothing(screen);
        };
        await tester.runAsync(
          () async => unawaited(screen.phone.actions.switchTo(primos)),
        );
        await screen.until(() => screen.shows(es.giftsHiddenTitle));
        expect(tester.takeException(), isNull);
      });

      testWidgets('while it is not known whether this phone is out of the '
          'group, no screen of $label says that there are no gifts', (
        tester,
      ) async {
        Completer<bool>? answer;
        final (screen, primos) = await takenOut(
          tester,
          size,
          more: [
            syncProjectionRevokedProvider.overrideWith(
              (ref) => answer?.future ?? Future.value(false),
            ),
          ],
        );
        answer = Completer<bool>();
        await tester.runAsync(
          () async => unawaited(screen.phone.actions.switchTo(primos)),
        );
        await screen.until(() => screen.shows(es.giftsUpdatingShort));
        // On a tablet, the chosen person is beside the list.
        if (size.width >= RegalosBreakpoints.expanded) {
          expect(screen.shows(es.giftsUpdatingList), isTrue);
        }
        saysNothing(screen);
        // What a group says once, the first time that it is seen open.
        if (screen.shows(es.actionUnderstood)) {
          await screen.tapText(es.actionUnderstood);
        }
        await screen.tapText(es.navOccasions);
        saysNothing(screen);
        await screen.tapText(es.navFamily);
        saysNothing(screen);
        for (final grid in tester.widgetList<RepartoGrid>(
          find.byType(RepartoGrid),
        )) {
          expect(grid.noAdding, isTrue);
        }
        await screen.tapText(es.navPeople);
        if (size.width < RegalosBreakpoints.expanded) {
          await screen.tapText('Aritz');
        }
        saysNothing(screen);
        // It was not: then there are none, and one can be added.
        await tester.runAsync(() async => answer!.complete(false));
        await screen.until(
          () =>
              find.byType(FloatingActionButton).evaluate().isNotEmpty ||
              find.byType(DesktopAddGiftButton).evaluate().isNotEmpty,
          reason: 'the add button',
        );
        expect(screen.shows(es.giftsUpdatingList), isFalse);
        expect(tester.takeException(), isNull);
      });
    }
  });

  // 1.1.0 could record a generic warning before checking the browsers.
  for (final several in [false, true]) {
    testWidgets('«Erase everything» cut short says so over the first use, once '
        '(${several ? 'several groups' : 'one group'})', (tester) async {
      final screen = await open(tester, before: several ? primos : null);
      final phone = screen.phone;
      final title = es.eraseAllStillListedTitle;

      Future<void> start() async {
        await tester.runAsync(phone.boot);
        await tester.pumpWidget(PhoneApp(phone: phone.phone));
        await tester.runAsync(() async => unawaited(phone.phone.start()));
        await screen.until(
          () => find.byType(OnboardingScreen).evaluate().isNotEmpty,
          reason: 'the first use',
        );
      }

      await screen.close();
      phone.files.files[confirmedEraseFile] = Uint8List.fromList(
        utf8.encode(
          '{"v":2,"left":"server"${several ? ',"several":true' : ''}}',
        ),
      );
      await start();
      await screen.until(() => screen.shows(title), reason: 'what is left');
      expect(
        screen.shows(
          several ? es.eraseAllWebStillOpenGroups : es.eraseAllWebStillOpenBody,
        ),
        isTrue,
      );
      await screen.tapText(es.actionUnderstood);
      expect(screen.shows(title), isFalse);
      expect(find.byType(OnboardingScreen), findsOneWidget);

      await screen.close();
      await start();
      await screen.settle();
      expect(screen.shows(title), isFalse);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('iOS keeps the direct erase warning under the privacy cover', (
    tester,
  ) async {
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    final worker = GroupsWorker();
    final screen = await open(
      tester,
      worker: worker,
      before: (phone) async {
        await phone.connect();
        await phone.linkBrowser(worker);
      },
    );
    final phone = screen.phone;
    await screen.tapText(es.actionUnderstood);
    await settings(screen);
    await screen.tapText(es.eraseAllTitle);
    await screen.tapText(es.eraseAllContinue);
    await screen.answerPin();
    await tester.enterText(find.byKey(kEraseAllFieldKey), es.eraseAllWord);
    await screen.settle(5);
    worker.offline = true;
    await tester.tap(find.byKey(kEraseAllConfirmKey));
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);

    final body = es.eraseAllWebStillOpenBody;
    await screen.until(
      () => find.text(body, skipOffstage: false).evaluate().isNotEmpty,
      reason: 'the notice is mounted',
    );
    expect(find.text(body, skipOffstage: false), findsOneWidget);
    expect(find.text(body), findsNothing);
    expect(phone.files.files, contains(pendingEraseNoticeFile));
    await screen.close();

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.runAsync(phone.boot);
    await tester.pumpWidget(PhoneApp(phone: phone.phone));
    await tester.runAsync(() async => unawaited(phone.phone.start()));
    await screen.until(() => screen.shows(body), reason: 'the notice returns');
    expect(find.text(body), findsOneWidget);
    await screen.tapText(es.actionUnderstood);
    expect(find.text(body), findsNothing);
    expect(phone.files.files, isNot(contains(pendingEraseNoticeFile)));
  });

  testWidgets('«Erase everything» names the groups and leaves nothing, also '
      'from the second one', (tester) async {
    final screen = await open(tester, before: primos);
    await settings(screen);
    await tester.ensureVisible(find.text(es.eraseAllTitle));
    await screen.settle(5);
    expect(screen.shows(es.eraseAllHintGroups), isTrue);
    expect(screen.shows(es.eraseAllHint), isFalse);
    await screen.tapText(es.eraseAllTitle);
    expect(
      find.textContaining(es.eraseAllConfirmGroups('Casa, Primos')),
      findsOneWidget,
    );
    await screen.tapText(es.eraseAllContinue);
    await screen.answerPin();
    await tester.enterText(find.byKey(kEraseAllFieldKey), es.eraseAllWord);
    await screen.settle(5);
    await tester.tap(find.byKey(kEraseAllConfirmKey));
    await screen.until(
      () => find.byType(OnboardingScreen).evaluate().isNotEmpty,
    );
    expect(
      screen.phone.files.files.keys.where((n) => n.contains('family')),
      isEmpty,
    );
    expect(
      screen.phone.secrets.values.keys.where((n) => n.contains('famil')),
      isEmpty,
    );
    expect(tester.takeException(), isNull);
  });

  for (final back in [true, false]) {
    testWidgets(
      '«Erase everything» from the repair of an empty key store: '
      '${back ? 'the PIN that came back meanwhile is asked for' : 'without a PIN it can still be done'}',
      (tester) async {
        final screen = await open(tester, before: primos);
        final phone = screen.phone;
        await screen.close();
        final all = Map.of(phone.secrets.values);
        final files = phone.files.files.keys.toSet();
        phone.secrets.values.clear();
        await tester.runAsync(phone.boot);
        await tester.pumpWidget(PhoneApp(phone: phone.phone));
        await tester.runAsync(() async => unawaited(phone.phone.start()));
        await screen.until(
          () => find.byType(PhoneRepairScreen).evaluate().isNotEmpty,
        );
        await screen.tapText(es.eraseAllTitle);
        if (back) phone.secrets.values.addAll(all);
        await screen.tapText(es.eraseAllContinue);
        if (back) {
          expect(phone.gate, LockGateContent.locked);
          expect(find.byType(LockScreen), findsOneWidget);
          expect(find.byKey(kEraseAllFieldKey), findsNothing);
          expect(phone.files.files.keys, containsAll(files));
          await typePin(tester, kHarnessPin);
          await screen.settle();
          // Back in the repair: it asks for the PIN, like everywhere.
          await screen.tapText(es.eraseAllTitle);
          await screen.tapText(es.eraseAllContinue);
          expect(find.byType(PinVerifyScreen), findsOneWidget);
          expect(find.byKey(kEraseAllFieldKey), findsNothing);
        } else {
          await tester.enterText(
            find.byKey(kEraseAllFieldKey),
            es.eraseAllWord,
          );
          await screen.settle(5);
          await tester.tap(find.byKey(kEraseAllConfirmKey));
          await screen.until(
            () => find.byType(OnboardingScreen).evaluate().isNotEmpty,
          );
          expect(
            phone.files.files.keys.where((n) => n.contains('family')),
            isEmpty,
          );
          // No group could open to leave: the phone may still be listed.
          await screen.until(
            () => screen.shows(es.eraseAllStillListedTitle),
            reason: 'what is left to do',
          );
          await screen.tapText(es.actionUnderstood);
          expect(screen.shows(es.eraseAllStillListedTitle), isFalse);
          expect(find.byType(OnboardingScreen), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('a group that does not open offers the others', (tester) async {
    final screen = await open(tester, before: primos);
    final phone = screen.phone;
    final root = 'families.${phone.openId}.';
    // Another process, with the selected one damaged.
    await screen.close();
    phone.secrets.values.remove('${root}family.localKey');
    await screen.launch();
    await screen.until(
      () => find.byType(PhoneRepairScreen).evaluate().isNotEmpty,
    );
    expect(screen.shows(es.repairGroupTitle('Primos')), isTrue);
    await screen.tapText(es.groupsOpenNamed('Casa'));
    await screen.until(() => screen.shows('Aritz'));
    expect(find.byType(PhoneRepairScreen), findsNothing);
    expect(phone.told.groups, hasLength(2));
    expect(tester.takeException(), isNull);
  });
}

bool phoneHasSeveral(PhoneHarness phone) =>
    phone.installation.read(phoneGroupsProvider)?.hasSeveral ?? false;
