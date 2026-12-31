import '../../../core/sync/envelope.dart';
import '../../../core/sync/family_doc.dart';
import '../../../core/sync/hlc.dart';
import '../../../core/sync/model.dart';
import '../../family/application/delivery_batch.dart' show DeliverySelection;
import '../data/vault_store.dart';
import 'vault_service.dart';

/// What an action changes (ADR 0010). The kind is typed so that a private
/// change can never be published in the clear by mistake.
enum PendingKind {
  /// A change to the common document (a gift, an own wish...). Published
  /// by the web itself.
  publicChange,

  /// A change to the private scope of one person (the surprises of someone
  /// else: gifts and wish plans), for the inbox of the web's phone. It is
  /// never merged into the common document, whatever happens to the key.
  privateScope,
}

/// Where a gift created by a move comes from (RG 4, see `web_gift_move.dart`):
/// what is needed to fit the move again to a common that changed meanwhile.
class GiftMove {
  const GiftMove({
    required this.fromId,
    required this.fromPerson,
    required this.toPerson,
    this.salt,
  });

  /// The record the move ends, and who it was for.
  final String fromId, fromPerson;

  /// Who the gift is for now.
  final String toPerson;

  /// The publication salt of the record it ends, if it had one.
  final String? salt;

  GiftLocation? sourceIn(FamilyDoc delta) {
    for (final collection in [Collections.gifts, Collections.surprises]) {
      if (delta.record(collection, fromId)?.isDeleted == true) {
        return (collection, fromId);
      }
    }
    return null;
  }

  Map<String, Object?> toJson() => {
    'from': fromId,
    'person': fromPerson,
    'to': toPerson,
    'salt': ?salt,
  };

  static GiftMove? fromJson(Object? json) => switch (json) {
    {
      'from': final String fromId,
      'person': final String fromPerson,
      'to': final String toPerson,
    } =>
      GiftMove(
        fromId: fromId,
        fromPerson: fromPerson,
        toPerson: toPerson,
        salt: (json as Map)['salt'] as String?,
      ),
    _ => null,
  };
}

typedef ClockField = (String collection, String record, String field);
typedef _PublicStamps = ({Hlc? legacy, Hlc? rg4});

class PendingEntry {
  PendingEntry(
    this.id,
    this.delta, {
    this.setAside = false,
    this.blockingDevicePersonNames,
    this.giftPeople = const {},
    this.giftSourceSalts = const {},
    this.undoGiftId,
    this.publishAfter,
    this.newGifts = const {},
    this.inboxPerson,
    this.newPlans = const {},
    this.kind = PendingKind.publicChange,
    this.commonV4 = false,
    this.queueRevision,
    this.legacyInboxPerson,
    this.migrationSource,
    this.moves = const {},
    this.clockEditMillis,
    this.clockReplacedStamps,
    this.reviewedDelivery,
  });
  final String id;

  /// Public change or private scope change (see [PendingKind]).
  final PendingKind kind;

  /// Whether [delta] is already in the RG 4 common schema (ADR 0011):
  /// surprises in [Collections.surprises], wish plans in
  /// [Collections.wishPlans], public gifts in [Collections.gifts].
  final bool commonV4;

  /// Durable monotonic revision assigned when queued, used by pre-cutover
  /// migration inventories for [LegacyLocalKind.webQueue].
  final int? queueRevision;

  /// Original protected person when a legacy inbox entry was converted to RG 4.
  final String? legacyInboxPerson;
  final Map<String, Object?>? migrationSource;

  /// The gifts the action created by moving another one to a new person, by
  /// their new ID. The same delta holds the end of the record they come from.
  final Map<String, GiftMove> moves;

  /// Wish plans the action created (a wish was claimed), for the inbox.
  final Set<String> newPlans;

  /// The protected person whose inbox this action was written for: the web
  /// could change that person's secret gifts when it was saved (1.0.6, ADR
  /// 0009). Null for every other action, which a protection still sets
  /// aside as before.
  final String? inboxPerson;

  /// Gifts the action created (they did not exist before it), for the inbox
  /// of a protected person (1.0.6, ADR 0009).
  final Set<String> newGifts;
  final FamilyDoc delta;
  final bool setAside;

  /// Names recorded when a connected device blocked a queued person deletion.
  /// Null for entries written before the rejection reason was saved.
  final List<String>? blockingDevicePersonNames;

  /// Original and proposed recipients, including deletions and moves. These
  /// survive remote changes which can otherwise erase the original recipient.
  final Map<String, List<String>> giftPeople;

  /// Salts of visible gifts at edit time, kept inside the encrypted entry.
  final Map<String, String> giftSourceSalts;
  final String? undoGiftId;
  final DateTime? publishAfter;

  static const clockStampInRange = -1;

  /// Reliable edit time for a stamp held by the clock guard. Zero means the
  /// stamp is unsafe and its edit time is unknown. [clockStampInRange] marks
  /// a stamp whose time has already been checked or repaired.
  final int? clockEditMillis;

  /// Stamps of the fields visible when this edit was saved. Older entries
  /// without this metadata use the last saved snapshot before the new read.
  final Map<ClockField, Hlc>? clockReplacedStamps;

  /// The row the person confirmed, stored with its status delta. Older
  /// entries, ideas carried forward and undo operations have no review.
  final DeliverySelection? reviewedDelivery;

  bool get needsClockRepair => (clockEditMillis ?? clockStampInRange) >= 0;

  /// Whether this entry represents a legacy private/inbox change (either
  /// [PendingKind.privateScope] or carrying a legacy [inboxPerson]).
  bool get isLegacyPrivate =>
      !commonV4 && (kind == PendingKind.privateScope || inboxPerson != null);

  PendingEntry copyWith({
    String? id,
    FamilyDoc? delta,
    bool? setAside,
    List<String>? blockingDevicePersonNames,
    Map<String, List<String>>? giftPeople,
    Map<String, String>? giftSourceSalts,
    String? undoGiftId,
    bool clearUndo = false,
    DateTime? publishAfter,
    Set<String>? newGifts,
    String? inboxPerson,
    bool clearInboxPerson = false,
    Set<String>? newPlans,
    PendingKind? kind,
    bool? commonV4,
    int? queueRevision,
    String? legacyInboxPerson,
    Map<String, Object?>? migrationSource,
    Map<String, GiftMove>? moves,
    int? clockEditMillis,
    Map<ClockField, Hlc>? clockReplacedStamps,
  }) => PendingEntry(
    id ?? this.id,
    delta ?? this.delta,
    setAside: setAside ?? this.setAside,
    blockingDevicePersonNames:
        blockingDevicePersonNames ?? this.blockingDevicePersonNames,
    giftPeople: giftPeople ?? this.giftPeople,
    giftSourceSalts: giftSourceSalts ?? this.giftSourceSalts,
    undoGiftId: clearUndo ? null : (undoGiftId ?? this.undoGiftId),
    publishAfter: clearUndo ? null : (publishAfter ?? this.publishAfter),
    newGifts: newGifts ?? this.newGifts,
    inboxPerson: clearInboxPerson ? null : (inboxPerson ?? this.inboxPerson),
    newPlans: newPlans ?? this.newPlans,
    kind: kind ?? this.kind,
    commonV4: commonV4 ?? this.commonV4,
    queueRevision: queueRevision ?? this.queueRevision,
    legacyInboxPerson: legacyInboxPerson ?? this.legacyInboxPerson,
    migrationSource: migrationSource ?? this.migrationSource,
    moves: moves ?? this.moves,
    clockEditMillis: clockEditMillis ?? this.clockEditMillis,
    clockReplacedStamps: clockReplacedStamps ?? this.clockReplacedStamps,
    reviewedDelivery: reviewedDelivery,
  );
}

/// Storage only. Lot 4 must provide deltas with precisely the records/fields
/// written by a single action and apply the admission rule before publication.
class PendingQueue {
  PendingQueue(this.vault);
  final VaultService vault;

  // Weak keys tie each summary to one open vault revision. A rewrite or
  // reopen starts with a fresh key in this cache.
  final _publicStamps = Expando<_PublicStamps>();
  static const _PublicStamps _noStamps = (legacy: null, rg4: null);

  Future<({Hlc? legacy, Hlc? rg4})> publicStamps() => vault.serial(() async {
    final cached = _publicStamps[vault.opened];
    if (cached != null) return cached;
    await _entries(null);
    return _publicStamps[vault.opened]!;
  });

  static _PublicStamps _includeStamps(
    _PublicStamps basis,
    Iterable<PendingEntry> entries,
  ) {
    var (:legacy, :rg4) = basis;
    for (final entry in entries) {
      final publicLegacy =
          entry.kind == PendingKind.publicChange && entry.inboxPerson == null;
      final visibleRg4 = entry.commonV4 && !entry.setAside;
      if (!publicLegacy && !visibleRg4) continue;
      final stamp = entry.delta.maxStamp;
      if (stamp == null) continue;
      if (publicLegacy && (legacy == null || stamp > legacy)) legacy = stamp;
      if (visibleRg4 && (rg4 == null || stamp > rg4)) rg4 = stamp;
    }
    return (legacy: legacy, rg4: rg4);
  }

  Future<VaultSet> _current() => vault.readCurrent();

  Future<void> _write(VaultSet previous, VaultSet next) =>
      vault.replaceCurrent(previous, next);
  Future<String> add(
    FamilyDoc delta, {
    Map<String, List<String>> giftPeople = const {},
    Map<String, String> giftSourceSalts = const {},
    String? undoGiftId,
    DateTime? publishAfter,
    Set<String> newGifts = const {},
    String? inboxPerson,
    Set<String> newPlans = const {},
    PendingKind kind = PendingKind.publicChange,
    bool commonV4 = false,
    bool setAside = false,
    String? legacyInboxPerson,
    Map<String, GiftMove> moves = const {},
  }) async => (await addBatch([
    PendingEntry(
      '',
      delta,
      setAside: setAside,
      giftPeople: giftPeople,
      giftSourceSalts: giftSourceSalts,
      undoGiftId: undoGiftId,
      publishAfter: publishAfter,
      newGifts: newGifts,
      inboxPerson: inboxPerson,
      newPlans: newPlans,
      kind: kind,
      commonV4: commonV4,
      legacyInboxPerson: legacyInboxPerson,
      moves: moves,
    ),
  ])).single.id;

  /// Stores all parts of one local action in a single vault replacement.
  Future<List<PendingEntry>> addBatch(
    List<PendingEntry> entries,
  ) => vault.serial(() async {
    final current = await _current();
    final open = vault.opened;
    final stamps = current.entries.isEmpty ? _noStamps : _publicStamps[open];
    final marks = await _marks(current);
    var revision = (marks['queueRevision'] as int?) ?? 0;
    final stored = {...current.entries};
    final appended = <PendingEntry>[];
    for (final entry in entries) {
      final id = encodeBase64Url(vault.crypto.randomBytes(16));
      final written = entry.copyWith(id: id, queueRevision: ++revision);
      appended.add(written);
      stored[id] = await vault.crypto.seal(
        _encodeEntry(written),
        open.key,
        open.header,
        'queue',
        id,
      );
    }
    marks['queueRevision'] = revision;
    final sealedMarks = await vault.crypto.seal(
      marks,
      open.key,
      open.header,
      'blocked',
    );
    await _write(current, current.copy(entries: stored, marks: sealedMarks));
    if (stamps != null) {
      _publicStamps[vault.opened] = _includeStamps(stamps, appended);
    }
    return appended;
  });

  static VaultJson _encodeEntry(PendingEntry entry) {
    final hasRg4Private =
        (entry.delta.collections[Collections.surprises] ?? const {})
            .isNotEmpty ||
        (entry.delta.collections[Collections.wishPlans] ?? const {}).isNotEmpty;
    // A private change or RG 4 entry with surprises/plans is stored with
    // `aside: true` so older 1.0.6–1.0.10 code would never publish it in the
    // clear (security review, M1). `explicitAside` records real set-aside
    // state for private/RG 4 entries.
    final asideFlag = entry.commonV4
        ? (entry.setAside || hasRg4Private)
        : (entry.kind == PendingKind.privateScope || entry.setAside);
    return {
      'delta': entry.delta.toJson(),
      'aside': asideFlag,
      if (entry.commonV4 || entry.setAside && entry.kind == PendingKind.privateScope)
        'explicitAside': entry.setAside,
      if (entry.blockingDevicePersonNames != null)
        'blockingDevicePersonNames': entry.blockingDevicePersonNames,
      'giftPeople': entry.giftPeople,
      if (entry.giftSourceSalts.isNotEmpty)
        'giftSourceSalts': entry.giftSourceSalts,
      'undoGiftId': ?entry.undoGiftId,
      if (entry.newGifts.isNotEmpty)
        'newGifts': (entry.newGifts.toList()..sort()),
      'inbox': ?entry.inboxPerson,
      if (entry.newPlans.isNotEmpty)
        'newPlans': (entry.newPlans.toList()..sort()),
      if (entry.kind == PendingKind.privateScope) 'kind': 'private',
      if (entry.commonV4) 'commonV4': true,
      if (entry.queueRevision != null) 'queueRev': entry.queueRevision,
      'legacyInbox': ?entry.legacyInboxPerson,
      'migrationSource': ?entry.migrationSource,
      'clockEditMillis': ?entry.clockEditMillis,
      if (entry.reviewedDelivery case final review?)
        'reviewedDelivery': {
          'person': review.recipientId,
          'occasion': ?review.occasionId,
          'year': ?review.edition?.year,
          'celebration': ?review.celebration?.toIso8601String(),
          'status': review.status.name,
        },
      if (entry.clockReplacedStamps case final stamps?)
        'clockReplacedStamps': [
          for (final MapEntry(key: (collection, record, field), value: stamp)
              in stamps.entries)
            [collection, record, field, stamp.pack()],
        ],
      if (entry.moves.isNotEmpty)
        'moves': {
          for (final move in entry.moves.entries) move.key: move.value.toJson(),
        },
      if (entry.publishAfter != null)
        'publishAfter': entry.publishAfter!.millisecondsSinceEpoch,
    };
  }

  static PendingEntry _decodeEntry(String id, VaultJson value) {
    final commonV4 = value['commonV4'] == true;
    final kind = value['kind'] == 'private'
        ? PendingKind.privateScope
        : PendingKind.publicChange;
    final setAside = commonV4
        ? value['explicitAside'] == true
        : (value['explicitAside'] == true ||
              (kind != PendingKind.privateScope &&
                  (value['aside'] as bool? ?? false)));
    return PendingEntry(
      id,
      FamilyDoc.fromJson(Map<String, Object?>.from(value['delta'] as Map)),
      setAside: setAside,
      blockingDevicePersonNames: (value['blockingDevicePersonNames'] as List?)
          ?.cast<String>(),
      undoGiftId: value['undoGiftId'] as String?,
      publishAfter: value['publishAfter'] == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(
              value['publishAfter'] as int,
              isUtc: true,
            ),
      giftPeople: {
        for (final e in ((value['giftPeople'] as Map?) ?? {}).entries)
          e.key as String: (e.value as List).cast<String>(),
      },
      giftSourceSalts:
          (value['giftSourceSalts'] as Map?)?.cast<String, String>() ??
          const {},
      newGifts: {
        for (final id in (value['newGifts'] as List?) ?? const [])
          if (id is String) id,
      },
      inboxPerson: value['inbox'] as String?,
      newPlans: {
        for (final id in (value['newPlans'] as List?) ?? const [])
          if (id is String) id,
      },
      kind: kind,
      commonV4: commonV4,
      queueRevision: value['queueRev'] as int?,
      legacyInboxPerson: value['legacyInbox'] as String?,
      migrationSource: (value['migrationSource'] as Map?)
          ?.cast<String, Object?>(),
      reviewedDelivery: switch (value['reviewedDelivery']) {
        final Map review => (
          recipientId: review['person'] as String,
          occasionId: review['occasion'] as String?,
          edition: review['year'] == null
              ? null
              : (
                  occasionId: review['occasion'] as String?,
                  year: review['year'] as int,
                ),
          celebration: review['celebration'] == null
              ? null
              : DateTime.parse(review['celebration'] as String),
          status: GiftStatus.fromName(review['status'] as String),
        ),
        _ => null,
      },
      // A legacy floor may have replaced the actual time with a future date.
      clockEditMillis: switch (value['clockEditMillis']) {
        final int time when time > 0 && time == value['clockFloorMillis'] => 0,
        final int time => time,
        _ => null,
      },
      clockReplacedStamps: switch (value['clockReplacedStamps']) {
        final List<dynamic> stamps => {
          for (final stamp in stamps)
            if (stamp case [
              final String collection,
              final String record,
              final String field,
              final String packed,
            ])
              (collection, record, field): Hlc.parse(packed),
        },
        _ => null,
      },
      moves: {
        for (final move in ((value['moves'] as Map?) ?? const {}).entries)
          move.key as String: ?GiftMove.fromJson(move.value),
      },
    );
  }

  /// Expiry and the returned snapshot share the vault lock with cancellation.
  /// Resolve intents before a publication candidate can admit their deltas.
  Future<List<PendingEntry>> entries({DateTime? expireUndoAt}) =>
      vault.serial(() => _entries(expireUndoAt));

  Future<List<PendingEntry>> _entries(DateTime? expireUndoAt) async {
    final current = await _current();
    final open = vault.opened;
    final result = <PendingEntry>[];
    final updated = Map.of(current.entries);
    var changed = false;
    for (final entry in current.entries.entries) {
      final value = Map<String, Object?>.from(
        await vault.crypto.open(
          entry.value,
          open.key,
          open.header,
          'queue',
          entry.key,
        ) as Map,
      );
      final due = value['publishAfter'] as int?;
      if (expireUndoAt != null &&
          due != null &&
          due <= expireUndoAt.millisecondsSinceEpoch) {
        value.remove('undoGiftId');
        value.remove('publishAfter');
        updated[entry.key] = await vault.crypto.seal(
          value,
          open.key,
          open.header,
          'queue',
          entry.key,
        );
        changed = true;
      }
      result.add(_decodeEntry(entry.key, value));
    }
    if (changed) await _write(current, current.copy(entries: updated));
    _publicStamps[changed ? vault.opened : open] = _includeStamps(
      _noStamps,
      result,
    );
    return result;
  }

  /// Monotonic durable revision counter for the web queue (0 before any add).
  Future<int> currentRevision() => vault.serial(() async {
    final current = await _current();
    final marks = await _marks(current);
    return (marks['queueRevision'] as int?) ?? 0;
  });

  /// Atomically rewrites queue entries, records optional acknowledgements, and
  /// optionally updates encrypted vault [OpenVault.data] in a single IndexedDB
  /// transaction.
  Future<void> rewriteAtomic({
    Set<String> rememberBlockedPeople = const {},
    void Function()? check,
    required ({
      Map<String, PendingEntry?> entries,
      Map<String, Object> acknowledgements,
      VaultJson? data,
    })
    Function(List<PendingEntry> entries, VaultJson data)
    plan,
  }) => vault.atomicUpdate((current, open) async {
    final decoded = <PendingEntry>[];
    for (final raw in current.entries.entries) {
      final value = Map<String, Object?>.from(
        await vault.crypto.open(
          raw.value,
          open.key,
          open.header,
          'queue',
          raw.key,
        ) as Map,
      );
      decoded.add(_decodeEntry(raw.key, value));
    }
    final nextEntries = Map<String, VaultJson>.of(current.entries);
    final rewrite = plan(decoded, open.data);
    for (final change in rewrite.entries.entries) {
      final replacement = change.value;
      if (replacement == null) {
        nextEntries.remove(change.key);
      } else {
        nextEntries[change.key] = await vault.crypto.seal(
          _encodeEntry(replacement),
          open.key,
          open.header,
          'queue',
          change.key,
        );
      }
    }
    VaultJson? nextMarks = current.marks;
    if (rewrite.acknowledgements.isNotEmpty ||
        rememberBlockedPeople.isNotEmpty) {
      final marks = await _marks(current);
      final blocked = (marks['blocked'] as List).cast<String>().toSet();
      final before = blocked.length;
      blocked.addAll(rememberBlockedPeople);
      marks['blocked'] = blocked.toList()..sort();
      (marks['acks'] as Map).addAll(rewrite.acknowledgements);
      final compacted = _compactAcks(marks);
      if (blocked.length != before ||
          compacted ||
          rewrite.acknowledgements.isNotEmpty) {
        nextMarks = await vault.crypto.seal(
          marks,
          open.key,
          open.header,
          'blocked',
        );
      }
    }
    return (
      next: rewrite.entries.isEmpty && identical(nextMarks, current.marks)
          ? current
          : current.copy(entries: nextEntries, marks: nextMarks),
      data: rewrite.data,
    );
  }, check: check);

  /// Durable cancellation of an undoable action; no server receipt is created.
  Future<bool> undoGiftDelete(String giftId, DateTime at) =>
      vault.serial(() async {
        final current = await _current();
        final open = vault.opened;
        for (final entry in current.entries.entries) {
          final value = await vault.crypto.open(
            entry.value,
            open.key,
            open.header,
            'queue',
            entry.key,
          ) as Map;
          if (value['undoGiftId'] == giftId &&
              (value['publishAfter'] as int) > at.millisecondsSinceEpoch) {
            await _write(
              current,
              current.copy(entries: Map.of(current.entries)..remove(entry.key)),
            );
            return true;
          }
        }
        return false;
      });
  Future<VaultJson> _marks(VaultSet current) async {
    final open = vault.opened;
    return current.marks == null
        ? {'blocked': <String>[], 'acks': <String, Object?>{}}
        : Map<String, Object?>.from(
            await vault.crypto.open(
              current.marks!,
              open.key,
              open.header,
              'blocked',
            ) as Map,
          );
  }

  // Receipt IDs are diagnostic. The authenticated queue is the source of
  // truth for work still pending, and blocked people are kept indefinitely.
  static const _recentReceipts = 128;

  bool _compactAcks(VaultJson marks) {
    final acks = marks['acks'] as Map;
    final excess = acks.length - _recentReceipts;
    if (excess <= 0) return false;
    for (final id in acks.keys.take(excess).toList()) {
      acks.remove(id);
    }
    return true;
  }

  /// Receipt and removal commit together. A failed transaction retains the delta.
  Future<void> ack(String id, {required Object confirmation}) =>
      ackAll({id: confirmation});

  Future<void> ackAll(Map<String, Object> confirmations) async {
    if (confirmations.isEmpty) return;
    await vault.serial(() async {
      final current = await _current();
      final entries = Map.of(current.entries);
      final confirmed = {
        for (final receipt in confirmations.entries)
          if (entries.remove(receipt.key) != null) receipt.key: receipt.value,
      };
      if (confirmed.isEmpty) return;
      final marks = await _marks(current);
      (marks['acks'] as Map).addAll(confirmed);
      _compactAcks(marks);
      final open = vault.opened;
      final sealed = await vault.crypto.seal(
        marks,
        open.key,
        open.header,
        'blocked',
      );
      await _write(current, current.copy(entries: entries, marks: sealed));
    });
  }

  Future<void> setAside(
    String id, {
    List<String>? blockingDevicePersonNames,
  }) => vault.serial(() async {
    final current = await _current();
    if (!current.entries.containsKey(id)) return;
    final open = vault.opened;
    final value = Map<String, Object?>.from(
      await vault.crypto.open(
        current.entries[id]!,
        open.key,
        open.header,
        'queue',
        id,
      ) as Map,
    )
      ..['aside'] = true
      ..['explicitAside'] = true;
    if (blockingDevicePersonNames != null) {
      value['blockingDevicePersonNames'] = blockingDevicePersonNames;
    }
    final sealed = await vault.crypto.seal(
      value,
      open.key,
      open.header,
      'queue',
      id,
    );
    await _write(
      current,
      current.copy(entries: {...current.entries, id: sealed}),
    );
  });

  /// Monotonic, durable marks; await this before any PUT.
  Future<Set<String>> blockedPeople({Set<String> remember = const {}}) =>
      vault.serial(() async {
        final current = await _current();
        final marks = await _marks(current);
        final people = (marks['blocked'] as List).cast<String>().toSet();
        final known = people.length;
        people.addAll(remember);
        final compacted = _compactAcks(marks);
        if (people.length != known || compacted) {
          marks['blocked'] = people.toList()..sort();
          final open = vault.opened;
          await _write(
            current,
            current.copy(
              marks: await vault.crypto.seal(
                marks,
                open.key,
                open.header,
                'blocked',
              ),
            ),
          );
        }
        return people;
      });
}
