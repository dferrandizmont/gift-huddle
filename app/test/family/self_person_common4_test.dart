import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/access_policy.dart';
import 'package:regalos/core/sync/device_registry.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/pairing_v2.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/family_providers.dart';
import 'package:regalos/features/family/application/person_view_provider.dart';
import 'package:regalos/features/family/application/self_recipient_provider.dart';
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/sync/application/sync_v2_engine.dart';
import 'package:regalos/features/sync/application/v2_health_provider.dart';

import '../helpers/memory_stores.dart';
import '../sync/protected_harness.dart';

class _ClosingDisk extends MemoryFileStore {
  bool failRegistry = false;

  @override
  Future<void> writeAtomic(String name, Uint8List bytes) async {
    if (failRegistry && name == 'family.registry') {
      failRegistry = false;
      throw StateError('cierre antes de guardar la ficha');
    }
    await super.writeAtomic(name, bytes);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakePhone phone;
  late _ClosingDisk disk;
  late Phone guest;
  late DeviceRegistry registry;

  setUp(() {
    disk = _ClosingDisk();
    phone = FakePhone(files: disk);
  });
  tearDown(() => phone.dispose());

  FamilyController controller() =>
      phone.container.read(familyControllerProvider.notifier);
  FamilyStore store() => phone.container.read(familyStoreProvider);
  Future<FamilyState> ready() =>
      phone.container.read(familyControllerProvider.future);
  Future<bool> canChoose() async {
    await phone.container.read(selfPersonSelectionProvider.future);
    return phone.container.read(canChooseSelfPersonProvider);
  }

  Future<bool> fixed() async {
    await phone.container.read(selfPersonSelectionProvider.future);
    return phone.container.read(selfPersonFixedProvider);
  }

  Future<FamilyDoc> install({
    String? assigned,
    String? localPerson,
    Set<String> history = const {},
    bool alone = false,
  }) async {
    final host = await Phone.create('aritz-phone', 'aritz', 1);
    guest = await Phone.create('nora-phone', assigned, 3);
    registry = await registryOf([if (!alone) host, guest]);
    final clock = HlcClock(node: host.id);
    var doc = commonWithPeople(clock).set(
      clock,
      Collections.meta,
      kProtocolRecordId,
      {kProtocolVersionField: kSyncProtocolV2},
    );
    for (final person in kPeople) {
      doc = doc.set(
        clock,
        Collections.gifts,
        person,
        giftFields(person, person),
      );
    }
    doc = doc.set(clock, Collections.wishes, 'wish-nora', {
      'recipientId': 'nora',
      'authorPersonId': 'nora',
      'authorDeviceId': 'nora-phone',
      'suggested': false,
      'title': 'Libro',
      'year': DateTime.now().year,
    });
    doc = writePublishedPolicy(
      doc,
      clock,
      'leo',
      const PolicyState(hideOwnGifts: false, rev: 1),
    );
    await store().saveFamily(
      StoredFamily(
        identity: FamilyIdentity(
          listId: kListId,
          node: guest.id,
          deviceName: 'Nora',
          paired: true,
          selfRecipientId: localPerson ?? assigned,
          formerSelf: history,
        ),
        key: await FamilyKey.generate(),
        doc: doc,
      ),
    );
    await phone.container.read(deviceKeysStoreProvider).restore(guest.keys);
    await store().saveSyncV2(
      SyncIdentityV2(
        listId: kListId,
        deviceId: guest.id,
        syncId: 'AAAAAAAAAAAAAAAAAAAAAA',
      ),
    );
    await store().saveRegistry(registry);
    await store().raiseCommonFormatFloor(kCommonEnvelopeV4Version);
    await ready();
    return doc;
  }

  Future<RegistryView> signedView({
    IdentityRules rules = IdentityRules.common4,
  }) async {
    final saved = (await store().load())!;
    final declarations = (await store().readRegistry(
      anchor: RegistryAnchor(
        deviceId: guest.id,
        signingKey: guest.keys.publicKeys.signing,
      ),
    ))!;
    return declarations.viewFor(
      me: guest.id,
      mySigningKey: guest.keys.publicKeys.signing,
      livePeople: livePeopleOf(saved.doc),
      rules: rules,
    );
  }

  test(
    'la familia local RG 4 crea una sola persona protegida y fija',
    () async {
      await controller().createFamily(deviceName: 'Nora');
      expect(await store().readSyncV2(), isNull);
      expect(await canChoose(), isTrue);
      await expectLater(
        controller().createSelfPerson('  '),
        throwsArgumentError,
      );
      final id = await controller().createSelfPerson(' Nora ');
      expect(await canChoose(), isFalse);
      expect(await fixed(), isTrue);
      final family = await ready();
      expect(family.identity!.selfRecipientId, id);
      expect(family.view.recipients.single.name, 'Nora');
      expect(publishedPolicy(family.doc, id)?.hideOwnGifts, isTrue);
      expect(
        await controller().changeSelfPerson(id),
        ChangeSelfPersonResult.unchanged,
      );
      await expectLater(
        controller().setSelfRecipient(null),
        throwsA(isA<SelfPersonFixedException>()),
      );
      await expectLater(
        controller().createSelfPerson('Leo'),
        throwsA(isA<SelfPersonFixedException>()),
      );
      phone.restart();
      expect((await ready()).identity!.selfRecipientId, id);
    },
  );

  test(
    'la vista RG 4 inicial de un móvil sin persona cierra los deseos',
    () async {
      await install();
      expect(phone.container.read(visibleWishesForProvider('nora')), isEmpty);
      await phone.container.read(personViewProvider.future);
      expect(phone.container.read(visibleWishesForProvider('nora')), isEmpty);

      await controller().changeSelfPerson('nora');
      await phone.container.read(personViewProvider.future);
      expect(
        phone.container
            .read(visibleWishesForProvider('nora'))
            .map((wish) => wish.id),
        ['wish-nora'],
      );
    },
  );

  test(
    'la vista autorizada reutiliza la primera proyección local grande',
    () async {
      final clock = HlcClock(node: 'nora-phone');
      var doc = commonWithPeople(clock);
      for (var i = 0; i < 300; i++) {
        doc = doc.set(
          clock,
          Collections.gifts,
          'gift-$i',
          giftFields('aritz', 'Libro'),
        );
      }
      await store().saveFamily(
        StoredFamily(
          identity: FamilyIdentity(
            listId: doc.listId,
            node: clock.node,
            deviceName: 'Nora',
            selfRecipientId: 'nora',
          ),
          key: await FamilyKey.generate(),
          doc: doc,
        ),
      );
      await store().raiseCommonFormatFloor(kCommonEnvelopeV4Version);
      final family = await ready();
      final initial = controller().initialLocalPersonView(family);
      expect(initial, isNotNull);
      expect(
        phone.container.read(familyFullViewProvider).allGifts,
        hasLength(300),
      );
      final verified = await controller().currentPersonView();
      expect(verified, same(initial));
    },
  );

  test('un cambio de estado comparte una vista entre lectores RG 4', () async {
    await install(assigned: 'nora');
    final container = phone.container;
    final before = (await container.read(personViewProvider.future)).snapshot!;
    expect(await controller().currentPersonView(), same(before.view));
    final previousDoc = (await ready()).doc;

    expect(await controller().setGiftStatus('leo', GiftStatus.bought), isTrue);
    final after = (await container.read(personViewProvider.future)).snapshot!;
    final changedDoc = (await ready()).doc;
    expect(changedDoc, isNot(same(previousDoc)));
    expect(after.view, isNot(same(before.view)));
    expect(await controller().currentPersonView(), same(after.view));

    final typed = after.view.toFamilyView();
    final projection = (await container.read(
      authorizedProjectionProvider.future,
    ))!;
    expect(projection.doc, same(after.view.viewDocument().doc));
    expect(projection.view, same(typed));
    expect(container.read(familyStateProvider)!.view, same(typed));
    final access = await container.read(giftRecipientAccessProvider.future);
    expect(
      access.map((entry) => entry.recipient),
      orderedEquals(typed.recipients.map(same)),
    );
    expect(
      typed.gifts.singleWhere((gift) => gift.id == 'leo').status,
      GiftStatus.bought,
    );

    expect(await controller().deleteGiftWithUndo('leo'), isTrue);
    final pending = (await controller().currentPersonView())!;
    expect((await ready()).doc, same(changedDoc));
    expect(pending, isNot(same(after.view)));
    expect(await controller().currentPersonView(), same(pending));
    expect(pending.giftRecord('leo'), isNull);
  });

  test('elegir persona con una vista a medias no deja la anterior', () async {
    await install();
    final before = (await controller().currentPersonView())!;
    expect(before.personId, isNull);

    final midway = controller().currentPersonView();
    final change = controller().setSelfRecipient('nora');
    final during = controller().currentPersonView();
    await change;
    await Future.wait([midway, during]);

    final after = (await controller().currentPersonView())!;
    expect((await ready()).identity!.selfRecipientId, 'nora');
    expect(after.ownPeople, contains('nora'));
    expect(after.giftRecord('nora'), isNull);
    final painted = (await phone.container.read(personViewProvider.future))
        .snapshot!;
    expect(painted.view.ownPeople, contains('nora'));
    expect(painted.view.giftRecord('nora'), isNull);
  });

  test('borrar todo con una vista a medias no deja la anterior', () async {
    await install(assigned: 'nora');
    expect(
      (await controller().currentPersonView())!.giftRecord('leo'),
      isNotNull,
    );

    final midway = controller().currentPersonView();
    final wipe = controller().resetLocalData();
    await wipe;
    await midway;

    expect(await controller().currentPersonView(), isNull);
    expect(phone.container.read(familyFullViewProvider).allGifts, isEmpty);
  });

  test('una baja confirmada por el servicio descarta la vista RG 4', () async {
    await install(assigned: 'nora');
    final doc = (await ready()).doc;
    final before = (await controller().currentPersonView())!;
    expect(before.giftRecord('leo'), isNotNull);
    expect(before.hasApprovedIdentity, isTrue);
    await store().saveSyncV2State(
      V2SyncState(health: V2Health(revokedByOthers: true)).toJson(),
    );

    final after = (await controller().currentPersonView())!;
    expect((await ready()).doc, same(doc));
    expect((await signedView()).selfApproved, isTrue);
    expect(after, isNot(same(before)));
    expect(after.hasApprovedIdentity, isFalse);
    expect(after.canWrite, isFalse);
    expect(after.giftRecord('leo'), isNull);
  });

  test(
    'la primera ficha RG 4 conserva el material heredado y el historial',
    () async {
      await install(history: {'leo'});
      final key = SurpriseKey(
        personId: 'nora',
        epoch: 1,
        bytes: List<int>.filled(32, 42),
        audience: [guest.id],
      );
      final keys = phone.container.read(deviceKeysStoreProvider);
      await keys.saveKeyring(kListId, SurpriseKeyring([key]));
      final scope = scopeWith(HlcClock(node: guest.id), ['Regalo']);
      await store().saveScope('nora', scope);
      for (final person in ['nora', 'leo']) {
        final overflow = FamilyDoc.empty(kListId).set(
          HlcClock(node: guest.id),
          Collections.gifts,
          'overflow-$person',
          giftFields(person, 'Regalo'),
        );
        await store().replaceOverflow(
          person,
          overflow.recordsIn(Collections.gifts).toList(),
        );
      }
      const acknowledgements = {'nora/slot': 'recibido'};
      await store().saveSyncV2State({'ps': acknowledgements});

      expect(phone.container.read(familyFullViewProvider).allGifts, isEmpty);
      await phone.container.read(personViewProvider.future);
      expect(phone.container.read(familyFullViewProvider).allGifts, isEmpty);
      expect(await canChoose(), isTrue);

      expect(
        await controller().changeSelfPerson('nora'),
        ChangeSelfPersonResult.accepted,
      );
      expect(
        await controller().changeSelfPerson('nora'),
        ChangeSelfPersonResult.unchanged,
      );
      await expectLater(
        controller().changeSelfPerson('leo'),
        throwsA(isA<SelfPersonFixedException>()),
      );
      final view = await signedView();
      expect(view.selfApproved, isTrue);
      expect(view.myPerson, 'nora');
      expect(
        view.registry.records.where((record) => record.deviceId == guest.id),
        hasLength(2),
      );
      expect(
        (await signedView(rules: IdentityRules.legacy)).selfApproved,
        isFalse,
      );
      expect((await keys.readKeyring(kListId)).people, contains('nora'));
      expect((await store().readScope('nora'))!.sameContents(scope), isTrue);
      expect((await store().readSyncV2State() as Map)['ps'], acknowledgements);
      await phone.container.read(personViewProvider.future);
      expect(phone.container.read(ownHiddenPeopleProvider), {'nora', 'leo'});
      expect(
        phone.container
            .read(familyFullViewProvider)
            .allGifts
            .map((gift) => gift.id),
        ['aritz'],
      );
      expect(
        (await phone.container.read(pendingProtectedGiftsProvider.future))
            .gifts,
        isEmpty,
      );
      expect(
        (await store().readPendingOverflow()).keys,
        containsAll(['nora', 'leo']),
      );
    },
  );

  test(
    'un cierre antes de guardar la ficha recupera la misma persona nueva',
    () async {
      await install();
      disk.failRegistry = true;
      await expectLater(
        controller().createSelfPerson('Nora'),
        throwsStateError,
      );
      final id = await store().readSelfRecipient();
      expect(id, isNotNull);
      phone.restart();
      final family = await ready();
      expect(family.identity!.selfRecipientId, id);
      expect(family.view.recipients, hasLength(4));
      expect(family.doc.record(Collections.recipients, id!)?['name'], 'Nora');
      expect(publishedPolicy(family.doc, id)?.hideOwnGifts, isTrue);
      expect((await signedView()).myPerson, id);
      expect(await fixed(), isTrue);
    },
  );

  test('manda la ficha firmada con una copia local anterior', () async {
    await install(assigned: 'nora', localPerson: 'leo');
    expect(await canChoose(), isFalse);
    expect(await fixed(), isTrue);
    await expectLater(
      controller().changeSelfPerson('leo'),
      throwsA(isA<SelfPersonFixedException>()),
    );
    expect(
      await controller().changeSelfPerson('nora'),
      ChangeSelfPersonResult.unchanged,
    );
    expect((await ready()).identity!.formerSelf, {'leo'});
    expect(await store().readSelfRecipient(), 'nora');
    expect((await signedView()).registry.records, hasLength(2));
    final before = (await ready()).doc;
    await controller().mergeRemote(
      before.delete(
        HlcClock(node: 'aritz-phone', last: before.maxStamp),
        Collections.recipients,
        'nora',
      ),
      fromNode: 'aritz-phone',
    );
    expect(await fixed(), isTrue);
    expect(await canChoose(), isFalse);
    expect(phone.container.read(selfRecipientIdProvider), isNull);
    expect(await store().readSelfRecipient(), 'nora');
  });

  test(
    'el móvil RG 4 puede activar su protección sin un confirmador',
    () async {
      await install(assigned: 'nora', alone: true);
      final access = await phone.container.read(
        giftRecipientAccessProvider.future,
      );
      expect(
        access.singleWhere((a) => a.recipient.id == 'nora').canRequest,
        isTrue,
      );
      await controller().requestProtection('nora');
      final family = await ready();
      expect(publishedPolicy(family.doc, 'nora')?.hideOwnGifts, isTrue);
      expect(
        family.doc.record(Collections.surprises, 'nora')?.isDeleted,
        isFalse,
      );
    },
  );

  test(
    'la salud previa al cambio pierde la pausa y conserva los bloqueos',
    () async {
      await install();
      await store().saveSyncV2State({
        'health': {
          'commonPendingWriter': guest.id,
          'commonBlocked': true,
          'commonBlockedWriter': 'aritz-phone',
          'commonUnshared': true,
          'sharedOwnStamp': 'marca',
          'commonKeyringFull': true,
          'retainedCommons': 2,
          'unbacked': ['leo-phone'],
        },
      });
      final health = await phone.container.read(v2HealthProvider.future);
      expect(health.pendingSelfPerson, isNull);
      expect(health.commonPendingWriter, isNull);
      expect(health.pausedFromPerson, isNull);
      expect(health.pausedToPerson, isNull);
      expect(health.commonBlocked, isTrue);
      expect(health.commonBlockedWriter, 'aritz-phone');
      expect(health.commonUnshared, isTrue);
      expect(health.sharedOwnStamp, 'marca');
      expect(health.commonKeyringFull, isTrue);
      expect(health.retainedCommons, 2);
      expect(health.unbackedCredentials, {'leo-phone'});
    },
  );
}
