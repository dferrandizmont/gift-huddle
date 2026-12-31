import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/platform/gifts_secure_scope.dart';
import 'package:regalos/core/platform/task_runner.dart';
import 'package:regalos/core/sync/access_policy.dart';
import 'package:regalos/core/sync/device_registry.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/exchange_file.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/family_envelope.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/pairing_v2.dart';
import 'package:regalos/core/sync/protected_doc.dart';
import 'package:regalos/core/sync/protected_envelope.dart';
import 'package:regalos/core/sync/wish_plan.dart';
import 'package:regalos/core/widgets/secret_block.dart';
import 'package:regalos/features/family/application/authorized_projection_task.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/family_providers.dart';
import 'package:regalos/features/family/application/gifts_notice.dart';
import 'package:regalos/features/family/application/person_view_provider.dart';
import 'package:regalos/features/family/presentation/reopened_gift_delete_notice.dart';
import 'package:regalos/features/family/presentation/secret_blocks.dart';
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/data/gift_delete_store.dart';
import 'package:regalos/features/gifts/presentation/gift_editor_screen.dart';
import 'package:regalos/features/gifts/presentation/person_list_screen.dart';
import 'package:regalos/features/lock/application/lock_controller.dart';
import 'package:regalos/features/settings/presentation/manage_screens.dart';
import 'package:regalos/features/sharing/application/share_service.dart';
import 'package:regalos/features/sync/application/app_sync_v2_local.dart';
import 'package:regalos/features/sync/application/surprise_migration.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/application/sync_v2_engine.dart';
import 'package:regalos/features/sync/application/v2_health.dart';
import 'package:regalos/features/sync/application/v2_resolution_actions.dart';
import 'package:regalos/features/sync/data/sync_config.dart';
import 'package:regalos/features/sync/data/sync_transport_common.dart';
import 'package:regalos/features/sync/data/sync_transport_v2.dart';
import 'package:regalos/features/sync/domain/sync_status.dart';
import 'package:regalos/features/tour/application/tour_state.dart';

import '../helpers/fake_sync_server.dart';
import '../helpers/fake_worker_v2.dart';
import '../helpers/memory_stores.dart';
import '../helpers/migration_worker_client.dart';
import '../helpers/pump_app.dart' show mockPrefs, pumpThemed;
import '../helpers/screens.dart' show pumpRegalos;
import '../sync/protected_harness.dart';
import '../sync/sync_harness.dart' show eventually;

const _syncId = 'AAAAAAAAAAAAAAAAAAAAAA';
final _slotsAad = utf8.encode('regalos-slots:v1');

class _CountingCryptography extends DartCryptography {
  int slotDecryptions = 0;

  @override
  AesGcm aesGcm({
    int secretKeyLength = 32,
    int nonceLength = AesGcm.defaultNonceLength,
  }) => _CountingAesGcm(this, secretKeyLength, nonceLength);
}

class _CountingAesGcm extends DartAesGcm {
  _CountingAesGcm(this.owner, int keyLength, int nonceLength)
    : super(secretKeyLength: keyLength, nonceLength: nonceLength);

  final _CountingCryptography owner;

  @override
  List<int> decryptSync(
    SecretBox secretBox, {
    required SecretKeyData secretKeyData,
    List<int> aad = const [],
  }) {
    if (listEquals(aad, _slotsAad)) owner.slotDecryptions++;
    return super.decryptSync(secretBox, secretKeyData: secretKeyData, aad: aad);
  }
}

class _PausedProjectionStore extends FamilyStore {
  _PausedProjectionStore({
    required super.secrets,
    required super.files,
    required super.deviceKeys,
    super.runDocumentTask,
  });

  final started = Completer<void>();
  final release = Completer<void>();
  final savingRegistry = Completer<void>();
  final releaseRegistry = Completer<void>();
  final savingSlots = Completer<void>();
  final releaseSlots = Completer<void>();
  final savingDoc = Completer<void>();
  final releaseDoc = Completer<void>();
  final savingRevocation = Completer<void>();
  final releaseRevocation = Completer<void>();
  bool paused = false;
  bool pauseAfterDocWrite = false;
  bool pauseDocWrite = false;
  bool pauseRegistryWrite = false;
  bool pauseSlotWrite = false;
  bool pauseRevocationWrite = false;
  bool failProtectionWrite = false;
  bool failRegistryRead = false;
  Completer<void>? registryRead;
  bool failSlotWrite = false;
  bool failFloorWrite = false;
  int slotWrites = 0;

  @override
  Future<void> saveSyncV2State(Map<String, Object?> json) async {
    if (pauseRevocationWrite &&
        V2SyncState.fromJson(json).health?.revokedByOthers == true) {
      savingRevocation.complete();
      await releaseRevocation.future;
    }
    await super.saveSyncV2State(json);
  }

  @override
  Future<DeviceRegistry?> readRegistry({RegistryAnchor? anchor}) async {
    if (failRegistryRead) throw StateError('registro inaccesible');
    await registryRead?.future;
    return super.readRegistry(anchor: anchor);
  }

  @override
  Future<void> saveDoc(FamilyDoc doc) async {
    if (pauseDocWrite && !savingDoc.isCompleted) {
      savingDoc.complete();
      await releaseDoc.future;
    }
    await super.saveDoc(doc);
    if (pauseAfterDocWrite) paused = true;
  }

  @override
  Future<void> saveRegistry(DeviceRegistry registry) async {
    if (pauseRegistryWrite) {
      savingRegistry.complete();
      await releaseRegistry.future;
    }
    await super.saveRegistry(registry);
  }

  @override
  Future<void> saveSlots(SlotSet slots) async {
    if (failSlotWrite) throw StateError('disco lleno');
    slotWrites++;
    if (pauseSlotWrite) {
      if (!savingSlots.isCompleted) savingSlots.complete();
      await releaseSlots.future;
    }
    await super.saveSlots(slots);
  }

  @override
  Future<void> raiseCommonFormatFloor(int format) {
    if (failFloorWrite) throw StateError('disco lleno');
    return super.raiseCommonFormatFloor(format);
  }

  @override
  Future<void> saveProtectionOperation(Map<String, Object?> operation) {
    if (failProtectionWrite) throw StateError('disco lleno');
    return super.saveProtectionOperation(operation);
  }

  @override
  Future<T> runFamilyTask<T>(Future<T> Function() task) async {
    if (paused) {
      if (!started.isCompleted) started.complete();
      await release.future;
    }
    return task();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const policy = PolicyState(hideOwnGifts: true, rev: 1);
  final cryptography = _CountingCryptography();
  late Cryptography previousCryptography;
  late Family family;
  late FamilyKey familyKey;
  late FamilyDoc common;
  late SlotSet slots;

  setUpAll(() {
    previousCryptography = Cryptography.instance;
    Cryptography.instance = cryptography;
  });
  tearDownAll(() => Cryptography.instance = previousCryptography);

  setUp(() async {
    family = await Family.create();
    familyKey = await FamilyKey.generate();
    final clock = HlcClock(node: family.aritz.id);
    common = commonWithPeople(clock)
        .set(clock, Collections.meta, kProtocolRecordId, {
          kProtocolVersionField: kSyncProtocolV2,
        })
        .set(clock, Collections.recipients, 'nora-home', {
          'name': 'Nora',
          'colorIndex': 3,
          'archived': false,
        })
        .set(
          clock,
          Collections.gifts,
          'public',
          giftFields('nora-home', 'Tren'),
        );
    for (final person in kPeople) {
      common = writePublishedPolicy(
        common,
        clock,
        person,
        person == 'nora'
            ? policy
            : const PolicyState(hideOwnGifts: false, rev: 1),
      );
    }
    slots = await family.setOf([
      await SealedSlot.seal(
        writerKeys: family.leo.keys,
        writer: family.leo.id,
        revision: 1,
        key: family.key,
        policy: policy,
        doc: scopeWith(clock, ['Bloques']),
      ),
    ]);
  });

  Future<(FakePhone, _PausedProjectionStore, DeviceKeysStore)> createPhone({
    FakeWorkerV2? worker,
    DeviceRegistry? remoteRegistry,
    bool common4 = false,
    bool paired = true,
    MigrationMetadata? migration,
    List<Override> extraOverrides = const [],
    Future<T> Function<T>(Future<T> Function()) runDocumentTask = runTask,
  }) async {
    final secrets = MemorySecretStore();
    final files = MemoryFileStore();
    final keys = DeviceKeysStore(secrets);
    final store = _PausedProjectionStore(
      secrets: secrets,
      files: files,
      deviceKeys: keys,
      runDocumentTask: runDocumentTask,
    );
    final phone = FakePhone(
      secrets: secrets,
      files: files,
      prefs: worker == null ? null : await mockPrefs({kTourSeenKey: true}),
      extraOverrides: [
        ...extraOverrides,
        familyStoreProvider.overrideWithValue(store),
        deviceKeysStoreProvider.overrideWithValue(keys),
        if (worker != null) ...[
          syncTransportProvider.overrideWithValue(FakeSyncServer().connect()),
          syncV2TransportProvider.overrideWithValue(
            migration == null
                ? worker.client()
                : MigrationWorkerClient(worker, migration, 'aritz'),
          ),
          if (migration != null)
            syncTimingProvider.overrideWithValue(
              SyncTiming(delayMigration: (_) async {}),
            ),
        ],
      ],
    );
    addTearDown(phone.dispose);
    await keys.restore(family.aritz.keys);
    await store.saveFamily(
      StoredFamily(
        identity: FamilyIdentity(
          listId: kListId,
          node: family.aritz.id,
          deviceName: 'Aritz',
          selfRecipientId: 'aritz',
          paired: paired,
        ),
        key: familyKey,
        doc: common,
      ),
    );
    await store.saveSyncV2(
      SyncIdentityV2(
        listId: kListId,
        deviceId: family.aritz.id,
        syncId: _syncId,
      ),
    );
    await store.saveRegistry(family.registry);
    await store.saveSlots(slots);
    await keys.saveKeyring(kListId, family.authorizedKeyring);
    if (common4) {
      await store.raiseCommonFormatFloor(kCommonEnvelopeV4Version);
      final clock = HlcClock(node: family.leo.id, last: common.maxStamp);
      await store.saveDoc(
        common.set(
          clock,
          Collections.surprises,
          's0',
          giftFields('nora', 'Bloques'),
        ),
      );
    }
    if (worker != null) {
      final auth = V2Auth(
        syncId: _syncId,
        deviceId: family.aritz.id,
        credential: family.aritz.keys.serviceCredential,
      );
      final result = await worker.client().createList(
        auth,
        V2SnapshotUpload(
          common: await seal(
            doc: common.toJson(),
            listId: kListId,
            fromNode: family.aritz.id,
            at: common.maxStamp!.pack(),
            key: familyKey,
          ),
          registry: (remoteRegistry ?? family.registry).toJson(),
          keyPackages: const [],
        ),
      );
      final version = (result as V2WriteOk).version;
      for (final other in [family.leo, family.nora]) {
        worker.addCredentialForTesting(
          _syncId,
          other.id,
          other.keys.serviceCredential,
        );
      }
      final slot = slots.all.single;
      worker.plantRawSlotForTesting(
        _syncId,
        slot.header.personId,
        slot.header.writer,
        encodeBase64Url(slot.bytes),
      );
      await store.saveSyncV2State(
        V2SyncState(created: true, version: version).toJson(),
      );
    }
    await phone.container.read(familyControllerProvider.future);
    if (common4) await phone.container.read(personViewProvider.future);
    await phone.container.read(authorizedProjectionProvider.future);
    return (phone, store, keys);
  }

  String? paintedTitle(FakePhone phone, [String id = 's0']) {
    final doc = phone.container.read(projectedFamilyDocProvider);
    final record = doc.record(Collections.gifts, id);
    if (record == null || record.isDeleted) return null;
    return record['title'] as String?;
  }

  Future<void> pumpGiftTitles(
    WidgetTester tester,
    ProviderContainer container,
  ) => tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: Consumer(
        builder: (context, ref, child) {
          final gifts = ref.watch(familyFullViewProvider).allGifts;
          return Column(
            children: [
              for (final gift in gifts)
                Text(gift.title, textDirection: TextDirection.ltr),
            ],
          );
        },
      ),
    ),
  );

  test(
    'a real isolate opens a signed slot with a verified view and keyring',
    () async {
      final projection = await Isolate.run(
        authorizedProjectionTask(
          common: common,
          slots: slots,
          keyring: family.authorizedKeyring,
          view: await family.aritz.viewOf(family.registry),
          localScopes: const {},
          ownPeople: const {'aritz'},
          alone: false,
        ),
      );
      expect(projection.openedScopes.keys, contains('nora'));
      expect(projection.secretGiftIds, {'s0'});
      expect(
        projection.doc.record(Collections.gifts, 's0')?['title'],
        'Bloques',
      );
    },
  );

  test('cached slots do not expose writable bytes', () async {
    final secrets = MemorySecretStore();
    final store = FamilyStore(
      secrets: secrets,
      files: MemoryFileStore(),
      deviceKeys: DeviceKeysStore(secrets),
    );
    await store.saveSlots(slots);

    final first = await store.readSlots();
    final exposed = first.all.single.bytes;
    expect(() => exposed[0] ^= 1, throwsUnsupportedError);
    expect(() => exposed.buffer.asUint8List()[0] ^= 1, throwsUnsupportedError);
    final second = await store.readSlots();
    expect(second, same(first));
    expect(second.all.single.bytes, slots.all.single.bytes);
  });

  for (final change in ['unchanged', 'revoked', 'key removed']) {
    test(
      'while projection is paused, visibility reflects access: $change',
      () async {
        final (phone, store, keys) = await createPhone();
        final container = phone.container;
        expect(paintedTitle(phone), 'Bloques');
        final before = container.read(familyControllerProvider).requireValue;
        final hidden = container.read(ownHiddenPeopleProvider);

        if (change == 'revoked') {
          final revoked = await revokeDevice(
            registry: family.registry,
            view: family.viewOf(family.leo),
            myKeys: family.leo.keys,
            deviceId: family.aritz.id,
          );
          await store.saveRegistry(revoked.registry);
        } else if (change == 'key removed') {
          await keys.saveKeyring(kListId, SurpriseKeyring.empty);
        }
        store.paused = true;
        container.invalidate(localRegistryReadProvider);
        final pending = container.read(authorizedProjectionProvider.future);
        try {
          await store.started.future.timeout(const Duration(seconds: 5));
          expect(
            container.read(authorizedProjectionProvider).isLoading,
            isTrue,
          );
          expect(container.read(familyControllerProvider).value, same(before));
          expect(container.read(ownHiddenPeopleProvider), hidden);
          final view = container.read(localRegistryViewProvider).requireValue!;
          expect(view.selfEntitled('nora'), change != 'revoked');
          expect(
            paintedTitle(phone),
            change == 'unchanged' ? 'Bloques' : isNull,
          );
        } finally {
          store.release.complete();
        }
        await pending;
        expect(paintedTitle(phone), change == 'unchanged' ? 'Bloques' : isNull);
      },
    );
  }

  for (final delete in [false, true]) {
    test(
      'stopped projection follows the merged common (delete: $delete)',
      () async {
        final (phone, store, _) = await createPhone();
        expect(paintedTitle(phone, 'public'), 'Tren');
        final clock = HlcClock(node: family.leo.id, last: common.maxStamp);
        final changed = delete
            ? common.delete(clock, Collections.gifts, 'public')
            : common.set(clock, Collections.gifts, 'public', {
                'recipientId': 'aritz',
              });
        store.pauseAfterDocWrite = true;
        final controller = phone.container.read(
          familyControllerProvider.notifier,
        );
        await controller.mergeRemote(changed, fromNode: family.leo.id);
        final pending = phone.container.read(
          authorizedProjectionProvider.future,
        );
        try {
          await store.started.future.timeout(const Duration(seconds: 5));
          expect(paintedTitle(phone, 'public'), isNull);
          expect(paintedTitle(phone), 'Bloques');
        } finally {
          store.release.complete();
        }
        await pending;
        expect(paintedTitle(phone, 'public'), isNull);
      },
    );
  }

  testWidgets('pending deletion and undo keep both gifts visible', (
    tester,
  ) async {
    final (phone, store, _) = (await tester.runAsync(createPhone))!;
    final container = phone.container;
    final controller = container.read(familyControllerProvider.notifier);
    final revision = container
        .read(familyControllerProvider)
        .requireValue
        .authorizationRevision;
    await pumpGiftTitles(tester, container);
    expect(find.text('Bloques'), findsOneWidget);
    expect(find.text('Tren'), findsOneWidget);
    expect(
      await tester.runAsync(() => controller.deleteGiftWithUndo('public')),
      isTrue,
    );
    await tester.pump();
    expect(find.text('Bloques'), findsOneWidget);
    expect(find.text('Tren'), findsOneWidget);
    expect(
      await tester.runAsync(() => controller.undoDeleteGift('public')),
      isTrue,
    );
    await tester.pump();
    expect(find.text('Bloques'), findsOneWidget);
    expect(find.text('Tren'), findsOneWidget);
    expect(store.started.isCompleted, isFalse);
    expect(
      container
          .read(familyControllerProvider)
          .requireValue
          .authorizationRevision,
      same(revision),
    );
  });

  for (final flush in [false, true]) {
    testWidgets(
      'committing a pending public deletion keeps open gifts (flush: $flush)',
      (tester) async {
        final (phone, store, _) = (await tester.runAsync(createPhone))!;
        final container = phone.container;
        final controller = container.read(familyControllerProvider.notifier);
        final revision = container
            .read(familyControllerProvider)
            .requireValue
            .authorizationRevision;
        await pumpGiftTitles(tester, container);
        expect(find.text('Bloques'), findsOneWidget);
        expect(find.text('Tren'), findsOneWidget);
        store.paused = true;
        try {
          final committed = (await tester.runAsync(() async {
            final committed = Completer<FamilyState>();
            final subscription = container.listen(familyControllerProvider, (
              _,
              next,
            ) {
              final family = next.value;
              if (family != null &&
                  family.doc.record(Collections.gifts, 'public')?.isDeleted ==
                      true &&
                  !committed.isCompleted) {
                committed.complete(family);
              }
            });
            addTearDown(subscription.close);
            expect(await controller.deleteGiftWithUndo('public'), isTrue);
            return committed;
          }))!;
          await tester.pump();
          expect(find.text('Bloques'), findsOneWidget);
          expect(find.text('Tren'), findsOneWidget);

          final deletion = (await tester.runAsync(() async {
            if (flush) await controller.flushPendingDeletes();
            final deletion = await committed.future.timeout(
              const Duration(seconds: 15),
            );
            unawaited(container.read(authorizedProjectionProvider.future));
            return deletion;
          }))!;
          expect(deletion.hiddenGiftIds, isEmpty);
          for (var frame = 0; frame < 3; frame++) {
            await tester.pump();
            expect(find.text('Bloques'), findsOneWidget);
            expect(find.text('Tren'), findsNothing);
          }
          expect(deletion.authorizationRevision, same(revision));
          expect(
            container.read(authorizedProjectionProvider).isLoading,
            isTrue,
          );
        } finally {
          store.release.complete();
        }
        await tester.runAsync(
          () => container
              .read(authorizedProjectionProvider.future)
              .timeout(const Duration(seconds: 5)),
        );
        await tester.pump();
        expect(find.text('Bloques'), findsOneWidget);
        expect(find.text('Tren'), findsNothing);
      },
    );
  }

  for (final protected in [false, true]) {
    for (final flush in [false, true]) {
      testWidgets('the person page keeps its gifts through commit '
          '(protected: $protected, flush: $flush)', (tester) async {
        final clock = HlcClock(node: family.leo.id, last: common.maxStamp);
        common = common.set(
          clock,
          Collections.gifts,
          'public-other',
          giftFields('nora-home', 'Libro'),
        );
        final (phone, store, _) = (await tester.runAsync(() async {
          slots = await family.setOf([
            await SealedSlot.seal(
              writerKeys: family.leo.keys,
              writer: family.leo.id,
              revision: 1,
              key: family.key,
              policy: policy,
              doc: scopeWith(clock, ['Bloques', 'Pelota']),
            ),
          ]);
          return createPhone();
        }))!;
        final container = phone.container;
        final controller = container.read(familyControllerProvider.notifier);
        await pumpThemed(
          tester,
          UncontrolledProviderScope(
            container: container,
            child: PersonListScreen(
              recipientId: protected ? 'nora' : 'nora-home',
            ),
          ),
          disableAnimations: true,
        );
        final removed = find.text(protected ? 'Pelota' : 'Tren');
        final remaining = find.text(protected ? 'Bloques' : 'Libro');
        final empty = find.text('Aún no hay regalos para Nora');
        void checkFrame({bool? deleted = true}) {
          expect(remaining, findsOneWidget);
          if (deleted != null) {
            expect(removed, deleted ? findsNothing : findsOneWidget);
          }
          expect(paintedTitle(phone), 'Bloques');
          expect(find.text('Sin regalos'), findsNothing);
          expect(empty, findsNothing);
        }

        Future<void> checkFramesUntil(
          bool Function() done,
          String reason,
        ) async {
          for (var frame = 0; frame < 300; frame++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)),
            );
            await tester.pump();
            checkFrame(deleted: null);
            if (done()) return;
          }
          fail(reason);
        }

        checkFrame(deleted: false);
        final id = protected ? 's1' : 'public';
        var marked = false;
        unawaited(
          controller.deleteGiftWithUndo(id).then((result) {
            marked = result;
          }),
        );
        for (var frame = 0; frame < 300 && !marked; frame++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
          checkFrame(deleted: false);
        }
        expect(marked, isTrue);
        // The row stays present throughout the undo window.
        const rowExit = Duration(milliseconds: 500);
        await tester.pump(rowExit);
        checkFrame(deleted: false);
        await tester.pump();
        checkFrame(deleted: false);
        store.paused = true;
        store.pauseSlotWrite = protected;
        try {
          if (flush) {
            unawaited(controller.flushPendingDeletes());
          } else {
            await tester.pump(FamilyController.undoWindow - rowExit);
            checkFrame(deleted: false);
          }
          if (protected) {
            await checkFramesUntil(
              () => store.savingSlots.isCompleted,
              'The local protected slot write did not start',
            );
            for (var frame = 0; frame < 3; frame++) {
              await tester.pump();
              checkFrame(deleted: false);
            }
            store.pauseSlotWrite = false;
            store.releaseSlots.complete();
          }
          await checkFramesUntil(
            () => store.started.isCompleted && paintedTitle(phone, id) == null,
            'The deletion did not commit and start a fresh projection',
          );
          expect(paintedTitle(phone, id), isNull);
        } finally {
          if (protected && !store.releaseSlots.isCompleted) {
            store.releaseSlots.complete();
          }
          store.release.complete();
        }
        await checkFramesUntil(
          () => !container.read(authorizedProjectionProvider).isLoading,
          'The fresh projection did not finish',
        );
        await tester.pump(rowExit);
        await tester.pump();
        checkFrame();
      });
    }
  }

  test('a protected deletion survives failed storage and reopening', () async {
    final (phone, store, _) = await createPhone();
    FamilyController controller() =>
        phone.container.read(familyControllerProvider.notifier);
    Future<void> project() async {
      await phone.container.read(familyControllerProvider.future);
      await phone.container.read(authorizedProjectionProvider.future);
    }

    await project();
    expect(paintedTitle(phone), 'Bloques');
    expect(await controller().deleteGiftWithUndo('s0'), isTrue);
    store.failProtectionWrite = true;
    await expectLater(controller().flushPendingDeletes(), throwsStateError);
    expect(paintedTitle(phone), 'Bloques');

    phone.restart();
    await project();
    expect(paintedTitle(phone), 'Bloques');
    expect(await controller().undoDeleteGift('s0'), isTrue);
    store.failProtectionWrite = false;
    expect(await controller().deleteGiftWithUndo('s0'), isTrue);
    phone.restart();
    store.failSlotWrite = true;
    await expectLater(controller().flushPendingDeletes(), throwsStateError);
    store.failSlotWrite = false;
    phone.restart();
    await project();
    expect(paintedTitle(phone), isNull);
    expect(await controller().undoDeleteGift('s0'), isFalse);
    final storedScope = await store.readScope('nora');
    expect(storedScope!.record(Collections.gifts, 's0')!.isDeleted, isTrue);
  });

  for (final id in ['public', 's0']) {
    test('Undo for $id is durable without the registry or v2 lock', () async {
      final (phone, store, _) = await createPhone();
      final container = phone.container;
      final controller = container.read(familyControllerProvider.notifier);
      expect(await controller.deleteGiftWithUndo(id), isTrue);
      store.failRegistryRead = true;
      await container.read(v2FamilyLockProvider).run(() async {
        expect(
          await controller
              .undoDeleteGift(id)
              .timeout(const Duration(seconds: 2)),
          isTrue,
        );
      });
      store.failRegistryRead = false;
      phone.restart();
      await phone.container.read(familyControllerProvider.future);
      final reopened = phone.container.read(familyControllerProvider.notifier);
      expect(reopened.pendingGiftDeleteDeadline(id), isNull);
      await reopened.flushPendingDeletes();
      await phone.container.read(authorizedProjectionProvider.future);
      expect(paintedTitle(phone, id), isNotNull);
    });
  }

  test('a flush attempts other deletions after one fails', () async {
    final (phone, store, _) = await createPhone();
    final controller = phone.container.read(familyControllerProvider.notifier);
    expect(await controller.deleteGiftWithUndo('s0'), isTrue);
    expect(await controller.deleteGiftWithUndo('public'), isTrue);
    store.failProtectionWrite = true;
    await expectLater(controller.flushPendingDeletes(), throwsStateError);
    expect(controller.pendingGiftDeleteDeadline('s0'), isNotNull);
    expect(
      (await store.load())!.doc.record(Collections.gifts, 'public')!.isDeleted,
      isTrue,
    );
  });

  testWidgets('a reopened deletion offers Undo after the list is visible', (
    tester,
  ) async {
    final phone = (await tester.runAsync(() async {
      final (phone, _, _) = await createPhone();
      final controller = phone.container.read(
        familyControllerProvider.notifier,
      );
      expect(await controller.deleteGiftWithUndo('s0'), isTrue);
      phone.restart();
      await phone.container.read(familyControllerProvider.future);
      await phone.container.read(authorizedProjectionProvider.future);
      return phone;
    }))!;
    final visible = ValueNotifier(false);
    addTearDown(visible.dispose);
    await pumpThemed(
      tester,
      UncontrolledProviderScope(
        container: phone.container,
        child: ValueListenableBuilder<bool>(
          valueListenable: visible,
          builder: (_, visible, child) =>
              TickerMode(enabled: visible, child: child!),
          child: const ReopenedGiftDeleteNotice(child: SizedBox()),
        ),
      ),
    );
    expect(find.text('Deshacer'), findsNothing);
    visible.value = true;
    await tester.pumpAndSettle();
    expect(find.text('Se eliminará «Bloques»'), findsOneWidget);
    final undo = tester.widget<SnackBarAction>(find.byType(SnackBarAction));
    await tester.runAsync(() async {
      undo.onPressed();
      final controller = phone.container.read(
        familyControllerProvider.notifier,
      );
      await controller.flushPendingDeletes();
      await phone.container.read(authorizedProjectionProvider.future);
    });
    expect(paintedTitle(phone), 'Bloques');
  });

  test(
    'publishing a common deletion keeps the open scope during resealing',
    () async {
      final (phone, store, _) = await createPhone(worker: FakeWorkerV2());
      final container = phone.container;
      final sync = container.read(syncControllerProvider.notifier);
      final controller = container.read(familyControllerProvider.notifier);
      await sync.syncNow();
      expect(container.read(syncControllerProvider).phase, SyncPhase.synced);
      await container.read(authorizedProjectionProvider.future);
      expect(paintedTitle(phone), 'Bloques');
      expect(await controller.deleteGiftWithUndo('public'), isTrue);
      await controller.flushPendingDeletes();
      await container.read(authorizedProjectionProvider.future);
      final syncState = V2SyncState.fromJson(await store.readSyncV2State());
      await store.saveSyncV2State(
        syncState.copyWith(deferred: {...syncState.deferred, 'nora'}).toJson(),
      );

      final frames = <(String?, bool)>[];
      final subscription = container.listen(projectedFamilyDocProvider, (
        _,
        doc,
      ) {
        frames.add((
          doc.record(Collections.gifts, 's0')?['title'] as String?,
          doc.record(Collections.gifts, 'public')?.isDeleted ?? false,
        ));
      }, fireImmediately: true);
      addTearDown(subscription.close);
      store.pauseSlotWrite = true;
      final round = sync.syncNow();
      const timeout = Duration(seconds: 10);
      try {
        final writing = await Future.any([
          store.savingSlots.future.then((_) => true),
          round.then((_) => false),
        ]).timeout(timeout);
        expect(
          writing,
          isTrue,
          reason: 'The sync round must reseal the open slot',
        );
        await container.pump();
        expect(container.read(authorizedProjectionProvider).isLoading, isTrue);
        expect(frames.last, ('Bloques', true));
      } finally {
        store.releaseSlots.complete();
      }
      await round.timeout(timeout);
      expect(container.read(syncControllerProvider).phase, SyncPhase.synced);
      await container
          .read(authorizedProjectionProvider.future)
          .timeout(timeout);
      await container.pump();
      expect(frames, everyElement(('Bloques', true)));
    },
  );

  testWidgets('a slot update preserves an authorized gift draft', (
    tester,
  ) async {
    final worker = FakeWorkerV2();
    final (phone, store) = (await tester.runAsync(() async {
      final (phone, store, _) = await createPhone(worker: worker);
      final container = phone.container;
      await container.read(syncControllerProvider.notifier).syncNow();
      expect(container.read(syncControllerProvider).phase, SyncPhase.synced);
      await container.read(authorizedProjectionProvider.future);
      return (phone, store);
    }))!;
    final container = phone.container;
    final gift = container
        .read(familyFullViewProvider)
        .allGifts
        .singleWhere((gift) => gift.id == 'public');
    var closed = false;
    await pumpThemed(
      tester,
      UncontrolledProviderScope(
        container: container,
        child: GiftEditorScreen(
          gift: gift,
          asPanel: true,
          onClose: (_) => closed = true,
        ),
      ),
    );
    final title = find.widgetWithText(TextField, 'Regalo');
    await tester.enterText(title, 'Tren de madera');
    await tester.pump();
    expect(paintedTitle(phone), 'Bloques');

    late Future<void> round;
    try {
      await tester.runAsync(() async {
        final current = container
            .read(familyControllerProvider)
            .requireValue
            .doc;
        final clock = HlcClock(node: family.leo.id, last: current.maxStamp);
        final remote = await SealedSlot.seal(
          writerKeys: family.leo.keys,
          writer: family.leo.id,
          revision: 2,
          key: family.key,
          policy: policy,
          doc: scopeWith(clock, ['Bloques de madera']),
        );
        expect(remote.header.personId, isNot(gift.recipientId));
        final uploaded = await worker.client().putList(
          V2Auth(
            syncId: _syncId,
            deviceId: family.leo.id,
            credential: family.leo.keys.serviceCredential,
          ),
          version: worker.versionOf(_syncId)!,
          body: V2SnapshotUpload(
            common: await seal(
              doc: current.toJson(),
              listId: kListId,
              fromNode: family.leo.id,
              at: current.maxStamp!.pack(),
              key: familyKey,
            ),
            registry: family.registry.toJson(),
            keyPackages: const [],
            slots: [
              V2SlotChange(
                personId: remote.header.personId,
                deviceId: remote.header.writer,
                data: remote.bytes,
              ),
            ],
          ),
        );
        expect(uploaded, isA<V2WriteOk>());
        store.pauseSlotWrite = true;
        round = container.read(syncControllerProvider.notifier).syncNow();
        await store.savingSlots.future.timeout(const Duration(seconds: 5));
        unawaited(container.read(authorizedProjectionProvider.future));
      });
      for (var frame = 0; frame < 3; frame++) {
        await tester.pump();
        expect(closed, isFalse);
        // The gift is still in the last verified projection: so are its form
        // and the draft.
        expect(
          tester.widget<TextField>(title).controller!.text,
          'Tren de madera',
        );
        expect(paintedTitle(phone), 'Bloques');
        expect(container.read(authorizedProjectionProvider).isLoading, isTrue);
      }
    } finally {
      store.releaseSlots.complete();
    }

    await tester.runAsync(() async {
      await round.timeout(const Duration(seconds: 5));
      expect(container.read(syncControllerProvider).phase, SyncPhase.synced);
      await container
          .read(authorizedProjectionProvider.future)
          .timeout(const Duration(seconds: 5));
    });
    await tester.pump();
    expect(closed, isFalse);
    expect(tester.widget<TextField>(title).controller!.text, 'Tren de madera');
    expect(paintedTitle(phone), 'Bloques de madera');
  });

  for (final change in ['unrelated', 'reassigned', 'deleted']) {
    testWidgets(
      'the open gift editor follows the current projection: $change',
      (tester) async {
        final (phone, store, _) = (await tester.runAsync(createPhone))!;
        final container = phone.container;
        final gift = container
            .read(familyFullViewProvider)
            .allGifts
            .singleWhere((g) => g.id == 'public');
        var closed = false;
        await pumpThemed(
          tester,
          UncontrolledProviderScope(
            container: container,
            child: GiftEditorScreen(
              gift: gift,
              asPanel: true,
              onClose: (_) => closed = true,
            ),
          ),
        );
        final fields = find.descendant(
          of: find.byType(GiftEditorScreen),
          matching: find.byType(TextField),
        );
        expect(fields, findsWidgets);
        final clock = HlcClock(node: family.leo.id, last: common.maxStamp);
        final changed = switch (change) {
          'unrelated' => common.set(
            clock,
            Collections.recipients,
            'nora-home',
            {'colorIndex': 4},
          ),
          'reassigned' => common.set(clock, Collections.gifts, gift.id, {
            'recipientId': 'aritz',
          }),
          _ => common.delete(clock, Collections.gifts, gift.id),
        };
        final visible = change == 'unrelated';
        store.pauseAfterDocWrite = true;
        try {
          await tester.runAsync(() async {
            await container
                .read(familyControllerProvider.notifier)
                .mergeRemote(changed, fromNode: family.leo.id);
            unawaited(container.read(authorizedProjectionProvider.future));
            await store.started.future.timeout(const Duration(seconds: 5));
          });
          for (var frame = 0; frame < 3; frame++) {
            await tester.pump();
            expect(fields, visible ? findsWidgets : findsNothing);
            expect(closed, isFalse);
          }
        } finally {
          store.release.complete();
        }
        await tester.runAsync(
          () => container.read(authorizedProjectionProvider.future),
        );
        await tester.pump();
        // El cierre es posfotograma: aquí los campos ya deben estar retirados.
        expect(fields, visible ? findsWidgets : findsNothing);
        expect(closed, !visible);
        await tester.pumpAndSettle();
      },
    );
  }

  test('a common-only sync keeps open gifts in every projection', () async {
    final worker = FakeWorkerV2();
    final (phone, store, _) = await createPhone(worker: worker);
    final container = phone.container;
    final sync = container.read(syncControllerProvider.notifier);
    await sync.syncNow();
    expect(container.read(syncControllerProvider).phase, SyncPhase.synced);
    await container.read(authorizedProjectionProvider.future);

    final frames = <(String?, String?)>[];
    final painted = container.listen(projectedFamilyDocProvider, (_, doc) {
      frames.add((
        doc.record(Collections.gifts, 's0')?['title'] as String?,
        doc.record(Collections.gifts, 'public')?['title'] as String?,
      ));
    }, fireImmediately: true);
    addTearDown(painted.close);
    expect(frames.last, ('Bloques', 'Tren'));

    final current = container.read(familyControllerProvider).requireValue.doc;
    final clock = HlcClock(node: family.leo.id, last: current.maxStamp);
    final changed = current.set(clock, Collections.gifts, 'public', {
      'title': 'Tren de madera',
    });
    store.pauseAfterDocWrite = true;
    final uploaded = await worker.client().putList(
      V2Auth(
        syncId: _syncId,
        deviceId: family.leo.id,
        credential: family.leo.keys.serviceCredential,
      ),
      version: worker.versionOf(_syncId)!,
      body: V2SnapshotUpload(
        common: await seal(
          doc: changed.toJson(),
          listId: kListId,
          fromNode: family.leo.id,
          at: changed.maxStamp!.pack(),
          key: familyKey,
        ),
        registry: family.registry.toJson(),
        keyPackages: const [],
      ),
    );
    final round = sync.syncNow();
    const timeout = Duration(seconds: 10);
    try {
      expect(uploaded, isA<V2WriteOk>());
      await store.started.future.timeout(timeout);
      await container.pump();
      expect(container.read(authorizedProjectionProvider).isLoading, isTrue);
      expect(frames.last, ('Bloques', 'Tren de madera'));
    } finally {
      store.release.complete();
    }
    await round.timeout(timeout);
    expect(container.read(syncControllerProvider).phase, SyncPhase.synced);
    await container.read(authorizedProjectionProvider.future).timeout(timeout);
    await container.pump();
    expect(frames.last, ('Bloques', 'Tren de madera'));
    expect(frames.map((frame) => frame.$1), everyElement('Bloques'));
  });

  testWidgets('RG 4 keeps people visible when this phone lacks a record', (
    tester,
  ) async {
    final phone = (await tester.runAsync(() async {
      final (phone, store, _) = await createPhone(common4: true);
      expect(paintedTitle(phone), 'Bloques');
      await store.saveRegistry(await registryOf([family.leo, family.nora]));
      phone.restart();
      final container = phone.container;
      await container.read(familyControllerProvider.future);
      await expectLater(
        container.read(localRegistryReadProvider.future),
        throwsA(isA<RegistryException>()),
      );
      await container.read(personViewProvider.future);
      return phone;
    }))!;

    await pumpThemed(
      tester,
      UncontrolledProviderScope(
        container: phone.container,
        child: const ManagePeopleScreen(),
      ),
    );
    expect(find.text('Aritz'), findsOneWidget);
    expect(find.text('Leo'), findsOneWidget);
    expect(paintedTitle(phone), isNull);
  });

  for (final format in [
    ExchangeFileFormat.signedExchange,
    ExchangeFileFormat.simpleCopy,
  ]) {
    test('export refuses $format before service revocation is saved', () async {
      final (phone, store, _) = await createPhone();
      if (format == ExchangeFileFormat.signedExchange) {
        await store.raiseCommonFormatFloor(kFamilyEnvelopeVersion);
      }
      final container = phone.container;
      final share = container.read(shareServiceProvider);
      expect(detectExchangeFileFormat(await share.buildEnvelope()), format);

      final local = (await container.read(Provider(AppSyncV2Local.load)))!;
      final lock = container.read(v2FamilyLockProvider);
      await lock.run(() async {
        // The engine reports removal to the app before it can persist it.
        local.noteRevoked();
      });
      expect((await local.readState()).health?.revokedByOthers, isNot(true));
      await expectLater(
        share.buildEnvelope(),
        throwsA(isA<ExchangeNotAllowedException>()),
      );
    });
  }

  test('a removed phone reports that it could not delete the giver', () async {
    final (phone, store, _) = await createPhone(common4: true);
    final container = phone.container;
    final controller = container.read(familyControllerProvider.notifier);
    final before = (await store.load())!.doc;
    final impact = await controller.giverAliasDeleteImpact('nosotros');
    final local = (await container.read(Provider(AppSyncV2Local.load)))!;
    local.noteRevoked();
    await expectLater(
      controller.deleteGiverAlias('nosotros', expectedImpact: impact),
      throwsA(isA<V2RevokedException>()),
    );
    expect((await store.load())!.doc.toJson(), before.toJson());
  });

  test('sync hides protected gifts as soon as it detects revocation', () async {
    final revoked = await revokeDevice(
      registry: family.registry,
      view: family.viewOf(family.leo),
      myKeys: family.leo.keys,
      deviceId: family.aritz.id,
    );
    final (phone, store, _) = await createPhone(
      worker: FakeWorkerV2(),
      remoteRegistry: revoked.registry,
    );
    expect(paintedTitle(phone), 'Bloques');
    store.pauseRegistryWrite = true;
    final container = phone.container;
    final round = container.read(syncControllerProvider.notifier).syncNow();
    try {
      await store.savingRegistry.future.timeout(const Duration(seconds: 5));
      expect(paintedTitle(phone), isNull);
    } finally {
      store.releaseRegistry.complete();
    }
    await round;
    expect(container.read(syncControllerProvider).phase, SyncPhase.removed);
    await container.read(authorizedProjectionProvider.future);
    expect(paintedTitle(phone), isNull);
  });

  test(
    'a new device in the same generation does not inherit revocation',
    () async {
      final worker = FakeWorkerV2();
      final (phone, store, keys) = await createPhone(worker: worker);
      final container = phone.container;
      worker.tamper = (_, _, _) => SyncResponse(
        403,
        const {},
        Uint8List.fromList(utf8.encode('{"error":"revoked"}')),
      );
      await container.read(syncControllerProvider.notifier).syncNow();
      expect(container.read(syncControllerProvider).phase, SyncPhase.removed);
      expect(
        await container.read(syncProjectionRevokedProvider.future),
        isTrue,
      );
      expect(
        (await container.read(localRegistryViewProvider.future))!.selfApproved,
        isTrue,
      );

      final replacement = await Phone.create('new-aritz-phone', 'aritz', 4);
      await store.clear();
      await keys.restore(replacement.keys);
      await store.saveFamily(
        StoredFamily(
          identity: FamilyIdentity(
            listId: kListId,
            node: replacement.id,
            deviceName: 'Aritz',
            selfRecipientId: 'aritz',
            paired: true,
          ),
          key: familyKey,
          doc: common,
        ),
      );
      await store.saveSyncV2(
        SyncIdentityV2(
          listId: kListId,
          deviceId: replacement.id,
          syncId: _syncId,
        ),
      );
      await store.saveRegistry(
        await registryOf([replacement, family.leo, family.nora]),
      );
      container.invalidate(familyControllerProvider);
      await container.read(familyControllerProvider.future);
      container.invalidate(localRegistryReadProvider);
      final view = (await container.read(localRegistryViewProvider.future))!;
      expect(view.self.deviceId, replacement.id);
      expect(view.selfApproved, isTrue);
      expect(
        await container.read(syncProjectionRevokedProvider.future),
        isFalse,
      );
    },
  );

  for (final common4 in [false, true]) {
    final format = common4 ? 'RG 4' : 'RG 1';
    test(
      'giver impact hides surprises after service revocation ($format)',
      () async {
        final worker = FakeWorkerV2();
        final (phone, _, _) = await createPhone(
          worker: worker,
          common4: common4,
        );
        final container = phone.container;
        final controller = container.read(familyControllerProvider.notifier);
        expect(
          (await controller.giverAliasDeleteImpact('nosotros')).affectedGifts
              .map((gift) => gift.title),
          contains('Bloques'),
        );
        worker.tamper = (_, _, _) => SyncResponse(
          403,
          const {},
          Uint8List.fromList(utf8.encode('{"error":"revoked"}')),
        );
        await container.read(syncControllerProvider.notifier).syncNow();
        expect(
          (await container.read(localRegistryViewProvider.future))!
              .selfApproved,
          isTrue,
        );
        expect(
          (await controller.giverAliasDeleteImpact('nosotros')).affectedGifts
              .map((gift) => gift.title),
          isNot(contains('Bloques')),
        );
      },
    );

    test(
      'auxiliary sync hides surprises before saving revocation ($format)',
      () async {
        final worker = FakeWorkerV2();
        final (phone, store, _) = await createPhone(
          worker: worker,
          common4: common4,
        );
        final container = phone.container;
        expect(paintedTitle(phone), 'Bloques');
        final saved = V2SyncState.fromJson(await store.readSyncV2State());
        await store.saveSyncV2State(
          saved
              .copyWith(
                health: V2Health(unbackedCredentials: ['unbacked-phone']),
              )
              .toJson(),
        );
        worker.tamper = (_, _, _) => SyncResponse(
          403,
          const {},
          Uint8List.fromList(utf8.encode('{"error":"revoked"}')),
        );
        store.pauseRevocationWrite = true;
        final result = expectLater(
          container
              .read(v2ResolutionActionsProvider)
              .revokeUnbackedCredential('unbacked-phone'),
          throwsA(isA<V2RevokedException>()),
        );
        try {
          await store.savingRevocation.future.timeout(
            const Duration(seconds: 5),
          );
          expect(paintedTitle(phone), isNull);
          expect(
            V2SyncState.fromJson(await store.readSyncV2State())
                .health
                ?.revokedByOthers,
            isFalse,
          );
        } finally {
          store.releaseRevocation.complete();
          await result;
        }
      },
    );
  }

  test('scope deletion signals before removing the protected copy', () async {
    final (phone, store, _) = await createPhone();
    final scope = scopeWith(HlcClock(node: family.aritz.id), ['Bloques']);
    await store.saveScope('nora', scope);
    final local = (await phone.container.read(Provider(AppSyncV2Local.load)))!;
    final changes = <ProjectionChange>[];
    final tracked = local.trackProjectionChanges(changes.add);
    await tracked.deleteScope('nora');
    await tracked.deleteScope('nora');
    expect(await store.readScope('nora'), isNull);
    expect(changes, [ProjectionChange.access]);
  });

  for (final change in ['registry', 'slot']) {
    test(
      'sync hides the old projection before merging a common with a new $change',
      () async {
        final worker = FakeWorkerV2();
        final (phone, store, _) = await createPhone(worker: worker);
        final container = phone.container;
        final sync = container.read(syncControllerProvider.notifier);
        await sync.syncNow();
        await container.read(authorizedProjectionProvider.future);

        final clock = HlcClock(node: family.leo.id, last: common.maxStamp);
        final updated = common.set(clock, Collections.gifts, 'public', {
          'title': 'Tren de madera',
        });
        final registry = change == 'registry'
            ? (await revokeDevice(
                registry: family.registry,
                view: family.viewOf(family.leo),
                myKeys: family.leo.keys,
                deviceId: family.nora.id,
              )).registry
            : family.registry;
        final slot = await SealedSlot.seal(
          writerKeys: family.leo.keys,
          writer: family.leo.id,
          revision: 2,
          key: family.key,
          policy: policy,
          doc: scopeWith(clock, ['Bloques de madera']),
        );
        final uploaded = await worker.client().putList(
          V2Auth(
            syncId: _syncId,
            deviceId: family.leo.id,
            credential: family.leo.keys.serviceCredential,
          ),
          version: worker.versionOf(_syncId)!,
          body: V2SnapshotUpload(
            common: await seal(
              doc: updated.toJson(),
              listId: kListId,
              fromNode: family.leo.id,
              at: updated.maxStamp!.pack(),
              key: familyKey,
            ),
            registry: registry.toJson(),
            keyPackages: const [],
            slots: [
              if (change != 'registry')
                V2SlotChange(
                  personId: slot.header.personId,
                  deviceId: slot.header.writer,
                  data: slot.bytes,
                ),
            ],
          ),
        );
        expect(uploaded, isA<V2WriteOk>());
        // Without this read nothing had been painted, and nothing was hidden.
        expect(paintedTitle(phone), 'Bloques');
        store.pauseDocWrite = true;
        final round = sync.syncNow();
        try {
          await store.savingDoc.future.timeout(const Duration(seconds: 5));
          expect(
            container.read(syncProjectionWriteProvider).updatingList,
            kListId,
          );
          if (change == 'registry') {
            expect(paintedTitle(phone), isNull);
            expect(
              container.read(giftsReadStateProvider),
              GiftsReadState.updating,
            );
          } else {
            // The slot only brings contents. The verified projection stays
            // whole: nothing of the new common or slot is mixed with it.
            expect(paintedTitle(phone), 'Bloques');
            expect(paintedTitle(phone, 'public'), 'Tren');
          }
        } finally {
          store.releaseDoc.complete();
          await round;
        }
        await container.read(authorizedProjectionProvider.future);
        expect(paintedTitle(phone, 'public'), 'Tren de madera');
        expect(
          paintedTitle(phone),
          change == 'registry' ? 'Bloques' : 'Bloques de madera',
        );
        expect(container.read(giftsReadStateProvider), GiftsReadState.ready);
        expect(
          container.read(syncProjectionWriteProvider).updatingList,
          isNull,
        );
      },
    );
  }

  // Everything below arrives together with a new slot, so the previous
  // projection is held on screen while the round saves it.
  for (final change in [
    'the gift is now for the viewer',
    'the person is now protected',
    'the phone is removed',
    'the key is removed',
    'the secret gift is deleted',
  ]) {
    test(
      'a held projection gives up what the round takes away: $change',
      () async {
        final worker = FakeWorkerV2();
        final (phone, store, keys) = await createPhone(worker: worker);
        final container = phone.container;
        final sync = container.read(syncControllerProvider.notifier);
        await sync.syncNow();
        await container.read(authorizedProjectionProvider.future);
        final frames = <(String?, String?)>[];
        final painted = container.listen(projectedFamilyDocProvider, (_, doc) {
          String? title(String id) {
            final gift = doc.record(Collections.gifts, id);
            return gift == null || gift.isDeleted
                ? null
                : gift['title'] as String?;
          }

          for (final gift in doc.recordsIn(Collections.gifts)) {
            expect(gift['recipientId'], isNot('aritz'));
          }
          frames.add((title('s0'), title('public')));
        }, fireImmediately: true);
        addTearDown(painted.close);
        expect(frames.single, ('Bloques', 'Tren'));
        // Withheld is not locked: this phone does not know yet if it opens it.
        final locks = <Set<String>>[];
        final locked = container.listen(
          lockedPeopleProvider,
          (_, people) => locks.add(people),
          fireImmediately: true,
        );
        addTearDown(locked.close);

        final clock = HlcClock(node: family.leo.id, last: common.maxStamp);
        final updated = switch (change) {
          'the gift is now for the viewer' => common.set(
            clock,
            Collections.gifts,
            'public',
            {'recipientId': 'aritz'},
          ),
          'the person is now protected' => writePublishedPolicy(
            common,
            clock,
            'nora-home',
            policy,
          ),
          _ => common.set(clock, Collections.gifts, 'public', {
            'title': 'Tren de madera',
          }),
        };
        final scope = scopeWith(clock, ['Bloques de madera']);
        final slot = await SealedSlot.seal(
          writerKeys: family.leo.keys,
          writer: family.leo.id,
          revision: 2,
          key: family.key,
          policy: policy,
          doc: change == 'the secret gift is deleted'
              ? scope.delete(clock, Collections.gifts, 's0')
              : scope,
        );
        final uploaded = await worker.client().putList(
          V2Auth(
            syncId: _syncId,
            deviceId: family.leo.id,
            credential: family.leo.keys.serviceCredential,
          ),
          version: worker.versionOf(_syncId)!,
          body: V2SnapshotUpload(
            common: await seal(
              doc: updated.toJson(),
              listId: kListId,
              fromNode: family.leo.id,
              at: updated.maxStamp!.pack(),
              key: familyKey,
            ),
            registry: family.registry.toJson(),
            keyPackages: const [],
            slots: [
              V2SlotChange(
                personId: slot.header.personId,
                deviceId: slot.header.writer,
                data: slot.bytes,
              ),
            ],
          ),
        );
        expect(uploaded, isA<V2WriteOk>());
        // The common is saved and the slot is not: the projection is held.
        store.pauseSlotWrite = true;
        store.pauseAfterDocWrite = true;
        final round = sync.syncNow();
        try {
          await store.savingSlots.future.timeout(const Duration(seconds: 10));
          await container.pump();
          expect(
            container.read(syncProjectionWriteProvider).updatingList,
            kListId,
          );
          switch (change) {
            case 'the gift is now for the viewer' ||
                'the person is now protected':
              expect(frames.last, ('Bloques', null));
              expect(
                container.read(giftsReadStateProvider),
                GiftsReadState.updating,
              );
            case 'the phone is removed':
              final local = (await container.read(
                Provider(AppSyncV2Local.load),
              ))!;
              local.noteRevoked();
              expect(paintedTitle(phone), isNull);
              await container.pump();
              expect(frames.last, (null, null));
            default:
              expect(frames.last, ('Bloques', 'Tren'));
          }
          if (change == 'the key is removed') {
            await keys.saveKeyring(kListId, SurpriseKeyring.empty);
          }
        } finally {
          store.releaseSlots.complete();
          // The isolate still has to compose the new projection.
          await store.started.future.timeout(const Duration(seconds: 10));
          await container.pump();
          if (change == 'the key is removed') {
            await eventually(() => paintedTitle(phone) == null);
          }
          store.release.complete();
          await round;
        }
        await container.read(authorizedProjectionProvider.future);
        await container.pump();
        if (change != 'the key is removed' &&
            change != 'the phone is removed') {
          expect(locks, everyElement({'aritz'}));
        }
        final (secret, public) = frames.last;
        final secretFrames = [for (final frame in frames) frame.$1];
        final publicFrames = [for (final frame in frames) frame.$2];
        switch (change) {
          case 'the gift is now for the viewer':
            expect(secretFrames, everyElement(isNotNull));
            expect(publicFrames.skip(1), everyElement(isNull));
          case 'the person is now protected':
            // This phone may keep the surprises of that person: once it has the
            // key and the gift is in the closed block, it is verified again.
            expect(secretFrames, everyElement(isNotNull));
            expect(public, 'Tren');
            expect(
              container
                  .read(authorizedProjectionProvider)
                  .requireValue!
                  .secretGiftIds,
              contains('public'),
            );
          default:
            expect(secret, isNull);
            // What was taken away never came back.
            expect(
              secretFrames.skip(secretFrames.indexOf(null)),
              everyElement(isNull),
            );
        }
      },
    );
  }

  // Whatever the service offers in every round, what is on screen does not
  // change when the round ends with the same contents.
  for (final kind in [
    'unchanged',
    'unreadable',
    'from an unknown phone',
    'about the person of its writer',
    'from the inbox of a web',
    'from the browser linked by this phone',
    'from the browser linked by this phone, with a key still to come',
    'made valid by the common of the round',
    'from a phone waiting for approval',
    'from a phone approved only by the person',
    'from a removed phone',
    'from the previous id of this phone',
    'of an epoch before the removal',
    'of an epoch not opened yet',
    'with a revision from the future',
    'older than the ones known at pairing',
    'with the signature of another phone',
    'about a person who is not in the family',
    'about an archived person',
    'about a deleted person',
  ]) {
    test('quiet rounds never empty the lists with a slot $kind', () async {
      final worker = FakeWorkerV2();
      final sponsorOfWeb = kind.startsWith('from the browser linked')
          ? family.aritz
          : family.leo;
      final web = await Phone.create('linked-web', sponsorOfWeb.self, 4);
      final record = await DeviceRecord.create(
        keys: web.keys,
        listId: kListId,
        deviceId: web.id,
        personId: web.self,
        kind: DeviceKind.web,
      );
      var registry = await (await family.registry.withRecord(record)).withVouch(
        await Vouch.create(
          keys: sponsorOfWeb.keys,
          voucher: await sponsorOfWeb.record(),
          record: record,
        ),
      );
      final extra = await Phone.create(
        'extra-phone',
        kind == 'from the previous id of this phone' ? 'aritz' : 'leo',
        5,
      );
      final sponsor = switch (kind) {
        'from a phone approved only by the person' => family.nora,
        'from a removed phone' ||
        'of an epoch before the removal' ||
        'from the previous id of this phone' => family.aritz,
        _ => null,
      };
      if (sponsor != null || kind == 'from a phone waiting for approval') {
        registry = await registry.withRecord(await extra.record());
      }
      if (sponsor != null) {
        registry = await registry.withVouch(
          await Vouch.create(
            keys: sponsor.keys,
            voucher: await sponsor.record(),
            record: await extra.record(),
          ),
        );
      }
      if (kind == 'from a removed phone' ||
          kind == 'of an epoch before the removal') {
        registry = await registry.withRevocation(
          await Revocation.create(
            keys: family.leo.keys,
            by: await family.leo.record(),
            deviceId: extra.id,
          ),
        );
      }
      if (kind == 'about an archived person' ||
          kind == 'about a deleted person') {
        final clock = HlcClock(node: family.leo.id, last: common.maxStamp);
        common = common.set(clock, Collections.recipients, 'zoe', {
          'name': 'Zoe',
          'colorIndex': 4,
          'archived': true,
        });
        if (kind == 'about a deleted person') {
          common = common.delete(clock, Collections.recipients, 'zoe');
        }
      }
      final (phone, store, _) = await createPhone(
        worker: worker,
        remoteRegistry: registry,
      );
      final container = phone.container;
      final sync = container.read(syncControllerProvider.notifier);
      worker.addCredentialForTesting(
        _syncId,
        web.id,
        web.keys.serviceCredential,
        role: 'web',
      );
      await sync.syncNow();
      await container.read(authorizedProjectionProvider.future);

      final clock = HlcClock(node: family.leo.id, last: common.maxStamp);
      Future<void> plant(
        Phone writer,
        String person, {
        SurpriseKey? key,
        Phone? signer,
        int revision = 1,
        bool hideOwnGifts = true,
      }) async {
        final slot = await SealedSlot.seal(
          writerKeys: (signer ?? writer).keys,
          writer: writer.id,
          revision: revision,
          key: key ?? family.key,
          policy: PolicyState(hideOwnGifts: hideOwnGifts, rev: 1),
          doc: FamilyDoc.empty(kListId).set(
            clock,
            Collections.gifts,
            'planted',
            giftFields(person, 'Robot'),
          ),
        );
        worker.plantRawSlotForTesting(
          _syncId,
          person,
          writer.id,
          encodeBase64Url(slot.bytes),
        );
      }

      SurpriseKey keyOf(String person, {int epoch = 1}) => SurpriseKey(
        personId: person,
        epoch: epoch,
        bytes: List<int>.filled(32, 43),
        audience: const ['aritz-phone', 'leo-phone'],
      );

      switch (kind) {
        case 'from a phone waiting for approval' ||
            'from a phone approved only by the person' ||
            'from a removed phone' ||
            'from the previous id of this phone':
          await plant(extra, 'nora');
        case 'of an epoch before the removal':
          // It is accepted, so its policy counts: these gifts are not secret.
          await plant(
            family.leo,
            'nora-home',
            key: keyOf('nora-home'),
            hideOwnGifts: false,
          );
        case 'of an epoch not opened yet':
          await plant(
            family.leo,
            'nora-home',
            key: keyOf('nora-home', epoch: 9),
          );
        case 'with a revision from the future':
          await plant(
            family.leo,
            'nora-home',
            key: keyOf('nora-home'),
            revision: DateTime.now()
                .add(const Duration(days: 3))
                .millisecondsSinceEpoch,
          );
        case 'older than the ones known at pairing':
          final saved = V2SyncState.fromJson(await store.readSyncV2State());
          await store.saveSyncV2State(
            saved
                .copyWith(minSlotRevisions: {'nora-home/leo-phone': 5})
                .toJson(),
          );
          await plant(family.leo, 'nora-home', key: keyOf('nora-home'));
        case 'with the signature of another phone':
          await plant(
            family.leo,
            'nora-home',
            key: keyOf('nora-home'),
            signer: extra,
          );
        case 'about a person who is not in the family' ||
            'about an archived person' ||
            'about a deleted person':
          await plant(family.leo, 'zoe', key: keyOf('zoe'));
        case 'unreadable':
          worker.plantRawSlotForTesting(_syncId, 'nora', 'gone', 'AAAA');
        case 'from an unknown phone':
          await plant(await Phone.create('other-phone', 'leo', 5), 'nora');
        case 'about the person of its writer':
          await plant(family.nora, 'nora');
        case 'from the inbox of a web' ||
            'from the browser linked by this phone':
          await plant(web, 'nora');
        case 'from the browser linked by this phone, with a key still to come':
          await plant(web, 'nora', key: keyOf('nora', epoch: 1));
        case 'made valid by the common of the round':
          // Zoe is not in the family of this phone yet, and in the same common
          // a gift passes to the person of this phone.
          await plant(family.leo, 'zoe', key: keyOf('zoe'));
          var updated = common
              .set(clock, Collections.recipients, 'zoe', {
                'name': 'Zoe',
                'colorIndex': 4,
                'archived': false,
              })
              .set(clock, Collections.gifts, 'zoe-gift', {
                ...giftFields('zoe', 'Robot'),
              })
              .set(clock, Collections.gifts, 'public', {
                'recipientId': 'aritz',
              });
          updated = writePublishedPolicy(updated, clock, 'zoe', policy);
          worker.setCommonForTesting(
            _syncId,
            await seal(
              doc: updated.toJson(),
              listId: kListId,
              fromNode: family.leo.id,
              at: updated.maxStamp!.pack(),
              key: familyKey,
            ),
          );
      }

      final frames = <Map<String, Object?>>[];
      final painted = container.listen(projectedFamilyDocProvider, (_, doc) {
        frames.add({
          for (final gift in doc.recordsIn(Collections.gifts))
            if (!gift.isDeleted) gift.id: gift['recipientId'],
        });
      }, fireImmediately: true);
      addTearDown(painted.close);
      final states = <GiftsReadState>[];
      final state = container.listen(
        giftsReadStateProvider,
        (_, next) => states.add(next),
        fireImmediately: true,
      );
      addTearDown(state.close);
      for (var round = 0; round < 5; round++) {
        await sync.syncNow();
        await container.read(authorizedProjectionProvider.future);
        await container.pump();
      }
      expect(container.read(syncControllerProvider).phase, SyncPhase.synced);
      printOnFailure(
        '${frames.where((frame) => frame.isEmpty).length} blanks in 5 rounds',
      );
      for (final (i, frame) in frames.indexed) {
        expect(frame, containsPair('s0', 'nora'), reason: 'frame $i');
        expect(frame.values, isNot(contains('aritz')), reason: 'frame $i');
        expect(frame.values, isNot(contains('zoe')), reason: 'frame $i');
      }
      if (kind == 'made valid by the common of the round') {
        expect(frames.last, isNot(contains('public')));
        expect(states.last, GiftsReadState.ready);
      } else {
        expect(frames, everyElement(contains('public')));
        expect(states, everyElement(GiftsReadState.ready));
      }
    });
  }

  testWidgets('unchanged sync keeps the first frame and the slot cache', (
    tester,
  ) async {
    final worker = FakeWorkerV2();
    cryptography.slotDecryptions = 0;
    final fixture = await tester.runAsync(() async {
      // The AES counter observes only decryptions in this isolate.
      final (phone, store, _) = await createPhone(
        worker: worker,
        runDocumentTask: Future.sync,
      );
      await phone.container.read(syncControllerProvider.notifier).syncNow();
      expect(
        phone.container.read(syncControllerProvider).phase,
        SyncPhase.synced,
      );
      await phone.container.read(authorizedProjectionProvider.future);
      return (phone, store);
    });
    final (phone, store) = fixture!;
    expect(cryptography.slotDecryptions, greaterThan(0));
    final container = phone.container;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: Consumer(
          builder: (context, ref, child) {
            final doc = ref.watch(projectedFamilyDocProvider);
            return Text(
              doc.record(Collections.gifts, 's0')?['title'] as String? ?? '',
              textDirection: TextDirection.ltr,
            );
          },
        ),
      ),
    );
    expect(find.text('Bloques'), findsOneWidget);
    final version = worker.versionOf(_syncId);
    final gets = worker.calls['GET list']!;
    final writes = store.slotWrites;
    cryptography.slotDecryptions = 0;
    final projection = container
        .read(authorizedProjectionProvider)
        .requireValue;
    await tester.runAsync(() async {
      await container.read(syncControllerProvider.notifier).syncNow();
      expect(container.read(syncControllerProvider).phase, SyncPhase.synced);
      expect(paintedTitle(phone), 'Bloques');
      expect(
        container.read(authorizedProjectionProvider).requireValue,
        same(projection),
      );
    });
    await tester.pump();
    expect(find.text('Bloques'), findsOneWidget);
    expect(worker.calls['GET list'], greaterThan(gets));
    expect(worker.versionOf(_syncId), version);
    expect(store.slotWrites, writes);
    expect(cryptography.slotDecryptions, lessThanOrEqualTo(1));
  });

  // ------------------------------------- what must not be lost nor come back

  V2Auth authOf(Phone phone) => V2Auth(
    syncId: _syncId,
    deviceId: phone.id,
    credential: phone.keys.serviceCredential,
  );

  Future<void> upload(
    FakeWorkerV2 worker,
    Phone by, {
    DeviceRegistry? registry,
    FamilyDoc? doc,
    SealedSlot? slot,
  }) async {
    final sent = doc ?? common;
    final result = await worker.client().putList(
      authOf(by),
      version: worker.versionOf(_syncId)!,
      body: V2SnapshotUpload(
        common: await seal(
          doc: sent.toJson(),
          listId: kListId,
          fromNode: by.id,
          at: sent.maxStamp!.pack(),
          key: familyKey,
        ),
        registry: (registry ?? family.registry).toJson(),
        keyPackages: const [],
        slots: [
          if (slot != null)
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

  Future<SealedSlot> leoSlot(FamilyDoc doc, {int revision = 2}) =>
      SealedSlot.seal(
        writerKeys: family.leo.keys,
        writer: family.leo.id,
        revision: revision,
        key: family.key,
        policy: policy,
        doc: doc,
      );

  FamilyDoc leoScope(List<String> titles) =>
      scopeWith(HlcClock(node: family.leo.id, last: common.maxStamp), titles);

  SurpriseKey homeKey() => SurpriseKey(
    personId: 'nora-home',
    epoch: 1,
    bytes: List<int>.filled(32, 43),
    audience: const ['aritz-phone', 'leo-phone'],
  );

  /// Everybody has accepted the cut, but its preparation never advances.
  Future<void> stopPreparingTheCut(
    FakeWorkerV2 worker,
    FakePhone phone,
    MigrationMetadata migration,
  ) async {
    for (final other in [family.leo, family.nora]) {
      await worker.client().announceCommonFormat(authOf(other), 4);
    }
    final local = (await phone.container.read(Provider(AppSyncV2Local.load)))!;
    await SurpriseMigration.accept(local);
    migration.stuck = true;
  }

  /// Every emission of the lists: the person of this phone, whether RG 4
  /// rules apply, and whom each painted gift is for.
  List<(String?, bool, Map<String, String>)> watchLists(FakePhone phone) {
    final container = phone.container;
    final frames = <(String?, bool, Map<String, String>)>[];
    final sub = container.listen(familyViewProvider, (_, view) {
      frames.add((
        container
            .read(familyControllerProvider)
            .value
            ?.identity
            ?.selfRecipientId,
        container
            .read(familyControllerProvider.notifier)
            .usesCommon4IdentityRules,
        {for (final g in view.withArchived.allGifts) g.id: g.recipientId},
      ));
    }, fireImmediately: true);
    addTearDown(sub.close);
    return frames;
  }

  for (final stuck in [false, true]) {
    for (final then in [
      'another phone removes the writer',
      'another phone removes the writer and an old credential is settled',
      'the list disappears',
    ]) {
      test(
        'a painted surprise is kept after a round that '
        '${stuck ? 'stopped preparing the cut' : 'finished'}: $then',
        () async {
          final worker = FakeWorkerV2();
          final migration = MigrationMetadata()..listId = kListId;
          final (phone, store, _) = await createPhone(
            worker: worker,
            migration: migration,
          );
          final container = phone.container;
          final sync = container.read(syncControllerProvider.notifier);
          await sync.syncNow();
          await container.read(authorizedProjectionProvider.future);
          expect(paintedTitle(phone), 'Bloques');
          if (stuck) await stopPreparingTheCut(worker, phone, migration);
          await upload(
            worker,
            family.leo,
            slot: await leoSlot(leoScope(['Bloques', 'Cuento'])),
          );
          await sync.syncNow();
          await container.read(authorizedProjectionProvider.future);
          expect(paintedTitle(phone, 's1'), 'Cuento');

          if (then == 'the list disappears') {
            worker.tamper = (_, _, _) => SyncResponse(
              404,
              const {},
              Uint8List.fromList(utf8.encode('{"error":"not_found"}')),
            );
          } else {
            final revoked = await revokeDevice(
              registry: family.registry,
              view: family.viewOf(family.nora),
              myKeys: family.nora.keys,
              deviceId: family.leo.id,
            );
            await upload(worker, family.nora, registry: revoked.registry);
            if (then.endsWith('settled')) {
              final state = V2SyncState.fromJson(await store.readSyncV2State());
              await store.saveSyncV2State(
                state
                    .copyWith(pendingUnbackedRevocations: {'gone-phone'})
                    .toJson(),
              );
            }
          }
          for (var i = 0; i < 3; i++) {
            await sync.syncNow();
          }
          await container.read(authorizedProjectionProvider.future);
          await container.pump();
          expect(paintedTitle(phone), 'Bloques');
          expect(paintedTitle(phone, 's1'), 'Cuento');
        },
      );
    }
  }

  test(
    'changing the person of this phone keeps what was only in slots',
    () async {
      final worker = FakeWorkerV2();
      final migration = MigrationMetadata()..listId = kListId;
      final (phone, store, _) = await createPhone(
        worker: worker,
        migration: migration,
      );
      final container = phone.container;
      final sync = container.read(syncControllerProvider.notifier);
      await sync.syncNow();
      await stopPreparingTheCut(worker, phone, migration);
      await upload(
        worker,
        family.leo,
        slot: await leoSlot(leoScope(['Bloques', 'Cuento'])),
      );
      await sync.syncNow();
      await container.read(authorizedProjectionProvider.future);
      expect(paintedTitle(phone, 's1'), 'Cuento');

      // Until somebody approves the new record this phone opens nothing, so
      // later rounds could not copy it before the writer goes away.
      await container
          .read(familyControllerProvider.notifier)
          .changeSelfPerson('nora-home');
      expect(
        (await store.readScope('nora'))
            ?.record(Collections.gifts, 's1')?['title'],
        'Cuento',
      );
    },
  );

  test(
    'changing to a person never copies the surprises for that person',
    () async {
      final (phone, store, _) = await createPhone();
      expect(paintedTitle(phone), 'Bloques');
      await phone.container
          .read(familyControllerProvider.notifier)
          .changeSelfPerson('nora');
      expect(await store.readScope('nora'), isNull);
      expect(await store.readRecoveryScopes(), isEmpty);
    },
  );

  test(
    'a stopped round keeps displaced slots, but no inbox nor rollback',
    () async {
      final worker = FakeWorkerV2();
      final web = await Phone.create('linked-web', 'leo', 4);
      final record = await DeviceRecord.create(
        keys: web.keys,
        listId: kListId,
        deviceId: web.id,
        personId: 'leo',
        kind: DeviceKind.web,
      );
      final registry = await (await family.registry.withRecord(record))
          .withVouch(
            await Vouch.create(
              keys: family.leo.keys,
              voucher: await family.leo.record(),
              record: record,
            ),
          );
      final migration = MigrationMetadata()..listId = kListId;
      final (phone, store, _) = await createPhone(
        worker: worker,
        remoteRegistry: registry,
        migration: migration,
      );
      final container = phone.container;
      final sync = container.read(syncControllerProvider.notifier);
      await sync.syncNow();
      await container.read(authorizedProjectionProvider.future);
      await stopPreparingTheCut(worker, phone, migration);
      worker.addCredentialForTesting(
        _syncId,
        web.id,
        web.keys.serviceCredential,
        role: 'web',
      );
      await worker.client().announceCommonFormat(authOf(web), 4);
      // An automatic round would save its own state over this one.
      await sync.waitForCurrentSync();
      final saved = V2SyncState.fromJson(await store.readSyncV2State());
      await store.saveSyncV2State(
        saved.copyWith(minSlotRevisions: {'nora-home/leo-phone': 5}).toJson(),
      );
      final clock = HlcClock(node: web.id, last: common.maxStamp);
      final inbox = await SealedSlot.seal(
        writerKeys: web.keys,
        writer: web.id,
        revision: 1,
        key: family.key,
        policy: policy,
        doc: scopeWith(clock, ['Web']),
      );
      final old = await SealedSlot.seal(
        writerKeys: family.leo.keys,
        writer: family.leo.id,
        revision: 1,
        key: homeKey(),
        policy: policy,
        doc: FamilyDoc.empty(kListId).set(
          clock,
          Collections.gifts,
          'old',
          giftFields('nora-home', 'Viejo'),
        ),
      );
      for (final slot in [inbox, old]) {
        worker.plantRawSlotForTesting(
          _syncId,
          slot.header.personId,
          slot.header.writer,
          encodeBase64Url(slot.bytes),
        );
      }
      // The new slot does not have s0: the displaced one was its sealed copy.
      final both = leoScope(['Bloques', 'Cuento']);
      await upload(
        worker,
        family.leo,
        registry: registry,
        slot: await leoSlot(
          FamilyDoc(
            listId: kListId,
            collections: {
              Collections.gifts: {'s1': both.record(Collections.gifts, 's1')!},
            },
          ),
        ),
      );
      await sync.syncNow();
      await sync.syncNow();
      await container.read(authorizedProjectionProvider.future);
      final disk = await store.readSlots();
      expect(disk.slotOf('nora', web.id), isNull);
      expect(disk.slotOf('nora-home', family.leo.id), isNull);
      expect(disk.slotOf('nora', family.leo.id)!.header.revision, 2);
      expect(paintedTitle(phone), 'Bloques');
      expect(paintedTitle(phone, 's1'), 'Cuento');
    },
  );

  // The gift was for somebody else when the viewer opened it. Whatever the
  // viewer does next is answered as if it were gone: nothing may say that it
  // is now for them.
  for (final action in [
    'save',
    'move',
    'change the giver',
    'change the status',
    'delete',
  ]) {
    test(
      '$action on a gift just moved to the viewer does not tell them',
      () async {
        final (phone, _, _) = await createPhone();
        final container = phone.container;
        final gift = container
            .read(familyFullViewProvider)
            .allGifts
            .singleWhere((g) => g.id == 'public');
        final controller = container.read(familyControllerProvider.notifier);
        await controller.mergeCommon(
          common.set(
            HlcClock(node: family.leo.id, last: common.maxStamp),
            Collections.gifts,
            'public',
            {'recipientId': 'aritz'},
          ),
          fromNode: family.leo.id,
        );
        Gift edited({String? title, String? recipientId}) => Gift(
          id: gift.id,
          recipientId: recipientId ?? gift.recipientId,
          title: title ?? gift.title,
          giverId: gift.giverId,
          plannedCents: gift.plannedCents,
          status: gift.status,
          rawStatus: gift.rawStatus,
          surprise: gift.surprise,
          year: gift.year,
        );
        final before = container
            .read(familyControllerProvider)
            .requireValue
            .doc;
        switch (action) {
          case 'save':
            expect(
              await controller.upsertGiftResult(
                edited(title: 'Tren de madera'),
                original: gift,
              ),
              GiftWriteResult.giftUnavailable,
            );
          case 'move':
            expect(
              await controller.upsertGiftResult(
                edited(recipientId: 'leo'),
                original: gift,
              ),
              GiftWriteResult.giftUnavailable,
            );
          case 'change the giver':
            expect(
              await controller.setGiftGiver(gift.id, null),
              GiftWriteResult.giftUnavailable,
            );
          case 'change the status':
            expect(
              await controller.setGiftStatus(
                gift.id,
                GiftStatus.bought,
                recipientId: gift.recipientId,
              ),
              isFalse,
            );
          case 'delete':
            expect(await controller.deleteGiftWithUndo(gift.id), isFalse);
            expect(await controller.undoDeleteGift(gift.id), isFalse);
        }
        final after = container.read(familyControllerProvider).requireValue.doc;
        expect(after.sameContents(before), isTrue);
      },
    );
  }

  for (final undo in [false, true]) {
    test('a gift moved to the viewer while its deletion waits is kept '
        '${undo ? 'after Undo' : 'without a failure notice'}', () async {
      final (phone, _, _) = await createPhone();
      final container = phone.container;
      final controller = container.read(familyControllerProvider.notifier);
      expect(await controller.deleteGiftWithUndo('public'), isTrue);
      await controller.mergeCommon(
        common.set(
          HlcClock(node: family.leo.id, last: common.maxStamp),
          Collections.gifts,
          'public',
          {'recipientId': 'aritz'},
        ),
        fromNode: family.leo.id,
      );
      if (undo) expect(await controller.undoDeleteGift('public'), isTrue);
      await controller.flushPendingDeletes();
      expect(await controller.visibleGiftDeleteDeadline('public'), isNull);
      final record = container
          .read(familyControllerProvider)
          .requireValue
          .doc
          .record(Collections.gifts, 'public')!;
      expect(record.isDeleted, isFalse);
      expect(record['recipientId'], 'aritz');
      await container.read(authorizedProjectionProvider.future);
      expect(paintedTitle(phone, 'public'), isNull);
    });
  }

  test('choosing the viewer as the recipient still explains why not', () async {
    final (phone, _, _) = await createPhone();
    final container = phone.container;
    final gift = container
        .read(familyFullViewProvider)
        .allGifts
        .singleWhere((g) => g.id == 'public');
    await expectLater(
      container
          .read(familyControllerProvider.notifier)
          .upsertGiftResult(
            Gift(
              id: gift.id,
              recipientId: 'aritz',
              title: gift.title,
              status: gift.status,
              rawStatus: gift.rawStatus,
              surprise: gift.surprise,
              year: gift.year,
            ),
            original: gift,
          ),
      throwsA(
        isA<ProtectedPersonException>().having(
          (e) => e.reason,
          'reason',
          ProtectedPersonReason.ownGiftsHidden,
        ),
      ),
    );
  });

  test(
    'a change of person during a round never shows the new person',
    () async {
      final worker = FakeWorkerV2();
      final (phone, store, _) = await createPhone(worker: worker);
      final container = phone.container;
      final sync = container.read(syncControllerProvider.notifier);
      await sync.syncNow();
      await container.read(authorizedProjectionProvider.future);
      final frames = watchLists(phone);
      await upload(
        worker,
        family.leo,
        slot: await leoSlot(leoScope(['Bloques', 'Cuento'])),
      );
      store
        ..pauseSlotWrite = true
        ..pauseAfterDocWrite = true;
      final round = sync.syncNow();
      await store.savingSlots.future.timeout(const Duration(seconds: 10));
      await container.pump();
      expect(frames.last.$3, containsPair('s0', 'nora'));
      final change = container
          .read(familyControllerProvider.notifier)
          .changeSelfPerson('nora');
      await container.pump();
      store.releaseSlots.complete();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await container.pump();
      store.release.complete();
      await change;
      await round;
      await container.pump();
      await container.read(authorizedProjectionProvider.future);
      await container.pump();
      for (final (self, _, gifts) in frames) {
        if (self == 'nora') expect(gifts.values, isNot(contains('nora')));
      }
      expect(frames.last.$1, 'nora');
    },
  );

  test(
    'waiting for the first RG 4 view hides a former person of this phone',
    () async {
      // Approved as Aritz after having been Nora: the previous format cleared
      // the history, and RG 4 never shows Nora's gifts here.
      final records = {
        family.aritz: await family.aritz.record(seq: 2),
        family.leo: await family.leo.record(),
        family.nora: await family.nora.record(),
      };
      var registry = DeviceRegistry.empty(kListId);
      for (final record in [
        await family.aritz.record(person: 'nora'),
        ...records.values,
      ]) {
        registry = await registry.withRecord(record);
      }
      for (final by in records.keys) {
        for (final other in records.keys) {
          if (by == other) continue;
          registry = await registry.withVouch(
            await Vouch.create(
              keys: by.keys,
              voucher: records[by]!,
              record: records[other]!,
            ),
          );
        }
      }
      expect((await family.aritz.viewOf(registry)).selfApproved, isTrue);
      final (phone, store, _) = await createPhone();
      final container = phone.container;
      await store.saveRegistry(registry);
      container.invalidate(localRegistryReadProvider);
      await container.read(authorizedProjectionProvider.future);
      await container.pump();
      final frames = watchLists(phone);
      expect(frames.last.$3, containsPair('s0', 'nora'));
      final local = (await container.read(Provider(AppSyncV2Local.load)))!;
      final registryRead = store.registryRead = Completer<void>();
      await local.raiseCommonFormatFloor(kCommonEnvelopeV4Version);
      final controller = container.read(familyControllerProvider.notifier);
      await eventually(() {
        container.read(familyViewProvider);
        return controller.usesCommon4IdentityRules;
      });
      await container.pump();
      expect(container.read(isCommonV4ViewProvider), isFalse);
      expect(paintedTitle(phone, 'public'), 'Tren');
      expect(paintedTitle(phone), isNull);
      registryRead.complete();
      await container.read(personViewProvider.future);
      await container.pump();
      expect(frames.where((f) => f.$2 && f.$3.containsValue('nora')), isEmpty);
    },
  );

  test(
    'an RG 4 floor that cannot be saved does not freeze the lists',
    () async {
      final (phone, store, _) = await createPhone();
      final container = phone.container;
      watchLists(phone);
      expect(paintedTitle(phone), 'Bloques');
      final local = (await container.read(Provider(AppSyncV2Local.load)))!;
      store.failFloorWrite = true;
      await expectLater(
        local.raiseCommonFormatFloor(kCommonEnvelopeV4Version),
        throwsStateError,
      );
      await container.pump();
      final controller = container.read(familyControllerProvider.notifier);
      expect(controller.usesCommon4IdentityRules, isFalse);
      await store.saveSlots(
        await family.setOf([
          await SealedSlot.seal(
            writerKeys: family.leo.keys,
            writer: family.leo.id,
            revision: 2,
            key: family.key,
            policy: policy,
            doc: scopeWith(
              HlcClock(node: family.leo.id, last: common.maxStamp),
              ['Puzle'],
            ),
          ),
        ]),
      );
      container.invalidate(localRegistryReadProvider);
      await container.read(authorizedProjectionProvider.future);
      await container.pump();
      expect(paintedTitle(phone), 'Puzle');
    },
  );

  test('a gift withdrawn by the policy of a slot does not come back', () async {
    final worker = FakeWorkerV2();
    final (phone, store, _) = await createPhone(worker: worker);
    final container = phone.container;
    final sync = container.read(syncControllerProvider.notifier);
    await sync.syncNow();
    await container.read(authorizedProjectionProvider.future);
    final frames = watchLists(phone);
    expect(frames.last.$3, contains('public'));
    // This phone has no key, and only the slot says that they are secret.
    Future<SealedSlot> protects(int revision) => SealedSlot.seal(
      writerKeys: family.leo.keys,
      writer: family.leo.id,
      revision: revision,
      key: homeKey(),
      policy: PolicyState(hideOwnGifts: true, rev: 1 + revision),
      doc: FamilyDoc.empty(kListId),
    );
    await upload(worker, family.leo, slot: await protects(1));
    store.paused = true;
    await sync.syncNow();
    for (var i = 0; i < 50; i++) {
      await container.pump();
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await upload(worker, family.leo, slot: await protects(2));
    store.pauseSlotWrite = true;
    final round = sync.syncNow();
    await store.savingSlots.future.timeout(const Duration(seconds: 10));
    await container.pump();
    store.releaseSlots.complete();
    await round;
    store.release.complete();
    await container.read(authorizedProjectionProvider.future);
    await container.pump();
    final gone = frames.indexWhere((f) => !f.$3.containsKey('public'));
    expect(gone, isNonNegative);
    expect(frames.skip(gone).where((f) => f.$3.containsKey('public')), isEmpty);
  });

  test('a withdrawn plan no longer leaves its wish as taken', () async {
    const wishId = 'wish';
    final clock = HlcClock(node: family.leo.id, last: common.maxStamp);
    final doc = common.set(clock, Collections.wishes, wishId, {
      'recipientId': 'nora',
      'authorPersonId': 'nora',
      'suggested': false,
      'title': 'Bicicleta',
      'year': 2026,
    });
    final projection = await authorizedProjectionTask(
      common: doc,
      slots: slots,
      keyring: family.authorizedKeyring,
      view: family.view,
      localScopes: {
        'nora': FamilyDoc.empty(kListId)
            .set(clock, ScopeCollections.wishPlans, 'plan', {
              'recipientId': 'nora',
              'sourceWishId': wishId,
              'claimantPersonId': 'leo',
              'title': 'Bicicleta',
              'status': 'idea',
            }),
      },
      ownPeople: const {'aritz'},
      alone: false,
    )();
    WishPlanState stateIn(AuthorizedProjection p) =>
        p.wishPlanRowsFor('nora').single.state;
    expect(stateIn(projection), WishPlanState.claimed);
    final withheld = projection.withholding(
      people: const {},
      lockedPeople: const {},
      giftIds: const {'plan'},
      hiddenGiftIds: const {},
    );
    expect(withheld.plansByWish, isEmpty);
    expect(stateIn(withheld), WishPlanState.available);
  });

  test(
    'purging a deleted person does not empty the lists of the others',
    () async {
      final worker = FakeWorkerV2();
      final (phone, store, keys) = await createPhone(worker: worker);
      final container = phone.container;
      await keys.saveKeyring(kListId, SurpriseKeyring([family.key, homeKey()]));
      final clock = HlcClock(node: family.leo.id, last: common.maxStamp);
      await store.saveScope(
        'nora-home',
        FamilyDoc.empty(
          kListId,
        ).set(clock, Collections.gifts, 'h', giftFields('nora-home', 'Puzle')),
      );
      container.invalidate(localRegistryReadProvider);
      final sync = container.read(syncControllerProvider.notifier);
      await sync.syncNow();
      await container.read(authorizedProjectionProvider.future);
      final frames = watchLists(phone);
      expect(frames.last.$3.keys, containsAll(['s0', 'h']));
      await upload(
        worker,
        family.leo,
        doc: common.delete(clock, Collections.recipients, 'nora-home'),
      );
      for (var i = 0; i < 2; i++) {
        await sync.syncNow();
        await container.read(authorizedProjectionProvider.future);
        await container.pump();
      }
      expect(
        (await keys.readKeyring(kListId)).people,
        isNot(contains('nora-home')),
      );
      expect(await store.readScope('nora-home'), isNull);
      expect(frames.where((f) => !f.$3.containsKey('s0')), isEmpty);
      expect(frames.last.$3, isNot(contains('h')));
    },
  );

  // -------------------- what the screens say while it is not known who opens

  const secretText = 'Regalos en secreto para';
  const updatingText = 'Actualizando la lista…';

  Override noticeTimer() {
    final frames = Zone.current;
    return giftsNoticeTimerProvider.overrideWithValue(
      (delay, callback) => frames.createTimer(delay, callback),
    );
  }

  /// The person page with the real providers. Every frame that [frames] pumps
  /// is given to [check].
  Future<void> Function(int count) personPage(
    WidgetTester tester,
    FakePhone phone,
    void Function() check,
  ) => (count) async {
    for (var frame = 0; frame < count; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
      check();
    }
  };

  Future<void> waitForProjection(
    WidgetTester tester,
    FakePhone phone, {
    GiftsReadState state = GiftsReadState.ready,
  }) async {
    final budget = Stopwatch()..start();
    while (phone.container.read(giftsReadStateProvider) != state) {
      if (budget.elapsed > const Duration(seconds: 15)) {
        fail('The projection did not reach $state');
      }
      // Let the document task finish without advancing the frame clock.
      await tester.runAsync(() => Future<void>(() {}));
      await tester.pump();
    }
  }

  Future<void> openPage(WidgetTester tester, FakePhone phone, String person) =>
      pumpThemed(
        tester,
        UncontrolledProviderScope(
          container: phone.container,
          child: PersonListScreen(recipientId: person),
        ),
        disableAnimations: true,
      );

  /// Another phone is removed, or [newcomer] asks to join: the new registry
  /// withdraws the projection for as long as the round waits to save the
  /// common.
  Future<({Future<void> round})> withdraw(
    FakePhone phone,
    _PausedProjectionStore store,
    FakeWorkerV2 worker, {
    Phone? newcomer,
  }) async {
    final registry = newcomer != null
        ? await family.registry.withRecord(await newcomer.record())
        : (await revokeDevice(
            registry: family.registry,
            view: family.viewOf(family.leo),
            myKeys: family.leo.keys,
            deviceId: family.nora.id,
          )).registry;
    await upload(
      worker,
      family.leo,
      registry: registry,
      doc: common.set(
        HlcClock(node: family.leo.id, last: common.maxStamp),
        Collections.gifts,
        'public',
        {'title': 'Tren de madera'},
      ),
    );
    store.pauseDocWrite = true;
    final round = phone.container
        .read(syncControllerProvider.notifier)
        .syncNow();
    await store.savingDoc.future.timeout(const Duration(seconds: 10));
    return (round: round);
  }

  testWidgets('a withdrawn list says that it is updating, not that it is '
      'secret for this phone', (tester) async {
    final worker = FakeWorkerV2();
    final timer = noticeTimer();
    final (phone, store, _) = (await tester.runAsync(() async {
      final made = await createPhone(worker: worker, extraOverrides: [timer]);
      await made.$1.container.read(syncControllerProvider.notifier).syncNow();
      await made.$1.container.read(authorizedProjectionProvider.future);
      return made;
    }))!;
    final container = phone.container;
    await openPage(tester, phone, 'nora');
    expect(find.text('Bloques'), findsOneWidget);
    var withdrawn = false;
    var frame = 0;
    final frames = personPage(tester, phone, () {
      expect(find.textContaining(secretText), findsNothing);
      expect(find.byType(SecretBlockCard), findsNothing);
      expect(container.read(lockedPeopleProvider), isNot(contains('nora')));
      expect(container.read(lockedPeopleProvider), contains('aritz'));
      expect(container.read(surprisesBlockPeopleProvider), {'aritz'});
      // Screenshots stay blocked meanwhile.
      expect(
        tester
            .widget<GiftsSecureScope>(find.byType(GiftsSecureScope).first)
            .enabled,
        isTrue,
      );
      if (withdrawn) {
        expect(container.read(giftsReadStateProvider), GiftsReadState.updating);
        expect(container.read(lockedPeopleProvider), {'aritz'});
        expect(paintedTitle(phone), isNull);
        // The rows fade for 200 ms, as in any other change of state.
        if (++frame > 3) expect(find.text('Bloques'), findsNothing);
      }
    });
    final (:round) = (await tester.runAsync(
      () => withdraw(phone, store, worker),
    ))!;
    await tester.pump();
    withdrawn = true;
    await frames(12);
    expect(find.text(updatingText), findsOneWidget);
    withdrawn = false;
    store.releaseDoc.complete();
    await tester.runAsync(() => round);
    await waitForProjection(tester, phone);
    await frames(20);
    expect(find.text('Bloques'), findsOneWidget);
    expect(find.text(updatingText), findsNothing);
    expect(container.read(giftsReadStateProvider), GiftsReadState.ready);
  });

  testWidgets('no screen says that a withdrawn list is secret for this phone', (
    tester,
  ) async {
    final worker = FakeWorkerV2();
    final timer = noticeTimer();
    final (phone, store, _) = (await tester.runAsync(() async {
      common = common.set(
        HlcClock(node: family.aritz.id, last: common.maxStamp),
        Collections.occasions,
        'kings',
        {
          'kind': 'kings',
          'name': 'Reyes',
          'month': 1,
          'day': 6,
          'recurring': true,
          'archived': false,
        },
      );
      final made = await createPhone(worker: worker, extraOverrides: [timer]);
      final container = made.$1.container;
      await container.read(lockControllerProvider.notifier).skipSetup();
      await container.read(syncControllerProvider.notifier).syncNow();
      await container.read(authorizedProjectionProvider.future);
      return made;
    }))!;
    final container = phone.container;
    tester.view
      ..physicalSize = const Size(390, 844)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher
      ..localesTestValue = const [Locale('es', 'ES')]
      ..localeTestValue = const Locale('es', 'ES');
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    // Without native code: nobody answers for the links.
    for (final name in const ['events', 'messages']) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        MethodChannel('com.llfbandit.app_links/$name'),
        (call) async => null,
      );
    }
    await pumpRegalos(tester, phone);
    final (:round) = (await tester.runAsync(
      () => withdraw(phone, store, worker),
    ))!;
    final visited = <String>[];
    for (final path in [
      '/people',
      '/people/nora',
      '/occasions',
      '/occasions/kings',
      '/occasions/budget',
      '/family',
    ]) {
      container.read(routerProvider).go(path);
      await personPage(tester, phone, () {
        // Nora is said to be secret nowhere, and Aritz always is.
        expect(find.textContaining('$secretText Nora'), findsNothing);
        expect(find.text('Bloques'), findsNothing);
        expect(container.read(lockedPeopleProvider), {'aritz'});
      })(12);
      if (find.textContaining('Actualizando').evaluate().isNotEmpty) {
        visited.add(path);
      }
      expect(tester.takeException(), isNull, reason: path);
    }
    // The others have no gift of hers, or no figure to keep a place for.
    expect(visited, containsAll(['/people', '/people/nora', '/family']));
    store.releaseDoc.complete();
    await tester.runAsync(() => round);
    await waitForProjection(tester, phone);
    await personPage(tester, phone, () {})(20);
    container.read(routerProvider).go('/people/nora');
    await personPage(tester, phone, () {})(12);
    expect(find.text('Bloques'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  for (final common4 in [false, true]) {
    final format = common4 ? 'RG 4' : 'the previous format';
    testWidgets('opening the app never says that a list is secret before '
        'knowing it ($format)', (tester) async {
      final timer = noticeTimer();
      final (phone, store, _) = (await tester.runAsync(
        () => createPhone(common4: common4, extraOverrides: [timer]),
      ))!;
      phone.restart();
      final container = phone.container;
      await tester.runAsync(
        () => container.read(familyControllerProvider.future),
      );
      final registryRead = store.registryRead = Completer<void>();
      await openPage(tester, phone, 'nora');
      final frames = personPage(tester, phone, () {
        expect(find.textContaining(secretText), findsNothing);
        expect(container.read(lockedPeopleProvider), isNot(contains('nora')));
        expect(container.read(lockedPeopleProvider), contains('aritz'));
      });
      await frames(12);
      expect(container.read(lockedPeopleProvider), {'aritz'});
      expect(container.read(giftsReadStateProvider), GiftsReadState.updating);
      expect(find.text('Bloques'), findsNothing);
      expect(find.text(updatingText), findsOneWidget);
      registryRead.complete();
      await waitForProjection(tester, phone);
      await frames(20);
      expect(find.text('Bloques'), findsOneWidget);
    });

    testWidgets('the person of this phone is always closed ($format)', (
      tester,
    ) async {
      final timer = noticeTimer();
      final (phone, store, _) = (await tester.runAsync(
        () => createPhone(common4: common4, extraOverrides: [timer]),
      ))!;
      phone.restart();
      final container = phone.container;
      await tester.runAsync(
        () => container.read(familyControllerProvider.future),
      );
      final registryRead = store.registryRead = Completer<void>();
      await openPage(tester, phone, 'aritz');
      final frames = personPage(tester, phone, () {
        expect(find.text('Sorpresas'), findsOneWidget);
        expect(find.textContaining(secretText), findsNothing);
        expect(container.read(lockedPeopleProvider), contains('aritz'));
      });
      await frames(12);
      registryRead.complete();
      await waitForProjection(tester, phone);
      await frames(20);
      expect(container.read(giftsReadStateProvider), GiftsReadState.ready);
    });
  }

  testWidgets('a person this phone cannot open is closed once it is known', (
    tester,
  ) async {
    final timer = noticeTimer();
    final (phone, store, keys) = (await tester.runAsync(
      () => createPhone(extraOverrides: [timer]),
    ))!;
    await tester.runAsync(
      () => keys.saveKeyring(kListId, SurpriseKeyring.empty),
    );
    phone.restart();
    final container = phone.container;
    await tester.runAsync(
      () => container.read(familyControllerProvider.future),
    );
    final registryRead = store.registryRead = Completer<void>();
    await openPage(tester, phone, 'nora');
    await personPage(tester, phone, () {
      expect(find.textContaining(secretText), findsNothing);
      expect(container.read(lockedPeopleProvider), {'aritz'});
    })(12);
    registryRead.complete();
    await waitForProjection(tester, phone);
    await personPage(tester, phone, () {})(20);
    expect(container.read(giftsReadStateProvider), GiftsReadState.ready);
    expect(
      container.read(lockedPeopleProvider),
      containsAll(<String>['aritz', 'nora']),
    );
    expect(find.textContaining('$secretText Nora'), findsOneWidget);
    expect(find.text('Bloques'), findsNothing);
  });

  testWidgets('a list that cannot be read is not said to be secret', (
    tester,
  ) async {
    final timer = noticeTimer();
    final (phone, store, _) = (await tester.runAsync(
      () => createPhone(extraOverrides: [timer]),
    ))!;
    phone.restart();
    final container = phone.container;
    await tester.runAsync(
      () => container.read(familyControllerProvider.future),
    );
    store.failRegistryRead = true;
    await openPage(tester, phone, 'nora');
    await waitForProjection(tester, phone, state: GiftsReadState.unavailable);
    await personPage(tester, phone, () {
      expect(find.textContaining(secretText), findsNothing);
      expect(find.text('Bloques'), findsNothing);
      expect(container.read(lockedPeopleProvider), {'aritz'});
    })(20);
    expect(container.read(giftsReadStateProvider), GiftsReadState.unavailable);
  });

  for (final joins in [false, true]) {
    test('a gift saved while the list is withdrawn never reaches the common '
        '(${joins ? 'a phone asks to join' : 'a phone is removed'})', () async {
      final worker = FakeWorkerV2();
      final (phone, store, _) = await createPhone(worker: worker);
      final container = phone.container;
      final controller = container.read(familyControllerProvider.notifier);
      await container.read(syncControllerProvider.notifier).syncNow();
      await container.read(authorizedProjectionProvider.future);
      final commons = <FamilyDoc>[];
      final sub = container.listen(familyControllerProvider, (_, state) {
        if (state.value case final value?) commons.add(value.doc);
      });
      addTearDown(sub.close);
      final (:round) = await withdraw(
        phone,
        store,
        worker,
        newcomer: joins ? await Phone.create('new-phone', null, 60) : null,
      );
      expect(paintedTitle(phone), isNull);
      expect(container.read(lockedPeopleProvider), {'aritz'});
      Future<Object> save(String id, String person) => controller
          .upsertGiftResult(
            Gift(
              id: id,
              recipientId: person,
              title: 'Sorpresa',
              status: GiftStatus.idea,
              rawStatus: 'idea',
              surprise: false,
              year: 2026,
            ),
          )
          .then<Object>((result) => result, onError: (Object error) => error);
      final added = save('new', 'nora');
      final moved = save('public', 'nora');
      final own = save('own', 'aritz');
      store.releaseDoc.complete();
      await round;
      // Without a phone the key changes, and this one waits for the new key.
      final expected = joins
          ? GiftWriteResult.saved
          : isA<ProtectedPersonException>();
      expect(await added, expected);
      expect(await moved, expected);
      expect(await own, isA<ProtectedPersonException>());
      container.invalidate(authorizedProjectionProvider);
      await container.read(authorizedProjectionProvider.future);
      await container.pump();
      if (joins) {
        expect(paintedTitle(phone, 'new'), 'Sorpresa');
        expect(paintedTitle(phone, 'public'), 'Sorpresa');
      }
      commons.add((await store.load())!.doc);
      for (final doc in commons) {
        expect(jsonEncode(doc.toJson()), isNot(contains('Sorpresa')));
        expect(doc.record(Collections.gifts, 'new'), isNull);
        expect(doc.record(Collections.gifts, 'own'), isNull);
      }
    });
  }

  test('as soon as somebody else joins, the person of this phone is closed, '
      'even without gifts', () async {
    final (phone, store, _) = await createPhone(paired: false);
    final container = phone.container;
    var registry = DeviceRegistry.empty(kListId);
    registry = await registry.withRecord(await family.aritz.record());
    await store.saveRegistry(registry);
    container.invalidate(localRegistryReadProvider);
    await container.read(authorizedProjectionProvider.future);
    final states = <(bool, String?)>[];
    void note(Object? _, Object? _) => states.add((
      container.read(lockedPeopleProvider).contains('aritz'),
      paintedTitle(phone, 'public'),
    ));
    for (final sub in [
      container.listen(lockedPeopleProvider, note),
      container.listen(projectedFamilyDocProvider, note),
    ]) {
      addTearDown(sub.close);
    }
    note(null, null);
    expect(states.single, (false, 'Tren'));
    store.paused = true;
    await store.saveRegistry(family.registry);
    container.invalidate(localRegistryReadProvider);
    await eventually(
      () => container.read(ownHiddenPeopleProvider).contains('aritz'),
    );
    await store.started.future.timeout(const Duration(seconds: 10));
    await container.pump();
    // The new projection is not there yet.
    expect(container.read(authorizedProjectionProvider).isLoading, isTrue);
    expect(states.last, (true, 'Tren'));
    store.release.complete();
    await container.read(authorizedProjectionProvider.future);
    await container.pump();
    expect(states.last, (true, 'Tren'));
  });

  test('a deletion that followed a publication does not stop the sync when the '
      'gift is now for the viewer', () async {
    final worker = FakeWorkerV2();
    final (phone, _, _) = await createPhone(worker: worker);
    final container = phone.container;
    final sync = container.read(syncControllerProvider.notifier);
    await sync.syncNow();
    expect(container.read(syncControllerProvider).phase, SyncPhase.synced);
    final identity = container
        .read(familyControllerProvider)
        .requireValue
        .identity!;
    // The surprise «old» was made public as «public» while its deletion was
    // waiting: the journal remembers both ids.
    final journal = container.read(giftDeleteStoreProvider);
    await journal.save(identity, {
      'old': GiftDeleteIntent(
        expiresAt: DateTime.now().add(const Duration(milliseconds: 1500)),
        recipientId: 'nora-home',
        publishSalt: '',
        publishedId: 'public',
      ),
    });
    container.invalidate(familyControllerProvider);
    await container.read(familyControllerProvider.future);
    final frames = watchLists(phone);
    final clock = HlcClock(node: family.leo.id, last: common.maxStamp);
    final moved = common.set(clock, Collections.gifts, 'public', {
      'recipientId': 'aritz',
    });
    await upload(worker, family.leo, doc: moved);
    await sync.syncNow();
    await eventually(
      () async => (await journal.read(identity)).isEmpty,
      timeout: const Duration(seconds: 15),
      reason: 'the deletion is settled',
    );
    // Later news of the family.
    await upload(
      worker,
      family.leo,
      doc: moved.set(
        clock,
        Collections.gifts,
        'later',
        giftFields('nora-home', 'Puzle'),
      ),
    );
    for (var i = 0; i < 3; i++) {
      await sync.syncNow();
      expect(container.read(syncControllerProvider).phase, SyncPhase.synced);
    }
    await container.read(authorizedProjectionProvider.future);
    await container.pump();
    final record = container
        .read(familyControllerProvider)
        .requireValue
        .doc
        .record(Collections.gifts, 'public')!;
    expect(record.isDeleted, isFalse);
    expect(record['recipientId'], 'aritz');
    expect(paintedTitle(phone, 'later'), 'Puzle');
    for (final (_, _, gifts) in frames) {
      expect(gifts.values, isNot(contains('aritz')));
    }
  });
}
