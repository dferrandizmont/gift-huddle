// SOLO PARA DESARROLLO. Sonda de fluidez para las builds de perfil de la demo
// (`main_store_demo.dart`): extensiones del VM service que usa
// `tool/perf/recorrido.mjs`. No la importa nada de la app.
//
// - `ext.gh.start` / `ext.gh.stop`: graba los `FrameTiming` y los toques y
//   devuelve las duraciones de build y raster, el tiempo del toque al primer
//   fotograma y cuántas veces emitió cada provider.
// - `ext.gh.find?text=…`: el centro en píxeles físicos de un texto, una
//   etiqueta de `Semantics` o un tooltip que se pueda tocar ahora.
// - `ext.gh.sync`: imita un cambio que llega por sincronización.
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:ui' show FramePhase, FrameTiming;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Cuenta las emisiones de los providers mientras se graba.
final class PerfObserver extends ProviderObserver {
  final Map<String, int> updates = {};

  /// Cuándo emitió cada uno por última vez (reloj de la línea de tiempo).
  final Map<String, int> lastAt = {};
  bool on = false;

  @override
  void didUpdateProvider(
    ProviderObserverContext context,
    Object? previousValue,
    Object? newValue,
  ) {
    if (!on) return;
    final provider = context.provider;
    final name = provider.name ?? '${provider.runtimeType}';
    updates[name] = (updates[name] ?? 0) + 1;
    lastAt[name] = developer.Timeline.now;
  }
}

class PerfProbe {
  PerfProbe(this.observer, {required this.onSync});

  final PerfObserver observer;

  /// Fusiona un cambio ajeno y devuelve cuánto tardó.
  final Future<Duration> Function() onSync;

  final List<FrameTiming> _frames = [];
  final List<(int, bool)> _pointers = [];
  bool _on = false;

  void install() {
    SchedulerBinding.instance.addTimingsCallback((timings) {
      if (_on) _frames.addAll(timings);
    });
    GestureBinding.instance.pointerRouter.addGlobalRoute((event) {
      if (!_on) return;
      if (event is PointerDownEvent || event is PointerUpEvent) {
        _pointers.add((developer.Timeline.now, event is PointerDownEvent));
      }
    });
    developer.registerExtension('ext.gh.start', (_, _) async {
      _frames.clear();
      _pointers.clear();
      observer.updates.clear();
      observer.lastAt.clear();
      observer.on = _on = true;
      return _ok({'now': developer.Timeline.now});
    });
    developer.registerExtension('ext.gh.stop', (_, _) async {
      // Los `FrameTiming` llegan en lotes de hasta 100 ms en perfil.
      await Future<void>.delayed(const Duration(milliseconds: 400));
      observer.on = _on = false;
      return _ok({
        'frames': [
          for (final f in _frames)
            [
              f.timestampInMicroseconds(FramePhase.vsyncStart),
              f.buildDuration.inMicroseconds,
              f.rasterDuration.inMicroseconds,
              f.totalSpan.inMicroseconds,
              f.timestampInMicroseconds(FramePhase.rasterFinish),
            ],
        ],
        'pointers': [
          for (final (at, down) in _pointers) [at, down ? 1 : 0],
        ],
        'providers': observer.updates,
        'lastAt': observer.lastAt,
      });
    });
    developer.registerExtension('ext.gh.sync', (_, _) async {
      final took = await onSync();
      return _ok({'ms': took.inMicroseconds / 1000});
    });
    developer.registerExtension('ext.gh.find', (_, args) async {
      final all = _find(args['text'] ?? '', contains: args['contains'] == '1');
      return _ok({'hits': all});
    });
  }

  developer.ServiceExtensionResponse _ok(Map<String, Object?> json) =>
      developer.ServiceExtensionResponse.result(jsonEncode(json));

  /// Los centros de lo que lleva [text] y recibiría un toque ahora mismo.
  List<List<double>> _find(String text, {required bool contains}) {
    final view = WidgetsBinding.instance.platformDispatcher.views.first;
    final size = view.physicalSize / view.devicePixelRatio;
    bool matches(String? value) =>
        value != null && (contains ? value.contains(text) : value == text);
    final hits = <List<double>>[];
    void visit(Element element) {
      final widget = element.widget;
      final found = switch (widget) {
        Text(:final data) => matches(data),
        RichText(:final text) => matches(text.toPlainText()),
        Semantics(:final properties) => matches(properties.label),
        Tooltip(:final message) => matches(message),
        _ => false,
      };
      if (found) {
        final box = element.renderObject;
        if (box is RenderBox && box.attached && box.hasSize) {
          final center = box.localToGlobal(box.size.center(Offset.zero));
          if ((Offset.zero & size).contains(center)) {
            final result = HitTestResult();
            WidgetsBinding.instance.hitTestInView(result, center, view.viewId);
            // Lo tapado (otra rama, la pantalla de debajo) no cuenta: el toque
            // tiene que pasar por el propio texto o por un antepasado cercano.
            final path = {for (final entry in result.path) entry.target};
            RenderObject? node = box;
            for (var i = 0; i < 12 && node != null; i++) {
              if (path.contains(node) && node is! RenderView) {
                hits.add([
                  center.dx * view.devicePixelRatio,
                  center.dy * view.devicePixelRatio,
                ]);
                break;
              }
              node = node.parent;
            }
          }
        }
      }
      element.visitChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(visit);
    return hits;
  }
}
