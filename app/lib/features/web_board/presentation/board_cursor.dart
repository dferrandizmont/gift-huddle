import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/motion/highlight_flash.dart';
import '../../../core/theme/regalos_motion.dart';
import '../application/board_metrics.dart';

/// El aviso con el que la marca del teclado lleva una lista perezosa hasta su
/// fila cuando aún no está construida (`SliverAnimatedRows.reveal`). Con la fila
/// ya construida no hace nada: de eso se encarga [BoardCursorTarget].
class BoardCursorReveal extends HighlightSignal {
  /// Crea el aviso, atento a [cursor].
  BoardCursorReveal(this.cursor) {
    cursor.addListener(_onCursor);
  }

  /// La marca que sigue.
  final BoardGiftCursor cursor;

  void _onCursor() {
    final id = cursor.current;
    if (id != null) {
      highlight(id);
    }
  }

  @override
  void dispose() {
    cursor.removeListener(_onCursor);
    super.dispose();
  }
}

/// Una fila de regalo que sabe si es la marcada con el teclado (↑ y ↓ recorren
/// los regalos de la pantalla). Al marcarse se desplaza hasta verse.
class BoardCursorTarget extends ConsumerStatefulWidget {
  /// Crea el objetivo para el regalo [giftId].
  const BoardCursorTarget({
    super.key,
    required this.giftId,
    required this.builder,
  });

  /// El regalo de la fila.
  final String giftId;

  /// Construye la fila; [marked] dice si es la del teclado.
  final Widget Function(BuildContext context, bool marked) builder;

  @override
  ConsumerState<BoardCursorTarget> createState() => _BoardCursorTargetState();
}

class _BoardCursorTargetState extends ConsumerState<BoardCursorTarget> {
  late final BoardGiftCursor _cursor = ref.read(boardGiftCursorProvider);
  late bool _marked = _cursor.current == widget.giftId;

  @override
  void initState() {
    super.initState();
    _cursor.addListener(_changed);
  }

  @override
  void dispose() {
    _cursor.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    final marked = _cursor.current == widget.giftId;
    if (marked == _marked || !mounted) {
      return;
    }
    setState(() => _marked = marked);
    if (marked) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) {
          return;
        }
        final duration = RegalosMotion.of(context).reduce
            ? Duration.zero
            : const Duration(milliseconds: 150);
        // Cada política solo desplaza en su sentido: la primera sube hasta
        // una fila que queda por encima y la segunda baja hasta una que queda
        // por debajo. La que no toca no hace nada.
        for (final policy in const [
          ScrollPositionAlignmentPolicy.keepVisibleAtStart,
          ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        ]) {
          Scrollable.ensureVisible(
            context,
            alignmentPolicy: policy,
            duration: duration,
          );
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _marked);
}
