import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/widgets/regalos_snack_bar.dart';
import '../../../l10n/app_localizations.dart';
import '../application/family_controller.dart';
import '../application/family_providers.dart';

/// Offers the existing Undo notice after reopening, once the authorized view
/// can show the gift and the lock or transfer screen has been lifted.
class ReopenedGiftDeleteNotice extends ConsumerStatefulWidget {
  const ReopenedGiftDeleteNotice({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<ReopenedGiftDeleteNotice> createState() =>
      _ReopenedGiftDeleteNoticeState();
}

class _ReopenedGiftDeleteNoticeState
    extends ConsumerState<ReopenedGiftDeleteNotice> {
  final _offered = <String>{};
  bool _showing = false;

  @override
  Widget build(BuildContext context) {
    final visible = TickerMode.valuesOf(context).enabled;
    ref.listen(giftDeleteFailureProvider, (_, _) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !TickerMode.getValuesNotifier(context).value.enabled) {
          return;
        }
        showRegalosSnackBar(
          context,
          SnackBar(content: Text(AppLocalizations.of(context).deleteError)),
        );
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    });
    final family = ref.watch(familyControllerProvider);
    if (!visible || !family.hasValue || _showing) return widget.child;
    final controller = ref.read(familyControllerProvider.notifier);
    final restored = controller.reopenedGiftDeletes;
    if (restored.isEmpty) return widget.child;
    // Reading the projection also schedules a frame when a protected gift
    // becomes available after the app has opened.
    ref.watch(familyFullViewProvider);
    WidgetsBinding.instance.addPostFrameCallback((_) => _showNext());
    return widget.child;
  }

  void _showNext() {
    if (!mounted ||
        _showing ||
        !TickerMode.getValuesNotifier(context).value.enabled) {
      return;
    }
    final controller = ref.read(familyControllerProvider.notifier);
    final restored = controller.reopenedGiftDeletes;
    final now = clock.now();
    final projection = ref.read(authorizedProjectionProvider);
    if (projection.isLoading || projection.hasError) return;
    final gifts = ref.read(familyFullViewProvider).allGifts;
    for (final gift in gifts) {
      final deadline = restored[gift.id];
      if (deadline == null ||
          !deadline.isAfter(now) ||
          _offered.contains(gift.id)) {
        continue;
      }
      final remaining = deadline.difference(now);
      final duration = remaining < FamilyController.undoNoticeDuration
          ? remaining
          : FamilyController.undoNoticeDuration;
      final l10n = AppLocalizations.of(context);
      _offered.add(gift.id);
      _showing = true;
      showRegalosSnackBar(
        context,
        SnackBar(
          persist: false,
          duration: duration,
          content: Text(l10n.giftDeletePendingNotice(gift.title)),
          action: SnackBarAction(
            label: l10n.actionUndo,
            onPressed: () async {
              String message;
              try {
                if (await controller.undoDeleteGift(gift.id)) return;
                message = l10n.giftUndoUnavailable;
              } on Object {
                message = l10n.obSaveError;
              }
              if (mounted &&
                  TickerMode.getValuesNotifier(context).value.enabled) {
                showRegalosSnackBar(context, SnackBar(content: Text(message)));
              }
            },
          ),
        ),
      ).closed.then((_) {
        if (mounted) setState(() => _showing = false);
      });
      return;
    }
  }
}
