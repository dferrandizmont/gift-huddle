import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'protection_providers.dart';

/// Cuánto se espera antes de decir que la lista se está actualizando (o que no
/// se puede leer): casi siempre dura mucho menos y no debe parpadear nada.
const Duration kGiftsNoticeDelay = Duration(milliseconds: 300);

final giftsNoticeTimerProvider =
    Provider<Timer Function(Duration, void Function())>((_) => Timer.new);

/// Lo que tiene que enseñar una pantalla donde irían los regalos.
enum GiftsNotice {
  /// Lo que hay es lo que hay: una lista vacía está vacía de verdad.
  ready,

  /// Falta algo, pero aún no se dice: el hueco se queda como está, sin el
  /// texto de «no hay regalos» ni cifras a cero.
  holding,

  /// Se está actualizando.
  updating,

  /// No se pueden leer; siguen guardados.
  unavailable;

  /// Si no se puede dar por buena una lista vacía ni una cifra.
  bool get pending => this != ready;
}

// Solo avisa al cruzar de «listo» a «no listo»: pasar de actualizando a no
// disponible no vuelve a empezar la espera.
final _pendingProvider = Provider.autoDispose<bool>(
  (ref) => ref.watch(giftsReadStateProvider) != GiftsReadState.ready,
);

/// Si ya ha pasado la espera. Una sola para toda la app: las pantallas que se
/// abren después no vuelven a contarla.
final _dueProvider = NotifierProvider.autoDispose<_Due, bool>(_Due.new);

class _Due extends Notifier<bool> {
  @override
  bool build() {
    if (!ref.watch(_pendingProvider)) return false;
    final timer = ref.read(giftsNoticeTimerProvider)(
      kGiftsNoticeDelay,
      () => state = true,
    );
    ref.onDispose(timer.cancel);
    return false;
  }
}

/// [giftsReadStateProvider] con la espera ([kGiftsNoticeDelay]) puesta. Es lo
/// que miran las pantallas; en la web y en las familias v1, siempre
/// [GiftsNotice.ready].
final giftsNoticeProvider = Provider.autoDispose<GiftsNotice>((ref) {
  final state = ref.watch(giftsReadStateProvider);
  // Siempre observada, para que la espera empiece con la primera mirada.
  final due = ref.watch(_dueProvider);
  return switch (state) {
    GiftsReadState.ready => GiftsNotice.ready,
    _ when !due => GiftsNotice.holding,
    GiftsReadState.updating => GiftsNotice.updating,
    GiftsReadState.unavailable ||
    GiftsReadState.reconnectRequired => GiftsNotice.unavailable,
  };
});
