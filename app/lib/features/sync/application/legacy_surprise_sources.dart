/// Read-only collection under the generation lock (ADR 0011).
library;

import 'dart:convert';
import 'dart:typed_data';

import '../../../core/sync/access_policy.dart';
import '../../../core/sync/device_keys.dart' show constantTimeEquals;
import '../../../core/sync/device_registry.dart';
import '../../../core/sync/envelope.dart';
import '../../../core/sync/family_candidate.dart';
import '../../../core/sync/family_doc.dart';
import '../../../core/sync/family_envelope.dart';
import '../../../core/sync/legacy_surprise_conversion.dart';
import '../../../core/sync/protected_doc.dart';
import '../../../core/sync/protected_envelope.dart';

enum LegacySourceReadStatus { covered, unreadable, rejected }

typedef LegacySourceRead = ({
  LegacySourceReadStatus status,
  LegacyOpenedSource? source,
});

/// Metadata from an authenticated GET of this generation.
class LegacySnapshotAnchor {
  const LegacySnapshotAnchor({
    required this.listId,
    required this.syncId,
    required this.etag,
    required this.version,
    required this.activeDevices,
  });

  final String listId;
  final String syncId;
  final String etag;
  final int version;
  final Set<String> activeDevices;
}

class LegacyCommonRow {
  const LegacyCommonRow({
    required this.format,
    required this.revision,
    required this.sha256,
    required this.bytes,
  });

  final int format;
  final int revision;
  final String sha256;
  final Uint8List? bytes;

  Map<String, Object?> descriptor(LegacySnapshotAnchor anchor) => {
    'listId': anchor.listId,
    'syncId': anchor.syncId,
    'kind': 'common',
    'format': format,
    'revision': revision,
    'sha256': sha256,
  };
}

/// The manifest row exists even when bytes were not downloaded, or expired.
class LegacySlotRow {
  const LegacySlotRow({
    required this.identity,
    required this.version,
    required this.isInbox,
    this.bytes,
    this.downloadEtag,
    this.retirementVersion,
    this.historicalView,
  });

  final LegacySlotIdentity identity;
  final int version;
  final bool isInbox;
  final Uint8List? bytes;
  final String? downloadEtag;

  /// Version of the retirement bound to this retained row by the manifest.
  final int? retirementVersion;
  final RegistryView? historicalView;

  Map<String, Object?> descriptor(LegacySnapshotAnchor anchor) => {
    'listId': anchor.listId,
    'syncId': anchor.syncId,
    'kind': isInbox ? 'inbox' : 'slot',
    'personId': identity.personId,
    'writer': identity.writer,
    'writerRecord': identity.writerRecord,
    'epoch': identity.epoch,
    'kid': identity.kid,
    'revision': identity.revision,
    'sha256': identity.sha256,
  };
}

/// Receipt and original manifest context loaded from authenticated,
/// generation-bound local storage. The historical view is rooted at the
/// observer. For foreign receipts, the contribution reader first verifies
/// the contributor signature and its pre-retirement manifest anchor.
class LegacyAdoptionReceipt {
  const LegacyAdoptionReceipt({
    required this.anchor,
    required this.row,
    required this.observer,
    required this.observerRecord,
    required this.historicalView,
    required this.seen,
    required this.copySha256,
  });

  final LegacySnapshotAnchor anchor;
  final LegacySlotRow row;
  final String observer;
  final String observerRecord;
  final RegistryView historicalView;
  final Map<String, SlotVersion> seen;
  final String copySha256;
}

enum LegacyLocalKind { edit, scopeCopy, overflow, webQueue }

/// One durable revision loaded from the actor's authenticated local storage.
/// An [LegacyLocalKind.edit] must be an original edit/delta. A mixed snapshot
/// is a [LegacyLocalKind.scopeCopy] and needs an exact slot or receipt.
/// [LegacyLocalKind.overflow] is the original overflow of a public transfer.
/// Records left out by slot fitting belong to the local scope instead.
class LegacyLocalSource {
  const LegacyLocalSource({
    required this.kind,
    required this.owner,
    required this.ownerRecord,
    required this.personId,
    required this.id,
    required this.revision,
    required this.doc,
    this.receipt,
    this.queue,
    this.delivery,
    this.ready = true,
  });

  final LegacyLocalKind kind;
  final String owner;
  final String ownerRecord;
  final String personId;
  final String id;

  /// Durable action revision. Queue revisions preserve each writer's order.
  final int revision;
  final FamilyDoc doc;
  final LegacyAdoptionReceipt? receipt;
  final WebInboxEntry? queue;

  /// Exact inbox row from authenticated delivery history for this action.
  final LegacySlotRow? delivery;

  /// False for an aside entry, unresolved editor or pending Undo.
  final bool ready;

  Map<String, Object?> descriptor(LegacySnapshotAnchor anchor) => {
    'listId': anchor.listId,
    'syncId': anchor.syncId,
    'kind': kind.name,
    'owner': owner,
    'ownerRecord': ownerRecord,
    'personId': personId,
    'id': id,
    'revision': revision,
    if (receipt case final acceptance?)
      'originSourceId': legacySourceId(
        acceptance.row.descriptor(acceptance.anchor),
      ),
    'sha256': legacySourceId({
      'doc': doc.toJson(),
      'ready': ready,
      if (queue case final entry?) ...{
        'entry': entry.id,
        'newGifts': entry.newGifts.toList()..sort(),
        'newPlans': entry.newPlans.toList()..sort(),
      },
      if (delivery case final sent?) 'delivery': sent.descriptor(anchor),
    }),
  };
}

String legacySourceId(Map<String, Object?> descriptor) =>
    sha256Hex(utf8.encode(canonicalJsonOf(descriptor)));

/// [view] is the current verified registry rooted at the actor's mobile.
/// A web passes its own [actorId] and uses its approved mobile root. Supply
/// the full manifest, including rows the normal slot selector would ignore.
/// This API has no transport and never changes the legacy stores.
Future<Map<String, LegacySourceRead>> collectLegacySurpriseSources({
  required LegacySnapshotAnchor anchor,
  required RegistryView view,
  required String actorId,
  required SurpriseKeyring keyring,
  required int nowMillis,
  LegacyCommonRow? common,
  FamilyKey? familyKey,
  FamilyKeyring? familyKeyring,
  Iterable<LegacySlotRow> rows = const [],
  Iterable<LegacyLocalSource> local = const [],
  int tombstoneBudget = kMaxWebTombstonesPerDay,
  bool plansAllowed = true,
}) async {
  final result = <String, LegacySourceRead>{};
  final reader = view.member(actorId);
  final ownWebs = {for (final web in view.ownWebs()) web.deviceId: web};
  final active =
      view.listId == anchor.listId &&
      anchor.syncId.isNotEmpty &&
      anchor.etag.isNotEmpty &&
      anchor.version >= 0 &&
      anchor.activeDevices.contains(actorId) &&
      anchor.activeDevices.contains(view.me) &&
      view.selfApproved &&
      !view.revokedByOthers &&
      reader != null &&
      (actorId == view.me || ownWebs.containsKey(actorId));

  if (common != null) {
    final id = legacySourceId(common.descriptor(anchor));
    result[id] = active
        ? await _readCommon(anchor, id, common, view, familyKey, familyKeyring)
        : _rejected;
  }
  final scopeRows = <String, Set<String>>{};
  final ids = <LegacySlotRow, String>{
    for (final row in rows) row: legacySourceId(row.descriptor(anchor)),
  };
  final slotsByIdentity = <LegacySlotIdentity, LegacySlotRow>{};
  for (final row in ids.keys) {
    if (!row.isInbox) {
      slotsByIdentity[row.identity] = row;
      scopeRows.putIfAbsent(row.identity.personId, () => {}).add(ids[row]!);
    }
  }
  Set<String> requiredRows(String person) =>
      Set.unmodifiable(scopeRows[person] ?? const <String>{});

  for (final entry in ids.entries) {
    final row = entry.key;
    final id = entry.value;
    result[id] = active
        ? await _readSlot(
            anchor: anchor,
            id: id,
            row: row,
            view: view,
            mayRead:
                view.selfEntitled(row.identity.personId) &&
                reader.personId != row.identity.personId,
            keyring: keyring,
            ownWeb: ownWebs[row.identity.writer],
            requiredRows: requiredRows(row.identity.personId),
            nowMillis: nowMillis,
            tombstoneBudget: tombstoneBudget,
            plansAllowed: plansAllowed,
          )
        : _rejected;
  }
  for (final entry in local) {
    final id = legacySourceId(entry.descriptor(anchor));
    if (!active ||
        entry.owner != actorId ||
        entry.ownerRecord != reader.recordDigest ||
        entry.id.isEmpty ||
        entry.revision < 0 ||
        entry.doc.listId != anchor.listId) {
      result[id] = _rejected;
      continue;
    }
    if (!entry.ready ||
        !view.selfEntitled(entry.personId) ||
        reader.personId == entry.personId) {
      result[id] = _unreadable;
      continue;
    }
    if (entry.kind == LegacyLocalKind.webQueue) {
      final queue = entry.queue;
      final delivery = entry.delivery;
      // Queue entries are field deltas. The conversion restores the record
      // from the proven scope and checks its resulting recipient.
      if (reader.kind != DeviceKind.web ||
          queue == null ||
          !queue.delta.sameContents(entry.doc) ||
          !entry.doc.collections.keys.every(kScopeCollectionNames.contains) ||
          (delivery != null &&
              (!delivery.isInbox ||
                  delivery.identity.writer != actorId ||
                  delivery.identity.writerRecord != reader.recordDigest ||
                  delivery.identity.personId != entry.personId))) {
        result[id] = _rejected;
        continue;
      }
      result[id] = _covered(
        LegacyOpenedSource(
          sourceId: id,
          syncId: anchor.syncId,
          kind: LegacySourceKind.queue,
          doc: entry.doc,
          personId: entry.personId,
          web: LegacyWebSource(
            webId: actorId,
            webPersonId: reader.personId!,
            nowMillis: nowMillis,
            requiredScopeSources: requiredRows(entry.personId),
            tombstoneBudget: tombstoneBudget,
            entry: queue,
            queueRevision: entry.revision,
            delivery: delivery?.identity,
            deliveryRowVersion: delivery?.version,
            plansAllowed: plansAllowed,
          ),
        ),
      );
      continue;
    }
    if (reader.kind != DeviceKind.mobile ||
        !legacyScopeContentsMatch(
          entry.doc,
          entry.personId,
          fieldDelta: entry.kind == LegacyLocalKind.edit,
        )) {
      result[id] = _rejected;
      continue;
    }
    if (entry.kind == LegacyLocalKind.edit &&
        entry.doc.collections.values
            .expand((records) => records.values)
            .expand((record) => record.fields.values)
            .any((field) => field.stamp.node != actorId)) {
      result[id] = _rejected;
      continue;
    }
    if (entry.kind == LegacyLocalKind.scopeCopy) {
      final receipt = entry.receipt;
      final copy = receipt == null
          ? null
          : _readReceipt(
              anchor,
              view,
              reader,
              receipt,
              entry,
              slotsByIdentity[receipt.row.identity],
            );
      final exact = result.values
          .map((r) => r.source)
          .nonNulls
          .where(
            (s) =>
                s.kind == LegacySourceKind.slot &&
                s.personId == entry.personId &&
                s.doc.sameContents(entry.doc),
          )
          .toList();
      final proof = copy ?? (exact.length == 1 ? exact.single : null);
      result[id] = proof == null
          ? (
              status: LegacySourceReadStatus.unreadable,
              source: LegacyOpenedSource(
                sourceId: id,
                syncId: anchor.syncId,
                kind: LegacySourceKind.adopted,
                doc: entry.doc,
                personId: entry.personId,
                proven: false,
              ),
            )
          : _covered(_adopt(id, proof));
      if (copy != null && result[copy.sourceId]?.source?.proven != true) {
        result[copy.sourceId] = _covered(copy);
      }
      continue;
    }
    result[id] = _covered(
      LegacyOpenedSource(
        sourceId: id,
        syncId: anchor.syncId,
        kind: entry.kind == LegacyLocalKind.overflow
            ? LegacySourceKind.overflow
            : LegacySourceKind.local,
        doc: entry.doc,
        personId: entry.personId,
      ),
    );
  }
  return Map.unmodifiable(result);
}

const LegacySourceRead _unreadable = (
  status: LegacySourceReadStatus.unreadable,
  source: null,
);
const LegacySourceRead _rejected = (
  status: LegacySourceReadStatus.rejected,
  source: null,
);

/// Opened with provenance. Actual record coverage is checked against the
/// conversion and again after reopening the confirmed RG 4.
LegacySourceRead _covered(LegacyOpenedSource source) =>
    (status: LegacySourceReadStatus.covered, source: source);

bool legacyScopeContentsMatch(
  FamilyDoc doc,
  String person, {
  bool fieldDelta = false,
}) => doc.collections.entries.every(
  (collection) =>
      kScopeCollectionNames.contains(collection.key) &&
      collection.value.values.every(
        (record) =>
            record.isDeleted ||
            record['recipientId'] == person ||
            (fieldDelta && !record.fields.containsKey('recipientId')),
      ),
);

Future<LegacySourceRead> _readCommon(
  LegacySnapshotAnchor anchor,
  String id,
  LegacyCommonRow row,
  RegistryView view,
  FamilyKey? simple,
  FamilyKeyring? epoch,
) async {
  final bytes = row.bytes;
  if (bytes == null) return _unreadable;
  if (row.revision < 0 || sha256Hex(bytes) != row.sha256) return _rejected;
  try {
    final FamilyDoc doc;
    if (row.format == kSimpleEnvelopeVersion) {
      if (simple == null) return _unreadable;
      doc = FamilyDoc.fromJson(
        (await open(bytes, key: simple, expectedListId: anchor.listId)).doc,
      );
    } else if (row.format == kFamilyEnvelopeVersion) {
      List<int>? resolveWriter(String writer, String digest) {
        final member = view.member(writer);
        final record = view.registry.recordByDigest(digest);
        if (!anchor.activeDevices.contains(writer) ||
            member == null ||
            record == null ||
            record.deviceId != writer ||
            record.kind != member.kind ||
            !constantTimeEquals(record.keys.signing, member.signingKey)) {
          return null;
        }
        return member.signingKey;
      }

      final FamilyEnvelopeHeader header;
      try {
        header = await verifyFamilyEnvelope(
          bytes,
          expectedListId: anchor.listId,
          expectedSyncId: anchor.syncId,
          resolveWriter: resolveWriter,
        );
      } on EnvelopeAuthException {
        return _rejected;
      }
      if (header.revision != row.revision) return _rejected;
      doc = (await openFamilyEnvelope(
        bytes,
        expectedListId: anchor.listId,
        expectedSyncId: anchor.syncId,
        keyring: epoch ?? FamilyKeyring.empty,
        resolveWriter: resolveWriter,
      )).doc;
    } else {
      return _rejected;
    }
    return doc.listId == anchor.listId
        ? _covered(
            LegacyOpenedSource(
              sourceId: id,
              syncId: anchor.syncId,
              kind: LegacySourceKind.common,
              doc: doc,
            ),
          )
        : _rejected;
  } on EnvelopeMissingKeyException {
    return _unreadable;
  } on EnvelopeAuthException {
    return _unreadable;
  } on EnvelopeException {
    return _rejected;
  } on FormatException {
    return _rejected;
  }
}

Future<LegacySourceRead> _readSlot({
  required LegacySnapshotAnchor anchor,
  required String id,
  required LegacySlotRow row,
  required RegistryView view,
  required bool mayRead,
  required SurpriseKeyring keyring,
  required KnownDevice? ownWeb,
  required Set<String> requiredRows,
  required int nowMillis,
  required int tombstoneBudget,
  required bool plansAllowed,
}) async {
  final bytes = row.bytes;
  final identity = row.identity;
  if (row.version < 0 || row.version > anchor.version) return _rejected;
  final authorized = _authorizedWriter(view, anchor, row, ownWeb);
  final writer =
      authorized ??
      (row.retirementVersion == null &&
              anchor.activeDevices.contains(identity.writer)
          ? view.member(identity.writer)
          : null);
  if (writer == null ||
      writer.kind != (row.isInbox ? DeviceKind.web : DeviceKind.mobile) ||
      writer.personId == null ||
      writer.personId == identity.personId ||
      writer.recordDigest != identity.writerRecord) {
    return _rejected;
  }
  LegacyWebSource webSource(OpenedSlot? opened) => LegacyWebSource(
    webId: writer.deviceId,
    webPersonId: writer.personId!,
    nowMillis: nowMillis,
    requiredScopeSources: requiredRows,
    tombstoneBudget: tombstoneBudget,
    slot: opened,
    plansAllowed: plansAllowed,
  );
  LegacySourceRead unreadable() => row.isInbox && authorized != null && mayRead
      ? (
          status: LegacySourceReadStatus.unreadable,
          source: LegacyOpenedSource(
            sourceId: id,
            syncId: anchor.syncId,
            kind: LegacySourceKind.inbox,
            doc: FamilyDoc.empty(anchor.listId),
            personId: identity.personId,
            slot: identity,
            rowVersion: row.version,
            proven: false,
            web: webSource(null),
          ),
        )
      : _unreadable;
  if (bytes == null) return unreadable();
  if (row.downloadEtag != anchor.etag || sha256Hex(bytes) != identity.sha256) {
    return _rejected;
  }
  try {
    final sealed = SealedSlot.parse(bytes);
    final h = sealed.header;
    if (h.listId != anchor.listId ||
        h.personId != identity.personId ||
        h.writer != identity.writer ||
        h.epoch != identity.epoch ||
        h.kid != identity.kid ||
        h.revision != identity.revision ||
        !await sealed.verifySignature(writer.signingKey)) {
      return _rejected;
    }
    if (h.revision > nowMillis + kMaxSlotClockSkew.inMilliseconds) {
      return _unreadable;
    }
    if (!mayRead || authorized == null) return _unreadable;
    final key = keyring.keyFor(h.personId, h.epoch, h.kid);
    if (key == null) return unreadable();
    final OpenedSlot opened;
    try {
      opened = await sealed.open(
        expectedListId: anchor.listId,
        key: key,
        signingKey: writer.signingKey,
      );
    } on SlotAuthException {
      return unreadable();
    }
    if (!row.isInbox && opened.foreignRecords != 0) return _rejected;
    return _covered(
      LegacyOpenedSource(
        sourceId: id,
        syncId: anchor.syncId,
        kind: row.isInbox ? LegacySourceKind.inbox : LegacySourceKind.slot,
        doc: opened.doc,
        personId: h.personId,
        slot: identity,
        rowVersion: row.version,
        policy: row.isInbox ? null : opened.policy,
        writerPersonId: writer.personId,
        seen: Map.unmodifiable(opened.seen),
        planInboxSeen: Map.unmodifiable(opened.planInboxSeen),
        rejectedInboxes: Map.unmodifiable(opened.rejectedInboxes),
        web: row.isInbox ? webSource(opened) : null,
      ),
    );
  } on ProtectedEnvelopeException {
    return _rejected;
  }
}

KnownDevice? _authorizedWriter(
  RegistryView view,
  LegacySnapshotAnchor anchor,
  LegacySlotRow row,
  KnownDevice? ownWeb,
) {
  final identity = row.identity;
  final retirement = row.retirementVersion;
  final historical = row.historicalView;
  final RegistryView atWrite;
  if (retirement != null) {
    if (row.isInbox ||
        anchor.activeDevices.contains(identity.writer) ||
        !view.explicitlyRevoked.contains(identity.writer) ||
        retirement <= row.version ||
        retirement > anchor.version ||
        historical == null ||
        historical.listId != anchor.listId ||
        !historical.selfApproved ||
        historical.revokedByOthers) {
      return null;
    }
    atWrite = historical;
  } else {
    if (!anchor.activeDevices.contains(identity.writer)) return null;
    atWrite = view;
  }
  final writer = row.isInbox
      ? ownWeb
      : atWrite.entitled(identity.writer, identity.personId);
  return writer?.recordDigest == identity.writerRecord &&
          writer?.personId != identity.personId &&
          identity.epoch <= atWrite.epoch
      ? writer
      : null;
}

LegacyOpenedSource? _readReceipt(
  LegacySnapshotAnchor current,
  RegistryView view,
  KnownDevice actor,
  LegacyAdoptionReceipt receipt,
  LegacyLocalSource entry,
  LegacySlotRow? currentRow,
) {
  final anchor = receipt.anchor;
  final row = receipt.row;
  final identity = row.identity;
  final before = receipt.historicalView;
  if (anchor.listId != current.listId ||
      anchor.syncId != current.syncId ||
      anchor.etag.isEmpty ||
      anchor.version > current.version ||
      (anchor.version == current.version && anchor.etag != current.etag) ||
      before.listId != current.listId ||
      row.isInbox ||
      identity.personId != entry.personId ||
      identity.epoch > before.epoch ||
      receipt.observer != actor.deviceId ||
      before.me != receipt.observer ||
      before.self.recordDigest != receipt.observerRecord ||
      !constantTimeEquals(before.self.signingKey, actor.signingKey) ||
      !anchor.activeDevices.contains(receipt.observer) ||
      !anchor.activeDevices.contains(identity.writer) ||
      !before.selfEntitled(entry.personId) ||
      before.entitled(identity.writer, entry.personId)?.recordDigest !=
          identity.writerRecord ||
      !legacyReceiptChronology(
        current: current,
        view: view,
        writer: identity.writer,
        receivedAt: anchor.version,
        observedVersion: row.version,
        currentRowVersion: currentRow?.version,
        retirementVersion: currentRow?.retirementVersion,
      ) ||
      receipt.copySha256 != sha256Hex(utf8.encode(entry.doc.canonicalJson()))) {
    return null;
  }
  return LegacyOpenedSource(
    sourceId: legacySourceId(row.descriptor(anchor)),
    syncId: anchor.syncId,
    kind: LegacySourceKind.adopted,
    doc: entry.doc,
    personId: entry.personId,
    slot: identity,
    rowVersion: row.version,
    seen: Map.unmodifiable(receipt.seen),
  );
}

/// A vanished row can still have a receipt from before signed retirement.
bool legacyReceiptChronology({
  required LegacySnapshotAnchor current,
  required RegistryView view,
  required String writer,
  required int receivedAt,
  required int observedVersion,
  int? currentRowVersion,
  int? retirementVersion,
}) {
  if (observedVersion < 0 ||
      observedVersion > receivedAt ||
      receivedAt > current.version ||
      (currentRowVersion != null &&
          (currentRowVersion < observedVersion ||
              currentRowVersion > current.version))) {
    return false;
  }
  if (current.activeDevices.contains(writer)) {
    return retirementVersion == null && !view.revoked.contains(writer);
  }
  return view.explicitlyRevoked.contains(writer) &&
      receivedAt < current.version &&
      (retirementVersion == null ||
          (receivedAt < retirementVersion &&
              (currentRowVersion ?? observedVersion) < retirementVersion &&
              retirementVersion <= current.version));
}

LegacyOpenedSource _adopt(String id, LegacyOpenedSource copy) =>
    LegacyOpenedSource(
      sourceId: id,
      syncId: copy.syncId,
      kind: LegacySourceKind.adopted,
      doc: copy.doc,
      personId: copy.personId,
      slot: copy.slot,
      rowVersion: copy.rowVersion,
      seen: copy.seen,
    );
