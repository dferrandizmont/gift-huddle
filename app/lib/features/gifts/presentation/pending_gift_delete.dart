import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/sync/model.dart';
import '../../../core/widgets/regalos_snack_bar.dart';
import '../../../l10n/app_localizations.dart';
import '../../family/application/family_controller.dart';

/// Un regalo recién borrado sigue a la vista hasta que se guarda el borrado
/// (ver [FamilyController.deleteGiftWithUndo]), pero ya no se abre ni cambia.
/// Si [gift] es uno, lo dice con su «Deshacer» y devuelve `true`: quien llama
/// no sigue.
bool showPendingDeleteNotice(BuildContext context, Gift gift) {
  final controller = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(familyControllerProvider.notifier);
  final left = controller.pendingGiftDeleteTimeLeft(gift.id);
  // Cumplido el plazo ya no hay nada que deshacer: si el borrado falló, el
  // regalo se abre como siempre (ahí se puede reintentar).
  if (left == null || left <= Duration.zero) return false;
  final l10n = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  void say(String text) {
    if (messenger.mounted) {
      messenger.showSnackBar(SnackBar(content: Text(text)));
    }
  }

  showRegalosSnackBar(
    context,
    SnackBar(
      // Con acción, Flutter la deja fija: caduca antes que el borrado.
      persist: false,
      duration: left < FamilyController.undoNoticeDuration
          ? left
          : FamilyController.undoNoticeDuration,
      content: Text(l10n.giftDeletePendingNotice(gift.title)),
      action: SnackBarAction(
        label: l10n.actionUndo,
        onPressed: () async {
          try {
            if (!await controller.undoDeleteGift(gift.id)) {
              say(l10n.giftUndoUnavailable);
            }
          } on Object {
            say(l10n.obSaveError);
          }
        },
      ),
    ),
  );
  return true;
}
