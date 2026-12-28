/// El selector de grupo (opción A del diseño): el nombre del grupo abierto
/// encima del título y, al tocarlo, la lista de grupos en una hoja (en una
/// tablet, en un desplegable anclado al nombre). Con un solo grupo no se ve
/// nada.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/layout/window_class.dart';
import '../../../core/motion/success_mark.dart';
import '../../../core/motion/value_switcher.dart';
import '../../../core/theme/regalos_motion.dart';
import '../../../core/theme/regalos_shape.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/settings_icons.dart';
import '../../../core/widgets/sheet_parts.dart';
import '../../../core/widgets/stroke_icon.dart';
import '../../../core/widgets/tabler_icons.dart';
import '../../../l10n/app_localizations.dart';
import 'group_widgets.dart';
import 'groups_view_data.dart';
import '../../../core/widgets/close_route.dart';

/// Lo que se elige en el selector. Cerrarlo sin elegir (o elegir el grupo que
/// ya está abierto) no devuelve nada.
@immutable
sealed class GroupSelectorChoice {
  const GroupSelectorChoice();
}

/// Cambiar al grupo [id].
final class SwitchGroupChoice extends GroupSelectorChoice {
  /// Crea la elección.
  const SwitchGroupChoice(this.id);

  /// El grupo elegido.
  final String id;

  @override
  bool operator ==(Object other) =>
      other is SwitchGroupChoice && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

/// Crear un grupo.
final class CreateGroupChoice extends GroupSelectorChoice {
  /// Crea la elección.
  const CreateGroupChoice();
}

/// Unirse a un grupo.
final class JoinGroupChoice extends GroupSelectorChoice {
  /// Crea la elección.
  const JoinGroupChoice();
}

/// Abrir «Grupos en este móvil».
final class ManageGroupsChoice extends GroupSelectorChoice {
  /// Crea la elección.
  const ManageGroupsChoice();
}

/// El selector entero: el nombre tocable y lo que abre. Se pone encima del
/// título de Personas; con un solo grupo no ocupa nada.
class GroupSelector extends StatelessWidget {
  /// Crea el selector.
  const GroupSelector({super.key, required this.data, required this.onChoice});

  /// Los grupos.
  final GroupsViewData data;

  /// Lo elegido.
  final ValueChanged<GroupSelectorChoice> onChoice;

  @override
  Widget build(BuildContext context) => GroupNameButton(
    data: data,
    onPressed: (anchor) async {
      final choice = await showGroupSelector(anchor, data);
      if (choice != null) onChoice(choice);
    },
  );
}

/// El nombre del grupo abierto, tocable: marca, nombre, punto si hay cambios
/// sin enviar y flecha. La zona de toque mide 48.
class GroupNameButton extends StatelessWidget {
  /// Crea el botón.
  const GroupNameButton({
    super.key,
    required this.data,
    required this.onPressed,
  });

  /// Los grupos.
  final GroupsViewData data;

  /// Se toca; recibe el contexto del botón, para anclar el desplegable.
  final void Function(BuildContext anchor) onPressed;

  @override
  Widget build(BuildContext context) {
    if (!data.hasSeveral) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final group = data.open;
    final pending = group.hasPendingChanges;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Align(
        alignment: Alignment.centerLeft,
        heightFactor: 1,
        child: Builder(
          builder: (anchor) => Semantics(
            container: true,
            button: true,
            label: pending
                ? l10n.groupsButtonPendingLabel(group.name)
                : l10n.groupsButtonLabel(group.name),
            excludeSemantics: true,
            onTap: () => onPressed(anchor),
            child: InkWell(
              borderRadius: RegalosShape.button,
              onTap: () => onPressed(anchor),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
                child: Center(
                  widthFactor: 1,
                  heightFactor: 1,
                  child: Ink(
                    padding: const EdgeInsets.fromLTRB(6, 6, 8, 6),
                    decoration: BoxDecoration(
                      color: t.surface,
                      borderRadius: RegalosShape.button,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(child: _RollingName(group: group)),
                        if (pending) ...[
                          const SizedBox(width: 8),
                          Container(
                            key: const ValueKey<String>('groups-pending-dot'),
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: t.ink,
                              borderRadius: RegalosShape.bar,
                            ),
                          ),
                        ],
                        const SizedBox(width: 8),
                        StrokeIcon(
                          AppIcons.chevronDown,
                          size: 16,
                          color: t.text,
                          strokeWidth: 2.2,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// El nombre del grupo abierto, fijo: en las demás pantallas principales, en la
/// ficha de una persona y al apuntar un regalo. No se toca.
class GroupNameLabel extends StatelessWidget {
  /// Crea la etiqueta.
  const GroupNameLabel({super.key, required this.data});

  /// Los grupos.
  final GroupsViewData data;

  /// Lo que mide de alto con la letra a [textScale]: 6 arriba y abajo y su
  /// texto (20 a tamaño normal, el alto de la marca). Las pantallas lo restan
  /// del sitio que les queda.
  static double heightFor(double textScale) =>
      12 + 20 * math.max(1.0, textScale);

  @override
  Widget build(BuildContext context) {
    if (!data.hasSeveral) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Align(
        alignment: Alignment.centerLeft,
        heightFactor: 1,
        child: Semantics(
          container: true,
          label: l10n.groupsNameLabelSemantics(data.open.name),
          excludeSemantics: true,
          child: _RollingName(group: data.open, color: t.textSecondary),
        ),
      ),
    );
  }
}

/// La marca y el nombre; al cambiar de grupo, el nuevo entra subiendo (con
/// «Reducir movimiento», solo se funde).
class _RollingName extends StatelessWidget {
  const _RollingName({required this.group, this.color});

  final GroupSummary group;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    return ValueSwitcher(
      dy: 8,
      child: Row(
        key: ValueKey<String>('${group.id}/${group.name}'),
        mainAxisSize: MainAxisSize.min,
        children: [
          GroupMark(group.name, color: color),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              group.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.styles.label.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }
}

/// Abre la lista de grupos desde [anchor] y devuelve lo elegido: una hoja en el
/// móvil y, en una ventana con raíl (tablet), un desplegable bajo el nombre.
Future<GroupSelectorChoice?> showGroupSelector(
  BuildContext anchor,
  GroupsViewData data,
) {
  final box = anchor.findRenderObject();
  if (!WindowClass.of(anchor).usesRail ||
      box is! RenderBox ||
      !box.attached ||
      !box.hasSize) {
    return showGroupSheet<GroupSelectorChoice>(
      anchor,
      builder: (context) => GroupSelectorContent(
        data: data,
        onChoice: (choice) => closeOwnRoute(context, choice),
      ),
    );
  }
  final navigator = Navigator.of(anchor, rootNavigator: true);
  final origin = box.localToGlobal(
    Offset.zero,
    ancestor: navigator.context.findRenderObject(),
  );
  return navigator.push<GroupSelectorChoice>(
    _GroupPanelRoute(
      anchor: origin & box.size,
      reduce: RegalosMotion.of(anchor).reduce,
      dismissLabel: MaterialLocalizations.of(anchor).modalBarrierDismissLabel,
      themes: InheritedTheme.capture(from: anchor, to: navigator.context),
      builder: (context) => GroupSelectorContent(
        data: data,
        onChoice: (choice) => closeOwnRoute(context, choice),
      ),
    ),
  );
}

/// El ancho del desplegable de la tablet.
const double kGroupPanelWidth = 360;

/// La clave de la superficie del desplegable (para las pruebas).
@visibleForTesting
const Key kGroupPanelKey = ValueKey<String>('groups-panel');

class _GroupPanelRoute extends PopupRoute<GroupSelectorChoice> {
  _GroupPanelRoute({
    required this.anchor,
    required this.reduce,
    required this.dismissLabel,
    required this.themes,
    required this.builder,
  });

  final Rect anchor;
  final bool reduce;
  final String dismissLabel;
  final CapturedThemes themes;
  final WidgetBuilder builder;

  @override
  String get barrierLabel => dismissLabel;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  Duration get transitionDuration => RegalosMotion.fade;

  @override
  Duration get reverseTransitionDuration => RegalosMotion.popoverExit;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final media = MediaQuery.of(context);
    final width = math.min(kGroupPanelWidth, media.size.width - 16);
    final left = anchor.left.clamp(8.0, media.size.width - width - 8);
    var top = anchor.bottom + 4;
    // En una ventana baja, mejor tapar el nombre que dejar dos filas a la vista.
    if (media.size.height - top < 320) top = media.padding.top + 8;
    final bottom = media.padding.bottom + 8;
    return themes.wrap(
      Stack(
        children: [
          Positioned(
            left: left,
            top: top,
            width: width,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: math.max(0, media.size.height - top - bottom),
              ),
              child: Builder(
                builder: (context) {
                  final t = RegalosTokens.of(context);
                  return DecoratedBox(
                    key: kGroupPanelKey,
                    decoration: BoxDecoration(
                      borderRadius: RegalosShape.card,
                      boxShadow: [
                        BoxShadow(
                          color: t.shadow.withValues(
                            alpha: t.isDark ? 0.5 : 0.14,
                          ),
                          blurRadius: 24,
                          offset: const Offset(0, 8),
                        ),
                      ],
                    ),
                    child: Material(
                      color: t.sheet,
                      shape: RoundedRectangleBorder(
                        borderRadius: RegalosShape.card,
                        side: BorderSide(
                          color: t.isDark ? t.outline : t.separator,
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.only(top: 12, bottom: 8),
                        child: builder(context),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final fade = FadeTransition(opacity: animation, child: child);
    if (reduce) return fade;
    return ScaleTransition(
      // Crece desde el nombre, que es de donde sale.
      alignment: Alignment(
        -1 + 2 * (anchor.left / MediaQuery.sizeOf(context).width),
        -1 + 2 * (anchor.bottom / MediaQuery.sizeOf(context).height),
      ),
      scale: Tween<double>(
        begin: 0.96,
        end: 1,
      ).animate(CurvedAnimation(parent: animation, curve: Curves.easeOutCubic)),
      child: fade,
    );
  }
}

/// La lista de grupos con sus acciones: lo de dentro de la hoja y del
/// desplegable. El orden es el de alta y no cambia bajo el dedo.
class GroupSelectorContent extends StatefulWidget {
  /// Crea la lista.
  const GroupSelectorContent({
    super.key,
    required this.data,
    required this.onChoice,
  });

  /// Los grupos.
  final GroupsViewData data;

  /// Lo elegido, o `null` si se cierra sin cambiar de grupo. Se llama una vez.
  final ValueChanged<GroupSelectorChoice?> onChoice;

  /// Lo que se deja ver el visto dibujándose antes de cerrar.
  static const Duration checkPause = Duration(milliseconds: 300);

  @override
  State<GroupSelectorContent> createState() => _GroupSelectorContentState();
}

class _GroupSelectorContentState extends State<GroupSelectorContent> {
  String? _chosen;
  bool _done = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _finish(GroupSelectorChoice? choice) {
    if (_done) return;
    _done = true;
    _timer?.cancel();
    widget.onChoice(choice);
  }

  void _pick(String id) {
    if (_done || _chosen != null) return;
    if (id == widget.data.openId) return _finish(null);
    final choice = SwitchGroupChoice(id);
    if (RegalosMotion.of(context).reduce) return _finish(choice);
    setState(() => _chosen = id);
    _timer = Timer(GroupSelectorContent.checkPause, () {
      // Si la hoja ya se está cerrando (atrás, un toque fuera), no cierra nada
      // más.
      if (mounted && (ModalRoute.of(context)?.isCurrent ?? true)) {
        _finish(choice);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final data = widget.data;
    final shown = _chosen ?? data.openId;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        SheetHeading(
          title: l10n.groupsSheetTitle,
          subtitle: l10n.groupsSheetHint,
        ),
        Divider(height: 1, thickness: 1, color: t.separator),
        for (final group in data.groups)
          GroupRow(
            key: ValueKey<String>('groups-row-${group.id}'),
            name: group.name,
            lines: groupStatusLines(
              l10n,
              group,
              isOpen: group.id == data.openId,
            ),
            highlighted: group.id == shown,
            semanticsSelected: group.id == shown,
            autofocus: group.id == data.openId,
            onTap: () => _pick(group.id),
            trailing: SizedBox.square(
              dimension: 22,
              child: group.id != shown
                  ? null
                  : DrawnCheck(
                      key: ValueKey<bool>(_chosen != null),
                      color: t.ink,
                      size: 22,
                      strokeWidth: 2.2,
                      duration: const Duration(milliseconds: 260),
                      progress: _chosen != null
                          ? null
                          : const AlwaysStoppedAnimation<double>(1),
                    ),
            ),
          ),
        _ActionRow(
          icon: AppIcons.plus,
          label: l10n.groupsCreate,
          onTap: data.isFull ? null : () => _finish(const CreateGroupChoice()),
        ),
        _ActionRow(
          icon: SettingsIcons.qr,
          label: l10n.groupsJoin,
          onTap: data.isFull ? null : () => _finish(const JoinGroupChoice()),
        ),
        _ActionRow(
          icon: tablerList,
          label: l10n.groupsManage,
          onTap: () => _finish(const ManageGroupsChoice()),
        ),
        if (data.isFull)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(l10n.groupsLimitHint(kMaxGroups), style: t.styles.meta),
          ),
      ],
    );
  }
}

/// Una acción bajo la lista; sin [onTap] queda apagada.
class _ActionRow extends StatelessWidget {
  const _ActionRow({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final StrokeIconBuilder icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final color = onTap == null
        ? t.textSecondary.withValues(alpha: 0.6)
        : t.text;
    return Semantics(
      container: true,
      button: true,
      enabled: onTap != null,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 52),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: t.separator)),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 40,
                child: Center(
                  child: StrokeIcon(icon, color: color, strokeWidth: 1.9),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  style: t.styles.rowTitleCompact.copyWith(
                    color: color,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// La nota de Personas cuando el grupo abierto tiene cambios sin enviar. Solo
/// con varios grupos: con uno, la app avisa como siempre.
class GroupPendingNote extends StatelessWidget {
  /// Crea la nota.
  const GroupPendingNote({super.key, required this.data});

  /// Los grupos.
  final GroupsViewData data;

  @override
  Widget build(BuildContext context) {
    if (!data.hasSeveral || !data.open.hasPendingChanges) {
      return const SizedBox.shrink();
    }
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final side = MediaQuery.textScalerOf(context).scale(18);
    return Semantics(
      container: true,
      liveRegion: true,
      child: Container(
        margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          color: t.surface,
          borderRadius: RegalosShape.card,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            StrokeIcon(
              GroupIcons.arrowUp,
              size: side,
              color: t.text,
              strokeWidth: 2,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: '${l10n.groupsPendingNoteTitle} ',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    TextSpan(text: l10n.groupsPendingNoteBody),
                  ],
                ),
                style: t.styles.meta.copyWith(color: t.text),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
