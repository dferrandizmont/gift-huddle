import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../sync/application/sync_controller.dart'
    show syncProjectionRevokedProvider;
import '../../web_device/application/web_app_provider.dart';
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
