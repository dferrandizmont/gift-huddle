// Trabajo 11 (opción 2, ADR 0011): copia `.gifthuddle`, ficheros `.regalos`
// e intercambio RX a través de `ShareService` e `IncomingShareController`.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:archive/archive.dart';
import 'package:clock/clock.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:regalos/core/platform/document_exchange.dart';
import 'package:regalos/core/platform/link_source.dart';
import 'package:regalos/core/sync/access_policy.dart';
import 'package:regalos/core/sync/common_envelope_v4.dart';
import 'package:regalos/core/sync/device_keys.dart';
import 'package:regalos/core/sync/device_registry.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/exchange_file.dart';
import 'package:regalos/core/sync/family_candidate.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/family_envelope.dart';
import 'package:regalos/core/sync/family_key_bundle.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/pairing_v2.dart';
import 'package:regalos/core/sync/wish_boundary.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/domain/family_errors.dart';
import 'package:regalos/features/sharing/application/incoming_share.dart';
import 'package:regalos/features/sharing/application/share_service.dart';
import 'package:regalos/features/sync/application/app_sync_v2_local.dart';
import 'package:regalos/features/sync/application/common_v2.dart';
import 'package:regalos/features/sync/application/sync_v2_engine.dart'
    show SyncV2Engine, V2SyncState;
import 'package:share_plus/share_plus.dart';

import '../helpers/memory_stores.dart';
import 'fixtures/mobile_surprise_migration_harness.dart';
import 'protected_harness.dart' show giftFields;

class _FakeExchange implements DocumentExchange {
  _FakeExchange(this.dir);

  final Directory dir;
  Future<void> Function(Uint8List)? receive;

  @override
  Future<XFile> exportBytes(Uint8List bytes, String name) async {
    final file = File('${dir.path}${Platform.pathSeparator}$name');
    await file.writeAsBytes(bytes, flush: true);
    return XFile(file.path);
  }

  @override
  Future<ShareResult> shareBytes(
    Uint8List bytes,
    String name, {
    required String text,
    Rect? origin,
  }) async {
    await exportBytes(bytes, name);
    return const ShareResult('', ShareResultStatus.success);
  }

  @override
  Future<Uint8List?> pickBytes() async => null;

  @override
  Future<void> startReceiving(Future<void> Function(Uint8List) receive) async =>
      this.receive = receive;

  @override
  void stopReceiving() => receive = null;

  @override
  Future<void> clearExports() async {}

  @override
  Future<Uint8List?> saveWithPicker(
    Uint8List bytes,
    String name, {
    required int maxReadBytes,
  }) async => null;

  @override
  Future<Uint8List?> openWithPicker({required int maxBytes}) async => null;

  @override
  Future<String> normalizeNfc(String text) async => text;

  @override
  Future<ShareResult> shareRecoveryFile(
    Uint8List bytes,
    String name, {
    required String text,
    Rect? origin,
  }) async => const ShareResult('', ShareResultStatus.success);

  @override
  Future<void> clearRecoveryShares() async {}
}

class _NoLinks implements LinkSource {
  @override
  String? takeInitialLink() => null;

  @override
  Stream<String> get links => const Stream.empty();
}

/// Construye a mano un sobre simple `RG 0x01` o `RG 0x03` sin aplicar la
/// frontera al sellar (simula un cliente modificado o una copia heredada).
Future<Uint8List> _handSealSimple({
  required FamilyDoc doc,
  required String fromNode,
  required FamilyKey key,
  required int version,
}) async {
  final header = utf8.encode(
    jsonEncode(<String, Object?>{
      'at': doc.maxStamp?.pack() ?? '',
      'from': fromNode,
      'kind': 'family',
      'l': doc.listId,
      'v': version,
    }),
  );
  final aad = Uint8List.fromList([
    0x52,
    0x47,
    version,
    header.length >> 8,
    header.length & 0xFF,
    ...header,
  ]);
  final nonce = List<int>.filled(12, version);
  final plain = utf8.encode(jsonEncode(doc.toJson()));
  final box = await AesGcm.with256bits().encrypt(
    Deflate(plain).getBytes(),
    secretKey: SecretKey(key.bytes),
    nonce: nonce,
    aad: aad,
  );
  return Uint8List.fromList([
    ...aad,
    ...nonce,
    ...box.cipherText,
    ...box.mac.bytes,
  ]);
}

/// Convierte un `RX 2` en `RX 1` conservando su común interior.
Uint8List _asRx1(Uint8List rx2) {
  final parsed = ExchangeFile.parse(rx2);
  final header = utf8.encode(
    jsonEncode({
      'kp': parsed.packages,
      'l': parsed.listId,
      'rec': parsed.records,
      'sid': parsed.syncId,
      'v': kExchangeFileVersionLegacy,
    }),
  );
  return Uint8List.fromList([
    0x52,
    0x58,
    kExchangeFileVersionLegacy,
    ...(ByteData(4)..setUint32(0, header.length)).buffer.asUint8List(),
    ...header,
    ...parsed.common,
  ]);
}

const _syncId = 'QUJDREVGR0hJSktMTU5PUA';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('gift-huddle-t11-');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  /// Prepara el móvil de Aritz en una familia compartida RG 4 modo simple
  /// (`floor == 4`, `commonFormatV2 == false`), con identidad aprobada en el
  /// registro junto a Nora. Aritz sí ve las sorpresas y planes de Nora en su
  /// `PersonView`. Leo no tiene dispositivo y tiene regalos ordinarios.
  Future<
    ({
      FakePhone phone,
      _FakeExchange exchange,
      FamilyKey key,
      DeviceKeys aritzKeys,
      DeviceKeys noraKeys,
      DeviceRegistry registry,
    })
  >
  createAritzRg4SharedSimplePhone({bool publishNoraPolicy = true}) async {
    final previous = newFamiliesStartInCommonV4;
    newFamiliesStartInCommonV4 = true;
    addTearDown(() => newFamiliesStartInCommonV4 = previous);
    final exchange = _FakeExchange(tempDir);
    final phone = FakePhone(
      temp: tempDir,
      extraOverrides: [
        documentExchangeProvider.overrideWithValue(exchange),
        linkSourceProvider.overrideWithValue(_NoLinks()),
      ],
    );
    addTearDown(phone.dispose);
    final family = phone.container.read(familyControllerProvider.notifier);
    await family.createFamily(deviceName: 'Móvil de Aritz');
    final initial = await phone.container.read(familyControllerProvider.future);
    final identity = initial.identity!;
    final key = family.familyKey!;
    final store = phone.container.read(familyStoreProvider);
    final keysStore = phone.container.read(deviceKeysStoreProvider);
    expect(await store.readCommonFormatFloor(), kCommonEnvelopeV4Version);
    expect(await store.readCommonKeyMode(), CommonKeyMode.simple);

    final aritzKeys = await DeviceKeys.fromSeedsForTesting(
      agreementSeed: List<int>.filled(32, 11),
      signingSeed: List<int>.filled(32, 111),
      serviceCredential: List<int>.filled(32, 211),
    );
    final noraKeys = await DeviceKeys.fromSeedsForTesting(
      agreementSeed: List<int>.filled(32, 22),
      signingSeed: List<int>.filled(32, 122),
      serviceCredential: List<int>.filled(32, 222),
    );
    await keysStore.restore(aritzKeys);

    final aritzRecord = await DeviceRecord.create(
      keys: aritzKeys,
      listId: identity.listId,
      deviceId: identity.node,
      personId: 'aritz',
    );
    final noraRecord = await DeviceRecord.create(
      keys: noraKeys,
      listId: identity.listId,
      deviceId: 'nora-phone',
      personId: 'nora',
    );
    var registry = await DeviceRegistry.empty(
      identity.listId,
    ).withRecord(aritzRecord);
    registry = await registry.withRecord(noraRecord);
    registry = await registry.withVouch(
      await Vouch.create(
        keys: aritzKeys,
        voucher: aritzRecord,
        record: noraRecord,
      ),
    );
    registry = await registry.withVouch(
      await Vouch.create(
        keys: noraKeys,
        voucher: noraRecord,
        record: aritzRecord,
      ),
    );

    final clock = HlcClock(node: identity.node);
    var doc = initial.doc
        .set(clock, Collections.meta, kProtocolRecordId, {
          kProtocolVersionField: kSyncProtocolV2,
        })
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
        });
    if (publishNoraPolicy) {
      doc = writePublishedPolicy(
        doc,
        clock,
        'nora',
        const PolicyState(hideOwnGifts: true, rev: 1),
      );
    }
    doc = doc
        .set(
          clock,
          Collections.gifts,
          'g-leo',
          giftFields('leo', 'Puzle de Leo'),
        )
        .set(
          clock,
          Collections.gifts,
          'g-leo-old',
          giftFields('leo', 'Regalo borrado'),
        )
        .delete(clock, Collections.gifts, 'g-leo-old')
        .set(
          clock,
          Collections.gifts,
          'g-late-nora',
          giftFields('nora', 'Tardío para Nora'),
        )
        .set(
          clock,
          Collections.surprises,
          's-nora',
          giftFields('nora', 'Cometa secreta'),
        )
        .set(
          clock,
          Collections.surprises,
          's-old',
          giftFields('nora', 'Sorpresa borrada'),
        )
        .delete(clock, Collections.surprises, 's-old')
        .set(clock, Collections.wishes, 'w-nora', {
          'recipientId': 'nora',
          'authorPersonId': 'nora',
          'suggested': false,
          'title': 'Bicicleta',
          'year': 2026,
          'store': 'Tienda privada colada',
          'giverNote': 'Nota colada',
        })
        .set(clock, Collections.wishes, 'w-removed', {
          'recipientId': 'nora',
          'authorPersonId': 'nora',
          'suggested': false,
          'title': 'Patinete',
          'year': 2026,
        })
        .delete(clock, Collections.wishes, 'w-removed')
        .set(clock, Collections.wishPlans, 'p-nora', {
          'recipientId': 'nora',
          'sourceWishId': 'w-nora',
          'claimantPersonId': 'aritz',
          'title': 'Bicicleta',
          'status': 'bought',
          'plannedCents': 16000,
          'actualCents': 15500,
          'store': 'Tienda secreta del plan',
          'purchaseUrl': 'https://tienda.example/bici',
          'giverNote': 'Nota privada de Aritz',
        })
        .set(clock, Collections.wishPlans, 'p-old', {
          'recipientId': 'nora',
          'sourceWishId': 'w-nora',
          'claimantPersonId': 'aritz',
          'title': 'Otro plan',
          'status': 'decided',
        })
        .delete(clock, Collections.wishPlans, 'p-old')
        .set(clock, Collections.meta, 'm-bad', {'sourceWishId': 'w-nora'})
        .set(clock, 'futurePrivate', 'x1', {'secret': 'oculto'});

    await store.saveDoc(doc);
    await store.saveRegistry(registry);
    await store.saveSyncV2(
      SyncIdentityV2(
        listId: identity.listId,
        deviceId: identity.node,
        syncId: _syncId,
      ),
    );
    await store.saveSyncV2State(
      const V2SyncState(created: true, commonFormatV2: false).toJson(),
    );
    await store.saveSelfRecipient('aritz');
    await family.reloadStoredCandidate();
    return (
      phone: phone,
      exchange: exchange,
      key: key,
      aritzKeys: aritzKeys,
      noraKeys: noraKeys,
      registry: registry,
    );
  }

  /// Activa modo por época (`RG 4` modo 1) sobre el móvil de Aritz ya creado.
  Future<FamilyCandidate> enableRg4EpochMode({
    required FakePhone phone,
    required DeviceKeys aritzKeys,
    required DeviceRegistry registry,
  }) async {
    final store = phone.container.read(familyStoreProvider);
    final family = phone.container.read(familyControllerProvider.notifier);
    final state = await phone.container.read(familyControllerProvider.future);
    final identity = state.identity!;

    await store.saveSyncV2State(
      const V2SyncState(created: true, commonFormatV2: true).toJson(),
    );
    final view = await registry.viewFor(
      me: identity.node,
      mySigningKey: aritzKeys.publicKeys.signing,
      livePeople: livePeopleOf(state.doc),
    );
    final candidate = await FamilyCandidate.generate(
      view,
      keys: aritzKeys,
      syncId: _syncId,
    );
    final keyState = CommonKeyState(
      keyring: FamilyKeyring.empty.withOwnCandidate(candidate),
      revision: 1,
      lastKid: candidate.kid,
    );
    await store.saveCommonKeys(keyState.toJson());
    await store.markCommonKeys();
    await store.raiseCommonFormatFloor(kCommonEnvelopeV4Version);
    await store.saveCommonKeyMode(CommonKeyMode.epoch);
    await family.reloadStoredCandidate();
    return candidate;
  }

  for (final held in [true, false]) {
    test(
      held
          ? 'RX retenido filtra la lápida privada al llegar su candidata'
          : 'RX con HLC futuro conserva el documento y el llavero',
      () async {
        final env = await createAritzRg4SharedSimplePhone();
        await enableRg4EpochMode(
          phone: env.phone,
          aritzKeys: env.aritzKeys,
          registry: env.registry,
        );
        final container = env.phone.container;
        final store = container.read(familyStoreProvider);
        final share = container.read(shareServiceProvider);
        final state = await container.read(familyControllerProvider.future);
        final doc = FamilyDoc(
          listId: state.doc.listId,
          collections: {
            ...state.doc.collections,
            Collections.meta: {...state.doc.collections[Collections.meta]!}
              ..remove('m-bad'),
          },
        );
        await store.saveDoc(doc);
        await container.read(familyControllerProvider.notifier).reloadStoredCandidate();
        final local = (await container.read(
          FutureProvider(AppSyncV2Local.load).future,
        ))!;
        final noraView = await env.registry.viewFor(
          me: 'nora-phone',
          mySigningKey: env.noraKeys.publicKeys.signing,
          livePeople: livePeopleOf(doc),
        );
        final candidate = await FamilyCandidate.generate(
          noraView,
          keys: env.noraKeys,
          syncId: _syncId,
        );
        final package = await FamilyKeyBundle.seal(
          sender: env.noraKeys,
          view: noraView,
          syncId: _syncId,
          toDevice: local.node,
          candidate: candidate,
        );
        final stamp = HlcClock(
          node: noraView.me,
          last: Hlc(
            millis: clock
                .now()
                .add(Duration(days: held ? 0 : 7))
                .millisecondsSinceEpoch,
            counter: 0,
            node: noraView.me,
          ),
        );
        var incoming = FamilyDoc.empty(doc.listId)
            .set(stamp, Collections.meta, kProtocolRecordId, {
              kProtocolVersionField: kSyncProtocolV2,
            })
            .set(
              stamp,
              Collections.gifts,
              'g-new-rx',
              giftFields('leo', 'Tren'),
            );
        if (held) {
          incoming = incoming
              .set(
                stamp,
                Collections.surprises,
                's-nora',
                giftFields('nora', 'Tren'),
              )
              .delete(stamp, Collections.surprises, 's-nora');
        }
        final file = ExchangeFile(
          listId: doc.listId,
          syncId: _syncId,
          records: [for (final r in env.registry.records) r.toJson()],
          packages: held ? const [] : [package.toJson()],
          common: await sealFamilyEnvelopeForTesting(
            doc: incoming,
            candidate: candidate,
            writer: noraView.me,
            writerRecord: noraView.self.recordDigest,
            revision: 3,
            signer: env.noraKeys,
            nonce: secureRandomBytes(12),
            bodyForTesting: Deflate(utf8.encode(incoming.canonicalJson()))
                .getBytes(),
          ),
        ).encode();
        final keys = sha256Hex(utf8.encode(jsonEncode(await store.readCommonKeys())));
        await expectLater(
          share.importEnvelopeBytes(file),
          held
              ? throwsA(isA<ExchangeMissingKeyException>())
              : throwsA(isA<ImportClockDriftException>()),
        );
        expect((await local.common()).canonicalJson(), doc.canonicalJson());
        if (!held) {
          expect(
            sha256Hex(utf8.encode(jsonEncode(await store.readCommonKeys()))),
            keys,
          );
          expect(await local.readRetainedCommons(), isEmpty);
          return;
        }
        expect((await local.readRetainedCommons()).single.fromFile, isTrue);
        final worker = MigrationTestWorker()
          ..version = 5
          ..floor = 4
          ..mode = 1
          ..registry = env.registry.toJson()
          ..capabilities.addAll({local.node: 4, noraView.me: 4})
          ..packages = [package.toJson()]
          ..common = await sealCommonEnvelopeV4Epoch(
            doc: doc,
            candidate: candidate,
            writer: noraView.self,
            revision: 4,
            signer: env.noraKeys,
            purpose: FamilyDocPurpose.sync,
          );
        await SyncV2Engine(
          local: local,
          transport: worker,
          withinLock: container.read(v2FamilyLockProvider).run,
        ).sync();
        final after = await local.common();
        expect(after.record(Collections.gifts, 'g-new-rx')?['title'], 'Tren');
        expect(
          after.record(Collections.surprises, 's-nora')?.isDeleted,
          isFalse,
        );
        expect(await local.readRetainedCommons(), isEmpty);
      },
    );
  }

  test(
    'RG 4 modo simple: la copia `.gifthuddle` exportada por Aritz (que sí ve '
    'sorpresas y planes de Nora) excluye sorpresas, planes, lápidas privadas '
    'y campos privados, y conserva deseos visibles y regalos ordinarios',
    () async {
      final env = await createAritzRg4SharedSimplePhone();
      final family = env.phone.container.read(familyControllerProvider.notifier);
      final state = await env.phone.container.read(
        familyControllerProvider.future,
      );
      final listId = state.identity!.listId;

      // Aritz sí ve la sorpresa y el plan de Nora en su PersonView aprobada.
      final personView = await family.currentPersonView();
      expect(personView, isNotNull);
      expect(personView!.hasApprovedIdentity, isTrue);
      expect(
        personView.doc.record(Collections.surprises, 's-nora'),
        isNotNull,
      );
      expect(
        personView.doc.record(Collections.wishPlans, 'p-nora'),
        isNotNull,
      );

      final exported = await env.phone.container
          .read(shareServiceProvider)
          .exportEnvelope();
      expect(exported.path, endsWith('.gifthuddle'));
      final bytes = await exported.readAsBytes();
      expect(detectExchangeFileFormat(bytes), ExchangeFileFormat.simpleCopy);
      expect(bytes.sublist(0, 3), [0x52, 0x47, kFileEnvelopeVersion]);

      final opened = await open(
        bytes,
        key: env.key,
        expectedListId: listId,
        acceptFileVersion: true,
      );
      final doc = FamilyDoc.fromJson(opened.doc);
      final raw = jsonEncode(opened.doc);

      expect(doc.collections.containsKey(Collections.surprises), isFalse);
      expect(doc.collections.containsKey(Collections.wishPlans), isFalse);
      expect(
        doc.collections.containsKey(Collections.surpriseConflicts),
        isFalse,
      );
      expect(doc.collections.containsKey('futurePrivate'), isFalse);
      expect(doc.record(Collections.gifts, 'g-late-nora'), isNull);
      expect(doc.record(Collections.meta, 'm-bad'), isNull);

      expect(doc.record(Collections.gifts, 'g-leo')?['title'], 'Puzle de Leo');
      expect(doc.record(Collections.gifts, 'g-leo-old')?.isDeleted, isTrue);
      final wish = doc.record(Collections.wishes, 'w-nora');
      expect(wish, isNotNull);
      expect(wish!['title'], 'Bicicleta');
      expect(wish['store'], isNull);
      expect(wish['giverNote'], isNull);
      expect(doc.record(Collections.wishes, 'w-removed')?.isDeleted, isTrue);

      for (final secret in [
        'Cometa secreta',
        'Sorpresa borrada',
        'Tardío para Nora',
        'Tienda secreta del plan',
        'Tienda privada colada',
        'Nota colada',
        'Nota privada de Aritz',
        'tienda.example',
        'sourceWishId',
        'claimantPersonId',
        'purchaseUrl',
        'giverNote',
        's-nora',
        's-old',
        'p-nora',
        'p-old',
        'futurePrivate',
      ]) {
        expect(raw, isNot(contains(secret)), reason: secret);
      }

      // El documento local íntegro de Aritz no pierde sorpresas ni planes.
      final after = await env.phone.container.read(
        familyControllerProvider.future,
      );
      expect(after.doc.record(Collections.surprises, 's-nora'), isNotNull);
      expect(after.doc.record(Collections.wishPlans, 'p-nora'), isNotNull);
    },
  );

  test(
    'familia nueva RG 4 local (sin sincronización v2): exporta RG 3 sin '
    'sorpresas ni planes e importa RG 1 y RG 3',
    () async {
      final exchange = _FakeExchange(tempDir);
      final phone = FakePhone(
        temp: tempDir,
        extraOverrides: [
          documentExchangeProvider.overrideWithValue(exchange),
          linkSourceProvider.overrideWithValue(_NoLinks()),
        ],
      );
      addTearDown(phone.dispose);
      final family = phone.container.read(familyControllerProvider.notifier);
      await family.createFamily(deviceName: 'Móvil de Aritz');
      final initial = await phone.container.read(
        familyControllerProvider.future,
      );
      final identity = initial.identity!;
      final key = family.familyKey!;
      final store = phone.container.read(familyStoreProvider);
      final clock = HlcClock(node: identity.node);

      final doc = initial.doc
          .set(clock, Collections.recipients, 'leo', {
            'name': 'Leo',
            'colorIndex': 0,
            'archived': false,
          })
          .set(clock, Collections.gifts, 'g-leo', giftFields('leo', 'Tren'))
          .set(
            clock,
            Collections.surprises,
            's-local',
            giftFields('leo', 'Sorpresa local'),
          );
      await store.saveDoc(doc);
      await family.reloadStoredCandidate();

      final share = phone.container.read(shareServiceProvider);
      final bytes = await share.buildEnvelope();
      expect(detectExchangeFileFormat(bytes), ExchangeFileFormat.simpleCopy);
      final opened = await open(
        bytes,
        key: key,
        expectedListId: identity.listId,
        acceptFileVersion: true,
      );
      final exportedDoc = FamilyDoc.fromJson(opened.doc);
      expect(exportedDoc.record(Collections.gifts, 'g-leo')?['title'], 'Tren');
      expect(exportedDoc.collections.containsKey(Collections.surprises), isFalse);

      // Importa un RG 1 y un RG 3 con cambios distinguibles y comprueba que
      // ambos llegan al documento local.
      final peerClock = HlcClock(node: 'peer-local');
      final fromRg1 = FamilyDoc.empty(identity.listId).set(
        peerClock,
        Collections.gifts,
        'g-local-rg1',
        giftFields('leo', 'Camión desde RG 1'),
      );
      final rg1Bytes = await seal(
        doc: fromRg1.toJson(),
        listId: identity.listId,
        fromNode: 'peer-rg1',
        at: '',
        key: key,
        version: kSimpleEnvelopeVersion,
      );
      expect(detectExchangeFileFormat(rg1Bytes), ExchangeFileFormat.legacySimple);

      final fromRg3 = FamilyDoc.empty(identity.listId)
          .set(
            peerClock,
            Collections.gifts,
            'g-local-rg3',
            giftFields('leo', 'Cometa desde RG 3'),
          )
          .set(peerClock, Collections.wishes, 'w-local-rg3', {
            'recipientId': 'leo',
            'authorPersonId': 'leo',
            'suggested': false,
            'title': 'Patines',
            'year': 2026,
          });
      final rg3Bytes = await seal(
        doc: fromRg3.toJson(),
        listId: identity.listId,
        fromNode: 'peer-rg3',
        at: '',
        key: key,
        version: kFileEnvelopeVersion,
        pendingGiftTransfers: const {},
      );
      expect(detectExchangeFileFormat(rg3Bytes), ExchangeFileFormat.simpleCopy);

      await share.importEnvelopeBytes(rg1Bytes);
      await share.importEnvelopeBytes(rg3Bytes);

      final afterState = await phone.container.read(
        familyControllerProvider.future,
      );
      final storedDoc = (await store.load())!.doc;
      for (final merged in [afterState.doc, storedDoc]) {
        expect(merged.record(Collections.gifts, 'g-leo')?['title'], 'Tren');
        expect(
          merged.record(Collections.gifts, 'g-local-rg1')?['title'],
          'Camión desde RG 1',
        );
        expect(
          merged.record(Collections.gifts, 'g-local-rg3')?['title'],
          'Cometa desde RG 3',
        );
        expect(merged.record(Collections.wishes, 'w-local-rg3')?['title'], 'Patines');
        expect(merged.record(Collections.surprises, 's-local')?['title'], 'Sorpresa local');
      }
    },
  );

  test(
    'RG 4 modo simple: importa `.gifthuddle` y `.regalos` en ambos formatos '
    '(`RG 1` y `RG 3`) decidiendo por bytes, y sanea sorpresas/planes colados',
    () async {
      final env = await createAritzRg4SharedSimplePhone();
      final share = env.phone.container.read(shareServiceProvider);
      final state = await env.phone.container.read(
        familyControllerProvider.future,
      );
      final listId = state.identity!.listId;
      final peerClock = HlcClock(node: 'peer-node');

      // Copia heredada RG 1 guardada con extensión nueva `.gifthuddle`,
      // intentando además colar una lápida sobre la sorpresa local de Aritz.
      final legacyDoc = FamilyDoc.empty(listId)
          .set(
            peerClock,
            Collections.gifts,
            'g-from-rg1',
            giftFields('leo', 'Desde RG 1'),
          )
          .delete(peerClock, Collections.surprises, 's-nora')
          .set(
            peerClock,
            Collections.surprises,
            's-injected-1',
            giftFields('nora', 'Sorpresa colada RG 1'),
          )
          .set(peerClock, Collections.wishPlans, 'p-injected-1', {
            'recipientId': 'nora',
            'sourceWishId': 'w-nora',
            'claimantPersonId': 'leo',
            'title': 'Plan colado',
            'status': 'decided',
          });
      final rg1Bytes = await _handSealSimple(
        doc: legacyDoc,
        fromNode: 'peer-node',
        key: env.key,
        version: kSimpleEnvelopeVersion,
      );
      expect(
        detectExchangeFileFormat(rg1Bytes),
        ExchangeFileFormat.legacySimple,
      );

      // Copia nueva RG 3 guardada con extensión heredada `.regalos`.
      final currentDoc = FamilyDoc.empty(listId)
          .set(
            peerClock,
            Collections.gifts,
            'g-from-rg3',
            giftFields('leo', 'Desde RG 3'),
          )
          .set(peerClock, Collections.wishes, 'w-from-rg3', {
            'recipientId': 'leo',
            'authorPersonId': 'leo',
            'suggested': false,
            'title': 'Telescopio',
            'year': 2026,
          })
          .set(
            peerClock,
            Collections.surprises,
            's-injected-3',
            giftFields('nora', 'Sorpresa colada RG 3'),
          );
      final rg3Bytes = await _handSealSimple(
        doc: currentDoc,
        fromNode: 'peer-node',
        key: env.key,
        version: kFileEnvelopeVersion,
      );
      expect(detectExchangeFileFormat(rg3Bytes), ExchangeFileFormat.simpleCopy);

      // Extensiones cruzadas: RG 1 como `.gifthuddle` y RG 3 como `.regalos`.
      final rg1AsGifthuddle = File(
        '${tempDir.path}${Platform.pathSeparator}legacy.gifthuddle',
      )..writeAsBytesSync(rg1Bytes);
      final rg3AsRegalos = File(
        '${tempDir.path}${Platform.pathSeparator}current.regalos',
      )..writeAsBytesSync(rg3Bytes);

      await share.importEnvelopeFile(XFile(rg1AsGifthuddle.path));
      await share.importEnvelopeFile(XFile(rg3AsRegalos.path));

      // También por el canal entrante (`IncomingShareController`), que decide
      // solo por los bytes.
      env.phone.container.read(incomingShareProvider);
      await pumpEventQueue();
      expect(env.exchange.receive, isNotNull);

      final viaIncomingDoc = FamilyDoc.empty(listId).set(
        peerClock,
        Collections.gifts,
        'g-incoming',
        giftFields('leo', 'Desde canal entrante'),
      );
      final viaIncomingBytes = await seal(
        doc: viaIncomingDoc.toJson(),
        listId: listId,
        fromNode: 'peer-node',
        at: '',
        key: env.key,
        version: kFileEnvelopeVersion,
        pendingGiftTransfers: const {},
      );
      await env.exchange.receive!(viaIncomingBytes);
      // Es para la lista de este móvil y puede borrar: primero se pregunta.
      expect(
        env.phone.container.read(incomingShareProvider),
        isA<IncomingNeedsGroup>(),
      );
      final sharing = env.phone.container.read(incomingShareProvider.notifier);
      sharing.consume();
      await sharing.importConfirmed(viaIncomingBytes);
      expect(
        env.phone.container.read(incomingShareProvider),
        isA<IncomingImported>(),
      );

      final after = await env.phone.container.read(
        familyControllerProvider.future,
      );
      expect(
        after.doc.record(Collections.gifts, 'g-from-rg1')?['title'],
        'Desde RG 1',
      );
      expect(
        after.doc.record(Collections.gifts, 'g-from-rg3')?['title'],
        'Desde RG 3',
      );
      expect(
        after.doc.record(Collections.gifts, 'g-incoming')?['title'],
        'Desde canal entrante',
      );
      expect(
        after.doc.record(Collections.wishes, 'w-from-rg3')?['title'],
        'Telescopio',
      );
      // Ninguna sorpresa ni plan colado entró, y la sorpresa local sigue viva.
      expect(
        after.doc.record(Collections.surprises, 's-nora')?.isDeleted,
        isFalse,
      );
      expect(
        after.doc.record(Collections.surprises, 's-nora')?['title'],
        'Cometa secreta',
      );
      expect(after.doc.record(Collections.surprises, 's-injected-1'), isNull);
      expect(after.doc.record(Collections.surprises, 's-injected-3'), isNull);
      expect(after.doc.record(Collections.wishPlans, 'p-injected-1'), isNull);
    },
  );

  test(
    'RG 4 modo simple: los imports rechazados (RG 4, RX, otra lista, clave '
    'errónea, basura, protocolo desconocido) no modifican la lista local',
    () async {
      final env = await createAritzRg4SharedSimplePhone();
      final share = env.phone.container.read(shareServiceProvider);
      final store = env.phone.container.read(familyStoreProvider);
      final beforeState = await env.phone.container.read(
        familyControllerProvider.future,
      );
      final listId = beforeState.identity!.listId;
      final beforeDoc = beforeState.doc.canonicalJson();

      final validRg4Doc = FamilyDoc.empty(listId).set(
        HlcClock(node: beforeState.identity!.node),
        Collections.surprises,
        's-rg4',
        giftFields('nora', 'Sorpresa RG 4'),
      );
      final rg4Simple = await sealCommonEnvelopeV4Simple(
        doc: validRg4Doc,
        syncId: _syncId,
        writer: beforeState.identity!.node,
        revision: 1,
        familyKey: env.key,
        purpose: FamilyDocPurpose.sync,
      );
      final wrongList = await seal(
        doc: FamilyDoc.empty('otra-lista').toJson(),
        listId: 'otra-lista',
        fromNode: 'peer',
        at: '',
        key: env.key,
        version: kFileEnvelopeVersion,
        pendingGiftTransfers: const {},
      );
      final wrongKey = await seal(
        doc: FamilyDoc.empty(listId).toJson(),
        listId: listId,
        fromNode: 'peer',
        at: '',
        key: await FamilyKey.generate(),
        version: kFileEnvelopeVersion,
        pendingGiftTransfers: const {},
      );
      final badProtocolDoc = FamilyDoc.empty(listId).set(
        HlcClock(node: 'peer'),
        Collections.meta,
        kProtocolRecordId,
        {kProtocolVersionField: 99},
      );
      final badProtocol = await seal(
        doc: badProtocolDoc.toJson(),
        listId: listId,
        fromNode: 'peer',
        at: '',
        key: env.key,
        version: kFileEnvelopeVersion,
        pendingGiftTransfers: const {},
      );
      final fakeRx = ExchangeFile(
        listId: listId,
        syncId: _syncId,
        records: const [],
        packages: const [],
        common: Uint8List.fromList([0x52, 0x47, 2, ...List.filled(120, 0)]),
      ).encode();

      await expectLater(
        share.importEnvelopeBytes(rg4Simple),
        throwsA(isA<EnvelopeFormatException>()),
      );
      await expectLater(
        share.importEnvelopeBytes(fakeRx),
        throwsA(isA<ExchangeNotReadyException>()),
      );
      await expectLater(
        share.importEnvelopeBytes(wrongList),
        throwsA(isA<EnvelopeWrongListException>()),
      );
      await expectLater(
        share.importEnvelopeBytes(wrongKey),
        throwsA(isA<EnvelopeAuthException>()),
      );
      await expectLater(
        share.importEnvelopeBytes(badProtocol),
        throwsA(isA<EnvelopeFormatException>()),
      );
      await expectLater(
        share.importEnvelopeBytes(Uint8List.fromList([1, 2, 3, 4])),
        throwsA(isA<EnvelopeFormatException>()),
      );

      // También por IncomingShareController: publica IncomingFailed sin mutar.
      env.phone.container.read(incomingShareProvider);
      await pumpEventQueue();
      await env.exchange.receive!(rg4Simple);
      expect(
        env.phone.container.read(incomingShareProvider),
        isA<IncomingFailed>().having(
          (e) => e.error,
          'error',
          isA<EnvelopeFormatException>(),
        ),
      );

      final afterState = await env.phone.container.read(
        familyControllerProvider.future,
      );
      expect(afterState.doc.canonicalJson(), beforeDoc);
      expect((await store.load())!.doc.canonicalJson(), beforeDoc);
      expect(await store.readCommonFormatFloor(), kCommonEnvelopeV4Version);
    },
  );

  test(
    'RG 4 modo por época: ShareService exporta RX 2 sin sorpresas ni planes, '
    'importa RX 1 y RX 2 con `.gifthuddle` y `.regalos`, y rechaza copias '
    'simples, RG 4, otra generación y firma inválida sin mutar la lista',
    () async {
      final env = await createAritzRg4SharedSimplePhone();
      final candidate = await enableRg4EpochMode(
        phone: env.phone,
        aritzKeys: env.aritzKeys,
        registry: env.registry,
      );
      final share = env.phone.container.read(shareServiceProvider);
      final state = await env.phone.container.read(
        familyControllerProvider.future,
      );
      final listId = state.identity!.listId;
      final noraView = await env.registry.viewFor(
        me: 'nora-phone',
        mySigningKey: env.noraKeys.publicKeys.signing,
        livePeople: livePeopleOf(state.doc),
      );

      // Exporta RX 2 desde Aritz y comprueba abriendo el RG 2 interior que no
      // lleva sorpresas, planes ni campos privados.
      final exportedBytes = await share.buildEnvelope();
      expect(
        detectExchangeFileFormat(exportedBytes),
        ExchangeFileFormat.signedExchange,
      );
      final openedExport = await openFamilyEnvelope(
        ExchangeFile.parse(exportedBytes).common,
        expectedListId: listId,
        expectedSyncId: _syncId,
        resolveWriter: commonWriterResolver(noraView, env.registry),
        keyring: FamilyKeyring.empty.withOwnCandidate(candidate),
      );
      expect(
        openedExport.doc.collections.containsKey(Collections.surprises),
        isFalse,
      );
      expect(
        openedExport.doc.collections.containsKey(Collections.wishPlans),
        isFalse,
      );
      expect(openedExport.doc.record(Collections.gifts, 'g-late-nora'), isNull);
      expect(
        openedExport.doc.record(Collections.gifts, 'g-leo')?['title'],
        'Puzle de Leo',
      );
      expect(
        openedExport.doc.record(Collections.wishes, 'w-nora')?['title'],
        'Bicicleta',
      );

      // Nora firma un RX 2 y un RX 1 válidos con regalos ordinarios para Leo.
      final noraClock = HlcClock(node: 'nora-phone');
      final fromNoraRx2Doc = FamilyDoc.empty(listId)
          .set(noraClock, Collections.meta, kProtocolRecordId, {
            kProtocolVersionField: kSyncProtocolV2,
          })
          .set(
            noraClock,
            Collections.gifts,
            'g-from-rx2',
            giftFields('leo', 'Desde RX 2'),
          );
      final innerRx2 = await sealFamilyEnvelope(
        doc: fromNoraRx2Doc,
        candidate: candidate,
        writer: noraView.self,
        revision: 3,
        signer: env.noraKeys,
        purpose: FamilyDocPurpose.exchange,
        pendingGiftTransfers: const {},
      );
      final rx2Bytes = ExchangeFile(
        listId: listId,
        syncId: _syncId,
        records: [for (final r in env.registry.records) r.toJson()],
        packages: const [],
        common: innerRx2,
      ).encode();

      final fromNoraRx1Doc = FamilyDoc.empty(listId)
          .set(noraClock, Collections.meta, kProtocolRecordId, {
            kProtocolVersionField: kSyncProtocolV2,
          })
          .set(
            noraClock,
            Collections.gifts,
            'g-from-rx1',
            giftFields('leo', 'Desde RX 1'),
          );
      final innerRx1 = await sealFamilyEnvelope(
        doc: fromNoraRx1Doc,
        candidate: candidate,
        writer: noraView.self,
        revision: 4,
        signer: env.noraKeys,
        purpose: FamilyDocPurpose.exchange,
        pendingGiftTransfers: const {},
      );
      final rx1Bytes = _asRx1(
        ExchangeFile(
          listId: listId,
          syncId: _syncId,
          records: [for (final r in env.registry.records) r.toJson()],
          packages: const [],
          common: innerRx1,
        ).encode(),
      );

      // Ambas extensiones: RX 1 como `.gifthuddle` y RX 2 como `.regalos`.
      final rx1File = File(
        '${tempDir.path}${Platform.pathSeparator}rx1.gifthuddle',
      )..writeAsBytesSync(rx1Bytes);
      final rx2File = File(
        '${tempDir.path}${Platform.pathSeparator}rx2.regalos',
      )..writeAsBytesSync(rx2Bytes);
      await share.importEnvelopeFile(XFile(rx1File.path));
      await share.importEnvelopeFile(XFile(rx2File.path));

      final afterValid = await env.phone.container.read(
        familyControllerProvider.future,
      );
      expect(
        afterValid.doc.record(Collections.gifts, 'g-from-rx1')?['title'],
        'Desde RX 1',
      );
      expect(
        afterValid.doc.record(Collections.gifts, 'g-from-rx2')?['title'],
        'Desde RX 2',
      );
      final snapshot = afterValid.doc.canonicalJson();

      // Rechazos sin mutación: copia simple RG 1 y RG 3, RG 4, otra generación
      // y firma manipulada.
      final simpleRg3 = await seal(
        doc: fromNoraRx2Doc.toJson(),
        listId: listId,
        fromNode: 'nora-phone',
        at: '',
        key: env.key,
        version: kFileEnvelopeVersion,
        pendingGiftTransfers: const {},
      );
      final simpleRg1 = await seal(
        doc: fromNoraRx2Doc.toJson(),
        listId: listId,
        fromNode: 'nora-phone',
        at: '',
        key: env.key,
        version: kSimpleEnvelopeVersion,
      );
      final validRg4EpochDoc = FamilyDoc.empty(listId).set(
        noraClock,
        Collections.surprises,
        's-rg4-epoch',
        giftFields('nora', 'Sorpresa RG 4 época'),
      );
      final rg4Epoch = await sealCommonEnvelopeV4Epoch(
        doc: validRg4EpochDoc,
        candidate: candidate,
        writer: noraView.self,
        revision: 5,
        signer: env.noraKeys,
        purpose: FamilyDocPurpose.sync,
      );
      final otherGen = ExchangeFile(
        listId: listId,
        syncId: 'WllZWllZWllZWllZWllZWQ',
        records: [for (final r in env.registry.records) r.toJson()],
        packages: const [],
        common: innerRx2,
      ).encode();
      final badSigInner = Uint8List.fromList(innerRx2);
      badSigInner[badSigInner.length - 1] ^= 0xFF;
      final badSigRx = ExchangeFile(
        listId: listId,
        syncId: _syncId,
        records: [for (final r in env.registry.records) r.toJson()],
        packages: const [],
        common: badSigInner,
      ).encode();

      await expectLater(
        share.importEnvelopeBytes(simpleRg3),
        throwsA(isA<ExchangeLegacyFileException>()),
      );
      await expectLater(
        share.importEnvelopeBytes(simpleRg1),
        throwsA(isA<ExchangeLegacyFileException>()),
      );
      await expectLater(
        share.importEnvelopeBytes(rg4Epoch),
        throwsA(isA<EnvelopeFormatException>()),
      );
      await expectLater(
        share.importEnvelopeBytes(otherGen),
        throwsA(isA<ExchangeGenerationException>()),
      );
      await expectLater(
        share.importEnvelopeBytes(badSigRx),
        throwsA(isA<EnvelopeAuthException>()),
      );

      final afterRejected = await env.phone.container.read(
        familyControllerProvider.future,
      );
      expect(afterRejected.doc.canonicalJson(), snapshot);
    },
  );

  test(
    'P1 · dos móviles (Aritz y Nora) sin política publicada: las copias RG 3 '
    'y RX de Aritz excluyen el regalo tardío para Nora',
    () async {
      final env = await createAritzRg4SharedSimplePhone(
        publishNoraPolicy: false,
      );
      final state = await env.phone.container.read(
        familyControllerProvider.future,
      );
      final listId = state.identity!.listId;
      final share = env.phone.container.read(shareServiceProvider);

      // Solo Aritz y Nora tienen móvil, y Nora no tiene política publicada:
      // en el de Aritz `accompanied('nora')` da false, pero Nora sí está
      // protegida por ser persona con dispositivo.
      expect(publishedPolicy(state.doc, 'nora'), isNull);
      final aritzView = await env.registry.viewFor(
        me: state.identity!.node,
        mySigningKey: env.aritzKeys.publicKeys.signing,
        livePeople: livePeopleOf(state.doc),
      );
      expect(aritzView.devicePeople, {'aritz', 'nora'});
      expect(aritzView.accompanied('nora'), isFalse);

      // Exportación RG 3 (RG 4 modo 0).
      final rg3Bytes = await share.buildEnvelope();
      expect(detectExchangeFileFormat(rg3Bytes), ExchangeFileFormat.simpleCopy);
      final openedRg3 = await open(
        rg3Bytes,
        key: env.key,
        expectedListId: listId,
        acceptFileVersion: true,
      );
      final rg3Doc = FamilyDoc.fromJson(openedRg3.doc);
      expect(rg3Doc.record(Collections.gifts, 'g-late-nora'), isNull);
      expect(jsonEncode(openedRg3.doc), isNot(contains('Tardío para Nora')));
      expect(rg3Doc.record(Collections.gifts, 'g-leo')?['title'], 'Puzle de Leo');

      // Exportación RX (RG 4 modo 1) con los mismos dos móviles y sin política.
      final candidate = await enableRg4EpochMode(
        phone: env.phone,
        aritzKeys: env.aritzKeys,
        registry: env.registry,
      );
      final noraView = await env.registry.viewFor(
        me: 'nora-phone',
        mySigningKey: env.noraKeys.publicKeys.signing,
        livePeople: livePeopleOf(state.doc),
      );
      final rxBytes = await share.buildEnvelope();
      expect(
        detectExchangeFileFormat(rxBytes),
        ExchangeFileFormat.signedExchange,
      );
      final openedRx = await openFamilyEnvelope(
        ExchangeFile.parse(rxBytes).common,
        expectedListId: listId,
        expectedSyncId: _syncId,
        resolveWriter: commonWriterResolver(noraView, env.registry),
        keyring: FamilyKeyring.empty.withOwnCandidate(candidate),
      );
      expect(openedRx.doc.record(Collections.gifts, 'g-late-nora'), isNull);
      expect(
        jsonEncode(openedRx.doc.toJson()),
        isNot(contains('Tardío para Nora')),
      );
      expect(
        openedRx.doc.record(Collections.gifts, 'g-leo')?['title'],
        'Puzle de Leo',
      );
    },
  );

  test(
    'P1 · la importación RG 1, RG 3 y RX descarta regalos pendientes de '
    'traslado para Nora aunque la política del fichero falte o esté '
    'desactualizada',
    () async {
      final env = await createAritzRg4SharedSimplePhone();
      final share = env.phone.container.read(shareServiceProvider);
      final state = await env.phone.container.read(
        familyControllerProvider.future,
      );
      final listId = state.identity!.listId;

      // Fichero RG 3 sin política para Nora y sin sorpresa con ese ID.
      final peerClock = HlcClock(node: 'peer-node');
      final absentPolicyDoc = FamilyDoc.empty(listId)
          .set(peerClock, Collections.meta, kProtocolRecordId, {
            kProtocolVersionField: kSyncProtocolV2,
          })
          .set(
            peerClock,
            Collections.gifts,
            'g-in-nora-absent',
            giftFields('nora', 'Regalo colado sin política'),
          )
          .set(
            peerClock,
            Collections.gifts,
            'g-in-leo-1',
            giftFields('leo', 'Regalo válido 1'),
          );
      final rg3Absent = await _handSealSimple(
        doc: absentPolicyDoc,
        fromNode: 'peer-node',
        key: env.key,
        version: kFileEnvelopeVersion,
      );

      // Fichero RG 1 con política desactualizada (hideOwnGifts: false, rev: 0)
      // escrita con una marca anterior a la política local.
      final stalePolicyDoc = withClock(
        Clock.fixed(DateTime.now().subtract(const Duration(minutes: 5))),
        () {
          final oldClock = HlcClock(node: 'peer-old');
          return writePublishedPolicy(
                FamilyDoc.empty(listId),
                oldClock,
                'nora',
                const PolicyState(hideOwnGifts: false, rev: 0),
              )
              .set(
                oldClock,
                Collections.gifts,
                'g-in-nora-stale',
                giftFields('nora', 'Regalo colado política vieja'),
              )
              .set(
                oldClock,
                Collections.gifts,
                'g-in-leo-2',
                giftFields('leo', 'Regalo válido 2'),
              );
        },
      );
      final rg1Stale = await _handSealSimple(
        doc: stalePolicyDoc,
        fromNode: 'peer-old',
        key: env.key,
        version: kSimpleEnvelopeVersion,
      );

      await share.importEnvelopeBytes(rg3Absent);
      await share.importEnvelopeBytes(rg1Stale);

      final afterSimple = await env.phone.container.read(
        familyControllerProvider.future,
      );
      expect(
        afterSimple.doc.record(Collections.gifts, 'g-in-nora-absent'),
        isNull,
      );
      expect(
        afterSimple.doc.record(Collections.gifts, 'g-in-nora-stale'),
        isNull,
      );
      expect(
        afterSimple.doc.record(Collections.gifts, 'g-in-leo-1')?['title'],
        'Regalo válido 1',
      );
      expect(
        afterSimple.doc.record(Collections.gifts, 'g-in-leo-2')?['title'],
        'Regalo válido 2',
      );
      expect(publishedPolicy(afterSimple.doc, 'nora')?.hideOwnGifts, isTrue);

      // Ahora en RG 4 modo 1 (RX): el fichero firmado no trae política de Nora
      // (y otro trae política desactualizada) pero incluye un regalo vivo para
      // ella sin sorpresa con el mismo ID.
      final candidate = await enableRg4EpochMode(
        phone: env.phone,
        aritzKeys: env.aritzKeys,
        registry: env.registry,
      );
      final noraView = await env.registry.viewFor(
        me: 'nora-phone',
        mySigningKey: env.noraKeys.publicKeys.signing,
        livePeople: livePeopleOf(afterSimple.doc),
      );
      final noraClock = HlcClock(node: 'nora-phone');
      final rxAbsentDoc = FamilyDoc.empty(listId)
          .set(noraClock, Collections.meta, kProtocolRecordId, {
            kProtocolVersionField: kSyncProtocolV2,
          })
          .set(
            noraClock,
            Collections.gifts,
            'g-rx-nora-absent',
            giftFields('nora', 'Regalo RX sin política'),
          )
          .set(
            noraClock,
            Collections.gifts,
            'g-rx-leo',
            giftFields('leo', 'Regalo RX válido'),
          );
      final rxBytes = ExchangeFile(
        listId: listId,
        syncId: _syncId,
        records: [for (final r in env.registry.records) r.toJson()],
        packages: const [],
        common: await sealFamilyEnvelope(
          doc: rxAbsentDoc,
          candidate: candidate,
          writer: noraView.self,
          revision: 7,
          signer: env.noraKeys,
          purpose: FamilyDocPurpose.exchange,
          pendingGiftTransfers: const {},
        ),
      ).encode();

      await share.importEnvelopeBytes(rxBytes);
      final afterRx = await env.phone.container.read(
        familyControllerProvider.future,
      );
      expect(afterRx.doc.record(Collections.gifts, 'g-rx-nora-absent'), isNull);
      expect(
        afterRx.doc.record(Collections.gifts, 'g-rx-leo')?['title'],
        'Regalo RX válido',
      );
    },
  );

  test(
    'P1 · RG 4 decide el canal solo por el modo persistido de la generación '
    '(ignora indicios heredados contradictorios y bloquea si el modo falta)',
    () async {
      // 1) Modo 0 persistido con los tres indicios heredados de modo 1
      // activos (commonFormatV2, marca y llavero común).
      final simpleEnv = await createAritzRg4SharedSimplePhone();
      final simpleStore = simpleEnv.phone.container.read(familyStoreProvider);
      final simpleShare = simpleEnv.phone.container.read(shareServiceProvider);
      final simpleState = await simpleEnv.phone.container.read(
        familyControllerProvider.future,
      );
      final simpleListId = simpleState.identity!.listId;
      final simpleView = await simpleEnv.registry.viewFor(
        me: simpleState.identity!.node,
        mySigningKey: simpleEnv.aritzKeys.publicKeys.signing,
        livePeople: livePeopleOf(simpleState.doc),
      );
      final candidate = await FamilyCandidate.generate(
        simpleView,
        keys: simpleEnv.aritzKeys,
        syncId: _syncId,
      );
      await simpleStore.saveSyncV2State(
        const V2SyncState(created: true, commonFormatV2: true).toJson(),
      );
      await simpleStore.saveCommonKeys(
        CommonKeyState(
          keyring: FamilyKeyring.empty.withOwnCandidate(candidate),
          revision: 1,
          lastKid: candidate.kid,
        ).toJson(),
      );
      await simpleStore.markCommonKeys();
      expect(await simpleStore.readCommonKeyMode(), CommonKeyMode.simple);

      // Exporta RG 3 (no RX) pese a los tres indicios contradictorios.
      final exportedSimple = await simpleShare.buildEnvelope();
      expect(
        detectExchangeFileFormat(exportedSimple),
        ExchangeFileFormat.simpleCopy,
      );

      // Importa RG 3 y rechaza RX sin mutar.
      final peerClock = HlcClock(node: 'peer-node');
      final rg3Doc = FamilyDoc.empty(simpleListId).set(
        peerClock,
        Collections.gifts,
        'g-mode0-ok',
        giftFields('leo', 'Entra en modo 0'),
      );
      final rg3Bytes = await seal(
        doc: rg3Doc.toJson(),
        listId: simpleListId,
        fromNode: 'peer-node',
        at: '',
        key: simpleEnv.key,
        version: kFileEnvelopeVersion,
        pendingGiftTransfers: const {},
      );
      await simpleShare.importEnvelopeBytes(rg3Bytes);
      expect(
        (await simpleEnv.phone.container.read(
          familyControllerProvider.future,
        )).doc.record(Collections.gifts, 'g-mode0-ok')?['title'],
        'Entra en modo 0',
      );
      final noraSimpleView = await simpleEnv.registry.viewFor(
        me: 'nora-phone',
        mySigningKey: simpleEnv.noraKeys.publicKeys.signing,
        livePeople: livePeopleOf(simpleState.doc),
      );
      final rxForSimple = ExchangeFile(
        listId: simpleListId,
        syncId: _syncId,
        records: [for (final r in simpleEnv.registry.records) r.toJson()],
        packages: const [],
        common: await sealFamilyEnvelope(
          doc: rg3Doc,
          candidate: candidate,
          writer: noraSimpleView.self,
          revision: 2,
          signer: simpleEnv.noraKeys,
          purpose: FamilyDocPurpose.exchange,
          pendingGiftTransfers: const {},
        ),
      ).encode();
      await expectLater(
        simpleShare.importEnvelopeBytes(rxForSimple),
        throwsA(isA<ExchangeNotReadyException>()),
      );

      // 2) Modo 1 persistido SIN ninguno de los tres indicios heredados
      // (commonFormatV2 == false, sin marca y sin llavero común).
      final epochEnv = await createAritzRg4SharedSimplePhone();
      final epochStore = epochEnv.phone.container.read(familyStoreProvider);
      final epochShare = epochEnv.phone.container.read(shareServiceProvider);
      final epochState = await epochEnv.phone.container.read(
        familyControllerProvider.future,
      );
      final epochListId = epochState.identity!.listId;
      await epochStore.saveCommonKeyMode(CommonKeyMode.epoch);
      expect(await epochStore.readCommonKeyMode(), CommonKeyMode.epoch);
      expect(await epochStore.commonKeysMarked(), isFalse);
      expect(await epochStore.readCommonKeys(), isNull);
      expect(
        V2SyncState.fromJson(await epochStore.readSyncV2State()).commonFormatV2,
        isFalse,
      );
      final beforeEpoch = epochState.doc.canonicalJson();
      final revokedRg3 = await seal(
        doc: FamilyDoc.empty(epochListId)
            .set(
              peerClock,
              Collections.gifts,
              'g-revoked',
              giftFields('leo', 'Trampa RG 3'),
            )
            .toJson(),
        listId: epochListId,
        fromNode: 'revoked-phone',
        at: '',
        key: epochEnv.key,
        version: kFileEnvelopeVersion,
        pendingGiftTransfers: const {},
      );
      final revokedRg1 = await seal(
        doc: FamilyDoc.empty(epochListId)
            .set(
              peerClock,
              Collections.gifts,
              'g-revoked-1',
              giftFields('leo', 'Trampa RG 1'),
            )
            .toJson(),
        listId: epochListId,
        fromNode: 'revoked-phone',
        at: '',
        key: epochEnv.key,
        version: kSimpleEnvelopeVersion,
      );
      await expectLater(
        epochShare.importEnvelopeBytes(revokedRg3),
        throwsA(isA<ExchangeLegacyFileException>()),
      );
      await expectLater(
        epochShare.importEnvelopeBytes(revokedRg1),
        throwsA(isA<ExchangeLegacyFileException>()),
      );
      // Exportar usa RX 2 (nunca cae a RG 3 con la clave familiar), incluso sin
      // los tres indicios heredados.
      final exportedEpoch = await epochShare.buildEnvelope();
      expect(
        detectExchangeFileFormat(exportedEpoch),
        ExchangeFileFormat.signedExchange,
      );
      expect(
        (await epochEnv.phone.container.read(
          familyControllerProvider.future,
        )).doc.canonicalJson(),
        beforeEpoch,
      );

      // 3) Modo desconocido (sin persistir para la generación): bloquea tanto
      // exportar como importar RG 1, RG 3 y RX, aunque haya indicios heredados.
      await simpleEnv.phone.secrets.delete('family.commonKeyMode');
      expect(await simpleStore.readCommonKeyMode(), isNull);
      final beforeUnknown = (await simpleEnv.phone.container.read(
        familyControllerProvider.future,
      )).doc.canonicalJson();
      await expectLater(
        simpleShare.buildEnvelope(),
        throwsA(isA<ExchangeNotReadyException>()),
      );
      await expectLater(
        simpleShare.importEnvelopeBytes(rg3Bytes),
        throwsA(isA<ExchangeNotReadyException>()),
      );
      await expectLater(
        simpleShare.importEnvelopeBytes(rxForSimple),
        throwsA(isA<ExchangeNotReadyException>()),
      );
      expect(
        (await simpleEnv.phone.container.read(
          familyControllerProvider.future,
        )).doc.canonicalJson(),
        beforeUnknown,
      );
    },
  );
}
