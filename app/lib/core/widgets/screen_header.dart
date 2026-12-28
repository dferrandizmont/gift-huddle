import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../layout/large_text.dart';
import '../layout/pane_scope.dart';
import '../theme/regalos_tokens.dart';
import 'fit_text.dart';
import 'fold_box.dart';
import 'stroke_icon.dart';

/// Cabecera de pantalla de las maquetas.
///
/// - Pantalla de pestaña: solo [title] (y [subtitle] opcional).
/// - Pantalla de detalle: con [onBack] aparece el botón de volver (44 px) y,
///   si hay [eyebrow], el nombre de la pantalla anterior en pequeño encima.
/// - Panel de detalle de dos paneles (`PaneRole.detail`): ni flecha ni el
///   nombre de encima, porque la lista está a la vista; salvo con
///   [keepBackInPane]. Si lleva subtítulo, el título se queda en la misma
///   línea que el de la lista (que mide 44 con el título centrado) y el
///   subtítulo cuelga debajo. Mide [kDetailHeaderHeight] como mínimo, para que
///   el contenido de debajo empiece a la misma altura en Personas, Ocasiones y
///   Ajustes: el título se queda en la línea del de la lista y los botones, a
///   su altura; con un adorno a la izquierda (el avatar), todo va centrado.
class ScreenHeader extends StatelessWidget {
  const ScreenHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.subtitleWidget,
    this.footer,
    this.eyebrow,
    this.eyebrowSemanticsLabel,
    this.onBack,
    this.backLabel,
    this.leading,
    this.actions = const <Widget>[],
    this.compactTitle = false,
    this.keepBackInPane = false,
    this.folded,
  });

  final String title;
  final String? subtitle;

  /// Sustituye a [subtitle] cuando el subtítulo tiene algo vivo (una cifra
  /// que rueda).
  final Widget? subtitleWidget;

  /// Una línea más debajo del subtítulo (el progreso de «persona completa»).
  final Widget? footer;
  final String? eyebrow;

  /// Cómo se lee [eyebrow] cuando no es el nombre de la pantalla anterior sino
  /// otra cosa (el grupo abierto). Con él, [eyebrow] no pasa de una línea.
  final String? eyebrowSemanticsLabel;
  final VoidCallback? onBack;

  /// Etiqueta accesible del botón de volver («Volver a Ajustes»).
  final String? backLabel;

  /// Adorno a la izquierda del título (por ejemplo, el avatar de una persona).
  final Widget? leading;

  /// Botones de 44 px a la derecha del título.
  final List<Widget> actions;

  /// Título de 22 px (el editor), en vez de los 24 de las pantallas.
  final bool compactTitle;

  /// Si la flecha de volver se queda aunque la pantalla sea un panel de
  /// detalle (vino de otra pestaña y el atrás tiene a dónde volver).
  final bool keepBackInPane;

  /// Si la cabecera se pliega (0 entera, 1 plegada): al plegarse quedan el
  /// avatar, el nombre y los botones; la línea de encima y las de debajo
  /// ([eyebrow], [subtitle], [subtitleWidget] y [footer]) se pliegan.
  final Animation<double>? folded;

  /// La altura mínima de la cabecera de un panel de detalle.
  static const double kDetailHeaderHeight = 88;

  /// Cuánto baja la flecha (de 44 px) para que su centro quede en el de la
  /// primera línea del título: la línea de encima ([hasEyebrow]) más media
  /// línea de título, con la letra del sistema, menos media flecha. Nunca
  /// sube de 0.
  static double _backTopOffset(
    BuildContext context,
    RegalosTokens t, {
    required bool hasEyebrow,
    required bool compactTitle,
  }) {
    final scaler = MediaQuery.textScalerOf(context);
    double line(TextStyle s) => scaler.scale(s.fontSize!) * (s.height ?? 1.2);
    final title = compactTitle
        ? t.styles.screenTitleSmall
        : t.styles.screenTitle;
    final above = hasEyebrow ? line(t.styles.caption) : 0.0;
    return math.max(0.0, above + line(title) / 2 - 22);
  }

  Widget _foldable(Widget child) =>
      folded == null ? child : FoldBox(folded: folded!, child: child);

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final inDetail =
        !keepBackInPane && PaneScope.roleOf(context) == PaneRole.detail;
    final onBack = inDetail ? null : this.onBack;
    final eyebrow = inDetail ? null : this.eyebrow;
    final hasBack = onBack != null;
    // El título de una pantalla de lista va centrado en una fila de 44. En un
    // panel de detalle con subtítulo la columna pasa de 44 y el título subiría
    // 7 px: se le deja ese aire encima para que quede en la misma línea.
    final extraLine =
        subtitle != null || subtitleWidget != null || footer != null;
    // En un panel de detalle sin adorno, el título y los botones van arriba, en
    // la línea del título de la lista, y la cabecera deja el resto de su alto
    // mínimo debajo.
    final topAligned = inDetail && leading == null;
    final titleAlign = inDetail && (extraLine || topAligned)
        ? (44 -
                  (compactTitle
                              ? t.styles.screenTitleSmall
                              : t.styles.screenTitle)
                          .fontSize! *
                      (compactTitle
                              ? t.styles.screenTitleSmall
                              : t.styles.screenTitle)
                          .height!) /
              2
        : 0.0;
    // Con la flecha de volver y un subtítulo (que puede ocupar varias líneas),
    // la flecha no se centra en la columna entera: se queda a la altura de la
    // línea del título. Con una sola línea de subtítulo coincide con el centro
    // de siempre; con varias, deja de bajar con ellas. En las cabeceras que se
    // pliegan o llevan adorno, el centrado de siempre.
    final alignBackToTitle =
        hasBack && extraLine && folded == null && leading == null;
    final backTop = alignBackToTitle
        ? _backTopOffset(
            context,
            t,
            hasEyebrow: eyebrow != null,
            compactTitle: compactTitle,
          ) +
          titleAlign
        : 0.0;
    final body = Padding(
      padding: hasBack
          ? const EdgeInsets.fromLTRB(4, 8, 8, 4)
          : const EdgeInsets.fromLTRB(16, 8, 14, 6),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: hasBack ? 0 : 44),
        child: Row(
          crossAxisAlignment: topAligned || alignBackToTitle
              ? CrossAxisAlignment.start
              : CrossAxisAlignment.center,
          children: [
            if (hasBack)
              Padding(
                padding: EdgeInsets.only(top: backTop),
                child: Semantics(
                  container: true,
                  button: true,
                  label: backLabel,
                  excludeSemantics: true,
                  onTap: onBack,
                  child: SizedBox.square(
                    dimension: 44,
                    child: InkResponse(
                      onTap: onBack,
                      customBorder: const CircleBorder(),
                      child: Center(
                        child: StrokeIcon(
                          AppIcons.back,
                          color: t.text,
                          strokeWidth: 1.9,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            if (hasBack) const SizedBox(width: 4),
            if (leading != null) ...[leading!, const SizedBox(width: 12)],
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(top: titleAlign),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (eyebrow != null)
                      _foldable(
                        Text(
                          eyebrow,
                          style: t.styles.caption,
                          semanticsLabel: eyebrowSemanticsLabel,
                          maxLines: eyebrowSemanticsLabel == null ? null : 1,
                          overflow: eyebrowSemanticsLabel == null
                              ? null
                              : TextOverflow.ellipsis,
                        ),
                      ),
                    // Con la letra muy grande el título llena su hueco: que
                    // no llegue a tocar los botones.
                    Padding(
                      padding: EdgeInsets.only(right: actions.isEmpty ? 0 : 8),
                      child: Semantics(
                        header: true,
                        child: FitText(
                          title,
                          style: compactTitle
                              ? t.styles.screenTitleSmall
                              : t.styles.screenTitle,
                        ),
                      ),
                    ),
                    if (subtitleWidget != null ||
                        subtitle != null ||
                        footer != null)
                      _foldable(
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (subtitleWidget != null)
                              subtitleWidget!
                            else if (subtitle != null)
                              Text(subtitle!, style: t.styles.meta),
                            ?footer,
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
            for (final action in actions)
              topAligned
                  // Con letra grande el botón crece: a 44 justos se le
                  // cortaban las letras por abajo.
                  ? isLargeText(context)
                        ? ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 44),
                            child: Center(
                              widthFactor: 1,
                              heightFactor: 1,
                              child: action,
                            ),
                          )
                        : SizedBox(height: 44, child: Center(child: action))
                  : alignBackToTitle
                  ? Padding(
                      padding: EdgeInsets.only(top: backTop),
                      child: action,
                    )
                  : action,
          ],
        ),
      ),
    );
    return inDetail
        ? ConstrainedBox(
            constraints: const BoxConstraints(minHeight: kDetailHeaderHeight),
            child: body,
          )
        : body;
  }
}
