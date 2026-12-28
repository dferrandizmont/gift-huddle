import 'dart:js_interop';

import 'package:web/web.dart' as web;

void Function() warnBeforeUnload(bool Function() shouldWarn) {
  final listener = ((web.BeforeUnloadEvent event) {
    if (!shouldWarn()) return;
    // El texto lo pone el navegador; las dos formas, porque no todos
    // atienden a la misma.
    event.preventDefault();
    event.returnValue = 'unsaved';
  }).toJS;
  web.window.addEventListener('beforeunload', listener);
  return () => web.window.removeEventListener('beforeunload', listener);
}
