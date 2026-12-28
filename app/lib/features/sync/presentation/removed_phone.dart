import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../web_device/application/web_app_provider.dart';
import '../application/sync_controller.dart';
import '../domain/sync_status.dart';

/// Si han quitado este móvil de la familia: no se le ofrece lo que ya no puede
/// hacer (apuntar deseos, conectar otro móvil o la web). La web tiene su
/// propia pantalla de acceso.
final phoneRemovedProvider = Provider<bool>((ref) {
  if (ref.watch(webAppProvider)) return false;
  return ref.watch(syncProjectionRevokedProvider).value == true ||
      ref.watch(syncControllerProvider.select((s) => s.phase)) ==
          SyncPhase.removed;
});
