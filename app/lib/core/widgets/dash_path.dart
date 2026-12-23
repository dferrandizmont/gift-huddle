import 'dart:ui';

/// Los trazos ya cortados, del más antiguo al más reciente.
final Map<Object, Path> _cache = <Object, Path>{};

/// Cuántos se guardan: las celdas, los avatares y los círculos de una pantalla
/// comparten unas pocas medidas; más es una animación que cambia de tamaño.
const int _cacheLimit = 48;

/// El trazo discontinuo de [outline] en un solo `Path`: rayas de [dash] con
/// huecos de [gap].
///
/// Pintar cada raya con su propio `drawPath` costaba más que todo lo demás de
/// la pantalla: una celda vacía de Reparto lleva 33 y puede haber cincuenta a
/// la vez. [key] identifica la forma ([outline] solo se llama la primera vez).
Path dashedPath(
  Object key,
  Path Function() outline, {
  required double dash,
  required double gap,
}) {
  final found = _cache.remove(key);
  if (found != null) {
    return _cache[key] = found;
  }
  final out = Path();
  for (final metric in outline().computeMetrics()) {
    for (var d = 0.0; d < metric.length; d += dash + gap) {
      out.addPath(
        metric.extractPath(d, (d + dash).clamp(0.0, metric.length)),
        Offset.zero,
      );
    }
  }
  if (_cache.length >= _cacheLimit) {
    _cache.remove(_cache.keys.first);
  }
  return _cache[key] = out;
}
