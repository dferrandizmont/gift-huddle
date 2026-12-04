import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../application/identity_rules_provider.dart';

/// Si la interfaz debe enseñar las reglas nuevas de identidad (RG 4): la
/// persona se elige una vez y queda fija, y no hay aprobaciones entre móviles.
///
/// Mientras se leen las reglas, o si falla la lectura, vale `false`: la
/// interfaz de siempre. En la app las reglas ya están leídas cuando se abre
/// cualquier hoja: el escuchador de «¿Quién eres tú?» las mira desde el
/// arranque.
final identityIsCommon4Provider = Provider<bool>(
  (ref) => ref.watch(identityRulesProvider).value == IdentityRules.common4,
);
