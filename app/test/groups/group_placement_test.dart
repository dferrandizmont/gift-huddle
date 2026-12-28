// Dónde y cómo se ve el nombre del grupo, y las filas que lo llevan.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/layout/pane_scope.dart';
import 'package:regalos/features/groups/application/groups_view_provider.dart';
import 'package:regalos/features/groups/presentation/group_flows.dart';
import 'package:regalos/features/groups/presentation/group_manage_screens.dart';
import 'package:regalos/features/groups/presentation/group_selector.dart';
import 'package:regalos/features/groups/presentation/group_widgets.dart';
import 'package:regalos/features/groups/presentation/groups_view_data.dart';

import '../helpers/fonts.dart';
import 'group_test_support.dart';

const String _long = 'Familia de Girona y Olot';

GroupsViewData _named(String name) => GroupsViewData(
  openId: 'casa',
  groups: [
    GroupSummary(id: 'casa', name: name),
    girona,
  ],
);

Future<void> _pumpLabel(
  WidgetTester tester,
  GroupsViewData data, {
  PaneRole role = PaneRole.single,
  double textScale = 1,
  Size size = const Size(390, 844),
}) => pumpHost(
  tester,
  size: size,
  textScale: textScale,
  child: ProviderScope(
    overrides: [
      hasSeveralGroupsProvider.overrideWithValue(true),
      groupsViewProvider.overrideWithValue(data),
    ],
    child: PaneScope(
      role: role,
      child: const Align(
        alignment: Alignment.topLeft,
        child: WithGroupName(child: SizedBox(height: 20)),
      ),
    ),
  ),
);

void main() {
  setUpAll(loadInter);

  testWidgets(
    'el nombre largo usa el sitio que hay, también con letra grande',
    (tester) async {
      await _pumpLabel(
        tester,
        _named(_long),
        textScale: 2,
        size: const Size(600, 900),
      );
      final name = tester.renderObject<RenderParagraph>(find.text(_long));
      expect(name.didExceedMaxLines, isFalse);
    },
  );

  testWidgets('la marca va a 16 del borde, como los títulos', (tester) async {
    await _pumpLabel(tester, _named('Casa'));
    expect(tester.getTopLeft(find.byType(GroupMark)).dx, 16);
  });

  testWidgets('en el panel de detalle no se repite: ya está en la lista', (
    tester,
  ) async {
    await _pumpLabel(tester, _named('Casa'), role: PaneRole.detail);
    expect(find.byType(GroupNameLabel), findsNothing);
    await _pumpLabel(tester, _named('Casa'));
    expect(find.byType(GroupNameLabel), findsOneWidget);
  });

  testWidgets('en la ficha, el nombre va debajo de «Cambiar nombre»', (
    tester,
  ) async {
    await pumpHost(
      tester,
      size: const Size(360, 780),
      textScale: 1.3,
      child: GroupDetailScreen(
        data: _named(_long),
        groupId: 'casa',
        onBack: () {},
        onRename: () {},
        onSwitch: () {},
        onRemove: () {},
        onSeeProblem: () {},
      ),
    );
    await tester.pumpAndSettle();
    final title = find.text(es.groupsRenameTitle);
    final value = find.descendant(
      of: find.ancestor(of: title, matching: find.byType(Row)).first,
      matching: find.text(_long),
    );
    expect(
      tester.getTopLeft(value).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(title).dy),
    );
  });
}
