import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/common_envelope_v4.dart';
import 'package:regalos/core/sync/device_keys.dart';
import 'package:regalos/core/sync/device_registry.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/family_candidate.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/family_key_bundle.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/pairing_v2.dart' show kSyncProtocolV2;
import 'package:regalos/core/sync/wish_boundary.dart';
import 'package:regalos/features/sync/application/common_v2.dart';
import 'package:regalos/features/sync/data/sync_transport.dart';
import 'package:regalos/features/sync/data/sync_transport_v2.dart';
import 'package:regalos/features/web_device/application/vault_service.dart';
import 'package:regalos/features/web_device/application/web_common.dart';
import 'package:regalos/features/web_device/application/web_gate_controller.dart';
import 'package:regalos/features/web_device/application/web_sync_engine.dart';
import 'package:regalos/features/web_device/data/guard_client.dart';
import 'package:regalos/features/web_device/data/vault_store.dart';
import 'package:regalos/features/web_device/data/web_family_store.dart';
import 'package:regalos/features/web_device/presentation/web_gate_model.dart';

import 'fake_guard_server.dart';
import 'test_support.dart';

const String _kListId = 'fam-planb-web';
const String _kSyncId = 'AAAAAAAAAAAAAAAAAAAAAA';

class _TwoPhoneWebTransport extends Fake implements SyncV2Transport {
  int version = 1;
  int minCommonFormat = kCommonEnvelopeV4Version;
  late Uint8List common;
  late Map<String, Object?> registry;
  List<Map<String, Object?>> keyPackages = const [];
  List<V2Device> devices = const [];

  V2Snapshot snapshot() => V2Snapshot(
    version: version,
    common: Uint8List.fromList(common),
    registry: registry,
    keyPackages: List<Map<String, Object?>>.from(keyPackages),
    slots: const [],
    devices: List<V2Device>.from(devices),
    minCommonFormat: minCommonFormat,
    slotCapacitySupported: true,
  );

  @override
  Future<V2GetResult> getList(
    V2Auth auth, {
    int? ifNoneMatch,
    bool requireWorkerError = true,
  }) async => V2GetOk(snapshot());

  @override
  Future<int> announceCommonFormat(V2Auth auth, int format) async {
    devices = [
      for (final d in devices)
        if (d.deviceId == auth.deviceId)
          V2Device(
            deviceId: d.deviceId,
            revoked: d.revoked,
            approvedBy: d.approvedBy,
            role: d.role,
            commonFormat: format,
            slotCapacity: d.slotCapacity,
          )
        else
          d,
    ];
    return ++version;
  }

  @override
  Stream<SyncEvent> watch(V2Auth auth) => const Stream.empty();
}

/// Escenario 4: web en familia RG 4 con dos móviles válidos de personas
/// distintas (Aritz primero en la lista, Nora segunda como móvil emparejador).
class _TwoPhoneWebFixture {
  late DateTime time;
  late FamilyKey familyKey;
  late DeviceKeys aritzKeys;
  late DeviceKeys noraKeys;
  late DeviceKeys webKeys;
  late DeviceRecord aritzRec;
  late DeviceRecord noraRec;
  late DeviceRecord webRec;
  late DeviceRegistry registry;
  late RegistryView noraView;
  late _TwoPhoneWebTransport transport;
  late MemoryVaultStore store;
  late FakeGuardServer guardServer;

  VaultService newVault() => VaultService(
    store: store,
    guard: GuardClient(
      base: Uri.parse('https://example.test'),
      send: (method, uri, {body, headers = const {}}) =>
          guardServer.send(method, uri, body: body, headers: headers),
    ),
    crypto: FastTestCrypto(),
    persist: () async => true,
  );

  Future<void> setUp({required CommonKeyMode mode}) async {
    time = DateTime.utc(2026, 12, 3, 12);
    familyKey = await FamilyKey.generate();
    aritzKeys = await DeviceKeys.generate();
    noraKeys = await DeviceKeys.generate();
    webKeys = await DeviceKeys.generate();

    // Aritz figura primero en registros, dispositivos y raíces; Nora es el
    // móvil que emparejó la web.
    aritzRec = await DeviceRecord.create(
      keys: aritzKeys,
      listId: _kListId,
      deviceId: 'aritz-phone',
      personId: 'aritz',
    );
    noraRec = await DeviceRecord.create(
      keys: noraKeys,
      listId: _kListId,
      deviceId: 'nora-phone',
      personId: 'nora',
    );
    webRec = await DeviceRecord.create(
      keys: webKeys,
      listId: _kListId,
      deviceId: 'web-nora',
      personId: 'nora',
      kind: DeviceKind.web,
    );

    registry = await DeviceRegistry.empty(_kListId).withDeclarations(
      records: [aritzRec, noraRec, webRec],
      vouches: [
        await Vouch.create(
          keys: aritzKeys,
          voucher: aritzRec,
          record: noraRec,
        ),
        await Vouch.create(
          keys: noraKeys,
          voucher: noraRec,
          record: aritzRec,
        ),
        await Vouch.create(
          keys: noraKeys,
          voucher: noraRec,
          record: webRec,
        ),
      ],
    );

    noraView = await registry.viewFor(
      me: noraRec.deviceId,
      mySigningKey: noraKeys.publicKeys.signing,
      livePeople: const {'aritz', 'nora', 'leo'},
      rules: IdentityRules.common4,
    );

    final clock = HlcClock(node: aritzRec.deviceId);
    final doc = FamilyDoc.empty(_kListId)
        .set(clock, Collections.meta, 'protocol', {'protocol': kSyncProtocolV2})
        .set(clock, Collections.recipients, 'aritz', {
          'name': 'Aritz',
          'colorIndex': 0,
          'archived': false,
        })
        .set(clock, Collections.recipients, 'nora', {
          'name': 'Nora',
          'colorIndex': 1,
          'archived': false,
        })
        .set(clock, Collections.recipients, 'leo', {
          'name': 'Leo',
          'colorIndex': 2,
          'archived': false,
        })
        .set(clock, Collections.policies, 'aritz', {
          'hideOwnGifts': true,
          'rev': 1,
        })
        .set(clock, Collections.policies, 'nora', {
          'hideOwnGifts': true,
          'rev': 1,
        })
        .set(clock, Collections.policies, 'leo', {
          'hideOwnGifts': true,
          'rev': 1,
        })
        .set(clock, Collections.gifts, 'ord-aritz', {
          'recipientId': 'aritz',
          'title': 'Reloj de Aritz',
          'status': 'idea',
          'surprise': false,
          'year': 2026,
        })
        .set(clock, Collections.surprises, 'surp-aritz', {
          'recipientId': 'aritz',
          'title': 'Sorpresa de Aritz',
          'status': 'idea',
          'surprise': true,
          'year': 2026,
        })
        .set(clock, Collections.gifts, 'ord-nora', {
          'recipientId': 'nora',
          'title': 'Libro de Nora',
          'status': 'idea',
          'surprise': false,
          'year': 2026,
        })
        .set(clock, Collections.surprises, 'surp-nora', {
          'recipientId': 'nora',
          'title': 'Sorpresa de Nora',
          'status': 'idea',
          'surprise': true,
          'year': 2026,
        })
        .set(clock, Collections.wishes, 'wish-aritz', {
          'recipientId': 'aritz',
          'authorPersonId': 'aritz',
          'title': 'Brújula',
          'suggested': false,
          'year': 2026,
        })
        .set(clock, Collections.wishPlans, 'plan-aritz', {
          'recipientId': 'aritz',
          'sourceWishId': 'wish-aritz',
          'claimantPersonId': 'nora',
          'title': 'Brújula',
          'status': 'decided',
        })
        .set(clock, Collections.wishes, 'wish-nora', {
          'recipientId': 'nora',
          'authorPersonId': 'nora',
          'title': 'Tetera',
          'suggested': false,
          'year': 2026,
        })
        .set(clock, Collections.wishPlans, 'plan-nora', {
          'recipientId': 'nora',
          'sourceWishId': 'wish-nora',
          'claimantPersonId': 'aritz',
          'title': 'Tetera',
          'status': 'decided',
        });

    transport = _TwoPhoneWebTransport()
      ..registry = registry.toJson()
      ..devices = const [
        // Aritz primero en la lista de dispositivos.
        V2Device(deviceId: 'aritz-phone', revoked: false, commonFormat: 4),
        V2Device(deviceId: 'nora-phone', revoked: false, commonFormat: 4),
        V2Device(
          deviceId: 'web-nora',
          revoked: false,
          role: 'web',
          approvedBy: 'nora-phone',
          commonFormat: 4,
        ),
      ];

    CommonKeyState? installedKeys;
    if (mode == CommonKeyMode.simple) {
      transport.common = await sealCommonEnvelopeV4Simple(
        doc: doc,
        syncId: _kSyncId,
        writer: aritzRec.deviceId,
        revision: 1,
        familyKey: familyKey,
        purpose: FamilyDocPurpose.sync,
      );
    } else {
      final candidate = await FamilyCandidate.create(
        listId: _kListId,
        syncId: _kSyncId,
        epochNumber: noraView.epoch,
        epochContext: epochContextOf(noraView, syncId: _kSyncId),
        creator: noraRec.deviceId,
        creatorRecord: noraRec.digest,
        audience: [
          for (final id in noraView.members)
            AudienceMember(id, noraView.member(id)!.recordDigest),
        ],
        secret: Uint8List.fromList(List<int>.filled(32, 9)),
        creatorKeys: noraKeys,
      );
      transport.keyPackages = [
        (await FamilyKeyBundle.seal(
          sender: noraKeys,
          view: noraView,
          syncId: _kSyncId,
          toDevice: webRec.deviceId,
          candidate: candidate,
        )).toJson(),
        (await FamilyKeyBundle.seal(
          sender: noraKeys,
          view: noraView,
          syncId: _kSyncId,
          toDevice: aritzRec.deviceId,
          candidate: candidate,
        )).toJson(),
      ];
      transport.common = await sealCommonEnvelopeV4Epoch(
        doc: doc,
        candidate: candidate,
        writer: noraView.member(noraRec.deviceId)!,
        revision: 1,
        signer: noraKeys,
        purpose: FamilyDocPurpose.sync,
      );
      installedKeys = CommonKeyState(
        keyring: FamilyKeyring.empty.withReceivedCandidate(
          candidate,
          from: noraRec.deviceId,
          fromRecord: noraRec.digest,
          sealable: (c) => c.sealableIn(noraView, syncId: _kSyncId),
        ),
        revision: 1,
        lastKid: candidate.kid,
      );
    }

    store = MemoryVaultStore(schemaVersion: kCurrentVaultDbVersion);
    guardServer = FakeGuardServer(now: () => time);
    guardServer.credentials['Bearer ${encodeBase64Url(webKeys.serviceCredential)}'] =
        FakeGuardCredential(_kSyncId, webRec.deviceId, 'web');

    final aritzAnchor = RegistryAnchor(
      deviceId: aritzRec.deviceId,
      signingKey: aritzKeys.publicKeys.signing,
    );
    final noraAnchor = RegistryAnchor(
      deviceId: noraRec.deviceId,
      signingKey: noraKeys.publicKeys.signing,
    );

    final baseData = <String, Object?>{
      'listId': _kListId,
      'personId': 'nora',
      'credential': encodeBase64Url(webKeys.serviceCredential),
      'deviceKeys': webKeys.toJson(),
      'familyKey': familyKey.toBase64Url(),
      // Aritz primero en `roots`, Nora segunda.
      'roots': [rootJson(aritzAnchor), rootJson(noraAnchor)],
      'snapshot': snapshotJson(transport.snapshot()),
      'registryLocal': registry.toLocalStoreJson(),
      kWebVaultSchemaField: kWebVaultSchemaV2,
      kWebRg4PrivacyAcceptedField: true,
    };

    final installed = await webCommonInstall(
      baseData,
      commonFormat: kCommonEnvelopeV4Version,
      commonKeys: installedKeys,
      common: doc,
      keys: webKeys,
      deviceId: webRec.deviceId,
      registry: registry,
      root: noraAnchor,
      syncId: _kSyncId,
      commonMode: mode,
    );
    expect(installed[kWebPairingMobileField], rootJson(noraAnchor));

    final initialVault = newVault();
    await initialVault.enroll(
      pin: '123456',
      syncId: _kSyncId,
      deviceId: webRec.deviceId,
      data: installed,
    );
    initialVault.lock();
  }
}

void main() {
  for (final mode in CommonKeyMode.values) {
    test(
      'Escenario 4 (${mode.name}) · web con dos móviles válidos hereda la '
      'persona del emparejador (no el primero), también tras reiniciar, y se '
      'cierra al revocar ese móvil',
      () async {
        final f = _TwoPhoneWebFixture();
        await f.setUp(mode: mode);
        WebGateController? runningGate;
        addTearDown(() async => runningGate?.close());

        Future<void> closeGate() async {
          final gate = runningGate;
          runningGate = null;
          await gate?.close();
        }

        Future<({WebGateController gate, VaultService vault, WebSyncEngine? Function() mounted})>
        bootAndUnlock() async {
          f.time = f.time.add(const Duration(seconds: 5));
          final vault = f.newVault();
          WebSyncEngine? mountedEngine;
          final gate = WebGateController(
            vault: vault,
            platform: FakeSessionPlatform(FakeLockHub()),
            transport: () => f.transport,
            createContainer: (engine) => mountedEngine = engine,
            disposeContainer: () => mountedEngine = null,
          );
          runningGate = gate;
          await gate.initialize();
          expect(gate.view, isA<WebGateUnlock>());
          await gate.submitPin('123456');
          return (gate: gate, vault: vault, mounted: () => mountedEngine);
        }

        void expectActsAsNora(
          WebGateController gate,
          VaultService vault,
          WebSyncEngine? mounted,
        ) {
          expect(gate.view, isA<WebGateOpen>());
          expect(gate.familyAccess, WebFamilyAccess.open);
          expect(gate.familyPersonId, 'nora');
          final engine = gate.engine!;
          expect(mounted, same(engine));
          expect(engine.ownPersonId, 'nora');
          expect(engine.secrets.view?.me, 'nora-phone');

          final pv = engine.personView!;
          expect(pv.hasApprovedIdentity, isTrue);
          expect(pv.personId, 'nora');
          expect(pv.ownPeople, contains('nora'));
          expect(pv.ownPeople, isNot(contains('aritz')));

          // Ve regalos, sorpresas y planes de Aritz; oculta los de Nora.
          expect(pv.doc.record(Collections.gifts, 'ord-aritz'), isNotNull);
          expect(pv.doc.record(Collections.surprises, 'surp-aritz'), isNotNull);
          expect(pv.doc.record(Collections.wishPlans, 'plan-aritz'), isNotNull);
          expect(engine.wishPlanRows('aritz'), isNotEmpty);

          expect(pv.doc.record(Collections.gifts, 'ord-nora'), isNull);
          expect(pv.doc.record(Collections.surprises, 'surp-nora'), isNull);
          expect(pv.doc.record(Collections.wishPlans, 'plan-nora'), isNull);
          expect(engine.wishPlanRows('nora'), isEmpty);

          final store = WebFamilyStore(vault, engine);
          expect(store.personView?.personId, 'nora');
        }

        // 1. Primera apertura: hereda a Nora aunque Aritz vaya primero en
        // `roots` y `devices`.
        final first = await bootAndUnlock();
        expectActsAsNora(first.gate, first.vault, first.mounted());
        final store = WebFamilyStore(first.vault, first.gate.engine!);
        expect(await store.readCommonFormatFloor(), kCommonEnvelopeV4Version);
        expect(await store.readSelfRecipient(), 'nora');

        // 2. Reinicio completo (nueva instancia de VaultService y
        // WebGateController sobre el mismo almacenamiento): sigue heredando
        // del emparejador (Nora), no del primer móvil de la lista (Aritz).
        await closeGate();
        final restarted = await bootAndUnlock();
        expectActsAsNora(restarted.gate, restarted.vault, restarted.mounted());

        // 3. Al revocar el móvil emparejador (Nora), mientras Aritz sigue
        // válido y activo, la web se cierra y desmonta la familia.
        final aritzView = await f.registry.viewFor(
          me: f.aritzRec.deviceId,
          mySigningKey: f.aritzKeys.publicKeys.signing,
          livePeople: const {'aritz', 'nora', 'leo'},
          rules: IdentityRules.common4,
        );
        final revoked = await revokeDevice(
          registry: f.registry,
          view: aritzView,
          myKeys: f.aritzKeys,
          deviceId: f.noraRec.deviceId,
        );
        f.transport
          ..registry = revoked.registry.toJson()
          ..devices = const [
            V2Device(deviceId: 'aritz-phone', revoked: false, commonFormat: 4),
            V2Device(deviceId: 'nora-phone', revoked: true, commonFormat: 4),
            V2Device(
              deviceId: 'web-nora',
              revoked: false,
              role: 'web',
              approvedBy: 'nora-phone',
              commonFormat: 4,
            ),
          ]
          ..version += 1;

        await restarted.gate.engine!.sync();
        expect(restarted.gate.view, isNot(isA<WebGateOpen>()));
        expect(restarted.gate.familyAccess, WebFamilyAccess.revoked);
        expect(restarted.mounted(), isNull);
        expect(restarted.gate.engine!.personView, isNull);

        // 4. Tras otro reinicio con el emparejador revocado y Aritz aún activo,
        // la web permanece cerrada y nunca hereda a Aritz.
        await closeGate();
        final afterRevoke = await bootAndUnlock();
        expect(afterRevoke.gate.view, isNot(isA<WebGateOpen>()));
        expect(afterRevoke.gate.familyAccess, WebFamilyAccess.revoked);
        expect(afterRevoke.mounted(), isNull);
        expect(afterRevoke.gate.engine!.personView, isNull);
      },
    );
  }
}
