import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../family/application/family_providers.dart';

/// Las medidas del tablero de la web de escritorio, todas en puntos lógicos
/// (ya sin la escala de interfaz) y a partir del ancho de la ventana W
/// (la guía de diseño de escritorio, «Reglas»).
///
/// Puro Dart: se prueba sin montar nada.
abstract final class BoardMetrics {
  /// La barra lateral desplegada, desde [wideFrom].
  static const double sidebarWide = 264;

  /// La barra lateral desplegada en una ventana de menos de [wideFrom].
  static const double sidebarNarrow = 232;

  /// La barra lateral plegada: un raíl de iconos y avatares.
  static const double sidebarRail = 64;

  /// Desde este ancho el margen y la barra son los grandes.
  static const double wideFrom = 1600;

  /// Hasta este ancho el margen es de [marginMid].
  static const double midUntil = 2400;

  /// Margen de los lados por debajo de [wideFrom].
  static const double marginNarrow = 24;

  /// Margen de los lados hasta [midUntil].
  static const double marginMid = 32;

  /// Margen de los lados por encima.
  static const double marginWide = 40;

  /// El editor no baja de esto…
  static const double editorMin = 400;

  /// …ni pasa de esto.
  static const double editorMax = 480;

  /// El editor empuja el contenido solo si quedan unos 1100 para los
  /// carriles (4·248 más los huecos y «Listo» plegado); si no, se superpone.
  static const double lanesRoom = 1100;

  /// Por encima de este ancho lógico la composición se centra y lo que sobra
  /// queda en el color de fondo. No se llega con una pantalla de 34″.
  static const double maxComposition = 3840;

  /// El ancho de la barra desplegada para una ventana de [window].
  static double sidebarFor(double window) =>
      window < wideFrom ? sidebarNarrow : sidebarWide;

  /// El margen de los lados para una ventana de [window].
  static double marginFor(double window) => window < wideFrom
      ? marginNarrow
      : (window <= midUntil ? marginMid : marginWide);

  /// El ancho del editor abierto: `clamp(0,17·W, 400, 480)`.
  static double editorWidthFor(double window) =>
      math.min(editorMax, math.max(editorMin, 0.17 * window));

  /// Si el editor abierto empuja el contenido (hay sitio para los carriles) o
  /// se superpone con sombra.
  static bool editorPushes(double window, {required double sidebar}) {
    final room =
        window - sidebar - editorWidthFor(window) - 2 * marginFor(window);
    return room >= lanesRoom;
  }
}

/// Si la barra lateral está plegada a un raíl de [BoardMetrics.sidebarRail].
/// Se recuerda mientras dura la sesión.
class BoardSidebarCollapsed extends Notifier<bool> {
  @override
  bool build() => false;

  /// Pliega o despliega la barra.
  void toggle() => state = !state;
}

/// Si la barra lateral está plegada.
final boardSidebarCollapsedProvider =
    NotifierProvider<BoardSidebarCollapsed, bool>(BoardSidebarCollapsed.new);

/// La persona por la que se filtran los carriles de «Hoy» (`null`: todas), para
/// arrastrar regalos de un carril a otro con una lista corta. Se recuerda
/// mientras dura la sesión.
class BoardPersonFilter extends Notifier<String?> {
  @override
  String? build() {
    ref.listen(recipientsProvider, (_, people) {
      if (state != null && !people.any((person) => person.id == state)) {
        state = null;
      }
    });
    return null;
  }

  /// Filtra por [personId], o quita el filtro con `null`.
  void choose(String? personId) => state = personId;
}

/// La persona elegida en el filtro de «Hoy», o `null` si se ven todas.
final boardPersonFilterProvider = NotifierProvider<BoardPersonFilter, String?>(
  BoardPersonFilter.new,
);

/// El regalo marcado con el teclado (↑ y ↓ recorren los regalos de la
/// pantalla). Cada pantalla le cuenta en qué orden salen sus regalos; solo
/// notifica cuando cambia la marca, no al contar el orden.
class BoardGiftCursor extends ChangeNotifier {
  // El orden de cada pantalla montada: las secciones escondidas no se vuelven
  // a construir al volver, así que se guardan todos y vale el de la que se ve.
  final Map<Object, ({List<String> ids, bool Function() visible})> _orders = {};
  String? _current;

  List<String> get _order {
    for (final order in _orders.values) {
      if (order.visible()) {
        return order.ids;
      }
    }
    return const <String>[];
  }

  /// El regalo marcado, o `null`.
  String? get current => _current;

  /// Si [id] está en la pantalla que se ve: los atajos solo actúan sobre lo
  /// que se ve.
  bool shows(String id) => _order.contains(id);

  /// Anota los regalos de la pantalla [owner], por orden; [visible] dice si se
  /// está viendo (solo se pregunta al usar las flechas y al anotar). Se llama
  /// al construir: no notifica. Si el marcado no está en la que se ve, la
  /// marca se quita.
  void register(
    Object owner,
    List<String> ids, {
    required bool Function() visible,
  }) {
    _orders[owner] = (ids: ids, visible: visible);
    if (_current != null && !ids.contains(_current) && visible()) {
      _current = null;
    }
  }

  /// La pantalla [owner] se desmonta.
  void unregister(Object owner) => _orders.remove(owner);

  /// Quita la marca.
  void clear() {
    if (_current == null) {
      return;
    }
    _current = null;
    notifyListeners();
  }

  /// Marca [id] (un clic o la apertura del editor).
  void set(String? id) {
    if (_current == id) {
      return;
    }
    _current = id;
    notifyListeners();
  }

  /// Mueve la marca [delta] regalos (con la primera vez en el primero o el
  /// último) y devuelve el nuevo, o `null` si no hay regalos.
  String? step(int delta) {
    final order = _order;
    if (order.isEmpty) {
      return null;
    }
    final at = _current == null ? -1 : order.indexOf(_current!);
    final int next;
    if (at < 0) {
      next = delta > 0 ? 0 : order.length - 1;
    } else {
      next = (at + delta).clamp(0, order.length - 1);
    }
    _current = order[next];
    notifyListeners();
    return _current;
  }
}

/// La marca del teclado de la sesión.
final boardGiftCursorProvider = Provider<BoardGiftCursor>((ref) {
  final cursor = BoardGiftCursor();
  ref.onDispose(cursor.dispose);
  return cursor;
});
