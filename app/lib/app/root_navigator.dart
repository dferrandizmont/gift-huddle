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

class RootNavigatorObserver extends NavigatorObserver with ChangeNotifier {
  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) {
    notifyListeners();
  }
}
