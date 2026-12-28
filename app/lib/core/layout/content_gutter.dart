import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/regalos_motion.dart';
import 'content_width.dart';

/// Da a [builder] el margen que queda a cada lado de una columna de
/// [maxWidth] centrada en el sitio que le dan a este widget
/// (`ContentWidth.gutter`). Cero si la columna cabe entera: en el móvil.
///
/// Es para lo que no se puede envolver en `ContentWidth`: una lista que debe
/// seguir desplazándose al arrastrar por los márgenes (el margen va como
/// `padding`).
///
/// Mide con las restricciones de la maquetación, no con
/// `PaneScope.widthOf`: una pantalla que sigue montada debajo de otra (la
/// lista bajo su detalle) se reconstruye cuando cambia el panel, pero se
/// maqueta con las restricciones de la última vez que estuvo a la vista. Con
/// el ancho heredado, al pasar de móvil a tablet el margen nuevo no cabe en
/// el ancho viejo y el contenido se queda sin sitio; así, margen y ancho
/// salen siempre de la misma medida.
class ContentGutter extends StatelessWidget {
  const ContentGutter({
    super.key,
    required this.maxWidth,
    required this.builder,
  });

  /// Ancho máximo de la columna. Las medidas están en `RegalosLayout`.
  final double maxWidth;

  /// Construye el hijo con el margen de cada lado.
  final Widget Function(BuildContext context, double gutter) builder;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) =>
        builder(context, ContentWidth.gutter(constraints.maxWidth, maxWidth)),
  );
}

/// Un `ListView` cuyo contenido va en una columna de [maxWidth] centrada: el
/// margen de [ContentGutter] se suma a [padding] por los dos lados, así que
/// la lista ocupa todo el sitio y se desplaza también arrastrando por los
/// márgenes. Por debajo de [maxWidth] es un `ListView` con [padding], sin más.
class ContentListView extends StatelessWidget {
  const ContentListView({
    super.key,
    required this.maxWidth,
    this.padding = EdgeInsets.zero,
    this.storageKey,
    this.controller,
    required this.children,
  });

  /// Ancho máximo de la columna. Las medidas están en `RegalosLayout`.
  final double maxWidth;

  /// Quien sigue o gobierna el desplazamiento de la lista, o `null`.
  final ScrollController? controller;

  /// El relleno de la lista sin contar el margen de la columna.
  final EdgeInsets padding;

  /// Si la posición de la lista se guarda en el `PageStorage` que haya por
  /// encima (y se recupera al volver a montarla). Con dos paneles, Personas
  /// la monta en una página u otra según la ventana.
  final PageStorageKey<String>? storageKey;

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => ContentGutter(
    maxWidth: maxWidth,
    builder: (context, gutter) => ListView(
      key: storageKey,
      controller: controller,
      padding: padding + EdgeInsets.symmetric(horizontal: gutter),
      children: children,
    ),
  );
}

/// Como [ContentListView], con slivers: para las listas largas, que solo
/// construyen lo que se ve. El margen y [padding] rodean a cada sliver.
class ContentSliverView extends StatelessWidget {
  const ContentSliverView({
    super.key,
    required this.maxWidth,
    this.padding = EdgeInsets.zero,
    this.storageKey,
    this.controller,
    this.semanticChildCount,
    required this.slivers,
  });

  /// Ancho máximo de la columna. Las medidas están en `RegalosLayout`.
  final double maxWidth;

  /// Quien sigue o gobierna el desplazamiento de la lista, o `null`.
  final ScrollController? controller;

  /// El relleno de la lista sin contar el margen de la columna.
  final EdgeInsets padding;

  /// Como [ContentListView.storageKey].
  final PageStorageKey<String>? storageKey;

  /// Cuántos elementos tiene la lista, para el lector de pantalla.
  final int? semanticChildCount;

  final List<Widget> slivers;

  @override
  Widget build(BuildContext context) => ContentGutter(
    maxWidth: maxWidth,
    builder: (context, gutter) {
      final sides = EdgeInsets.only(
        left: padding.left + gutter,
        right: padding.right + gutter,
      );
      return CustomScrollView(
        key: storageKey,
        controller: controller,
        semanticChildCount: semanticChildCount,
        slivers: [
          if (padding.top > 0)
            SliverToBoxAdapter(child: SizedBox(height: padding.top)),
          for (final sliver in slivers)
            SliverPadding(padding: sides, sliver: sliver),
          if (padding.bottom > 0)
            SliverToBoxAdapter(child: SizedBox(height: padding.bottom)),
        ],
      );
    },
  );
}

/// Dónde va el «+» de un `Scaffold` con una columna de [maxWidth] centrada en
/// su cuerpo (dentro de la zona segura): a su distancia de siempre del borde
/// de la columna, y no del borde del panel. Sin margen, donde lo pone el
/// `Scaffold`.
///
/// Con poco alto (un móvil tumbado) el «+» tapaba el texto de las tarjetas:
/// si cabe entero en el margen de al lado, con un poco de aire a cada lado,
/// sale de la columna. Hace falta una posición propia porque ahí puede quedar
/// a menos de los 16 que el `Scaffold` deja hasta el borde.
class ContentFabLocation extends StandardFabLocation with FabFloatOffsetY {
  const ContentFabLocation(this.maxWidth);

  /// Ancho máximo de la columna. Las medidas están en `RegalosLayout`.
  final double maxWidth;

  /// Por debajo de este alto del `Scaffold`, el botón sale de la columna.
  static const double _shortHeight = 500;

  /// El aire mínimo a cada lado del botón para que salga.
  static const double _minAir = 4;

  @override
  double getOffsetX(ScaffoldPrelayoutGeometry geometry, double adjustment) {
    final safeLeft = geometry.minInsets.left;
    final safeRight = geometry.scaffoldSize.width - geometry.minInsets.right;
    final gutter = ContentWidth.gutter(safeRight - safeLeft, maxWidth);
    final width = geometry.floatingActionButtonSize.width;
    final beside =
        geometry.scaffoldSize.height < _shortHeight &&
        gutter >= width + 2 * _minAir;
    // Del borde de la columna al botón: hacia dentro, el margen de siempre;
    // hacia fuera, centrado en el margen sin pasar de ese mismo aire.
    final inset = beside
        ? -width - math.min(kFloatingActionButtonMargin, (gutter - width) / 2)
        : kFloatingActionButtonMargin;
    return switch (geometry.textDirection) {
      TextDirection.ltr => safeRight - gutter - width - inset,
      TextDirection.rtl => safeLeft + gutter + inset,
    };
  }

  @override
  bool operator ==(Object other) =>
      other is ContentFabLocation && other.maxWidth == maxWidth;

  @override
  int get hashCode => Object.hash(ContentFabLocation, maxWidth);

  @override
  String toString() => 'ContentFabLocation($maxWidth)';
}

/// El «+» de un `Scaffold` (u otro botón flotante). Dónde va lo decide
/// [ContentFabLocation].
///
/// Con el teclado abierto (o con [hidden]: la búsqueda) se esconde: el
/// `Scaffold` lo sube encima del teclado y taparía justo lo que se está
/// escribiendo o buscando. Vuelve al cerrarse el teclado.
class ContentFloatingButton extends StatefulWidget {
  const ContentFloatingButton({
    super.key,
    required this.child,
    this.hidden = false,
  });

  final Widget child;

  /// Si se esconde aunque no haya teclado.
  final bool hidden;

  @override
  State<ContentFloatingButton> createState() => _ContentFloatingButtonState();
}

class _ContentFloatingButtonState extends State<ContentFloatingButton>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // El teclado se lee de la vista y no de `MediaQuery`: el `Scaffold` de
  // abajo ya se lo ha quitado a lo que lleva dentro.
  bool _keyboard = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _keyboard = View.of(context).viewInsets.bottom > 0;
  }

  // Solo se repinta si el teclado se abre o se cierra (no con cada cambio
  // de métricas: giros, barras...).
  @override
  void didChangeMetrics() {
    if (!mounted) {
      return;
    }
    final keyboard = View.of(context).viewInsets.bottom > 0;
    if (keyboard != _keyboard) {
      setState(() => _keyboard = keyboard);
    }
  }

  @override
  Widget build(BuildContext context) {
    final hide = widget.hidden || _keyboard;
    final reduce = RegalosMotion.of(context).reduce;
    return ExcludeFocus(
      excluding: hide,
      child: ExcludeSemantics(
        excluding: hide,
        child: IgnorePointer(
          ignoring: hide,
          child: AnimatedOpacity(
            opacity: hide ? 0 : 1,
            duration: RegalosMotion.fade,
            child: AnimatedScale(
              scale: hide && !reduce ? 0.85 : 1,
              duration: RegalosCurves.foldDuration,
              curve: RegalosCurves.fold,
              child: widget.child,
            ),
          ),
        ),
      ),
    );
  }
}
