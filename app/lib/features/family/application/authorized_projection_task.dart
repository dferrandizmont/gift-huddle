import 'package:clock/clock.dart';

import '../../../core/sync/access_policy.dart';
import '../../../core/sync/device_registry.dart';
import '../../../core/sync/family_doc.dart';
import '../../../core/sync/protected_doc.dart';

/// El llavero y los ámbitos ya están leídos. El worker solo recibe valores.
Future<AuthorizedProjection> Function() authorizedProjectionTask({
  required FamilyDoc common,
  required SlotSet slots,
  required SurpriseKeyring keyring,
  required RegistryView view,
  required Map<String, FamilyDoc> localScopes,
  required Set<String> ownPeople,
  required bool alone,
  bool includeArchived = false,
  Set<String> hiddenGiftIds = const {},
  bool allowSecretScopes = true,
}) {
  final now = clock.now();
  return () => withClock(
    Clock.fixed(now),
    () => projectAuthorized(
      common: common,
      slots: slots,
      keyring: keyring,
      view: view,
      localScopes: localScopes,
      ownPeople: ownPeople,
      alone: alone,
      includeArchived: includeArchived,
      hiddenGiftIds: hiddenGiftIds,
      allowSecretScopes: allowSecretScopes,
    ),
  );
}
