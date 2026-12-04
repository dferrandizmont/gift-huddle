import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/sync/identity_rules.dart';
import '../../family/application/family_controller.dart';
import '../../family/data/family_store.dart';

export '../../../core/sync/identity_rules.dart' show IdentityRules;

/// Reglas del común de la generación activa, incluso antes de emparejar.
final identityRulesProvider = FutureProvider<IdentityRules>((ref) async {
  final store = ref.watch(familyStoreProvider);
  await ref.watch(
    familyControllerProvider.selectAsync(
      (family) => family.authorizationRevision,
    ),
  );
  return identityRulesForCommonFormat(await store.readCommonFormatFloor());
}, retry: familyRetry);
