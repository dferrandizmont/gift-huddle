import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'common_v4_notices.dart' show isCommonV4AnyProvider;
import 'family_controller.dart';
import 'family_providers.dart' show familyViewProvider;
import 'protection_providers.dart';

/// Preferencia local: el aviso de «en este móvil ya no se ven los regalos para
/// ti» ya se enseñó (una vez, al actualizar o al quedar acompañado).
const String kOwnGiftsHiddenSeenKey = 'ownGiftsHiddenNoticeSeen';

/// Preferencia local: la última vez que se miró, los regalos de la persona de
/// este móvil estaban ocultos. Con ella se sabe que el móvil ha quedado solo.
const String kOwnGiftsWasHiddenKey = 'ownGiftsWasHidden';

/// Qué avisa [OwnGiftsNotice].
enum OwnGiftsNoticeKind {
  /// Los regalos para la persona de este móvil dejan de verse en él (se
  /// avisa una sola vez, tras actualizar o al conectar otro móvil).
  hidden,

  /// Este móvil se ha quedado solo: los regalos que estaban en secreto no
  /// están en él.
  alone,
}

/// Un aviso para quien usa este móvil.
class OwnGiftsNotice {
  /// Crea el aviso.
  const OwnGiftsNotice(this.kind, this.personName);

  /// Qué avisa.
  final OwnGiftsNoticeKind kind;

  /// El nombre de la persona de este móvil.
  final String personName;
}

/// Lo que se sabe ahora de los regalos de la persona de este móvil.
class OwnGiftsSituation {
  /// Crea la situación.
  const OwnGiftsSituation({
    required this.hidden,
    required this.settled,
    required this.name,
    this.commonV4 = false,
  });

  /// Si este móvil no pinta los regalos de su persona (acompañado).
  final bool hidden;

  /// Si ya se ha leído el registro: solo entonces «no oculto» es seguro
  /// (antes, ante la duda, se oculta).
  final bool settled;

  /// El nombre de la persona de este móvil.
  final String name;

  /// Si la familia ya está en RG 4 (ADR 0011). Ahí no hay buzón protegido ni
  /// claves por persona: «te has quedado solo» ya no es un aviso (la frase
  /// habla del formato anterior), y el de «no se ven tus regalos» es el mismo
  /// para toda persona de este móvil o web.
  final bool commonV4;

  // Igual si lo que dice es igual: el aviso no se vuelve a pedir por un
  // cambio ajeno que no toca lo que esta persona ve.
  @override
  bool operator ==(Object other) =>
      other is OwnGiftsSituation &&
      other.hidden == hidden &&
      other.settled == settled &&
      other.name == name &&
      other.commonV4 == commonV4;

  @override
  int get hashCode => Object.hash(hidden, settled, name, commonV4);
}

/// La situación de ahora, o `null` si este móvil no es de nadie o su persona
/// solo regala (no recibe regalos: no hay nada que ocultar).
final ownGiftsSituationProvider = Provider<OwnGiftsSituation?>((ref) {
  final self = ref.watch(
    familyControllerProvider.select(
      (family) => family.value?.identity?.selfRecipientId,
    ),
  );
  if (self == null) return null;
  // De la misma vista que pinta todo lo demás, no del documento íntegro.
  final person = ref
      .watch(familyViewProvider)
      .recipients
      .where((r) => r.id == self)
      .firstOrNull;
  if (person == null || person.noGifts) return null;
  final registry = ref.watch(screenRegistryViewProvider);
  return OwnGiftsSituation(
    hidden: ref.watch(surprisesBlockPeopleProvider).contains(self),
    settled: !registry.isLoading && !registry.hasError,
    name: person.name.trim(),
    commonV4: ref.watch(isCommonV4AnyProvider),
  );
});

/// El aviso que toca ahora, si toca, y apunta en [prefs] lo que ya se vio
/// (sin esperar a que se guarde).
///
/// - Regalos ocultos y sin avisar nunca: [OwnGiftsNoticeKind.hidden].
/// - Ocultos otras veces: nada (solo se apunta que lo estaban).
/// - Ya no ocultos, con el registro leído, y lo estaban:
///   [OwnGiftsNoticeKind.alone] (en RG 4, nada: se apunta que ya no lo están).
OwnGiftsNotice? nextOwnGiftsNotice(
  SharedPreferences prefs,
  OwnGiftsSituation? situation,
) {
  if (situation == null || situation.name.isEmpty) return null;
  final seen = prefs.getBool(kOwnGiftsHiddenSeenKey) ?? false;
  final wasHidden = prefs.getBool(kOwnGiftsWasHiddenKey) ?? false;
  if (situation.hidden) {
    if (!wasHidden) prefs.setBool(kOwnGiftsWasHiddenKey, true);
    if (seen) return null;
    prefs.setBool(kOwnGiftsHiddenSeenKey, true);
    return OwnGiftsNotice(OwnGiftsNoticeKind.hidden, situation.name);
  }
  if (situation.settled && wasHidden) {
    prefs.setBool(kOwnGiftsWasHiddenKey, false);
    // En RG 4 no hay buzón protegido: «se ha quedado solo» y «los regalos en
    // secreto no están en él» ya no se dicen.
    if (situation.commonV4) return null;
    return OwnGiftsNotice(OwnGiftsNoticeKind.alone, situation.name);
  }
  return null;
}

/// El móvil que acaba de entrar a una familia ya sabe, por su hoja final, que
/// no verá los regalos de su persona: el aviso de una vez no se repite.
void markOwnGiftsHiddenSeen(SharedPreferences prefs) {
  prefs.setBool(kOwnGiftsHiddenSeenKey, true);
  prefs.setBool(kOwnGiftsWasHiddenKey, true);
}
