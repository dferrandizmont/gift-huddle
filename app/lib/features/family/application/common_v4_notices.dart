import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../web_device/application/web_app_provider.dart';
import '../../web_device/application/web_device_providers.dart'
    show webDeviceStateProvider;
import 'protection_providers.dart'
    show isCommonV4ViewProvider, webPendingSecretGiftIdsProvider;

/// Si esta identidad (móvil o web) ya trabaja en una familia RG 4 (ADR 0011).
///
/// En el móvil sale de la `PersonView`; en la web, del motor. Solo lee: no
/// toca nada de la sincronización. Los avisos de la interfaz que dependían
/// del formato anterior (buzón protegido, claves por persona, «pendiente de tu
/// móvil») la miran para callar y dejar solo avisos neutros, iguales para
/// todos.
final isCommonV4AnyProvider = Provider<bool>((ref) {
  if (ref.watch(webAppProvider)) {
    return ref.watch(webDeviceStateProvider.select((s) => s.commonV4));
  }
  return ref.watch(isCommonV4ViewProvider);
});

/// Los regalos que llevan la marca «Pendiente» (1.0.6: cambios de la web que el
/// móvil de su persona aún no ha recogido). En RG 4 no hay buzón que recoger y
/// la marca delataría qué regalos tocó la web: siempre vacío. En el formato
/// anterior, lo de siempre.
final visiblePendingSecretGiftIdsProvider = Provider<Set<String>>((ref) {
  if (ref.watch(isCommonV4AnyProvider)) return const <String>{};
  return ref.watch(webPendingSecretGiftIdsProvider);
});

/// Los cambios propios que se pierden al «Olvidar este ordenador» y que el
/// diálogo avisa (`WebSettingsSection.pendingSecretChanges`). En RG 4 solo
/// cuenta lo propio sin confirmar (1 o 0, nunca cuántos ni de quién): ni
/// cambios retenidos de buzones ni «pendientes de tu móvil». En el formato
/// anterior, la suma de siempre.
final webForgetPendingChangesProvider = Provider<int>(
  (ref) => ref.watch(
    webDeviceStateProvider.select(
      (s) => s.commonV4
          ? s.pendingSecretGifts
          : s.pendingSecretGifts + s.heldSecretChanges,
    ),
  ),
);
