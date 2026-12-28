/// «Grupos en este móvil» y la ficha de un grupo: renombrar, abrir, dejar de
/// sincronizar y quitar, separados.
library;

import 'package:flutter/material.dart';

import '../../../core/layout/content_width.dart';
import '../../../core/layout/window_class.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/screen_header.dart';
import '../../../core/widgets/section_header.dart';
import '../../../core/widgets/settings_icons.dart';
import '../../../core/widgets/settings_row.dart';
import '../../../core/widgets/stroke_icon.dart';
import '../../../core/widgets/tabler_icons.dart';
import '../../../l10n/app_localizations.dart';
import 'group_widgets.dart';
import 'groups_view_data.dart';

/// La lista de grupos de este móvil.
class GroupsManageScreen extends StatelessWidget {
  /// Crea la pantalla.
  const GroupsManageScreen({
    super.key,
    required this.data,
    required this.onBack,
    required this.onOpenDetail,
    required this.onAdd,
  });

  /// Los grupos.
  final GroupsViewData data;

  /// Volver a Ajustes.
  final VoidCallback onBack;

  /// Abrir la ficha de un grupo.
  final ValueChanged<String> onOpenDetail;

  /// «Añadir otro grupo».
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    return _GroupScreen(
      header: ScreenHeader(
        title: l10n.groupsManageTitle,
        subtitle: l10n.groupsManageHint,
        eyebrow: l10n.navSettings,
        onBack: onBack,
        backLabel: l10n.backTo(l10n.navSettings),
      ),
      children: [
        Divider(height: 1, thickness: 1, color: t.separator),
        for (final group in data.groups)
          GroupRow(
            key: ValueKey<String>('groups-manage-${group.id}'),
            name: group.name,
            lines: groupStatusLines(
              l10n,
              group,
              isOpen: group.id == data.openId,
              markOpen: true,
            ),
            highlighted: group.id == data.openId,
            onTap: () => onOpenDetail(group.id),
            trailing: StrokeIcon(
              AppIcons.chevronRight,
              color: t.textSecondary,
              strokeWidth: 1.9,
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              OutlinedButton.icon(
                key: const ValueKey<String>('groups-manage-add'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(48, 48),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                ),
                onPressed: data.isFull ? null : onAdd,
                icon: StrokeIcon(
                  AppIcons.plus,
                  size: 20,
                  color: data.isFull
                      ? t.textSecondary.withValues(alpha: 0.6)
                      : t.text,
                  strokeWidth: 2,
                ),
                label: Text(l10n.groupsAddTitle, textAlign: TextAlign.center),
              ),
              if (data.isFull)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    l10n.groupsLimitHint(kMaxGroups),
                    style: t.styles.meta,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// La ficha de un grupo.
class GroupDetailScreen extends StatelessWidget {
  /// Crea la pantalla.
  const GroupDetailScreen({
    super.key,
    required this.data,
    required this.groupId,
    required this.onBack,
    required this.onRename,
    required this.onSwitch,
    required this.onRemove,
    required this.onSeeProblem,
    this.onStopSync,
  });

  /// Los grupos.
  final GroupsViewData data;

  /// El de la ficha; si ya no está (se ha quitado), la pantalla queda vacía.
  final String groupId;

  /// Volver a la lista.
  final VoidCallback onBack;

  /// «Cambiar nombre».
  final VoidCallback onRename;

  /// «Abrir este grupo».
  final VoidCallback onSwitch;

  /// «Quitar este grupo del móvil».
  final VoidCallback onRemove;

  /// «Ver qué pasa», de uno que no se abre.
  final VoidCallback onSeeProblem;

  /// «Dejar de sincronizar»; `null` si no sincroniza.
  final VoidCallback? onStopSync;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final group = data.groups.where((g) => g.id == groupId).firstOrNull;
    if (group == null) return const Scaffold();
    final stop = onStopSync;
    final open = group.id == data.openId;
    return _GroupScreen(
      header: ScreenHeader(
        title: group.name,
        eyebrow: l10n.groupsManageTitle,
        onBack: onBack,
        backLabel: l10n.backTo(l10n.groupsManageTitle),
      ),
      children: [
        SettingsRow(
          icon: AppIcons.edit,
          title: l10n.groupsRenameTitle,
          // Debajo y no a la derecha: un nombre largo dejaba el título sin
          // sitio y lo partía.
          hint: group.name,
          animateHint: true,
          onTap: onRename,
        ),
        if (group.sync == GroupSyncState.cannotOpen)
          SettingsRow(
            icon: tablerAlertTriangle,
            title: l10n.groupsSeeProblem,
            onTap: onSeeProblem,
          )
        else if (!open)
          SettingsRow(
            icon: SettingsIcons.leave,
            title: l10n.groupsOpenThis,
            onTap: onSwitch,
          ),
        if (stop != null || data.hasSeveral)
          SectionHeader(
            title: l10n.groupsThisPhoneSection,
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
          ),
        if (stop != null)
          SettingsRow(
            icon: SettingsIcons.cloudOff,
            title: l10n.groupsStopSync,
            hint: l10n.groupsStopSyncHint,
            chevron: false,
            onTap: stop,
          ),
        // Con un solo grupo no se ofrece quitarlo: para eso está «Borrar todo».
        if (data.hasSeveral)
          SettingsRow(
            icon: SettingsIcons.trash,
            title: l10n.groupsRemoveRow,
            hint: l10n.groupsRemoveRowHint(data.groups.length - 1),
            danger: true,
            chevron: false,
            onTap: onRemove,
          ),
      ],
    );
  }
}

/// Cabecera fija y lista, en la columna de Ajustes.
class _GroupScreen extends StatelessWidget {
  const _GroupScreen({required this.header, required this.children});

  final Widget header;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      bottom: false,
      child: Column(
        children: [
          ContentWidth(maxWidth: RegalosLayout.formColumn, child: header),
          Expanded(
            child: SingleChildScrollView(
              padding: EdgeInsets.only(
                bottom: 24 + MediaQuery.paddingOf(context).bottom,
              ),
              child: ContentWidth(
                maxWidth: RegalosLayout.formColumn,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: children,
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
