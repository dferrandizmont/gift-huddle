import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// El doble clic lento en la casilla de una tarjeta del tablero: el primero
/// avanza el regalo, que se va de carril, y el segundo caía en la casilla de la
/// tarjeta que sube a ese mismo sitio y la avanzaba también (QA 1.0.16, web
/// F1). Un segundo clic en **otra** tarjeta, en el mismo punto y dentro del
/// tiempo de un doble clic, no cuenta.
class BoardCircleClicks {
  /// El regalo del último clic que contó y dónde fue.
  String? _giftId;
  Offset? _at;

  /// Dónde se ha apretado ahora, a la espera de soltar.
  Offset? _down;

  /// Abierta mientras un clic puede ser el segundo de un doble clic.
  Timer? _window;

  /// El puntero se aprieta sobre una casilla, en [position] de la pantalla.
  void down(Offset position) => _down = position;

  /// Si el toque en la casilla de [giftId] vale. Sin puntero (teclado o lector
  /// de pantalla) vale siempre.
  bool accepts(String giftId) {
    final at = _down;
    _down = null;
    if (at == null) return true;
    final doubled =
        _window != null &&
        giftId != _giftId &&
        (at - _at!).distance <= kTouchSlop;
    if (!doubled) {
      _giftId = giftId;
      _at = at;
    }
    // Una ráfaga sigue siendo el mismo gesto: cada clic vuelve a contar.
    _window?.cancel();
    _window = Timer(kDoubleTapTimeout, () => _window = null);
    return !doubled;
  }

  /// Suelta el temporizador.
  void dispose() {
    _window?.cancel();
    _window = null;
  }
}

/// Una para todo el tablero: la segunda casilla es de otra tarjeta.
final boardCircleClicksProvider = Provider<BoardCircleClicks>((ref) {
  final clicks = BoardCircleClicks();
  ref.onDispose(clicks.dispose);
  return clicks;
});
