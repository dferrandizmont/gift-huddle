import 'package:flutter/foundation.dart';

import 'stagger.dart';

/// El desbloqueo en cascada (§1+.4 de la guía de movimiento):
/// debajo del candado que se va, la app no aparece entera. La puerta de
/// bloqueo llama a [play] al desbloquear desde la pantalla de bloqueo (nunca al
/// volver sin bloqueo):
///
/// - la entrada escalonada de la pantalla que se ve se repite con
///   [baseDelay] de retardo base (cabecera, cuenta atrás y filas, a [step]),
///   y
/// - la cuenta atrás rueda desde vacío a los [countdownDelay] ([epoch] avisa
///   a quien tenga cifras que rodar).
///
/// Tras el desbloqueo la gente ya está mirando la pantalla (el sistema les
/// hizo esperar la cara o el PIN), así que la cascada es la misma de siempre,
/// con el mismo muelle y la misma subida, pero comprimida: la última fila
/// asienta a unos 240 ms del primer fotograma (la entrada normal, a 24 ms y
/// 571 ms de vuelo, tarda unos 930 ms) y las primeras filas se leen casi
/// enteras a los 100 ms. Solo cambia esta repetición: la entrada normal de
/// cada pantalla sigue con los tiempos del [StaggerScope].
abstract final class UnlockCascade {
  /// Retardo base de la entrada de los bloques (el candado aún se va).
  static const Duration baseDelay = Duration(milliseconds: 40);

  /// Retardo entre un bloque y el siguiente.
  static const Duration step = Duration(milliseconds: 10);

  /// Lo que dura el vuelo de cada bloque (el muelle `flight`, comprimido).
  static const Duration flight = Duration(milliseconds: 130);

  /// Cuántos bloques tienen retardo propio: del octavo en adelante, juntos.
  static const int maxItems = 8;

  /// Cuándo empieza a rodar la cuenta atrás.
  static const Duration countdownDelay = Duration(milliseconds: 60);

  /// Sube en cada cascada. Las cifras que ruedan lo escuchan.
  static final ValueNotifier<int> epoch = ValueNotifier<int>(0);

  /// Lanza la cascada sobre lo que se ve ahora.
  static void play() {
    StaggerScope.replayVisible(
      delay: baseDelay,
      step: step,
      flight: flight,
      maxItems: maxItems,
    );
    epoch.value++;
  }
}
