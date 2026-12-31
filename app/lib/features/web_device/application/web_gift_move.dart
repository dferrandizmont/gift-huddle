import 'dart:convert';

import '../../../core/sync/access_policy.dart';
import '../../../core/sync/family_doc.dart';
import '../../../core/sync/hlc.dart';
import '../../../core/sync/model.dart';
import '../../../core/sync/person_view.dart';
import '../../../core/sync/protected_doc.dart';
import '../../../core/sync/protected_envelope.dart';
import 'legacy_queue_migration.dart' show rg4DeltaOn;
import 'pending_queue.dart';

// Moving a gift to another person from the web, in RG 4 (ADR 0011).
//
// A surprise keeps its recipient for life, so a move ends the record and
// creates another one with a new ID. Both halves are one queue entry and one
// PUT of the common: no device can ever read one without the other. It is
// the same operation, with the same new ID, that a phone does
// (`_writeCommonV4Gift`), so any phone that reads RG 4 collects it as is.
//
// The entry is fitted again to the common it is about to join, because other
// devices may have edited, moved or deleted the gift since it was queued.

/// Fields of a surprise that belong to its place and never move with it.
const _placeFields = {kPublishSaltField, kMovedInField, kWebNewField};

/// Longest chain of moves that is followed to find where a gift is now.
const _maxMoves = 16;

/// What [planGiftMoves] decided for one entry.
final class GiftMovePlan {
  const GiftMovePlan(
    this.entry, {
    this.lost = false,
    this.ids = const {},
    this.hold,
    this.waitingIds = const {},
  });

  /// The entry as it can be published now; null when nothing is left to send.
  final PendingEntry? entry;

  /// Whether something of the change can no longer be applied (the gift or
  /// the new person is gone). The user is told, never silently.
  final bool lost;

  /// The IDs this entry had promised to later entries of the queue and the
  /// gift each one is now (null: none).
  final Map<String, String?> ids;

  final GiftMoveHold? hold;
  final Set<String> waitingIds;
}

enum GiftMoveHold { inbox, recipientConflict, unlocatedSource }

/// Whether [entry] was set aside only because it changes who a gift is for.
/// Versions up to 1.0.17 queued it as an edit of `recipientId`, which no
/// common can take once either person is protected.
bool isSetAsideGiftMove(PendingEntry entry) =>
    entry.setAside &&
    (entry.moves.isNotEmpty || _movedRecords(entry).isNotEmpty);

/// The records of [entry] that ask for another person in place, as the family
/// controller writes them.
Map<String, SyncRecord> _movedRecords(PendingEntry entry) {
  if (entry.isLegacyPrivate || entry.publishAfter != null) return const {};
  for (final collection in entry.delta.collections.entries) {
    if (collection.value.isNotEmpty &&
        collection.key != Collections.gifts &&
        collection.key != Collections.givers) {
      return const {};
    }
  }
  final gifts = entry.delta.collections[Collections.gifts] ?? const {};
  final moved = {
    for (final record in gifts.values)
      if (_asksForAnotherPerson(entry, record)) record.id: record,
  };
  // Before RG 4 the other gifts of the entry have no known collection.
  return !entry.commonV4 && moved.length != gifts.length ? const {} : moved;
}

bool _asksForAnotherPerson(PendingEntry entry, SyncRecord record) {
  final to = record['recipientId'];
  final people = {...?entry.giftPeople[record.id]};
  return !record.isDeleted &&
      to is String &&
      people.length == 2 &&
      people.contains(to) &&
      !entry.newGifts.contains(record.id) &&
      !entry.moves.containsKey(record.id);
}

/// Fits the gift moves of [entry] to [base]: the common it is about to join,
/// seen by this web as [view]. Null when the entry moves no gift.
///
/// [moved] tells where the earlier entries of the queue took each gift.
///
/// The result only depends on its arguments, so planning again over the same
/// common gives the same entry. Nothing here grants a permission: the engine
/// still checks the planned entry like any other.
GiftMovePlan? planGiftMoves(
  PendingEntry entry,
  FamilyDoc base,
  PersonView view, {
  required String node,
  Map<String, String?> moved = const {},
  Set<String> inboxGifts = const {},
}) {
  final inPlace = _movedRecords(entry);
  if (inPlace.isEmpty && entry.moves.isEmpty) return null;

  final collections = {
    for (final collection in entry.delta.collections.entries)
      collection.key: Map<String, SyncRecord>.of(collection.value),
  };
  final giftPeople = Map<String, List<String>>.of(entry.giftPeople);
  final newGifts = Set<String>.of(entry.newGifts);
  final moves = <String, GiftMove>{};
  final ids = <String, String?>{};
  var lost = false;
  GiftMoveHold? hold;

  void put(String collection, SyncRecord record, String person) {
    (collections[collection] ??= {})[record.id] = record;
    giftPeople[record.id] = [person];
  }

  void take(String id) {
    collections[Collections.gifts]?.remove(id);
    collections[Collections.surprises]?.remove(id);
    giftPeople.remove(id);
    newGifts.remove(id);
  }

  void plan(
    String promised,
    GiftMove move,
    SyncRecord wanted, {
    GiftLocation? original,
  }) {
    final to = move.toPerson;
    final now = _currentGift(
      base,
      view,
      id: move.fromId,
      person: move.fromPerson,
      salt: move.salt,
      preferredPerson: to,
    );
    if (now == null) {
      if (inboxGifts.contains(move.fromId) &&
          !base.hasGiftRecipientConflict(move.fromId) &&
          base.record(Collections.gifts, move.fromId) == null &&
          base.record(Collections.surprises, move.fromId) == null) {
        hold ??= GiftMoveHold.inbox;
        return;
      }
      lost = true;
      ids[promised] = null;
      return;
    }
    final (:collection, :record) = now;
    if (record == null) {
      hold = GiftMoveHold.recipientConflict;
      return;
    }
    final person = record['recipientId']! as String;
    final asked = wanted.field('recipientId')!;
    final canMove =
        livePeopleOf(base).contains(to) &&
        !receivesNoGifts(base, to) &&
        !view.ownPeople.contains(to);
    if (!canMove) lost = true;
    final public = publishedPolicy(base, to)?.hideOwnGifts == false;
    final witnessed =
        base.relocatedGiftAt(move.fromId) != null ||
            (collection, record.id) == original
        ? original
        : null;
    final from = witnessed ?? (collection!, record.id);
    final keepPlacement = witnessed != null;
    final id = relocatedGiftId(
      listId: base.listId,
      fromPerson: keepPlacement ? move.fromPerson : person,
      giftId: from.$2,
      salt: keepPlacement ? move.salt : record[kPublishSaltField],
      toPerson: to,
    );
    final wins = asked.stamp > record.field('recipientId')!.stamp;
    if (!canMove || (!keepPlacement && (person == to || !wins))) {
      // It is already where it has to be, or it can stay in its record: only
      // the fields written after the ones it has now.
      final edits = {
        for (final field in wanted.fields.entries)
          if (!_placeFields.contains(field.key) &&
              field.key != 'recipientId' &&
              !_covered(record.field(field.key), field.value))
            field.key: field.value,
      };
      ids[promised] = record.id;
      if (edits.isEmpty) return;
      put(collection!, SyncRecord(id: record.id, fields: edits), person);
      return;
    }
    if (base.hasGiftRecipientConflict(id)) {
      if (_visibleConflict(base, view, id)) {
        hold = GiftMoveHold.recipientConflict;
      } else {
        lost = true;
        ids[promised] = null;
      }
      return;
    }
    final target = public ? Collections.gifts : Collections.surprises;
    final stamp = _after(record, asked.stamp, node);
    put(
      from.$1,
      SyncRecord(
        id: from.$2,
        fields: {
          for (final name in record.fields.keys)
            name: FieldValue(value: null, stamp: stamp),
          kDeletedField: FieldValue(value: true, stamp: stamp),
        },
      ),
      keepPlacement ? move.fromPerson : person,
    );
    put(
      target,
      SyncRecord(
        id: id,
        fields: keepPlacement ? wanted.fields : _newest(record, wanted),
      ),
      to,
    );
    newGifts.add(id);
    moves[id] = keepPlacement
        ? move
        : GiftMove(
            fromId: from.$2,
            fromPerson: person,
            toPerson: to,
            salt: record[kPublishSaltField]?.toString(),
          );
    if (id != promised) ids[promised] = id;
  }

  for (final queued in entry.moves.entries) {
    final wanted =
        entry.delta.record(Collections.surprises, queued.key) ??
        entry.delta.record(Collections.gifts, queued.key);
    take(queued.key);
    take(queued.value.fromId);
    if (wanted != null) {
      plan(
        queued.key,
        queued.value,
        wanted,
        original: queued.value.sourceIn(entry.delta),
      );
    }
  }
  for (final record in inPlace.values) {
    final to = record['recipientId']! as String;
    final move = GiftMove(
      fromId: moved[record.id] ?? record.id,
      fromPerson: entry.giftPeople[record.id]!.firstWhere((p) => p != to),
      toPerson: to,
      salt: entry.giftSourceSalts[record.id],
    );
    take(record.id);
    plan(record.id, move, record);
  }

  if (hold != null) {
    return GiftMovePlan(
      null,
      hold: hold,
      waitingIds: Set.unmodifiable({...inPlace.keys, ...entry.moves.keys}),
    );
  }
  collections.removeWhere((_, records) => records.isEmpty);
  final planned = collections.isEmpty
      ? null
      : entry.copyWith(
          delta: FamilyDoc(
            listId: entry.delta.listId,
            collections: collections,
          ),
          giftPeople: giftPeople,
          newGifts: newGifts,
          moves: moves,
          setAside: false,
          commonV4: true,
        );
  if (planned != null && moves.isNotEmpty) {
    final merged = base.merge(rg4DeltaOn(planned, base));
    for (final id in moves.keys) {
      final destination = merged.relocatedGiftAt(id);
      if (destination != null && destination.$2 != id) {
        ids[id] = destination.$2;
      }
    }
    for (final item in ids.entries.toList()) {
      final id = item.value;
      if (id == null) continue;
      final destination = merged.relocatedGiftAt(id);
      if (destination != null) ids[item.key] = destination.$2;
    }
  }
  return GiftMovePlan(planned, lost: lost, ids: ids);
}

/// Retargets queued edits and deletions to a successor the viewer can see.
PendingEntry rebaseMovedGiftEdits(
  PendingEntry entry,
  FamilyDoc base,
  PersonView view,
) {
  if (entry.setAside ||
      !entry.commonV4 ||
      entry.moves.isNotEmpty ||
      entry.publishAfter != null) {
    return entry;
  }
  final ids = <String, String>{};
  for (final collection in [Collections.gifts, Collections.surprises]) {
    for (final record in entry.delta.recordsIn(collection)) {
      final people = entry.giftPeople[record.id];
      if (people == null ||
          people.length != 1 ||
          view.giftCollection(record.id) == collection ||
          view.ownPeople.contains(people.single)) {
        continue;
      }
      if (record.isDeleted) {
        final destination = base.relocatedGiftAt(record.id);
        if (destination != null &&
            view.giftCollection(destination.$2) == destination.$1) {
          ids[record.id] = destination.$2;
        }
        continue;
      }
      if (record.fields.containsKey('recipientId') ||
          record.fields.keys.any(_placeFields.contains) ||
          entry.newGifts.contains(record.id)) {
        continue;
      }
      final now = _currentGift(
        base,
        view,
        id: record.id,
        person: people.single,
        salt: entry.giftSourceSalts[record.id],
      );
      if (now?.record case final SyncRecord successor) {
        ids[record.id] = successor.id;
      }
    }
  }
  if (ids.isEmpty) return entry;
  return followMovedGifts(entry, ids, view)!;
}

/// Whether [entry] only edits gifts or reservations that are gone: there is
/// nothing left to change, as on a phone. Decided from [view] alone, so a gift
/// that is now for this web's own person looks like a deleted one. A gift that
/// has not arrived yet is not gone.
bool editsOnlyGoneGifts(PendingEntry entry, FamilyDoc base, PersonView view) {
  if (!entry.commonV4 ||
      entry.setAside ||
      entry.publishAfter != null ||
      entry.moves.isNotEmpty ||
      entry.newGifts.isNotEmpty ||
      entry.newPlans.isNotEmpty) {
    return false;
  }
  var edits = 0;
  for (final MapEntry(key: collection, value: records)
      in entry.delta.collections.entries) {
    for (final record in records.values) {
      edits++;
      if (record.isDeleted || base.record(collection, record.id) == null) {
        return false;
      }
      if (collection == Collections.wishPlans) {
        if (view.doc.record(collection, record.id)?.isDeleted == false) {
          return false;
        }
        continue;
      }
      final people = entry.giftPeople[record.id];
      if ((collection != Collections.gifts &&
              collection != Collections.surprises) ||
          record.fields.containsKey('recipientId') ||
          people == null ||
          people.length != 1 ||
          _currentGift(
                base,
                view,
                id: record.id,
                person: people.single,
                salt: entry.giftSourceSalts[record.id],
              ) !=
              null) {
        return false;
      }
    }
  }
  return edits > 0;
}

/// [entry] with the gifts of [ids] under the ID each one has now in [view]. A
/// change on a gift that is gone leaves the entry. The same entry when it
/// touches none; a null entry when nothing is left.
PendingEntry? followMovedGifts(
  PendingEntry entry,
  Map<String, String?> ids,
  PersonView view,
) {
  final gifts = [
    for (final collection in [Collections.gifts, Collections.surprises])
      ...?entry.delta.collections[collection]?.values,
  ];
  if (!gifts.any((r) => ids.containsKey(r.id)) &&
      !entry.moves.values.any((m) => ids.containsKey(m.fromId))) {
    return entry;
  }
  final placed = <String, Map<String, SyncRecord>>{
    for (final collection in entry.delta.collections.entries)
      if (collection.key != Collections.gifts &&
          collection.key != Collections.surprises)
        collection.key: collection.value,
  };
  final giftPeople = Map<String, List<String>>.of(entry.giftPeople);
  final giftSourceSalts = Map<String, String>.of(entry.giftSourceSalts);
  final moves = Map<String, GiftMove>.of(entry.moves);
  for (final collection in [Collections.gifts, Collections.surprises]) {
    for (final record
        in entry.delta.collections[collection]?.values ??
            const <SyncRecord>[]) {
      if (!ids.containsKey(record.id)) {
        (placed[collection] ??= {})[record.id] = record;
        continue;
      }
      giftPeople.remove(record.id);
      giftSourceSalts.remove(record.id);
      final id = ids[record.id];
      final now = id == null ? null : view.giftRecord(id);
      if (now == null) continue;
      final person = now['recipientId']! as String;
      final previous = entry.giftPeople[record.id];
      if (record.isDeleted &&
          previous?.length == 1 &&
          previous!.single != person &&
          entry.delta
                  .record(Collections.recipients, previous.single)
                  ?.isDeleted ==
              true) {
        continue;
      }
      final to = record['recipientId'];
      (placed[view.giftCollection(id!)!] ??= {})[id] = SyncRecord(
        id: id,
        fields: record.fields,
      );
      giftPeople[id] = [person, if (to is String && to != person) to];
      if (now[kPublishSaltField] case final String salt) {
        giftSourceSalts[id] = salt;
      }
    }
  }
  for (final move in entry.moves.entries) {
    if (!ids.containsKey(move.value.fromId)) continue;
    final id = ids[move.value.fromId];
    final now = id == null ? null : view.giftRecord(id);
    if (now == null) {
      // The gift this one starts from is gone, and so is what it creates.
      moves.remove(move.key);
      for (final records in placed.values) {
        records.remove(move.key);
      }
      continue;
    }
    moves[move.key] = GiftMove(
      fromId: id!,
      fromPerson: now['recipientId']! as String,
      toPerson: move.value.toPerson,
      salt: now[kPublishSaltField]?.toString(),
    );
  }
  placed.removeWhere((_, records) => records.isEmpty);
  return placed.isEmpty
      ? null
      : entry.copyWith(
          delta: FamilyDoc(listId: entry.delta.listId, collections: placed),
          giftPeople: giftPeople,
          giftSourceSalts: giftSourceSalts,
          moves: moves,
        );
}

/// Whether [a] and [b] carry the same planned change.
bool sameGiftMoveEntry(PendingEntry a, PendingEntry b) =>
    a.setAside == b.setAside &&
    a.commonV4 == b.commonV4 &&
    canonicalJsonOf(a.delta.toJson()) == canonicalJsonOf(b.delta.toJson()) &&
    canonicalJsonOf(a.giftPeople) == canonicalJsonOf(b.giftPeople) &&
    canonicalJsonOf(a.giftSourceSalts) == canonicalJsonOf(b.giftSourceSalts) &&
    canonicalJsonOf({
          for (final move in a.moves.entries) move.key: move.value.toJson(),
        }) ==
        canonicalJsonOf({
          for (final move in b.moves.entries) move.key: move.value.toJson(),
        });

/// The live gift with [id] in [base] now, or where
/// another device has taken it since. Only what [view] shows: a gift that
/// went to this web's own person looks exactly like a deleted one.
/// A result without a record denotes a visible recipient conflict.
({String? collection, SyncRecord? record})? _currentGift(
  FamilyDoc base,
  PersonView view, {
  required String id,
  required String person,
  String? salt,
  String? preferredPerson,
}) {
  final location = base.relocatedGiftAt(id);
  if (location != null) {
    final (collection, successor) = location;
    final record = view.giftRecord(successor);
    return record == null || view.giftCollection(successor) != collection
        ? null
        : (collection: collection, record: record);
  }
  final people = [
    ?preferredPerson,
    for (final person in livePeopleOf(base).toList()..sort())
      if (person != preferredPerson) person,
  ];
  final seen = <String>{};
  var level = [(id: id, person: person, salt: salt)];
  for (var i = 0; i < _maxMoves && level.isNotEmpty; i++) {
    final next = <({String id, String person, String? salt})>[];
    for (final at in level) {
      if (!seen.add(at.id)) continue;
      final collection = view.giftCollection(at.id);
      if (collection != null) {
        return (collection: collection, record: view.giftRecord(at.id)!);
      }
      if (base.hasGiftRecipientConflict(at.id)) {
        return _visibleConflict(base, view, at.id)
            ? (collection: null, record: null)
            : null;
      }
      for (final person in people) {
        final id = person == at.person
            // Taken out of the surprises of the same person.
            ? publishedGiftId(
                listId: base.listId,
                personId: person,
                giftId: at.id,
                salt: at.salt ?? '',
                rev: 0,
              )
            : movedGiftId(
                listId: base.listId,
                fromPerson: at.person,
                giftId: at.id,
                salt: at.salt,
                toPerson: person,
              );
        if (!view.ownPeople.contains(person) &&
            (base.hasGiftRecipientConflict(id) ||
                base.record(Collections.surprises, id) != null ||
                base.record(Collections.gifts, id) != null)) {
          next.add((id: id, person: person, salt: null));
        }
      }
    }
    level = next;
  }
  return null;
}

bool _visibleConflict(FamilyDoc base, PersonView view, String id) {
  final people = <Object?>{
    for (final collection in [Collections.gifts, Collections.surprises])
      if (base.record(collection, id) case final SyncRecord gift
          when !gift.isDeleted)
        gift['recipientId'],
  };
  final archived = base.record(Collections.surpriseConflicts, id);
  if (archived != null) {
    for (final field in archived.fields.values) {
      if (field.value is! String) return false;
      try {
        final value = jsonDecode(field.value as String);
        if (value case {'recipientId': [final String person, _]}) {
          people.add(person);
        } else {
          return false;
        }
      } on FormatException {
        return false;
      }
    }
  }
  final live = livePeopleOf(base);
  return people.length >= 2 &&
      people.every((p) => live.contains(p) && !view.ownPeople.contains(p));
}

/// Every field of [record] and [wanted], the newest of each, without the ones
/// that belong to the place it leaves.
Map<String, FieldValue> _newest(SyncRecord record, SyncRecord wanted) {
  FamilyDoc doc(SyncRecord record) => FamilyDoc(
    listId: '',
    collections: {
      Collections.gifts: {'': record},
    },
  );
  final merged = doc(record).merge(doc(wanted)).record(Collections.gifts, '')!;
  return {
    for (final field in merged.fields.entries)
      if (!_placeFields.contains(field.key)) field.key: field.value,
  };
}

bool _covered(FieldValue? current, FieldValue wanted) =>
    current != null && current.stamp >= wanted.stamp;

/// A stamp of [node] newer than every field of [record], and at least
/// [asked]. It never reads the time, so planning again gives the same one.
Hlc _after(SyncRecord record, Hlc asked, String node) {
  final last = record.fields.values
      .map((field) => field.stamp)
      .reduce((a, b) => a > b ? a : b);
  if (asked > last) return asked;
  return last.counter < kMaxHlcCounter
      ? Hlc(millis: last.millis, counter: last.counter + 1, node: node)
      : Hlc(millis: last.millis + 1, counter: 0, node: node);
}
