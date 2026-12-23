// SOLO PARA DESARROLLO. Sonda de fluidez de la web de demostración
// (`main_demo.dart` con `DEMO_PERF=true`): cuelga de `window` lo que usa
// `tool/perf/web.mjs`. No la importa nada de la app.
//
// - `ghFind(texto, contiene)`: los centros (y lo de `ghBox`), en píxeles CSS, de los textos,
//   etiquetas o ayudas que recibirían un clic ahora mismo.
// - `ghBox(texto, n)`: del n-ésimo de esos, `[izquierda, centro vertical,
//   escala de interfaz]`, o `null`.
// - `ghFrames()`: los fotogramas desde la última llamada, `[vsync, build,
//   raster, fin]` en microsegundos del reloj de la página.
// - `ghUnlock()`: lo que hace el desbloqueo con el PIN en este aparato (derivar
//   la clave y abrir una caja con la familia entera) y lo que tarda, en ms.
// - `ghSync()`: fusiona un cambio ajeno, como si llegara por sincronización.
import 'dart:convert';
import 'dart:js_interop';
import 'dart:ui' show FramePhase, FrameTiming;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/web_device/data/vault_crypto.dart';
import 'package:regalos/features/web_device/data/vault_store.dart';

@JS()
external set ghFind(JSFunction f);
@JS()
external set ghBox(JSFunction f);
@JS()
external set ghFrames(JSFunction f);
@JS()
external set ghUnlock(JSFunction f);
@JS()
external set ghSync(JSFunction f);

/// Pone la sonda en `window`.
void installWebPerfProbe(ProviderContainer container) {
  final frames = <FrameTiming>[];
  SchedulerBinding.instance.addTimingsCallback(frames.addAll);
  ghFrames = () {
    final out = [
      for (final f in frames)
        [
          f.timestampInMicroseconds(FramePhase.vsyncStart),
          f.buildDuration.inMicroseconds,
          f.rasterDuration.inMicroseconds,
          f.timestampInMicroseconds(FramePhase.rasterFinish),
        ],
    ];
    frames.clear();
    return jsonEncode(out).toJS;
  }.toJS;
  ghFind = (JSString text, JSBoolean contains) {
    return jsonEncode(_find(text.toDart, contains: contains.toDart)).toJS;
  }.toJS;
  ghBox = (JSString text, JSNumber? pick) {
    final hits = _find(text.toDart, contains: false);
    final i = pick?.toDartInt ?? 0;
    return jsonEncode(i < hits.length ? hits[i].sublist(2) : null).toJS;
  }.toJS;
  ghUnlock = () {
    return _unlock(container).toJS;
  }.toJS;
  ghSync = () {
    return _sync(container).toJS;
  }.toJS;
}

VaultSet? _vault;

Future<JSString> _unlock(ProviderContainer container) async {
  const pin = '246813';
  final crypto = VaultCrypto();
  final secret = List<int>.filled(32, 7);
  var set = _vault;
  if (set == null) {
    final header = VaultHeader(
      syncId: 'perf',
      deviceId: 'perf',
      salt: crypto.randomBytes(16),
      guardToken: crypto.randomBytes(32),
      guardVersion: 1,
    );
    final state = await container.read(familyControllerProvider.future);
    final key = await crypto.key(await crypto.derive(pin, header), secret);
    final empty = VaultSet(header: header.toJson(), box: const {});
    set = _vault = await crypto.sealSet(
      empty,
      {'doc': state.doc.toJson()},
      1,
      key,
      header,
    );
  }
  final header = VaultHeader.fromJson(set.header);
  final watch = Stopwatch()..start();
  final derived = await crypto.derive(pin, header);
  final derive = watch.elapsedMicroseconds / 1000;
  final opened = await crypto.openSet(
    set,
    await crypto.key(derived, secret),
    header,
  );
  final open = watch.elapsedMicroseconds / 1000 - derive;
  FamilyDoc.fromJson(Map<String, Object?>.from(opened.data['doc']! as Map));
  final parse = watch.elapsedMicroseconds / 1000 - derive - open;
  return jsonEncode({'derivar': derive, 'abrir': open, 'leer': parse}).toJS;
}

int _touches = 0;

/// Un regalo de Nora que cambia de título en otro aparato.
Future<void> _sync(ProviderContainer container) async {
  final c = container.read(familyControllerProvider.notifier);
  final current = await container.read(familyControllerProvider.future);
  final node = current.identity!.node;
  const id = 'perf-sync-touch';
  await c.mergeRemote(
    FamilyDoc.empty(current.doc.listId).set(
      HlcClock(node: node, last: current.doc.maxStamp),
      Collections.gifts,
      id,
      Gift(
        id: id,
        recipientId: 'nora',
        title: 'Cambio de sincronización ${_touches++}',
        status: GiftStatus.idea,
        rawStatus: GiftStatus.idea.name,
        surprise: false,
        year: 2026,
      ).toFields(),
    ),
    fromNode: node,
  );
}

List<List<double>> _find(String text, {required bool contains}) {
  final view = WidgetsBinding.instance.platformDispatcher.views.first;
  final size = view.physicalSize / view.devicePixelRatio;
  bool matches(String? value) =>
      value != null && (contains ? value.contains(text) : value == text);
  final hits = <List<double>>[];
  void visit(Element element) {
    final found = switch (element.widget) {
      Text(:final data) => matches(data),
      Semantics(:final properties) => matches(properties.label),
      Tooltip(:final message) => matches(message),
      _ => false,
    };
    if (found) {
      final box = element.renderObject;
      if (box is RenderBox && box.attached && box.hasSize) {
        final toWindow = box.getTransformTo(null);
        final center = MatrixUtils.transformPoint(
          toWindow,
          box.size.center(Offset.zero),
        );
        final left = MatrixUtils.transformPoint(
          toWindow,
          box.size.centerLeft(Offset.zero),
        );
        if ((Offset.zero & size).contains(center)) {
          final result = HitTestResult();
          WidgetsBinding.instance.hitTestInView(result, center, view.viewId);
          final path = {for (final entry in result.path) entry.target};
          RenderObject? node = box;
          for (var i = 0; i < 12 && node != null; i++) {
            if (path.contains(node) && node is! RenderView) {
              hits.add([
                center.dx,
                center.dy,
                left.dx,
                left.dy,
                toWindow.getMaxScaleOnAxis(),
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
