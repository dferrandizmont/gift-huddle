import 'dart:convert';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:regalos/core/sync/access_policy.dart';
import 'package:regalos/core/sync/device_registry.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/family_candidate.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/family_envelope.dart';
import 'package:regalos/core/sync/family_key_bundle.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/key_bundle.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/pairing_v2.dart';
import 'package:regalos/core/sync/protected_doc.dart';
import 'package:regalos/core/sync/protected_envelope.dart';
import 'package:regalos/core/sync/wish_plan.dart';

import '../family_key_harness.dart' show kSync, secretOf;
import '../protected_harness.dart';

/// Descriptor de la fila en el manifiesto autenticado de la generación.
typedef Legacy1010SlotSource = ({
  String listId,
  String syncId,
  String personId,
  String writer,
  String writerRecord,
  int epoch,
  String kid,
  int revision,
  String sha256,
});

/// Evidencia local que conservaría el puente tras aceptar el slot heredado.
/// El almacenamiento de ámbitos de 1.0.10 solo aporta la copia del documento.
typedef Legacy1010AdoptionReceipt = ({
  Legacy1010SlotSource source,
  String etag,
  String observerRecord,
  Map<String, SlotVersion> seen,
  String copySha256,
});

/// Material local tal como lo encuentra el cliente antes de migrar.
class Legacy1010Device {
  const Legacy1010Device({
    required this.phone,
    required this.view,
    required this.surpriseKeys,
    required this.familyKey,
    this.adoptedNora,
    this.adoptionReceipt,
    this.localNora,
    this.overflowNora = const [],
    this.webQueue = const [],
  });

  final Phone phone;

  /// La vista de la web tiene por raíz el móvil de Aritz.
  final RegistryView view;
  final SurpriseKeyring surpriseKeys;
  final FamilyKey familyKey;
  final FamilyDoc? adoptedNora;
  final Legacy1010AdoptionReceipt? adoptionReceipt;
  final FamilyDoc? localNora;
  final List<SyncRecord> overflowNora;
  final List<WebInboxEntry> webQueue;
}

/// Instantánea sintética anterior al cruce de avales y paquetes de F1. Los sobres y
/// paquetes se producen con 1.0.10. Cada construcción usa nonces nuevos.
///
/// - Nora abre el común y sus deseos. Carece de las claves de sus sorpresas.
/// - Aritz abre su rama F1, conserva el ámbito adoptado del móvil retirado
///   y tiene overflow, edición local y la clave del buzón de Leo.
/// - Leo abre su rama F1. Carece de la clave de su propio buzón.
/// - La web de Aritz abre el común y el ámbito de Leo, con el paquete avalado
///   por Aritz. Conserva además su entrada pendiente en el buzón y en cola.
/// - El móvil retirado conserva su clave histórica y su último slot. Su
///   copia local del común RG 1 sigue legible tras perder la credencial.
class Family1010Migration {
  Family1010Migration._({
    required this.now,
    required this.registry,
    required this.registryBeforeRetirement,
    required this.aritz,
    required this.nora,
    required this.leo,
    required this.retired,
    required this.web,
    required this.retiredCommonV1,
    required this.commonV1,
    required this.commonV2,
    required this.commonCandidate,
    required this.commonPackages,
    required this.aritzBranch,
    required this.leoBranch,
    required this.retiredSlot,
    required this.retiredSource,
    required this.leoScopeSlot,
    required this.webInbox,
    required this.webPackage,
  });

  static const listId = kListId;
  static const syncId = kSync;
  static const retiredReceptionEtag = '"1"';
  static const movedGiftId = 'moved-gift';
  static const deletedGiftId = 'secret-deleted';
  static const retiredGiftId = 'retired-gift';
  static const overflowGiftId = 'overflow-gift';
  static const localGiftId = 'local-gift';
  static const leoBranchGiftId = 'leo-branch-gift';
  static const inboxGiftId = 'web-inbox-gift';
  static const doubleWishId = 'double-wish';
  static const removedWishId = 'removed-wish';
  static const aritzPlanId = 'aritz-plan';
  static const leoPlanId = 'leo-plan';
  static const removedWishPlanId = 'removed-wish-plan';

  final DateTime now;
  final DeviceRegistry registry;
  final DeviceRegistry registryBeforeRetirement;
  final Legacy1010Device aritz;
  final Legacy1010Device nora;
  final Legacy1010Device leo;
  final Legacy1010Device retired;
  final Legacy1010Device web;
  final Uint8List retiredCommonV1;
  final Uint8List commonV1;

  /// Alternativa al RG 1 para probar el mismo documento con suelo 2. La
  /// candidata es propia de Aritz y a los demás activos les llega en paquete.
  final Uint8List commonV2;
  final FamilyCandidate commonCandidate;
  final List<FamilyKeyBundle> commonPackages;

  final SealedSlot aritzBranch;
  final SealedSlot leoBranch;
  final SealedSlot retiredSlot;
  final Legacy1010SlotSource retiredSource;
  final SealedSlot leoScopeSlot;
  final SealedSlot webInbox;
  final KeyBundle webPackage;

  List<SealedSlot> get remoteSlots => [
    aritzBranch,
    leoBranch,
    retiredSlot,
    leoScopeSlot,
    webInbox,
  ];

  /// La fila caducó y Aritz perdió la clave histórica. Quedan la referencia
  /// pendiente del manifiesto, la copia adoptada y su recepción local.
  ({
    Legacy1010Device device,
    List<SealedSlot> remoteSlots,
    Legacy1010SlotSource pendingSource,
  })
  get adoptionOnly => (
    device: Legacy1010Device(
      phone: aritz.phone,
      view: aritz.view,
      surpriseKeys: SurpriseKeyring(
        aritz.surpriseKeys.keys.where(
          (key) =>
              key.personId != retiredSource.personId ||
              key.epoch != retiredSource.epoch ||
              key.kid != retiredSource.kid,
        ),
      ),
      familyKey: aritz.familyKey,
      adoptedNora: aritz.adoptedNora,
      adoptionReceipt: aritz.adoptionReceipt,
      localNora: aritz.localNora,
      overflowNora: aritz.overflowNora,
    ),
    remoteSlots: remoteSlots.where((slot) => slot != retiredSlot).toList(),
    pendingSource: retiredSource,
  );

  static Future<Family1010Migration> create({DateTime? now}) {
    final instant = (now ?? DateTime.utc(2026, 12, 2)).toUtc();
    return withClock(Clock.fixed(instant), () => _create(instant));
  }

  static Future<Family1010Migration> _create(DateTime now) async {
    final aritz = await Phone.create('aritz-phone', 'aritz', 1);
    final nora = await Phone.create('nora-phone', 'nora', 2);
    final leo = await Phone.create('leo-phone', 'leo', 3);
    final retired = await Phone.create('aritz-retired', 'aritz', 4);
    final web = await Phone.create('aritz-web', 'aritz', 5);
    final familyKey = FamilyKey(secretOf(71));
    var registry = await registryOf([aritz, nora, retired]);

    final aritzClock = HlcClock(node: aritz.id);
    final noraClock = HlcClock(node: nora.id);
    final leoClock = HlcClock(node: leo.id);
    final retiredClock = HlcClock(node: retired.id);
    final formerView = await retired.viewOf(registry);
    final formerKey = await createSurpriseKey(
      personId: 'nora',
      keyring: SurpriseKeyring.empty,
      view: formerView,
      keys: retired.keys,
    );
    final transition = activateProtection(
      common: commonWithPeople(aritzClock),
      scope: FamilyDoc.empty(listId),
      key: formerKey.key,
      publicClock: aritzClock,
      scopeClock: retiredClock,
    );
    final retiredCommonV1 = await sealFamilyDoc(
      doc: transition.common,
      listId: listId,
      fromNode: retired.id,
      at: now.toIso8601String(),
      key: familyKey,
    );
    final retiredSlot = await SealedSlot.seal(
      writerKeys: retired.keys,
      writer: retired.id,
      revision: 1,
      key: formerKey.key,
      policy: transition.policy,
      doc: transition.scope.set(
        retiredClock,
        Collections.gifts,
        retiredGiftId,
        giftFields('nora', 'Bufanda'),
      ),
    );
    final aritzBefore = await aritz.viewOf(registry);
    final historicalKey = await formerKey.bundles.single.openSurpriseKey(
      mine: aritz.keys,
      view: aritzBefore,
    );
    final (accepted, _) = await SlotSet.verified([
      SealedSlot.parse(retiredSlot.bytes),
    ], view: aritzBefore);
    final openedBeforeRetirement = (await openScope(
      personId: 'nora',
      slots: accepted,
      keyring: SurpriseKeyring([historicalKey]),
      view: aritzBefore,
    ))!;
    final acceptedPart = openedBeforeRetirement.parts[retired.id]!;
    final header = acceptedPart.header;
    final Legacy1010SlotSource retiredSource = (
      listId: header.listId,
      syncId: syncId,
      personId: header.personId,
      writer: header.writer,
      writerRecord: aritzBefore
          .entitled(retired.id, header.personId)!
          .recordDigest,
      epoch: header.epoch,
      kid: header.kid,
      revision: header.revision,
      sha256: sha256Hex(retiredSlot.bytes),
    );
    final adopted = openedBeforeRetirement.doc;
    final Legacy1010AdoptionReceipt adoptionReceipt = (
      source: retiredSource,
      etag: retiredReceptionEtag,
      observerRecord: aritzBefore.self.recordDigest,
      seen: Map.unmodifiable(acceptedPart.seen),
      copySha256: sha256Hex(utf8.encode(adopted.canonicalJson())),
    );

    final registryBeforeRetirement = registry;
    registry = (await revokeDevice(
      registry: registry,
      view: aritzBefore,
      myKeys: aritz.keys,
      deviceId: retired.id,
    )).registry;

    final hostView = await nora.viewOf(registry);
    final host = PairingHost.start(
      registry,
      hostView,
      hostPicksPerson: true,
      guestPerson: leo.self,
    );
    await host.signOffer(nora.keys);
    final join = await joinPairing(
      offer: await PairingOffer.fromJson(host.offer.toJson()),
      keys: leo.keys,
      deviceId: leo.id,
      personId: leo.self,
    );
    final reveal = await host.receive(join.answer);
    if (join.codeFor(reveal) != host.code) {
      throw StateError('El código de emparejamiento no coincide');
    }
    registry = (await acceptPairing(
      registry: registry,
      view: hostView,
      myKeys: nora.keys,
      session: host,
      confirmedPersonId: leo.self,
    )).registry;

    final webRecord = await DeviceRecord.create(
      keys: web.keys,
      listId: listId,
      deviceId: web.id,
      personId: web.self,
      kind: DeviceKind.web,
    );
    registry = await registry.withRecord(webRecord);
    registry = await registry.withVouch(
      await Vouch.create(
        keys: aritz.keys,
        voucher: await aritz.record(),
        record: webRecord,
      ),
    );

    final aritzView = await aritz.viewOf(registry);
    final leoView = await leo.viewOf(registry);
    final aritzShare = await createSurpriseKey(
      personId: 'nora',
      keyring: SurpriseKeyring([historicalKey]),
      view: aritzView,
      keys: aritz.keys,
    );
    final leoShare = await createSurpriseKey(
      personId: 'nora',
      keyring: SurpriseKeyring.empty,
      view: leoView,
      keys: leo.keys,
    );

    var common = transition.common;
    for (final (id, title) in [
      (doubleWishId, 'Libro'),
      (removedWishId, 'Mochila'),
    ]) {
      common = common.set(noraClock, Collections.wishes, id, {
        'recipientId': 'nora',
        'authorPersonId': 'nora',
        'suggested': false,
        'title': title,
        'year': 2026,
      });
    }
    common = common.set(
      aritzClock,
      Collections.gifts,
      movedGiftId,
      giftFields('nora', 'Puzzle'),
    );
    var aritzScope = FamilyDoc.empty(listId)
        .set(
          aritzClock,
          Collections.gifts,
          deletedGiftId,
          giftFields('nora', 'Taza'),
        )
        .delete(aritzClock, Collections.gifts, deletedGiftId);
    aritzScope = _claim(
      aritzScope,
      aritzClock,
      aritzView,
      common,
      doubleWishId,
      aritzPlanId,
    );
    aritzScope = _claim(
      aritzScope,
      aritzClock,
      aritzView,
      common,
      removedWishId,
      removedWishPlanId,
    );
    var leoScope = FamilyDoc.empty(listId).set(
      leoClock,
      Collections.gifts,
      leoBranchGiftId,
      giftFields('nora', 'Bicicleta'),
    );
    leoScope = _claim(
      leoScope,
      leoClock,
      leoView,
      common,
      doubleWishId,
      leoPlanId,
    );
    common = common.delete(noraClock, Collections.wishes, removedWishId);

    // Llena el margen de reconciliación por el camino antiguo. El primer
    // traslado cabe con su mismo id; el último sale por capacidad, con lápida
    // en el común y con el registro vivo en el overflow de Aritz.
    final overflow = <SyncRecord>[];
    final publicBacklog = [
      for (var i = 1; i < kMaxReconcileGifts; i++) 'late-gift-$i',
      overflowGiftId,
    ];
    void reconcile() {
      final result = reconcileProtection(
        common: common,
        scope: aritzScope,
        opened: OpenedScope(
          personId: 'nora',
          doc: aritzScope,
          authenticatedPolicy: transition.policy,
          parts: const {},
          unreadableWriters: const [],
          ignoredWriters: const [],
        ),
        key: aritzShare.key,
        publicClock: aritzClock,
        scopeClock: aritzClock,
      );
      common = result.common;
      aritzScope = result.scope;
      overflow.addAll(result.overflow);
    }

    reconcile();
    for (final id in publicBacklog) {
      common = common.set(
        aritzClock,
        Collections.gifts,
        id,
        giftFields('nora', 'Regalo del común $id'),
      );
      reconcile();
    }

    final aritzBranch = await SealedSlot.seal(
      writerKeys: aritz.keys,
      writer: aritz.id,
      revision: 2,
      key: aritzShare.key,
      policy: transition.policy,
      doc: aritzScope,
    );
    final leoBranch = await SealedSlot.seal(
      writerKeys: leo.keys,
      writer: leo.id,
      revision: 1,
      key: leoShare.key,
      policy: transition.policy,
      doc: leoScope,
    );

    // El buzón va a Leo, así que la web no recibe ninguna candidata F1.
    final leoGiftShare = await createSurpriseKey(
      personId: 'leo',
      keyring: aritzShare.keyring,
      view: aritzView,
      keys: aritz.keys,
    );
    final empty = FamilyDoc.empty(listId);
    final leoProtection = activateProtection(
      common: common,
      scope: empty,
      key: leoGiftShare.key,
      publicClock: aritzClock,
      scopeClock: aritzClock,
    );
    common = leoProtection.common;
    final leoScopeSlot = await SealedSlot.seal(
      writerKeys: aritz.keys,
      writer: aritz.id,
      revision: 1,
      key: leoGiftShare.key,
      policy: leoProtection.policy,
      doc: leoProtection.scope,
    );
    final webPackage = await KeyBundle.sealSurpriseKeyForOwnWeb(
      sender: aritz.keys,
      view: aritzView,
      toDevice: web.id,
      key: leoGiftShare.key,
    );
    final webKey = await KeyBundle.fromJson(webPackage.toJson())
        .openSurpriseKeyAsWeb(
          mine: web.keys,
          view: aritzView,
          webDeviceId: web.id,
        );
    final webScope = await SealedSlot.parse(leoScopeSlot.bytes).open(
      expectedListId: listId,
      key: webKey,
      signingKey: aritzView.self.signingKey,
    );
    final webQueue = [
      WebInboxEntry(
        id: 'web-entry',
        delta: empty.set(
          HlcClock(node: web.id),
          Collections.gifts,
          inboxGiftId,
          giftFields('leo', 'Cometa'),
        ),
        newGifts: const {inboxGiftId},
      ),
    ];
    final webInbox = await SealedSlot.seal(
      writerKeys: web.keys,
      writer: web.id,
      revision: 1,
      key: webKey,
      policy: leoProtection.policy,
      doc: buildWebInbox(
        personId: 'leo',
        scope: webScope.doc,
        entries: webQueue,
        webPersonId: web.self,
      ).doc,
    );

    final commonV1 = await sealFamilyDoc(
      doc: common,
      listId: listId,
      fromNode: aritz.id,
      at: now.toIso8601String(),
      key: familyKey,
    );
    final descriptor = EpochDescriptor.ofView(aritzView, syncId: syncId);
    final candidate = await FamilyCandidate.create(
      listId: listId,
      syncId: syncId,
      epochNumber: aritzView.epoch,
      epochContext: descriptor.context,
      creator: aritz.id,
      creatorRecord: aritzView.self.recordDigest,
      audience: descriptor.members,
      secret: secretOf(107),
      creatorKeys: aritz.keys,
    );

    return Family1010Migration._(
      now: now,
      registry: registry,
      registryBeforeRetirement: registryBeforeRetirement,
      aritz: Legacy1010Device(
        phone: aritz,
        view: aritzView,
        surpriseKeys: leoGiftShare.keyring,
        familyKey: familyKey,
        adoptedNora: adopted,
        adoptionReceipt: adoptionReceipt,
        localNora: empty.set(
          aritzClock,
          Collections.gifts,
          localGiftId,
          giftFields('nora', 'Cuaderno'),
        ),
        overflowNora: List.unmodifiable(overflow),
      ),
      nora: Legacy1010Device(
        phone: nora,
        view: await nora.viewOf(registry),
        surpriseKeys: SurpriseKeyring.empty,
        familyKey: familyKey,
      ),
      leo: Legacy1010Device(
        phone: leo,
        view: leoView,
        surpriseKeys: leoShare.keyring,
        familyKey: familyKey,
      ),
      retired: Legacy1010Device(
        phone: retired,
        view: formerView,
        surpriseKeys: formerKey.keyring,
        familyKey: familyKey,
      ),
      web: Legacy1010Device(
        phone: web,
        view: aritzView,
        surpriseKeys: SurpriseKeyring([webKey]),
        familyKey: familyKey,
        webQueue: webQueue,
      ),
      retiredCommonV1: retiredCommonV1,
      commonV1: commonV1,
      commonV2: await sealFamilyEnvelope(
        doc: common,
        candidate: candidate,
        writer: aritzView.self,
        revision: 1,
        signer: aritz.keys,
      ),
      commonCandidate: candidate,
      commonPackages: await FamilyKeyBundle.sealForAudience(
        sender: aritz.keys,
        view: aritzView,
        syncId: syncId,
        candidate: candidate,
      ),
      aritzBranch: aritzBranch,
      leoBranch: leoBranch,
      retiredSlot: retiredSlot,
      retiredSource: retiredSource,
      leoScopeSlot: leoScopeSlot,
      webInbox: webInbox,
      webPackage: webPackage,
    );
  }
}

FamilyDoc _claim(
  FamilyDoc scope,
  HlcClock clock,
  RegistryView view,
  FamilyDoc common,
  String wishId,
  String planId,
) {
  final claim = scope.claimWish(clock, view, common, wishId, planId: planId);
  if (claim.error != null) {
    throw StateError('No se pudo reservar $wishId: ${claim.error}');
  }
  return claim.scope;
}
