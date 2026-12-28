import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/sync/pairing_v2.dart'
    show syncProtocolOf, kSyncProtocolV2;
import '../../sync/application/sync_controller.dart'
    show syncProjectionRevokedProvider;
import '../../web_device/application/web_app_provider.dart';
import 'family_controller.dart';
import 'family_providers.dart';

/// Si las listas salen sin regalos porque han quitado este móvil de la
/// familia: entonces las pantallas vacías lo explican en vez de decir que no
/// hay regalos (QA 1.0.16, m1). La web tiene su propia pantalla de acceso.
final giftsHiddenByRemovalProvider = Provider<bool>((ref) {
  if (ref.watch(webAppProvider)) return false;
  if (ref.watch(syncProjectionRevokedProvider).value != true) return false;
  return ref.watch(
    familyFullViewProvider.select((view) => view.allGifts.isEmpty),
  );
});

/// Si aún no se sabe si han quitado este móvil del grupo y no se ve ningún
/// regalo. Quitado se queda sin ninguno: hasta saberlo, una lista vacía no se
/// da por vacía.
final giftsRemovalUnknownProvider = Provider<bool>((ref) {
  if (ref.watch(webAppProvider)) return false;
  final grouped = ref.watch(
    familyControllerProvider.select((state) {
      final family = state.value;
      return family != null && syncProtocolOf(family.doc) == kSyncProtocolV2;
    }),
  );
  if (!grouped) return false;
  final revoked = ref.watch(syncProjectionRevokedProvider);
  if (revoked.hasValue || revoked.hasError || !revoked.isLoading) return false;
  return ref.watch(
    familyFullViewProvider.select((view) => view.allGifts.isEmpty),
  );
});

/// Si no se ofrece apuntar un regalo: saldría ya oculto, o aún no se sabe.
final giftAddingBlockedProvider = Provider<bool>(
  (ref) =>
      ref.watch(giftsHiddenByRemovalProvider) ||
      ref.watch(giftsRemovalUnknownProvider),
);
