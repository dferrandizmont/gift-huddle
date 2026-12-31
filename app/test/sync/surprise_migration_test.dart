// Whole migrations with real encryption. On a busy machine several pass the
// default 30 s, and one that times out goes on running over the worker of the
// next test. The limits here only catch a hang; none of them is a check.
@Timeout(Duration(minutes: 5))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/platform/task_runner.dart';
import 'package:regalos/core/platform/task_runner_inline.dart' as inline;
import 'package:regalos/core/prefs/shared_preferences_provider.dart';
import 'package:regalos/core/sync/access_policy.dart'
    show SurpriseKeyring, livePeopleOf;
import 'package:regalos/core/sync/common_envelope_v4.dart';
import 'package:regalos/core/sync/device_keys.dart' show DeviceKeys;
import 'package:regalos/core/sync/device_registry.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/exchange_file.dart';
import 'package:regalos/core/sync/family_candidate.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/family_envelope.dart';
import 'package:regalos/core/sync/family_key_bundle.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/legacy_contribution.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/protected_doc.dart';
import 'package:regalos/core/sync/protected_envelope.dart'
    show kMaxSurpriseGiftBytes, SealedSlot, SlotVersion, surpriseRecordBytes;
import 'package:regalos/core/sync/wish_boundary.dart';
import 'package:regalos/core/sync/wish_plan.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/protection_providers.dart';
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/data/family_index.dart'
    show FamilyRemoteExit;
import 'package:regalos/features/family/data/generation_store.dart';
import 'package:regalos/features/family/data/surprise_migration_journal.dart';
import 'package:regalos/features/family/presentation/pending_gifts_sheet.dart';
import 'package:regalos/features/sharing/application/share_service.dart';
import 'package:regalos/features/sync/application/app_sync_v2_local.dart';
import 'package:regalos/features/sync/application/common_v2.dart';
import 'package:regalos/features/sync/application/exchange_v2.dart';
import 'package:regalos/features/sync/application/family_devices.dart';
import 'package:regalos/features/sync/application/stored_sync_v2_local.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/application/sync_v2_engine.dart';
import 'package:regalos/features/sync/application/surprise_migration.dart';
import 'package:regalos/features/sync/application/v2_family_lock.dart';
import 'package:regalos/features/sync/application/v2_health_provider.dart';
import 'package:regalos/features/sync/application/v2_resolution_actions.dart';
import 'package:regalos/features/sync/data/sync_config.dart';
import 'package:regalos/features/sync/data/sync_connectivity.dart';
import 'package:regalos/features/sync/data/sync_transport.dart';
import 'package:regalos/features/sync/data/sync_transport_v2.dart';
import 'package:regalos/features/sync/domain/sync_clock.dart';
import 'package:regalos/features/sync/domain/sync_status.dart';
import 'package:regalos/features/sync/presentation/sync_texts.dart';
import 'package:regalos/l10n/app_localizations_es.dart';

import 'fixtures/family_1010_migration.dart';
import 'fixtures/mobile_surprise_migration_harness.dart';
import '../helpers/fake_keychain.dart';
import '../helpers/fake_sync_server.dart';
import '../helpers/memory_stores.dart';
import '../helpers/pump_app.dart' show mockPrefs;
import '../helpers/screens.dart' show driveAsync;
import 'invite_approval_view_test.dart' show screenApp;
import 'protected_harness.dart' show giftFields, registryOf;
import 'sync_harness.dart' show eventually;

typedef _Legacy = Family1010Migration;

final _migrationTestNow = DateTime.utc(2026, 12, 4, 1);

class _MigrationFiles extends MemoryFileStore {
  Future<void> Function()? onReadJournal;

  @override
  Future<Uint8List?> read(String name) async {
    if (name.startsWith('family.surpriseMigration.')) {
      final action = onReadJournal;
      onReadJournal = null;
      await action?.call();
    }
    return super.read(name);
  }
}

class _CountingSlotWorker extends MigrationTestWorker {
  final slotReads = <String>[];

  @override
  Future<V2SlotResult> getSlot(
    V2Auth auth, {
    required int version,
    required String personId,
    required String deviceId,
  }) {
    slotReads.add('$personId/$deviceId');
    return super.getSlot(
      auth,
      version: version,
      personId: personId,
      deviceId: deviceId,
    );
  }
}

class _WatchingWorker extends MigrationTestWorker {
  final events = StreamController<SyncEvent>.broadcast();
  Future<void> Function(int version)? afterPut;
  void Function()? beforeManifest;
  String? checkpointPendingFor;

  @override
  Stream<SyncEvent> watch(V2Auth auth) => events.stream;

  @override
  Future<V2MigrationResult<V2MigrationManifest>> getMigration(
    V2Auth auth, {
    required int version,
  }) async {
    if (auth.deviceId == checkpointPendingFor) {
      throw const V2MigrationException(409, 'checkpoint_pending');
    }
    beforeManifest?.call();
    return super.getMigration(auth, version: version);
  }

  @override
  Future<V2WriteResult> putList(
    V2Auth auth, {
    required int version,
    required V2SnapshotUpload body,
  }) async {
    final result = await super.putList(auth, version: version, body: body);
    if (result case V2WriteOk(:final version)) {
      await afterPut?.call(version);
    }
    return result;
  }
}

/// Runs [beforeNext] right before a transaction, after leaving [skip] pass.
class _GapLock extends V2FamilyLock {
  Future<void> Function()? beforeNext;
  int skip = 0;
  int runs = 0;

  @override
  Future<T> run<T>(Future<T> Function() action) async {
    runs++;
    final hook = beforeNext;
    if (hook != null && skip-- == 0) {
      beforeNext = null;
      await hook();
    }
    return super.run(action);
  }
}

/// Calls [onRead] before each read, which waits for it.
class _HookedSecrets extends MemorySecretStore {
  Future<void> Function(String key)? onRead;

  @override
  Future<String?> read(String key) async {
    await onRead?.call(key);
    return super.read(key);
  }
}

/// Runs [beforeWrite] once, before the next file is replaced.
class _HookedFiles extends MemoryFileStore {
  Future<void> Function()? beforeWrite;

  @override
  Future<void> writeAtomic(String name, Uint8List bytes) async {
    final hook = beforeWrite;
    beforeWrite = null;
    if (hook != null) await hook();
    return super.writeAtomic(name, bytes);
  }
}

class _UncertainInventoryWorker extends MigrationTestWorker {
  bool loseInventoryResponse = false;
  bool closeAfterInventory = false;
  void Function()? beforeInventory;
  Future<void> Function()? afterInventory;

  @override
  Future<V2MigrationResult<V2MigrationReceipt>> putMigrationInventory(
    V2Auth auth, {
    required int version,
    required SignedLegacyInventory inventory,
  }) async {
    beforeInventory?.call();
    final put = await super.putMigrationInventory(
      auth,
      version: version,
      inventory: inventory,
    );
    if (put is V2MigrationOk) await afterInventory?.call();
    if (put is V2MigrationOk && closeAfterInventory) {
      closeAfterInventory = false;
      throw StateError('closed after inventory commit');
    }
    if (put is V2MigrationOk && loseInventoryResponse) {
      loseInventoryResponse = false;
      throw V2MigrationResponseLost(
        version,
        const SyncTransportException(SyncFailure.network, 'response lost'),
      );
    }
    return put;
  }
}

class _ReconcilingPhone extends MigrationTestPhone
    implements ProtectionSyncLocal {
  _ReconcilingPhone(super.device, super.registry, super.common);

  void Function()? reconcile;

  @override
  Future<void> reconcileProtectionBeforePublish() async => reconcile?.call();
}

class _NeverRespondingWorker extends MigrationTestWorker {
  final requestStarted = Completer<void>();

  @override
  Future<V2GetResult> getList(
    V2Auth auth, {
    int? ifNoneMatch,
    bool requireWorkerError = true,
  }) async {
    if (!requestStarted.isCompleted) requestStarted.complete();
    return Completer<V2GetResult>().future;
  }
}

class _MigrationPollTimer implements Timer {
  _MigrationPollTimer(this.callback);

  final void Function() callback;
  @override
  bool isActive = true;
  @override
  int tick = 0;

  @override
  void cancel() => isActive = false;

  void fire() {
    if (!isActive) return;
    isActive = false;
    tick++;
    callback();
  }
}

class _MeasuredEd25519 extends DartEd25519 {
  final List<Hash> checks = [];
  int signs = 0;

  @override
  Future<bool> verify(List<int> message, {required Signature signature}) {
    checks.add(
      const DartSha256().hashSync([
        ...(signature.publicKey as SimplePublicKey).bytes,
        ...signature.bytes,
        ...message,
      ]),
    );
    return super.verify(message, signature: signature);
  }

  @override
  Future<Signature> sign(
    List<int> message, {
    required KeyPair keyPair,
    PublicKey? publicKey,
  }) {
    signs++;
    return super.sign(message, keyPair: keyPair, publicKey: publicKey);
  }
}

class _MeasuredCryptography extends DartCryptography {
  final signatures = _MeasuredEd25519();

  @override
  Ed25519 ed25519() => signatures;
}

const _hangLimit = Duration(minutes: 1);

// See «an edit that lands during the comparison is not dropped».
const _sweepLead = 40;
const _sweepFrom = 30;
const _sweepTo = 70;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Legacy family;
  late MigrationTestPhone aritz;
  late MigrationTestPhone leo;
  late MigrationTestPhone nora;
  late MigrationTestWorker worker;
  late FamilyDoc common;
  late DeviceRegistry registry;

  setUpAll(() async {
    family = await _Legacy.create(now: _migrationTestNow);
    common = FamilyDoc.fromJson(
      (await open(
        family.commonV1,
        key: family.aritz.familyKey,
        expectedListId: _Legacy.listId,
      )).doc,
    );
    registry = family.registry;
  });

  setUp(() {
    worker = MigrationTestWorker();
    aritz = MigrationTestPhone(family.aritz, registry, common);
    leo = MigrationTestPhone(family.leo, registry, common);
    nora = MigrationTestPhone(family.nora, registry, common);
  });

  Future<void> start({
    int floor = 1,
    bool branches = false,
    Set<String>? active,
    bool withWeb = true,
  }) async {
    worker.version = 2;
    worker.floor = floor;
    worker.common = floor == 1 ? family.commonV1 : family.commonV2;
    worker.registry = registry.toJson();
    worker.packages = floor == 1
        ? []
        : family.commonPackages.map((p) => p.toJson()).toList();
    for (final phone in [aritz, leo, nora]) {
      if (active == null || active.contains(phone.identity.deviceId)) {
        worker.capabilities[phone.identity.deviceId] = floor;
      }
    }
    if (withWeb) {
      final webId = family.web.phone.id;
      final webRecord = family.aritz.view.member(webId)!.recordDigest;
      worker.capabilities[webId] = 4;
      worker.inventories[webId] = await SignedLegacyInventory.sign(
        LegacyInventory(
          listId: _Legacy.listId,
          syncId: _Legacy.syncId,
          owner: webId,
          ownerRecord: webRecord,
          revision: 1,
          entries: const [],
        ),
        record: registry.recordByDigest(webRecord)!,
        signer: family.web.phone.keys,
      );
    }
    if (branches) {
      for (final slot in [family.aritzBranch, family.leoBranch]) {
        worker.slots['${slot.header.personId}/${slot.header.writer}'] = (
          slot,
          2,
        );
      }
    }
  }

  Future<void> converge({
    List<MigrationTestPhone>? phones,
    int rounds = 8,
  }) async {
    for (var i = 0; i < rounds && worker.floor < 4; i++) {
      for (final phone in phones ?? [nora, aritz, leo]) {
        await phone.engine(worker).sync();
        if (worker.floor == 4) return;
      }
    }
  }

  FamilyDoc peopleOnly() => FamilyDoc(
    listId: _Legacy.listId,
    collections: {
      Collections.recipients: common.collections[Collections.recipients]!,
    },
  );

  Future<void> seedLegacyCommon(FamilyDoc doc) async {
    aritz.doc = leo.doc = nora.doc = doc;
    worker.common = await sealFamilyDoc(
      doc: doc,
      listId: _Legacy.listId,
      fromNode: aritz.node,
      at: '',
      key: aritz.familyKey,
    );
  }

  Future<void> acceptAll() async {
    for (final phone in [aritz, leo, nora]) {
      await SurpriseMigration.accept(phone);
    }
  }

  Future<(FakePhone, AppSyncV2Local)> appPhone({
    int floor = 1,
    MemoryFileStore? files,
    MemorySecretStore? secrets,
    FamilyDoc? initial,
    DeviceRegistry? initialRegistry,
    bool withController = false,
    SyncTiming timing = const SyncTiming(debounce: Duration(hours: 1)),
    MigrationTestPhone? source,
    V2FamilyLock? lock,
    Stream<bool>? connectivity,
  }) async {
    final phone = FakePhone(
      files: files,
      secrets: secrets,
      prefs: withController ? await mockPrefs() : null,
      extraOverrides: [
        if (lock != null) v2FamilyLockProvider.overrideWithValue(lock),
        if (withController) ...[
          syncTransportProvider.overrideWithValue(FakeSyncServer().connect()),
          syncV2TransportProvider.overrideWithValue(worker),
          syncTimingProvider.overrideWithValue(timing),
          if (connectivity != null)
            syncConnectivityProvider.overrideWithValue(connectivity),
        ],
      ],
    );
    addTearDown(phone.dispose);
    final store = phone.container.read(familyStoreProvider);
    final mobile = source ?? leo;
    final identity = mobile.identity;
    await store.saveFamily(
      StoredFamily(
        identity: FamilyIdentity(
          listId: identity.listId,
          node: identity.deviceId,
          deviceName: const {
            'aritz': 'Aritz',
            'nora': 'Nora',
            'leo': 'Leo',
          }[mobile.person]!,
          selfRecipientId: mobile.person,
          paired: true,
        ),
        key: mobile.familyKey,
        doc: initial ?? common,
      ),
    );
    await phone.container.read(deviceKeysStoreProvider).restore(mobile.keys);
    await store.saveSyncV2(identity);
    await store.saveRegistry(initialRegistry ?? registry);
    await store.raiseCommonFormatFloor(floor);
    final local = (await phone.container.read(
      FutureProvider(AppSyncV2Local.load).future,
    ))!;
    return (phone, local);
  }

  SyncV2Engine appEngine(FakePhone phone, AppSyncV2Local local) => SyncV2Engine(
    transport: worker,
    local: local,
    withinLock: phone.container.read(v2FamilyLockProvider).run,
    delayMigration: (_) async {},
  );

  Future<void> putConfirmedFull(FamilyDoc doc) async {
    worker.common = await SurpriseMigration.sealSimple(
      nora,
      doc,
      revision: worker.version + 1,
    );
    worker
      ..floor = 4
      ..mode = CommonKeyMode.simple.wireValue
      ..version += 1;
    worker.capabilities.updateAll((_, _) => 4);
  }

  Future<void> readyInventories() async {
    for (final phone in [aritz, leo, nora]) {
      final record = registry.recordByDigest(
        (await phone.view()).self.recordDigest,
      )!;
      worker.capabilities[phone.node] = 4;
      worker.inventories[phone.node] = await SignedLegacyInventory.sign(
        LegacyInventory(
          listId: _Legacy.listId,
          syncId: _Legacy.syncId,
          owner: phone.node,
          ownerRecord: record.digest,
          revision: 1,
          entries: const [],
        ),
        record: record,
        signer: phone.keys,
      );
    }
  }

  Future<SurpriseMigration> migrationFor(MigrationTestPhone phone) async =>
      SurpriseMigration(
        local: phone,
        transport: worker,
        auth: phone.auth,
        snapshot: (await worker.getList(phone.auth) as V2GetOk).snapshot,
        registry: phone.reg,
        view: await phone.view(),
      );

  Future<void> prepare(MigrationTestPhone phone) async {
    for (var attempt = 0; attempt < 20; attempt++) {
      try {
        await (await migrationFor(phone)).prepare(phone.doc);
        return;
      } on SurpriseMigrationRetry catch (retry) {
        if (!retry.progress) rethrow;
      }
    }
    fail('Migration preparation did not settle');
  }

  test(
    'a legacy phone admits RG 4 at 24 hours and retains its later edits',
    () async {
      var now = _migrationTestNow;
      await withClock(Clock(() => now), () async {
        await start();
        final remoteTime = now.add(
          kMaxHlcDrift + const Duration(milliseconds: 1),
        );
        final localTime = now.add(const Duration(days: 3));
        final incoming = withClock(
          Clock.fixed(remoteTime),
          () => common.set(
            HlcClock(node: nora.node),
            Collections.recipients,
            'nora',
            {'colorIndex': 6},
          ),
        );
        final pending = withClock(
          Clock.fixed(localTime),
          () => common.set(
            HlcClock(node: leo.node),
            Collections.occasions,
            'late-budget',
            {Occasion.budgetField: 4200},
          ),
        );
        await putConfirmedFull(incoming);
        final (phone, local) = await appPhone(initial: pending);
        final overflow = withClock(
          Clock.fixed(localTime.add(const Duration(hours: 1))),
          () => FamilyDoc.empty(common.listId).set(
            HlcClock(node: leo.node),
            Collections.gifts,
            'retained-overflow',
            giftFields('nora', 'Libro'),
          ),
        ).record(Collections.gifts, 'retained-overflow')!;
        await phone.container.read(familyStoreProvider).saveOverflow('nora', [
          overflow,
        ]);
        await local.saveState(
          V2SyncState(created: true, version: worker.version - 1),
        );
        await SurpriseMigration.accept(local);

        await expectLater(
          appEngine(phone, local).sync(),
          throwsA(isA<HlcDriftException>()),
        );
        expect(await local.commonFormatFloor(), 1);
        expect((await local.common()).sameContents(pending), isTrue);

        now = remoteTime.subtract(kMaxHlcDrift);
        await expectLater(
          appEngine(phone, local).sync(),
          throwsA(isA<SyncUploadClockException>()),
        );
        final installed = await local.common();
        expect(await local.commonFormatFloor(), 4);
        expect(
          installed.record(Collections.recipients, 'nora')?['colorIndex'],
          6,
        );
        expect(
          installed.record(Collections.occasions, 'late-budget')!.fields,
          pending.record(Collections.occasions, 'late-budget')!.fields,
        );
        expect(
          installed.record(Collections.surprises, overflow.id)?.fields,
          overflow.fields,
        );
        await phone.container
            .read(familyControllerProvider.notifier)
            .setOccasionBudget('late-budget', 4300);
        expect(
          (await local.common())
              .record(Collections.occasions, 'late-budget')!
              .fields[Occasion.budgetField]!
              .stamp
              .compareTo(overflow.fields['title']!.stamp),
          greaterThan(0),
        );
        expect(worker.fullWrites, 0);
      });
    },
  );

  test(
    'RG 4 sends a signed removal while the common is ahead of the clock',
    () async {
      await withClock(Clock.fixed(_migrationTestNow), () async {
        await start(floor: 4, withWeb: false);
        final future = _migrationTestNow.add(const Duration(days: 3));
        final incoming = withClock(
          Clock.fixed(future),
          () => common
              .set(HlcClock(node: nora.node), Collections.recipients, 'nora', {
                'colorIndex': 6,
              })
              .delete(HlcClock(node: nora.node), Collections.gifts, 'deleted'),
        );
        await putConfirmedFull(incoming);
        final originalCommon = Uint8List.fromList(worker.common!);
        final originalPackages = List.of(worker.packages);
        await nora.raiseCommonFormatFloor(kCommonEnvelopeV4Version);
        await nora.saveCommonKeyMode(CommonKeyMode.simple);
        final revocation = await revokeDevice(
          registry: nora.reg,
          view: await nora.reg.viewFor(
            me: nora.node,
            mySigningKey: nora.keys.publicKeys.signing,
            livePeople: livePeopleOf(nora.doc),
            rules: IdentityRules.common4,
          ),
          myKeys: nora.keys,
          deviceId: leo.node,
        );
        nora.reg = revocation.registry;
        final before = worker.fullWrites;

        await expectLater(
          nora.engine(worker).sync(),
          throwsA(isA<HlcDriftException>()),
        );

        expect(worker.fullWrites, before + 1);
        expect(worker.common, originalCommon);
        expect(worker.packages, originalPackages);
        expect(worker.registry, revocation.registry.toJson());
      });
    },
  );

  test(
    'RG 4 keeps receiving while a saved upload waits across restart',
    () async {
      final watching = _WatchingWorker();
      worker = watching;
      addTearDown(watching.events.close);
      final corrected = DateTime.fromMillisecondsSinceEpoch(
        _migrationTestNow.millisecondsSinceEpoch,
      );
      final future = corrected.add(const Duration(days: 3));
      final eligibleAt = future.subtract(kMaxHlcDrift);
      var now = future;
      final deadlineTimers = <_MigrationPollTimer>[];
      await withClock(
        Clock(() => now),
        () => runZoned(
          () async {
            await start();
            final remoteClock = HlcClock(
              node: nora.node,
              last: common.maxStamp,
            );
            final baseline = withClock(
              Clock.fixed(corrected),
              () => common
                  .set(remoteClock, Collections.occasions, 'first', {
                    Occasion.budgetField: 100,
                  })
                  .set(remoteClock, Collections.occasions, 'second', {
                    Occasion.budgetField: 200,
                  })
                  .set(
                    remoteClock,
                    Collections.surprises,
                    'removed',
                    giftFields('aritz', 'Libro'),
                  )
                  .set(
                    remoteClock,
                    Collections.surprises,
                    'own',
                    giftFields('leo', 'Cometa'),
                  ),
            );
            await putConfirmedFull(baseline);
            final aheadClock = HlcClock(
              node: leo.node,
              last: baseline.maxStamp,
            );
            final ahead = baseline
                .set(aheadClock, Collections.occasions, 'first', {
                  Occasion.budgetField: 300,
                })
                .delete(aheadClock, Collections.surprises, 'removed');
            final firstStamp = ahead
                .record(Collections.occasions, 'first')!
                .fields[Occasion.budgetField]!
                .stamp;
            final (phone, initial) = await appPhone(
              floor: 4,
              initial: ahead,
              withController: true,
            );
            await phone.container.read(familyStoreProvider).enableRemoteSync();
            await initial.saveState(
              V2SyncState(created: true, version: worker.version),
            );
            await SurpriseMigration.accept(initial);
            worker.beforePut = (_) async =>
                throw StateError('upload interrupted');
            await expectLater(
              appEngine(phone, initial).sync(),
              throwsStateError,
            );
            expect(
              (await initial.readMigrationJournal()).attempts.values.map(
                (a) => a.kind,
              ),
              contains(MigrationAttemptKind.fullWrite),
            );
            final committedWrites = worker.fullWrites;
            final attemptedWrites =
                worker.writeAttempts[(leo.node, 'PUT common')];

            now = corrected;
            phone.restart();
            final local = (await phone.container.read(
              FutureProvider(AppSyncV2Local.load).future,
            ))!;
            final controller = phone.container.read(
              syncControllerProvider.notifier,
            );
            SyncStatus status() => phone.container.read(syncControllerProvider);
            await controller.syncNow();
            expect(status().uploadEligibleAt, eligibleAt);
            expect(phone.container.read(changesUnconfirmedProvider), isTrue);
            expect(
              worker.writeAttempts[(leo.node, 'PUT common')],
              attemptedWrites,
            );
            await eventually(() => watching.events.hasListener);

            final invalid = withClock(
              Clock.fixed(future),
              () => baseline.set(
                HlcClock(node: nora.node),
                Collections.occasions,
                'future-remote',
                {Occasion.budgetField: 999},
              ),
            );
            await putConfirmedFull(invalid);
            watching.events.add(SyncVersionEvent(worker.version));
            await eventually(() => status().issue == SyncIssue.clockDrift);
            expect(
              (await local.common()).record(
                Collections.occasions,
                'future-remote',
              ),
              isNull,
            );

            final healthy = baseline.set(
              remoteClock,
              Collections.recipients,
              'nora',
              {'colorIndex': 6},
            );
            await putConfirmedFull(healthy);
            watching.events.add(SyncVersionEvent(worker.version));
            await eventually(
              () async =>
                  (await local.common()).record(
                    Collections.recipients,
                    'nora',
                  )?['colorIndex'] ==
                  6,
            );
            await controller.waitForCurrentSync();
            expect(status().uploadEligibleAt, eligibleAt);
            expect(worker.fullWrites, committedWrites);
            expect(
              (await local.common())
                  .record(Collections.surprises, 'removed')
                  ?.isDeleted,
              isTrue,
            );
            expect(
              (await local.migrationPersonView(await local.common())).doc
                  .record(Collections.surprises, 'own'),
              isNull,
            );

            final family = phone.container.read(
              familyControllerProvider.notifier,
            );
            await family.setOccasionBudget('second', 400);
            final second = (await local.common()).record(
              Collections.occasions,
              'second',
            )!;
            final secondStamp = second.fields[Occasion.budgetField]!.stamp;
            expect(secondStamp.millis, firstStamp.millis);
            expect(secondStamp.compareTo(firstStamp), greaterThan(0));
            now = eligibleAt.subtract(const Duration(milliseconds: 1));
            deadlineTimers.lastWhere((timer) => timer.isActive).fire();
            expect(status().uploadEligibleAt, eligibleAt);
            expect(worker.fullWrites, committedWrites);

            now = eligibleAt;
            deadlineTimers.lastWhere((timer) => timer.isActive).fire();
            await controller.waitForCurrentSync();
            expect(status().phase, SyncPhase.synced);
            expect(status().uploadEligibleAt, isNull);
            expect(worker.fullWrites, committedWrites + 1);
            final published = (await openCommonEnvelopeV4Simple(
              worker.common!,
              expectedListId: _Legacy.listId,
              expectedSyncId: _Legacy.syncId,
              familyKey: local.familyKey,
              purpose: FamilyDocPurpose.sync,
            )).doc;
            expect(
              published
                  .record(Collections.occasions, 'first')
                  ?.fields[Occasion.budgetField]
                  ?.stamp,
              firstStamp,
            );
            expect(
              published
                  .record(Collections.occasions, 'second')
                  ?.fields[Occasion.budgetField],
              second.fields[Occasion.budgetField],
            );
            expect(
              published.record(Collections.surprises, 'removed')?.isDeleted,
              isTrue,
            );
            expect(
              published.record(Collections.recipients, 'nora')?['colorIndex'],
              6,
            );
          },
          zoneSpecification: ZoneSpecification(
            createTimer: (_, parent, zone, delay, callback) {
              if (delay != const Duration(milliseconds: 1) &&
                  delay != const Duration(minutes: 1)) {
                return parent.createTimer(zone, delay, callback);
              }
              final timer = _MigrationPollTimer(callback);
              deadlineTimers.add(timer);
              return timer;
            },
          ),
        ),
      );
    },
  );

  for (final prepared in [false, true]) {
    test(
      prepared
          ? 'RG 4 checks a saved cut before sending'
          : 'RG 4 checks a new cut before sending',
      () async {
        var now = _migrationTestNow;
        final future = now.add(const Duration(days: 3));
        final eligibleAt = future.subtract(kMaxHlcDrift);
        await withClock(Clock(() => now), () async {
          await start();
          await readyInventories();
          await SurpriseMigration.accept(aritz);
          aritz.doc = withClock(
            Clock.fixed(future),
            () => common.set(
              HlcClock(node: aritz.node),
              Collections.occasions,
              'cut-budget',
              {Occasion.budgetField: 350},
            ),
          );
          if (prepared) {
            now = future;
            worker.closeOnCut = true;
            await expectLater(prepare(aritz), throwsStateError);
            expect(
              (await aritz.readMigrationJournal()).attempts.values.single.kind,
              MigrationAttemptKind.cutover,
            );
          }
          final attempts = worker.writeAttempts[(aritz.node, 'PUT cut')] ?? 0;
          now = eligibleAt.subtract(const Duration(milliseconds: 1));
          await expectLater(
            prepare(aritz),
            throwsA(
              isA<SyncUploadClockException>().having(
                (e) => e.eligibleAt.millisecondsSinceEpoch,
                'eligibleAt',
                eligibleAt.millisecondsSinceEpoch,
              ),
            ),
          );
          expect(worker.writeAttempts[(aritz.node, 'PUT cut')] ?? 0, attempts);
          expect(worker.floor, 1);
          now = eligibleAt;
          await expectLater(
            (await migrationFor(aritz)).prepare(aritz.doc),
            throwsA(
              isA<SurpriseMigrationRetry>().having(
                (e) => e.progress,
                'progress',
                true,
              ),
            ),
          );
          expect(worker.floor, 4);
          final published = (await openCommonEnvelopeV4Simple(
            worker.common!,
            expectedListId: _Legacy.listId,
            expectedSyncId: _Legacy.syncId,
            familyKey: aritz.familyKey,
            purpose: FamilyDocPurpose.sync,
          )).doc;
          expect(
            published.record(Collections.occasions, 'cut-budget')!.fields,
            aritz.doc.record(Collections.occasions, 'cut-budget')!.fields,
          );
        });
      },
    );
  }

  for (final scenario in [
    'offline reseal',
    'interrupted upload',
    'lost receipt',
    'move',
    'restart before upload',
  ]) {
    test(
      scenario == 'offline reseal'
          ? 'an offline reseal keeps the next deletion until it reaches RG 4'
          : '$scenario keeps the next deletion until it reaches RG 4',
      () async {
        final watching = _WatchingWorker();
        worker = watching;
        addTearDown(watching.events.close);
        final linked = await registryOf([family.leo.phone, family.nora.phone]);
        leo.reg = nora.reg = linked;
        await start(active: {leo.node, nora.node}, withWeb: false);
        worker.registry = linked.toJson();
        final (phone, installed) = await appPhone(
          source: leo,
          initialRegistry: linked,
        );
        var local = installed;
        FamilyController controller() =>
            phone.container.read(familyControllerProvider.notifier);
        FamilyStore store() => phone.container.read(familyStoreProvider);
        var engine = appEngine(phone, local);
        Future<void> restart() async {
          phone.restart();
          local = (await phone.container.read(
            FutureProvider(AppSyncV2Local.load).future,
          ))!;
          engine = appEngine(phone, local);
        }

        await controller().activateProtection('nora');
        Future<void> add(String id) async {
          expect(
            await controller().upsertGift(
              Gift(
                id: id,
                recipientId: 'nora',
                title: id,
                status: GiftStatus.idea,
                rawStatus: 'idea',
                surprise: false,
                year: 2026,
              ),
            ),
            isTrue,
          );
        }

        for (final id in ['first', 'second', 'kept']) {
          await add(id);
        }
        Future<void> publish(String name) async {
          await controller().upsertRecipient(
            Recipient(id: 'leo', name: name, colorIndex: 2, archived: false),
          );
          await engine.sync();
        }

        final row = 'nora/${leo.node}';
        Future<FamilyDoc> published() async {
          final slot = worker.slots[row]!.$1;
          final h = slot.header;
          return (await slot.open(
            expectedListId: _Legacy.listId,
            key: (await local.readKeyring()).keyFor('nora', h.epoch, h.kid)!,
            signingKey: local.keys.publicKeys.signing,
          )).doc;
        }

        await publish('Leo');
        expect(
          (await published()).record(Collections.gifts, 'second')?.isDeleted,
          isFalse,
        );
        await SurpriseMigration.accept(local);
        await controller().deleteGift('first');
        await publish('Leo 2');
        expect(
          (await published()).record(Collections.gifts, 'first')?.isDeleted,
          isTrue,
        );

        if (scenario == 'move') {
          final record = (await published()).record(
            Collections.gifts,
            'second',
          )!;
          final original = Gift.fromRecord(record)!;
          expect(
            await controller().upsertGift(
              Gift(
                id: original.id,
                recipientId: 'aritz',
                title: original.title,
                status: original.status,
                rawStatus: original.rawStatus,
                surprise: original.surprise,
                year: original.year,
              ),
              original: original,
            ),
            isTrue,
          );
        } else {
          await controller().deleteGift('second');
        }
        expect(
          await controller().setGiftStatus('kept', GiftStatus.bought),
          isTrue,
        );
        expect(
          (await store().readScope('nora'))!
              .record(Collections.gifts, 'second')
              ?.isDeleted,
          isTrue,
          reason: 'a local reseal must keep a deletion that has never been uploaded',
        );
        if (scenario == 'restart before upload') {
          expect(
            (await published()).record(Collections.gifts, 'second')?.isDeleted,
            isFalse,
          );
          await restart();
          expect(
            (await store().readScope('nora'))!
                .record(Collections.gifts, 'second')
                ?.isDeleted,
            isTrue,
          );
        }
        if (scenario == 'interrupted upload') {
          worker.beforePut = (body) async {
            expect(body.slots.any((slot) => slot.personId == 'nora'), isTrue);
            throw const V2UploadReadTimeout();
          };
          await expectLater(
            publish('Leo 3'),
            throwsA(isA<V2UploadReadTimeout>()),
          );
          expect(
            (await published()).record(Collections.gifts, 'second')?.isDeleted,
            isFalse,
          );
          await restart();
          expect(
            (await store().readScope('nora'))!
                .record(Collections.gifts, 'second')
                ?.isDeleted,
            isTrue,
          );
          await engine.sync();
        } else if (scenario == 'lost receipt') {
          watching.afterPut = (_) async {
            watching.afterPut = null;
            throw StateError('closed before saving the receipt');
          };
          await expectLater(publish('Leo 3'), throwsStateError);
          expect(
            (await published()).record(Collections.gifts, 'second')?.isDeleted,
            isTrue,
          );
          await restart();
          expect(
            await controller().setGiftStatus('kept', GiftStatus.wrapped),
            isTrue,
          );
          await publish('Leo 4');
        } else {
          await publish('Leo 3');
          expect(
            (await published()).record(Collections.gifts, 'second')?.isDeleted,
            isTrue,
          );
        }

        if (scenario == 'offline reseal') {
          for (var batch = 0; batch < 4; batch++) {
            final ids = ['temporary-$batch-a', 'temporary-$batch-b'];
            for (final id in ids) {
              await add(id);
              await controller().deleteGift(id);
            }
            await publish('Leo batch $batch');
            final remote = await published();
            final localScope = (await store().readScope('nora'))!;
            for (final doc in [remote, localScope]) {
              final records = doc.recordsIn(Collections.gifts);
              expect(
                records.where((r) => r.isDeleted).map((r) => r.id),
                unorderedEquals(ids),
              );
            }
            expect(
              remote.record(Collections.gifts, 'kept')?.isDeleted,
              isFalse,
            );
          }
        }

        await SurpriseMigration.accept(nora);
        for (var i = 0; i < 8 && worker.floor < 4; i++) {
          await nora.engine(worker).sync();
          await engine.sync();
        }
        expect(worker.floor, 4);
        final doc = (await openCommonEnvelopeV4Simple(
          worker.common!,
          familyKey: local.familyKey,
          expectedListId: _Legacy.listId,
          expectedSyncId: _Legacy.syncId,
          purpose: FamilyDocPurpose.sync,
        )).doc;
        for (final id in ['first', 'second']) {
          expect(doc.record(Collections.surprises, id)?.isDeleted, isTrue);
        }
        expect(
          doc.record(Collections.surprises, 'kept')?['status'],
          scenario == 'lost receipt' ? 'wrapped' : 'bought',
        );
        expect(doc.record(Collections.gifts, 'kept'), isNull);
        final noraView = await nora.migrationPersonView(doc);
        expect(noraView.giftRecord('kept'), isNull);
        expect(noraView.giftRecord('second'), isNull);
        if (scenario == 'move') {
          final moved =
              [
                    ...doc.recordsIn(Collections.gifts),
                    ...doc.recordsIn(Collections.surprises),
                  ]
                  .where(
                    (record) =>
                        !record.isDeleted && record['title'] == 'second',
                  )
                  .single;
          expect(moved.id, isNot('second'));
          expect(moved['recipientId'], 'aritz');
        }
      },
    );
  }

  test('the first RG 4 round bounds secure storage reads', () async {
    final linked = await registryOf([family.nora.phone, family.leo.phone]);
    nora.reg = leo.reg = linked;
    await start(active: {nora.node, leo.node}, withWeb: false);
    worker.registry = linked.toJson();
    await SurpriseMigration.accept(nora);
    await SurpriseMigration.accept(leo);
    await converge(phones: [nora, leo]);
    expect(worker.floor, 4);

    final secrets = FakeKeychain();
    final (phone, local) = await appPhone(
      source: leo,
      secrets: secrets,
      initialRegistry: linked,
    );
    final store = phone.container.read(familyStoreProvider);
    final record = family.aritz.overflowNora.single;
    final longNote = 'a' * 3000;
    final queued = FamilyDoc(
      listId: _Legacy.listId,
      collections: {
        Collections.gifts: {record.id: record},
      },
    ).set(leo.clock, Collections.gifts, record.id, {'note': longNote});
    await store.saveOverflow('nora', [
      queued.record(Collections.gifts, record.id)!,
    ]);
    await SurpriseMigration.accept(local);

    // Keep the installed data and start the measured round with a cold cache.
    final installed = Map.of(secrets.values);
    await secrets.eraseAllSecrets();
    secrets.values.addAll(installed);
    secrets.reads.clear();
    final result = await appEngine(phone, local).sync();
    final total = secrets.reads.values.fold<int>(
      0,
      (sum, count) => sum + count,
    );
    printOnFailure('Secret reads: $total ${secrets.reads}');

    expect(result.remoteConfirmed, isTrue);
    expect(await store.readCommonFormatFloor(), 4);
    expect(await store.readOverflow('nora'), isEmpty);
    final published = await openCommonEnvelopeV4Simple(
      worker.common!,
      familyKey: nora.familyKey,
      expectedListId: _Legacy.listId,
      expectedSyncId: _Legacy.syncId,
      purpose: FamilyDocPurpose.sync,
    );
    expect(
      published.doc.record(Collections.surprises, record.id)?['note'],
      longNote,
    );
    final visible = await nora.migrationPersonView(published.doc);
    expect(visible.doc.record(Collections.surprises, record.id), isNull);
    expect(total, lessThanOrEqualTo(48));
  });

  Future<SealedSlot> publishTestSlot(
    FamilyDoc doc, {
    MigrationTestPhone? writer,
    int? revision,
    Map<String, SlotVersion> seen = const {},
  }) async {
    final phone = writer ?? aritz;
    final header = family.aritzBranch.header;
    final key = aritz.keyring.keyFor(
      header.personId,
      header.epoch,
      header.kid,
    )!;
    final slot = await SealedSlot.seal(
      writerKeys: phone.keys,
      writer: phone.node,
      revision: revision ?? header.revision + worker.version,
      key: key,
      policy: header.policy,
      doc: doc,
      seen: seen,
    );
    worker.slots['${header.personId}/${phone.node}'] = (slot, ++worker.version);
    return slot;
  }

  /// Aritz vouches for Leo, so that each can read the other's slot.
  Future<DeviceRegistry> vouchLeo() async {
    final linked = await registry.withVouch(
      await Vouch.create(
        keys: aritz.keys,
        voucher: aritz.record,
        record: leo.record,
      ),
    );
    for (final phone in [aritz, leo, nora]) {
      phone.reg = linked;
    }
    worker.registry = linked.toJson();
    return linked;
  }

  FamilyDoc testDeletion() => FamilyDoc.empty(common.listId)
      .set(aritz.clock, Collections.gifts, 'deleted', {
        'recipientId': family.aritzBranch.header.personId,
        'title': 'Tren',
      })
      .delete(aritz.clock, Collections.gifts, 'deleted');

  test('an unresolved legacy copy uses a conditional five-minute poll and wakes on evidence', () async {
    final watching = _WatchingWorker();
    worker = watching;
    final connectivity = StreamController<bool>.broadcast();
    addTearDown(watching.events.close);
    addTearDown(connectivity.close);
    final polls = <(Duration, _MigrationPollTimer)>[];
    const activePoll = Duration(seconds: 20);
    const evidencePoll = Duration(minutes: 5);
    var now = _migrationTestNow;
    await withClock(
      Clock(() => now),
      () => runZoned(
        () async {
          await start();
          final linked = await vouchLeo();
          await readyInventories();
          final noraInventory = worker.inventories.remove(nora.node)!;
          final seed = peopleOnly();
          await seedLegacyCommon(seed);
          // Leo's gifts, so that nothing here is an edit of Aritz's own.
          final marks = HlcClock(node: leo.node);
          const id = 'compacted-copy';
          final live = FamilyDoc.empty(common.listId)
              .set(marks, Collections.gifts, id, giftFields('nora', 'Libro'))
              .set(marks, Collections.gifts, 'gone', giftFields('nora', 'Tren'))
              .delete(marks, Collections.gifts, 'gone');
          final slot = await publishTestSlot(
            live,
            writer: leo,
            revision: now.millisecondsSinceEpoch,
          );
          final survivor = FamilyDoc.empty(common.listId).set(
            marks,
            Collections.gifts,
            'still-hidden',
            giftFields('nora', 'Cuaderno'),
          );

          final (phone, local) = await appPhone(
            initial: seed,
            initialRegistry: linked,
            source: aritz,
            withController: true,
            connectivity: connectivity.stream,
            timing: SyncTiming(
              debounce: const Duration(hours: 1),
              delayMigration: (_) async {},
            ),
          );
          await phone.container.read(familyStoreProvider).enableRemoteSync();
          await phone.container
              .read(deviceKeysStoreProvider)
              .saveKeyring(_Legacy.listId, aritz.keyring);
          await local.saveState(
            V2SyncState(created: true, version: worker.version),
          );
          await SurpriseMigration.accept(local);
          // This phone received that revision, with its tombstone, before
          // Leo's next one replaced it: «Libro» is in it, «Tren» is deleted.
          await SurpriseMigration(
            local: local,
            transport: worker,
            auth: aritz.auth,
            snapshot: (await worker.getList(aritz.auth) as V2GetOk).snapshot,
            registry: linked,
            view: await aritz.view(),
          ).observeLegacySlots([slot]);
          expect((await local.readMigrationJournal()).originals, hasLength(1));
          await publishTestSlot(
            survivor,
            writer: leo,
            revision: slot.header.revision + 1,
          );
          final controller = phone.container.read(
            syncControllerProvider.notifier,
          );
          SurpriseMigrationStatus migration() =>
              phone.container.read(surpriseMigrationStatusProvider);
          (Duration, _MigrationPollTimer) pendingPoll() =>
              polls.singleWhere((poll) => poll.$2.isActive);
          await controller.syncNow();
          expect(migration(), SurpriseMigrationStatus.waiting);
          expect(pendingPoll().$1, activePoll);
          await eventually(() => watching.events.hasListener);

          worker.inventories[nora.node] = noraInventory;
          watching.events.add(SyncVersionEvent(++worker.version));
          await eventually(
            () => migration() == SurpriseMigrationStatus.waitingForEvidence,
          );
          await controller.waitForCurrentSync();
          expect(worker.cutWrites, 0);
          expect(pendingPoll().$1, evidencePoll);
          expect((await local.readMigrationJournal()).originals, isNotEmpty);

          final reads = worker.unchangedReads;
          final manifests = worker.manifestReads;
          final writes = Map.of(worker.writeAttempts);
          now = now.add(evidencePoll);
          pendingPoll().$2.fire();
          await controller.waitForCurrentSync();
          expect(worker.unchangedReads, reads + 1);
          expect(worker.manifestReads, manifests);
          expect(worker.writeAttempts, writes);
          expect(pendingPoll().$1, evidencePoll);

          connectivity.add(false);
          await eventually(() => !watching.events.hasListener);
          connectivity.add(true);
          await eventually(() => worker.manifestReads > manifests);
          await controller.waitForCurrentSync();
          expect(migration(), SurpriseMigrationStatus.waitingForEvidence);
          expect(worker.cutWrites, 0);

          final deletion = live.delete(marks, Collections.gifts, id);
          await publishTestSlot(
            survivor.merge(deletion),
            writer: leo,
            revision: slot.header.revision + 2,
          );
          // The service version event is lost.
          now = now.add(evidencePoll);
          pendingPoll().$2.fire();
          await controller.waitForCurrentSync();
          expect(worker.floor, 4);
          expect(worker.cutWrites, 1);
          expect(
            (await local.common()).record(Collections.surprises, id)?.isDeleted,
            isTrue,
          );
          await SurpriseMigration.accept(nora);
          await nora.engine(worker).sync();
          expect(
            nora.doc.record(Collections.surprises, id)?.isDeleted,
            isTrue,
          );
          expect(
            nora.doc.record(Collections.surprises, 'still-hidden')?.isDeleted,
            isFalse,
          );
          expect(
            (await nora.migrationPersonView(nora.doc)).doc
                .record(Collections.surprises, 'still-hidden'),
            isNull,
          );
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (_, parent, zone, delay, callback) {
            if (delay != activePoll && delay != evidencePoll) {
              return parent.createTimer(zone, delay, callback);
            }
            final timer = _MigrationPollTimer(callback);
            polls.add((delay, timer));
            return timer;
          },
        ),
      ),
    );
  });

  test('a gift that another slot no longer has is kept when nobody deleted it', () async {
    await start();
    final linked = await vouchLeo();
    await readyInventories();
    final seed = peopleOnly();
    await seedLegacyCommon(seed);
    final marks = HlcClock(node: aritz.node);
    final first = await publishTestSlot(
      FamilyDoc.empty(
        common.listId,
      ).set(marks, Collections.gifts, 'only-aritz', giftFields('nora', 'Libro')),
    );
    await publishTestSlot(
      FamilyDoc.empty(common.listId).set(
        marks,
        Collections.gifts,
        'still-hidden',
        giftFields('nora', 'Cuaderno'),
      ),
      writer: leo,
      revision: first.header.revision + 1,
      seen: {
        aritz.node: SlotVersion(first.header.epoch, first.header.revision),
      },
    );

    final (phone, local) = await appPhone(
      initial: seed,
      initialRegistry: linked,
      source: aritz,
    );
    await phone.container
        .read(deviceKeysStoreProvider)
        .saveKeyring(_Legacy.listId, aritz.keyring);
    await local.saveState(V2SyncState(created: true, version: worker.version));
    await SurpriseMigration.accept(local);
    for (var round = 0; round < 8 && worker.floor < 4; round++) {
      await appEngine(phone, local).sync();
    }

    expect(worker.floor, 4);
    expect(worker.cutWrites, 1);
    await SurpriseMigration.accept(nora);
    await nora.engine(worker).sync();
    for (final id in ['only-aritz', 'still-hidden']) {
      expect(nora.doc.record(Collections.surprises, id)?.isDeleted, isFalse);
      expect(
        (await nora.migrationPersonView(nora.doc)).doc
            .record(Collections.surprises, id),
        isNull,
      );
    }
  });

  test('RG 4 second pass keeps a bounded journal with an offline phone', () async {
    await start(withWeb: false);
    final deletion = testDeletion();
    final unique = deletion.set(aritz.clock, Collections.gifts, 'only-live', {
      'recipientId': family.aritzBranch.header.personId,
      'title': 'Libro',
    });
    final initial = await publishTestSlot(unique);
    await (await migrationFor(aritz)).observeLegacySlots([initial]);
    for (var round = 0; round < 260; round++) {
      final slot = await publishTestSlot(deletion);
      await (await migrationFor(aritz)).observeLegacySlots([slot]);
      expect(
        (await aritz.readMigrationJournal()).originals,
        hasLength(2),
        reason:
            'round $round must keep unique work and only the latest duplicate',
      );
    }
    final journal = await aritz.readMigrationJournal();
    expect(
      journal.originals.values.where(
        (bytes) => utf8.decode(bytes).contains('only-live'),
      ),
      hasLength(1),
    );
    expect(worker.capabilities[nora.node], 1);
    expect(worker.floor, 1);
  });

  test(
    'RG 4 second pass frees an old full journal before adding a receipt',
    () async {
      await start(withWeb: false);
      final deletion = testDeletion();
      final oldKeys = <MigrationSourceKey>[];
      for (var revision = 0; revision < 2; revision++) {
        final slot = await publishTestSlot(deletion);
        final observer = MigrationTestPhone(family.aritz, registry, common);
        await (await migrationFor(observer)).observeLegacySlots([slot]);
        final receipt = await observer.readMigrationJournal();
        final key = receipt.originals.keys.single;
        oldKeys.add(key);
        await aritz.updateMigrationJournal((journal) {
          journal.retainOriginal(key, receipt.original(key)!);
          journal.retainVerifiedSealedSource(key, receipt.sealedSource(key)!);
        });
      }
      await aritz.updateMigrationJournal((journal) {
        final bytes = Uint8List(journal.remainingPendingBytes);
        journal.retainEncodedOriginal((
          sourceId: 'a' * 64,
          revision: 1,
          sha256: 'b' * 64,
        ), bytes);
      });
      final next = await publishTestSlot(FamilyDoc.empty(common.listId));
      final migration = await migrationFor(aritz);
      await migration.observeLegacySlots([next]);
      expect(migration.observedLegacySlot(next), isTrue);
      final journal = await aritz.readMigrationJournal();
      expect(journal.original(oldKeys.first), isNull);
      expect(journal.original(oldKeys.last), isNotNull);
      expect(journal.originals, hasLength(3));
    },
  );

  test(
    'RG 4 second pass syncs the common when a legacy block is full',
    () async {
      await start(withWeb: false);
      final person = family.aritzBranch.header.personId;
      final stamp = aritz.clock.now();
      final tombstones = <String, SyncRecord>{};
      for (var i = 0; i < 6200; i++) {
        final id = sha256Hex(utf8.encode('deleted gift $i'));
        tombstones[id] = SyncRecord(
          id: id,
          fields: {kDeletedField: FieldValue(value: true, stamp: stamp)},
        );
      }
      aritz.scopes[person] = FamilyDoc(
        listId: common.listId,
        collections: {Collections.gifts: tombstones},
      );
      aritz.doc = aritz.doc.set(aritz.clock, Collections.recipients, 'aritz', {
        'name': 'Aritz actualizado',
      });
      final result = await aritz.engine(worker).sync();
      expect(result.uploaded, isTrue);
      final published = FamilyDoc.fromJson(
        (await open(
          worker.common!,
          key: aritz.familyKey,
          expectedListId: _Legacy.listId,
        )).doc,
      );
      expect(
        published.record(Collections.recipients, 'aritz')?['name'],
        'Aritz actualizado',
      );
      expect(
        aritz.scopes[person]!.recordsIn(Collections.gifts),
        hasLength(tombstones.length),
      );
    },
  );

  test(
    'RG 4 second pass inventories one proof for a compacted deletion',
    () async {
      await start(withWeb: false);
      final deletion = testDeletion();
      final first = await publishTestSlot(deletion);
      final second = await publishTestSlot(deletion, writer: leo);
      await (await migrationFor(aritz)).observeLegacySlots([first, second]);
      await publishTestSlot(FamilyDoc.empty(common.listId));
      await SurpriseMigration.accept(aritz);
      await prepare(aritz);
      expect(
        worker.inventories[aritz.node]!.inventory.entries.where(
          (entry) => entry.kind == 'scopeCopy',
        ),
        hasLength(1),
      );
    },
  );

  for (final retireWriter in [false, true]) {
    test(
      'RG 4 second pass reads a replaced remote slot (retired: $retireWriter)',
      () async {
        await start(withWeb: false);
        final web = family.web.phone.id;
        final mobiles = await DeviceRegistry.empty(_Legacy.listId)
            .withDeclarations(
              records: registry.records.where(
                (record) => record.deviceId != web,
              ),
              vouches: registry.vouches.where(
                (vouch) => vouch.deviceId != web && vouch.by != web,
              ),
              revocations: registry.revocations,
            );
        var linked = mobiles;
        // Leo approved both phones itself: a vouch by Nora alone does not open
        // Nora's surprises, so it would never trust what Aritz wrote there.
        for (final (by, other) in [(leo, nora), (nora, leo), (leo, aritz)]) {
          linked = await linked.withVouch(
            await Vouch.create(
              keys: by.keys,
              voucher: by.record,
              record: other.record,
            ),
          );
        }
        worker.registry = linked.toJson();
        aritz.reg = leo.reg = nora.reg = linked;
        final deletion = testDeletion();
        final slot = await publishTestSlot(deletion);
        // Leo can read the branch: Aritz's surprise key reached it.
        final header = slot.header;
        leo.keyring = SurpriseKeyring([
          ...leo.keyring.keys,
          aritz.keyring.keyFor(header.personId, header.epoch, header.kid)!,
        ]);
        await (await migrationFor(leo)).observeLegacySlots([slot]);
        expect((await leo.readMigrationJournal()).originals, hasLength(1));
        await publishTestSlot(FamilyDoc.empty(common.listId));
        worker.slots.clear();
        if (retireWriter) {
          final withdrawn = await linked.withRevocation(
            await Revocation.create(
              keys: leo.keys,
              by: leo.record,
              deviceId: aritz.node,
            ),
          );
          worker.registry = withdrawn.toJson();
          leo.reg = nora.reg = withdrawn;
          await worker.revoke(leo.auth, aritz.node);
        }
        await SurpriseMigration.accept(leo);
        await SurpriseMigration.accept(nora);
        await worker.announceCommonFormat(leo.auth, 4);
        await worker.announceCommonFormat(nora.auth, 4);
        if (!retireWriter) {
          await SurpriseMigration.accept(aritz);
          await prepare(aritz);
        }
        await prepare(leo);
        await prepare(nora);
        expect(
          worker.requests.values.any((r) => r.assignedTo == leo.node),
          isTrue,
        );
        await expectLater(
          (await migrationFor(leo)).prepare(leo.doc),
          throwsA(
            isA<SurpriseMigrationRetry>().having(
              (retry) => retry.progress,
              'progress',
              isTrue,
            ),
          ),
        );
        expect(worker.answers, isNotEmpty);
        expect(worker.floor, 1);
        await expectLater(
          (await migrationFor(nora)).prepare(nora.doc),
          throwsA(
            isA<SurpriseMigrationRetry>().having(
              (retry) => retry.progress,
              'progress',
              isTrue,
            ),
          ),
        );
        expect(worker.floor, 4);
        expect(worker.cutWriter, nora.node);
        final cut = await openCommonEnvelopeV4Simple(
          worker.common!,
          expectedListId: _Legacy.listId,
          expectedSyncId: _Legacy.syncId,
          familyKey: nora.familyKey,
          purpose: FamilyDocPurpose.sync,
        );
        expect(
          cut.doc.record(Collections.surprises, 'deleted')?.isDeleted,
          isTrue,
        );
      },
    );
  }

  test(
    'RG 4 second pass purges the new self from the legacy journal',
    () async {
      await start(withWeb: false);
      final (phone, local) = await appPhone(source: aritz);
      final store = phone.container.read(familyStoreProvider);
      final slot = await publishTestSlot(testDeletion());
      final otherSlot = family.leoScopeSlot;
      final other = otherSlot.header;
      worker.slots['${other.personId}/${other.writer}'] = (
        otherSlot,
        worker.version,
      );
      final migration = SurpriseMigration(
        local: local,
        transport: worker,
        auth: aritz.auth,
        snapshot: (await worker.getList(aritz.auth) as V2GetOk).snapshot,
        registry: registry,
        view: await aritz.view(),
      );
      await local.updateKeyring((_) => aritz.keyring);
      await migration.observeLegacySlots([slot, otherSlot]);
      final before = await local.readMigrationJournal();
      final key = before.originals.keys.singleWhere(
        (key) => key.sha256 == sha256Hex(slot.bytes),
      );
      final keep = before.originals.keys.singleWhere((source) => source != key);
      expect(before.sealedSource(key), isNotNull);
      await local.updateMigrationJournal((journal) {
        for (final (id, source) in [('purge', key), ('keep', keep)]) {
          journal.prepareAttempt(
            SurpriseMigrationAttempt(
              id: id,
              kind: MigrationAttemptKind.contribution,
              version: worker.version,
              bytes: const [1],
              sources: {source: null},
            ),
          );
        }
      });
      await store.saveSelfRecipient(slot.header.personId);
      final after = await local.readMigrationJournal();
      expect(after.original(key), isNull);
      expect(after.sealedSource(key), isNull);
      expect(after.original(keep), before.original(keep));
      expect(after.sealedSource(keep), before.sealedSource(keep));
      expect(after.attempts.keys, ['keep']);
    },
  );

  for (final localReseal in [false, true]) {
    test(
      'RG 4 second pass saves only confirmed old cache entries on retry (resealed: $localReseal)',
      () async {
        worker = _CountingSlotWorker();
        await start(withWeb: false);
        worker.capabilities.updateAll((_, _) => 4);
        final exact = await publishTestSlot(testDeletion());
        final key = '${exact.header.personId}/${exact.header.writer}';
        final version = worker.slots[key]!.$2;
        final diskSlot = localReseal
            ? await publishTestSlot(FamilyDoc.empty(common.listId))
            : exact;
        if (localReseal) worker.slots[key] = (exact, version);
        final (saved, _) = await SlotSet.empty.merge([
          diskSlot,
        ], view: await aritz.view());
        await aritz.saveSlots(saved);
        await aritz.saveState(
          V2SyncState(created: true, slotVersions: {key: version}),
        );
        await SurpriseMigration.accept(aritz);
        var attemptedWrite = false;
        worker.onRequest = (_, write) {
          if (attemptedWrite || (localReseal && write)) {
            throw const SyncTransportException(SyncFailure.network, 'Offline');
          }
          attemptedWrite = write;
        };
        await expectLater(
          aritz.engine(worker).sync(),
          throwsA(isA<SyncTransportException>()),
        );
        expect(
          (worker as _CountingSlotWorker).slotReads,
          localReseal ? [key] : isEmpty,
        );
        final signature = (await aritz.readState()).slotSignatures[key];
        expect(
          signature,
          localReseal
              ? isNot(base64Encode(diskSlot.signature))
              : base64Encode(exact.signature),
        );
      },
    );
  }

  test('Ed25519 workload for a three-phone migration and first RG 4 round', () async {
    final webId = family.web.phone.id;
    final mobiles = await DeviceRegistry.empty(_Legacy.listId).withDeclarations(
      records: registry.records.where((r) => r.deviceId != webId),
      vouches: registry.vouches.where(
        (v) => v.deviceId != webId && v.by != webId,
      ),
      revocations: registry.revocations,
    );
    final phones = [nora, aritz, leo];
    for (final phone in phones) {
      phone.reg = mobiles;
    }
    await start(branches: true, withWeb: false);
    worker.registry = mobiles.toJson();
    final overflow = family.aritz.overflowNora.single;
    aritz.overflow['nora'] = FamilyDoc(
      listId: _Legacy.listId,
      collections: {
        Collections.gifts: {overflow.id: overflow},
      },
    );
    final provider = Cryptography.instance;
    final measured = {
      for (final phone in phones) phone: _MeasuredCryptography(),
    };
    addTearDown(() => Cryptography.instance = provider);

    await withTaskRunner(inline.runTask, () async {
      await acceptAll();
      Future<void> sync(MigrationTestPhone phone) async {
        Cryptography.instance = measured[phone]!;
        await phone.engine(worker).sync();
      }

      for (var round = 0; round < 8 && worker.floor < 4; round++) {
        for (final phone in phones) {
          await sync(phone);
          if (worker.floor == 4) break;
        }
      }
      expect(worker.floor, 4);
      final cut = <MigrationTestPhone, Set<Hash>>{};
      for (final (phone, budget) in [
        (nora, (30, 1)),
        (aritz, (24, 9)),
        (leo, (28, 5)),
      ]) {
        final counts = measured[phone]!.signatures;
        cut[phone] = counts.checks.toSet();
        printOnFailure(
          '${phone.node} cut: ${counts.checks.length} verify, '
          '${cut[phone]!.length} unique, ${counts.signs} sign',
        );
        expect(counts.checks.length, cut[phone]!.length);
        expect(counts.checks.length, lessThanOrEqualTo(budget.$1));
        expect(counts.signs, lessThanOrEqualTo(budget.$2));
        counts.checks.clear();
        counts.signs = 0;
      }
      for (final phone in phones) {
        await sync(phone);
        final counts = measured[phone]!.signatures;
        printOnFailure(
          '${phone.node} RG 4: ${counts.checks.length} verify, '
          '${counts.checks.toSet().length} unique, '
          '${counts.checks.where(cut[phone]!.contains).length} from cut, ${counts.signs} sign',
        );
        expect(counts.checks, isEmpty);
        expect(counts.signs, 0);
        expect(
          phone.doc.record(Collections.surprises, overflow.id)?.isDeleted,
          isFalse,
        );
        final view = await phone.migrationPersonView(phone.doc);
        final rows = view
            .wishPlanRows('nora')
            .where((row) => row.sourceWishId == _Legacy.doubleWishId);
        if (phone == nora) {
          expect(rows, isEmpty);
        } else {
          expect(rows.single.state, WishPlanState.conflictingClaims);
          const ids = {_Legacy.aritzPlanId, _Legacy.leoPlanId};
          expect(rows.single.plans.map((plan) => plan.planId).toSet(), ids);
          expect(view.toFamilyView().planGiftIds.intersection(ids), ids);
        }
      }
    });
    expect(aritz.overflow, isEmpty);
  });

  test(
    'QA 56: three simultaneous migrations fit the Worker request windows',
    () async {
      final webId = family.web.phone.id;
      final mobiles = await DeviceRegistry.empty(_Legacy.listId)
          .withDeclarations(
            records: registry.records.where(
              (record) => record.deviceId != webId,
            ),
            vouches: registry.vouches.where(
              (vouch) => vouch.deviceId != webId && vouch.by != webId,
            ),
            revocations: registry.revocations,
          );
      final phones = [aritz, nora, leo];
      for (final phone in phones) {
        phone.reg = mobiles;
      }
      await start(branches: true, withWeb: false);
      worker.registry = mobiles.toJson();
      final record = family.aritz.overflowNora.single;
      aritz.overflow['nora'] = FamilyDoc(
        listId: _Legacy.listId,
        collections: {
          Collections.gifts: {record.id: record},
        },
      );
      await acceptAll();

      // The Worker counts attempted requests, including stale writes. Seed
      // ordinary activity from the same mobiles near the end of one window.
      final budgets = <String, (int, int)>{};
      var elapsed = -55000;
      var rateLimits = 0;
      void hit(String key, int limit) {
        final (started, count) = budgets[key] ?? (elapsed, 0);
        if (elapsed - started >= 60000) {
          budgets[key] = (elapsed, 1);
        } else if (count < limit) {
          budgets[key] = (started, count + 1);
        } else {
          rateLimits++;
          throw const SyncTransportException(
            SyncFailure.rateLimited,
            'rate_limited',
            retryAfter: Duration(minutes: 1),
          );
        }
      }

      worker.onRequest = (auth, write) {
        hit('r:${auth.deviceId}', 120);
        if (write) {
          hit('w:${auth.deviceId}', 30);
          hit('list', 60);
        }
      };
      for (final phone in phones) {
        for (var i = 0; i < 18; i++) {
          worker.onRequest!(phone.auth, true);
        }
      }
      elapsed = 0;
      final engines = [
        for (final phone in phones)
          SyncV2Engine(
            transport: worker,
            local: phone,
            maxRestarts: 10,
            delayMigration: (wait) async {
              elapsed += wait.inMilliseconds ~/ phones.length;
              await Future<void>.delayed(Duration.zero);
            },
          ),
      ];
      for (var round = 0; round < 8 && worker.floor < 4; round++) {
        await Future.wait(engines.map((engine) => engine.sync()));
      }
      expect(worker.floor, 4);
      await Future.wait(engines.map((engine) => engine.sync()));
      expect(phones.map((phone) => phone.formatFloor), everyElement(4));
      expect(rateLimits, 0);
    },
  );

  test('iOS 56: three legacy phones stay within the daily row budget', () async {
    var now = _migrationTestNow;
    final until = now.add(const Duration(hours: 1));
    await withClock(Clock(() => now), () async {
      final webId = family.web.phone.id;
      final mobiles = await DeviceRegistry.empty(_Legacy.listId)
          .withDeclarations(
            records: registry.records.where((r) => r.deviceId != webId),
            vouches: registry.vouches.where(
              (v) => v.deviceId != webId && v.by != webId,
            ),
            revocations: registry.revocations,
          );
      final phones = [aritz, nora, leo];
      await start(branches: true, withWeb: false);
      worker.registry = mobiles.toJson();
      worker.enforceCutCoverage = true;
      for (final phone in phones) {
        phone.reg = mobiles;
      }

      const note = 'Nora ';
      final longNote = note * 520 + 'fin';
      final gifts = [
        (nora, 'aritz', 'book', 'a' * 1510),
        (nora, 'aritz', 'helmet', 'b' * 1510),
        (aritz, 'leo', 'train', 'c' * 1510),
        (aritz, 'leo', 'robot', 'd' * 1510),
        (leo, 'nora', 'lamp', longNote),
      ];
      for (final (phone, person, id, note) in gifts) {
        phone.overflow[person] =
            (phone.overflow[person] ?? FamilyDoc.empty(_Legacy.listId)).set(
              phone.clock,
              Collections.gifts,
              id,
              {
                'recipientId': person,
                'title': person,
                'surprise': true,
                'status': 'idea',
                'year': 2026,
                'note': note,
              },
            );
      }
      expect(
        surpriseRecordBytes(
          leo.overflow['nora']!.record(Collections.gifts, 'lamp')!,
        ),
        greaterThan(kMaxSurpriseGiftBytes),
      );
      await acceptAll();

      final engines = [
        for (final phone in phones)
          SyncV2Engine(
            transport: worker,
            local: phone,
            maxRestarts: 10,
            delayMigration: (wait) async {
              now = now.add(
                Duration(microseconds: wait.inMicroseconds ~/ phones.length),
              );
              await Future<void>.delayed(Duration.zero);
            },
          ),
      ];
      bool installed() => phones.every((phone) => phone.formatFloor == 4);
      Future<void> cycle() => Future.wait(
        engines.map((engine) async {
          try {
            await engine.sync();
          } on SyncTransportException catch (error) {
            if (error.failure != SyncFailure.server ||
                error.message != 'la lista cambia demasiado deprisa') {
              rethrow;
            }
          }
        }),
      );

      while (!installed() && now.isBefore(until)) {
        await cycle();
        now = now.add(const Duration(seconds: 20));
      }
      final writes = Map.of(worker.writeAttempts);
      expect(installed(), isTrue, reason: '$writes');
      expect(worker.cutWrites, 1);
      debugPrint(
        'iOS 56 write attempts $writes; estimated rows ${worker.estimatedRows}',
      );
      expect(
        writes.values.fold(0, (a, b) => a + b),
        lessThanOrEqualTo(70),
        reason: '$writes',
      );
      expect(
        writes.entries
            .where((entry) => entry.key.$2 == 'PUT contribution')
            .fold(0, (total, entry) => total + entry.value),
        lessThanOrEqualTo(20),
        reason: '$writes',
      );
      expect(worker.estimatedRows, lessThanOrEqualTo(300), reason: '$writes');
      for (final phone in phones) {
        expect(phone.overflow, isEmpty);
        for (final (_, _, id, note) in gifts) {
          expect(phone.doc.record(Collections.surprises, id)?['note'], note);
        }
      }
      while (!now.isAfter(until)) {
        await cycle();
        expect(worker.writeAttempts, writes);
        now = now.add(const Duration(minutes: 5));
      }
      now = until;
      await cycle();
      expect(worker.writeAttempts, writes);
    });
  });

  test(
    'the default migration delay lets another family transaction run',
    () async {
      await start(withWeb: false);
      await SurpriseMigration.accept(leo);
      final lock = V2FamilyLock();
      final waits = <Duration>[];
      final engine = SyncV2Engine(
        transport: worker,
        local: leo,
        withinRoundLock: lock.run,
      );
      final result = await runZoned(
        engine.sync,
        zoneSpecification: ZoneSpecification(
          createTimer: (_, parent, zone, delay, callback) {
            if (delay < const Duration(seconds: 4) ||
                delay > const Duration(milliseconds: 4500)) {
              return parent.createTimer(zone, delay, callback);
            }
            waits.add(delay);
            return parent.createTimer(zone, Duration.zero, () {
              unawaited(
                lock.run(() async {
                  callback();
                }),
              );
            });
          },
        ),
      ).timeout(_hangLimit);
      expect(waits, isNotEmpty);
      expect(
        result.migrationStatus,
        SurpriseMigrationStatus.waitingForCapabilities,
      );
    },
  );

  test(
    'mixed family publishes the web inbox before conserving migration sources',
    () async {
      final service = _UncertainInventoryWorker();
      worker = service;
      await start();
      final web = family.web.phone.id;
      final retired = family.retiredSlot;
      String key(SealedSlot slot) =>
          '${slot.header.personId}/${slot.header.writer}';
      worker
        ..capabilities[aritz.node] = 4
        ..capabilities[leo.node] = 4
        ..capabilities[web] = 1
        ..capabilities[retired.header.writer] = 1
        ..capabilities['retired-web'] = 1
        ..retired[retired.header.writer] = 2
        ..retired['retired-web'] = 2
        ..slots[key(retired)] = (retired, 2)
        ..slots[key(family.leoScopeSlot)] = (family.leoScopeSlot, 2)
        ..slots[key(family.webInbox)] = (family.webInbox, 2);
      final old = await nora.engine(worker).sync();
      expect(old.migrationStatus, SurpriseMigrationStatus.noticeRequired);
      expect(nora.state.health!.selfFormatPending, isTrue);
      expect(nora.state.health!.formatPendingDevices, {web});
      worker.capabilities[web] = 4;
      worker.version++;

      await SurpriseMigration.accept(aritz);
      final waits = <Duration>[];
      SyncV2Engine openEngine() => SyncV2Engine(
        local: aritz,
        transport: worker,
        delayMigration: (delay) async => waits.add(delay),
      );
      var engine = openEngine();
      worker.beforePut = (body) async {
        expect(worker.manifestReads, 0);
        expect(worker.inventories[aritz.node], isNull);
        expect(
          body.slots.any((slot) => slot.personId == 'leo' && slot.data != null),
          isTrue,
        );
      };
      service.loseInventoryResponse = true;
      final first = await engine.sync();
      expect(
        first.migrationStatus,
        SurpriseMigrationStatus.waitingForCapabilities,
      );
      expect(first.version, worker.version);
      expect(aritz.state.health!.formatPendingDevices, {nora.node});
      expect(aritz.state.health!.selfFormatPending, isFalse);
      final published = worker.slots['leo/${aritz.node}']!.$1;
      expect(
        (await published.open(
          expectedListId: _Legacy.listId,
          key: aritz.keyring.keyFor(
            'leo',
            published.header.epoch,
            published.header.kid,
          )!,
          signingKey: aritz.keys.publicKeys.signing,
        )).seen[web]?.revision,
        family.webInbox.header.revision,
      );
      expect(worker.writeAttempts[(aritz.node, 'PUT inventory')], 1);
      expect(worker.requests, isEmpty);
      expect(waits, isEmpty);

      Future<MigrationSourceKey> sourceFor(SealedSlot slot) async {
        final got = await worker.getMigration(
          aritz.auth,
          version: worker.version,
        ) as V2MigrationOk<V2MigrationManifest>;
        final source = got.value.slots
            .singleWhere(
              (row) =>
                  row.source.descriptor['writer'] == slot.header.writer &&
                  row.source.descriptor['personId'] == slot.header.personId,
            )
            .source;
        return (
          sourceId: source.sourceId,
          revision: source.revision,
          sha256: source.sha256,
        );
      }

      final retiredKey = await sourceFor(retired);
      expect(
        (await aritz.readMigrationJournal()).sealedSource(retiredKey),
        retired.bytes,
      );
      final reads = worker.manifestReads;
      final writes = Map.of(worker.writeAttempts);
      await engine.sync();
      expect(worker.manifestReads, reads);
      expect(worker.writeAttempts, writes);
      expect(waits, isEmpty);

      final scope = aritz.scopes['leo']!;
      aritz.scopes['leo'] = scope.set(
        aritz.clock,
        Collections.gifts,
        _Legacy.inboxGiftId,
        {'title': 'Cometa nuevo'},
      );
      aritz.state = aritz.state.copyWith(deferred: {'leo'});
      worker.beforePut = (_) async {
        expect(worker.manifestReads, reads);
        expect(waits, isEmpty);
        worker.version++;
        worker.beforePut = (body) async {
          expect(worker.manifestReads, reads);
          expect(waits, isEmpty);
          expect(
            body.slots.any(
              (slot) => slot.personId == 'leo' && slot.data != null,
            ),
            isTrue,
          );
        };
      };
      service.closeAfterInventory = true;
      await expectLater(engine.sync(), throwsStateError);
      expect(worker.staleWrites, 1);
      expect(worker.writeAttempts[(aritz.node, 'PUT inventory')], 2);
      expect((await aritz.readMigrationJournal()).acknowledgements, isEmpty);

      engine = openEngine();
      await engine.sync();
      expect(worker.writeAttempts[(aritz.node, 'PUT inventory')], 2);
      expect((await aritz.readMigrationJournal()).acknowledgements, isEmpty);

      final newlyRetired = family.leoBranch;
      worker
        ..retired[leo.node] = ++worker.version
        ..slots[key(newlyRetired)] = (newlyRetired, worker.version);
      final newlyRetiredKey = await sourceFor(newlyRetired);
      expect(
        (await aritz.readMigrationJournal()).sealedSource(newlyRetiredKey),
        isNull,
      );
      await engine.sync();
      expect(
        (await aritz.readMigrationJournal()).sealedSource(newlyRetiredKey),
        newlyRetired.bytes,
      );
      expect(aritz.state.health!.formatPendingDevices, {nora.node});
      expect((await aritz.readMigrationJournal()).acknowledgements, isEmpty);
    },
  );

  test(
    'publishes all legacy slot batches before conserving the inventory',
    () async {
      await start();
      worker.capabilities[aritz.node] = 4;
      await SurpriseMigration.accept(aritz);
      aritz.scopes['leo'] = FamilyDoc.empty(_Legacy.listId).set(
        aritz.clock,
        Collections.gifts,
        'legacy-slot-gift',
        {'recipientId': 'leo', 'title': 'Cometa'},
      );
      final engine = SyncV2Engine(
        local: aritz,
        transport: worker,
        slotBatchLimit: 1,
        delayMigration: (_) async {},
      );
      expect((await engine.sync()).morePending, isTrue);
      expect(worker.manifestReads, 0);
      expect(worker.inventories[aritz.node], isNull);
      worker.beforePut = (body) async {
        expect(body.slots, isNotEmpty);
        expect(worker.inventories[aritz.node], isNull);
      };
      expect((await engine.sync()).morePending, isFalse);
      expect(worker.beforePut, isNull);
      expect(worker.inventories[aritz.node], isNotNull);
    },
  );

  test(
    'a legacy PUT stays confirmed when checking conservation throws',
    () async {
      final service = _WatchingWorker();
      worker = service;
      addTearDown(service.events.close);
      await start(withWeb: false);
      worker.capabilities[leo.node] = 4;
      final files = _MigrationFiles();
      final (phone, local) = await appPhone(files: files);
      await SurpriseMigration.accept(local);
      final engine = appEngine(phone, local);
      await engine.sync();
      final before = worker.manifestReads;
      await local.mergeCommon(
        (await local.common()).set(
          leo.clock,
          Collections.occasions,
          'confirmed-before-conservation',
          {Occasion.budgetField: 4200},
        ),
        fromNode: leo.node,
      );
      service.afterPut = (_) async {
        service.afterPut = null;
        files.onReadJournal = () async =>
            throw StateError('journal read failed');
      };

      final result = await engine.sync();
      expect(files.onReadJournal, isNull);
      expect(result.uploaded, isTrue);
      expect(result.remoteConfirmed, isTrue);
      expect(result.version, worker.version);
      expect((await local.readState()).version, result.version);
      expect(worker.manifestReads, before);

      await engine.sync();
      expect(worker.manifestReads, greaterThan(before));
    },
  );

  test(
    'a newly eligible writer can assign conservation during capability wait',
    () async {
      await start(withWeb: false);
      worker.capabilities[aritz.node] = 4;
      worker.slots['nora/${aritz.node}'] = (family.aritzBranch, worker.version);
      await SurpriseMigration.accept(aritz);
      final engine = aritz.engine(worker);
      expect(
        (await engine.sync()).migrationStatus,
        SurpriseMigrationStatus.waitingForCapabilities,
      );

      final before = worker.manifestReads;
      worker.version++;
      await engine.sync();
      expect(worker.manifestReads, before);

      final manifest = (await worker.getMigration(
        aritz.auth,
        version: worker.version,
      ) as V2MigrationOk<V2MigrationManifest>).value;
      final slot = manifest.slots
          .singleWhere(
            (row) =>
                row.source.descriptor['personId'] == 'nora' &&
                row.source.descriptor['writer'] == aritz.node,
          )
          .source;
      await worker.announceCommonFormat(leo.auth, 4);
      await worker.putMigrationRequest(
        leo.auth,
        version: worker.version,
        source: slot,
        assignedTo: aritz.node,
        assignedRecord: worker.record(aritz.node),
      );
      expect(worker.requests[slot.sourceId]!.contributionSha256, isNull);

      expect(
        (await engine.sync()).migrationStatus,
        SurpriseMigrationStatus.waitingForCapabilities,
      );
      expect(worker.requests[slot.sourceId]!.contributionSha256, isNotNull);
      final after = worker.manifestReads;
      await engine.sync();
      expect(worker.manifestReads, after);
    },
  );

  test(
    'overflow found during conservation is included in another phone’s cut',
    () async {
      final service = _UncertainInventoryWorker();
      worker = service;
      await start();
      final originalSlot = family.leoScopeSlot.header;
      final initial = peopleOnly();
      final leoKeys = SurpriseKeyring(
        aritz.keyring.keys.where((key) => key.personId == 'leo'),
      );
      final key = leoKeys.keyFor(
        'leo',
        originalSlot.epoch,
        originalSlot.kid,
      )!;
      final local = _ReconcilingPhone(family.aritz, registry, initial)
        ..keyring = leoKeys;
      aritz = local;
      leo.keyring = SurpriseKeyring.empty;
      nora.keyring = leoKeys;
      await seedLegacyCommon(initial);
      final protectedSlot = await SealedSlot.seal(
        writerKeys: aritz.keys,
        writer: aritz.node,
        revision: originalSlot.revision,
        key: key,
        policy: originalSlot.policy,
        doc: FamilyDoc.empty(_Legacy.listId),
      );
      worker
        ..capabilities[aritz.node] = 4
        ..capabilities[leo.node] = 4
        ..slots['leo/${aritz.node}'] = (protectedSlot, worker.version);
      await SurpriseMigration.accept(local);
      const gift = 'late-legacy-overflow';
      final note = 'a' * (kMaxSurpriseGiftBytes + 1);
      service.afterInventory = () async {
        service.afterInventory = null;
        expect(
          worker.inventories[aritz.node]!.inventory.entries.where(
            (entry) => entry.kind == 'overflow',
          ),
          isEmpty,
        );
        final latest = FamilyDoc.fromJson(
          (await open(
            worker.common!,
            key: aritz.familyKey,
            expectedListId: _Legacy.listId,
          )).doc,
        );
        worker.common = await sealFamilyDoc(
          doc: latest.set(nora.clock, Collections.gifts, gift, {
            'recipientId': 'leo',
            'title': 'Cometa',
            'note': note,
            'surprise': false,
            'status': 'idea',
            'year': 2026,
          }),
          listId: _Legacy.listId,
          fromNode: nora.node,
          at: '',
          key: nora.familyKey,
        );
        worker.version++;
        local.reconcile = () {
          local.reconcile = null;
          final transition = activateProtection(
            common: local.doc,
            scope: local.scopes['leo'] ?? FamilyDoc.empty(_Legacy.listId),
            key: key,
            publicClock: local.clock,
            scopeClock: local.clock,
          );
          expect(transition.overflow.map((record) => record.id), [gift]);
          local.doc = transition.common;
          local.scopes['leo'] = transition.scope;
          local.overflow['leo'] = FamilyDoc(
            listId: _Legacy.listId,
            collections: {
              Collections.gifts: {
                for (final record in transition.overflow) record.id: record,
              },
            },
          );
        };
      };
      final engine = local.engine(worker);
      expect(
        (await engine.sync()).migrationStatus,
        SurpriseMigrationStatus.waitingForCapabilities,
      );
      final inventory = worker.inventories[aritz.node]!.inventory;
      final overflow = inventory.entries.singleWhere(
        (e) => e.kind == 'overflow' && e.personId == 'leo',
      );
      expect(worker.writeAttempts[(aritz.node, 'PUT inventory')], 2);

      final overflowSource = V2MigrationSourceRef.fromDescriptor(
        inventory.descriptor(overflow),
      );
      // The finalizer will use the saved originals after this phone goes
      // offline. Ask for them while the last capability is still pending.
      for (final entry in inventory.entries) {
        await worker.putMigrationRequest(
          leo.auth,
          version: worker.version,
          source: V2MigrationSourceRef.fromDescriptor(
            inventory.descriptor(entry),
          ),
          assignedTo: aritz.node,
          assignedRecord: inventory.ownerRecord,
        );
      }
      await local.engine(worker).sync();
      expect(worker.answers[overflowSource.sourceId]?.header.from, aritz.node);
      expect(worker.writeAttempts[(aritz.node, 'PUT request')], isNull);

      await SurpriseMigration.accept(leo);
      await leo.engine(worker).sync();
      await SurpriseMigration.accept(nora);
      await nora.engine(worker).sync();
      expect(worker.floor, 4);
      expect(worker.cutWriter, nora.node);
      expect(nora.doc.record(Collections.surprises, gift)?['note'], note);
      expect(await local.commonFormatFloor(), 1);
      await engine.sync();
      expect(await local.commonFormatFloor(), 4);
      expect(local.doc.record(Collections.surprises, gift)?['note'], note);
    },
  );

  test('paces two conservation writes and answers only the existing 1.0.14 request', () async {
    final service = _UncertainInventoryWorker();
    worker = service;
    await start();
    worker.capabilities[aritz.node] = 4;
    worker.capabilities[leo.node] = 4;
    worker.slots['nora/${aritz.node}'] = (family.aritzBranch, worker.version);
    await aritz.engine(worker).sync();
    final manifest = (await worker.getMigration(
      aritz.auth,
      version: worker.version,
    ) as V2MigrationOk<V2MigrationManifest>).value;
    final slot = manifest.slots
        .singleWhere(
          (row) =>
              row.source.descriptor['personId'] == 'nora' &&
              row.source.descriptor['writer'] == aritz.node,
        )
        .source;
    await worker.putMigrationRequest(
      leo.auth,
      version: worker.version,
      source: slot,
      assignedTo: aritz.node,
      assignedRecord: worker.record(aritz.node),
    );
    final requestId = worker.requests[slot.sourceId]!.requestId;
    final unchanged = worker.unchangedReads;
    final waits = <Duration>[];
    late int readsAtStaleWrite;
    service.beforeInventory = () {
      service.beforeInventory = null;
      readsAtStaleWrite = worker.snapshotReads;
      worker.version++;
    };
    await SurpriseMigration.accept(aritz);
    final conservation = SurpriseMigrationConservation();
    final engine = SyncV2Engine(
      local: aritz,
      transport: worker,
      migrationConservation: conservation,
      delayMigration: (delay) async {
        expect(worker.unchangedReads, unchanged);
        if (waits.isEmpty) {
          expect(worker.snapshotReads, readsAtStaleWrite);
        }
        expect(
          worker.writeAttempts[(aritz.node, 'PUT inventory')],
          waits.length + 1,
        );
        expect(worker.writeAttempts[(aritz.node, 'PUT contribution')], isNull);
        waits.add(delay);
      },
    );
    final outcome = await engine.sync();
    expect(
      outcome.migrationStatus,
      SurpriseMigrationStatus.waitingForCapabilities,
    );
    expect(conservation.completed, isTrue);
    expect(waits, hasLength(2));
    expect(
      waits.map((delay) => delay.inMilliseconds),
      everyElement(inInclusiveRange(4000, 4500)),
    );
    expect(worker.unchangedReads, unchanged + 1);
    expect(worker.writeAttempts[(aritz.node, 'PUT contribution')], 1);
    expect(worker.writeAttempts[(aritz.node, 'PUT request')], isNull);
    expect(worker.requests.keys, [slot.sourceId]);
    expect(worker.requests[slot.sourceId]!.requestId, requestId);
    expect(worker.requests[slot.sourceId]!.contributionSha256, isNotNull);
    expect(worker.floor, 1);
  });

  test(
    'format health persists during the wait and clears after a remote cut',
    () async {
      final service = _UncertainInventoryWorker();
      worker = service;
      await start();
      final people = peopleOnly();
      aritz.keyring = leo.keyring = SurpriseKeyring.empty;
      await seedLegacyCommon(people);
      await SurpriseMigration.accept(aritz);
      final finalizer = aritz.engine(worker);
      expect(
        (await finalizer.sync()).migrationStatus,
        SurpriseMigrationStatus.waitingForCapabilities,
      );
      final (phone, local) = await appPhone(source: nora, initial: people);
      final engine = nora.engine(worker);
      final subscription = phone.container.listen(v2HealthProvider, (_, _) {});
      addTearDown(subscription.close);
      Future<V2Health> providerHealth() async {
        phone.container.invalidate(v2HealthProvider);
        return phone.container.read(v2HealthProvider.future);
      }

      expect(
        (await engine.sync()).migrationStatus,
        SurpriseMigrationStatus.noticeRequired,
      );
      final stored = await nora.readState();
      final restored = V2SyncState.fromJson(
        jsonDecode(jsonEncode(stored.toJson())),
      );
      expect(restored.health!.formatPendingDevices, {leo.node});
      expect(restored.health!.selfFormatPending, isTrue);
      await local.saveState(restored);
      final projected = await providerHealth();
      expect(projected.formatPendingDevices, {leo.node});
      expect(projected.selfFormatPending, isTrue);
      final common4 = restored.health!.forCommon4(
        revokedByRegistry: false,
        isKnownDevice: (_) => true,
      );
      expect(common4.formatPendingDevices, isEmpty);
      expect(common4.selfFormatPending, isFalse);

      await SurpriseMigration.accept(nora);
      await SurpriseMigration.accept(local);
      expect(
        (await engine.sync()).migrationStatus,
        SurpriseMigrationStatus.waitingForCapabilities,
      );
      await local.saveState(await nora.readState());
      final waiting = await providerHealth();
      expect(waiting.formatPendingDevices, {leo.node});
      expect(waiting.selfFormatPending, isFalse);
      expect(worker.floor, 1);
      expect(worker.cutWrites, 0);

      await SurpriseMigration.accept(leo);
      service.closeAfterInventory = true;
      await expectLater(leo.engine(worker).sync(), throwsStateError);
      expect(worker.capabilities.values, everyElement(4));
      expect(worker.floor, 1);
      final cut = await finalizer.sync();
      expect(worker.floor, 4);
      expect(cut.migrationStatus, SurpriseMigrationStatus.idle);
      expect(worker.cutWriter, aritz.node);
      expect(aritz.state.health!.formatPendingDevices, isEmpty);
      expect(aritz.state.health!.selfFormatPending, isFalse);

      expect(await local.commonFormatFloor(), 1);
      final followed = await appEngine(phone, local).sync();
      expect(followed.migrationStatus, SurpriseMigrationStatus.idle);
      expect(await local.commonFormatFloor(), 4);
      expect(worker.cutWrites, 1);
      final followedHealth = await providerHealth();
      expect(followedHealth.formatPendingDevices, isEmpty);
      expect(followedHealth.selfFormatPending, isFalse);
    },
  );

  test(
    'startup conservation is quiet and a subsequent local edit shows syncing',
    () async {
      final watching = _WatchingWorker();
      worker = watching;
      addTearDown(watching.events.close);
      await start(withWeb: false);
      worker.capabilities[leo.node] = 4;
      const debounce = Duration(minutes: 1);
      final timers = <_MigrationPollTimer>[];
      await runZoned(
        () async {
          final (phone, local) = await appPhone(
            withController: true,
            timing: const SyncTiming(debounce: debounce),
          );
          await phone.container.read(familyStoreProvider).enableRemoteSync();
          await SurpriseMigration.accept(local);
          expect(
            (await appEngine(phone, local).sync()).migrationStatus,
            SurpriseMigrationStatus.waitingForCapabilities,
          );
          final before = worker.manifestReads;
          final phases = <SyncPhase>[];
          final subscription = phone.container.listen(
            syncControllerProvider,
            (_, next) => phases.add(next.phase),
          );
          addTearDown(subscription.close);
          final controller = phone.container.read(
            syncControllerProvider.notifier,
          );
          await eventually(
            () =>
                phone.container.read(syncControllerProvider).phase ==
                SyncPhase.synced,
          );
          await controller.waitForCurrentSync();
          expect(worker.manifestReads, greaterThan(before));
          expect(phases, isNot(contains(SyncPhase.syncing)));

          // A legacy edit and a changed inventory require a PUT followed
          // by a separate conservation pass.
          final store = phone.container.read(familyStoreProvider);
          await store.saveOverflow('nora', family.aritz.overflowNora);
          SyncPhase? duringConservation;
          watching.beforeManifest = () {
            watching.beforeManifest = null;
            duringConservation = phone.container
                .read(syncControllerProvider)
                .phase;
          };
          await local.mergeCommon(
            (await local.common()).set(
              leo.clock,
              Collections.occasions,
              'startup-local-edit',
              {Occasion.budgetField: 4200},
            ),
            fromNode: leo.node,
          );
          timers.lastWhere((timer) => timer.isActive).fire();
          await controller.waitForCurrentSync();
          expect(phases, contains(SyncPhase.syncing));
          expect(duringConservation, SyncPhase.synced);
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (_, parent, zone, delay, callback) {
            if (delay != debounce) {
              return parent.createTimer(zone, delay, callback);
            }
            final timer = _MigrationPollTimer(callback);
            timers.add(timer);
            return timer;
          },
        ),
      );
    },
  );

  test(
    'controller coalesces its own socket echo and keeps later sync triggers',
    () async {
      final watching = _WatchingWorker();
      worker = watching;
      addTearDown(watching.events.close);
      await start(withWeb: false);
      worker.capabilities[leo.node] = 4;
      final (phone, local) = await appPhone(withController: true);
      await phone.container.read(familyStoreProvider).enableRemoteSync();
      await SurpriseMigration.accept(local);
      final controller = phone.container.read(syncControllerProvider.notifier);
      await controller.syncNow();
      await eventually(() => watching.events.hasListener);
      await controller.syncNow();
      final phases = <SyncPhase>[];
      final subscription = phone.container.listen(
        syncControllerProvider,
        (_, next) => phases.add(next.phase),
      );
      addTearDown(subscription.close);

      Future<int> editAndSync(
        String id,
        Future<void> Function(int) onPut,
      ) async {
        phases.clear();
        await local.mergeCommon(
          (await local.common()).set(leo.clock, Collections.occasions, id, {
            Occasion.budgetField: 4200,
          }),
          fromNode: leo.node,
        );
        final before = worker.snapshotReads;
        watching.afterPut = (version) async {
          watching.afterPut = null;
          await onPut(version);
          await Future<void>.delayed(Duration.zero);
        };
        await controller.syncNow();
        expect(watching.afterPut, isNull);
        return worker.snapshotReads - before;
      }

      expect(
        await editAndSync('own-echo', (version) async {
          watching.events.add(SyncVersionEvent(version));
        }),
        1,
      );
      expect(
        await editAndSync('later-version', (version) async {
          watching.events.add(SyncVersionEvent(version));
          watching.events.add(SyncVersionEvent(++worker.version));
        }),
        2,
      );
      expect(phases.where((phase) => phase == SyncPhase.syncing), hasLength(1));
      expect(
        await editAndSync('local-trigger', (version) async {
          watching.events.add(SyncVersionEvent(version));
          unawaited(controller.syncNow());
        }),
        2,
      );
      expect(phases.where((phase) => phase == SyncPhase.syncing), hasLength(2));
    },
  );

  test('capability wait polls silently every five minutes and keeps the 304 shortcut', () async {
    final watching = _WatchingWorker();
    worker = watching;
    addTearDown(watching.events.close);
    final timers = <_MigrationPollTimer>[];
    const interval = Duration(minutes: 5);
    const migrationInterval = Duration(seconds: 20);
    final intervals = <Duration>[];
    var now = _migrationTestNow;
    await withClock(
      Clock(() => now),
      () => runZoned(
        () async {
          await start(withWeb: false);
          watching.checkpointPendingFor = leo.node;
          final controllers = <SyncController>[];
          final phases = <SyncPhase>[];
          late AppSyncV2Local leoLocal;
          for (final source in [leo, nora]) {
            final (phone, local) = await appPhone(
              withController: true,
              source: source,
            );
            if (source == leo) leoLocal = local;
            await phone.container.read(familyStoreProvider).enableRemoteSync();
            await SurpriseMigration.accept(local);
            final waiting = await appEngine(phone, local).sync();
            expect(
              waiting.migrationStatus,
              SurpriseMigrationStatus.waitingForCapabilities,
            );
            final controller = phone.container.read(
              syncControllerProvider.notifier,
            );
            final subscription = phone.container.listen(
              syncControllerProvider,
              (_, next) => phases.add(next.phase),
            );
            addTearDown(subscription.close);
            await controller.syncNow();
            expect(
              phone.container.read(surpriseMigrationStatusProvider),
              SurpriseMigrationStatus.waitingForCapabilities,
              reason:
                  '${source.node}: ${phone.container.read(syncControllerProvider)}',
            );
            controllers.add(controller);
          }
          // Both foreground phones have seen the version after setup. Aritz
          // never announces RG 4 and its controller stays offline.
          for (final controller in controllers) {
            await controller.syncNow();
          }
          Future<void> poll() async {
            now = now.add(interval);
            final due = timers.where((timer) => timer.isActive).toList();
            timers.clear();
            expect(due, hasLength(controllers.length));
            for (final timer in due) {
              timer.fire();
            }
            await Future.wait(controllers.map((c) => c.waitForCurrentSync()));
          }

          // The backup poll retries conservation after the checkpoint clears.
          expect(worker.inventories[leo.node], isNull);
          final versionBeforeCheckpoint = worker.version;
          final unchangedBeforeCheckpoint = worker.unchangedReads;
          watching.checkpointPendingFor = null;
          expect(worker.version, versionBeforeCheckpoint);
          phases.clear();
          await poll();
          expect(worker.unchangedReads, greaterThan(unchangedBeforeCheckpoint));
          expect(worker.inventories[leo.node], isNotNull);
          expect(phases, isNot(contains(SyncPhase.syncing)));
          phases.clear();
          for (final controller in controllers) {
            await controller.syncNow();
          }
          expect(phases, contains(SyncPhase.syncing));
          final reads = (
            unchanged: worker.unchangedReads,
            snapshots: worker.snapshotReads,
            manifests: worker.manifestReads,
          );
          final writes = Map.of(worker.writeAttempts);
          final rows = worker.estimatedRows;
          for (var i = 0; i < 12; i++) {
            await poll();
          }
          expect(worker.unchangedReads - reads.unchanged, 24);
          expect(worker.snapshotReads, reads.snapshots);
          expect(worker.manifestReads, reads.manifests);
          expect(worker.writeAttempts, writes);
          expect(worker.estimatedRows, rows);
          expect(worker.floor, 1);

          final beforeInbox = worker.snapshotReads;
          final saved = await leoLocal.readState();
          final inbox = family.webInbox.header;
          final started = now.subtract(kWebInboxRetry).add(interval * 2);
          await leoLocal.saveState(
            saved.copyWith(
              webInboxWait: {
                '${inbox.personId}/${inbox.writer}': [
                  worker.version,
                  started.millisecondsSinceEpoch,
                ],
              },
            ),
          );
          await poll();
          expect(worker.snapshotReads, beforeInbox);
          await poll();
          expect(worker.snapshotReads, greaterThan(beforeInbox));
          expect((await leoLocal.readState()).webInboxWait, isEmpty);

          // The socket never delivered Aritz's announcement. The fallback
          // discovers it and restores the active preparation cadence.
          await worker.announceCommonFormat(aritz.auth, 4);
          intervals.clear();
          now = now.add(interval);
          timers.firstWhere((timer) => timer.isActive).fire();
          await Future.wait(controllers.map((c) => c.waitForCurrentSync()));
          expect(intervals, [migrationInterval]);
          expect(
            worker.floor,
            1,
            reason: 'Aritz has yet to publish an inventory',
          );
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (_, parent, zone, delay, callback) {
            if (delay >= const Duration(seconds: 4) &&
                delay <= const Duration(milliseconds: 4500)) {
              return parent.createTimer(zone, Duration.zero, callback);
            }
            if (delay != interval && delay != migrationInterval) {
              return parent.createTimer(zone, delay, callback);
            }
            final timer = _MigrationPollTimer(callback);
            timers.add(timer);
            intervals.add(delay);
            return timer;
          },
        ),
      ),
    );
  });

  test('a 304 from a replacement credential requires a full sync', () async {
    final watching = _WatchingWorker();
    worker = watching;
    addTearDown(watching.events.close);
    const interval = Duration(minutes: 5);
    late _MigrationPollTimer timer;
    await runZoned(
      () async {
        await start(withWeb: false);
        worker.capabilities[leo.node] = 4;
        final (phone, local) = await appPhone(withController: true);
        await phone.container.read(familyStoreProvider).enableRemoteSync();
        await SurpriseMigration.accept(local);
        await appEngine(phone, local).sync();
        final controller = phone.container.read(syncControllerProvider.notifier);
        await controller.syncNow();
        await controller.syncNow();
        final confirmed = worker.snapshotReads;
        final unchanged = worker.unchangedReads;
        timer.fire();
        await controller.waitForCurrentSync();
        expect(worker.snapshotReads, confirmed);
        expect(worker.unchangedReads, unchanged + 1);

        await phone.container.read(deviceKeysStoreProvider).restore(
          await leo.keys.withNewServiceCredential(),
        );
        timer.fire();
        await controller.waitForCurrentSync();
        expect(worker.snapshotReads, greaterThan(confirmed));
        expect(
          phone.container.read(surpriseMigrationStatusProvider),
          SurpriseMigrationStatus.noticeRequired,
        );
      },
      zoneSpecification: ZoneSpecification(
        createTimer: (_, parent, zone, delay, callback) {
          if (delay != interval) {
            return parent.createTimer(zone, delay, callback);
          }
          return timer = _MigrationPollTimer(callback);
        },
      ),
    );
  });

  test(
    'H1: a pending withdrawal cannot readmit a web vouched by a revoked phone',
    () async {
      await start();
      final oldRegistry = registry;
      final oldRevocation = await Revocation.create(
        keys: nora.keys,
        by: nora.record,
        deviceId: aritz.node,
      );
      nora
        ..reg = await oldRegistry.withRevocation(oldRevocation)
        ..formatFloor = 4
        ..keyMode = CommonKeyMode.epoch;
      worker
        ..floor = 4
        ..mode = CommonKeyMode.epoch.wireValue
        ..approvedBy[family.web.phone.id] = aritz.node;
      // The relay serves the signed declarations from before Aritz's removal.
      final queued = await queueDeviceRemoval(local: nora, deviceId: leo.node);
      await nora.saveRegistry(queued.registry);
      final oldView = await localView(nora);
      expect(oldView.explicitlyRevoked, containsAll([aritz.node, leo.node]));
      worker.onRequest = (_, write) {
        if (write) {
          throw const SyncTransportException(SyncFailure.network, 'offline');
        }
      };
      await expectLater(
        nora.engine(worker).sync(),
        throwsA(isA<SyncTransportException>()),
      );
      expect(
        (await nora.readState()).webRecoveryKeys,
        isNot(contains(family.web.phone.id)),
      );
    },
  );

  test(
    '1.0.11: a closed web remains retired after revokedWebs was cleared',
    () {
      final webId = family.web.phone.id;
      final original = V2SyncState.fromJson({
        'wrk': {webId: null},
        'revokedWebs': [],
      });
      expect(original.revokedWebCredentials, {webId});
      expect(original.webRecoveriesAwaitingUpload, isNull);
      final reloaded = V2SyncState.fromJson(original.toJson());
      expect(reloaded.revokedWebCredentials, {webId});
      expect(reloaded.webRecoveryKeys, containsPair(webId, null));
    },
  );

  for (final mode in CommonKeyMode.values) {
    for (final retirement in [
      'web forget',
      'complete departure',
      'offline removal',
      'concurrent web write',
      'mobile leaves',
      'mobile leaves with the remaining phones omitted',
      if (mode == CommonKeyMode.simple) 'another mobile leaves',
      if (mode == CommonKeyMode.simple)
        'another mobile leaves as the web writer changes',
      if (mode == CommonKeyMode.simple) ...[
        'leave confirmation returns 404',
        'leave handoff detects a rollback',
        'leave handoff throws an unmapped exception',
      ],
      if (mode == CommonKeyMode.epoch) 'relay clears the web retirement',
      'relay omits the web from an active snapshot',
      if (mode == CommonKeyMode.epoch)
        'web retirement arrives before its vouch',
    ]) {
      test(
        'RG 4 ${mode.name}: recovers the last web edit after $retirement',
        () async {
          await start();
          final web = family.web.phone;
          final owner = family.leo.phone;
          final phones = await registryOf([
            family.aritz.phone,
            family.nora.phone,
            owner,
          ]);
          final record = registry.records.singleWhere(
            (r) => r.deviceId == web.id,
          );
          final paired = await phones.withDeclarations(
            records: [record],
            vouches: [
              await Vouch.create(
                keys: owner.keys,
                voucher: await owner.record(),
                record: record,
              ),
            ],
          );
          final view = await paired.viewFor(
            me: nora.node,
            mySigningKey: nora.keys.publicKeys.signing,
            livePeople: livePeopleOf(common),
            rules: IdentityRules.common4,
          );
          final ownerView = await paired.viewFor(
            me: leo.node,
            mySigningKey: leo.keys.publicKeys.signing,
            livePeople: livePeopleOf(common),
            rules: IdentityRules.common4,
          );
          final candidate = await FamilyCandidate.generate(
            ownerView,
            keys: leo.keys,
            syncId: _Legacy.syncId,
          );
          final oldKeys = CommonKeyState(
            keyring: FamilyKeyring.empty.withOwnCandidate(candidate),
          );
          Future<Uint8List> seal(FamilyDoc doc, {String? writer}) {
            final id = writer ?? web.id;
            return mode == CommonKeyMode.simple
                ? sealCommonEnvelopeV4Simple(
                    doc: doc,
                    syncId: _Legacy.syncId,
                    writer: id,
                    revision: worker.version + 1,
                    familyKey: nora.familyKey,
                    purpose: FamilyDocPurpose.sync,
                  )
                : sealCommonEnvelopeV4Epoch(
                    doc: doc,
                    candidate: candidate,
                    writer: view.member(id)!,
                    revision: worker.version + 1,
                    signer: writer == null ? web.keys : nora.keys,
                    purpose: FamilyDocPurpose.sync,
                  );
          }

          final edits = HlcClock(node: web.id, last: common.maxStamp);
          final committed = common.set(edits, Collections.recipients, 'aritz', {
            'colorIndex': 4,
          });
          final racingWrite = retirement == 'concurrent web write';
          final needsOldPackage =
              mode == CommonKeyMode.epoch &&
              (racingWrite || retirement == 'offline removal');
          worker
            ..floor = 4
            ..mode = mode.wireValue
            ..capabilities.updateAll((_, _) => 4)
            ..approvedBy[web.id] = owner.id
            ..registry = paired.toJson()
            ..common = racingWrite
                ? await seal(common, writer: nora.node)
                : await seal(committed);
          if (needsOldPackage) {
            final bundle = await FamilyKeyBundle.seal(
              sender: leo.keys,
              view: ownerView,
              syncId: _Legacy.syncId,
              toDevice: nora.node,
              candidate: candidate,
            );
            worker.packages = [bundle.toJson()];
          }
          for (final phone in [aritz, leo, nora]) {
            phone
              ..reg = retirement == 'web forget' ? phones : paired
              ..formatFloor = 4
              ..keyMode = mode;
            await phone.saveCommonKeys(
              needsOldPackage && phone == nora ? CommonKeyState() : oldKeys,
            );
            await SurpriseMigration.accept(phone);
          }

          SyncV2Local recovered = nora;
          Future<V2SyncOutcome> Function() retry = () =>
              nora.engine(worker).sync();
          switch (retirement) {
            case 'web forget':
              worker.registry = phones.toJson();
              await expectLater(retry(), throwsA(isA<EnvelopeAuthException>()));
              worker.registry = paired.toJson();
              await worker.revoke(
                V2Auth(
                  syncId: _Legacy.syncId,
                  deviceId: web.id,
                  credential: web.keys.serviceCredential,
                ),
                web.id,
              );
              final retiredCommon = worker.common!;
              final injected = await seal(
                committed.set(edits, Collections.recipients, 'aritz', {
                  'colorIndex': 5,
                }),
              );
              worker.beforePut = (_) async {
                // Force a 412 after the first recovery has been installed.
                worker.common = injected;
                worker.version++;
              };
              await expectLater(retry(), throwsA(isA<EnvelopeAuthException>()));
              final beforeReadback = await recovered.readState();
              expect(
                beforeReadback.webRecoveryKeys,
                containsPair(web.id, null),
              );
              expect(beforeReadback.retiredWebCommon?.hash, isNotNull);
              await recovered.saveState(
                V2SyncState.fromJson(beforeReadback.toJson()),
              );
              // The exact recovered bytes remain usable even if the relay
              // omits the web while the replacement common is installed.
              worker.capabilities.remove(web.id);
              worker.common = retiredCommon;
              worker.version++;
              await retry();
              worker.capabilities[web.id] = 4;
              expect((await recovered.readState()).retiredWebCommon, isNull);
            case 'complete departure':
              // A mobile which left using the previous version only revoked itself.
              await worker.revoke(leo.auth, leo.node);
              // A different reader first sees the web's vouch after the issuer
              // lost its credential. The signed declaration alone cannot admit it.
              aritz.reg = phones;
              worker.retired[web.id] = worker.version;
              await expectLater(
                aritz.engine(worker).sync(),
                throwsA(isA<EnvelopeAuthException>()),
              );
              worker.retired.remove(web.id);
              final (app, local) = await appPhone(
                floor: 4,
                withController: true,
                source: nora,
              );
              await local.saveRegistry(paired);
              await local.saveCommonKeyMode(mode);
              await local.saveCommonKeys(oldKeys);
              await SurpriseMigration.accept(local);
              recovered = local;
              retry = () => appEngine(app, local).sync();
              expect((await retry()).departedDevices, contains(leo.node));
              final actions = app.container.read(v2ResolutionActionsProvider);
              expect(await actions.completeDeparture(leo.node), isNotNull);
            case 'offline removal':
              worker.onRequest = (_, _) {
                worker.onRequest = null;
                throw const SyncTransportException(
                  SyncFailure.network,
                  'offline',
                );
              };
              await expectLater(
                removeDevice(
                  transport: worker,
                  local: nora,
                  deviceId: owner.id,
                ),
                throwsA(isA<SyncTransportException>()),
              );
              expect(
                (await localView(nora)).explicitlyRevoked,
                contains(owner.id),
              );
              await retry();
            case 'concurrent web write':
              var raced = false;
              worker.beforeRevoke = (id) async {
                if (raced) return;
                expect(id, web.id);
                raced = true;
                worker.common = await seal(committed);
                worker.version++;
              };
              await removeDevice(
                transport: worker,
                local: nora,
                deviceId: owner.id,
              );
              expect(raced, isTrue);
            case 'mobile leaves':
            case 'mobile leaves with the remaining phones omitted':
              // The other phones have never seen this web. The relay also
              // omits the web's signed admission from its next snapshot.
              nora.reg = aritz.reg = phones;
              await nora.saveCommonKeys(CommonKeyState());
              await aritz.saveCommonKeys(CommonKeyState());
              worker.registry = phones.toJson();
              final omitted = retirement.endsWith('phones omitted');
              if (omitted) {
                worker.omittedDevices.addAll([nora.node, aritz.node]);
                worker.approvedBy.remove(web.id);
              }
              var rejectedReseal = false;
              Future<void> rejectReseal(V2SnapshotUpload body) async {
                final writer = peekCommonEnvelopeV4(
                  body.common,
                  expectedMode: mode,
                ).writer;
                if (writer == web.id) {
                  worker.beforePut = rejectReseal;
                  return;
                }
                expect(writer, leo.node);
                rejectedReseal = true;
                throw const SyncTransportException(
                  SyncFailure.protocol,
                  're-seal refused',
                );
              }

              worker.beforePut = rejectReseal;
              await expectLater(
                leaveFamily(transport: worker, local: leo),
                throwsA(isA<SyncTransportException>()),
              );
              expect(rejectedReseal, isTrue);
              expect(worker.retired, isEmpty);
              if (omitted) {
                final writes = worker.fullWrites;
                worker.onRequest = (_, write) {
                  if (write || worker.fullWrites == writes) return;
                  worker.approvedBy[web.id] = owner.id;
                  worker.onRequest = null;
                };
              }
              await leaveFamily(transport: worker, local: leo);
              expect(
                peekCommonEnvelopeV4(worker.common!, expectedMode: mode).writer,
                leo.node,
              );
              if (omitted) {
                worker.omittedDevices.clear();
              }
              await retry();
              expect(
                (await recovered.common()).record(
                  Collections.recipients,
                  'aritz',
                )?['colorIndex'],
                4,
              );
              await removeDevice(
                transport: worker,
                local: nora,
                deviceId: owner.id,
              );
            case 'another mobile leaves':
            case 'another mobile leaves as the web writer changes':
              final race = retirement.endsWith('writer changes');
              const departingWeb = 'nora-web';
              final (app, local) = await appPhone(
                floor: 4,
                withController: true,
                source: nora,
              );
              await local.saveRegistry(paired);
              await local.saveCommonKeyMode(mode);
              final otherCommon = worker.common!;
              if (race) {
                final noraRecord = await family.nora.phone.record();
                final departingRecord = await DeviceRecord.create(
                  keys: await DeviceKeys.generate(),
                  listId: _Legacy.listId,
                  deviceId: departingWeb,
                  personId: 'nora',
                  kind: DeviceKind.web,
                );
                final extended = await paired.withDeclarations(
                  records: [departingRecord],
                  vouches: [
                    await Vouch.create(
                      keys: nora.keys,
                      voucher: noraRecord,
                      record: departingRecord,
                    ),
                  ],
                );
                await local.saveRegistry(extended);
                worker
                  ..registry = extended.toJson()
                  ..capabilities[departingWeb] = 4
                  ..approvedBy[departingWeb] = nora.node
                  ..common = await seal(committed, writer: departingWeb);
              }
              final store = app.container.read(familyStoreProvider);
              await store.enableRemoteSync();
              final sync = app.container.read(syncControllerProvider.notifier);
              await sync.syncNow();
              final writes = worker.fullWrites;
              if (race) {
                var reads = 0;
                worker.onRequest = (_, write) {
                  if (write || ++reads != 2) return;
                  worker.onRequest = null;
                  worker.common = otherCommon;
                  worker.version++;
                };
              }
              await sync.leaveFamily();
              expect(worker.fullWrites, writes);
              expect(worker.retired.keys, [if (race) departingWeb, nora.node]);
              expect(
                peekCommonEnvelopeV4(worker.common!, expectedMode: mode).writer,
                web.id,
              );
              return;
            case 'leave confirmation returns 404':
            case 'leave handoff detects a rollback':
            case 'leave handoff throws an unmapped exception':
              final (app, local) = await appPhone(
                floor: 4,
                withController: true,
              );
              await local.saveRegistry(paired);
              await local.saveCommonKeyMode(mode);
              final store = app.container.read(familyStoreProvider);
              await store.enableRemoteSync();
              final sync = app.container.read(syncControllerProvider.notifier);
              await sync.syncNow();
              await SurpriseMigration.accept(local);
              final before = app.container.read(syncControllerProvider);
              final writes = worker.fullWrites;
              if (retirement == 'leave handoff throws an unmapped exception') {
                const failure = V2RecoveryIncompleteException(
                  'registry_union_full',
                );
                worker.beforePut = (_) async => throw failure;
                await expectLater(sync.leaveFamily(), throwsA(same(failure)));
                expect(worker.retired, isEmpty);
                expect(app.container.read(syncControllerProvider), before);
                final reads = worker.unchangedReads + worker.snapshotReads;
                await sync.syncNow();
                expect(
                  worker.unchangedReads + worker.snapshotReads,
                  greaterThan(reads),
                );
                return;
              }
              final version = worker.version;
              final rollback = retirement.endsWith('rollback');
              if (rollback) {
                final saved = await local.readState();
                await local.saveState(saved.copyWith(version: version));
              }
              Uint8List? resealed;
              var reads = 0;
              worker.onRequest = (_, write) {
                if (write || (!rollback && worker.fullWrites == writes)) {
                  return;
                }
                if (++reads != 2) return;
                worker.onRequest = null;
                if (rollback) {
                  // Serve an older version to the handoff's first sync read.
                  worker.version = version - 1;
                } else {
                  // Fail the departure confirmation after the PUT readback.
                  resealed = worker.common;
                  worker.common = null;
                }
              };
              await expectLater(
                sync.leaveFamily(),
                throwsA(
                  isA<SyncTransportException>().having(
                    (error) => error.message,
                    'message',
                    rollback
                        ? 'list rolled back during departure'
                        : 'list gone during departure',
                  ),
                ),
              );
              if (rollback) {
                expect(worker.fullWrites, writes);
                worker.version = version;
              } else {
                expect(
                  peekCommonEnvelopeV4(resealed!, expectedMode: mode).writer,
                  leo.node,
                );
                expect(worker.fullWrites, writes + 1);
                worker.common = resealed;
              }
              expect(worker.retired, isEmpty);
              expect(await store.remoteSyncEnabled(), isTrue);
              expect(app.container.read(syncControllerProvider), before);
              await sync.syncNow();
              return;
            case 'relay clears the web retirement':
              worker.common = await seal(common, writer: nora.node);
              await worker.revoke(nora.auth, web.id);
              worker.rejectFull = true;
              await retry();
              final observed = await nora.readState();
              expect(
                V2SyncState.fromJson({
                  'wru': [
                    worker.version,
                    [web.id],
                  ],
                }).revokedWebCredentials,
                contains(web.id),
              );
              await nora.saveState(V2SyncState.fromJson(observed.toJson()));
              worker
                ..rejectFull = false
                ..retired.remove(web.id);
              worker.version++;
              final exchange = ExchangeFile.parse(
                await ExchangeV2(nora).export(),
              );
              expect(
                exchange.packages.map((p) => p['to']),
                isNot(contains(web.id)),
              );
              await retry();
              final written = peekCommonEnvelopeV4(
                worker.common!,
                expectedMode: mode,
              );
              final keys = (await nora.readCommonKeys())!.keyring;
              expect(
                keys.entry(written.epoch!.kid)!.candidate.audienceOf(web.id),
                isNull,
              );
              expect(
                (await nora.readState()).revokedWebCredentials,
                contains(web.id),
              );
              return;
            case 'relay omits the web from an active snapshot':
              worker.common = await seal(common, writer: nora.node);
              await retry();
              expect(
                (await nora.readState()).webRecoveryKeys![web.id],
                isNotNull,
              );
              worker.capabilities.remove(web.id);
              worker.version++;
              await retry();
              expect(
                (await nora.readState()).webRecoveryKeys,
                containsPair(web.id, null),
              );
              await nora.saveState(
                V2SyncState.fromJson((await nora.readState()).toJson()),
              );
              expect(
                (await nora.readState()).revokedWebCredentials,
                isNot(contains(web.id)),
              );
              worker.capabilities[web.id] = 4;
              if (mode == CommonKeyMode.simple) {
                worker.version++;
                worker.common = await seal(committed);
                await retry();
                expect(
                  nora.doc.record(
                    Collections.recipients,
                    'aritz',
                  )?['colorIndex'],
                  4,
                );
                expect(
                  (await nora.readState()).webRecoveryKeys,
                  containsPair(web.id, null),
                );
              }
              worker.retired[web.id] = ++worker.version;
              worker.common = await seal(committed);
              await expectLater(retry(), throwsA(isA<EnvelopeAuthException>()));
              return;
            case 'web retirement arrives before its vouch':
              nora.reg = phones;
              worker
                ..registry = phones.toJson()
                ..common = await seal(common, writer: nora.node)
                ..retired[web.id] = ++worker.version;
              await retry();
              final saved = await nora.readState();
              expect(saved.webRecoveryKeys, containsPair(web.id, null));
              await nora.saveState(V2SyncState.fromJson(saved.toJson()));
              worker
                ..registry = paired.toJson()
                ..common = await seal(committed);
              worker.version++;
              await expectLater(retry(), throwsA(isA<EnvelopeAuthException>()));
              return;
          }

          expect(
            worker.retired.keys.first,
            retirement == 'complete departure' ? owner.id : web.id,
          );
          expect(worker.retired.keys, contains(web.id));
          expect(
            peekCommonEnvelopeV4(worker.common!, expectedMode: mode).writer,
            nora.node,
          );
          expect(
            (await recovered.common()).record(
              Collections.recipients,
              'aritz',
            )?['colorIndex'],
            4,
          );
          final saved = await recovered.readState();
          expect(saved.webRecoveryKeys, containsPair(web.id, null));
          await recovered.saveState(V2SyncState.fromJson(saved.toJson()));

          for (final peer in [aritz, if (retirement == 'web forget') leo]) {
            await peer.engine(worker).sync();
            expect(
              peer.doc.record(Collections.recipients, 'aritz')?['colorIndex'],
              4,
            );
            if (mode == CommonKeyMode.epoch) {
              final header = peekCommonEnvelopeV4(
                worker.common!,
                expectedMode: mode,
              );
              final keys = (await peer.readCommonKeys())!.keyring;
              expect(header.epoch!.kid, isNot(candidate.kid));
              expect(
                keys.entry(header.epoch!.kid)!.candidate.audienceOf(web.id),
                isNull,
              );
            }
          }
          final other = aritz;
          other.doc = other.doc.set(
            HlcClock(node: other.node, last: other.doc.maxStamp),
            Collections.recipients,
            'aritz',
            {'colorIndex': 6},
          );
          await other.engine(worker).sync();
          await retry();
          expect(
            (await recovered.common()).record(
              Collections.recipients,
              'aritz',
            )?['colorIndex'],
            6,
          );

          final lateCommon = await seal(
            committed.set(edits, Collections.recipients, 'aritz', {
              'colorIndex': 5,
            }),
          );
          for (final revoked in [true, false]) {
            if (!revoked) worker.retired.remove(web.id);
            worker.common = lateCommon;
            worker.version++;
            await expectLater(retry(), throwsA(isA<EnvelopeAuthException>()));
          }
        },
      );
    }
  }

  for (final peerRemains in [false, true]) {
    test(
      'legacy departure collects its browser inbox (peer: $peerRemains)',
      () async {
        await start(active: {aritz.node, if (peerRemains) nora.node});
        if (peerRemains) {
          nora.keyring = SurpriseKeyring(
            aritz.keyring.keys.where((key) => key.personId == 'leo'),
          );
        }
        final web = family.web.phone.id;
        final inbox = family.webInbox;
        worker
          ..approvedBy[web] = aritz.node
          ..slots['leo/$web'] = (inbox, worker.version)
          ..slots['leo/${family.leoScopeSlot.header.writer}'] = (
            family.leoScopeSlot,
            worker.version,
          );
        final result = await departFamily(transport: worker, local: aritz);
        expect(worker.retired.keys, containsAll([web, aritz.node]));
        expect(result.gone, !peerRemains);
        expect(worker.slots, isNot(contains('leo/$web')));
        if (peerRemains) {
          expect((await nora.engine(worker).sync()).remoteConfirmed, isTrue);
        } else {
          expect(worker.common, isNull);
          expect(worker.slots, isEmpty);
        }
        final reader = peerRemains ? nora : aritz;
        final reopened = await (await reader.reopen()).reopen();
        expect(
          (await reopened.readScope('leo'))
              ?.record(Collections.gifts, _Legacy.inboxGiftId),
          isNotNull,
        );
      },
    );
  }

  test(
    'legacy departure resolves an inbox for a remotely deleted person',
    () async {
      await start(active: {aritz.node, nora.node});
      final web = family.web.phone.id;
      worker
        ..approvedBy[web] = aritz.node
        ..slots['leo/$web'] = (family.webInbox, worker.version);
      final deleted = common.delete(nora.clock, Collections.recipients, 'leo');
      final withdrawn = await sealFamilyDoc(
        doc: deleted,
        listId: _Legacy.listId,
        fromNode: nora.node,
        at: '',
        key: nora.familyKey,
      );
      worker.common = withdrawn;
      worker.version++;
      final secondPhone = await (await aritz.reopen()).reopen();
      final departure = await departFamily(
        transport: worker,
        local: secondPhone,
        publishLocal: true,
      );
      expect(departure.confirmed, isTrue);
      expect(worker.retired.keys, containsAll([web, aritz.node]));
      final surviving = (await worker.getList(nora.auth) as V2GetOk).snapshot;
      final opened = await open(
        surviving.common,
        key: nora.familyKey,
        expectedListId: _Legacy.listId,
      );
      expect(
        FamilyDoc.fromJson(opened.doc)
            .record(Collections.recipients, 'leo')
            ?.isDeleted,
        isTrue,
      );
    },
  );

  test(
    'departure keeps an oversized edit that the legacy copy cannot hold',
    () async {
      await start(withWeb: false);
      final (phone, local) = await appPhone(withController: true);
      final store = phone.container.read(familyStoreProvider);
      final record = family.aritz.overflowNora.single;
      final pending =
          FamilyDoc(
                listId: _Legacy.listId,
                collections: {
                  Collections.gifts: {record.id: record},
                },
              )
              .set(leo.clock, Collections.gifts, record.id, {
                'note': 'a' * 3300,
              })
              .record(Collections.gifts, record.id)!;
      expect(surpriseRecordBytes(pending), greaterThan(kMaxSurpriseGiftBytes));
      await store.saveOverflow('nora', [pending]);
      await SurpriseMigration.accept(local);
      final outcome = await appEngine(phone, local).sync();
      expect(outcome.remoteConfirmed, isTrue);
      expect(outcome.morePending, isFalse);
      expect(worker.floor, 1);
      phone.restart();
      await phone.container.read(familyControllerProvider.future);
      phone.restart();
      await phone.container.read(familyControllerProvider.future);
      final sync = phone.container.read(syncControllerProvider.notifier);
      expect(await sync.stopSyncingForRemoval(), FamilyRemoteExit.pending);
      expect(worker.retired, isNot(contains(leo.node)));
      final reopened = phone.container.read(familyStoreProvider);
      expect(
        (await reopened.readOverflow('nora')).single.field('note')?.value,
        pending.field('note')?.value,
      );
    },
  );

  test(
    'QA 56: a missed cut event does not strand an oversized legacy surprise',
    () async {
      final watching = _WatchingWorker();
      worker = watching;
      addTearDown(watching.events.close);
      await start();
      final (phone, local) = await appPhone(
        withController: true,
        timing: const SyncTiming(
          debounce: Duration(hours: 1),
          capabilityWaitPoll: Duration(seconds: 1),
        ),
      );
      final store = phone.container.read(familyStoreProvider);
      final record = family.aritz.overflowNora.single;
      final note = 'a' * 3300;
      final overflow = FamilyDoc(
        listId: _Legacy.listId,
        collections: {
          Collections.gifts: {record.id: record},
        },
      ).set(leo.clock, Collections.gifts, record.id, {'note': note});
      final pending = overflow.record(Collections.gifts, record.id)!;
      expect(surpriseRecordBytes(pending), greaterThan(kMaxSurpriseGiftBytes));
      await store.saveOverflow('nora', [pending]);
      await phone.container
          .read(deviceKeysStoreProvider)
          .saveKeyring(_Legacy.listId, family.leo.surpriseKeys);
      final before = await phone.container.read(
        pendingProtectedGiftsProvider.future,
      );
      expect(
        before.gifts.singleWhere((gift) => gift.gift.id == record.id).reason,
        ProtectedPersonReason.giftTooLarge,
      );
      await SurpriseMigration.accept(local);
      await appEngine(phone, local).sync();
      phone.container.read(syncControllerProvider);
      await eventually(() => watching.events.hasListener);
      expect(await store.readCommonFormatFloor(), lessThan(4));

      // Commit the peers' authenticated cut without the late local overflow.
      final cut = await SurpriseMigration.sealSimple(
        aritz,
        common,
        revision: worker.version + 1,
      );
      worker
        ..common = cut
        ..mode = CommonKeyMode.simple.wireValue
        ..floor = 4
        ..version += 1;
      worker.capabilities.updateAll((_, _) => 4);
      // The third phone stays on the same socket, with no version notification.
      await eventually(() async => (await store.readOverflow('nora')).isEmpty);
      expect(await store.readCommonFormatFloor(), 4);
      expect(await store.readOverflow('nora'), isEmpty);
      final after = await phone.container.read(
        pendingProtectedGiftsProvider.future,
      );
      expect(after.gifts.where((gift) => gift.gift.id == record.id), isEmpty);
      expect(
        (await local.common()).record(
          Collections.surprises,
          record.id,
        )?['note'],
        note,
      );
    },
  );

  testWidgets('a row-limit deadline survives relaunch and resumes the cut', (
    tester,
  ) async {
    final watching = _WatchingWorker();
    worker = watching;
    addTearDown(watching.events.close);
    final startOfTest = tester.binding.clock.now();
    await withClock(
      Clock(
        () => DateTime.utc(
          2026,
          12,
          4,
        ).add(tester.binding.clock.now().difference(startOfTest)),
      ),
      () async {
        final phone = await driveAsync(tester, () async {
          await start();
          await acceptAll();
          for (final peer in [aritz, nora]) {
            await prepare(peer);
          }
          final (phone, local) = await appPhone(
            withController: true,
            timing: const SyncTiming(debounce: Duration(seconds: 1)),
          );
          await SurpriseMigration.accept(local);
          await local.saveState(
            V2SyncState(created: true, version: worker.version),
          );
          return phone;
        });

        final deadline = clock.now().add(const Duration(hours: 1));
        var prematureWrites = 0;
        worker.onRequest = (_, write) {
          if (write && clock.now().isBefore(deadline)) {
            prematureWrites++;
            throw const SyncTransportException(
              SyncFailure.rateLimited,
              'rate_limited',
              retryAfter: Duration(hours: 1),
            );
          }
        };
        SyncStatus status() => phone.container.read(syncControllerProvider);
        SyncController controller() =>
            phone.container.read(syncControllerProvider.notifier);
        try {
          await driveAsync(tester, () => controller().syncNow());
          expect(prematureWrites, 1);
          expect(status().retryAt, deadline);
          await tester.pump(const Duration(minutes: 20));
          phone.restart();
          await driveAsync(tester, () async {
            await phone.container.read(familyControllerProvider.future);
            await controller().waitForCurrentSync();
          });
          expect(
            status().retryAt?.millisecondsSinceEpoch,
            deadline.millisecondsSinceEpoch,
          );
          await driveAsync(tester, () => controller().syncNow());
          expect(
            syncIssueText(AppLocalizationsEs(), status()),
            AppLocalizationsEs().pairingRateLimitMinutes(40),
          );
          await tester.pump(const Duration(minutes: 39, seconds: 59));
          expect(worker.floor, 1);
          expect(prematureWrites, 1);

          // Only the timer starts the next cycle, even after the relaunch.
          final store = phone.container.read(familyStoreProvider);
          var localFloor = await store.readCommonFormatFloor();
          for (var i = 0; i < 120 && localFloor < 4; i++) {
            await tester.pump(const Duration(seconds: 5));
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 50)),
            );
            localFloor = await store.readCommonFormatFloor();
          }
          expect(
            worker.floor,
            4,
            reason: '${worker.writeAttempts}; ${status()}',
          );
          expect(
            localFloor,
            4,
            reason: '${worker.writeAttempts}; ${worker.fullReads}; ${status()}',
          );
          expect(prematureWrites, 1);
          await driveAsync(tester, () => controller().waitForCurrentSync());
          expect(status().retryAt, isNull);
        } finally {
          // Dispose before the widget test checks for pending retry timers.
          phone.restart();
        }
      },
    );
  });

  testWidgets('a retry deadline is capped when received and when restored', (
    tester,
  ) async {
    final watching = _WatchingWorker();
    worker = watching;
    addTearDown(watching.events.close);
    final now = _migrationTestNow;
    await withClock(Clock.fixed(now), () async {
      final (phone, local) = await driveAsync(tester, () async {
        await start();
        await acceptAll();
        for (final peer in [aritz, nora]) {
          await prepare(peer);
        }
        final fixture = await appPhone(withController: true);
        await SurpriseMigration.accept(fixture.$2);
        await fixture.$2.saveState(
          V2SyncState(created: true, version: worker.version),
        );
        return fixture;
      });
      final key = 'sync.rateLimit.${local.identity.listId}';
      final prefix = '${local.identity.syncId}:';
      final capped = now.add(const Duration(hours: 24));
      final cappedValue = '$prefix${capped.millisecondsSinceEpoch}';
      final prefs = phone.container.read(sharedPreferencesProvider);
      SyncController controller() =>
          phone.container.read(syncControllerProvider.notifier);
      DateTime? retryAt() =>
          phone.container.read(syncControllerProvider).retryAt;
      worker.onRequest = (_, write) {
        if (write) {
          throw const SyncTransportException(
            SyncFailure.rateLimited,
            'rate_limited',
            retryAfter: Duration(days: 3),
          );
        }
      };
      try {
        await driveAsync(tester, () => controller().syncNow());
        expect(retryAt(), capped);
        expect(prefs.getString(key), cappedValue);
        await prefs.setString(
          key,
          '$prefix${now.add(const Duration(days: 3)).millisecondsSinceEpoch}',
        );
        phone.restart();
        await driveAsync(tester, () async {
          await phone.container.read(familyControllerProvider.future);
          await controller().syncNow();
        });
        expect(
          retryAt()?.millisecondsSinceEpoch,
          capped.millisecondsSinceEpoch,
        );
        expect(prefs.getString(key), cappedValue);
      } finally {
        phone.restart();
      }
    });
  });

  test('legacy observations and preparation run on a worker isolate', () async {
    await start(branches: true);
    await SurpriseMigration.accept(aritz);
    worker.capabilities[aritz.node] = 4;
    final caller = Isolate.current.controlPort;
    var jobs = 0;
    var running = false;
    Future<T> observe<T>(Future<T> Function() task) async {
      expect(running, isFalse);
      running = true;
      try {
        final (workerPort, result) = await runTask(
          taskWith(
            task,
            (work) async => (Isolate.current.controlPort, await work()),
          ),
        );
        expect(workerPort, isNot(caller));
        jobs++;
        return result;
      } finally {
        running = false;
      }
    }

    final migration = SurpriseMigration(
      local: aritz,
      transport: worker,
      auth: aritz.auth,
      snapshot: (await worker.getList(aritz.auth) as V2GetOk).snapshot,
      registry: registry,
      view: await aritz.view(),
      run: observe,
    );
    await expectLater(
      migration.prepare(aritz.doc, legacySlots: [family.aritzBranch]),
      throwsA(isA<SurpriseMigrationRetry>()),
    );
    expect(jobs, greaterThan(3));
    expect((await aritz.readMigrationJournal()).originals, isNotEmpty);
  });

  for (final floor in [1, 2]) {
    test(
      'RG $floor delivers a pending change of person for approval',
      () async {
        await start(floor: floor, withWeb: false);
        nora.reg = (await changePerson(
          registry: nora.reg,
          view: await nora.view(),
          myKeys: nora.keys,
          personId: 'leo',
        )).registry;
        final pending = await nora.view();
        expect(pending.selfApproved, isFalse);
        final digest = pending.self.recordDigest;
        await nora.engine(worker).sync();
        await aritz.engine(worker).sync();

        final reviewer = await aritz.view();
        final request = reviewer.pending.singleWhere(
          (device) => device.deviceId == nora.node,
        );
        expect(request.recordDigest, digest);
        expect(request.personId, 'leo');
        aritz.reg = (await approveDevice(
          registry: aritz.reg,
          view: reviewer,
          myKeys: aritz.keys,
          record: aritz.reg.recordByDigest(digest)!,
        )).registry;
        await aritz.engine(worker).sync();
        await nora.engine(worker).sync();

        final approved = await nora.view();
        expect(approved.selfApproved, isTrue);
        expect(approved.myPerson, 'leo');
        expect(worker.floor, lessThan(4));
      },
    );
  }

  Future<RegistryView> common4View(MigrationTestPhone phone) =>
      phone.reg.viewFor(
        me: phone.node,
        mySigningKey: phone.keys.publicKeys.signing,
        livePeople: livePeopleOf(phone.doc),
        rules: IdentityRules.common4,
      );

  for (final mode in CommonKeyMode.values) {
    test(
      'RG 4 siblings exchange edits after removing their pairing mobile (${mode.name})',
      () async {
        await start(floor: 4, withWeb: false);
        await acceptAll();
        final records = {
          for (final record in registry.records) record.deviceId: record,
        };
        final declared = await DeviceRegistry.empty(registry.listId)
            .withDeclarations(
              records: [
                records[aritz.node]!,
                records[nora.node]!,
                records[leo.node]!,
              ],
              vouches: [
                for (final (host, guest) in [
                  (nora, aritz),
                  (aritz, nora),
                  (nora, leo),
                  (leo, nora),
                ])
                  await Vouch.create(
                    keys: host.keys,
                    voucher: records[host.node]!,
                    record: records[guest.node]!,
                  ),
              ],
            );
        for (final phone in [aritz, leo, nora]) {
          phone.reg = declared;
          phone.formatFloor = 4;
        }
        worker.registry = declared.toJson();
        worker.mode = mode.wireValue;
        worker.packages = [];
        final noraAuth = V2Auth(
          syncId: nora.identity.syncId,
          deviceId: nora.node,
          credential: nora.keys.serviceCredential,
        );
        final snapshot = (await worker.getList(noraAuth) as V2GetOk).snapshot;
        final initial = await SurpriseMigration(
          local: nora,
          transport: worker,
          auth: noraAuth,
          snapshot: snapshot,
          registry: declared,
          view: await common4View(nora),
        ).fullUpload(common, mode: mode);
        worker.common = initial.common;
        worker.packages = initial.keyPackages;
        worker.version++;
        expect((await aritz.engine(worker).sync()).remoteConfirmed, isTrue);
        expect((await leo.engine(worker).sync()).remoteConfirmed, isTrue);

        final change = await revokeDevice(
          registry: aritz.reg,
          view: await common4View(aritz),
          myKeys: aritz.keys,
          deviceId: nora.node,
        );
        aritz.reg = change.registry;
        await worker.revoke(
          V2Auth(
            syncId: aritz.identity.syncId,
            deviceId: aritz.node,
            credential: aritz.keys.serviceCredential,
          ),
          nora.node,
        );
        expect((await aritz.engine(worker).sync()).remoteConfirmed, isTrue);

        expect((await leo.engine(worker).sync()).remoteConfirmed, isTrue);
        void addPerson(MigrationTestPhone author, String id, String name) {
          author.doc = author.doc.set(
            author.clock,
            Collections.recipients,
            id,
            Recipient(
              id: id,
              name: name,
              colorIndex: 2,
              archived: false,
            ).toFields(),
          );
        }

        final beforeLeo = worker.fullWrites;
        addPerson(leo, 'leo-added', 'Leo');
        final leoOutcome = await leo.engine(worker).sync();
        expect(leoOutcome.remoteConfirmed, isTrue);
        expect(worker.fullWrites, greaterThan(beforeLeo));
        expect((await aritz.engine(worker).sync()).remoteConfirmed, isTrue);
        expect(
          aritz.doc.record(Collections.recipients, 'leo-added')?['name'],
          'Leo',
        );

        addPerson(aritz, 'aritz-added', 'Aritz');
        expect((await aritz.engine(worker).sync()).remoteConfirmed, isTrue);
        expect((await leo.engine(worker).sync()).remoteConfirmed, isTrue);
        expect(
          leo.doc.record(Collections.recipients, 'aritz-added')?['name'],
          'Aritz',
        );
        for (final phone in [aritz, leo]) {
          final view = await common4View(phone);
          expect(view.members, unorderedEquals([aritz.node, leo.node]));
          expect(view.revoked, contains(nora.node));
        }
      },
    );
  }

  test('the advertised floor cannot approve a pending mobile before authentication', () async {
    await start(withWeb: false);
    final change = await changePerson(
      registry: nora.reg,
      view: await nora.view(),
      myKeys: nora.keys,
      personId: 'leo',
    );
    nora.reg = change.registry;
    final noraRecord = (await common4View(nora)).self.recordDigest;
    expect((await nora.view()).selfApproved, isFalse);
    expect((await common4View(nora)).selfApproved, isTrue);
    final kept = worker.registry;
    worker.floor = 4;
    worker.mode = CommonKeyMode.simple.wireValue;
    final sealed = await SurpriseMigration.sealSimple(
      aritz,
      common,
      revision: worker.version,
    );
    sealed[sealed.length - 1] ^= 1;
    worker.common = sealed;

    await expectLater(
      nora.engine(worker).sync(),
      throwsA(isA<EnvelopeAuthException>()),
    );
    expect(nora.formatFloor, 1);
    expect(worker.registry, kept);
    expect(worker.fullWrites, 0);
    expect(nora.reg.recordByDigest(noraRecord), isNotNull);
  });

  for (final migrated in [false, true]) {
    test('${migrated ? 'migrated' : 'new'} RG 4 accepts a new record '
        'from the last writer without a vouch', () async {
      await start(floor: migrated ? 2 : 4, withWeb: migrated);
      await acceptAll();
      if (migrated) {
        await converge();
        expect(worker.floor, 4);
      } else {
        worker.mode = CommonKeyMode.simple.wireValue;
        worker.common = await SurpriseMigration.sealSimple(
          nora,
          common,
          revision: worker.version,
        );
      }
      await nora.engine(worker).sync();
      await aritz.engine(worker).sync();

      nora.addGift('nora-last', 'aritz', 'Libro');
      await nora.engine(worker).sync();
      final before = await DeviceRegistry.fromJsonVerified(
        worker.registry,
        anchor: (await aritz.view()).anchor,
      );
      final change = await changePerson(
        registry: nora.reg,
        view: await common4View(nora),
        myKeys: nora.keys,
        personId: 'leo',
      );
      nora.reg = change.registry;
      final newRecord = (await common4View(nora)).self.recordDigest;
      nora.addGift('nora-after', 'aritz', 'Tren');
      await nora.engine(worker).sync();
      final outcome = await aritz.engine(worker).sync();

      final published = await DeviceRegistry.fromJsonVerified(
        worker.registry,
        anchor: (await aritz.view()).anchor,
      );
      expect(
        published.records.map((record) => record.digest),
        containsAll([
          ...before.records.map((record) => record.digest),
          newRecord,
        ]),
      );
      expect(
        published.vouches.map((vouch) => vouch.toJson()),
        unorderedEquals(before.vouches.map((vouch) => vouch.toJson())),
      );
      final view = await common4View(aritz);
      expect(view.member(nora.node)?.personId, 'leo');
      expect(view.pending, isEmpty);
      expect(outcome.remoteConfirmed, isTrue);
      final health = (await aritz.readState()).health!;
      expect(health.commonPendingWriter, isNull);
      expect(health.commonBlocked, isFalse);
      for (final id in ['nora-last', 'nora-after']) {
        expect(aritz.doc.record(Collections.gifts, id), isNotNull);
      }
    });
  }

  test(
    'legacy PUT drops unpublished pending vouches and keeps remote ones',
    () async {
      for (final floor in [1, 2]) {
        worker = MigrationTestWorker();
        nora = MigrationTestPhone(family.nora, registry, common);
        await start(floor: floor, withWeb: false);
        final change = await changePerson(
          registry: registry,
          view: await nora.view(),
          myKeys: nora.keys,
          personId: 'leo',
        );
        final pending = change.registry.records.singleWhere(
          (record) => record.deviceId == nora.node && record.seq == 2,
        );
        final localVouch = await Vouch.create(
          keys: nora.keys,
          voucher: pending,
          record: change.registry.recordByDigest(
            (await leo.view()).self.recordDigest,
          )!,
        );
        final remoteVouch = await Vouch.create(
          keys: nora.keys,
          voucher: pending,
          record: change.registry.recordByDigest(
            (await aritz.view()).self.recordDigest,
          )!,
        );
        final otherRecord = await DeviceRecord.create(
          keys: leo.keys,
          listId: _Legacy.listId,
          deviceId: leo.node,
          personId: 'leo',
          seq: 2,
        );
        nora.reg = await change.registry.withDeclarations(
          records: [otherRecord],
          vouches: [localVouch],
        );
        worker.registry = (await change.registry.withVouch(remoteVouch))
            .toJson();

        expect((await nora.view()).selfApproved, isFalse);
        expect((await nora.engine(worker).sync()).uploaded, isTrue);
        final published = await DeviceRegistry.fromJsonVerified(
          worker.registry,
          anchor: (await aritz.view()).anchor,
        );
        expect(published.recordByDigest(otherRecord.digest), isNotNull);
        expect(
          published.vouches
              .where((v) => v.byRecord == pending.digest)
              .map((v) => v.recordDigest),
          [remoteVouch.recordDigest],
        );
      }
    },
  );

  test(
    'RG 4 retries a stale record update over a concurrent common write',
    () async {
      await start(floor: 4, withWeb: false);
      worker.mode = 0;
      worker.common = await SurpriseMigration.sealSimple(
        aritz,
        common,
        revision: worker.version,
      );
      for (final phone in [aritz, nora]) {
        phone.formatFloor = 4;
        await SurpriseMigration.accept(phone);
        await phone.engine(worker).sync();
      }
      nora.reg = (await changePerson(
        registry: nora.reg,
        view: await common4View(nora),
        myKeys: nora.keys,
        personId: 'leo',
      )).registry;
      final record = (await common4View(nora)).self.recordDigest;
      final writesBeforeUpdate = worker.fullWrites;
      late Uint8List concurrentlyWritten;
      worker.beforePut = (_) async {
        aritz.addGift('concurrent-gift', 'leo', 'Libro');
        await aritz.engine(worker).sync();
        concurrentlyWritten = worker.common!;
      };
      await nora.engine(worker).sync();
      expect(worker.staleWrites, 1);
      expect(worker.fullWrites, writesBeforeUpdate + 2);
      expect(worker.common, concurrentlyWritten);
      await aritz.engine(worker).sync();
      final observed = await common4View(aritz);
      expect(observed.member(nora.node)?.recordDigest, record);
      expect(observed.pending, isEmpty);
      expect(aritz.doc.record(Collections.gifts, 'concurrent-gift'), isNotNull);
    },
  );

  test('a large three-phone family bounds the journal across cut retries', () async {
    final webId = family.web.phone.id;
    final mobiles = await DeviceRegistry.empty(_Legacy.listId).withDeclarations(
      records: registry.records.where((r) => r.deviceId != webId),
      vouches: registry.vouches.where(
        (v) => v.deviceId != webId && v.by != webId,
      ),
      revocations: registry.revocations,
    );
    final phones = [aritz, leo, nora];
    for (final phone in phones) {
      phone.reg = mobiles;
    }
    await start(branches: true, withWeb: false);
    worker.registry = mobiles.toJson();
    var before = common;
    final longNote = 'a' * 2600;
    for (var index = 0; index < 96; index++) {
      before = before.set(aritz.clock, Collections.gifts, 'gift-$index', {
        'recipientId': 'aritz',
        'title': 'Libro',
        'note': longNote,
        'status': 'idea',
        'year': 2026,
      });
    }
    expect(utf8.encode(before.canonicalJson()).length, greaterThan(250000));
    var overflow = FamilyDoc(
      listId: _Legacy.listId,
      collections: {
        Collections.gifts: {
          for (final gift in family.aritz.overflowNora) gift.id: gift,
        },
      },
    );
    final ids = [_Legacy.overflowGiftId, 'overflow-book', 'overflow-puzzle'];
    for (final id in ids.skip(1)) {
      overflow = overflow.set(leo.clock, Collections.gifts, id, {
        'recipientId': 'nora',
        'title': 'Nora',
        'status': 'idea',
        'surprise': true,
        'year': 2026,
      });
      before = before
          .set(leo.clock, Collections.gifts, id, {'recipientId': 'nora'})
          .delete(leo.clock, Collections.gifts, id);
    }
    leo.overflow['nora'] = overflow;
    for (final phone in phones) {
      phone.doc = before;
    }
    worker.common = await sealFamilyDoc(
      doc: before,
      listId: _Legacy.listId,
      fromNode: leo.node,
      at: '',
      key: leo.familyKey,
    );
    await acceptAll();

    final cutSizes = <int>[];
    worker.beforeCut = (_) async {
      final finalizer = phones.firstWhere(
        (p) => p.identity.deviceId == worker.cutWriter,
      );
      cutSizes.add(finalizer.migrationJournalBytes);
      worker.staleCut = cutSizes.length <= 3;
    };
    final journalSizes = <List<int>>[];
    for (var cycle = 0; cycle < 6; cycle++) {
      for (final phone in phones) {
        await phone.engine(worker).sync();
      }
      journalSizes.add([
        for (final phone in phones) phone.migrationJournalBytes,
      ]);
    }
    printOnFailure(
      'Migration journal JSON bytes per cycle: $journalSizes; cuts: $cutSizes',
    );
    expect(worker.floor, 4);
    expect(cutSizes, hasLength(4));
    expect(cutSizes.last, lessThan(cutSizes.first + 4096));
    expect(cutSizes.reduce((a, b) => a > b ? a : b), lessThan(2 * 1024 * 1024));
    expect(journalSizes.last, journalSizes[journalSizes.length - 2]);
    for (final phone in phones) {
      for (final id in ids) {
        expect(phone.doc.record(Collections.surprises, id)?.isDeleted, false);
      }
      for (final id in [_Legacy.aritzPlanId, _Legacy.leoPlanId]) {
        expect(
          phone.doc.record(Collections.wishPlans, id)?['sourceWishId'],
          _Legacy.doubleWishId,
        );
      }
    }
  });

  test(
    'controller sends late overflow on the next version event after rejection',
    () async {
      final watching = _WatchingWorker();
      worker = watching;
      addTearDown(watching.events.close);
      await start();
      await acceptAll();
      await converge();
      expect(worker.floor, 4);

      final (phone, local) = await appPhone(withController: true);
      final store = phone.container.read(familyStoreProvider);
      final id = _Legacy.overflowGiftId;
      final record = family.aritz.overflowNora.singleWhere(
        (record) => record.id == id,
      );
      final longNote = 'a' * 2600;
      final queued = FamilyDoc(
        listId: _Legacy.listId,
        collections: {
          Collections.gifts: {id: record},
        },
      ).set(leo.clock, Collections.gifts, id, {'note': longNote});
      await store.saveOverflow(
        'nora',
        queued.recordsIn(Collections.gifts).toList(),
      );
      worker.rejectFull = true;
      final controller = phone.container.read(syncControllerProvider.notifier);
      await eventually(() => watching.events.hasListener);
      await controller.acceptSurpriseMigrationNotice();
      // The sync after accepting no longer blocks the notice.
      await controller.waitForCurrentSync();
      expect((await store.readOverflow('nora')).single['note'], longNote);
      expect(worker.fullWrites, 0);
      expect(
        (await local.readMigrationJournal()).attempts.values.single.kind,
        MigrationAttemptKind.fullWrite,
      );

      worker.rejectFull = false;
      watching.events.add(SyncVersionEvent(++worker.version));
      await eventually(() async => (await store.readOverflow('nora')).isEmpty);
      expect(worker.fullWrites, 1);

      final published = await openCommonEnvelopeV4Simple(
        worker.common!,
        familyKey: nora.familyKey,
        expectedListId: _Legacy.listId,
        expectedSyncId: _Legacy.syncId,
        purpose: FamilyDocPurpose.sync,
      );
      expect(
        published.doc.record(Collections.surprises, id)?['note'],
        longNote,
      );
      expect(published.doc.record(Collections.gifts, id)?.isDeleted, isTrue);
      final visible = await nora.migrationPersonView(published.doc);
      expect(visible.doc.record(Collections.surprises, id), isNull);
    },
  );

  test(
    'accepting the notice saves locally while a sync request never responds',
    () async {
      final blocked = _NeverRespondingWorker();
      worker = blocked;
      await start();
      final (phone, local) = await appPhone(withController: true);
      final controller = phone.container.read(syncControllerProvider.notifier);

      unawaited(controller.syncNow());
      await blocked.requestStarted.future.timeout(_hangLimit);
      await controller.acceptSurpriseMigrationNotice().timeout(_hangLimit);

      expect(
        SurpriseMigration.accepted(local, await local.readMigrationJournal()),
        isTrue,
      );
    },
  );

  test(
    'late overflow retries a 429 after the cut without a version event',
    () async {
      final watching = _WatchingWorker();
      worker = watching;
      addTearDown(watching.events.close);
      await start();
      await acceptAll();
      await converge();
      expect(worker.floor, 4);

      final (phone, local) = await appPhone(
        withController: true,
        timing: const SyncTiming(
          debounce: Duration(hours: 1),
          backoff: [Duration(milliseconds: 200)],
        ),
      );
      final store = phone.container.read(familyStoreProvider);
      final record = family.aritz.overflowNora.single;
      final queued = FamilyDoc(
        listId: _Legacy.listId,
        collections: {
          Collections.gifts: {record.id: record},
        },
      ).set(leo.clock, Collections.gifts, record.id, {'note': 'a' * 2600});
      await store.saveOverflow('nora', [
        queued.record(Collections.gifts, record.id)!,
      ]);
      var rateLimited = false;
      final retryStarted = Completer<void>();
      final finishRetry = Completer<void>();
      addTearDown(() {
        if (!finishRetry.isCompleted) finishRetry.complete();
      });
      worker.beforePut = (_) async {
        expect(await store.readCommonFormatFloor(), 4);
        expect(await store.readOverflow('nora'), hasLength(1));
        expect(
          (await local.readMigrationJournal()).attempts.values,
          isNotEmpty,
        );
        rateLimited = true;
        worker.beforePut = (_) async {
          retryStarted.complete();
          await finishRetry.future;
        };
        throw const SyncTransportException(
          SyncFailure.rateLimited,
          'rate_limited',
          retryAfter: Duration(milliseconds: 200),
        );
      };
      final controller = phone.container.read(syncControllerProvider.notifier);
      await eventually(() => watching.events.hasListener);
      await controller.acceptSurpriseMigrationNotice();
      // The sync after accepting no longer blocks the notice.
      await controller.waitForCurrentSync();
      expect(rateLimited, isTrue);
      final pending = (await phone.container.read(
        pendingProtectedGiftsProvider.future,
      )).gifts;
      expect(pending.single.gift.id, record.id);
      expect(pending.single.reason, ProtectedPersonReason.pendingShare);
      await retryStarted.future.timeout(_hangLimit);
      expect(await store.readOverflow('nora'), hasLength(1));
      finishRetry.complete();
      await eventually(() async => (await store.readOverflow('nora')).isEmpty);
      await controller.waitForCurrentSync();
      expect(
        (await phone.container.read(pendingProtectedGiftsProvider.future))
            .gifts,
        isEmpty,
      );
      expect(worker.fullWrites, 1);
      final confirmed = await openCommonEnvelopeV4Simple(
        worker.common!,
        familyKey: nora.familyKey,
        expectedListId: _Legacy.listId,
        expectedSyncId: _Legacy.syncId,
        purpose: FamilyDocPurpose.sync,
      );
      expect(
        confirmed.doc.record(Collections.surprises, record.id)?['note'],
        'a' * 2600,
      );
    },
  );

  testWidgets('the pending sheet shows local storage until RG 4 confirms it', (
    tester,
  ) async {
    final (phone, local, original) = (await tester.runAsync(() async {
      final (phone, local) = await appPhone();
      final store = phone.container.read(familyStoreProvider);
      await phone.container
          .read(deviceKeysStoreProvider)
          .saveKeyring(_Legacy.listId, family.leo.surpriseKeys);
      final record = family.aritz.overflowNora.single;
      await store.saveOverflow('nora', [record]);
      final before = (await phone.container.read(
        pendingProtectedGiftsProvider.future,
      )).gifts;
      expect(before.map((gift) => gift.gift.id), contains(record.id));
      await local.raiseCommonFormatFloor(4);
      expect(
        (await phone.container.read(pendingProtectedGiftsProvider.future))
            .gifts
            .single
            .reason,
        ProtectedPersonReason.pendingShare,
      );
      return (
        phone,
        local,
        (await store.readLegacyMigrationScopes())['nora']!.overflow!,
      );
    }))!;
    await tester.pumpWidget(
      screenApp(phone.container, const Scaffold(body: PendingGiftsSheet())),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('Guardado en el móvil, pendiente de compartir.'),
      findsOneWidget,
    );
    expect(find.text('Todo guardado'), findsNothing);

    await tester.runAsync(() async {
      await local.clearConfirmedMigrationOverflow('nora', original);
      expect(
        (await phone.container.read(pendingProtectedGiftsProvider.future))
            .gifts,
        isEmpty,
      );
    });
    await tester.pumpAndSettle();
    expect(find.text('Todo guardado'), findsOneWidget);
  });

  testWidgets('the pending sheet finishes identically with a hidden surprise', (
    tester,
  ) async {
    final (phone, local) = (await tester.runAsync(() => appPhone(floor: 4)))!;
    final container = phone.container;
    final store = container.read(familyStoreProvider);
    final visible = family.aritz.overflowNora.single;
    const hiddenTitle = 'Sorpresa para Leo';
    final hidden = FamilyDoc.empty(_Legacy.listId)
        .set(leo.clock, Collections.gifts, 'own-pending', {
          ...Gift.fromRecord(visible)!.toFields(),
          'recipientId': 'leo',
          'title': hiddenTitle,
        })
        .record(Collections.gifts, 'own-pending')!;
    await tester.pumpWidget(
      screenApp(container, const Scaffold(body: PendingGiftsSheet())),
    );

    final sheet = find.byType(PendingGiftsSheet);
    final sheetText = find.descendant(of: sheet, matching: find.byType(Text));
    final finalViews = <(Size, List<String?>)>[];
    for (final withHidden in [false, true]) {
      final (original, before) = await driveAsync(tester, () async {
        await store.saveOverflow('nora', [visible]);
        if (withHidden) await store.saveOverflow('leo', [hidden]);
        container.invalidate(pendingProtectedGiftsProvider);
        return (
          (await store.readLegacyMigrationScopes())['nora']!.overflow!,
          await container.read(pendingProtectedGiftsProvider.future),
        );
      });
      expect(before.gifts.map((p) => p.gift.id), [visible.id]);
      await tester.pumpAndSettle();
      expect(find.text(visible['title']! as String), findsOneWidget);
      expect(find.text(hiddenTitle), findsNothing);
      expect(find.text('Todo guardado'), findsNothing);

      final (after, retained) = await driveAsync(tester, () async {
        await local.clearConfirmedMigrationOverflow('nora', original);
        return (
          await container.read(pendingProtectedGiftsProvider.future),
          await store.readOverflow('leo'),
        );
      });
      expect(after.gifts, isEmpty);
      expect(retained, hasLength(withHidden ? 1 : 0));
      await tester.pumpAndSettle();
      finalViews.add((
        tester.getSize(sheet),
        tester.widgetList<Text>(sheetText).map((text) => text.data).toList(),
      ));
    }
    expect(finalViews.first.$2, contains('Todo guardado'));
    expect(finalViews.last.$1, finalViews.first.$1);
    expect(finalViews.last.$2, finalViews.first.$2);
  });

  testWidgets('RG 4 pending titles and counts obey surprise visibility', (
    tester,
  ) async {
    final phone = (await tester.runAsync(() async {
      final record = family.aritz.overflowNora.single;
      const conflicted = 'conflicted-pending';
      final initial = common
          .set(leo.clock, Collections.gifts, conflicted, {
            ...Gift.fromRecord(record)!.toFields(),
            'recipientId': 'leo',
            'title': 'Regalo en conflicto',
          })
          .set(leo.clock, Collections.surprises, conflicted, {
            ...Gift.fromRecord(record)!.toFields(),
            'recipientId': 'nora',
            'title': 'Regalo en conflicto',
          });
      expect(initial.hasGiftRecipientConflict(conflicted), isTrue);
      final (phone, _) = await appPhone(floor: 4, initial: initial);
      final store = phone.container.read(familyStoreProvider);
      final overflow = FamilyDoc.empty(_Legacy.listId)
          .set(leo.clock, Collections.gifts, conflicted, {
            ...Gift.fromRecord(record)!.toFields(),
            'title': 'Copia en conflicto',
          })
          .set(leo.clock, Collections.gifts, 'visible-pending', {
            ...Gift.fromRecord(record)!.toFields(),
            'title': 'Copia visible',
          })
          .set(leo.clock, Collections.gifts, 'own-pending', {
            ...Gift.fromRecord(record)!.toFields(),
            'recipientId': 'leo',
            'title': 'Copia propia',
          });
      await store.saveOverflow('nora', [
        overflow.record(Collections.gifts, conflicted)!,
        overflow.record(Collections.gifts, 'visible-pending')!,
      ]);
      await store.saveOverflow('leo', [
        overflow.record(Collections.gifts, 'own-pending')!,
      ]);
      final view = await phone.container
          .read(familyControllerProvider.notifier)
          .currentPersonView();
      expect(view!.giftRecord(conflicted), isNull);
      final pending = await phone.container.read(
        pendingProtectedGiftsProvider.future,
      );
      expect(pending.gifts.map((p) => p.gift.id), ['visible-pending']);
      return phone;
    }))!;
    await tester.pumpWidget(
      screenApp(
        phone.container,
        const Scaffold(
          body: Column(
            children: [
              PendingGiftsNotice(),
              Expanded(child: PendingGiftsSheet()),
            ],
          ),
        ),
      ),
    );
    await driveAsync(
      tester,
      () => phone.container.read(pendingProtectedGiftsProvider.future),
    );
    await tester.pumpAndSettle();
    expect(find.text('Copia visible'), findsOneWidget);
    expect(find.text('1 regalo pendiente de compartir'), findsOneWidget);
    expect(find.text('Copia en conflicto'), findsNothing);
    expect(find.text('Copia propia'), findsNothing);
  });

  testWidgets(
    'an open pending sheet keeps its gifts through an RG 4 record update',
    (tester) async {
      final (phone, store, record, updatedRegistry) = (await tester.runAsync(
        () async {
          final (phone, _) = await appPhone(floor: 4);
          final store = phone.container.read(familyStoreProvider);
          final record = family.aritz.overflowNora.single;
          await store.saveOverflow('nora', [record]);
          expect(
            (await phone.container.read(pendingProtectedGiftsProvider.future))
                .gifts,
            hasLength(1),
          );
          final updated = await changePerson(
            registry: registry,
            view: await common4View(leo),
            myKeys: leo.keys,
            personId: 'aritz',
          );
          return (phone, store, record, updated.registry);
        },
      ))!;
      await tester.pumpWidget(
        screenApp(
          phone.container,
          const Scaffold(
            body: Column(
              children: [
                PendingGiftsNotice(),
                Expanded(child: PendingGiftsSheet()),
              ],
            ),
          ),
        ),
      );
      await driveAsync(
        tester,
        () => phone.container.read(pendingProtectedGiftsProvider.future),
      );
      await tester.pumpAndSettle();
      final title = find.text(record['title']! as String);
      final count = find.text('1 regalo pendiente de compartir');
      final awaitingApproval = find.text('Esperando aprobación de otro móvil');
      final done = find.text('Todo guardado');
      expect(title, findsOneWidget);
      expect(count, findsOneWidget);
      expect(done, findsNothing);

      Future<PendingProtectedGiftsRead> readAfterRegistry(
        DeviceRegistry next,
      ) async {
        await store.saveRegistry(next);
        phone.container.invalidate(localRegistryReadProvider);
        return phone.container.read(pendingProtectedGiftsProvider.future);
      }

      final pending = await driveAsync(
        tester,
        () => readAfterRegistry(updatedRegistry),
      );
      expect(pending.awaitingApproval, isFalse);
      expect(pending.gifts, hasLength(1));
      expect(
        await driveAsync(tester, () => store.readOverflow('nora')),
        hasLength(1),
      );
      await tester.pumpAndSettle();
      expect(awaitingApproval, findsNothing);
      expect(title, findsOneWidget);
      expect(count, findsOneWidget);
      expect(done, findsNothing);

      final confirmed = await driveAsync(tester, () async {
        await store.replaceOverflow('nora', const []);
        return readAfterRegistry(updatedRegistry);
      });
      expect(confirmed.confirmedEmpty(null), isTrue);
      await tester.pumpAndSettle();
      expect(awaitingApproval, findsNothing);
      expect(done, findsOneWidget);
    },
  );

  for (final sameVersion in [false, true]) {
    test('late overflow can use space held by an RG 4 attempt with '
        '${sameVersion ? 'the same' : 'an older'} ETag', () async {
      await start();
      await acceptAll();
      await converge();
      expect(worker.floor, 4);
      final engine = leo.engine(worker);
      await engine.sync();

      const mib = 1024 * 1024;
      final other = (sourceId: 'a' * 64, revision: 1, sha256: 'b' * 64);
      final stale = migrationWireBytes(
        V2SnapshotUpload(
          common: worker.common!,
          registry: {...worker.registry, 'padding': 'x' * (2 * mib)},
          keyPackages: worker.packages,
          slots: const [],
        ),
      );
      await leo.updateMigrationJournal((journal) {
        journal.retainEncodedOriginal(
          other,
          Uint8List(journal.remainingPendingBytes - stale.length - mib ~/ 2),
        );
        journal.prepareAttempt(
          SurpriseMigrationAttempt.encoded(
            id: 'stale',
            kind: MigrationAttemptKind.fullWrite,
            version: worker.version - (sameVersion ? 0 : 1),
            bytes: stale,
            sources: const {},
          ),
        );
        expect(journal.remainingPendingBytes, closeTo(mib ~/ 2, 4096));
      });
      final record = family.aritz.overflowNora.single;
      final note = 'x' * mib;
      leo.overflow['nora'] = FamilyDoc(
        listId: _Legacy.listId,
        collections: {
          Collections.gifts: {record.id: record},
        },
      ).set(leo.clock, Collections.gifts, record.id, {'note': note});

      final result = await engine.sync();
      expect(result.remoteConfirmed, isTrue);
      expect(worker.fullWrites, 1);
      expect(leo.doc.record(Collections.surprises, record.id)?['note'], note);
      expect(leo.overflow, isEmpty);
      final journal = await leo.readMigrationJournal();
      expect(
        journal.attempts.values.where(
          (a) => a.kind == MigrationAttemptKind.fullWrite,
        ),
        isEmpty,
      );
      expect(journal.hasOriginal(other), isTrue);
    });
  }

  test('new edits replace covered rejected writes at the same ETag', () async {
    await start();
    await acceptAll();
    await converge();
    expect(worker.floor, 4);
    final engine = leo.engine(worker);
    await engine.sync();
    final version = worker.version;
    final record = family.aritz.overflowNora.single;
    var pending = FamilyDoc(
      listId: _Legacy.listId,
      collections: {
        Collections.gifts: {record.id: record},
      },
    );
    worker.rejectFull = true;
    final originals = <MigrationSourceKey>{};
    for (final note in ['a' * 2600, 'b' * 2600, 'c' * 2600]) {
      pending = pending.set(leo.clock, Collections.gifts, record.id, {
        'note': note,
      });
      leo.overflow['nora'] = pending;
      await engine.sync();
      final journal = await leo.readMigrationJournal();
      final attempt = journal.attempts.values.singleWhere(
        (a) => a.kind == MigrationAttemptKind.fullWrite,
      );
      expect(attempt.version, version);
      originals.addAll(attempt.sources.keys);
      expect(journal.originals.keys, containsAll(originals));
    }
    expect(originals.length, greaterThan(1));
    expect(worker.version, version);
    worker.rejectFull = false;
    expect((await engine.sync()).remoteConfirmed, isTrue);
    expect(worker.fullWrites, 1);
    expect(leo.overflow, isEmpty);
    expect(
      (await leo.readMigrationJournal()).attempts.values.where(
        (a) => a.kind == MigrationAttemptKind.fullWrite,
      ),
      isEmpty,
    );
  });

  test(
    'an unreadable local source keeps the family on the legacy format',
    () async {
      await start(branches: true);
      await acceptAll();
      leo.unreadableMigrationScopes = true;
      for (var cycle = 0; cycle < 3; cycle++) {
        await aritz.engine(worker).sync();
        await nora.engine(worker).sync();
        final outcome = await leo.engine(worker).sync();
        expect(outcome.migrationStatus, SurpriseMigrationStatus.waiting);
        expect(worker.floor, 1);
        expect(worker.cutWrites, 0);
      }
      expect(worker.inventories[leo.identity.deviceId], isNull);
      leo.unreadableMigrationScopes = false;
      await converge();
      expect(worker.floor, 4);
    },
  );

  test(
    'a new RG 4 generation requires acceptance and creates at floor 4',
    () async {
      aritz.formatFloor = 4;
      final engine = aritz.engine(worker);
      await expectLater(
        engine.ensureCreated(),
        throwsA(isA<SurpriseMigrationNoticeRequired>()),
      );
      expect(worker.creates, 0);
      await SurpriseMigration.accept(aritz);
      await engine.ensureCreated();
      expect(worker.floor, 4);
      expect(worker.mode, 0);
      expect(await aritz.commonKeyMode(), CommonKeyMode.simple);
      expect(worker.fullReads, greaterThan(0));
      expect((await engine.sync()).remoteConfirmed, isTrue);
    },
  );

  test('creation checks the compact JSON and the bytes sent over HTTP', () {
    final overCompact = migrationWireBytes(
      V2SnapshotUpload(
        common: Uint8List(200 * 1024),
        registry: const {},
        keyPackages: const [],
      ),
      deviceId: 'aritz-phone',
    );
    expect(overCompact.length, lessThan(kV2MaxCreateBodyBytes));
    final overHttp = utf8.encode('{}${' ' * kV2MaxCreateBodyBytes}');
    final tooLarge = throwsA(
      isA<SyncTransportException>().having(
        (error) => error.failure,
        'failure',
        SyncFailure.tooLarge,
      ),
    );
    expect(() => checkFullCreateSize(overCompact), tooLarge);
    expect(() => checkFullCreateSize(overHttp), tooLarge);
  });

  test(
    'an RG 4 epoch generation keeps its mode and rejects recreation',
    () async {
      final (phone, _) = await appPhone(floor: kCommonEnvelopeV4Version);
      final store = phone.container.read(familyStoreProvider);
      await store.saveCommonKeyMode(CommonKeyMode.epoch);
      final generations = phone.container.read(generationStoreProvider);
      await generations.startLocalGeneration();
      final target = await generations.open(
        (await generations.activeSyncId())!,
      );
      final saved = (await target.family.load())!;
      final local = StoredSyncV2Local(
        store: target.family,
        deviceKeys: target.deviceKeys,
        identity: (await target.family.readSyncV2())!,
        keys: (await target.deviceKeys.read())!,
        familyKey: saved.key,
      );
      await SurpriseMigration.accept(local);

      await expectLater(
        SyncV2Engine(transport: worker, local: local).ensureCreated(),
        throwsA(isA<V2EpochCreationUnsupported>()),
      );
      expect(worker.creates, 0);
      expect(await local.commonKeyMode(), CommonKeyMode.epoch);
      expect(await local.commonFormatFloor(), kCommonEnvelopeV4Version);
      expect((await local.readState()).createSent, isFalse);
      expect(await local.readRecoveryBootstrap(), isNull);
      expect((await local.common()).sameContents(saved.doc), isTrue);
    },
  );

  for (final floor in [1, 2]) {
    test('$floor -> 4 enables the ShareService file channel', () async {
      await start(floor: floor);
      await acceptAll();
      await converge();
      final (phone, local) = await appPhone(floor: floor);
      final store = phone.container.read(familyStoreProvider);
      expect(await store.readCommonKeyMode(), isNull);
      await appEngine(phone, local).sync();
      expect(await store.readCommonFormatFloor(), 4);
      expect(
        await store.readCommonKeyMode(),
        floor == 1 ? CommonKeyMode.simple : CommonKeyMode.epoch,
      );
      expect(await local.commonKeyMode(), await store.readCommonKeyMode());
      final share = phone.container.read(shareServiceProvider);
      final bytes = await share.buildEnvelope();
      expect(bytes.take(3), floor == 1 ? [0x52, 0x47, 3] : [0x52, 0x58, 2]);
      await share.importEnvelopeBytes(bytes);
    });

    test('$floor -> 4 reopens the complete family common', () async {
      await start(floor: floor, branches: true);
      await acceptAll();
      await converge();
      expect(worker.floor, 4);
      expect(worker.mode, floor == 1 ? 0 : 1);
      expect(worker.fullReads, greaterThan(0));
      expect(worker.cutWrites, 1);
      for (final phone in [aritz, leo, nora]) {
        await phone.engine(worker).sync();
        expect(phone.formatFloor, 4);
        expect(
          phone.doc.record(Collections.surprises, _Legacy.leoBranchGiftId),
          isNotNull,
        );
      }
      expect(worker.requestAssignments, contains(leo.identity.deviceId));
      expect(
        worker.answers.values.any(
          (e) => e.header.from == leo.identity.deviceId,
        ),
        isTrue,
      );
    });
  }

  test(
    'RG 4 installation recomputes when a queued budget edit lands',
    () async {
      await start();
      await acceptAll();
      await converge();
      final files = _MigrationFiles();
      final (phone, local) = await appPhone(
        files: files,
        initial: common.set(
          HlcClock(node: leo.node),
          Collections.occasions,
          'occasion',
          {Occasion.budgetField: 100},
        ),
      );
      final controller = phone.container.read(
        familyControllerProvider.notifier,
      );
      await SurpriseMigration.accept(local);
      files.onReadJournal = () => controller.setOccasionBudget('occasion', 250);
      final result = await appEngine(phone, local).sync();
      expect(result.remoteConfirmed, isTrue);
      final persisted =
          (await phone.container.read(familyStoreProvider).load())!.doc;
      expect(
        persisted.record(
          Collections.occasions,
          'occasion',
        )?[Occasion.budgetField],
        250,
      );
      final published = await openCommonEnvelopeV4Simple(
        worker.common!,
        expectedListId: _Legacy.listId,
        expectedSyncId: _Legacy.syncId,
        familyKey: local.familyKey,
        purpose: FamilyDocPurpose.sync,
      );
      expect(
        published.doc.record(
          Collections.occasions,
          'occasion',
        )?[Occasion.budgetField],
        250,
      );
    },
  );

  group('RG 4 scheduled upload', () {
    const debounce = Duration(milliseconds: 100);
    late _WatchingWorker watching;
    late _GapLock lock;
    late FakePhone phone;
    late AppSyncV2Local local;
    late SyncController controller;

    // Leaves the phone synced and with no upload scheduled.
    Future<void> settle({
      SyncTiming timing = const SyncTiming(debounce: debounce),
      MemoryFileStore? files,
      MemorySecretStore? secrets,
    }) async {
      watching = _WatchingWorker();
      worker = watching;
      addTearDown(watching.events.close);
      await start();
      await acceptAll();
      await converge();
      expect(worker.floor, 4);
      lock = _GapLock();
      (phone, local) = await appPhone(
        withController: true,
        timing: timing,
        lock: lock,
        files: files,
        secrets: secrets,
        initial: common.set(
          HlcClock(node: leo.node),
          Collections.occasions,
          'occasion',
          {Occasion.budgetField: 50},
        ),
      );
      await phone.container.read(familyStoreProvider).enableRemoteSync();
      controller = phone.container.read(syncControllerProvider.notifier);
      await controller.acceptSurpriseMigrationNotice();
      await controller.syncNow();
      await eventually(() => watching.events.hasListener);
      await Future<void>.delayed(debounce * 3);
      await controller.waitForCurrentSync();
    }

    int reads() => worker.snapshotReads + worker.unchangedReads;

    Future<void> budget(int cents) => phone.container
        .read(familyControllerProvider.notifier)
        .setOccasionBudget('occasion', cents);

    Future<Object?> publishedBudget() async => (await openCommonEnvelopeV4Simple(
      worker.common!,
      expectedListId: _Legacy.listId,
      expectedSyncId: _Legacy.syncId,
      familyKey: local.familyKey,
      purpose: FamilyDocPurpose.sync,
    )).doc.record(Collections.occasions, 'occasion')?[Occasion.budgetField];

    test('a change from another phone takes one request', () async {
      await settle();
      nora.doc = nora.doc.set(nora.clock, Collections.occasions, 'occasion', {
        Occasion.budgetField: 700,
      });
      expect((await nora.engine(worker).sync()).remoteConfirmed, isTrue);
      final before = reads();
      final writes = worker.fullWrites;
      watching.events.add(SyncVersionEvent(worker.version));
      await eventually(
        () async =>
            (await local.common()).record(
              Collections.occasions,
              'occasion',
            )?[Occasion.budgetField] ==
            700,
      );
      await Future<void>.delayed(debounce * 4);
      await controller.waitForCurrentSync();
      expect(reads() - before, 1);
      expect(worker.fullWrites, writes);
    });

    test('an edit made during a round leaves with it once', () async {
      await settle();
      final uploading = Completer<void>();
      final release = Completer<void>();
      worker.beforePut = (_) async {
        uploading.complete();
        await release.future;
      };
      final writes = worker.fullWrites;
      await budget(100);
      await uploading.future;
      await budget(250);
      // The upload scheduled by the second edit comes due during the round.
      await Future<void>.delayed(debounce * 3);
      final before = reads();
      release.complete();
      await controller.waitForCurrentSync();
      expect(await publishedBudget(), 250);
      await Future<void>.delayed(debounce * 4);
      await controller.waitForCurrentSync();
      expect(worker.fullWrites - writes, 2);
      expect(reads() - before, 2);
    });

    test('an edit made as the round closes still leaves by itself', () async {
      await settle();
      final writes = worker.fullWrites;
      // One transaction prepares the round and another applies the snapshot.
      lock
        ..skip = 2
        ..beforeNext = () => budget(300);
      await controller.syncNow();
      expect(lock.beforeNext, isNull);
      await eventually(() async => await publishedBudget() == 300);
      await controller.waitForCurrentSync();
      expect(worker.fullWrites - writes, 1);
    });

    test('an edit stays scheduled when the round could not confirm it', () async {
      await settle();
      final writes = worker.fullWrites;
      // The edit gets into the snapshot of this round, and the service
      // rejects its size. Nothing else will ask for another round.
      lock
        ..skip = 1
        ..beforeNext = () => budget(400);
      worker.beforePut = (_) async => throw const SyncTransportException(
        SyncFailure.tooLarge,
        'too_large',
      );
      await controller.syncNow();
      expect(worker.beforePut, isNull);
      await eventually(() async => await publishedBudget() == 400);
      await controller.waitForCurrentSync();
      expect(worker.fullWrites - writes, 1);
    });

    test('a change beyond the document keeps its round', () async {
      final secrets = MemorySecretStore();
      // Long enough for the upload to be still waiting when the round closes,
      // as in the app.
      const wait = Duration(seconds: 1);
      await settle(
        secrets: secrets,
        timing: const SyncTiming(debounce: wait),
      );
      await Future<void>.delayed(wait * 1.5);
      await controller.waitForCurrentSync();
      int revision() => phone.container
          .read(familyControllerProvider)
          .value!
          .protectionRevision;
      final before = revision();
      final requests = reads();
      // An interrupted change of person finishes as the round closes, with
      // the same document. That round read the registry before it.
      lock
        ..skip = 2
        ..beforeNext = () async => secrets.values['family.selfPersonChange'] =
            jsonEncode({'scope': 'interrupted'});
      await controller.syncNow();
      expect(revision(), before + 1);
      await eventually(
        () => reads() - requests == 2,
        reason: 'the round of the finished change',
      );
    });

    // Reading the list and comparing it are a few microtasks apart, and an edit
    // can land between them. The sweep crosses that gap one step at a time.
    test('an edit that lands during the comparison is not dropped', () async {
      final secrets = _HookedSecrets();
      final files = _HookedFiles();
      await settle(secrets: secrets, files: files);
      Future<void> steps(int count) async {
        for (var i = 0; i < count; i++) {
          await Future<void>.value();
        }
      }

      final order = <String>[];
      phone.container.listen(familyControllerProvider, (previous, next) {
        if (!identical(previous?.value?.doc, next.value?.doc)) {
          order.add('edit');
        }
      });
      final landed = <bool>[];
      for (var step = _sweepFrom; step < _sweepTo; step++) {
        final cents = 1000 + step;
        order.clear();
        late Future<void> saving;
        lock
          ..skip = 2
          ..beforeNext = () async {
            secrets.onRead = (key) async {
              if (!key.contains('recoveryActivation')) return;
              secrets.onRead = null;
              final writing = Completer<void>();
              final release = Completer<void>();
              files.beforeWrite = () {
                writing.complete();
                return release.future;
              };
              saving = budget(cents);
              await writing.future;
              unawaited(steps(step).then((_) => release.complete()));
              await steps(_sweepLead);
              secrets.onRead = (key) async {
                if (key.contains('commonFormatFloor')) return;
                secrets.onRead = null;
                order.add('closing');
              };
            };
          };
        await controller.syncNow();
        await saving;
        secrets.onRead = null;
        landed.add(order.first == 'edit');
        await eventually(
          () async => await publishedBudget() == cents,
          reason: 'the edit of step $step',
        );
        await controller.waitForCurrentSync();
      }
      expect(landed.first, isTrue, reason: 'the sweep starts before the gap');
      expect(landed.last, isFalse, reason: 'the sweep ends after the gap');
    });

    for (final every in [Duration.zero, const Duration(days: 1)]) {
      test('an edit on its own leaves early and quick ones leave together, '
          'again after $every', () async {
        const first = Duration(seconds: 600);
        const later = Duration(seconds: 2000);
        final timers = <(Duration, _MigrationPollTimer)>[];
        await runZoned(
          () async {
            await settle(
              timing: SyncTiming(
                debounce: later,
                firstDebounce: first,
                firstDebounceEvery: every,
              ),
            );
            Iterable<(Duration, _MigrationPollTimer)> scheduled() =>
                timers.where((timer) => timer.$2.isActive);
            // Accepting the notice and the first round are not edits.
            expect(scheduled(), isEmpty);
            final writes = worker.fullWrites;

            await budget(100);
            expect(scheduled().single.$1, first);
            scheduled().single.$2.fire();
            await controller.waitForCurrentSync();
            expect(await publishedBudget(), 100);
            expect(worker.fullWrites - writes, 1);

            await budget(200);
            expect(
              scheduled().single.$1,
              every == Duration.zero ? first : later,
            );
            await budget(300);
            expect(scheduled().single.$1, later);
            await budget(400);
            expect(scheduled().single.$1, later);
            scheduled().single.$2.fire();
            await controller.waitForCurrentSync();
            expect(await publishedBudget(), 400);
            expect(worker.fullWrites - writes, 2);
            expect(scheduled(), isEmpty);
          },
          zoneSpecification: ZoneSpecification(
            createTimer: (_, parent, zone, delay, callback) {
              if (delay != first && delay != later) {
                return parent.createTimer(zone, delay, callback);
              }
              final timer = _MigrationPollTimer(callback);
              timers.add((delay, timer));
              return timer;
            },
          ),
        );
      });
    }
  });

  for (final lost in [false, true]) {
    test('an RG 4 upload in flight does not hold back an edit '
        '${lost ? 'and a restart sends it after a lost response' : 'and the same round sends it'}', () async {
      await start();
      await acceptAll();
      await converge();
      expect(worker.floor, 4);
      final files = MemoryFileStore();
      final secrets = MemorySecretStore();
      final (phone, local) = await appPhone(files: files, secrets: secrets);
      await SurpriseMigration.accept(local);
      await appEngine(phone, local).sync();

      Gift gift(String id) => Gift(
        id: id,
        recipientId: 'nora',
        title: id,
        status: GiftStatus.idea,
        rawStatus: 'idea',
        surprise: false,
        year: 2026,
      );
      final controller = phone.container.read(
        familyControllerProvider.notifier,
      );
      expect(await controller.upsertGift(gift('before')), isTrue);
      final uploading = Completer<void>();
      final release = Completer<void>();
      worker.beforePut = (_) async {
        uploading.complete();
        await release.future;
        if (lost) {
          throw const SyncTransportException(SyncFailure.unauthorized, 'lost');
        }
      };
      final round = appEngine(phone, local).sync();
      final outcome = lost
          ? expectLater(round, throwsA(isA<SyncTransportException>()))
          : round;
      await uploading.future;
      expect(
        await controller
            .upsertGift(gift('during'))
            .timeout(_hangLimit),
        isTrue,
        reason: 'the edit finishes while the request is still open',
      );
      // Already on disk: closing the app here cannot lose it.
      Iterable<Object?> titles(FamilyDoc doc) => [
        for (final collection in [Collections.gifts, Collections.surprises])
          ...doc.recordsIn(collection).map((r) => r['title']),
      ];
      expect(
        titles((await phone.container.read(familyStoreProvider).load())!.doc),
        containsAll(['before', 'during']),
      );
      release.complete();
      await outcome;
      if (lost) {
        final (reopened, again) = await appPhone(
          files: files,
          secrets: secrets,
          initial: (await phone.container.read(familyStoreProvider).load())!
              .doc,
        );
        final result = await appEngine(reopened, again).sync();
        expect(result.remoteConfirmed, isTrue);
      } else {
        expect((await round).remoteConfirmed, isTrue);
      }
      final published = await openCommonEnvelopeV4Simple(
        worker.common!,
        expectedListId: _Legacy.listId,
        expectedSyncId: _Legacy.syncId,
        familyKey: local.familyKey,
        purpose: FamilyDocPurpose.sync,
      );
      expect(titles(published.doc), containsAll(['before', 'during']));
    });
  }

  test('before RG 4 a surprise saved as the round closes leaves by itself', () async {
    final watching = _WatchingWorker();
    worker = watching;
    addTearDown(watching.events.close);
    await start(branches: true, withWeb: false);
    final lock = _GapLock();
    final (phone, local) = await appPhone(
      withController: true,
      timing: const SyncTiming(debounce: Duration(milliseconds: 100)),
      lock: lock,
    );
    await phone.container.read(familyStoreProvider).enableRemoteSync();
    final controller = phone.container.read(syncControllerProvider.notifier);
    for (var i = 0; i < 3; i++) {
      await controller.syncNow();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await controller.waitForCurrentSync();
    }
    final idle = lock.runs;
    await controller.syncNow();
    final transactions = lock.runs - idle;
    expect(await local.commonFormatFloor(), lessThan(4));
    Map<String, int> written() => {
      for (final entry in worker.slots.entries)
        if (entry.value.$1.header.writer == leo.node) entry.key: entry.value.$2,
    };
    final slots = written();
    final family = phone.container.read(familyControllerProvider.notifier);
    int revision() => phone.container
        .read(familyControllerProvider)
        .value!
        .protectionRevision;
    final before = revision();
    lock
      ..skip = transactions - 1
      ..beforeNext = () async => expect(
        await family.upsertGift(
          Gift(
            id: 'late-surprise',
            recipientId: 'nora',
            title: 'Libro',
            status: GiftStatus.idea,
            rawStatus: 'idea',
            surprise: false,
            year: 2026,
          ),
        ),
        isTrue,
      );
    await controller.syncNow();
    expect(lock.beforeNext, isNull);
    expect(revision(), greaterThan(before));
    expect(written(), slots, reason: 'the round had already uploaded');
    await eventually(
      () => written().entries.any((slot) => slots[slot.key] != slot.value),
      reason: 'the surprise on the server',
    );
    await controller.waitForCurrentSync();
  });

  group('RG 4 edit during an upload', () {
    late _WatchingWorker watching;
    late FakePhone phone;
    late AppSyncV2Local local;
    late SyncController controller;

    Gift gift(String title) => Gift(
      id: title,
      recipientId: 'nora',
      title: title,
      status: GiftStatus.idea,
      rawStatus: 'idea',
      surprise: false,
      year: 2026,
    );
    Future<void> save(String title) async => expect(
      await phone.container
          .read(familyControllerProvider.notifier)
          .upsertGift(gift(title)),
      isTrue,
    );
    List<Object?> titles(FamilyDoc doc) => [
      for (final collection in [Collections.gifts, Collections.surprises])
        for (final record in doc.recordsIn(collection))
          if (!record.isDeleted &&
              const {'before', 'during', 'other'}.contains(record['title']))
            record['title'],
    ];
    Future<List<Object?>> stored() async =>
        titles((await phone.container.read(familyStoreProvider).load())!.doc);
    Future<List<Object?>> published() async => titles(
      (await openCommonEnvelopeV4Simple(
        worker.common!,
        expectedListId: _Legacy.listId,
        expectedSyncId: _Legacy.syncId,
        familyKey: nora.familyKey,
        purpose: FamilyDocPurpose.sync,
      )).doc,
    );

    setUp(() async {
      watching = _WatchingWorker();
      worker = watching;
      addTearDown(watching.events.close);
      await start();
      await acceptAll();
      await converge();
      expect(worker.floor, 4);
      (phone, local) = await appPhone(
        withController: true,
        timing: const SyncTiming(
          debounce: Duration(milliseconds: 100),
          backoff: [Duration(milliseconds: 100)],
        ),
      );
      await phone.container.read(familyStoreProvider).enableRemoteSync();
      controller = phone.container.read(syncControllerProvider.notifier);
      await controller.acceptSurpriseMigrationNotice();
      await controller.syncNow();
      await eventually(() => watching.events.hasListener);
      await controller.waitForCurrentSync();
    });

    // Without any other help: no request to synchronize and no version event.
    Future<void> settles(List<String> expected) async {
      await eventually(
        () async => (await published()).toSet().containsAll(expected),
        reason: 'the edits on the server',
      );
      await eventually(
        () =>
            phone.container.read(syncControllerProvider).phase ==
            SyncPhase.synced,
      );
      await controller.waitForCurrentSync();
      expect(await published(), unorderedEquals(expected));
      expect(await stored(), unorderedEquals(expected));
    }

    test('412 with two phones keeps the three edits', () async {
      worker.beforePut = (_) async {
        await save('during');
        nora.doc = nora.doc.set(nora.clock, Collections.surprises, 'other', {
          ...gift('other').toFields(),
          'recipientId': 'aritz',
          'surprise': true,
        });
        expect((await nora.engine(worker).sync()).remoteConfirmed, isTrue);
      };
      final stale = worker.staleWrites;
      await save('before');
      await settles(['before', 'during', 'other']);
      expect(worker.staleWrites, stale + 1);
      expect((await nora.engine(worker).sync()).remoteConfirmed, isTrue);
      expect(titles(nora.doc), unorderedEquals(['before', 'during', 'other']));
    });

    for (final (name, failure, retryAfter) in [
      ('no network', SyncFailure.network, null),
      ('5xx', SyncFailure.server, null),
      (
        '5xx with a wait',
        SyncFailure.server,
        const Duration(milliseconds: 100),
      ),
      ('429', SyncFailure.rateLimited, const Duration(milliseconds: 100)),
    ]) {
      for (final applied in [false, true]) {
        test('$name ${applied ? 'after' : 'before'} the server applied it', () async {
          var failures = 0;
          Future<void> fail() async {
            failures++;
            await save('during');
            expect(await stored(), unorderedEquals(['before', 'during']));
            throw SyncTransportException(failure, name, retryAfter: retryAfter);
          }

          if (applied) {
            watching.afterPut = (_) async {
              watching.afterPut = null;
              await fail();
            };
          } else {
            worker.beforePut = (_) => fail();
          }
          await save('before');
          await settles(['before', 'during']);
          expect(failures, 1);
        });
      }
    }

    test('another operation confirming the upload first changes nothing', () async {
      late Map<String, SurpriseMigrationAttempt> sent;
      watching.afterPut = (_) async {
        watching.afterPut = null;
        sent = (await local.readMigrationJournal()).attempts;
        await save('during');
        // For example, removing a phone or preparing an invitation.
        await appEngine(phone, local).sync();
        expect(
          (await local.readMigrationJournal()).attempts.keys,
          isNot(contains(sent.keys.last)),
        );
      };
      final phases = <SyncPhase>[];
      final subscription = phone.container.listen(
        syncControllerProvider,
        (_, next) => phases.add(next.phase),
      );
      addTearDown(subscription.close);
      await save('before');
      await settles(['before', 'during']);
      expect(sent, isNotEmpty);
      expect(phases, isNot(contains(SyncPhase.error)));
    });

    test('a revoked phone keeps the edit and sends nothing more', () async {
      final others = worker.common;
      worker.beforePut = (_) async {
        await save('during');
        await worker.revoke(aritz.auth, leo.node);
        throw const V2ForbiddenException('revoked');
      };
      await save('before');
      await eventually(
        () async => (await local.readState()).health?.revokedByOthers ?? false,
      );
      await controller.waitForCurrentSync();
      final attempts = Map.of(worker.writeAttempts);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await controller.waitForCurrentSync();
      expect(worker.writeAttempts, attempts);
      expect(worker.common, others);
      expect(await stored(), unorderedEquals(['before', 'during']));
    });

    test('a new generation takes the edits and ignores the late response', () async {
      final generations = phone.container.read(generationStoreProvider);
      final uploading = Completer<void>();
      final release = Completer<void>();
      worker.beforePut = (_) async {
        uploading.complete();
        await release.future;
      };
      await save('before');
      await uploading.future;
      await save('during');
      final round = controller.waitForCurrentSync();
      await phone.container
          .read(v2FamilyLockProvider)
          .run(
            () => phone.container
                .read(familyControllerProvider.notifier)
                .switchStoredGenerationWithinLock(
                  generations.startLocalGeneration,
                ),
          );
      final target = await generations.open(
        (await generations.activeSyncId())!,
      );
      final identity = (await target.family.readSyncV2())!;
      expect(identity.syncId, isNot(_Legacy.syncId));
      release.complete();
      await round;

      expect(await stored(), unorderedEquals(['before', 'during']));
      final saved = (await target.family.load())!;
      final next = StoredSyncV2Local(
        store: target.family,
        deviceKeys: target.deviceKeys,
        identity: identity,
        keys: (await target.deviceKeys.read())!,
        familyKey: saved.key,
      );
      expect((await next.readMigrationJournal()).attempts, isEmpty);
      // And they leave with the new list.
      final list = MigrationTestWorker();
      await SurpriseMigration.accept(next);
      final engine = SyncV2Engine(transport: list, local: next);
      await engine.ensureCreated();
      expect((await engine.sync()).remoteConfirmed, isTrue);
      final sent = await openCommonEnvelopeV4Simple(
        list.common!,
        expectedListId: identity.listId,
        expectedSyncId: identity.syncId,
        familyKey: saved.key,
        purpose: FamilyDocPurpose.sync,
      );
      expect(titles(sent.doc), unorderedEquals(['before', 'during']));
    });
  });

  test(
    'a second phone cannot cut while another phone has pending Undo',
    () async {
      await start();
      await acceptAll();
      leo.pendingUndo = true;
      await leo.engine(worker).sync();
      expect(worker.capabilities[leo.node], 4);
      expect(worker.inventories[leo.node], isNull);
      await aritz.engine(worker).sync();
      await nora.engine(worker).sync();
      await aritz.engine(worker).sync();
      expect(worker.floor, 1);
      expect(worker.cutWrites, 0);

      leo.pendingUndo = false;
      await converge();
      expect(worker.floor, 4);
    },
  );

  test(
    'an epoch contribution waits for a key that excludes a retired credential',
    () async {
      await start(floor: 2, branches: true);
      await acceptAll();
      for (final phone in [aritz, leo]) {
        await phone.saveCommonKeys(
          CommonKeyState(
            keyring: FamilyKeyring.empty.withOwnCandidate(
              family.commonCandidate,
            ),
          ),
        );
      }
      final oldKid = family.commonCandidate.kid;
      final retired = family.web.phone.id;
      expect(family.commonCandidate.audienceOf(retired), isNotNull);
      await worker.announceCommonFormat(leo.auth, 4);
      await worker.announceCommonFormat(nora.auth, 4);
      await prepare(aritz);
      final request = worker.requests.values.singleWhere(
        (r) =>
            r.assignedTo == leo.node && r.source.descriptor['kind'] == 'slot',
      );
      await worker.revoke(aritz.auth, retired);
      await prepare(leo);
      expect(
        worker.requests[request.source.sourceId]?.requestId,
        request.requestId,
      );
      expect(worker.answers[request.source.sourceId], isNull);
      expect(
        (await leo.readMigrationJournal()).attempts.values.where(
          (a) => a.kind == MigrationAttemptKind.contribution,
        ),
        isEmpty,
      );
      expect(leo.commonKeys.keyring.entry(oldKid), isNotNull);

      final withdrawn = await registry.withRevocation(
        await Revocation.create(
          keys: aritz.keys,
          by: aritz.record,
          deviceId: retired,
        ),
      );
      leo.reg = withdrawn;
      worker.registry = withdrawn.toJson();
      final view = await leo.view();
      final next = await FamilyCandidate.generate(
        view,
        keys: leo.keys,
        syncId: _Legacy.syncId,
      );
      expect(next.audienceOf(retired), isNull);
      await leo.saveCommonKeys(
        leo.commonKeys.copyWith(
          keyring: leo.commonKeys.keyring.withOwnCandidate(next),
        ),
      );
      worker.common = await sealFamilyEnvelope(
        doc: common,
        candidate: next,
        writer: view.self,
        revision: 3,
        signer: leo.keys,
      );
      worker.version++;
      await prepare(leo);
      expect(worker.answers[request.source.sourceId]?.header.kid, next.kid);
    },
  );

  test(
    'an unanswered request is reassigned to the holder of an exact copy',
    () async {
      await start(branches: true);
      final slot = family.leoBranch;
      final linked = await registry.withVouch(
        await Vouch.create(
          keys: aritz.keys,
          voucher: aritz.record,
          record: leo.record,
        ),
      );
      for (final phone in [aritz, leo, nora]) {
        phone.reg = linked;
      }
      worker.registry = linked.toJson();
      worker.slots.removeWhere((_, row) => row.$1.header.writer != leo.node);
      await acceptAll();
      await worker.announceCommonFormat(leo.auth, 4);
      await worker.announceCommonFormat(aritz.auth, 4);
      await prepare(nora);
      final first = worker.requests.values.singleWhere(
        (r) => r.source.descriptor['writer'] == leo.node,
      );
      expect(first.assignedTo, leo.node);
      expect(first.contributionSha256, isNull);
      leo.keyring = SurpriseKeyring.empty;

      aritz.keyring = family.leo.surpriseKeys;
      final h = slot.header;
      final opened = await slot.open(
        expectedListId: _Legacy.listId,
        key: aritz.keyring.keyFor(h.personId, h.epoch, h.kid)!,
        signingKey: leo.keys.publicKeys.signing,
      );
      aritz.scopes[h.personId] = opened.doc;
      final observer = await migrationFor(aritz);
      expect(observer.view.entitled(leo.node, h.personId), isNotNull);
      await observer.observeLegacySlots([slot]);
      await expectLater(
        observer.prepare(aritz.doc),
        throwsA(isA<SurpriseMigrationRetry>()),
      );
      expect(
        worker.inventories[aritz.node]!.inventory.entries.map(
          (e) => e.originSourceId,
        ),
        contains(first.source.sourceId),
      );

      await prepare(nora);
      final reassigned = worker.requests[first.source.sourceId]!;
      expect(worker.retired, isNot(contains(leo.node)));
      expect(reassigned.assignedTo, aritz.node);
      expect(reassigned.requestId, isNot(first.requestId));
      await prepare(aritz);
      expect(worker.answers[first.source.sourceId]?.header.from, aritz.node);
    },
  );

  for (final scopeCopy in [true, false]) {
    test(
      'M2 retains uncovered late ${scopeCopy ? 'scope copies' : 'legacy common'}',
      () async {
        await start();
        await acceptAll();
        await converge();
        final returning = MigrationTestPhone(family.aritz, registry, common);
        final original = FamilyDoc.empty(common.listId).set(
          HlcClock(node: leo.node),
          Collections.gifts,
          'late-ambiguous',
          {'recipientId': 'nora', 'title': 'Tren'},
        );
        if (scopeCopy) {
          returning.scopes['nora'] = original;
        } else {
          returning.doc = returning.doc.merge(original);
        }
        final first = await returning.engine(worker).sync();
        expect(first.remoteConfirmed, isTrue);
        expect(
          returning.doc.record(Collections.gifts, 'late-ambiguous'),
          isNull,
        );
        expect(
          returning.doc.record(Collections.surprises, 'late-ambiguous'),
          isNull,
        );
        returning.scopes.clear();
        final second = await returning.engine(worker).sync();
        expect(second.remoteConfirmed, isTrue);
        final journal = await returning.readMigrationJournal();
        final retained = journal.lateSources.entries.singleWhere(
          (e) => e.value['kind'] == (scopeCopy ? 'scopeCopy' : 'localCommon'),
        );
        expect(
          utf8.decode(journal.originals[retained.key]!),
          contains('late-ambiguous'),
        );
        expect(journal.acknowledgements, isNot(contains(retained.key)));
      },
    );
  }

  test('an old credential keeps the legacy floor and a declined notice sends no inventory', () async {
    await start(branches: true);
    await SurpriseMigration.accept(aritz);
    final outcome = await nora.engine(worker).sync();
    expect(outcome.migrationStatus, SurpriseMigrationStatus.noticeRequired);
    await aritz.engine(worker).sync();
    expect(worker.capabilities[nora.identity.deviceId], 1);
    expect(worker.inventories[nora.identity.deviceId], isNull);
    expect(worker.floor, 1);
    expect(worker.cutWrites, 0);
  });

  test(
    '412 recomputes and a lost cut response is independently confirmed',
    () async {
      await start();
      worker.staleCut = true;
      worker.loseCutResponse = true;
      worker.beforeCut = (_) async {
        if (!worker.staleCut) return;
        worker.common = await sealFamilyDoc(
          doc: common.set(
            aritz.clock,
            Collections.occasions,
            'raced-occasion',
            {Occasion.budgetField: 4200},
          ),
          listId: _Legacy.listId,
          fromNode: aritz.node,
          at: '',
          key: aritz.familyKey,
        );
      };
      await acceptAll();
      await converge();
      expect(worker.cutWrites, 2);
      expect(worker.floor, 4);
      expect(worker.fullReads, greaterThan(0));
      final finalizer = [
        aritz,
        leo,
        nora,
      ].firstWhere((p) => p.formatFloor == 4);
      expect(
        (await finalizer.readState()).health!.formatPendingDevices,
        isEmpty,
      );
      expect((await finalizer.readState()).health!.selfFormatPending, isFalse);
      expect(
        (await finalizer.readMigrationJournal()).acknowledgements,
        isNotEmpty,
      );
      final reopened = await openCommonEnvelopeV4Simple(
        worker.common!,
        expectedListId: _Legacy.listId,
        expectedSyncId: _Legacy.syncId,
        familyKey: finalizer.familyKey,
        purpose: FamilyDocPurpose.sync,
      );
      expect(
        reopened.doc.record(
          Collections.occasions,
          'raced-occasion',
        )?[Occasion.budgetField],
        4200,
      );
    },
  );

  test('closing before the cut PUT resumes the exact sealed request', () async {
    await start();
    worker.closeOnCut = true;
    final sent = <Uint8List>[];
    worker.beforeCut = (body) async => sent.add(body.common);
    await acceptAll();
    await expectLater(converge(), throwsStateError);
    expect(worker.floor, 1);
    final finalizer = [
      aritz,
      leo,
      nora,
    ].firstWhere((p) => p.identity.deviceId == worker.cutWriter);
    final saved = await finalizer.readMigrationJournal();
    expect(
      saved.attempts.values.where(
        (a) => a.kind == MigrationAttemptKind.cutover,
      ),
      isNotEmpty,
    );
    await finalizer.engine(worker).sync();
    expect(worker.floor, 4);
    expect(sent[1], sent[0]);
  });

  test('vuelta tardía: una edición local espera confirmación y no revive una lápida', () async {
    await start(branches: true);
    await acceptAll();
    await converge();
    expect(worker.floor, 4);
    final offline = FamilyDoc.empty(_Legacy.listId)
        .set(aritz.clock, Collections.gifts, 'offline-gift', {
          'recipientId': 'nora',
          'title': 'Nora',
          'status': 'idea',
          'surprise': true,
          'year': 2026,
        })
        .set(aritz.clock, Collections.gifts, _Legacy.deletedGiftId, {
          'recipientId': 'nora',
          'title': 'Nora',
          'status': 'idea',
          'surprise': true,
          'year': 2026,
        });
    aritz.scopes['nora'] = offline;
    worker.rejectFull = true;
    final held = await aritz.engine(worker).sync();
    expect(held.remoteConfirmed, isFalse);
    expect(aritz.doc.record(Collections.surprises, 'offline-gift'), isNotNull);
    expect(worker.fullWrites, 0);
    worker.rejectFull = false;
    final confirmed = await aritz.engine(worker).sync();
    expect(
      confirmed.remoteConfirmed,
      isTrue,
      reason:
          'writes ${worker.fullWrites}, status ${confirmed.migrationStatus}',
    );
    await aritz.engine(worker).sync();
    expect(
      aritz.doc.record(Collections.surprises, _Legacy.deletedGiftId)!.isDeleted,
      isTrue,
    );
    expect(
      aritz.doc
          .recordsIn(Collections.surprises)
          .where((r) => r.id == 'offline-gift'),
      hasLength(1),
    );
  });

  test('RG 4 confirmation only reports the writer’s visible edits', () async {
    await start();
    await acceptAll();
    await converge();
    await nora.engine(worker).sync();
    await aritz.engine(worker).sync();
    worker.rejectFull = true;
    final hidden = nora.doc.set(
      nora.clock,
      Collections.surprises,
      'hidden-for-nora',
      {
        'recipientId': 'nora',
        'title': 'Bufanda',
        'status': 'idea',
        'surprise': true,
        'year': 2026,
      },
    );
    nora.doc = hidden;
    final noraOutcome = await nora.engine(worker).sync();
    expect(noraOutcome.remoteConfirmed, isTrue);
    expect(noraOutcome.migrationStatus, SurpriseMigrationStatus.idle);
    expect(
      nora.doc.record(Collections.surprises, 'hidden-for-nora'),
      isNotNull,
    );

    aritz.doc = aritz.doc.set(
      aritz.clock,
      Collections.surprises,
      'aritz-edit',
      {
        'recipientId': 'nora',
        'title': 'Libro',
        'status': 'idea',
        'surprise': true,
        'year': 2026,
      },
    );
    expect((await aritz.engine(worker).sync()).remoteConfirmed, isFalse);
    worker.rejectFull = false;
    expect((await aritz.engine(worker).sync()).remoteConfirmed, isTrue);
    worker.rejectFull = true;
    aritz.doc = aritz.doc.delete(
      aritz.clock,
      Collections.surprises,
      'aritz-edit',
    );
    expect((await aritz.engine(worker).sync()).remoteConfirmed, isFalse);

    final visible = common.set(
      aritz.clock,
      Collections.surprises,
      'visible-for-nora',
      {
        'recipientId': 'leo',
        'title': 'Libro',
        'status': 'idea',
        'surprise': true,
        'year': 2026,
      },
    );
    worker.common = await SurpriseMigration.sealSimple(
      aritz,
      visible,
      revision: ++worker.version,
    );
    worker.registry = (await changePerson(
      registry: aritz.reg,
      view: await common4View(aritz),
      myKeys: aritz.keys,
      personId: 'leo',
    )).registry.toJson();
    expect((await nora.engine(worker).sync()).remoteConfirmed, isTrue);
    final health = (await nora.readState()).health!;
    expect(health.commonPendingWriter, isNull);
    expect(health.commonBlocked, isFalse);
    expect(health.commonUnshared, isFalse);
    expect(
      (await nora.migrationPersonView(nora.doc)).giftRecord('visible-for-nora'),
      isNotNull,
    );
    nora.doc = nora.doc.delete(
      nora.clock,
      Collections.surprises,
      'visible-for-nora',
    );
    expect((await nora.engine(worker).sync()).remoteConfirmed, isFalse);
    expect(
      nora.doc.record(Collections.surprises, 'visible-for-nora')!.isDeleted,
      isTrue,
    );
    worker.rejectFull = false;
    expect((await nora.engine(worker).sync()).remoteConfirmed, isTrue);
  });

  test('a first blocked RG 4 round keeps offline edits unconfirmed', () async {
    final watching = _WatchingWorker();
    worker = watching;
    addTearDown(watching.events.close);
    await start(floor: 4, withWeb: false);
    final linked = await registryOf([
      family.aritz.phone,
      family.nora.phone,
      family.leo.phone,
    ]);
    worker
      ..mode = CommonKeyMode.epoch.wireValue
      ..packages = []
      ..common = await sealCommonEnvelopeV4Epoch(
        doc: common,
        candidate: family.commonCandidate,
        writer: family.aritz.view.self,
        revision: worker.version,
        signer: aritz.keys,
        purpose: FamilyDocPurpose.sync,
      );
    final (phone, local) = await appPhone(
      floor: 4,
      withController: true,
      initial: common.set(leo.clock, Collections.wishes, 'offline-wish', {
        'recipientId': 'nora',
        'authorPersonId': 'leo',
        'suggested': true,
        'title': 'Libro',
        'year': 2026,
      }),
    );
    expect((await local.readState()).health?.sharedOwnStamp, isNull);
    await local.saveRegistry(linked);
    await local.saveState(V2SyncState(created: true, version: worker.version));
    await phone.container.read(familyStoreProvider).enableRemoteSync();
    await SurpriseMigration.accept(local);
    final indicator = phone.container.read(changesUnconfirmedProvider.notifier);
    indicator.set(true);
    await phone.container.read(syncControllerProvider.notifier).syncNow();
    expect(phone.container.read(changesUnconfirmedProvider), isTrue);
    final health = await phone.container.read(v2HealthProvider.future);
    expect(health.commonPendingWriter, isNull);
    expect(health.commonBlocked, isTrue);
    expect(health.commonUnshared, isTrue);
    expect(health.sharedOwnStamp, isNull);
    expect(
      (await local.common()).record(Collections.wishes, 'offline-wish'),
      isNotNull,
    );
    final missingKey = await appEngine(phone, local).sync();
    expect(missingKey.commonStatus, RemoteCommonStatus.missingKey);
    expect(missingKey.remoteConfirmed, isNull);
  });

  test('the last branch can exceed 8 MiB while each source fits', () async {
    final aritzRecord = registry.recordByDigest(
      family.aritz.view.self.recordDigest,
    )!;
    aritz.reg = await DeviceRegistry.empty(_Legacy.listId)
        .withRecord(aritzRecord);
    worker
      ..version = 1
      ..common = family.commonV1
      ..registry = aritz.reg.toJson()
      ..capabilities[aritz.identity.deviceId] = 1;
    aritz.doc = common.set(aritz.clock, Collections.recipients, 'leo', {
      'name': 'a' * 4400000,
    });
    aritz.overflow['nora'] = FamilyDoc.empty(_Legacy.listId)
        .set(aritz.clock, Collections.gifts, 'aritz', {
          'recipientId': 'nora',
          'title': 'Aritz',
          'status': 'idea',
          'surprise': true,
          'year': 2026,
          'note': 'a' * 4100000,
        });
    await SurpriseMigration.accept(aritz);
    final result = await aritz.engine(worker).sync();
    expect(result.migrationStatus, SurpriseMigrationStatus.capacity);
    expect(worker.floor, 1);
    expect(worker.cutWrites, 0);
    expect(
      aritz.overflow['nora']!.record(Collections.gifts, 'aritz'),
      isNotNull,
    );
  }, timeout: const Timeout(Duration(minutes: 2)));
}
