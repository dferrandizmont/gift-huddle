import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/sync/model.dart';
import '../../../l10n/app_localizations.dart';
import 'family_controller.dart';

/// Guarda una persona y, si tiene cumpleaños, crea su ocasión.
Future<bool> saveRecipient(
  WidgetRef ref,
  AppLocalizations l10n,
  Recipient recipient, {
  Recipient? original,
}) => ref
    .read(familyControllerProvider.notifier)
    .upsertRecipient(
      recipient,
      original: original,
      createBirthdayOccasion: true,
    );

/// Saves an edited giver using the form's initial snapshot.
Future<bool> saveGiver(WidgetRef ref, Giver giver, {Giver? original}) => ref
    .read(familyControllerProvider.notifier)
    .upsertGiver(giver, original: original);
