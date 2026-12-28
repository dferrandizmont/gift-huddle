/// A qué grupo va una copia o un fichero importado (ADR 0012): se enseña el
/// nombre y se pide confirmación antes de fusionar. Qué grupos la admiten lo
/// decide la capa de datos; si ninguno, no se añade nada.
library;

import 'package:flutter/material.dart';

import '../../../core/motion/success_mark.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/sheet_parts.dart';
import '../../../l10n/app_localizations.dart';
import 'group_widgets.dart';
import 'groups_view_data.dart';
import '../../../core/widgets/close_route.dart';

/// Pide el destino de una copia. Devuelve el id confirmado, o `null` si se
/// cierra o ningún grupo la admite.
Future<String?> showGroupImportSheet(
  BuildContext context,
  GroupsViewData data, {
  required Set<String> acceptingIds,
}) => showGroupSheet<String>(
  context,
  builder: (sheetContext) => GroupImportContent(
    data: data,
    acceptingIds: acceptingIds,
    onConfirm: (id) => closeOwnRoute(sheetContext, id),
    onCancel: () => closeOwnRoute(sheetContext),
  ),
);

/// El contenido de [showGroupImportSheet].
class GroupImportContent extends StatefulWidget {
  /// Crea el contenido.
  const GroupImportContent({
    super.key,
    required this.data,
    required this.acceptingIds,
    required this.onConfirm,
    required this.onCancel,
  });

  /// Los grupos.
  final GroupsViewData data;

  /// Los que admiten la copia.
  final Set<String> acceptingIds;

  /// Se llama una vez, con el destino confirmado.
  final ValueChanged<String> onConfirm;

  /// Se cierra sin añadir.
  final VoidCallback onCancel;

  @override
  State<GroupImportContent> createState() => _GroupImportContentState();
}

class _GroupImportContentState extends State<GroupImportContent> {
  String? _picked;
  bool _tapped = false;
  bool _sent = false;

  List<GroupSummary> get _accepting => [
    for (final g in widget.data.groups)
      if (widget.acceptingIds.contains(g.id)) g,
  ];

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final accepting = _accepting;
    if (accepting.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          SheetHeading(
            title: l10n.groupsImportNoneTitle,
            subtitle: l10n.groupsImportNoneBody,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: OutlinedButton(
              onPressed: widget.onCancel,
              child: Text(l10n.actionClose),
            ),
          ),
        ],
      );
    }
    // Con un solo destino posible ya viene elegido: solo falta confirmarlo.
    final chosen =
        _picked ?? (accepting.length == 1 ? accepting.single.id : null);
    final target = accepting.where((g) => g.id == chosen).firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        SheetHeading(
          title: l10n.groupsImportTitle,
          subtitle: l10n.groupsImportHint,
        ),
        Divider(height: 1, thickness: 1, color: t.separator),
        for (final group in widget.data.groups)
          _row(
            l10n,
            t,
            group,
            enabled: widget.acceptingIds.contains(group.id),
            selected: group.id == chosen,
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (target != null && target.id != widget.data.openId) ...[
                WarningBox(l10n.groupsImportNotOpen(target.name)),
                const SizedBox(height: 12),
              ],
              FilledButton(
                key: const ValueKey<String>('groups-import-confirm'),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                ),
                onPressed: target == null
                    ? null
                    : () {
                        if (_sent) return;
                        _sent = true;
                        widget.onConfirm(target.id);
                      },
                child: Text(
                  target == null
                      ? l10n.groupsImportChoose
                      : l10n.groupsImportConfirm(target.name),
                  textAlign: TextAlign.center,
                ),
              ),
              const SizedBox(height: 4),
              TextButton(
                style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: widget.onCancel,
                child: Text(l10n.actionCancel),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _row(
    AppLocalizations l10n,
    RegalosTokens t,
    GroupSummary group, {
    required bool enabled,
    required bool selected,
  }) => GroupRow(
    key: ValueKey<String>('groups-import-${group.id}'),
    name: group.name,
    lines: [if (!enabled) GroupStatusLine(l10n.groupsImportWrongGroup)],
    enabled: enabled,
    highlighted: selected,
    semanticsSelected: selected,
    onTap: enabled
        ? () => setState(() {
            _picked = group.id;
            _tapped = true;
          })
        : null,
    trailing: SizedBox.square(
      dimension: 22,
      child: selected
          ? DrawnCheck(
              key: ValueKey<bool>(_tapped),
              color: t.ink,
              size: 22,
              strokeWidth: 2.2,
              // El que ya venía elegido sale entero.
              progress: _tapped
                  ? null
                  : const AlwaysStoppedAnimation<double>(1),
            )
          : null,
    ),
  );
}
