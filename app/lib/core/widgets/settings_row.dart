import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../layout/pane_scope.dart';
import '../layout/window_class.dart';
import '../motion/value_switcher.dart';
import '../theme/regalos_motion.dart';
import '../theme/regalos_shape.dart';
import '../theme/regalos_tokens.dart';
import 'fit_text.dart';
import 'pane_list_row.dart';
import 'pointer_surface.dart';
import 'stroke_icon.dart';

/// Fila de lista de ajustes: icono opcional, título, descripción corta y, a
/// la derecha, el valor de ahora y una flecha, o el widget que se dé. Mide
/// 60 px o más (48 si no lleva descripción).
///
/// El [value] («3», «Sistema», «PIN») se cambia con un fundido en el que el
/// nuevo entra 8 px desde abajo; con «Reducir movimiento», solo el fundido.
///
/// Con [selected] (la fila elegida del panel de lista de Ajustes) pierde el
/// filete de debajo y se marca como elegida para los lectores de pantalla; el
/// fondo lo pone el recuadro que viaja por detrás (`SelectionScope`). Al pasar
/// el ratón se tiñe, y la mano sale en las que se pueden tocar. En el panel de
/// lista de un escritorio (desde 1280) las filas no llevan flecha.
class SettingsRow extends StatelessWidget {
  const SettingsRow({
    super.key,
    required this.title,
    this.hint,
    this.value,
    this.onTap,
    this.trailing,
    this.leading,
    this.icon,
    this.danger = false,
    this.chevron = true,
    this.bordered = true,
    this.selected = false,
    this.hintMaxLines,
    this.animateHint = false,
    this.focusNode,
  });

  final String title;
  final String? hint;

  /// El valor de ahora, a la derecha y antes de la flecha.
  final String? value;
  final VoidCallback? onTap;
  final Widget? trailing;
  final Widget? leading;

  /// Icono de trazo a la izquierda (si no se da [leading]).
  final StrokeIconBuilder? icon;

  /// Acción destructiva: título e icono en el rojo de aviso.
  final bool danger;

  /// Si una fila que se puede tocar lleva flecha.
  final bool chevron;
  final bool bordered;

  /// Si es la fila elegida de un panel de lista.
  final bool selected;

  /// Las líneas que ocupa [hint] como mucho; con las que no caben se acorta
  /// con puntos suspensivos (un enlace largo, en una sola línea). Sin valor,
  /// todas las que haga falta.
  final int? hintMaxLines;

  /// Si [hint] se cambia con el mismo fundido que [value] cuando cambia el
  /// texto (el estado de un móvil que pasa de pendiente a conectado). Con
  /// «Reducir movimiento», solo el fundido.
  final bool animateHint;

  /// El foco de la fila: un desplegable que se abre desde ella lo recupera al
  /// cerrarse (`showAnchoredPicker(returnFocusTo: …)`).
  final FocusNode? focusNode;

  /// Lo ancho de la palabra más larga de [text] y del texto en una línea.
  static ({double word, double whole}) _measure(
    BuildContext context,
    String text,
    TextStyle style,
  ) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: DefaultTextStyle.of(context).style.merge(style),
      ),
      textScaler: MediaQuery.textScalerOf(context),
      textDirection: Directionality.of(context),
    )..layout();
    final sizes = (
      word: painter.minIntrinsicWidth,
      whole: painter.maxIntrinsicWidth,
    );
    painter.dispose();
    return sizes;
  }

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final tappable = onTap != null;
    // En el panel de lista de un escritorio las filas son planas: la elegida
    // ya dice dónde se está, así que no llevan flecha (el valor se queda).
    final role = PaneScope.roleOf(context);
    final inList = role == PaneRole.list;
    // En el panel de detalle (la columna de Ajustes), los filetes y el
    // contenido van a 16 de cada borde, como el título y los botones.
    final inDetail = role == PaneRole.detail;
    final flat =
        inList && RegalosLayout.isDesktop(MediaQuery.sizeOf(context).width);
    final lead =
        leading ??
        (icon == null
            ? null
            : StrokeIcon(
                icon!,
                color: danger ? t.danger : t.textSecondary,
                strokeWidth: 1.9,
              ));
    // La fila mide lo que su panel (plan de tablet, norma 2) y nunca más que
    // la columna de Ajustes.
    final width = math.min(
      PaneScope.widthOf(context),
      RegalosLayout.formColumn,
    );
    // El valor ocupa lo suyo, como mucho media fila.
    final valueMax = width * 0.5;
    final valueStyle = inList
        ? t.styles.meta
        : t.styles.meta.copyWith(fontSize: 14);
    // Con el texto muy grande, o si al lado del valor una palabra del título
    // no cabe entera, el valor baja bajo el título: si no, «Aparie-ncia».
    final stacked =
        value != null &&
        (MediaQuery.textScalerOf(context).scale(14) >= 14 * 1.5 ||
            _measure(context, title, t.styles.rowTitle).word >
                width -
                    // Rellenos, icono, hueco del valor y flecha.
                    (inList ? 24 : (inDetail ? 32 : 28)) -
                    (lead == null ? 0 : 36) -
                    12 -
                    28 -
                    math.min(
                      valueMax,
                      _measure(context, value!, valueStyle).whole,
                    ));
    // El subtítulo; con clave propia para que [animateHint] lo cambie con un
    // fundido cuando cambia el texto.
    Widget hintText(String text, RegalosTokens t) => Text(
      text,
      key: animateHint ? ValueKey<String>(text) : null,
      style: t.styles.meta,
      maxLines: hintMaxLines,
      overflow: hintMaxLines == null ? null : TextOverflow.ellipsis,
    );
    final row = Container(
      constraints: BoxConstraints(minHeight: hint == null ? 48 : 60),
      // En el panel de lista, el mismo relleno de lado que las filas de
      // Personas y Ocasiones (`PaneListRow`), sin filete de debajo.
      margin: inDetail ? const EdgeInsets.symmetric(horizontal: 16) : null,
      padding: inList
          ? const EdgeInsets.fromLTRB(12, 13, 12, 13)
          : inDetail
          ? const EdgeInsets.symmetric(vertical: 13)
          : const EdgeInsets.fromLTRB(16, 13, 12, 13),
      decoration: bordered && !selected && !inList
          ? BoxDecoration(
              border: Border(bottom: BorderSide(color: t.separator)),
            )
          : null,
      child: Row(
        children: [
          if (lead != null) ...[lead, const SizedBox(width: 12)],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Con la letra muy grande se encoge lo justo: una palabra
                // larga («recuperación») no se parte.
                FitText(
                  title,
                  style: inList
                      ? PaneListRow.nameStyle(t)
                            .copyWith(color: danger ? t.danger : null)
                      : danger
                      ? t.styles.rowTitle.copyWith(color: t.danger)
                      : t.styles.rowTitle,
                ),
                if (stacked)
                  ValueSwitcher(
                    dy: 8,
                    child: Text(
                      value!,
                      key: ValueKey<String>(value!),
                      style: t.styles.meta,
                    ),
                  ),
                if (animateHint)
                  // El hueco del subtítulo se estira al aparecer y plegarse
                  // al irse; con «Reducir movimiento», sin cambiar de alto.
                  AnimatedSize(
                    duration: RegalosMotion.of(context)
                        .duration(RegalosCurves.foldDuration),
                    curve: RegalosMotion.of(context).curve(RegalosCurves.fold),
                    alignment: Alignment.topCenter,
                    child: hint == null
                        ? const SizedBox(width: double.infinity)
                        : ValueSwitcher(dy: 6, child: hintText(hint!, t)),
                  )
                else if (hint != null)
                  hintText(hint!, t),
              ],
            ),
          ),
          if (value != null && !stacked) ...[
            const SizedBox(width: 12),
            // Y el título, el resto.
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: valueMax),
              child: ValueSwitcher(
                dy: 8,
                alignment: Alignment.centerRight,
                child: Text(
                  value!,
                  key: ValueKey<String>(value!),
                  style: valueStyle,
                  textAlign: TextAlign.end,
                ),
              ),
            ),
          ],
          if (trailing != null) ...[const SizedBox(width: 8), trailing!],
          if (trailing == null && tappable && chevron && !flat) ...[
            if (value != null && !stacked) const SizedBox(width: 4),
            StrokeIcon(
              AppIcons.chevronRight,
              color: t.textSecondary,
              strokeWidth: 1.9,
            ),
          ],
        ],
      ),
    );
    if (!tappable) {
      return row;
    }
    return Semantics(
      container: true,
      button: true,
      selected: selected ? true : null,
      label: [title, ?value, ?hint].join('. '),
      excludeSemantics: true,
      onTap: onTap,
      child: PointerSurface(
        // El panel de lista de dos paneles lleva las filas con inset y el
        // recuadro de la elegida con esquinas: el tinte del ratón también,
        // elegida o no, para que no cambie de forma al elegirla. En el
        // móvil, filas de lado a lado y rectas.
        radius: selected || PaneScope.roleOf(context) == PaneRole.list
            ? RegalosShape.card
            : BorderRadius.zero,
        child: InkWell(focusNode: focusNode, onTap: onTap, child: row),
      ),
    );
  }
}
