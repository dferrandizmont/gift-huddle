// 1.0.6 (ADR 0009): los casos que pidió la revisión de seguridad de la revisión
// (M2, M3, B1, recogida transitiva, dos móviles a la vez y 412).
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/access_policy.dart';
import 'package:regalos/core/sync/device_registry.dart';
import 'package:regalos/core/sync/envelope.dart' show seal;
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/key_bundle.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/protected_envelope.dart';
import 'package:regalos/core/sync/wish.dart';
import 'package:regalos/core/sync/wish_plan.dart';
import 'package:regalos/core/sync/protected_doc.dart' show openScope;
import 'package:regalos/features/sync/data/sync_transport.dart';
import 'package:regalos/features/sync/data/sync_transport_v2.dart';
import 'package:regalos/features/web_device/application/pending_queue.dart';
import 'package:regalos/features/web_device/application/web_sync_engine.dart';

import '../sync/v2_harness.dart';
import 'web_engine_support.dart';
import 'web_secrets_test.dart' show noraKey, protectNora;

/// Un segundo móvil de Aritz (la tableta), en la familia y avalando también
/// la web.
Future<MemoryV2Phone> aritzTablet(WebHarness h) async {
  final tablet = await MemoryV2Phone.create(
    'aritz-tablet',
    'aritz',
    8,
    familyKey: h.phone.familyKey,
  );
  tablet.doc = h.phone.doc;
  await vouchAll([h.phone, tablet]);
  final web = h.engine.auth.deviceId;
  final record = tablet.reg.records.firstWhere((r) => r.deviceId == web);
  tablet.reg = await tablet.reg.withVouch(
    await Vouch.create(keys: tablet.keys, voucher: tablet.record, record: record),
  );
  h.worker.addCredentialForTesting(
    kV2Sync,
    'aritz-tablet',
    tablet.keys.serviceCredential,
  );
  await tablet.engine(h.client).sync();
  await h.phone.engine(h.client).sync();
  await tablet.engine(h.client).sync();
  return tablet;
}

/// La web cambia [fields] del regalo [id].
Future<void> webSet(
  WebHarness h,
  String collection,
  String id,
  Map<String, Object?> fields,
) async {
  final before = h.engine.candidate!;
  await h.engine.save(
    before,
    before.set(
      HlcClock(node: h.engine.auth.deviceId, last: before.maxStamp),
      collection,
      id,
      fields,
    ),
  );
}

Future<WebHarness> ready() async {
  final h = WebHarness(webPerson: 'aritz');
  addTearDown(h.close);
  await h.setup();
  await protectNora(h);
  return h;
}

Future<void> publishLegacySlot(
  WebHarness h,
  SealedSlot slot, {
  MemoryV2Phone? writer,
  List<KeyBundle> packages = const [],
}) async {
  final phone = writer ?? h.phone;
  final result = await h.client.putList(
    phone.auth,
    version: h.worker.versionOf(kV2Sync)!,
    body: V2SnapshotUpload(
      common: await seal(
        doc: h.phone.doc.toJson(),
        listId: kV2List,
        fromNode: phone.identity.deviceId,
        at: '2026-11-13T12:00:00Z',
        key: h.phone.familyKey,
      ),
      registry: h.phone.reg.toJson(),
      keyPackages: packages.map((p) => p.toJson()).toList(),
      slots: [
        V2SlotChange(
          personId: slot.header.personId,
          deviceId: slot.header.writer,
          data: slot.bytes,
        ),
      ],
    ),
  );
  expect(result, isA<V2WriteOk>());
}

void main() {
  const off = PolicyState(hideOwnGifts: false, rev: 2);

  for (final (webPerson, otherPerson, hasWrongKey) in [
    ('aritz', 'leo', false),
    ('leo', 'aritz', false),
    ('aritz', 'leo', true),
  ]) {
    test(
      'C1: manifest protects late gifts with no opened scope ($webPerson, wrong key: $hasWrongKey)',
      () async {
        final h = WebHarness(webPerson: webPerson);
        addTearDown(h.close);
        await h.setup();
        expect(
          h.engine.candidate!.record(Collections.gifts, 'gift'),
          isNotNull,
        );
        h.phone
          ..addGift('late', 'nora', 'Libro')
          ..addGift('own', webPerson, 'Cometa')
          ..addGift('other', otherPerson, 'Puzle');
        final writer = h.phone.identity.deviceId;
        final slot = await SealedSlot.seal(
          writerKeys: h.phone.keys,
          writer: writer,
          revision: 1,
          key: noraKey([writer]),
          policy: off,
          doc: FamilyDoc.empty(kV2List),
        );
        await publishLegacySlot(
          h,
          slot,
          packages: [
            if (hasWrongKey)
              await KeyBundle.sealSurpriseKeyForOwnWeb(
                sender: h.phone.keys,
                view: await h.phone.view(),
                toDevice: h.engine.auth.deviceId,
                key: SurpriseKey(
                  personId: 'nora',
                  epoch: 1,
                  bytes: List.filled(32, 43),
                  audience: [writer],
                ),
              ),
          ],
        );
        await h.engine.sync();

        expect(h.engine.secrets.view != null, webPerson == 'aritz');
        expect(h.engine.secretsOpen, isFalse);
        expect(
          h.engine.secrets.keyring.people,
          hasWrongKey ? {'nora'} : isEmpty,
        );
        expect(h.engine.secrets.slots.people, hasWrongKey ? {'nora'} : isEmpty);
        final visible = h.engine.candidate!;
        expect(visible.record(Collections.gifts, 'gift'), isNull);
        expect(visible.record(Collections.gifts, 'late'), isNull);
        expect(visible.record(Collections.gifts, 'own'), isNull);
        expect(visible.record(Collections.gifts, 'other')?['title'], 'Puzle');
        expect(
          (await h.remote()).record(Collections.gifts, 'late')?['title'],
          'Libro',
        );
      },
    );
  }

  test(
    'C1: readable deactivation restores public gifts and keeps tombstones',
    () async {
      final h = WebHarness(webPerson: 'aritz');
      addTearDown(h.close);
      await h.setup();
      final phone = h.phone;
      final writer = phone.identity.deviceId;
      final key = noraKey([writer]);
      final package = await KeyBundle.sealSurpriseKeyForOwnWeb(
        sender: phone.keys,
        view: await phone.view(),
        toDevice: h.engine.auth.deviceId,
        key: key,
      );
      const on = PolicyState(hideOwnGifts: true, rev: 1);
      phone
        ..addGift('late', 'nora', 'Libro')
        ..addGift('deleted', 'nora', 'Cometa');
      phone.doc = writePublishedPolicy(phone.doc, phone.clock, 'nora', on);
      final scope = FamilyDoc.empty(kV2List)
          .set(phone.clock, Collections.gifts, 'secret', {
            'recipientId': 'nora',
            'title': 'Patinete',
            'status': 'idea',
            'year': 2026,
          });
      await publishLegacySlot(
        h,
        await SealedSlot.seal(
          writerKeys: phone.keys,
          writer: writer,
          revision: 1,
          key: key,
          policy: on,
          doc: scope,
        ),
        packages: [package],
      );
      await h.engine.sync();
      expect(h.engine.candidate!.record(Collections.gifts, 'late'), isNull);
      expect(
        h.engine.candidate!.record(Collections.gifts, 'secret')?['title'],
        'Patinete',
      );

      phone.doc = writePublishedPolicy(
        phone.doc,
        phone.clock,
        'nora',
        off,
      ).delete(phone.clock, Collections.gifts, 'deleted');
      final disabled = await SealedSlot.seal(
        writerKeys: phone.keys,
        writer: writer,
        revision: 2,
        key: key,
        policy: off,
        doc: scope.delete(phone.clock, Collections.gifts, 'secret'),
      );
      await publishLegacySlot(h, disabled, packages: [package]);
      await h.engine.sync();
      expect(h.engine.secrets.openedPeople, {'nora'});
      expect(
        h.engine.candidate!.record(Collections.gifts, 'late')?['title'],
        'Libro',
      );
      expect(
        h.engine.candidate!.record(Collections.gifts, 'deleted')?.isDeleted,
        isTrue,
      );
      expect(
        h.engine.candidate!.record(Collections.gifts, 'secret')?.isDeleted,
        isTrue,
      );

      phone.doc = phone.doc.set(phone.clock, Collections.policies, 'nora', {
        kPolicyRevField: 'invalid',
      });
      await publishLegacySlot(h, disabled, packages: [package]);
      await h.engine.sync();
      expect(h.engine.secrets.opened['nora']?.authenticatedPolicy, off);
      expect(h.engine.candidate!.record(Collections.gifts, 'late'), isNull);
      expect(
        h.engine.candidate!.record(Collections.gifts, 'deleted')?.isDeleted,
        isTrue,
      );
      expect(
        (await h.remote()).record(Collections.gifts, 'late')?['title'],
        'Libro',
      );
    },
  );

  test('C1: a partial reader requires verified coverage before showing public gifts', () async {
    final h = WebHarness(webPerson: 'aritz');
    addTearDown(h.close);
    await h.setup();
    final phone = h.phone;
    final tablet = await aritzTablet(h);
    final writer = phone.identity.deviceId;
    final otherWriter = tablet.identity.deviceId;
    final key = noraKey([writer]);
    final otherKey = SurpriseKey(
      personId: 'nora',
      epoch: 1,
      bytes: List.filled(32, 43),
      audience: [otherWriter],
    );
    final package = await KeyBundle.sealSurpriseKeyForOwnWeb(
      sender: phone.keys,
      view: await phone.view(),
      toDevice: h.engine.auth.deviceId,
      key: key,
    );
    final privateGift = FamilyDoc.empty(kV2List)
        .set(phone.clock, Collections.gifts, 'secret', {
          'recipientId': 'nora',
          'title': 'Patinete',
          'status': 'idea',
          'year': 2026,
        });
    final old = await SealedSlot.seal(
      writerKeys: tablet.keys,
      writer: otherWriter,
      revision: 1,
      key: otherKey,
      policy: off,
      doc: FamilyDoc.empty(kV2List),
    );
    Future<SealedSlot> sealReadable(
      int revision, {
      Map<String, SlotVersion> seen = const {},
    }) => SealedSlot.seal(
      writerKeys: phone.keys,
      writer: writer,
      revision: revision,
      key: key,
      policy: off,
      doc: privateGift,
      seen: seen,
    );
    final readable = await sealReadable(1);
    await publishLegacySlot(h, readable, packages: [package]);
    await publishLegacySlot(h, old, writer: tablet, packages: [package]);
    await h.engine.sync();
    expect(h.engine.secrets.opened['nora']?.unreadableWriters, [otherWriter]);
    expect(h.engine.candidate!.record(Collections.gifts, 'gift'), isNull);
    expect(
      h.engine.candidate!.record(Collections.gifts, 'secret')?['title'],
      'Patinete',
    );

    await publishLegacySlot(
      h,
      await sealReadable(2, seen: {otherWriter: old.header.version}),
      packages: [package],
    );
    await h.engine.sync();
    expect(h.engine.secrets.opened['nora']?.coveredWriters, [otherWriter]);
    expect(h.engine.secrets.opened['nora']?.unreadableWriters, isEmpty);
    expect(
      h.engine.candidate!.record(Collections.gifts, 'gift')?['title'],
      'Bufanda',
    );

    final invalid = await SealedSlot.seal(
      writerKeys: phone.keys,
      writer: otherWriter,
      revision: 2,
      key: otherKey,
      policy: off,
      doc: FamilyDoc.empty(kV2List),
    );
    await publishLegacySlot(h, invalid, writer: tablet, packages: [package]);
    await h.engine.sync();
    expect(h.engine.secrets.opened['nora']?.unreadableWriters, isEmpty);
    expect(h.engine.secrets.unverifiedSlotPeople, {'nora'});
    expect(h.engine.candidate!.record(Collections.gifts, 'gift'), isNull);
    expect(
      h.engine.candidate!.record(Collections.gifts, 'secret')?['title'],
      'Patinete',
    );
  });

  test('a failed slot download leaves the previous snapshot intact', () async {
    final h = await ready();
    final engine = WebSyncEngine(
      transport: SyncV2Client(
        base: h.client.base,
        sendRequest: (method, uri, {body, headers = const {}}) {
          if (method == 'GET' && uri.path.contains('/slots/')) {
            throw const SyncTransportException(SyncFailure.network, 'cut');
          }
          return h.worker.send(method, uri, body: body, headers: headers);
        },
      ),
      vault: h.vault,
      queue: h.queue,
      commonV2Ready: false,
    );
    addTearDown(engine.stop);
    final previous = (h.vault.opened.data['snapshot'] as Map)['version'];
    await expectLater(engine.sync(), throwsA(isA<SyncTransportException>()));
    expect(engine.version, 0);
    expect((h.vault.opened.data['snapshot'] as Map)['version'], previous);
  });

  test('recogida transitiva: la tableta de Aritz no vuelve a recoger lo que '
      'ya recogió el móvil', () async {
    final h = await ready();
    final web = h.engine.auth.deviceId;
    final tablet = await aritzTablet(h);
    expect((await tablet.view()).ownWebs().map((w) => w.deviceId), [web]);
    await h.engine.sync();
    final before = h.engine.candidate!;
    await h.engine.save(
      before,
      before.delete(
        HlcClock(node: web, last: before.maxStamp),
        Collections.gifts,
        's1',
      ),
    );
    await h.engine.sync();
    await h.phone.engine(h.client).sync();
    expect(h.phone.state.webTombstoneCount, 1);
    await tablet.engine(h.client).sync();
    // La tableta sube su marca desde `s[web]` del móvil y no recoge nada.
    expect(
      tablet.state.webInboxFloors['nora/$web'],
      h.phone.state.webInboxFloors['nora/$web'],
    );
    expect(tablet.state.webTombstoneCount, 0);
    // Y ve el borrado por el slot del móvil.
    final opened = await openScope(
      personId: 'nora',
      slots: tablet.slotSet,
      keyring: tablet.keyring,
      view: await tablet.view(),
    );
    expect(opened!.doc.record(Collections.gifts, 's1')!.isDeleted, isTrue);
  });

  test('dos móviles de Aritz recogen a la vez y acaban igual', () async {
    final h = await ready();
    final tablet = await aritzTablet(h);
    await h.engine.sync();
    await webSet(h, Collections.gifts, 's1', {'status': 'bought'});
    await h.engine.sync();
    await Future.wait([
      h.phone.engine(h.client).sync(),
      tablet.engine(h.client).sync(),
    ]);
    await h.phone.engine(h.client).sync();
    await tablet.engine(h.client).sync();
    final a = h.phone.scopes['nora']!.record(Collections.gifts, 's1')!;
    final b = tablet.scopes['nora']!.record(Collections.gifts, 's1')!;
    expect(a['status'], 'bought');
    expect(b.fields, a.fields);
    await h.engine.sync();
    expect(await h.queue.entries(), isEmpty);
  });

  test('B-2: la recogida transitiva copia también el rechazo: la tableta '
      'que lee el slot del móvil declara el mismo «x»', () async {
    final h = await ready();
    final tablet = await aritzTablet(h);
    final web = h.engine.auth.deviceId;
    await h.engine.sync();
    // An edit with a stamp a month ahead: the phone rejects the inbox whole.
    final before = h.engine.candidate!;
    final far = DateTime.now().millisecondsSinceEpoch + 40 * 86400000;
    await h.engine.save(
      before,
      before.set(
        HlcClock(node: web, last: Hlc(millis: far, counter: 0, node: web)),
        Collections.gifts,
        's1',
        {'status': 'bought'},
      ),
    );
    await h.engine.sync();
    await h.phone.engine(h.client).sync();
    expect(h.phone.state.webInboxRejected.keys, ['nora/$web']);
    expect(tablet.state.webInboxRejected, isEmpty);
    // The tablet reads the phone's slot (`s[web]` and `x[web]`): it does not
    // collect the inbox itself, and still carries the rejection.
    await tablet.engine(h.client).sync();
    expect(tablet.state.webInboxFloors['nora/$web'], isNotNull);
    expect(tablet.state.webInboxRejected, h.phone.state.webInboxRejected);
    expect(
      tablet.scopes['nora']!.record(Collections.gifts, 's1')?['status'],
      isNot('bought'),
    );
  });

  test('B1: sin estado, el móvil no vuelve a recoger un buzón que ya declaró',
      () async {
    final h = await ready();
    await h.engine.sync();
    await webSet(h, Collections.gifts, 'g9', {
      'recipientId': 'nora',
      'title': 'Tren',
      'status': 'idea',
      'year': 2026,
    });
    await h.engine.sync();
    await h.phone.engine(h.client).sync();
    expect(h.phone.scopes['nora']!.record(Collections.gifts, 'g9'), isNotNull);
    h.phone.scopes['nora'] = h.phone.scopes['nora']!.delete(
      h.phone.clock,
      Collections.gifts,
      'g9',
    );
    for (var i = 0; i < 2; i++) {
      h.phone.state = h.phone.state.copyWith(deferred: {'nora'});
      await h.phone.engine(h.client).sync();
    }
    expect(h.phone.scopes['nora']!.record(Collections.gifts, 'g9'), isNull);
    // Se pierde todo lo del buzón en el estado (una copia restaurada).
    h.phone.state = h.phone.state.copyWith(
      webInboxFloors: const {},
      webInboxDone: const {},
      webInboxWait: const {},
      deferred: {'nora'},
    );
    await h.phone.engine(h.client).sync();
    expect(h.phone.scopes['nora']!.record(Collections.gifts, 'g9'), isNull);
  });

  test('412 al subir el buzón: la web vuelve a leer y lo sube', () async {
    final h = await ready();
    final web = h.engine.auth.deviceId;
    await h.engine.sync();
    await webSet(h, Collections.gifts, 's1', {'status': 'bought'});
    var moved = false;
    h.worker.beforePut = (_) async {
      final s = (await h.client.getList(h.phone.auth) as V2GetOk).snapshot;
      await h.client.putCommon(
        h.phone.auth,
        version: s.version,
        common: s.common,
      );
      moved = true;
    };
    await h.engine.sync();
    expect(moved, isTrue);
    expect(h.worker.slotVersions(kV2Sync).keys, contains('nora/$web'));
    expect(h.worker.calls['PUT slot'], greaterThanOrEqualTo(2));
    await h.phone.engine(h.client).sync();
    expect(
      h.phone.scopes['nora']!.record(Collections.gifts, 's1')!['status'],
      'bought',
    );
  });

  test('M3: si el Worker rechaza el buzón, lo público se publica igual',
      () async {
    final h = await ready();
    await h.engine.sync();
    await webSet(h, Collections.gifts, 's1', {'status': 'bought'});
    await webSet(h, Collections.recipients, 'leo', {'name': 'Leo Bis'});
    h.worker.refuseWebSlot = 413;
    await h.engine.sync();
    expect(
      (await h.remote()).record(Collections.recipients, 'leo')!['name'],
      'Leo Bis',
    );
    expect(h.engine.heldInboxPeople, {'nora'});
    expect(h.engine.pendingSecretGiftIds, {'s1'});
  });

  test('M2: dos candidatas de Nora con la misma audiencia llegan las dos a '
      'la web', () async {
    final h = await ready();
    final web = h.engine.auth.deviceId;
    final second = SurpriseKey(
      personId: 'nora',
      epoch: 1,
      bytes: List<int>.filled(32, 43),
      audience: const ['aritz-phone'],
    );
    await h.phone.updateKeyring((k) => k.withKey(second, registryEpoch: 1));
    await h.phone.engine(h.client).sync();
    final snap = (await h.client.getList(h.phone.auth) as V2GetOk).snapshot;
    final toWeb = [
      for (final p in snap.keyPackages)
        if (p['to'] == web && p['s'] == KeyScope.surprise('nora')) p,
    ];
    expect(toWeb, hasLength(2));
    await h.engine.sync();
    expect(h.engine.secrets.keyring.keys, hasLength(2));
    expect(h.engine.secrets.openedPeople, {'nora'});
  });

  test('M1 (revisión final): si el móvil que conectó la web cambia de '
      'persona, la web oculta la de antes y la nueva', () async {
    final h = await ready();
    await h.engine.sync();
    expect(h.engine.phonePeople, {'aritz'});
    h.phone.reg = (await changePerson(
      registry: h.phone.reg,
      view: await h.phone.view(),
      myKeys: h.phone.keys,
      personId: 'leo',
    )).registry;
    await h.phone.engine(h.client).sync();
    await h.engine.sync();
    expect(h.engine.phonePeople, {'aritz', 'leo'});
    expect(h.engine.screenHiddenPeople, containsAll(['aritz', 'leo']));
    // Sin su móvil de la persona aprobado, la web suelta las claves.
    expect(h.engine.secretsOpen, isFalse);
  });

  test('ADR 0010: dos móviles de Aritz recogen a la vez el plan de la web y '
      'acaban igual, sin duplicarlo', () async {
    final h = await ready();
    final tablet = await aritzTablet(h);
    h.phone.doc = h.phone.doc.set(h.phone.clock, Collections.wishes, 'w1', {
      'recipientId': 'nora',
      'authorPersonId': 'nora',
      'suggested': false,
      'title': 'Patinete',
      'year': 2026,
    });
    await h.phone.engine(h.client).sync();
    await h.engine.sync();
    final claim = await h.engine.claimWish('w1');
    expect(claim.ok, isTrue);
    await h.engine.sync();
    await Future.wait([
      h.phone.engine(h.client).sync(),
      tablet.engine(h.client).sync(),
    ]);
    await h.phone.engine(h.client).sync();
    await tablet.engine(h.client).sync();
    final a = h.phone.scopes['nora']!;
    // La tableta ve el plan por el slot del móvil (no republica si no hay nada que decir).
    final b = (await openScope(
      personId: 'nora',
      slots: tablet.slotSet,
      keyring: tablet.keyring,
      view: await tablet.view(),
    ))!
        .doc;
    expect(a.livePlans.map((p) => p.planId), [claim.planId]);
    expect(b.livePlans.map((p) => p.planId), [claim.planId]);
    expect(
      b.record(ScopeCollections.wishPlans, claim.planId!)!.fields,
      a.record(ScopeCollections.wishPlans, claim.planId!)!.fields,
    );
    await h.engine.sync();
    expect(await h.queue.entries(), isEmpty);
  });

  test('ADR 0010, M3: si el Worker rechaza el buzón, el deseo propio se '
      'publica igual y el plan espera', () async {
    final h = await ready();
    h.phone.doc = h.phone.doc.set(h.phone.clock, Collections.wishes, 'w1', {
      'recipientId': 'nora',
      'authorPersonId': 'nora',
      'suggested': false,
      'title': 'Patinete',
      'year': 2026,
    });
    await h.phone.engine(h.client).sync();
    await h.engine.sync();
    final mine = await h.engine.createOwnWish(
      const VisibleWishPatch(title: 'Libro', year: 2026),
    );
    expect(mine.ok, isTrue);
    final claim = await h.engine.claimWish('w1');
    expect(claim.ok, isTrue);
    h.worker.refuseWebSlot = 413;
    await h.engine.sync();
    final wish = (await h.remote()).record(Collections.wishes, mine.wishId!)!;
    expect(wish['authorPersonId'], 'aritz');
    expect((await h.remote()).canonicalJson(), isNot(contains(claim.planId!)));
    expect(h.engine.heldInboxPeople, {'nora'});
    expect(h.engine.pendingPlanIds, {claim.planId});
    expect(
      (await h.queue.entries()).where((e) => e.kind == PendingKind.privateScope),
      hasLength(1),
    );
  });
}
