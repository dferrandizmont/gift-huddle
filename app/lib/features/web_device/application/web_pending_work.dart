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

/// Identity of one draft, independent of the IDs or fields it saves and of the
/// widget that holds it: an editor that moves keeps it ([WebPendingWork.resume]).
class WebEditorWork {
  WebEditorWork._(this._saving);
  bool Function()? _saving;
  bool _claimed = false;

  bool get isRegistered => _saving != null;
  bool get saving => _saving?.call() ?? false;
}

class WebPendingWork {
  /// El registro de la sesión web.
  WebPendingWork() : _enabled = true;

  /// Un registro que no hace nada: el de la app móvil y las pruebas.
  WebPendingWork.disabled() : _enabled = false;

  final bool _enabled;
  static final Object _none = Object();
  static final Object _savingEditorKey = Object();
  final Set<WebEditorWork> _editors = {};
  int _writes = 0;

  static WebEditorWork? get savingEditor =>
      Zone.current[_savingEditorKey] as WebEditorWork?;

  /// Registra un editor; devuelve la ficha para [unregister].
  Object register(bool Function() saving) {
    if (!_enabled) return _none;
    final editor = WebEditorWork._(saving);
    _editors.add(editor);
    return editor;
  }

  /// El mismo borrador en otra instancia del formulario (el editor cambia de
  /// sitio): [token] sigue valiendo y desde ahora responde [saving]. Si ya se
  /// dio de baja, es un editor nuevo.
  Object resume(Object? token, bool Function() saving) {
    if (token is WebEditorWork && _editors.contains(token)) {
      token._saving = saving;
      return token;
    }
    return register(saving);
  }

  /// Da de baja un editor.
  void unregister(Object token) {
    if (token is WebEditorWork && _editors.remove(token)) {
      token._saving = null;
    }
  }

  /// Called at the form's save entry point, before it joins the write queue.
  /// With several unclaimed operations, leave their attribution unresolved.
  Future<T> saveEditor<T>(Future<T> Function() save) async {
    final editors = _editors.where(
      (editor) => !editor._claimed && editor.saving,
    );
    final available = editors.iterator;
    if (!available.moveNext()) return save();
    final editor = available.current;
    if (available.moveNext()) return save();

    editor._claimed = true;
    try {
      return await runZoned(save, zoneValues: {_savingEditorKey: editor});
    } finally {
      editor._claimed = false;
    }
  }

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
  bool get hasEditors => _editors.isNotEmpty;

  /// Si hay una escritura local en curso o algún editor está guardando o
  /// borrando.
  bool get saving => _writes > 0 || _editors.any((editor) => editor.saving);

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
