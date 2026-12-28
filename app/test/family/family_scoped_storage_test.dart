import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/data/family_scoped_storage.dart';
import 'package:regalos/features/family/data/generation_storage.dart';
import 'package:regalos/features/family/data/generation_store.dart';
import 'package:regalos/features/family/data/recovery_store.dart';
import 'package:regalos/features/family/data/renewal_journal_store.dart';
import 'package:regalos/features/family/data/storage.dart';

import '../helpers/memory_stores.dart';

const _a = 'AAAAAAAAAAAAAAAAAAAAAA';
const _b = 'BBBBBBBBBBBBBBBBBBBBBQ';
const _sid = 'CCCCCCCCCCCCCCCCCCCCCA';
const _stage = 'DDDDDDDDDDDDDDDDDDDDDQ';
const _unknown = 'EEEEEEEEEEEEEEEEEEEEEA';
const _person = 'family.scope.aritz';
const _document = 'family.doc';

Uint8List _bytes(String s) => Uint8List.fromList(utf8.encode(s));

class _UnreadableKeyStore extends MemorySecretStore {
  bool fail = false;

  @override
  Future<String?> read(String key) async {
    if (fail && key.endsWith(recoveryJournalKey)) {
      throw StateError('key temporarily unavailable');
    }
    return super.read(key);
  }
}

void main() {
  test(
    'two roots with the same generation, person and gift stay independent',
    () async {
      final secrets = MemorySecretStore();
      final files = MemoryFileStore();
      final a = FamilyScopedSecretStore(secrets, _a);
      final b = FamilyScopedSecretStore(secrets, _b);
      final aFiles = FamilyScopedFileStore(files, _a);
      final bFiles = FamilyScopedFileStore(files, _b);
      const directory = 'generation.$_sid.';
      FamilyStore createStore(
        FamilyScopedSecretStore root,
        FamilyScopedFileStore disk,
      ) => FamilyStore(
        secrets: root,
        files: disk,
        deviceKeys: DeviceKeysStore(root),
      );
      final aFamily = createStore(a, aFiles);
      final bFamily = createStore(b, bFiles);
      const identity = FamilyIdentity(
        listId: 'list',
        node: 'phone',
        deviceName: 'Aritz',
      );
      for (final (root, disk, family, value) in [
        (a, aFiles, aFamily, 'Nora'),
        (b, bFiles, bFamily, 'Leo'),
      ]) {
        final hlc = HlcClock(node: identity.node);
        final doc = FamilyDoc.empty(identity.listId)
            .set(hlc, 'recipients', 'aritz', {'name': 'Aritz'})
            .set(hlc, 'gifts', 'gift-1', {
              'title': value,
              'recipientId': 'aritz',
            });
        await GenerationDirectory(
          active: _sid,
          entries: const {_sid: (listId: 'list', legacy: false)},
        ).save(root);
        await family.saveFamily(
          StoredFamily(
            identity: identity,
            key: FamilyKey(List.filled(32, value.codeUnitAt(0))),
            doc: doc,
          ),
        );
        await disk.writeAtomic('$directory$_person', _bytes(value));
      }
      final protectedSecrets = Map.of(secrets.values)
        ..removeWhere((k, _) => !k.startsWith('families.$_b.'));
      final protectedFiles = Map.of(files.files)
        ..removeWhere((k, _) => !k.startsWith('families.$_b.'));
      final revision = await bFiles.readRevision(
        '$directory$_document',
        headerLength: 32,
      );
      expect(
        await aFiles.readRevision('$directory$_document', headerLength: 32),
        isNot(revision),
      );
      expect((await aFamily.load())!.doc.canonicalJson(), contains('Nora'));
      expect((await bFamily.load())!.doc.canonicalJson(), contains('Leo'));
      expect(await a.read('${directory}family.key'), isNotNull);
      expect(
        await aFiles.listNames(),
        unorderedEquals(['$directory$_person', '$directory$_document']),
      );
      expect(await a.listKeys(), contains(generationDirectoryKey));
      await aFamily.saveDoc(FamilyDoc.empty(identity.listId));
      for (final name in await aFiles.listNames()) {
        await aFiles.delete(name);
      }
      for (final key in await a.listKeys()) {
        await a.delete(key);
      }
      expect(await aFiles.listNames(), isEmpty);
      expect(await a.listKeys(), isEmpty);
      expect(secrets.values, protectedSecrets);
      expect(files.files, protectedFiles);
      expect(
        await bFiles.readRevision('$directory$_document', headerLength: 32),
        revision,
      );
      expect(a, isNot(isA<ErasableSecretStore>()));
    },
  );

  test('roots reject malformed and foreign names before accessing physical storage', () async {
    final secrets = MemorySecretStore();
    final files = MemoryFileStore();
    final a = FamilyScopedSecretStore(secrets, _a);
    final aFiles = FamilyScopedFileStore(files, _a);
    await secrets.write('families.$_b.family.key', 'protected');
    await files.writeAtomic('families.$_b.family.doc', _bytes('protected'));
    await secrets.write('families.${_a}X.family.key', 'foreign prefix');
    expect(await a.listKeys(), isEmpty);
    expect(await aFiles.listNames(), isEmpty);
    expect(
      () => FamilyScopedSecretStore(secrets, '../$_a'),
      throwsFormatException,
    );
    for (final name in [
      '',
      '../family.doc',
      r'generation\family.doc',
      'family..doc',
      'family.doc.',
      'C:family.doc',
      'family.doc\n',
      'families.$_b.family.doc',
    ]) {
      await expectLater(a.read(name), throwsFormatException);
      await expectLater(a.write(name, 'invalid'), throwsFormatException);
      await expectLater(a.delete(name), throwsFormatException);
      await expectLater(aFiles.read(name), throwsFormatException);
      await expectLater(
        aFiles.writeAtomic(name, _bytes('invalid')),
        throwsFormatException,
      );
      await expectLater(aFiles.delete(name), throwsFormatException);
      expect(
        () => aFiles.readRevision(name, headerLength: 1),
        throwsFormatException,
      );
    }
    expect(await secrets.read('families.$_b.family.key'), 'protected');
    expect(await files.read('families.$_b.family.doc'), _bytes('protected'));
  });

  test(
    'legacy handles admit only known names and accredited namespaces',
    () async {
      final secrets = MemorySecretStore();
      final files = MemoryFileStore();
      final legacy = LegacyFamilyStorage(secrets, files);
      await secrets.write(legacyFamilyNamespaceKey, _sid);
      await secrets.write('generation.$_sid.family.key', 'legacy');
      await secrets.write('generation.$_unknown.family.key', 'uncertain');
      await secrets.write('lock.pin', 'installation');
      await secrets.write('family.index.shadowKey', 'index');
      await files.writeAtomic('generation.$_sid.family.doc', _bytes('legacy'));
      expect(
        await legacy.secrets.listKeys(),
        unorderedEquals([
          legacyFamilyNamespaceKey,
          'generation.$_sid.family.key',
        ]),
      );
      expect(await legacy.files.listNames(), ['generation.$_sid.family.doc']);
      expect(
        await legacy.secrets.read('generation.$_sid.family.key'),
        'legacy',
      );
      for (final key in [
        'generation.$_unknown.family.key',
        'families.$_a.family.key',
        'lock.pin',
        'family.index.shadowKey',
        'family.unknown',
      ]) {
        await expectLater(legacy.secrets.delete(key), throwsFormatException);
      }
      for (final name in [
        'generation.$_unknown.family.doc',
        'install.started',
        'family.confirmedErase',
        'family.index.shadow',
        'review.json',
      ]) {
        await expectLater(
          legacy.files.writeAtomic(name, _bytes('invalid')),
          throwsFormatException,
        );
      }
      expect(legacy.secrets, isNot(isA<ErasableSecretStore>()));
    },
  );

  test(
    'generation queues share their root and run independently across families',
    () async {
      final secrets = MemorySecretStore();
      final root = FamilyScopedSecretStore(secrets, _a);
      final other = FamilyScopedSecretStore(secrets, _b);
      final a = GenerationStorageQueue.on(
        GenerationSecretStore(root),
        'journal',
      );
      final b = GenerationStorageQueue.on(other, 'journal');
      expect(GenerationStorageQueue.on(root, 'journal'), same(a));
      final release = Completer<void>();
      final hold = a.run(() => release.future);
      var followed = false;
      final following = a.run(() async {
        followed = true;
      });
      await b.run(() async {});
      expect(followed, isFalse);
      release.complete();
      await Future.wait([hold, following]);
      expect(followed, isTrue);
    },
  );

  test(
    'recovery read errors preserve the journal, key and restoring marker',
    () async {
      final secrets = _UnreadableKeyStore();
      final files = MemoryFileStore();
      final a = FamilyScopedSecretStore(secrets, _a);
      final aFiles = FamilyScopedFileStore(files, _a);
      final b = FamilyScopedSecretStore(secrets, _b);
      final bFiles = FamilyScopedFileStore(files, _b);
      final restore = RecoveryStore(secrets: a, files: aFiles);
      final other = RecoveryStore(secrets: b, files: bFiles);
      expect(
        () => RecoveryStore(secrets: GenerationSecretStore(a), files: aFiles),
        throwsArgumentError,
      );
      expect(
        () => RenewalJournalStore(
          secrets: a,
          files: GenerationFileStore.active(aFiles, a),
        ),
        throwsArgumentError,
      );
      await restore.saveRestore(
        RecoveryJournal(
          operationId: _sid,
          phase: RecoveryPhase.claimPrepared,
          data: {},
        ),
      );
      expect(await other.readRestore(), isNull);
      final keychain = Map.of(secrets.values);
      final journal = Uint8List.fromList(
        (await aFiles.read(recoveryJournalFile))!,
      );
      secrets.fail = true;
      await expectLater(restore.readRestore(), throwsStateError);
      expect(secrets.values, keychain);
      expect(await aFiles.read(recoveryJournalFile), journal);
      expect(await a.read('family.recoveryRestoring'), 'true');
      secrets.fail = false;
      expect((await restore.readRestore())?.operationId, _sid);
    },
  );

  test('pruning expires owned staging at 30 days and preserves uncertain and foreign files', () async {
    final secrets = MemorySecretStore();
    final files = MemoryFileStore();
    final legacy = LegacyFamilyStorage(secrets, files);
    final generations = GenerationStore(
      secrets: legacy.secrets,
      files: legacy.files,
    );
    final other = FamilyScopedFileStore(files, _b);
    final now = DateTime.utc(2026, 12, 1);
    final age = _bytes('${now.millisecondsSinceEpoch}');
    await withClock(Clock.fixed(now), () async {
      await generations.recoveryStaging(_stage).family.touchRecoveryWorkspace();
    });
    await secrets.write(legacyFamilyNamespaceKey, _sid);
    await GenerationDirectory(
      active: _a,
      entries: const {
        _a: (listId: 'current', legacy: true),
        _b: (listId: 'retained', legacy: false),
      },
      recoveryRetained: const {_b},
    ).save(legacy.secrets);
    // Nothing is swept without knowing which family is installed.
    await secrets.write('family.identity', '{"listId":"current"}');
    await files.writeAtomic('family.doc', _bytes('current'));
    await files.writeAtomic('generation.$_b.$recoveryWorkspaceAgeFile', age);
    await files.writeAtomic('generation.$_b.family.doc', _bytes('retained'));
    await files.writeAtomic('generation.$_sid.$recoveryWorkspaceAgeFile', age);
    await files.writeAtomic('generation.$_sid.family.doc', _bytes('installed'));
    await files.writeAtomic(
      'generation.$_unknown.family.doc',
      _bytes('uncertain'),
    );
    await other.writeAtomic(
      'generation.$_stage.$recoveryWorkspaceAgeFile',
      age,
    );
    await other.writeAtomic('generation.$_stage.family.doc', _bytes('foreign'));
    const stale = 'generation.$_stage.$recoveryWorkspaceAgeFile';
    await withClock(
      Clock.fixed(now.add(const Duration(days: 29))),
      () => generations.pruneRecoveryWorkspaces(null),
    );
    expect(await files.read(stale), age);
    await withClock(
      Clock.fixed(now.add(const Duration(days: 30))),
      () => generations.pruneRecoveryWorkspaces(null),
    );
    expect(await files.read(stale), isNull);
    expect(await files.read('generation.$_b.family.doc'), _bytes('retained'));
    expect(
      await files.read('generation.$_sid.family.doc'),
      _bytes('installed'),
    );
    expect(
      await files.read('generation.$_unknown.family.doc'),
      _bytes('uncertain'),
    );
    expect(
      await other.read('generation.$_stage.family.doc'),
      _bytes('foreign'),
    );
  });
}
