import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/family_candidate.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/family_envelope.dart';
import 'package:regalos/core/sync/family_key_bundle.dart';
import 'package:regalos/core/sync/key_bundle.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/protected_doc.dart';
import 'package:regalos/core/sync/protected_envelope.dart';
import 'package:regalos/core/sync/wish.dart';
import 'package:regalos/core/sync/wish_plan.dart';

import 'fixtures/family_1010_migration.dart';

typedef Fixture = Family1010Migration;

Future<FamilyDoc> _common(Uint8List bytes, Legacy1010Device device) async =>
    FamilyDoc.fromJson(
      (await open(
        bytes,
        key: device.familyKey,
        expectedListId: Fixture.listId,
      )).doc,
    );

Future<OpenedSlot?> _openSlot(
  SealedSlot sealed,
  Legacy1010Device device,
) async {
  final slot = SealedSlot.parse(sealed.bytes);
  final h = slot.header;
  final key = device.surpriseKeys.keyFor(h.personId, h.epoch, h.kid);
  if (key == null) return null;
  return slot.open(
    expectedListId: Fixture.listId,
    key: key,
    signingKey: device.view.linkedSigningKey(h.writer)!,
  );
}

void main() {
  final instant = DateTime.utc(2026, 12, 2, 12);
  late Fixture family;
  setUpAll(() async => family = await Fixture.create(now: instant));

  test(
    'el común RG 1 lleva los deseos de Nora y la lápida de traslado',
    () async {
      final noraCommon = await _common(family.commonV1, family.nora);
      for (final device in [family.aritz, family.leo, family.web]) {
        expect(
          (await _common(family.commonV1, device)).sameContents(noraCommon),
          isTrue,
        );
      }
      expect(family.nora.view.selfApproved, isTrue);
      expect(family.leo.view.selfApproved, isTrue);
      expect(family.nora.view.member(family.leo.phone.id)?.personId, 'leo');
      final wish = noraCommon.record(Collections.wishes, Fixture.doubleWishId)!;
      expect(Wish.fromRecord(wish)?.title, 'Libro');
      expect(wish['authorPersonId'], 'nora');
      expect(
        noraCommon.record(Collections.wishes, Fixture.removedWishId)?.isDeleted,
        isTrue,
      );
      final moved = noraCommon.record(Collections.gifts, Fixture.movedGiftId)!;
      expect(moved.isDeleted, isTrue);
      expect(moved['title'], isNull);
      expect(
        noraCommon.record(Collections.gifts, Fixture.deletedGiftId),
        isNull,
      );
      expect(noraCommon.collections[ScopeCollections.wishPlans], isNull);
      final formerCommon = await _common(
        family.retiredCommonV1,
        family.retired,
      );
      expect(
        formerCommon.record(Collections.recipients, 'nora')?['name'],
        'Nora',
      );
    },
  );

  test(
    'el común alternativo RG 2 exige la candidata de su generación',
    () async {
      Future<OpenedFamilyEnvelope> read(
        Legacy1010Device device,
        FamilyKeyring ring,
      ) => openFamilyEnvelope(
        family.commonV2,
        expectedListId: Fixture.listId,
        expectedSyncId: Fixture.syncId,
        keyring: ring,
        resolveWriter: (writer, digest) {
          final member = device.view.member(writer);
          return member?.recordDigest == digest ? member!.signingKey : null;
        },
      );

      final oldDoc = await _common(family.commonV1, family.aritz);
      final ownRing = FamilyKeyring.empty.withOwnCandidate(
        family.commonCandidate,
      );
      expect(
        (await read(family.aritz, ownRing)).doc.sameContents(oldDoc),
        isTrue,
      );
      for (final device in [family.nora, family.leo, family.web]) {
        final packet = FamilyKeyBundle.fromJson(
          family.commonPackages
              .singleWhere((packet) => packet.toDevice == device.phone.id)
              .toJson(),
        );
        final candidate = await packet.open(
          mine: device.phone.keys,
          view: device.view,
          registry: family.registry,
          syncId: Fixture.syncId,
        );
        final ring = FamilyKeyring.empty.withReceivedCandidate(
          candidate,
          from: packet.fromDevice,
          fromRecord: packet.senderRecord,
          sealable: (_) => false,
        );
        expect((await read(device, ring)).doc.sameContents(oldDoc), isTrue);
      }
      expect(
        family.commonPackages.map((packet) => packet.toDevice),
        isNot(contains(family.retired.phone.id)),
      );
      await expectLater(
        read(family.retired, FamilyKeyring.empty),
        throwsA(isA<EnvelopeMissingKeyException>()),
      );
    },
  );

  test(
    'las ramas F1 comparten ámbito y época, con un kid por poseedor',
    () async {
      final a = family.aritzBranch.header;
      final l = family.leoBranch.header;
      expect(a.personId, 'nora');
      expect(l.personId, a.personId);
      expect(l.epoch, a.epoch);
      expect(l.kid, isNot(a.kid));
      final (slots, discarded) = await SlotSet.verified(
        family.remoteSlots.map((slot) => SealedSlot.parse(slot.bytes)),
        view: family.nora.view,
      );
      expect(discarded, 2);
      expect(slots.slotsFor('nora').map((slot) => slot.header.kid), [
        a.kid,
        l.kid,
      ]);
      for (final (device, own, other) in [
        (family.aritz, family.aritzBranch, family.leoBranch),
        (family.leo, family.leoBranch, family.aritzBranch),
      ]) {
        expect(await _openSlot(own, device), isNotNull);
        expect(await _openSlot(other, device), isNull);
        final opened = (await openScope(
          personId: 'nora',
          slots: slots,
          keyring: device.surpriseKeys,
          view: device.view,
        ))!;
        expect(opened.parts.keys, [own.header.writer]);
        // Nora puede reenviar las dos ramas, pero su aval no establece una
        // cadena limpia entre Aritz y Leo para las sorpresas de Nora.
        expect(opened.ignoredWriters, [other.header.writer]);
        expect(opened.unreadableWriters, isEmpty);
        expect(opened.coveredWriters, isEmpty);
      }
      for (final device in [family.nora, family.retired, family.web]) {
        expect(await _openSlot(family.aritzBranch, device), isNull);
        expect(await _openSlot(family.leoBranch, device), isNull);
      }
      expect(
        await openScope(
          personId: 'nora',
          slots: slots,
          keyring: family.nora.surpriseKeys,
          view: family.nora.view,
        ),
        isNull,
      );
      final wrongKey = family.leo.surpriseKeys.keyFor('nora', l.epoch, l.kid)!;
      await expectLater(
        family.aritzBranch.open(
          expectedListId: Fixture.listId,
          key: wrongKey,
          signingKey: family.aritz.view.self.signingKey,
        ),
        throwsA(isA<SlotWrongScopeException>()),
      );
    },
  );

  test('el slot retirado se conserva mediante la copia adoptada', () async {
    final source = await _openSlot(family.retiredSlot, family.retired);
    final recovered = await _openSlot(family.retiredSlot, family.aritz);
    expect(recovered!.doc.sameContents(source!.doc), isTrue);
    expect(family.aritz.adoptedNora!.sameContents(source.doc), isTrue);
    final receipt = family.aritz.adoptionReceipt!;
    expect(receipt.source.sha256, sha256Hex(family.retiredSlot.bytes));
    expect(receipt.seen, recovered.seen);
    expect(
      source.doc.record(Collections.gifts, Fixture.retiredGiftId)?['title'],
      'Bufanda',
    );
    expect(family.aritz.view.revoked, contains(family.retired.phone.id));
    expect(
      family.aritz.view.relayable(family.retired.phone.id, 'nora'),
      isNull,
    );
    for (final device in [family.nora, family.leo, family.web]) {
      expect(await _openSlot(family.retiredSlot, device), isNull);
      expect(device.adoptedNora, isNull);
    }
  });

  test('la copia sola requiere una recepción de su generación', () async {
    final snapshot = family.adoptionOnly;
    final device = snapshot.device;
    final source = snapshot.pendingSource;
    final copy = device.adoptedNora!;
    final receipt = device.adoptionReceipt!;
    expect(
      snapshot.remoteSlots.map((slot) => slot.header.writer),
      isNot(contains(source.writer)),
    );
    expect(
      device.surpriseKeys.keyFor(source.personId, source.epoch, source.kid),
      isNull,
    );
    final before = await device.phone.viewOf(family.registryBeforeRetirement);
    expect(before.revoked, isNot(contains(source.writer)));
    expect(device.view.revoked, contains(source.writer));

    // Comprobación del contrato de procedencia para el futuro conversor.
    FamilyDoc? coveredCopy(
      FamilyDoc candidate,
      Legacy1010AdoptionReceipt? evidence, {
      String syncId = Fixture.syncId,
      String receptionEtag = Fixture.retiredReceptionEtag,
    }) {
      if (evidence == null ||
          evidence.source != source ||
          evidence.source.syncId != syncId ||
          evidence.source.listId != candidate.listId ||
          evidence.etag != receptionEtag ||
          evidence.observerRecord != before.self.recordDigest ||
          !before.selfEntitled(source.personId) ||
          before.entitled(source.writer, source.personId)?.recordDigest !=
              evidence.source.writerRecord ||
          evidence.copySha256 !=
              sha256Hex(utf8.encode(candidate.canonicalJson()))) {
        return null;
      }
      return candidate;
    }

    expect(
      coveredCopy(
        copy,
        receipt,
      )?.record(Collections.gifts, Fixture.retiredGiftId)?['title'],
      'Bufanda',
    );
    expect(coveredCopy(copy, null), isNull);
    expect(coveredCopy(copy, receipt, syncId: 'other-generation'), isNull);
    expect(coveredCopy(copy, receipt, receptionEtag: '"2"'), isNull);
    expect(coveredCopy(FamilyDoc.empty(copy.listId), receipt), isNull);
  });

  test(
    'el origen distingue traslado, borrado secreto, overflow y planes',
    () async {
      final public = await _common(family.commonV1, family.aritz);
      final a = (await _openSlot(family.aritzBranch, family.aritz))!.doc;
      final l = (await _openSlot(family.leoBranch, family.leo))!.doc;
      final moved = a.record(Collections.gifts, Fixture.movedGiftId)!;
      expect(moved.isDeleted, isFalse);
      expect(moved['recipientId'], 'nora');
      expect(moved[kPublishSaltField], isA<String>());
      final deleted = a.record(Collections.gifts, Fixture.deletedGiftId)!;
      expect(deleted.isDeleted, isTrue);
      expect(deleted['title'], isNull);
      expect(liveMovedInGifts(a), kMaxReconcileGifts);
      final overflow = family.aritz.overflowNora.single;
      expect(overflow.id, Fixture.overflowGiftId);
      expect(overflow.isDeleted, isFalse);
      expect(public.record(Collections.gifts, overflow.id)?.isDeleted, isTrue);
      expect(a.record(Collections.gifts, overflow.id), isNull);
      final local = family.aritz.localNora!;
      expect(
        local.record(Collections.gifts, Fixture.localGiftId)?['title'],
        'Cuaderno',
      );
      expect(a.record(Collections.gifts, Fixture.localGiftId), isNull);
      expect(
        l.record(Collections.gifts, Fixture.leoBranchGiftId)?['title'],
        'Bicicleta',
      );

      final union = a.merge(l);
      final reservations = union.plansFor('nora', Fixture.doubleWishId);
      expect(
        reservations.map((plan) => plan.planId),
        unorderedEquals([Fixture.aritzPlanId, Fixture.leoPlanId]),
      );
      expect(
        reservations.map((plan) => plan.claimantPersonId),
        unorderedEquals(['aritz', 'leo']),
      );
      final orphan = union.plansFor('nora', Fixture.removedWishId).single;
      expect(orphan.planId, Fixture.removedWishPlanId);
      expect(orphan.title, 'Mochila');
      expect(
        public.record(Collections.wishes, orphan.sourceWishId)?.isDeleted,
        isTrue,
      );
    },
  );

  test(
    'el buzón pendiente solo lo abren la web y el móvil que la avala',
    () async {
      final h = family.webInbox.header;
      expect(h.personId, 'leo');
      expect(family.aritz.view.ownWebs().map((web) => web.deviceId), [
        h.writer,
      ]);
      expect(family.leo.view.ownWebs(), isEmpty);
      final key = await KeyBundle.fromJson(family.webPackage.toJson())
          .openSurpriseKeyAsWeb(
            mine: family.web.phone.keys,
            view: family.aritz.view,
            webDeviceId: family.web.phone.id,
          );
      expect(key.kid, h.kid);
      final fromWeb = (await _openSlot(family.webInbox, family.web))!;
      final fromMobile = (await _openSlot(family.webInbox, family.aritz))!;
      expect(fromWeb.doc.sameContents(fromMobile.doc), isTrue);
      final scope = (await _openSlot(family.leoScopeSlot, family.aritz))!;
      final webScope = (await _openSlot(family.leoScopeSlot, family.web))!;
      expect(webScope.doc.sameContents(scope.doc), isTrue);
      expect(scope.doc.record(Collections.gifts, Fixture.inboxGiftId), isNull);
      expect(scope.seen, isNot(contains(h.writer)));
      for (final device in [family.nora, family.leo, family.retired]) {
        expect(await _openSlot(family.webInbox, device), isNull);
        expect(await _openSlot(family.leoScopeSlot, device), isNull);
      }
      expect(family.aritz.view.relayable(h.writer, h.personId), isNull);
      final queued = family.web.webQueue.single;
      expect(queued.newGifts, {Fixture.inboxGiftId});
      final commonHeader = (await open(
        family.commonV1,
        key: family.aritz.familyKey,
        expectedListId: Fixture.listId,
      )).header;
      expect(DateTime.parse(commonHeader.at), instant);
      final gift = queued.delta.record(Collections.gifts, Fixture.inboxGiftId)!;
      expect(gift.fields.values.map((field) => field.stamp.millis).toSet(), {
        instant.millisecondsSinceEpoch,
      });
      final applied = absorbWebInbox(
        scope: scope.doc,
        inbox: fromMobile,
        nowMillis: family.now.millisecondsSinceEpoch,
        webPersonId: 'aritz',
      );
      expect(applied.absorbed, isTrue);
      expect(applied.scope.sameContents(queued.delta), isTrue);
    },
  );
}
