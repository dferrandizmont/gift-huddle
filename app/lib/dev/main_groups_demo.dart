// SOLO PARA DESARROLLO. Las pantallas de grupos (ADR 0012) con datos de
// muestra, para mirarlas antes de conectarlas: sin familia, sin almacén y sin
// red. No lo importa nada de la app: se arranca con
// `-t lib/dev/main_groups_demo.dart` (ver README.md).
//
// `--dart-define=DEMO_LOCALE=es|ca|en` fija el idioma; el tema sigue al del
// sistema.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:regalos/core/theme/theme.dart';
import 'package:regalos/core/widgets/person_avatar.dart';
import 'package:regalos/core/widgets/regalos_snack_bar.dart';
import 'package:regalos/core/widgets/screen_header.dart';
import 'package:regalos/core/widgets/section_header.dart';
import 'package:regalos/features/groups/presentation/group_add_sheet.dart';
import 'package:regalos/features/groups/presentation/group_import_sheet.dart';
import 'package:regalos/features/groups/presentation/group_manage_screens.dart';
import 'package:regalos/features/groups/presentation/group_name_sheet.dart';
import 'package:regalos/features/groups/presentation/group_remove_dialogs.dart';
import 'package:regalos/features/groups/presentation/group_selector.dart';
import 'package:regalos/features/groups/presentation/group_settings_rows.dart';
import 'package:regalos/features/groups/presentation/group_switching_view.dart';
import 'package:regalos/features/groups/presentation/groups_view_data.dart';
import 'package:regalos/l10n/app_localizations.dart';

const String _lang = String.fromEnvironment('DEMO_LOCALE', defaultValue: 'es');

/// «Casa», con todo en orden.
const GroupSummary kDemoHome = GroupSummary(
  id: 'casa',
  name: 'Casa',
  recovery: GroupRecoveryState.ready,
  otherDevices: 2,
  otherPhones: 2,
);

/// «Familia de Girona», con envío pendiente y sin código.
const GroupSummary kDemoGirona = GroupSummary(
  id: 'girona',
  name: 'Familia de Girona',
  sync: GroupSyncState.pendingChanges,
  otherDevices: 4,
  otherPhones: 4,
);

const GroupSummary _broken = GroupSummary(
  id: 'amigos',
  name: 'Amigos',
  sync: GroupSyncState.cannotOpen,
);

const GroupSummary _local = GroupSummary(
  id: 'trabajo',
  name: 'Trabajo',
  sync: GroupSyncState.localOnly,
  recovery: GroupRecoveryState.unchecked,
  otherDevices: 0,
  otherPhones: 0,
);

/// Uno, dos o cuatro grupos de muestra.
GroupsViewData demoGroups([int count = 2, String openId = 'casa']) =>
    GroupsViewData(
      groups: [
        kDemoHome,
        if (count > 1) kDemoGirona,
        if (count > 2) _broken,
        if (count > 3) _local,
      ],
      openId: openId,
    );

/// Las personas de muestra de «Casa».
const List<String> _people = ['Aritz', 'Nora', 'Leo'];

/// La app de muestra, con el tema y los textos de verdad.
class GroupsDemoApp extends StatelessWidget {
  const GroupsDemoApp({super.key, this.home});

  final Widget? home;

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    locale: const Locale(_lang),
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    supportedLocales: AppLocalizations.supportedLocales,
    theme: buildTheme(AccentId.lavender.palette, Brightness.light),
    darkTheme: buildTheme(AccentId.lavender.palette, Brightness.dark),
    home: home ?? const GroupsDemo(),
  );
}

/// La muestra: hace de capa de datos, en memoria.
class GroupsDemo extends StatefulWidget {
  const GroupsDemo({super.key});

  @override
  State<GroupsDemo> createState() => _GroupsDemoState();
}

class _GroupsDemoState extends State<GroupsDemo> {
  GroupsViewData _data = demoGroups();
  String? _switchingTo;
  int _next = 0;

  void _set(List<GroupSummary> groups, [String? openId]) => setState(() {
    _data = GroupsViewData(groups: groups, openId: openId ?? _data.openId);
  });

  void _notice(String text) =>
      showRegalosSnackBar(context, SnackBar(content: Text(text)));

  Future<void> _switchTo(String id) async {
    final l10n = AppLocalizations.of(context);
    final leaving = _data.open;
    final target = _data.groups.firstWhere((g) => g.id == id);
    setState(() => _switchingTo = target.name);
    await Future<void>.delayed(const Duration(milliseconds: 900));
    if (!mounted) return;
    setState(() {
      _switchingTo = null;
      _data = GroupsViewData(groups: _data.groups, openId: id);
    });
    if (leaving.hasPendingChanges) {
      _notice(l10n.groupsPendingNotice(leaving.name));
    }
  }

  Future<void> _choose(GroupSelectorChoice choice) async {
    switch (choice) {
      case SwitchGroupChoice(:final id):
        await _switchTo(id);
      case CreateGroupChoice():
        await _create();
      case JoinGroupChoice():
        await _create(mode: GroupNamingMode.joined);
      case ManageGroupsChoice():
        _openManage();
    }
  }

  Future<void> _add() async {
    final choice = await showGroupAddSheet(context, _data);
    if (!mounted) return;
    switch (choice) {
      case GroupAddChoice.create:
        await _create();
      case GroupAddChoice.join:
        await _create(mode: GroupNamingMode.joined);
      case GroupAddChoice.manage:
        _openManage();
      case null:
    }
  }

  Future<void> _create({GroupNamingMode mode = GroupNamingMode.create}) async {
    final l10n = AppLocalizations.of(context);
    final names = await showGroupNamingSheet(context, _data, mode: mode);
    if (names == null || !mounted) return;
    final id = 'nuevo-${_next++}';
    _set([
      for (final g in _data.groups)
        g.id == _data.openId && names.currentName != null
            ? _renamed(g, names.currentName!)
            : g,
      GroupSummary(
        id: id,
        name: names.newName,
        sync: GroupSyncState.localOnly,
        otherDevices: 0,
        otherPhones: 0,
      ),
    ], id);
    _notice(l10n.groupsAddedNotice(names.newName));
  }

  GroupSummary _renamed(GroupSummary g, String name) => GroupSummary(
    id: g.id,
    name: name,
    sync: g.sync,
    recovery: g.recovery,
    otherDevices: g.otherDevices,
    otherPhones: g.otherPhones,
  );

  Future<void> _rename(BuildContext context, String id) async {
    final group = _data.groups.firstWhere((g) => g.id == id);
    final name = await showGroupRenameSheet(context, _data, group);
    if (name == null || !mounted) return;
    _set([for (final g in _data.groups) g.id == id ? _renamed(g, name) : g]);
  }

  Future<void> _remove(BuildContext context, String id) async {
    final l10n = AppLocalizations.of(context);
    final group = _data.groups.firstWhere((g) => g.id == id);
    if (!await showGroupRemoveDialog(context, _data, group)) return;
    if (!mounted || !context.mounted) return;
    final rest = [
      for (final g in _data.groups)
        if (g.id != id) g,
    ];
    Navigator.of(context).pop();
    _set(rest, id == _data.openId ? rest.first.id : null);
    _notice(l10n.groupsRemovedNotice(group.name));
  }

  void _openManage() => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (context) => StatefulBuilder(
        builder: (context, rebuild) => GroupsManageScreen(
          data: _data,
          onBack: () => Navigator.of(context).pop(),
          onAdd: _add,
          onOpenDetail: (id) async {
            await Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (context) => StatefulBuilder(
                  builder: (context, rebuildDetail) => GroupDetailScreen(
                    data: _data,
                    groupId: id,
                    onBack: () => Navigator.of(context).pop(),
                    onRename: () async {
                      await _rename(context, id);
                      if (context.mounted) rebuildDetail(() {});
                    },
                    onSwitch: () {
                      Navigator.of(context)
                        ..pop()
                        ..pop();
                      unawaited(_switchTo(id));
                    },
                    onStopSync: () {},
                    onRemove: () => _remove(context, id),
                    onSeeProblem: () {},
                  ),
                ),
              ),
            );
            if (context.mounted) rebuild(() {});
          },
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final switching = _switchingTo;
    if (switching != null) {
      return GroupSwitchingView(
        name: switching,
        leavingName: _data.open.name,
        step: _data.open.hasPendingChanges
            ? GroupSwitchStep.sending
            : GroupSwitchStep.saving,
      );
    }
    return Scaffold(
      body: SafeArea(
        child: ListView(
          children: [
            GroupDemoPeople(data: _data, onChoice: _choose),
            GroupSettingsOpenRow(
              data: _data,
              onSwitch: (anchor) async {
                final choice = await showGroupSelector(anchor, _data);
                if (choice != null) await _choose(choice);
              },
            ),
            GroupSettingsAddRow(data: _data, onAdd: _add),
            GroupSettingsManageRow(data: _data, onManage: _openManage),
            _demo('Demo: 1 / 2 / 4', () {
              final count = switch (_data.groups.length) {
                1 => 2,
                2 => 4,
                _ => 1,
              };
              setState(() => _data = demoGroups(count));
            }),
            _demo('Demo: ${AppLocalizations.of(context).groupsAddTitle}', _add),
            _demo(
              'Demo: ${AppLocalizations.of(context).groupsImportTitle}',
              () => showGroupImportSheet(
                context,
                _data,
                acceptingIds: {_data.groups.last.id},
              ),
            ),
            _demo(
              'Demo: ${AppLocalizations.of(context).groupsImportNoneTitle}',
              () => showGroupImportSheet(context, _data, acceptingIds: {}),
            ),
            _demo(
              'Demo: ${AppLocalizations.of(context).groupsOfflineTitle}',
              () async {
                final choice = await showGroupRemoveOfflineDialog(
                  context,
                  _data.open,
                );
                if (choice == GroupOfflineChoice.removeHereOnly && mounted) {
                  await showGroupRemoveHereOnlyDialog(this.context, _data.open);
                }
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _demo(String label, VoidCallback onTap) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
    child: OutlinedButton(onPressed: onTap, child: Text(label)),
  );
}

/// Un trozo de Personas: dónde van el selector y la nota de pendientes.
class GroupDemoPeople extends StatelessWidget {
  const GroupDemoPeople({
    super.key,
    required this.data,
    required this.onChoice,
  });

  final GroupsViewData data;
  final ValueChanged<GroupSelectorChoice> onChoice;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GroupSelector(data: data, onChoice: onChoice),
        ScreenHeader(title: l10n.navPeople),
        GroupPendingNote(data: data),
        SectionHeader(title: l10n.navPeople, trailing: '${_people.length}'),
        for (final (i, name) in _people.indexed)
          Container(
            constraints: const BoxConstraints(minHeight: 72),
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: t.separator)),
            ),
            child: Row(
              children: [
                PersonAvatar(name: name, colorIndex: i, size: 44),
                const SizedBox(width: 12),
                Expanded(child: Text(name, style: t.styles.rowTitle)),
              ],
            ),
          ),
      ],
    );
  }
}

void main() => runApp(const GroupsDemoApp());
