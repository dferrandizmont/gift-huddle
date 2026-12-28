import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/confirm_dialog.dart';
import '../../../core/widgets/regalos_snack_bar.dart';
import '../../../l10n/app_localizations.dart';
import '../../../core/widgets/close_route.dart';

/// Lo que se dice cuando un editor se cierra solo porque este móvil ya no
/// puede ver su regalo. Se prepara antes de cerrar y lo que devuelve se llama
/// después.
///
/// Sin nada escrito basta un aviso. Con cambios sin guardar ([lost]) es un
/// diálogo que hay que cerrar: la hoja se va sola y un aviso de unos segundos
/// se puede no ver. Ninguno de los dos dice por qué ni para quién es el
/// regalo.
VoidCallback revokedNotice(
  BuildContext context, {
  required bool web,
  required bool lost,
  bool besideRail = false,
}) {
  final l10n = AppLocalizations.of(context);
  final title = web ? l10n.giftNoLongerVisibleWeb : l10n.giftNoLongerVisible;
  if (!lost) {
    final messenger = ScaffoldMessenger.of(context);
    final style = regalosSnackBarStyle(context);
    final notice = regalosSnackBar(
      context,
      SnackBar(content: Text(title)),
      besideRail: besideRail,
    );
    return () => messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(notice, snackBarAnimationStyle: style);
  }
  final navigator = Navigator.of(context, rootNavigator: true);
  return () => _showUnsavedLost(navigator, l10n, title);
}

/// Lo que se dice cuando al guardar la ficha de [name] (una persona o quien
/// regala) resulta que ya se había eliminado: un diálogo que hay que cerrar.
/// Se prepara antes de guardar, porque la pantalla puede irse con la ficha.
VoidCallback recordGoneNotice(BuildContext context, String name) {
  final l10n = AppLocalizations.of(context);
  final navigator = Navigator.of(context, rootNavigator: true);
  return () {
    if (navigator.mounted) {
      _showUnsavedLost(navigator, l10n, l10n.recordGoneTitle(name));
    }
  };
}

void _showUnsavedLost(
  NavigatorState navigator,
  AppLocalizations l10n,
  String title,
) => unawaited(
  showRegalosDialog<void>(
    navigator.context,
    builder: (dialog) {
      final t = RegalosTokens.of(dialog);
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
            const SizedBox(height: 8),
            Text(l10n.giftUnsavedLost, style: t.styles.body),
            const SizedBox(height: 20),
            FilledButton(
              style: regalosDialogPrimaryStyle(t),
              onPressed: () => closeOwnRoute(dialog),
              child: Text(l10n.actionUnderstood),
            ),
          ],
        ),
      );
    },
  ),
);
