// ADR 0012, phase D: with several groups, a keychain that answers «nothing» to
// any single read never costs one of them. Both were recovered or joined long
// ago, so each lives in what was once a temporary workspace, still marked as
// such: the worst case for whoever sweeps or adopts leftovers.
import 'dart:convert';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/phone_state.dart';
import 'package:regalos/features/family/data/family_index.dart';
import 'package:regalos/features/family/data/family_index_migration.dart';
import 'package:regalos/features/family/data/family_manifest.dart';
import 'package:regalos/features/family/data/generation_storage.dart';

import '../helpers/groups_harness.dart';
import '../helpers/inherited_phone.dart';
import '../helpers/phone_harness.dart';

const _second = 'DDDDDDDDDDDDDDDDDDDDDA';
const _secondList = 'EEEEEEEEEEEEEEEEEEEEEA';
const _root = 'families.$_second.';
final _now = DateTime.utc(2026, 12, 23);

/// What a group cannot lose, and what says where it lives.
const _vital = [
  'family.identity',
  'family.key',
  'family.localKey',
  'family.doc',
  generationDirectoryKey,
  legacyFamilyNamespaceKey,
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<InheritedPhone> seed(
    InheritedLayout first,
    InheritedLayout second, {
    required bool secondOpen,
  }) async {
    final stores = await inheritedPhone(first, v1016: true);
    final phone = PhoneHarness(stores: stores);
    await phone.start();
    await phone.kill();
    final other = await inheritedPhone(
      second,
      v1016: true,
      listId: _secondList,
    );
    bool ofFamily(String name) =>
        name.startsWith('family.') || name.startsWith('generation.');
    for (final MapEntry(:key, :value) in other.secrets.values.entries) {
      if (ofFamily(key)) stores.secrets.values['$_root$key'] = value;
    }
    for (final MapEntry(:key, :value) in other.files.files.entries) {
      if (ofFamily(key)) stores.files.files['$_root$key'] = value;
    }
    final root = stores.scoped(_second);
    await writeFamilyManifest(
      root.secrets,
      root.files,
      FamilyManifest.of(
        localFamilyId: _second,
        listId: _secondList,
        alias: 'Primos',
      ),
    );
    final index = await stores.readIndex();
    final casa = index.entries.single.withAlias('Casa');
    await stores.index.publish(
      index
          .put(casa)
          .put(
            const FamilyIndexEntry(
              localFamilyId: _second,
              root: _root,
              listId: _secondList,
              alias: 'Primos',
              node: kInheritedNode,
              syncId: null,
            ),
          )
          .select(secondOpen ? _second : casa.localFamilyId),
    );
    final age = Uint8List.fromList(
      utf8.encode(
        '${_now.subtract(const Duration(days: 31)).millisecondsSinceEpoch}',
      ),
    );
    for (final prefix in ['', _root]) {
      stores.files.files['${prefix}generation.$kWorkspaceId.'
              '$recoveryWorkspaceAgeFile'] =
          age;
    }
    return stores;
  }

  InheritedPhone copyOf(InheritedPhone stores) => InheritedPhone()
    ..secrets.values.addAll(stores.secrets.values)
    ..files.files.addAll(stores.files.files);

  Map<String, String> vital(PhoneHarness phone) =>
      phone.bytes(where: (name) => _vital.any(name.endsWith));

  for (final (first, second, secondOpen) in [
    (InheritedLayout.restored, InheritedLayout.namespace, false),
    (InheritedLayout.namespace, InheritedLayout.restored, true),
  ]) {
    test('${first.name} and ${second.name}: no read that answers nothing '
        'sweeps or replaces a group', () async {
      await withClock(Clock.fixed(_now), () async {
        final stores = await seed(first, second, secondOpen: secondOpen);
        var cases = 0;
        for (var n = 0; ; n++) {
          final phone = PhoneHarness(stores: copyOf(stores));
          final before = vital(phone);
          expect(before.length, greaterThanOrEqualTo(10));
          var reads = 0;
          String? unanswered;
          phone.secrets.fault = (operation, name) {
            phone.secrets.silent.clear();
            if (operation == 'read' && reads++ == n) {
              unanswered = name;
              phone.secrets.silent.add(name);
            }
          };
          await phone.start();
          if (phone.state.stage == PhoneStage.open) {
            await phone.quiet();
            final other = phone.told.groups
                .where((group) => group.id != phone.told.openId)
                .firstOrNull;
            if (other != null) await phone.actions.switchTo(other.id);
            await phone.quiet();
          }
          await phone.kill();
          phone.secrets.fault = null;
          phone.secrets.silent.clear();
          if (unanswered == null) break;
          cases++;
          final reason = 'read $n: $unanswered';
          expect(vital(phone), before, reason: reason);

          // And with the keychain back, both are there.
          await phone.start();
          expect(phone.state.stage, PhoneStage.open, reason: reason);
          final lists = <String?>{phone.opened.identity?.listId};
          for (final group in phone.told.groups) {
            await phone.actions.switchTo(group.id);
            expect(
              jsonEncode(phone.opened.doc.toJson()),
              contains('Aritz'),
              reason: reason,
            );
            lists.add(phone.opened.identity?.listId);
          }
          expect(lists, {kInheritedList, _secondList}, reason: reason);
          await phone.kill();
        }
        expect(cases, greaterThan(80));
        // ignore: avoid_print
        print('$cases reads');
      });
    }, timeout: const Timeout(Duration(minutes: 8)));
  }
}
