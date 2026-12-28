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

/// Cierra, desde uno de sus botones, el diálogo o la hoja en la que está
/// [context]. Con lector de pantalla un botón puede activarse dos veces
/// seguidas: la segunda no hace nada, en vez de cerrar lo de debajo.
void closeOwnRoute(BuildContext context, [Object? result]) =>
    closeRoute(ModalRoute.of(context), result);
