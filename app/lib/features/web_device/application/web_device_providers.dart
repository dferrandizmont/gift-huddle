import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/sync/person_view.dart';
import '../../family/application/family_controller.dart';
import '../presentation/web_gate_model.dart';
import 'web_secrets.dart';
import 'web_sync_engine.dart';

/// Overridden only inside the unlocked session's container.
final webGateActionsProvider = Provider<WebGateActions>(
  (ref) => throw StateError('No web session'),
);
final webSyncEngineProvider = Provider<WebSyncEngine>(
  (ref) => throw StateError('No web session'),
);

/// Lo que decide quién ve qué en esta web, resumido para detectar cambios
/// (ADR 0011): el aval, el bloqueo o la revocación de su persona. Sale de
/// `PersonView` y del estado de la sesión, nunca del contenido: cambia cuando
/// cambia la identidad, no cuando otra persona añade una sorpresa o compra un
/// deseo. Con dos valores iguales, lo abierto (editor, marca del teclado,
/// filtro) sigue valiendo.
@immutable
class WebViewIdentity {
  /// Crea el resumen.
  const WebViewIdentity({
    this.connected = true,
    this.approved = false,
    this.canWrite = false,
    this.personId,
    this.ownPeople = '',
  });

  /// El de una web sin vista todavía.
  static const WebViewIdentity none = WebViewIdentity();

  /// Resume [view] con el estado [status] de la sesión.
  factory WebViewIdentity.of(WebSyncStatus status, PersonView? view) =>
      WebViewIdentity(
        connected: status != WebSyncStatus.disconnected,
        approved: view?.hasApprovedIdentity ?? false,
        canWrite: view?.canWrite ?? false,
        personId: view?.personId,
        ownPeople: view == null
            ? ''
            : (view.ownPeople.toList()..sort()).join(','),
      );

  /// Falso con la web revocada o desconectada.
  final bool connected;

  /// Si la vista tiene una identidad verificada.
  final bool approved;

  /// Si puede escribir.
  final bool canWrite;

  /// Su persona.
  final String? personId;

  /// Las personas cuyos regalos no pinta, ordenadas y unidas.
  final String ownPeople;

  @override
  bool operator ==(Object other) =>
      other is WebViewIdentity &&
      other.connected == connected &&
      other.approved == approved &&
      other.canWrite == canWrite &&
      other.personId == personId &&
      other.ownPeople == ownPeople;

  @override
  int get hashCode =>
      Object.hash(connected, approved, canWrite, personId, ownPeople);
}

/// Acepta el aviso de privacidad de RG 4 de esta web. Lo cambian las pruebas;
/// dentro de la sesión desbloqueada lo hace el motor.
final webPrivacyNoticeAcceptProvider = Provider<Future<void> Function()>(
  (ref) => ref.watch(webSyncEngineProvider).acceptRg4PrivacyNotice,
);

class WebDeviceState {
  const WebDeviceState({
    required this.status,
    required this.hasRoots,
    required this.setAsideChanges,
    required this.persistenceDenied,
    this.activity = WebSyncActivity.idle,
    this.lastUnlockFailedAttempts = 0,
    this.secrets = WebSecretsState.off,
    this.pendingSecretGifts = 0,
    this.heldSecretChanges = 0,
    this.droppedSecretChanges = 0,
    this.heldInboxNames = const <String>[],
    this.heldPlanChanges = 0,
    this.rejectedSecretRecipientDeletes = 0,
    this.rejectedDevicePersonNames = const [],
    this.commonV4 = false,
    this.identity = WebViewIdentity.none,
    this.familyAccess = WebFamilyAccess.legacy,
    this.privacyNoticeRequired = false,
    this.ownChangesUnconfirmed = false,
    this.giftMovesWaitingForInbox = 0,
    this.giftMoveConflictCount = 0,
  });

  /// Si la web opera en RG 4 (ADR 0011). Entonces no hay buzón protegido, ni
  /// claves de sorpresas, ni «secretos pendientes»: esos avisos callan y el
  /// único estado de cambios propios es [ownChangesUnconfirmed].
  final bool commonV4;

  /// Identidad y permisos de la proyección que se muestra.
  final WebViewIdentity identity;

  /// Acceso familiar según el móvil emparejador en RG 4.
  final WebFamilyAccess familyAccess;

  /// Compatibilidad temporal con los widgets de la versión anterior.
  bool get needsVoucher => false;

  /// Si falta aceptar el aviso de privacidad de RG 4: el mismo texto y el
  /// mismo momento para toda persona, tenga o no sorpresas.
  final bool privacyNoticeRequired;

  /// Si esta web tiene cambios propios sin confirmar en la lista familiar.
  /// Solo habla de lo suyo: ni cuántos ni de qué persona.
  final bool ownChangesUnconfirmed;

  /// Queued moves whose legacy inbox gift needs recovery into the common.
  final int giftMovesWaitingForInbox;

  /// Queued moves held by a recipient conflict visible to this web.
  final int giftMoveConflictCount;

  /// Wish plans kept in the queue because another phone of the family does
  /// not understand them yet («Actualiza los demás móviles», ADR 0010).
  final int heldPlanChanges;

  /// What the web can do with secret gifts now (1.0.6, ADR 0009): the
  /// screens show «vuelve a conectar…», «abre la app en tu móvil…» or the
  /// shared-computer notice from here.
  final WebSecretsState secrets;

  /// Secret gifts with changes waiting for the phone («Pendiente de tu
  /// móvil»). Also the warning before «Olvidar este ordenador».
  final int pendingSecretGifts;

  /// Secret changes kept in the queue while the surprises are closed.
  final int heldSecretChanges;

  /// Secret changes dropped in this session because their gift is gone.
  final int droppedSecretChanges;

  /// Names of the people whose change box the server has not accepted yet
  /// (it is retried by itself).
  final List<String> heldInboxNames;

  /// Whether the idle lock is the short one (5 minutes).
  bool get secretsOpen => secrets == WebSecretsState.open;
  final WebSyncStatus status;
  final bool hasRoots, persistenceDenied;
  final int setAsideChanges;
  final int rejectedSecretRecipientDeletes;
  final List<String> rejectedDevicePersonNames;

  /// Uploading / offline hint for the status line (read-only).
  final WebSyncActivity activity;

  /// Wrong PINs since the last correct unlock, as reported on opening.
  final int lastUnlockFailedAttempts;
}

/// Whether the "failed attempts" notice was already dismissed in this unlocked
/// session. It lives in the session container, so a new unlock starts fresh.
class WebFailedAttemptsDismissed extends Notifier<bool> {
  @override
  bool build() => false;

  /// Hides the notice for the rest of the session.
  void dismiss() => state = true;
}

final webFailedAttemptsDismissedProvider =
    NotifierProvider<WebFailedAttemptsDismissed, bool>(
      WebFailedAttemptsDismissed.new,
    );

/// Batch 5b can watch this for the pending/re-pair, set-aside and persistence
/// notices. Family candidates also notify when only the registry has changed.
final webDeviceStateProvider = Provider<WebDeviceState>((ref) {
  ref.watch(familyControllerProvider);
  final engine = ref.watch(webSyncEngineProvider);
  final commonV4 = engine.isCommonV4;
  final unconfirmed = engine.ownChangesUnconfirmed;
  return WebDeviceState(
    commonV4: commonV4,
    identity: WebViewIdentity.of(engine.status, engine.personView),
    familyAccess: engine.familyAccess,
    privacyNoticeRequired: engine.rg4PrivacyNoticeRequired,
    ownChangesUnconfirmed: unconfirmed,
    giftMovesWaitingForInbox: engine.giftMovesWaitingForInbox,
    giftMoveConflictCount: engine.giftMoveConflictCount,
    status: engine.status,
    hasRoots: engine.hasRoots,
    setAsideChanges: engine.setAsideCount,
    rejectedSecretRecipientDeletes: engine.rejectedSecretRecipientDeletes,
    rejectedDevicePersonNames: engine.rejectedDevicePersonNames,
    persistenceDenied: engine.vault.persistenceGranted == false,
    activity: engine.activity,
    lastUnlockFailedAttempts: engine.vault.lastUnlockFailedAttempts,
    secrets: engine.secrets.state,
    // En RG 4 el aviso de «olvidar este ordenador» usa el mismo contador:
    // 1 si hay cambios propios sin confirmar, 0 si no (nunca cuántos).
    pendingSecretGifts: commonV4
        ? (unconfirmed ? 1 : 0)
        : engine.pendingSecretGiftIds.length,
    heldSecretChanges: engine.heldSecretCount,
    droppedSecretChanges: engine.discardedSecretCount,
    heldPlanChanges: commonV4 ? 0 : engine.heldPlanCount,
    heldInboxNames: [
      for (final id in commonV4 ? const <String>[] : engine.heldInboxPeople)
        ?ref
            .watch(familyControllerProvider)
            .value
            ?.fullView
            .recipientsById[id]
            ?.name,
    ]..sort(),
  );
});
