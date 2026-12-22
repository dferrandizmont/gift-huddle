import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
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
import 'package:regalos/features/family/application/authorized_projection_task.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/family_providers.dart';
import 'package:regalos/features/family/application/person_view_provider.dart';
import 'package:regalos/features/family/presentation/reopened_gift_delete_notice.dart';
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/gifts/presentation/gift_editor_screen.dart';
import 'package:regalos/features/gifts/presentation/person_list_screen.dart';
import 'package:regalos/features/settings/presentation/manage_screens.dart';
import 'package:regalos/features/sharing/application/share_service.dart';
import 'package:regalos/features/sync/application/app_sync_v2_local.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/application/sync_v2_engine.dart';
import 'package:regalos/features/sync/application/v2_health.dart';
import 'package:regalos/features/sync/application/v2_resolution_actions.dart';
import 'package:regalos/features/sync/data/sync_config.dart';
import 'package:regalos/features/sync/data/sync_transport_common.dart';
import 'package:regalos/features/sync/data/sync_transport_v2.dart';
import 'package:regalos/features/sync/domain/sync_status.dart';

import '../helpers/fake_sync_server.dart';
import '../helpers/fake_worker_v2.dart';
import '../helpers/memory_stores.dart';
import '../helpers/pump_app.dart' show mockPrefs, pumpThemed;
import '../sync/protected_harness.dart';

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
  bool failSlotWrite = false;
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
      prefs: worker == null ? null : await mockPrefs(),
      extraOverrides: [
        familyStoreProvider.overrideWithValue(store),
        deviceKeysStoreProvider.overrideWithValue(keys),
        if (worker != null) ...[
          syncTransportProvider.overrideWithValue(FakeSyncServer().connect()),
          syncV2TransportProvider.overrideWithValue(worker.client()),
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
          paired: true,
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

  Future<void> pumpGiftTitles(WidgetTester tester, ProviderContainer container) =>
      tester.pumpWidget(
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
      container.read(familyControllerProvider).requireValue.authorizationRevision,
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
          expect(container.read(authorizedProjectionProvider).isLoading, isTrue);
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

        Future<void> checkFramesUntil(bool Function() done, String reason) async {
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
      final controller = phone.container.read(familyControllerProvider.notifier);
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
          builder: (_, visible, child) => TickerMode(
            enabled: visible,
            child: child!,
          ),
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
      final controller = phone.container.read(familyControllerProvider.notifier);
      await controller.flushPendingDeletes();
      await phone.container.read(authorizedProjectionProvider.future);
    });
    expect(paintedTitle(phone), 'Bloques');
  });

  test('publishing a common deletion keeps the open scope during resealing', () async {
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
    final subscription = container.listen(projectedFamilyDocProvider, (_, doc) {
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
      expect(writing, isTrue, reason: 'The sync round must reseal the open slot');
      await container.pump();
      expect(container.read(authorizedProjectionProvider).isLoading, isTrue);
      expect(frames.last, ('Bloques', true));
    } finally {
      store.releaseSlots.complete();
    }
    await round.timeout(timeout);
    expect(container.read(syncControllerProvider).phase, SyncPhase.synced);
    await container.read(authorizedProjectionProvider.future).timeout(timeout);
    await container.pump();
    expect(frames, everyElement(('Bloques', true)));
  });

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
        final current = container.read(familyControllerProvider).requireValue.doc;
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
        expect(title, findsNothing);
        expect(paintedTitle(phone), isNull);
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
    testWidgets('the open gift editor follows the current projection: $change', (
      tester,
    ) async {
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
        'unrelated' => common.set(clock, Collections.recipients, 'nora-home', {
          'colorIndex': 4,
        }),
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
    });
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

  test('a new device in the same generation does not inherit revocation', () async {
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
    expect(await container.read(syncProjectionRevokedProvider.future), isTrue);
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
    expect(await container.read(syncProjectionRevokedProvider.future), isFalse);
  });

  for (final common4 in [false, true]) {
    final format = common4 ? 'RG 4' : 'RG 1';
    test('giver impact hides surprises after service revocation ($format)', () async {
      final worker = FakeWorkerV2();
      final (phone, _, _) = await createPhone(worker: worker, common4: common4);
      final container = phone.container;
      final controller = container.read(familyControllerProvider.notifier);
      expect(
        (await controller.giverAliasDeleteImpact('nosotros'))
            .affectedGifts.map((gift) => gift.title),
        contains('Bloques'),
      );
      worker.tamper = (_, _, _) => SyncResponse(
        403,
        const {},
        Uint8List.fromList(utf8.encode('{"error":"revoked"}')),
      );
      await container.read(syncControllerProvider.notifier).syncNow();
      expect(
        (await container.read(localRegistryViewProvider.future))!.selfApproved,
        isTrue,
      );
      expect(
        (await controller.giverAliasDeleteImpact('nosotros'))
            .affectedGifts.map((gift) => gift.title),
        isNot(contains('Bloques')),
      );
    });

    test('auxiliary sync hides surprises before saving revocation ($format)', () async {
      final worker = FakeWorkerV2();
      final (phone, store, _) = await createPhone(worker: worker, common4: common4);
      final container = phone.container;
      expect(paintedTitle(phone), 'Bloques');
      final saved = V2SyncState.fromJson(await store.readSyncV2State());
      await store.saveSyncV2State(saved.copyWith(
        health: V2Health(unbackedCredentials: ['unbacked-phone']),
      ).toJson());
      worker.tamper = (_, _, _) => SyncResponse(
        403,
        const {},
        Uint8List.fromList(utf8.encode('{"error":"revoked"}')),
      );
      store.pauseRevocationWrite = true;
      final result = expectLater(
        container.read(v2ResolutionActionsProvider)
            .revokeUnbackedCredential('unbacked-phone'),
        throwsA(isA<V2RevokedException>()),
      );
      try {
        await store.savingRevocation.future.timeout(const Duration(seconds: 5));
        expect(paintedTitle(phone), isNull);
        expect(
          V2SyncState.fromJson(await store.readSyncV2State()).health?.revokedByOthers,
          isFalse,
        );
      } finally {
        store.releaseRevocation.complete();
        await result;
      }
    });
  }

  test('scope deletion signals before removing the protected copy', () async {
    final (phone, store, _) = await createPhone();
    final scope = scopeWith(HlcClock(node: family.aritz.id), ['Bloques']);
    await store.saveScope('nora', scope);
    final local = (await phone.container.read(Provider(AppSyncV2Local.load)))!;
    final changes = <bool>[];
    final tracked = local.trackProjectionChanges(
      ({bool preservesProjection = false}) => changes.add(preservesProjection),
    );
    await tracked.deleteScope('nora');
    await tracked.deleteScope('nora');
    expect(await store.readScope('nora'), isNull);
    expect(changes, [false]);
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
        store.pauseDocWrite = true;
        final round = sync.syncNow();
        try {
          await store.savingDoc.future.timeout(const Duration(seconds: 5));
          expect(
            container.read(syncProjectionWriteProvider).updatingList,
            kListId,
          );
          expect(paintedTitle(phone), isNull);
        } finally {
          store.releaseDoc.complete();
          await round;
        }
        expect(
          container.read(syncProjectionWriteProvider).updatingList,
          isNull,
        );
      },
    );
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
}
