import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/sync/application/recovery_providers.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/data/sync_config.dart';
import 'package:regalos/core/sync/access_policy.dart';
import 'package:regalos/core/sync/common_envelope_v4.dart';
import 'package:regalos/core/sync/device_keys.dart' show constantTimeEquals;
import 'package:regalos/core/sync/device_registry.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/family_envelope.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/pairing_v2.dart';
import 'package:regalos/core/sync/protected_doc.dart';
import 'package:regalos/core/sync/protected_envelope.dart';
import 'package:regalos/core/sync/recovery.dart';
import 'package:regalos/core/sync/recovery_file.dart';
import 'package:regalos/core/sync/wish_boundary.dart';
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/data/generation_storage.dart';
import 'package:regalos/features/family/data/generation_store.dart';
import 'package:regalos/features/family/data/gift_delete_store.dart';
import 'package:regalos/features/family/data/recovery_store.dart';
import 'package:regalos/features/family/data/storage_providers.dart';
import 'package:regalos/features/sync/application/common_v2.dart';
import 'package:regalos/features/sync/application/recovery_controller.dart';
import 'package:regalos/features/sync/application/recovery_engine.dart';
import 'package:regalos/features/sync/application/recovery_maintenance.dart';
import 'package:regalos/features/sync/application/stored_sync_v2_local.dart';
import 'package:regalos/features/sync/application/surprise_migration.dart';
import 'package:regalos/features/sync/application/sync_v2_engine.dart';
import 'package:regalos/features/sync/data/recovery_transport.dart';
import 'package:regalos/features/sync/data/sync_transport.dart';
import 'package:regalos/features/sync/data/sync_transport_common.dart';
import 'package:regalos/features/sync/data/sync_transport_v2.dart';

import '../helpers/confirmed_replace.dart';
import '../helpers/fake_worker_v2.dart';
import '../helpers/memory_recovery_transport.dart';
import '../helpers/memory_stores.dart';
import '../helpers/host_person.dart' show acceptRg4PrivacyNotice;
import '../helpers/legacy_family_fixture.dart';
import '../helpers/fake_sync_server.dart';
import '../helpers/pump_app.dart';
import 'sync_harness.dart' show eventually, kFastTiming;

const sid = 'QUJDREVGR0hJSktMTU5PUA';
const list = 'recovery-list';

/// One fake service: claims replace exactly the same ordinary-sync principal.
class RecoveryWorker implements RecoveryTransport {
  final worker = FakeWorkerV2();
  final recoveries = MemoryRecoveryTransport();
  bool offline = false;
  bool recoveryUnavailable = false;
  bool loseUpdate = false;
  bool loseCreation = false;
  bool rejectCreationWithStale = false;
  final firstUploads = <String>[];
  int mutations = 0;
  Future<void> Function()? beforeSyncMutation;
  void Function(String)? beforeSlotRead;
  final deviceSids = <String, String>{};
  late final SyncV2Client client = SyncV2Client(
    base: Uri.parse('https://sync.test'),
    sendRequest: syncSend,
    openSocket: worker.socket,
  );

  Future<SyncResponse> syncSend(
    String method,
    Uri uri, {
    Object? body,
    Map<String, String> headers = const {},
  }) async {
    if (offline) {
      throw const SyncTransportException(SyncFailure.network, 'offline');
    }
    if (method != 'GET') {
      await beforeSyncMutation?.call();
      mutations++;
    }
    if (method == 'GET' && uri.pathSegments.contains('slots')) {
      beforeSlotRead?.call(
        uri.pathSegments.reversed.take(2).toList().reversed.join('/'),
      );
    }
    final creating = method == 'PUT' && headers['If-Match'] == '"0"';
    if (creating) {
      firstUploads.add(jsonEncode(body));
      if (rejectCreationWithStale) {
        return SyncResponse(412, const {}, Uint8List(0));
      }
      if (utf8.encode(firstUploads.last).length > kV2MaxCreateBytes) {
        return SyncResponse(
          413,
          {},
          Uint8List.fromList(utf8.encode('{"error":"too_large"}')),
        );
      }
    }
    final result = await worker.send(method, uri, body: body, headers: headers);
    if (uri.pathSegments.last == 'revoke' && result.status == 200) {
      final syncId = uri.pathSegments[2];
      recoveries.revoke(syncId, (body as Map)['deviceId'] as String);
      if (!worker.hasList(syncId)) recoveries.retireList(syncId);
    } else if (method == 'DELETE' &&
        result.status == 204 &&
        uri.pathSegments.length == 3 &&
        uri.pathSegments[1] == 'lists') {
      recoveries.retireList(uri.pathSegments[2]);
    }
    if (creating && result.status == 201) {
      final id = (body as Map)['deviceId'] as String;
      final syncId = uri.path.split('/')[3];
      deviceSids[id] = syncId;
      await recoveries.register(
        V2Auth(
          syncId: syncId,
          deviceId: id,
          credential: decodeBase64Url(headers['Authorization']!.substring(7)),
        ),
      );
      if (loseCreation) {
        loseCreation = false;
        throw const SyncTransportException(
          SyncFailure.network,
          'lost response',
        );
      }
    }
    return result;
  }

  @override
  Future<RecoveryResponse> send(RecoveryRequest request) async {
    if (offline) {
      throw const SyncTransportException(SyncFailure.network, 'offline');
    }
    if (recoveryUnavailable) {
      return RecoveryResponse(503, body: {'error': 'unavailable'});
    }
    final r = await recoveries.send(request);
    if (request.path.endsWith('/claim') && r.status == 200) {
      worker.replaceRecoveryCredential(
        deviceSids[(r.body as Map)['deviceId']] ?? sid,
        (r.body as Map)['deviceId'] as String,
        request.body!['newCredentialVerifier'] as String,
      );
    }
    if (loseUpdate && request.method == 'PUT' && r.status == 200) {
      loseUpdate = false;
      throw const SyncTransportException(SyncFailure.network, 'lost response');
    }
    return r;
  }
}

class _FullRecoveryWorker extends RecoveryWorker {
  final sentVersions = <String?>[];
  final capabilityCredentials = <String>[];
  int acceptedClaims = 0;
  int blockedCopies = 0;
  bool refuseCopyUpdates = false;
  void Function()? beforeClaim;

  void cut(String syncId, Uint8List bytes, CommonKeyMode mode) {
    worker.setCommonForTesting(
      syncId,
      bytes,
      minCommonFormat: 4,
      commonMode: mode,
    );
  }

  @override
  Future<SyncResponse> syncSend(
    String method,
    Uri uri, {
    Object? body,
    Map<String, String> headers = const {},
  }) async {
    final response = await super.syncSend(
      method,
      uri,
      body: body,
      headers: headers,
    );
    if (method == 'POST' &&
        uri.pathSegments.last == 'capability' &&
        response.status == 200 &&
        body is Map &&
        body['commonFormat'] == 4) {
      capabilityCredentials.add(headers['Authorization']!);
    }
    return response;
  }

  @override
  Future<RecoveryResponse> send(RecoveryRequest request) async {
    if (refuseCopyUpdates && request.method == 'PUT') {
      blockedCopies++;
      return RecoveryResponse(
        429,
        body: {'error': 'rate_limited'},
        headers: {'retry-after': '36000'},
      );
    }
    if (!request.path.endsWith('/claim')) return super.send(request);
    final race = beforeClaim;
    beforeClaim = null;
    race?.call();
    final syncId = deviceSids.values.single;
    final version = request.headers['X-Recovery-List-Version'];
    sentVersions.add(version);
    if (worker.minCommonFormatOf(syncId) == 4 && version == null) {
      return RecoveryResponse(409, body: {'error': 'common_format_too_old'});
    }
    if (version != null && version != '"${worker.versionOf(syncId)}"') {
      return RecoveryResponse(412, body: {'error': 'precondition_failed'});
    }
    final response = await super.send(request);
    if (response.status == 200) acceptedClaims++;
    return response;
  }
}

class StoredPhone {
  StoredPhone({MemorySecretStore? secrets, MemoryFileStore? files})
    : secrets = secrets ?? MemorySecretStore(),
      files = files ?? MemoryFileStore() {
    keys = DeviceKeysStore(this.secrets);
    family = FamilyStore(
      secrets: this.secrets,
      files: this.files,
      deviceKeys: keys,
    );
    generations = GenerationStore(secrets: this.secrets, files: this.files);
    recovery = RecoveryStore(secrets: this.secrets, files: this.files);
  }
  final MemorySecretStore secrets;
  final MemoryFileStore files;
  late final DeviceKeysStore keys;
  late final FamilyStore family;
  late final GenerationStore generations;
  late final RecoveryStore recovery;

  Future<StoredSyncV2Local> local() async {
    final stored = (await family.load())!;
    return StoredSyncV2Local(
      store: family,
      deviceKeys: keys,
      identity: (await family.readSyncV2())!,
      keys: (await keys.read())!,
      familyKey: stored.key,
    );
  }

  Future<V2Auth> auth() async {
    final l = await local();
    return V2Auth(
      syncId: l.identity.syncId,
      deviceId: l.identity.deviceId,
      credential: l.keys.serviceCredential,
    );
  }

  EngineRecoveryReader reader(RecoveryWorker w) =>
      EngineRecoveryReader(generations: generations, transport: w.client);
  Future<RecoveryMaintenance> maintenance(RecoveryWorker w) async =>
      RecoveryMaintenance(
        store: recovery,
        family: family,
        exporter: RecoveryExporter(generations, reader(w)),
        transport: w,
        auth: await auth(),
        minimumUpdateInterval: Duration.zero,
      );
  RecoveryController restorer(RecoveryWorker w) => RecoveryController(
    store: recovery,
    generations: generations,
    transport: w,
    reader: reader(w),
  );
  Future<void> sync(RecoveryWorker w) async =>
      SyncV2Engine(transport: w.client, local: await local()).sync();

  Future<void> gift(
    String person,
    String id,
    String title, {
    bool secret = false,
  }) async {
    final l = await local();
    final doc = secret
        ? await family.readScope(person) ?? FamilyDoc.empty(list)
        : await l.common();
    final next = doc.set(
      HlcClock(node: l.node, last: doc.maxStamp),
      Collections.gifts,
      id,
      {'recipientId': person, 'title': title, 'year': 2026},
    );
    if (secret) {
      await family.saveScope(person, next);
    } else {
      await family.saveDoc(next);
    }
  }
}

Future<List<StoredPhone>> family(
  RecoveryWorker w, {
  bool solo = false,
  bool publish = true,
  bool commonFormatV2 = true,
  StoredPhone? owner,
}) async {
  final phones = List.generate(
    solo ? 1 : 6,
    (i) => i == 0 && owner != null ? owner : StoredPhone(),
  );
  final familyKey = await FamilyKey.generate();
  final deviceKeys = [for (final p in phones) await p.keys.create()];
  final ids = [
    'aritz-phone',
    'leo-phone',
    'nora-phone',
    'extra0',
    'extra1',
    'extra2',
  ];
  final people = ['aritz', 'leo', 'nora', null, null, null];
  final records = <DeviceRecord>[];
  var registry = DeviceRegistry.empty(list);
  for (var i = 0; i < phones.length; i++) {
    final record = await DeviceRecord.create(
      keys: deviceKeys[i],
      listId: list,
      deviceId: ids[i],
      personId: people[i],
    );
    records.add(record);
    registry = await registry.withRecord(record);
  }
  for (var i = 0; i < phones.length; i++) {
    for (var j = 0; j < phones.length; j++) {
      if (i == j) continue;
      registry = await registry.withVouch(
        await Vouch.create(
          keys: deviceKeys[i],
          voucher: records[i],
          record: records[j],
        ),
      );
    }
  }
  final clock = HlcClock(node: ids.first);
  var doc = FamilyDoc.empty(list).set(
    clock,
    Collections.meta,
    kProtocolRecordId,
    {kProtocolVersionField: kSyncProtocolV2},
  );
  for (final person in ['aritz', 'leo', 'nora']) {
    doc = doc.set(clock, Collections.recipients, person, {
      'name': switch (person) {
        'aritz' => 'Aritz',
        'leo' => 'Leo',
        _ => 'Nora',
      },
    });
  }
  for (var i = 0; i < phones.length; i++) {
    final p = phones[i];
    await p.family.saveFamily(
      StoredFamily(
        identity: FamilyIdentity(
          listId: list,
          node: ids[i],
          deviceName: ids[i],
          selfRecipientId: people[i],
          paired: !solo,
        ),
        key: familyKey,
        doc: doc,
      ),
    );
    await p.family.saveSyncV2(
      SyncIdentityV2(listId: list, deviceId: ids[i], syncId: sid),
    );
    await p.family.saveRegistry(registry);
    await p.family.saveSyncV2State(
      V2SyncState(commonFormatV2: commonFormatV2).toJson(),
    );
    await p.family.saveCommonKeys(CommonKeyState().toJson());
    if (commonFormatV2) await p.family.raiseCommonFormatFloor(2);
    await p.generations.adoptCurrent();
  }
  if (!publish) return phones;
  await SyncV2Engine(
    transport: w.client,
    local: await phones.first.local(),
  ).ensureCreated();
  for (var i = 0; i < phones.length; i++) {
    final auth = await phones[i].auth();
    if (i != 0) {
      w.worker.addCredentialForTesting(sid, auth.deviceId, auth.credential);
    }
    await w.recoveries.register(auth);
  }
  for (final p in phones.take(solo ? 1 : 3)) {
    await p.sync(w);
  }
  return phones;
}

FamilyDoc _withFullRecoveryRecords(FamilyDoc doc, String node) {
  final clock = HlcClock(node: node, last: doc.maxStamp);
  for (final (index, person) in ['aritz', 'nora', 'leo'].indexed) {
    doc = doc.set(clock, Collections.recipients, person, {
      'colorIndex': index,
      'archived': false,
    });
  }
  for (final person in ['aritz', 'nora']) {
    doc = doc
        .set(clock, Collections.surprises, 'secret-$person', {
          'recipientId': person,
          'title': 'Tren',
          'status': 'idea',
          'surprise': true,
          'year': 2026,
        })
        .set(clock, Collections.wishes, 'wish-$person', {
          'recipientId': person,
          'authorPersonId': person,
          'suggested': false,
          'title': 'Bicicleta',
          'year': 2026,
        })
        .set(clock, Collections.wishPlans, 'plan-$person', {
          'recipientId': person,
          'sourceWishId': 'wish-$person',
          'claimantPersonId': person == 'aritz' ? 'nora' : 'aritz',
          'title': 'Bicicleta',
          'status': 'bought',
        });
  }
  return doc.set(clock, Collections.gifts, 'undo-gift', {
    'recipientId': 'leo',
    'title': 'Tren',
    'status': 'idea',
    'surprise': false,
    'year': 2026,
  });
}

class _MeasuredRecoveryFiles extends MemoryFileStore {
  int blockWrites = 0;
  int blockReads = 0;
  int cacheBytes = 0;
  bool interrupt = false;
  bool interruptJournal = false;

  Iterable<String> get blocks =>
      files.keys.where((name) => name.contains('.recoverySlot.'));

  @override
  Future<void> writeAtomic(String name, Uint8List bytes) async {
    if (interruptJournal && name == recoveryJournalFile) {
      throw StateError('interrupted journal write');
    }
    if (name.contains('.recoverySlot.')) {
      if (interrupt) throw StateError('interrupted block write');
      blockWrites++;
    }
    if (name.contains('.recoverySlot')) cacheBytes += bytes.length;
    await super.writeAtomic(name, bytes);
  }

  @override
  Future<Uint8List?> read(String name) async {
    if (name.contains('.recoverySlot.')) blockReads++;
    return super.read(name);
  }
}

class _CreationCutSecrets extends MemorySecretStore {
  bool beforeCreateSent = false;

  @override
  Future<void> write(String key, String value) async {
    if (beforeCreateSent &&
        key == 'family.syncV2State' &&
        (jsonDecode(value) as Map)['cs'] == true) {
      throw StateError('interrupted createSent write');
    }
    await super.write(key, value);
  }
}

class _CreationCutFiles extends MemoryFileStore {
  bool interruptCleanup = false;

  @override
  Future<void> delete(String name) async {
    if (interruptCleanup && name == 'family.recoveryBootstrap') {
      throw StateError('interrupted bootstrap cleanup');
    }
    await super.delete(name);
  }
}

/// The encrypted file written by 1.0.7–1.0.9, with no syncId in the JSON.
Future<void> _writeLegacyBootstrap(StoredPhone phone) async {
  final local = await phone.local();
  final doc = await local.common();
  final common = await seal(
    doc: doc.toJson(),
    listId: list,
    fromNode: local.node,
    at: doc.maxStamp!.pack(),
    key: local.familyKey,
  );
  final box = await AesGcm.with256bits().encrypt(
    utf8.encode(
      jsonEncode({
        'common': encodeBase64Url(common),
        'registry': (await local.registry()).toJson(),
        'keyPackages': [],
        'minCommonFormat': null,
        'inviteCopy': false,
      }),
    ),
    secretKey: SecretKey(
      decodeBase64Url((await phone.secrets.read('family.localKey'))!),
    ),
    aad: utf8.encode('recovery-bootstrap-v1'),
  );
  await phone.files.writeAtomic(
    'family.recoveryBootstrap',
    Uint8List.fromList([
      0x52,
      0x47,
      0x44,
      1,
      ...box.nonce,
      ...box.cipherText,
      ...box.mac.bytes,
    ]),
  );
}

Future<void> protect(StoredPhone phone, String person) async {
  final local = await phone.local();
  var doc = await local.common();
  doc = writePublishedPolicy(
    doc,
    HlcClock(node: local.node, last: doc.maxStamp),
    person,
    const PolicyState(hideOwnGifts: true, rev: 1),
  );
  await phone.family.saveDoc(doc);
  final view = await (await local.registry()).viewFor(
    me: local.node,
    mySigningKey: local.keys.publicKeys.signing,
    livePeople: livePeopleOf(doc),
  );
  final share = await createSurpriseKey(
    personId: person,
    keyring: await phone.keys.readKeyring(list),
    view: view,
    keys: local.keys,
  );
  await phone.keys.saveKeyring(list, share.keyring);
  final state = await local.readState();
  await local.saveState(
    state.copyWith(
      keyPackageOutbox: [
        ...state.keyPackageOutbox,
        for (final b in share.bundles) b.toJson(),
      ],
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late RecoveryWorker w;
  setUp(() => w = RecoveryWorker());

  for (final legacyIntent in [false, true]) {
    test('large first upload survives a lost creation reply '
        '(legacy intent: $legacyIntent)', () async {
      final phone = (await family(
        w,
        solo: true,
        publish: false,
        commonFormatV2: legacyIntent,
      )).single;
      final local = await phone.local();
      final random = Random(29);
      final title = encodeBase64Url(
        List.generate(240 * 1024, (_) => random.nextInt(256)),
      );
      await phone.gift('leo', 'large', title);
      if (legacyIntent) {
        await phone.family.setRecoveryActivationPending(true);
        await _writeLegacyBootstrap(phone);
        await local.saveState(
          (await local.readState()).copyWith(createSent: true),
        );
      }
      w.loseCreation = true;
      await expectLater(
        SyncV2Engine(
          transport: w.client,
          local: local,
        ).ensureCreated(inviteCopy: !legacyIntent),
        throwsA(
          isA<SyncTransportException>().having(
            (e) => e.failure,
            'failure',
            SyncFailure.network,
          ),
        ),
      );
      expect(w.firstUploads, hasLength(legacyIntent ? 2 : 1));
      if (legacyIntent) {
        expect(
          utf8.encode(w.firstUploads.first).length,
          greaterThan(256 * 1024),
        );
      }
      final seed = w.firstUploads.last;
      expect(utf8.encode(seed).length, lessThan(4096));
      expect(jsonDecode(seed)['minCommonFormat'], legacyIntent ? 2 : null);
      expect(jsonDecode(seed)['inviteCopy'], legacyIntent ? null : true);

      final restarted = StoredPhone(secrets: phone.secrets, files: phone.files);
      await restarted.gift('leo', 'later', 'After interruption');
      final engine = SyncV2Engine(
        transport: w.client,
        local: await restarted.local(),
      );
      await engine.ensureCreated();
      expect(w.firstUploads.last, seed);
      await engine.sync();
      await restarted.family.setRecoveryActivationPending(false);
      final capsule = await RecoveryExporter(
        restarted.generations,
        StoredPhone().reader(w),
      ).capture(sid);
      final downloaded = await StoredPhone()
          .reader(w)
          .download(capsule, const {}, null);
      final doc = downloaded.installation!.doc;
      expect(doc.record(Collections.gifts, 'large')?['title'], title);
      expect(
        doc.record(Collections.gifts, 'later')?['title'],
        'After interruption',
      );
    });
  }

  test(
    'restore only writes the pending blocks after an interrupted write',
    () async {
      final files = _MeasuredRecoveryFiles();
      final secrets = MemorySecretStore();
      FamilyStore reopen() => GenerationStore(
        secrets: secrets,
        files: files,
      ).recoveryReader(sid).family;
      final first = reopen();
      final block = Uint8List(128 * 1024)..[0] = 1;
      for (var i = 0; i < 88; i++) {
        await first.saveRecoverySlotBlock('person-$i/aritz-phone', 3, block);
      }
      files.interrupt = true;
      await expectLater(
        first.saveRecoverySlotBlock('person-88/aritz-phone', 3, block),
        throwsStateError,
      );
      expect(files.blockReads, 0);
      expect(files.blockWrites, 88);

      files.interrupt = false;
      final reopened = reopen();
      var pending = 0;
      for (var i = 0; i < 90; i++) {
        final ref = 'person-$i/aritz-phone';
        final cached = await reopened.readRecoverySlotBlock(ref, 3);
        if (cached == null) {
          pending++;
          await reopened.saveRecoverySlotBlock(ref, 3, block);
        } else {
          expect(cached.length, block.length);
          expect(cached.first, block.first);
        }
      }
      expect(pending, 2);
      expect(files.blockWrites, 90);
      expect(files.blockReads, 90);
      expect(files.cacheBytes, lessThan(16 * 1024 * 1024));
      expect(
        await reopened.readRecoverySlotBlock('person-0/aritz-phone', 4),
        isNull,
      );
      expect(
        await reopened.readRecoverySlotBlock('person-0/aritz-phone', 3),
        isNull,
      );
      await reopened.clearRecoveryWorkspace();
      expect(await files.listNames(), isEmpty);
    },
  );

  test('reader resumes protected slots after a lost connection', () async {
    final owner = (await family(w, solo: true)).single;
    for (final person in ['leo', 'nora']) {
      await protect(owner, person);
      await owner.gift(person, '$person-gift', 'Secret gift', secret: true);
    }
    await owner.sync(w);
    expect(w.worker.slotVersions(sid), hasLength(2));
    final reader = StoredPhone();
    final payload = await RecoveryExporter(
      owner.generations,
      reader.reader(w),
    ).capture(sid);
    final requests = <String>[];
    w.beforeSlotRead = (key) {
      requests.add(key);
      if (requests.length == 2) {
        throw const SyncTransportException(SyncFailure.network, 'interrupted');
      }
    };
    await expectLater(
      reader.reader(w).download(payload, const {}, null),
      throwsA(isA<SyncTransportException>()),
    );
    expect(requests, hasLength(2));
    final reopened = StoredPhone(secrets: reader.secrets, files: reader.files);
    final downloaded = await reopened
        .reader(w)
        .download(payload, const {}, null);
    expect(requests.skip(2), [requests[1]]);
    expect(downloaded.installation!.scopes.keys, containsAll(['leo', 'nora']));
    expect(
      await reopened.generations
          .recoveryReader(sid)
          .family
          .hasRecoverySlotProgress(),
      isTrue,
    );
  });

  Future<StoredPhone> ownerWithProtectedBlocks() async {
    final owner = (await family(w, solo: true)).single;
    for (final person in ['leo', 'nora']) {
      await protect(owner, person);
      await owner.gift(person, '$person-gift', 'Secret gift', secret: true);
    }
    await owner.sync(w);
    expect(w.worker.slotVersions(sid), hasLength(2));
    return owner;
  }

  test(
    'a failed installPrepared write leaves every downloaded block reusable',
    () async {
      final owner = await ownerWithProtectedBlocks();
      final code = RecoveryCode.generate();
      await (await owner.maintenance(w)).create(code);
      final files = _MeasuredRecoveryFiles();
      final dest = StoredPhone(files: files);
      var downloading = false;
      final requested = <String>[];
      w.beforeSlotRead = (ref) {
        if (!downloading) return;
        requested.add(ref);
        if (requested.length == 2) files.interruptJournal = true;
      };
      final controller = RecoveryController(
        store: dest.recovery,
        generations: dest.generations,
        transport: w,
        reader: dest.reader(w),
        onPhase: (phase) => downloading = phase == RecoveryPhase.downloading,
      );
      await expectLater(controller.start(code), throwsStateError);
      expect(requested, hasLength(2));
      expect(
        (await dest.recovery.readRestore())!.phase,
        RecoveryPhase.downloading,
      );
      expect(files.blocks, hasLength(2));

      files.interruptJournal = false;
      final reopened = StoredPhone(secrets: dest.secrets, files: files);
      expect((await reopened.restorer(w).resume()).phase, RecoveryPhase.active);
      expect(requested, hasLength(2));
      expect(files.blocks, isEmpty);
      expect(await reopened.family.readScope('leo'), isNotNull);
      expect(await reopened.family.readScope('nora'), isNotNull);
    },
  );

  test('damaged blocks are fetched again and a local write failure clears the workspace', () async {
    final owner = await ownerWithProtectedBlocks();
    final payload = await RecoveryExporter(
      owner.generations,
      owner.reader(w),
    ).capture(sid);
    final files = _MeasuredRecoveryFiles();
    final dest = StoredPhone(files: files);
    final requests = <String>[];
    w.beforeSlotRead = (ref) {
      requests.add(ref);
      if (requests.length == 2) {
        throw const SyncTransportException(SyncFailure.network, 'interrupted');
      }
    };
    await expectLater(
      dest.reader(w).download(payload, const {}, null),
      throwsA(isA<SyncTransportException>()),
    );
    final damaged = files.blocks.single;
    final bytes = files.files[damaged]!;
    bytes[bytes.length - 1] ^= 1;

    final reopened = StoredPhone(secrets: dest.secrets, files: files);
    w.beforeSlotRead = (ref) {
      if (requests.length == 2) {
        expect(files.files.containsKey(damaged), isFalse);
      }
      requests.add(ref);
      if (requests.length == 4) files.interrupt = true;
    };
    await expectLater(
      reopened.reader(w).download(payload, const {}, null),
      throwsStateError,
    );
    expect(requests, [...requests.take(2), ...requests.take(2)]);
    expect(await files.listNames(), isEmpty);
    expect(reopened.secrets.values, isEmpty);
  });

  test('missing surprise package keeps blocks for a later download', () async {
    final phones = await family(w);
    final owner = phones[0], leo = phones[1];
    final stale = await RecoveryExporter(
      owner.generations,
      owner.reader(w),
    ).capture(sid);
    await protect(leo, 'nora');
    await leo.gift('nora', 'later-gift', 'Secret gift', secret: true);
    await leo.sync(w);
    expect(w.worker.slotVersions(sid), hasLength(1));
    final files = _MeasuredRecoveryFiles();
    final dest = StoredPhone(files: files);
    var requested = 0;
    w.beforeSlotRead = (_) => requested++;
    w.worker.tamper = (method, uri, reply) {
      if (method != 'GET' || uri.path != '/v2/lists/$sid') return reply;
      final snap = reply.json();
      return SyncResponse(
        reply.status,
        reply.headers,
        Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              ...snap,
              'keyPackages': [
                for (final p in snap['keyPackages'] as List)
                  if (p['v'] == 4) p,
              ],
            }),
          ),
        ),
      );
    };
    await expectLater(
      dest.reader(w).download(stale, const {}, null),
      throwsA(
        isA<RecoveryIncomplete>().having(
          (e) => e.code,
          'code',
          'missing_scope_package',
        ),
      ),
    );
    expect(files.blocks, hasLength(1));
    expect(requested, 1);

    w.worker.tamper = null;
    final reopened = StoredPhone(secrets: dest.secrets, files: files);
    final got = await reopened.reader(w).download(stale, const {}, null);
    expect(
      got.installation!.scopes['nora']?.record(
        Collections.gifts,
        'later-gift',
      )?['title'],
      'Secret gift',
    );
    expect(requested, 1);
  });

  test('a signed recovery block that fails to open is fetched again', () async {
    final owner = (await family(w, solo: true)).single;
    await protect(owner, 'nora');
    await owner.gift('nora', 'nora-gift', 'Secret gift', secret: true);
    await owner.sync(w);
    final payload = await RecoveryExporter(
      owner.generations,
      owner.reader(w),
    ).capture(sid);
    final version = w.worker.versionOf(sid)!;
    final local = await owner.local();
    final original = await w.client.getSlot(
      await owner.auth(),
      version: version,
      personId: 'nora',
      deviceId: local.node,
    ) as V2SlotOk;
    final unsigned = original.data.sublist(0, original.data.length - 64);
    // Damage the GCM tag, then re-sign as the authorized writer so the slot
    // passes the outer checks and fails only when opened with its key.
    unsigned[unsigned.length - 1] ^= 1;
    final signature = await local.keys.sign([
      ...utf8.encode('gift-huddle-slot-v2'),
      0,
      ...unsigned,
    ]);
    final damaged = Uint8List.fromList([...unsigned, ...signature]);
    final slot = SealedSlot.parse(damaged);
    expect(await slot.verifySignature(local.keys.publicKeys.signing), isTrue);
    expect(
      payload.surpriseKeys.keyFor('nora', slot.header.epoch, slot.header.kid),
      isNotNull,
    );

    final files = _MeasuredRecoveryFiles();
    final dest = StoredPhone(files: files);
    final path = '/v2/lists/$sid/slots/nora/${local.node}';
    final requests = <String>[];
    w.beforeSlotRead = requests.add;
    w.worker.tamper = (method, uri, reply) {
      if (method != 'GET' || uri.path != path) return reply;
      return SyncResponse(
        reply.status,
        reply.headers,
        Uint8List.fromList(
          utf8.encode(
            jsonEncode({...reply.json(), 'data': encodeBase64Url(damaged)}),
          ),
        ),
      );
    };
    await expectLater(
      dest.reader(w).download(payload, const {}, null),
      throwsA(
        isA<RecoveryIncomplete>().having((e) => e.code, 'code', 'invalid_slot'),
      ),
    );
    expect(files.blockWrites, 1);
    expect(files.blocks, isEmpty);

    w.worker.tamper = null;
    expect(w.worker.versionOf(sid), version);
    final reopened = StoredPhone(secrets: dest.secrets, files: files);
    final got = await reopened.reader(w).download(payload, const {}, null);
    expect(requests, List.filled(2, 'nora/${local.node}'));
    expect(
      got.installation!.scopes['nora']?.record(
        Collections.gifts,
        'nora-gift',
      )?['title'],
      'Secret gift',
    );
  });

  Future<FakePhone> appPhone({
    MemorySecretStore? secrets,
    MemoryFileStore? files,
  }) async {
    final phone = FakePhone(
      prefs: await mockPrefs(),
      secrets: secrets,
      files: files,
      syncHost: null,
      extraOverrides: [
        syncHostProvider.overrideWithValue('sync.test'),
        syncTransportProvider.overrideWithValue(FakeSyncServer().connect()),
        syncV2TransportProvider.overrideWithValue(w.client),
        recoveryTransportProvider.overrideWithValue(w),
        syncTimingProvider.overrideWithValue(kFastTiming),
      ],
    );
    phone.container.read(syncControllerProvider);
    return phone;
  }

  for (final mode in CommonKeyMode.values) {
    test('old recovery code restores RG 4 ${mode.name}', () async {
      final fullWorker = _FullRecoveryWorker();
      w = fullWorker;
      final owner = (await family(
        w,
        solo: true,
        commonFormatV2: mode == CommonKeyMode.epoch,
      )).single;
      final code = RecoveryCode.generate();
      await (await owner.maintenance(w)).create(code);
      final adapter = await owner.local();
      final base = await adapter.common();
      final remote = _withFullRecoveryRecords(base, adapter.node);
      final commonKeys = (await adapter.readCommonKeys())!;
      final view = await (await adapter.registry()).viewFor(
        me: adapter.node,
        mySigningKey: adapter.keys.publicKeys.signing,
        livePeople: livePeopleOf(remote),
      );
      final bytes = switch (mode) {
        CommonKeyMode.simple => await SurpriseMigration.sealSimple(
          adapter,
          remote,
          revision: 1,
        ),
        CommonKeyMode.epoch => await sealCommonEnvelopeV4Epoch(
          doc: remote,
          candidate: commonKeys.keyring.entry(commonKeys.lastKid!)!.candidate,
          writer: view.self,
          revision: commonKeys.revision + 1,
          signer: adapter.keys,
          purpose: FamilyDocPurpose.sync,
        ),
      };
      final hasLocal = mode == CommonKeyMode.epoch;
      final target = hasLocal
          ? await appPhone(
              secrets: MemorySecretStore()..values.addAll(owner.secrets.values),
              files: MemoryFileStore()..files.addAll(owner.files.files),
            )
          : await appPhone();
      addTearDown(target.dispose);
      final store = target.container.read(familyStoreProvider);
      if (hasLocal) {
        final clock = HlcClock(node: adapter.node, last: base.maxStamp);
        final pending = FamilyDoc.empty(base.listId)
            .set(clock, ScopeCollections.wishPlans, 'pending-plan', {
              'recipientId': 'nora',
              'sourceWishId': 'wish-nora',
              'claimantPersonId': 'aritz',
              'title': 'Tren',
              'status': 'idea',
            });
        await store.saveScope('nora', pending);
        await store.saveDoc(
          base.set(clock, Collections.gifts, 'pending-gift', {
            'recipientId': 'leo',
            'title': 'Tren',
            'status': 'idea',
            'surprise': false,
            'year': 2026,
          }),
        );
        final generations = target.container.read(generationStoreProvider);
        final source = await generations.open(sid);
        await source.giftDeletes.save((await store.load())!.identity, {
          'undo-gift': GiftDeleteIntent(
            expiresAt: DateTime.now().add(const Duration(minutes: 5)),
            recipientId: 'leo',
          ),
        });
      }
      fullWorker.cut(sid, bytes, mode);
      final verifiedVersion = w.worker.versionOf(sid);
      final application = target.container.read(
        recoveryApplicationProvider.notifier,
      );
      if (hasLocal) {
        await resumeConfirmedReplace(target.container, code);
      } else {
        final file = sealOpenRecoveryFile(code);
        await application.restoreCode(
          openOpenRecoveryFile(parseRecoveryFile(file.bytes)),
        );
      }
      expect(fullWorker.sentVersions, ['"$verifiedVersion"']);
      expect(fullWorker.acceptedClaims, 1);
      expect(await store.readCommonFormatFloor(), 4);
      expect(await store.readCommonKeyMode(), mode);
      expect((await store.load())!.identity.selfRecipientId, 'aritz');
      final person = (await target.container
          .read(familyControllerProvider.notifier)
          .currentPersonView())!;
      expect(person.giftRecord('secret-aritz'), isNull);
      expect(person.giftRecord('secret-nora'), isNotNull);
      expect(person.doc.record(Collections.wishPlans, 'plan-aritz'), isNull);
      expect(person.doc.record(Collections.wishPlans, 'plan-nora'), isNotNull);
      if (hasLocal) {
        expect(person.giftRecord('pending-gift')?['title'], 'Tren');
        expect(
          person.doc.record(Collections.wishPlans, 'pending-plan')?['title'],
          'Tren',
        );
        final restored = await target.container
            .read(generationStoreProvider)
            .open(sid);
        expect(
          await restored.giftDeletes.read((await store.load())!.identity),
          contains('undo-gift'),
        );
        expect(person.giftRecord('undo-gift'), isNull);
      }
    });
  }

  test(
    'a cut between verification and claim is rechecked before transfer',
    () async {
      final fullWorker = _FullRecoveryWorker();
      w = fullWorker;
      final owner = (await family(w, solo: true, commonFormatV2: false)).single;
      final code = RecoveryCode.generate();
      await (await owner.maintenance(w)).create(code);
      final adapter = await owner.local();
      final bytes = await SurpriseMigration.sealSimple(
        adapter,
        _withFullRecoveryRecords(await adapter.common(), adapter.node),
        revision: 1,
      );
      final damaged = Uint8List.fromList(bytes)..[bytes.length - 1] ^= 1;
      fullWorker.beforeClaim = () =>
          fullWorker.cut(sid, damaged, CommonKeyMode.simple);
      final empty = StoredPhone();
      final oldAuth = await owner.auth();
      final held = await empty.restorer(w).start(code);
      expect(held.phase, RecoveryPhase.needsAttention);
      expect(fullWorker.sentVersions, hasLength(1));
      expect(fullWorker.acceptedClaims, 0);
      expect(await w.client.getList(oldAuth), isA<V2GetOk>());
      expect(await empty.family.load(), isNull);

      fullWorker.cut(sid, bytes, CommonKeyMode.epoch);
      final modeConflict = await empty.restorer(w).retryIncomplete();
      expect(modeConflict.phase, RecoveryPhase.needsAttention);
      expect(fullWorker.sentVersions, hasLength(1));
      expect(fullWorker.acceptedClaims, 0);

      fullWorker.cut(sid, bytes, CommonKeyMode.simple);
      final crashing = RecoveryController(
        store: empty.recovery,
        generations: empty.generations,
        transport: w,
        reader: empty.reader(w),
        onPhase: (phase) {
          if (phase == RecoveryPhase.installPrepared) throw StateError('close');
        },
      );
      await expectLater(crashing.retryIncomplete(), throwsStateError);
      expect(fullWorker.acceptedClaims, 1);
      expect(
        (await empty.recovery.readRestore())!.phase,
        RecoveryPhase.installPrepared,
      );
      expect(await empty.family.load(), isNull);
      final reopened = StoredPhone(secrets: empty.secrets, files: empty.files);
      expect((await reopened.restorer(w).resume()).phase, RecoveryPhase.active);
      expect(await reopened.family.readCommonKeyMode(), CommonKeyMode.simple);
      expect(fullWorker.acceptedClaims, 1);
    },
  );

  test(
    'RG 4 recovery keeps an openable local slot of a departed writer',
    () async {
      final fullWorker = _FullRecoveryWorker();
      w = fullWorker;
      final phones = await family(w, commonFormatV2: false);
      final owner = phones[0], writer = phones[1];
      final local = await owner.local();
      await protect(owner, 'nora');
      await owner.sync(w);
      await writer.sync(w);
      final code = RecoveryCode.generate();
      await (await owner.maintenance(w)).create(code);

      final writing = await writer.local();
      final stamp = HlcClock(node: writing.node);
      final scope = FamilyDoc.empty(list)
          .set(stamp, Collections.gifts, 'departed-surprise', {
            'recipientId': 'nora',
            'title': 'Bufanda',
            'status': 'idea',
            'surprise': true,
            'year': 2026,
          })
          .set(stamp, Collections.gifts, 'deleted-surprise', {
            'recipientId': 'nora',
            'title': 'Bicicleta',
            'status': 'idea',
            'surprise': true,
            'year': 2026,
          });
      final ring = await owner.keys.readKeyring(list);
      final slot = await SealedSlot.seal(
        writerKeys: writing.keys,
        writer: writing.node,
        revision: DateTime.now().millisecondsSinceEpoch,
        key: ring.latestFor('nora')!,
        policy: const PolicyState(hideOwnGifts: true, rev: 1),
        doc: scope,
      );
      final view = await (await local.registry()).viewFor(
        me: local.node,
        mySigningKey: local.keys.publicKeys.signing,
        livePeople: livePeopleOf(await local.common()),
      );
      await owner.family.saveSlots(
        (await (await local.slots()).merge([slot], view: view)).$1,
      );
      final openable = await openScope(
        personId: 'nora',
        slots: await local.slots(),
        keyring: ring,
        view: view,
      );
      w.worker.plantRawSlotForTesting(
        sid,
        'nora',
        writing.node,
        encodeBase64Url(slot.bytes),
      );
      expect(
        Gift.fromRecord(
          openable!.doc.record(Collections.gifts, 'departed-surprise')!,
        )?.title,
        'Bufanda',
      );
      expect(
        (await owner.family.readScope('nora'))
            ?.record(Collections.gifts, 'departed-surprise'),
        isNull,
      );
      await w.client.revoke(await owner.auth(), slot.header.writer);
      final full = _withFullRecoveryRecords(await local.common(), local.node);
      fullWorker.cut(
        sid,
        await SurpriseMigration.sealSimple(
          local,
          full.delete(stamp, Collections.surprises, 'deleted-surprise'),
          revision: 1,
        ),
        CommonKeyMode.simple,
      );

      expect((await owner.restorer(w).start(code)).phase, RecoveryPhase.active);
      final recovered = await owner.generations.recoveryLocal(sid);
      final common = (await recovered!.family.load())!.doc;
      expect(
        common.recordsIn(Collections.surprises).map((gift) => gift['title']),
        contains('Bufanda'),
      );
      expect(
        common.record(Collections.surprises, 'deleted-surprise')?.isDeleted,
        isTrue,
      );
    },
  );

  test(
    'the RG 4 cut can be restored while capsule updates are blocked',
    () async {
      final fullWorker = _FullRecoveryWorker();
      w = fullWorker;
      final owner = (await family(w, solo: true, commonFormatV2: false)).single;
      final local = await owner.local();
      final code = RecoveryCode.generate();
      final upkeep = await owner.maintenance(w);
      final before = await local.common();
      await owner.family.saveDoc(
        before.set(
          HlcClock(node: local.node, last: before.maxStamp),
          Collections.gifts,
          'before-cut',
          {
            'recipientId': 'nora',
            'title': 'Bufanda',
            'status': 'idea',
            'surprise': false,
            'year': 2026,
          },
        ),
      );
      await owner.sync(w);
      await upkeep.create(code);
      await SurpriseMigration.accept(local);
      fullWorker.refuseCopyUpdates = true;
      fullWorker.cut(
        sid,
        await SurpriseMigration.sealSimple(
          local,
          _withFullRecoveryRecords(await local.common(), local.node),
          revision: 1,
        ),
        CommonKeyMode.simple,
      );
      await owner.sync(w);
      await upkeep.maintain();
      expect(await owner.family.readCommonFormatFloor(), 4);
      expect(w.worker.minCommonFormatOf(sid), 4);
      expect(fullWorker.blockedCopies, 1);
      expect((await owner.recovery.readMaterial(sid))!['revision'], 1);

      final fresh = StoredPhone();
      expect((await fresh.restorer(w).start(code)).phase, RecoveryPhase.active);
      expect(fullWorker.acceptedClaims, 1);
      final context = (await fresh.generations.recoveryLocal(sid))!;
      expect(await context.family.readCommonFormatFloor(), 4);
      final common = (await context.family.load())!.doc;
      expect(
        common.record(Collections.gifts, 'before-cut')?['title'],
        'Bufanda',
      );
    },
  );

  test(
    'merging before retirement keeps local surprise edits and deletions',
    () async {
      final owner = (await family(w, solo: true)).single;
      await protect(owner, 'nora');
      await owner.gift('nora', 'deleted-before-exit', 'Tren', secret: true);
      await owner.sync(w);
      final local = await owner.local();
      final scope = (await owner.family.readScope('nora'))!;
      final clock = HlcClock(node: local.node, last: scope.maxStamp);
      await owner.family.saveScope(
        'nora',
        scope.delete(clock, Collections.gifts, 'deleted-before-exit'),
      );
      await owner.gift('nora', 'unsent-before-exit', 'Bufanda', secret: true);
      final remote = await w.client.getList(await owner.auth()) as V2GetOk;
      final engine = SyncV2Engine(
        transport: w.client,
        local: local,
        readOnly: true,
      );
      expect(await engine.mergeSnapshotForRetirement(remote.snapshot), isTrue);
      final saved = (await owner.family.readScope('nora'))!;
      expect(
        saved.record(Collections.gifts, 'deleted-before-exit')?.isDeleted,
        isTrue,
      );
      expect(
        saved.record(Collections.gifts, 'unsent-before-exit')?['title'],
        'Bufanda',
      );
    },
  );

  test(
    'abandoning a rejected RG 4 claim keeps a matching copy writable',
    () async {
      final fullWorker = _FullRecoveryWorker();
      w = fullWorker;
      final owner = (await family(w, solo: true, commonFormatV2: false)).single;
      final code = RecoveryCode.generate();
      await (await owner.maintenance(w)).create(code);
      final local = await owner.local();
      final bytes = await SurpriseMigration.sealSimple(
        local,
        await local.common(),
        revision: 1,
      );
      fullWorker.beforeClaim = () =>
          fullWorker.cut(sid, bytes, CommonKeyMode.epoch);
      final controller = owner.restorer(w);
      final result = await controller.start(code);
      expect(result.phase, RecoveryPhase.needsAttention);
      expect(result.claimSent, isFalse);
      expect(fullWorker.acceptedClaims, 0);
      await controller.abandon();
      expect(await owner.family.isTransferred(), isFalse);
      await owner.family.assertWritable();
    },
  );

  test(
    'a new RG 4 family sets up a code and recovers with its 24 words',
    () async {
      final fullWorker = _FullRecoveryWorker();
      w = fullWorker;
      final owner = await appPhone();
      addTearDown(owner.dispose);
      final origin = owner.container;
      await origin.read(familyControllerProvider.future);
      final family = origin.read(familyControllerProvider.notifier);
      await family.createFamilyWith(
        deviceName: 'Aritz',
        recipients: const [
          Recipient(id: 'aritz', name: 'Aritz', colorIndex: 0, archived: false),
          Recipient(id: 'nora', name: 'Nora', colorIndex: 1, archived: false),
        ],
        region: 'ES',
      );
      await family.setSelfRecipient('aritz');
      final store = origin.read(familyStoreProvider);
      expect(await store.readCommonFormatFloor(), 4);
      final recovery = origin.read(recoveryApplicationProvider.notifier);
      await expectLater(
        recovery.createCode(),
        throwsA(
          isA<RecoveryApplicationException>().having(
            (e) => e.code,
            'code',
            'privacy_notice_required',
          ),
        ),
      );
      expect(
        origin.read(surpriseMigrationStatusProvider),
        SurpriseMigrationStatus.noticeRequired,
      );
      await origin
          .read(syncControllerProvider.notifier)
          .acceptSurpriseMigrationNotice();
      // Nothing was left half done: the code starts once it is accepted.
      expect(await recovery.hasCodeDisplay(), isFalse);
      final display = await recovery.createCode();
      expect(display.words, hasLength(24));
      final identity = (await store.readSyncV2())!;
      expect(w.worker.minCommonFormatOf(identity.syncId), 4);
      final firstUpload = jsonDecode(w.firstUploads.single) as Map;
      expect(firstUpload['minCommonFormat'], 4);
      expect(firstUpload['slots'], isEmpty);
      expect(
        peekCommonEnvelopeV4(
          decodeBase64Url(firstUpload['common'] as String),
          expectedMode: CommonKeyMode.simple,
        ).syncId,
        identity.syncId,
      );
      final oldKeys = (await origin.read(deviceKeysStoreProvider).read())!;
      int capability() =>
          w.worker.commonFormatOf(identity.syncId, identity.deviceId);
      expect(capability(), 4);

      final restored = await appPhone();
      addTearDown(restored.dispose);
      await restored.container
          .read(recoveryApplicationProvider.notifier)
          .restoreWords(display.words.join(' '));
      final destination = restored.container.read(familyStoreProvider);
      expect((await destination.readSyncV2())!.syncId, identity.syncId);
      expect(await destination.readCommonFormatFloor(), 4);
      expect(await destination.readCommonKeyMode(), CommonKeyMode.simple);
      expect((await destination.load())!.identity.selfRecipientId, 'aritz');
      expect(capability(), 1);
      expect(fullWorker.capabilityCredentials.length, 0);
      final newKeys = (await restored.container
          .read(deviceKeysStoreProvider)
          .read())!;
      expect(
        constantTimeEquals(
          oldKeys.serviceCredential,
          newKeys.serviceCredential,
        ),
        isFalse,
      );
      await restored.container
          .read(syncControllerProvider.notifier)
          .acceptSurpriseMigrationNotice();
      // Accepting no longer waits for the sync that raises the capability.
      await restored.container
          .read(syncControllerProvider.notifier)
          .waitForCurrentSync();
      expect(capability(), 4);
      expect(fullWorker.capabilityCredentials.length, 1);
      expect(
        fullWorker.capabilityCredentials.single ==
            'Bearer ${encodeBase64Url(newKeys.serviceCredential)}',
        isTrue,
      );
      expect(
        V2SyncState.fromJson(await destination.readSyncV2State())
            .commonFormatV2,
        isFalse,
      );
    },
  );

  test('words and GHK preserve earlier identities on empty phones', () async {
    final oldWorker = _FullRecoveryWorker();
    final phones = await family(oldWorker, commonFormatV2: false);
    final nora = phones[2];
    final local = await nora.local();
    final full = _withFullRecoveryRecords(await local.common(), local.node);
    oldWorker.cut(
      sid,
      await SurpriseMigration.sealSimple(local, full, revision: 1),
      CommonKeyMode.simple,
    );
    await nora.sync(oldWorker);
    expect(await nora.family.readCommonFormatFloor(), 4);
    await nora.generations.startLocalGeneration();

    w = _FullRecoveryWorker();
    final owner = await appPhone(secrets: nora.secrets, files: nora.files);
    addTearDown(owner.dispose);
    final origin = owner.container;
    final controller = origin.read(familyControllerProvider.notifier);
    await controller.changeSelfPerson('leo');
    final store = origin.read(familyStoreProvider);
    expect((await store.load())!.identity.selfRecipientId, 'leo');
    expect((await store.load())!.identity.formerSelf, {'nora'});
    final inherited = (await controller.currentPersonView())!;
    expect(inherited.giftRecord('undo-gift'), isNull); // Leo's own gift.
    expect(inherited.canWrite, isTrue);
    expect(inherited.hasApprovedIdentity, isFalse);
    expect(inherited.doc.recordsIn(Collections.surprises), isEmpty);
    expect(inherited.doc.recordsIn(Collections.wishPlans), isEmpty);
    final recovery = origin.read(recoveryApplicationProvider.notifier);
    await expectLater(
      recovery.createCode(),
      throwsA(
        isA<RecoveryApplicationException>().having(
          (e) => e.code,
          'code',
          'privacy_notice_required',
        ),
      ),
    );
    await origin
        .read(syncControllerProvider.notifier)
        .acceptSurpriseMigrationNotice();
    final code = await recovery.createCode();
    final words = code.words.join(' ');
    final file = sealOpenRecoveryFile(RecoveryCode.fromQrText(code.qrText));
    for (final viaFile in [false, true]) {
      final phone = await appPhone();
      addTearDown(phone.dispose);
      final application = phone.container.read(
        recoveryApplicationProvider.notifier,
      );
      if (viaFile) {
        await application.restoreCode(
          openOpenRecoveryFile(parseRecoveryFile(file.bytes)),
        );
      } else {
        await application.restoreWords(words);
      }
      final restored = (await phone.container
          .read(familyStoreProvider)
          .load())!;
      expect(restored.identity.selfRecipientId, 'leo');
      expect(restored.identity.formerSelf, {'nora'});
      expect(restored.identity.inheritedSharedList, isTrue);
      expect(
        restored.doc.record(Collections.surprises, 'secret-nora'),
        isNotNull,
      );
      final person = (await phone.container
          .read(familyControllerProvider.notifier)
          .currentPersonView())!;
      expect(person.giftRecord('secret-nora'), isNull);
    }
  });

  for (final epoch in [false, true]) {
    test(
      'RG ${epoch ? 2 : 1} recovery keeps slot receipts and overflow separately',
      () async {
        final phones = await family(w, commonFormatV2: epoch);
        final owner = phones[0], leo = phones[1];
        await protect(leo, 'nora');
        await leo.family.saveScope(
          'nora',
          FamilyDoc.empty(list)
              .set(HlcClock(node: 'leo-phone'), Collections.gifts, 'adopted', {
                'recipientId': 'nora',
                'title': 'Tren',
                'year': 2026,
                'status': 'idea',
                'surprise': true,
              }),
        );
        await leo.sync(w);
        await owner.sync(w);
        final identity = (await owner.family.readSyncV2())!;
        final receipt = await owner.family.readSurpriseMigrationJournal(
          identity,
        );
        expect(receipt.originals, isNotEmpty);
        final scope = (await owner.family.readScope('nora'))!;
        expect(scope.record(Collections.gifts, 'adopted'), isNotNull);
        final code = RecoveryCode.generate();
        await (await owner.maintenance(w)).create(code);

        final overflow = FamilyDoc.empty(list).set(
          HlcClock(node: identity.deviceId, last: scope.maxStamp),
          Collections.gifts,
          'moved',
          {
            'recipientId': 'nora',
            'title': 'Peonza',
            'year': 2026,
            'status': 'idea',
            'surprise': true,
          },
        );
        await owner.family.saveOverflow(
          'nora',
          overflow.recordsIn(Collections.gifts).toList(),
        );
        expect(
          (await owner.restorer(w).start(code)).phase,
          RecoveryPhase.active,
        );
        expect(await owner.family.readCommonFormatFloor(), epoch ? 2 : 1);
        final restored = await owner.generations.open(sid);
        final journal = await restored.family.readSurpriseMigrationJournal(
          identity,
        );
        expect(journal.toJson(), receipt.toJson());
        final separate = (await restored.family
            .readLegacyMigrationScopes())['nora']!;
        expect(separate.scope!.canonicalJson(), scope.canonicalJson());
        expect(separate.overflow!.canonicalJson(), overflow.canonicalJson());
      },
    );
  }

  test(
    'RG 4 follows the cut and restores a first choice without a new vouch',
    () async {
      final fullWorker = _FullRecoveryWorker();
      final phones = await family(fullWorker);
      final owner = await phones.first.local();
      final guest = phones[3];
      await guest.sync(fullWorker);
      final local = await guest.local();
      final doc = _withFullRecoveryRecords(await owner.common(), owner.node);
      final ownerKeys = (await owner.readCommonKeys())!;
      final ownerView = (await phones.first.family.readLocalRegistry(doc))
          .snapshot!
          .view;
      fullWorker.cut(
        sid,
        await sealCommonEnvelopeV4Epoch(
          doc: doc,
          candidate: ownerKeys.keyring.entry(ownerKeys.lastKid!)!.candidate,
          writer: ownerView.self,
          revision: ownerKeys.revision + 1,
          signer: owner.keys,
          purpose: FamilyDocPurpose.sync,
        ),
        CommonKeyMode.epoch,
      );
      expect(await local.commonFormatFloor(), 2);

      final registry = await local.registry();
      final people = livePeopleOf(doc);
      final oldView = await registry.viewFor(
        me: local.node,
        mySigningKey: local.keys.publicKeys.signing,
        livePeople: people,
        rules: IdentityRules.legacy,
      );
      final change = await changePerson(
        registry: registry,
        view: oldView,
        myKeys: local.keys,
        personId: 'leo',
      );
      final pending = await change.registry.viewFor(
        me: local.node,
        mySigningKey: local.keys.publicKeys.signing,
        livePeople: people,
        rules: IdentityRules.legacy,
      );
      expect(pending.selfApproved, isFalse);
      final declaration = await Vouch.create(
        keys: local.keys,
        voucher: change.registry.recordByDigest(pending.self.recordDigest)!,
        record: registry.recordByDigest(ownerView.self.recordDigest)!,
      );
      await local.saveRegistry(await change.registry.withVouch(declaration));
      await guest.family.saveSelfRecipient('leo');

      final out = await SyncV2Engine(
        transport: fullWorker.client,
        local: local,
      ).sync();
      expect(await local.commonFormatFloor(), kCommonEnvelopeV4Version);
      expect(out.view.rules, IdentityRules.common4);
      expect(out.view.myPerson, 'leo');
      expect(out.view.selfApproved, isTrue);
      final saved = await local.registry();
      expect(
        saved.vouches.any((vouch) => vouch.byRecord == declaration.byRecord),
        isTrue,
      );

      final exporter = RecoveryExporter(
        guest.generations,
        guest.reader(fullWorker),
      );
      final capsule = await exporter.capture(sid);
      final restored = await StoredPhone()
          .reader(fullWorker)
          .verify(capsule, null);
      expect(restored.commonFormatFloor, kCommonEnvelopeV4Version);
      expect(restored.personId, 'leo');
    },
  );

  test(
    'RG 4 capsule capture requires coverage of every overflow gift',
    () async {
      final fullWorker = _FullRecoveryWorker();
      w = fullWorker;
      final owner = (await family(w, solo: true, commonFormatV2: false)).single;
      final local = await owner.local();
      final remote = _withFullRecoveryRecords(await local.common(), local.node);
      final confirmed = remote.record(Collections.surprises, 'secret-nora')!;
      final clock = HlcClock(node: local.node, last: remote.maxStamp);
      final moved = remote
          .set(clock, Collections.gifts, confirmed.id, {'recipientId': 'nora'})
          .delete(clock, Collections.gifts, confirmed.id);
      fullWorker.cut(
        sid,
        await SurpriseMigration.sealSimple(local, moved, revision: 1),
        CommonKeyMode.simple,
      );
      await owner.sync(w);
      expect(await owner.family.readCommonFormatFloor(), 4);
      await owner.family.saveOverflow('nora', [confirmed]);
      final maintenance = await owner.maintenance(w);
      await maintenance.create(RecoveryCode.generate());
      expect(await owner.recovery.readMaterial(sid), isNotNull);
      final exporter = RecoveryExporter(owner.generations, owner.reader(w));
      expect((await exporter.capture(sid)).commonFormatFloor, 4);
      final unconfirmed = FamilyDoc.empty(list)
          .set(clock, Collections.gifts, 'unconfirmed', {
            'recipientId': 'nora',
            'title': 'Peonza',
            'year': 2026,
            'status': 'idea',
            'surprise': true,
          });
      await owner.family.saveOverflow(
        'nora',
        unconfirmed.recordsIn(Collections.gifts).toList(),
      );
      await expectLater(
        exporter.capture(sid),
        throwsA(
          isA<RecoveryIncomplete>().having(
            (e) => e.code,
            'code',
            'local_resources_pending',
          ),
        ),
      );
    },
  );

  test(
    'an unconfirmed 412 preserves the exact first upload across reopening',
    () async {
      final phone = (await family(
        w,
        publish: false,
        commonFormatV2: false,
      )).first;
      final local = await phone.local();
      await local.saveState(
        (await local.readState()).copyWith(commonFormatV2: true),
      );
      final bareStale = SyncResponse(412, const {}, Uint8List(0));
      w.worker.tamper = (method, uri, reply) {
        if (method == 'PUT') return bareStale;
        throw const SyncTransportException(
          SyncFailure.network,
          'GET interrupted',
        );
      };

      final engine = SyncV2Engine(transport: w.client, local: local);
      await expectLater(
        engine.ensureCreated(inviteCopy: true),
        throwsA(
          isA<SyncTransportException>().having(
            (e) => e.failure,
            'failure',
            SyncFailure.network,
          ),
        ),
      );
      expect((await local.readState()).created, isFalse);
      expect(await local.commonFormatFloor(), 1);
      expect(await local.readRecoveryBootstrap(), isNotNull);

      final reopened = StoredPhone(secrets: phone.secrets, files: phone.files);
      final reopenedLocal = await reopened.local();
      w.worker.tamper = (method, uri, reply) {
        if (method == 'PUT') return bareStale;
        return SyncResponse(
          reply.status,
          reply.headers,
          Uint8List.fromList(
            utf8.encode(
              jsonEncode({
                ...reply.json(),
                'registry': DeviceRegistry.empty(list).toJson(),
              }),
            ),
          ),
        );
      };
      final restarted = SyncV2Engine(transport: w.client, local: reopenedLocal);
      await expectLater(
        restarted.ensureCreated(),
        throwsA(
          isA<SyncTransportException>().having(
            (e) => e.failure,
            'failure',
            SyncFailure.protocol,
          ),
        ),
      );
      expect((await reopenedLocal.readState()).created, isFalse);
      expect(await reopenedLocal.commonFormatFloor(), 1);
      expect(await reopenedLocal.readRecoveryBootstrap(), isNotNull);

      w.worker.tamper = null;
      await restarted.ensureCreated();
      expect(w.firstUploads, List.filled(3, w.firstUploads.first));
      expect((await reopenedLocal.readState()).created, isTrue);
      expect(await reopenedLocal.readRecoveryBootstrap(), isNull);
      expect(await reopenedLocal.commonFormatFloor(), 2);
    },
  );

  test(
    'legacy activation with a 412 and no list replays the journal on startup',
    () async {
      final phone = (await family(
        w,
        solo: true,
        publish: false,
        commonFormatV2: false,
      )).single;
      final local = await phone.local();
      await phone.family.setRecoveryActivationPending(true);
      await _writeLegacyBootstrap(phone);
      final bootstrap = (await local.readRecoveryBootstrap())!;
      final sent = (await local.readState()).copyWith(createSent: true);
      await local.saveState(sent);
      w.rejectCreationWithStale = true;
      expect(
        await w.client.createList(await phone.auth(), bootstrap),
        isA<V2WriteStale>(),
      );
      final firstUpload = w.firstUploads.single;
      // 1.0.7–1.0.9 persisted created on a 412, with no confirmed version.
      await local.saveState(sent.copyWith(created: true));

      final reopened = await appPhone(
        secrets: phone.secrets,
        files: phone.files,
      );
      addTearDown(reopened.dispose);
      final c = reopened.container;
      await c.read(familyControllerProvider.future);
      final sync = c.read(syncControllerProvider.notifier);
      await sync.syncNow();
      expect(w.firstUploads.length, greaterThan(1));
      expect(w.firstUploads, everyElement(firstUpload));
      expect(w.worker.calls['GET list'], greaterThan(0));
      expect(w.worker.versionOf(sid), isNull);
      expect((await phone.family.readSyncV2())?.syncId, sid);
      expect(await phone.generations.activeSyncId(), sid);
      expect((await local.readState()).version, isNull);
      expect(await local.readRecoveryBootstrap(), isNotNull);
      expect(await phone.family.recoveryActivationPending(), isTrue);

      w.rejectCreationWithStale = false;
      await sync.syncNow();
      expect(w.firstUploads, everyElement(firstUpload));
      expect(w.worker.versionOf(sid), isNotNull);
      expect(await phone.generations.activeSyncId(), sid);
      expect((await local.readState()).version, w.worker.versionOf(sid));
      expect(await local.readRecoveryBootstrap(), isNull);
      expect(await phone.family.recoveryActivationPending(), isFalse);
      expect(await phone.family.remoteSyncEnabled(), isTrue);
    },
  );

  test(
    'a cut before createSent publishes the new answer to Who are you',
    () async {
      final secrets = _CreationCutSecrets();
      final phone = (await family(
        w,
        solo: true,
        publish: false,
        commonFormatV2: false,
        owner: StoredPhone(secrets: secrets),
      )).single;
      final local = await phone.local();
      secrets.beforeCreateSent = true;
      await expectLater(
        SyncV2Engine(transport: w.client, local: local).ensureCreated(),
        throwsStateError,
      );
      expect((await local.readState()).createSent, isFalse);
      expect(await local.readRecoveryBootstrap(), isNotNull);
      expect(w.firstUploads, isEmpty);

      secrets.beforeCreateSent = false;
      final app = await appPhone(secrets: secrets, files: phone.files);
      addTearDown(app.dispose);
      final familyController = app.container.read(
        familyControllerProvider.notifier,
      );
      expect(
        await familyController.answerWhoAreYou('leo'),
        ChangeSelfPersonResult.localOnly,
      );
      final reopened = StoredPhone(secrets: secrets, files: phone.files);
      final reopenedLocal = await reopened.local();
      await SyncV2Engine(
        transport: w.client,
        local: reopenedLocal,
      ).ensureCreated();
      final sent = jsonDecode(w.firstUploads.single)['registry'];
      final registry = await DeviceRegistry.fromJsonVerified(sent);
      final view = await registry.viewFor(
        me: reopenedLocal.node,
        mySigningKey: reopenedLocal.keys.publicKeys.signing,
        livePeople: livePeopleOf(await reopenedLocal.common()),
      );
      expect(view.myPerson, 'leo');
    },
  );

  for (final changeFormat in [false, true]) {
    test(
      'an unsent intent uses the current ${changeFormat ? 'common format' : 'invitation mode'}',
      () async {
        final secrets = _CreationCutSecrets();
        final phone = (await family(
          w,
          solo: true,
          publish: false,
          commonFormatV2: false,
          owner: StoredPhone(secrets: secrets),
        )).single;
        final local = await phone.local();
        secrets.beforeCreateSent = true;
        await expectLater(
          SyncV2Engine(transport: w.client, local: local).ensureCreated(),
          throwsStateError,
        );
        final unsent = (await local.readRecoveryBootstrap())!;
        expect(unsent.minCommonFormat, isNull);
        expect(unsent.inviteCopy, isFalse);
        secrets.beforeCreateSent = false;
        final reopened = StoredPhone(secrets: secrets, files: phone.files);
        final reopenedLocal = await reopened.local();
        await reopenedLocal.saveState(
          (await reopenedLocal.readState()).copyWith(
            commonFormatV2: changeFormat,
          ),
        );
        await SyncV2Engine(
          transport: w.client,
          local: reopenedLocal,
        ).ensureCreated(inviteCopy: !changeFormat);
        final sent = jsonDecode(w.firstUploads.single);
        expect(sent['minCommonFormat'], changeFormat ? 2 : null);
        expect(sent['inviteCopy'], changeFormat ? null : true);
        expect(
          isFamilyEnvelope(decodeBase64Url(sent['common'] as String)),
          changeFormat,
        );
      },
    );
  }

  test(
    'lost format 2 creation reopens the common and reconciles its packages',
    () async {
      final phone = (await family(w, publish: false)).first;
      final local = await phone.local();
      w.loseCreation = true;
      await expectLater(
        SyncV2Engine(transport: w.client, local: local).ensureCreated(),
        throwsA(isA<SyncTransportException>()),
      );
      expect((await local.readCommonKeys())!.lastKid, isNull);
      expect((await local.readCommonKeys())!.outbox, isNotEmpty);
      final prepared = jsonDecode(w.firstUploads.single);

      final reopened = StoredPhone(secrets: phone.secrets, files: phone.files);
      final reopenedLocal = await reopened.local();
      final engine = SyncV2Engine(transport: w.client, local: reopenedLocal);
      await engine.ensureCreated();
      final out = await engine.sync();
      final keys = (await reopenedLocal.readCommonKeys())!;
      expect(w.firstUploads, List.filled(2, w.firstUploads.first));
      expect(out.commonStatus, RemoteCommonStatus.opened);
      expect(
        keys.lastKid,
        peekFamilyEnvelope(decodeBase64Url(prepared['common'] as String)).kid,
      );
      expect(keys.outbox, isEmpty);
      expect(await reopenedLocal.readRecoveryBootstrap(), isNull);
    },
  );

  test(
    'confirmed creation retries bootstrap cleanup after reopening',
    () async {
      final files = _CreationCutFiles()..interruptCleanup = true;
      final phone = (await family(
        w,
        solo: true,
        publish: false,
        owner: StoredPhone(files: files),
      )).single;
      final local = await phone.local();
      await SyncV2Engine(transport: w.client, local: local).ensureCreated();
      expect((await local.readState()).created, isTrue);
      expect(await local.readRecoveryBootstrap(), isNotNull);

      files.interruptCleanup = false;
      final reopened = StoredPhone(secrets: phone.secrets, files: files);
      final reopenedLocal = await reopened.local();
      await SyncV2Engine(
        transport: w.client,
        local: reopenedLocal,
      ).ensureCreated();
      expect(await reopenedLocal.readRecoveryBootstrap(), isNull);
      expect(w.firstUploads, hasLength(1));
    },
  );

  test('startup expires abandoned workspaces while preserving live and installed ones', () async {
    final phone = (await family(w, solo: true, publish: false)).single;
    final local = await phone.local();
    final staleReader = SyncIdentityV2.newSyncId();
    final staleStage = SyncIdentityV2.newSyncId();
    final installed = SyncIdentityV2.newSyncId();
    final pending = SyncIdentityV2.newSyncId();
    final legacy = SyncIdentityV2.newSyncId();
    final now = DateTime.utc(2026, 12, 1);

    Future<void> put(GenerationContext context, {bool timestamp = true}) async {
      if (timestamp) await context.family.touchRecoveryWorkspace();
      await context.deviceKeys.restore(local.keys);
      await context.family.saveRecoverySlotBlock(
        'nora/aritz-phone',
        1,
        Uint8List(1),
      );
    }

    await withClock(
      Clock.fixed(now.subtract(const Duration(days: 31))),
      () async {
        await put(phone.generations.recoveryReader(staleReader));
        await put(phone.generations.recoveryStaging(staleStage));
        await put(phone.generations.recoveryStaging(installed));
        await put(phone.generations.recoveryStaging(pending));
        await put(phone.generations.recoveryReader(sid));
        await put(phone.generations.recoveryReader(legacy), timestamp: false);
      },
    );
    final dir = (await GenerationDirectory.read(phone.secrets))!;
    final archive = SyncIdentityV2.newSyncId();
    await GenerationDirectory(
      active: dir.active,
      entries: {...dir.entries, archive: (listId: list, legacy: false)},
      storagePrefixes: {archive: 'generation.$installed.'},
    ).save(phone.secrets);

    final reopened = StoredPhone(secrets: phone.secrets, files: phone.files);
    final restore = RecoveryJournal(
      operationId: pending,
      phase: RecoveryPhase.downloading,
      data: {
        'payload': {'identity': local.identity.toJson()},
      },
    );
    await withClock(
      Clock.fixed(now),
      () => reopened.generations.pruneRecoveryWorkspaces(restore),
    );
    for (final prefix in [
      'recovery.read.$staleReader.',
      'generation.$staleStage.',
    ]) {
      expect(
        phone.files.files.keys.where((name) => name.startsWith(prefix)),
        isEmpty,
      );
      expect(
        phone.secrets.values.keys.where((name) => name.startsWith(prefix)),
        isEmpty,
      );
    }
    for (final prefix in [
      'generation.$installed.',
      'generation.$pending.',
      'recovery.read.$sid.',
      'recovery.read.$legacy.',
    ]) {
      expect(
        phone.files.files.keys.where((name) => name.startsWith(prefix)),
        isNotEmpty,
      );
      expect(
        phone.secrets.values.keys.where((name) => name.startsWith(prefix)),
        isNotEmpty,
      );
    }
    await withClock(Clock.fixed(now.add(const Duration(days: 30))), () {
      return reopened.generations.pruneRecoveryWorkspaces(restore);
    });
    expect(
      phone.files.files.keys.where(
        (name) => name.startsWith('recovery.read.$legacy.'),
      ),
      isEmpty,
    );
  });

  test(
    'startup prunes a legacy reader interrupted before its first file',
    () async {
      final phone = (await family(w, solo: true, publish: false)).single;
      final local = await phone.local();
      final abandoned = SyncIdentityV2.newSyncId();
      final orphanedKey = 'recovery.read.$abandoned.$kDeviceKeysSecret';
      final liveKey = 'recovery.read.$sid.$kDeviceKeysSecret';
      final now = DateTime.utc(2026, 12, 1);
      for (final id in [abandoned, sid]) {
        // 1.0.7–1.0.9 wrote the credential before creating any workspace file.
        await phone.generations
            .recoveryReader(id)
            .deviceKeys
            .restoreReadWorkspace(local.keys);
      }
      expect(phone.secrets.values, contains(orphanedKey));
      expect(phone.secrets.values, contains(liveKey));
      expect(
        (await phone.files.listNames()).where(
          (n) => n.startsWith('recovery.read.'),
        ),
        isEmpty,
      );

      final restore = RecoveryJournal(
        operationId: SyncIdentityV2.newSyncId(),
        phase: RecoveryPhase.downloading,
        data: {
          'payload': {'identity': local.identity.toJson()},
        },
      );
      FlutterSecureStorage.setMockInitialValues(phone.secrets.values);
      addTearDown(() => FlutterSecureStorage.setMockInitialValues({}));
      final providers = ProviderContainer();
      addTearDown(providers.dispose);
      final secrets = providers.read(secretStoreProvider);
      final reopened = GenerationStore(secrets: secrets, files: phone.files);
      await withClock(
        Clock.fixed(now),
        () => reopened.pruneRecoveryWorkspaces(restore),
      );
      final age = 'recovery.read.$abandoned.$recoveryWorkspaceAgeFile';
      expect(await phone.files.read(age), isNotNull);
      expect(await secrets.read(orphanedKey), isNotNull);
      expect(
        await phone.files.read('recovery.read.$sid.$recoveryWorkspaceAgeFile'),
        isNull,
      );
      await withClock(
        Clock.fixed(now.add(const Duration(days: 30))),
        () => reopened.pruneRecoveryWorkspaces(restore),
      );
      expect(await phone.files.read(age), isNull);
      expect(await secrets.read(orphanedKey) != null, isFalse);
      expect(await secrets.read(liveKey) != null, isTrue);
      expect(await secrets.read(kDeviceKeysSecret) != null, isTrue);
    },
  );

  test('solo v1 activation owns lock once, restores automatically and syncs after restart', () async {
    useLegacyFamilyFormat();
    final original = await appPhone();
    addTearDown(original.dispose);
    final c = original.container;
    await c.read(familyControllerProvider.future);
    await c
        .read(familyControllerProvider.notifier)
        .createFamily(deviceName: 'Aritz');
    final display = await c
        .read(recoveryApplicationProvider.notifier)
        .createCode()
        .timeout(const Duration(seconds: 20));
    expect(display.words, hasLength(24));
    expect(
      await c.read(recoveryApplicationProvider.notifier).takeCreatedCode(),
      isNull,
    );
    final originalIdentity = (await c.read(familyStoreProvider).readSyncV2())!;
    await eventually(() => w.worker.watchers(originalIdentity.syncId) == 1);

    final empty = await appPhone();
    addTearDown(empty.dispose);
    await empty.container
        .read(recoveryApplicationProvider.notifier)
        .restoreWords(display.words.join(' '));
    await eventually(
      () async =>
          (await empty.container.read(familyStoreProvider).readSyncV2())
              ?.syncId ==
          originalIdentity.syncId,
    );
    expect(
      await empty.container.read(familyStoreProvider).remoteSyncEnabled(),
      isTrue,
    );
    await eventually(
      () => c.read(familyStoreProvider).isTransferred(),
      reason: 'old phone transferred by WebSocket',
    );
    empty.restart();
    empty.container.read(syncControllerProvider);
    await empty.container.read(familyControllerProvider.future);
    final beforeEdit = V2SyncState.fromJson(
      await empty.container.read(familyStoreProvider).readSyncV2State(),
    ).version!;
    await empty.container
        .read(familyControllerProvider.notifier)
        .upsertRecipient(
          const Recipient(
            id: 'leo',
            name: 'Leo',
            colorIndex: 0,
            archived: false,
          ),
        );
    await eventually(() async {
      final stored = await empty.container
          .read(familyStoreProvider)
          .readSyncV2State();
      return V2SyncState.fromJson(stored).version! > beforeEdit;
    });
    final local = await empty.container.read(familyStoreProvider).load();
    final keys = (await empty.container.read(deviceKeysStoreProvider).read())!;
    final got = await w.client.getList(
      V2Auth(
        syncId: originalIdentity.syncId,
        deviceId: originalIdentity.deviceId,
        credential: keys.serviceCredential,
      ),
    ) as V2GetOk;
    final reader = StoredPhone();
    final payload = await RecoveryExporter(
      empty.container.read(generationStoreProvider),
      EngineRecoveryReader(
        generations: reader.generations,
        transport: w.client,
      ),
    ).capture(originalIdentity.syncId);
    final downloaded = await reader.reader(w).download(payload, const {}, null);
    expect(
      downloaded.installation!.doc.record(Collections.recipients, 'leo'),
      isNotNull,
    );
    expect(local!.identity.paired, isFalse);
    expect(got.snapshot.common, isNotEmpty);
  });

  test(
    'solo activation intent resumes automatically after offline restart',
    () async {
      final phone = await appPhone();
      addTearDown(phone.dispose);
      await phone.container.read(familyControllerProvider.future);
      await phone.container
          .read(familyControllerProvider.notifier)
          .createFamily(deviceName: 'Aritz');
      await acceptRg4PrivacyNotice(phone);
      w.offline = true;
      await expectLater(
        phone.container.read(recoveryApplicationProvider.notifier).createCode(),
        throwsA(isA<RecoveryApplicationException>()),
      );
      final identity = (await phone.container
          .read(familyStoreProvider)
          .readSyncV2())!;
      expect(
        await phone.container
            .read(familyStoreProvider)
            .recoveryActivationPending(),
        isTrue,
      );
      phone.restart();
      phone.container.read(syncControllerProvider);
      w.offline = false;
      await eventually(
        () async {
          final material = await phone.container
              .read(recoveryStoreProvider)
              .readMaterial(identity.syncId);
          return material != null;
        },
        timeout: const Duration(seconds: 20),
        reason: 'automatic solo activation',
      );
      expect(
        (await phone.container.read(familyStoreProvider).readSyncV2())!.syncId,
        identity.syncId,
      );
      expect(
        await phone.container
            .read(familyStoreProvider)
            .recoveryActivationPending(),
        isFalse,
      );
      final display = await phone.container
          .read(recoveryApplicationProvider.notifier)
          .takeCreatedCode();
      expect(display!.words, hasLength(24));
      expect(
        await phone.container
            .read(recoveryApplicationProvider.notifier)
            .takeCreatedCode(),
        isNull,
      );
    },
  );

  test('the first code retries while the same app stays open', () async {
    final phone = await appPhone();
    addTearDown(phone.dispose);
    final c = phone.container;
    await c.read(familyControllerProvider.future);
    await c
        .read(familyControllerProvider.notifier)
        .createFamily(deviceName: 'Aritz');
    await acceptRg4PrivacyNotice(phone);
    await c.read(syncControllerProvider.notifier).waitForCurrentSync();
    w.recoveryUnavailable = true;
    await expectLater(
      c.read(recoveryApplicationProvider.notifier).createCode(),
      throwsA(isA<RecoveryApplicationException>()),
    );
    final identity = (await c.read(familyStoreProvider).readSyncV2())!;
    await c.read(syncControllerProvider.notifier).waitForCurrentSync();
    w.recoveryUnavailable = false;
    await eventually(
      () async =>
          await c.read(recoveryStoreProvider).readMaterial(identity.syncId) !=
          null,
      reason: 'automatic solo activation without restarting',
    );
  });

  for (final throughApplication in [false, true]) {
    test(
      'words alone recover real common and all authorized scopes after offline epochs (${throughApplication ? 'application' : 'engine'})',
      () async {
        final phones = await family(w);
        final owner = phones[0], leo = phones[1], nora = phones[2];
        await protect(owner, 'nora');
        await owner.gift(
          'nora',
          'initial-secret',
          'First secret',
          secret: true,
        );
        await owner.sync(w);
        await leo.sync(w);
        final code = RecoveryCode.generate();
        await (await owner.maintenance(w)).create(code);
        expect(
          (await (await owner.maintenance(w)).status()).readiness,
          RecoveryReadiness.confirmationPending,
        );

        // A scope that did not exist in the capsule, with an old live slot while
        // its writer and the code holder are disconnected through three epochs.
        await nora.sync(w);
        await protect(nora, 'leo');
        await nora.gift('leo', 'later-scope', 'Later secret', secret: true);
        await nora.sync(w);
        for (var i = 0; i < 3; i++) {
          final local = await leo.local();
          final registry = await local.registry();
          final view = await registry.viewFor(
            me: local.node,
            mySigningKey: local.keys.publicKeys.signing,
            livePeople: livePeopleOf(await local.common()),
          );
          await leo.family.saveRegistry(
            await registry.withRevocation(
              await Revocation.create(
                keys: local.keys,
                by: registry.recordByDigest(view.self.recordDigest)!,
                deviceId: 'extra$i',
              ),
            ),
          );
          await leo.gift('aritz', 'remote$i', 'Remote $i');
          await leo.gift('nora', 'rotated$i', 'Rotated $i', secret: true);
          await leo.sync(w);
        }
        final wordlist = RecoveryWordlist.parse(
          File('assets/recovery/bip39-english.txt').readAsStringSync(),
        );
        final words = code.toWords(wordlist).join(' ');
        owner.secrets.values.clear();
        owner.files.files
            .clear(); // Simulate uninstall: no local state survives.
        final application = throughApplication ? await appPhone() : null;
        if (application != null) addTearDown(application.dispose);
        final empty = StoredPhone(
          secrets: application?.secrets,
          files: application?.files,
        );
        final mutations = w.mutations;
        w.beforeSyncMutation = () async {
          expect(
            (await empty.recovery.readRestore())?.phase,
            RecoveryPhase.active,
            reason: 'ordinary writes require a fully validated installation',
          );
        };
        if (application == null) {
          await empty
              .restorer(w)
              .start(RecoveryCode.fromWords(words, wordlist));
        } else {
          await application.container
              .read(recoveryApplicationProvider.notifier)
              .restoreWords(words);
        }
        final restored = (await empty.recovery.readRestore())!;
        expect(restored.phase, RecoveryPhase.active);
        if (application == null) {
          expect(
            w.mutations,
            mutations,
            reason: 'validation/download only GET; claim is separate',
          );
        }
        final stored = (await empty.family.load())!;
        expect(
          stored.doc.record(Collections.gifts, 'remote2')?['title'],
          'Remote 2',
        );
        expect(
          (await empty.family.readScope('leo'))!
              .record(Collections.gifts, 'later-scope')?['title'],
          'Later secret',
        );
        expect(
          (await empty.family.readScope('nora'))!
              .record(Collections.gifts, 'rotated2')?['title'],
          'Rotated 2',
        );
        expect(await empty.family.readScope('aritz'), isNull);
        expect(
          (await empty.keys.readKeyring(list)).people,
          isNot(contains('aritz')),
        );
        expect(await empty.family.remoteSyncEnabled(), isTrue);
        if (application == null) {
          await empty.sync(w);
        } else {
          await eventually(
            () => w.worker.watchers(sid) == 1,
            reason: 'restoration starts sync and WebSocket automatically',
          );
        }
      },
    );
  }

  test(
    'restored application clock advances past its durable HLC after restart',
    () async {
      final owner = (await family(w, solo: true)).single;
      final floor = Hlc(
        millis: DateTime.now().millisecondsSinceEpoch + 100000,
        counter: 5,
        node: 'aritz-phone',
      );
      await owner.family.raiseRecoveryRevisionFloors({}, hlc: floor);
      final code = RecoveryCode.generate();
      await (await owner.maintenance(w)).create(code);
      final application = await appPhone();
      addTearDown(application.dispose);
      await application.container
          .read(recoveryApplicationProvider.notifier)
          .restoreQr(code.toQrText());
      application.restart();
      application.container.read(syncControllerProvider);
      await application.container.read(familyControllerProvider.future);
      await application.container
          .read(familyControllerProvider.notifier)
          .upsertRecipient(
            const Recipient(
              id: 'leo',
              name: 'Leo',
              colorIndex: 1,
              archived: false,
            ),
          );
      final stored = (await application.container
          .read(familyStoreProvider)
          .load())!;
      expect(stored.doc.maxStamp, greaterThan(floor));
      expect(stored.doc.maxStamp!.node, floor.node);
    },
  );

  test(
    'solo restoration survives restart and publishes a later edit',
    () async {
      final owner = (await family(w, solo: true)).single;
      final code = RecoveryCode.generate();
      await (await owner.maintenance(w)).create(code);
      final empty = StoredPhone();
      final versionBeforeClaim = w.worker.versionOf(sid)!;
      expect((await empty.restorer(w).start(code)).phase, RecoveryPhase.active);
      expect(w.worker.versionOf(sid), versionBeforeClaim + 1);
      expect((await empty.family.load())!.identity.paired, isFalse);
      final restarted = StoredPhone(secrets: empty.secrets, files: empty.files);
      expect(await restarted.family.remoteSyncEnabled(), isTrue);
      await restarted.gift('leo', 'after-restart', 'Later edit');
      await restarted.sync(w);
      final independent = StoredPhone();
      final payload = await RecoveryExporter(
        restarted.generations,
        restarted.reader(w),
      ).capture(sid);
      final got = await independent.reader(w).download(payload, const {}, null);
      expect(
        got.installation!.doc.record(
          Collections.gifts,
          'after-restart',
        )?['title'],
        'Later edit',
      );
    },
  );

  test('revoked recovery rejected before installing any family', () async {
    final owner = (await family(w, solo: true)).single;
    final code = RecoveryCode.generate();
    await (await owner.maintenance(w)).create(code);
    w.recoveries.revoke(sid, 'aritz-phone');
    final empty = StoredPhone();
    final journal = await empty.restorer(w).start(code);
    expect(journal.phase, RecoveryPhase.needsAttention);
    expect(await empty.family.load(), isNull);
    expect(w.worker.hasList(sid), isTrue);
  });

  for (final restoreStale in [false, true]) {
    test(
      'remote deletion retires the secret scope (restore stale: $restoreStale)',
      () async {
        final owner = (await family(w, solo: true)).single;
        await protect(owner, 'nora');
        await owner.gift('nora', 'secret', 'Patinete', secret: true);
        await owner.sync(w);
        final local = await owner.local();
        final before = await local.common();
        final slot = (await owner.family.readSlots()).slotOf(
          'nora',
          local.node,
        )!;
        expect(w.worker.slotVersions(sid), contains('nora/${local.node}'));
        expect(await owner.family.readRecoveryScopes(), contains('nora'));
        final code = RecoveryCode.generate();
        if (restoreStale) {
          await (await owner.maintenance(w)).create(code);
          final scope = (await owner.family.readScope('nora'))!;
          await owner.family.saveScope(
            'nora',
            scope.set(
              HlcClock(node: local.node, last: scope.maxStamp),
              ScopeCollections.wishPlans,
              'local-plan',
              {
                'recipientId': 'nora',
                'sourceWishId': 'wish',
                'claimantPersonId': 'aritz',
                'title': 'Patinete',
                'status': 'idea',
              },
            ),
          );
        }

        final view = await (await local.registry()).viewFor(
          me: local.node,
          mySigningKey: local.keys.publicKeys.signing,
          livePeople: livePeopleOf(before),
        );
        final commonKeys = (await local.readCommonKeys())!;
        final remote = before.delete(
          HlcClock(node: local.node, last: before.maxStamp),
          Collections.recipients,
          'nora',
        );
        final auth = await owner.auth();
        final snap = (await w.client.getList(auth) as V2GetOk).snapshot;
        expect(
          await w.client.putList(
            auth,
            version: snap.version,
            body: V2SnapshotUpload(
              common: await sealFamilyEnvelope(
                doc: remote,
                candidate: commonKeys.keyring
                    .entry(commonKeys.lastKid!)!
                    .candidate,
                writer: view.self,
                revision: commonKeys.revision + 1,
                signer: local.keys,
              ),
              registry: Map<String, Object?>.from(snap.registry! as Map),
              keyPackages: snap.keyPackages,
              slots: [
                V2SlotChange(
                  personId: 'nora',
                  deviceId: local.node,
                  data: null,
                ),
              ],
            ),
          ),
          isA<V2WriteOk>(),
        );
        expect(
          w.worker.slotVersions(sid),
          isNot(contains('nora/${local.node}')),
        );
        if (restoreStale) {
          expect(
            (await owner.family.readScope('nora'))!
                .record(ScopeCollections.wishPlans, 'local-plan')?['title'],
            'Patinete',
          );
          expect(
            (await owner.restorer(w).start(code)).phase,
            RecoveryPhase.active,
          );
          expect(
            (await owner.family.load())!.doc
                .record(Collections.recipients, 'nora')!
                .isDeleted,
            isTrue,
          );
        } else {
          await owner.sync(w);
        }

        expect(await owner.family.readRecoveryScopes(), isEmpty);
        expect(
          (await owner.family.readSlots()).people,
          isNot(contains('nora')),
        );
        expect(
          w.worker.slotVersions(sid),
          isNot(contains('nora/${local.node}')),
        );
        expect(
          (await owner.family.readRecoveryRevisionFloors())
              .slots['nora/${local.node}'],
          slot.header.revision,
        );
        if (!restoreStale) {
          final maintenance = await owner.maintenance(w);
          await maintenance.create(code);
          expect(
            (await maintenance.status()).readiness,
            RecoveryReadiness.confirmationPending,
          );
        }
      },
    );
  }

  test(
    'restoring keeps a surprise that was only in the slot of a removed phone',
    () async {
      final phones = await family(w);
      final [owner, leo, nora, ...] = phones;
      await protect(leo, 'nora');
      await leo.sync(w);
      await owner.sync(w);
      final code = RecoveryCode.generate();
      await (await owner.maintenance(w)).create(code);
      await leo.gift('nora', 'only-in-slot', 'Patinete', secret: true);
      // Slots are sealed again with a change of the common.
      await leo.gift('aritz', 'other', 'Publish');
      await leo.sync(w);
      // What a round that stopped while it prepared the cut leaves: the slot is
      // saved, and nothing else has a copy.
      final mine = await owner.local();
      final view = await (await mine.registry()).viewFor(
        me: mine.node,
        mySigningKey: mine.keys.publicKeys.signing,
        livePeople: livePeopleOf(await mine.common()),
      );
      final (slots, _) = await (await mine.slots()).merge(
        (await leo.family.readSlots()).all,
        view: view,
      );
      final opened = await openScope(
        personId: 'nora',
        slots: slots,
        keyring: await mine.readKeyring(),
        view: view,
      );
      expect(
        opened!.doc.record(Collections.gifts, 'only-in-slot')?['title'],
        'Patinete',
      );
      await owner.family.saveSlots(slots);
      expect(
        (await owner.family.readScope('nora'))
            ?.record(Collections.gifts, 'only-in-slot'),
        isNull,
      );
      await nora.sync(w);
      final local = await nora.local();
      final registry = await local.registry();
      final revoked = await revokeDevice(
        registry: registry,
        view: await registry.viewFor(
          me: local.node,
          mySigningKey: local.keys.publicKeys.signing,
          livePeople: livePeopleOf(await local.common()),
        ),
        myKeys: local.keys,
        deviceId: 'leo-phone',
      );
      await nora.family.saveRegistry(revoked.registry);
      await nora.gift('aritz', 'trigger', 'Publish');
      await nora.sync(w);
      expect((await owner.restorer(w).start(code)).phase, RecoveryPhase.active);
      expect(
        (await owner.family.readScope('nora'))
            ?.record(Collections.gifts, 'only-in-slot')?['title'],
        'Patinete',
      );
    },
  );

  test(
    'missing packages remain incomplete, preserve existing family, no PUT',
    () async {
      final phones = await family(w);
      final owner = phones[0], leo = phones[1];
      final code = RecoveryCode.generate();
      await (await owner.maintenance(w)).create(code);
      await protect(leo, 'nora');
      await leo.gift('nora', 'never-open', 'Secret', secret: true);
      await leo.sync(w);
      w.worker.tamper = (method, uri, response) {
        if (method != 'GET' || uri.path != '/v2/lists/$sid') return response;
        final body = response.json();
        body['keyPackages'] = <Object?>[];
        return SyncResponse(
          response.status,
          response.headers,
          Uint8List.fromList(utf8.encode(jsonEncode(body))),
        );
      };
      final previous = (await owner.family.load())!.doc.canonicalJson();
      final mutations = w.mutations;
      final journal = await owner.restorer(w).start(code);
      expect(journal.phase, RecoveryPhase.needsAttention);
      expect((await owner.family.load())!.doc.canonicalJson(), previous);
      expect(w.mutations, mutations);
      w.worker.tamper = null;
      expect(
        (await owner.restorer(w).retryIncomplete()).phase,
        RecoveryPhase.active,
      );
      expect(
        (await owner.family.readScope('nora'))!
            .record(Collections.gifts, 'never-open')?['title'],
        'Secret',
      );
    },
  );

  test('writer revision floors are allocated before publish, retained after restart', () async {
    final phones = await family(w);
    final owner = phones[0];
    await protect(owner, 'nora');
    await owner.sync(w);
    final floor = DateTime.now().millisecondsSinceEpoch + 100000;
    await owner.family.raiseRecoveryRevisionFloors({
      'nora/aritz-phone': floor,
    }, hlc: Hlc(millis: floor, counter: 5, node: 'aritz-phone'));
    await owner.gift('leo', 'trigger', 'Publish');
    final restart = StoredPhone(secrets: owner.secrets, files: owner.files);
    await restart.sync(w);
    expect(
      (await restart.family.readSlots())
          .slotOf('nora', 'aritz-phone')!
          .header
          .revision,
      greaterThan(floor),
    );
    expect(
      (await restart.family.readRecoveryRevisionFloors())
          .slots['nora/aritz-phone'],
      greaterThan(floor),
    );
  });

  test(
    'pending update and exact ciphertext survive restart and lost response',
    () async {
      final owner = (await family(w, solo: true)).single;
      final code = RecoveryCode.generate();
      await (await owner.maintenance(w)).create(code);
      await owner.family.saveIdentity(
        (await owner.family.load())!.identity.copyWith(deviceName: 'Nora'),
      );
      await owner.sync(w);
      w.offline = true;
      await expectLater(
        (await owner.maintenance(w)).maintain(),
        throwsA(isA<SyncTransportException>()),
      );
      expect(await owner.recovery.readMaintenance(sid), isNotNull);
      final restarted = StoredPhone(secrets: owner.secrets, files: owner.files);
      expect(
        (await (await restarted.maintenance(w)).status()).readiness,
        RecoveryReadiness.updatePending,
      );
      w.offline = false;
      w.loseUpdate = true;
      await expectLater(
        (await restarted.maintenance(w)).maintain(),
        throwsA(isA<SyncTransportException>()),
      );
      final exact = await restarted.recovery.readMaintenance(sid);
      expect((exact!['intent'] as Map)['phase'], 'send');
      await (await restarted.maintenance(w)).maintain();
      expect(
        (await (await restarted.maintenance(w)).status()).readiness,
        RecoveryReadiness.confirmationPending,
      );
      expect(await restarted.recovery.readMaintenance(sid), isNull);
    },
  );

  test('capsule keeps both outboxes and pending signed revocations through restore', () async {
    final phones = await family(w);
    final owner = phones[0];
    await protect(owner, 'nora');
    await owner.sync(w);
    final local = await owner.local();
    final state = await local.readState();
    final view = await (await local.registry()).viewFor(
      me: local.node,
      mySigningKey: local.keys.publicKeys.signing,
      livePeople: livePeopleOf(await local.common()),
    );
    final revocation = await Revocation.create(
      keys: local.keys,
      by: (await local.registry()).recordByDigest(view.self.recordDigest)!,
      deviceId: 'extra0',
    );
    final operation = (await (await local.registry()).withRevocation(
      revocation,
    )).toJson();
    final snapshot =
        (await w.client.getList(await owner.auth()) as V2GetOk).snapshot;
    final v3 = snapshot.keyPackages.where((p) => p['v'] == 3).toList();
    final v4 = snapshot.keyPackages.where((p) => p['v'] == 4).take(1).toList();
    await local.saveState(
      state.copyWith(
        pendingRevocations: {'extra0'},
        pendingUnbackedRevocations: {'extra1'},
        revocationOperations: {'extra0': operation},
        keyPackageOutbox: v3,
      ),
    );
    await local.saveCommonKeys(
      (await local.readCommonKeys())!.copyWith(outbox: v4),
    );
    final code = RecoveryCode.generate();
    await (await owner.maintenance(w)).create(code);
    final empty = StoredPhone();
    expect((await empty.restorer(w).start(code)).phase, RecoveryPhase.active);
    final installed = await (await empty.local()).readState();
    expect(installed.pendingRevocations, {'extra0'});
    expect(installed.pendingUnbackedRevocations, {'extra1'});
    expect(installed.revocationOperations['extra0'], operation);
    expect(installed.keyPackageOutbox, containsAll(v3));
    expect(
      (await (await empty.local()).readCommonKeys())!.outbox,
      containsAll(v4),
    );
  });

  test(
    'rotation verifies candidate before commit; retired words cannot restore',
    () async {
      final owner = (await family(w, solo: true)).single;
      final old = RecoveryCode.generate(), next = RecoveryCode.generate();
      await (await owner.maintenance(w)).create(old);
      final upkeep = await owner.maintenance(w);
      await upkeep.rotate(next);
      expect(
        (await (await owner.maintenance(w)).status()).readiness,
        RecoveryReadiness.confirmationPending,
      );
      await owner.recovery.confirmCode(
        sid,
        (await owner.recovery.takeCodeDisplay(sid))!,
      );
      await upkeep.resume();
      final rejected = StoredPhone();
      expect(
        (await rejected.restorer(w).start(old)).phase,
        RecoveryPhase.needsAttention,
      );
      final accepted = StoredPhone();
      expect(
        (await accepted.restorer(w).start(next)).phase,
        RecoveryPhase.active,
      );
    },
  );

  test(
    'approved person change retires old code before allowing a fresh code',
    () async {
      final phones = await family(w);
      final owner = phones[0], nora = phones[2];
      final old = RecoveryCode.generate();
      await (await owner.maintenance(w)).create(old);
      final local = await owner.local();
      final approving = await nora.local();
      var registry = await local.registry();
      final updated = await DeviceRecord.create(
        keys: local.keys,
        listId: list,
        deviceId: local.node,
        personId: 'leo',
        seq: 2,
      );
      registry = await registry.withRecord(updated);
      registry = await registry.withVouch(
        await Vouch.create(
          keys: approving.keys,
          voucher: registry.records.firstWhere(
            (r) => r.deviceId == approving.node,
          ),
          record: updated,
        ),
      );
      await owner.family.prepareSelfPersonChange(
        personId: 'leo',
        registry: registry,
        orphans: [],
      );
      await owner.family.finishSelfPersonChange();
      await (await owner.maintenance(w)).maintain();
      await owner.sync(w);
      expect(
        (await (await owner.maintenance(w)).status()).readiness,
        RecoveryReadiness.absent,
      );
      final rejected = StoredPhone();
      expect(
        (await rejected.restorer(w).start(old)).phase,
        RecoveryPhase.needsAttention,
      );
      final next = RecoveryCode.generate();
      await (await owner.maintenance(w)).create(next);
      final empty = StoredPhone();
      expect((await empty.restorer(w).start(next)).phase, RecoveryPhase.active);
      expect((await empty.family.load())!.identity.selfRecipientId, 'leo');
    },
  );

  test('exporter inspects real migration, person, protection and local-resource blockers', () async {
    final owner = (await family(w, solo: true)).single;
    final exporter = RecoveryExporter(owner.generations, owner.reader(w));
    Future<void> blocked() =>
        expectLater(exporter.capture(sid), throwsA(isA<RecoveryIncomplete>()));
    await owner.family.savePendingV2({'pending': true});
    await blocked();
    await owner.family.savePendingV2(null);
    await owner.family.saveLegacyV1({'pending': true});
    await blocked();
    await owner.family.saveLegacyV1(null);
    await owner.secrets.write('family.selfPersonChange', '{"pending":true}');
    await blocked();
    await owner.secrets.delete('family.selfPersonChange');
    await owner.family.saveProtectionOperation({'pending': true});
    await blocked();
    await owner.files.delete('family.protection');
    final scope = FamilyDoc.empty(list).set(
      HlcClock(node: 'aritz-phone'),
      Collections.gifts,
      'local-only',
      {'recipientId': 'nora', 'title': 'Pending'},
    );
    await owner.family.saveOverflow(
      'nora',
      scope.collections[Collections.gifts]!.values.toList(),
    );
    await blocked();
    await owner.family.replaceOverflow('nora', []);
    await owner.family.saveScope('nora', scope);
    await blocked();
  });

  test(
    'a code never goes over the family of the phone, nor stops its sync',
    () async {
      final phone = await appPhone();
      addTearDown(phone.dispose);
      await phone.container.read(familyControllerProvider.future);
      await phone.container
          .read(familyControllerProvider.notifier)
          .createFamily(deviceName: 'Aritz');
      await acceptRg4PrivacyNotice(phone);
      final display = await phone.container
          .read(recoveryApplicationProvider.notifier)
          .createCode();
      final identity = (await phone.container
          .read(familyStoreProvider)
          .readSyncV2())!;
      await eventually(() => w.worker.watchers(identity.syncId) == 1);
      await expectLater(
        phone.container
            .read(recoveryApplicationProvider.notifier)
            .restoreQr(display.qrText),
        throwsA(
          isA<RecoveryApplicationException>().having(
            (e) => e.code,
            'code',
            'has_family',
          ),
        ),
      );
      expect(
        await phone.container.read(familyStoreProvider).isTransferred(),
        isFalse,
      );
      expect(
        await phone.container.read(recoveryStoreProvider).readRestore(),
        isNull,
      );
      await eventually(() => w.worker.watchers(identity.syncId) == 1);
    },
  );

  test(
    'revoked writers left in the manifest do not block authorized recovery',
    () async {
      final phones = await family(w);
      final owner = phones[0], leo = phones[1];
      await protect(owner, 'nora');
      await owner.gift('nora', 'shared-secret', 'Secret', secret: true);
      await owner.sync(w);
      await leo.sync(w);
      final local = await owner.local();
      final registry = await local.registry();
      await owner.family.saveRegistry(
        await registry.withRevocation(
          await Revocation.create(
            keys: local.keys,
            by: registry.records.firstWhere((r) => r.deviceId == local.node),
            deviceId: 'leo-phone',
          ),
        ),
      );
      await owner.sync(w);
      final code = RecoveryCode.generate();
      await (await owner.maintenance(w)).create(code);
      final empty = StoredPhone();
      expect((await empty.restorer(w).start(code)).phase, RecoveryPhase.active);
      expect(
        (await empty.family.readScope('nora'))!
            .record(Collections.gifts, 'shared-secret'),
        isNotNull,
      );
    },
  );

  test('restoring over the same generation preserves its archive and future maintenance', () async {
    final owner = (await family(w, solo: true)).single;
    final code = RecoveryCode.generate();
    await (await owner.maintenance(w)).create(code);
    expect((await owner.restorer(w).start(code)).phase, RecoveryPhase.active);
    final restarted = StoredPhone(secrets: owner.secrets, files: owner.files);
    expect(await restarted.generations.generationIds(), hasLength(2));
    await restarted.gift('leo', 'after-local-restore', 'After');
    await restarted.sync(w);
    await (await restarted.maintenance(w)).maintain();
    expect(
      (await (await restarted.maintenance(w)).status()).readiness,
      RecoveryReadiness.prepared,
    );
  });

  test(
    'exhausted common writer revision never persists a wrapped counter',
    () async {
      final owner = (await family(w, solo: true)).single;
      final local = await owner.local();
      final keys = (await local.readCommonKeys())!;
      const maxRevision = 0x1fffffffffffff;
      await local.saveCommonKeys(keys.copyWith(revision: maxRevision));
      await owner.gift('leo', 'counter', 'Counter');
      await expectLater(owner.sync(w), throwsA(isA<CommonStateException>()));
      expect((await local.readCommonKeys())!.revision, maxRevision);
    },
  );

  test('credential replaced makes old real engine transferred without retry mutation', () async {
    final owner = (await family(w, solo: true)).single;
    final code = RecoveryCode.generate();
    await (await owner.maintenance(w)).create(code);
    final empty = StoredPhone();
    await empty.restorer(w).start(code);
    await expectLater(owner.sync(w), throwsA(isA<V2TransferredException>()));
    expect(await owner.family.isTransferred(), isTrue);
    final calls = w.mutations;
    await expectLater(owner.sync(w), throwsStateError);
    expect(w.mutations, calls);
  });
}
