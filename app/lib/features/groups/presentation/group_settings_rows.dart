/// Las filas de grupos en Ajustes. Con un solo grupo solo sale «Añadir otro
/// grupo»; con varios, el abierto arriba y «Grupos en este móvil».
library;

import 'package:flutter/material.dart';

import '../../../core/layout/large_text.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/settings_row.dart';
import '../../../core/widgets/stroke_icon.dart';
import '../../../core/widgets/tabler_icons.dart';
import '../../../l10n/app_localizations.dart';
import 'group_widgets.dart';
import 'groups_view_data.dart';

/// El grupo abierto, al principio de Ajustes, con «Cambiar».
class GroupSettingsOpenRow extends StatelessWidget {
  /// Crea la fila.
  const GroupSettingsOpenRow({
    super.key,
    required this.data,
    required this.onSwitch,
  });

  /// Los grupos.
  final GroupsViewData data;

  /// Abre el selector; recibe el contexto de la fila, para anclarlo.
  final void Function(BuildContext anchor) onSwitch;

  @override
  Widget build(BuildContext context) {
    if (!data.hasSeveral) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final group = data.open;
    final status = groupSyncLine(l10n, group, isOpen: true)!;
    final line = l10n.groupsSettingsOpenGroup(
      groupStatusMidSentence(status.text),
    );
    final switchText = Text(
      l10n.groupsSettingsSwitch,
      style: t.styles.label.copyWith(color: t.ink),
    );
    // Con letra grande, «Cambiar» baja bajo el nombre.
    final large = isLargeText(context);
    return Builder(
      builder: (anchor) => Semantics(
        container: true,
        button: true,
        label: '${group.name}. $line. ${l10n.groupsSettingsSwitch}',
        excludeSemantics: true,
        onTap: () => onSwitch(anchor),
        child: InkWell(
          onTap: () => onSwitch(anchor),
          child: Container(
            constraints: const BoxConstraints(minHeight: 68),
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(color: t.separator),
                bottom: BorderSide(color: t.separator),
              ),
            ),
            child: Row(
              children: [
                GroupMark(group.name, big: true),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(group.name, style: t.styles.rowTitle),
                      Text(line, style: t.styles.meta),
                      if (large) switchText,
                    ],
                  ),
                ),
                if (!large) ...[const SizedBox(width: 12), switchText],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// «Añadir otro grupo»: lo único que cambia cuando hay un solo grupo.
class GroupSettingsAddRow extends StatelessWidget {
  /// Crea la fila.
  const GroupSettingsAddRow({
    super.key,
    required this.data,
    required this.onAdd,
  });

  /// Los grupos.
  final GroupsViewData data;

  /// Abre la hoja de añadir.
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    // Con varios se añade desde el selector o desde «Grupos en este móvil».
    if (data.hasSeveral) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context);
    return SettingsRow(
      icon: AppIcons.plus,
      title: l10n.groupsAddTitle,
      hint: l10n.groupsSettingsAddHint,
      chevron: false,
      onTap: onAdd,
    );
  }
}

/// «Grupos en este móvil», con cuántos hay.
class GroupSettingsManageRow extends StatelessWidget {
  /// Crea la fila.
  const GroupSettingsManageRow({
    super.key,
    required this.data,
    required this.onManage,
  });

  /// Los grupos.
  final GroupsViewData data;

  /// Abre la pantalla.
  final VoidCallback onManage;

  @override
  Widget build(BuildContext context) {
    if (!data.hasSeveral) return const SizedBox.shrink();
    return SettingsRow(
      icon: tablerList,
      title: AppLocalizations.of(context).groupsManageTitle,
      value: '${data.groups.length}',
      onTap: onManage,
    );
  }
}
