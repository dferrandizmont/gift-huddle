import 'package:flutter/material.dart';

/// El gesto de volver de iOS (arrastrar desde el borde izquierdo hacia la
/// derecha) para una tarjeta que no es una página.
///
/// Las tarjetas de los editores (`CardSheetRoute`) son rutas emergentes y iOS
/// no les da su gesto de volver: el arrastre desde el borde no hacía nada, ni
/// siquiera avisaba de los cambios sin guardar (QA 1.0.7 de iOS, m1). Una
/// franja de [edgeWidth] dp lo recoge y llama a [onBack], que es el mismo
/// cierre que la flecha («¿Descartar los cambios?» si hay cambios, y si no
/// cierra). Hay dos: en el borde de la tarjeta y, con [EdgeSwipeHost], en el
/// de la pantalla, que con la tarjeta centrada (iPad, iPhone apaisado) queda
/// lejos (QA 1.0.16 de iOS, N1).
///
/// Solo en iOS: en Android el gesto de volver del sistema ya pasa por
/// `PopScope`. La franja no recibe toques (solo arrastres horizontales), así
/// que no estorba a los campos ni a la lista, y no tiene semántica propia.
class EdgeSwipeBack extends StatefulWidget {
  /// Pone el gesto sobre [child].
  const EdgeSwipeBack({
    super.key,
    required this.onBack,
    required this.child,
    this.enabled = true,
  });

  /// Lo que se hace al completar el gesto.
  final VoidCallback onBack;

  /// La tarjeta.
  final Widget child;

  /// Si el gesto está activo (un editor que guarda no se cierra).
  final bool enabled;

  /// El ancho de la franja, como el del gesto del sistema.
  static const double edgeWidth = 24;

  /// Lo que hay que arrastrar para que cuente.
  static const double distance = 64;

  /// La velocidad que cuenta aunque se arrastre menos.
  static const double velocity = 700;

  @override
  State<EdgeSwipeBack> createState() => _EdgeSwipeBackState();
}

class _EdgeSwipeBackState extends State<EdgeSwipeBack> {
  _EdgeSwipeHostState? _host;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final host = context
        .dependOnInheritedWidgetOfExactType<_EdgeSwipeScope>()
        ?.host;
    if (host != _host) {
      _host?._cards.remove(this);
      _host = host?.._cards.add(this);
    }
  }

  @override
  void dispose() {
    _host?._cards.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (Theme.of(context).platform != TargetPlatform.iOS || !widget.enabled) {
      return widget.child;
    }
    return _withStrip(context, widget.child, () => widget.onBack());
  }
}

/// El gesto de volver en el borde de la pantalla: lo pone la ruta de la tarjeta
/// ([child], que la ocupa entera) y hace lo que diga el [EdgeSwipeBack] de
/// dentro.
class EdgeSwipeHost extends StatefulWidget {
  /// Pone la franja sobre [child].
  const EdgeSwipeHost({super.key, required this.child});

  /// La tarjeta, en su sitio de la pantalla.
  final Widget child;

  @override
  State<EdgeSwipeHost> createState() => _EdgeSwipeHostState();
}

class _EdgeSwipeHostState extends State<EdgeSwipeHost> {
  /// Las tarjetas de dentro que quieren el gesto; manda la última.
  final List<_EdgeSwipeBackState> _cards = <_EdgeSwipeBackState>[];

  void _back() {
    final card = _cards.lastOrNull;
    if (card != null && card.widget.enabled) card.widget.onBack();
  }

  @override
  Widget build(BuildContext context) => _EdgeSwipeScope(
    host: this,
    child: Theme.of(context).platform == TargetPlatform.iOS
        ? _withStrip(context, widget.child, _back)
        : widget.child,
  );
}

class _EdgeSwipeScope extends InheritedWidget {
  const _EdgeSwipeScope({required this.host, required super.child});

  final _EdgeSwipeHostState host;

  @override
  bool updateShouldNotify(_EdgeSwipeScope old) => host != old.host;
}

/// [child] con la franja del gesto en su borde de inicio.
Widget _withStrip(BuildContext context, Widget child, VoidCallback onBack) {
  // Hacia dentro: a la derecha en izquierda-a-derecha, a la izquierda en
  // derecha-a-izquierda.
  final sign = Directionality.of(context) == TextDirection.rtl ? -1.0 : 1.0;
  return Stack(
    fit: StackFit.passthrough,
    children: [
      child,
      PositionedDirectional(
        start: 0,
        top: 0,
        bottom: 0,
        width: EdgeSwipeBack.edgeWidth,
        child: _EdgeStrip(sign: sign, onBack: onBack),
      ),
    ],
  );
}

class _EdgeStrip extends StatefulWidget {
  const _EdgeStrip({required this.sign, required this.onBack});

  final double sign;
  final VoidCallback onBack;

  @override
  State<_EdgeStrip> createState() => _EdgeStripState();
}

class _EdgeStripState extends State<_EdgeStrip> {
  double _dragged = 0;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragStart: (_) => _dragged = 0,
      onHorizontalDragUpdate: (d) => _dragged += d.delta.dx * widget.sign,
      onHorizontalDragEnd: (d) {
        final fast =
            d.velocity.pixelsPerSecond.dx * widget.sign >=
            EdgeSwipeBack.velocity;
        final far = _dragged >= EdgeSwipeBack.distance;
        final forward = _dragged > 0;
        _dragged = 0;
        if (far || (fast && forward)) widget.onBack();
      },
      onHorizontalDragCancel: () => _dragged = 0,
    ),
  );
}
