/// «Quitar este grupo del móvil»: qué se borra y qué no, la confirmación y, si
/// no hay red, la salida de quitarlo solo aquí con su segunda confirmación
/// (ADR 0012). Comprobar el PIN antes es cosa de quien llama.
library;

import 'package:flutter/material.dart';

import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/confirm_dialog.dart';
import '../../../core/widgets/sheet_parts.dart';
import '../../../l10n/app_localizations.dart';
import 'groups_view_data.dart';
import '../../../core/widgets/close_route.dart';

/// Lo que dice el diálogo de quitar un grupo.
@immutable
class GroupRemovalCopy {
  const GroupRemovalCopy._(this.paragraphs, this.warnings);

  /// Lo que dice [group], según quién más lo tenga, su código y lo pendiente.
  factory GroupRemovalCopy.of(
    AppLocalizations l10n,
    GroupsViewData data,
    GroupSummary group,
  ) {
    final others = data.namesExcept(group.id);
    final paragraphs = <String>[
      others.length == 1
          ? l10n.groupsRemoveDataOneOther(others.single)
          : l10n.groupsRemoveData,
    ];
    final warnings = <String>[];
    if (group.isTransferred) {
      // La copia de este móvil ya no tiene acceso ni código que perder.
      paragraphs.add(l10n.groupsRemoveTransferred);
      return GroupRemovalCopy._(paragraphs, warnings);
    }
    final noCode = group.recovery == GroupRecoveryState.missing;
    // Desde un navegador no se puede volver a invitar a este móvil: para
    // recuperar el grupo solo cuentan los otros móviles.
    final phones = group.otherPhones;
    if (group.sync == GroupSyncState.cannotOpen) {
      // Sin abrirlo no hay cómo sacar este móvil del grupo: solo se borra lo
      // de aquí, y no se promete nada sobre el acceso ni el código.
      paragraphs.add(l10n.groupsRemoveBroken);
      if (group.otherDevices != 0 || !noCode) {
        paragraphs.add(
          noCode
              ? l10n.groupsLocalOnlyAccessNoCode
              : l10n.groupsLocalOnlyAccess,
        );
      }
      if (noCode) {
        warnings.add(switch (phones) {
          0 when group.otherDevices == 0 => l10n.groupsRemoveNoCodeOnly,
          0 || null => l10n.groupsRemoveNoCodeUnknown,
          _ => l10n.groupsRemoveNoCodeOthers,
        });
      }
      return GroupRemovalCopy._(paragraphs, warnings);
    }
    // Uno que nunca se conectó no está en ningún otro sitio.
    final onlyHere =
        group.otherDevices == 0 || group.sync == GroupSyncState.localOnly;
    if (onlyHere) {
      if (noCode) {
        warnings.add(l10n.groupsRemoveNoCodeOnly);
      } else {
        paragraphs
          ..add(l10n.groupsRemoveOnlyHere)
          ..add(l10n.groupsRemoveCodeStops);
      }
      return GroupRemovalCopy._(paragraphs, warnings);
    }
    if (phones == 0) {
      // Quedan navegadores: este móvil los desconecta al salir y con él se
      // va la lista, con código o sin él.
      if (!noCode) paragraphs.add(l10n.groupsRemoveCodeStops);
      warnings.add(l10n.groupsRemoveLastPhone);
      return GroupRemovalCopy._(paragraphs, warnings);
    }
    paragraphs.add(
      noCode
          ? l10n.groupsRemoveAccess
          : '${l10n.groupsRemoveAccess} ${l10n.groupsRemoveCodeStops}',
    );
    if (noCode) {
      warnings.add(
        phones == null
            ? l10n.groupsRemoveNoCodeUnknown
            : l10n.groupsRemoveNoCodeOthers,
      );
    } else if (phones == null) {
      warnings.add(l10n.groupsRemoveMaybeLast);
    }
    if (group.hasPendingChanges) warnings.add(l10n.groupsRemovePending);
    return GroupRemovalCopy._(paragraphs, warnings);
  }

  /// Lo que pasa.
  final List<String> paragraphs;

  /// Lo que hay que mirar antes de confirmar.
  final List<String> warnings;
}

/// Pregunta antes de quitar [group]. Devuelve `true` solo si se confirma.
Future<bool> showGroupRemoveDialog(
  BuildContext context,
  GroupsViewData data,
  GroupSummary group,
) async {
  final result = await showRegalosDialog<bool>(
    context,
    avoidKeyboard: false,
    builder: (dialogContext) => GroupRemoveDialog(
      data: data,
      group: group,
      onCancel: () => closeOwnRoute(dialogContext, false),
      onConfirm: () => closeOwnRoute(dialogContext, true),
    ),
  );
  return result ?? false;
}

/// El diálogo de [showGroupRemoveDialog].
class GroupRemoveDialog extends StatelessWidget {
  /// Crea el diálogo.
  const GroupRemoveDialog({
    super.key,
    required this.data,
    required this.group,
    required this.onCancel,
    required this.onConfirm,
  });

  /// Los grupos.
  final GroupsViewData data;

  /// El que se quita.
  final GroupSummary group;

  /// No quitar.
  final VoidCallback onCancel;

  /// Quitar.
  final VoidCallback onConfirm;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final copy = GroupRemovalCopy.of(l10n, data, group);
    return _GroupDialog(
      title: l10n.groupsRemoveTitle(group.name),
      paragraphs: copy.paragraphs,
      warnings: copy.warnings,
      cancelLabel: l10n.actionCancel,
      confirmLabel: l10n.groupsRemoveConfirm(group.name),
      onCancel: onCancel,
      onConfirm: onConfirm,
    );
  }
}

/// Lo que se elige cuando quitar no puede contactar con el servidor.
enum GroupOfflineChoice {
  /// Dejarlo como está y reintentar.
  retryLater,

  /// Quitarlo solo aquí (falta la segunda confirmación).
  removeHereOnly,
}

/// Sin red o con respuesta incierta. Cerrar equivale a reintentar luego.
Future<GroupOfflineChoice> showGroupRemoveOfflineDialog(
  BuildContext context,
  GroupSummary group,
) async {
  final result = await showRegalosDialog<GroupOfflineChoice>(
    context,
    avoidKeyboard: false,
    builder: (dialogContext) => GroupRemoveOfflineDialog(
      group: group,
      onChoice: (choice) => closeOwnRoute(dialogContext, choice),
    ),
  );
  return result ?? GroupOfflineChoice.retryLater;
}

/// El diálogo de [showGroupRemoveOfflineDialog].
class GroupRemoveOfflineDialog extends StatelessWidget {
  /// Crea el diálogo.
  const GroupRemoveOfflineDialog({
    super.key,
    required this.group,
    required this.onChoice,
  });

  /// El que se quería quitar.
  final GroupSummary group;

  /// Lo elegido.
  final ValueChanged<GroupOfflineChoice> onChoice;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    return RegalosDialogSurface(
      scrollable: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              l10n.groupsOfflineTitle,
              style: t.styles.screenTitleSmall,
            ),
          ),
          const SizedBox(height: 8),
          Text(l10n.groupsOfflineBody(group.name), style: t.styles.body),
          const SizedBox(height: 20),
          OutlinedButton(
            autofocus: true,
            style: regalosDialogCancelStyle(t),
            onPressed: () => onChoice(GroupOfflineChoice.retryLater),
            child: Text(l10n.groupsOfflineLater, textAlign: TextAlign.center),
          ),
          const SizedBox(height: 4),
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: t.danger,
              minimumSize: const Size(48, 48),
            ),
            onPressed: () => onChoice(GroupOfflineChoice.removeHereOnly),
            child: Text(l10n.groupsOfflineLocal, textAlign: TextAlign.center),
          ),
        ],
      ),
    );
  }
}

/// La segunda confirmación para quitar solo en este móvil.
Future<bool> showGroupRemoveHereOnlyDialog(
  BuildContext context,
  GroupSummary group,
) async {
  final result = await showRegalosDialog<bool>(
    context,
    avoidKeyboard: false,
    builder: (dialogContext) => GroupRemoveHereOnlyDialog(
      group: group,
      onCancel: () => closeOwnRoute(dialogContext, false),
      onConfirm: () => closeOwnRoute(dialogContext, true),
    ),
  );
  return result ?? false;
}

/// El diálogo de [showGroupRemoveHereOnlyDialog].
class GroupRemoveHereOnlyDialog extends StatelessWidget {
  /// Crea el diálogo.
  const GroupRemoveHereOnlyDialog({
    super.key,
    required this.group,
    required this.onCancel,
    required this.onConfirm,
  });

  /// El que se quita.
  final GroupSummary group;

  /// No quitar.
  final VoidCallback onCancel;

  /// Quitar solo aquí.
  final VoidCallback onConfirm;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return _GroupDialog(
      title: l10n.groupsLocalOnlyTitle,
      paragraphs: [
        l10n.groupsLocalOnlyPending(group.name),
        group.recovery == GroupRecoveryState.missing
            ? l10n.groupsLocalOnlyAccessNoCode
            : l10n.groupsLocalOnlyAccess,
      ],
      cancelLabel: l10n.actionCancel,
      confirmLabel: l10n.groupsLocalOnlyConfirm,
      onCancel: onCancel,
      onConfirm: onConfirm,
    );
  }
}

/// Título, párrafos, avisos y los dos botones: «Cancelar» (con el foco al
/// abrir) y el destructivo.
class _GroupDialog extends StatelessWidget {
  const _GroupDialog({
    required this.title,
    required this.paragraphs,
    required this.cancelLabel,
    required this.confirmLabel,
    required this.onCancel,
    required this.onConfirm,
    this.warnings = const [],
  });

  final String title;
  final List<String> paragraphs;
  final List<String> warnings;
  final String cancelLabel;
  final String confirmLabel;
  final VoidCallback onCancel;
  final VoidCallback onConfirm;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    return RegalosDialogSurface(
      scrollable: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(title, style: t.styles.screenTitleSmall),
          ),
          for (final p in paragraphs) ...[
            const SizedBox(height: 8),
            Text(p, style: t.styles.body),
          ],
          for (final w in warnings) ...[
            const SizedBox(height: 12),
            WarningBox(w),
          ],
          const SizedBox(height: 20),
          DialogButtonRow(
            cancelLabel: cancelLabel,
            confirmLabel: confirmLabel,
            cancel: OutlinedButton(
              autofocus: true,
              style: regalosDialogCancelStyle(t),
              onPressed: onCancel,
              child: Text(cancelLabel, textAlign: TextAlign.center),
            ),
            confirm: FilledButton(
              style: regalosDialogDangerStyle(t),
              onPressed: onConfirm,
              child: Text(confirmLabel, textAlign: TextAlign.center),
            ),
          ),
        ],
      ),
    );
  }
}
