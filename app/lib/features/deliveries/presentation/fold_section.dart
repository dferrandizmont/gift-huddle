import 'package:flutter/material.dart';

import '../../../core/layout/large_text.dart';
import '../../../core/motion/animated_rows.dart';
import '../../../core/motion/highlight_flash.dart';
import '../../../core/motion/rolling_number.dart';
import '../../../core/theme/regalos_motion.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/stroke_icon.dart';

/// Una sección plegada con su cuenta: «Entregados (14)», «Sin comprar e ideas
/// (3)». Al crecer (se acaba de marcar algo) la fila se ilumina y la cifra
/// rueda: ahí han ido a parar.
class FoldSection extends StatefulWidget {
  /// Crea la sección.
  const FoldSection({
    super.key,
    required this.label,
    required this.rows,
    this.quiet = false,
    this.padding = const EdgeInsets.symmetric(horizontal: 16),
  });

  /// Lo que dice, con la cifra dentro.
  final String label;

  /// Las filas que se ven al desplegar.
  final List<AnimatedRowItem> rows;

  /// Si lo que cambia llegó de otro móvil: entra en silencio.
  final bool quiet;

  /// El margen de la cabecera.
  final EdgeInsetsGeometry padding;

  @override
  State<FoldSection> createState() => _FoldSectionState();
}

class _FoldSectionState extends State<FoldSection> {
  final HighlightSignal _grew = HighlightSignal();
  bool _open = false;

  @override
  void didUpdateWidget(FoldSection old) {
    super.didUpdateWidget(old);
    if (widget.rows.length > old.rows.length && !widget.quiet) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _grew.highlight('fold');
      });
    }
  }

  @override
  void dispose() {
    _grew.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final motion = RegalosMotion.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        HighlightFlash(
          id: 'fold',
          signal: _grew,
          color: t.soft,
          reveal: false,
          withSheen: false,
          child: FoldHeader(
            label: widget.label,
            count: widget.rows.length,
            open: _open,
            onToggle: () => setState(() => _open = !_open),
            padding: widget.padding,
          ),
        ),
        AnimatedSize(
          duration: motion.reduce ? Duration.zero : RegalosMotion.fade,
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: _open
              ? AnimatedRows(quiet: widget.quiet, rows: widget.rows)
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }
}

/// La fila que pliega y despliega: su texto, con la cifra que rueda, y la
/// flecha.
class FoldHeader extends StatelessWidget {
  /// Crea la fila.
  const FoldHeader({
    super.key,
    required this.label,
    required this.count,
    required this.open,
    required this.onToggle,
    this.padding = const EdgeInsets.symmetric(horizontal: 16),
  });

  /// Lo que dice, con [count] dentro.
  final String label;
  final int count;

  /// Si está desplegada.
  final bool open;
  final VoidCallback onToggle;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final motion = RegalosMotion.of(context);
    final style = t.styles.rowTitleCompact.copyWith(
      fontWeight: FontWeight.w600,
    );
    return Semantics(
      container: true,
      button: true,
      expanded: open,
      label: label,
      onTap: onToggle,
      excludeSemantics: true,
      child: InkWell(
        onTap: onToggle,
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          padding: padding,
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: t.separator)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  // Con la letra grande va como texto normal: la cuenta que
                  // rueda dejaba el «1)» solo en otra línea.
                  child: isLargeText(context)
                      ? Text(label, style: style)
                      : RollingCount(text: label, value: count, style: style),
                ),
              ),
              const SizedBox(width: 8),
              AnimatedRotation(
                turns: open ? 0.5 : 0,
                duration: motion.reduce ? Duration.zero : RegalosMotion.fade,
                child: StrokeIcon(
                  AppIcons.chevronDown,
                  size: 20,
                  color: t.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
