import '../../family/presentation/giver_person_flow.dart';
import '../../web_device/application/web_app_provider.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

import '../../../core/motion/haptics.dart';
import '../../../core/motion/sheet_motion.dart';
import '../../../core/sync/model.dart';
import '../../../core/sync/protected_doc.dart' show ProtectedPersonException;
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/choice_grid.dart';
import '../../../core/widgets/gift_status_l10n.dart';
import '../../../core/widgets/gift_status_map.dart';
import '../../../core/widgets/regalos_snack_bar.dart';
import '../../../core/widgets/status_checkbox.dart';
import '../../../l10n/app_localizations.dart';
import '../../../core/sync/wish_plan.dart';
import '../../family/application/family_controller.dart';
import '../../family/application/family_providers.dart';
import '../../family/application/wish_service.dart';
import '../../family/presentation/protection_texts.dart';
import '../application/delivered_arm.dart';
import '../application/pending_gift_status.dart';
import '../application/person_completion.dart';
import 'pending_gift_delete.dart';
import 'wish_editor.dart' show showWishProblem;
import '../../../core/widgets/close_route.dart';

/// Lo que pasa al tocar la casilla de un regalo: avanza al siguiente estado y
/// avisa con un «Deshacer». Si ya está entregado, abre el selector.
Future<void> advanceGiftStatus(
  BuildContext context,
  WidgetRef ref,
  Gift gift,
) async {
  // Un deseo que alguien ha cogido se ve como un regalo, pero su estado vive
  // en su plan (ADR 0010).
  final plan = ref.read(wishPlanOfGiftProvider(gift.id));
  if (plan != null) return advancePlanStatus(context, ref, plan);
  if (showPendingDeleteNotice(context, gift)) return;
  // Un segundo toque parte de lo que ya se ve, no de lo aún sin guardar.
  final previous = ref.read(pendingGiftStatusProvider)[gift.id] ?? gift.status;
  final next = previous.next;
  if (next == null) {
    await showGiftStatusPicker(context, ref, gift);
    return;
  }
  final controller = ref.read(familyControllerProvider.notifier);
  final l10n = AppLocalizations.of(context);
  final web = ref.read(webAppProvider);
  final recipientName =
      ref
          .read(familyFullViewProvider)
          .allRecipientsById[gift.recipientId]
          ?.name ??
      '';
  final pending = ref.read(pendingGiftStatusProvider.notifier);
  // Solo lo que hace la persona lleva háptica: un toque ligero al avanzar y
  // uno medio al entregar, cuando el sector de la casilla termina de barrer.
  // El dato se guarda al momento; la animación solo lo cuenta.
  final haptics = ref.read(hapticsProvider);
  final arrival = context.hapticArrival;
  if (next == GiftStatus.delivered) {
    haptics.medium(after: arrival);
  } else {
    haptics.light(after: arrival);
  }
  // Una acción del usuario puede completar a la persona: arma la celebración
  // antes de guardar para que la cabecera la distinga de una sincronización.
  ref.read(celebrationArmedProvider.notifier).arm(gift.recipientId);
  if (next == GiftStatus.delivered) {
    ref.read(deliveredArmsProvider).arm(gift.id);
  }
  // Se pinta ya; si no se guarda, la casilla vuelve atrás.
  Future<String?> paintAndSave(GiftStatus status) => pending.write(
    gift.id,
    status,
    () => _saveGiftStatus(
      controller,
      gift,
      status,
      l10n,
      recipientName,
      web: web,
    ),
    saved: (failure) => failure == null,
  );
  final failure = await paintAndSave(next);
  if (!context.mounted) {
    return;
  }
  if (failure != null) {
    // Otro móvil lo borró, o ya no se puede escribir: se avisa en vez de
    // contar un cambio que no existe.
    showRegalosSnackBar(context, SnackBar(content: Text(failure)));
    return;
  }
  if (_superseded(ref, gift.id, next)) return;
  _dropCurrentNotice(context);
  showRegalosSnackBar(
    context,
    SnackBar(
      // Con acción, Flutter la deja fija hasta que se toca: que se vaya sola.
      persist: false,
      duration: const Duration(seconds: 4),
      content: Text(
        l10n.giftStatusChanged(gift.title, next.visualStatus.label(l10n)),
      ),
      action: SnackBarAction(
        label: l10n.actionUndo,
        onPressed: () async {
          haptics.light(after: arrival);
          final rejected = await paintAndSave(previous);
          // Si no se pudo devolver, el estado sigue cambiado: se dice.
          if (rejected != null && context.mounted) {
            showRegalosSnackBar(context, SnackBar(content: Text(rejected)));
          }
        },
      ),
    ),
  );
}

/// Si, con toques muy seguidos, [saved] es ya un estado de paso: lo dirá el
/// aviso del último.
bool _superseded(WidgetRef ref, String id, GiftStatus saved) {
  final shown = ref.read(pendingGiftStatusProvider)[id];
  return shown != null && shown != saved;
}

/// Quita de golpe el aviso que haya antes de poner el de un cambio de estado:
/// si solo se le pide que se vaya, los siguientes hacen cola detrás y salen
/// después nombrando estados ya pasados (QA 1.0.16, N3).
void _dropCurrentNotice(BuildContext context) =>
    ScaffoldMessenger.of(context).removeCurrentSnackBar();

/// Devuelve el aviso si no se guardó el cambio. `savedLocally` cuenta como
/// guardado: el cambio ya está cifrado en este móvil.
Future<String?> _saveGiftStatus(
  FamilyController controller,
  Gift gift,
  GiftStatus status,
  AppLocalizations l10n,
  String recipientName, {
  required bool web,
}) async {
  try {
    final saved = await controller.setGiftStatus(
      gift.id,
      status,
      recipientId: gift.recipientId,
    );
    return saved
        ? null
        : giftWriteResultText(l10n, GiftWriteResult.giftDeleted, web: web);
  } on ProtectedPersonException catch (error) {
    return error.savedLocally
        ? null
        : protectedGiftRejectedText(
            l10n,
            error.reason,
            recipientName,
            web: web,
          );
  }
}

/// Si la casilla de estado de [gift] se puede usar desde este móvil: un regalo
/// suelto, siempre; el de un deseo cogido, solo quien lo cogió (ADR 0010).
/// Úsalo en `build`: se suscribe a los dos datos.
bool canChangeGiftStatus(WidgetRef ref, Gift gift) {
  final plan = ref.watch(wishPlanOfGiftProvider(gift.id));
  if (plan == null) return true;
  final reader = ref.watch(wishReaderProvider);
  return reader != null && reader == plan.claimantPersonId;
}

/// Lado de la forma del estado en una celda de `ChoiceGrid`, y su hueco con
/// el nombre: los del editor.
const double kStatusChoiceGlyph = 16;
const double kStatusChoiceGap = 5;

/// La celda de [status] para un `ChoiceGrid` (con `leadingSize`
/// [kStatusChoiceGlyph] y `leadingGap` [kStatusChoiceGap]): su forma y su
/// nombre, como en el editor de regalo.
ChoiceGridItem statusChoice(
  AppLocalizations l10n,
  GiftStatus status, {
  required bool selected,
  required VoidCallback onTap,
}) => ChoiceGridItem(
  label: status.visualStatus.label(l10n),
  leading: (color, selected) => StatusGlyph(
    status: status.visualStatus,
    size: kStatusChoiceGlyph,
    // Sobre el relleno de la elegida el trazo de serie apenas se ve.
    stroke: selected ? color : null,
  ),
  selected: selected,
  onTap: onTap,
);

/// Abre el selector con los seis estados de [title] y devuelve el elegido.
Future<GiftStatus?> _pickStatus(
  BuildContext context,
  String title,
  GiftStatus current, {
  void Function(BuildContext sheetContext)? onBuilt,
  bool Function()? authorized,
}) {
  var dismissed = false;
  return showRegalosSheet<GiftStatus>(
    context,
    builder: (sheetContext) {
      // Si en el primer pintado ya no se puede enseñar (le quitaron el acceso
      // entre la pulsación larga y la hoja), no se pinta nada y se cierra.
      if (authorized != null && !authorized()) {
        if (!dismissed) {
          dismissed = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            // Solo si el selector sigue siendo la ruta de arriba: si ya se
            // fue, este cierre sería el de la pantalla de debajo.
            if (sheetContext.mounted &&
                ModalRoute.of(sheetContext)?.isCurrent == true) {
              Navigator.of(sheetContext).pop();
            }
          });
        }
        return const SizedBox.shrink();
      }
      onBuilt?.call(sheetContext);
      final l10n = AppLocalizations.of(sheetContext);
      final t = RegalosTokens.of(sheetContext);
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(
                  l10n.giftStatusPickerTitle(title),
                  style: t.styles.screenTitleSmall,
                ),
              ),
              const SizedBox(height: 12),
              // La misma rejilla que el estado en el editor.
              ChoiceGrid(
                leadingSize: kStatusChoiceGlyph,
                leadingGap: kStatusChoiceGap,
                items: [
                  for (final status in GiftStatus.values)
                    statusChoice(
                      l10n,
                      status,
                      selected: status == current,
                      onTap: () => closeOwnRoute(sheetContext, status),
                    ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// Si quien mira en este dispositivo es quien cogió el plan: solo esa persona
/// lo cambia (ADR 0010).
bool _isClaimant(WidgetRef ref, WishPlan plan) {
  final reader = ref.read(wishReaderProvider);
  return reader != null && reader == plan.claimantPersonId;
}

/// Lo que pasa al tocar la casilla de un deseo cogido: avanza el estado de su
/// plan y avisa con «Deshacer». Si ya está entregado, abre el selector.
Future<void> advancePlanStatus(
  BuildContext context,
  WidgetRef ref,
  WishPlan plan,
) async {
  // Solo quien lo ha cogido cambia su plan.
  if (!_isClaimant(ref, plan)) return;
  final previous =
      ref.read(pendingGiftStatusProvider)[plan.planId] ?? plan.status;
  final next = previous.next;
  if (next == null) {
    await showPlanStatusPicker(context, ref, plan);
    return;
  }
  final l10n = AppLocalizations.of(context);
  final haptics = ref.read(hapticsProvider);
  final arrival = context.hapticArrival;
  if (next == GiftStatus.delivered) {
    haptics.medium(after: arrival);
  } else {
    haptics.light(after: arrival);
  }
  final service = ref.read(wishServiceProvider);
  final pending = ref.read(pendingGiftStatusProvider.notifier);
  Future<WishResult> paintAndSave(GiftStatus status) => pending.write(
    plan.planId,
    status,
    () => service.editPlan(
      plan.recipientId,
      plan.planId,
      PrivatePlanPatch(status: status),
    ),
    saved: (result) => result.ok,
  );
  final result = await paintAndSave(next);
  if (!context.mounted) return;
  if (!result.ok) {
    showWishProblem(context, ref, result);
    return;
  }
  if (_superseded(ref, plan.planId, next)) return;
  _dropCurrentNotice(context);
  showRegalosSnackBar(
    context,
    SnackBar(
      persist: false,
      duration: const Duration(seconds: 4),
      content: Text(
        l10n.giftStatusChanged(plan.title, next.visualStatus.label(l10n)),
      ),
      action: SnackBarAction(
        label: l10n.actionUndo,
        onPressed: () {
          haptics.light(after: arrival);
          paintAndSave(previous);
        },
      ),
    ),
  );
}

/// Abre el selector de estado de un deseo cogido y aplica el que se toque.
Future<void> showPlanStatusPicker(
  BuildContext context,
  WidgetRef ref,
  WishPlan plan,
) async {
  if (!_isClaimant(ref, plan)) return;
  // El selector enseña el título y el estado del plan: si este dispositivo
  // deja de ver el plan (le quitan el acceso al bloque, o se soltó en otro
  // móvil) o no sabe si lo ve (la proyección se recalcula o falla), con el
  // selector abierto, se cierra sin aplicar nada. La web no depende de la
  // proyección del móvil.
  final container = ProviderScope.containerOf(context);
  final current =
      container.read(pendingGiftStatusProvider)[plan.planId] ?? plan.status;
  final chosen = await _pickWhileSeen(
    context,
    container,
    plan.title,
    current,
    source: wishPlanStateRowsProvider(plan.recipientId),
    live: () => container
        .read(wishPlanStateRowsProvider(plan.recipientId))
        .where((r) => r.sourceWishId == plan.sourceWishId)
        .any((r) => r.plans.any((p) => p.planId == plan.planId)),
  );
  if (chosen == null || chosen == current || !context.mounted) return;
  final service = ref.read(wishServiceProvider);
  final result = await container
      .read(pendingGiftStatusProvider.notifier)
      .write(
        plan.planId,
        chosen,
        () => service.editPlan(
          plan.recipientId,
          plan.planId,
          PrivatePlanPatch(status: chosen),
        ),
        saved: (result) => result.ok,
      );
  if (!result.ok && context.mounted) showWishProblem(context, ref, result);
}

/// Abre el selector con los seis estados y aplica el que se toque.
Future<void> showGiftStatusPicker(
  BuildContext context,
  WidgetRef ref,
  Gift gift,
) async {
  final plan = ref.read(wishPlanOfGiftProvider(gift.id));
  if (plan != null) return showPlanStatusPicker(context, ref, plan);
  if (showPendingDeleteNotice(context, gift)) return;
  final container = ProviderScope.containerOf(context);
  final controller = ref.read(familyControllerProvider.notifier);
  final haptics = ref.read(hapticsProvider);
  final arrival = context.hapticArrival;
  final l10n = AppLocalizations.of(context);
  final web = ref.read(webAppProvider);
  final recipientName =
      ref
          .read(familyFullViewProvider)
          .allRecipientsById[gift.recipientId]
          ?.name ??
      '';
  final current =
      container.read(pendingGiftStatusProvider)[gift.id] ?? gift.status;
  // El selector enseña el título y el estado del regalo: si deja de verse
  // (le quitan el acceso, o se borra) con él abierto, se cierra sin escribir.
  final chosen = await _pickWhileSeen(
    context,
    container,
    gift.title,
    current,
    source: familyViewProvider,
    live: () =>
        container.read(familyViewProvider).allGifts.any((g) => g.id == gift.id),
  );
  if (chosen != null && chosen != current) {
    // Elegir en la rejilla ya dio su toque de selección: solo entregar,
    // que es lo importante, añade uno medio cuando la casilla termina de
    // barrer (todo se leyó antes de esperar, no con `ref` después).
    if (chosen == GiftStatus.delivered) {
      haptics.medium(after: arrival);
    }
    container.read(celebrationArmedProvider.notifier).arm(gift.recipientId);
    if (chosen == GiftStatus.delivered) {
      container.read(deliveredArmsProvider).arm(gift.id);
    }
    final failure = await container
        .read(pendingGiftStatusProvider.notifier)
        .write(
          gift.id,
          chosen,
          () => _saveGiftStatus(
            controller,
            gift,
            chosen,
            l10n,
            recipientName,
            web: web,
          ),
          saved: (failure) => failure == null,
        );
    if (failure != null && context.mounted) {
      showRegalosSnackBar(context, SnackBar(content: Text(failure)));
    }
  }
}

/// Abre el selector de estado de [title] y devuelve el elegido, o `null` si
/// no se eligió nada. Si [live] deja de cumplirse, o no se sabe si este móvil
/// sigue viendo el elemento (la proyección se recalcula o falla; la web no
/// depende de ella), con el selector abierto, se cierra sin devolver nada:
/// [source] avisa de los cambios que pueden hacerlo. Tampoco abre el selector
/// ni devuelve lo elegido si en ese momento ya no se ve.
Future<GiftStatus?> _pickWhileSeen(
  BuildContext context,
  ProviderContainer container,
  String title,
  GiftStatus current, {
  required ProviderListenable<Object?> source,
  required bool Function() live,
}) async {
  final web = container.read(webAppProvider);
  if (!web && container.read(isCommonV4ViewProvider)) {
    try {
      await container.read(authorizedProjectionProvider.future);
    } on Object {
      return null;
    }
    if (!context.mounted) return null;
  }
  bool uncertain() {
    final projection = container.read(authorizedProjectionProvider);
    return !web && (projection.isLoading || projection.hasError);
  }

  bool seen() => live() && !uncertain();
  if (uncertain()) return null;
  BuildContext? sheetContext;
  var closed = false;
  void closeIfUnseen() {
    final sheet = sheetContext;
    // Una sola vez, y solo si el selector es la ruta de arriba: otro aviso
    // del mismo cambio no debe cerrar lo que haya debajo (la hoja de Reparto).
    if (closed || seen() || sheet == null || !sheet.mounted) return;
    if (ModalRoute.of(sheet)?.isCurrent != true) return;
    closed = true;
    Navigator.of(sheet).pop();
  }

  final sourceSubscription = container.listen<Object?>(
    source,
    (_, _) => closeIfUnseen(),
  );
  final projectionSubscription = container.listen(
    authorizedProjectionProvider,
    (_, _) => closeIfUnseen(),
  );
  final GiftStatus? chosen;
  try {
    chosen = await _pickStatus(
      context,
      title,
      current,
      onBuilt: (c) => sheetContext = c,
      authorized: seen,
    );
  } finally {
    sourceSubscription.close();
    projectionSubscription.close();
  }
  return seen() ? chosen : null;
}
