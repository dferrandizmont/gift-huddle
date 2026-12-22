import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';

import 'web_build_info.dart';
import 'web_version_platform_stub.dart'
    if (dart.library.js_interop) 'web_version_platform_web.dart'
    as platform;

/// Lo que el avisador de versión nueva necesita del navegador. En la web lo
/// implementa `web_version_platform_web.dart`; las pruebas ponen uno falso.
abstract interface class WebVersionPlatform {
  /// El identificador de la compilación publicada ahora mismo, leído de
  /// `build.json` (ver [webBuildIdOf]), o `null` si no se ha podido leer.
  Future<String?> publishedBuildId();

  /// La huella de la versión publicada ahora mismo, para las compilaciones sin
  /// identificador (ver [webVersionFingerprint]), o `null` si no se ha podido
  /// leer.
  Future<String?> fingerprint();

  /// Si la pestaña está oculta.
  bool get hidden;

  /// Si el navegador cree tener red.
  bool get online;

  /// Avisa cada vez que la pestaña vuelve a verse o recupera el foco.
  Stream<void> get wake;

  /// Aborta las peticiones que sigan en el aire.
  void cancelPending();

  /// Prepara la recarga sin romper nada (ADR 0014): si un service worker
  /// nuestro controla la web, le pide la versión [buildId] (la publicada) y
  /// espera a que esté completa en su caché. `true` si ya se puede recargar:
  /// la versión está lista o no hay service worker (se recarga como siempre).
  /// `false` si no se pudo completar (sin red, sin sitio, tiempo agotado o sin
  /// [buildId]): entonces hay que recargar con `bypassWorker`. No borra nada.
  /// Nunca lanza.
  Future<bool> prepareUpdate(String? buildId);

  /// Recarga la página. Se llama de forma síncrona justo después de la última
  /// comprobación. Si hay una versión esperando en el service worker, la
  /// activa y recarga en cuanto toma el control. Con [bypassWorker] da de baja
  /// nuestro service worker y borra sus cachés `gh-*` antes de recargar, para
  /// que la versión nueva llegue por red (como antes del ADR 0014); IndexedDB
  /// no se toca.
  void reload({bool bypassWorker = false});

  /// Aborta lo que quede en el aire y suelta los oyentes del navegador.
  void dispose();
}

/// El avisador de la web real, o `null` fuera del navegador.
WebVersionPlatform? createWebVersionPlatform() =>
    platform.createWebVersionPlatform();

/// Un `ETag` sin el prefijo de débil (`W/`) ni espacios: dos `ETag` que solo
/// se distinguen por ahí son el mismo contenido.
String webEtagKey(String? etag) {
  var tag = (etag ?? '').trim();
  if (tag.startsWith('W/') || tag.startsWith('w/')) tag = tag.substring(2);
  return tag.trim();
}

/// El mapa de un JSON, o `null` si no es un objeto JSON entero.
Map<Object?, Object?>? _jsonObject(String body) {
  try {
    final json = jsonDecode(body);
    return json is Map ? json : null;
  } on FormatException {
    return null;
  }
}

String? _nonEmpty(Object? value) {
  if (value is! String) return null;
  final text = value.trim();
  return text.isEmpty ? null : text;
}

/// La huella de una versión publicada: el cuerpo de `version.json` (la versión
/// y el número de compilación de Flutter) y el `ETag` de `main.dart.js`, que
/// cambia en cada despliegue aunque el número de compilación no suba. Sin
/// `ETag`, `Last-Modified` y `Content-Length`. El `ETag` se compara sin el
/// prefijo de débil (`W/`).
///
/// Devuelve `null` si `version.json` no es un objeto JSON con un `version`
/// (el alojamiento devuelve `index.html` cuando falta, y un error con 200 o un
/// cuerpo cortado tampoco vale): así no se toma por línea base ni se avisa por
/// error.
String? webVersionFingerprint({
  required String versionJson,
  String? etag,
  String? lastModified,
  String? contentLength,
}) {
  final body = versionJson.trim();
  final json = _jsonObject(body);
  if (json == null || _nonEmpty(json['version']) == null) return null;
  final tag = webEtagKey(etag);
  final String main;
  if (tag.isNotEmpty) {
    main = 'etag:$tag';
  } else {
    main =
        'lm:${(lastModified ?? '').trim()}|len:${(contentLength ?? '').trim()}';
  }
  return '$body|$main';
}

/// El identificador de `build.json` (`{"id": "..."}`), o `null` si el cuerpo
/// no es un objeto JSON con un `id` de texto no vacío.
String? webBuildIdOf(String body) {
  final json = _jsonObject(body.trim());
  return json == null ? null : _nonEmpty(json['id']);
}

/// La versión que enseña la etiqueta («1.0.7 (48)») a partir de una huella de
/// [webVersionFingerprint]: `version` y `build_number` de `version.json`. Sin
/// número de compilación, solo la versión; sin versión, `null`.
String? webVersionLabel(String fingerprint) {
  // La huella es «cuerpo|etag:…»: el cuerpo termina en la primera llave que
  // lleva un separador detrás.
  final end = fingerprint.indexOf('}|');
  if (end < 0) return null;
  final json = _jsonObject(fingerprint.substring(0, end + 1));
  if (json == null) return null;
  final version = _nonEmpty(json['version']);
  if (version == null) return null;
  return webBuildLabel(version, _nonEmpty(json['build_number']) ?? '');
}

/// Avisa de que se ha publicado una versión nueva mientras esta pestaña seguía
/// abierta. Una sola instancia por página (la guarda `WebBootstrap`): así
/// funciona en la pantalla de bloqueo y dentro de la app, y sobrevive a
/// bloquear y desbloquear.
///
/// **Qué versión es la de esta pestaña.** Con [compiledBuildId] (la
/// compilación hecha con `tool/build_web.sh`) es ese identificador, sabido
/// desde el primer instante, y lo publicado es el `id` de `build.json`: sin
/// huella de partida, así que un despliegue anterior a la primera lectura
/// también se avisa. Sin él (otra orden de compilación), la de esta pestaña es
/// la primera lectura válida de `version.json` + `ETag`.
///
/// - Mira cada [interval] mientras la pestaña se ve, y al volver a verse o
///   recuperar el foco; nunca más de una vez cada [minGap]; nada si no hay red
///   o la pestaña está oculta; cualquier fallo se ignora sin avisar. Una
///   lectura colgada se aborta a los [requestTimeout] y se puede reintentar.
/// - [visible] se recalcula en cada lectura válida: hay aviso si lo publicado
///   no es lo de esta pestaña ni lo que se rechazó con «Luego».
/// - [dismiss] («Luego») lo esconde hasta que haya una versión distinta de la
///   rechazada.
/// - [update] («Actualizar») no recarga nunca con algo a medias: termina lo
///   pendiente ([prepareReload]), espera a que el service worker tenga la
///   versión nueva completa ([WebVersionPlatform.prepareUpdate], que no borra
///   nada) y, **sin esperar a nada más**, mira [reloadBlocked] (un editor o una
///   hoja abiertos, un guardado en curso) y recarga
///   ([WebVersionPlatform.reload]; si la versión nueva no quedó lista, por red
///   y sin service worker). Si algo lo impide, no recarga: el
///   aviso sigue, el botón vuelve a poder pulsarse y [blocked] se pone a
///   `true` para decirlo. Tras pedir la recarga, si pasados
///   [reloadRetryAfter] la página sigue aquí (se canceló la navegación), el
///   botón vuelve a poder pulsarse.
///
/// Solo se piden ficheros estáticos del propio origen: no sale nada del
/// usuario.
class WebVersionCheck extends ChangeNotifier {
  /// Crea el avisador; [start] lo pone en marcha.
  WebVersionCheck({
    required this.platform,
    this.prepareReload,
    this.reloadBlocked,
    this.compiledBuildId = '',
    String? compiledLabel,
    this.interval = const Duration(minutes: 30),
    this.minGap = const Duration(seconds: 60),
    this.requestTimeout = const Duration(seconds: 15),
    this.reloadRetryAfter = const Duration(seconds: 10),
    DateTime Function()? now,
  }) : _loadedVersion = compiledBuildId.isEmpty ? null : compiledLabel,
       _now = now ?? (() => clock.now());

  /// El navegador (o uno falso).
  final WebVersionPlatform platform;

  /// Lo que hay que terminar antes de recargar (borrados diferidos, guardados
  /// en curso). Si lanza, no se recarga.
  final Future<void> Function()? prepareReload;

  /// La última comprobación, síncrona y justo antes de recargar: `true` si hay
  /// algo que proteger (un editor o una hoja abiertos, un guardado en curso).
  final bool Function()? reloadBlocked;

  /// El identificador de esta compilación (`kWebBuildId`), o vacío.
  final String compiledBuildId;

  /// Cada cuánto se mira mientras la pestaña se ve.
  final Duration interval;

  /// El mínimo entre dos lecturas (salvo la primera).
  final Duration minGap;

  /// Lo máximo que se espera a una lectura.
  final Duration requestTimeout;

  /// Si pasado este tiempo desde pedir la recarga la página sigue aquí (la
  /// navegación se canceló), el aviso vuelve a poder pulsarse.
  final Duration reloadRetryAfter;

  final DateTime Function() _now;

  String? _baseline;
  String? _loadedVersion;
  String? _available;
  String? _dismissed;
  DateTime? _lastAttempt;
  bool _checking = false;
  bool _reloading = false;
  bool _blocked = false;
  bool _started = false;
  bool _disposed = false;
  Timer? _timer;
  Timer? _reloadTimer;
  StreamSubscription<void>? _wake;

  bool get _compiled => compiledBuildId.isNotEmpty;

  /// Si hay una versión nueva y no se ha dicho «Luego» a esa.
  bool get visible => _available != null;

  /// Si se está recargando (o esperando a poder hacerlo).
  bool get reloading => _reloading;

  /// Si la última pulsación de «Actualizar» no recargó porque se estaba
  /// editando algo.
  bool get blocked => _blocked;

  /// La versión de esta pestaña («1.0.7 (48)»): la de la compilación o, sin
  /// identificador, la leída de `version.json` en la primera lectura; `null`
  /// mientras no se sabe. Sin segunda petición.
  String? get loadedVersion => _loadedVersion;

  /// Empieza a vigilar. Se puede llamar una sola vez.
  void start() {
    if (_started || _disposed) return;
    _started = true;
    _wake = platform.wake.listen((_) => unawaited(check()));
    _timer = Timer.periodic(interval, (_) => unawaited(check()));
    unawaited(check(initial: true));
  }

  /// Una lectura. [initial] es la del arranque: no espera ni a la pestaña
  /// visible ni al hueco mínimo.
  @visibleForTesting
  Future<void> check({bool initial = false}) async {
    if (_disposed || _checking || _reloading) return;
    if (!initial && platform.hidden) return;
    if (!platform.online) return;
    final now = _now();
    final last = _lastAttempt;
    if (!initial && last != null && now.difference(last) < minGap) return;
    _lastAttempt = now;
    _checking = true;
    String? read;
    try {
      final request = _compiled
          ? platform.publishedBuildId()
          : platform.fingerprint();
      read = await request.timeout(requestTimeout);
    } on TimeoutException {
      platform.cancelPending();
    } on Object {
      read = null;
    } finally {
      _checking = false;
    }
    if (_disposed || read == null) return;
    if (_compiled) {
      _evaluate(read, compiledBuildId);
      return;
    }
    final first = _baseline;
    if (first == null) {
      _baseline = read;
      _loadedVersion = webVersionLabel(read);
      if (_loadedVersion != null) notifyListeners();
      return;
    }
    _evaluate(read, first);
  }

  /// Hay aviso si lo publicado no es lo de esta pestaña ni lo rechazado con
  /// «Luego»; en cualquier otro caso (la misma versión, una reversión, la
  /// rechazada) no.
  void _evaluate(String published, String loaded) {
    final next = published == loaded || published == _dismissed
        ? null
        : published;
    if (_available == next) return;
    _available = next;
    notifyListeners();
  }

  /// «Luego»: esconde el aviso hasta que haya otra versión distinta.
  void dismiss() {
    final current = _available;
    if (current == null || _reloading) return;
    _dismissed = current;
    _available = null;
    _blocked = false;
    notifyListeners();
  }

  /// «Actualizar»: ver [WebVersionCheck]. Pase lo que pase (salvo recargar de
  /// verdad), el botón vuelve a poder pulsarse.
  Future<void> update() async {
    if (_reloading || _disposed) return;
    _reloading = true;
    _blocked = false;
    notifyListeners();
    var reloaded = false;
    try {
      await prepareReload?.call();
      final ready = await platform.prepareUpdate(
        _compiled ? _available : null,
      );
      if (_disposed) return;
      // Desde aquí, nada de `await`: lo que se compruebe vale al recargar.
      if (reloadBlocked?.call() ?? false) {
        _blocked = true;
        return;
      }
      platform.reload(bypassWorker: !ready);
      reloaded = true;
      // Si la navegación se cancela (se para la carga) la página sigue viva: a
      // los [reloadRetryAfter] el aviso vuelve a poder pulsarse. Mientras
      // tanto, los botones siguen quietos (nada de doble clic).
      _reloadTimer?.cancel();
      _reloadTimer = Timer(reloadRetryAfter, () {
        if (_disposed || !_reloading) return;
        _reloading = false;
        notifyListeners();
      });
    } on Object {
      // Algo falló antes de recargar: no se recarga.
    } finally {
      if (!reloaded && !_disposed) {
        _reloading = false;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _reloadTimer?.cancel();
    unawaited(_wake?.cancel());
    platform.dispose();
    super.dispose();
  }
}
