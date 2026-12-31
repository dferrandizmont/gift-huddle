import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/motion/sheet_motion.dart';
import '../../../core/motion/stagger.dart';
import '../../../core/motion/success_mark.dart';
import '../../../core/theme/regalos_motion.dart';
import '../../../core/theme/regalos_shape.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/settings_icons.dart';
import '../../../core/widgets/sheet_parts.dart';
import '../../../core/widgets/stroke_icon.dart';
import '../../../l10n/app_localizations.dart';
import '../../../core/widgets/close_route.dart';
import '../../groups/presentation/group_flows.dart' show openGroupJoin;

/// La ayuda «Si no se puede conectar» (ADR 0014, opción D): qué pasa con los
/// cambios y qué probar. Todo son textos de la app, así que se lee sin
/// conexión.
///
/// Con [web] los textos hablan de este navegador y este ordenador, y no sale
/// lo de los enlaces de invitación (en la web no se pegan).
///
/// Con [joining] (el fallo es al unirse o al conectar el ordenador) todavía
/// no hay nada guardado: solo quedan qué red probar y el último recurso.
Future<void> showConnectionHelp(
  BuildContext context, {
  bool web = false,
  bool joining = false,
}) async {
  final paste = await showRegalosSheet<bool>(
    context,
    flat: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => _ConnectionHelpSheet(web: web, joining: joining),
  );
  if (paste == true && context.mounted) {
    await openGroupJoin(context);
  }
}

/// «Qué puedo hacer», bajo el botón de reintentar de las pantallas de unirse
/// cuando no se llega al servidor.
class ConnectionHelpButton extends StatelessWidget {
  /// Crea el botón.
  const ConnectionHelpButton({super.key});

  @override
  Widget build(BuildContext context) => TextButton(
    style: TextButton.styleFrom(
      minimumSize: const Size(44, 48),
      shape: const RoundedRectangleBorder(borderRadius: RegalosShape.button),
    ),
    onPressed: () => unawaited(showConnectionHelp(context, joining: true)),
    child: Text(AppLocalizations.of(context).connectionHelpAction),
  );
}

class _ConnectionHelpSheet extends StatelessWidget {
  const _ConnectionHelpSheet({required this.web, required this.joining});

  final bool web;
  final bool joining;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    return SafeArea(
      top: false,
      child: StaggerScope(
        step: const Duration(milliseconds: 40),
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SheetHeading(
                title: l10n.connectionHelpTitle,
                subtitle: l10n.connectionHelpIntro,
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: ConnectionHelp(
                  web: web,
                  joining: joining,
                  onPaste: () => closeOwnRoute(context, true),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: t.text,
                    minimumSize: const Size(44, 48),
                    side: BorderSide(color: t.controlBorder),
                    shape: const RoundedRectangleBorder(
                      borderRadius: RegalosShape.button,
                    ),
                  ),
                  onPressed: () => closeOwnRoute(context),
                  child: Text(l10n.actionUnderstood),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// El contenido de la ayuda, sin título ni botones: lo usa la hoja y, en la
/// puerta de la web (que no abre rutas), se despliega dentro de la tarjeta.
///
/// Primero lo que tranquiliza (los cambios no se pierden) y después lo que se
/// puede probar, de más a menos útil.
class ConnectionHelp extends StatelessWidget {
  /// Crea el contenido.
  const ConnectionHelp({
    super.key,
    required this.web,
    this.joining = false,
    this.onPaste,
  });

  /// Pegar el enlace sin buscar el camino, donde sale el paso del enlace.
  final VoidCallback? onPaste;

  /// Si es la versión web.
  final bool web;

  /// Si el fallo es al unirse: fuera lo de los cambios guardados, el
  /// ordenador, «no borres nada» y el enlace de invitación.
  final bool joining;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final steps = <(StrokeIconBuilder, String, String)>[
      (
        SettingsIcons.wifi,
        l10n.connectionHelpNetworkTitle,
        web
            ? l10n.connectionHelpNetworkBodyWeb
            : l10n.connectionHelpNetworkBody,
      ),
      if (!web && !joining)
        (
          SettingsIcons.computer,
          l10n.connectionHelpComputerTitle,
          l10n.connectionHelpComputerBody,
        ),
      if (!joining)
        (
          SettingsIcons.shield,
          l10n.connectionHelpKeepTitle,
          web ? l10n.connectionHelpKeepBodyWeb : l10n.connectionHelpKeepBody,
        ),
      if (!web && !joining)
        (
          SettingsIcons.link,
          l10n.connectionHelpInviteTitle,
          l10n.connectionHelpInviteBody(
            l10n.settingsShare,
            l10n.devicesMore,
            l10n.devicesJoinOther,
            l10n.devicesPasteLinkTitle,
            l10n.obJoinFamily,
            l10n.joinInviteRowTitle,
          ),
        ),
    ];
    final rule = BoxDecoration(
      border: Border(top: BorderSide(color: t.separator)),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!joining) ...[
          StaggerItem(
            index: 0,
            child: _Saved(
              body: web
                  ? l10n.connectionHelpSavedBodyWeb
                  : l10n.connectionHelpSavedBody,
            ),
          ),
          const SizedBox(height: 8),
        ],
        for (final (index, (icon, title, body)) in steps.indexed)
          StaggerItem(
            index: index + 1,
            child: MergeSemantics(
              child: Container(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
                decoration: index == 0 ? null : rule,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 32,
                      child: Center(
                        child: StrokeIcon(
                          icon,
                          color: t.textSecondary,
                          strokeWidth: 1.9,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            title,
                            style: t.styles.rowTitle.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            body,
                            style: t.styles.body.copyWith(
                              color: t.textSecondary,
                            ),
                          ),
                          if (icon == SettingsIcons.link && onPaste != null)
                            TextButton(
                              style: TextButton.styleFrom(
                                padding: EdgeInsets.zero,
                                minimumSize: const Size(44, 48),
                                alignment: AlignmentDirectional.centerStart,
                                shape: const RoundedRectangleBorder(
                                  borderRadius: RegalosShape.button,
                                ),
                              ),
                              onPressed: onPaste,
                              child: Text(l10n.devicesPasteLinkTitle),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        StaggerItem(
          index: steps.length + 1,
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
            decoration: rule,
            child: Text(l10n.connectionHelpLastResort, style: t.styles.meta),
          ),
        ),
      ],
    );
  }
}

/// Lo primero que se lee: el mismo bloque que la tarjeta de estado de «Móviles
/// de la familia», con un visto que se dibuja cuando la hoja ya ha subido.
class _Saved extends StatelessWidget {
  const _Saved({required this.body});

  final String body;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    return MergeSemantics(
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: t.soft,
          borderRadius: RegalosShape.card,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 32,
              height: 32,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: t.ink,
                borderRadius: RegalosShape.chip,
              ),
              child: DrawnCheck(
                color: t.bg,
                size: 20,
                strokeWidth: 2.4,
                delay: const Duration(milliseconds: 240),
                duration: const Duration(milliseconds: 300),
                curve: RegalosCurves.snap,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    l10n.connectionHelpSavedTitle,
                    style: t.styles.rowTitle.copyWith(
                      fontWeight: FontWeight.w600,
                      color: t.textOnSoft,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    body,
                    style: t.styles.body.copyWith(color: t.textOnSoft),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
