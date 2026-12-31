import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../theme/regalos_tokens.dart';
import 'close_route.dart';
import 'confirm_dialog.dart';

/// Un aviso con un solo botón, «Entendido», que se anuncia al salir. Devuelve
/// `true` al pulsarlo.
class NoticeDialog extends StatelessWidget {
  /// Crea el aviso.
  const NoticeDialog({super.key, required this.title, required this.body});

  /// Lo que pasa.
  final String title;

  /// Qué hacer.
  final String body;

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
            liveRegion: true,
            child: Text(title, style: t.styles.screenTitleSmall),
          ),
          const SizedBox(height: 8),
          Text(body, style: t.styles.body),
          const SizedBox(height: 20),
          FilledButton(
            style: regalosDialogPrimaryStyle(t),
            onPressed: () => closeOwnRoute(context, true),
            child: Text(l10n.actionUnderstood),
          ),
        ],
      ),
    );
  }
}
