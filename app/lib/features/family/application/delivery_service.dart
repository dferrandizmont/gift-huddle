import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/sync/model.dart' show FamilyView, Gift, Occasion;
import '../../web_device/data/web_family_store.dart';
import '../data/family_store.dart';
import 'deliveries.dart';
import 'delivery_batch.dart';
import 'family_controller.dart';
import 'family_providers.dart'
    show authorizedProjectionProvider, familyViewWithWishPlansProvider;

DeliveryService createDeliveryService(Ref ref) {
  final store = ref.watch(familyStoreProvider);
  Future<Map<String, DeliverySelection>> snapshot(Set<String> ids) async {
    final selected = <String, DeliverySelection>{};
    void readGift(Gift gift, Map<String, Occasion> occasions) {
      if (ids.contains(gift.id)) {
        selected.putIfAbsent(
          gift.id,
          () => deliverySelectionOf(gift, occasions[gift.occasionId]),
        );
      }
    }

    void readView(FamilyView view) {
      final occasions = view.occasionsById;
      for (final gift in view.allGifts) {
        readGift(gift, occasions);
      }
    }

    if (store is WebFamilyStore) {
      final engine = store.engine;
      final candidate = engine.candidate;
      if (candidate == null) return selected;
      final view =
          engine.personView?.toFamilyView(includeArchived: true) ??
          FamilyView.fromDoc(candidate, includeArchived: true);
      readView(view);
      if (!engine.isCommonV4 && selected.length < ids.length) {
        final occasions = view.occasionsById;
        final year = clock.now().year;
        for (final person in engine.writableSecretPeople) {
          for (final row in engine.wishPlanRows(person)) {
            for (final plan in row.plans) {
              if (!ids.contains(plan.planId)) continue;
              final schedule = plan.scheduleFor(row.wish, year);
              readGift(
                plan.toGiftForAuthorizedView(
                  year: schedule.year,
                  occasionId: schedule.occasionId,
                ),
                occasions,
              );
            }
          }
        }
      }
      return selected;
    }
    readView(ref.read(familyViewWithWishPlansProvider));
    if (selected.length < ids.length &&
        ref.read(authorizedProjectionProvider).isLoading) {
      await ref.read(authorizedProjectionProvider.future);
      readView(ref.read(familyViewWithWishPlansProvider));
    }
    return selected;
  }

  if (store is WebFamilyStore) {
    return _DeliveryService(
      store.writeDeliveryBatch,
      store.writeEditionBudget,
      snapshot,
    );
  }
  final controller = ref.watch(familyControllerProvider.notifier);
  return _DeliveryService(
    controller.writeDeliveryBatch,
    controller.writeDeliveryBudget,
    snapshot,
  );
}

class _DeliveryService implements DeliveryService {
  const _DeliveryService(this.write, this.setLimit, this.snapshot);

  final Future<Object?> Function(DeliveryBatch) write;
  final Future<void> Function(EditionKey, int?) setLimit;
  final Future<Map<String, DeliverySelection>> Function(Set<String>) snapshot;

  @override
  Future<DeliveryResult> deliver(
    Set<String> giftIds, {
    Map<String, DeliverySelection>? reviewed,
  }) async {
    final ids = Set.of(giftIds);
    final selections = reviewed == null
        ? await snapshot(ids)
        : Map.of(reviewed);
    final batch = DeliveryBatch(ids, reviewed: selections);
    final access = await write(batch);
    return DeliveryResult(
      count: batch.written.length,
      skipped: batch.ids.length - batch.written.length,
      undo: access == null || batch.written.isEmpty
          ? null
          : _Undo(() async {
              final undo = DeliveryBatch.undo(access, batch.written);
              await write(undo);
              return (restored: undo.written.length, kept: undo.kept);
            }),
    );
  }

  @override
  Future<DeliveryResult> carryIdeas(Set<String> giftIds) async {
    final batch = DeliveryBatch(Set.of(giftIds), carry: true);
    await write(batch);
    return DeliveryResult(count: batch.written.length);
  }

  @override
  Future<void> setBudget(EditionKey edition, int? cents) =>
      setLimit(edition, cents);
}

class _Undo implements DeliveryUndo {
  _Undo(this._restore);

  final Future<({int restored, int kept})> Function() _restore;
  bool _used = false;

  @override
  Future<({int restored, int kept})> call() async {
    if (_used) return (restored: 0, kept: 0);
    _used = true;
    try {
      return await _restore();
    } on Object {
      _used = false;
      rethrow;
    }
  }
}
