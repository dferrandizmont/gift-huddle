import 'package:clock/clock.dart';

import '../../../l10n/app_localizations.dart';
import '../domain/sync_status.dart';

/// La línea de estado: «Sincronizado hace 1 min», «Sin conexión, se enviará
/// luego»...
String syncStatusText(
  AppLocalizations l10n,
  SyncStatus status, {
  DateTime? now,
}) {
  switch (status.phase) {
    case SyncPhase.notConfigured:
      return l10n.syncStatusNotConfigured;
    case SyncPhase.noFamily:
      return l10n.syncStatusNoFamily;
    case SyncPhase.disabled:
      return l10n.syncStatusDisabled;
    case SyncPhase.removed:
      return l10n.healthRevokedTitle;
    case SyncPhase.idle:
      return l10n.syncStatusIdle;
    case SyncPhase.waitingForPeer:
      return l10n.syncStatusWaitingPeer;
    case SyncPhase.syncing:
      return l10n.syncStatusSyncing;
    case SyncPhase.synced:
      return _ago(l10n, status.lastSyncAt, now ?? clock.now());
    case SyncPhase.offline:
      return l10n.syncStatusOffline;
    case SyncPhase.error:
      return l10n.syncStatusError;
  }
}

/// «Sincronizado hace 3 min», para acompañar a un estado que no es «al día»
/// (sin conexión); `null` si nunca se ha sincronizado. Nunca dice «ahora»:
/// junto a «No se puede conectar» parecería que sí hay conexión.
String? syncLastTimeText(AppLocalizations l10n, SyncStatus status) {
  final at = status.lastSyncAt;
  if (at == null) {
    return null;
  }
  final now = clock.now();
  return now.difference(at).inMinutes < 1
      ? l10n.syncStatusSyncedRecently
      : _ago(l10n, at, now);
}

String _ago(AppLocalizations l10n, DateTime? at, DateTime now) {
  if (at == null) {
    return l10n.syncStatusSyncedNow;
  }
  final elapsed = now.difference(at);
  if (elapsed.inMinutes < 1) {
    return l10n.syncStatusSyncedNow;
  }
  if (elapsed.inHours < 1) {
    return l10n.syncStatusSyncedMinutes(elapsed.inMinutes);
  }
  if (elapsed.inDays < 1) {
    return l10n.syncStatusSyncedHours(elapsed.inHours);
  }
  return l10n.syncStatusSyncedDays(elapsed.inDays);
}

/// El estado en una o dos palabras, para la fila «Móviles de la familia» de
/// Ajustes («2 · al día»); `null` si esta versión no sincroniza o si todavía
/// no hay un segundo móvil (la fila dice entonces «Solo este»).
String? syncShortText(AppLocalizations l10n, SyncStatus status) {
  switch (status.phase) {
    case SyncPhase.notConfigured:
    case SyncPhase.noFamily:
    case SyncPhase.waitingForPeer:
      return null;
    case SyncPhase.disabled:
      return l10n.syncShortOff;
    case SyncPhase.removed:
      return l10n.healthRevokedTitle;
    case SyncPhase.idle:
      return l10n.syncShortPending;
    case SyncPhase.syncing:
      return l10n.syncShortSyncing;
    case SyncPhase.synced:
      return l10n.syncShortUpToDate;
    case SyncPhase.offline:
      return l10n.syncShortOffline;
    case SyncPhase.error:
      return l10n.syncShortError;
  }
}

/// La explicación de un error de sincronización, o `null` si no hay.
String? syncIssueText(AppLocalizations l10n, SyncStatus status) {
  if (status.phase != SyncPhase.error) {
    return null;
  }
  switch (status.issue ?? SyncIssue.unknown) {
    case SyncIssue.auth:
      return l10n.syncIssueAuth;
    case SyncIssue.clockDrift:
      return l10n.syncIssueClockDrift;
    case SyncIssue.tooLarge:
      return l10n.syncIssueTooLarge;
    case SyncIssue.firstUploadTooLarge:
      return l10n.syncIssueFirstUpload;
    case SyncIssue.server:
      return l10n.syncIssueServer;
    case SyncIssue.protocol:
      return l10n.syncIssueProtocol;
    case SyncIssue.updateRequired:
      return l10n.syncIssueUpdateRequired;
    case SyncIssue.rateLimited:
      final retryAt = status.retryAt;
      final remaining = retryAt?.difference(clock.now());
      return remaining != null && remaining > Duration.zero
          ? pairingRateLimitText(l10n, remaining)
          : l10n.syncIssueRateLimited;
    case SyncIssue.unreadable:
      return l10n.syncIssueUnreadable;
    case SyncIssue.unknown:
      return l10n.syncIssueUnknown;
  }
}

/// Lo que queda de una espera, como «1:05».
String countdownText(Duration left) {
  final seconds = left.isNegative ? 0 : (left.inMilliseconds + 999) ~/ 1000;
  return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
}

/// Espera máxima que anuncia el relay en `Retry-After`.
const _relayMaxRetryAfter = Duration(hours: 1);

/// Indica cuánto esperar antes de volver a crear una invitación.
String pairingRateLimitText(AppLocalizations l10n, Duration? retryAfter) {
  final millis = retryAfter?.inMilliseconds ?? 0;
  if (millis <= 0) return l10n.pairingRateLimitWait;
  // El cupo de listas nuevas recorta su `Retry-After` a justo una hora aunque
  // el cupo diario dure más: con ese valor exacto no se promete un plazo. Las
  // esperas reales (más cortas o más largas) siguen diciendo los minutos.
  if (millis == _relayMaxRetryAfter.inMilliseconds) {
    return l10n.pairingRateLimitLong;
  }
  return l10n.pairingRateLimitMinutes((millis + 59999) ~/ 60000);
}
