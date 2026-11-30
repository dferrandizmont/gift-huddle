import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Lo que la web tiene entre manos y no debe perder al recargar: los editores
/// abiertos (regalo, deseo, plan; cada uno se registra al abrirse con una sonda
/// que dice si guarda, y se da de baja al cerrarse) y las escrituras locales en
/// curso de toda la sesión ([beginWrite] / [endWrite]), también las que
/// empiezan después de cerrarse una hoja.
///
/// Lo usa «Actualizar» de la web: no recarga la página con un editor abierto ni
/// con un guardado a medias. Fuera de la sesión web ([WebPendingWork.disabled],
/// lo que da [webPendingWorkProvider] por defecto) no guarda nada.
class _Write {
  bool ended = false;
}

class WebPendingWork {
  /// El registro de la sesión web.
  WebPendingWork() : _enabled = true;

  /// Un registro que no hace nada: el de la app móvil y las pruebas.
  WebPendingWork.disabled() : _enabled = false;

  final bool _enabled;
  static final Object _none = Object();
  final Map<Object, bool Function()> _probes = {};
  int _writes = 0;

  /// Registra un editor; devuelve la ficha para [unregister].
  Object register(bool Function() saving) {
    if (!_enabled) return _none;
    final token = Object();
    _probes[token] = saving;
    return token;
  }

  /// Da de baja un editor.
  void unregister(Object token) => _probes.remove(token);

  /// Anota que empieza una escritura local (desde que se pide hasta que
  /// termina o falla); devuelve la ficha para [endWrite].
  Object beginWrite() {
    if (!_enabled) return _none;
    _writes++;
    return _Write();
  }

  /// Anota que acabó la escritura de [token] (una sola vez por ficha).
  void endWrite(Object token) {
    if (token is! _Write || token.ended) return;
    token.ended = true;
    if (_writes > 0) _writes--;
  }

  /// Cuántas escrituras locales hay en curso.
  int get writesInFlight => _writes;

  /// Si hay algún editor abierto.
  bool get hasEditors => _probes.isNotEmpty;

  /// Si hay una escritura local en curso o algún editor está guardando o
  /// borrando.
  bool get saving => _writes > 0 || _probes.values.any((probe) => probe());

  /// Espera a que ningún editor esté guardando. `false` si sigue guardando al
  /// pasar [timeout].
  Future<bool> settle(
    Duration timeout, {
    Duration step = const Duration(milliseconds: 50),
  }) async {
    if (!saving) return true;
    final done = Completer<bool>();
    final limit = Timer(timeout, () {
      if (!done.isCompleted) done.complete(false);
    });
    final poll = Timer.periodic(step, (_) {
      if (!done.isCompleted && !saving) done.complete(true);
    });
    try {
      return await done.future;
    } finally {
      limit.cancel();
      poll.cancel();
    }
  }
}

/// La última comprobación antes de recargar con «Actualizar»: `true` si algo
/// lo impide.
///
/// - Con un emparejamiento aprobado sin guardar ([pairingPending]: la puerta
///   pide o guarda el PIN, y la identidad aún solo está en memoria), siempre.
///   Vale hasta que la identidad se escribe o se cancela el alta.
/// - Con la sesión abierta ([sessionOpen]): un editor abierto, una escritura
///   local en curso (también la que empieza al cerrarse una hoja) o un diálogo
///   o una hoja abiertos ([popupOpen]).
/// - En las demás pantallas de la puerta no hay nada que proteger.
///
/// Es síncrona a propósito: nada puede cambiar entre ella y la recarga.
bool webReloadBlocked({
  required bool sessionOpen,
  required WebPendingWork work,
  required bool Function() popupOpen,
  bool pairingPending = false,
}) {
  if (pairingPending) return true;
  if (!sessionOpen) return false;
  return work.hasEditors || work.saving || popupOpen();
}

/// Los editores abiertos de esta sesión. Sin sesión web, un registro vacío que
/// no guarda nada; `WebBootstrap` pone el de verdad en el contenedor de la
/// sesión desbloqueada.
final webPendingWorkProvider = Provider<WebPendingWork>(
  (ref) => WebPendingWork.disabled(),
);
