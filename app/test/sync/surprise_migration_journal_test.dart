import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/device_keys.dart';
import 'package:regalos/core/sync/device_registry.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/legacy_contribution.dart';
import 'package:regalos/core/sync/pairing_v2.dart';
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/data/generation_storage.dart';
import 'package:regalos/features/family/data/storage.dart';
import 'package:regalos/features/family/data/storage_memory.dart';
import 'package:regalos/features/family/data/surprise_migration_journal.dart';

final identity = SyncIdentityV2(
  listId: 'family',
  deviceId: 'leo',
  syncId: 'AAAAAAAAAAAAAAAAAAAAAA',
);
final first = (sourceId: 'a' * 64, revision: 1, sha256: 'b' * 64);
final second = (sourceId: 'c' * 64, revision: 2, sha256: 'd' * 64);

class InterruptedFiles extends MemoryFileStore {
  bool interrupt = false;

  @override
  Future<void> writeAtomic(String name, Uint8List bytes) async {
    if (interrupt) throw StateError('interrupted replacement');
    await super.writeAtomic(name, bytes);
  }
}

void main() {
  late MemorySecretStore secrets;
  late InterruptedFiles files;
  FamilyStore reopen([SecretStore? override]) {
    final selected = override ?? secrets;
    return FamilyStore(
      secrets: selected,
      files: files,
      deviceKeys: DeviceKeysStore(selected),
    );
  }

  Future<SurpriseMigrationJournal> read() =>
      reopen().readSurpriseMigrationJournal(identity);
  Future<void> update(void Function(SurpriseMigrationJournal) edit) =>
      reopen().updateSurpriseMigrationJournal(identity, edit);

  setUp(() async {
    secrets = MemorySecretStore();
    files = InterruptedFiles();
    await reopen().saveSyncV2(identity);
  });

  test('journal decoding enforces the pending quota inside the file limit', () {
    final journal = SurpriseMigrationJournal(identity);
    final limit = journal.remainingPendingBytes;
    journal.retainEncodedOriginal(first, Uint8List(limit));
    final json = journal.toJson();
    expect(
      SurpriseMigrationJournal.fromJson(json, identity).remainingPendingBytes,
      0,
    );
    (json['attempts'] as List).add({
      'id': 'extra',
      'kind': 'fullWrite',
      'version': 1,
      'bytes': encodeBase64Url([1]),
      'sources': [],
      'result': 'pending',
    });
    expect(
      () => SurpriseMigrationJournal.fromJson(json, identity),
      throwsA(isA<EnvelopeTooLargeException>()),
    );
  });

  test('recovers inventory, original, staged request and partial cut after reopening', () async {
    final keys = await DeviceKeys.generate();
    final record = await DeviceRecord.create(
      keys: keys,
      listId: identity.listId,
      deviceId: identity.deviceId,
      personId: 'leo',
    );
    final signed = await SignedLegacyInventory.sign(
      LegacyInventory(
        listId: identity.listId,
        syncId: identity.syncId,
        owner: identity.deviceId,
        ownerRecord: record.digest,
        revision: 7,
        entries: [],
      ),
      record: record,
      signer: keys,
    );
    await update((journal) => journal.stageInventory(signed));
    expect((await read()).inventory?.toJson(), signed.toJson());
    final original = utf8.encode('an unpublished surprise');
    final contribution = SurpriseMigrationAttempt(
      id: 'request',
      kind: MigrationAttemptKind.contribution,
      version: 8,
      bytes: [4, 5, 6],
      sources: {first: null},
    );
    await update((journal) {
      journal.retainOriginal(first, original);
      journal.prepareAttempt(contribution);
    });
    final staged = await read();
    expect(staged.attempts['request']?.bytes, [4, 5, 6]);
    expect(staged.attempts['request']?.result, MigrationAttemptResult.pending);
    expect(staged.originals[first], original);
    final file = (await files.listNames()).single;
    expect(
      utf8.decode((await files.read(file))!, allowMalformed: true),
      isNot(contains(base64UrlEncode(original))),
    );

    await update(
      (journal) => journal.recordAttemptResult(
        'request',
        MigrationAttemptResult.uploaded,
      ),
    );
    final uploaded = await read();
    expect(
      uploaded.attempts['request']?.result,
      MigrationAttemptResult.uploaded,
    );
    expect(uploaded.originals[first], original);

    final cut = SurpriseMigrationAttempt(
      id: 'cut',
      kind: MigrationAttemptKind.cutover,
      version: 11,
      bytes: [7, 8, 9],
      sources: {
        first: MigrationCoverage.included,
        second: MigrationCoverage.dominated,
      },
    );
    await update((journal) {
      journal.retainOriginal(second, [11, 12]);
      journal.prepareAttempt(cut);
    });
    expect((await read()).attempts['cut']?.bytes, cut.bytes);
    await update((journal) {
      journal.acknowledge(
        first,
        confirmedVersion: 12,
        outcome: MigrationCoverage.included,
      );
    });
    final halfway = await read();
    expect(halfway.originals.keys, [second]);
    expect(halfway.acknowledgements[first]?.confirmedVersion, 12);
    expect(halfway.attempts.keys, ['cut']);
    await expectLater(
      update((journal) => journal.confirmCut('cut', confirmedVersion: 12)),
      throwsStateError,
    );

    await update((journal) {
      journal.acknowledge(
        first,
        confirmedVersion: 13,
        outcome: MigrationCoverage.dominated,
      );
      journal.acknowledge(
        second,
        confirmedVersion: 13,
        outcome: MigrationCoverage.dominated,
      );
    });
    final finished = await read();
    expect(finished.originals, isEmpty);
    expect(finished.attempts.keys, ['cut']);
    expect(finished.acknowledgements[first]?.confirmedVersion, 12);
    expect(finished.acknowledgements[second]?.confirmedVersion, 13);
    expect(
      finished.acknowledgements[second]?.outcome,
      MigrationCoverage.dominated,
    );
    await update((journal) => journal.confirmCut('cut', confirmedVersion: 13));
    expect((await read()).attempts, isEmpty);
  });

  test('losing an atomic write and retrying keeps exact bytes and parallel revisions', () async {
    await update((journal) => journal.retainOriginal(first, [1]));
    files.interrupt = true;
    await expectLater(
      update((journal) {
        journal.acknowledge(
          first,
          confirmedVersion: 2,
          outcome: MigrationCoverage.rejectedInbox,
        );
      }),
      throwsStateError,
    );
    final interrupted = await read();
    expect(interrupted.originals[first], [1]);
    expect(interrupted.acknowledgements, isEmpty);
    files.interrupt = false;
    await Future.wait([
      update((journal) => journal.retainOriginal(second, [2])),
      update((journal) => journal.retainOriginal(first, [1])),
    ]);
    expect((await read()).originals, {
      first: [1],
      second: [2],
    });
    await expectLater(
      update((journal) => journal.retainOriginal(first, [3])),
      throwsStateError,
    );
    expect((await read()).originals[first], [1]);
  });

  test('reopens both device journals in a retained generation with their pending originals', () async {
    await update((journal) => journal.retainOriginal(first, [1]));
    final other = SyncIdentityV2(
      listId: identity.listId,
      deviceId: 'aritz',
      syncId: 'AQEBAQEBAQEBAQEBAQEBAQ',
    );
    await GenerationDirectory(
      active: other.syncId,
      entries: {
        identity.syncId: (listId: identity.listId, legacy: true),
        other.syncId: (listId: other.listId, legacy: false),
      },
    ).save(secrets);
    await reopen().saveSyncV2(other);
    expect(
      (await reopen().readSurpriseMigrationJournal(other)).originals,
      isEmpty,
    );
    await expectLater(read(), throwsA(isA<FamilyStoreException>()));
    final pinned = reopen(
      GenerationSecretStore(secrets, syncId: identity.syncId),
    );
    expect(
      (await pinned.readSurpriseMigrationJournal(identity)).originals[first],
      [1],
    );
    final differentDevice = SyncIdentityV2(
      listId: identity.listId,
      deviceId: 'nora',
      syncId: identity.syncId,
    );
    await pinned.saveSyncV2(differentDevice);
    expect(
      (await pinned.readSurpriseMigrationJournal(differentDevice)).originals,
      isEmpty,
    );
    await pinned.updateSurpriseMigrationJournal(
      differentDevice,
      (journal) => journal.retainOriginal(second, [2]),
    );
    await pinned.saveSyncV2(identity);
    final reopened = reopen(
      GenerationSecretStore(secrets, syncId: identity.syncId),
    );
    expect((await reopened.readSurpriseMigrationJournal(identity)).originals, {
      first: [1],
    });
    await reopened.saveSyncV2(differentDevice);
    expect(
      (await pinned.readSurpriseMigrationJournal(differentDevice)).originals,
      {
        second: [2],
      },
    );
  });

  test(
    'only the owner can adopt a journal from the old shared filename',
    () async {
      await update((journal) => journal.retainOriginal(first, [1]));
      const shared = 'family.surpriseMigration';
      final oldOwnerFile = (await files.listNames()).singleWhere(
        (name) => name.startsWith('$shared.'),
      );
      await files.writeAtomic(shared, (await files.read(oldOwnerFile))!);
      await files.delete(oldOwnerFile);

      final nora = SyncIdentityV2(
        listId: identity.listId,
        deviceId: 'nora',
        syncId: identity.syncId,
      );
      await reopen().saveSyncV2(nora);
      await reopen().updateSurpriseMigrationJournal(
        nora,
        (journal) => journal.retainOriginal(second, [2]),
      );
      expect(await files.read(shared), isNotNull);

      await reopen().saveSyncV2(identity);
      expect((await read()).originals, {
        first: [1],
      });
      await update((journal) => journal.retainOriginal(second, [3]));
      expect(await files.read(shared), isNull);
      expect((await read()).originals, {
        first: [1],
        second: [3],
      });
    },
  );
}
