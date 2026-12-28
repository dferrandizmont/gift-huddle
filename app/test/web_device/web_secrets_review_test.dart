// 1.0.6 (ADR 0009): los casos que pidió la revisión de seguridad de la revisión
// (M2, M3, B1, recogida transitiva, dos móviles a la vez y 412).
import 'dart:io' show HttpDate;

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/access_policy.dart';
import 'package:regalos/core/sync/device_keys.dart';
import 'package:regalos/core/sync/device_registry.dart';
import 'package:regalos/core/sync/envelope.dart' show encodeBase64Url, seal;
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/key_bundle.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/protected_envelope.dart';
import 'package:regalos/core/sync/wish.dart';
import 'package:regalos/core/sync/wish_plan.dart';
import 'package:regalos/core/sync/protected_doc.dart' show openScope;
import 'package:regalos/features/sync/data/http_sync_clock.dart';
import 'package:regalos/features/sync/data/sync_transport.dart';
import 'package:regalos/features/sync/data/sync_transport_common.dart';
import 'package:regalos/features/sync/data/sync_transport_v2.dart';
import 'package:regalos/features/web_device/application/pending_queue.dart';
import 'package:regalos/features/web_device/application/web_sync_engine.dart';

import '../sync/v2_harness.dart';
import 'web_engine_support.dart';
import 'web_secrets_test.dart' show noraKey, protectNora;

/// Simulates an inbox accepted by the Worker from a web build before the
/// upload guard. The revision is current, but the gift's field is dated ahead.
Future<void> plantLegacyFutureInbox(WebHarness h, {int? revision}) async {
  final web = h.engine.auth;
  final snapshot = (await h.client.getList(h.phone.auth) as V2GetOk).snapshot;
  final stored = await h.client.getSlot(
    web,
    version: snapshot.version,
    personId: 'nora',
    deviceId: web.deviceId,
  ) as V2SlotOk;
  final slot = SealedSlot.parse(stored.data);
  final keys = await DeviceKeys.fromJson(
    (h.vault.opened.data['deviceKeys'] as Map).cast<String, Object?>(),
  );
  final key = h.engine.secrets.keyring.keyFor(
    'nora',
    slot.header.epoch,
    slot.header.kid,
  )!;
  final opened = await slot.open(
    key: key,
    signingKey: keys.publicKeys.signing,
    expectedListId: h.engine.listId,
  );
  final far = DateTime.now().add(const Duration(days: 40));
  final future = HlcClock(
    node: web.deviceId,
    last: Hlc(
      millis: far.millisecondsSinceEpoch,
      counter: 0,
      node: web.deviceId,
    ),
  );
  final legacy = await SealedSlot.seal(
    writerKeys: keys,
    writer: web.deviceId,
    revision: revision ?? slot.header.revision,
    key: key,
    policy: slot.header.policy,
    doc: revision == null
        ? opened.doc.set(future, Collections.gifts, 's1', {'status': 'bought'})
        : opened.doc,
  );
  h.worker.plantRawSlotForTesting(
    kV2Sync,
    'nora',
    web.deviceId,
    encodeBase64Url(legacy.bytes),
  );
}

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
  WebSyncEngine webWithDate(
    WebHarness h,
    DateTime Function() wall,
    DateTime Function() server, {
    bool Function()? loseSlotResponse,
    Duration Function()? monotonicNow,
  }) {
    final client = SyncV2Client(
      base: Uri.parse('https://sync.test'),
      serverClock: HttpSyncClock(wallNow: wall, elapsed: () => Duration.zero),
      sendRequest: (method, uri, {body, headers = const {}}) async {
        final response = await h.worker.send(
          method,
          uri,
          body: body,
          headers: headers,
        );
        if (method == 'PUT' &&
            uri.path.contains('/slots/') &&
            response.status >= 200 &&
            response.status < 300 &&
            loseSlotResponse?.call() == true) {
          throw const SyncTransportException(
            SyncFailure.network,
            'response lost',
          );
        }
        return SyncResponse(response.status, {
          ...response.headers,
          'date': HttpDate.format(server()),
        }, response.body);
      },
    );
    final engine = WebSyncEngine(
      transport: client,
      vault: h.vault,
      queue: h.queue,
      commonV2Ready: h.commonV2Ready,
      now: wall,
      uploadNow: wall,
      monotonicNow: monotonicNow,
    );
    addTearDown(engine.stop);
    return engine;
  }

  for (final phoneLater in [false, true]) {
    test(
      'held inbox edits and own wishes merge by edit time (phone later: $phoneLater)',
      () async {
        final h = await ready();
        final phone = h.phone;
        final truth = DateTime.now().add(const Duration(seconds: 10));
        const wishId = 'clock-wish';
        final firstTime = phoneLater
            ? truth.add(const Duration(minutes: 5))
            : truth;
        void phoneEdit(DateTime time, String title, {bool seed = false}) {
          withClock(Clock.fixed(time), () {
            final scope = phone.scopes['nora']!;
            phone.scopes['nora'] = scope.set(
              HlcClock(node: phone.identity.deviceId, last: scope.maxStamp),
              Collections.gifts,
              's1',
              {'title': title, if (seed) 'status': 'idea'},
            );
            phone.doc = phone.doc.set(
              HlcClock(node: phone.identity.deviceId, last: phone.doc.maxStamp),
              Collections.wishes,
              wishId,
              {
                if (seed) ...{
                  'recipientId': 'aritz',
                  'authorPersonId': 'aritz',
                  'suggested': false,
                  'year': 2026,
                },
                'title': title,
              },
            );
          });
        }

        phoneEdit(firstTime, 'Libro', seed: true);
        await phone.engine(h.client).sync();
        final phoneTime = truth.add(const Duration(seconds: 15));
        var server = truth.add(Duration(seconds: phoneLater ? 10 : 20));
        var wall = server.add(const Duration(days: 3));
        var elapsed = Duration.zero;
        final engine = webWithDate(
          h,
          () => wall,
          () => server,
          monotonicNow: () => elapsed,
        );
        await engine.sync();
        final before = engine.candidate!;
        expect(before.record(Collections.gifts, 's1')?['title'], 'Libro');
        await withClock(Clock.fixed(wall), () async {
          await engine.save(
            before,
            before.set(engine.newPublicClock(), Collections.gifts, 's1', {
              'title': 'Muñeca',
              'status': 'bought',
            }),
          );
          final wish = await engine.editOwnWish(
            wishId,
            const VisibleWishPatch(title: 'Muñeca', year: 2026),
          );
          expect(wish.ok, isTrue);
        });
        await engine.sync();
        expect(engine.activity, WebSyncActivity.clockAhead);
        expect((await h.queue.entries()).map((e) => e.inboxPerson), [
          'nora',
          null,
        ]);

        phoneEdit(phoneTime, 'Tren');
        await phone.engine(h.client).sync();
        server = truth.add(const Duration(seconds: 30));
        wall = server;
        elapsed += const Duration(seconds: 10);
        await engine.sync();
        await phone.engine(h.client).sync();
        await engine.sync();

        final winner = phoneLater ? 'Tren' : 'Muñeca';
        final gift = phone.scopes['nora']!.record(Collections.gifts, 's1')!;
        expect(gift['title'], winner);
        expect(gift['status'], 'bought');
        final remote = await h.remote();
        expect(remote.record(Collections.wishes, wishId)?['title'], winner);
        expect(remote.record(Collections.gifts, 's1'), isNull);
        expect(await h.queue.entries(), isEmpty);
      },
    );
  }

  test(
    'private inbox keeps the later phone title after clock correction',
    () async {
      final h = await ready();
      final phone = h.phone;
      var server = DateTime.now().add(const Duration(seconds: 10));
      var wall = server.add(const Duration(days: 3));
      var elapsed = Duration.zero;
      var loseResponse = false;
      final engine = webWithDate(
        h,
        () => wall,
        () => server,
        monotonicNow: () => elapsed,
        loseSlotResponse: () {
          final lose = loseResponse;
          loseResponse = false;
          return lose;
        },
      );
      await engine.sync();
      final before = engine.candidate!;
      await withClock(
        Clock.fixed(wall),
        () => engine.save(
          before,
          before.set(engine.newPublicClock(), Collections.gifts, 's1', {
            'title': 'Libro',
            'status': 'bought',
          }),
        ),
      );
      await engine.sync();
      expect(engine.activity, WebSyncActivity.clockAhead);
      expect((await h.queue.entries()).single.inboxPerson, 'nora');

      server = server.add(const Duration(seconds: 10));
      phone.scopes['nora'] = withClock(
        Clock.fixed(server),
        () => phone.scopes['nora']!.set(phone.clock, Collections.gifts, 's1', {
          'title': 'Tren',
        }),
      );
      await phone.engine(h.client).sync();
      server = server.add(const Duration(seconds: 10));
      wall = server;
      loseResponse = true;
      await expectLater(engine.sync(), throwsA(isA<SyncTransportException>()));
      expect(engine.activity, WebSyncActivity.offline);
      expect(await h.queue.entries(), hasLength(1));
      await phone.engine(h.client).sync();
      elapsed += const Duration(seconds: 6);
      await engine.sync();

      final gift = phone.scopes['nora']!.record(Collections.gifts, 's1')!;
      expect(gift['title'], 'Tren');
      expect(gift['status'], 'bought');
      expect(gift.field('status')!.stamp, lessThan(gift.field('title')!.stamp));
      expect(
        engine.candidate!.record(Collections.gifts, 's1')?['title'],
        'Tren',
      );
      expect(await h.queue.entries(), isEmpty);
      expect((await h.remote()).record(Collections.gifts, 's1'), isNull);
    },
  );

  for (final (readBetween, loseResponse) in [
    (false, false),
    (true, false),
    (true, true),
  ]) {
    test(
      'PROBE3 slow clock with inbox already published '
      '(phone reads between: $readBetween, response lost: $loseResponse)',
      () async {
        final h = await ready();
        await h.engine.sync();
        final truth = DateTime.now().add(const Duration(days: 5));
        var wall = truth;
        var server = truth;
        var elapsed = Duration.zero;
        var loseNextSlotResponse = loseResponse;
        final engine = webWithDate(
          h,
          () => wall,
          () => server,
          monotonicNow: () => elapsed,
          loseSlotResponse: () {
            final lose = loseNextSlotResponse;
            loseNextSlotResponse = false;
            return lose;
          },
        );
        Future<void> edit(String title) =>
            withClock(Clock.fixed(wall), () async {
              final before = engine.candidate!;
              await engine.save(
                before,
                before.set(
                  engine.newScopeClock('nora'),
                  Collections.gifts,
                  's1',
                  {'title': title},
                ),
              );
            });
        Future<void> webSync() => withClock(Clock.fixed(wall), engine.sync);
        Future<void> phoneSync() => withClock(
          Clock.fixed(server),
          () => h.phone.engine(h.client).sync(),
        );

        await webSync();
        await edit('Bufanda');
        final posted = (await h.queue.entries()).single;
        if (loseResponse) {
          await expectLater(webSync(), throwsA(isA<SyncTransportException>()));
          expect(loseNextSlotResponse, isFalse);
          elapsed += const Duration(minutes: 5);
        } else {
          await webSync();
        }
        final slotKey = 'nora/${engine.auth.deviceId}';
        final firstRevision = h.worker.slotVersions(kV2Sync)[slotKey]!;
        // The Date header only carries whole seconds.
        server = truth.add(const Duration(seconds: 1));
        wall = truth.subtract(const Duration(days: 4));
        await edit('Libro');
        await webSync();
        final held = engine.heldInboxPeople.toSet();
        final replacementRevision = h.worker.slotVersions(kV2Sync)[slotKey]!;
        final afterSlowSync = await h.queue.entries();
        if (readBetween) await phoneSync();
        await webSync();

        wall = truth.add(const Duration(minutes: 5));
        server = wall;
        await webSync();
        await phoneSync();
        await webSync();
        await phoneSync();
        await webSync();

        final gift = h.phone.scopes['nora']!.record(Collections.gifts, 's1')!;
        expect(gift['title'], 'Libro');
        expect(gift.field('title')!.stamp, greaterThan(posted.delta.maxStamp!));
        expect(held, isEmpty);
        expect(replacementRevision, greaterThan(firstRevision));
        expect(
          afterSlowSync
              .singleWhere((entry) => entry.id == posted.id)
              .delta
              .maxStamp,
          posted.delta.maxStamp,
        );
        expect(await h.queue.entries(), isEmpty);
        expect(engine.discardedSecretCount, 0);
        expect(h.phone.state.webInboxRejected, isEmpty);
      },
    );
  }

  for (final phoneStamp in [false, true]) {
    test(
      'slow clock edits a confirmed private gift field (mobile stamp: $phoneStamp)',
      () async {
        final h = await ready();
        await h.engine.sync();
        if (!phoneStamp) {
          await webSet(h, Collections.gifts, 's1', {'title': 'Bufanda'});
          await h.engine.sync();
          await h.phone.engine(h.client).sync();
          await h.engine.sync();
          expect(await h.queue.entries(), isEmpty);
        }

        final truth = DateTime.now();
        final wall = truth.subtract(const Duration(days: 3));
        final engine = webWithDate(h, () => wall, () => truth);
        await withClock(Clock.fixed(wall), () async {
          await engine.sync();
          final confirmed = engine.secrets.opened['nora']!.doc
              .record(Collections.gifts, 's1')!
              .field('title')!;
          expect(
            confirmed.stamp.node,
            phoneStamp ? h.phone.node : engine.auth.deviceId,
          );
          final before = engine.candidate!;
          await engine.save(
            before,
            before.set(engine.newPublicClock(), Collections.gifts, 's1', {
              'title': 'Libro',
            }),
          );
          expect(
            engine
                .scopeDocFor('nora')
                ?.record(Collections.gifts, 's1')?['title'],
            'Libro',
          );
          await engine.sync();
          expect(engine.activity, isNot(WebSyncActivity.clockAhead));
          expect(engine.heldInboxPeople, isEmpty);
          expect(await h.queue.entries(), hasLength(1));
        });

        await h.phone.engine(h.client).sync();
        final field = h.phone.scopes['nora']!
            .record(Collections.gifts, 's1')!
            .field('title')!;
        expect(field.value, 'Libro');
        expect(field.stamp.node, engine.auth.deviceId);
        await withClock(Clock.fixed(wall), engine.sync);
        expect(await h.queue.entries(), isEmpty);
        expect((await h.remote()).record(Collections.gifts, 's1'), isNull);
      },
    );
  }

  for (final cut in [false, true]) {
    test(
      'a future inbox revision holds only its inbox (RG ${cut ? 2 : 1})',
      () async {
        final h = WebHarness(webPerson: 'aritz', commonV2Ready: cut);
        addTearDown(h.close);
        await h.setup(cut: cut);
        await protectNora(h);
        await h.engine.sync();
        await webSet(h, Collections.gifts, 's1', {'status': 'bought'});
        await h.engine.sync();

        final web = h.engine.auth;
        final truth = DateTime.now();
        var time = truth;
        final revision = truth
            .add(const Duration(days: 3))
            .millisecondsSinceEpoch;
        await plantLegacyFutureInbox(h, revision: revision);
        final engine = webWithDate(h, () => time, () => time);
        await engine.sync();
        final before = engine.candidate!;
        await engine.save(
          before,
          before.set(engine.newScopeClock('nora'), Collections.gifts, 's1', {
            'title': 'Libro',
          }),
        );
        final displayed = engine.candidate!;
        await engine.save(
          displayed,
          displayed.set(
            engine.newPublicClock(),
            Collections.recipients,
            'leo',
            {'colorIndex': 5},
          ),
        );
        final slotWrites = h.worker.calls['PUT slot'];
        await engine.sync();
        final common = await engine.savedCommon();
        expect(common.record(Collections.recipients, 'leo')?['colorIndex'], 5);
        expect(engine.heldInboxPeople, {'nora'});
        expect(engine.activity, isNot(WebSyncActivity.clockAhead));
        expect(h.worker.calls['PUT slot'], slotWrites);
        expect(
          (await h.queue.entries()).every(
            (entry) => entry.inboxPerson == 'nora',
          ),
          isTrue,
        );
        expect(engine.pendingSecretGiftIds, {'s1'});

        time = truth.add(const Duration(days: 3));
        await withClock(Clock.fixed(time), engine.sync);
        expect(engine.heldInboxPeople, isEmpty);
        final snapshot =
            (await h.client.getList(h.phone.auth) as V2GetOk).snapshot;
        final inbox = await h.client.getSlot(
          web,
          version: snapshot.version,
          personId: 'nora',
          deviceId: web.deviceId,
        ) as V2SlotOk;
        expect(
          SealedSlot.parse(inbox.data).header.revision,
          greaterThan(revision),
        );
      },
    );
  }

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
    await webSet(h, Collections.gifts, 's1', {'status': 'bought'});
    await h.engine.sync();
    await plantLegacyFutureInbox(h);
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
