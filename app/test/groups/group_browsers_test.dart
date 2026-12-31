// Un navegador no es otro móvil: desde él no se puede volver a invitar a este.
// Al quitar un grupo se cuentan aparte, también en los grupos cerrados (ADR
// 0012).
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/family/application/family_providers.dart';
import 'package:regalos/features/family/data/family_index.dart';
import 'package:regalos/features/groups/application/group_live_state.dart';
import 'package:regalos/features/groups/application/groups_view_provider.dart';
import 'package:regalos/features/groups/presentation/group_plate.dart';
import 'package:regalos/features/groups/presentation/group_remove_dialogs.dart';
import 'package:regalos/features/groups/presentation/groups_view_data.dart';
import 'package:regalos/features/sync/application/family_device_rows.dart';
import 'package:regalos/features/sync/application/family_devices.dart';

import '../helpers/pump_app.dart';
import 'group_test_support.dart';

const FamilyDeviceRow _me = FamilyDeviceRow(deviceId: 'yo', isSelf: true);
const FamilyDeviceRow _web = FamilyDeviceRow(
  deviceId: 'web',
  isSelf: false,
  isWeb: true,
);
const FamilyDeviceRow _phone = FamilyDeviceRow(deviceId: 'otro', isSelf: false);

Future<FamilySeen> _seen(List<FamilyDeviceRow> rows) async {
  final container = ProviderContainer(
    overrides: [familyDeviceRowsProvider.overrideWith((ref) async => rows)],
  );
  addTearDown(container.dispose);
  final sub = container.listen(familyDeviceRowsProvider, (_, _) {});
  addTearDown(sub.close);
  await container.read(familyDeviceRowsProvider.future);
  return seenOf(container, unsent: false);
}

GroupRemovalCopy _copy(GroupSummary g) =>
    GroupRemovalCopy.of(es, groups(), g);

const GroupSummary _onlyBrowser = GroupSummary(
  id: 'casa',
  name: 'Casa',
  otherPhones: 0,
  otherDevices: 1,
);

void main() {
  test('lo que se apunta de un grupo cuenta los móviles aparte', () async {
    final web = await _seen(const [_me, _web]);
    expect(web.otherPhones, 0);
    expect(web.otherDevices, 1);
    final both = await _seen(const [_me, _web, _phone]);
    expect(both.otherPhones, 1);
    expect(both.otherDevices, 2);
  });

  test('lo apuntado por la 1.1.0 no dice cuántos eran móviles', () {
    expect(FamilySeen.fromJson({'otherDevices': 1})!.otherPhones, isNull);
    expect(FamilySeen.fromJson({'otherDevices': 0})!.otherPhones, 0);
    final saved = FamilySeen.fromJson({'otherDevices': 2, 'otherPhones': 1})!;
    expect(saved.otherPhones, 1);
    expect(FamilySeen.fromJson(saved.toJson()), saved);
  });

  test('sin código y sin más móviles: se pierde, y sus webs se desconectan', () {
    final c = _copy(_onlyBrowser);
    expect(c.warnings, [es.groupsRemoveLastPhone]);
    final said = c.paragraphs.join(' ');
    expect(said, isNot(contains('Los demás móviles')));
    expect(said, isNot(contains('invitarte')));
  });

  test('con código y sin más móviles: el código también deja de servir', () {
    const g = GroupSummary(
      id: 'casa',
      name: 'Casa',
      recovery: GroupRecoveryState.ready,
      otherPhones: 0,
      otherDevices: 1,
    );
    final c = _copy(g);
    expect(c.warnings, [es.groupsRemoveLastPhone]);
    expect(c.paragraphs, contains(es.groupsRemoveCodeStops));
  });

  test('con código y sin saber cuántos móviles hay, avisa antes', () {
    const g = GroupSummary(
      id: 'casa',
      name: 'Casa',
      recovery: GroupRecoveryState.ready,
      otherDevices: 1,
    );
    expect(_copy(g).warnings, [es.groupsRemoveMaybeLast]);
  });

  test('con otro móvil, la invitación sigue siendo el camino', () {
    const g = GroupSummary(
      id: 'casa',
      name: 'Casa',
      otherPhones: 1,
      otherDevices: 2,
    );
    expect(_copy(g).warnings, [es.groupsRemoveNoCodeOthers]);
  });

  test('uno que no se abre y solo tiene webs no ofrece otro móvil', () {
    const g = GroupSummary(
      id: 'casa',
      name: 'Casa',
      sync: GroupSyncState.cannotOpen,
      otherPhones: 0,
      otherDevices: 1,
    );
    final c = _copy(g);
    expect(c.warnings, [es.groupsRemoveNoCodeUnknown]);
    expect(c.paragraphs, contains(es.groupsLocalOnlyAccessNoCode));
  });

  Future<void> plate(WidgetTester tester, GroupSummary open) async {
    await pumpThemed(
      tester,
      ProviderScope(
        overrides: [
          hasSeveralGroupsProvider.overrideWithValue(true),
          recipientsProvider.overrideWithValue(const []),
          groupsViewProvider.overrideWithValue(
            GroupsViewData(openId: 'casa', groups: [open, girona]),
          ),
        ],
        child: const GroupPlate(verb: 'Vas a dar acceso a'),
      ),
    );
  }

  testWidgets('la placa no cuenta un navegador como móvil', (tester) async {
    await plate(tester, _onlyBrowser);
    expect(find.text('1 móvil y 1 navegador con acceso'), findsOneWidget);
    expect(find.textContaining('2 móviles'), findsNothing);
  });

  testWidgets('la placa sin navegadores, como siempre', (tester) async {
    await plate(tester, home);
    expect(find.text('Ya tienen acceso 3 móviles'), findsOneWidget);
  });
}
