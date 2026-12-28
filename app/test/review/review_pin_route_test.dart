import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/app_info.dart';
import 'package:regalos/app/root_navigator.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/platform/secure_screen.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/widgets/regalos_nav_rail.dart';
import 'package:regalos/features/family/application/family_providers.dart';
import 'package:regalos/features/family/application/own_gifts_notice.dart';
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/data/storage_providers.dart';
import 'package:regalos/features/gifts/presentation/gift_editor_screen.dart';
import 'package:regalos/features/gifts/presentation/gift_search.dart';
import 'package:regalos/features/gifts/presentation/person_list_screen.dart';
import 'package:regalos/features/gifts/presentation/wish_editor.dart';
import 'package:regalos/features/lock/application/lock_controller.dart';
import 'package:regalos/features/review/application/review_providers.dart';
import 'package:regalos/features/settings/presentation/pin_verify_screen.dart';
import 'package:regalos/features/sync/application/replace_join_hold.dart';
import 'package:regalos/features/sync/presentation/surprise_notice.dart';

import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';

void main() {
  screenTest('opening and resuming with five gifts never asks', (
    tester,
    phone,
  ) async {
    final calls = monitorStore(tester);
    await start(tester, phone);
    await resume(tester);
    expect(calls, isEmpty);
    expect(phone.files.files, isNot(contains('review.json')));
  });

  if (!kStoreBuild) {
    screenTest('a non-store build skips review after a qualifying save', (
      tester,
      phone,
    ) async {
      final calls = monitorStore(tester);
      await start(tester, phone);
      await navigate(tester, phone, '/people/aritz');
      await save(tester, phone);
      await navigate(tester, phone, AppRoutes.people);
      expect(opportunity(phone).isArmed, isFalse);
      expect(calls, isEmpty);
      expect(phone.files.files, isNot(contains('review.json')));
    });
    return;
  }

  screenTest('asks after a local save on the first return to People', (
    tester,
    phone,
  ) async {
    final calls = monitorStore(tester);
    await start(tester, phone);
    await navigate(tester, phone, '/people/aritz');
    await save(tester, phone);
    expect(opportunity(phone).isArmed, isTrue);
    expect(calls, isEmpty);

    await navigate(tester, phone, AppRoutes.people);
    expect(calls, ['isAvailable', 'requestReview']);
    expect(opportunity(phone).isArmed, isFalse);
    final state = await phone.container
        .read(localReviewPreferencesProvider)
        .readState();
    expect(state.count, 1);
    expect(state.lastRequestedVersion, kAppVersion);

    await navigate(tester, phone, '/people/aritz');
    await navigate(tester, phone, AppRoutes.people);
    expect(calls, ['isAvailable', 'requestReview']);
  });

  screenTest('on a tablet waits until the gift editor is fully closed', (
    tester,
    phone,
  ) async {
    final calls = monitorStore(
      tester,
      onCall: () {
        expect(find.byType(GiftEditorScreen), findsNothing);
      },
    );
    await start(tester, phone);
    await navigate(tester, phone, '/people/aritz');
    unawaited(
      openGiftEditor(
        phone.container.read(rootNavigationProvider).key.currentContext!,
        recipientId: 'aritz',
      ),
    );
    await settle(tester);
    expect(find.byType(GiftEditorScreen), findsOneWidget);
    await save(tester, phone);
    expect(calls, isEmpty);

    phone.container.read(rootNavigationProvider).key.currentState!.pop();
    await tester.pump();
    expect(calls, isEmpty);
    await settle(tester);
    expect(calls, ['isAvailable', 'requestReview']);
  }, size: const Size(1024, 768));

  screenTest('waits for the person route to finish closing on Back', (
    tester,
    phone,
  ) async {
    final calls = monitorStore(tester);
    await start(tester, phone);
    await navigate(tester, phone, '/people/aritz');
    await save(tester, phone);

    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final visibility = phone.container.read(reviewVisibilityProvider);
    expect(visibility.hasCurrentPeopleList, isTrue);
    expect(find.byType(PersonListScreen), findsOneWidget);
    expect(opportunity(phone).isArmed, isTrue);
    expect(calls, isEmpty);

    await settle(tester);
    expect(find.byType(PersonListScreen), findsNothing);
    expect(opportunity(phone).isArmed, isFalse);
    expect(calls, ['isAvailable', 'requestReview']);
  });

  screenTest('a tablet editor close counts after a pending quick edit', (
    tester,
    phone,
  ) async {
    final editor = find.byType(GiftEditorScreen);
    final calls = monitorStore(
      tester,
      onCall: () {
        expect(editor, findsNothing);
      },
    );
    await start(tester, phone);
    await navigate(tester, phone, '/people/aritz');
    await save(tester, phone);
    expect(opportunity(phone).isArmed, isTrue);
    expect(calls, isEmpty);

    final gift = phone.container
        .read(familyFullViewProvider)
        .allGifts
        .singleWhere((gift) => gift.id == 'g2');
    final edit = openGiftEditor(
      phone.container.read(rootNavigationProvider).key.currentContext!,
      gift: gift,
    );
    await settle(tester);
    final visibility = phone.container.read(reviewVisibilityProvider);
    expect(visibility.hasCurrentPeopleList, isTrue);
    await tester.enterText(
      find.descendant(
        of: editor,
        matching: find.widgetWithText(TextField, 'Regalo'),
      ),
      'Book',
    );
    await tester.tap(
      find.descendant(of: editor, matching: find.text('Guardar')),
    );
    await settle(tester);
    expect(await edit, 'g2');
    expect(visibility.hasCurrentPeopleList, isTrue);
    expect(opportunity(phone).isArmed, isFalse);
    expect(calls, ['isAvailable', 'requestReview']);
  }, size: const Size(1024, 768));

  screenTest('waits for the people list after saving from search results', (
    tester,
    phone,
  ) async {
    final calls = monitorStore(tester);
    await start(tester, phone);
    await tester.tap(find.byKey(const ValueKey('people-gift-search-button')));
    await settle(tester);
    await tester.enterText(
      find.byKey(const ValueKey('people-gift-search')),
      'Pijama',
    );
    await settle(tester);
    await tester.tap(find.text('Pijama de astronautas, talla 8'));
    await settle(tester);
    final editor = find.byType(GiftEditorScreen);
    expect(editor, findsOneWidget);
    await tester.enterText(
      find.descendant(
        of: editor,
        matching: find.widgetWithText(TextField, 'Regalo'),
      ),
      'Pijama',
    );
    await tester.tap(
      find.descendant(of: editor, matching: find.text('Guardar')),
    );
    await settle(tester);
    expect(editor, findsNothing);
    expect(find.byType(GiftSearchResults), findsOneWidget);
    expect(opportunity(phone).isArmed, isTrue);
    expect(calls, isEmpty);

    await tester.tap(find.byKey(const ValueKey('people-gift-search-cancel')));
    await settle(tester);
    expect(find.byType(GiftSearchResults), findsNothing);
    expect(calls, ['isAvailable', 'requestReview']);
    expect(opportunity(phone).isArmed, isFalse);
  });

  screenTest('a tablet quick edit waits for the next People tab visit', (
    tester,
    phone,
  ) async {
    final calls = monitorStore(tester);
    await start(tester, phone);
    await navigate(tester, phone, '/people/aritz');
    await save(tester, phone);
    expect(opportunity(phone).isArmed, isTrue);
    expect(calls, isEmpty);

    final rail = find.byType(RegalosNavRail);
    await tester.tap(
      find.descendant(of: rail, matching: find.text('Ocasiones')),
    );
    await settle(tester);
    expect(opportunity(phone).isArmed, isTrue);
    expect(calls, isEmpty);
    await tester.tap(
      find.descendant(of: rail, matching: find.text('Personas')),
    );
    await settle(tester);
    expect(opportunity(phone).isArmed, isFalse);
    expect(calls, ['isAvailable', 'requestReview']);
  }, size: const Size(1024, 768));

  screenTest('a temporary loss of focus keeps the pending review', (
    tester,
    phone,
  ) async {
    final calls = monitorStore(tester);
    await start(tester, phone);
    await navigate(tester, phone, '/people/aritz');
    await save(tester, phone);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await navigate(tester, phone, AppRoutes.people);
    expect(opportunity(phone).isArmed, isTrue);
    expect(calls, isEmpty);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
    expect(opportunity(phone).isArmed, isFalse);
    expect(calls, ['isAvailable', 'requestReview']);
  });

  screenTest('does not ask while the Settings PIN animates out', (
    tester,
    phone,
  ) async {
    final pin = find.byType(PinVerifyScreen);
    final calls = monitorStore(
      tester,
      onCall: () {
        expect(pin, findsNothing);
      },
    );
    await start(tester, phone, pin: true);
    await navigate(tester, phone, '/people/aritz');
    await save(tester, phone);
    await navigate(tester, phone, '/settings/security');
    await tapText(tester, 'Cambiar PIN');
    final visibility = phone.container.read(reviewVisibilityProvider);
    expect(pin, findsOneWidget);
    expect(visibility.canPresent, isFalse);

    await tester.tap(
      find.descendant(of: pin, matching: find.byType(BackButton)),
    );
    phone.container.read(routerProvider).go(AppRoutes.people);
    await tester.pump();
    expect(pin, findsOneWidget);
    expect(visibility.canPresent, isFalse);
    expect(opportunity(phone).isArmed, isTrue);
    expect(calls, isEmpty);

    await settle(tester);
    expect(pin, findsNothing);
    expect(visibility.canPresent, isTrue);
    expect(opportunity(phone).isArmed, isFalse);
    expect(calls, ['isAvailable', 'requestReview']);
  });

  for (final disruption in ['lock', 'background', 'family change']) {
    screenTest('discards an opportunity after $disruption', (
      tester,
      phone,
    ) async {
      final calls = monitorStore(tester);
      await start(tester, phone, pin: disruption == 'lock');
      await navigate(tester, phone, '/people/aritz');
      await save(tester, phone);
      expect(opportunity(phone).isArmed, isTrue);

      switch (disruption) {
        case 'lock':
          final lock = phone.container.read(lockControllerProvider.notifier);
          await driveAsync(tester, lock.lockNow);
          expect(opportunity(phone).isArmed, isFalse);
          await driveAsync(tester, () => lock.unlock('1234'));
        case 'background':
          await resume(tester);
        case 'family change':
          final hold = phone.container.read(replaceJoinHoldProvider)..acquire();
          try {
            await driveAsync(tester, () async {
              await familyOf(phone).resetLocalData();
              await familyOf(phone).createFamily(deviceName: 'Nora');
            });
          } finally {
            hold.release();
          }
      }
      expect(opportunity(phone).isArmed, isFalse);
      await navigate(tester, phone, AppRoutes.people);
      expect(calls, isEmpty);
    });
  }

  for (final interruption in ['none', 'navigation', 'dialog']) {
    screenTest('Add gift waits for the confirmation ($interruption)', (
      tester,
      phone,
    ) async {
      final notice = find.text('Regalo añadido a la lista de Aritz');
      final calls = monitorStore(
        tester,
        onCall: () {
          expect(notice, findsNothing);
        },
      );
      await start(tester, phone);
      await addGiftFromPeople(tester);
      expect(notice, findsOneWidget);
      expect(opportunity(phone).isArmed, isTrue);
      expect(calls, isEmpty);

      switch (interruption) {
        case 'navigation':
          await tapText(tester, 'Ver');
          expect(find.byType(PersonListScreen), findsOneWidget);
          expect(opportunity(phone).isArmed, isFalse);
        case 'dialog':
          unawaited(
            showDialog<void>(
              context: phone.container
                  .read(rootNavigationProvider)
                  .key
                  .currentContext!,
              builder: (_) => const AlertDialog(content: Text('Aritz')),
            ),
          );
          await settle(tester);
          expect(opportunity(phone).isArmed, isFalse);
          phone.container.read(rootNavigationProvider).key.currentState!.pop();
      }

      await tester.pump(const Duration(seconds: 5));
      await settle(tester);
      expect(notice, findsNothing);
      expect(opportunity(phone).isArmed, isFalse);
      if (interruption == 'none') {
        expect(calls, ['isAvailable', 'requestReview']);
      } else {
        await navigate(tester, phone, AppRoutes.people);
        expect(calls, isEmpty);
      }
    });
  }

  screenTest(
    'Add gift waits for a confirmation that arrives after closing',
    (tester, phone) async {
      final notice = find.text('Regalo añadido a la lista de Aritz');
      final calls = monitorStore(
        tester,
        onCall: () {
          expect(notice, findsNothing);
        },
      );
      await start(tester, phone);
      final store =
          phone.container.read(familyStoreProvider) as _DelayedViewStore;
      final lookup = Completer<void>();
      store.confirmationRead = lookup.future;
      await addGiftFromPeople(tester);
      expect(
        phone.container.read(rootNavigationProvider).observer.isClosingRoute,
        isFalse,
      );
      expect(store.delayedRead, isTrue);
      expect(notice, findsNothing);
      expect(calls, isEmpty);
      expect(opportunity(phone).isArmed, isTrue);

      lookup.complete();
      await settle(tester);
      expect(notice, findsOneWidget);
      expect(calls, isEmpty);

      await tester.pump(const Duration(seconds: 5));
      await settle(tester);
      expect(notice, findsNothing);
      expect(calls, ['isAvailable', 'requestReview']);
      expect(opportunity(phone).isArmed, isFalse);
    },
    overrides: [
      familyStoreProvider.overrideWith(
        (ref) => _DelayedViewStore(
          secrets: ref.read(secretStoreProvider),
          files: ref.read(fileStoreProvider),
          deviceKeys: ref.read(deviceKeysStoreProvider),
          navigation: ref.read(rootNavigationProvider),
        ),
      ),
    ],
  );

  screenTest(
    'leaving People while Add gift decides its confirmation spends it',
    (tester, phone) async {
      final calls = monitorStore(tester);
      await start(tester, phone);
      final store =
          phone.container.read(familyStoreProvider) as _DelayedViewStore;
      final lookup = Completer<void>();
      store.confirmationRead = lookup.future;
      await addGiftFromPeople(tester);
      expect(store.delayedRead, isTrue);
      expect(opportunity(phone).isArmed, isTrue);

      await navigate(tester, phone, AppRoutes.occasions);
      lookup.complete();
      await settle(tester);
      await tester.pump(const Duration(seconds: 5));
      await settle(tester);
      await navigate(tester, phone, AppRoutes.people);
      await tester.pump(const Duration(seconds: 5));
      await settle(tester);
      expect(calls, isEmpty);
      expect(opportunity(phone).isArmed, isFalse);
    },
    overrides: [
      familyStoreProvider.overrideWith(
        (ref) => _DelayedViewStore(
          secrets: ref.read(secretStoreProvider),
          files: ref.read(fileStoreProvider),
          deviceKeys: ref.read(deviceKeysStoreProvider),
          navigation: ref.read(rootNavigationProvider),
        ),
      ),
    ],
  );

  screenTest('waits for a snackbar after creating a wish', (
    tester,
    phone,
  ) async {
    const confirmation = 'Deseo guardado';
    final notice = find.text(confirmation);
    final calls = monitorStore(
      tester,
      onCall: () {
        expect(notice, findsNothing);
      },
    );
    await start(tester, phone, selfRecipient: 'leo');
    expect(
      phone.container.read(rootNavigationProvider).key.currentState!.canPop(),
      isFalse,
    );
    final context = phone.container
        .read(rootNavigationProvider)
        .key
        .currentContext!;
    final messenger = ScaffoldMessenger.of(context);
    // Supply a confirmation after the real wish editor saves and returns.
    final edit = openWishEditor(context, recipientId: 'leo').then((id) {
      if (id != null) {
        messenger.showSnackBar(const SnackBar(content: Text(confirmation)));
      }
      return id;
    });
    await settle(tester);
    final editor = find.byType(WishEditor);
    await tester.enterText(
      find.descendant(
        of: editor,
        matching: find.widgetWithText(TextField, 'Regalo'),
      ),
      'Cometa',
    );
    await tester.tap(
      find.descendant(of: editor, matching: find.text('Guardar')),
    );
    await settle(tester);
    expect(await edit, isNotNull);
    expect(notice, findsOneWidget);
    expect(opportunity(phone).isArmed, isTrue);
    expect(calls, isEmpty);

    messenger.removeCurrentSnackBar();
    await settle(tester);
    expect(opportunity(phone).isArmed, isFalse);
    expect(calls, ['isAvailable', 'requestReview']);
  }, prefs: const {kOwnGiftsHiddenSeenKey: true});

  for (final overlay in ['PIN', 'dialog', 'surprise notice']) {
    screenTest('skips the first return with a $overlay visible', (
      tester,
      phone,
    ) async {
      final calls = monitorStore(tester);
      await start(tester, phone);
      await navigate(tester, phone, '/people/aritz');
      await save(tester, phone);
      final context = phone.container
          .read(rootNavigationProvider)
          .key
          .currentContext!;
      switch (overlay) {
        case 'PIN':
          final route = MaterialPageRoute<void>(
            builder: (_) => PinVerifyScreen(
              title: 'PIN',
              message: '',
              onSubmit: phone.container
                  .read(lockControllerProvider.notifier)
                  .unlock,
            ),
          );
          phone.container.read(reviewVisibilityProvider).trackPinRoute(route);
          unawaited(
            phone.container
                .read(rootNavigationProvider)
                .key
                .currentState!
                .push(route),
          );
        case 'dialog':
          unawaited(
            showDialog<void>(
              context: context,
              builder: (_) => const AlertDialog(content: Text('Aritz')),
            ),
          );
        case 'surprise notice':
          unawaited(showSurpriseNotice(context));
      }
      await navigate(tester, phone, AppRoutes.people);
      expect(calls, isEmpty);
      expect(opportunity(phone).isArmed, isFalse);

      if (phone.container
          .read(rootNavigationProvider)
          .key
          .currentState!
          .canPop()) {
        phone.container.read(rootNavigationProvider).key.currentState!.pop();
      }
      await settle(tester);
      expect(calls, isEmpty);
    });
  }
}

class _DelayedViewStore extends FamilyStore {
  _DelayedViewStore({
    required super.secrets,
    required super.files,
    required super.deviceKeys,
    required this.navigation,
  });

  final RootNavigation navigation;
  Future<void>? confirmationRead;
  bool delayedRead = false;

  @override
  Future<int> readCommonFormatFloor() async {
    final read = confirmationRead;
    // Let the save finish and delay currentPersonView as the editor closes.
    if (read != null && navigation.observer.isClosingRoute) {
      delayedRead = true;
      await read;
    }
    return super.readCommonFormatFloor();
  }
}

ReviewOpportunity opportunity(FakePhone phone) =>
    phone.container.read(reviewOpportunityProvider);

Future<void> start(
  WidgetTester tester,
  FakePhone phone, {
  bool pin = false,
  String? selfRecipient,
}) async {
  await seedSample(tester, phone, pin: pin);
  if (selfRecipient != null) {
    await driveAsync(
      tester,
      () => familyOf(phone).setSelfRecipient(selfRecipient),
    );
  }
  opportunity(phone).take();
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await pumpRegalos(tester, phone);
}

Future<void> addGiftFromPeople(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(FloatingActionButton, 'Añadir regalo'));
  await settle(tester);
  await tester.tap(find.bySemanticsLabel(RegExp(r'^Para quién')));
  await settle(tester);
  await tester.tap(
    find.descendant(of: find.byType(BottomSheet), matching: find.text('Aritz')),
  );
  await settle(tester);
  final editor = find.byType(GiftEditorScreen);
  await tester.enterText(
    find.descendant(
      of: editor,
      matching: find.widgetWithText(TextField, 'Regalo'),
    ),
    'Cometa',
  );
  await tester.tap(find.descendant(of: editor, matching: find.text('Guardar')));
  await settle(tester);
  expect(editor, findsNothing);
}

Future<void> navigate(
  WidgetTester tester,
  FakePhone phone,
  String route,
) async {
  phone.container.read(routerProvider).go(route);
  await settle(tester);
}

Future<void> save(WidgetTester tester, FakePhone phone) async {
  expect(
    await driveAsync(
      tester,
      () => familyOf(phone).setGiftStatus('g1', GiftStatus.bought),
    ),
    isTrue,
  );
}

List<String> monitorStore(WidgetTester tester, {VoidCallback? onCall}) {
  final calls = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('dev.britannio.in_app_review'),
    (call) async {
      onCall?.call();
      calls.add(call.method);
      return call.method == 'isAvailable' ? true : null;
    },
  );
  return calls;
}

Future<void> resume(WidgetTester tester) async {
  for (final state in [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
  await settle(tester);
}
