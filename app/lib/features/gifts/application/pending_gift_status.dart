import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/sync/model.dart';
import '../../family/application/family_providers.dart';
import '../../family/application/person_view_provider.dart';
import '../../lock/application/lock_controller.dart';

/// El estado que el usuario acaba de poner a un regalo (o a un plan de deseo)
/// y que lo guardado todavía no enseña: las filas pintan `pendiente ??
/// guardado`, así que la casilla responde en el mismo fotograma del toque,
/// sin esperar a cifrar, guardar y reproyectar.
///
/// Solo pintan con él la casilla, el texto del estado y el barrido de
/// «entregado»; totales y contadores salen de lo guardado.
///
/// Un pendiente se retira cuando ya no queda nada por escribir de ese regalo y
/// la vista está al día (lo guardado manda entonces, sea lo pedido o lo que
/// haya llegado de otro móvil), si la escritura falla, si el regalo desaparece
/// o si la app se bloquea o cambia de familia.
///
/// Privacidad: solo guarda ids y estados de lo que ya se ve.
class PendingGiftStatus extends Notifier<Map<String, GiftStatus>> {
  /// Por regalo, la última escritura pedida y cuántas quedan sin acabar.
  final Map<String, ({int last, int writing})> _writes = {};
  int _ticket = 0;

  @override
  Map<String, GiftStatus> build() {
    // Al bloquear o cambiar de familia se vacía.
    ref.watch(lockControllerProvider.select((s) => s.value?.locked ?? false));
    ref.watch(familyStateProvider.select((s) => s?.identity?.listId));
    _writes.clear();
    void later(Object? _, Object? _) => scheduleMicrotask(() {
      if (ref.mounted) _reconcile();
    });
    ref
      ..listen(familyFullViewProvider, later)
      ..listen(projectedPlansByWishProvider, later)
      ..listen(authorizedProjectionProvider, later);
    return const {};
  }

  /// Pinta [status] en [id] ya y lo guarda con [save]; [saved] dice si el
  /// resultado cuenta como guardado. Si no, o si [save] lanza, la fila vuelve
  /// a lo guardado.
  Future<T> write<T>(
    String id,
    GiftStatus status,
    Future<T> Function() save, {
    required bool Function(T result) saved,
  }) async {
    final ticket = ++_ticket;
    _writes[id] = (last: ticket, writing: (_writes[id]?.writing ?? 0) + 1);
    state = {...state, id: status};
    var ok = false;
    try {
      final result = await save();
      ok = saved(result);
      return result;
    } finally {
      _finished(id, ticket, ok: ok);
    }
  }

  void _finished(String id, int ticket, {required bool ok}) {
    final write = _writes[id];
    // Sin apunte, ya se vació (bloqueo, otra familia, el regalo no está).
    if (!ref.mounted || write == null) return;
    _writes[id] = (last: write.last, writing: write.writing - 1);
    if (!ok && ticket == write.last) {
      _drop(id);
      return;
    }
    if (write.writing == 1) unawaited(_catchUp());
  }

  /// La escritura acaba antes de que llegue la vista nueva (se reproyecta en
  /// asíncrono): se espera a la proyección antes de soltar el pendiente.
  Future<void> _catchUp() async {
    try {
      await ref.read(authorizedProjectionProvider.future);
      if (ref.mounted && ref.read(isCommonV4ViewProvider)) {
        await ref.read(personViewProvider.future);
      }
    } on Object {
      // Con la proyección en error, lo pintado es lo que hay.
    }
    if (ref.mounted) _reconcile();
  }

  void _reconcile() {
    if (state.isEmpty) return;
    final view = ref.read(familyFullViewProvider);
    final reprojecting =
        ref.read(authorizedProjectionProvider).isLoading ||
        (ref.read(isCommonV4ViewProvider) &&
            ref.read(personViewProvider).isLoading);
    for (final id in state.keys.toList()) {
      final exists =
          ref.read(wishPlanOfGiftProvider(id)) != null ||
          view.allGifts.any((g) => g.id == id);
      final writing = (_writes[id]?.writing ?? 0) > 0;
      if (!exists || (!writing && !reprojecting)) _drop(id);
    }
  }

  void _drop(String id) {
    _writes.remove(id);
    state = {...state}..remove(id);
  }
}

/// Los estados pendientes de pintar, por id de regalo.
final pendingGiftStatusProvider =
    NotifierProvider<PendingGiftStatus, Map<String, GiftStatus>>(
      PendingGiftStatus.new,
    );

/// El estado con el que se pinta [gift]: el pendiente o el guardado. Úsalo en
/// `build`: se suscribe solo a lo de ese regalo.
GiftStatus shownGiftStatus(WidgetRef ref, Gift gift) =>
    ref.watch(
      pendingGiftStatusProvider.select((pending) => pending[gift.id]),
    ) ??
    gift.status;
