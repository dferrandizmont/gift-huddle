// En RG 4 el guardado acaba antes de que llegue la vista nueva (se reproyecta
// en asíncrono): el estado pendiente no se suelta hasta que llega.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/family/application/family_providers.dart';
import 'package:regalos/features/gifts/application/pending_gift_status.dart';
import 'package:regalos/features/lock/application/lock_controller.dart';

import '../sync/protected_harness.dart';
import '../sync/v4_phone_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('el estado nuevo no parpadea mientras llega la vista', () async {
    final family = await Family.create();
    final phone = await installV4Phone(
      family,
      family.nora,
      v4SampleDoc(v4BaseDoc()),
      await FamilyKey.generate(),
      addTearDown,
    );
    final ProviderContainer c = phone.container;
    expect(c.read(isCommonV4ViewProvider), isTrue);
    GiftStatus saved() => c
        .read(familyFullViewProvider)
        .allGifts
        .singleWhere((g) => g.id == 'book')
        .status;
    expect(saved(), GiftStatus.idea);

    // Lo que pintaría una fila cada vez que algo cambia.
    final seen = <GiftStatus>[];
    void paint(Object? _, Object? _) =>
        seen.add(c.read(pendingGiftStatusProvider)['book'] ?? saved());
    c
      ..listen(lockControllerProvider, (_, _) {})
      ..listen(familyFullViewProvider, paint)
      ..listen(pendingGiftStatusProvider, paint);
    await c.read(lockControllerProvider.future);

    final ok = await c
        .read(pendingGiftStatusProvider.notifier)
        .write(
          'book',
          GiftStatus.bought,
          () => phone.controller.setGiftStatus(
            'book',
            GiftStatus.bought,
            recipientId: 'leo',
          ),
          saved: (ok) => ok,
        );
    expect(ok, isTrue);
    // El caso que se prueba: guardado y todavía sin vista nueva.
    expect(saved(), GiftStatus.idea);
    paint(null, null);

    for (var i = 0; i < 500; i++) {
      if (saved() == GiftStatus.bought &&
          c.read(pendingGiftStatusProvider).isEmpty) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(saved(), GiftStatus.bought);
    expect(c.read(pendingGiftStatusProvider), isEmpty);
    expect(seen.toSet(), {GiftStatus.bought});
  });
}
