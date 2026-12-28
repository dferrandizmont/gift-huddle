import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/groups/presentation/group_remove_dialogs.dart';
import 'package:regalos/features/groups/presentation/group_widgets.dart';
import 'package:regalos/features/groups/presentation/groups_view_data.dart';

import 'group_test_support.dart';

void main() {
  group('la vista', () {
    test('con un solo grupo no hay selector', () {
      expect(groups(1).hasSeveral, isFalse);
      expect(groups(2).hasSeveral, isTrue);
    });

    test('caben cuatro, contando las plazas reservadas', () {
      expect(groups(2).isFull, isFalse);
      expect(groups(4).isFull, isTrue);
      final reserved = GroupsViewData(
        groups: const [home, girona],
        openId: 'casa',
        reservedSlots: 2,
      );
      expect(reserved.isFull, isTrue);
    });

    test('el orden es el de alta aunque se abra otro', () {
      final view = groups(4, 'girona');
      expect(view.open, girona);
      expect(view.groups.first, home);
    });

    test('la lista no se puede cambiar desde fuera', () {
      expect(() => groups().groups.add(home), throwsUnsupportedError);
    });

    test('nombres: en blanco, repetido y normalizado', () {
      expect(groupNameProblem('   ', ['Casa']), GroupNameProblem.empty);
      expect(groupNameProblem(' casa ', ['Casa']), GroupNameProblem.taken);
      expect(
        groupNameProblem('Familia  de   girona', ['Familia de Girona']),
        GroupNameProblem.taken,
      );
      expect(groupNameProblem('Amigos', ['Casa']), isNull);
      expect(normalizeGroupName('  Los   primos '), 'Los primos');
    });

    test('las iniciales distinguen «Casa» de «Casa de la Abuela»', () {
      expect(groupInitials('Casa'), 'C');
      expect(groupInitials('Casa de la Abuela'), 'CA');
      expect(groupInitials('Familia de Girona'), 'FG');
      expect(groupInitials('de la'), 'D');
      expect(groupInitials(''), '?');
    });
  });

  group('el estado', () {
    List<String> lines(GroupSummary g, {bool open = false}) => [
      for (final l in groupStatusLines(es, g, isOpen: open)) l.text,
    ];

    test('de un grupo cerrado no se dice «Al día»', () {
      expect(lines(home), ['Código preparado']);
      expect(lines(home, open: true), ['Al día', 'Código preparado']);
    });

    test('pendiente y sin código', () {
      expect(lines(girona), [
        'Cambios sin enviar',
        'Sin código de recuperación',
      ]);
    });

    test('si no se abre, solo eso', () {
      expect(lines(broken), ['No se puede abrir']);
    });

    test('una copia transferida no habla del código', () {
      const moved = GroupSummary(
        id: 'x',
        name: 'X',
        recovery: GroupRecoveryState.transferred,
      );
      expect(lines(moved), ['Pasado a otro móvil. Solo lectura']);
    });

    test('un código que pide atención va en aviso', () {
      const g = GroupSummary(
        id: 'x',
        name: 'X',
        recovery: GroupRecoveryState.needsAttention,
      );
      final line = groupCodeLine(es, g)!;
      expect(line.tone, GroupStatusTone.bad);
      expect(line.text, 'Revisa el código de recuperación');
    });
  });

  group('lo que dice «Quitar»', () {
    GroupRemovalCopy copy(GroupSummary g, [GroupsViewData? data]) =>
        GroupRemovalCopy.of(es, data ?? groups(), g);

    test('con otro grupo, lo nombra: no cambia', () {
      expect(copy(girona).paragraphs.first, contains('«Casa» y el PIN'));
      expect(
        copy(girona, groups(4)).paragraphs.first,
        contains('Los demás grupos y el PIN no cambian'),
      );
    });

    test('con código, avisa de que deja de servir', () {
      expect(copy(home).paragraphs.join(' '), contains('dejará de servir'));
      expect(copy(home).warnings, isEmpty);
    });

    test('sin código y con otros móviles', () {
      final c = copy(girona);
      expect(c.paragraphs.join(' '), isNot(contains('dejará de servir')));
      expect(c.warnings, [es.groupsRemoveNoCodeOthers, es.groupsRemovePending]);
    });

    test('sin código y sin saber si hay más móviles', () {
      const g = GroupSummary(id: 'casa', name: 'Casa');
      expect(copy(g).warnings, [es.groupsRemoveNoCodeUnknown]);
    });

    test('sin código y solo en este móvil: se pierde para siempre', () {
      const g = GroupSummary(id: 'casa', name: 'Casa', otherDevices: 0);
      final c = copy(g);
      expect(c.warnings, [es.groupsRemoveNoCodeOnly]);
      expect(c.paragraphs.join(' '), isNot(contains('Los demás móviles')));
    });

    test('solo en este móvil con código: no hay otra copia', () {
      final c = copy(alone, groups(4));
      expect(c.paragraphs, contains(es.groupsRemoveOnlyHere));
      expect(c.paragraphs, contains(es.groupsRemoveCodeStops));
      expect(c.warnings, isEmpty);
    });

    test('uno que nunca se conectó cuenta como solo aquí', () {
      const g = GroupSummary(
        id: 'casa',
        name: 'Casa',
        sync: GroupSyncState.localOnly,
      );
      expect(copy(g).warnings, [es.groupsRemoveNoCodeOnly]);
    });

    test('uno que no se abre no promete cortar ningún acceso', () {
      final said = copy(broken, groups(4)).paragraphs.join(' ');
      expect(said, isNot(contains(es.groupsRemoveCodeStops)));
      expect(said, isNot(contains(es.groupsRemoveAccess)));
      expect(said, contains(es.groupsLocalOnlyAccessNoCode));
    });

    test('una copia transferida no pierde acceso ni código', () {
      const g = GroupSummary(
        id: 'casa',
        name: 'Casa',
        recovery: GroupRecoveryState.transferred,
      );
      final c = copy(g);
      expect(c.paragraphs.last, es.groupsRemoveTransferred);
      expect(c.warnings, isEmpty);
    });
  });
}
