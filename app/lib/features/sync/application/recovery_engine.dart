import 'dart:math' show max;

import 'package:clock/clock.dart';

import '../../../core/sync/common_envelope_v4.dart';
import '../../../core/sync/device_registry.dart';
import '../../../core/sync/envelope.dart';
import '../../../core/sync/access_policy.dart';
import '../../../core/sync/family_doc.dart';
import '../../../core/sync/family_candidate.dart' show sha256Hex;
import '../../../core/sync/hlc.dart';
import '../../../core/sync/legacy_surprise_conversion.dart';
import '../../../core/sync/model.dart';
import '../../../core/sync/protected_doc.dart';
import '../../../core/sync/recovery.dart';
import '../../family/data/family_store.dart';
import '../../family/data/generation_store.dart';
import '../../family/data/gift_delete_store.dart';
import '../../family/data/surprise_migration_journal.dart';
import '../data/sync_transport.dart' show SyncFailure, SyncTransportException;
import '../data/sync_transport_v2.dart';
import '../data/recovery_transport.dart' show knownRecoveryServerCodes;
import 'common_v2.dart';
import 'recovery_controller.dart';
import 'recovery_local_merge.dart';
import 'stored_sync_v2_local.dart';
import 'surprise_migration.dart';
import 'sync_v2_engine.dart';

Iterable<String> _surpriseKeyIds(SurpriseKeyring ring) =>
    ring.keys.map((key) => '${key.personId}/${key.epoch}/${key.kid}');

/// Which keys a capsule has, without their secrets.
List<String> recoveryKeyIds(RecoveryCapsulePayload payload) => [
  for (final candidate in payload.commonKeys.keyring.candidates) candidate.kid,
  ..._surpriseKeyIds(payload.surpriseKeys),
];

/// Captures the normative inventory from a pinned generation under the family
/// lock. The capsule never substitutes references for local-only resources.
class RecoveryExporter {
  RecoveryExporter(this.generations, this.reader);
  final GenerationStore generations;
  final RecoveryReader reader;

  Future<bool> _hasOtherGeneration(String sid) async {
    for (final id in await generations.generationIds(
      includeRecoveryRetained: false,
    )) {
      if (id == sid) continue;
      final identity = await (await generations.open(id)).family.readSyncV2();
      // Recovery archives are aliases of this generation, not a renewal.
      if (identity?.syncId != sid) return true;
    }
    return false;
  }

  /// Deletions that can still be undone or are just being applied. The list
  /// does not have them yet, so a capture has to wait for them. One that is
  /// still there a minute later is stuck: the capture reports it.
  Future<bool> hasPendingDeletes(String sid) async {
    final context = await generations.open(sid);
    final family = await context.family.load();
    if (family == null) return false;
    try {
      final now = clock.now();
      return (await context.giftDeletes.read(family.identity)).values.any(
        (intent) =>
            now.isBefore(intent.expiresAt.add(const Duration(minutes: 1))),
      );
    } on GiftDeleteJournalUnavailable {
      return false; // The capture reports it.
    }
  }

  /// Whether a copy with the keys in [stored] ([recoveryKeyIds]) opens what
  /// this phone publishes now. A copy of an earlier version does not say which
  /// keys it has, so it counts as one that does not. Null when the keys of this
  /// phone cannot be read: then nothing is known.
  Future<bool?> coversKeys(String sid, Object? stored) async {
    try {
      final context = await generations.open(sid);
      final store = context.family;
      final floor = await store.readCommonFormatFloor();
      final raw = await store.readCommonKeys();
      if (raw == null &&
          (floor == 2 ||
              await store.commonKeysMarked() ||
              await store.readCommonKeyMode() == CommonKeyMode.epoch)) {
        return null;
      }
      final common = raw == null
          ? CommonKeyState()
          : CommonKeyState.fromJson(raw);
      final identity = await store.readSyncV2();
      if (identity == null) return null;
      final needed = {
        ?common.lastKid,
        // A key of this phone may be in use before anybody else has it.
        for (final entry in common.keyring.entries)
          if (entry.own && entry.usable) entry.candidate.kid,
        // Since RG 4 the surprises travel in the common list.
        if (floor < kCommonEnvelopeV4Version)
          ..._surpriseKeyIds(
            await context.deviceKeys.readKeyring(identity.listId),
          ),
      };
      return stored is List && needed.difference(stored.toSet()).isEmpty;
    } on Object {
      return null;
    }
  }

  Future<RecoveryCapsulePayload> capture(String sid) async {
    final context = await generations.open(sid);
    final store = context.family;
    await store.assertWritable();
    final blockers = await store.recoveryBlockers();
    final otherGeneration = await _hasOtherGeneration(sid);
    if (blockers.person ||
        blockers.protection ||
        blockers.resources ||
        await store.readPendingV2() != null ||
        await store.readLegacyV1() != null ||
        await generations.journal.read() != null ||
        otherGeneration ||
        await store.recoveryActivationPending()) {
      throw const RecoveryIncomplete('transition_pending');
    }
    final identity = (await store.readSyncV2())!;
    final family = (await store.load())!;
    if ((await context.giftDeletes.read(family.identity)).isNotEmpty) {
      throw const RecoveryIncomplete('local_resources_pending');
    }
    final keys = (await context.deviceKeys.read())!;
    final floor = await store.readCommonFormatFloor();
    final mode = floor == kCommonEnvelopeV4Version
        ? await store.readCommonKeyMode()
        : null;
    if (floor == kCommonEnvelopeV4Version && mode == null) {
      throw const RecoveryIncomplete('common_mode_conflict');
    }
    final commonRaw = await store.readCommonKeys();
    if (commonRaw == null &&
        (await store.commonKeysMarked() ||
            floor == 2 ||
            mode == CommonKeyMode.epoch)) {
      throw const RecoveryIncomplete('missing_common_keyring');
    }
    final common = commonRaw == null
        ? CommonKeyState()
        : CommonKeyState.fromJson(commonRaw);
    final state = V2SyncState.fromJson(await store.readSyncV2State());
    final proof = await store.readV1ProofKey();
    final floors = await store.readRecoveryRevisionFloors();
    var hlc =
        floors.hlc ??
        family.doc.maxStamp ??
        Hlc(millis: 0, counter: 0, node: identity.deviceId);
    void observe(FamilyDoc doc) {
      if (doc.maxStamp != null && doc.maxStamp! > hlc) hlc = doc.maxStamp!;
    }

    observe(family.doc);
    if (hlc.node != identity.deviceId) {
      final counter = hlc.counter + 1;
      hlc = Hlc(
        millis: hlc.millis + (counter > kMaxHlcCounter ? 1 : 0),
        counter: counter > kMaxHlcCounter ? 0 : counter,
        node: identity.deviceId,
      );
    }
    final revisions = <String, int>{};
    for (final e in floors.slots.entries) {
      final pair = e.key.split('/');
      if (pair[1] == identity.deviceId) revisions[pair[0]] = e.value;
    }
    for (final slot in (await store.readSlots()).all) {
      final h = slot.header;
      if (h.writer == identity.deviceId) {
        revisions[h.personId] = max(revisions[h.personId] ?? 0, h.revision);
      }
    }
    final transition = RecoveryTransitionState(
      v1Proof: proof == null
          ? null
          : RecoveryV1Proof(
              listId: (proof as Map)['l'] as String,
              key: FamilyKey.fromBase64Url(proof['k'] as String),
              sinceMillis: proof['s'] as int,
            ),
      legacyV1Pending: await store.readLegacyV1() != null,
      pendingV2: await store.readPendingV2() != null,
      personChangePending: blockers.person,
      protectionPending: blockers.protection,
      renewalPending:
          await generations.journal.read() != null || otherGeneration,
      localResourcesPending:
          blockers.resources || await store.recoveryActivationPending(),
    );
    if (transition.blocksPublication ||
        state.commonMigration ||
        state.commonMigrationPut ||
        state.version == null) {
      throw const RecoveryIncomplete('transition_pending');
    }
    final payload = RecoveryCapsulePayload(
      identity: identity,
      deviceName: family.identity.deviceName,
      peerName: family.identity.peerName,
      paired: family.identity.paired,
      personId: family.identity.selfRecipientId,
      formerSelf: family.identity.formerSelf,
      inheritedSharedList: family.identity.inheritedSharedList,
      deviceKeys: keys,
      familyKey: family.key,
      registry: (await store.readRegistry())!,
      commonKeys: RecoveryCommonKeys(
        keyring: common.keyring,
        revision: common.revision,
        lastKid: common.lastKid,
      ),
      surpriseKeys: await context.deviceKeys.readKeyring(identity.listId),
      commonKeysMarked: await store.commonKeysMarked(),
      commonFormatFloor: floor,
      commonMode: mode,
      resume: RecoveryResumeState(
        versionFloor: state.version!,
        hlc: hlc,
        slotRevisions: revisions,
        minSlotRevisions: state.minSlotRevisions,
        knownMembers: state.knownMembers,
        pendingRevocations: state.pendingRevocations,
        pendingUnbackedRevocations: state.pendingUnbackedRevocations,
        revocationOperations: state.revocationOperations,
        keyPackageOutbox: state.keyPackageOutbox,
        commonKeyOutbox: common.outbox,
        commonFormatV2: state.commonFormatV2,
        commonMigration: state.commonMigration,
        commonMigrationPut: state.commonMigrationPut,
      ),
      transition: transition,
    );
    // Full remote read proves local document/scopes can be reconstructed.
    final result = await reader.download(
      payload,
      const {},
      null,
      keepForInstall: false,
    );
    final remote = result.installation;
    if (remote == null || result.incompleteReason != null) {
      throw RecoveryIncomplete(result.incompleteReason ?? 'incomplete_remote');
    }
    bool covered(FamilyDoc local, FamilyDoc remote) =>
        remote.merge(local).canonicalJson() == remote.canonicalJson();
    if (!covered(family.doc, remote.doc)) {
      throw const RecoveryIncomplete('local_resources_pending');
    }
    // The scopes keep their own clocks and move only through the synced list.
    final scopes = await store.readLegacyMigrationScopes();
    final overflow = [
      for (final entry in scopes.entries)
        if (entry.value.overflow case final doc?
            when doc.recordsIn(Collections.gifts).isNotEmpty)
          LegacyOpenedSource(
            sourceId: entry.key,
            syncId: sid,
            kind: LegacySourceKind.overflow,
            personId: entry.key,
            doc: doc,
          ),
    ];
    if (overflow.isNotEmpty) {
      if (remote.payload.commonMode == null) {
        throw const RecoveryIncomplete('local_resources_pending');
      }
      final conversion = convertLegacySurprises(
        listId: identity.listId,
        syncId: sid,
        sources: overflow,
        confirmed: remote.doc,
      );
      if (overflow.any(
        (source) =>
            !conversion.coversSource(source.sourceId, reopened: remote.doc),
      )) {
        throw const RecoveryIncomplete('local_resources_pending');
      }
    }
    if (remote.payload.commonMode != null) {
      final journal = await store.readSurpriseMigrationJournal(identity);
      if (scopes.values.any((entry) => entry.scope != null) ||
          journal.lateSources.isNotEmpty) {
        final checked = await reader.download(
          remote.payload,
          const {},
          context,
          keepForInstall: false,
        );
        final installation = checked.installation;
        if (installation == null ||
            checked.incompleteReason != null ||
            installation.migration?.lateSources.isNotEmpty == true ||
            !covered(installation.doc, remote.doc)) {
          throw const RecoveryIncomplete('local_resources_pending');
        }
      }
    } else {
      for (final entry in scopes.entries) {
        if (entry.key == payload.personId) continue;
        if (entry.value.scope case final scope?
            when !covered(
              scope,
              remote.scopes[entry.key] ?? FamilyDoc.empty(identity.listId),
            )) {
          throw const RecoveryIncomplete('local_resources_pending');
        }
      }
    }
    // Keep local obligations and maxima even when a GET learns newer keys.
    return mergeRecoveryLocal(remote.payload, context);
  }
}

/// Reads through the production engine on isolated encrypted stores. Neither
/// validation nor download can create a list or publish an empty document.
class EngineRecoveryReader implements RecoveryReader {
  EngineRecoveryReader({required this.generations, required this.transport});
  final GenerationStore generations;
  final SyncV2Transport transport;

  Future<RecoveryInstallation> _read(
    RecoveryCapsulePayload p,
    GenerationContext? local, {
    bool keepForInstall = false,
    bool includePending = false,
  }) async {
    final target = generations.recoveryReader(p.identity.syncId);
    var discard = true;
    try {
      await target.family.touchRecoveryWorkspace();
      final installation = await _readWorkspace(
        p,
        local,
        includePending: includePending,
      );
      discard = !keepForInstall;
      return installation;
    } on RecoveryIncomplete catch (e) {
      discard = e.code != 'missing_scope_package';
      rethrow;
    } on SyncTransportException catch (e) {
      discard = switch (e.failure) {
        SyncFailure.network ||
        SyncFailure.server ||
        SyncFailure.rateLimited => false,
        _ => true,
      };
      rethrow;
    } finally {
      try {
        if (discard || !await target.family.hasRecoverySlotProgress()) {
          await target.family.clearRecoveryWorkspace();
        }
      } on Object {
        // A cleanup error must not replace the original result. Abandon or
        // startup pruning can retry erasing the isolated workspace.
      }
    }
  }

  Future<RecoveryInstallation> _readWorkspace(
    RecoveryCapsulePayload p,
    GenerationContext? local, {
    required bool includePending,
  }) async {
    p = await mergeRecoveryLocal(p, local);
    if (p.transition.blocksPublication ||
        p.resume.commonMigration ||
        p.resume.commonMigrationPut) {
      throw const RecoveryIncomplete('transition_pending');
    }
    final target = generations.recoveryReader(p.identity.syncId);
    for (final person in (await target.family.readRecoveryScopes()).keys) {
      await target.family.deleteScope(person);
    }
    await target.deviceKeys.restoreReadWorkspace(p.deviceKeys);
    await target.deviceKeys.purgePerson(p.personId);
    await target.deviceKeys.saveKeyring(p.identity.listId, p.surpriseKeys);
    await target.family.saveFamily(
      StoredFamily(
        identity: FamilyIdentity(
          listId: p.identity.listId,
          node: p.identity.deviceId,
          deviceName: p.deviceName,
          selfRecipientId: p.personId,
          formerSelf: p.formerSelf,
          inheritedSharedList: p.inheritedSharedList,
          paired: p.paired,
          peerName: p.peerName,
        ),
        key: p.familyKey,
        doc: FamilyDoc.empty(p.identity.listId),
      ),
    );
    await target.family.saveSyncV2(p.identity);
    final source = includePending ? local?.family : null;
    final openedSlots = <LegacyOpenedSource>[];
    SurpriseMigrationJournal? recovered;
    if (source != null) {
      recovered = await source.readSurpriseMigrationJournal(p.identity);
      final sourceFloor = await source.readCommonFormatFloor();
      final stored = await source.load();
      final sourceRegistry = await source.readRegistry(anchor: p.anchor);
      if (stored != null && sourceRegistry != null) {
        final sourceView = await sourceRegistry.viewFor(
          rules: identityRulesForCommonFormat(sourceFloor),
          me: p.identity.deviceId,
          mySigningKey: p.deviceKeys.publicKeys.signing,
          livePeople: livePeopleOf(stored.doc),
        );
        final slots = await source.readSlots();
        final keys = await local!.deviceKeys.readKeyring(p.identity.listId);
        for (final person in slots.people) {
          if (person == p.personId) continue;
          final opened = await openScope(
            personId: person,
            slots: slots,
            keyring: keys,
            view: sourceView,
          );
          if (opened == null) continue;
          for (final part in opened.parts.values) {
            final h = part.header;
            if (part.foreignRecords != 0 ||
                h.revision >
                    clock.now().millisecondsSinceEpoch +
                        kMaxSlotClockSkew.inMilliseconds) {
              continue;
            }
            final writer = sourceView.entitled(h.writer, person)!;
            final hash = sha256Hex(slots.slotOf(person, h.writer)!.bytes);
            openedSlots.add(
              LegacyOpenedSource(
                sourceId: 'recovery-$hash',
                syncId: p.identity.syncId,
                kind: LegacySourceKind.slot,
                doc: part.doc,
                personId: person,
                slot: (
                  personId: person,
                  writer: h.writer,
                  writerRecord: writer.recordDigest,
                  epoch: h.epoch,
                  kid: h.kid,
                  revision: h.revision,
                  sha256: hash,
                ),
                policy: part.policy,
                writerPersonId: writer.personId,
                seen: part.seen,
              ),
            );
          }
        }
      }
      final legacyDoc = sourceFloor < kCommonEnvelopeV4Version
          ? stored?.doc
          : null;
      final late = legacyDoc == null
          ? null
          : await SurpriseMigration.encodeLegacyCommon(
              legacyDoc,
              identity: p.identity,
              run: target.family.runFamilyTask,
            );
      await target.family.updateSurpriseMigrationJournal(p.identity, (journal) {
        if (late != null) {
          journal.retainEncodedOriginal(late.key, late.bytes);
          journal.markLateSource(late.key, late.descriptor);
        }
      }, recovered: recovered);
    }
    await target.family.saveRegistry(p.registry);
    await target.family.saveSlots(SlotSet.empty);
    await target.family.saveCommonKeys(
      CommonKeyState(
        keyring: p.commonKeys.keyring,
        revision: p.commonKeys.revision,
        lastKid: p.commonKeys.lastKid,
        outbox: p.resume.commonKeyOutbox,
      ).toJson(),
    );
    if (p.commonMode case final mode?) {
      await target.family.saveCommonKeyMode(mode);
    }
    await target.family.raiseCommonFormatFloor(p.commonFormatFloor);
    if (p.commonKeysMarked) await target.family.markCommonKeys();
    await target.family.saveSyncV2State(
      V2SyncState(
        created: true,
        version: p.resume.versionFloor,
        minSlotRevisions: {
          ...p.resume.minSlotRevisions,
          for (final e in p.resume.slotRevisions.entries)
            '${e.key}/${p.identity.deviceId}': max(
              e.value,
              p.resume.minSlotRevisions['${e.key}/${p.identity.deviceId}'] ?? 0,
            ),
        },
        knownMembers: p.resume.knownMembers,
        pendingRevocations: p.resume.pendingRevocations,
        pendingUnbackedRevocations: p.resume.pendingUnbackedRevocations,
        revocationOperations: p.resume.revocationOperations,
        keyPackageOutbox: p.resume.keyPackageOutbox,
        commonFormatV2: p.resume.commonFormatV2,
      ).toJson(),
    );
    final adapter = StoredSyncV2Local(
      store: target.family,
      deviceKeys: target.deviceKeys,
      identity: p.identity,
      keys: p.deviceKeys,
      familyKey: p.familyKey,
      recoverySource: source,
      recoveryOpenedSlots: openedSlots,
    );
    final auth = V2Auth(
      syncId: p.identity.syncId,
      deviceId: p.identity.deviceId,
      credential: p.deviceKeys.serviceCredential,
    );
    try {
      final renewal = await transport.getRenewal(auth);
      if (renewal.renewal != null) {
        throw const RecoveryIncomplete('renewal_pending');
      }
      final outcome = await SyncV2Engine(
        transport: transport,
        local: adapter,
        readOnly: true,
        commonV2Ready: false,
      ).sync();
      final floor = await target.family.readCommonFormatFloor();
      final doc = await adapter.common();
      final registry = await adapter.registry();
      // La lectura autenticada comprueba los slots con las reglas heredadas.
      final identityView = floor == kCommonEnvelopeV4Version
          ? await registry.viewFor(
              rules: identityRulesForCommonFormat(floor),
              me: p.identity.deviceId,
              mySigningKey: p.deviceKeys.publicKeys.signing,
              livePeople: livePeopleOf(doc),
            )
          : outcome.view;
      if (!identityView.selfApproved || identityView.myPerson != p.personId) {
        throw const RecoveryIncomplete('person_changed');
      }
      final latestRenewal = await transport.getRenewal(auth);
      if (latestRenewal.renewal != null) {
        throw const RecoveryIncomplete('renewal_pending');
      }
      final common = (await adapter.readCommonKeys())!;
      final state = await adapter.readState();
      final mode = floor == kCommonEnvelopeV4Version
          ? await adapter.commonKeyMode()
          : null;
      if (floor < p.commonFormatFloor ||
          (p.commonMode != null && mode != p.commonMode)) {
        throw const RecoveryIncomplete('common_mode_conflict');
      }
      final scopes = <String, FamilyDoc>{};
      for (final person in outcome.view.livePeople) {
        if (!outcome.view.selfEntitled(person)) continue;
        final scope = await target.family.readScope(person);
        if (scope != null) scopes[person] = scope;
      }
      final surprises = {
        for (final key in p.surpriseKeys.keys)
          '${key.personId}/${key.epoch}/${key.kid}': key,
      };
      for (final key in (await adapter.updateKeyring((k) => k)).keys) {
        final id = '${key.personId}/${key.epoch}/${key.kid}';
        surprises[id] = surprises[id]?.withAudience(key.audience) ?? key;
      }
      final updated = await RecoveryCapsulePayload.fromJson({
        ...p.toJson(),
        'registry': registry.toLocalStoreJson(),
        'commonKeys': RecoveryCommonKeys(
          keyring: unionRecoveryCommonKeys(
            p.commonKeys.keyring,
            common.keyring,
          ),
          revision: common.revision,
          lastKid: common.lastKid,
        ).toJson(),
        'surpriseKeys': SurpriseKeyring(surprises.values).toJson(),
        'commonFormatFloor': floor,
        if (mode != null) 'commonMode': mode.wireValue,
        'commonKeysMarked':
            p.commonKeysMarked || await target.family.commonKeysMarked(),
        'resume': {
          ...p.resume.toJson(),
          'versionFloor': outcome.version,
          'commonFormatV2': p.resume.commonFormatV2 || state.commonFormatV2,
        },
      });
      return RecoveryInstallation(
        payload: updated,
        doc: doc,
        slots: await adapter.slots(),
        scopes: scopes,
        // A pre-cut installation keeps the original adoption evidence.
        migration: source != null && mode != null
            ? await adapter.readMigrationJournal()
            : recovered,
      );
    } on V2ForbiddenException catch (e) {
      throw RecoveryIncomplete(
        knownRecoveryServerCodes.contains(e.code) ? e.code : 'invalid_response',
      );
    } on V2RenewalGoneException {
      throw const RecoveryIncomplete('generation_gone');
    } on V2RecoveryIncompleteException catch (e) {
      throw RecoveryIncomplete(e.code);
    } on V2RevokedException {
      throw const RecoveryIncomplete('revoked');
    } on V2RollbackException {
      throw const RecoveryIncomplete('snapshot_rollback');
    } on V2ListGoneException {
      throw const RecoveryIncomplete('generation_gone');
    } on V2CommonUpdateRequired {
      throw const RecoveryIncomplete('unsupported_or_invalid_data');
    } on EnvelopeException {
      throw const RecoveryIncomplete('common_unavailable');
    }
  }

  @override
  Future<RecoveryCapsulePayload> verify(
    RecoveryCapsulePayload capsule,
    GenerationContext? local,
  ) async => (await _read(capsule, local)).payload;

  @override
  Future<RecoveryDownload> download(
    RecoveryCapsulePayload capsule,
    Map<String, Object?> progress,
    GenerationContext? local, {
    bool keepForInstall = true,
  }) async => RecoveryDownload(
    progress: const {'verified': true},
    installation: await _read(
      capsule,
      local,
      keepForInstall: keepForInstall,
      includePending: true,
    ),
  );
}
