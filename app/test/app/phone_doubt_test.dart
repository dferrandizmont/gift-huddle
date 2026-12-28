// ADR 0012, security review of phase C: a keychain that answers «nothing» by
// mistake, or that lost everything, never costs a family.
import 'dart:convert';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/phone_state.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/data/family_index.dart';
import 'package:regalos/features/family/data/family_store.dart'
    show FamilyStoreUnavailable;
import 'package:regalos/features/family/data/generation_storage.dart';
import 'package:regalos/features/family/data/recovery_store.dart';
import 'package:regalos/features/family/data/storage.dart';
import 'package:regalos/features/family/data/listable_storage_native.dart'
    show createSecretStore;

import '../helpers/fake_keychain.dart';
import '../helpers/inherited_phone.dart';
import '../helpers/phone_harness.dart';

const _installed = 'generation.$kWorkspaceId.';
const _abandoned = 'generation.FFFFFFFFFFFFFFFFFFFFFA.';
final _now = DateTime.utc(2026, 12, 23);

Uint8List _age(int days) => Uint8List.fromList(
  utf8.encode('${_now.subtract(Duration(days: days)).millisecondsSinceEpoch}'),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<PhoneHarness> harness(InheritedPhone stores) async {
    final phone = PhoneHarness(stores: stores);
    addTearDown(phone.kill);
    return phone;
  }

  void expectOpen(PhoneHarness phone) {
    expect(phone.state.stage, PhoneStage.open, reason: '${phone.state.repair}');
    expect(
      phone.family.read(familyControllerProvider).value?.listId,
      kInheritedList,
    );
  }

  void expectRepair(PhoneHarness phone, PhoneRepair repair) {
    expect(phone.state.stage, PhoneStage.repair);
    expect(phone.state.repair, repair);
  }

  group('a family recovered with a code more than a month ago', () {
    /// What 1.0.16 left, that still says that it is a temporary workspace.
    Future<InheritedPhone> recovered(InheritedLayout layout) async {
      final stores = await inheritedPhone(layout, v1016: true);
      stores.files.files['$_installed$recoveryWorkspaceAgeFile'] = _age(31);
      return stores;
    }

    Map<String, String> family(PhoneHarness phone) => phone.bytes(
      where: (name) =>
          name.startsWith(_installed) &&
          !name.endsWith(recoveryWorkspaceAgeFile),
    );

    for (final (layout, selector) in [
      (InheritedLayout.restored, generationDirectoryKey),
      (InheritedLayout.namespace, legacyFamilyNamespaceKey),
    ]) {
      for (final published in [false, true]) {
        test('survives a selector that reads as absent once: ${layout.name}'
            '${published ? ', with index' : ''}', () async {
          await withClock(Clock.fixed(_now), () async {
            final phone = await harness(await recovered(layout));
            if (published) {
              await phone.start();
              await phone.kill();
              // The previous start could not remove it.
              phone.files.files['$_installed$recoveryWorkspaceAgeFile'] = _age(
                31,
              );
            }
            final before = family(phone);
            phone.secrets.silent.add(selector);
            await phone.start();
            expect(phone.state.stage, PhoneStage.repair);
            expect(family(phone), before);
            phone.secrets.silent.clear();
            await phone.restart();
            expectOpen(phone);
            expect(family(phone), before);
          });
        });
      }

      test(
        'survives a keychain that lost its selector: ${layout.name}',
        () async {
          await withClock(Clock.fixed(_now), () async {
            final phone = await harness(await recovered(layout));
            await phone.start();
            await phone.kill();
            phone.files.files['$_installed$recoveryWorkspaceAgeFile'] = _age(
              31,
            );
            final value = phone.secrets.values.remove(selector)!;
            final before = family(phone);
            await phone.start();
            expect(phone.state.stage, PhoneStage.repair);
            expect(family(phone), before);
            // Nor with the family that it had replaced in sight, that is not
            // the one of the index.
            await phone.kill();
            final old = await inheritedPhone(
              InheritedLayout.root,
              listId: 'replaced-list',
            );
            for (final name in ['identity', 'key', 'localKey']) {
              phone.secrets.values['family.$name'] =
                  old.secrets.values['family.$name']!;
            }
            phone.files.files['family.doc'] = old.files.files['family.doc']!;
            await phone.start();
            expectRepair(phone, PhoneRepair.familyIndex);
            expect(family(phone), before);
            await phone.kill();
            phone.secrets.values[selector] = value;
            await phone.start();
            expectOpen(phone);
          });
        },
      );
    }

    test('stops being temporary at the first start, and an abandoned '
        'workspace is still swept', () async {
      await withClock(Clock.fixed(_now), () async {
        final phone = await harness(await recovered(InheritedLayout.restored));
        phone.files.files.addAll({
          '$_abandoned$recoveryWorkspaceAgeFile': _age(31),
          '${_abandoned}family.doc': Uint8List(9),
        });
        phone.secrets.values['${_abandoned}family.key'] = 'key';
        final before = family(phone);
        await phone.start();
        expectOpen(phone);
        expect(
          phone.files.files,
          isNot(contains('$_installed$recoveryWorkspaceAgeFile')),
        );
        expect(family(phone), before);
        expect(
          phone.bytes(where: (name) => name.startsWith(_abandoned)),
          isEmpty,
        );
      });
    });
  });

  group('a family that vanished with the whole keychain is never a first '
      'use', () {
    for (final layout in InheritedLayout.values) {
      for (final published in [false, true]) {
        test('${layout.name}${published ? ', with index' : ''}', () async {
          await withClock(Clock.fixed(_now), () async {
            final phone = await harness(
              await inheritedPhone(layout, v1016: true),
            );
            if (published) {
              if (layout == InheritedLayout.restored) {
                phone.files.files['$_installed$recoveryWorkspaceAgeFile'] =
                    _age(3);
              }
              await phone.start();
              await phone.kill();
            }
            phone.secrets.values.clear();
            final before = phone.bytes();
            await phone.start();
            expectRepair(
              phone,
              published ? PhoneRepair.familyIndex : PhoneRepair.family,
            );
            if (published) {
              await phone.phone.rebuildIndex();
              await phone.settled();
              expectRepair(phone, PhoneRepair.family);
            }
            await phone.restart();
            expectRepair(phone, PhoneRepair.family);
            for (final MapEntry(:key, :value) in before.entries) {
              expect(phone.bytes()[key], value, reason: key);
            }
          });
        });
      }
    }

    test('the one that the recovery journal activated is data, and is never '
        'swept, also when its directory is really lost', () async {
      await withClock(Clock.fixed(_now), () async {
        final phone = await harness(
          await inheritedPhone(InheritedLayout.restored, v1016: true),
        );
        await RecoveryStore(
          secrets: phone.secrets,
          files: phone.files,
        ).saveRestore(
          RecoveryJournal(
            operationId: kWorkspaceId,
            phase: RecoveryPhase.active,
            data: const {},
          ),
        );
        phone.files.files['$_installed$recoveryWorkspaceAgeFile'] = _age(31);
        // The original root is there, whole: only the journal tells.
        phone.secrets.values.remove(generationDirectoryKey);
        Map<String, String> installed() =>
            phone.bytes(where: (name) => name.startsWith(_installed));
        final before = installed();
        await phone.start();
        expectRepair(phone, PhoneRepair.family);
        await phone.restart();
        expectRepair(phone, PhoneRepair.family);
        expect(installed(), before);
        await phone.kill();
        // With another family in the original root, nor is it swept.
        final old = await inheritedPhone(
          InheritedLayout.root,
          listId: 'replaced-list',
        );
        phone.secrets.values.addAll(old.secrets.values);
        phone.files.files['family.doc'] = old.files.files['family.doc']!;
        await phone.start();
        expect(installed(), before);
      });
    });

    test(
      'an unmarked old restore document goes to repair and is kept',
      () async {
        final phone = await harness(InheritedPhone());
        const document = '${_abandoned}family.doc';
        phone.files.files[document] = Uint8List.fromList([1, 2, 3]);
        await phone.start();
        expectRepair(phone, PhoneRepair.family);
        expect(phone.files.files[document], [1, 2, 3]);
      },
    );

    test('a temporary workspace is not a family', () async {
      final phone = await harness(InheritedPhone());
      await phone.start();
      await phone.kill();
      phone.files.files.addAll({
        '$_abandoned$recoveryWorkspaceAgeFile': Uint8List.fromList(
          utf8.encode('${DateTime.now().millisecondsSinceEpoch}'),
        ),
        '${_abandoned}family.doc': Uint8List(9),
      });
      await phone.start();
      expect(phone.state.stage, PhoneStage.open);
    });
  });

  /// A restore at a point that cannot be repeated from the start.
  Future<void> claim(InheritedPhone stores) =>
      RecoveryStore(secrets: stores.secrets, files: stores.files).saveRestore(
        RecoveryJournal(
          operationId: kWorkspaceId,
          phase: RecoveryPhase.claimPrepared,
          data: const {},
        ),
      );

  test('a recovery key that is there and does not answer is not '
      'replaced', () async {
    final phone = InheritedPhone();
    await claim(phone);
    final store = RecoveryStore(secrets: phone.secrets, files: phone.files);
    final before = phone.snapshot();
    phone.secrets.silent.add('family.recoveryJournalKey');
    // Nor does it pass for a damaged journal, whose gate would open.
    final unavailable = throwsA(isA<FamilyStoreUnavailable>());
    await expectLater(store.hasUnreadableJournal(), unavailable);
    await expectLater(store.replaceUnreadable(), unavailable);
    expect(phone.snapshot(), before);
    phone.secrets.silent.clear();
    expect((await store.readRestore())?.phase, RecoveryPhase.claimPrepared);
    // The one that is really gone still is.
    phone.secrets.values.remove('family.recoveryJournalKey');
    expect(await store.replaceUnreadable(), isTrue);
  });

  test('the inventory corrects what was remembered as absent', () async {
    final keychain = FakeKeychain()..values['family.key'] = 'value';
    final store = createSecretStore() as ListableSecretStore;
    keychain.silent.add('family.key');
    expect(await store.read('family.key'), isNull);
    keychain.silent.clear();
    expect(await store.read('family.key'), isNull, reason: 'remembered');
    expect(await store.listKeys(), ['family.key']);
    expect(await store.read('family.key'), 'value');
  });

  group('«Try again» asks the keychain again', () {
    late FakeKeychain keychain;

    /// The same phone on the native store, that remembers what it read.
    Future<PhoneHarness> native(InheritedPhone stores) async {
      keychain = FakeKeychain()..values.addAll(stores.secrets.values);
      final phone = PhoneHarness(stores: stores, keychain: createSecretStore());
      addTearDown(phone.kill);
      return phone;
    }

    Future<InheritedPhone> updated() async {
      final phone = await harness(
        await inheritedPhone(InheritedLayout.managedGeneration, v1016: true),
      );
      await phone.start();
      await phone.kill();
      return phone.stores;
    }

    test('retry()', () async {
      final phone = await native(await updated());
      keychain.silent.add(familyIndexKey);
      await phone.start();
      expectRepair(phone, PhoneRepair.familyIndex);
      keychain.silent.clear();
      await phone.phone.retry();
      await phone.settled();
      expectOpen(phone);
    });

    test('rebuildIndex()', () async {
      final phone = await native(await updated());
      keychain.silent.add(generationDirectoryKey);
      await phone.start();
      expectRepair(phone, PhoneRepair.family);
      keychain.silent.clear();
      await phone.phone.rebuildIndex();
      await phone.settled();
      expectOpen(phone);
    });

    test('startRecoveryAgain()', () async {
      final empty = await harness(InheritedPhone());
      await empty.start();
      await empty.kill();
      await claim(empty.stores);
      final phone = await native(empty.stores);
      keychain.silent.add('family.recoveryJournalKey');
      await phone.start();
      // Not «start again»: the journal is there and may be read later.
      expectRepair(phone, PhoneRepair.family);
      final journal = phone.files.files[recoveryJournalFile];
      final key = keychain.values['family.recoveryJournalKey'];
      keychain.silent.clear();
      await phone.phone.startRecoveryAgain();
      await phone.settled();
      expect(phone.state.stage, PhoneStage.open);
      expect(phone.files.files[recoveryJournalFile], journal);
      expect(keychain.values['family.recoveryJournalKey'], key);
    });
  });
}
