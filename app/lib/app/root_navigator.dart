import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// La navegación de una apertura de la familia (ADR 0012). Vive en su
/// contenedor: quien se quede con la de una familia cerrada (una respuesta
/// tardía) no encuentra navegador y no puede abrir nada sobre la siguiente.
class RootNavigation {
  RootNavigation([String label = 'root'])
    : key = GlobalKey<NavigatorState>(debugLabel: label);

  /// Navegador raíz: lo que se abre por encima de la barra inferior (primer
  /// uso, unirse con QR) y los avisos de los envíos que llegan de fuera.
  final GlobalKey<NavigatorState> key;

  /// Señala el montaje del navegador (primera ruta) y los cambios de su pila.
  /// Los receptores externos reintentan tras ese fotograma, sin sondear ni
  /// mantener fotogramas en marcha mientras el navegador no está montado.
  final RouteClosingObserver observer = RouteClosingObserver();

  /// Lo mismo, para la pila de Personas.
  final RouteClosingObserver people = RouteClosingObserver();

  /// Si lo de más arriba del navegador raíz es un diálogo, una hoja o un
  /// desplegable (una `PopupRoute`): algo que la persona tiene abierto encima
  /// de la pantalla. Sin navegador montado, `false`.
  bool get hasPopup {
    final navigator = key.currentState;
    if (navigator == null) return false;
    var popup = false;
    // El predicado ve la ruta de arriba y dice «aquí»: no se saca ninguna.
    navigator.popUntil((route) {
      popup = route is PopupRoute;
      return true;
    });
    return popup;
  }
}

/// La navegación de este contenedor.
final rootNavigationProvider = Provider<RootNavigation>(
  (ref) => RootNavigation(),
);

/// La del navegador con el que la pantalla de «pasada a otro móvil» tapa la
/// app: lo que haya que preguntar mientras está puesta se abre en él.
final transferredNavigationProvider = Provider<RootNavigation>(
  (ref) => RootNavigation('transferred-gate'),
);

class RouteClosingObserver extends NavigatorObserver with ChangeNotifier {
  final _closingRoutes = <TransitionRoute<dynamic>>{};
  int _completedClosures = 0;
  Route<dynamic>? _topRoute;

  /// The routes of this navigator, from the bottom up: it does not say them.
  final _stack = <Route<dynamic>>[];

  int get completedClosures => _completedClosures;
  bool get isClosingRoute => _closingRoutes.isNotEmpty;
  Route<dynamic>? get topRoute => _topRoute;

  /// Whether the routes above [route] can all be closed to leave it in front:
  /// none of them holds a [PopScope] that refuses. False if it is not known.
  bool canCloseDownTo(Route<dynamic> route) {
    final at = _stack.indexOf(route);
    return at >= 0 &&
        _stack
            .skip(at + 1)
            .where((r) => r.isActive && r.navigator == route.navigator)
            .every((r) => r.popDisposition != RoutePopDisposition.doNotPop);
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    // go_router also forwards changes from the tab navigators.
    if (route.navigator != navigator) return;
    _stack.remove(route);
    final below = previousRoute == null ? -1 : _stack.indexOf(previousRoute);
    _stack.insert(
      previousRoute != null && below < 0 ? _stack.length : below + 1,
      route,
    );
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (newRoute == null || newRoute.navigator != navigator) return;
    final at = oldRoute == null ? -1 : _stack.indexOf(oldRoute);
    if (at < 0) {
      _stack.add(newRoute);
    } else {
      _stack[at] = newRoute;
    }
  }

  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) {
    if (topRoute.navigator == navigator) _topRoute = topRoute;
    notifyListeners();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _trackClosure(route);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _trackClosure(route);

  void _trackClosure(Route<dynamic> route) {
    _stack.remove(route);
    // go_router also forwards changes from the tab navigators.
    final closingNavigator = navigator;
    if (closingNavigator == null || route.navigator != closingNavigator) return;
    if (route is! TransitionRoute<dynamic>) {
      _completeClosure();
      return;
    }
    _closingRoutes.add(route);
    unawaited(
      route.completed.then((_) {
        _closingRoutes.remove(route);
        if (navigator == closingNavigator) _completeClosure();
      }),
    );
  }

  void _completeClosure() {
    _completedClosures++;
    notifyListeners();
  }
}

/// The navigator that is on screen, whichever group is open by then. The phone
/// replaces it: after «Erase everything» another session can take the place of
/// the one that asked.
final shownNavigatorProvider = Provider<NavigatorState? Function()>((ref) {
  final key = ref.watch(rootNavigationProvider).key;
  return () => key.currentState;
});
