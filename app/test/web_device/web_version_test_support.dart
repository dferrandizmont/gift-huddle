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

  /// Lo que dura la limpieza de service workers y cachés (para pruebas de
  /// orden).
  Duration cleanupTime = Duration.zero;
  int cleanups = 0;

  @override
  Future<void> cleanup() async {
    order.add('cleanup');
    cleanups++;
    if (cleanupTime > Duration.zero) await Future<void>.delayed(cleanupTime);
    order.add('cleanup-done');
  }

  @override
  void reload() {
    order.add('reload');
    reloads++;
    final e = reloadError;
    if (e != null) throw e;
  }

  @override
  void dispose() => disposed++;
}
