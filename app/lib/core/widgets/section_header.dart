import 'package:flutter/material.dart';

import '../layout/pane_scope.dart';
import '../motion/rolling_number.dart';
import '../theme/regalos_tokens.dart';

/// Cabecera de sección: título en negrita a la izquierda y un dato opcional a
/// la derecha («24 dic», «4 regalos»). Con [bordered] lleva el filete inferior
/// de las listas.
///
/// [SectionHeader.sub] es el subrótulo de un bloque dentro de una sección
/// («Deseos sin coger · 7»): letra menor y atenuada, y a la derecha cuántos
/// son, que ruedan al cambiar.
class SectionHeader extends StatelessWidget {
  const SectionHeader({
    super.key,
    required this.title,
    this.trailing,
    this.bordered = true,
    this.padding = const EdgeInsets.fromLTRB(16, 10, 16, 6),
    this.prominent = false,
  }) : count = null;

  /// El subrótulo de un bloque: [title] y cuántos elementos tiene.
  const SectionHeader.sub({
    super.key,
    required this.title,
    required int this.count,
    this.padding = const EdgeInsets.fromLTRB(16, 14, 16, 6),
  }) : trailing = null,
       bordered = true,
       prominent = false;

  final String title;
  final String? trailing;

  /// En un subrótulo, cuántos elementos tiene su bloque.
  final int? count;
  final bool bordered;
  final EdgeInsetsGeometry padding;

  /// El título de la sección de «Víspera»: mayor, y lo de la derecha en tinta.
  final bool prominent;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    // El ancho del panel, no el de la ventana (plan de tablet, norma 2).
    final width = PaneScope.widthOf(context);
    // Con letra muy grande el título y lo de la derecha no caben a la vez: se
    // apilan en vez de partir el título letra a letra.
    final stacked = MediaQuery.textScalerOf(context).scale(16) > 16 * 1.5;
    final count = this.count;
    final titleStyle = prominent
        ? t.styles.sectionTitle.copyWith(fontSize: 19)
        : count == null
        ? t.styles.sectionTitle
        : t.styles.label.copyWith(color: t.textSecondary);
    final Widget? end = count != null
        ? RollingNumber(value: count, style: t.styles.meta, background: t.bg)
        : trailing == null
        ? null
        : Text(
            trailing!,
            style: prominent
                ? t.styles.meta.copyWith(
                    color: t.ink,
                    fontWeight: FontWeight.w600,
                  )
                : t.styles.meta,
            textAlign: TextAlign.end,
          );
    return Container(
      // El filete cruza todo el ancho también con el título apilado.
      width: double.infinity,
      padding: padding,
      decoration: bordered
          ? BoxDecoration(
              border: Border(bottom: BorderSide(color: t.separator)),
            )
          : null,
      child: stacked
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(header: true, child: Text(title, style: titleStyle)),
                ?end,
              ],
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(title, style: titleStyle),
                  ),
                ),
                if (end != null) ...[
                  const SizedBox(width: 12),
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: width * 0.55),
                    child: end,
                  ),
                ],
              ],
            ),
    );
  }
}
