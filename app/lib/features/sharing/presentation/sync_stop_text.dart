import '../../../l10n/app_localizations.dart';
import '../../sync/application/family_devices.dart';
import '../../sync/application/recovery_maintenance.dart';

/// Lo que dice «¿Dejar de sincronizar?»: lo de siempre y, delante, lo que
/// además se pierde según lo que este móvil tenga: su código de recuperación y
/// las webs que vinculó.
///
/// [rows] es `null` cuando la familia no lleva registro de dispositivos (no
/// puede haber webs); con [rowsKnown] a `false` todavía no se sabe, y se avisa.
String syncStopBody(
  AppLocalizations l10n, {
  required RecoveryStatus recovery,
  required List<FamilyDeviceRow>? rows,
  required bool rowsKnown,
}) {
  final code = switch (recovery.readiness) {
    RecoveryReadiness.absent || RecoveryReadiness.transferred => false,
    _ => true,
  };
  final webs =
      !rowsKnown ||
      (rows?.any((row) => !row.isSelf && row.isWeb && !row.isInactiveWeb) ??
          false);
  final lost = [
    if (code) l10n.syncStopRecoveryNote,
    if (webs) l10n.syncStopWebsNote,
  ].join(' ');
  return lost.isEmpty
      ? l10n.syncStopConfirmBody
      : '$lost\n\n${l10n.syncStopConfirmBody}';
}
