import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import 'settings_icons.dart';
import 'soft_note.dart';

/// La nota que encabeza una lista sin regalos en un móvil que ya no está en la
/// familia: dice que están ocultos, no que no haya.
class HiddenGiftsNote extends StatelessWidget {
  const HiddenGiftsNote({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return SoftNote(
      icon: SettingsIcons.cloudOff,
      text: '${l10n.giftsHiddenTitle}. ${l10n.giftsHiddenBody}',
    );
  }
}
