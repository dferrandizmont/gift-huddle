import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../sync/application/sync_controller.dart'
    show syncControllerProvider;
import '../application/family_controller.dart';
import '../application/person_view_provider.dart';

/// Lo que la interfaz de los regalos en secreto le pide a la lógica (pedir,
/// confirmar y quitar la protección de una persona, y reintentar sus regalos
/// pendientes). Las hojas usan este contrato con los controladores de familia
/// y de sincronización.
abstract class ProtectionActions {
  /// Pide la protección de [personId]: solo guarda la petición.
  Future<void> request(String personId);

  /// Confirma la petición desde un móvil con permiso.
  Future<void> activate(String personId);

  /// Quita la protección: publica todos los regalos disponibles.
  Future<void> deactivate(String personId);

  /// Vuelve a intentar que se compartan los regalos pendientes de [personId].
  Future<void> retryPending(String personId);
}

class _ControllerActions implements ProtectionActions {
  _ControllerActions(this._ref);

  final Ref _ref;

  FamilyController get _controller =>
      _ref.read(familyControllerProvider.notifier);

  @override
  Future<void> request(String personId) =>
      _controller.requestProtection(personId);

  @override
  Future<void> activate(String personId) =>
      _controller.activateProtection(personId);

  @override
  Future<void> deactivate(String personId) =>
      _controller.deactivateProtection(personId);

  @override
  Future<void> retryPending(String personId) async {
    final view = (await _ref.read(personViewProvider.future)).snapshot;
    if (view == null) {
      await _controller.retryPendingProtectedGifts(personId);
    } else {
      await _ref.read(syncControllerProvider.notifier).syncNow();
    }
  }
}

/// Las acciones de protección y de reintento de regalos pendientes.
final protectionActionsProvider = Provider<ProtectionActions>(
  _ControllerActions.new,
);
