/// Las piezas que comparten las pantallas de grupos: la marca con las
/// iniciales, las líneas de estado, la fila de un grupo y el marco de sus hojas.
library;

import 'package:flutter/material.dart';

import '../../../core/motion/sheet_motion.dart';
import '../../../core/theme/regalos_shape.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/stroke_icon.dart';
import '../../../core/widgets/svg_path.dart';
import '../../../core/widgets/tabler_icons.dart';
import '../../../l10n/app_localizations.dart';
import 'groups_view_data.dart';

/// Los iconos que las pantallas de grupos no tienen ya en la app (Tabler).
abstract final class GroupIcons {
  /// Envío pendiente (flecha arriba).
  static final StrokeIconBuilder arrowUp = svgIcon(const [
    'M12 19V6',
    'M7 11l5 -5l5 5',
  ]);
}

/// Las iniciales de un grupo: las de sus dos primeras palabras con peso, para
/// que «Casa» y «Casa de la Abuela» no compartan marca.
String groupInitials(String name) {
  const small = {'de', 'del', 'la', 'el', 'los', 'las', 'y', 'i', 'of', 'the'};
  final words = [
    for (final w in name.trim().split(RegExp(r'\s+')))
      if (w.isNotEmpty && !small.contains(w.toLowerCase())) w,
  ];
  if (words.isEmpty) {
    final trimmed = name.trim();
    return trimmed.isEmpty ? '?' : trimmed.characters.first.toUpperCase();
  }
  return words.take(2).map((w) => w.characters.first.toUpperCase()).join();
}

/// El cuadro con las iniciales: 40 en una fila ([big]) o 20 junto al nombre.
/// Es decorativo: el nombre va siempre al lado.
class GroupMark extends StatelessWidget {
  /// Crea la marca de [name].
  const GroupMark(
    this.name, {
    super.key,
    this.big = false,
    this.color,
    this.borderColor,
    this.background,
  });

  /// El nombre del grupo.
  final String name;

  /// Si es la grande de las filas.
  final bool big;

  /// Color de las letras; por defecto, el del texto.
  final Color? color;

  /// Color del borde; por defecto, el de los controles (o el de las letras en
  /// la pequeña).
  final Color? borderColor;

  /// Fondo del cuadro.
  final Color? background;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final ink = color ?? t.text;
    final side = big ? 40.0 : 20.0;
    return ExcludeSemantics(
      child: Container(
        constraints: BoxConstraints(minWidth: side),
        height: side,
        width: big ? side : null,
        padding: EdgeInsets.symmetric(horizontal: big ? 0 : 2),
        decoration: BoxDecoration(
          color: background,
          borderRadius: big ? RegalosShape.chip : RegalosShape.tiny,
          border: Border.all(
            color: borderColor ?? (big ? t.controlBorder : ink),
            width: big ? 1 : 1.5,
          ),
        ),
        child: Center(
          widthFactor: 1,
          child: Text(
            groupInitials(name),
            textScaler: TextScaler.noScaling,
            style: TextStyle(
              fontSize: big ? 16 : 11,
              height: 1,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.2,
              color: ink,
            ),
          ),
        ),
      ),
    );
  }
}

/// Cómo se dice una línea de estado.
enum GroupStatusTone {
  /// Atenuada.
  normal,

  /// En tinta del acento: hay algo por enviar.
  strong,

  /// En el color de aviso: hay un problema.
  bad,
}

/// Una línea de estado de un grupo.
@immutable
class GroupStatusLine {
  /// Crea la línea.
  const GroupStatusLine(
    this.text, [
    this.tone = GroupStatusTone.normal,
    this.icon,
  ]);

  /// Lo que dice.
  final String text;

  /// Cómo se pinta.
  final GroupStatusTone tone;

  /// Icono delante, si lo lleva.
  final StrokeIconBuilder? icon;
}

/// El estado de la sincronización de [group] en una línea, o `null` si no hay
/// nada que decir: de un grupo cerrado no se puede afirmar «Al día», porque
/// solo sincroniza el abierto.
GroupStatusLine? groupSyncLine(
  AppLocalizations l10n,
  GroupSummary group, {
  required bool isOpen,
}) {
  if (group.sync == GroupSyncState.cannotOpen) {
    return GroupStatusLine(
      l10n.groupsStatusBroken,
      GroupStatusTone.bad,
      tablerAlertTriangle,
    );
  }
  if (group.sync == GroupSyncState.removalUnfinished) {
    return GroupStatusLine(
      l10n.groupsStatusRemoving,
      GroupStatusTone.bad,
      tablerAlertTriangle,
    );
  }
  if (group.isTransferred) {
    return GroupStatusLine(l10n.groupsStatusTransferred);
  }
  return switch (group.sync) {
    GroupSyncState.upToDate =>
      isOpen ? GroupStatusLine(l10n.groupsStatusUpToDate) : null,
    GroupSyncState.pendingChanges => GroupStatusLine(
      l10n.groupsStatusPending,
      GroupStatusTone.strong,
      GroupIcons.arrowUp,
    ),
    GroupSyncState.localOnly => GroupStatusLine(l10n.groupsStatusLocal),
    GroupSyncState.syncStopped => GroupStatusLine(l10n.groupsStatusStopped),
    GroupSyncState.cannotOpen || GroupSyncState.removalUnfinished => null,
  };
}

/// El estado del código de recuperación de [group], o `null` cuando no viene al
/// caso (no se abre, a medio quitar o ya transferido).
GroupStatusLine? groupCodeLine(AppLocalizations l10n, GroupSummary group) {
  if (group.sync == GroupSyncState.cannotOpen ||
      group.sync == GroupSyncState.removalUnfinished) {
    return null;
  }
  return switch (group.recovery) {
    GroupRecoveryState.missing => GroupStatusLine(l10n.groupsCodeMissing),
    GroupRecoveryState.ready => GroupStatusLine(l10n.groupsCodeReady),
    GroupRecoveryState.unchecked => GroupStatusLine(l10n.groupsCodeUnchecked),
    GroupRecoveryState.needsAttention => GroupStatusLine(
      l10n.groupsCodeAttention,
      GroupStatusTone.bad,
      tablerAlertTriangle,
    ),
    GroupRecoveryState.transferred => null,
  };
}

/// [text] para meterlo en mitad de una frase: sin la mayúscula inicial.
String groupStatusMidSentence(String text) => text.isEmpty
    ? text
    : text.replaceRange(0, 1, text.substring(0, 1).toLowerCase());

/// Las líneas de una fila: sincronización y código. Con [markOpen] (la pantalla
/// de gestión, donde no hay visto) la primera empieza por «Abierto».
List<GroupStatusLine> groupStatusLines(
  AppLocalizations l10n,
  GroupSummary group, {
  required bool isOpen,
  bool markOpen = false,
}) {
  var sync = groupSyncLine(l10n, group, isOpen: isOpen);
  if (markOpen && isOpen && sync != null) {
    sync = GroupStatusLine(
      l10n.groupsOpenStatus(groupStatusMidSentence(sync.text)),
      sync.tone,
      sync.icon,
    );
  }
  return [?sync, ?groupCodeLine(l10n, group)];
}

/// Una línea de estado pintada: el icono crece con la letra.
class GroupStatusText extends StatelessWidget {
  /// Crea el texto de [line].
  const GroupStatusText(this.line, {super.key});

  /// La línea.
  final GroupStatusLine line;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final color = switch (line.tone) {
      GroupStatusTone.normal => t.textSecondary,
      GroupStatusTone.strong => t.ink,
      GroupStatusTone.bad => t.danger,
    };
    final style = t.styles.meta.copyWith(
      color: color,
      fontWeight: line.tone == GroupStatusTone.normal
          ? FontWeight.w400
          : FontWeight.w600,
    );
    final icon = line.icon;
    if (icon == null) return Text(line.text, style: style);
    final side = MediaQuery.textScalerOf(context).scale(13);
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.only(top: side * 0.18),
          child: StrokeIcon(icon, size: side, color: color, strokeWidth: 2.3),
        ),
        const SizedBox(width: 4),
        Flexible(child: Text(line.text, style: style)),
      ],
    );
  }
}

/// La fila de un grupo: marca, nombre, líneas de estado y lo que vaya al final
/// (el visto o la flecha). Mide 68 como mínimo y es un solo nodo para el lector
/// de pantalla.
class GroupRow extends StatelessWidget {
  /// Crea la fila.
  const GroupRow({
    super.key,
    required this.name,
    required this.lines,
    required this.trailing,
    this.highlighted = false,
    this.onTap,
    this.autofocus = false,
    this.semanticsSelected,
    this.enabled = true,
  });

  /// El nombre del grupo.
  final String name;

  /// Las líneas de debajo.
  final List<GroupStatusLine> lines;

  /// El visto, la flecha o un hueco de 22.
  final Widget trailing;

  /// Con el fondo de lo elegido y el nombre en tinta.
  final bool highlighted;

  /// Lo que hace al tocarla; `null` la deja apagada o fija.
  final VoidCallback? onTap;

  /// Si recibe el foco al abrirse la lista.
  final bool autofocus;

  /// Si es una fila de elegir una: si está elegida. `null` si es una puerta.
  final bool? semanticsSelected;

  /// Si se puede elegir; apagada se atenúa.
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final selected = semanticsSelected;
    return Semantics(
      container: true,
      button: true,
      enabled: enabled,
      inMutuallyExclusiveGroup: selected != null,
      checked: selected,
      label: [name, for (final l in lines) l.text].join('. '),
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        color: highlighted ? t.selection : Colors.transparent,
        child: InkWell(
          onTap: onTap,
          autofocus: autofocus,
          child: Container(
            constraints: const BoxConstraints(minHeight: 68),
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: t.separator)),
            ),
            child: Row(
              children: [
                Opacity(
                  opacity: enabled ? 1 : 0.55,
                  child: GroupMark(
                    name,
                    big: true,
                    background: t.bg,
                    borderColor: highlighted ? t.selectionBorder : null,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        name,
                        style: t.styles.rowTitle.copyWith(
                          fontWeight: FontWeight.w600,
                          color: highlighted
                              ? t.ink
                              : (enabled ? t.text : t.textSecondary),
                        ),
                      ),
                      for (final line in lines) GroupStatusText(line),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                trailing,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Abre una hoja de grupos con el movimiento de las de Ajustes.
Future<T?> showGroupSheet<T>(
  BuildContext context, {
  required WidgetBuilder builder,
}) => showRegalosSheet<T>(
  context,
  flat: true,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (sheetContext) => GroupSheetBody(child: builder(sheetContext)),
);

/// El cuerpo de una hoja: se desplaza si no cabe y sube con el teclado.
class GroupSheetBody extends StatelessWidget {
  /// Crea el cuerpo.
  const GroupSheetBody({super.key, required this.child});

  /// El contenido.
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 16),
        child: child,
      ),
    ),
  );
}
