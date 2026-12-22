import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Un fundido sin capa fuera de pantalla, para lo que tiene detrás un color
/// liso y opaco.
///
/// Fundir con `FadeTransition` u `Opacity` obliga a pintar el hijo aparte
/// (`saveLayer`); con muchos bloques a medias a la vez (la entrada de Reparto)
/// eso no cabe en un fotograma de 120 Hz. Aquí el hijo se pinta entero y
/// encima va un rectángulo de [color] con alfa 1 − opacidad: si detrás solo
/// está [color], el píxel que sale es el mismo. A opacidad 0 no se pinta nada y
/// a 1, solo el hijo. La semántica y los toques, como `FadeTransition`.
///
/// Sin [color] (o bajo un [FlatBackdrop] que dice que lo de detrás no es liso)
/// funde con una capa de opacidad; el árbol no cambia de forma al pasar de un
/// modo a otro, así que el hijo conserva su estado.
///
/// El velo no es un límite de repintado: cambiar la opacidad repinta hasta el
/// límite de encima, así que quien lo use mete en [child] un `RepaintBoundary`
/// (o algo que ya lo sea) para que el contenido no se vuelva a pintar en cada
/// fotograma, y si encima no hay ya uno, un [AnimatingBoundary] para que no se
/// repinte la pantalla.
///
/// El rectángulo ocupa el sitio del hijo más [margin]. Lo que el hijo pinte
/// fuera de él no se funde, y lo que otro haya pintado antes dentro de él
/// queda velado: [margin] tiene que ceñirse a lo que se ve.
class FlatFade extends SingleChildRenderObjectWidget {
  /// Crea el fundido.
  const FlatFade({
    super.key,
    required this.opacity,
    required this.color,
    this.margin = EdgeInsets.zero,
    super.child,
  });

  /// La opacidad, de 0 a 1.
  final Animation<double> opacity;

  /// El color del fondo liso que hay detrás (opaco), o `null` si no lo hay.
  final Color? color;

  /// Cuánto se sale el velo del sitio del hijo por cada lado (negativo: se
  /// queda dentro).
  final EdgeInsets margin;

  /// Para las pruebas que comparan píxeles: todos funden con capa.
  @visibleForTesting
  static bool debugAlwaysUseLayer = false;

  Color? _colorOf(BuildContext context) =>
      FlatBackdrop.of(context) && !debugAlwaysUseLayer ? color : null;

  @override
  RenderFlatFade createRenderObject(BuildContext context) => RenderFlatFade(
    opacity: opacity,
    color: _colorOf(context),
    margin: margin,
  );

  @override
  void updateRenderObject(BuildContext context, RenderFlatFade renderObject) {
    renderObject
      ..opacity = opacity
      ..color = _colorOf(context)
      ..margin = margin;
  }
}

/// El margen del velo de una entrada: 1 px a la derecha y abajo, donde un
/// borde del contenido puede caer a medio píxel. Por ahí solo quedan
/// hermanos que se pintan después, así que no vela nada ajeno.
const EdgeInsets kEntranceVeilMargin = EdgeInsets.only(right: 1, bottom: 1);

/// Dice a los [FlatFade] de debajo si lo que tienen detrás sigue siendo liso.
/// Con [flat] a `false` (una vista que se va por encima de la que llega, unos
/// nombres inclinados que pisan a los de al lado) funden con capa. Un `false`
/// de más arriba manda sobre un `true` de dentro.
class FlatBackdrop extends StatelessWidget {
  /// Crea el aviso.
  const FlatBackdrop({super.key, required this.flat, required this.child});

  /// Si lo de detrás es liso.
  final bool flat;

  /// Lo que hay debajo.
  final Widget child;

  /// Si [context] está sobre un fondo liso (lo está si nadie dice lo
  /// contrario).
  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_FlatData>()?.flat ?? true;

  @override
  Widget build(BuildContext context) =>
      _FlatData(flat: of(context) && flat, child: child);
}

class _FlatData extends InheritedWidget {
  const _FlatData({required this.flat, required super.child});

  final bool flat;

  @override
  bool updateShouldNotify(_FlatData old) => flat != old.flat;
}

/// El objeto de pintura de [FlatFade].
class RenderFlatFade extends RenderProxyBox {
  /// Crea el objeto.
  RenderFlatFade({
    required Animation<double> opacity,
    required Color? color,
    required this._margin,
  }) : assert(color == null || color.a == 1, 'FlatFade pide un fondo opaco'),
       _opacity = opacity,
       _color = color,
       _alpha = _alphaOf(opacity.value);

  final LayerHandle<OpacityLayer> _layer = LayerHandle<OpacityLayer>();

  int _alpha;

  static int _alphaOf(double value) =>
      Color.getAlphaFromOpacity(value.clamp(0.0, 1.0));

  /// La opacidad.
  Animation<double> get opacity => _opacity;
  Animation<double> _opacity;
  set opacity(Animation<double> value) {
    if (identical(value, _opacity)) {
      return;
    }
    if (attached) {
      _opacity.removeListener(_update);
      value.addListener(_update);
    }
    _opacity = value;
    _update();
  }

  /// El color de detrás, o `null` para fundir con capa.
  Color? get color => _color;
  Color? _color;
  set color(Color? value) {
    assert(value == null || value.a == 1, 'FlatFade pide un fondo opaco');
    if (value == _color) {
      return;
    }
    final needed = alwaysNeedsCompositing;
    _color = value;
    if (needed != alwaysNeedsCompositing) {
      markNeedsCompositingBitsUpdate();
    }
    markNeedsPaint();
  }

  /// El margen del velo.
  EdgeInsets get margin => _margin;
  EdgeInsets _margin;
  set margin(EdgeInsets value) {
    if (value == _margin) {
      return;
    }
    _margin = value;
    markNeedsPaint();
  }

  void _update() {
    final alpha = _alphaOf(_opacity.value);
    if (alpha == _alpha) {
      return;
    }
    if (alpha == 0 || _alpha == 0) {
      markNeedsSemanticsUpdate();
    }
    final needed = alwaysNeedsCompositing;
    _alpha = alpha;
    if (needed != alwaysNeedsCompositing) {
      markNeedsCompositingBitsUpdate();
    }
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing =>
      child != null && _color == null && _alpha > 0 && _alpha < 255;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _opacity.addListener(_update);
    _update();
  }

  @override
  void detach() {
    _opacity.removeListener(_update);
    super.detach();
  }

  @override
  void dispose() {
    _layer.layer = null;
    super.dispose();
  }

  @override
  bool paintsChild(RenderBox child) => _alpha > 0;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null || _alpha == 0) {
      _layer.layer = null;
      return;
    }
    final color = _color;
    if (color == null && _alpha < 255) {
      _layer.layer = context.pushOpacity(
        offset,
        _alpha,
        super.paint,
        oldLayer: _layer.layer,
      );
      return;
    }
    _layer.layer = null;
    super.paint(context, offset);
    if (color != null && _alpha < 255) {
      context.canvas.drawRect(
        _margin.inflateRect(offset & size),
        Paint()..color = color.withAlpha(255 - _alpha),
      );
    }
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (child != null && _alpha != 0) {
      visitor(child!);
    }
  }
}

/// Un `RepaintBoundary` que solo lo es mientras [animation] está en marcha: lo
/// que se mueve o se funde dentro repinta solo esto, y en reposo no queda
/// ninguna capa de más.
class AnimatingBoundary extends SingleChildRenderObjectWidget {
  /// Crea el límite.
  const AnimatingBoundary({super.key, required this.animation, super.child});

  /// La animación que manda (su estado, no su valor).
  final Animation<double> animation;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderAnimatingBoundary(animation);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderAnimatingBoundary).animation = animation;
  }
}

class _RenderAnimatingBoundary extends RenderProxyBox {
  _RenderAnimatingBoundary(Animation<double> animation)
    : _animation = animation,
      _animating = animation.status.isAnimating;

  Animation<double> _animation;
  set animation(Animation<double> value) {
    if (identical(value, _animation)) {
      return;
    }
    if (attached) {
      _animation.removeStatusListener(_onStatus);
      value.addStatusListener(_onStatus);
    }
    _animation = value;
    _sync();
  }

  bool _animating;

  void _onStatus(AnimationStatus status) => _sync();

  void _sync() {
    final animating = _animation.status.isAnimating;
    if (animating == _animating) {
      return;
    }
    _animating = animating;
    if (child != null) {
      markNeedsCompositingBitsUpdate();
      markNeedsPaint();
    }
  }

  @override
  bool get isRepaintBoundary => child != null && _animating;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _animation.addStatusListener(_onStatus);
    _sync();
  }

  @override
  void detach() {
    _animation.removeStatusListener(_onStatus);
    super.detach();
  }
}
