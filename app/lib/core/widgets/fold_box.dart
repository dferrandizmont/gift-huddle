import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../theme/regalos_motion.dart';

/// Un trozo de pantalla que se pliega hasta desaparecer (la tarjeta de
/// presupuesto y los filtros de la página de una persona al bajar) y vuelve
/// al subir.
///
/// [folded] va de 0 (a la vista) a 1 (plegado). Con él, el hijo se funde y la
/// caja pierde alto. Con «Reducir movimiento» no se desliza nada: el hijo se
/// funde en su sitio y el alto cambia de golpe cuando ya no se ve (al
/// plegarse) o antes de que empiece a verse (al volver).
///
/// Plegado del todo, el hijo no recibe toques, foco ni lector de pantalla.
class FoldBox extends StatelessWidget {
  /// Crea la caja.
  const FoldBox({super.key, required this.folded, required this.child});

  /// Cuánto está plegado: 0 a la vista, 1 plegado.
  final Animation<double> folded;

  /// Lo que se pliega.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final reduce = RegalosMotion.of(context).reduce;
    return AnimatedBuilder(
      animation: folded,
      child: child,
      builder: (context, child) {
        // A la vista del todo lleva los mismos envoltorios, sin efecto: quitarlos
        // volvía a montar la cabecera al empezar y al acabar de plegarse.
        final v = folded.value.clamp(0.0, 1.0);
        final gone = v >= 1;
        final factor = reduce ? (gone ? 0.0 : 1.0) : 1 - v;
        // El contenido se apaga antes de que la caja termine de cerrarse.
        final opacity = reduce ? 1 - v : (1 - v * 1.6).clamp(0.0, 1.0);
        return ExcludeFocus(
          excluding: gone,
          child: ExcludeSemantics(
            excluding: gone,
            child: IgnorePointer(
              ignoring: gone,
              child: ClipRect(
                clipBehavior: v == 0 ? Clip.none : Clip.hardEdge,
                child: _FoldHeight(
                  factor: factor,
                  child: Opacity(opacity: opacity, child: child),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Recorta el alto del hijo a [factor] de lo que mide, desde arriba. Todo lo
/// demás es del hijo: el ancho y el sitio que le da quien lo contiene no
/// cambian. Un `Align` ocuparía todo el ancho y movería el texto de la cabecera.
class _FoldHeight extends SingleChildRenderObjectWidget {
  const _FoldHeight({required this.factor, required super.child});

  final double factor;

  @override
  _RenderFoldHeight createRenderObject(BuildContext context) =>
      _RenderFoldHeight(factor);

  @override
  void updateRenderObject(BuildContext context, _RenderFoldHeight box) =>
      box.factor = factor;
}

class _RenderFoldHeight extends RenderProxyBox {
  _RenderFoldHeight(this._factor);

  double _factor;
  set factor(double value) {
    if (value != _factor) {
      _factor = value;
      markNeedsLayout();
    }
  }

  BoxConstraints _inner(BoxConstraints constraints) =>
      constraints.copyWith(minHeight: 0);

  Size _folded(Size child, BoxConstraints constraints) =>
      constraints.constrain(Size(child.width, child.height * _factor));

  @override
  double computeMinIntrinsicHeight(double width) =>
      super.computeMinIntrinsicHeight(width) * _factor;

  @override
  double computeMaxIntrinsicHeight(double width) =>
      super.computeMaxIntrinsicHeight(width) * _factor;

  @override
  Size computeDryLayout(BoxConstraints constraints) => _folded(
    child?.getDryLayout(_inner(constraints)) ?? Size.zero,
    constraints,
  );

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(_inner(constraints), parentUsesSize: true);
    size = _folded(child.size, constraints);
  }
}
