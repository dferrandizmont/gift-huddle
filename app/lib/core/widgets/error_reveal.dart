import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../theme/regalos_motion.dart';

/// Tras un guardado que no sale, el campo que falla y su aviso a la vista,
/// por encima del botón y del teclado.
///
/// El aviso se pinta un cuadro después de pulsar «Guardar», y justo después la
/// hoja todavía cambia: sube o baja el teclado, la cabecera entra en la lista,
/// el aviso se despliega. Por eso [show] no mueve la lista una sola vez, sino
/// cada vez que la lista cambia, hasta que se toca o se arrastra. Fuera de ese
/// rato no mide nada. [watch] envuelve la lista.
class ErrorReveal {
  /// Lo que monta de más una lista perezosa después de un guardado fallido,
  /// para que el campo exista aunque quede lejos de lo que se ve.
  static const ScrollCacheExtent _cacheExtent = ScrollCacheExtent.pixels(4000);

  /// El aire que se deja por encima y por debajo de lo que se enseña.
  static const double _margin = 8;

  GlobalKey? _target;
  bool _fromTop = false;
  bool _queued = false;

  bool _used = false;

  /// La caché que pide la lista: la grande solo cuando ya ha habido un fallo
  /// que enseñar. Hasta entonces (y al guardar bien) la lista es la de siempre.
  ScrollCacheExtent? get listCacheExtent => _used ? _cacheExtent : null;

  /// Lleva la vista hasta [target] (el campo con su aviso). Lo mínimo desde
  /// donde está; con [fromTop], lo más cerca posible del principio. Con
  /// [focus], el cursor (o el foco del botón) se queda en lo que hay que
  /// corregir.
  Future<void> show(
    GlobalKey target, {
    bool fromTop = false,
    FocusNode? focus,
  }) async {
    _used = true;
    _target = target;
    _fromTop = fromTop;
    // El aviso aún no está pintado, y un campo recién desplegado tarda un par
    // de cuadros en existir.
    for (var i = 0; i < 4; i++) {
      await WidgetsBinding.instance.endOfFrame;
      if (_target != target) return;
      if (target.currentContext != null) break;
    }
    _apply();
    // Sin contexto, la hoja ya se ha cerrado y su nodo no se toca.
    if (target.currentContext != null) focus?.requestFocus();
  }

  void _clear() => _target = null;

  void _apply() {
    final context = _target?.currentContext;
    if (context == null || !context.mounted) return;
    final box = context.findRenderObject();
    final position = Scrollable.maybeOf(context)?.position;
    if (box is! RenderBox ||
        !box.hasSize ||
        position == null ||
        !position.hasContentDimensions) {
      return;
    }
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return;
    // El aire, solo el que quepa: nunca a costa de cortar el campo.
    final margin = ((position.viewportDimension - box.size.height) / 2).clamp(
      0.0,
      _margin,
    );
    final rect = Rect.fromLTRB(
      0,
      -margin,
      box.size.width,
      box.size.height + margin,
    );
    // Con el principio arriba del todo y con el final abajo del todo.
    final start = viewport.getOffsetToReveal(box, 0, rect: rect).offset;
    final end = viewport.getOffsetToReveal(box, 1, rect: rect).offset;
    final from = _fromTop ? 0.0 : position.pixels;
    // Si no caben los dos, manda el aviso, que va debajo del campo.
    final to = (end <= start ? from.clamp(end, start) : end).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if ((to - position.pixels).abs() < 0.5) return;
    // Sin animaciones salta: `animateTo` no admite una duración cero.
    if (RegalosMotion.of(context).reduce) {
      position.jumpTo(to);
    } else {
      position.animateTo(
        to,
        duration: RegalosSprings.snapDuration,
        curve: RegalosCurves.snap,
      );
    }
  }

  void _queue() {
    if (_target == null || _queued) return;
    _queued = true;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        _queued = false;
        _apply();
      })
      ..scheduleFrame();
  }

  /// La lista [child], vigilada: cuando cambia de tamaño (o acaba otro
  /// desplazamiento, como el del cursor) se vuelve a mirar; en cuanto se toca
  /// o se arrastra, se deja en paz.
  Widget watch(Widget child) => Listener(
    onPointerDown: (_) => _clear(),
    child: NotificationListener<UserScrollNotification>(
      onNotification: (n) {
        if (n.depth == 0 && n.direction != ScrollDirection.idle) _clear();
        return false;
      },
      child: NotificationListener<ScrollEndNotification>(
        onNotification: (n) {
          if (n.depth == 0) _queue();
          return false;
        },
        child: NotificationListener<ScrollMetricsNotification>(
          onNotification: (n) {
            if (n.depth == 0) _queue();
            return false;
          },
          child: child,
        ),
      ),
    ),
  );
}
