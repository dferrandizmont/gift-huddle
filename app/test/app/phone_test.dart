// ADR 0012, phase C: the start of the phone. The index decides, and whatever
// does not agree ends in the repair, never in a deletion.
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show SizedBox;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/fresh_install.dart';
import 'package:regalos/app/phone_app.dart';
import 'package:regalos/app/phone_state.dart';
import 'package:regalos/core/sync/envelope.dart' show kShareHost;
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart' show Collections, GiftStatus;
import 'package:regalos/core/sync/protected_doc.dart' show SlotSet;
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/data/family_index.dart';
import 'package:regalos/features/family/data/family_index_migration.dart';
import 'package:regalos/features/family/data/family_manifest.dart';
import 'package:regalos/features/family/data/family_removal.dart';
import 'package:regalos/features/family/data/generation_storage.dart'
    show confirmedEraseFile;
import 'package:regalos/features/family/data/recovery_store.dart';
import 'package:regalos/features/lock/application/lock_gate_state.dart';
import 'package:regalos/features/lock/application/lock_controller.dart';
import 'package:regalos/features/lock/data/pin_vault.dart';
import 'package:regalos/features/lock/presentation/lock_gate.dart';
import 'package:regalos/features/lock/presentation/lock_screen.dart';
import 'package:regalos/features/settings/application/erase_all.dart';
import 'package:regalos/l10n/app_localizations.dart';

import '../helpers/groups_harness.dart';
import '../helpers/inherited_phone.dart';
import '../helpers/phone_harness.dart';

const _other = 'DDDDDDDDDDDDDDDDDDDDDA';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<PhoneHarness> harness([InheritedPhone? stores]) async {
    final phone = PhoneHarness(stores: stores);
    addTearDown(phone.kill);
    return phone;
  }

  Future<PhoneHarness> updated([
    InheritedLayout layout = InheritedLayout.root,
  ]) async {
    final phone = await harness(await inheritedPhone(layout, v1016: true));
    expect((await phone.start()).stage, PhoneStage.open);
    return phone;
  }

  void expectOpen(PhoneHarness phone, {String listId = kInheritedList}) {
    expect(phone.state.stage, PhoneStage.open, reason: '${phone.state.repair}');
    expect(phone.family.read(familyControllerProvider).value?.listId, listId);
  }

  void expectRepair(PhoneHarness phone, PhoneRepair repair) {
    expect(phone.state.stage, PhoneStage.repair);
    expect(phone.state.repair, repair);
    expect(phone.phone.families.current, isNull);
  }

  group('updating from a version with a single family', () {
    for (final (layout, prefix) in [
      (InheritedLayout.managedRoot, ''),
      (InheritedLayout.managedGeneration, 'generation.$kInheritedSync.'),
    ]) {
      for (final (label, documentList, journalList, commonList) in [
        ('foreign document', _other, kInheritedList, kInheritedList),
        ('foreign journal', null, _other, kInheritedList),
        ('foreign common', null, kInheritedList, _other),
        ('matching journal', null, kInheritedList, kInheritedList),
      ]) {
        test('protection replay with $label (${layout.name})', () async {
          final stores = await inheritedPhone(
            layout,
            documentList: documentList,
          );
          final docPath = '${prefix}family.doc';
          final journalPath = '${prefix}family.protection';
          final empty = FamilyDoc.empty(kInheritedList);
          final recovered = FamilyDoc.empty(commonList).set(
            HlcClock(node: kInheritedNode),
            Collections.recipients,
            'nora',
            {'name': 'Nora', 'colorIndex': 4, 'archived': false},
          );
          await stores.store.saveProtectionOperation({
            'list': journalList,
            'person': 'nora',
            'common': recovered.toJson(),
            'scope': empty.toJson(),
            'overflow': FamilyDoc(
              listId: kInheritedList,
              collections: {Collections.gifts: {}},
            ).toJson(),
            'slots': SlotSet.empty.toJson(),
          });
          final original = Uint8List.fromList(stores.files.files[docPath]!);
          final journal = Uint8List.fromList(stores.files.files[journalPath]!);
          final writes = <String>[];
          stores.files.fault = (operation, name) {
            if (operation == 'before' || operation == 'delete') {
              writes.add(name);
            }
          };
          final phone = await harness(stores);
          await phone.start();
          for (var start = 0; start < 3; start++) {
            if (start > 0) await phone.restart();
            if (label == 'matching journal') {
              expectOpen(phone);
              expect(
                phone.family
                    .read(familyControllerProvider)
                    .value!
                    .doc
                    .record(Collections.recipients, 'nora')?['name'],
                'Nora',
              );
              expect(stores.files.files, isNot(contains(journalPath)));
            } else {
              expectRepair(phone, PhoneRepair.family);
              expect(stores.files.files[docPath], original);
              expect(stores.files.files[journalPath], journal);
              expect(writes, isEmpty);
            }
          }
        });
      }
    }

    for (final (layout, path) in [
      (InheritedLayout.root, 'family.doc'),
      (InheritedLayout.namespace, 'generation.$kWorkspaceId.family.doc'),
    ]) {
      test(
        'a foreign inherited document stays intact in repair (${layout.name})',
        () async {
          final stores = await inheritedPhone(
            layout,
            documentList: 'another-list',
          );
          final original = Uint8List.fromList(stores.files.files[path]!);
          final writes = <String>[];
          stores.files.fault = (operation, name) {
            if (operation == 'before' || operation == 'delete') {
              writes.add(name);
            }
          };
          final phone = await harness(stores);
          await phone.start();
          expectRepair(phone, PhoneRepair.family);
          for (var restart = 0; restart < 2; restart++) {
            await phone.restart();
            expectRepair(phone, PhoneRepair.family);
          }
          expect(stores.files.files[path], original);
          expect(writes, isNot(contains(path)));
        },
      );

      test('a valid inherited empty list opens (${layout.name})', () async {
        final phone = await harness(
          await inheritedPhone(layout, document: false),
        );
        await phone.start();
        expectOpen(phone);
        await phone.restart();
        expectOpen(phone);
      });
    }

    test(
      'a cut during the old in-place join can exit through Repair',
      () async {
        final stores = await inheritedPhone(InheritedLayout.root);
        // Older v1 joins wrote the empty destination document in place before
        // changing the family key and identity. Cut after that first write.
        await stores.store.saveDoc(FamilyDoc.empty(_other));
        final original = Uint8List.fromList(stores.files.files['family.doc']!);
        final phone = await harness(stores);
        await phone.start();
        expectRepair(phone, PhoneRepair.family);
        await phone.phone.retry();
        await phone.settled();
        expectRepair(phone, PhoneRepair.family);
        expect(stores.files.files['family.doc'], original);
        // The destructive exit is available only after the user confirms it.
        expect(await phone.phone.eraseAll(), isNotNull);
        await phone.settled();
        expect(phone.state.stage, PhoneStage.open);
        expect(stores.files.files, isNot(contains('family.doc')));
        await phone.restart();
        expect(phone.state.stage, PhoneStage.open);
        expect(
          phone.family.read(familyControllerProvider).value?.hasFamily,
          isFalse,
        );
      },
    );

    for (final v1016 in [false, true]) {
      for (final layout in InheritedLayout.values) {
        for (final shadow in [false, true]) {
          test('1.0.${v1016 ? 16 : 15}, ${layout.name}'
              '${shadow ? ', with what A and B left' : ''}', () async {
            debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
            addTearDown(() => debugDefaultTargetPlatformOverride = null);
            final stores = await inheritedPhone(
              layout,
              v1016: v1016,
              populated: true,
            );
            stores.files.files.remove(kInstallMarkerFileName);
            await PinVault(
              secrets: stores.secrets,
              iterations: 1000,
              useIsolate: false,
            ).setPin('1234');
            if (shadow) {
              final manifest = FamilyManifest(kInheritedList);
              await (await FamilyMetadataCipher.prepare(
                stores.secrets,
                familyManifestFile,
                familyManifestKey,
                allowMissingKey: true,
              )).write(stores.secrets, stores.files, manifest.toJson());
              stores.files.files[familyShadowIndexFile] = Uint8List(40);
              stores.secrets.values[familyShadowIndexKey] = 'shadow';
            }
            final before = Map.of(stores.secrets.values);
            final phone = await harness(stores);
            await phone.start();
            expectOpen(phone);
            void expectContents(GiftStatus puzzleStatus) {
              expect(phone.people, {'Aritz', 'Nora'});
              final view = phone.opened.fullView;
              expect(
                view.allGifts.map((gift) => gift.id),
                unorderedEquals(['puzzle', 'book', 'kite']),
              );
              final puzzle = view.allGifts.singleWhere(
                (gift) => gift.id == 'puzzle',
              );
              expect(puzzle.title, 'Puzle');
              expect(puzzle.status, puzzleStatus);
              expect(puzzle.actualCents, 1950);
              expect(puzzle.plannedCents, 2300);
              expect(puzzle.recipientId, 'nora');
              expect(puzzle.giverId, 'giver');
              expect(puzzle.occasionId, 'celebration');
              expect(view.occasions.single.budgetCents, 8000);
              expect(
                phone.opened.doc
                    .record(Collections.gifts, 'discarded')
                    ?.isDeleted,
                isTrue,
              );
            }

            expectContents(GiftStatus.bought);
            expect(
              phone.secrets.values,
              containsPair('lock.pin', before['lock.pin']),
            );
            for (final entry in before.entries.where(
              (e) => e.key.endsWith('family.localKey'),
            )) {
              expect(
                phone.secrets.values,
                containsPair(entry.key, entry.value),
              );
            }
            expect(
              (await phone.installation.read(lockControllerProvider.future))
                  .pinSet,
              isTrue,
            );
            final entry = (await stores.readIndex()).entries.single;
            expect(entry.root, inheritedFamilyRoot);
            expect(entry.listId, kInheritedList);
            expect(entry.node, kInheritedNode);
            await phone.controller.setGiftStatus('puzzle', GiftStatus.arrived);
            await phone.restart();
            expectContents(GiftStatus.arrived);
            final after = phone.bytes();
            await phone.restart();
            expectOpen(phone);
            expectContents(GiftStatus.arrived);
            expect(phone.bytes(), after);
          });
        }
      }
    }

    test('iOS preserves the PIN and both groups of a 1.1.0 layout without its marker', () async {
      final phone = await harness();
      await phone.firstGroup();
      final first = phone.openId;
      final second = await phone.addGroup('Nora', currentName: 'Aritz');
      await phone.addPerson('Leo');
      await phone.setPin();
      await phone.phone.published;
      final before = phone.bytes();
      phone.files.files.remove(kInstallMarkerFileName);
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await phone.restart();
      expect(phone.told.groups.map((group) => group.id), [first, second]);
      expect(phone.gate, LockGateContent.locked);
      expect(phone.bytes(), before);
      await phone.restart();
      expect(phone.bytes(), before);
    });

    test(
      'iOS preserves an unmarked root when its first document read misses',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final stores = await inheritedPhone(InheritedLayout.root);
        stores.files.files.remove(kInstallMarkerFileName);
        stores.files.silentOnce.add(kFamilyDocFileName);
        await PinVault(
          secrets: stores.secrets,
          iterations: 1000,
          useIsolate: false,
        ).setPin('1234');
        final before = Map.of(stores.secrets.values);
        final phone = await harness(stores);
        for (var boot = 0; boot < 2; boot++) {
          await (boot == 0 ? phone.start() : phone.restart());
          expectOpen(phone);
          expect(phone.gate, LockGateContent.locked);
          expect(phone.people, contains('Aritz'));
          for (final entry in before.entries) {
            expect(stores.secrets.values, containsPair(entry.key, entry.value));
          }
        }
      },
    );

    test('a listed legacy document that still reads as missing keeps the phone in repair', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final stores = await inheritedPhone(InheritedLayout.root);
      stores.files.files.remove(kInstallMarkerFileName);
      stores.files.silent.add(kFamilyDocFileName);
      final before = Map.of(stores.secrets.values);
      final phone = await harness(stores);
      expect((await phone.start()).stage, PhoneStage.repair);
      expect(stores.secrets.values, before);
      stores.files.silent.clear();
      await phone.phone.retry();
      await phone.settled();
      expectOpen(phone);
      expect(phone.people, contains('Aritz'));
    });

    test(
      'iOS opens both indexed groups with an unreadable installation marker',
      () async {
        final phone = await harness();
        await phone.firstGroup();
        final first = phone.openId;
        final second = await phone.addGroup('Nora', currentName: 'Aritz');
        await phone.addPerson('Leo');
        await phone.setPin();
        await phone.phone.published;
        final selectedList = phone.opened.listId!;
        phone.files.files.remove(kInstallMarkerFileName);
        phone.files.fault = (operation, name) {
          if (operation == 'read' && name == kInstallMarkerFileName) {
            throw StateError('unreadable installation marker');
          }
        };
        final keys = Map.of(phone.secrets.values);
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        for (var boot = 0; boot < 2; boot++) {
          await phone.restart();
          expectOpen(phone, listId: selectedList);
          expect(phone.gate, LockGateContent.locked);
          expect(phone.told.groups.map((group) => group.id), [first, second]);
          expect(phone.secrets.values, keys);
        }
      },
    );

    testWidgets('Retry opens both groups once the inventory can be read', (
      tester,
    ) async {
      late PhoneHarness phone;
      late List<String> groups;
      late Map<String, String> keys;
      var inventoryUnavailable = true;
      await tester.runAsync(() async {
        phone = await harness();
        await phone.firstGroup();
        final first = phone.openId;
        final second = await phone.addGroup('Nora', currentName: 'Aritz');
        groups = [first, second];
        await phone.setPin();
        await phone.phone.published;
        keys = Map.of(phone.secrets.values);
        phone.files.files.remove(kInstallMarkerFileName);
        phone.files.silentOnce.add(kFamilyDocFileName);
        phone.files.fault = (operation, name) {
          if ((operation == 'read' && name == kInstallMarkerFileName) ||
              (inventoryUnavailable && operation == 'list')) {
            throw StateError('unreadable installation evidence');
          }
        };
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        await phone.restart();
      });
      expect(phone.state.stage, PhoneStage.installationPending);
      expect(phone.secrets.values, keys);
      await tester.pumpWidget(PhoneApp(phone: phone.phone));
      final l10n = AppLocalizations.of(tester.element(find.byType(LockGate)));
      expect(find.text(l10n.lockRetry), findsOneWidget);

      inventoryUnavailable = false;
      phone.files.silentOnce.add(kFamilyDocFileName);
      await tester.tap(find.text(l10n.lockRetry));
      for (var i = 0; i < 80 && phone.gate != LockGateContent.locked; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 40));
      }
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(LockScreen), findsOneWidget);
      expect(phone.told.groups.map((group) => group.id), groups);
      expect(phone.secrets.values, keys);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(phone.kill);
    });

    test(
      'every write of the first start can be cut, before and after',
      () async {
        final writes = <String>[];
        {
          final stores = await inheritedPhone(
            InheritedLayout.root,
            v1016: true,
          );
          void note(String operation, String name) {
            if (operation == 'before') writes.add(name);
          }

          stores.files.fault = note;
          stores.secrets.fault = note;
          final phone = await harness(stores);
          await phone.start();
          await phone.kill();
        }
        expect(
          writes,
          containsAll([
            familyManifestKey,
            familyManifestFile,
            familyIndexKey,
            familyIndexFile,
            familyIndexActiveFile,
          ]),
        );
        for (var n = 0; n < writes.length; n++) {
          for (final when in ['before', 'after']) {
            final stores = await inheritedPhone(
              InheritedLayout.root,
              v1016: true,
            );
            final legacy = stores.snapshot(legacyOnly: true);
            var seen = 0;
            var cut = false;
            void powerLoss(String operation, String name) {
              if (cut && operation != 'read' && operation != 'list') {
                throw StateError('no power');
              }
              if (operation == when && seen++ == n) {
                cut = true;
                throw StateError('cut');
              }
            }

            stores.files.fault = powerLoss;
            stores.secrets.fault = powerLoss;
            final phone = await harness(stores);
            await phone.start();
            expect(cut, isTrue);
            stores.files.fault = null;
            stores.secrets.fault = null;
            await phone.restart();
            expectOpen(phone);
            expect(
              (await stores.readIndex()).entries.single.listId,
              kInheritedList,
            );
            for (final kind in ['secrets', 'files']) {
              final now =
                  stores.snapshot(legacyOnly: true)[kind]!
                      as Map<String, Object>;
              for (final MapEntry(:key, :value)
                  in (legacy[kind]! as Map<String, Object>).entries) {
                expect(now[key], value, reason: '$when ${writes[n]}: $key');
              }
            }
            await phone.kill();
          }
        }
      },
    );
  });

  group('first use', () {
    test('an empty phone starts, and its family is published', () async {
      final phone = await harness();
      await phone.start();
      expect(phone.state.stage, PhoneStage.open);
      expect(phone.gate, LockGateContent.none);
      expect(await phone.stores.index.read(), isA<FamilyIndexAbsent>());
      await phone.createFamily();
      final listId = phone.family.read(familyControllerProvider).value!.listId!;
      expect((await phone.stores.readIndex()).entries.single.listId, listId);
      expect(phone.files.files, isNot(contains(familyOperationsFile)));
      await phone.restart();
      expectOpen(phone, listId: listId);
    });

    test('«Erase everything» leaves a phone without index, that starts again '
        'in the same process', () async {
      final phone = await updated();
      await phone.family.read(eraseAllProvider).eraseLocal();
      await phone.settled();
      expect(await phone.stores.index.read(), isA<FamilyIndexAbsent>());
      expect(phone.files.files.keys.where(kIndexFiles.contains), isEmpty);
      await phone.createFamily(name: 'Leo');
      final listId = phone.family.read(familyControllerProvider).value!.listId!;
      expect(listId, isNot(kInheritedList));
      expect((await phone.stores.readIndex()).entries.single.listId, listId);
      await phone.restart();
      expectOpen(phone, listId: listId);
    });

    test('the local reset is published, and also when the process ends '
        'before', () async {
      for (final cut in [false, true]) {
        final phone = await updated();
        await phone.family
            .read(familyControllerProvider.notifier)
            .resetLocalData();
        if (!cut) {
          await phone.settled();
          expect((await phone.stores.readIndex()).entries, isEmpty);
        }
        await phone.restart();
        expect(phone.state.stage, PhoneStage.open, reason: 'cut: $cut');
        expect(
          phone.family.read(familyControllerProvider).value?.hasFamily,
          isFalse,
        );
        expect((await phone.stores.readIndex()).entries, isEmpty);
        expect(phone.files.files, isNot(contains(familyOperationsFile)));
      }
    });
  });

  group('repair', () {
    for (final loss in ['index', 'key', 'damaged']) {
      test(
        'without the index ($loss) nothing opens until it is rebuilt',
        () async {
          final phone = await updated();
          await phone.setPin();
          await phone.kill();
          switch (loss) {
            case 'index':
              phone.files.files.remove(familyIndexFile);
            case 'key':
              phone.secrets.values.remove(familyIndexKey);
            case 'damaged':
              phone.files.files[familyIndexFile]![17] ^= 0x80;
          }
          final before = phone.bytes();
          await phone.start();
          expectRepair(phone, PhoneRepair.familyIndex);
          expect(phone.gate, LockGateContent.locked);
          await phone.unlock();
          expect(phone.gate, LockGateContent.none);
          await phone.phone.retry();
          await phone.settled();
          expectRepair(phone, PhoneRepair.familyIndex);
          expect(phone.bytes(where: (n) => !n.startsWith('lock.')), {
            for (final e in before.entries)
              if (!e.key.contains(' lock.')) e.key: e.value,
          });

          await phone.phone.rebuildIndex();
          await phone.settled();
          expectOpen(phone);
          expect(
            (await phone.stores.readIndex()).entries.single.listId,
            kInheritedList,
          );
          await phone.restart();
          expectOpen(phone);
          expect(phone.gate, LockGateContent.locked);
        },
      );
    }

    test('an unexplained list is not opened; a noted one is', () async {
      final phone = await updated();
      await phone.kill();
      final read = await phone.stores.readIndex();
      final entry = read.entries.single;
      await phone.stores.index.publish(
        read.put(
          FamilyIndexEntry(
            localFamilyId: entry.localFamilyId,
            root: entry.root,
            listId: 'another-list',
            alias: '',
            node: entry.node,
            syncId: null,
          ),
        ),
      );
      await phone.start();
      expectRepair(phone, PhoneRepair.familyIndex);
      await phone.kill();
      await phone.stores.index.beginChange(inheritedFamilyRoot);
      await phone.start();
      expectOpen(phone);
      expect(
        (await phone.stores.readIndex()).entries.single.listId,
        kInheritedList,
      );
      expect(phone.files.files, isNot(contains(familyOperationsFile)));
    });

    test('a family that vanished is never a first use', () async {
      final phone = await updated();
      await phone.kill();
      phone.secrets.values.remove('family.identity');
      final before = phone.bytes();
      await phone.start();
      expectRepair(phone, PhoneRepair.familyIndex);
      // The document is still there: rebuilding does not make it a first use.
      await phone.phone.rebuildIndex();
      await phone.settled();
      expectRepair(phone, PhoneRepair.family);
      for (final MapEntry(:key, :value) in before.entries) {
        expect(phone.bytes()[key], value, reason: key);
      }
    });

    test('a damaged last family keeps the PIN and every byte', () async {
      final phone = await updated();
      await phone.setPin();
      await phone.kill();
      phone.files.files['family.doc']![17] ^= 0x80;
      final before = phone.bytes();
      await phone.start();
      expectRepair(phone, PhoneRepair.family);
      expect(phone.gate, LockGateContent.locked);
      expect(phone.bytes(), before);
      // The disk answers again: trying again is enough.
      phone.files.files['family.doc']![17] ^= 0x80;
      await phone.unlock();
      await phone.phone.retry();
      await phone.settled();
      expectOpen(phone);
    });

    test('new roots without an index are not hidden by the old one', () async {
      final phone = await harness(await inheritedPhone(InheritedLayout.root));
      phone.files.files['families.$_other.family.doc'] = Uint8List(4);
      final before = phone.bytes();
      await phone.start();
      expectRepair(phone, PhoneRepair.familyIndex);
      // It has no manifest: nothing partial is published.
      await expectLater(phone.phone.rebuildIndex(), throwsFormatException);
      final after = phone.bytes();
      for (final MapEntry(:key, :value) in before.entries) {
        expect(after[key], value);
      }
      expect(after.keys, isNot(contains('file $familyIndexFile')));
    });

    test('two roots that claim the same list are not published', () async {
      final phone = await updated();
      await phone.kill();
      await _cloneInto(phone.stores, _other);
      phone.files.files.remove(familyIndexFile);
      await phone.start();
      expectRepair(phone, PhoneRepair.familyIndex);
      await expectLater(phone.phone.rebuildIndex(), throwsFormatException);
      expect(phone.files.files, isNot(contains(familyIndexFile)));
      // With another list, both are recovered.
      await _cloneInto(phone.stores, _other, listId: 'another-list');
      await phone.phone.rebuildIndex();
      await phone.settled();
      final index = await phone.stores.readIndex();
      expect(
        {for (final e in index.entries) e.listId},
        {kInheritedList, 'another-list'},
      );
    });

    test('a manifest that says another list is not published', () async {
      final phone = await updated();
      await phone.kill();
      await _cloneInto(
        phone.stores,
        _other,
        listId: 'another-list',
        manifestList: 'third-list',
      );
      phone.files.files.remove(familyIndexFile);
      await phone.start();
      await expectLater(phone.phone.rebuildIndex(), throwsFormatException);
      expect(phone.files.files, isNot(contains(familyIndexFile)));
    });

    test(
      'a half recovery with an unreadable journal can start again',
      () async {
        final phone = await harness();
        await phone.start();
        await phone.kill();
        await RecoveryStore(
          secrets: phone.secrets,
          files: phone.files,
        ).saveRestore(
          RecoveryJournal(
            operationId: kWorkspaceId,
            phase: RecoveryPhase.claimPrepared,
            data: const {},
          ),
        );
        phone.secrets.values.remove('family.recoveryJournalKey');
        final journal = phone.files.files[recoveryJournalFile]!;
        await phone.start();
        expectRepair(phone, PhoneRepair.recovery);
        expect(phone.files.files[recoveryJournalFile], journal);

        final writes = <String>[];
        void note(String operation, String name) {
          if (operation == 'before' || operation == 'delete') writes.add(name);
        }

        final saved = phone.stores.snapshot();
        phone.files.fault = note;
        phone.secrets.fault = note;
        await phone.phone.startRecoveryAgain();
        await phone.settled();
        phone.files.fault = null;
        phone.secrets.fault = null;
        expect(phone.state.stage, PhoneStage.open);
        expect(phone.gate, LockGateContent.none);
        expect(phone.files.files.values, _keeps(journal));
        await phone.kill();

        // The same, cut at each step.
        for (var n = 0; n < writes.length; n++) {
          phone.secrets.values
            ..clear()
            ..addAll(saved['secrets']! as Map<String, String>);
          phone.files.files
            ..clear()
            ..addAll(saved['files']! as Map<String, Uint8List>);
          await phone.start();
          expectRepair(phone, PhoneRepair.recovery);
          var seen = 0;
          void cut(String operation, String name) {
            if ((operation == 'before' || operation == 'delete') &&
                seen++ >= n) {
              throw StateError('cut');
            }
          }

          phone.files.fault = cut;
          phone.secrets.fault = cut;
          await expectLater(
            phone.phone.startRecoveryAgain(),
            throwsA(anything),
          );
          phone.files.fault = null;
          phone.secrets.fault = null;
          await phone.restart();
          expectRepair(phone, PhoneRepair.recovery);
          await phone.phone.startRecoveryAgain();
          await phone.settled();
          expect(phone.state.stage, PhoneStage.open, reason: writes[n]);
          expect(phone.files.files.values, _keeps(journal));
          await phone.kill();
        }
      },
    );
  });

  group('before adding another family', () {
    Future<FamilyIndexPublication> ask(PhoneHarness phone) =>
        phone.family.read(familyIndexPublicationProvider)!();

    test('the phone says how the index is, and why', () async {
      final empty = await harness();
      await empty.start();
      expect(await ask(empty), FamilyIndexPublication.noFamily);

      final stores = await inheritedPhone(InheritedLayout.root, v1016: true);
      stores.files.files['generation.$kWorkspaceId.family.doc'] = Uint8List(3);
      final phone = await harness(stores);
      await phone.start();
      expectOpen(phone);
      expect(await stores.index.read(), isA<FamilyIndexAbsent>());
      expect(await ask(phone), FamilyIndexPublication.otherData);
      // In the same process, as soon as nothing stops it.
      stores.files.files.remove('generation.$kWorkspaceId.family.doc');
      expect(await ask(phone), FamilyIndexPublication.published);
      expect((await stores.readIndex()).entries, hasLength(1));
      final before = phone.bytes();
      expect(await ask(phone), FamilyIndexPublication.published);
      expect(phone.bytes(), before);
    });

    test('a storage that fails is worth another try', () async {
      final stores = await inheritedPhone(InheritedLayout.root, v1016: true);
      final phone = await harness(stores);
      stores.files.fault = (operation, name) {
        if (operation == 'before' && name == familyIndexFile) {
          throw StateError('full');
        }
      };
      await phone.start();
      expectOpen(phone);
      expect(await ask(phone), FamilyIndexPublication.unavailable);
      stores.files.fault = null;
      expect(await ask(phone), FamilyIndexPublication.published);
    });
  });

  group('lock', () {
    test(
      'it fails closed while it cannot be read, and the family stays',
      () async {
        final phone = await updated();
        await phone.setPin();
        await phone.kill();
        phone.secrets.fault = (operation, name) {
          if (operation == 'read' && name.startsWith('lock.')) {
            throw StateError('keystore');
          }
        };
        await phone.start();
        expect(phone.gate, LockGateContent.error);
        phone.secrets.fault = null;
        phone.installation.read(lockGateRetryProvider)();
        for (var i = 0; i < 20; i++) {
          await Future<void>.delayed(Duration.zero);
        }
        expect(phone.gate, LockGateContent.locked);
        expectOpen(phone);
      },
    );

    test('the PIN does not wait for the family', () async {
      final phone = await updated();
      await phone.setPin();
      await phone.kill();
      await phone.boot();
      expect(phone.gate, LockGateContent.loading);
      final starting = phone.phone.start();
      var lockedWhileOpening = false;
      final sub = phone.installation.listen(lockGateContentProvider, (_, now) {
        if (now == LockGateContent.locked &&
            phone.state.stage == PhoneStage.opening) {
          lockedWhileOpening = true;
        }
        expect(now, isNot(LockGateContent.none));
      });
      await starting;
      await phone.settled();
      sub.close();
      expect(lockedWhileOpening, isTrue);
      expect(phone.gate, LockGateContent.locked);
    });
  });

  group('what comes from outside', () {
    const invite = 'https://gifthuddle.app/i#AAAAAAAAAAAAAAAAAAAAAA';

    test('nothing is delivered nor read before unlocking', () async {
      final phone = await updated();
      await phone.setPin();
      await phone.kill();
      phone.launchLink = 'https://$kShareHost/s#c29icmU';
      await phone.start();
      expect(phone.gate, LockGateContent.locked);
      await phone.exchange.receive!(Uint8List.fromList([1, 2, 3]));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(phone.outsideEvents, isEmpty);
      final before = phone.bytes(where: (n) => !n.startsWith('lock.'));
      await phone.unlock();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(phone.outsideEvents, hasLength(2), reason: 'each one, once');
      expect(phone.bytes(where: (n) => !n.startsWith('lock.')), before);

      // Locked again, the door closes again.
      await phone.lockAgain();
      phone.links.controller.add('https://$kShareHost/s#b3Ryb3M');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(phone.outsideEvents, hasLength(2));
      await phone.unlock();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(phone.outsideEvents, hasLength(3));
    });

    test('nothing is delivered in the repair', () async {
      final phone = await updated();
      await phone.kill();
      phone.files.files.remove(familyIndexFile);
      phone.launchLink = invite;
      await phone.start();
      expectRepair(phone, PhoneRepair.familyIndex);
      await phone.phone.rebuildIndex();
      await phone.settled();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expectOpen(phone);
    });
  });

  test('a confirmed erase that cannot finish shows no family', () async {
    final phone = await updated();
    await phone.setPin();
    await phone.kill();
    phone.files.files[confirmedEraseFile] = Uint8List.fromList(
      utf8.encode('{"v":2}'),
    );
    phone.brokenWipe = true;
    phone.files.fault = (operation, name) {
      if (operation == 'delete' && name == 'family.doc') {
        throw StateError('busy');
      }
    };
    await phone.start();
    expect(phone.state.stage, PhoneStage.eraseIncomplete);
    expect(phone.phone.families.current, isNull);
    expect(phone.gate, isNot(LockGateContent.none));
    phone.brokenWipe = false;
    phone.files.fault = null;
    phone.installation.read(lockGateRetryProvider)();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await phone.settled();
    expect(phone.state.stage, PhoneStage.open);
    expect(phone.gate, LockGateContent.none);
    expect(phone.files.files.keys, contains(kInstallMarkerFileName));
    expect(phone.files.files.keys, isNot(contains('family.doc')));
    expect(phone.secrets.values, isEmpty);
  });
}

/// Some file has exactly these bytes.
Matcher _keeps(Uint8List bytes) => anyElement(orderedEquals(bytes));

/// A second family in its own root, with the content of the inherited one.
Future<void> _cloneInto(
  InheritedPhone stores,
  String id, {
  String listId = kInheritedList,
  String? manifestList,
}) async {
  final root = 'families.$id.';
  final source = await inheritedPhone(InheritedLayout.root, listId: listId);
  for (final e in source.secrets.values.entries) {
    stores.secrets.values['$root${e.key}'] = e.value;
  }
  stores.files.files['${root}family.doc'] = source.files.files['family.doc']!;
  final manifest = FamilyManifest.of(
    localFamilyId: id,
    listId: manifestList ?? listId,
    alias: '',
  );
  final scoped = stores.scoped(id);
  await (await FamilyMetadataCipher.prepare(
    scoped.secrets,
    familyManifestFile,
    familyManifestKey,
    allowMissingKey: true,
  )).write(scoped.secrets, scoped.files, manifest.toJson());
}
