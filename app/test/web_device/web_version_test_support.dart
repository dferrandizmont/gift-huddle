import 'dart:async';

import 'package:regalos/features/web_device/application/web_version_check.dart';

/// Un navegador falso para el avisador de versión nueva.
class FakeVersionPlatform implements WebVersionPlatform {
  /// La huella que devuelve [fingerprint] (compilaciones sin identificador).
  String? next = 'v1';

  /// El identificador que devuelve [publishedBuildId] (`build.json`).
  String? nextId = 'A';

  Object? error;

  /// Si no es `null`, las lecturas esperan a que se complete (una petición
  /// colgada).
  Completer<String?>? hold;
  int fetches = 0;
  int reloads = 0;
  int disposed = 0;
  int cancels = 0;
  bool isHidden = false;
  bool isOnline = true;
  Object? reloadError;
  final List<String> order = [];
  final _wake = StreamController<void>.broadcast(sync: true);

  void wakeUp() => _wake.add(null);

  Future<String?> _read(String? value) async {
    fetches++;
    final e = error;
    if (e != null) throw e;
    final h = hold;
    if (h != null) return h.future;
    return value;
  }

  @override
  Future<String?> fingerprint() => _read(next);

  @override
  Future<String?> publishedBuildId() => _read(nextId);

  @override
  bool get hidden => isHidden;

  @override
  bool get online => isOnline;

  @override
  Stream<void> get wake => _wake.stream;

  @override
  void cancelPending() => cancels++;

  /// Lo que tarda el service worker en tener la versión nueva (para pruebas
  /// de orden).
  Duration prepareTime = Duration.zero;
  int prepares = 0;

  /// Lo que contesta [prepareUpdate]: `true` si la versión quedó lista.
  bool ready = true;

  /// El id que se pidió en la última [prepareUpdate].
  String? preparedId;

  /// Si la última recarga se saltó el service worker.
  bool? bypassed;

  @override
  Future<bool> prepareUpdate(String? buildId) async {
    order.add('prepare-update');
    prepares++;
    preparedId = buildId;
    if (prepareTime > Duration.zero) await Future<void>.delayed(prepareTime);
    order.add('prepare-update-done');
    return ready;
  }

  @override
  void reload({bool bypassWorker = false}) {
    order.add(bypassWorker ? 'reload-bypass' : 'reload');
    reloads++;
    bypassed = bypassWorker;
    final e = reloadError;
    if (e != null) throw e;
  }

  @override
  void dispose() => disposed++;
}
