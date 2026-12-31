import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/sync/model.dart';
import '../../../core/sync/wish.dart' show VisibleWishPatch;

/// Lo que un editor lleva sin guardar al cambiar de sitio.
abstract interface class GiftEditorDraft {
  /// Nadie va a recogerlo: deja de retener la sesión.
  void discard();
}

/// Lo que se pide al panel del editor: qué regalo abrir o con qué empezar uno
/// nuevo. Es lo mismo que recibe `openGiftEditor`.
class GiftEditorRequest {
  GiftEditorRequest._({
    required this.serial,
    required this.gift,
    required this.recipientId,
    required this.occasionId,
    required this.giverId,
    required this.status,
    required this.chooseRecipient,
    required this.onOwnPerson,
    Completer<String?>? done,
    this.draft,
  }) : _done = done ?? Completer<String?>();

  /// Número de orden: pedir otro regalo con el panel abierto cambia el editor.
  final int serial;

  /// El regalo que se edita, o `null` para uno nuevo.
  final Gift? gift;
  final String? recipientId;
  final String? occasionId;
  final String? giverId;

  /// El estado con el que empieza un regalo nuevo, o `null` («Idea»).
  final GiftStatus? status;
  final bool chooseRecipient;

  /// Lo que se llama si, en un regalo nuevo, se elige a la persona de este
  /// móvil (solo deseos): ver `GiftEditorScreen.onOwnPerson`.
  final void Function(String personId, VisibleWishPatch draft)? onOwnPerson;

  /// Lo escrito y sin guardar de un editor que cambia de sitio (del panel a una
  /// hoja al estrecharse la ventana, o al revés). Es del editor, que lo deja al
  /// desmontarse; vive solo en memoria y se suelta al terminar la petición.
  Object? draft;

  final Completer<String?> _done;

  GiftEditorRequest _again(int serial) => GiftEditorRequest._(
    serial: serial,
    gift: gift,
    recipientId: recipientId,
    occasionId: occasionId,
    giverId: giverId,
    status: status,
    chooseRecipient: chooseRecipient,
    onOwnPerson: onOwnPerson,
    done: _done,
    draft: draft,
  );
}

/// El panel del editor de regalo del tablero de la web de escritorio
/// (la guía de diseño de escritorio, A): un panel fijo a la derecha
/// que no tapa nada.
///
/// Lo abre `openGiftEditor` cuando hay un [host] (el marco del tablero) y
/// devuelve, como la hoja de siempre, el id del regalo guardado o `null`. Pedir
/// otro regalo con uno abierto lo sustituye, salvo que tenga cambios sin
/// guardar: entonces antes se pregunta, como al cerrarlo.
class GiftEditorPanelController extends ChangeNotifier {
  int _serial = 0;
  int _hosts = 0;
  GiftEditorRequest? _request;

  /// Si hay un marco del tablero que pueda enseñar el panel.
  bool get hosted => _hosts > 0;

  /// Lo que se está editando, o `null` con el panel cerrado.
  GiftEditorRequest? get request => _request;

  /// Si el panel está abierto.
  bool get isOpen => _request != null;

  /// Lo que dice si el formulario abierto tiene cambios sin guardar (lo pone el
  /// editor mientras está en el panel).
  bool Function()? dirtyCheck;

  /// El cierre que pide la persona (Esc, «Cancelar»): lo pone el editor
  /// mientras está en el panel y pregunta antes de descartar cambios.
  Future<void> Function()? closeRequest;

  /// Pide cerrar el panel como lo haría «Cancelar»: con cambios sin guardar se
  /// pregunta antes. Sin editor montado, cierra sin más.
  Future<void> requestClose() async {
    final request = closeRequest;
    if (request != null) {
      await request();
    } else {
      close();
    }
  }

  /// Si el formulario abierto tiene cambios sin guardar.
  bool get isDirty => isOpen && (dirtyCheck?.call() ?? false);

  /// Quién abre en una hoja el editor que el panel deja a medias (lo pone el
  /// marco de la app; sin él, el editor se descarta).
  void Function(GiftEditorRequest request)? onCarry;

  /// El editor que está en una hoja porque venía del panel: lo que le devuelve
  /// a él cuando el panel reaparece.
  void Function()? onHostBack;

  /// El marco del tablero se monta.
  void attach() {
    _hosts++;
    onHostBack?.call();
  }

  /// El marco del tablero se va. Lo abierto se cierra sin guardar, salvo que el
  /// editor haya dejado cambios sin guardar ([stash]): entonces pasa a
  /// [onCarry].
  void detach() {
    _hosts = _hosts > 0 ? _hosts - 1 : 0;
    if (_hosts > 0) return;
    final open = _request;
    _request = null;
    if (open == null) return;
    final carry = onCarry;
    if (open.draft != null && carry != null) {
      carry(open);
    } else {
      finish(open);
    }
  }

  /// El editor de [request] se desmonta: [draft] es lo que tiene sin guardar, o
  /// `null` si no tiene nada. Solo cuenta si sigue siendo lo abierto; devuelve
  /// si [draft] se ha quedado aquí.
  bool stash(GiftEditorRequest request, Object? draft) {
    if (!identical(_request, request)) return false;
    request.draft = draft;
    return draft != null;
  }

  /// Vuelve a abrir en el panel un editor que había salido de él, con su
  /// borrador. `false` si no hay panel o ya enseña otra cosa.
  bool takeBack(GiftEditorRequest request) {
    if (!hosted || isOpen) return false;
    _request = request._again(++_serial);
    request.draft = null;
    notifyListeners();
    return true;
  }

  /// Termina [request] (fuera del panel) y suelta su borrador.
  void finish(GiftEditorRequest request, [String? result]) {
    final draft = request.draft;
    request.draft = null;
    if (draft is GiftEditorDraft) draft.discard();
    if (!request._done.isCompleted) request._done.complete(result);
  }

  /// Abre el editor. Devuelve el id del regalo guardado, o `null`.
  ///
  /// Con cambios sin guardar, pedir el regalo que ya se edita no hace nada y
  /// pedir cualquier otra cosa pregunta antes si se descartan.
  Future<String?> open({
    Gift? gift,
    String? recipientId,
    String? occasionId,
    String? giverId,
    GiftStatus? status,
    bool chooseRecipient = false,
    void Function(String personId, VisibleWishPatch draft)? onOwnPerson,
  }) {
    if (isDirty) {
      if (gift != null && gift.id == _request!.gift?.id) {
        return Future<String?>.value();
      }
      return _openAfterClosing(
        () => open(
          gift: gift,
          recipientId: recipientId,
          occasionId: occasionId,
          giverId: giverId,
          status: status,
          chooseRecipient: chooseRecipient,
          onOwnPerson: onOwnPerson,
        ),
      );
    }
    final previous = _request;
    if (previous != null && !previous._done.isCompleted) {
      previous._done.complete(null);
    }
    final next = GiftEditorRequest._(
      serial: ++_serial,
      gift: gift,
      recipientId: recipientId,
      occasionId: occasionId,
      giverId: giverId,
      status: status,
      chooseRecipient: chooseRecipient,
      onOwnPerson: onOwnPerson,
    );
    _request = next;
    notifyListeners();
    return next._done.future;
  }

  /// Pide cerrar lo que hay y, si se cierra, abre lo pedido con [next]. Si se
  /// sigue editando (o se está guardando), lo pedido se deja estar.
  Future<String?> _openAfterClosing(Future<String?> Function() next) async {
    final editing = _request;
    await requestClose();
    if (identical(_request, editing) || !hosted) {
      return null;
    }
    return next();
  }

  /// Cierra el panel; [result] es el id del regalo guardado, si lo hubo.
  void close([String? result]) {
    final open = _request;
    if (open == null) {
      return;
    }
    _request = null;
    finish(open, result);
    notifyListeners();
  }
}

/// El panel del editor de la sesión.
final giftEditorPanelProvider = Provider<GiftEditorPanelController>((ref) {
  final panel = GiftEditorPanelController();
  ref.onDispose(panel.dispose);
  return panel;
});
