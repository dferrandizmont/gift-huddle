import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../application/sync_controller.dart';
import '../domain/sync_status.dart';

/// Si lo que se borra aquí se borrará también en los otros móviles: con la
/// sincronización apagada, o con este móvil quitado de la familia, no, y los
/// avisos de borrado no lo dicen.
bool deleteReachesOthers(WidgetRef ref) {
  final phase = ref.read(syncControllerProvider).phase;
  return phase != SyncPhase.disabled && phase != SyncPhase.removed;
}
