import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/groups/presentation/group_add_sheet.dart';
import 'package:regalos/features/groups/presentation/group_import_sheet.dart';
import 'package:regalos/features/groups/presentation/group_manage_screens.dart';
import 'package:regalos/features/groups/presentation/group_name_sheet.dart';
import 'package:regalos/features/groups/presentation/group_remove_dialogs.dart';
import 'package:regalos/features/groups/presentation/group_switching_view.dart';
import 'package:regalos/features/groups/presentation/groups_view_data.dart';

import '../helpers/fonts.dart';
import 'group_test_support.dart';

const Key _submit = ValueKey<String>('groups-name-submit');
const Key _newName = ValueKey<String>('groups-new-name');
const Key _selfName = ValueKey<String>('groups-self-name');
const Key _currentName = ValueKey<String>('groups-current-name');
const Key _importConfirm = ValueKey<String>('groups-import-confirm');

/// Abre con [open] y devuelve por dónde llega el resultado.
Future<List<T>> _show<T>(WidgetTester tester, Future<T> Function() open) async {
  final results = <T>[];
  open().then(results.add);
  await tester.pumpAndSettle();
  return results;
}

bool _enabled(WidgetTester tester, Key key) =>
    tester.widget<FilledButton>(find.byKey(key)).onPressed != null;

void main() {
  setUpAll(loadInter);

  group('poner nombre', () {
    testWidgets('al pasar de uno a dos se nombran los dos', (tester) async {
      await pumpHost(tester);
      final results = await _show(
        tester,
        () => showGroupNamingSheet(appContext, groups(1)),
      );
      expect(find.text(es.groupsNameBothTitle), findsOneWidget);
      expect(find.byKey(_currentName), findsOneWidget);
      expect(_enabled(tester, _submit), isFalse);
      expect(find.text(es.groupsCreateButton), findsOneWidget);

      await tester.enterText(find.byKey(_newName), '  Los   primos ');
      await tester.pump();
      expect(find.text(es.groupsCreateNamed('Los primos')), findsOneWidget);
      // Sin decir quién eres no se crea.
      expect(_enabled(tester, _submit), isFalse);
      await tester.enterText(find.byKey(_selfName), ' Leo ');
      await tester.pump();
      await tester.tap(find.byKey(_submit));
      await tester.pumpAndSettle();
      expect(results, [
        const GroupNames(
          newName: 'Los primos',
          currentName: 'Casa',
          selfName: 'Leo',
        ),
      ]);
    });

    testWidgets('propone tu nombre y deja cancelar sin crear nada', (
      tester,
    ) async {
      await pumpHost(tester);
      final results = await _show(
        tester,
        () => showGroupNamingSheet(appContext, groups(), selfName: 'Nora'),
      );
      expect(
        tester.widget<TextField>(find.byKey(_selfName)).controller!.text,
        'Nora',
      );
      await tester.enterText(find.byKey(_newName), 'Vecinos');
      await tester.pump();
      await tester.ensureVisible(find.text(es.actionCancel));
      await tester.pumpAndSettle();
      await tester.tap(find.text(es.actionCancel));
      await tester.pumpAndSettle();
      expect(find.byType(GroupNamingForm), findsNothing);
      expect(results, [null]);
    });

    testWidgets('con varios, solo el nuevo, y no se repite', (tester) async {
      await pumpHost(tester);
      final results = await _show(
        tester,
        () => showGroupNamingSheet(appContext, groups()),
      );
      expect(find.byKey(_currentName), findsNothing);
      await tester.enterText(find.byKey(_newName), 'casa');
      await tester.pump();
      expect(find.text(es.groupsNameTaken), findsOneWidget);
      expect(_enabled(tester, _submit), isFalse);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(results, isEmpty);

      await tester.enterText(find.byKey(_newName), 'Vecinos');
      await tester.enterText(find.byKey(_selfName), 'Leo');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(results, [const GroupNames(newName: 'Vecinos', selfName: 'Leo')]);
    });

    testWidgets('las sugerencias rellenan el campo', (tester) async {
      await pumpHost(tester);
      await _show(tester, () => showGroupNamingSheet(appContext, groups()));
      await tester.tap(find.text(es.groupsSuggestionFriends));
      await tester.pump();
      expect(
        find.text(es.groupsCreateNamed(es.groupsSuggestionFriends)),
        findsOneWidget,
      );
    });

    testWidgets('no deja pasar de 24 letras', (tester) async {
      await pumpHost(tester);
      await _show(tester, () => showGroupNamingSheet(appContext, groups()));
      await tester.enterText(find.byKey(_newName), 'a' * 40);
      await tester.pump();
      expect(find.text('a' * kGroupNameMaxLength), findsWidgets);
      expect(find.text('a' * 40), findsNothing);
    });

    testWidgets('al unirse, «Guardar y abrir»', (tester) async {
      await pumpHost(tester);
      await _show(
        tester,
        () => showGroupNamingSheet(
          appContext,
          groups(1),
          mode: GroupNamingMode.joined,
        ),
      );
      expect(find.text(es.groupsJoinedTitle), findsOneWidget);
      expect(find.text(es.groupsSaveAndOpen), findsOneWidget);
      // Al unirse, quién eres lo pregunta la unión, no esta hoja.
      expect(find.byKey(_selfName), findsNothing);
    });

    testWidgets('renombrar: otro nombre, el mismo y uno repetido', (
      tester,
    ) async {
      await pumpHost(tester);
      var results = await _show(
        tester,
        () => showGroupRenameSheet(appContext, groups(), girona),
      );
      await tester.enterText(find.byType(TextField), 'Casa');
      await tester.pump();
      expect(find.text(es.groupsNameTaken), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Los de Girona');
      await tester.pump();
      await tester.tap(find.text(es.actionSave));
      await tester.pumpAndSettle();
      expect(results, ['Los de Girona']);

      results = await _show(
        tester,
        () => showGroupRenameSheet(appContext, groups(), girona),
      );
      await tester.tap(find.text(es.actionSave));
      await tester.pumpAndSettle();
      expect(results, [null]);
    });
  });

  group('añadir', () {
    testWidgets('dos puertas', (tester) async {
      await pumpHost(tester);
      final results = await _show(
        tester,
        () => showGroupAddSheet(appContext, groups(1)),
      );
      await tester.tap(find.text(es.groupsCreateEmpty));
      await tester.pumpAndSettle();
      expect(results, [GroupAddChoice.create]);
    });

    testWidgets('con cuatro, el límite y la salida', (tester) async {
      await pumpHost(tester);
      final results = await _show(
        tester,
        () => showGroupAddSheet(appContext, groups(4)),
      );
      expect(find.text(es.groupsLimitTitle(4)), findsOneWidget);
      expect(find.text(es.groupsCreateEmpty), findsNothing);
      await tester.tap(find.text(es.groupsManage));
      await tester.pumpAndSettle();
      expect(results, [GroupAddChoice.manage]);
    });
  });

  group('importar', () {
    testWidgets('un solo destino: viene elegido y se confirma', (tester) async {
      await pumpHost(tester);
      final results = await _show(
        tester,
        () => showGroupImportSheet(
          appContext,
          groups(),
          acceptingIds: {'girona'},
        ),
      );
      expect(find.text(es.groupsImportWrongGroup), findsOneWidget);
      // No es el abierto: se dice.
      expect(
        find.text(es.groupsImportNotOpen('Familia de Girona')),
        findsOneWidget,
      );
      expect(results, isEmpty);
      await tester.tap(find.byKey(_importConfirm));
      await tester.pumpAndSettle();
      expect(results, ['girona']);
    });

    testWidgets('varios destinos: hay que elegir', (tester) async {
      await pumpHost(tester);
      final results = await _show(
        tester,
        () => showGroupImportSheet(
          appContext,
          groups(),
          acceptingIds: {'casa', 'girona'},
        ),
      );
      expect(_enabled(tester, _importConfirm), isFalse);
      await tester.tap(
        find.byKey(const ValueKey<String>('groups-import-casa')),
      );
      await tester.pumpAndSettle();
      expect(find.text(es.groupsImportConfirm('Casa')), findsOneWidget);
      await tester.tap(find.byKey(_importConfirm));
      await tester.pumpAndSettle();
      expect(results, ['casa']);
    });

    testWidgets('sin destino no se añade nada', (tester) async {
      await pumpHost(tester);
      final results = await _show(
        tester,
        () => showGroupImportSheet(appContext, groups(), acceptingIds: {}),
      );
      expect(find.text(es.groupsImportNoneTitle), findsOneWidget);
      expect(find.byKey(_importConfirm), findsNothing);
      await tester.tap(find.text(es.actionClose));
      await tester.pumpAndSettle();
      expect(results, [null]);
    });
  });

  group('quitar', () {
    testWidgets('cancelar tiene el foco y no quita', (tester) async {
      await pumpHost(tester);
      final results = await _show(
        tester,
        () => showGroupRemoveDialog(appContext, groups(), girona),
      );
      expect(
        find.text(es.groupsRemoveTitle('Familia de Girona')),
        findsOneWidget,
      );
      expect(find.text(es.groupsRemoveNoCodeOthers), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(results, [false]);
    });

    testWidgets('confirmar quita; tocar fuera, no', (tester) async {
      await pumpHost(tester);
      var results = await _show(
        tester,
        () => showGroupRemoveDialog(appContext, groups(), girona),
      );
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(results, [false]);

      results = await _show(
        tester,
        () => showGroupRemoveDialog(appContext, groups(), girona),
      );
      final confirm = find.text(es.groupsRemoveConfirm('Familia de Girona'));
      await tester.ensureVisible(confirm);
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(results, [true]);
    });

    testWidgets('sin red: reintentar o quitar solo aquí', (tester) async {
      await pumpHost(tester);
      var results = await _show(
        tester,
        () => showGroupRemoveOfflineDialog(appContext, girona),
      );
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(results, [GroupOfflineChoice.retryLater]);

      results = await _show(
        tester,
        () => showGroupRemoveOfflineDialog(appContext, girona),
      );
      await tester.tap(find.text(es.groupsOfflineLocal));
      await tester.pumpAndSettle();
      expect(results, [GroupOfflineChoice.removeHereOnly]);
    });

    testWidgets('quitar solo aquí pide una segunda confirmación', (
      tester,
    ) async {
      await pumpHost(tester);
      final results = await _show(
        tester,
        () => showGroupRemoveHereOnlyDialog(appContext, girona),
      );
      expect(find.text(es.groupsLocalOnlyAccessNoCode), findsOneWidget);
      await tester.tap(find.text(es.groupsLocalOnlyConfirm));
      await tester.pumpAndSettle();
      expect(results, [true]);
    });
  });

  group('gestionar', () {
    testWidgets('abre la ficha y, con cuatro, no deja añadir', (tester) async {
      final opened = <String>[];
      await pumpHost(
        tester,
        child: GroupsManageScreen(
          data: groups(4),
          onBack: () {},
          onOpenDetail: opened.add,
          onAdd: () => opened.add('add'),
        ),
      );
      expect(find.text('Abierto · al día'), findsOneWidget);
      expect(find.text(es.groupsLimitHint(4)), findsOneWidget);
      await tester.tap(find.text('Familia de Girona'));
      await tester.tap(find.text(es.groupsAddTitle), warnIfMissed: false);
      expect(opened, ['girona']);
    });

    testWidgets('la ficha separa renombrar, abrir, parar y quitar', (
      tester,
    ) async {
      final taps = <String>[];
      await pumpHost(
        tester,
        child: GroupDetailScreen(
          data: groups(),
          groupId: 'girona',
          onBack: () => taps.add('back'),
          onRename: () => taps.add('rename'),
          onSwitch: () => taps.add('switch'),
          onStopSync: () => taps.add('stop'),
          onRemove: () => taps.add('remove'),
          onSeeProblem: () {},
        ),
      );
      for (final label in [
        es.groupsRenameTitle,
        es.groupsOpenThis,
        es.groupsStopSync,
        es.groupsRemoveRow,
      ]) {
        await tester.tap(find.text(label));
      }
      expect(taps, ['rename', 'switch', 'stop', 'remove']);
    });

    testWidgets('con un solo grupo no se ofrece quitarlo', (tester) async {
      await pumpHost(
        tester,
        child: GroupDetailScreen(
          data: groups(1),
          groupId: 'casa',
          onBack: () {},
          onRename: () {},
          onSwitch: () {},
          onRemove: () {},
          onSeeProblem: () {},
        ),
      );
      expect(find.text(es.groupsRemoveRow), findsNothing);
      expect(find.text(es.groupsOpenThis), findsNothing);
      expect(find.text(es.groupsStopSync), findsNothing);
    });
  });

  group('cambiando', () {
    Widget view({GroupSwitchStep step = GroupSwitchStep.sending}) =>
        GroupSwitchingView(
          name: 'Familia de Girona',
          leavingName: 'Casa',
          step: step,
        );

    testWidgets('solo nombres, se anuncia y atrás no sale', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpHost(tester, child: view());
      await tester.pump(const Duration(milliseconds: 500));
      final title = es.groupsSwitchingTitle('Familia de Girona');
      final detail = es.groupsSwitchingSending('Casa');
      expect(find.text(title), findsOneWidget);
      expect(
        tester.getSemantics(find.text(title)),
        isSemantics(label: '$title. $detail', isLiveRegion: true),
      );
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text(title), findsOneWidget);
      handle.dispose();
    });

    testWidgets('con «Reducir movimiento» no se mueve nada', (tester) async {
      await pumpHost(tester, child: view(), reduce: true);
      await tester.pumpAndSettle();
      expect(find.byType(LinearProgressIndicator), findsNothing);
    });

    testWidgets('sin grupo que dejar, solo dice que abre', (tester) async {
      await pumpHost(
        tester,
        child: const GroupSwitchingView(
          name: 'Casa',
          step: GroupSwitchStep.saving,
        ),
      );
      expect(find.text(es.groupsSwitchingWait), findsOneWidget);
    });
  });
}
