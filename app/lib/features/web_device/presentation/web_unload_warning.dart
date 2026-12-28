import 'web_unload_warning_stub.dart'
    if (dart.library.js_interop) 'web_unload_warning_web.dart'
    as platform;

/// Pide al navegador que pregunte antes de cerrar o recargar la pestaña
/// mientras [shouldWarn] diga que hay algo sin guardar. Se pregunta en el
/// momento del cierre, no antes. Devuelve cómo dejar de pedirlo.
typedef WebUnloadWarning = void Function() Function(
  bool Function() shouldWarn,
);

/// El aviso del navegador; fuera de la web no hace nada.
void Function() warnBeforeUnload(bool Function() shouldWarn) =>
    platform.warnBeforeUnload(shouldWarn);
