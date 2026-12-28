import 'package:clock/clock.dart';
import 'package:flutter/material.dart' show DateUtils;
import 'package:intl/intl.dart';

import '../../../core/format/dates.dart';
import '../../../l10n/app_localizations.dart';
import '../../sync/application/recovery_providers.dart';

/// Lo que le pasa a una recuperación, en el lenguaje de la persona: cada
/// código técnico de `RecoveryApplicationException` o de la causa del estado
/// cae en uno de estos grupos y cada grupo tiene su texto.
enum RecoveryProblem {
  /// Sin red o el servidor no responde: se puede reintentar.
  offline,

  /// El servidor responde, pero no admite más por ahora: demasiados intentos o
  /// demasiados cambios de código en un día.
  tooMany,

  /// El código no abre ninguna copia.
  wrongCode,

  /// El código se cambió o se quitó.
  retired,

  /// Este móvil ya no está en la familia.
  removed,

  /// Falta una parte de la lista: lo descargado se conserva.
  incomplete,

  /// Hay otra operación en marcha.
  busy,

  /// La copia es de una versión que esta app no abre, o está dañada.
  unsupported,

  /// Este móvil no tiene servidor al que hablar.
  unavailable,

  /// Este móvil ya tiene una familia: el código solo sirve en uno vacío.
  otherFamily,

  /// La copia cifrada no ha quedado preparada en el servidor.
  notReady,

  /// Hay una recuperación a medias en este móvil: se reanuda o se cancela
  /// antes de crear o unirse a una familia.
  restorePending,

  /// La persona de «Yo» cambió (o hay una invalidación pendiente) y el código
  /// ya no es el de la persona actual: hay que crear uno nuevo.
  personChanged,

  /// Este móvil perdió los datos de su código: hay que crear uno nuevo.
  lost,

  /// Falta aceptar el aviso de cómo se guardan las sorpresas.
  notice,

  /// El cambio de código se canceló antes de confirmar las palabras nuevas:
  /// valen las anteriores.
  rotationCancelled,

  /// Cualquier otra cosa.
  other,
}

/// El grupo de un código de error o de una causa de estado.
RecoveryProblem recoveryProblemOf(String? code) => switch (code) {
  'network' || 'server' => RecoveryProblem.offline,
  // La lista lo dice con el nombre del fallo; las copias, con el del servidor.
  'rateLimited' || 'rate_limited' => RecoveryProblem.tooMany,
  'not_found' ||
  'invalid_code_or_capsule' ||
  'invalid_capsule' => RecoveryProblem.wrongCode,
  'recovery_retired' || 'recovery_not_active' => RecoveryProblem.retired,
  'revoked' || 'unauthorized' => RecoveryProblem.removed,
  'operation_pending' ||
  'recovery_in_progress' ||
  'setup_pending' ||
  'already_configured' => RecoveryProblem.busy,
  'unsupported_or_invalid_data' ||
  'local_or_unsupported_state' ||
  'unsupported_local_context' ||
  'protocol' ||
  'tooLarge' ||
  'recovery_too_large' => RecoveryProblem.unsupported,
  'recovery_journal_replaced' => RecoveryProblem.lost,
  'not_configured' => RecoveryProblem.unavailable,
  'has_family' ||
  'different_family' ||
  'existing_v1_family' => RecoveryProblem.otherFamily,
  'publication_pending' => RecoveryProblem.notReady,
  'restore_pending' => RecoveryProblem.restorePending,
  'privacy_notice_required' => RecoveryProblem.notice,
  'recovery_rotation_cancelled' => RecoveryProblem.rotationCancelled,
  'missing_common_keyring' ||
  'incomplete_remote' ||
  'incomplete_installation' ||
  'transition_pending' ||
  'local_resources_pending' ||
  'renewal_pending' ||
  'person_changed' ||
  'generation_gone' ||
  'snapshot_rollback' ||
  'capsule_rollback' ||
  'identity_changed' ||
  'local_identity_conflict' ||
  'capsule_revision_mismatch' ||
  'capsule_verification_failed' => RecoveryProblem.incomplete,
  _ => RecoveryProblem.other,
};

/// El grupo de una excepción de la capa de aplicación.
RecoveryProblem recoveryProblemOfException(RecoveryApplicationException e) {
  // Como excepción de comprobar o guardar un código; como causa de estado de
  // una restauración, `person_changed` sigue siendo «incompleta».
  if (e.code == 'person_changed') {
    return RecoveryProblem.personChanged;
  }
  final byCode = recoveryProblemOf(e.code);
  if (byCode != RecoveryProblem.other) {
    return byCode;
  }
  return e.retryable ? RecoveryProblem.offline : RecoveryProblem.other;
}

/// Los problemas en los que escribir otro código tiene sentido.
bool recoveryProblemAllowsOtherCode(RecoveryProblem problem) =>
    problem == RecoveryProblem.wrongCode ||
    problem == RecoveryProblem.retired ||
    problem == RecoveryProblem.removed ||
    problem == RecoveryProblem.unsupported;

/// Los problemas que se arreglan reintentando.
bool recoveryProblemAllowsRetry(RecoveryProblem problem) =>
    problem == RecoveryProblem.offline ||
    problem == RecoveryProblem.tooMany ||
    problem == RecoveryProblem.incomplete ||
    problem == RecoveryProblem.busy ||
    problem == RecoveryProblem.notReady ||
    problem == RecoveryProblem.notice ||
    problem == RecoveryProblem.other;

/// El título de [problem].
String recoveryProblemTitle(AppLocalizations l10n, RecoveryProblem problem) =>
    switch (problem) {
      RecoveryProblem.offline => l10n.recoveryProblemOfflineTitle,
      RecoveryProblem.tooMany => l10n.recoveryProblemTooManyTitle,
      RecoveryProblem.wrongCode => l10n.recoveryProblemWrongTitle,
      RecoveryProblem.retired => l10n.recoveryProblemRetiredTitle,
      RecoveryProblem.removed => l10n.recoveryProblemRemovedTitle,
      RecoveryProblem.incomplete => l10n.recoveryProblemIncompleteTitle,
      RecoveryProblem.busy => l10n.recoveryProblemBusyTitle,
      RecoveryProblem.unsupported => l10n.recoveryProblemUnsupportedTitle,
      RecoveryProblem.unavailable => l10n.recoveryProblemUnavailableTitle,
      RecoveryProblem.otherFamily => l10n.recoveryProblemFamilyTitle,
      RecoveryProblem.notReady => l10n.recoveryProblemNotReadyTitle,
      RecoveryProblem.restorePending => l10n.recoveryProblemPendingTitle,
      RecoveryProblem.personChanged => l10n.recoveryProblemPersonTitle,
      RecoveryProblem.lost => l10n.recoveryProblemLostTitle,
      RecoveryProblem.notice => l10n.recoveryProblemNoticeTitle,
      RecoveryProblem.rotationCancelled =>
        l10n.recoveryProblemRotationCancelledTitle,
      RecoveryProblem.other => l10n.recoveryProblemOtherTitle,
    };

/// «Se podrá volver a intentar a las 18:30», con el día si no es hoy; `null`
/// si no se sabe cuándo o ya ha pasado.
String? recoveryRetryAtText(AppLocalizations l10n, DateTime? retryAt) {
  final now = clock.now();
  if (retryAt == null || !retryAt.isAfter(now)) {
    return null;
  }
  // La hora se dice sin segundos: con alguno de más, el minuto siguiente,
  // para no anunciar el reintento antes de que se pueda.
  final exact = retryAt.toLocal();
  final over = Duration(
    seconds: exact.second,
    milliseconds: exact.millisecond,
    microseconds: exact.microsecond,
  );
  final at = over == Duration.zero
      ? exact
      : exact.add(const Duration(minutes: 1) - over);
  final time = DateFormat.Hm(l10n.localeName).format(at);
  return DateUtils.isSameDay(at, now.toLocal())
      ? l10n.recoveryRetryAt(at.hour, time)
      : l10n.recoveryRetryAtDay(
          at.hour,
          longDayMonth(at.month, at.day, l10n.localeName),
          time,
        );
}

/// La explicación de [problem]. Con [retryAt], el límite del servidor dice
/// cuándo se levanta.
String recoveryProblemBody(
  AppLocalizations l10n,
  RecoveryProblem problem, {
  DateTime? retryAt,
}) {
  final until = problem == RecoveryProblem.tooMany
      ? recoveryRetryAtText(l10n, retryAt)
      : null;
  if (until != null) {
    return '${l10n.recoveryTooManyKept} $until';
  }
  return switch (problem) {
      RecoveryProblem.offline => l10n.recoveryProblemOfflineBody,
      RecoveryProblem.tooMany => l10n.recoveryProblemTooManyBody,
      RecoveryProblem.wrongCode => l10n.recoveryProblemWrongBody,
      RecoveryProblem.retired => l10n.recoveryProblemRetiredBody,
      RecoveryProblem.removed => l10n.recoveryProblemRemovedBody,
      RecoveryProblem.incomplete => l10n.recoveryProblemIncompleteBody,
      RecoveryProblem.busy => l10n.recoveryProblemBusyBody,
      RecoveryProblem.unsupported => l10n.recoveryProblemUnsupportedBody,
      RecoveryProblem.unavailable => l10n.recoveryProblemUnavailableBody,
      RecoveryProblem.otherFamily => l10n.recoveryProblemFamilyBody,
      RecoveryProblem.notReady => l10n.recoveryProblemNotReadyBody,
      RecoveryProblem.restorePending => l10n.recoveryProblemPendingBody,
      RecoveryProblem.personChanged => l10n.recoveryProblemPersonBody,
      RecoveryProblem.lost => l10n.recoveryProblemLostBody,
      RecoveryProblem.notice => l10n.recoveryProblemNoticeBody,
      RecoveryProblem.rotationCancelled =>
        l10n.recoveryProblemRotationCancelledBody,
      RecoveryProblem.other => l10n.recoveryProblemOtherBody,
    };
}
