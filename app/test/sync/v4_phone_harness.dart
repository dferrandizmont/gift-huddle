// Ayudas de las pruebas de la interfaz en RG 4 (ADR 0011): un móvil de la
// familia de Aritz, Leo y Nora con el común ya en formato 4 y la vista de su
// identidad lista.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:regalos/core/sync/access_policy.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/pairing_v2.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/person_view_provider.dart';
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/sync/data/sync_config.dart';
import 'package:regalos/features/sync/data/sync_transport_v2.dart';

import '../helpers/memory_stores.dart';
import 'protected_harness.dart';

const _syncId = 'AAAAAAAAAAAAAAAAAAAAAA';

/// Un móvil con el común RG 4.
class V4Phone {
  V4Phone(this.phone, this.member, this.family);

  final FakePhone phone;
  final Phone member;
  final Family family;

  ProviderContainer get container => phone.container;
  FamilyController get controller =>
      container.read(familyControllerProvider.notifier);
  FamilyStore get store => container.read(familyStoreProvider);
  FamilyDoc get common => container.read(familyControllerProvider).value!.doc;
}

/// La lista de las pruebas con la protección de Nora publicada, un regalo
/// ordinario de Leo, una sorpresa para Leo y [surprisesForNora] sorpresas para
/// Nora.
FamilyDoc v4SampleDoc(FamilyDoc common, {int surprisesForNora = 0}) {
  final clock = HlcClock(node: 'aritz-phone', last: common.maxStamp);
  var doc = writePublishedPolicy(
    common,
    clock,
    'nora',
    const PolicyState(hideOwnGifts: true, rev: 1),
  );
  doc = doc
      .set(
        clock,
        Collections.gifts,
        'book',
        giftFields('leo', 'Libro')..['surprise'] = false,
      )
      .set(
        clock,
        Collections.surprises,
        'leo-secret',
        giftFields('leo', 'Bici'),
      );
  for (var i = 0; i < surprisesForNora; i++) {
    doc = doc.set(
      clock,
      Collections.surprises,
      'nora-secret$i',
      giftFields('nora', 'Regalo $i', plannedCents: 500),
    );
  }
  return doc;
}

/// Instala [member] con [doc] en formato 4 y espera su vista.
Future<V4Phone> installV4Phone(
  Family family,
  Phone member,
  FamilyDoc doc,
  FamilyKey familyKey,
  void Function(void Function()) addTearDown, {
  SyncV2Transport? transport,
}) async {
  final fake = FakePhone(
    extraOverrides: [
      if (transport != null)
        syncV2TransportProvider.overrideWithValue(transport),
    ],
  );
  addTearDown(fake.dispose);
  final p = V4Phone(fake, member, family);
  await fake.container.read(deviceKeysStoreProvider).restore(member.keys);
  await p.store.saveFamily(
    StoredFamily(
      identity: FamilyIdentity(
        listId: kListId,
        node: member.id,
        deviceName: member.self ?? 'Móvil',
        paired: true,
        selfRecipientId: member.self,
      ),
      key: familyKey,
      doc: doc,
    ),
  );
  await p.store.saveSyncV2(
    SyncIdentityV2(listId: kListId, deviceId: member.id, syncId: _syncId),
  );
  await p.store.saveRegistry(family.registry);
  await p.store.raiseCommonFormatFloor(kCommonEnvelopeV4Version);
  await fake.container.read(familyControllerProvider.future);
  fake.container.invalidate(personViewProvider);
  await fake.container.read(personViewProvider.future);
  return p;
}

/// Un documento de partida con el protocolo v2 anotado.
FamilyDoc v4BaseDoc() {
  final clock = HlcClock(node: 'aritz-phone');
  return commonWithPeople(clock).set(
    clock,
    Collections.meta,
    kProtocolRecordId,
    {kProtocolVersionField: kSyncProtocolV2},
  );
}
