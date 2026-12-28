// ADR 0012, phase C: removing one family of the phone. Every step is cut and
// repeated, and nothing that is not its own changes.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/phone_state.dart';
import 'package:regalos/core/prefs/family_preferences.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/data/family_index.dart';
import 'package:regalos/features/family/data/family_manifest.dart';
import 'package:regalos/features/family/data/family_removal.dart';
import 'package:regalos/features/family/data/family_store.dart'
    show FamilyStoreException;
import 'package:regalos/features/lock/application/lock_gate_state.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';

import '../helpers/inherited_phone.dart';
import '../helpers/phone_harness.dart';

const _own = 'EEEEEEEEEEEEEEEEEEEEEA';
const _neighbour = 'DDDDDDDDDDDDDDDDDDDDDA';

/// Names that are not of any family, or whose owner is not certain.
const _foreignSecrets = {'lock.config': 'pin', 'something.else': 'x'};
const _foreignFiles = [
  'review.json',
  'generation.$kArchiveId.family.doc',
  'family.unknown',
  'families.$_neighbour.unknown.name',
];

/// The way out of the family, as the test wants it.
class _Exit extends SyncController {
  _Exit(this.answer);

  final Future<FamilyRemoteExit> Function() answer;

  @override
  Future<FamilyRemoteExit> stopSyncing() => answer();

  @override
  Future<FamilyRemoteExit> stopSyncingForRemoval() => answer();
}

/// The server answered that this phone left.
FamilyRemoteExit _left(void Function() note) {
  note();
  return FamilyRemoteExit.confirmed;
}

/// A phone with the inherited family and another in its own root.
Future<InheritedPhone> _twoFamilies(InheritedLayout layout) async {
  final phone = await inheritedPhone(layout, v1016: true);
  expect(await phone.migrate(), isTrue);
  for (final (id, list) in [(_own, 'own-list'), (_neighbour, 'near-list')]) {
    final source = await inheritedPhone(InheritedLayout.root, listId: list);
    final root = 'families.$id.';
    for (final e in source.secrets.values.entries) {
      phone.secrets.values['$root${e.key}'] = e.value;
    }
    phone.files.files['${root}family.doc'] = source.files.files['family.doc']!;
    final scoped = phone.scoped(id);
    await (await FamilyMetadataCipher.prepare(
      scoped.secrets,
      familyManifestFile,
      familyManifestKey,
      allowMissingKey: true,
    )).write(
      scoped.secrets,
      scoped.files,
      FamilyManifest.of(localFamilyId: id, listId: list, alias: '').toJson(),
    );
  }
  phone.secrets.values.addAll(_foreignSecrets);
  for (final name in _foreignFiles) {
    phone.files.files[name] = Uint8List.fromList([7]);
  }
  phone.files.files['family.recoveryJournalKept.${'a' * 64}'] = Uint8List(3);
  phone.files.files['family.retained.${'b' * 64}.tmp'] = Uint8List(3);
  var index = await phone.readIndex();
  for (final (id, list) in [(_own, 'own-list'), (_neighbour, 'near-list')]) {
    index = index.put(
      FamilyIndexEntry(
        localFamilyId: id,
        root: 'families.$id.',
        listId: list,
        alias: '',
        node: kInheritedNode,
        syncId: null,
      ),
    );
  }
  await phone.index.publish(index);
  return phone;
}

Map<String, String> _bytes(InheritedPhone phone, bool Function(String) where) =>
    {
      for (final e in phone.secrets.values.entries)
        if (where(e.key)) 'secret ${e.key}': e.value,
      for (final e in phone.files.files.entries)
        if (where(e.key)) 'file ${e.key}': base64Encode(e.value),
    };

bool _isMetadata(String name) => const {
  familyIndexFile,
  familyIndexActiveFile,
  familyIndexKey,
  familyOperationsFile,
  familyOperationsKey,
}.contains(name);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  FamilyRemover remover(InheritedPhone phone, [List<String>? cleared]) =>
      FamilyRemover(
        secrets: phone.secrets,
        files: phone.files,
        index: phone.index,
        clearPreferences: (root) async => cleared?.add(root),
      );

  Future<FamilyIndexEntry> entryOf(InheritedPhone phone, String root) async =>
      (await phone.readIndex()).entryOf(root)!;

  /// What is left of [root], without what never was its own.
  Iterable<String> left(InheritedPhone phone, String root) => _bytes(
    phone,
    (name) => root == inheritedFamilyRoot
        ? !name.startsWith('families.') &&
              !_isMetadata(name) &&
              !_foreignSecrets.containsKey(name) &&
              !_foreignFiles.contains(name) &&
              name != 'install.started'
        : name.startsWith(root),
  ).keys;

  /// Everything else, byte for byte.
  Map<String, String> others(InheritedPhone phone, String root) => _bytes(
    phone,
    (name) =>
        !_isMetadata(name) &&
        (_foreignSecrets.containsKey(name) ||
            _foreignFiles.contains(name) ||
            name == 'install.started' ||
            (root == inheritedFamilyRoot
                ? name.startsWith('families.')
                : !name.startsWith(root))),
  );

  for (final layout in InheritedLayout.values) {
    for (final root in [inheritedFamilyRoot, 'families.$_own.']) {
      test('removes only its root: ${layout.name}, '
          '${root.isEmpty ? 'inherited' : 'own root'}', () async {
        final phone = await _twoFamilies(layout);
        final before = others(phone, root);
        final cleared = <String>[];
        final remove = remover(phone, cleared);
        await remove.leave(
          await entryOf(phone, root),
          exit: () async => FamilyRemoteExit.confirmed,
        );
        expect((await entryOf(phone, root)).state, FamilyEntryState.erasing);
        await remove.resume(await entryOf(phone, root));
        expect(left(phone, root), isEmpty);
        expect(others(phone, root), before);
        expect(cleared, [root]);
        final index = await phone.readIndex();
        expect(index.entryOf(root), isNull);
        expect(index.entries, hasLength(2));
        expect(index.selectedEntry, isNotNull);
        expect((await phone.index.operations()).isEmpty, isTrue);
      });
    }
  }

  for (final root in [inheritedFamilyRoot, 'families.$_own.']) {
    test('cuts every write and every delete '
        '(${root.isEmpty ? 'inherited' : 'own root'})', () async {
      const steps = {'before', 'after', 'delete', 'deleted'};
      final template = await _twoFamilies(InheritedLayout.restored);
      final saved = template.snapshot();
      final before = others(template, root);
      Future<InheritedPhone> copy() async => InheritedPhone()
        ..secrets.values.addAll(saved['secrets']! as Map<String, String>)
        ..files.files.addAll({
          for (final e in (saved['files']! as Map<String, Uint8List>).entries)
            e.key: Uint8List.fromList(e.value),
        });

      var total = 0;
      {
        final phone = await copy();
        void count(String operation, String _) {
          if (steps.contains(operation)) total++;
        }

        phone.secrets.fault = count;
        phone.files.fault = count;
        final remove = remover(phone);
        await remove.leave(
          await entryOf(phone, root),
          exit: () async => FamilyRemoteExit.confirmed,
        );
        await remove.resume(await entryOf(phone, root));
      }
      expect(total, greaterThan(20));

      for (var n = 0; n < total; n++) {
        final phone = await copy();
        var seen = 0;
        var exits = 0;
        void cut(String operation, String _) {
          if (steps.contains(operation) && seen++ >= n) {
            throw StateError('cut');
          }
        }

        phone.secrets.fault = cut;
        phone.files.fault = cut;
        final entry = await entryOf(phone, root);
        try {
          await remover(phone)
              .leave(entry, exit: () async => _left(() => exits++));
          await remover(phone).resume(await entryOf(phone, root));
        } on Object {
          // The process ended here.
        }
        phone.secrets.fault = null;
        phone.files.fault = null;

        // The next start.
        final again = remover(phone);
        final now = (await phone.readIndex()).entryOf(root);
        if (now != null) {
          if (!await again.isDecided(now)) {
            // Not a byte of the family is gone until its exit is decided.
            for (final name in left(template, root)) {
              expect(left(phone, root), contains(name), reason: 'cut $n');
            }
            await again.leave(now, exit: () async => _left(() => exits++));
          }
          await again.resume(await entryOf(phone, root));
        }
        expect(left(phone, root), isEmpty, reason: 'cut $n');
        expect(others(phone, root), before, reason: 'cut $n');
        expect((await phone.readIndex()).entryOf(root), isNull);
        // A lost answer is asked again; a saved one never is.
        expect(exits, inInclusiveRange(1, 2), reason: 'cut $n');
      }
    });
  }

  test('an exit that is not confirmed keeps the whole family', () async {
    final phone = await _twoFamilies(InheritedLayout.managedGeneration);
    final family = _bytes(phone, (name) => !_isMetadata(name));
    final remove = remover(phone);
    final entry = await entryOf(phone, inheritedFamilyRoot);
    await expectLater(
      remove.leave(entry, exit: () async => throw StateError('no network')),
      throwsA(isA<FamilyExitUnconfirmed>()),
    );
    final now = await entryOf(phone, inheritedFamilyRoot);
    expect(now.state, FamilyEntryState.deleting);
    expect(await remove.isDecided(now), isFalse);
    await expectLater(
      remove.resume(now),
      throwsA(isA<FamilyRemovalIncomplete>()),
    );
    expect(_bytes(phone, (name) => !_isMetadata(name)), family);

    // «Only here» does not ask the server again.
    await remove.leave(
      now,
      onlyHere: true,
      exit: () async => fail('asked again'),
    );
    expect(
      (await phone.index.operations()).removals[inheritedFamilyRoot]!.remote,
      FamilyRemoteExit.skipped,
    );
    await remove.resume(await entryOf(phone, inheritedFamilyRoot));
    expect(left(phone, inheritedFamilyRoot), isEmpty);
  });

  test('an exit that nobody answered keeps the family too, and one with '
      'nothing to leave does not', () async {
    for (final exit in [FamilyRemoteExit.pending, FamilyRemoteExit.none]) {
      final phone = await _twoFamilies(InheritedLayout.root);
      final remove = remover(phone);
      final entry = await entryOf(phone, inheritedFamilyRoot);
      final leaving = remove.leave(entry, exit: () async => exit);
      if (exit == FamilyRemoteExit.pending) {
        await expectLater(leaving, throwsA(isA<FamilyExitUnconfirmed>()));
      } else {
        await leaving;
      }
      final now = await entryOf(phone, inheritedFamilyRoot);
      expect(await remove.isDecided(now), exit == FamilyRemoteExit.none);
      expect(
        (await phone.index.operations()).removals[inheritedFamilyRoot]!.remote,
        exit,
      );
    }
  });

  group('rebuilding the index with a half erased family', () {
    /// Cuts the removal of [root] after [deletes] names, and loses the index.
    Future<InheritedPhone> halfErased(String root, int deletes) async {
      final phone = await _twoFamilies(InheritedLayout.managedGeneration);
      // Its documents that nobody claims are another matter.
      phone.files.files.remove('generation.$kArchiveId.family.doc');
      phone.files.files.remove('families.$_neighbour.unknown.name');
      final remove = remover(phone);
      await remove.leave(
        await entryOf(phone, root),
        exit: () async => FamilyRemoteExit.confirmed,
      );
      var seen = 0;
      void cut(String operation, String _) {
        if (operation == 'delete' && ++seen > deletes) throw StateError('cut');
      }

      phone.files.fault = cut;
      phone.secrets.fault = cut;
      await expectLater(
        remove.resume(await entryOf(phone, root)),
        throwsA(isA<FamilyRemovalIncomplete>()),
      );
      phone.files.fault = null;
      phone.secrets.fault = null;
      phone.files.files.remove(familyIndexFile);
      return phone;
    }

    for (final root in [inheritedFamilyRoot, 'families.$_own.']) {
      test('keeps it as erasing and the others open: '
          '${root.isEmpty ? 'inherited' : 'own root'}', () async {
        final total = left(
          await _twoFamilies(InheritedLayout.managedGeneration),
          root,
        ).length;
        for (var deletes = 0; deletes < total - 1; deletes++) {
          final phone = await halfErased(root, deletes);
          final before = others(phone, root);
          await phone.rebuild();
          final index = await phone.readIndex();
          expect(index.entries, hasLength(3), reason: 'after $deletes');
          final entry = index.entryOf(root)!;
          expect(entry.state, FamilyEntryState.erasing);
          expect(index.selectedEntry!.root, isNot(root));
          expect(others(phone, root), before);
          await remover(phone).resume(entry);
          expect(left(phone, root), isEmpty, reason: 'after $deletes');
          expect((await phone.readIndex()).entries, hasLength(2));
        }
      });
    }

    test('the note of an older family does not erase the one that has its '
        'root now', () async {
      final phone = await _twoFamilies(InheritedLayout.root);
      phone.files.files.remove('generation.$kArchiveId.family.doc');
      phone.files.files.remove('families.$_neighbour.unknown.name');
      await phone.index.saveRemoval(
        FamilyRemoval(
          localFamilyId: kArchiveId,
          root: inheritedFamilyRoot,
          listId: 'an-older-list',
          syncId: null,
        ).local(FamilyRemoteExit.confirmed),
      );
      phone.files.files.remove(familyIndexFile);
      await phone.rebuild();
      expect(
        (await entryOf(phone, inheritedFamilyRoot)).state,
        FamilyEntryState.ready,
      );
      // Nor when it is damaged: that is for its repair, not for the sweep.
      phone.files.files.remove(familyIndexFile);
      phone.files.files['family.doc']![17] ^= 0x80;
      await expectLater(phone.rebuild(), throwsA(isA<FamilyStoreException>()));
      phone.files.files.remove('family.doc');
      phone.files.files.remove(familyManifestFile);
      await phone.rebuild();
      expect(
        (await entryOf(phone, inheritedFamilyRoot)).state,
        FamilyEntryState.ready,
      );
    });
  });

  test('a damaged or lost inventory is taken again', () async {
    for (final damage in ['bytes', 'key', 'file']) {
      final phone = await _twoFamilies(InheritedLayout.restored);
      final before = others(phone, inheritedFamilyRoot);
      final remove = remover(phone);
      await remove.leave(
        await entryOf(phone, inheritedFamilyRoot),
        exit: () async => FamilyRemoteExit.confirmed,
      );
      var deletes = 0;
      phone.files.fault = (operation, _) {
        if (operation == 'delete' && ++deletes == 2) throw StateError('cut');
      };
      await expectLater(
        remove.resume(await entryOf(phone, inheritedFamilyRoot)),
        throwsA(isA<FamilyRemovalIncomplete>()),
      );
      phone.files.fault = null;
      switch (damage) {
        case 'bytes':
          phone.files.files[familyOperationsFile]![17] ^= 0x80;
        case 'key':
          phone.secrets.values.remove(familyOperationsKey);
        case 'file':
          phone.files.files.remove(familyOperationsFile);
      }
      await remover(phone).resume(await entryOf(phone, inheritedFamilyRoot));
      expect(left(phone, inheritedFamilyRoot), isEmpty, reason: damage);
      expect(others(phone, inheritedFamilyRoot), before, reason: damage);
    }
  });

  test('a listing that fails deletes nothing', () async {
    final phone = await _twoFamilies(InheritedLayout.root);
    final remove = remover(phone);
    await remove.leave(
      await entryOf(phone, inheritedFamilyRoot),
      exit: () async => FamilyRemoteExit.confirmed,
    );
    final before = _bytes(phone, (name) => !_isMetadata(name));
    phone.files.fault = (operation, _) {
      if (operation == 'list') throw StateError('unavailable');
    };
    await expectLater(
      remove.resume(await entryOf(phone, inheritedFamilyRoot)),
      throwsA(isA<FamilyRemovalIncomplete>()),
    );
    expect(_bytes(phone, (name) => !_isMetadata(name)), before);
  });

  test('the leftover of another family does not decide for this one', () async {
    final phone = await _twoFamilies(InheritedLayout.root);
    await phone.index.saveRemoval(
      FamilyRemoval(
        localFamilyId: kArchiveId,
        root: inheritedFamilyRoot,
        listId: 'an-older-list',
        syncId: null,
      ).local(FamilyRemoteExit.confirmed),
    );
    var exits = 0;
    final remove = remover(phone);
    await remove.leave(
      await entryOf(phone, inheritedFamilyRoot),
      exit: () async => _left(() => exits++),
    );
    expect(exits, 1);
  });

  group('in the phone', () {
    Future<PhoneHarness> started(
      Future<FamilyRemoteExit> Function() exit,
    ) async {
      final phone = PhoneHarness(
        stores: await inheritedPhone(InheritedLayout.root, v1016: true),
        familyOverrides: [
          syncControllerProvider.overrideWith(() => _Exit(exit)),
        ],
      );
      addTearDown(phone.kill);
      await phone.start();
      expect(phone.state.stage, PhoneStage.open);
      return phone;
    }

    test('removing the last one keeps the PIN, also after a restart', () async {
      final phone = await started(() async => FamilyRemoteExit.confirmed);
      await phone.setPin();
      phone.family
          .read(familyPreferencesProvider)
          .setBool('ownGiftsHiddenNoticeSeen', true);
      final lock = phone.bytes(where: (name) => name.startsWith('lock.'));
      await phone.family.read(familyRemovalProvider)!();
      await phone.settled();
      expect(phone.state.stage, PhoneStage.open);
      expect(
        phone.family.read(familyControllerProvider).value?.hasFamily,
        isFalse,
      );
      expect((await phone.stores.readIndex()).entries, isEmpty);
      expect(phone.bytes(where: (name) => name.startsWith('lock.')), lock);
      await phone.restart();
      expect(phone.state.stage, PhoneStage.open);
      expect(phone.gate, LockGateContent.locked);
      await phone.unlock();
      expect(phone.gate, LockGateContent.none);
      // And a new family can start in the same root.
      await phone.createFamily(name: 'Leo');
      expect((await phone.stores.readIndex()).entries, hasLength(1));
      await phone.restart();
      expect(
        phone.family.read(familyControllerProvider).value?.hasFamily,
        isTrue,
      );
    });

    test('without network the family stays open, with its intent', () async {
      var offline = true;
      final phone = await started(() async {
        if (offline) throw StateError('no network');
        return FamilyRemoteExit.confirmed;
      });
      final remove = phone.family.read(familyRemovalProvider)!;
      await expectLater(remove(), throwsA(isA<FamilyExitUnconfirmed>()));
      expect(phone.state.stage, PhoneStage.open);
      await phone.restart();
      expect(
        phone.family.read(familyControllerProvider).value?.listId,
        kInheritedList,
      );
      expect(
        (await phone.stores.readIndex()).entries.single.state,
        FamilyEntryState.deleting,
      );
      offline = false;
      await phone.family.read(familyRemovalProvider)!();
      await phone.settled();
      expect((await phone.stores.readIndex()).entries, isEmpty);
    });

    test('an interrupted deletion ends at the next start, and is retried '
        'from the repair', () async {
      final phone = await started(() async => FamilyRemoteExit.confirmed);
      phone.files.fault = (operation, name) {
        if (operation == 'delete' && name == 'family.doc') {
          throw StateError('busy');
        }
      };
      await phone.family.read(familyRemovalProvider)!();
      await phone.settled();
      expect(phone.state.repair, PhoneRepair.removal);
      expect(phone.phone.families.current, isNull);
      await phone.restart();
      expect(phone.state.repair, PhoneRepair.removal);
      phone.files.fault = null;
      await phone.phone.retry();
      await phone.settled();
      expect(phone.state.stage, PhoneStage.open);
      expect(phone.files.files, isNot(contains('family.doc')));
    });

    test('an exit without an answer from the server erases nothing', () async {
      // The real way out, in a build without server.
      final phone = PhoneHarness(
        stores: await inheritedPhone(InheritedLayout.root, v1016: true),
      );
      addTearDown(phone.kill);
      await phone.start();
      final before = phone.bytes(where: (name) => !_isMetadata(name));
      final remove = phone.family.read(familyRemovalProvider)!;
      await expectLater(remove(), throwsA(isA<FamilyExitUnconfirmed>()));
      expect(phone.state.stage, PhoneStage.open);
      expect(phone.bytes(where: (name) => !_isMetadata(name)), before);
      await remove(onlyHere: true);
      await phone.settled();
      expect((await phone.stores.readIndex()).entries, isEmpty);
      expect(phone.files.files, isNot(contains('family.doc')));
    });

    test('the removal of a family that is not the open one ends behind the '
        'list', () async {
      final stores = await _twoFamilies(InheritedLayout.root);
      const root = 'families.$_own.';
      await remover(stores).leave(
        await entryOf(stores, root),
        exit: () async => FamilyRemoteExit.confirmed,
      );
      // One that only wants to leave is still whole.
      final waiting = await entryOf(stores, 'families.$_neighbour.');
      await stores.index.publish(
        (await stores.readIndex()).put(
          waiting.withState(FamilyEntryState.deleting),
        ),
      );
      final before = others(stores, root);
      final phone = PhoneHarness(stores: stores);
      addTearDown(phone.kill);
      var atList = -1;
      await phone.boot();
      final sub = phone.installation.listen(phoneStateProvider, (_, now) {
        if (now.stage == PhoneStage.open && atList < 0) {
          atList = left(stores, root).length;
        }
      });
      await phone.phone.start();
      await phone.settled();
      sub.close();
      expect(phone.state.stage, PhoneStage.open);
      expect(atList, greaterThan(0), reason: 'the list does not wait for it');
      expect(left(stores, root), isEmpty);
      expect(others(stores, root), before);
      final index = await stores.readIndex();
      expect(index.entryOf(root), isNull);
      expect(
        index.entryOf('families.$_neighbour.')!.state,
        FamilyEntryState.deleting,
      );
    });

    test('rebuilding the index of the only family, half erased, does not '
        'open it again', () async {
      final phone = await started(() async => FamilyRemoteExit.confirmed);
      phone.files.fault = (operation, name) {
        if (operation == 'delete' && name == familyManifestFile) {
          throw StateError('busy');
        }
      };
      await phone.family.read(familyRemovalProvider)!();
      await phone.settled();
      expect(phone.state.repair, PhoneRepair.removal);
      await phone.kill();
      phone.files.fault = null;
      phone.files.files.remove(familyIndexFile);
      await phone.start();
      expect(phone.state.repair, PhoneRepair.familyIndex);
      await phone.phone.rebuildIndex();
      await phone.settled();
      expect(phone.state.stage, PhoneStage.open);
      expect(
        phone.family.read(familyControllerProvider).value?.hasFamily,
        isFalse,
      );
      expect((await phone.stores.readIndex()).entries, isEmpty);
      expect(phone.secrets.values, isNot(contains('family.key')));
    });

    test('if it cannot end, the open family does not notice and the next '
        'start tries again', () async {
      final stores = await _twoFamilies(InheritedLayout.root);
      const root = 'families.$_own.';
      await remover(stores).leave(
        await entryOf(stores, root),
        exit: () async => FamilyRemoteExit.confirmed,
      );
      stores.files.fault = (operation, name) {
        if (operation == 'delete' && name == '${root}family.doc') {
          throw StateError('busy');
        }
      };
      final phone = PhoneHarness(stores: stores);
      addTearDown(phone.kill);
      await phone.start();
      expect(phone.state.stage, PhoneStage.open);
      expect((await entryOf(stores, root)).state, FamilyEntryState.erasing);
      stores.files.fault = null;
      await phone.restart();
      expect(phone.state.stage, PhoneStage.open);
      expect(left(stores, root), isEmpty);
    });

    test(
      'a transferred copy that was never published is removed too',
      () async {
        final stores = await inheritedPhone(InheritedLayout.root);
        stores.secrets.values['family.transferred'] = 'true';
        stores.files.files['generation.$kArchiveId.family.doc'] = Uint8List(3);
        final phone = PhoneHarness(
          stores: stores,
          familyOverrides: [
            syncControllerProvider.overrideWith(
              () => _Exit(() async => fail('its replacement owns the list')),
            ),
          ],
        );
        addTearDown(phone.kill);
        await phone.start();
        // A document that nobody claims is why there is no index.
        expect(await stores.index.read(), isA<FamilyIndexAbsent>());
        await phone.family.read(familyRemovalProvider)!();
        await phone.settled();
        expect(phone.state.stage, PhoneStage.open);
        expect(stores.secrets.values, isNot(contains('family.transferred')));
        expect(stores.files.files, isNot(contains('family.doc')));
      },
    );
  });
}
