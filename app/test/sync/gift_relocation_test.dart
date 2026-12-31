import 'dart:convert';
import 'dart:math';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/protected_doc.dart';
import 'package:regalos/core/sync/wish_boundary.dart';

import '../fixtures/v1_1_0_family_doc.dart' as v110;

const _collections = [Collections.gifts, Collections.surprises];
const _people = ['aritz', 'nora', 'leo'];

List<({GiftLocation at, SyncRecord gift})> _live(FamilyDoc doc) => [
  for (final collection in _collections)
    for (final gift in doc.recordsIn(collection))
      if (!gift.isDeleted) (at: (collection, gift.id), gift: gift),
];

FamilyDoc _restart(FamilyDoc doc) => FamilyDoc.fromJson(
  Map<String, Object?>.from(jsonDecode(doc.canonicalJson()) as Map),
);

String _difference(FamilyDoc a, FamilyDoc b) => {
  for (final (old, next) in [(a, b), (b, a)])
    for (final entry in old.collections.entries)
      for (final row in entry.value.values)
        if (row.fields != next.record(entry.key, row.id)?.fields)
          for (final field in row.fields.entries)
            if (field.value != next.record(entry.key, row.id)?.field(field.key))
              '${entry.key}/${row.id}/${field.key}: ${field.value} vs '
                  '${next.record(entry.key, row.id)?.field(field.key)}',
}.join('\n');

void main() {
  test('an RG 4 reader that preserves opaque collections can edit the live ID', () {
    final clock = HlcClock(node: 'aritz');
    final initial = FamilyDoc.empty('family').set(
      clock,
      Collections.surprises,
      'original',
      {'title': 'Telescopio', 'recipientId': 'nora', 'status': 'chosen'},
    );
    final legacyId = movedGiftId(
      listId: initial.listId,
      fromPerson: 'nora',
      giftId: 'original',
      salt: null,
      toPerson: 'leo',
    );
    final currentId = relocatedGiftId(
      listId: initial.listId,
      fromPerson: 'nora',
      giftId: 'original',
      salt: null,
      toPerson: 'leo',
    );
    final gift = initial.record(Collections.surprises, 'original')!;
    final moved = initial.merge(
      giftRelocationDelta(
        listId: initial.listId,
        from: (Collections.surprises, 'original'),
        to: (Collections.surprises, currentId),
        gift: SyncRecord(
          id: currentId,
          fields: {
            ...gift.fields,
            'recipientId': FieldValue(value: 'leo', stamp: clock.now()),
          },
        ),
      ),
    );
    final oldEdit = v110.FamilyDoc.fromJson(moved.toJson())
        .set(clock, Collections.surprises, currentId, {'status': 'bought'});
    final roundTrip = FamilyDoc.fromJson(oldEdit.toJson());
    expect(_live(moved.merge(roundTrip)).single.gift['status'], 'bought');

    final legacyMove = v110.FamilyDoc.fromJson(initial.toJson())
        .set(clock, Collections.surprises, legacyId, {
          'title': 'Telescopio',
          'recipientId': 'leo',
          'status': 'bought',
        })
        .delete(clock, Collections.surprises, 'original');
    // The unlinked tombstone is final. Its legacy successor keeps its own ID
    // and fields even when the new client independently chose the same person.
    final legacy = FamilyDoc.fromJson(legacyMove.toJson());
    expect(_live(roundTrip.merge(legacy)).single.gift.id, legacyId);
    expect(_live(legacy.merge(roundTrip)).single.gift['status'], 'bought');

    final exported = moved.commonBoundary(
      format: kCommonEnvelopeV4Version,
      purpose: FamilyDocPurpose.publicCopy,
      pendingGiftTransfers: const {},
    );
    expect(exported.recordsIn(Collections.giftRelocations), isEmpty);
    expect(_live(exported), isEmpty);
    expect(
      moved.wishBoundary().recordsIn(Collections.giftRelocations),
      isEmpty,
    );
  });

  test('relocations have one result across three replicas and restarts', () {
    final random = Random(541736);
    var deletedTrials = 0;
    var liveTrials = 0;
    var visibilityChanges = 0;
    var legacyMoves = 0;
    final orders = [
      [0, 1, 2],
      [0, 2, 1],
      [1, 0, 2],
      [1, 2, 0],
      [2, 0, 1],
      [2, 1, 0],
    ];
    for (var trial = 0; trial < 240; trial++) {
      const start = Hlc(millis: 100, counter: 0, node: 'aritz');
      final expected = <String, FieldValue>{
        'title': const FieldValue(value: 'Telescopio', stamp: start),
        'recipientId': const FieldValue(value: 'nora', stamp: start),
        'status': const FieldValue(value: 'chosen', stamp: start),
      };
      final initial = FamilyDoc(
        listId: 'family',
        collections: {
          Collections.surprises: {
            'original': SyncRecord(id: 'original', fields: expected),
          },
        },
      );
      final replicas = List.filled(3, initial);
      final inFlight = <FamilyDoc>[initial];
      var hasDelete = false;
      for (var round = 0; round < 36; round++) {
        final device = random.nextInt(3);
        var doc = replicas[device];
        final op = random.nextInt(9);
        final live = _live(doc);
        if (op == 0) {
          doc = doc.merge(inFlight[random.nextInt(inFlight.length)]);
        } else if (op == 1) {
          doc = _restart(doc);
        } else if (live.isNotEmpty) {
          final (:at, :gift) = live.single;
          final writer = HlcClock(node: _people[device]);
          final wall = Clock.fixed(
            DateTime.fromMillisecondsSinceEpoch(101 + round),
          );
          withClock(wall, () {
            if (op == 2 || op == 3) {
              final before = gift['recipientId']! as String;
              final to = _people
                  .where((person) => person != before)
                  .toList()[random.nextInt(2)];
              final id = relocatedGiftId(
                listId: doc.listId,
                fromPerson: before,
                giftId: gift.id,
                salt: null,
                toPerson: to,
              );
              final recipient = FieldValue(value: to, stamp: writer.now());
              expected['recipientId'] = recipient;
              doc = doc.merge(
                giftRelocationDelta(
                  listId: doc.listId,
                  from: at,
                  to: (
                    to == 'aritz' ? Collections.gifts : Collections.surprises,
                    id,
                  ),
                  gift: SyncRecord(
                    id: id,
                    fields: {...gift.fields, 'recipientId': recipient},
                  ),
                ),
              );
            } else if (op == 7) {
              final person = gift['recipientId']! as String;
              final target = at.$1 == Collections.gifts
                  ? Collections.surprises
                  : Collections.gifts;
              final id = target == Collections.surprises
                  ? gift.id
                  : publishedGiftId(
                      listId: doc.listId,
                      personId: person,
                      giftId: gift.id,
                      salt: '',
                      rev: 0,
                    );
              if (doc.record(target, id) == null) {
                doc = doc.merge(
                  giftRelocationDelta(
                    listId: doc.listId,
                    from: at,
                    to: (target, id),
                    gift: SyncRecord(id: id, fields: gift.fields),
                    placementStamp: writer.now(),
                  ),
                );
                visibilityChanges++;
              }
            } else if (op == 8) {
              if (at.$1 == Collections.gifts) {
                final before = gift['recipientId'];
                final person = _people.firstWhere((person) => person != before);
                final edited = v110.FamilyDoc.fromJson(doc.toJson())
                    .setChanged(writer, at.$1, at.$2, {'recipientId': person});
                final received = FamilyDoc.fromJson(edited.toJson());
                expected['recipientId'] = received
                    .record(at.$1, at.$2)!
                    .field('recipientId')!;
                doc = doc.merge(received);
                legacyMoves++;
              }
            } else if (op == 4 && trial.isEven) {
              doc = doc.deleteCommonGift(writer, at.$1, at.$2);
              hasDelete = true;
            } else {
              final (name, value) = switch (op) {
                4 => ('note', 'Detalle $round'),
                5 => ('status', 'bought'),
                _ => ('priceCents', round.isEven ? round * 100 : null),
              };
              doc = doc.set(writer, at.$1, at.$2, {name: value});
              expected[name] = doc.record(at.$1, at.$2)!.field(name)!;
            }
          });
        }
        replicas[device] = doc;
        inFlight.add(doc);
      }

      final reference = replicas.reduce((a, b) => a.merge(b));
      for (final order in orders) {
        final [a, b, c] = order.map((i) => replicas[i]).toList();
        final left = _restart(a.merge(b)).merge(c);
        final right = a.merge(_restart(b.merge(c)));
        expect(
          left.sameContents(reference),
          isTrue,
          reason: left.sameContents(reference)
              ? null
              : 'trial $trial, $order\n${_difference(left, reference)}',
        );
        expect(
          right.sameContents(reference),
          isTrue,
          reason: right.sameContents(reference)
              ? null
              : 'trial $trial, $order\n${_difference(right, reference)}',
        );
        expect(left.merge(right).sameContents(reference), isTrue);
      }
      // Old messages can arrive again after every device has converged.
      inFlight.shuffle(random);
      for (final stale in inFlight) {
        final repeated = reference.merge(stale);
        expect(
          repeated.sameContents(reference),
          isTrue,
          reason: repeated.sameContents(reference)
              ? null
              : 'trial $trial\n${_difference(repeated, reference)}',
        );
      }

      final live = _live(reference);
      if (hasDelete) {
        deletedTrials++;
        expect(live, isEmpty);
        expect(reference.tombstonesWithContent(), isEmpty);
      } else {
        liveTrials++;
        expect(live.single.gift.fields, expected, reason: 'trial $trial');
      }
    }
    expect(deletedTrials, greaterThan(45));
    expect(liveTrials, greaterThan(100));
    expect(visibilityChanges, greaterThan(500));
    expect(legacyMoves, greaterThan(150));
  });
}
