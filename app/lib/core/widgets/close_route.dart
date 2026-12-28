import 'package:flutter/widgets.dart';

/// Cierra [route] con [result], esté o no encima.
///
/// Para lo que se cierra solo después de esperar (comprobar el PIN, hablar con
/// el servidor): mientras tanto pudo abrirse otra pantalla, como una
/// invitación, y un `pop` se llevaría esa y dejaría esta sin salida.
void closeRoute(ModalRoute<Object?>? route, [Object? result]) {
  final navigator = route?.navigator;
  if (navigator == null || !route!.isActive) return;
  if (route.isCurrent) {
    navigator.pop(result);
  } else {
    navigator.removeRoute(route, result);
  }
}
