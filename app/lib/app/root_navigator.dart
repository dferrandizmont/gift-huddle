import 'dart:async';

import 'package:flutter/widgets.dart';

/// Navegador raíz: lo que se abre por encima de la barra inferior (primer
/// uso, unirse con QR) y los avisos de los envíos que llegan de fuera.
final GlobalKey<NavigatorState> rootNavigatorKey = GlobalKey<NavigatorState>(
  debugLabel: 'root',
);

/// Si lo de más arriba del navegador raíz es un diálogo, una hoja o un
/// desplegable (una `PopupRoute`): algo que la persona tiene abierto encima
/// de la pantalla. Sin navegador montado, `false`.
bool rootNavigatorHasPopup() {
  final navigator = rootNavigatorKey.currentState;
  if (navigator == null) return false;
  var popup = false;
  // El predicado ve la ruta de arriba y dice «aquí»: no se saca ninguna.
  navigator.popUntil((route) {
    popup = route is PopupRoute;
    return true;
  });
  return popup;
}

/// Señala el montaje del navegador (primera ruta) y los cambios de su pila.
/// Los receptores externos reintentan tras ese fotograma, sin sondear ni
/// mantener fotogramas en marcha mientras el navegador no está montado.
final rootNavigatorObserver = RootNavigatorObserver();
final peopleNavigatorObserver = RouteClosingObserver();

class RouteClosingObserver extends NavigatorObserver with ChangeNotifier {
  final _closingRoutes = <TransitionRoute<dynamic>>{};
  int _completedClosures = 0;

  int get completedClosures => _completedClosures;
  bool get isClosingRoute => _closingRoutes.isNotEmpty;

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _trackClosure(route);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _trackClosure(route);

  void _trackClosure(Route<dynamic> route) {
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

class RootNavigatorObserver extends RouteClosingObserver {
  Route<dynamic>? _topRoute;

  Route<dynamic>? get topRoute => _topRoute;

  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) {
    if (topRoute.navigator == navigator) _topRoute = topRoute;
    notifyListeners();
  }
}
