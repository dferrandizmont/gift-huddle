// Mirar otra vez un grupo que no se abre (ADR 0012): antes de ofrecer quitarlo
// y en «Volver a buscar los grupos». No cambia de grupo ni borra nada.
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/phone_state.dart';
import 'package:regalos/features/family/data/family_index.dart';
import 'package:regalos/features/family/data/storage.dart';
import 'package:regalos/features/groups/application/phone_groups.dart';

import '../helpers/groups_harness.dart';
import '../helpers/memory_stores.dart';
import '../helpers/phone_harness.dart';

/// Un llavero que recuerda lo leído, como el de verdad, y que puede contestar
/// «no hay nada» de una clave que sí está.
class _Keychain extends MemorySecretStore implements CachedSecretStore {
  final Set<String> silent = {};
  final Map<String, String?> _read = {};

  @override
  Future<String?> read(String key) async => _read.containsKey(key)
      ? _read[key]
      : _read[key] = silent.contains(key) ? null : await super.read(key);

  @override
  Future<void> write(String key, String value) {
    _read.remove(key);
    return super.write(key, value);
  }

  @override
  Future<void> delete(String key) {
    _read.remove(key);
    return super.delete(key);
  }

  @override
  Future<void> forgetReads() async => _read.clear();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// «Casa» con Aritz, abierta, y «Primos» con Leo.
  Future<(PhoneHarness, String casa, String primos)> two({
    SecretStore? keychain,
  }) async {
    final phone = PhoneHarness(keychain: keychain);
    addTearDown(phone.kill);
    await phone.firstGroup();
    final casa = phone.openId;
    final primos = await phone.addGroup('Primos', currentName: 'Casa');
    await phone.addPerson('Leo');
    expect(await phone.actions.switchTo(casa), GroupResult.done);
    await phone.quiet();
    return (phone, casa, primos);
  }

  String keyOf(String id) => 'families.$id.family.localKey';

  bool brokenIn(PhoneHarness phone, String id) =>
      phone.told.groups.singleWhere((g) => g.id == id).broken;

  Map<String, String> lists(PhoneHarness phone) =>
      phone.bytes(where: (name) => !name.contains('family.index'));

  test('a group that still does not open stays flagged, and nothing is '
      'touched', () async {
    final (phone, casa, primos) = await two();
    final key = phone.secrets.values.remove(keyOf(primos))!;
    final family = phone.family;
    final before = lists(phone);
    for (final search in [false, true]) {
      expect(
        await phone.actions.check(primos, search: search),
        GroupResult.broken,
      );
      await phone.quiet();
      expect(phone.family, same(family), reason: 'search: $search');
      expect(phone.openId, casa);
      expect(phone.state.stage, PhoneStage.open);
      expect(brokenIn(phone, primos), isTrue);
      expect(lists(phone), before);
      expect((await phone.stores.readIndex()).entries, hasLength(2));
    }
    expect(phone.installation.read(phoneSwitchProvider), isNull);
    phone.secrets.values[keyOf(primos)] = key;
  });

  test('a group that opens again is no longer flagged, without leaving the '
      'open one', () async {
    final (phone, casa, primos) = await two();
    final key = phone.secrets.values.remove(keyOf(primos))!;
    expect(await phone.actions.check(primos), GroupResult.broken);
    phone.secrets.values[keyOf(primos)] = key;
    final family = phone.family;
    expect(await phone.actions.check(primos), GroupResult.done);
    await phone.quiet();
    expect(phone.family, same(family));
    expect(phone.openId, casa);
    expect(phone.people, {'Aritz'});
    expect(brokenIn(phone, primos), isFalse);
    await phone.restart();
    expect(brokenIn(phone, primos), isFalse);
  });

  test('looking for the groups again rebuilds an index that had it wrong, '
      'and only when asked', () async {
    final (phone, casa, primos) = await two();
    final index = await phone.stores.readIndex();
    final entry = index.entries.singleWhere((e) => e.localFamilyId == primos);
    await phone.stores.index.publish(
      index.put(
        FamilyIndexEntry(
          localFamilyId: primos,
          root: entry.root,
          listId: 'another-list',
          alias: entry.alias,
          node: entry.node,
          syncId: entry.syncId,
        ),
      ),
    );
    final family = phone.family;
    expect(await phone.actions.check(primos), GroupResult.broken);
    await phone.quiet();
    expect(await phone.actions.check(primos, search: true), GroupResult.done);
    await phone.quiet();
    expect(phone.family, same(family));
    expect(phone.openId, casa);
    final rebuilt = await phone.stores.readIndex();
    expect(rebuilt.selected, casa);
    expect(
      rebuilt.entries.singleWhere((e) => e.localFamilyId == primos).listId,
      entry.listId,
    );
    expect(brokenIn(phone, primos), isFalse);
    expect(await phone.actions.switchTo(primos), GroupResult.done);
    expect(phone.people, {'Leo'});
  });

  Future<void> removeUnopenable(PhoneHarness phone, String id) async {
    await phone.actions.remove(id, onlyHere: true, onlyIfBroken: true);
    await phone.quiet();
  }

  test('a removal asked because it did not open erases nothing if it opens '
      'now, or once looked for again', () async {
    final (phone, casa, primos) = await two();
    final index = await phone.stores.readIndex();
    final entry = index.entries.singleWhere((e) => e.localFamilyId == primos);
    for (final misnamed in [false, true]) {
      if (misnamed) {
        await phone.stores.index.publish(
          index.put(
            FamilyIndexEntry(
              localFamilyId: primos,
              root: entry.root,
              listId: 'another-list',
              alias: entry.alias,
              node: entry.node,
              syncId: entry.syncId,
            ),
          ),
        );
      }
      final before = lists(phone);
      await expectLater(
        removeUnopenable(phone, primos),
        throwsA(isA<GroupOpensAgain>()),
        reason: 'misnamed: $misnamed',
      );
      await phone.quiet();
      expect(lists(phone), before);
      expect(phone.openId, casa);
      expect((await phone.stores.readIndex()).entries, hasLength(2));
    }
  });

  test('a removal asked because it did not open goes on if it still does '
      'not', () async {
    final (phone, casa, primos) = await two();
    phone.secrets.values.remove(keyOf(primos));
    await removeUnopenable(phone, primos);
    expect(phone.openId, casa);
    expect((await phone.stores.readIndex()).entries, hasLength(1));
  });

  for (final how in ['check', 'switchTo']) {
    test('$how reads the keychain again for a group flagged as not '
        'opening', () async {
      final keychain = _Keychain();
      final (phone, _, primos) = await two(keychain: keychain);
      await keychain.forgetReads();
      keychain.silent.add(keyOf(primos));
      expect(await phone.actions.switchTo(primos), GroupResult.broken);
      await phone.quiet();
      // Ya contesta, pero la app tenía apuntado que no había nada.
      keychain.silent.clear();
      expect(
        how == 'check'
            ? await phone.actions.check(primos)
            : await phone.actions.switchTo(primos),
        GroupResult.done,
      );
      await phone.quiet();
      expect(brokenIn(phone, primos), isFalse);
    });
  }
}
