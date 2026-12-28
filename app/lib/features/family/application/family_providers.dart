import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/sync/model.dart';
import '../../../core/sync/person_view.dart' show PersonView;
import '../../sync/application/sync_controller.dart'
    show localRegistryViewProvider;
import '../domain/next_occasion.dart';
import 'edition_providers.dart';
import 'family_controller.dart';
import 'gift_logic.dart' show needsBuying;
import 'protection_providers.dart';

export 'protection_providers.dart';
export 'wish_providers.dart';

/// La última familia pintada, para no emitir otra igual (RG 4).
class _PaintedFamily {
  FamilyState? value;
}

final _paintedFamily = Provider<_PaintedFamily>((ref) => _PaintedFamily());

/// El estado ya cargado, o `null` mientras carga o si falló.
///
/// En RG 4 todo sale de la `PersonView` y solo se emite otro estado si lo que
/// se ve cambia: un cambio ajeno que no toca lo visible no repinta nada ni
/// avisa a nadie.
final familyStateProvider = Provider<FamilyState?>((ref) {
  final current = ref.watch(familyControllerProvider).value;
  if (current == null) return null;
  final registry = ref.watch(localRegistryViewProvider);
  final v4 = ref.watch(isCommonV4ViewProvider);
  final doc = ref.watch(projectedFamilyDocProvider);
  final next = FamilyState(
    doc: doc,
    identity: current.identity,
    hiddenGiftIds: current.hiddenGiftIds,
    otherDevicePeople: registry.hasValue
        ? otherActiveDevicePeople(
            registry.value,
            excludingDevice: current.identity?.node,
          )
        : current.otherDevicePeople,
    authorized: true,
    plansByWish: ref.watch(projectedPlansByWishProvider),
    planGiftIds: ref.watch(projectedPlanGiftIdsProvider),
    projectedView: v4
        ? common4ProjectedFamilyView(ref, doc, current.hiddenGiftIds)
        : null,
  );
  final painted = ref.read(_paintedFamily);
  final previous = painted.value;
  if (v4 &&
      previous != null &&
      identical(previous.identity, next.identity) &&
      setEquals(previous.hiddenGiftIds, next.hiddenGiftIds) &&
      setEquals(previous.otherDevicePeople, next.otherDevicePeople) &&
      PersonView.sameFamilyView(previous.view, next.view)) {
    return previous;
  }
  return painted.value = next;
});

/// The People choices for a visible gift, including whether a protected
/// assignment needs a separate public add. For draft gifts use
/// [FamilyView.giverPersonCandidatesFor] with the protection status of both
/// the original gift, if any, and the selected recipient.
final giftGiverPersonCandidatesProvider =
    Provider.family<List<GiverPersonCandidate>, String>((ref, giftId) {
      final view = ref.watch(familyFullViewProvider);
      final gift = view.allGifts.where((g) => g.id == giftId).firstOrNull;
      if (gift == null) return const [];
      final projection = ref.watch(authorizedProjectionProvider).value;
      return view.giverPersonCandidatesFor(
        gift.recipientId,
        protected:
            (projection?.secretGiftIds.contains(giftId) ?? false) ||
            projection?.policies[gift.recipientId]?.hideOwnGifts == true,
      );
    });

/// El año de la lista que se está viendo, o `null` para todos los años.
class YearFilter extends Notifier<int?> {
  @override
  int? build() => null;

  /// Cambia el año; `null` enseña todos.
  void set(int? year) => state = year;
}

/// Filtro heredado de las listas por año de anotación. Las celebraciones
/// resuelven su año a partir de las fechas de los regalos.
final yearFilterProvider = NotifierProvider<YearFilter, int?>(YearFilter.new);

/// The authorized view before selecting the gifts for current lists.
final allYearsFamilyViewProvider = Provider<FamilyView>(
  (ref) => (ref.watch(familyStateProvider) ?? FamilyState.noFamily()).view,
);

/// La vista de la familia con los regalos de las listas actuales.
final familyViewProvider = Provider<FamilyView>((ref) {
  final view = ref.watch(editionWorkViewProvider);
  final year = ref.watch(yearFilterProvider);
  return FamilyView(
    recipients: view.recipients,
    givers: view.givers,
    occasions: view.occasions,
    gifts: ref.watch(editionLocalGiftsProvider),
    allGifts: view.allGifts,
    allGivers: view.allGivers,
    allRecipientsById: view.allRecipientsById,
    visibleWishes: year == null
        ? view.visibleWishes
        : view.visibleWishes.where((wish) => wish.year == year).toList(),
    allVisibleWishes: view.allVisibleWishes,
    plansByWish: view.plansByWish,
    planGiftIds: view.planGiftIds,
  );
});

/// La vista con todo, también lo archivado y de todos los años: para la
/// pantalla de archivados.
final familyFullViewProvider = Provider<FamilyView>(
  (ref) => (ref.watch(familyStateProvider) ?? FamilyState.noFamily()).fullView,
);

// People, givers and occasions do not depend on the year of any gift. The
// router reads them while the family is still changing: going through the
// celebrations would compute them twice in the same frame.

/// Las personas a las que se regala (sin archivadas), por nombre.
final recipientsProvider = Provider<List<Recipient>>(
  (ref) => ref.watch(allYearsFamilyViewProvider).recipients,
);

/// Quien regala (sin archivados), por nombre.
final giversProvider = Provider<List<Giver>>(
  (ref) => ref.watch(allYearsFamilyViewProvider).givers,
);

/// People choices for an existing gift in the authorized view. The recipient
/// is resolved again whenever sync moves the gift.
final giftGiverPeopleProvider = Provider.family<List<Recipient>, String>((
  ref,
  giftId,
) {
  final view = ref.watch(familyFullViewProvider);
  final gift = view.allGifts.where((g) => g.id == giftId).firstOrNull;
  return gift == null ? const [] : view.giverPeopleFor(gift.recipientId);
});

/// Las ocasiones (sin archivadas), por nombre.
final occasionsProvider = Provider<List<Occasion>>(
  (ref) => [
    for (final o in ref.watch(allYearsFamilyViewProvider).occasions)
      if (!o.archived) o,
  ],
);

/// Los regalos de una persona, por título, con los planes visibles en la web.
final giftsForProvider = Provider.family<List<Gift>, String>((
  ref,
  recipientId,
) {
  final year = ref.watch(yearFilterProvider);
  return [
    for (final gift in ref.watch(familyViewWithWishPlansProvider).allGifts)
      if (gift.recipientId == recipientId &&
          (year == null || gift.year == year))
        gift,
  ]..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
});

/// Los totales que muestra la fila de una persona en la lista de Personas.
final personGiftCountsProvider =
    Provider.family<({int total, int pending}), String>((ref, personId) {
      final gifts = ref
          .watch(familyViewWithWishPlansProvider)
          .giftsFor(personId);
      return (total: gifts.length, pending: gifts.where(needsBuying).length);
    });

/// Cuántas de las cosas pendientes de una persona son solo ideas.
final personIdeaCountProvider = Provider.family<int, String>(
  (ref, personId) => ref
      .watch(familyViewWithWishPlansProvider)
      .giftsFor(personId)
      .where((g) => g.status == GiftStatus.idea)
      .length,
);

/// La rejilla de la familia (personas y quien regala activos, con la fila de
/// «sin asignar» del modelo).
final familyGridProvider = Provider<FamilyGrid>(
  (ref) => ref.watch(familyGridForOccasionProvider(null)),
);

/// Personas activas fuera de Reparto; siguen estando en Personas.
final outsideRepartoProvider = Provider<List<Recipient>>(
  (ref) => ref.watch(familyViewProvider).outsideReparto,
);

/// Resuelve las claves del selector sin depender de la capa de presentación.
/// Las familias de Riverpod usan String (igualdad por valor), nunca un Set.
Set<String>? _repartoOccasionIds(String? key, List<Occasion> occasions) {
  if (key == null || key == 'all') return null;
  if (key == 'birthdays') {
    return {
      for (final occasion in occasions)
        if (!occasion.archived && occasion.kind == OccasionKind.birthday)
          occasion.id,
    };
  }
  return {key};
}

/// The authorized working view with visible web reservations. Its allGifts
/// also holds the earlier editions that can still be searched.
final familyViewWithWishPlansProvider = Provider<FamilyView>(
  (ref) => ref.watch(editionWorkViewProvider),
);

/// Regalos y personas que cuentan en Reparto, para sus listas y totales.
/// `null` y `all` significan Todas; `birthdays` reúne los cumpleaños activos;
/// cualquier otra clave es el id estable de una ocasión.
final repartoFamilyViewProvider = Provider.family<FamilyView, String?>((
  ref,
  occasionKey,
) {
  final view = ref.watch(editionTotalsViewProvider);
  return view.forReparto(
    occasionKeys: _repartoOccasionIds(occasionKey, view.occasions),
  );
});

/// Rejilla filtrada, con celdas `excluded` y la lista `outsideReparto`.
/// Acepta las mismas claves del selector que [repartoFamilyViewProvider].
final familyGridForOccasionProvider = Provider.family<FamilyGrid, String?>((
  ref,
  occasionKey,
) {
  final view = ref.watch(editionTotalsViewProvider);
  return view.grid(
    occasionKeys: _repartoOccasionIds(occasionKey, view.occasions),
  );
});

/// El presupuesto de los regalos de las personas activas.
final budgetProvider = Provider<Budget>(
  (ref) => ref
      .watch(editionTotalsViewProvider)
      .budget(otherYearGiftIds: ref.watch(editionOtherYearGiftIdsProvider)),
);

// The ordered inputs include visible recipients: archiving, sorting people,
// filtering years and hiding gifts can all change the result.
class _DuplicateInputs {
  _DuplicateInputs(this.view)
    : recipients = [for (final person in view.recipients) person.id],
      gifts = [
        for (final gift in view.gifts) (gift.id, gift.recipientId, gift.title),
      ];

  final FamilyView view;
  final List<String> recipients;
  final List<(String, String, String)> gifts;

  @override
  bool operator ==(Object other) =>
      other is _DuplicateInputs &&
      _sameItems(recipients, other.recipients) &&
      _sameItems(gifts, other.gifts);

  @override
  int get hashCode =>
      Object.hash(Object.hashAll(recipients), Object.hashAll(gifts));
}

bool _sameItems<T>(List<T> a, List<T> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

final _duplicateIdsProvider = Provider<List<(String, String, String)>>((ref) {
  final inputs = ref.watch(
    familyViewWithWishPlansProvider.select(_DuplicateInputs.new),
  );
  return [
    for (final pair in inputs.view.possibleDuplicates())
      (pair.recipientId, pair.first.id, pair.second.id),
  ];
}, name: '_duplicateIdsProvider');

/// Pares de regalos casi iguales para la misma persona (personas activas).
final duplicatesProvider = Provider<List<DuplicatePair>>((ref) {
  final ids = ref.watch(_duplicateIdsProvider);
  if (ids.isEmpty) return const [];
  final view = ref.watch(familyViewWithWishPlansProvider);
  final gifts = {for (final gift in view.gifts) gift.id: gift};
  return [
    for (final (recipient, first, second) in ids)
      if (gifts[first] case final Gift a)
        if (gifts[second] case final Gift b)
          DuplicatePair(recipientId: recipient, first: a, second: b),
  ];
});

/// La próxima ocasión y los días que faltan.
final nextOccasionProvider = Provider<NextOccasion?>((ref) {
  ref.watch(editionTodayProvider);
  return nextOccasionFrom(ref.watch(occasionsProvider), clock.now());
});

/// Las próximas ocasiones para la cuenta atrás de Personas, de la más cercana
/// a la más lejana, sin archivadas ni las que ya pasaron y no se repiten.
final upcomingOccasionsProvider = Provider<List<NextOccasion>>(
  (ref) => upcomingOccasionsFrom(
    ref.watch(occasionsProvider),
    ref.watch(editionTodayProvider),
  ),
);
