part of 'family_doc.dart';

/// A physical record in the RG 4 common. A gift can occupy several such
/// locations over its lifetime, with only one of them live.
typedef GiftLocation = (String collection, String id);

const _giftCollections = {Collections.gifts, Collections.surprises};
const _giftPlaceFields = {'recipientId', 'publishSalt', 'movedIn', 'webNew'};

// Old RG 4 readers see a regular tombstone. An actual deletion always has a
// higher stamp. An exchange file also keeps this stamp without the link.
const _retiredGiftStamp = Hlc(millis: 0, counter: 0, node: 'gift-retired');

/// An atomic RG 4 relocation delta. The full merge writes the compatibility
/// tombstones, after reading the live values at both ends of every link.
FamilyDoc giftRelocationDelta({
  required String listId,
  required GiftLocation from,
  required GiftLocation to,
  required SyncRecord gift,
  Hlc? placementStamp,
}) {
  final recipient = gift.field('recipientId')!;
  final id = canonicalJsonOf([from.$1, from.$2, to.$1, to.$2]);
  return FamilyDoc(
    listId: listId,
    collections: {
      to.$1: {to.$2: gift},
      Collections.giftRelocations: {
        id: SyncRecord(
          id: id,
          fields: {
            'to': FieldValue(
              value: [
                from.$1,
                from.$2,
                to.$1,
                to.$2,
                recipient.value,
                recipient.stamp.pack(),
              ],
              stamp: placementStamp ?? recipient.stamp,
            ),
          },
        ),
      },
    },
  );
}

class _GiftLink {
  const _GiftLink(this.from, this.to, this.recipient, this.stamp, this.id);

  final GiftLocation from, to;
  final FieldValue recipient;
  final Hlc stamp;
  final String id;

  // A visibility change keeps recipientId's original mark and writes a new
  // placement mark. A recipient change uses the same mark for both.
  bool get changesVisibility => from.$1 != to.$1 && stamp > recipient.stamp;

  static _GiftLink? read(SyncRecord record) {
    final field = record.field('to');
    if (record.isDeleted || field == null) return null;
    if (field.value
        case [
          final String fromCollection,
          final String fromId,
          final String toCollection,
          final String toId,
          final String person,
          final String packed,
        ]
        when _giftCollections.contains(fromCollection) &&
            _giftCollections.contains(toCollection) &&
            fromId.isNotEmpty &&
            toId.isNotEmpty &&
            person.isNotEmpty &&
            (fromCollection != toCollection || fromId != toId) &&
            record.id ==
                canonicalJsonOf([fromCollection, fromId, toCollection, toId])) {
      try {
        final recipientStamp = Hlc.parse(packed);
        if (recipientStamp > field.stamp) return null;
        return _GiftLink(
          (fromCollection, fromId),
          (toCollection, toId),
          FieldValue(value: person, stamp: recipientStamp),
          field.stamp,
          record.id,
        );
      } on FormatException {
        return null;
      }
    }
    return null;
  }

  int compareTo(_GiftLink other) {
    final byRecipient = _compareField(
      'recipientId',
      recipient,
      other.recipient,
    );
    if (byRecipient != 0) return byRecipient;
    final byPlacement = stamp.compareTo(other.stamp);
    if (byPlacement != 0) return byPlacement;
    if (to.$1 != other.to.$1) return to.$1 == Collections.surprises ? 1 : -1;
    return id.compareTo(other.id);
  }
}

typedef _GiftGroup = ({
  List<_GiftLink> links,
  Set<GiftLocation> places,
  _GiftLink winner,
});

Iterable<_GiftGroup> _giftGroups(Iterable<_GiftLink> links) sync* {
  final linksByPlace = <GiftLocation, List<_GiftLink>>{};
  for (final link in links) {
    (linksByPlace[link.from] ??= []).add(link);
    (linksByPlace[link.to] ??= []).add(link);
  }
  final visited = <GiftLocation>{};
  for (final start in linksByPlace.keys) {
    if (!visited.add(start)) continue;
    final places = [start];
    final links = <_GiftLink>{};
    var winner = linksByPlace[start]!.first;
    for (var i = 0; i < places.length; i++) {
      for (final link in linksByPlace[places[i]]!) {
        links.add(link);
        if (link.compareTo(winner) > 0) winner = link;
        if (visited.add(link.from)) places.add(link.from);
        if (visited.add(link.to)) places.add(link.to);
      }
    }
    yield (links: links.toList(), places: places.toSet(), winner: winner);
  }
}

class _GiftRelocations {
  _GiftRelocations(this.left, this.right);

  final FamilyDoc left, right;

  late final witnesses = _witnesses();

  Map<String, SyncRecord> _witnesses() {
    final mine = left.collections[Collections.giftRelocations] ?? const {};
    final theirs = right.collections[Collections.giftRelocations] ?? const {};
    return {
      for (final id in {...mine.keys, ...theirs.keys})
        id: _joinRecord(mine[id], theirs[id]),
    };
  }

  late final links = witnesses.values.map(_GiftLink.read).nonNulls.toList();

  // 1.1.0 edits the recipient of an ordinary gift in place. Record each
  // such edit as a placement with its own ID. The old ID might already be a
  // final tombstone on another phone, so reusing it could never converge.
  late final legacyPlacements = _legacyPlacements();

  Map<String, SyncRecord> _legacyPlacements() {
    if (links.isEmpty) return const {};
    final witnessed = <(GiftLocation, FieldValue)>{
      // Check the inputs before joining them. Two concurrent moves to the
      // same physical ID can carry different marks for the same recipient.
      for (final doc in [left, right])
        for (final record in doc.recordsIn(Collections.giftRelocations))
          if (_GiftLink.read(record) case final link?)
            (link.to, link.recipient),
    };
    final sources = <GiftLocation, List<_GiftLink>>{};
    for (final link in links) {
      if (link.from.$1 == Collections.gifts) {
        (sources[link.from] ??= []).add(link);
      }
      if (link.to.$1 == Collections.gifts) {
        (sources[link.to] ??= []).add(link);
      }
    }
    final result = <String, SyncRecord>{};
    for (final MapEntry(key: place, value: adjacent) in sources.entries) {
      for (final row in [
        left.record(place.$1, place.$2),
        right.record(place.$1, place.$2),
      ]) {
        final recipient = row?.field('recipientId');
        if (row == null ||
            row.isDeleted ||
            recipient == null ||
            recipient.value is! String ||
            recipient.value == '' ||
            witnessed.contains((place, recipient)) ||
            !adjacent.any((link) => link.recipient.stamp < recipient.stamp)) {
          continue;
        }
        final digest = const DartSha256().hashSync(
          utf8.encode(
            canonicalJsonOf([
              left.listId,
              place.$2,
              recipient.value,
              recipient.stamp.pack(),
            ]),
          ),
        );
        final id = 'gift-placement-${base64UrlEncode(digest.bytes)}';
        final delta = giftRelocationDelta(
          listId: left.listId,
          from: place,
          to: (Collections.gifts, id),
          gift: SyncRecord(id: id, fields: row.fields),
        );
        result.addAll(delta.collections[Collections.giftRelocations]!);
      }
    }
    return result;
  }

  late final groups = _giftGroups([
    ...links,
    ...legacyPlacements.values.map(_GiftLink.read).nonNulls,
  ]).toList();

  late final deletions = _deletions();

  Map<GiftLocation, Set<String?>> _deletions() {
    final result = <GiftLocation, Set<String?>>{};
    for (final record in witnesses.values) {
      if (_readGiftDeletion(record) case final deletion?) {
        (result[deletion.place] ??= {}).add(deletion.person);
      }
    }
    return result;
  }

  late final records = <GiftLocation, SyncRecord>{
    for (final group in groups) ..._reduce(group),
  };

  // Old readers also suppress these IDs. Keep the archived originals at the
  // location where they conflicted and mark all linked locations as held.
  Map<String, SyncRecord> carryConflicts(Map<String, SyncRecord> saved) {
    if (saved.isEmpty) return saved;
    Map<String, SyncRecord>? extended;
    for (final group in groups) {
      final ids = {for (final place in group.places) place.$2};
      if (!ids.any(saved.containsKey)) continue;
      for (final id in ids) {
        if (!saved.containsKey(id)) {
          (extended ??= {...saved})[id] = SyncRecord(id: id);
        }
      }
    }
    return extended ?? saved;
  }

  Map<GiftLocation, SyncRecord> _reduce(_GiftGroup group) {
    final (:links, :places, :winner) = group;
    final visibilitySources = {
      for (final link in links)
        if (link.changesVisibility) link.from,
    };
    final payload = <String, FieldValue>{};
    final clocks = <String, Hlc>{'recipientId': winner.recipient.stamp};
    final tombstones = <GiftLocation, Hlc>{};
    var deleted = places.any((place) {
      final people = deletions[place];
      return people != null &&
          (people.contains(null) || people.contains(winner.recipient.value));
    });
    for (final (collection, id) in places) {
      for (final row in [
        left.record(collection, id),
        right.record(collection, id),
      ]) {
        if (row == null) continue;
        final deletion = row.field(kDeletedField);
        if (row.isDeleted && deletion!.stamp != _retiredGiftStamp) {
          final place = (collection, id);
          // 1.1.0 can refresh the physical tombstone's clock in a later
          // merge. That does not change the reason stored for this place.
          if (!deletions.containsKey(place) &&
              !visibilitySources.contains(place)) {
            deleted = true;
          }
          final previous = tombstones[place];
          if (previous == null || deletion.stamp > previous) {
            tombstones[place] = deletion.stamp;
          }
        }
        for (final field in row.fields.entries) {
          final name = field.key;
          if (name == kDeletedField ||
              (_giftPlaceFields.contains(name) && name != 'recipientId')) {
            continue;
          }
          final value = field.value;
          final mark = clocks[name];
          if (mark == null || value.stamp > mark) clocks[name] = value.stamp;
          if (row.isDeleted || name == 'recipientId') continue;
          final saved = payload[name];
          if (saved == null || _compareField(name, saved, value) < 0) {
            payload[name] = value;
          }
        }
      }
    }
    // Older readers can refresh a tombstone whose field stamps tie with a
    // stale copy. Stamp the cleared fields at least as late as the move.
    final moved = links
        .map((link) => link.stamp)
        .reduce((a, b) => a > b ? a : b);
    return {
      for (final place in places)
        place: SyncRecord(
          id: place.$2,
          fields: deleted || place != winner.to || payload.isEmpty
              ? {
                  for (final mark in clocks.entries)
                    mark.key: FieldValue(
                      value: null,
                      stamp: mark.value > moved ? mark.value : moved,
                    ),
                  kDeletedField: FieldValue(
                    value: true,
                    stamp: tombstones[place] ?? _retiredGiftStamp,
                  ),
                }
              : {...payload, 'recipientId': winner.recipient},
        ),
    };
  }
}

/// Evidence for an actual gift deletion in RG 4. A cascade is scoped to the
/// person being removed. Published versions carry the record as opaque data.
SyncRecord giftDeletionWitness(
  GiftLocation place,
  Hlc stamp, {
  String? person,
}) => SyncRecord(
  id: _giftDeletionId(place, person, stamp),
  fields: {
    'giftDeletion': FieldValue(
      value: [place.$1, place.$2, person],
      stamp: stamp,
    ),
  },
);

({GiftLocation place, String? person})? _readGiftDeletion(SyncRecord row) {
  final field = row.field('giftDeletion');
  if (row.isDeleted || field == null) return null;
  if (field.value
      case [final String collection, final String id, final Object? person]
      when _giftCollections.contains(collection) &&
          (person == null || person is String)) {
    final place = (collection, id);
    final owner = person as String?;
    if (row.id == _giftDeletionId(place, owner, field.stamp)) {
      return (place: place, person: owner);
    }
  }
  return null;
}

String _giftDeletionId(GiftLocation place, String? person, Hlc stamp) =>
    canonicalJsonOf([place.$1, place.$2, 'giftDeletion', person, stamp.pack()]);

/// Lineage lookup for operations that were queued against an earlier ID.
extension GiftRelocationLookup on FamilyDoc {
  /// A physical tombstone for old readers, with the reason stored separately
  /// so that a later merge can keep a gift that was moved to someone else.
  FamilyDoc deleteCommonGift(
    HlcClock clock,
    String collection,
    String id, {
    String? person,
  }) {
    final stamp = clock.now();
    final witness = giftDeletionWitness(
      (collection, id),
      stamp,
      person: person,
    );
    return _set(() => stamp, Collections.giftRelocations, witness.id, {
      'giftDeletion': witness['giftDeletion'],
    })._set(() => stamp, collection, id, {
      for (final key in record(collection, id)?.fields.keys ?? const <String>[])
        if (key != kDeletedField) key: null,
      kDeletedField: true,
    });
  }

  GiftLocation? relocatedGiftAt(String id) {
    final relocations = _GiftRelocations(this, FamilyDoc.empty(listId));
    for (final group in relocations.groups) {
      if (group.places.any((place) => place.$2 == id)) return group.winner.to;
    }
    return null;
  }

  /// Reduces wire snapshots published by a client that preserves the links
  /// but does not reconcile them itself.
  FamilyDoc reconcileGiftRelocations() {
    if (collections[Collections.giftRelocations]?.isNotEmpty != true) {
      return this;
    }
    final relocations = _GiftRelocations(this, FamilyDoc.empty(listId));
    final changed = <String, Map<String, SyncRecord>>{};
    if (relocations.legacyPlacements.isNotEmpty) {
      changed[Collections.giftRelocations] = {
        ...relocations.witnesses,
        ...relocations.legacyPlacements,
      };
    }
    for (final MapEntry(key: (collection, id), value: merged)
        in relocations.records.entries) {
      final current = record(collection, id);
      if (current != null && current._sameFields(merged)) continue;
      (changed[collection] ??= {...?collections[collection]})[id] = merged;
    }
    final archived = collections[Collections.surpriseConflicts];
    if (archived != null) {
      final extended = relocations.carryConflicts(archived);
      if (!identical(archived, extended)) {
        changed[Collections.surpriseConflicts] = extended;
      }
    }
    return changed.isEmpty
        ? this
        : FamilyDoc(listId: listId, collections: {...collections, ...changed});
  }
}
