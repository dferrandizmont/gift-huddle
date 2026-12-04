import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/app_localizations.dart';
import '../../family/application/self_person_gate.dart';
import '../application/pairing_v2_controller.dart' show PairingV2Person;
import 'identity_rules_ui.dart';
import 'person_picker.dart';

/// «¿Quién eres?» (1.0.6): antes de conectar otro móvil o la web, este móvil
/// tiene que ser de una persona. Las tres respuestas de
/// [SelfPersonGateActions]: alguien de la lista, «No estoy en la lista» (con el
/// nombre de la bienvenida, que se puede cambiar) o «Nadie» (quien regala y no
/// recibe regalos).
///
/// En una familia con las reglas nuevas (RG 4) no hay «Nadie»: todo móvil es de
/// alguien y la elección se hace una vez. Se elige de la lista o se escribe el
/// nombre ([SelfPersonGateActions.createSelfPerson]).
///
/// [onAnswered] se llama ya con la respuesta guardada. Sin [people], la lista
/// sale de [selfPersonGateProvider].
class WhoAreYouStep extends ConsumerWidget {
  /// Crea la pregunta.
  const WhoAreYouStep({
    super.key,
    required this.onAnswered,
    this.people,
    this.controller,
    this.showHeader = true,
    this.showContinue = true,
  });

  /// Las personas que se ofrecen; `null` las toma del modelo.
  final List<PairingV2Person>? people;

  /// Ya se ha respondido.
  final VoidCallback onAnswered;

  /// Quien manda en el botón desde fuera (la pantalla que pone el suyo).
  final PersonPickerController? controller;

  /// Si la pregunta lleva su título y su explicación.
  final bool showHeader;

  /// Si la pregunta lleva su botón «Continuar».
  final bool showContinue;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final common4 = ref.watch(identityIsCommon4Provider);
    final gate = ref.watch(selfPersonGateProvider).value;
    final options =
        people ??
        [
          for (final r in gate?.people ?? const [])
            PairingV2Person(r.id, r.name),
        ];
    Future<void> answer(
      Future<Object?> Function(SelfPersonGateActions) run,
    ) async {
      await run(ref.read(selfPersonGateActionsProvider));
      onAnswered();
    }

    return PersonPicker(
      controller: controller,
      showHeader: showHeader,
      showContinue: showContinue,
      title: common4 ? l10n.identityWhoTitle : l10n.whoAreYouTitle,
      body: common4 ? l10n.identityWhoBody : l10n.whoAreYouBody,
      people: options,
      notOnListLabel: common4 ? l10n.identityWhoWrite : l10n.whoAreYouNotOnList,
      nobodyLabel: common4 ? null : l10n.whoAreYouNobody,
      errorLabel: common4 ? l10n.identityWhoError : null,
      nameLabel: l10n.whoAreYouNameLabel,
      suggestedName: gate?.suggestedName ?? '',
      thisPhonePersonId: gate?.selfId,
      // Escribir un nombre que ya está en la lista pregunta «¿Eres tú?» antes
      // de crear a otra persona igual (QA 1.0.7, m8).
      sameNameAsk: SameNameAsk(
        title: l10n.personSameNameTitle,
        body: l10n.whoAreYouSameNameBody,
        yes: l10n.whoAreYouSameNameYes,
        no: l10n.personSameNameOther,
      ),
      onPerson: (id) => answer((a) => a.choose(id)),
      onNew: (name, {required noGifts}) => answer(
        (a) => common4
            ? a.createSelfPerson(name)
            : noGifts
            ? a.nobody(name)
            : a.notOnList(name),
      ),
    );
  }
}
