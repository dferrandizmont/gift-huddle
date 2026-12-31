import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/protected_doc.dart';
import 'package:regalos/core/sync/wish_boundary.dart';

import '../fixtures/v1_1_0_family_doc.dart' as v110;
import '../fixtures/v1_1_0_gift_writes.dart';

const gifts = Collections.gifts;
const surprises = Collections.surprises;

v110.FamilyDoc old(FamilyDoc doc) => v110.FamilyDoc.fromJson(doc.toJson());
FamilyDoc current(v110.FamilyDoc doc) => FamilyDoc.fromJson(doc.toJson());

HlcClock writer(String node, [int last = 0]) => HlcClock(
  node: node,
  last: Hlc(millis: last, counter: 0, node: node),
);

FamilyDoc seed(String collection, {int count = 1}) =>
    withClock(Clock.fixed(DateTime.fromMillisecondsSinceEpoch(100)), () {
      final clock = writer('aritz');
      var doc = FamilyDoc.empty('family');
      for (var i = 0; i < count; i++) {
        doc = doc.set(clock, collection, 'gift$i', {
          'recipientId': 'nora',
          'title': 'Gift $i',
          'status': 'bought',
        });
      }
      return doc;
    });

Map<GiftLocation, SyncRecord> live(FamilyDoc doc) => {
  for (final collection in [gifts, surprises])
    for (final record in doc.recordsIn(collection))
      if (!record.isDeleted) (collection, record.id): record,
};

FamilyDoc place(
  FamilyDoc doc,
  GiftLocation from,
  GiftLocation to, {
  required Hlc stamp,
  String? recipient,
}) {
  final original = doc.record(from.$1, from.$2)!;
  return doc.merge(
    giftRelocationDelta(
      listId: doc.listId,
      from: from,
      to: to,
      placementStamp: stamp,
      gift: SyncRecord(
        id: to.$2,
        fields: {
          ...original.fields,
          if (recipient != null)
            'recipientId': FieldValue(value: recipient, stamp: stamp),
        },
      ),
    ),
  );
}

List<String> visible(FamilyDoc doc) => [
  for (final record in live(doc).values)
    '${record['recipientId']}: ${record['title']}',
]..sort();

({FamilyDoc modern, FamilyDoc legacy, FamilyDoc server, int latePuts})
runMixedRounds(FamilyDoc modern, v110.FamilyDoc legacy, FamilyDoc server) {
  var latePuts = 0;
  for (var round = 0; round < 8; round++) {
    var puts = 0;
    final incoming = old(server);
    var merged = legacy.merge(incoming);
    final clock = HlcClock(node: 'leo', last: merged.maxStamp);
    for (final (collection, id) in legacy.staleTombstonesIn(incoming, merged)) {
      merged = merged.delete(clock, collection, id);
    }
    legacy = merged;
    if (!incoming.covers(legacy)) {
      server = current(legacy);
      puts++;
    }
    modern = modern.merge(server);
    if (!server.covers(modern)) {
      server = modern;
      puts++;
    }
    if (round >= 6) latePuts += puts;
  }
  return (
    modern: modern,
    legacy: current(legacy),
    server: server,
    latePuts: latePuts,
  );
}

void settleMixed(
  FamilyDoc modern,
  v110.FamilyDoc legacy,
  FamilyDoc server, {
  required List<String> expected,
}) {
  final settled = runMixedRounds(modern, legacy, server);
  expect(visible(settled.modern), expected);
  expect(visible(settled.legacy), expected);
  expect(settled.server.sameContents(settled.modern), isTrue);
  expect(settled.server.sameContents(settled.legacy), isTrue);
  expect(settled.latePuts, 0);
}

FamilyDoc exchange(FamilyDoc doc) => doc.commonBoundary(
  format: kCommonEnvelopeV4Version,
  purpose: FamilyDocPurpose.exchange,
  pendingGiftTransfers: const {},
);

FamilyDoc importCopy(
  FamilyDoc local,
  FamilyDoc incoming, {
  required bool legacy,
}) {
  if (legacy) {
    final before = old(local);
    final copy = old(incoming);
    var merged = before.merge(copy);
    final clock = HlcClock(node: 'leo', last: merged.maxStamp);
    for (final (collection, id) in before.staleTombstonesIn(copy, merged)) {
      merged = merged.delete(clock, collection, id);
    }
    return current(merged);
  }
  var merged = local.merge(incoming);
  final clock = HlcClock(node: 'leo', last: merged.maxStamp);
  for (final (collection, id) in local.staleTombstonesIn(incoming, merged)) {
    merged = merged.delete(clock, collection, id);
  }
  return merged;
}

FamilyDoc moveFourGifts(FamilyDoc initial) {
  var moved = initial;
  for (var i = 0; i < 4; i++) {
    moved = place(
      moved,
      (gifts, 'gift$i'),
      (gifts, 'moved$i'),
      stamp: Hlc(millis: 200, counter: i, node: 'aritz'),
      recipient: 'leo',
    );
  }
  return moved;
}

void main() {
  test('F1 a 1.1.0 phone imports a file made before a synced move', () {
    final initial = seed(gifts, count: 4);
    final moved = moveFourGifts(initial);
    final legacy = importCopy(moved, exchange(initial), legacy: true);
    settleMixed(
      moved,
      old(legacy),
      moved,
      expected: [for (var i = 0; i < 4; i++) 'leo: Gift $i'],
    );
  });

  for (final (label, legacy, laterEdit) in [
    ('F2 1.1.0', true, false),
    ('F2b current', false, false),
    ('F5 current, later edit at the original location', false, true),
  ]) {
    test('$label imports a file with the move and then the original gift', () {
      final initial = seed(gifts, count: 4);
      final moved = moveFourGifts(initial);
      final beforeMove = laterEdit
          ? initial.set(writer('nora', 250), gifts, 'gift0', {
              'note': 'Updated',
            })
          : initial;
      final receiver = importCopy(
        importCopy(initial, exchange(moved), legacy: legacy),
        exchange(beforeMove),
        legacy: legacy,
      );
      final returned = importCopy(moved, exchange(receiver), legacy: false);
      for (final doc in [receiver, returned]) {
        expect(live(doc).keys, unorderedEquals(live(moved).keys));
        expect(
          live(doc).values.map((row) => row['recipientId']),
          everyElement('leo'),
        );
      }
    });
  }

  test('F3 a 1.1.0 reader cannot reopen a retired destination', () {
    final initial = seed(gifts);
    final first = place(
      initial,
      (gifts, 'gift0'),
      (gifts, 'moved'),
      stamp: const Hlc(millis: 200, counter: 0, node: 'aritz'),
      recipient: 'leo',
    );
    final protected = place(
      first,
      (gifts, 'moved'),
      (surprises, 'moved'),
      stamp: const Hlc(millis: 210, counter: 0, node: 'aritz'),
    );
    final second = place(
      initial,
      (gifts, 'gift0'),
      (gifts, 'moved'),
      stamp: const Hlc(millis: 300, counter: 0, node: 'nora'),
      recipient: 'leo',
    );
    final legacy = old(protected);
    final settled = runMixedRounds(second.merge(protected), legacy, protected);
    expect(visible(settled.modern), ['leo: Gift 0']);
    expect(visible(settled.legacy), isEmpty);
    expect(settled.latePuts, 4);
  });

  test('an in-place ordinary move loses a gift to a concurrent cascade', () {
    final setup = writer('aritz');
    final initial = seed(gifts)
        .set(setup, Collections.recipients, 'nora', {'name': 'Nora'})
        .set(setup, Collections.recipients, 'leo', {'name': 'Leo'});
    final clock = HlcClock(node: 'nora', last: initial.maxStamp);
    final cascade = initial
        .delete(clock, Collections.recipients, 'nora')
        .deleteCommonGift(clock, gifts, 'gift0', person: 'nora');
    final inPlace = current(
      old(initial).setChanged(
        HlcClock(node: 'aritz', last: initial.maxStamp),
        gifts,
        'gift0',
        {'recipientId': 'leo'},
      ),
    );
    final linked = place(
      initial,
      (gifts, 'gift0'),
      (gifts, 'moved'),
      stamp: inPlace.record(gifts, 'gift0')!.field('recipientId')!.stamp,
      recipient: 'leo',
    );
    for (final (left, right) in [(inPlace, cascade), (cascade, inPlace)]) {
      expect(live(left.merge(right)), isEmpty);
      final legacyRelay = old(left).merge(old(right));
      expect(legacyRelay.record(gifts, 'gift0')!.isDeleted, isTrue);
      expect(legacyRelay.record(gifts, 'gift0')!['title'], isNull);
    }
    for (final merged in [
      cascade.merge(linked),
      linked.merge(cascade),
      current(old(cascade).merge(old(linked))).reconcileGiftRelocations(),
    ]) {
      final gift = live(merged).values.single;
      expect(gift['recipientId'], 'leo');
      expect(gift['title'], 'Gift 0');
      expect(gift['status'], 'bought');
    }
  });

  for (final activate in [true, false]) {
    test('B1 concurrent protection activate=$activate keeps all gifts', () {
      withClock(Clock.fixed(DateTime.fromMillisecondsSinceEpoch(200)), () {
        final source = activate ? gifts : surprises;
        final target = activate ? surprises : gifts;
        final initial = seed(source, count: 4);
        final newClock = writer('aritz');
        final oldClock = writer('leo', 200);
        var modern = initial;
        final legacy = transitionVisibilityV110(
          old(initial),
          oldClock,
          'nora',
          activate: activate,
        );
        for (final record in initial.recordsIn(source)) {
          final id = activate
              ? record.id
              : publishedGiftId(
                  listId: initial.listId,
                  personId: 'nora',
                  giftId: record.id,
                  salt: '',
                  rev: 0,
                );
          modern = place(
            modern,
            (source, record.id),
            (target, id),
            stamp: newClock.now(),
          );
        }

        final fromNew = modern.merge(current(legacy));
        final fromOld = current(legacy.merge(old(modern)))
            .reconcileGiftRelocations();
        for (final merged in [
          fromNew,
          fromOld,
          current(legacy).merge(modern),
        ]) {
          expect(
            live(merged).map((key, record) => MapEntry(key, record.fields)),
            live(modern).map((key, record) => MapEntry(key, record.fields)),
          );
          expect(fromNew.sameContents(merged), isTrue);
        }
        for (final server in [modern, current(legacy)]) {
          settleMixed(
            modern,
            legacy,
            server,
            expected: [for (var i = 0; i < 4; i++) 'nora: Gift $i'],
          );
        }

        final location = live(fromNew).keys.first;
        final removed = legacy.delete(oldClock, location.$1, location.$2);
        final deletion = fromNew.merge(current(removed));
        expect(live(deletion).keys, isNot(contains(location)));
        expect(live(deletion), hasLength(3));
      });
    });
  }

  for (final losingBranch in [false, true]) {
    test('G1 1.1.0 recipient edit wins, losing branch=$losingBranch', () {
      final initial = seed(gifts);
      final modernClock = writer('aritz');
      final legacyClock = writer('leo');
      withClock(Clock.fixed(DateTime.fromMillisecondsSinceEpoch(300)), () {
        final sent = place(
          initial,
          (gifts, 'gift0'),
          (gifts, 'first'),
          stamp: const Hlc(millis: 200, counter: 0, node: 'aritz'),
          recipient: 'leo',
        );
        final legacy = old(sent).setChanged(legacyClock, gifts, 'first', {
          'recipientId': 'aritz',
          'note': 'Updated',
        });
        final modern = losingBranch
            ? place(
                initial,
                (gifts, 'gift0'),
                (surprises, 'second'),
                stamp: const Hlc(millis: 250, counter: 0, node: 'aritz'),
                recipient: 'nora',
              )
            : sent;
        final merged = modern.merge(current(legacy));
        final entry = live(merged).entries.single;
        expect(entry.key.$1, gifts);
        expect(entry.value['note'], 'Updated');
        expect(entry.value['recipientId'], 'aritz');
        expect(merged.relocatedGiftAt('gift0'), entry.key);
        for (final server in [modern, current(legacy)]) {
          settleMixed(modern, legacy, server, expected: ['aritz: Gift 0']);
        }
        final again = withClock(
          Clock.fixed(DateTime.fromMillisecondsSinceEpoch(400)),
          () => place(
            merged,
            entry.key,
            (surprises, 'third'),
            stamp: modernClock.now(),
            recipient: 'leo',
          ),
        );
        settleMixed(again, legacy, again, expected: ['leo: Gift 0']);
      });
    });
  }

  test('G2 a 1.1.0 refresh does not turn a cascade into a gift deletion', () {
    final initial = seed(gifts);
    final cascade = initial.deleteCommonGift(
      writer('aritz'),
      gifts,
      'gift0',
      person: 'nora',
    );
    final refreshed = old(cascade)
        .delete(HlcClock(node: 'leo', last: cascade.maxStamp), gifts, 'gift0');
    final moved = place(
      initial,
      (gifts, 'gift0'),
      (surprises, 'second'),
      stamp: const Hlc(millis: 250, counter: 0, node: 'leo'),
      recipient: 'aritz',
    );
    final newer = current(refreshed);
    expect(live(moved.merge(newer)).values.single['recipientId'], 'aritz');
    expect(live(newer.merge(moved)).values.single['recipientId'], 'aritz');
    settleMixed(moved, refreshed, newer, expected: ['aritz: Gift 0']);
  });

  test('M1 a held linked gift does not archive its own merged projection', () {
    final initial = seed(gifts);
    final branch = place(
      initial,
      (gifts, 'gift0'),
      (surprises, 'gift0'),
      stamp: const Hlc(millis: 200, counter: 0, node: 'aritz'),
    );
    final incompatible = FamilyDoc.empty(initial.listId).set(
      writer('leo'),
      surprises,
      'gift0',
      {'recipientId': 'leo', 'title': 'Gift 0'},
    );
    final held = branch.merge(incompatible);
    expect(held.hasGiftRecipientConflict('gift0'), isTrue);
    expect(
      held.recordsIn(Collections.surpriseConflicts).single.fields,
      hasLength(2),
    );
    expect(held.merge(held).sameContents(held), isTrue);
    expect(held.merge(branch).sameContents(held), isTrue);
    expect(held.merge(incompatible).sameContents(held), isTrue);
    final edited = initial.set(writer('aritz'), gifts, 'gift0', {
      'note': 'Update',
    });
    expect(
      held.merge(edited).sameContents(branch.merge(incompatible.merge(edited))),
      isTrue,
    );
  });
}
