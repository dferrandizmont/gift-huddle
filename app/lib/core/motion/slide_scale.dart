import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Mueve y escala al hijo siguiendo a [animation], sin reconstruir ningún
/// widget: cada fotograma solo cambia la pintura.
///
/// Con [dy] a 0 y [scale] a 1 pinta el hijo tal cual, sin capa. El árbol es
/// siempre el mismo, en marcha o en reposo: quitar y poner un `Transform` al
/// acabar volvía a montar todo lo de debajo en ese fotograma.
///
/// Los toques, la semántica y `localToGlobal` siguen a lo pintado, como con
/// `Transform`. Repinta hasta el límite de encima, así que el hijo debería
/// llevar el suyo mientras dura (un `AnimatingBoundary`).
class SlideScale extends SingleChildRenderObjectWidget {
  /// Crea el movimiento.
  const SlideScale({
    super.key,
    required this.animation,
    required this.dy,
    this.scale,
    super.child,
  });

  /// La animación que manda.
  final Animation<double> animation;

  /// Cuánto baja el hijo, en píxeles, para un valor de [animation].
  final double Function(double value) dy;

  /// La escala del hijo desde su centro; sin ella, siempre 1.
  final double Function(double value)? scale;

  @override
  RenderSlideScale createRenderObject(BuildContext context) =>
      RenderSlideScale(animation: animation, dy: dy, scale: scale);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderSlideScale renderObject,
  ) => renderObject.update(animation: animation, dy: dy, scale: scale);
}

/// El objeto de pintura de [SlideScale].
class RenderSlideScale extends RenderProxyBox {
  /// Crea el objeto.
  RenderSlideScale({
    required this._animation,
    required double Function(double value) dy,
    required double Function(double value)? scale,
  }) : _dyOf = dy,
       _scaleOf = scale {
    _read();
  }

  final LayerHandle<TransformLayer> _layer = LayerHandle<TransformLayer>();

  Animation<double> _animation;
  double Function(double value) _dyOf;
  double Function(double value)? _scaleOf;
  late double _dy;
  late double _scale;

  /// Cambia lo que manda y cómo se lee.
  void update({
    required Animation<double> animation,
    required double Function(double value) dy,
    required double Function(double value)? scale,
  }) {
    if (!identical(animation, _animation)) {
      if (attached) {
        _animation.removeListener(_update);
        animation.addListener(_update);
      }
      _animation = animation;
    }
    _dyOf = dy;
    _scaleOf = scale;
    _update();
  }

  void _read() {
    _dy = _dyOf(_animation.value);
    _scale = _scaleOf?.call(_animation.value) ?? 1;
  }

  void _update() {
    final dy = _dy;
    final scale = _scale;
    _read();
    if (dy != _dy || scale != _scale) {
      markNeedsPaint();
      markNeedsSemanticsUpdate();
    }
  }

  Matrix4 get _matrix {
    final center = size.center(Offset.zero);
    return Matrix4.identity()
      ..translateByDouble(
        center.dx * (1 - _scale),
        _dy + center.dy * (1 - _scale),
        0,
        1,
      )
      ..scaleByDouble(_scale, _scale, 1, 1);
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _animation.addListener(_update);
    _update();
  }

  @override
  void detach() {
    _animation.removeListener(_update);
    super.detach();
  }

  @override
  void dispose() {
    _layer.layer = null;
    super.dispose();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null) {
      return;
    }
    if (_scale == 1) {
      _layer.layer = null;
      super.paint(context, offset + Offset(0, _dy));
      return;
    }
    _layer.layer = context.pushTransform(
      needsCompositing,
      offset,
      _matrix,
      super.paint,
      oldLayer: _layer.layer,
    );
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      // Como `Transform`: el hijo puede estar pintado fuera de su sitio.
      hitTestChildren(result, position: position);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      result.addWithPaintTransform(
        transform: _matrix,
        position: position,
        hitTest: (result, position) =>
            super.hitTestChildren(result, position: position),
      );

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) =>
      transform.multiply(_matrix);
}
