// A family in RG 4 (ADR 0011) with the three real phones (Aritz, Leo and Nora,
// each with its own controller and storage) and the web of Aritz, all on the
// same in-memory service. The phones run the shipped gift and merge code, so
// what they see is what a phone in the field sees.
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/access_policy.dart';
import 'package:regalos/core/sync/common_envelope_v4.dart';
import 'package:regalos/core/sync/device_keys.dart';
import 'package:regalos/core/sync/device_registry.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/person_view.dart';
import 'package:regalos/core/sync/wish_boundary.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/person_view_provider.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/sync/data/sync_transport.dart';
import 'package:regalos/features/sync/data/sync_transport_v2.dart';
import 'package:regalos/features/web_device/application/pending_queue.dart';
import 'package:regalos/features/web_device/application/vault_service.dart';
import 'package:regalos/features/web_device/application/web_common.dart';
import 'package:regalos/features/web_device/application/web_sync_engine.dart';
import 'package:regalos/features/web_device/data/guard_client.dart';
import 'package:regalos/features/web_device/data/vault_store.dart';
import 'package:regalos/features/web_device/data/web_family_store.dart';

import '../sync/protected_harness.dart';
import '../sync/v4_phone_harness.dart';
import 'fake_guard_server.dart';
import 'test_support.dart';

const String kMoveSyncId = 'AAAAAAAAAAAAAAAAAAAAAA';
const String kMoveWebId = 'web-aritz';

/// The service: one RG 4 common with its version, and every cut the tests need.
class MoveTransport extends Fake implements SyncV2Transport {
  int version = 1;
  late Uint8List common;
  late Map<String, Object?> registry;
  List<V2Device> devices = const [];
  int puts = 0;

  /// Runs once, just before the next PUT is looked at.
  Future<void> Function()? beforeNextPut;
  bool failNextPut = false;
  bool loseNextPutResponse = false;

  @override
  Future<V2GetResult> getList(
    V2Auth auth, {
    int? ifNoneMatch,
    bool requireWorkerError = true,
  }) async => V2GetOk(
    V2Snapshot(
      version: version,
      common: Uint8List.fromList(common),
      registry: registry,
      keyPackages: const [],
      slots: const [],
      devices: List.of(devices),
      minCommonFormat: kCommonEnvelopeV4Version,
      slotCapacitySupported: true,
    ),
  );

  @override
  Future<V2WriteResult> putCommon(
    V2Auth auth, {
    required int version,
    required Uint8List common,
  }) async {
    final hook = beforeNextPut;
    beforeNextPut = null;
    await hook?.call();
    puts++;
    if (failNextPut) {
      failNextPut = false;
      throw const SyncTransportException(SyncFailure.network, 'cut');
    }
    if (version != this.version) return V2WriteStale(this.version);
    this.common = Uint8List.fromList(common);
    this.version++;
    if (loseNextPutResponse) {
      loseNextPutResponse = false;
      throw const SyncTransportException(SyncFailure.network, 'lost');
    }
    return V2WriteOk(this.version);
  }

  @override
  Stream<SyncEvent> watch(V2Auth auth) => const Stream.empty();
}

class MoveFamily {
  MoveFamily({this.overrides});

  /// What the web session adds to its container for the screens.
  final List<Override> Function(WebSyncEngine engine)? overrides;

  late DateTime time;
  late FamilyKey key;
  late V4Phone aritz, leo, nora;
  late MoveTransport transport;
  late VaultService vault;
  late PendingQueue queue;
  late WebSyncEngine engine;
  late WebFamilyStore store;
  late ProviderContainer container;

  /// Every common that was ever served, to look for a leak at each step.
  final List<FamilyDoc> served = [];

  FamilyController get web => container.read(familyControllerProvider.notifier);

  /// [policies] holds the published choice of each person; a person who is not
  /// there never published any.
  Future<void> setUp({
    Map<String, bool> policies = const {'nora': true, 'leo': true},
    FamilyDoc Function(FamilyDoc doc, HlcClock clock)? seed,
  }) async {
    time = DateTime.now().toUtc();
    key = await FamilyKey.generate();
    final base = await Family.create();
    final webKeys = await DeviceKeys.generate();
    final webRecord = await DeviceRecord.create(
      keys: webKeys,
      listId: kListId,
      deviceId: kMoveWebId,
      personId: 'aritz',
      kind: DeviceKind.web,
    );
    final registry = await base.registry.withDeclarations(
      records: [webRecord],
      vouches: [
        await Vouch.create(
          keys: base.aritz.keys,
          voucher: await base.aritz.record(),
          record: webRecord,
        ),
      ],
    );
    final family = Family(
      base.aritz,
      base.leo,
      base.nora,
      base.key,
      registry,
      const {},
    );

    var doc = v4BaseDoc();
    final clock = HlcClock(node: 'aritz-phone', last: doc.maxStamp);
    doc = doc.set(clock, Collections.recipients, 'casa', {
      'name': 'Casa',
      'colorIndex': 3,
      'archived': false,
    });
    for (final policy in policies.entries) {
      doc = writePublishedPolicy(
        doc,
        clock,
        policy.key,
        PolicyState(hideOwnGifts: policy.value, rev: 1),
      );
    }
    doc = seed?.call(doc, clock) ?? doc;

    aritz = await installV4Phone(family, family.aritz, doc, key, addTearDown);
    leo = await installV4Phone(family, family.leo, doc, key, addTearDown);
    nora = await installV4Phone(family, family.nora, doc, key, addTearDown);

    transport = MoveTransport()
      ..registry = registry.toJson()
      ..devices = const [
        V2Device(deviceId: 'aritz-phone', revoked: false, commonFormat: 4),
        V2Device(deviceId: 'leo-phone', revoked: false, commonFormat: 4),
        V2Device(deviceId: 'nora-phone', revoked: false, commonFormat: 4),
        V2Device(
          deviceId: kMoveWebId,
          revoked: false,
          role: 'web',
          approvedBy: 'aritz-phone',
          commonFormat: 4,
        ),
      ];
    transport.common = await _seal(doc, 1);
    served.add(doc);

    final guard = FakeGuardServer(now: () => time);
    guard.credentials['Bearer ${encodeBase64Url(webKeys.serviceCredential)}'] =
        FakeGuardCredential(kMoveSyncId, kMoveWebId, 'web');
    vault = VaultService(
      store: MemoryVaultStore(schemaVersion: kCurrentVaultDbVersion),
      guard: GuardClient(
        base: Uri.parse('https://example.test'),
        send: (method, uri, {body, headers = const {}}) =>
            guard.send(method, uri, body: body, headers: headers),
      ),
      crypto: FastTestCrypto(),
      persist: () async => true,
    );
    queue = PendingQueue(vault);
    final root = RegistryAnchor(
      deviceId: 'aritz-phone',
      signingKey: base.aritz.keys.publicKeys.signing,
    );
    await vault.enroll(
      pin: '123456',
      syncId: kMoveSyncId,
      deviceId: kMoveWebId,
      data: await webCommonInstall(
        {
          'listId': kListId,
          'personId': 'aritz',
          'credential': encodeBase64Url(webKeys.serviceCredential),
          'deviceKeys': webKeys.toJson(),
          'familyKey': key.toBase64Url(),
          'roots': [rootJson(root)],
          'snapshot': snapshotJson(
            (await transport.getList(
              V2Auth(
                syncId: kMoveSyncId,
                deviceId: kMoveWebId,
                credential: Uint8List(32),
              ),
            ) as V2GetOk).snapshot,
          ),
          'registryLocal': registry.toLocalStoreJson(),
          kWebVaultSchemaField: kWebVaultSchemaV2,
          kWebRg4PrivacyAcceptedField: true,
        },
        commonFormat: kCommonEnvelopeV4Version,
        commonKeys: null,
        common: doc,
        keys: webKeys,
        deviceId: kMoveWebId,
        registry: registry,
        root: root,
        syncId: kMoveSyncId,
        commonMode: CommonKeyMode.simple,
      ),
    );
    await _open();
    addTearDown(() {
      engine.stop();
      container.dispose();
    });
  }

  Future<void> _open({bool sync = true}) async {
    engine = WebSyncEngine(
      transport: transport,
      vault: vault,
      queue: queue,
      now: () => time,
    );
    store = WebFamilyStore(vault, engine);
    if (sync) await engine.sync();
    container = ProviderContainer(
      overrides: [
        familyStoreProvider.overrideWithValue(store),
        ...?overrides?.call(engine),
      ],
    );
    await container.read(familyControllerProvider.future);
  }

  /// The browser is closed and opened again: only the vault survives.
  Future<void> reopenWeb() async {
    engine.stop();
    container.dispose();
    vault.lock();
    await vault.unlock('123456');
    // Past any network backoff and any Undo window.
    time = time.add(const Duration(minutes: 10));
    await _open();
    await recordServed();
  }

  Future<Uint8List> _seal(FamilyDoc doc, int revision) =>
      sealCommonEnvelopeV4Simple(
        doc: doc,
        syncId: kMoveSyncId,
        writer: 'aritz-phone',
        revision: revision,
        familyKey: key,
        purpose: FamilyDocPurpose.sync,
      );

  Future<FamilyDoc> remote() async => (await openCommonEnvelopeV4Simple(
    transport.common,
    expectedListId: kListId,
    expectedSyncId: kMoveSyncId,
    familyKey: key,
    purpose: FamilyDocPurpose.sync,
  )).doc;

  Future<void> recordServed() async => served.add(await remote());

  /// The web reads and publishes, as its session does.
  Future<void> syncWeb() async {
    time = time.add(const Duration(minutes: 10));
    await engine.sync();
    await web.reloadStoredCandidate();
    await recordServed();
  }

  /// [phone] collects what the service has.
  Future<void> pull(V4Phone phone) async {
    await phone.controller.mergeCommon(await remote(), fromNode: 'service');
    phone.container.invalidate(personViewProvider);
    await phone.container.read(personViewProvider.future);
  }

  /// [phone] publishes its document merged with the service's.
  Future<void> push(V4Phone phone) async {
    await publish((await remote()).merge(phone.common));
  }

  Future<void> publish(FamilyDoc doc) async {
    transport.common = await _seal(doc, transport.version + 1);
    transport.version++;
    await recordServed();
  }

  Future<PersonView> viewOf(V4Phone phone) async =>
      (await phone.controller.currentPersonView())!;

  /// The gifts each device paints, as `person: title`.
  Future<List<String>> phoneGifts(V4Phone phone) async =>
      _titles((await viewOf(phone)).toFamilyView(currentYear: 2026).allGifts);

  List<Gift> get webGifts =>
      engine.personView!.toFamilyView(currentYear: 2026).allGifts;

  List<String> get webTitles => _titles(webGifts);

  static List<String> _titles(Iterable<Gift> gifts) =>
      [for (final g in gifts) '${g.recipientId}: ${g.title}']..sort();

  Gift webGift(String title) =>
      webGifts.singleWhere((gift) => gift.title == title);

  /// What the editor does on «Guardar» after changing «Para quién».
  Future<GiftWriteResult> moveOnWeb(
    String title,
    String person, {
    Map<String, Object?> edits = const {},
  }) async {
    final original = webGift(title);
    return web.upsertGiftResult(
      withFields(original, {'recipientId': person, ...edits}),
      original: original,
    );
  }

  /// The same edit on a phone.
  Future<GiftWriteResult> moveOnPhone(
    V4Phone phone,
    String title,
    String person,
  ) async {
    final original = (await viewOf(phone))
        .toFamilyView(currentYear: 2026)
        .allGifts
        .singleWhere((g) => g.title == title);
    return phone.controller.upsertGiftResult(
      withFields(original, {'recipientId': person}),
      original: original,
    );
  }
}

/// [gift] with [changes] on its fields, as the editor builds it.
Gift withFields(Gift gift, Map<String, Object?> changes) => Gift.fromRecord(
  SyncRecord(
    id: gift.id,
    fields: {
      for (final field in {...gift.toFields(), ...changes}.entries)
        field.key: FieldValue(
          value: field.value,
          stamp: const Hlc(millis: 1, counter: 0, node: 'form'),
        ),
    },
  ),
)!;

/// A gift with every field of the editor filled in.
Gift fullGift(String id, String person, {String title = 'Telescopio'}) =>
    Gift.fromRecord(
      SyncRecord(
        id: id,
        fields: {
          for (final field in fullFields(person, title: title).entries)
            field.key: FieldValue(
              value: field.value,
              stamp: const Hlc(millis: 1, counter: 0, node: 'form'),
            ),
        },
      ),
    )!;

Map<String, Object?> fullFields(String person, {String title = 'Telescopio'}) =>
    {
      'recipientId': person,
      'title': title,
      'giverId': 'nosotros',
      'occasionId': null,
      'status': 'decided',
      'plannedCents': 4500,
      'actualCents': 3990,
      'store': 'La tienda',
      'url': 'https://example.test/telescopio',
      'note': 'Con trípode',
      'size': '70 mm',
      'requestedBy': {'recipientId': 'nora'},
      'requestNote': 'Lo pidió en verano',
      'surprise': true,
      'year': 2026,
    };
