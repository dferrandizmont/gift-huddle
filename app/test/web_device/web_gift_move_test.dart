import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/protected_doc.dart' show kPublishSaltField;
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/sync/data/sync_transport.dart';
import 'package:regalos/features/web_device/application/legacy_queue_migration.dart';
import 'package:regalos/features/web_device/application/pending_queue.dart';
import 'package:regalos/features/web_device/application/web_gift_move.dart';
import 'package:regalos/features/web_device/application/web_sync_engine.dart';

import 'web_gift_move_support.dart';

/// The two halves of a move as the service holds them in [doc]: the live
/// records titled [title] and where each one is.
List<(String, String)> liveCopies(
  FamilyDoc doc, [
  String title = 'Telescopio',
]) => [
  for (final collection in [Collections.gifts, Collections.surprises])
    for (final record in doc.recordsIn(collection))
      if (!record.isDeleted && record['title'] == title)
        (collection, record['recipientId']! as String),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a clean gift tombstone does not confirm an older live edit', () {
    final clock = HlcClock(node: 'phone');
    final edit = FamilyDoc.empty('family')
        .set(clock, Collections.surprises, 'old', {'note': 'De la web'});
    final moved = edit.delete(clock, Collections.surprises, 'old');
    expect(
      isEntryCoveredByConfirmedRg4(PendingEntry('edit', edit), moved),
      isFalse,
    );
  });

  for (final move in [true, false]) {
    test(
      'reopening after a lost response confirms a local create and ${move ? 'move' : 'delete'}',
      () async {
        final f = MoveFamily();
        await f.setUp();
        await f.web.upsertGift(fullGift('g1', 'nora'));
        if (move) {
          expect(await f.moveOnWeb('Telescopio', 'leo'), GiftWriteResult.saved);
        } else {
          await f.web.deleteGift('g1');
        }
        expect(await f.queue.entries(), hasLength(2));
        f.transport.loseNextPutResponse = true;
        await expectLater(
          f.engine.sync(),
          throwsA(isA<SyncTransportException>()),
        );
        final confirmed = await f.remote();
        expect(
          confirmed.record(Collections.surprises, 'g1')!.isDeleted,
          isTrue,
        );
        expect(liveCopies(confirmed), [
          if (move) (Collections.surprises, 'leo'),
        ]);
        final puts = f.transport.puts;
        await f.reopenWeb();
        expect(await f.queue.entries(), isEmpty);
        expect(f.transport.puts, puts);
        expect(liveCopies(await f.remote()), liveCopies(confirmed));
        expect(f.webTitles, [if (move) 'leo: Telescopio']);
      },
    );
  }

  test(
    'a create is still unconfirmed when the move successor is missing',
    () async {
      final f = MoveFamily();
      await f.setUp();
      await f.web.upsertGift(fullGift('g1', 'nora'));
      expect(await f.moveOnWeb('Telescopio', 'leo'), GiftWriteResult.saved);
      f.transport.loseNextPutResponse = true;
      await expectLater(
        f.engine.sync(),
        throwsA(isA<SyncTransportException>()),
      );
      final doc = await f.remote();
      final origin = doc.record(Collections.surprises, 'g1')!;
      expect(origin.isDeleted, isTrue);
      await f.publish(
        FamilyDoc(
          listId: doc.listId,
          collections: {
            ...doc.collections,
            Collections.surprises: {'g1': origin},
          },
        ),
      );

      await f.reopenWeb();
      expect(
        (await f.queue.entries()).any(
          (entry) => entry.newGifts.contains('g1') && entry.setAside,
        ),
        isTrue,
      );
      expect(liveCopies(await f.remote()), isEmpty);
    },
  );

  test('saves during a fixed upload are sent in the following round', () async {
    final f = MoveFamily();
    await f.setUp();
    await f.web.upsertGift(fullGift('g1', 'nora'));
    final sending = Completer<void>();
    final release = Completer<void>();
    f.transport.beforeNextPut = () async {
      sending.complete();
      await release.future;
    };
    final syncing = f.engine.sync();
    await sending.future;
    try {
      for (var i = 2; i <= 5; i++) {
        await f.web.upsertGift(fullGift('g$i', 'nora'));
      }
      expect(await f.queue.entries(), hasLength(5));
    } finally {
      release.complete();
      await syncing;
    }
    expect(await f.queue.entries(), isEmpty);
    expect(liveCopies(await f.remote()), hasLength(5));
    expect(f.transport.puts, 2);
  });

  group('every pair the web person may see', () {
    for (final (name, policies) in [
      ('protected to protected', {'nora': true, 'leo': true}),
      ('common to protected', {'nora': false, 'leo': true}),
      ('protected to common', {'nora': true, 'leo': false}),
      ('common to common', {'nora': false, 'leo': false}),
      ('nobody ever chose', <String, bool>{}),
      ('from protected to one who never chose', {'nora': true}),
      ('from one who never chose to protected', {'leo': true}),
    ]) {
      for (final madeOnPhone in [true, false]) {
        test(
          '$name, added from ${madeOnPhone ? 'a phone' : 'the web'}',
          () async {
            final f = MoveFamily();
            await f.setUp(policies: policies);
            if (madeOnPhone) {
              await f.aritz.controller.upsertGift(fullGift('g1', 'nora'));
              await f.push(f.aritz);
              await f.syncWeb();
            } else {
              await f.web.upsertGift(fullGift('g1', 'nora'));
              await f.syncWeb();
            }
            expect(f.webTitles, ['nora: Telescopio']);
            final original = f.webGift('Telescopio').toFields();

            expect(
              await f.moveOnWeb(
                'Telescopio',
                'leo',
                edits: {'note': 'Sin trípode'},
              ),
              GiftWriteResult.saved,
            );
            expect(f.webTitles, ['leo: Telescopio'], reason: 'shown at once');
            expect(f.engine.setAsideCount, 0);

            await f.syncWeb();
            expect(await f.queue.entries(), isEmpty);
            expect(f.engine.setAsideCount, 0);
            expect(f.engine.discardedSecretCount, 0);
            expect(f.webTitles, ['leo: Telescopio']);
            expect(f.webGift('Telescopio').toFields(), {
              ...original,
              'recipientId': 'leo',
              'note': 'Sin trípode',
            });

            for (final phone in [f.aritz, f.leo, f.nora]) {
              await f.pull(phone);
            }
            final onPhone = (await f.viewOf(f.aritz))
                .toFamilyView(currentYear: 2026)
                .allGifts
                .single;
            expect(onPhone.toFields(), {
              ...original,
              'recipientId': 'leo',
              'note': 'Sin trípode',
            });
            // Leo never sees it, and Nora sees it only as what it is now.
            expect(await f.phoneGifts(f.leo), isEmpty);
            expect(await f.phoneGifts(f.nora), ['leo: Telescopio']);

            // Never two, never none, and never in the open for who is hidden.
            for (final doc in f.served.skip(2)) {
              final copies = liveCopies(doc);
              expect(copies, hasLength(1));
              if (policies[copies.single.$2] == true) {
                expect(copies.single.$1, Collections.surprises);
              }
            }
          },
        );
      }
    }
  });

  group('a cut at each step', () {
    late MoveFamily f;
    setUp(() async {
      f = MoveFamily();
      await f.setUp();
      await f.aritz.controller.upsertGift(fullGift('g1', 'nora'));
      await f.push(f.aritz);
      await f.syncWeb();
      for (final phone in [f.leo, f.nora]) {
        await f.pull(phone);
      }
    });

    /// The move arrived whole, once, and to nobody who must not see it.
    Future<void> arrivedOnce() async {
      expect(await f.queue.entries(), isEmpty);
      expect(f.engine.setAsideCount, 0);
      expect(f.engine.discardedSecretCount, 0);
      expect(f.webTitles, ['leo: Telescopio']);
      for (final phone in [f.aritz, f.leo, f.nora]) {
        await f.pull(phone);
      }
      expect(await f.phoneGifts(f.aritz), ['leo: Telescopio']);
      expect(await f.phoneGifts(f.nora), ['leo: Telescopio']);
      expect(await f.phoneGifts(f.leo), isEmpty);
      for (final doc in f.served.skip(1)) {
        expect(liveCopies(doc), hasLength(1));
        expect(liveCopies(doc).single.$1, Collections.surprises);
      }
    }

    test('the web closes right after saving', () async {
      await f.moveOnWeb('Telescopio', 'leo');
      // Nothing left the browser: every phone still has it for Nora.
      await f.pull(f.leo);
      expect(await f.phoneGifts(f.leo), ['nora: Telescopio']);
      expect(f.transport.puts, 0);
      await f.reopenWeb();
      await arrivedOnce();
    });

    test('the network fails during the upload', () async {
      await f.moveOnWeb('Telescopio', 'leo');
      f.transport.failNextPut = true;
      await expectLater(
        f.engine.sync(),
        throwsA(isA<SyncTransportException>()),
      );
      expect(liveCopies(await f.remote()), [(Collections.surprises, 'nora')]);
      expect(f.webTitles, ['leo: Telescopio']);
      await f.reopenWeb();
      await arrivedOnce();
    });

    test('the answer of the upload is lost and the web closes', () async {
      await f.moveOnWeb('Telescopio', 'leo');
      f.transport.loseNextPutResponse = true;
      await expectLater(
        f.engine.sync(),
        throwsA(isA<SyncTransportException>()),
      );
      expect(await f.queue.entries(), hasLength(1));
      // Whole for whoever reads it now, before the web knows.
      expect(liveCopies(await f.remote()), [(Collections.surprises, 'leo')]);
      final puts = f.transport.puts;
      await f.reopenWeb();
      expect(f.transport.puts, puts, reason: 'recognised, not sent again');
      await arrivedOnce();
    });

    test('the answer is lost and a phone changes the gift meanwhile', () async {
      await f.moveOnWeb('Telescopio', 'leo');
      f.transport.loseNextPutResponse = true;
      await expectLater(
        f.engine.sync(),
        throwsA(isA<SyncTransportException>()),
      );
      await f.pull(f.aritz);
      final moved = (await f.viewOf(f.aritz))
          .toFamilyView(currentYear: 2026)
          .allGifts
          .single;
      expect(
        await f.aritz.controller.setGiftStatus(moved.id, GiftStatus.bought),
        isTrue,
      );
      await f.push(f.aritz);
      await f.reopenWeb();
      await arrivedOnce();
      expect(f.webGift('Telescopio').status, GiftStatus.bought);
    });
  });

  group('two devices at once', () {
    late MoveFamily f;
    Future<void> open({Map<String, bool>? policies}) async {
      f = MoveFamily();
      await f.setUp(policies: policies ?? const {'nora': true, 'leo': true});
      await f.aritz.controller.upsertGift(fullGift('g1', 'nora'));
      await f.push(f.aritz);
      await f.syncWeb();
      await f.pull(f.leo);
      await f.pull(f.nora);
    }

    test(
      'a phone move keeps a purchase already confirmed by the web',
      () async {
        await open();
        expect(
          await f.moveOnPhone(f.aritz, 'Telescopio', 'leo'),
          GiftWriteResult.saved,
        );
        expect(await f.web.setGiftStatus('g1', GiftStatus.bought), isTrue);
        await f.syncWeb();
        expect(await f.queue.entries(), isEmpty);
        expect(f.webGift('Telescopio').status, GiftStatus.bought);

        f.aritz.container.invalidate(familyControllerProvider);
        await f.aritz.container.read(familyControllerProvider.future);
        await f.pull(f.aritz);
        await f.push(f.aritz);
        await f.reopenWeb();
        expect(liveCopies(await f.remote()), hasLength(1));
        expect(f.webTitles, ['leo: Telescopio']);
        expect(f.webGift('Telescopio').status, GiftStatus.bought);
        await f.pull(f.leo);
        expect(await f.phoneGifts(f.leo), isEmpty);
      },
    );

    test('two offline phones move one gift to different people', () async {
      await open();
      expect(
        await f.moveOnPhone(f.leo, 'Telescopio', 'casa'),
        GiftWriteResult.saved,
      );
      final gift = (await f.viewOf(f.leo))
          .giftRecord(f.leo.common.recordsIn(Collections.gifts).single.id)!;
      expect(
        await f.leo.controller.setGiftStatus(gift.id, GiftStatus.bought),
        isTrue,
      );
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(
        await f.moveOnPhone(f.aritz, 'Telescopio', 'leo'),
        GiftWriteResult.saved,
      );
      await f.push(f.aritz);
      await f.push(f.leo);
      await f.reopenWeb();
      expect(liveCopies(await f.remote()), hasLength(1));
      expect(f.webTitles, ['leo: Telescopio']);
      expect(f.webGift('Telescopio').status, GiftStatus.bought);
    });

    test(
      'a 412 keeps the queued destination ID and the other branch edits',
      () async {
        await open();
        await f.moveOnPhone(f.leo, 'Telescopio', 'casa');
        final moved = (await f.viewOf(f.leo))
            .toFamilyView(currentYear: 2026)
            .allGifts
            .single;
        await f.leo.controller.setGiftStatus(moved.id, GiftStatus.bought);
        await f.moveOnWeb('Telescopio', 'leo', edits: {'note': 'De la web'});
        final promised = f.webGift('Telescopio').id;
        f.transport.beforeNextPut = () => f.push(f.leo);

        await f.syncWeb();
        expect(f.transport.puts, 2);
        expect(await f.queue.entries(), isEmpty);
        await f.reopenWeb();
        expect(liveCopies(await f.remote()), hasLength(1));
        expect(f.webGift('Telescopio').id, promised);
        expect(f.webGift('Telescopio').status, GiftStatus.bought);
        expect(f.webGift('Telescopio').note, 'De la web');
      },
    );

    for (final moveFirst in [true, false]) {
      test(
        'an offline deletion ends the moved gift (move first: $moveFirst)',
        () async {
          await open();
          await f.moveOnPhone(f.aritz, 'Telescopio', 'leo');
          await f.leo.controller.deleteGift('g1');
          await f.push(moveFirst ? f.aritz : f.leo);
          await f.push(moveFirst ? f.leo : f.aritz);
          await f.reopenWeb();
          expect(liveCopies(await f.remote()), isEmpty);
          expect(f.webTitles, isEmpty);
        },
      );
    }

    test('an authorized queued web deletion follows a phone move', () async {
      await open();
      await f.moveOnPhone(f.aritz, 'Telescopio', 'leo');
      await f.web.deleteGift('g1');
      await f.push(f.aritz);
      await f.syncWeb();
      expect(await f.queue.entries(), isEmpty);
      expect(liveCopies(await f.remote()), isEmpty);
    });

    test('an edit of a phone that arrives first goes with the gift', () async {
      await open();
      await f.moveOnWeb('Telescopio', 'leo', edits: {'note': 'De la web'});
      f.transport.beforeNextPut = () async {
        await f.aritz.controller.setGiftStatus('g1', GiftStatus.bought);
        await f.push(f.aritz);
      };
      await f.syncWeb();
      expect(f.webTitles, ['leo: Telescopio']);
      expect(f.webGift('Telescopio').status, GiftStatus.bought);
      expect(f.webGift('Telescopio').note, 'De la web');
      expect(await f.queue.entries(), isEmpty);
      await f.pull(f.aritz);
      expect(await f.phoneGifts(f.aritz), ['leo: Telescopio']);
    });

    test('a queued edit follows a gift moved by a phone', () async {
      await open();
      final gift = f.webGift('Telescopio');
      expect(
        await f.web.upsertGiftResult(
          withFields(gift, {'note': 'De la web'}),
          original: gift,
        ),
        GiftWriteResult.saved,
      );
      await f.moveOnPhone(f.aritz, 'Telescopio', 'leo');
      await f.push(f.aritz);
      await f.reopenWeb();
      expect(f.webTitles, ['leo: Telescopio']);
      expect(f.webGift('Telescopio').note, 'De la web');
      expect(await f.queue.entries(), isEmpty);
      await f.pull(f.leo);
      expect(await f.phoneGifts(f.leo), isEmpty);
    });

    test('a converted private edit follows a gift moved by a phone', () async {
      await open();
      final doc = await f.remote();
      final clock = HlcClock(node: kMoveWebId, last: doc.maxStamp);
      await f.queue.add(
        FamilyDoc.empty(doc.listId)
            .set(clock, Collections.surprises, 'g1', {'note': 'De la web'}),
        giftPeople: {
          'g1': ['nora'],
        },
        commonV4: true,
        legacyInboxPerson: 'nora',
      );
      await f.moveOnPhone(f.aritz, 'Telescopio', 'leo');
      await f.push(f.aritz);
      await f.reopenWeb();
      expect(f.webTitles, ['leo: Telescopio']);
      expect(f.webGift('Telescopio').note, 'De la web');
      expect(await f.queue.entries(), isEmpty);
      await f.pull(f.leo);
      expect(await f.phoneGifts(f.leo), isEmpty);
    });

    for (final (name, policies) in [
      ('protected', {'nora': true, 'leo': true}),
      ('without a choice', <String, bool>{}),
    ]) {
      test('a phone makes the same move first ($name)', () async {
        await open(policies: policies);
        await f.moveOnWeb('Telescopio', 'leo', edits: {'note': 'De la web'});
        // A change made on the moved gift while it waits.
        await f.web.setGiftStatus(
          f.webGift('Telescopio').id,
          GiftStatus.wrapped,
        );
        expect(
          await f.moveOnPhone(f.aritz, 'Telescopio', 'leo'),
          GiftWriteResult.saved,
        );
        await f.push(f.aritz);
        await f.syncWeb();
        expect(liveCopies(await f.remote()), hasLength(1));
        expect(f.webTitles, ['leo: Telescopio']);
        expect(f.webGift('Telescopio').note, 'De la web');
        expect(f.webGift('Telescopio').status, GiftStatus.wrapped);
        expect(await f.queue.entries(), isEmpty);
        expect(f.engine.setAsideCount, 0);
        expect(f.engine.discardedSecretCount, 0);
      });

      test('a phone moves it to someone else ($name)', () async {
        await open(policies: policies);
        expect(
          await f.moveOnPhone(f.aritz, 'Telescopio', 'casa'),
          GiftWriteResult.saved,
        );
        // Later than the phone: the web is the last word.
        await Future<void>.delayed(const Duration(milliseconds: 5));
        await f.moveOnWeb('Telescopio', 'leo', edits: {'note': 'De la web'});
        await f.web.setGiftStatus(
          f.webGift('Telescopio').id,
          GiftStatus.wrapped,
        );
        await f.push(f.aritz);
        await f.syncWeb();
        expect(liveCopies(await f.remote()), hasLength(1));
        expect(f.webTitles, ['leo: Telescopio']);
        expect(f.webGift('Telescopio').note, 'De la web');
        expect(f.webGift('Telescopio').status, GiftStatus.wrapped);
        expect(await f.queue.entries(), isEmpty);
        expect(f.engine.setAsideCount, 0);
        await f.pull(f.aritz);
        expect(await f.phoneGifts(f.aritz), ['leo: Telescopio']);
      });

      test('a later move of a phone wins ($name)', () async {
        await open(policies: policies);
        await f.moveOnWeb('Telescopio', 'leo', edits: {'note': 'De la web'});
        await Future<void>.delayed(const Duration(milliseconds: 5));
        await f.moveOnPhone(f.aritz, 'Telescopio', 'casa');
        await f.push(f.aritz);
        await f.syncWeb();
        expect(liveCopies(await f.remote()), hasLength(1));
        expect(f.webTitles, ['casa: Telescopio']);
        expect(f.webGift('Telescopio').note, 'De la web');
        expect(await f.queue.entries(), isEmpty);
        expect(f.engine.setAsideCount, 0);
      });
    }

    test(
      'deleted, or taken to the web person: the same, and it is said',
      () async {
        final seen = <Object>[];
        for (final hidden in [false, true]) {
          await open();
          await f.moveOnWeb('Telescopio', 'leo');
          await f.web.setGiftStatus(
            f.webGift('Telescopio').id,
            GiftStatus.wrapped,
          );
          if (hidden) {
            await f.pull(f.nora);
            final doc = await f.remote();
            final clock = HlcClock(node: 'leo-phone', last: doc.maxStamp);
            await f.leo.controller.mergeCommon(
              doc.delete(clock, Collections.surprises, 'g1').set(
                clock,
                Collections.surprises,
                'g-hidden',
                {...fullFields('aritz')},
              ),
              fromNode: 'leo-phone',
            );
          } else {
            await f.leo.controller.deleteGift('g1');
          }
          await f.push(f.leo);
          await f.syncWeb();
          expect(await f.queue.entries(), isEmpty);
          expect(f.engine.discardedSecretCount, greaterThan(0));
          seen.add((
            f.webTitles.join(),
            f.engine.setAsideCount,
            f.engine.discardedSecretCount,
          ));
        }
        expect(seen.first, seen.last);
      },
    );

    test(
      'the new person is deleted first: the gift stays, and it is said',
      () async {
        await open();
        await f.moveOnWeb('Telescopio', 'casa', edits: {'note': 'De la web'});
        final doc = await f.remote();
        final clock = HlcClock(node: 'aritz-phone', last: doc.maxStamp);
        await f.aritz.controller.mergeCommon(
          doc.delete(clock, Collections.recipients, 'casa'),
          fromNode: 'aritz-phone',
        );
        await f.push(f.aritz);
        await f.syncWeb();
        expect(f.webTitles, ['nora: Telescopio']);
        expect(f.webGift('Telescopio').note, 'De la web');
        expect(f.engine.discardedSecretCount, 1);
        expect(f.engine.setAsideCount, 0);
        expect(await f.queue.entries(), isEmpty);
      },
    );

    test('the new person hides their gifts while the move waits', () async {
      await open(policies: const {'nora': false, 'leo': false});
      await f.moveOnWeb('Telescopio', 'leo');
      final doc = await f.remote();
      final clock = HlcClock(node: 'leo-phone', last: doc.maxStamp);
      await f.leo.controller.mergeCommon(
        doc.set(clock, Collections.policies, 'leo', {
          'hideOwnGifts': true,
          'rev': 2,
        }),
        fromNode: 'leo-phone',
      );
      await f.push(f.leo);
      await f.syncWeb();
      expect(liveCopies(await f.remote()), [(Collections.surprises, 'leo')]);
      expect(await f.queue.entries(), isEmpty);
      expect(f.engine.setAsideCount, 0);
    });
  });

  test('from somebody without a phone, as the QA of 1.0.17 found it', () async {
    final f = MoveFamily();
    await f.setUp(policies: const {});
    await f.aritz.controller.upsertGift(fullGift('g1', 'casa'));
    await f.push(f.aritz);
    await f.syncWeb();
    expect(liveCopies(await f.remote()), [(Collections.gifts, 'casa')]);
    // It closed as if saved and stayed with the old person, set aside.
    expect(await f.moveOnWeb('Telescopio', 'leo'), GiftWriteResult.saved);
    expect(f.engine.setAsideCount, 0);
    expect(f.webTitles, ['leo: Telescopio']);
    await f.syncWeb();
    expect(liveCopies(await f.remote()), [(Collections.surprises, 'leo')]);
    // What was in the open is empty now.
    expect(
      (await f.remote()).record(Collections.gifts, 'g1')!.hasTombstoneContent,
      isFalse,
    );
    await f.pull(f.aritz);
    expect(await f.phoneGifts(f.aritz), ['leo: Telescopio']);
    await f.pull(f.leo);
    expect(await f.phoneGifts(f.leo), isEmpty);
  });

  test('there and back, and on to another person', () async {
    final f = MoveFamily();
    await f.setUp();
    await f.web.upsertGift(fullGift('g1', 'nora'));
    for (final person in ['leo', 'nora', 'leo', 'casa', 'nora']) {
      expect(await f.moveOnWeb('Telescopio', person), GiftWriteResult.saved);
      expect(f.webTitles, ['$person: Telescopio']);
    }
    await f.syncWeb();
    expect(liveCopies(await f.remote()), [(Collections.surprises, 'nora')]);
    await f.pull(f.aritz);
    expect(await f.phoneGifts(f.aritz), ['nora: Telescopio']);
    expect(await f.queue.entries(), isEmpty);
  });

  test(
    'a move that cannot be saved says so and leaves nothing behind',
    () async {
      final f = MoveFamily();
      await f.setUp();
      await f.web.upsertGift(fullGift('g1', 'nora'));
      await f.syncWeb();
      final original = f.webGift('Telescopio');
      final shown = f.engine.candidate!;
      // The gift changed hands after the editor read it.
      final clock = HlcClock(node: 'x', last: shown.maxStamp);
      final stale = shown.set(clock, Collections.gifts, original.id, {
        'recipientId': 'casa',
      });
      await expectLater(
        f.engine.save(
          stale,
          stale.set(clock, Collections.gifts, original.id, {
            'recipientId': 'leo',
          }),
        ),
        throwsA(isA<WebOperationException>()),
      );
      // Never to the person of this web.
      await expectLater(
        f.moveOnWeb('Telescopio', 'aritz'),
        throwsA(isA<WebOperationException>()),
      );
      expect(await f.queue.entries(), isEmpty);
      expect(f.engine.setAsideCount, 0);
    },
  );

  group('Undo after a move', () {
    late MoveFamily f;
    setUp(() async {
      f = MoveFamily();
      await f.setUp();
      await f.web.upsertGift(fullGift('g1', 'nora'));
      await f.web.upsertGift(fullGift('g2', 'nora', title: 'Puzle'));
      await f.syncWeb();
    });

    for (final sent in [false, true]) {
      test('deleting the moved gift (${sent ? 'sent' : 'waiting'})', () async {
        await f.moveOnWeb('Telescopio', 'leo');
        if (sent) await f.syncWeb();
        final id = f.webGift('Telescopio').id;
        expect(await f.web.deleteGiftWithUndo(id), isTrue);
        expect(f.webTitles, ['nora: Puzle']);
        expect(await f.web.undoDeleteGift(id), isTrue);
        expect(f.webTitles, ['leo: Telescopio', 'nora: Puzle']);
        await f.syncWeb();
        expect(liveCopies(await f.remote()), [(Collections.surprises, 'leo')]);

        expect(await f.web.deleteGiftWithUndo(id), isTrue);
        await f.syncWeb();
        expect(liveCopies(await f.remote()), isEmpty);
        expect(f.webTitles, ['nora: Puzle']);
        expect(await f.queue.entries(), isEmpty);
        expect(f.engine.setAsideCount, 0);
      });
    }

    test('a deletion waiting for Undo survives the move of another', () async {
      expect(await f.web.deleteGiftWithUndo('g2'), isTrue);
      await f.moveOnWeb('Telescopio', 'leo');
      expect(f.webTitles, ['leo: Telescopio']);
      expect(await f.web.undoDeleteGift('g2'), isTrue);
      expect(f.webTitles, ['leo: Telescopio', 'nora: Puzle']);
      await f.syncWeb();
      expect(f.webTitles, ['leo: Telescopio', 'nora: Puzle']);
      expect(await f.queue.entries(), isEmpty);
    });
  });

  group('changes set aside by earlier versions', () {
    test('an in-place move follows a salted gift moved by a phone', () async {
      final f = MoveFamily();
      await f.setUp(
        seed: (doc, clock) => doc.set(clock, Collections.surprises, 'g1', {
          ...fullFields('nora'),
          kPublishSaltField: 'original-salt',
        }),
      );
      final remote = await f.remote();
      await f.moveOnPhone(f.aritz, 'Telescopio', 'casa');
      await f.push(f.aritz);
      final clock = HlcClock(
        node: kMoveWebId,
        last: (await f.remote()).maxStamp,
      );
      await f.queue.add(
        FamilyDoc.empty(remote.listId)
            .set(clock, Collections.gifts, 'g1', {'recipientId': 'leo'}),
        commonV4: true,
        setAside: true,
        giftPeople: {
          'g1': ['nora', 'leo'],
        },
        giftSourceSalts: {'g1': 'original-salt'},
      );
      await f.syncWeb();
      expect(liveCopies(await f.remote()).single.$2, 'leo');
    });

    test('following a moved gift keeps an unrelated rejection', () async {
      final f = MoveFamily();
      await f.setUp(
        seed: (doc, clock) =>
            doc.set(clock, Collections.surprises, 'g1', fullFields('nora')),
      );
      final doc = await f.remote();
      final clock = HlcClock(node: kMoveWebId, last: doc.maxStamp);
      await f.queue.add(
        FamilyDoc.empty(doc.listId)
            .delete(clock, Collections.recipients, 'casa')
            .set(clock, Collections.surprises, 'g1', {'requestedBy': null}),
        commonV4: true,
        setAside: true,
        giftPeople: {
          'g1': ['nora'],
        },
      );
      await f.moveOnPhone(f.aritz, 'Telescopio', 'leo');
      await f.push(f.aritz);
      await f.syncWeb();
      expect(
        (await f.remote()).record(Collections.recipients, 'casa')!.isDeleted,
        isFalse,
      );
      expect((await f.queue.entries()).single.setAside, isTrue);
    });

    /// Exactly what the web up to 1.0.17 left in the vault.
    Future<void> aside(
      MoveFamily f,
      Map<String, Object?> changes, {
      String id = 'g1',
      bool commonV4 = true,
    }) async {
      final doc = await f.remote();
      final clock = HlcClock(node: kMoveWebId, last: doc.maxStamp);
      await f.queue.add(
        FamilyDoc.empty(doc.listId).set(clock, Collections.gifts, id, changes),
        giftPeople: {
          id: ['nora', changes['recipientId']! as String],
        },
        commonV4: commonV4,
        setAside: true,
      );
    }

    Future<MoveFamily> open({
      Map<String, bool> policies = const {'nora': true, 'leo': true},
    }) async {
      final f = MoveFamily();
      await f.setUp(policies: policies);
      await f.aritz.controller.upsertGift(fullGift('g1', 'nora'));
      await f.push(f.aritz);
      return f;
    }

    for (final commonV4 in [true, false]) {
      for (final policies in [
        {'nora': true, 'leo': true},
        {'nora': true, 'leo': false},
        <String, bool>{},
      ]) {
        test(
          'they are sent (${commonV4 ? 'RG 4' : 'older'}, $policies)',
          () async {
            final f = await open(policies: policies);
            await aside(f, {
              'recipientId': 'leo',
              'title': 'Telescopio',
              'note': 'De la web',
            }, commonV4: commonV4);
            await f.syncWeb();
            expect(f.webTitles, ['leo: Telescopio']);
            expect(f.webGift('Telescopio').note, 'De la web');
            expect(f.webGift('Telescopio').plannedCents, 4500);
            expect(f.engine.setAsideCount, 0);
            expect(f.engine.discardedSecretCount, 0);
            expect(await f.queue.entries(), isEmpty);
            await f.pull(f.aritz);
            expect(await f.phoneGifts(f.aritz), ['leo: Telescopio']);
            await f.pull(f.leo);
            expect(await f.phoneGifts(f.leo), isEmpty);
          },
        );
      }
    }

    test('the same move tried several times arrives once', () async {
      final f = await open();
      for (final note in ['Uno', 'Dos', 'Tres']) {
        await aside(f, {'recipientId': 'leo', 'note': note});
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await f.syncWeb();
      expect(liveCopies(await f.remote()), hasLength(1));
      expect(f.webTitles, ['leo: Telescopio']);
      expect(f.webGift('Telescopio').note, 'Tres');
      expect(f.engine.setAsideCount, 0);
      expect(await f.queue.entries(), isEmpty);
    });

    test('a later change of the same gift goes with it', () async {
      final f = await open();
      await aside(f, {'recipientId': 'leo'});
      await f.web.reloadStoredCandidate();
      await f.engine.sync();
      final doc = await f.remote();
      final gift = f.webGift('Telescopio');
      expect(gift.recipientId, 'leo');
      // Queued by 1.0.17 after the one that stayed aside.
      final clock = HlcClock(node: kMoveWebId, last: doc.maxStamp);
      await aside(f, {'recipientId': 'casa'}, id: gift.id);
      await f.queue.add(
        FamilyDoc.empty(doc.listId)
            .set(clock, Collections.surprises, gift.id, {'status': 'wrapped'}),
        giftPeople: {
          gift.id: ['leo'],
        },
        commonV4: true,
      );
      await f.syncWeb();
      expect(f.webTitles, ['casa: Telescopio']);
      expect(f.webGift('Telescopio').status, GiftStatus.wrapped);
      expect(liveCopies(await f.remote()), hasLength(1));
      expect(f.engine.setAsideCount, 0);
      expect(await f.queue.entries(), isEmpty);
    });

    test(
      'done meanwhile on a phone: nothing changes and nothing is said',
      () async {
        final f = await open();
        await aside(f, {'recipientId': 'leo'});
        await Future<void>.delayed(const Duration(milliseconds: 5));
        await f.moveOnPhone(f.aritz, 'Telescopio', 'leo');
        await f.push(f.aritz);
        final puts = f.transport.puts;
        await f.syncWeb();
        expect(f.transport.puts, puts);
        expect(f.webTitles, ['leo: Telescopio']);
        expect(f.engine.setAsideCount, 0);
        expect(f.engine.discardedSecretCount, 0);
        expect(await f.queue.entries(), isEmpty);
      },
    );

    test('the gift is gone: it is explained, not kept for ever', () async {
      final f = await open();
      await aside(f, {'recipientId': 'leo'});
      await f.aritz.controller.deleteGift('g1');
      await f.push(f.aritz);
      await f.syncWeb();
      expect(f.webTitles, isEmpty);
      expect(f.engine.setAsideCount, 0);
      expect(f.engine.discardedSecretCount, 1);
      expect(await f.queue.entries(), isEmpty);
      await f.syncWeb();
      expect(f.engine.discardedSecretCount, 1, reason: 'said once');
    });

    test('a move waits for a new gift still in the legacy inbox', () async {
      final f = MoveFamily();
      await f.setUp();
      final doc = await f.remote();
      final clock = HlcClock(node: kMoveWebId, last: doc.maxStamp);
      final gift = FamilyDoc.empty(doc.listId)
          .set(clock, Collections.gifts, 'g1', fullFields('nora'));
      final id = await f.queue.add(
        gift,
        inboxPerson: 'nora',
        giftPeople: {
          'g1': ['nora'],
        },
        newGifts: {'g1'},
      );
      await f.vault.saveData({
        ...f.vault.opened.data,
        kWebInboxField: encodeWebInboxHistory({
          'nora': [
            WebInboxRecord(epoch: 1, revision: 1, ids: {id}),
          ],
        }),
      });
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await aside(f, {'recipientId': 'leo'}, commonV4: false);
      final edit = await f.queue.add(
        FamilyDoc.empty(doc.listId)
            .set(clock, Collections.surprises, 'g1', {'status': 'bought'}),
        giftPeople: {
          'g1': ['leo'],
        },
        commonV4: true,
      );

      await f.reopenWeb();
      expect(
        (await f.queue.entries())
            .singleWhere((entry) => entry.id == edit)
            .setAside,
        isFalse,
      );
      expect((await f.queue.entries()).where((e) => e.setAside), hasLength(1));
      expect(f.engine.giftMovesWaitingForInbox, 1);
      expect(f.engine.discardedSecretCount, 0);
      expect(f.transport.puts, 0);

      await f.publish(
        doc.merge(
          FamilyDoc(
            listId: doc.listId,
            collections: {
              Collections.surprises: gift.collections[Collections.gifts]!,
            },
          ),
        ),
      );
      await f.syncWeb();
      expect(f.webTitles, ['leo: Telescopio']);
      expect(f.webGift('Telescopio').status, GiftStatus.bought);
      expect(liveCopies(await f.remote()), hasLength(1));
      expect(await f.queue.entries(), isEmpty);
    });

    test('a private source conflict cannot report an inbox hold', () async {
      final f = MoveFamily();
      await f.setUp(
        seed: (doc, clock) => doc
            .set(clock, Collections.surprises, 'g1', fullFields('nora'))
            .merge(
              doc.set(clock, Collections.surprises, 'g1', fullFields('aritz')),
            ),
      );
      final doc = await f.remote();
      final edit = FamilyDoc.empty(doc.listId).set(
        HlcClock(node: kMoveWebId, last: doc.maxStamp),
        Collections.gifts,
        'g1',
        {'recipientId': 'leo'},
      );
      final plan = planGiftMoves(
        PendingEntry(
          'move',
          edit,
          giftPeople: {
            'g1': ['nora', 'leo'],
          },
        ),
        doc,
        f.engine.personView!,
        node: kMoveWebId,
        inboxGifts: {'g1'},
      )!;
      expect(plan.hold, isNull);
      expect(plan.lost, isTrue);
    });

    test('a recipient conflict holds a move in the queue', () async {
      final f = MoveFamily();
      await f.setUp(
        seed: (doc, clock) {
          final one = doc.set(
            clock,
            Collections.surprises,
            'g1',
            fullFields('nora'),
          );
          final two = doc.set(
            clock,
            Collections.surprises,
            'g1',
            fullFields('leo'),
          );
          return one.merge(two);
        },
      );
      await aside(f, {'recipientId': 'leo'});
      await f.syncWeb();
      expect(await f.queue.entries(), hasLength(1));
      expect(f.engine.giftMoveConflictCount, 1);
      expect(f.engine.discardedSecretCount, 0);
      expect(f.webTitles, isEmpty);
      expect(f.transport.puts, 0);
    });
  });
}
