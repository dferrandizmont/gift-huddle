import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../web_device/data/web_family_store.dart';
import '../data/family_store.dart';
import 'deliveries.dart';
import 'delivery_batch.dart';
import 'family_controller.dart';

DeliveryService createDeliveryService(Ref ref) {
  final store = ref.watch(familyStoreProvider);
  if (store is WebFamilyStore) {
    return _DeliveryService(store.writeDeliveryBatch, store.writeEditionBudget);
  }
  final controller = ref.watch(familyControllerProvider.notifier);
  return _DeliveryService(
    controller.writeDeliveryBatch,
    controller.writeDeliveryBudget,
  );
}

class _DeliveryService implements DeliveryService {
  const _DeliveryService(this.write, this.setLimit);

  final Future<Object?> Function(DeliveryBatch) write;
  final Future<void> Function(EditionKey, int?) setLimit;

  @override
  Future<DeliveryResult> deliver(Set<String> giftIds) async {
    final batch = DeliveryBatch(Set.of(giftIds));
    final access = await write(batch);
    return DeliveryResult(
      count: batch.written.length,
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
