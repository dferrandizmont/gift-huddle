import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

/// Atrás del navegador con una hoja de edición abierta: actúa sobre la hoja
/// (pregunta antes de descartar) y la pantalla de debajo no se mueve.
///
/// El router se entera del historial como observador del binding; este se
/// apunta antes que él y, con una hoja abierta, se queda el aviso y devuelve la
/// dirección a donde estaba.
class BrowserBackGuard with WidgetsBindingObserver {
  /// El router al que se adelanta.
  GoRouter? router;

  final List<VoidCallback> _sheets = [];

  /// Apunta la hoja de arriba: [onBack] hace lo que su botón de volver.
  void hold(VoidCallback onBack) => _sheets.add(onBack);

  /// La hoja se ha cerrado.
  void release(VoidCallback onBack) => _sheets.remove(onBack);

  @override
  Future<bool> didPushRouteInformation(RouteInformation routeInformation) {
    final current = router?.routeInformationProvider.value;
    // Sin estado no es el historial (una dirección escrita a mano).
    if (_sheets.isEmpty ||
        current == null ||
        routeInformation.state == null ||
        (routeInformation.uri.path == current.uri.path &&
            routeInformation.uri.query == current.uri.query)) {
      return Future<bool>.value(false);
    }
    SystemNavigator.routeInformationUpdated(
      uri: current.uri,
      state: current.state,
    );
    _sheets.last();
    return Future<bool>.value(true);
  }
}

/// El guardián de Atrás de esta sesión.
final browserBackGuardProvider = Provider<BrowserBackGuard>(
  (ref) => BrowserBackGuard(),
);
