import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../layout/pane_scope.dart';
import '../layout/window_class.dart';
import '../theme/regalos_motion.dart';
import '../theme/regalos_shape.dart';

/// Muestra un aviso con el movimiento de la app (§2.5 de
/// la guía de movimiento): entra con `snap` en 375 ms y se va con
/// `fold` en 200 ms. Si ya había un aviso, el viejo se va y entra el nuevo.
/// Con «Reducir movimiento», fundido de 150 ms.
///
/// Desde 600 dp mide 480 y va centrado en el área de contenido
/// ([regalosSnackBar]). En el móvil, de lado a lado con su margen, como
/// siempre.
///
/// Todas las llamadas a `showSnackBar` de la app pasan por aquí.
ScaffoldFeatureController<SnackBar, SnackBarClosedReason> showRegalosSnackBar(
  BuildContext context,
  SnackBar snackBar,
) {
  final style = regalosSnackBarStyle(context);
  final messenger = ScaffoldMessenger.of(context)..hideCurrentSnackBar();
  return messenger.showSnackBar(
    regalosSnackBar(context, snackBar),
    snackBarAnimationStyle: style,
  );
}

/// El estilo de animación de los avisos (para quien ya tiene su
/// `ScaffoldMessenger`).
AnimationStyle regalosSnackBarStyle(BuildContext context) {
  final motion = RegalosMotion.of(context);
  return motion.reduce
      ? const AnimationStyle(
          duration: RegalosMotion.fade,
          reverseDuration: RegalosMotion.fade,
          curve: Curves.linear,
          reverseCurve: Curves.linear,
        )
      : AnimationStyle(
          duration: RegalosSprings.snapDuration,
          curve: RegalosCurves.snap,
          reverseDuration: const Duration(milliseconds: 200),
          reverseCurve: RegalosCurves.fold,
        );
}

/// [snackBar] con las medidas de tablet (la guía de diseño para tablet,
/// §2.2): 480 de ancho, abajo y centrado en el área de contenido. En una
/// ventana de menos de 600 dp de ancho lo devuelve tal cual.
///
/// El aviso lo pinta el `Scaffold` raíz, que con pestañas es el de la app
/// entera, raíl incluido: [besideRail] dice si es ese (por defecto, si
/// [context] está en un panel) y entonces el aviso se desplaza medio raíl
/// para quedar centrado en el área de contenido y no en la ventana. Una ruta
/// con su propio `Scaffold` (el editor, el primer uso) lo centra en sí misma.
///
/// Para quien enseña el aviso con su propio `ScaffoldMessenger`; lo demás usa
/// [showRegalosSnackBar].
SnackBar regalosSnackBar(
  BuildContext context,
  SnackBar snackBar, {
  bool? besideRail,
  double? clearance,
}) {
  // Como las columnas y las hojas, va por ancho: por debajo de 600 dp no
  // cambia nada, salvo que la pantalla lleve un botón flotante abajo: el aviso
  // se sube sobre él ([SnackBarClearance]) y no queda encima de su «+».
  final lift = clearance ?? SnackBarClearance.of(context);
  if (lift > 0 &&
      MediaQuery.sizeOf(context).width < RegalosBreakpoints.medium &&
      snackBar.width == null &&
      snackBar.margin == null &&
      snackBar.behavior != SnackBarBehavior.fixed) {
    return _resized(snackBar, margin: EdgeInsets.fromLTRB(15, 5, 15, lift));
  }
  if (MediaQuery.sizeOf(context).width < RegalosBreakpoints.medium ||
      snackBar.width != null ||
      snackBar.margin != null ||
      snackBar.behavior == SnackBarBehavior.fixed) {
    return snackBar;
  }
  final shifted =
      WindowClass.of(context).usesRail &&
      (besideRail ?? PaneScope.anchorOf(context) != null);
  final rail = shifted ? RegalosLayout.railWidth : 0.0;
  // Con botón flotante también se sube en la tablet: sus 480 lo pisaban. Lo
  // que falta sobre el margen de abajo que el aviso ya lleva.
  final below = math.max(
    0.0,
    lift -
        (Theme.of(context).snackBarTheme.insetPadding?.bottom ?? _bottomMargin),
  );
  if (rail == 0 && below == 0) {
    return _resized(snackBar, width: RegalosLayout.snackBarWidth);
  }
  // El `Scaffold` solo sabe centrar el aviso en sí mismo y no admite ancho y
  // margen a la vez. Se le da un aviso más grande que solo pinta (y solo
  // recibe toques) en su parte: la que no cae del lado del raíl, que mide 480
  // y queda centrada en el área de contenido, y la que queda sobre el botón.
  // Con el ancho fijo, también se mantiene al girar.
  final shape =
      snackBar.shape ??
      Theme.of(context).snackBarTheme.shape ??
      const RoundedRectangleBorder(borderRadius: RegalosShape.card);
  // El hueco de abajo va en el margen interior del aviso, por fuera del texto
  // y de la acción, para que los dos sigan alineados; entonces el aire del
  // texto lo pone el contenido.
  final air = below > 0 ? _contentAir : 0.0;
  return _resized(
    snackBar,
    width: RegalosLayout.snackBarWidth + rail,
    shape: _InsetShape(
      shape,
      EdgeInsetsDirectional.only(start: rail, bottom: below),
    ),
    padding: below == 0
        ? null
        : EdgeInsetsDirectional.only(
            start: _contentStart,
            end: snackBar.action != null ? _actionEnd : _contentStart,
            bottom: below,
          ),
    content: Padding(
      padding: EdgeInsetsDirectional.only(start: rail, top: air, bottom: air),
      child: snackBar.content,
    ),
    hitTestBehavior: HitTestBehavior.deferToChild,
  );
}

/// Las medidas de un aviso flotante de Material, para rehacerlas cuando hay
/// que darle un margen interior: el margen de abajo, el del texto a los lados
/// y arriba y abajo, y el del final si lleva acción (con ese, «Deshacer» queda
/// a la misma distancia del borde).
const double _bottomMargin = 10;
const double _contentStart = 16;
const double _contentAir = 14;
const double _actionEnd = 16 / 3;

/// Una copia de [snackBar] con otra [action] y todo lo demás igual.
SnackBar snackBarWithAction(SnackBar snackBar, SnackBarAction action) =>
    _resized(snackBar, width: snackBar.width, action: action);

/// Una copia de [snackBar] con otro ancho y, si se dan, otros márgenes, otra
/// forma, otro contenido, otra acción y otra manera de recibir toques.
SnackBar _resized(
  SnackBar snackBar, {
  double? width,
  EdgeInsetsGeometry? margin,
  EdgeInsetsGeometry? padding,
  ShapeBorder? shape,
  Widget? content,
  HitTestBehavior? hitTestBehavior,
  SnackBarAction? action,
}) => SnackBar(
  key: snackBar.key,
  content: content ?? snackBar.content,
  backgroundColor: snackBar.backgroundColor,
  elevation: snackBar.elevation,
  padding: padding ?? snackBar.padding,
  width: width,
  margin: margin ?? snackBar.margin,
  shape: shape ?? snackBar.shape,
  hitTestBehavior: hitTestBehavior ?? snackBar.hitTestBehavior,
  behavior: snackBar.behavior,
  action: action ?? snackBar.action,
  actionOverflowThreshold: snackBar.actionOverflowThreshold,
  showCloseIcon: snackBar.showCloseIcon,
  closeIconColor: snackBar.closeIconColor,
  duration: snackBar.duration,
  persist: snackBar.persist,
  animation: snackBar.animation,
  onVisible: snackBar.onVisible,
  dismissDirection: snackBar.dismissDirection,
  clipBehavior: snackBar.clipBehavior,
);

/// El hueco que los avisos de la pantalla de [child] dejan abajo para no
/// quedar encima de su botón flotante (el «+» de la página de una persona):
/// sin él, el área de «Deshacer» se solapa con el botón y un toque que llega
/// justo cuando el aviso se va abre «Nuevo regalo».
///
/// Solo cuenta por debajo de 600 dp, donde el aviso va de lado a lado.
class SnackBarClearance extends InheritedWidget {
  /// Crea el hueco de [bottom] puntos sobre el borde de abajo del aviso.
  const SnackBarClearance({
    super.key,
    required this.bottom,
    required super.child,
  });

  /// Lo que se sube el aviso: botón flotante (56) + su margen (16) + aire.
  static const double overFab = 80;

  /// Los puntos que se sube el aviso.
  final double bottom;

  /// El hueco que rige para [context]; 0 si ninguna pantalla lo pide.
  static double of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SnackBarClearance>()?.bottom ??
      0;

  @override
  bool updateShouldNotify(SnackBarClearance old) => old.bottom != bottom;
}

/// El hueco de la pantalla desde la que se abrió una ruta (el editor de un
/// regalo), para los avisos que la ruta enseña cuando ya se ha ido: caen sobre
/// esa pantalla, no sobre la ruta, así que llevan su hueco ([SnackBarClearance])
/// y no el de la ruta, que no tiene botón flotante.
class SnackBarOriginClearance extends InheritedWidget {
  /// Guarda el hueco [bottom] de la pantalla de origen para [child].
  const SnackBarOriginClearance({
    super.key,
    required this.bottom,
    required super.child,
  });

  /// Los puntos que se sube el aviso sobre la pantalla de origen.
  final double bottom;

  /// El hueco de la pantalla de origen de la ruta de [context]; 0 si no lo hay.
  static double of(BuildContext context) =>
      context
          .getInheritedWidgetOfExactType<SnackBarOriginClearance>()
          ?.bottom ??
      0;

  @override
  bool updateShouldNotify(SnackBarOriginClearance old) => old.bottom != bottom;
}

/// La forma [shape] metida [inset] hacia dentro de su rectángulo: lo que queda
/// fuera no se pinta, no hace sombra y deja pasar los toques.
class _InsetShape extends ShapeBorder {
  const _InsetShape(this.shape, this.inset);

  final ShapeBorder shape;
  final EdgeInsetsGeometry inset;

  Rect _inner(Rect rect, TextDirection? textDirection) =>
      inset.resolve(textDirection ?? TextDirection.ltr).deflateRect(rect);

  @override
  EdgeInsetsGeometry get dimensions => shape.dimensions.add(inset);

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) => shape
      .getInnerPath(_inner(rect, textDirection), textDirection: textDirection);

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) => shape
      .getOuterPath(_inner(rect, textDirection), textDirection: textDirection);

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) => shape
      .paint(canvas, _inner(rect, textDirection), textDirection: textDirection);

  @override
  ShapeBorder scale(double t) => _InsetShape(shape.scale(t), inset * t);

  @override
  bool operator ==(Object other) =>
      other is _InsetShape && other.shape == shape && other.inset == inset;

  @override
  int get hashCode => Object.hash(shape, inset);
}
