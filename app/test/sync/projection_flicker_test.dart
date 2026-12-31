@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/family_providers.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/presentation/secret_blocks.dart';
import 'package:regalos/features/gifts/presentation/person_list_screen.dart';
import 'package:regalos/features/groups/application/phone_groups.dart';
import 'package:regalos/features/lock/application/lock_controller.dart';
import 'package:regalos/features/sync/application/app_sync_v2_local.dart';
import 'package:regalos/features/sync/application/pairing_v2_controller.dart';
import 'package:regalos/features/sync/application/pairing_v2_flow.dart';
import 'package:regalos/features/sync/application/surprise_migration.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/data/sync_config.dart';
import 'package:regalos/features/sync/domain/sync_status.dart';
import 'package:regalos/features/web_device/application/pending_queue.dart';
import 'package:regalos/features/web_device/application/vault_service.dart';
import 'package:regalos/features/web_device/application/web_pairing_guest.dart';
import 'package:regalos/features/web_device/application/web_sync_engine.dart';
import 'package:regalos/features/web_device/data/guard_client.dart';
import 'package:regalos/features/web_device/data/vault_store.dart';

import '../helpers/fake_sync_server.dart';
import '../helpers/fake_worker_v2.dart';
import '../helpers/groups_harness.dart';
import '../helpers/host_person.dart';
import '../helpers/inherited_phone.dart';
import '../helpers/legacy_family_fixture.dart';
import '../helpers/memory_stores.dart';
import '../helpers/migration_worker_client.dart';
import '../helpers/phone_harness.dart';
import '../helpers/pump_app.dart';
import '../web_device/test_support.dart' show FastTestCrypto;
import 'sync_harness.dart' show eventually;

final _timing = SyncTiming(
  debounce: const Duration(milliseconds: 200),
  firstDebounce: const Duration(milliseconds: 60),
  firstDebounceEvery: const Duration(seconds: 1),
  backoff: const [Duration(milliseconds: 80), Duration(milliseconds: 240)],
  watchBackoff: const [
    Duration(milliseconds: 40),
    Duration(milliseconds: 400),
    Duration(hours: 1),
  ],
  migrationPoll: const Duration(milliseconds: 300),
  invitePoll: const Duration(milliseconds: 30),
  inviteHostPoll: const Duration(milliseconds: 30),
  inviteTimeout: const Duration(seconds: 5),
  peerPoll: const Duration(milliseconds: 30),
  delayMigration: (_) => Future<void>.delayed(const Duration(milliseconds: 80)),
);

final _accept = FutureProvider<void>((ref) async {
  await SurpriseMigration.accept((await AppSyncV2Local.load(ref))!);
});

/// Everything one phone paints, in every emission.
class _Screen {
  _Screen(FakePhone phone, {required this.own, required this.other}) {
    final sub = phone.container.listen(familyViewProvider, (_, view) {
      frames.add({
        for (final gift in view.withArchived.allGifts)
          gift.id: gift.recipientId,
      });
    }, fireImmediately: true);
    addTearDown(sub.close);
  }

  /// The person of this phone, and the one whose gifts it may see.
  final String own;
  final String other;
  final frames = <Map<String, String>>[];

  void expectSteady(Set<String> ids, {Set<String> gone = const {}}) {
    for (final (i, frame) in frames.indexed) {
      expect(
        frame.keys,
        containsAll(ids),
        reason: 'gifts of $other in frame $i of ${frames.length}',
      );
      expect(frame.keys.where(gone.contains), isEmpty, reason: 'frame $i');
      expect(frame.values, isNot(contains(own)), reason: 'own gifts, $i');
    }
  }
}

/// What a page reads, in every emission of any of its providers.
class _Page {
  _Page(FakePhone phone, this.person) {
    final container = phone.container;
    void note(Object? _, Object? _) {
      frames.add((
        gifts: {
          for (final gift in container.read(familyFullViewProvider).allGifts)
            if (gift.recipientId == person)
              gift.id: '${gift.title}/${gift.status.name}/${gift.plannedCents}',
        },
        count: container.read(personGiftCountsProvider(person)).total,
        state: container.read(giftsReadStateProvider),
        locked: container.read(lockedPeopleProvider).join(','),
        surprises: container.read(surprisesBlockPeopleProvider).join(','),
      ));
    }

    for (final sub in [
      container.listen(projectedFamilyDocProvider, note),
      container.listen(familyViewProvider, note),
      container.listen(familyFullViewProvider, note),
      container.listen(personGiftCountsProvider(person), note),
      container.listen(giftsReadStateProvider, note),
      container.listen(lockedPeopleProvider, note),
      container.listen(surprisesBlockPeopleProvider, note),
    ]) {
      addTearDown(sub.close);
    }
    note(null, null);
  }

  final String person;
  final frames =
      <
        ({
          Map<String, String> gifts,
          int count,
          GiftsReadState state,
          String locked,
          String surprises,
        })
      >[];

  /// [kept] is in every frame, nobody is locked but [own], and each gift only
  /// moves forward: no value comes back once it has been replaced, except
  /// [undone], which may leave and return once.
  void expectNoBlank(
    Set<String> kept, {
    required String own,
    required String undone,
  }) {
    final seen = <String, List<String>>{};
    for (final (i, frame) in frames.indexed) {
      final reason = 'frame $i of ${frames.length}: $frame';
      expect(frame.gifts.keys, containsAll(kept), reason: reason);
      expect(frame.count, greaterThanOrEqualTo(kept.length), reason: reason);
      expect(frame.state, GiftsReadState.ready, reason: reason);
      expect(frame.locked, own, reason: reason);
      expect(frame.surprises, own, reason: reason);
      for (final id in {...seen.keys, ...frame.gifts.keys}) {
        final values = seen.putIfAbsent(id, () => []);
        final now = frame.gifts[id] ?? 'none';
        if (values.isNotEmpty && values.last == now) continue;
        if (id != undone) {
          expect(values, isNot(contains(now)), reason: '$id back, $reason');
        }
        values.add(now);
      }
    }
    expect(seen[undone]!.length, anyOf(1, 3), reason: '${seen[undone]}');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeWorkerV2 worker;
  late MigrationMetadata migration;
  late Directory temp;
  late FakePhone a;
  late FakePhone b;

  Future<FakePhone> phone(String name) async {
    final p = FakePhone(
      temp: temp,
      prefs: await mockPrefs(),
      syncHost: null,
      extraOverrides: [
        syncHostProvider.overrideWithValue('sync.test'),
        invitationOriginProvider.overrideWithValue(''),
        syncTransportProvider.overrideWithValue(FakeSyncServer().connect()),
        syncV2TransportProvider.overrideWithValue(
          MigrationWorkerClient(worker, migration, name),
        ),
        syncTimingProvider.overrideWithValue(_timing),
      ],
    );
    addTearDown(p.dispose);
    p.container.read(syncControllerProvider);
    await p.container.read(familyControllerProvider.future);
    return p;
  }

  SyncController sync(FakePhone p) =>
      p.container.read(syncControllerProvider.notifier);
  FamilyController family(FakePhone p) =>
      p.container.read(familyControllerProvider.notifier);
  Set<String> painted(FakePhone p) => {
    for (final gift in p.container.read(familyViewProvider).allGifts) gift.id,
  };
  Future<int> floor(FakePhone p) =>
      p.container.read(familyStoreProvider).readCommonFormatFloor();
  Future<void> wait(int millis) =>
      Future<void>.delayed(Duration(milliseconds: millis));
  Future<void> oneRound(FakePhone p) async {
    await sync(p).syncNow();
    await sync(p).waitForCurrentSync();
    await p.container.pump();
  }

  /// Rounds until a client reads a stale manifest: the proof that it asked
  /// the service to migrate. Null when [limit] passes without any attempt.
  Future<String?> attemptWithin(
    Duration limit,
    Future<void> Function() round,
  ) async {
    String? who;
    unawaited(migration.staleRead().then((name) => who = name));
    final watch = Stopwatch()..start();
    while (who == null && watch.elapsed < limit) {
      await round();
    }
    return who;
  }

  /// The gift as this phone paints it.
  Gift giftOf(FakePhone p, String id) => p.container
      .read(familyFullViewProvider)
      .allGifts
      .singleWhere((gift) => gift.id == id);

  Future<void> gift(FakePhone p, String id, {required String to}) async {
    expect(
      await family(p).upsertGift(
        Gift(
          id: id,
          recipientId: to,
          title: 'Regalo $id',
          status: GiftStatus.bought,
          rawStatus: 'bought',
          surprise: false,
          year: 2026,
        ),
      ),
      isTrue,
    );
  }

  Future<void> person(FakePhone p, String id, String name) => family(p)
      .upsertRecipient(
        Recipient(id: id, name: name, colorIndex: 2, archived: false),
      );

  /// Aritz (A) and Nora (B) in a family from before RG 4. Each one has
  /// surprises written by the other.
  setUp(() async {
    useLegacyFamilyFormat();
    worker = FakeWorkerV2();
    migration = MigrationMetadata();
    temp = Directory.systemTemp.createTempSync('projection-flicker');
    addTearDown(() => temp.deleteSync(recursive: true));
    a = await phone('a');
    await family(a).createFamily(deviceName: 'Aritz');
    await hostWithPerson(a);
    await person(a, 'nora', 'Nora');
    await sync(a).syncNow();
    migration.listId = a.container
        .read(familyControllerProvider)
        .requireValue
        .listId;
    b = await phone('b');
    final host = a.container.read(pairingV2HostProvider.notifier);
    final guest = b.container.read(pairingV2GuestProvider.notifier);
    await host.start(guestPerson: 'nora');
    final link = a.container.read(pairingV2HostProvider).link!;
    await guest.begin(link.substring(link.indexOf('#') + 1));
    await eventually(
      () =>
          a.container.read(pairingV2HostProvider).phase ==
              PairingV2HostPhase.compare &&
          b.container.read(pairingV2GuestProvider).phase ==
              PairingV2GuestPhase.compare,
    );
    guest.confirmCode();
    await host.confirm();
    await eventually(
      () =>
          b.container.read(pairingV2GuestProvider).phase ==
          PairingV2GuestPhase.done,
    );
    host.dismiss();
    await sync(a).syncNow();
    await sync(b).syncNow();
    for (final id in ['g0', 'g1', 'g2']) {
      await gift(a, id, to: 'nora');
    }
    await gift(b, 'h0', to: 'aritz');
    await eventually(
      () =>
          painted(a).containsAll({'g0', 'g1', 'g2'}) &&
          painted(b).contains('h0'),
    );
    await wait(1200);
  });

  /// The screens show everything before the test watches them: without a
  /// listener, the projection is only prepared when somebody reads it.
  Future<void> shown() => eventually(
    () =>
        painted(a).containsAll({'g0', 'g1', 'g2'}) && painted(b).contains('h0'),
  );

  /// B adds a gift that A has not downloaded, and both accept the notice.
  Future<void> pendingSlotAndCut() async {
    migration.offline.add('a');
    await gift(b, 'h1', to: 'aritz');
    await eventually(() => painted(b).contains('h1'));
    await oneRound(b);
    await a.container.read(_accept.future);
    await b.container.read(_accept.future);
    await shown();
  }

  /// The browser of Aritz, linked by A.
  Future<WebSyncEngine> linkBrowser() async {
    final client = MigrationWorkerClient(worker, migration, 'web');
    final guest = await WebPairingGuest.create(transport: client);
    final host = a.container.read(pairingV2HostProvider.notifier);
    PairingV2HostPhase phase() => a.container.read(pairingV2HostProvider).phase;
    await host.startWeb(guest.qr.url(origin: kWebPairingOrigin));
    await guest.poll();
    await eventually(() => phase() == PairingV2HostPhase.compare);
    await guest.poll();
    guest.confirmCode();
    await host.confirm();
    if (phase() == PairingV2HostPhase.confirmPerson) await host.confirmPerson();
    await guest.poll();
    final vault = VaultService(
      store: MemoryVaultStore(),
      guard: GuardClient(
        base: Uri.parse('https://sync.test'),
        send: worker.send,
      ),
      crypto: FastTestCrypto(),
      persist: () async => false,
    );
    await guest.enroll(vault, '123456');
    host.dismiss();
    final engine = WebSyncEngine(
      transport: client,
      vault: vault,
      queue: PendingQueue(vault),
    );
    addTearDown(engine.stop);
    await engine.start();
    await sync(a).syncNow();
    await eventually(() => engine.candidate != null);
    await wait(1200);
    return engine;
  }

  Future<void> browserGift(WebSyncEngine web, String id, String to) async {
    final before = web.candidate!;
    final clock = HlcClock(node: web.auth.deviceId, last: before.maxStamp);
    await web.save(
      before,
      before.set(clock, Collections.gifts, id, {
        'recipientId': to,
        'title': 'Web $id',
        'status': 'idea',
        'surprise': true,
        'year': 2026,
      }),
    );
    await web.requestSync();
  }

  test('changes of a linked browser never empty the lists', () async {
    final web = await linkBrowser();
    await shown();
    final screens = [
      _Screen(a, own: 'aritz', other: 'nora'),
      _Screen(b, own: 'nora', other: 'aritz'),
    ];
    for (var i = 0; i < 3; i++) {
      await browserGift(web, 'w$i', 'nora');
      for (var round = 0; round < 3; round++) {
        await sync(a).syncNow();
      }
      await wait(300);
    }
    await eventually(() => painted(a).containsAll({'w0', 'w1', 'w2'}));
    screens[0].expectSteady({'g0', 'g1', 'g2'});
    screens[1].expectSteady({'h0'});
  });

  testWidgets(
    'animated gift rows stay visible during stalled migration rounds',
    (tester) async {
      final (web, phone, first, other) = (await tester.runAsync(() async {
        final web = await linkBrowser();
        await pendingSlotAndCut();
        await web.acceptRg4PrivacyNotice();
        migration.stuck = true;
        await shown();
        await sync(a).suspendForRecovery();
        final stores = InheritedPhone();
        stores.secrets.values.addAll(a.secrets.values);
        stores.files.files.addAll(a.files.files);
        final phone = PhoneHarness(
          stores: stores,
          familyOverrides: a.extraOverrides,
        );
        addTearDown(phone.kill);
        await phone.start();
        await phone.installation
            .read(lockControllerProvider.notifier)
            .skipSetup();
        final first = phone.openId;
        final other = await phone.addGroup('Primos', currentName: 'Casa');
        await phone.addPerson('Leo', id: 'leo');
        expect(await phone.actions.switchTo(first), GroupResult.done);
        await eventually(
          () => phone.family
              .read(familyViewProvider)
              .allGifts
              .any((gift) => gift.id == 'g0'),
          reason: 'the reopened original group can show its protected gift',
        );
        return (web, phone, first, other);
      }))!;
      Future<void> openPage(String person) => pumpThemed(
        tester,
        UncontrolledProviderScope(
          key: ValueKey(phone.openId),
          container: phone.family,
          child: PersonListScreen(key: ValueKey(person), recipientId: person),
        ),
        disableAnimations: false,
      );

      void expectPainted(String title) {
        final text = find.text(title);
        expect(text, findsOneWidget);
        final bounds = tester.getRect(text);
        expect(bounds.overlaps(Rect.fromLTWH(0, 0, 390, 844)), isTrue);
        RenderObject? box = tester.renderObject(text);
        while (box != null) {
          expect(
            box,
            isNot(
              isA<RenderOffstage>().having(
                (render) => render.offstage,
                'offstage',
                isTrue,
              ),
            ),
          );
          if (box is RenderOpacity) expect(box.opacity, greaterThan(0));
          if (box is RenderAnimatedOpacity) {
            expect(box.opacity.value, greaterThan(0));
          }
          box = box.parent;
        }
        expect(find.bySemanticsLabel(RegExp(title)), findsWidgets);
      }

      void expectOwnGiftsHidden() {
        expect(find.text('Regalo h0'), findsNothing);
        expect(find.text('Regalo h1'), findsNothing);
        expect(find.bySemanticsLabel(RegExp('Regalo h[01]')), findsNothing);
      }

      Future<void> frames({required bool nora}) async {
        for (var frame = 0; frame < 24; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          if (nora) expectPainted('Regalo g0');
          expectOwnGiftsHidden();
        }
      }

      Future<void> finishEntrance() async {
        for (var frame = 0; frame < 24; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        expectPainted('Regalo g0');
      }

      await openPage('nora');
      await finishEntrance();
      final requested = Completer<void>();
      final release = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      Future<void>? sending;
      SyncController openedSync() =>
          phone.family.read(syncControllerProvider.notifier);
      Future<int> openedFloor() =>
          phone.family.read(familyStoreProvider).readCommonFormatFloor();
      await tester.runAsync(() async {
        await browserGift(web, 'w0', 'nora');
        await oneRound(b);
        final id =
            (await phone.family.read(familyStoreProvider).readSyncV2())!.syncId;
        migration.beforeRequest = (name, method, uri) async {
          if (name == 'a' &&
              method == 'GET' &&
              uri.path == '/v2/lists/$id' &&
              !requested.isCompleted) {
            requested.complete();
            await release.future;
          }
        };
        worker.dropSockets(id);
        migration.offline.clear();
        sending = openedSync().syncNow();
      });
      final budget = Stopwatch()..start();
      while (!requested.isCompleted) {
        if (budget.elapsed > const Duration(seconds: 15)) {
          fail('The open group did not ask for its list');
        }
        await tester.runAsync(() => Future<void>(() {}));
        await tester.pump(const Duration(milliseconds: 16));
        expectPainted('Regalo g0');
      }
      await tester.runAsync(() async {
        await phone.controller.setGiftStatus('g1', GiftStatus.delivered);
      });
      await frames(nora: true);
      await openPage('aritz');
      await frames(nora: false);
      await tester.runAsync(() async {
        migration.beforeRequest = null;
        release.complete();
        await sending;
        expect(await openedFloor(), lessThan(kCommonEnvelopeV4Version));
        expect(await phone.actions.switchTo(other), GroupResult.done);
      });
      await openPage('leo');
      await frames(nora: false);
      await tester.runAsync(() async {
        expect(await phone.actions.switchTo(first), GroupResult.done);
        await eventually(
          () => phone.family
              .read(familyViewProvider)
              .allGifts
              .any((gift) => gift.id == 'g0'),
          reason: 'the original group has its authorized view again',
        );
      });
      await openPage('nora');
      await finishEntrance();
      await frames(nora: true);
      Future<void> finishMigration() async {
        migration.stuck = false;
        await eventually(() async {
          await openedSync().syncNow();
          await oneRound(b);
          await web.requestSync();
          return await openedFloor() == kCommonEnvelopeV4Version &&
              await floor(b) == kCommonEnvelopeV4Version &&
              phone.family
                  .read(familyFullViewProvider)
                  .allGifts
                  .any(
                    (gift) =>
                        gift.id == 'g1' && gift.status == GiftStatus.delivered,
                  );
        }, timeout: const Duration(seconds: 40));
        final identity = (await phone.family
            .read(familyStoreProvider)
            .readSyncV2())!;
        await openedSync().syncNow();
        await oneRound(b);
        await web.requestSync();
        final version = worker.versionOf(identity.syncId);
        for (var round = 0; round < 3; round++) {
          await openedSync().syncNow();
          await oneRound(b);
          await web.requestSync();
          expect(worker.versionOf(identity.syncId), version);
        }
      }

      late Future<void> finishing;
      var completed = false;
      await tester.runAsync(() async {
        finishing = finishMigration();
        unawaited(
          finishing.then<void>(
            (_) => completed = true,
            onError: (Object _, StackTrace _) => completed = true,
          ),
        );
      });
      while (!completed) {
        await tester.runAsync(() => Future<void>(() {}));
        await tester.pump(const Duration(milliseconds: 16));
        expectPainted('Regalo g0');
        expectOwnGiftsHidden();
      }
      await tester.runAsync(() => finishing);
      await frames(nora: true);
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final stuck in [false, true]) {
    test('the cut with changes of a linked browser never empties the lists '
        '(${stuck ? 'it cannot advance' : 'it advances'})', () async {
      final web = await linkBrowser();
      await pendingSlotAndCut();
      await browserGift(web, 'w0', 'nora');
      await web.acceptRg4PrivacyNotice();
      migration.stuck = stuck;
      await shown();
      final screen = _Screen(a, own: 'aritz', other: 'nora');
      migration.offline.clear();
      Future<void> round() async {
        await sync(a).syncNow();
        await sync(b).syncNow();
        await web.requestSync();
        await wait(500);
      }

      if (stuck) {
        // The service answers stale: the phones still have to ask.
        final attempt = await attemptWithin(const Duration(seconds: 20), round);
        expect(attempt, isNotNull, reason: 'nobody asked for the migration');
        // While it cannot advance, the list stays where it was.
        expect(await floor(a), lessThan(kCommonEnvelopeV4Version));
        expect(await floor(b), lessThan(kCommonEnvelopeV4Version));
        screen.expectSteady({'g0', 'g1', 'g2'});
      }
      final watch = Stopwatch()..start();
      while (watch.elapsed < Duration(seconds: stuck ? 12 : 60) &&
          (stuck || await floor(a) != kCommonEnvelopeV4Version)) {
        await round();
      }
      final cut = await floor(a) == kCommonEnvelopeV4Version;
      printOnFailure('cut: $cut');
      if (stuck) expect(cut, isFalse);
      await family(a).setGiftStatus('g1', GiftStatus.delivered);
      await wait(1500);
      screen.expectSteady({'g0', 'g1', 'g2'});
      if (!stuck) {
        expect(cut, isTrue);
      } else {
        // Unblocked: both phones cut over and keep the concurrent edit.
        migration.stuck = false;
        await eventually(
          () async {
            await round();
            return await floor(a) == kCommonEnvelopeV4Version &&
                await floor(b) == kCommonEnvelopeV4Version;
          },
          timeout: const Duration(seconds: 60),
          reason: 'the cut',
        );
        await wait(1500);
        expect(giftOf(a, 'g1').status, GiftStatus.delivered);
        screen.expectSteady({'g0', 'g1', 'g2'});
      }
    });
  }

  test(
    'a change set aside in a linked browser does not hold the cut back',
    () async {
      final web = await linkBrowser();
      await shown();
      // Published browsers keep here what they could not send.
      final before = web.candidate!;
      final aside = await web.queue.add(
        FamilyDoc.empty(before.listId).set(
          HlcClock(node: web.auth.deviceId, last: before.maxStamp),
          Collections.gifts,
          'g0',
          {'title': 'Web g0'},
        ),
        giftPeople: const {
          'g0': ['nora'],
        },
        setAside: true,
      );
      await a.container.read(_accept.future);
      await b.container.read(_accept.future);
      await web.acceptRg4PrivacyNotice();
      final watch = Stopwatch()..start();
      while (watch.elapsed < const Duration(seconds: 60) &&
          await floor(a) != kCommonEnvelopeV4Version) {
        await sync(a).syncNow();
        await sync(b).syncNow();
        await web.requestSync();
        await wait(100);
      }
      expect(await floor(a), kCommonEnvelopeV4Version);
      // Nothing of it leaves the browser, and it is not lost.
      await web.requestSync();
      expect((await web.queue.entries()).map((e) => e.id), [aside]);
      expect(web.setAsideCount, 1);
      expect(
        a.container
            .read(familyViewProvider)
            .allGifts
            .singleWhere((g) => g.id == 'g0')
            .title,
        'Regalo g0',
      );
    },
  );

  test('the cut to RG 4 never empties the lists', () async {
    await pendingSlotAndCut();
    final screens = [
      _Screen(a, own: 'aritz', other: 'nora'),
      _Screen(b, own: 'nora', other: 'aritz'),
    ];
    migration.offline.clear();
    unawaited(sync(a).syncNow());
    unawaited(sync(b).syncNow());
    await eventually(
      () async =>
          await floor(a) == kCommonEnvelopeV4Version &&
          await floor(b) == kCommonEnvelopeV4Version,
      timeout: const Duration(seconds: 60),
      reason: 'the cut',
    );
    await family(a).setGiftStatus('g1', GiftStatus.delivered);
    await wait(1500);
    expect(a.container.read(isCommonV4ViewProvider), isTrue);
    screens[0].expectSteady({'g0', 'g1', 'g2'});
    screens[1].expectSteady({'h0', 'h1'});
  });

  test('a cut that cannot advance never empties the lists', () async {
    migration.stuck = true;
    await pendingSlotAndCut();
    final screen = _Screen(a, own: 'aritz', other: 'nora');
    final states = <GiftsReadState>[];
    final sub = a.container.listen(
      giftsReadStateProvider,
      (_, state) => states.add(state),
      fireImmediately: true,
    );
    addTearDown(sub.close);
    migration.offline.clear();
    Future<void> round() async {
      await sync(a).syncNow();
      await wait(100);
    }

    // The service answers stale: the phone still has to ask.
    final attempt = await attemptWithin(const Duration(seconds: 20), round);
    expect(attempt, isNotNull, reason: 'the phone never asked to migrate');
    // Each round gives up after four attempts; the next has a new engine.
    for (var i = 0; i < 5; i++) {
      await round();
    }
    // While it cannot advance, the list stays where it was.
    expect(await floor(a), lessThan(kCommonEnvelopeV4Version));
    expect(await floor(b), lessThan(kCommonEnvelopeV4Version));
    screen.expectSteady({'g0', 'g1', 'g2'});
    expect(states, everyElement(GiftsReadState.ready));
    await family(a).setGiftStatus('g1', GiftStatus.delivered);
    await wait(1500);
    expect(await floor(a), lessThan(kCommonEnvelopeV4Version));
    screen.expectSteady({'g0', 'g1', 'g2'});
    expect(states, everyElement(GiftsReadState.ready));
    // Unblocked: both phones cut over and keep the concurrent edit.
    migration.stuck = false;
    await eventually(
      () async {
        await sync(a).syncNow();
        await sync(b).syncNow();
        return await floor(a) == kCommonEnvelopeV4Version &&
            await floor(b) == kCommonEnvelopeV4Version;
      },
      timeout: const Duration(seconds: 60),
      reason: 'the cut',
    );
    await wait(1500);
    expect(giftOf(a, 'g1').status, GiftStatus.delivered);
    screen.expectSteady({'g0', 'g1', 'g2'});
    expect(states, everyElement(GiftsReadState.ready));
  });

  test(
    'while the cut waits for a phone, rounds nobody asked for say nothing',
    () async {
      migration.offline.add('b');
      await a.container.read(_accept.future);
      await b.container.read(_accept.future);
      migration.offline.clear();
      SurpriseMigrationStatus status() =>
          a.container.read(surpriseMigrationStatusProvider);
      // B announces the format and closes the app before it answers. A hears
      // nothing until then, or both could finish the change first.
      migration.offline.add('a');
      await sync(b).syncNow();
      migration.offline
        ..add('b')
        ..remove('a');
      for (
        var i = 0;
        i < 20 && status() != SurpriseMigrationStatus.waiting;
        i++
      ) {
        await sync(a).syncNow();
        await wait(100);
      }
      expect(status(), SurpriseMigrationStatus.waiting);
      expect(await floor(a), lessThan(kCommonEnvelopeV4Version));
      await wait(500);

      final syncId =
          (await a.container.read(familyStoreProvider).readSyncV2())!.syncId;
      final phases = <SyncPhase>[];
      final sub = a.container.listen(
        syncControllerProvider,
        (_, state) => phases.add(state.phase),
      );
      addTearDown(sub.close);
      for (var i = 0; i < 2; i++) {
        worker.dropSockets(syncId);
        await eventually(
          () => worker.watchers(syncId) > 0,
          reason: 'connection $i',
        );
        // Somebody else moves the list on.
        worker.setCommonForTesting(syncId, worker.commonOf(syncId));
        await wait(500);
      }
      expect(phases, isNot(contains(SyncPhase.syncing)));
      expect(status(), SurpriseMigrationStatus.waiting);
      // An edit of this phone does say that it is leaving.
      await family(a).setGiftStatus('g1', GiftStatus.arrived);
      await eventually(
        () => phases.contains(SyncPhase.syncing),
        reason: 'the edit starts',
      );
      await eventually(
        () => phases.last == SyncPhase.synced,
        reason: 'the edit ends',
      );
    },
  );

  test('news in the previous format never empties the lists', () async {
    await shown();
    final screens = [
      _Screen(a, own: 'aritz', other: 'nora'),
      _Screen(b, own: 'nora', other: 'aritz'),
    ];
    await gift(b, 'h1', to: 'aritz');
    await wait(700);
    await person(b, 'leo', 'Leo');
    await wait(700);
    await gift(b, 'l0', to: 'leo');
    await gift(a, 'g3', to: 'nora');
    await wait(700);
    await family(b).setGiftStatus('h0', GiftStatus.delivered);
    await family(a).setGiftStatus('g1', GiftStatus.delivered);
    await sync(a).syncNow();
    await eventually(
      () =>
          painted(a).containsAll({'g3', 'l0'}) &&
          painted(b).containsAll({'h1', 'l0'}),
    );
    screens[0].expectSteady({'g0', 'g1', 'g2'});
    screens[1].expectSteady({'h0'});
  });

  /// B publishes surprises for Leo, and then its phone is Leo's: until A
  /// approves it, its old slot stays in the service.
  Future<void> partnerChangesPerson() async {
    await person(a, 'leo', 'Leo');
    await gift(a, 'l0', to: 'leo');
    await sync(a).syncNow();
    await eventually(() => painted(b).contains('l0'));
    await family(a).activateProtection('leo');
    await oneRound(a);
    await oneRound(b);
    await gift(b, 'l1', to: 'leo');
    final me = (await a.container.read(familyStoreProvider).readSyncV2())!;
    final partner = (await b.container.read(familyStoreProvider).readSyncV2())!;
    await eventually(() async {
      await oneRound(b);
      await oneRound(a);
      return painted(a).contains('l1') &&
          worker.hasSlotForTesting(me.syncId, 'leo', partner.deviceId);
    });
    await family(b).changeSelfPerson('leo');
    await oneRound(b);
    await oneRound(a);
  }

  for (final format in [
    'the previous format',
    'the previous format, with a slot from before the partner changed person',
    'a cut that cannot advance',
    'the cut',
    'RG 4',
  ]) {
    test('writing on this phone never blanks its own page: $format', () async {
      if (format.contains('slot from before')) {
        await partnerChangesPerson();
        final me = (await a.container.read(familyStoreProvider).readSyncV2())!;
        final partner = (await b.container
            .read(familyStoreProvider)
            .readSyncV2())!;
        expect(
          worker.hasSlotForTesting(me.syncId, 'leo', partner.deviceId),
          isTrue,
        );
      }
      if (format.contains('cut') || format == 'RG 4') {
        migration.stuck = format == 'a cut that cannot advance';
        await pendingSlotAndCut();
        migration.offline.clear();
      }
      Future<bool> cut() async =>
          await floor(a) == kCommonEnvelopeV4Version &&
          await floor(b) == kCommonEnvelopeV4Version;
      Future<void> finishCut() => eventually(
        () async {
          await sync(a).syncNow();
          await sync(b).syncNow();
          return cut();
        },
        timeout: const Duration(seconds: 60),
        reason: 'the cut',
      );
      if (format == 'RG 4') {
        await finishCut();
        await eventually(() => a.container.read(isCommonV4ViewProvider));
      }
      await eventually(
        () =>
            painted(a).containsAll({'g0', 'g1', 'g2'}) &&
            a.container.read(giftsReadStateProvider) == GiftsReadState.ready,
      );
      final page = _Page(a, 'nora');
      if (format == 'the cut') {
        unawaited(sync(a).syncNow());
        unawaited(sync(b).syncNow());
      }
      Gift current(String id) => a.container
          .read(familyFullViewProvider)
          .allGifts
          .singleWhere((gift) => gift.id == id);
      Gift edited(Gift gift, {String? title, int? plannedCents}) => Gift(
        id: gift.id,
        recipientId: gift.recipientId,
        title: title ?? gift.title,
        status: gift.status,
        rawStatus: gift.rawStatus,
        plannedCents: plannedCents ?? gift.plannedCents,
        surprise: gift.surprise,
        year: gift.year,
      );
      // Like the editor: only what differs from what it opened is written.
      Future<bool> edit(Gift Function(Gift gift) change) {
        final original = current('g0');
        return family(a).upsertGift(change(original), original: original);
      }

      final writes = <Future<Object?> Function()>[
        () => family(a).setGiftStatus('g0', GiftStatus.arrived),
        () => family(a).setGiftStatus('g0', GiftStatus.delivered),
        () => edit((gift) => edited(gift, title: 'Puzle')),
        () => edit((gift) => edited(gift, plannedCents: 1500)),
        () => gift(a, 'g3', to: 'nora'),
        () => family(a).setGiftStatus('g3', GiftStatus.delivered),
        () => family(a).deleteGift('g2'),
        () => family(a).deleteGiftWithUndo('g1'),
      ];
      for (var i = 0; i < writes.length; i += 2) {
        await oneRound(a);
        final requested = Completer<void>();
        final release = Completer<void>();
        migration.beforeRequest = (name, method, uri) async {
          if (name == 'a' &&
              method == 'GET' &&
              uri.pathSegments.length == 3 &&
              uri.pathSegments[1] == 'lists' &&
              !requested.isCompleted) {
            requested.complete();
            await release.future;
          }
        };
        Future<void>? sending;
        try {
          await writes[i]();
          sending = oneRound(a);
          await requested.future.timeout(const Duration(seconds: 10));
          await writes[i + 1]();
        } finally {
          migration.beforeRequest = null;
          release.complete();
          await sending;
        }
      }
      expect(await family(a).undoDeleteGift('g1'), isTrue);
      if (format == 'the cut') await finishCut();
      await oneRound(a);
      await oneRound(b);
      await eventually(
        () => page.frames.last.gifts['g1'] == 'Regalo g1/bought/null',
      );
      expect(
        await floor(a) == kCommonEnvelopeV4Version,
        format == 'the cut' || format == 'RG 4',
      );
      expect(page.frames.last.gifts, {
        'g0': 'Puzle/delivered/1500',
        'g1': 'Regalo g1/bought/null',
        'g3': 'Regalo g3/delivered/null',
      });
      page.expectNoBlank({'g0'}, own: 'aritz', undone: 'g1');
    });
  }

  test(
    'a slot from before the partner changed person never empties the lists',
    () async {
      await partnerChangesPerson();
      final store = a.container.read(familyStoreProvider);
      final me = (await store.readSyncV2())!;
      final partner = (await b.container
          .read(familyStoreProvider)
          .readSyncV2())!;
      bool stale() =>
          worker.hasSlotForTesting(me.syncId, 'leo', partner.deviceId);
      Future<void> quietRounds(String when) async {
        // The new registry withdraws the projection until it is verified again.
        await eventually(() => painted(a).containsAll({'g0', 'l0'}));
        expect(stale(), isTrue, reason: when);
        final screen = _Screen(a, own: 'aritz', other: 'nora');
        for (var round = 0; round < 5; round++) {
          await sync(a).syncNow();
          await wait(60);
        }
        expect(
          a.container.read(syncControllerProvider).phase,
          SyncPhase.synced,
        );
        screen.expectSteady({'g0', 'g1', 'g2', 'l0'});
      }

      await quietRounds('before the approval');
      // B closes the app: its old slot stays after the approval.
      migration.offline.add('b');
      await sync(a).approveDevice(partner.deviceId);
      await sync(a).syncNow();
      await wait(600);
      await quietRounds('after the approval');
      // B comes back and withdraws it.
      migration.offline.clear();
      final screen = _Screen(a, own: 'aritz', other: 'nora');
      await sync(b).syncNow();
      await eventually(() => !stale());
      await wait(1500);
      screen.expectSteady({'g0', 'g1', 'g2', 'l0'});
    },
  );

  test('a deleted gift does not come back while a round brings news', () async {
    await family(a).deleteGift('g2');
    await eventually(() => !painted(a).contains('g2'));
    final screen = _Screen(a, own: 'aritz', other: 'nora');
    unawaited(gift(b, 'h1', to: 'aritz'));
    await family(a).deleteGiftWithUndo('g1');
    unawaited(sync(b).syncNow());
    await sync(a).syncNow();
    await family(a).flushPendingDeletes();
    await sync(a).syncNow();
    await wait(1000);
    screen.expectSteady({'g0'}, gone: {'g2'});
    final from = screen.frames.indexWhere((f) => !f.containsKey('g1'));
    expect(from, isNonNegative);
    expect(screen.frames.skip(from).where((f) => f.containsKey('g1')), isEmpty);
  });
}
