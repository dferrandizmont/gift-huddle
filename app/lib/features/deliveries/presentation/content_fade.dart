import 'package:flutter/material.dart';

import '../../../core/theme/regalos_motion.dart';

/// El fundido corto de lo que ocupa el sitio de otra cosa: otro año, o
/// «Regalos» por «Historial». Solo entra lo nuevo (lo de antes se va en el
/// acto), así no hay dos listas a la vez ni se pierde el desplazamiento. Con
/// «Reducir movimiento» no hay fundido.
class ContentFade {
  /// Crea el fundido, ya entero.
  ContentFade(TickerProvider vsync)
    : _controller = AnimationController(
        vsync: vsync,
        duration: RegalosMotion.fade,
        value: 1,
      );

  final AnimationController _controller;

  /// La opacidad de lo que entra.
  late final Animation<double> opacity = _controller.drive(
    CurveTween(curve: RegalosCurves.fold),
  );

  /// Funde lo que se va a pintar ahora.
  void run(BuildContext context) {
    if (RegalosMotion.of(context).reduce) {
      _controller.value = 1;
    } else {
      _controller.forward(from: 0);
    }
  }

  /// Suelta la animación.
  void dispose() => _controller.dispose();
}
