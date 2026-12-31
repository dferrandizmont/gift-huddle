import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/fresh_install.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/pairing_v2.dart' show SyncIdentityV2;
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/data/family_index.dart';
import 'package:regalos/features/family/data/family_index_migration.dart';
import 'package:regalos/features/family/data/family_manifest.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/data/generation_storage.dart';
import 'package:regalos/features/family/data/gift_delete_store.dart';
import 'package:regalos/features/family/data/recovery_store.dart';
import 'package:regalos/features/family/data/renewal_journal_store.dart';
import 'package:regalos/features/family/data/storage_providers.dart';
import 'package:regalos/features/settings/application/erase_all.dart';
import 'package:regalos/features/settings/application/installation_erase.dart';
import 'package:regalos/features/sync/application/app_sync_v2_local.dart'
    show v2FamilyLockProvider;

import '../helpers/inherited_phone.dart';
import '../helpers/memory_stores.dart';
import '../helpers/pump_app.dart' show mockPrefs;

class _NoNetwork extends HttpOverrides {
  var requests = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    requests++;
    throw StateError('unexpected network request');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final layout in [
    InheritedLayout.root,
    InheritedLayout.namespace,
    InheritedLayout.managedGeneration,
  ]) {
    for (final v1016 in [false, true]) {
      test(
        'storage providers open ${layout.name} from 1.0.${v1016 ? 16 : 15} byte for byte',
        () async {
          final fixture = await inheritedPhone(layout, v1016: v1016);
          final before = fixture.snapshot();
          final phone = FakePhone(
            secrets: fixture.secrets,
            files: fixture.files,
          );
          addTearDown(phone.dispose);
          final root = phone.container.read(familyRootSecretStoreProvider);
          final store = phone.container.read(familyStoreProvider);
          expect((await store.load())?.doc.listId, kInheritedList);
          expect(
            phone.container.read(activeGenerationSecretsProvider).root,
            same(root),
          );
          expect(fixture.snapshot(), before);
        },
      );
    }
  }

  for (final v1016 in [false, true]) {
    for (final layout in InheritedLayout.values) {
      test('release ${v1016 ? "1.0.16" : "1.0.15"} / ${layout.name}', () async {
        final phone = await inheritedPhone(layout, v1016: v1016);
        final before = phone.snapshot();
        final writes = <String>[];
        phone.files.fault = (operation, name) {
          if (operation == 'before') writes.add(name);
        };
        final network = _NoNetwork();
        await HttpOverrides.runWithHttpOverrides(phone.migrate, network);
        expect(network.requests, 0);
        expect(writes, [
          familyManifestFile,
          familyIndexFile,
          familyIndexActiveFile,
        ]);
        expect(phone.snapshot(legacyOnly: true), before);
        final id = await phone.localId();
        phone.files.fault = null;
        final index = await phone.open(familyIndexFile, familyIndexKey);
        final entry = (index['entries'] as List).single as Map;
        expect(index['selected'], id);
        expect(entry['localFamilyId'], id);
        expect(entry['root'], '');
        expect(entry['listId'], kInheritedList);
        expect(entry['identity'], containsPair('node', kInheritedNode));
        expect(
          phone.secrets.values[familyManifestKey],
          isNot(phone.secrets.values[familyIndexKey]),
        );
        expect((await phone.store.load())!.identity.listId, kInheritedList);
        await phone.migrate();
        expect(await phone.localId(), id);
        expect(phone.snapshot(legacyOnly: true), before);
      });
    }
  }

  test('empty phone and a legacy empty list without a document', () async {
    final empty = InheritedPhone();
    empty.files.files[kInstallMarkerFileName] = Uint8List(0);
    final before = empty.snapshot();
    await empty.migrate();
    expect(empty.snapshot(), before);

    final list = await inheritedPhone(InheritedLayout.root, document: false);
    await list.migrate();
    expect(await list.localId(), hasLength(22));
    final managed = await inheritedPhone(
      InheritedLayout.managedRoot,
      document: false,
    );
    await managed.migrate();
    managed.expectNoIndex();
  });

  test('publishes after a gift deletion has been flushed', () async {
    final phone = InheritedPhone();
    phone.files.files[kInstallMarkerFileName] = Uint8List(0);
    final app = FakePhone(
      secrets: phone.secrets,
      files: phone.files,
      prefs: await mockPrefs(),
    );
    addTearDown(app.dispose);
    final family = app.container.read(familyControllerProvider.notifier);
    await family.createFamily(deviceName: 'Leo');
    await family.upsertRecipient(
      const Recipient(
        id: 'aritz',
        name: 'Aritz',
        colorIndex: 0,
        archived: false,
      ),
    );
    await family.upsertGift(
      const Gift(
        id: 'gift',
        recipientId: 'aritz',
        title: 'Puzzle',
        status: GiftStatus.idea,
        rawStatus: 'idea',
        surprise: false,
        year: 2026,
      ),
    );
    expect(await family.deleteGiftWithUndo('gift'), isTrue);
    await family.flushPendingDeletes();
    final identity = (await phone.store.load())!.identity;
    expect(
      await GiftDeleteStore(phone.secrets, phone.files).read(identity),
      isEmpty,
    );
    expect(phone.files.files.keys, contains(startsWith('family.giftDeletes.')));

    final before = phone.snapshot();
    await phone.migrate();
    expect(await phone.localId(), hasLength(22));
    expect(phone.snapshot(legacyOnly: true), before);
  });

  test('publishes with an installed surprise migration journal', () async {
    final phone = await inheritedPhone(InheritedLayout.managedRoot);
    final store = phone.store;
    final identity = (await store.readSyncV2())!;
    await store.updateSurpriseMigrationJournal(
      identity,
      (journal) => journal.markFullInstalled(),
    );
    expect(
      phone.files.files.keys,
      contains(startsWith('family.surpriseMigration.')),
    );

    final before = phone.snapshot();
    await phone.migrate();
    expect(await phone.localId(), hasLength(22));
    expect(phone.snapshot(legacyOnly: true), before);
  });

  for (final damage in [
    'directory',
    'namespace',
    'document',
    'wrong list',
    'secret read',
    'secret listing',
    'file listing',
    'document read',
    'manifest read',
  ]) {
    test('defers with $damage and leaves every existing byte intact', () async {
      final phone = await inheritedPhone(
        InheritedLayout.root,
        documentList: damage == 'wrong list' ? 'another-list' : kInheritedList,
      );
      switch (damage) {
        case 'directory':
          phone.secrets.values[generationDirectoryKey] = 'damaged';
        case 'namespace':
          phone.secrets.values[legacyFamilyNamespaceKey] = 'damaged';
        case 'document':
          phone.files.files['family.doc']![17] ^= 0x80;
        case 'secret read':
        case 'secret listing':
          phone.secrets.fault = (operation, _) {
            if (operation == (damage == 'secret read' ? 'read' : 'list')) {
              throw StateError('inaccessible');
            }
          };
        case 'file listing':
        case 'document read':
        case 'manifest read':
          phone.files.fault = (operation, name) {
            if (operation == 'list' && damage == 'file listing' ||
                operation == 'read' &&
                    damage == 'document read' &&
                    name == 'family.doc' ||
                operation == 'read' &&
                    damage == 'manifest read' &&
                    name == familyManifestFile) {
              throw StateError('inaccessible');
            }
          };
      }
      final before = phone.snapshot();
      await phone.migrate();
      expect(phone.snapshot(), before);
    });
  }

  for (final marker in [
    confirmedEraseFile,
    'family.protection',
    'family.selfPersonChange',
    'family.pendingV2',
    'family.recoveryRestoring',
    renewalJournalFile,
    'generation.$kWorkspaceId.family.doc',
  ]) {
    test('pending or unverified $marker is left untouched', () async {
      final phone = await inheritedPhone(InheritedLayout.root);
      if ([
        'family.selfPersonChange',
        'family.pendingV2',
        'family.recoveryRestoring',
      ].contains(marker)) {
        phone.secrets.values[marker] = 'true';
      } else {
        phone.files.files[marker] = Uint8List(0);
      }
      final before = phone.snapshot();
      expect(await phone.publish(), switch (marker) {
        renewalJournalFile => FamilyIndexPublication.damaged,
        'generation.$kWorkspaceId.family.doc' =>
          FamilyIndexPublication.otherData,
        _ => FamilyIndexPublication.operation,
      });
      expect(phone.snapshot(), before);
    });
  }

  // They can last for ever, and none of them changes which family this is.
  test('what is pending about the copies outside does not leave the phone '
      'without index', () async {
    final phone = await inheritedPhone(InheritedLayout.managedGeneration);
    const prefix = 'generation.$kInheritedSync.';
    for (final name in [
      'pairingPendingGuest',
      'pendingInviteAcknowledgement',
      'recoveryPersonInvalidation',
      'recoveryActivation',
      'recoveryRemovalPending',
      'recoverySetup',
      'retainedPending',
      'transferred',
    ]) {
      phone.secrets.values['${prefix}family.$name'] = 'true';
    }
    phone.files.files.addAll({
      // Nobody can open it, and its repair waits for the user.
      recoveryJournalFile: Uint8List(9),
      for (final name in [
        confirmedEraseFile,
        renewalJournalFile,
        recoveryJournalFile,
        '${prefix}family.doc',
      ])
        '$name.tmp': Uint8List(3),
      // The workspace of a restore that somebody gave up.
      'generation.$kArchiveId.$recoveryWorkspaceAgeFile': Uint8List.fromList(
        utf8.encode('1'),
      ),
      'generation.$kArchiveId.family.doc': Uint8List(3),
    });
    final before = phone.snapshot(legacyOnly: true);
    expect(await phone.publish(), FamilyIndexPublication.published);
    expect(phone.snapshot(legacyOnly: true), before);
    expect((await phone.readIndex()).entries.single.listId, kInheritedList);
  });

  test('a selector that does not answer publishes nothing', () async {
    for (final (layout, selector) in [
      (InheritedLayout.managedGeneration, generationDirectoryKey),
      (InheritedLayout.namespace, legacyFamilyNamespaceKey),
    ]) {
      final phone = await inheritedPhone(layout);
      // The family that the installed one replaced, that would take its place.
      final old = await inheritedPhone(
        InheritedLayout.root,
        listId: 'replaced-list',
      );
      for (final e in old.secrets.values.entries) {
        phone.secrets.values.putIfAbsent(e.key, () => e.value);
      }
      phone.files.files['family.doc'] = old.files.files['family.doc']!;
      phone.secrets.silent.add(selector);
      final before = phone.snapshot();
      expect(await phone.publish(), isNot(FamilyIndexPublication.published));
      expect(phone.snapshot(), before);
    }
  });

  test('new roots without index: neither can one start, nor is the inherited '
      'one published alone', () async {
    final phone = await inheritedPhone(InheritedLayout.root);
    await expectLater(
      phone.index.beginChange('families.$kArchiveId.'),
      throwsStateError,
    );
    await phone.index.beginChange(inheritedFamilyRoot);
    phone.expectNoIndex();
    for (final name in ['file', 'secret']) {
      if (name == 'file') {
        phone.files.files['families.$kArchiveId.family.doc'] = Uint8List(4);
      } else {
        phone.files.files.remove('families.$kArchiveId.family.doc');
        phone.secrets.values['families.$kArchiveId.family.key'] = 'key';
      }
      final before = phone.snapshot();
      expect(await phone.publish(), FamilyIndexPublication.otherData);
      expect(phone.snapshot(), before);
    }
    // With an index that already tells the others, it goes on as always.
    phone.secrets.values.remove('families.$kArchiveId.family.key');
    expect(await phone.publish(), FamilyIndexPublication.published);
    await phone.index.beginChange('families.$kArchiveId.');
    expect((await phone.index.operations()).changes, {'families.$kArchiveId.'});
  });

  test('authenticated renewal is deferred until archived', () async {
    final phone = await inheritedPhone(InheritedLayout.managedGeneration);
    final store = RenewalJournalStore(
      secrets: phone.secrets,
      files: phone.files,
    );
    final pending = RenewalJournal(
      operationId: kWorkspaceId,
      sourceSyncId: kInheritedSync,
      destinationSyncId: kArchiveId,
      phase: 'prepared',
      revision: 0,
    );
    await store.save(pending);
    final before = phone.snapshot();
    await phone.migrate();
    expect(phone.snapshot(), before);
    await store.archive(kWorkspaceId);
    final archived = phone.snapshot();
    await phone.migrate();
    expect(await phone.localId(), hasLength(22));
    expect(phone.snapshot(legacyOnly: true), archived);
  });

  test('pending authenticated restore and completed restore', () async {
    final phone = await inheritedPhone(InheritedLayout.restored, v1016: true);
    final store = RecoveryStore(secrets: phone.secrets, files: phone.files);
    final pending = RecoveryJournal(
      operationId: kWorkspaceId,
      phase: RecoveryPhase.claimPrepared,
      data: {},
    );
    await store.saveRestore(pending);
    final before = phone.snapshot();
    await phone.migrate();
    expect(phone.snapshot(), before);
    await store.completeRestore(pending, kInheritedSync, {});
    final completed = phone.snapshot();
    await phone.migrate();
    expect(await phone.localId(), hasLength(22));
    expect(phone.snapshot(legacyOnly: true), completed);
  });

  for (final target in [
    familyManifestKey,
    familyManifestFile,
    familyIndexKey,
    familyIndexFile,
    familyIndexActiveFile,
  ]) {
    for (final cut in ['before', 'after']) {
      test('cut $cut writing $target and retry twice', () async {
        final phone = await inheritedPhone(InheritedLayout.namespace);
        final legacy = phone.snapshot();
        void powerLoss(String operation, String name) {
          if (operation == cut && name == target) throw StateError('cut');
        }

        phone.files.fault = powerLoss;
        phone.secrets.fault = powerLoss;
        await phone.migrate();
        if (!phone.files.files.containsKey(familyManifestFile)) {
          expect(phone.files.files, isNot(contains(familyIndexFile)));
        }
        final id = phone.files.files.containsKey(familyManifestFile)
            ? await phone.localId()
            : null;
        expect(phone.snapshot(legacyOnly: true), legacy);
        phone.files.fault = null;
        phone.secrets.fault = null;
        await phone.migrate();
        final afterRetry = await phone.localId();
        expect(afterRetry, id ?? hasLength(22));
        await phone.migrate();
        expect(await phone.localId(), afterRetry);
        expect(phone.snapshot(legacyOnly: true), legacy);
      });
    }
  }

  test('a lost or damaged index is only replaced by its repair', () async {
    for (final loss in ['index', 'damaged index', 'key', 'damaged key']) {
      final phone = await inheritedPhone(InheritedLayout.root);
      expect(await phone.migrate(), isTrue);
      final id = await phone.localId();
      final manifest = Uint8List.fromList(
        phone.files.files[familyManifestFile]!,
      );
      switch (loss) {
        case 'index':
          phone.files.files.remove(familyIndexFile);
        case 'damaged index':
          phone.files.files[familyIndexFile]![17] ^= 0x80;
        case 'key':
          phone.secrets.values.remove(familyIndexKey);
        case 'damaged key':
          phone.secrets.values[familyIndexKey] = 'damaged';
      }
      expect(await phone.index.read(), isA<FamilyIndexUnreadable>());
      final before = phone.snapshot();
      expect(await phone.migrate(), isFalse, reason: loss);
      expect(phone.snapshot(), before);

      final legacy = phone.snapshot(legacyOnly: true);
      await phone.rebuild();
      expect(await phone.migrate(), isTrue, reason: loss);
      expect((await phone.readIndex()).selected, id);
      expect(phone.files.files[familyManifestFile], manifest);
      expect(phone.files.files, isNot(contains(familyOperationsFile)));
      expect(phone.snapshot(legacyOnly: true), legacy);
    }
  });

  test('a damaged or lost manifest keeps the id of the index', () async {
    for (final loss in ['damaged', 'file', 'key', 'both']) {
      final phone = await inheritedPhone(InheritedLayout.root);
      await phone.migrate();
      final id = await phone.localId();
      if (loss == 'damaged') {
        phone.files.files[familyManifestFile]![17] ^= 0x80;
      }
      if (loss == 'file' || loss == 'both') {
        phone.files.files.remove(familyManifestFile);
      }
      if (loss == 'key' || loss == 'both') {
        phone.secrets.values.remove(familyManifestKey);
      }
      final legacy = phone.snapshot(legacyOnly: true);
      expect(await phone.migrate(), isTrue);
      expect(await phone.localId(), id, reason: loss);
      expect(phone.snapshot(legacyOnly: true), legacy);
    }
  });

  test('what phase A left is removed with the first publication', () async {
    final phone = await inheritedPhone(InheritedLayout.managedRoot);
    final manifest = FamilyManifest(kInheritedList);
    await (await FamilyMetadataCipher.prepare(
      phone.secrets,
      familyManifestFile,
      familyManifestKey,
      allowMissingKey: true,
    )).write(phone.secrets, phone.files, manifest.toJson());
    phone.files.files[familyShadowIndexFile] = Uint8List(9);
    phone.secrets.values[familyShadowIndexKey] = 'shadow';
    final legacy = phone.snapshot(legacyOnly: true);
    expect(await phone.index.read(), isA<FamilyIndexAbsent>());
    expect(await phone.migrate(), isTrue);
    expect((await phone.readIndex()).selected, manifest.localFamilyId);
    expect(phone.files.files, isNot(contains(familyShadowIndexFile)));
    expect(phone.secrets.values, isNot(contains(familyShadowIndexKey)));
    expect(phone.snapshot(legacyOnly: true), legacy);
  });

  test(
    'recreates orphaned metadata after erase and create on 1.0.15',
    () async {
      final phone = await inheritedPhone(InheritedLayout.root);
      await phone.migrate();
      final oldId = await phone.localId();

      // The old release erased known family files and wiped the whole keychain.
      phone.files.files.remove('family.doc');
      phone.secrets.values.clear();
      final replacement = await inheritedPhone(
        InheritedLayout.root,
        listId: kArchiveId,
      );
      phone.files.files.addAll(replacement.files.files);
      phone.secrets.values.addAll(replacement.secrets.values);
      final legacy = phone.snapshot(legacyOnly: true);
      final orphaned = phone.snapshot();

      // That erase is unknown to the index: only the repair replaces it.
      expect(await phone.migrate(), isFalse);
      expect(phone.snapshot(), orphaned);
      await phone.rebuild();
      expect(phone.snapshot(legacyOnly: true), legacy);
      final noted = phone.snapshot();

      for (final (step, key) in [
        ('list', ''),
        ('read', familyManifestKey),
        ('read', familyOperationsKey),
      ]) {
        phone.secrets.fault = (operation, name) {
          if (operation == step && name == key) {
            throw StateError('inaccessible');
          }
        };
        expect(await phone.migrate(), isFalse);
        expect(phone.snapshot(), noted);
      }
      phone.secrets.fault = null;
      await phone.migrate();

      final id = await phone.localId();
      expect(id, isNot(oldId));
      expect(
        (await phone.open(familyManifestFile, familyManifestKey))['listId'],
        kArchiveId,
      );
      expect(
        (await phone.open(familyIndexFile, familyIndexKey))['selected'],
        id,
      );
      expect(phone.snapshot(legacyOnly: true), legacy);
    },
  );

  test(
    'keeps an unchanged index and rewrites it when the generation changes',
    () async {
      final phone = await inheritedPhone(InheritedLayout.root);
      await phone.migrate();
      final before = phone.snapshot();
      final writes = <String>[];
      phone.files.fault = (operation, name) {
        if (operation == 'before') writes.add(name);
      };
      await phone.migrate();
      expect(writes, isEmpty);
      expect(phone.snapshot(), before);

      phone.secrets.values['family.syncV2'] = jsonEncode(
        SyncIdentityV2(
          listId: kInheritedList,
          deviceId: kInheritedNode,
          syncId: kInheritedSync,
        ).toJson(),
      );
      await phone.migrate();
      expect(writes, [familyIndexFile]);
      final index = await phone.open(familyIndexFile, familyIndexKey);
      final entry = (index['entries'] as List).single as Map;
      expect(entry['identity'], containsPair('syncId', kInheritedSync));
    },
  );

  test(
    'hung key inventory times out without blocking erase or family queues',
    () async {
      final phone = await inheritedPhone(InheritedLayout.root);
      final app = FakePhone(
        secrets: phone.secrets,
        files: phone.files,
        prefs: await mockPrefs(),
        extraOverrides: [v2FamilyLockProvider.overrideWithValue(phone.lock)],
      );
      addTearDown(app.dispose);
      await app.container.read(familyControllerProvider.future);
      final started = Completer<void>();
      final inventory = Completer<List<String>>();
      phone.secrets.enumerate = () {
        // Stall the response of the publication. Later inventory requests can
        // still read the fake backend, including post-wipe verification.
        if (started.isCompleted) {
          return Future.value(phone.secrets.values.keys.toList());
        }
        started.complete();
        return inventory.future;
      };
      final root = app.container.read(familyRootSecretStoreProvider);
      var finished = false;
      final migration = phone
          .migrate(familyRoot: root)
          .then((_) => finished = true);
      await started.future;
      for (final queue in [
        generationDirectoryQueueName,
        familyListQueueName,
        'family.doc',
      ]) {
        await GenerationStorageQueue.on(root, queue).run(() async {});
      }
      await app.container.read(eraseAllProvider).eraseLocal();
      expect(finished, isFalse);
      expect(await phone.store.load(), isNull);
      expect(app.secureWipes, 1);
      await migration;
      inventory.complete([]);
      await Future<void>.delayed(Duration.zero);
      phone.expectNoIndex();
    },
  );

  test('revalidates transition markers after the key inventory', () async {
    final phone = await inheritedPhone(InheritedLayout.root);
    phone.secrets.enumerate = () async {
      final keys = phone.secrets.values.keys.toList();
      await phone.secrets.write('family.pendingV2', 'true');
      return keys;
    };
    await phone.migrate();
    phone.expectNoIndex();
  });

  test(
    'family replaced while the snapshot is waiting and after publication',
    () async {
      final phone = await inheritedPhone(InheritedLayout.root);
      final replacement = StoredFamily(
        identity: const FamilyIdentity(
          listId: 'replacement',
          node: kInheritedNode,
          deviceName: 'Leo',
        ),
        key: FamilyKey.fromBase64Url(encodeBase64Url(List.filled(32, 3))),
        doc: FamilyDoc.empty('replacement'),
      );
      phone.secrets.enumerate = () async {
        phone.secrets.enumerate = null;
        final keys = phone.secrets.values.keys.toList();
        await phone.store.saveFamily(replacement);
        return keys;
      };
      expect(await phone.migrate(), isFalse);
      phone.expectNoIndex();
      await phone.migrate();
      final id = await phone.localId();
      final joined = StoredFamily(
        identity: const FamilyIdentity(
          listId: 'joined',
          node: kInheritedNode,
          deviceName: 'Leo',
        ),
        key: replacement.key,
        doc: FamilyDoc.empty('joined'),
      );
      await phone.store.installLegacyFamily(joined);
      await phone.migrate();
      expect(await phone.localId(), isNot(id));
    },
  );

  test('resetLocalData leaves its change to the phone and a full erase '
      'removes everything', () async {
    for (final full in [false, true]) {
      final phone = await inheritedPhone(InheritedLayout.root);
      await phone.migrate();
      final app = FakePhone(
        secrets: phone.secrets,
        files: phone.files,
        prefs: await mockPrefs(),
      );
      addTearDown(app.dispose);
      await app.container.read(familyControllerProvider.future);
      if (full) {
        await app.container.read(eraseAllProvider).eraseLocal();
      } else {
        await app.container
            .read(familyControllerProvider.notifier)
            .resetLocalData();
      }
      if (full) {
        phone.expectNoIndex();
      } else {
        // Without a phone around it nobody updates the index.
        expect((await phone.readIndex()).entries, hasLength(1));
      }
      expect(phone.files.files.keys, contains(kInstallMarkerFileName));
      expect(await phone.store.load(), isNull);
    }
  });

  for (final inventory in [
    '{"v":2}',
    '{"v":1,"secrets":[],"files":["family.doc"]}',
  ]) {
    test(
      'resumes confirmed erasure, including the index ($inventory)',
      () async {
        final phone = await inheritedPhone(InheritedLayout.root);
        await phone.migrate();
        final installation = InstallationErase(
          secrets: phone.secrets,
          files: phone.files,
          wipeSecrets: phone.secrets.eraseAllSecrets,
          finishLocalReset: () async {},
        );
        phone.files.files[confirmedEraseFile] = Uint8List.fromList(
          utf8.encode(inventory),
        );
        phone.files.files['$familyManifestFile.tmp'] = Uint8List(3);
        phone.files.fault = (op, name) {
          if (op == 'delete' && name == familyManifestFile) {
            throw StateError('interrupted');
          }
        };
        await expectLater(
          installation.resume(),
          throwsA(isA<ConfirmedEraseIncomplete>()),
        );
        expect(phone.files.files, contains(confirmedEraseFile));
        final before = phone.snapshot();
        phone.files.fault = null;
        await phone.migrate();
        expect(phone.snapshot(), before);
        await installation.resume();
        phone.expectNoIndex();
        expect(
          phone.files.files.keys,
          unorderedEquals([kInstallMarkerFileName, 'review.json']),
        );
      },
    );
  }

  test(
    'iOS counts legacy files and standalone index files as install evidence',
    () async {
      final phone = await inheritedPhone(InheritedLayout.namespace);
      final noMarker = phone.files.files.remove(kInstallMarkerFileName);
      expect(noMarker, isNotNull);
      var wipes = 0;
      Future<InstallationRecognition> clean(InheritedPhone phone) async =>
          recognizeInstallation(
            prefs: await mockPrefs(),
            files: phone.files,
            wipeSecureStorage: () async {
              wipes++;
            },
            isIOS: true,
          );
      expect(await clean(phone), InstallationRecognition.existing);
      for (final name in familyIndexTraces) {
        final indexOnly = InheritedPhone();
        indexOnly.files.files[name] = Uint8List(0);
        expect(await clean(indexOnly), InstallationRecognition.existing);
        expect(indexOnly.files.files, contains(kInstallMarkerFileName));
      }
      expect(wipes, 0);
    },
  );
}
