import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/motion/success_mark.dart';
import 'package:regalos/features/groups/presentation/group_selector.dart';
import 'package:regalos/features/groups/presentation/group_settings_rows.dart';
import 'package:regalos/features/groups/presentation/groups_view_data.dart';

import '../helpers/fonts.dart';
import 'group_test_support.dart';

const Key _dot = ValueKey<String>('groups-pending-dot');

Future<List<GroupSelectorChoice>> _pump(
  WidgetTester tester,
  GroupsViewData data, {
  bool reduce = false,
  Size size = const Size(390, 844),
}) async {
  final choices = <GroupSelectorChoice>[];
  await pumpHost(
    tester,
    reduce: reduce,
    size: size,
    child: Align(
      alignment: Alignment.topLeft,
      child: GroupSelector(data: data, onChoice: choices.add),
    ),
  );
  return choices;
}

Future<void> _open(WidgetTester tester) async {
  await tester.tap(_button);
  await tester.pumpAndSettle();
}

/// La zona tocable del nombre.
final Finder _button = find.descendant(
  of: find.byType(GroupNameButton),
  matching: find.byType(InkWell),
);

Finder _row(String id) => find.byKey(ValueKey<String>('groups-row-$id'));

void main() {
  setUpAll(loadInter);

  testWidgets('con un solo grupo no se ve nada salvo «Añadir»', (tester) async {
    final data = groups(1);
    await pumpHost(
      tester,
      child: Column(
        children: [
          GroupSelector(data: data, onChoice: (_) {}),
          GroupNameLabel(data: data),
          GroupPendingNote(data: data),
          GroupSettingsOpenRow(data: data, onSwitch: (_) {}),
          GroupSettingsManageRow(data: data, onManage: () {}),
          GroupSettingsAddRow(data: data, onAdd: () {}),
        ],
      ),
    );
    expect(find.text('Casa'), findsNothing);
    expect(find.text(es.groupsAddTitle), findsOneWidget);
    expect(find.text(es.groupsSettingsAddHint), findsOneWidget);
  });

  testWidgets('cerrado: nombre, punto y lo que lee el lector', (tester) async {
    final handle = tester.ensureSemantics();
    await _pump(tester, groups());
    expect(find.text('Casa'), findsOneWidget);
    expect(find.byKey(_dot), findsNothing);
    expect(find.bySemanticsLabel(es.groupsButtonLabel('Casa')), findsOneWidget);
    expect(tester.getSize(_button).height, greaterThanOrEqualTo(48));

    await _pump(tester, groups(2, 'girona'));
    await tester.pumpAndSettle();
    expect(find.byKey(_dot), findsOneWidget);
    expect(
      find.bySemanticsLabel(es.groupsButtonPendingLabel('Familia de Girona')),
      findsOneWidget,
    );
    handle.dispose();
  });

  testWidgets('abierto: la lista dice el estado de cada uno', (tester) async {
    final handle = tester.ensureSemantics();
    await _pump(tester, groups(3));
    await _open(tester);
    expect(find.text(es.groupsSheetTitle), findsOneWidget);
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.text(es.groupsStatusUpToDate), findsOneWidget);
    expect(find.text(es.groupsStatusPending), findsOneWidget);
    expect(find.text(es.groupsStatusBroken), findsOneWidget);
    expect(find.text(es.groupsCodeMissing), findsOneWidget);
    expect(find.byType(DrawnCheck), findsOneWidget);
    expect(
      tester.getSemantics(_row('casa')),
      isSemantics(
        label: 'Casa. Al día. Código preparado',
        isButton: true,
        isChecked: true,
        isInMutuallyExclusiveGroup: true,
      ),
    );
    handle.dispose();
  });

  testWidgets('elegir otro: se ve el visto y luego cierra', (tester) async {
    final choices = await _pump(tester, groups());
    await _open(tester);
    await tester.tap(_row('girona'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(choices, isEmpty);
    expect(find.text(es.groupsSheetTitle), findsOneWidget);
    await tester.pumpAndSettle(GroupSelectorContent.checkPause);
    expect(choices, [const SwitchGroupChoice('girona')]);
    expect(find.text(es.groupsSheetTitle), findsNothing);
  });

  testWidgets('con «Reducir movimiento» cambia sin esperar', (tester) async {
    final choices = await _pump(tester, groups(), reduce: true);
    await _open(tester);
    await tester.tap(_row('girona'));
    await tester.pump();
    expect(choices, [const SwitchGroupChoice('girona')]);
  });

  testWidgets('tocar el abierto solo cierra', (tester) async {
    final choices = await _pump(tester, groups());
    await _open(tester);
    await tester.tap(_row('casa'));
    await tester.pumpAndSettle();
    expect(choices, isEmpty);
    expect(find.text(es.groupsSheetTitle), findsNothing);
  });

  testWidgets('cerrar mientras se dibuja el visto no cambia nada', (
    tester,
  ) async {
    final choices = await _pump(tester, groups());
    await _open(tester);
    await tester.tap(_row('girona'));
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle(GroupSelectorContent.checkPause);
    expect(choices, isEmpty);
    expect(find.byType(GroupNameButton), findsOneWidget);
  });

  testWidgets('las acciones devuelven lo suyo', (tester) async {
    for (final (label, choice) in <(String, GroupSelectorChoice)>[
      (es.groupsCreate, const CreateGroupChoice()),
      (es.groupsJoin, const JoinGroupChoice()),
      (es.groupsManage, const ManageGroupsChoice()),
    ]) {
      final choices = await _pump(tester, groups());
      await _open(tester);
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(choices.single.runtimeType, choice.runtimeType);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('con cuatro, crear y unirse quedan apagados', (tester) async {
    final choices = await _pump(tester, groups(4), size: const Size(390, 900));
    await _open(tester);
    expect(find.text(es.groupsLimitHint(4)), findsOneWidget);
    await tester.tap(find.text(es.groupsCreate), warnIfMissed: false);
    await tester.tap(find.text(es.groupsJoin), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(choices, isEmpty);
    expect(find.text(es.groupsSheetTitle), findsOneWidget);
  });

  testWidgets('en tablet es un desplegable bajo el nombre', (tester) async {
    final choices = await _pump(tester, groups(), size: const Size(800, 1280));
    await _open(tester);
    expect(find.byType(BottomSheet), findsNothing);
    final panel = tester.getRect(find.byKey(kGroupPanelKey));
    final button = tester.getRect(_button);
    expect(panel.width, kGroupPanelWidth);
    expect(panel.top, greaterThanOrEqualTo(button.bottom));
    expect(panel.left, button.left);

    // Escape lo cierra sin elegir.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(kGroupPanelKey), findsNothing);
    expect(choices, isEmpty);

    // Y tocar fuera, también.
    await _open(tester);
    await tester.tapAt(const Offset(700, 1200));
    await tester.pumpAndSettle();
    expect(find.byKey(kGroupPanelKey), findsNothing);
  });

  testWidgets('con teclado se abre y se elige', (tester) async {
    final choices = await _pump(tester, groups(), size: const Size(1280, 800));
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byKey(kGroupPanelKey), findsOneWidget);
    // El foco entra en el grupo abierto; el siguiente es el otro.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle(GroupSelectorContent.checkPause);
    expect(choices, [const SwitchGroupChoice('girona')]);
  });

  testWidgets('la etiqueta fija no se toca', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpHost(tester, child: GroupNameLabel(data: groups()));
    expect(find.byType(InkWell), findsNothing);
    expect(
      find.bySemanticsLabel(es.groupsNameLabelSemantics('Casa')),
      findsOneWidget,
    );
    handle.dispose();
  });

  testWidgets('la nota de pendientes, solo si los hay', (tester) async {
    await pumpHost(tester, child: GroupPendingNote(data: groups()));
    expect(find.textContaining(es.groupsPendingNoteTitle), findsNothing);
    await pumpHost(tester, child: GroupPendingNote(data: groups(2, 'girona')));
    expect(find.textContaining(es.groupsPendingNoteTitle), findsOneWidget);
  });

  testWidgets('en Ajustes: el abierto, «Cambiar» y cuántos hay', (
    tester,
  ) async {
    var switched = 0;
    var managed = 0;
    await pumpHost(
      tester,
      child: Column(
        children: [
          GroupSettingsOpenRow(data: groups(), onSwitch: (_) => switched++),
          GroupSettingsAddRow(data: groups(), onAdd: () {}),
          GroupSettingsManageRow(data: groups(), onManage: () => managed++),
        ],
      ),
    );
    expect(find.text('Grupo abierto · al día'), findsOneWidget);
    expect(find.text(es.groupsAddTitle), findsNothing);
    expect(find.text('2'), findsOneWidget);
    await tester.tap(find.text(es.groupsSettingsSwitch));
    await tester.tap(find.text(es.groupsManageTitle));
    expect((switched, managed), (1, 1));
  });
}
