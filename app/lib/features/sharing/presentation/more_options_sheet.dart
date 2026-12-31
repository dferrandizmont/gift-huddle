import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/motion/sheet_motion.dart';
import '../../../core/theme/regalos_shape.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/settings_icons.dart';
import '../../../core/widgets/settings_row.dart';
import '../../../core/widgets/sheet_parts.dart';
import '../../../l10n/app_localizations.dart';
import '../../../core/widgets/close_route.dart';
import '../../sync/application/family_device_rows.dart';
import '../../sync/application/recovery_providers.dart';
import 'sync_stop_text.dart';

/// Lo que se decide en la hoja «Más opciones» y hace la pantalla al cerrarla.
enum MoreChoice {
  /// Unirse a otro grupo, aparte de los que hay.
  join,

  /// Volver a conectar este grupo leyendo el QR de otro de sus móviles.
  reconnectQr,

  /// Volver a conectar este grupo con un enlace de invitación.
  reconnectLink,

  /// Dejar de sincronizar (ya confirmado).
  stopSync,
}

/// Abre la hoja «Más opciones» de «Móviles del grupo»: volver a conectarlo
/// (con [canReconnect]: este móvil está fuera), unirse a otro, dejar de
/// sincronizar (solo con [canStopSync]) y cómo se protege la lista
/// ([showPrivacy], si la versión sincroniza).
///
/// Cada fila lleva a su paso dentro de la misma hoja: el paso entra por la
/// derecha y la hoja cambia de alto con `snap`. «Dejar de sincronizar» se
/// confirma aquí, no en un diálogo.
Future<MoreChoice?> showMoreOptionsSheet(
  BuildContext context, {
  required bool canStopSync,
  required bool showPrivacy,
  bool canReconnect = false,
}) => showRegalosSheet<MoreChoice>(
  context,
  flat: true,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => _MoreSheet(
    canStopSync: canStopSync,
    showPrivacy: showPrivacy,
    canReconnect: canReconnect,
  ),
);

enum _Step { menu, reconnect, stop, privacy }

class _MoreSheet extends ConsumerStatefulWidget {
  const _MoreSheet({
    required this.canStopSync,
    required this.showPrivacy,
    required this.canReconnect,
  });

  final bool canReconnect;
  final bool canStopSync;
  final bool showPrivacy;

  @override
  ConsumerState<_MoreSheet> createState() => _MoreSheetState();
}

class _MoreSheetState extends ConsumerState<_MoreSheet> {
  _Step _step = _Step.menu;
  bool _back = false;

  void _go(_Step step, {bool back = false}) => setState(() {
    _step = step;
    _back = back;
  });

  void _done(MoreChoice choice) => closeOwnRoute(context, choice);

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    void toMenu() => _go(_Step.menu, back: true);
    // Se miran desde que se abre la hoja: al confirmar ya se saben.
    final devices = widget.canStopSync
        ? ref.watch(familyDeviceRowsProvider)
        : null;
    final recovery = widget.canStopSync
        ? ref.watch(recoveryStatusProvider)
        : null;
    final backLabel = l10n.backTo(l10n.devicesMore);
    const buttonShape = RoundedRectangleBorder(
      borderRadius: RegalosShape.button,
    );
    Widget ghost(String label, VoidCallback onPressed) => OutlinedButton(
      style: OutlinedButton.styleFrom(
        foregroundColor: t.text,
        minimumSize: const Size(44, 48),
        side: BorderSide(color: t.controlBorder),
        shape: buttonShape,
      ),
      onPressed: onPressed,
      child: Text(label),
    );
    Widget padded(List<Widget> children) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );

    final List<Widget> children;
    switch (_step) {
      case _Step.menu:
        children = [
          SheetHeading(title: l10n.devicesMore),
          Divider(height: 1, thickness: 1, color: t.separator),
          if (widget.canReconnect)
            SettingsRow(
              icon: SettingsIcons.link,
              title: l10n.groupReconnectTitle,
              hint: l10n.groupReconnectHint,
              onTap: () => _go(_Step.reconnect),
            ),
          SettingsRow(
            icon: SettingsIcons.leave,
            title: l10n.devicesJoinOther,
            hint: l10n.devicesJoinOtherHint,
            onTap: () => _done(MoreChoice.join),
          ),
          if (widget.canStopSync)
            SettingsRow(
              icon: SettingsIcons.cloudOff,
              title: l10n.syncStopTitle,
              hint: l10n.syncStopHint,
              danger: true,
              onTap: () => _go(_Step.stop),
            ),
          if (widget.showPrivacy)
            SettingsRow(
              icon: SettingsIcons.shield,
              title: l10n.devicesPrivacyTitle,
              onTap: () => _go(_Step.privacy),
            ),
        ];
      case _Step.reconnect:
        children = [
          SheetHeading(
            title: l10n.groupReconnectTitle,
            backLabel: backLabel,
            onBack: toMenu,
          ),
          SheetDoor(
            icon: SettingsIcons.qr,
            title: l10n.devicesScanTitle,
            hint: l10n.devicesScanHint,
            onTap: () => _done(MoreChoice.reconnectQr),
          ),
          SheetDoor(
            icon: SettingsIcons.link,
            title: l10n.devicesPasteLinkTitle,
            hint: l10n.devicesPasteLinkHint,
            onTap: () => _done(MoreChoice.reconnectLink),
          ),
        ];
      case _Step.stop:
        children = [
          SheetHeading(
            title: l10n.syncStopConfirmTitle,
            backLabel: backLabel,
            onBack: toMenu,
          ),
          padded([
            Text(
              syncStopBody(
                l10n,
                recovery: recovery!,
                rows: devices!.value,
                rowsKnown: devices.hasValue,
              ),
              style: t.styles.body.copyWith(color: t.textSecondary),
            ),
            const SizedBox(height: 16),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: t.dangerSoft,
                foregroundColor: t.danger,
                shape: buttonShape,
              ),
              onPressed: () => _done(MoreChoice.stopSync),
              child: Text(l10n.syncStopTitle),
            ),
            const SizedBox(height: 8),
            ghost(l10n.actionCancel, () => closeOwnRoute(context)),
          ]),
        ];
      case _Step.privacy:
        children = [
          SheetHeading(
            title: l10n.devicesPrivacyTitle,
            backLabel: backLabel,
            onBack: toMenu,
          ),
          padded([
            Text(
              l10n.syncPrivacyNote,
              style: t.styles.body.copyWith(color: t.textSecondary),
            ),
            const SizedBox(height: 16),
            ghost(l10n.actionUnderstood, () => closeOwnRoute(context)),
          ]),
        ];
    }
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 12),
        child: SheetSteps(
          step: _step,
          back: _back,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ),
    );
  }
}
