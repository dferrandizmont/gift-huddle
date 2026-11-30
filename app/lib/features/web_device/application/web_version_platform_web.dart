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

  @override
  Future<void> cleanup() =>
      // Una espera corta: recargar no depende de que terminen.
      _clean().timeout(const Duration(seconds: 2), onTimeout: () {});

  @override
  void reload() => web.window.location.reload();

  Future<void> _clean() async {
    try {
      final registrations =
          (await web.window.navigator.serviceWorker.getRegistrations().toDart)
              .toDart;
      for (final registration in registrations) {
        await registration.unregister().toDart;
      }
    } on Object {
      // Sin service workers (contexto no seguro o navegador sin ellos).
    }
    try {
      final names = (await web.window.caches.keys().toDart).toDart;
      for (final name in names) {
        await web.window.caches.delete(name.toDart).toDart;
      }
    } on Object {
      // Sin Cache Storage.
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
