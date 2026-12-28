import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/sync/model.dart';
import '../../sync/application/sync_controller.dart'
    show localRegistryReadProvider, syncProjectionRevokedProvider;
import 'family_controller.dart';
import 'family_providers.dart';
import 'person_view_provider.dart';

/// «Yo» (ADR 0004): el id estable de la persona dueña de este móvil, o `null`
/// si no se ha elegido.
///
/// En RG 4 prevalece la identidad firmada. Una lápida oculta la persona sin
/// liberar su elección. En RG 1/2 se limpia la elección local al borrarla.
class SelfRecipient extends Notifier<String?> {
  @override
  String? build() {
    final family = ref.watch(familyStateProvider);
    final identity = family?.identity;
    if (family == null || identity == null) return null;
    void reconcile(String? next) {
      unawaited(
        Future<void>.microtask(() async {
          if (!ref.mounted ||
              !identical(
                ref.read(familyControllerProvider).value?.identity,
                identity,
              )) {
            return;
          }
          try {
            await ref
                .read(familyControllerProvider.notifier)
                .setSelfRecipient(next);
          } on Object {
            // La vista sigue usando la ficha verificada o la lápida.
          }
        }),
      );
    }

    var stored = identity.selfRecipientId;
    final common4 = ref
        .read(familyControllerProvider.notifier)
        .usesCommon4IdentityRules;
    if (common4) {
      final snapshot = ref.watch(personViewProvider).value?.snapshot;
      if (snapshot != null && snapshot.viewer == viewerKeyOf(identity)) {
        // Keep the label after revocation while the projected view stays closed.
        final revoked = ref.watch(syncProjectionRevokedProvider).value == true;
        if (revoked) {
          final view = ref
              .watch(localRegistryReadProvider)
              .value
              ?.snapshot
              ?.view;
          stored = view == null ? identity.selfRecipientId : view.self.personId;
        } else {
          stored = snapshot.view.personId;
        }
        if (snapshot.view.hasApprovedIdentity &&
            stored != identity.selfRecipientId) {
          reconcile(stored);
        }
      }
    }
    if (stored == null) return null;
    final record = family.doc.record(Collections.recipients, stored);
    if (record != null && !record.isDeleted) {
      return stored;
    }
    if (common4) return null;
    // La persona ya no existe y una lápida no vuelve: se limpia lo guardado.
    // Si falla el guardado no pasa nada: sigue valiendo `null` y se
    // reintenta la próxima vez que cambie la familia.
    reconcile(null);
    return null;
  }

  /// Elige de quién es este móvil.
  ///
  /// La primera elección RG 4 se acepta y queda fija. En RG 1/2 sigue
  /// pasando por el cambio de identidad y el aval heredados.
  Future<ChangeSelfPersonResult> choose(String? recipientId) =>
      ref.read(familyControllerProvider.notifier).changeSelfPerson(recipientId);
}

/// La elección disponible cuando se ha leído la identidad de la familia.
final selfPersonSelectionProvider =
    FutureProvider<({bool canChoose, bool fixed})>((ref) async {
      final family = ref.watch(familyControllerProvider.future);
      final registry = ref.watch(localRegistryReadProvider.future);
      await family;
      return ref
          .read(familyControllerProvider.notifier)
          .readSelfPersonSelection(registryRead: await registry);
    });

/// Si este móvil puede elegir por primera vez su persona.
final canChooseSelfPersonProvider = Provider<bool>((ref) {
  return ref.watch(selfPersonSelectionProvider).asData?.value.canChoose ??
      false;
});

/// Si este móvil RG 4 ya tiene una persona fijada.
final selfPersonFixedProvider = Provider<bool>((ref) {
  return ref.watch(selfPersonSelectionProvider).asData?.value.fixed ?? false;
});

/// El id de «Yo», o `null`. Para marcar a esa persona (Reparto) basta con
/// compararlo con el id de cada una.
final selfRecipientIdProvider = NotifierProvider<SelfRecipient, String?>(
  SelfRecipient.new,
);

/// La persona de «Yo» con su nombre y su color, o `null`.
final selfRecipientProvider = Provider<Recipient?>((ref) {
  final id = ref.watch(selfRecipientIdProvider);
  if (id == null) {
    return null;
  }
  for (final recipient in ref.watch(familyFullViewProvider).recipients) {
    if (recipient.id == id) {
      return recipient;
    }
  }
  return null;
});
