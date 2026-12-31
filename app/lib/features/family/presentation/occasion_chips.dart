import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/theme/regalos_motion.dart';
import '../../../core/theme/regalos_shape.dart';
import '../../../core/widgets/filter_pill.dart';
import '../../../core/widgets/stroke_icon.dart';
import '../../../l10n/app_localizations.dart';

/// Una opción del selector de ocasión de Reparto.
typedef OccasionChip = ({String key, String label, Color? dot});

/// El selector de ocasión de Reparto, el mismo en «Rejilla» y en «Por
/// ocasión»: chips en una fila que se desplaza. El elegido se rellena y, si
/// queda fuera de la vista, la fila se desplaza hasta él.
class OccasionChips extends StatefulWidget {
  /// Crea el selector.
  const OccasionChips({
    super.key,
    required this.chips,
    required this.selectedKey,
    required this.onSelected,
    required this.scrollKey,
    this.centered = false,
    this.fill = false,
    this.icons = const <String, StrokeIconBuilder>{},
  });

  /// Las opciones, en orden.
  final List<OccasionChip> chips;

  /// Las opciones que llevan icono en lugar del punto, en su mismo color.
  final Map<String, StrokeIconBuilder> icons;

  /// La opción elegida.
  final String selectedKey;

  /// Al tocar una opción.
  final ValueChanged<String> onSelected;

  /// La clave de la fila que se desplaza.
  final Key scrollKey;

  /// En una ventana ancha los chips se centran, como la rejilla; si no
  /// caben, empiezan a la izquierda y se desplazan como en el móvil.
  final bool centered;

  /// Si la franja ocupa todo el sitio que le dan aunque los chips midan menos
  /// (empiezan a la izquierda): así su borde es el de la columna de la
  /// rejilla y no el de lo que miden los chips.
  final bool fill;

  @override
  State<OccasionChips> createState() => _OccasionChipsState();
}

class _OccasionChipsState extends State<OccasionChips> {
  final Map<String, GlobalKey> _keys = <String, GlobalKey>{};

  @override
  void initState() {
    super.initState();
    // Al cambiar de vista la fila es nueva: el elegido ya sale a la vista.
    WidgetsBinding.instance.addPostFrameCallback((_) => _reveal(jump: true));
  }

  @override
  void didUpdateWidget(OccasionChips old) {
    super.didUpdateWidget(old);
    if (old.selectedKey != widget.selectedKey) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
    }
  }

  /// Lleva el chip elegido al centro de la fila.
  void _reveal({bool jump = false}) {
    final chip = _keys[widget.selectedKey]?.currentContext;
    if (!mounted || chip == null) {
      return;
    }
    final motion = RegalosMotion.of(context);
    final box = chip.findRenderObject();
    final scroll = Scrollable.maybeOf(chip, axis: Axis.horizontal);
    if (box == null || scroll == null) {
      return;
    }
    // Solo se mueve la fila de chips, no lo que la contiene.
    unawaited(
      scroll.position.ensureVisible(
        box,
        alignment: 0.5,
        duration: jump || motion.reduce
            ? Duration.zero
            : RegalosSprings.snapDuration,
        curve: RegalosCurves.snap,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: l10n.familyOccasionPickerLabel,
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          key: widget.scrollKey,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: ConstrainedBox(
            // Con el ancho mínimo del hueco, la fila puede centrarse; sin él
            // (el móvil) mide lo que sus chips.
            constraints: BoxConstraints(
              minWidth:
                  (widget.centered || widget.fill) &&
                      constraints.hasBoundedWidth
                  ? math.max(0, constraints.maxWidth - 32)
                  : 0,
            ),
            child: Row(
              mainAxisAlignment: widget.centered
                  ? MainAxisAlignment.center
                  : MainAxisAlignment.start,
              children: [
                for (final (i, chip) in widget.chips.indexed) ...[
                  if (i > 0) const SizedBox(width: 6),
                  KeyedSubtree(
                    key: _keys.putIfAbsent(chip.key, GlobalKey.new),
                    child: FilterPill(
                      label: chip.label,
                      selected: widget.selectedKey == chip.key,
                      solid: true,
                      radius: RegalosShape.repartoChipRadius,
                      leading: switch ((chip.dot, widget.icons[chip.key])) {
                        (null, _) => null,
                        (final color?, null) => _Dot(color: color),
                        (final color?, final icon?) => StrokeIcon(
                          icon,
                          size: 16,
                          color: color,
                          strokeWidth: 1.7,
                        ),
                      },
                      onTap: () => widget.onSelected(chip.key),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: DecoratedBox(
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      child: const SizedBox.square(dimension: 8),
    ),
  );
}
