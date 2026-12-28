/// «Añadir otro grupo»: crear uno vacío o unirse. Con cuatro grupos, en su
/// lugar se dice que no caben más y por dónde se hace sitio.
library;

import 'package:flutter/material.dart';

import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/settings_icons.dart';
import '../../../core/widgets/sheet_parts.dart';
import '../../../core/widgets/stroke_icon.dart';
import '../../../l10n/app_localizations.dart';
import 'group_widgets.dart';
import 'groups_view_data.dart';
import '../../../core/widgets/close_route.dart';

/// Lo que se elige al añadir.
enum GroupAddChoice {
  /// Crear un grupo vacío.
  create,

  /// Unirse con el QR o el enlace.
  join,

  /// No caben más: ir a «Grupos en este móvil».
  manage,
}

/// Abre la hoja de añadir un grupo; con cuatro, la del límite. Vale también
/// cuando llega una invitación y ya no caben más.
///
/// Con [onWay], «Unirme a un grupo» pregunta por dónde (QR o enlace) dentro de
/// la misma hoja, sin cerrarla: se le dice a [onWay] y se devuelve
/// [GroupAddChoice.join].
Future<GroupAddChoice?> showGroupAddSheet(
  BuildContext context,
  GroupsViewData data, {
  ValueChanged<GroupJoinWay>? onWay,
}) => showGroupSheet<GroupAddChoice>(
  context,
  builder: (sheetContext) => data.isFull
      ? GroupLimitContent(
          onManage: () => closeOwnRoute(sheetContext, GroupAddChoice.manage),
          onClose: () => closeOwnRoute(sheetContext),
        )
      : _AddSteps(
          onChoice: (choice) => closeOwnRoute(sheetContext, choice),
          onWay: onWay == null
              ? null
              : (way) {
                  onWay(way);
                  closeOwnRoute(sheetContext, GroupAddChoice.join);
                },
        ),
);

/// «Añadir otro grupo» y, dentro, por dónde unirse.
class _AddSteps extends StatefulWidget {
  const _AddSteps({required this.onChoice, this.onWay});

  final ValueChanged<GroupAddChoice> onChoice;
  final ValueChanged<GroupJoinWay>? onWay;

  @override
  State<_AddSteps> createState() => _AddStepsState();
}

class _AddStepsState extends State<_AddSteps> {
  bool _joining = false;
  bool _back = false;

  void _go({required bool joining}) => setState(() {
    _joining = joining;
    _back = !joining;
  });

  @override
  Widget build(BuildContext context) {
    final onWay = widget.onWay;
    return SheetSteps(
      step: _joining,
      back: _back,
      child: _joining
          ? GroupJoinContent(onWay: onWay!, onBack: () => _go(joining: false))
          : GroupAddContent(
              onChoice: (choice) =>
                  choice == GroupAddChoice.join && onWay != null
                  ? _go(joining: true)
                  : widget.onChoice(choice),
            ),
    );
  }
}

/// Por dónde se entra en otro grupo.
enum GroupJoinWay {
  /// Leer su QR con la cámara.
  qr,

  /// Pegar el enlace de invitación.
  link,
}

/// Abre la hoja de unirse a otro grupo: el QR o el enlace.
Future<GroupJoinWay?> showGroupJoinSheet(BuildContext context) =>
    showGroupSheet<GroupJoinWay>(
      context,
      builder: (sheetContext) =>
          GroupJoinContent(onWay: (way) => closeOwnRoute(sheetContext, way)),
    );

/// «Unirme a un grupo»: el QR o el enlace.
class GroupJoinContent extends StatelessWidget {
  /// Crea el contenido.
  const GroupJoinContent({super.key, required this.onWay, this.onBack});

  /// Por dónde.
  final ValueChanged<GroupJoinWay> onWay;

  /// Vuelve a «Añadir otro grupo», si se vino de ahí.
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        SheetHeading(
          title: l10n.groupsJoin,
          subtitle: l10n.groupJoinSheetHint,
          onBack: onBack,
          backLabel: onBack == null ? null : l10n.backTo(l10n.groupsAddTitle),
        ),
        SheetDoor(
          icon: SettingsIcons.qr,
          title: l10n.devicesScanTitle,
          hint: l10n.devicesScanHint,
          onTap: () => onWay(GroupJoinWay.qr),
        ),
        SheetDoor(
          icon: SettingsIcons.link,
          title: l10n.devicesPasteLinkTitle,
          hint: l10n.devicesPasteLinkHint,
          onTap: () => onWay(GroupJoinWay.link),
        ),
      ],
    );
  }
}

/// Las dos puertas.
class GroupAddContent extends StatelessWidget {
  /// Crea el contenido.
  const GroupAddContent({super.key, required this.onChoice});

  /// Lo elegido.
  final ValueChanged<GroupAddChoice> onChoice;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        SheetHeading(title: l10n.groupsAddTitle, subtitle: l10n.groupsAddHint),
        SheetDoor(
          icon: AppIcons.plus,
          title: l10n.groupsCreateEmpty,
          hint: l10n.groupsCreateEmptyHint,
          onTap: () => onChoice(GroupAddChoice.create),
        ),
        SheetDoor(
          icon: SettingsIcons.qr,
          title: l10n.groupsJoin,
          hint: l10n.groupsJoinHint,
          onTap: () => onChoice(GroupAddChoice.join),
        ),
      ],
    );
  }
}

/// El límite de cuatro.
class GroupLimitContent extends StatelessWidget {
  /// Crea el contenido.
  const GroupLimitContent({
    super.key,
    required this.onManage,
    required this.onClose,
  });

  /// Ir a gestionar.
  final VoidCallback onManage;

  /// Cerrar.
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        SheetHeading(title: l10n.groupsLimitTitle(kMaxGroups)),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                l10n.groupsLimitHint(kMaxGroups),
                style: RegalosTokens.of(context).styles.body,
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: onManage,
                child: Text(l10n.groupsManage, textAlign: TextAlign.center),
              ),
              const SizedBox(height: 4),
              TextButton(
                style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: onClose,
                child: Text(l10n.actionClose),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
