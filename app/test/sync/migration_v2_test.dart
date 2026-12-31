import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/device_keys.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/pairing_v2.dart';
import 'package:regalos/core/sync/wish.dart';
import 'package:regalos/core/sync/wish_boundary.dart';
import 'package:regalos/features/sync/application/migration_v2.dart';

const _list = 'list-migra';

Future<DeviceKeys> _keys(int seed) => DeviceKeys.fromSeedsForTesting(
  agreementSeed: List<int>.filled(32, seed),
  signingSeed: List<int>.filled(32, seed + 100),
  serviceCredential: List<int>.filled(32, seed + 200),
);

FamilyDoc _gift(FamilyDoc doc, HlcClock clock, String id, String title) =>
    doc.set(clock, Collections.gifts, id, {
      'recipientId': 'nora',
      'title': title,
      'status': 'idea',
      'year': 2026,
    });

Set<String> _titles(FamilyDoc doc) => {
  for (final r
      in doc.collections[Collections.gifts]?.values ?? const <SyncRecord>[])
    if (!r.isDeleted) r['title'] as String,
};

void main() {
  // Nodos de reloj de los tres móviles de v1 (serán sus ids de móvil en v2).
  final aritz = HlcClock(node: 'aritznode1');
  final leo = HlcClock(node: 'leonode002');
  final nora = HlcClock(node: 'noranode03');

  test(
    'el anfitrión migra sin perder nada y su id de móvil es su nodo',
    () async {
      var v1 = _gift(FamilyDoc.empty(_list), aritz, 'g1', 'Bufanda');
      v1 = _gift(v1, leo, 'g2', 'Libro');
      final migrated = await migrateToV2(
        v1Doc: v1,
        clock: aritz,
        keys: await _keys(1),
        deviceId: aritz.node,
        personId: 'aritz',
      );
      expect(syncProtocolOf(migrated.common), kSyncProtocolV2);
      expect(_titles(migrated.common), {'Bufanda', 'Libro'});
      expect(migrated.identity.migratedFromV1, isTrue);
      expect(migrated.registry.records.single.deviceId, aritz.node);
      expect(
        v1WritersMigrated(
          known: writerNodesOf(v1),
          registry: migrated.registry,
        ),
        isFalse,
        reason: 'Leo también escribió en v1',
      );
    },
  );

  test('ataque (hallazgo 1): la marca del protocolo de una copia v1 no entra '
      'en v2, ni más nueva ni como lápida', () async {
    final v1 = _gift(FamilyDoc.empty(_list), aritz, 'g1', 'Bufanda');
    final migrated = await migrateToV2(
      v1Doc: v1,
      clock: aritz,
      keys: await _keys(1),
      deviceId: aritz.node,
      personId: 'aritz',
    );
    // Quien tiene la clave v1 escribe en v1 la marca a 1 con un reloj muy
    // adelantado, o la borra (una lápida es final).
    final evil = HlcClock(
      node: 'evilnode01',
      last: Hlc(millis: 4102444800000, counter: 0, node: 'evilnode01'),
    );
    final raised = _gift(v1, evil, 'g9', 'Intruso').set(
      evil,
      Collections.meta,
      kProtocolRecordId,
      {kProtocolVersionField: 1},
    );
    final tombstoned = v1.delete(evil, Collections.meta, kProtocolRecordId);
    for (final poisoned in [raised, tombstoned]) {
      expect(syncProtocolOf(poisoned), 1);
      final merged = mergeLocalV1IntoV2(
        v2Doc: migrated.common,
        localV1: poisoned,
      );
      expect(syncProtocolOf(merged), kSyncProtocolV2);
      expect(
        withoutProtocolMark(poisoned)
            .record(Collections.meta, kProtocolRecordId),
        isNull,
      );
    }
    // Y si aun así llega una marca 1 por la sincronización v2, el móvil v2
    // la vuelve a escribir a 2 con su reloj (gana por marca).
    final lowered = migrated.common.merge(raised);
    expect(syncProtocolOf(lowered), 1);
    final repaired = keepProtocolV2(
      before: migrated.common,
      merged: lowered,
      clock: HlcClock(node: aritz.node, last: lowered.maxStamp),
    );
    expect(syncProtocolOf(repaired), kSyncProtocolV2);
    expect(syncProtocolOf(repaired.merge(raised)), kSyncProtocolV2);
    // Un documento que nunca fue v2 no se marca.
    expect(
      keepProtocolV2(before: v1, merged: raised, clock: aritz),
      same(raised),
    );
  });

  test('el invitado fusiona su copia v1: lo suyo entra y lo borrado en v2 '
      'sigue borrado', () async {
    var shared = _gift(FamilyDoc.empty(_list), aritz, 'g1', 'Bufanda');
    shared = _gift(shared, aritz, 'g2', 'Cometa');
    // Leo, todavía en v1, añade algo sin conexión.
    final leoLocal = _gift(shared, leo, 'g3', 'Peonza');
    final migrated = await migrateToV2(
      v1Doc: shared,
      clock: aritz,
      keys: await _keys(1),
      deviceId: aritz.node,
      personId: 'aritz',
    );
    final v2 = migrated.common.delete(aritz, Collections.gifts, 'g2');
    final merged = mergeLocalV1IntoV2(v2Doc: v2, localV1: leoLocal);
    expect(_titles(merged), {'Bufanda', 'Peonza'});
    expect(syncProtocolOf(merged), kSyncProtocolV2);
    expect(
      () => mergeLocalV1IntoV2(v2Doc: leoLocal, localV1: v2),
      throwsStateError,
    );
  });

  test('1.0.6 -> 1.0.7: ningún deseo se infiere de regalos, lápidas ni datos '
      'pendientes de la versión anterior', () async {
    // Una familia 1.0.6: regalos de Nora (también «pedidos» por ella y
    // públicos), uno borrado, una petición de protección pendiente.
    var v1 = _gift(FamilyDoc.empty(_list), aritz, 'g1', 'Bufanda');
    v1 = v1.set(nora, Collections.gifts, 'g2', {
      'recipientId': 'nora',
      'title': 'Lo pidió ella',
      'status': 'idea',
      'year': 2026,
      'surprise': false,
      'requestedBy': {'kind': 'recipient', 'recipientId': 'nora'},
      'giverId': 'nora',
    });
    v1 = _gift(v1, leo, 'g3', 'Borrado').delete(leo, Collections.gifts, 'g3');
    v1 = v1.set(nora, Collections.policies, 'nora', {
      'hideOwnGifts': true,
      'rev': 1,
    });
    final migrated = await migrateToV2(
      v1Doc: v1,
      clock: aritz,
      keys: await _keys(1),
      deviceId: aritz.node,
      personId: 'aritz',
    );
    final merged = mergeLocalV1IntoV2(
      v2Doc: migrated.common,
      localV1: v1.set(leo, Collections.gifts, 'g4', {
        'recipientId': 'nora',
        'title': 'Pendiente',
        'status': 'idea',
        'year': 2026,
      }),
    );
    for (final doc in [migrated.common, merged]) {
      expect(doc.collections[Collections.wishes] ?? const {}, isEmpty);
      expect(doc.wishesFor('nora'), isEmpty);
      expect(doc.liveWishCount('nora'), 0);
      expect(doc.collections.containsKey(ScopeCollections.wishPlans), isFalse);
      // Los regalos siguen donde estaban.
      expect(_titles(doc), containsAll({'Bufanda', 'Lo pidió ella'}));
    }
    expect(_titles(merged), contains('Pendiente'));
    // La frontera no inventa nada sobre un documento sin deseos.
    expect(identical(merged.wishBoundary(), merged), isTrue);
  });
}
