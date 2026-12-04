import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/device_keys.dart';
import 'package:regalos/core/sync/device_registry.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/person_view.dart';
import 'package:regalos/core/sync/protected_envelope.dart';
import 'package:regalos/features/web_device/application/legacy_queue_migration.dart';
import 'package:regalos/features/web_device/application/pending_queue.dart';
import 'package:regalos/features/web_device/application/vault_service.dart';
import 'package:regalos/features/web_device/data/guard_client.dart';
import 'package:regalos/features/web_device/data/vault_store.dart';

import 'fake_guard_server.dart';
import 'test_support.dart';

void main() {
  group('two-tab vault upgrade under Web Lock + IndexedDB v1->v2', () {
    late DateTime time;
    late FakeGuardServer guardServer;
    late GuardClient guardClient;
    late MemoryVaultDatabase db;
    late FakeLockHub lockHub;
    late List<int> credential;

    VaultService makeVault(VaultStore store) => VaultService(
      store: store,
      guard: guardClient,
      crypto: FastTestCrypto(),
      persist: () async => false,
    );

    setUp(() {
      time = DateTime.utc(2026, 12, 2, 10);
      guardServer = FakeGuardServer(now: () => time);
      credential = List<int>.filled(32, 77);
      guardServer.credentials['Bearer ${encodeBase64Url(credential)}'] =
          FakeGuardCredential('AAAAAAAAAAAAAAAAAAAAAA', 'web-nora', 'web');
      guardClient = GuardClient(
        base: Uri.parse('https://example.test'),
        send: (method, uri, {body, headers = const {}}) =>
            guardServer.send(method, uri, body: body, headers: headers),
      );
      db = MemoryVaultDatabase(initialVersion: kLegacyVaultDbVersion);
      lockHub = FakeLockHub();
    });

    Future<void> enrollLegacy(VaultService vault) => vault.enroll(
      pin: '123456',
      syncId: 'AAAAAAAAAAAAAAAAAAAAAA',
      deviceId: 'web-nora',
      data: {
        'listId': 'fam-1',
        'personId': 'nora',
        'credential': encodeBase64Url(credential),
        'familyKey': encodeBase64Url(List<int>.filled(32, 9)),
        'roots': <Object?>[],
        'snapshot': <String, Object?>{},
      },
    );

    test(
      'old tab saves open editor and releases voluntarily before new tab upgrades IndexedDB; old tab cannot overwrite v2',
      () async {
        // Tab 1 (legacy 1.0.10): acquires Web Lock and opens IndexedDB v1.
        final oldPlatform = FakeSessionPlatform(lockHub);
        final oldLease = (await oldPlatform.acquire())!;
        final oldStore = await db.open(version: kLegacyVaultDbVersion);
        final oldVault = makeVault(oldStore);
        final oldQueue = PendingQueue(oldVault);
        await enrollLegacy(oldVault);

        // Tab 2 (new): opens without forcing a version upgrade. Zero versionchange!
        final newPlatform = FakeSessionPlatform(lockHub);
        final newStore = await db.open();
        expect(newStore.schemaVersion, kLegacyVaultDbVersion);
        expect(db.versionChangeEvents, 0);
        final newVault = makeVault(newStore);
        final newQueue = PendingQueue(newVault);
        final coordinator = WebVaultUpgradeCoordinator(
          platform: newPlatform,
          vault: newVault,
          queue: newQueue,
          openUpgradedStore: () => db.open(version: kCurrentVaultDbVersion),
        );

        // While Tab 1 holds the lock (editor open), Tab 2 waits passively:
        // no takeover, no IndexedDB version bump, no versionchange.
        final waiting = await coordinator.upgradeWhenExclusive(pin: '123456');
        expect(waiting.status, WebVaultUpgradeStatus.waitingForOtherTab);
        expect(waiting.lease, isNull);
        expect(db.version, kLegacyVaultDbVersion);
        expect(db.versionChangeEvents, 0);
        expect(lockHub.queuedTakeovers, 0);

        // Tab 1 saves its open editor draft durably and releases voluntarily.
        final clock = HlcClock(node: 'web-nora');
        final draftDelta = FamilyDoc.empty('fam-1').set(
          clock,
          Collections.gifts,
          'g-draft',
          {'recipientId': 'leo', 'title': 'Patines'},
        );
        await WebVaultUpgradeCoordinator.saveAndReleaseLegacyTab(
          vault: oldVault,
          lease: oldLease,
          savePendingWork: () async {
            await oldQueue.add(
              draftDelta,
              inboxPerson: 'leo',
              newGifts: const {'g-draft'},
              giftPeople: const {
                'g-draft': ['leo'],
              },
            );
          },
        );
        expect(oldStore.isClosed, isTrue);

        // Tab 2 now acquires the exclusive Web Lock, upgrades IndexedDB v1 -> v2,
        // unlocks with PIN reading the draft saved by Tab 1, and commits v2 mark.
        final ready = await coordinator.upgradeWhenExclusive(pin: '123456');
        expect(ready.status, WebVaultUpgradeStatus.ready);
        expect(ready.migrated, isTrue);
        expect(ready.lease, isNotNull);
        expect(db.version, kCurrentVaultDbVersion);
        expect(newVault.store.schemaVersion, kCurrentVaultDbVersion);
        expect(newVault.isMigratedVault, isTrue);
        final entries = await newQueue.entries();
        expect(entries, hasLength(1));
        expect(entries.single.inboxPerson, 'leo');
        expect(
          entries.single.delta.record(Collections.gifts, 'g-draft')!['title'],
          'Patines',
        );

        // Old tab regains focus: cannot write through closed handle or reopen v1.
        await expectLater(
          oldStore.read(),
          throwsA(isA<VaultStoreClosedException>()),
        );
        await expectLater(
          db.open(version: kLegacyVaultDbVersion),
          throwsA(isA<VaultStoreVersionException>()),
        );

        await ready.lease!.release();
        await oldPlatform.dispose();
        await newPlatform.dispose();
      },
    );

    test(
      'pending PIN change is recovered across v1->v2 upgrade without losing queue',
      () async {
        final store = await db.open(version: kLegacyVaultDbVersion);
        final vault = makeVault(store);
        final queue = PendingQueue(vault);
        await enrollLegacy(vault);
        final clock = HlcClock(node: 'web-nora');
        await queue.add(
          FamilyDoc.empty('fam-1').set(clock, Collections.gifts, 'g1', {
            'recipientId': 'leo',
            'title': 'Cometa',
          }),
          inboxPerson: 'leo',
          newGifts: const {'g1'},
        );

        // Trigger PIN change: writePending succeeds, guard commits, promotePending fails.
        var writes = 0;
        db.beforeWrite = () {
          writes++;
          if (writes == 2) throw StateError('tab closed before promotePending');
        };
        await expectLater(vault.changePin('654321'), throwsStateError);
        db.beforeWrite = null;
        vault.lock();
        store.close();
        expect((await (await db.open()).read()).pending, isNotNull);

        // New tab upgrades v1 -> v2 and unlocks with the new PIN.
        final platform = FakeSessionPlatform(lockHub);
        final newStore = await db.open();
        final newVault = makeVault(newStore);
        final newQueue = PendingQueue(newVault);
        final coordinator = WebVaultUpgradeCoordinator(
          platform: platform,
          vault: newVault,
          queue: newQueue,
          openUpgradedStore: () => db.open(version: kCurrentVaultDbVersion),
        );
        final result = await coordinator.upgradeWhenExclusive(pin: '654321');
        expect(result.status, WebVaultUpgradeStatus.ready);
        expect(result.migrated, isTrue);
        expect(db.version, kCurrentVaultDbVersion);
        expect((await newVault.store.read()).pending, isNull);
        final entries = await newQueue.entries();
        expect(entries, hasLength(1));
        expect(entries.single.inboxPerson, 'leo');

        await result.lease!.release();
        await platform.dispose();
      },
    );

    test(
      'crash during conversion transaction leaves vault intact and retry is idempotent',
      () async {
        final store = await db.open(version: kLegacyVaultDbVersion);
        final vault = makeVault(store);
        final queue = PendingQueue(vault);
        await enrollLegacy(vault);
        final clock = HlcClock(node: 'web-nora');
        await queue.add(
          FamilyDoc.empty('fam-1').set(clock, Collections.gifts, 'g1', {
            'recipientId': 'leo',
            'title': 'Bici',
          }),
          inboxPerson: 'leo',
          newGifts: const {'g1'},
        );
        vault.lock();
        store.close();

        final platform = FakeSessionPlatform(lockHub);
        final newStore = await db.open();
        final newVault = makeVault(newStore);
        final newQueue = PendingQueue(newVault);
        final coordinator = WebVaultUpgradeCoordinator(
          platform: platform,
          vault: newVault,
          queue: newQueue,
          openUpgradedStore: () => db.open(version: kCurrentVaultDbVersion),
        );

        // Crash right before atomic migration commit.
        db.beforeWrite = () => throw StateError('simulated crash');
        await expectLater(
          coordinator.upgradeWhenExclusive(pin: '123456'),
          throwsStateError,
        );
        db.beforeWrite = null;
        expect(newVault.isMigratedVault, isFalse);
        expect(await newQueue.entries(), hasLength(1));

        // Retry succeeds cleanly; second call is a no-op (idempotent).
        final first = await coordinator.upgradeWhenExclusive(pin: '123456');
        expect(first.status, WebVaultUpgradeStatus.ready);
        expect(first.migrated, isTrue);
        expect(newVault.isMigratedVault, isTrue);
        await first.lease!.release();

        final second = await coordinator.upgradeWhenExclusive(pin: '123456');
        expect(second.status, WebVaultUpgradeStatus.ready);
        expect(second.migrated, isFalse);
        expect(await newQueue.entries(), hasLength(1));
        await second.lease!.release();
        await platform.dispose();
      },
    );
  });

  group('legacy queue & inbox reconciliation for RG 4', () {
    late HlcClock phoneClock;
    late HlcClock webClock;
    late FamilyDoc confirmedRg4;
    late PersonView noraView;
    late RegistryView registryView;

    setUp(() async {
      phoneClock = HlcClock(node: 'aritz-phone');
      webClock = HlcClock(node: 'web-nora');
      confirmedRg4 = FamilyDoc.empty('fam-1')
          .set(phoneClock, Collections.recipients, 'aritz', {
            'name': 'Aritz',
            'colorIndex': 0,
            'archived': false,
          })
          .set(phoneClock, Collections.recipients, 'nora', {
            'name': 'Nora',
            'colorIndex': 1,
            'archived': false,
          })
          .set(phoneClock, Collections.recipients, 'leo', {
            'name': 'Leo',
            'colorIndex': 2,
            'archived': false,
          })
          .set(phoneClock, Collections.policies, 'leo', {
            'hideOwnGifts': true,
            'rev': 1,
          })
          .set(phoneClock, Collections.policies, 'aritz', {
            'hideOwnGifts': false,
            'rev': 1,
          })
          .set(phoneClock, Collections.surprises, 's-existing', {
            'recipientId': 'leo',
            'title': 'Tren',
            'status': 'idea',
            'year': 2026,
            'archived': false,
            'surprise': true,
          })
          .set(phoneClock, Collections.wishes, 'w-leo', {
            'recipientId': 'leo',
            'authorPersonId': 'leo',
            'title': 'Puzzle',
            'suggested': false,
            'year': 2026,
          });

      final noraPhoneKeys = await DeviceKeys.generate();
      final webKeys = await DeviceKeys.generate();
      final noraPhoneRec = await DeviceRecord.create(
        keys: noraPhoneKeys,
        listId: 'fam-1',
        deviceId: 'nora-phone',
        personId: 'nora',
      );
      final webRec = await DeviceRecord.create(
        keys: webKeys,
        listId: 'fam-1',
        deviceId: 'web-nora',
        personId: 'nora',
        kind: DeviceKind.web,
      );
      final reg =
          await (await (await DeviceRegistry.empty(
            'fam-1',
          ).withRecord(noraPhoneRec)).withRecord(webRec)).withVouch(
            await Vouch.create(
              keys: noraPhoneKeys,
              voucher: noraPhoneRec,
              record: webRec,
            ),
          );
      registryView = await reg.viewFor(
        me: 'nora-phone',
        mySigningKey: noraPhoneKeys.publicKeys.signing,
        livePeople: const {'aritz', 'nora', 'leo'},
      );
      noraView = PersonView.fromDoc(
        confirmedRg4,
        PersonViewIdentity.web(
          root: registryView,
          webDeviceId: 'web-nora',
          localPersonId: 'nora',
        ),
      );
      expect(noraView.hasApprovedIdentity, isTrue);
    });

    test(
      'reconciles public, legacy inboxPerson, privateScope, setAside, Undo delete, sent-without-response, delivered, and rejected entries safely',
      () {
        // 1. Public gift for Aritz (hideOwnGifts: false) -> stays public RG 4.
        final publicDelta = FamilyDoc.empty('fam-1').set(
          webClock,
          Collections.gifts,
          'g-pub',
          {
            'recipientId': 'aritz',
            'title': 'Taza',
            'status': 'idea',
            'year': 2026,
            'archived': false,
            'surprise': false,
          },
        );
        final ePublic = PendingEntry(
          'e-public',
          publicDelta,
          giftPeople: const {
            'g-pub': ['aritz'],
          },
        );

        // 2. Legacy 1.0.6 secret gift (publicChange + inboxPerson) sent without
        // response -> MUST move to Collections.surprises (never Collections.gifts)
        // and strip kWebNewField.
        final legacySecretDelta = FamilyDoc.empty('fam-1').set(
          webClock,
          Collections.gifts,
          'g-secret-new',
          {
            'recipientId': 'leo',
            'title': 'Cohete',
            'status': 'idea',
            'year': 2026,
            'archived': false,
            'surprise': true,
            kWebNewField: true,
          },
        );
        final eLegacySecret = PendingEntry(
          'e-secret-unsent',
          legacySecretDelta,
          inboxPerson: 'leo',
          newGifts: const {'g-secret-new'},
          giftPeople: const {
            'g-secret-new': ['leo'],
          },
        );

        // 3. Undo delete on existing secret gift -> converted to surprises
        // tombstone while keeping undoGiftId & publishAfter intact!
        final undoDeadline = DateTime.utc(2026, 12, 2, 10, 0, 7);
        final undoDelta = FamilyDoc.empty('fam-1').delete(
          webClock,
          Collections.gifts,
          's-existing',
        );
        final eUndo = PendingEntry(
          'e-undo-secret',
          undoDelta,
          inboxPerson: 'leo',
          undoGiftId: 's-existing',
          publishAfter: undoDeadline,
          giftPeople: const {
            's-existing': ['leo'],
          },
        );

        // 4. Wish plan in inbox where phone declared s[web] WITHOUT ps[web]:
        // MUST NOT be dropped; converts to RG 4 wishPlans.
        final planDelta = FamilyDoc.empty('fam-1').set(
          webClock,
          ScopeCollections.wishPlans,
          'p-leo-1',
          {
            'recipientId': 'leo',
            'sourceWishId': 'w-leo',
            'claimantPersonId': 'nora',
            'title': 'Puzzle',
            'status': 'decided',
          },
        );
        final ePlanUnconfirmed = PendingEntry(
          'e-plan-no-ps',
          planDelta,
          kind: PendingKind.privateScope,
          inboxPerson: 'leo',
          newPlans: const {'p-leo-1'},
        );

        // 5. Wish plan in inbox where phone declared BOTH s[web] and ps[web]:
        // retired ONCE as delivered.
        final planDeliveredDelta = FamilyDoc.empty('fam-1').set(
          webClock,
          ScopeCollections.wishPlans,
          'p-leo-delivered',
          {
            'recipientId': 'leo',
            'sourceWishId': 'w-leo',
            'claimantPersonId': 'nora',
            'title': 'Puzzle',
            'status': 'decided',
          },
        );
        final ePlanDelivered = PendingEntry(
          'e-plan-with-ps',
          planDeliveredDelta,
          kind: PendingKind.privateScope,
          inboxPerson: 'leo',
          newPlans: const {'p-leo-delivered'},
        );

        // 6. Secret gift in inbox declared delivered (s[web]) whose gift was
        // compacted in RG 4 -> retired ONCE, never resurrected!
        final compactedGiftDelta = FamilyDoc.empty('fam-1').set(
          webClock,
          Collections.gifts,
          'g-compacted',
          {'recipientId': 'leo', 'title': 'Ya borrado'},
        );
        final eDeliveredCompacted = PendingEntry(
          'e-delivered-compacted',
          compactedGiftDelta,
          inboxPerson: 'leo',
          newGifts: const {'g-compacted'},
        );

        // 7. Secret gift in inbox rejected by phone (x[web]) -> retired ONCE as
        // rejected, never applied to RG 4.
        final rejectedDelta = FamilyDoc.empty('fam-1').set(
          webClock,
          Collections.gifts,
          'g-rejected',
          {'recipientId': 'leo', 'title': 'Rechazado'},
        );
        final eRejected = PendingEntry(
          'e-rejected',
          rejectedDelta,
          inboxPerson: 'leo',
          newGifts: const {'g-rejected'},
        );

        // 8. Private entry with lost classification (missing inboxPerson) ->
        // MUST stay set aside, NEVER published as public gift!
        final eLostClassification = PendingEntry(
          'e-lost-class',
          FamilyDoc.empty('fam-1').set(
            webClock,
            Collections.gifts,
            'g-orphan',
            {'recipientId': 'leo', 'title': 'Sin clasificar'},
          ),
          kind: PendingKind.privateScope,
          inboxPerson: null,
        );

        // 9. Already set-aside entry -> preserved encrypted & setAside.
        final eSetAside = PendingEntry(
          'e-aside',
          FamilyDoc.empty('fam-1').set(
            webClock,
            Collections.gifts,
            'g-aside',
            {'recipientId': 'leo', 'title': 'Apartado'},
          ),
          setAside: true,
        );

        // 10. Public entry touching a protected person -> set aside, NEVER
        // published to Collections.gifts!
        final ePublicLeakAttempt = PendingEntry(
          'e-public-leak',
          FamilyDoc.empty('fam-1').set(
            webClock,
            Collections.gifts,
            'g-leak',
            {'recipientId': 'leo', 'title': 'No filtrar'},
          ),
          giftPeople: const {
            'g-leak': ['leo'],
          },
        );

        // 11. Plan with forged claimantPersonId != nora -> set aside!
        final eBadClaimant = PendingEntry(
          'e-bad-claimant',
          FamilyDoc.empty('fam-1').set(
            webClock,
            ScopeCollections.wishPlans,
            'p-forged',
            {
              'recipientId': 'leo',
              'sourceWishId': 'w-leo',
              'claimantPersonId': 'aritz',
              'title': 'Puzzle',
              'status': 'decided',
            },
          ),
          kind: PendingKind.privateScope,
          inboxPerson: 'leo',
          newPlans: const {'p-forged'},
        );

        final history = <String, List<WebInboxRecord>>{
          'leo': const [
            // Rev 1: delivered without ps (s only)
            WebInboxRecord(
              epoch: 1,
              revision: 1,
              ids: {'e-plan-no-ps', 'e-delivered-compacted'},
            ),
            // Rev 2: delivered with ps
            WebInboxRecord(epoch: 1, revision: 2, ids: {'e-plan-with-ps'}),
            // Rev 3: rejected by x[web]
            WebInboxRecord(epoch: 1, revision: 3, ids: {'e-rejected'}),
          ],
        };
        final outcomes = <String, List<WebInboxOutcome>>{
          'leo': const [
            // Phone A saw rev 1 (no ps), Phone B saw rev 2 (with ps), Phone C rejected rev 3.
            WebInboxOutcome(
              phoneDeviceId: 'nora-phone-old',
              seen: SlotVersion(1, 1),
              wishPlansCapable: false,
            ),
            WebInboxOutcome(
              phoneDeviceId: 'nora-phone-new',
              seen: SlotVersion(1, 2),
              planSeen: SlotVersion(1, 2),
              wishPlansCapable: true,
            ),
            WebInboxOutcome(
              phoneDeviceId: 'nora-phone-rej',
              seen: SlotVersion(1, 3),
              rejected: SlotVersion(1, 3),
              wishPlansCapable: true,
            ),
          ],
        };

        final result = reconcileLegacyWebQueue(
          entries: [
            ePublic,
            eLegacySecret,
            eUndo,
            ePlanUnconfirmed,
            ePlanDelivered,
            eDeliveredCompacted,
            eRejected,
            eLostClassification,
            eSetAside,
            ePublicLeakAttempt,
            eBadClaimant,
          ],
          confirmedRg4: confirmedRg4,
          personView: noraView,
          inboxHistory: history,
          inboxOutcomes: outcomes,
          blockedPeople: const {'leo'},
          ownPeople: const {'nora'},
          registryView: registryView,
        );

        // Public gift -> commonV4 in Collections.gifts.
        final convPublic = result.entryUpdates['e-public']!;
        expect(convPublic.commonV4, isTrue);
        expect(convPublic.delta.record(Collections.gifts, 'g-pub'), isNotNull);

        // Legacy secret gift -> Collections.surprises (NEVER gifts!), _new stripped.
        final convSecret = result.entryUpdates['e-secret-unsent']!;
        expect(convSecret.commonV4, isTrue);
        expect(convSecret.inboxPerson, isNull);
        expect(convSecret.legacyInboxPerson, 'leo');
        expect(
          convSecret.delta.collections[Collections.gifts] ?? const {},
          isEmpty,
        );
        final surpriseRec = convSecret.delta.record(
          Collections.surprises,
          'g-secret-new',
        )!;
        expect(surpriseRec['title'], 'Cohete');
        expect(surpriseRec.fields.containsKey(kWebNewField), isFalse);

        // Undo delete -> converted to Collections.surprises, undo metadata kept!
        final convUndo = result.entryUpdates['e-undo-secret']!;
        expect(convUndo.commonV4, isTrue);
        expect(convUndo.undoGiftId, 's-existing');
        expect(convUndo.publishAfter, undoDeadline);
        expect(
          convUndo.delta.record(Collections.surprises, 's-existing')!.isDeleted,
          isTrue,
        );
        expect(isEntryCoveredByConfirmedRg4(convUndo, confirmedRg4), isFalse);

        // A receipt requires confirmed contents or an authenticated
        // rejection. Even an exact s/ps alone does not cover a delta.
        for (final id in [
          'e-plan-no-ps',
          'e-plan-with-ps',
          'e-delivered-compacted',
        ]) {
          expect(result.entryUpdates, isNot(contains(id)));
          expect(result.acknowledgements, isNot(contains(id)));
        }
        expect(result.entryUpdates['e-rejected']!.setAside, isTrue);
        expect(
          result.acknowledgements['e-rejected'],
          containsPair('rejected', true),
        );
        expect(result.discardedCount, 1);
        expect(result.deliveredCount, 0);

        // Lost classification, public leak attempt, bad claimant -> all setAside!
        expect(result.entryUpdates['e-lost-class']!.setAside, isTrue);
        expect(result.entryUpdates['e-public-leak']!.setAside, isTrue);
        expect(result.entryUpdates['e-bad-claimant']!.setAside, isTrue);
        expect(result.entryUpdates.containsKey('e-aside'), isFalse);
        expect(result.setAsideCount, 4);
        expect(result.clearLegacyInboxHistory, isFalse);

        // Verify entry retirement only once confirmed RG 4 covers the delta.
        expect(isEntryCoveredByConfirmedRg4(convSecret, confirmedRg4), isFalse);
        final afterPublish = confirmedRg4.merge(convSecret.delta);
        expect(isEntryCoveredByConfirmedRg4(convSecret, afterPublish), isTrue);
      },
    );
  });
}
