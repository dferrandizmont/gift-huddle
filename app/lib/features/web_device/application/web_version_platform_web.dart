import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'web_version_check.dart';

WebVersionPlatform? createWebVersionPlatform() => _BrowserVersionPlatform();

class _BrowserVersionPlatform implements WebVersionPlatform {
  _BrowserVersionPlatform() {
    void listen(web.EventTarget target, String name) {
      final listener = ((web.Event _) {
        if (!web.document.hidden) _wake.add(null);
      }).toJS;
      target.addEventListener(name, listener);
      _remove.add(() => target.removeEventListener(name, listener));
    }

    listen(web.document, 'visibilitychange');
    listen(web.window, 'focus');
  }

  final _wake = StreamController<void>.broadcast(sync: true);
  final _remove = <void Function()>[];

  @override
  bool get hidden => web.document.hidden;

  @override
  bool get online => web.window.navigator.onLine;

  @override
  Stream<void> get wake => _wake.stream;

  /// Peticiones en el aire, para abortarlas al vencer el plazo o al cerrar.
  final _aborts = <web.AbortController>{};

  /// `build.json` del propio origen: `{"id": "..."}`, escrito por
  /// `tool/build_web.sh` al compilar.
  @override
  Future<String?> publishedBuildId() => _guarded((signal) async {
    final response = await _fetch('build.json', 'GET', signal);
    if (!response.ok) return null;
    return webBuildIdOf((await response.text().toDart).toDart);
  });

  /// Para las compilaciones sin identificador: dos ficheros del mismo origen,
  /// `version.json` (cuerpo) y `main.dart.js` con `HEAD` (solo cabeceras, así
  /// que no se baja el programa).
  @override
  Future<String?> fingerprint() => _guarded((signal) async {
    final version = await _fetch('version.json', 'GET', signal);
    if (!version.ok) return null;
    final body = (await version.text().toDart).toDart;
    final main = await _fetch('main.dart.js', 'HEAD', signal);
    if (!main.ok) return null;
    return webVersionFingerprint(
      versionJson: body,
      etag: main.headers.get('etag'),
      lastModified: main.headers.get('last-modified'),
      contentLength: main.headers.get('content-length'),
    );
  });

  /// Una lectura con su propio `AbortController`: se aborta con [cancelPending]
  /// o al cerrar, y cualquier fallo es «no se pudo leer».
  Future<String?> _guarded(
    Future<String?> Function(web.AbortSignal signal) read,
  ) async {
    final abort = web.AbortController();
    _aborts.add(abort);
    try {
      return await read(abort.signal);
    } on Object {
      return null;
    } finally {
      _aborts.remove(abort);
    }
  }

  /// Sin caché, sin cookies, siempre al mismo origen y sin seguir
  /// redirecciones (una redirección puede acabar en otro dominio que la CSP
  /// permita: mejor un error).
  Future<web.Response> _fetch(
    String path,
    String method,
    web.AbortSignal signal,
  ) => web.window
      .fetch(
        path.toJS,
        web.RequestInit(
          method: method,
          cache: 'no-store',
          credentials: 'omit',
          mode: 'same-origin',
          redirect: 'error',
          signal: signal,
        ),
      )
      .toDart;

  @override
  void cancelPending() {
    for (final abort in _aborts.toList()) {
      abort.abort();
    }
    _aborts.clear();
  }

  /// El registro de nuestro service worker visto en [prepareUpdate], para
  /// activar la versión que espera al recargar.
  web.ServiceWorkerRegistration? _registration;

  /// Para no recargar dos veces (cambio de controlador y plazo de reserva).
  bool _reloadRequested = false;

  @override
  Future<bool> prepareUpdate(String? buildId) =>
      _prepare(buildId).timeout(_prepareLimit, onTimeout: () => false).catchError(
        (Object _) => false,
      );

  /// Lo máximo que se espera a que el service worker baje la versión nueva.
  static const _prepareLimit = Duration(seconds: 90);

  Future<bool> _prepare(String? buildId) async {
    final web.ServiceWorkerRegistration? registration;
    try {
      registration =
          await web.window.navigator.serviceWorker.getRegistration('/').toDart;
    } on Object {
      // Sin service workers (contexto no seguro o navegador sin ellos).
      return true;
    }
    _registration = registration;
    if (registration == null) return true;
    if (buildId == null) return false;
    if (await _complete(buildId)) return true;
    try {
      await registration.update().toDart;
    } on Object {
      return false;
    }
    // La instalación termina en «esperando» (lista) o falla («redundant»); en
    // los dos casos `installing` se queda vacío. Lo que decide es la marca de
    // caché completa de esa versión.
    var idle = 0;
    while (idle < 2) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      if (await _complete(buildId)) return true;
      idle = registration.installing == null ? idle + 1 : 0;
    }
    return _complete(buildId);
  }

  /// Si la caché `gh-web-<buildId>` tiene la marca de completa (la pone
  /// `web/sw.js` al final de la instalación).
  Future<bool> _complete(String buildId) async {
    try {
      final storage = web.window.caches;
      final name = 'gh-web-$buildId';
      if (!(await storage.has(name).toDart).toDart) return false;
      final cache = await storage.open(name).toDart;
      final marker = await cache.match('/__gh/complete'.toJS).toDart;
      if (marker == null) return false;
      return (await marker.text().toDart).toDart == buildId;
    } on Object {
      return false;
    }
  }

  @override
  void reload({bool bypassWorker = false}) {
    // Un intento nuevo (el anterior se canceló): puede volver a recargar.
    _reloadRequested = false;
    if (bypassWorker && _registration != null) {
      unawaited(
        _dropWorker()
            .timeout(const Duration(seconds: 2), onTimeout: () {})
            .catchError((Object _) {})
            .whenComplete(_reloadOnce),
      );
      return;
    }
    final waiting = _registration?.waiting;
    if (waiting == null) {
      web.window.location.reload();
      return;
    }
    // La versión nueva espera: se le pide que tome el control y se recarga
    // cuando lo haga (o a los 3 s, por si el aviso no llega).
    web.window.navigator.serviceWorker.addEventListener(
      'controllerchange',
      ((web.Event _) => _reloadOnce()).toJS,
    );
    Timer(const Duration(seconds: 3), _reloadOnce);
    waiting.postMessage({'type': 'GH_SKIP_WAITING'}.jsify());
  }

  void _reloadOnce() {
    if (_reloadRequested) return;
    _reloadRequested = true;
    web.window.location.reload();
  }

  /// Da de baja nuestro service worker y borra sus cachés (`gh-*`). Nada de
  /// IndexedDB.
  Future<void> _dropWorker() async {
    await _registration?.unregister().toDart;
    final storage = web.window.caches;
    final names = (await storage.keys().toDart).toDart;
    for (final name in names) {
      if (name.toDart.startsWith('gh-')) {
        await storage.delete(name.toDart).toDart;
      }
    }
  }

  @override
  void dispose() {
    cancelPending();
    for (final remove in _remove) {
      remove();
    }
    _remove.clear();
    unawaited(_wake.close());
  }
}
