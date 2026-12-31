// Emparejamiento v2 en la app, de punta a punta: dos móviles que estaban
// emparejados en v1 vuelven a conectarse; el que invita migra, el que entra
// fusiona su copia v1 y, cuando los dos están en v2, se olvida la clave antigua.
//
// 1.0.6: cada vuelta también protege sola a quien tiene móvil (claves y
// slots nuevos), así que las cadenas de varios móviles tardan más.
@Timeout(Duration(minutes: 2))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/device/device_name.dart';
import 'package:regalos/core/prefs/shared_preferences_provider.dart';
import 'package:regalos/core/sync/common_envelope_v4.dart';
import 'package:regalos/core/sync/device_keys.dart';
import 'package:regalos/core/sync/device_registry.dart';
import 'package:regalos/core/sync/access_policy.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/pairing_v2.dart';
import 'package:regalos/core/sync/person_view.dart';
import 'package:regalos/core/sync/protected_doc.dart';
import 'package:regalos/core/sync/protected_envelope.dart';
import 'package:regalos/core/sync/wish_boundary.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/protection_providers.dart';
import 'package:regalos/features/family/application/person_view_provider.dart';
import 'package:regalos/features/family/application/self_recipient_provider.dart';
import 'package:regalos/features/family/data/generation_store.dart';
import 'package:regalos/features/family/data/generation_storage.dart'
    show
        generationDirectoryKey,
        recoveryWorkspaceAgeFile,
        confirmedEraseFile,
        LegacyFamilyStorage;
import 'package:regalos/features/family/data/family_index.dart';
import 'package:regalos/features/family/data/family_removal.dart';
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/data/storage.dart';
import 'package:regalos/features/family/data/storage_native.dart';
import 'package:regalos/features/family/data/storage_providers.dart';
import 'package:regalos/features/family/domain/family_errors.dart';
import 'package:regalos/features/sharing/application/pairing_service.dart';
import 'package:regalos/features/settings/application/erase_all.dart';
import 'package:regalos/features/sync/application/app_sync_v2_local.dart';
import 'package:regalos/features/sync/application/family_device_rows.dart';
import 'package:regalos/features/sync/application/family_devices.dart'
    show FamilyDeviceRow, localView;
import 'package:regalos/features/sync/application/identity_rules_provider.dart'
    show identityRulesProvider;
import 'package:regalos/features/sync/application/migration_v2.dart';
import 'package:regalos/features/sync/application/pairing_v2_controller.dart';
import 'package:regalos/features/sync/application/pairing_v2_flow.dart';
import 'package:regalos/features/sync/application/recovery_providers.dart'
    show recoveryApplicationProvider, recoveryTransportProvider;
import 'package:regalos/features/sync/application/surprise_migration.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/application/sync_v2_engine.dart';
import 'package:regalos/features/sync/application/v2_family_lock.dart';
import 'package:regalos/features/sync/application/v2_health_provider.dart';
import 'package:regalos/features/sync/data/http_sync_clock.dart';
import 'package:regalos/features/sync/data/sync_config.dart';
import 'package:regalos/features/sync/data/recovery_transport.dart';
import 'package:regalos/features/sync/data/sync_transport.dart';
import 'package:regalos/features/sync/data/sync_transport_common.dart';
import 'package:regalos/features/sync/data/sync_transport_v2.dart';
import 'package:regalos/features/sync/domain/sync_keys.dart';
import 'package:regalos/features/sync/domain/sync_status.dart';
import 'package:regalos/features/sync/invites/invite_link.dart';
import 'package:regalos/features/sync/presentation/sync_texts.dart';
import 'package:regalos/features/web_device/application/pending_queue.dart';
import 'package:regalos/features/web_device/application/vault_service.dart';
import 'package:regalos/features/web_device/application/web_pairing_guest.dart';
import 'package:regalos/features/web_device/application/web_sync_engine.dart';
import 'package:regalos/features/web_device/data/guard_client.dart';
import 'package:regalos/features/web_device/data/vault_store.dart';
import 'package:regalos/l10n/app_localizations_en.dart';

import '../helpers/legacy_family_fixture.dart';
import '../helpers/inherited_phone.dart' show FaultyFiles, FaultySecrets;
import '../helpers/fake_sync_server.dart';
import '../helpers/host_person.dart';
import '../helpers/fake_worker_v2.dart';
import '../helpers/memory_stores.dart';
import '../helpers/pump_app.dart';
import '../web_device/test_support.dart' show FastTestCrypto;

import 'recovery_engine_test.dart' show RecoveryWorker;
import 'sync_harness.dart';

void main() {
  // Los escenarios heredados cubren el salto desde 1.0.10. Los casos con RG 4 fijan su formato al preparar la familia.
  setUp(useLegacyFamilyFormat);
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeSyncServer v1;
  late FakeWorkerV2 worker;

  setUp(() {
    v1 = FakeSyncServer();
    worker = FakeWorkerV2();
  });

  Future<FakePhone> phone({
    String deviceModel = '',
    FileStore? disk,
    MemoryFileStore? files,
    MemorySecretStore? secrets,
    V2FamilyLock? lock,
    SyncTiming timing = kFastTiming,
    SyncV2Transport? transport,
    RecoveryTransport? recovery,
    Duration Function()? monotonic,
    SyncTransport? legacyTransport,
  }) async {
    final prefs = await mockPrefs();
    final p = FakePhone(
      prefs: prefs,
      files: files,
      secrets: secrets,
      syncHost: null,
      monotonic: monotonic,
      extraOverrides: [
        suggestedDeviceNameProvider.overrideWith((ref) async => deviceModel),
        if (lock != null) v2FamilyLockProvider.overrideWithValue(lock),
        if (disk != null)
          familyStoreProvider.overrideWith(
            (ref) => FamilyStore(
              secrets: ref.watch(secretStoreProvider),
              files: disk,
              deviceKeys: ref.watch(deviceKeysStoreProvider),
            ),
          ),
        syncHostProvider.overrideWithValue(kTestHost),
        // Las invitaciones, en el mismo origen que el servidor de pruebas.
        invitationOriginProvider.overrideWithValue(''),
        syncTransportProvider.overrideWithValue(
          legacyTransport ?? v1.connect(),
        ),
        syncV2TransportProvider.overrideWithValue(transport ?? worker.client()),
        if (recovery != null)
          recoveryTransportProvider.overrideWithValue(recovery),
        syncTimingProvider.overrideWithValue(timing),
      ],
    );
    addTearDown(p.dispose);
    p.container.read(syncControllerProvider);
    p.container.read(sharedPreferencesProvider);
    return p;
  }

  Set<String> titles(FakePhone p) => {
    for (final g
        in p.container.read(familyControllerProvider).value!.fullView.gifts)
      g.title,
  };

  Future<FakePhone> threeV1Phones({FileStore? disk, V2FamilyLock? lock}) async {
    final a = await phone(disk: disk, lock: lock);
    final fam = a.container.read(familyControllerProvider.notifier);
    await a.container.read(familyControllerProvider.future);
    await fam.createFamily(deviceName: 'Aritz');
    for (final name in ['Aritz', 'Nora', 'Leo']) {
      await fam.upsertRecipient(
        Recipient(
          id: name.toLowerCase(),
          name: name,
          colorIndex: 0,
          archived: false,
        ),
      );
    }
    await fam.setSelfRecipient('aritz');
    final identity = a.container
        .read(familyControllerProvider)
        .value!
        .identity!;
    for (final name in ['Nora', 'Leo']) {
      final other = await phone();
      await other.container.read(familyControllerProvider.future);
      final family = other.container.read(familyControllerProvider.notifier);
      await family.joinFamily(
        payload: PairingPayload(
          listId: identity.listId,
          key: fam.familyKey!,
          deviceName: 'Aritz',
        ),
        deviceName: name,
      );
      await family.upsertRecipient(
        Recipient(
          id: name.toLowerCase(),
          name: name,
          colorIndex: 0,
          archived: false,
        ),
      );
      await family.upsertGift(
        Gift(
          id: 'gift-${name.toLowerCase()}',
          recipientId: name.toLowerCase(),
          title: 'Libro',
          status: GiftStatus.idea,
          rawStatus: 'idea',
          surprise: false,
          year: 2026,
        ),
      );
      await other.container.read(syncControllerProvider.notifier).syncNow();
    }
    await fam.markPaired(peerName: 'Leo');
    await a.container.read(syncControllerProvider.notifier).syncNow();
    expect(
      writerNodesOf(a.container.read(familyControllerProvider).value!.doc),
      hasLength(3),
    );
    return a;
  }

  test('migrar tres móviles con Yo y volver a invitar', () async {
    final a = await threeV1Phones();
    await hostWithPerson(a);
    final host = a.container.read(pairingV2HostProvider.notifier);
    await host.start(guestPerson: kGuestGiver);
    await host.confirmMigration();
    expect(
      a.container.read(pairingV2HostProvider).phase,
      PairingV2HostPhase.waiting,
    );
    await host.cancel();
    await host.start(guestPerson: kGuestGiver);
    expect(
      a.container.read(pairingV2HostProvider).phase,
      PairingV2HostPhase.waiting,
    );
    await host.cancel();
  });

  test('un start interrumpido tras crear la lista se recupera al reabrir '
      'limpiando la copia temporal y estrenando generación', () async {
    final dir = await Directory.systemTemp.createTemp('regalos_pairing_retry');
    addTearDown(() => dir.delete(recursive: true));
    var interrupted = false;
    final disk = DirectoryFileStore(
      () async => dir,
      excludeFromBackupHook: (path) async {
        if (interrupted &&
            path.endsWith('family.registry.tmp') &&
            (worker.calls['GET list'] ?? 0) > 0) {
          throw const FileSystemException(
            'detalle privado que nunca debe registrarse',
          );
        }
      },
    );
    final a = await threeV1Phones(disk: disk);
    interrupted = true;
    await hostWithPerson(a);
    final host = a.container.read(pairingV2HostProvider.notifier);
    await host.start(guestPerson: kGuestGiver);
    await host.confirmMigration();
    final failed = a.container.read(pairingV2HostProvider);
    expect(failed.phase, PairingV2HostPhase.failed);
    expect(failed.notReady, isFalse);
    expect(failed.failureCode, 'sync:FileSystemException');
    final leftover = File(
      '${dir.path}${Platform.pathSeparator}family.registry.tmp',
    );
    expect(await leftover.exists(), isTrue);
    final store = a.container.read(familyStoreProvider);
    final identity = (await store.readSyncV2())!;
    final key = a.container.read(familyControllerProvider.notifier).familyKey!;
    final legacy = await store.readLegacyV1();
    expect(V2SyncState.fromJson(await store.readSyncV2State()).created, isTrue);
    expect(worker.calls['POST invites'] ?? 0, 0);
    final puts = worker.calls['PUT list'];
    expect(LegacyV1.fromJson(legacy).nodes, hasLength(3));
    await a.container.read(syncControllerProvider.notifier).syncNow();
    a.restart();
    await a.container.read(familyControllerProvider.future);
    interrupted = false;
    a.container.read(syncControllerProvider);
    await eventually(
      () async =>
          (await a.container.read(familyStoreProvider).readSyncV2())!.syncId !=
          identity.syncId,
      reason: 'startup removes the interrupted invitation copy',
    );
    await hostWithPerson(a);
    final retry = a.container.read(pairingV2HostProvider.notifier);
    await Future.wait([
      retry.start(guestPerson: kGuestGiver),
      a.container.read(syncControllerProvider.notifier).syncNow(),
    ]);
    expect(
      a.container.read(pairingV2HostProvider).phase,
      PairingV2HostPhase.waiting,
    );
    expect(a.container.read(pairingV2HostProvider).failureCode, isNull);
    final restored = a.container.read(familyStoreProvider);
    expect((await restored.readSyncV2())!.syncId, isNot(identity.syncId));
    expect(worker.hasList(identity.syncId), isFalse);
    expect(
      a.container
          .read(familyControllerProvider)
          .value!
          .identity!
          .selfRecipientId,
      'aritz',
    );
    expect(
      a.container.read(familyControllerProvider.notifier).familyKey,
      isNot(key),
    );
    expect((await restored.readRegistry())!.records.single.personId, 'aritz');
    expect(await restored.readLegacyV1(), legacy);
    expect(titles(a), {'Libro'});
    expect(await leftover.exists(), isFalse);
    expect(
      worker.calls['PUT list'],
      greaterThan(puts!),
      reason: 'creates the fresh generation for the new invitation',
    );
    await retry.cancel();
  });

  test('invitar tras migrar mientras otra vuelta v2 guarda el registro '
      'en disco', () async {
    final dir = await Directory.systemTemp.createTemp('regalos_pairing');
    addTearDown(() => dir.delete(recursive: true));
    Completer<void>? writing;
    Completer<void>? resume;
    final disk = DirectoryFileStore(
      () async => dir,
      excludeFromBackupHook: (path) async {
        if (path.endsWith('family.registry.tmp') && writing != null) {
          final signal = writing!;
          writing = null;
          signal.complete();
          await resume!.future;
        }
      },
    );
    final lock = _ObservedFamilyLock();
    final a = await threeV1Phones(disk: disk, lock: lock);
    await hostWithPerson(a);
    final host = a.container.read(pairingV2HostProvider.notifier);
    await host.start(guestPerson: kGuestGiver);
    await host.confirmMigration();
    expect(
      a.container.read(pairingV2HostProvider).phase,
      PairingV2HostPhase.waiting,
    );
    await host.cancel();
    // Cancelar sin nadie nuevo borra la lista y estrena generación (hallazgo
    // 14): la vuelta que sigue al cambio de clave acaba antes de la carrera.
    await a.container.read(syncControllerProvider.notifier).syncNow();
    final store = a.container.read(familyStoreProvider);
    final before = (await store.readSyncV2())!;
    final registry = (await store.readRegistry())!;
    expect(registry.records.single.personId, 'aritz');
    writing = Completer<void>();
    final entered = writing!.future;
    resume = Completer<void>();
    final retry = host.start(guestPerson: kGuestGiver);
    await entered;
    final requested = lock.nextRequest();
    final background = a.container
        .read(syncControllerProvider.notifier)
        .syncNow();
    // La vuelta de fondo ya ha pedido la cola que mantiene el anfitrión.
    await requested;
    resume.complete();
    await Future.wait([retry, background]);
    final state = a.container.read(pairingV2HostProvider);
    expect(state.phase, PairingV2HostPhase.waiting, reason: state.failureCode);
    expect((await store.readSyncV2())!.syncId, before.syncId);
    expect((await store.readRegistry())!.sameAs(registry), isTrue);
    await host.cancel();
  });

  // Sin sondeos ni debounce durante las carreras: cada paso lo dispara la prueba.
  const manualTiming = SyncTiming(
    debounce: Duration(days: 1),
    invitePoll: Duration(days: 1),
    inviteHostPoll: Duration(days: 1),
  );

  Future<(FakePhone, PairingV2Guest)> readyToApprove({
    required _ObservedFamilyLock lock,
    required _RegistryDisk disk,
    required _VersionSecrets secrets,
    SyncV2Transport? transport,
  }) async {
    final a = await phone(
      disk: disk,
      secrets: secrets,
      lock: lock,
      timing: manualTiming,
      transport: transport,
    );
    await a.container.read(familyControllerProvider.future);
    await a.container
        .read(familyControllerProvider.notifier)
        .createFamily(deviceName: 'Aritz');
    await hostWithPerson(a);
    final host = a.container.read(pairingV2HostProvider.notifier);
    await host.start(guestPerson: kGuestGiver);
    await a.container.read(syncControllerProvider.notifier).syncNow();
    final link = a.container.read(pairingV2HostProvider).link!;
    final guest = await PairingV2Guest.open(
      transport: worker.client(),
      inviteId: link.substring(link.indexOf('#') + 1),
      keys: await DeviceKeys.generate(),
      deviceIdFor: (_, _) => 'leo-phone',
    );
    await guest.answer(personId: kGuestGiver);
    await host.check();
    expect(await guest.code(), a.container.read(pairingV2HostProvider).code);
    guest.confirmCode();
    return (a, guest);
  }

  for (final pauseAt in ['registry', 'state', 'stale']) {
    test('cola v2: $pauseAt conserva R+Leo y la versión N+1', () async {
      final lock = _ObservedFamilyLock();
      final disk = _RegistryDisk();
      final secrets = _VersionSecrets();
      var collide = false;
      var sawStale = false;
      final client = SyncV2Client(
        base: Uri.parse('https://sync.test'),
        sendRequest: (method, uri, {body, headers = const {}}) async {
          if (collide && method == 'PUT') {
            collide = false;
            // Otra petición publica N+1 antes del PUT condicional de N.
            final other = await worker.send(
              method,
              uri,
              body: body,
              headers: headers,
            );
            expect(other.status, 200);
          }
          final response = await worker.send(
            method,
            uri,
            body: body,
            headers: headers,
          );
          if (response.status == 412) sawStale = true;
          return response;
        },
        openSocket: worker.socket,
      );
      final (a, guest) = await readyToApprove(
        lock: lock,
        disk: disk,
        secrets: secrets,
        transport: client,
      );
      if (pauseAt == 'stale') {
        await a.container
            .read(familyControllerProvider.notifier)
            .upsertRecipient(
              const Recipient(
                id: 'nora',
                name: 'Nora',
                colorIndex: 0,
                archived: false,
              ),
            );
        collide = true;
      }
      final store = a.container.read(familyStoreProvider);
      final registries = <Set<String>>[];
      disk.afterRegistry = () async {
        registries.add({
          for (final record in (await store.readRegistry())!.records)
            record.deviceId,
        });
      };
      final gate = _WriteGate();
      addTearDown(gate.release);
      if (pauseAt == 'registry') {
        disk.gate = gate;
      } else {
        secrets.gate = gate;
      }
      final background = a.container
          .read(syncControllerProvider.notifier)
          .syncNow();
      await gate.entered.future;
      final requested = lock.nextRequest();
      final approval = a.container
          .read(pairingV2HostProvider.notifier)
          .confirm();
      // Con cola, confirm está esperando; sin ella completa antes de soltar
      // la escritura vieja. El mismo escenario reproduce ambas implementaciones.
      await Future.any([requested, approval]);
      gate.release();
      await Future.wait([background, approval]);
      await a.container.read(syncControllerProvider.notifier).syncNow();
      expect(
        a.container.read(pairingV2HostProvider).phase,
        PairingV2HostPhase.done,
      );
      expect(await guest.finish(), isNotNull);
      final firstGuest = registries.indexWhere((r) => r.contains('leo-phone'));
      expect(firstGuest, greaterThanOrEqualTo(0));
      expect(
        registries.skip(firstGuest).every((r) => r.contains('leo-phone')),
        isTrue,
        reason: 'ninguna escritura posterior pierde la incorporación',
      );
      if (pauseAt == 'stale') expect(sawStale, isTrue);
      expect(secrets.versions, isNotEmpty);
      for (var i = 1; i < secrets.versions.length; i++) {
        expect(
          secrets.versions[i],
          greaterThanOrEqualTo(secrets.versions[i - 1]),
          reason: 'la versión recordada nunca baja: ${secrets.versions}',
        );
      }
      final identity = (await store.readSyncV2())!;
      expect(
        V2SyncState.fromJson(await store.readSyncV2State()).version,
        worker.versionOf(identity.syncId),
      );
    });
  }

  test('cola v2: aprobar mantiene el turno hasta guardar la versión', () async {
    final lock = _ObservedFamilyLock();
    final gate = _WriteGate();
    addTearDown(gate.release);
    final client = SyncV2Client(
      base: Uri.parse('https://sync.test'),
      sendRequest: (method, uri, {body, headers = const {}}) async {
        final response = await worker.send(
          method,
          uri,
          body: body,
          headers: headers,
        );
        if (method == 'POST' && uri.path.endsWith('/approve')) {
          await gate.pause();
        }
        return response;
      },
      openSocket: worker.socket,
    );
    final (a, guest) = await readyToApprove(
      lock: lock,
      disk: _RegistryDisk(),
      secrets: _VersionSecrets(),
      transport: client,
    );
    final approval = a.container.read(pairingV2HostProvider.notifier).confirm();
    await gate.entered.future;
    final gets = worker.calls['GET list'];
    final requested = lock.nextRequest();
    final background = a.container
        .read(syncControllerProvider.notifier)
        .syncNow();
    await Future.any([requested, background]);
    final getsWhileApproving = worker.calls['GET list'];
    gate.release();
    await Future.wait([background, approval]);
    expect(
      getsWhileApproving,
      gets,
      reason: 'el fondo espera a guardar la aprobación',
    );
    expect(await guest.finish(), isNotNull);
  });

  test(
    'el invitado conserva fase y tipo de error sin detalles privados',
    () async {
      final a = await threeV1Phones();
      await hostWithPerson(a);
      final host = a.container.read(pairingV2HostProvider.notifier);
      await host.start(guestPerson: kGuestGiver);
      await host.confirmMigration();
      final link = a.container.read(pairingV2HostProvider).link!;
      final b = await phone();
      await b.container.read(familyControllerProvider.future);
      worker.tamper = (method, uri, response) {
        if (uri.path.endsWith('/offer')) {
          throw StateError('detalle privado que nunca debe registrarse');
        }
        return response;
      };
      final guest = b.container.read(pairingV2GuestProvider.notifier);
      await guest.begin(link.substring(link.indexOf('#') + 1));
      final failed = b.container.read(pairingV2GuestProvider);
      expect(failed.phase, PairingV2GuestPhase.failed);
      expect(failed.failureCode, 'offer:StateError');
      expect(failed.notReady, isFalse);
      worker.tamper = null;
      await guest.begin(link.substring(link.indexOf('#') + 1));
      // 1.0.6: no elige persona; responde con la que eligió quien invita.
      expect(
        b.container.read(pairingV2GuestProvider).phase,
        PairingV2GuestPhase.waitingCode,
      );
      expect(b.container.read(pairingV2GuestProvider).failureCode, isNull);
      guest.cancel();
      await host.cancel();
    },
  );

  test(
    'volver a conectar dos móviles v1: migra, fusiona y olvida la clave v1',
    () async {
      final oldA = v1.connect();
      final oldB = v1.connect();
      final a = await phone(legacyTransport: oldA);
      final b = await phone(legacyTransport: oldB);
      final famA = a.container.read(familyControllerProvider.notifier);
      await a.container.read(familyControllerProvider.future);
      await famA.createFamily(deviceName: 'Aritz');
      await famA.upsertRecipient(
        const Recipient(
          id: 'nora',
          name: 'Nora',
          colorIndex: 0,
          archived: false,
        ),
      );
      await famA.upsertRecipient(
        const Recipient(id: 'leo', name: 'Leo', colorIndex: 1, archived: false),
      );
      final idA = a.container.read(familyControllerProvider).value!.identity!;
      // B entra en v1 por QR.
      await b.container.read(familyControllerProvider.future);
      await b.container
          .read(familyControllerProvider.notifier)
          .joinFamily(
            payload: PairingPayload(
              listId: idA.listId,
              key: famA.familyKey!,
              deviceName: 'Aritz',
            ),
            deviceName: 'Leo',
          );
      await famA.markPaired(peerName: 'Leo');
      await a.container.read(syncControllerProvider.notifier).syncNow();
      await b.container.read(syncControllerProvider.notifier).syncNow();
      await eventually(
        () => b.container
            .read(familyControllerProvider)
            .value!
            .fullView
            .recipients
            .isNotEmpty,
        reason: 'B tiene la lista v1',
      );
      final v1SyncId = await SyncKeys.syncId(famA.familyKey!);
      expect(v1.hasList(v1SyncId), isTrue);
      // B escribe algo que solo tiene él (todavía en v1, sin subirlo).
      await b.container.read(syncControllerProvider.notifier).setEnabled(false);
      await b.container
          .read(familyControllerProvider.notifier)
          .upsertGift(
            Gift(
              // Para Leo: en el móvil de Nora no se ve nada para Nora (1.0.6).
              id: 'g-b',
              recipientId: 'leo',
              title: 'Bufanda',
              status: GiftStatus.idea,
              rawStatus: 'idea',
              surprise: false,
              year: 2026,
            ),
          );
      expect(
        await b.container.read(syncReconnectNeededProvider.future),
        isTrue,
      );

      // La copia servida desapareció con v4-delete-v1. B reintroduce
      // su edición desde su propio móvil, aunque v1 ya sea inaccesible.
      v1.expireList(v1SyncId);
      oldA.offline = true;
      oldB.offline = true;

      // A vuelve a conectar: primero pregunta (hallazgo 8) y no toca nada;
      // al confirmar, migra y enseña la invitación.
      await hostWithPerson(a);
      final host = a.container.read(pairingV2HostProvider.notifier);
      final storeA = a.container.read(familyStoreProvider);
      // 1.0.6: A elige que el móvil nuevo es de Nora.
      await host.start(guestPerson: 'nora');
      expect(
        a.container.read(pairingV2HostProvider).phase,
        PairingV2HostPhase.confirmMigration,
      );
      expect(await storeA.readSyncV2(), isNull);
      expect(await storeA.readLegacyV1(), isNull);
      expect(
        syncProtocolOf(a.container.read(familyControllerProvider).value!.doc),
        1,
      );
      await host.confirmMigration();
      final link = a.container.read(pairingV2HostProvider).link!;
      final v2A = (await storeA.readSyncV2())!;
      expect(v2A.deviceId, idA.node);
      expect(v2A.migratedFromV1, isTrue);
      expect(await storeA.readLegacyV1(), isNotNull);
      expect(famA.familyKey, isNot(equals(await _v1Key(storeA))));
      expect(
        syncProtocolOf(a.container.read(familyControllerProvider).value!.doc),
        kSyncProtocolV2,
      );

      // B lee el QR (el enlace) y no elige nada: entra como de Nora, la
      // persona que eligió A (1.0.6).
      final guest = b.container.read(pairingV2GuestProvider.notifier);
      await guest.begin(link.substring(link.indexOf('#') + 1));
      final assigned = b.container.read(pairingV2GuestProvider);
      expect(assigned.phase, isNot(PairingV2GuestPhase.choosePerson));
      expect(assigned.hostAssigned, isTrue);
      expect(assigned.assignedPersonId, 'nora');
      await eventually(
        () =>
            b.container.read(pairingV2GuestProvider).phase ==
                PairingV2GuestPhase.compare &&
            a.container.read(pairingV2HostProvider).phase ==
                PairingV2HostPhase.compare,
        reason: 'los dos enseñan el código',
      );
      expect(
        a.container.read(pairingV2HostProvider).code,
        b.container.read(pairingV2GuestProvider).code,
      );
      guest.confirmCode();
      // La persona la eligió A: «Coinciden» aprueba sin otro paso.
      expect(a.container.read(pairingV2HostProvider).guestPersonName, 'Nora');
      await host.confirm();
      expect(
        a.container.read(pairingV2HostProvider).phase,
        PairingV2HostPhase.done,
      );
      await eventually(
        () =>
            b.container.read(pairingV2GuestProvider).phase ==
            PairingV2GuestPhase.done,
        reason: 'B dentro',
      );
      final storeB = b.container.read(familyStoreProvider);
      final idB = b.container.read(familyControllerProvider).value!.identity!;
      expect((await storeB.readSyncV2())!.deviceId, idB.node);
      // B tenía la sincronización apagada: al terminar de emparejar se vuelve a
      // encender sola (uso real, pre.21: «Sincronización apagada» tras
      // conectar los dos móviles).
      await eventually(
        () =>
            b.container.read(syncControllerProvider).phase !=
            SyncPhase.disabled,
        reason: 'emparejar enciende la sincronización',
      );
      await a.container.read(syncControllerProvider.notifier).syncNow();
      await eventually(
        () => titles(a).contains('Bufanda') && titles(b).contains('Bufanda'),
        reason: 'lo de B en v1 llega a v2',
      );
      await eventually(
        () =>
            a.container.read(syncControllerProvider).phase == SyncPhase.synced,
        reason:
            'la sincronización termina tras las ediciones de los dos móviles',
      );
      // Los dos que escribieron en v1 ya están en v2: la clave sobra.
      await b.container.read(syncControllerProvider.notifier).syncNow();
      await eventually(
        () async => await storeA.readLegacyV1() == null,
        reason: 'se olvida la clave v1',
      );
      await eventually(
        () async => !await a.container.read(syncReconnectNeededProvider.future),
        reason: 'sin aviso',
      );

      // Las personas con móvil: A es de Aritz; A eligió a Nora para B.
      expect(await a.container.read(devicePersonIdsProvider.future), {
        'aritz',
        'nora',
      });
      expect(
        await a.container.read(isDevicePersonProvider('nora').future),
        isTrue,
      );

      // «Dejar de sincronizar» en B, con A todavía dentro: B sale de la
      // familia y la lista se queda para A; lo local de B se queda.
      final v2Sync = v2A.syncId;
      final keyB = b.container
          .read(familyControllerProvider.notifier)
          .familyKey;
      // A conserva su copia hasta que también decida dejar de sincronizar.
      await storeA.enableRemoteSync();
      await b.container.read(syncControllerProvider.notifier).stopSyncing();
      expect(worker.hasList(v2Sync), isTrue);
      expect(worker.devicesOf(v2Sync)[idB.node], isTrue);
      expect(titles(b), contains('Bufanda'));
      // B queda en una generación propia, sin otros móviles (hallazgo 2).
      final renewedB = (await storeB.readSyncV2())!;
      expect(renewedB.syncId, isNot(v2Sync));
      expect(
        b.container.read(familyControllerProvider.notifier).familyKey,
        isNot(keyB),
      );
      expect((await storeB.readRegistry())!.records.map((r) => r.deviceId), [
        idB.node,
      ]);
      expect(
        b.container.read(familyControllerProvider).value!.identity!.paired,
        isFalse,
      );
      // A ya es el último con acceso: ahora sí se borra la lista entera.
      await a.container.read(syncControllerProvider.notifier).stopSyncing();
      expect(worker.hasList(v2Sync), isFalse);
      await a.container.read(syncControllerProvider.notifier).setEnabled(true);
      expect(worker.hasList((await storeA.readSyncV2())!.syncId), isFalse);
      expect(await storeA.remoteSyncEnabled(), isFalse);
      expect(
        a.container.read(syncControllerProvider).phase,
        SyncPhase.waitingForPeer,
      );
    },
  );

  /// A crea una familia y conecta a B (sin familia) por v2, «Elegir después».
  Future<(FakePhone, FakePhone)> pairedV2({
    String guestDeviceModel = '',
    String guestConfirmedName = '',
    SyncV2Transport? hostTransport,
    SyncV2Transport? guestTransport,
  }) async {
    final a = await phone(transport: hostTransport);
    final b = await phone(
      transport: guestTransport,
      deviceModel: guestDeviceModel,
    );
    final famA = a.container.read(familyControllerProvider.notifier);
    await a.container.read(familyControllerProvider.future);
    await famA.createFamily(deviceName: 'Aritz');
    await famA.upsertRecipient(
      const Recipient(id: 'nora', name: 'Nora', colorIndex: 0, archived: false),
    );
    await b.container.read(familyControllerProvider.future);
    // 1.0.6: los dos, de quien solo regala (antes, los dos sin persona).
    await hostWithPerson(a, id: kGuestGiver);
    final host = a.container.read(pairingV2HostProvider.notifier);
    await host.start(guestPerson: kGuestGiver);
    // Sin otros móviles en v1, no hay nada que preguntar.
    final link = a.container.read(pairingV2HostProvider).link!;
    final guest = b.container.read(pairingV2GuestProvider.notifier);
    await guest.begin(
      link.substring(link.indexOf('#') + 1),
      deviceName: guestConfirmedName,
    );
    await eventually(
      () =>
          a.container.read(pairingV2HostProvider).phase ==
              PairingV2HostPhase.compare &&
          b.container.read(pairingV2GuestProvider).phase ==
              PairingV2GuestPhase.compare,
      reason: 'los dos enseñan el código',
    );
    guest.confirmCode();
    await host.confirm();
    await eventually(
      () =>
          b.container.read(pairingV2GuestProvider).phase ==
          PairingV2GuestPhase.done,
      reason: 'B dentro',
    );
    await a.container.read(syncControllerProvider.notifier).syncNow();
    await b.container.read(syncControllerProvider.notifier).syncNow();
    return (a, b);
  }

  test(
    'rejoining the same list and node keeps the name the person sent',
    () async {
      final a = await phone();
      final fam = a.container.read(familyControllerProvider.notifier);
      await a.container.read(familyControllerProvider.future);
      await fam.createFamily(deviceName: 'Viejo');
      final stored = (await a.container.read(familyStoreProvider).load())!;
      final id = stored.identity;
      Future<String> install(String name) async {
        await fam.installV2(
          listId: id.listId,
          node: id.node,
          key: stored.key,
          doc: stored.doc,
          deviceName: name,
          paired: true,
        );
        return a.container
            .read(familyControllerProvider)
            .value!
            .identity!
            .deviceName;
      }

      // Sin nombre nuevo, queda el anterior; con uno escrito, gana el escrito.
      expect(await install(''), 'Viejo');
      expect(await install('Pixel de Nora'), 'Pixel de Nora');
    },
  );

  test('link pairing publishes the name confirmed before joining', () async {
    final (a, b) = await pairedV2(
      guestDeviceModel: 'Unconfirmed model',
      guestConfirmedName: 'Pixel de Nora',
    );
    await a.container.read(syncControllerProvider.notifier).syncNow();
    final id = (await b.container.read(familyStoreProvider).readSyncV2())!;
    expect(
      b.container.read(familyControllerProvider).value!.identity!.deviceName,
      'Pixel de Nora',
    );
    final rows = (await a.container.read(familyDeviceRowsProvider.future))!;
    expect(
      rows.firstWhere((r) => r.deviceId == id.deviceId).deviceName,
      'Pixel de Nora',
    );
  });

  test('a model without confirmation stays private; later confirmed names update open rows', () async {
    final (a, b) = await pairedV2(guestDeviceModel: 'Pixel de Nora');
    final bId =
        (await b.container.read(familyStoreProvider).readSyncV2())!.deviceId;
    final aId =
        (await a.container.read(familyStoreProvider).readSyncV2())!.deviceId;
    final updates = <List<FamilyDeviceRow>>[];
    final subscription = a.container.listen(familyDeviceRowsProvider, (
      _,
      next,
    ) {
      if (next.value case final rows?) updates.add(rows);
    }, fireImmediately: true);
    addTearDown(subscription.close);
    expect(
      b.container.read(familyControllerProvider).value!.identity!.deviceName,
      isEmpty,
    );
    final initialRows = (await a.container.read(
      familyDeviceRowsProvider.future,
    ))!;
    expect(
      initialRows.firstWhere((row) => row.deviceId == bId).deviceName,
      isNull,
    );
    await b.container
        .read(familyControllerProvider.notifier)
        .setDeviceName('Pixel de Nora');
    await b.container.read(syncControllerProvider.notifier).syncNow();
    await a.container.read(syncControllerProvider.notifier).syncNow();
    await eventually(
      () => updates.any(
        (rows) => rows.any(
          (row) => row.deviceId == bId && row.deviceName == 'Pixel de Nora',
        ),
      ),
      reason: 'open rows update as soon as the encrypted name arrives',
    );
    final guestRows = (await b.container.read(
      familyDeviceRowsProvider.future,
    ))!;
    expect(
      guestRows.firstWhere((row) => row.deviceId == aId).deviceName,
      'Aritz',
    );
    await b.container
        .read(familyControllerProvider.notifier)
        .setDeviceName('Móvil de Nora');
    await b.container.read(syncControllerProvider.notifier).syncNow();
    await a.container.read(syncControllerProvider.notifier).syncNow();
    await eventually(
      () => updates.any(
        (rows) => rows.any(
          (row) => row.deviceId == bId && row.deviceName == 'Móvil de Nora',
        ),
      ),
      reason: 'subsequent renames update the same subscription',
    );
  });

  for (final recovery in ['retry', 'restart', 'legacy']) {
    test('401 remains recoverable without hiding phones ($recovery)', () async {
      var reject = false;
      var reads = 0;
      final transport = SyncV2Client(
        base: worker.client().base,
        sendRequest: (method, uri, {body, headers = const {}}) async {
          if (method == 'GET' && uri.path.contains('/lists/')) {
            reads++;
            if (reject) {
              return SyncResponse(
                401,
                const {},
                Uint8List.fromList(utf8.encode('{"error":"unauthorized"}')),
              );
            }
          }
          return worker.send(method, uri, body: body, headers: headers);
        },
      );
      final (_, b) = await pairedV2(guestTransport: transport);
      final store = b.container.read(familyStoreProvider);
      final identity = (await store.readSyncV2())!;
      reject = true;
      await b.container.read(syncControllerProvider.notifier).syncNow();
      expect(b.container.read(syncControllerProvider).issue, SyncIssue.auth);
      expect(b.container.read(syncControllerProvider).active, isTrue);
      expect(
        (await b.container.read(v2HealthProvider.future)).revokedByOthers,
        isFalse,
      );
      expect(
        (await b.container.read(familyDeviceRowsProvider.future))!,
        hasLength(2),
      );
      if (recovery != 'retry') {
        if (recovery == 'legacy') {
          final saved = (await store.readSyncV2State())! as Map;
          await store.saveSyncV2State({
            ...Map<String, Object?>.from(saved),
            'health': {...?(saved['health'] as Map?), 'revoked': true},
          });
        }
        b.restart();
        b.container.read(syncControllerProvider);
        await b.container.read(familyControllerProvider.future);
        final beforeRestartRead = reads;
        await b.container.read(syncControllerProvider.notifier).syncNow();
        expect(reads, greaterThan(beforeRestartRead));
        expect(b.container.read(syncControllerProvider).issue, SyncIssue.auth);
        expect(
          (await b.container.read(familyDeviceRowsProvider.future))!,
          hasLength(2),
        );
      }
      final beforeRetry = reads;
      reject = false;
      await eventually(
        () =>
            b.container.read(syncControllerProvider).phase == SyncPhase.synced,
        reason: 'automatic retry accepts the still-valid credential',
      );
      expect(reads, greaterThan(beforeRetry));
      expect((await store.readSyncV2())!.syncId, identity.syncId);
      expect(
        (await b.container.read(v2HealthProvider.future)).revokedByOthers,
        isFalse,
      );
    });
  }

  for (final cause in ['signed', 'explicit', 'socket']) {
    test('removal is durable and lists only this phone ($cause)', () async {
      final client = worker.client();
      var reads = 0;
      var explicitlyRevoked = false;
      final guestTransport = SyncV2Client(
        base: client.base,
        sendRequest: (method, uri, {body, headers = const {}}) async {
          if (method == 'GET' && uri.path.contains('/lists/')) reads++;
          if (explicitlyRevoked) {
            return SyncResponse(
              403,
              const {},
              Uint8List.fromList(utf8.encode('{"error":"revoked"}')),
            );
          }
          return worker.send(method, uri, body: body, headers: headers);
        },
        openSocket: cause == 'socket' ? worker.socket : null,
      );
      final (a, b) = await pairedV2(guestTransport: guestTransport);
      await a.container
          .read(familyControllerProvider.notifier)
          .upsertGift(
            const Gift(
              id: 'kept',
              recipientId: 'nora',
              title: 'Libro',
              status: GiftStatus.idea,
              rawStatus: 'idea',
              surprise: false,
              year: 2026,
            ),
          );
      await a.container.read(syncControllerProvider.notifier).syncNow();
      await b.container.read(syncControllerProvider.notifier).syncNow();
      final store = b.container.read(familyStoreProvider);
      final identity = (await store.readSyncV2())!;
      final hostStore = a.container.read(familyStoreProvider);
      final hostIdentity = (await hostStore.readSyncV2())!;
      final hostKeys = (await a.container
          .read(deviceKeysStoreProvider)
          .read())!;
      final sync = b.container.read(syncControllerProvider.notifier);
      final before = titles(b);
      expect(before, contains('Libro'));
      if (cause == 'signed') {
        final registry = (await hostStore.readRegistry(
          anchor: RegistryAnchor(
            deviceId: hostIdentity.deviceId,
            signingKey: hostKeys.publicKeys.signing,
          ),
        ))!;
        final change = await revokeDevice(
          registry: registry,
          view: (await a.container.read(localRegistryViewProvider.future))!,
          myKeys: hostKeys,
          deviceId: identity.deviceId,
        );
        await store.saveRegistry(change.registry);
        await sync.syncNow();
      } else {
        if (cause == 'socket') {
          await eventually(
            () => worker.watchers(identity.syncId) == 2,
            reason: 'guest watch connected',
          );
        }
        await client.revoke(
          V2Auth(
            syncId: hostIdentity.syncId,
            deviceId: hostIdentity.deviceId,
            credential: hostKeys.serviceCredential,
          ),
          identity.deviceId,
        );
        if (cause == 'explicit') {
          // Some server routes report revocation explicitly. A generic 401
          // from the ordinary list route is insufficient evidence.
          explicitlyRevoked = true;
          await sync.syncNow();
        }
      }
      await eventually(
        () =>
            b.container.read(syncControllerProvider).phase == SyncPhase.removed,
        reason: 'removal recognized',
      );
      expect(b.container.read(syncControllerProvider).active, isFalse);
      expect(b.container.read(syncControllerProvider).issue, isNull);
      expect(
        (await b.container.read(v2HealthProvider.future)).revokedByOthers,
        isTrue,
      );
      final rows = (await b.container.read(familyDeviceRowsProvider.future))!;
      expect(rows, hasLength(1));
      expect(rows.single.deviceId, identity.deviceId);
      expect(rows.single.isSelf, isTrue);
      final readsAfterRemoval = reads;
      b.restart();
      b.container.read(syncControllerProvider);
      await b.container.read(familyControllerProvider.future);
      await b.container.read(syncControllerProvider.notifier).syncNow();
      expect(b.container.read(syncControllerProvider).phase, SyncPhase.removed);
      expect(
        reads,
        readsAfterRemoval,
        reason: 'no retry with the retired credential',
      );
      expect(
        (await b.container.read(familyDeviceRowsProvider.future))!,
        hasLength(1),
      );
      expect(titles(b), before);
      explicitlyRevoked = false;
      if (cause != 'signed') {
        await b.container.read(syncControllerProvider.notifier).stopSyncing();
        expect((await store.readSyncV2())!.syncId, isNot(identity.syncId));
        expect(titles(b), before);
      }
    });
  }

  for (final heldMethod in ['GET', 'PUT']) {
    test(
      'a held $heldMethod cannot erase revocation saved by the socket',
      () async {
        final captured = Completer<void>();
        final release = Completer<void>();
        String? listPath;
        var slotsRead = 0;
        var conditionalReads = 0;
        final guest = SyncV2Client(
          base: worker.client().base,
          openSocket: worker.socket,
          sendRequest: (method, uri, {body, headers = const {}}) async {
            final response = await worker.send(
              method,
              uri,
              body: body,
              headers: headers,
            );
            if (listPath != null && method == 'GET') {
              if (uri.path.startsWith('$listPath/slots/')) slotsRead++;
              if (headers.containsKey('If-None-Match')) conditionalReads++;
            }
            if (uri.path == listPath &&
                method == heldMethod &&
                !captured.isCompleted) {
              expect(response.status, 200);
              captured.complete();
              await release.future;
            }
            return response;
          },
        );
        final host = SyncV2Client(
          base: worker.client().base,
          sendRequest: worker.send,
        );
        final (a, b) = await pairedV2(
          hostTransport: host,
          guestTransport: guest,
        );
        final store = b.container.read(familyStoreProvider);
        final identity = (await store.readSyncV2())!;
        final hostIdentity = (await a.container
            .read(familyStoreProvider)
            .readSyncV2())!;
        final hostKeys = (await a.container
            .read(deviceKeysStoreProvider)
            .read())!;
        await eventually(
          () => worker.watchers(identity.syncId) == 1,
          reason: 'guest watch connected',
        );
        if (heldMethod == 'PUT') {
          await b.container
              .read(familyControllerProvider.notifier)
              .upsertGift(
                const Gift(
                  id: 'gift',
                  recipientId: 'nora',
                  title: 'Libro',
                  status: GiftStatus.idea,
                  rawStatus: 'idea',
                  surprise: false,
                  year: 2026,
                ),
              );
        }
        listPath = '/v2/lists/${identity.syncId}';
        final phases = <SyncPhase>[];
        final subscription = b.container.listen(
          syncControllerProvider,
          (_, next) => phases.add(next.phase),
        );
        addTearDown(subscription.close);
        final running = b.container
            .read(syncControllerProvider.notifier)
            .syncNow();
        try {
          await captured.future.timeout(const Duration(seconds: 5));
          await host.revoke(
            V2Auth(
              syncId: hostIdentity.syncId,
              deviceId: hostIdentity.deviceId,
              credential: hostKeys.serviceCredential,
            ),
            identity.deviceId,
          );
          await eventually(
            () =>
                b.container.read(syncControllerProvider).phase ==
                SyncPhase.removed,
            reason: 'the socket saves removal before the old response arrives',
          );
          expect(
            V2SyncState.fromJson(await store.readSyncV2State())
                .health
                ?.revokedByOthers,
            isTrue,
          );
          phases.clear();
        } finally {
          release.complete();
          await running;
        }
        expect(slotsRead, 0);
        expect(conditionalReads, 0);
        expect(phases, isNot(contains(SyncPhase.synced)));
        expect(
          V2SyncState.fromJson(await store.readSyncV2State())
              .health
              ?.revokedByOthers,
          isTrue,
        );
        b.restart();
        await b.container.read(familyControllerProvider.future);
        await b.container.read(syncControllerProvider.notifier).syncNow();
        expect(
          b.container.read(syncControllerProvider).phase,
          SyncPhase.removed,
        );
        expect(
          await b.container.read(syncProjectionRevokedProvider.future),
          isTrue,
        );
      },
    );
  }

  test(
    'saving a common gift completes with a snapshot PUT still in flight',
    () async {
      final captured = Completer<void>();
      final release = Completer<void>();
      String? listPath;
      final host = SyncV2Client(
        base: worker.client().base,
        sendRequest: worker.send,
      );
      final guest = SyncV2Client(
        base: host.base,
        sendRequest: (method, uri, {body, headers = const {}}) async {
          final response = await worker.send(
            method,
            uri,
            body: body,
            headers: headers,
          );
          if (uri.path == listPath &&
              method == 'PUT' &&
              !captured.isCompleted) {
            expect(response.status, 200);
            captured.complete();
            await release.future;
          }
          return response;
        },
      );
      final (a, b) = await pairedV2(hostTransport: host, guestTransport: guest);
      final store = b.container.read(familyStoreProvider);
      final identity = (await store.readSyncV2())!;
      const original = Gift(
        id: 'gift',
        recipientId: 'nora',
        title: 'Libro',
        status: GiftStatus.idea,
        rawStatus: 'idea',
        surprise: false,
        year: 2026,
      );
      const edited = Gift(
        id: 'gift',
        recipientId: 'nora',
        title: 'Botas',
        status: GiftStatus.idea,
        rawStatus: 'idea',
        surprise: false,
        year: 2026,
      );
      final family = b.container.read(familyControllerProvider.notifier);
      await family.upsertGift(original);
      listPath = '/v2/lists/${identity.syncId}';
      final running = b.container
          .read(syncControllerProvider.notifier)
          .syncNow();
      try {
        await captured.future.timeout(const Duration(seconds: 5));
        expect(
          await family
              .upsertGift(edited, original: original)
              .timeout(const Duration(seconds: 5)),
          isTrue,
        );
        expect(titles(b), contains('Botas'));
      } finally {
        release.complete();
        await running;
      }
      expect(b.container.read(syncControllerProvider).phase, SyncPhase.synced);
      await a.container.read(syncControllerProvider.notifier).syncNow();
      expect(titles(a), contains('Botas'));
      expect(titles(a), isNot(contains('Libro')));
    },
  );

  test('old default phone names are not published as chosen names', () async {
    final p = await phone();
    final family = p.container.read(familyControllerProvider.notifier);
    await p.container.read(familyControllerProvider.future);
    await family.createFamily(deviceName: 'Mi móvil');
    await family.publishDeviceNameWithinLock();
    final state = p.container.read(familyControllerProvider).value!;
    expect(
      state.doc.record(Collections.meta, 'device:${state.identity!.node}'),
      isNull,
    );
  });

  for (final departure in ['removed', 'leaves']) {
    test(
      'privacy: last phone retires the unshared copy when peer $departure',
      () async {
        final (a, b) = await pairedV2();
        final store = a.container.read(familyStoreProvider);
        final old = (await store.readSyncV2())!;
        final sync = a.container.read(syncControllerProvider.notifier);
        if (departure == 'removed') {
          final peer = (await b.container
              .read(familyStoreProvider)
              .readSyncV2())!;
          await sync.removeDevice(peer.deviceId);
        } else {
          await b.container.read(syncControllerProvider.notifier).stopSyncing();
          await sync.syncNow();
        }
        expect(worker.hasList(old.syncId), isFalse);
        final fresh = (await store.readSyncV2())!;
        expect(fresh.syncId, isNot(old.syncId));
        expect(
          await store.pendingAutomaticRetirementVersion(old.syncId),
          isNull,
        );
        expect(await store.remoteSyncEnabled(), isFalse);
        expect(worker.hasList(fresh.syncId), isFalse);
        expect(
          a.container.read(syncControllerProvider).phase,
          SyncPhase.waitingForPeer,
        );
        await sync.syncNow();
        expect(worker.hasList(fresh.syncId), isFalse);
      },
    );
  }

  test('privacy: shared rounds use only the engine snapshot GET', () async {
    // Count one requested round without a socket scheduling another on departure.
    final (a, b) = await pairedV2(
      hostTransport: SyncV2Client(
        base: Uri.parse('https://sync.test'),
        sendRequest: worker.send,
      ),
    );
    final sync = a.container.read(syncControllerProvider.notifier);
    final old = (await a.container.read(familyStoreProvider).readSyncV2())!;
    worker.calls.clear();
    await sync.syncNow();
    expect(worker.calls['GET list'], 1);
    // Service credentials absent from the signed registry also prevent retirement.
    await b.container.read(syncControllerProvider.notifier).stopSyncing();
    worker.addCredentialForTesting(
      old.syncId,
      'unbacked',
      Uint8List.fromList(List.filled(32, 77)),
    );
    worker.calls.clear();
    await sync.syncNow();
    expect(worker.calls['GET list'], 1);
    expect(worker.calls['DELETE list'] ?? 0, 0);
  });

  for (final operation in ['round', 'remove']) {
    for (final failure in [
      'network',
      '429',
      '500',
      'renewal_close_pending',
      'get',
    ]) {
      test('privacy: $operation succeeds despite retirement $failure', () async {
        var intercept = false;
        var gets = 0;
        final client = SyncV2Client(
          base: Uri.parse('https://sync.test'),
          sendRequest: (method, uri, {body, headers = const {}}) async {
            final list = RegExp(r'^/v2/lists/[^/]+$').hasMatch(uri.path);
            if (intercept && list && method == 'GET') gets++;
            if (intercept && list && method == 'DELETE') {
              expect(headers['X-Automatic-Retirement'], 'true');
              expect(headers['If-Match'], isNotNull);
            }
            if (intercept &&
                list &&
                ((method == 'DELETE' && failure != 'get') ||
                    (method == 'GET' && failure == 'get' && gets == 2))) {
              if (failure == 'network' || failure == 'get') {
                throw const SyncTransportException(
                  SyncFailure.network,
                  'offline',
                );
              }
              final status = failure == 'renewal_close_pending'
                  ? 409
                  : int.parse(failure);
              return SyncResponse(
                status,
                const {},
                Uint8List.fromList(
                  utf8.encode(
                    '{"error":"${failure == 'renewal_close_pending' ? failure : 'internal'}"}',
                  ),
                ),
              );
            }
            return worker.send(method, uri, body: body, headers: headers);
          },
        );
        final (a, b) = await pairedV2(hostTransport: client);
        final sync = a.container.read(syncControllerProvider.notifier);
        final store = a.container.read(familyStoreProvider);
        final old = (await store.readSyncV2())!;
        intercept = true;
        if (operation == 'remove') {
          final peer = (await b.container
              .read(familyStoreProvider)
              .readSyncV2())!;
          await sync.removeDevice(peer.deviceId);
          expect(worker.devicesOf(old.syncId)[peer.deviceId], isTrue);
        } else {
          await b.container.read(syncControllerProvider.notifier).stopSyncing();
          await sync.syncNow();
          expect(
            a.container.read(syncControllerProvider).phase,
            SyncPhase.synced,
          );
          expect(
            a.container.read(syncControllerProvider).lastSyncAt,
            isNotNull,
          );
        }
        expect(worker.hasList(old.syncId), isTrue);
        intercept = false;
        await sync.syncNow();
        expect(worker.hasList(old.syncId), isFalse);
      });
    }
  }

  test(
    'privacy: solo round merges rejected slots before considering retirement',
    () async {
      final (a, b) = await pairedV2();
      final sync = a.container.read(syncControllerProvider.notifier);
      final store = a.container.read(familyStoreProvider);
      final old = (await store.readSyncV2())!;
      final peer = (await b.container.read(familyStoreProvider).readSyncV2())!;
      sync.setV2Pairing(true);
      await sync.removeDevice(peer.deviceId);
      sync.setV2Pairing(false);
      worker.plantRawSlotForTesting(old.syncId, 'nora', old.deviceId, 'AAAA');
      worker.calls.clear();
      await sync.syncNow();
      expect(worker.calls['DELETE list'] ?? 0, 0);
      expect(worker.hasList(old.syncId), isTrue);
      expect((await store.readSyncV2())!.syncId, old.syncId);
      expect(a.container.read(syncControllerProvider).phase, SyncPhase.synced);
      // Cached unreadable slots must keep blocking later rounds as well.
      await sync.syncNow();
      expect(worker.calls['DELETE list'] ?? 0, 0);
    },
  );

  test('privacy: a stored service version is not proof of merged content', () async {
    final (a, b) = await pairedV2();
    final sync = a.container.read(syncControllerProvider.notifier);
    final store = a.container.read(familyStoreProvider);
    final old = (await store.readSyncV2())!;
    final peer = (await b.container.read(familyStoreProvider).readSyncV2())!;
    sync.setV2Pairing(true);
    await sync.removeDevice(peer.deviceId);
    sync.setV2Pairing(false);
    final doc = a.container.read(familyControllerProvider).value!.doc;
    final remote = doc.set(
      HlcClock(node: 'remote', last: doc.maxStamp),
      Collections.gifts,
      'late',
      const Gift(
        id: 'late',
        recipientId: 'nora',
        title: 'Libro',
        status: GiftStatus.idea,
        rawStatus: 'idea',
        surprise: false,
        year: 2026,
      ).toFields(),
    );
    worker.setCommonForTesting(
      old.syncId,
      await seal(
        doc: remote.toJson(),
        listId: old.listId,
        fromNode: 'remote',
        at: DateTime.now().toUtc().toIso8601String(),
        key: a.container.read(familyControllerProvider.notifier).familyKey!,
      ),
    );
    // Revocation acknowledgements can persist a service version without
    // merging its common document. Reproduce that durable state after restart.
    final pending = V2SyncState.fromJson(await store.readSyncV2State());
    await store.saveSyncV2State(
      pending.copyWith(version: worker.versionOf(old.syncId)).toJson(),
    );
    expect(titles(a), isNot(contains('Libro')));
    await sync.syncNow();
    expect(titles(a), contains('Libro'));
    expect(worker.hasList(old.syncId), isFalse);
  });

  test('privacy: frozen surprises keep the solo remote copy', () async {
    final (a, b) = await pairedV2();
    final sync = a.container.read(syncControllerProvider.notifier);
    final store = a.container.read(familyStoreProvider);
    final old = (await store.readSyncV2())!;
    final peer = (await b.container.read(familyStoreProvider).readSyncV2())!;
    sync.setV2Pairing(true);
    await sync.removeDevice(peer.deviceId);
    sync.setV2Pairing(false);
    // A historical key for a person this phone has no right to (1.0.6: the
    // host now has a person, so the key is for someone not in the list)
    // stays frozen.
    await a.container
        .read(deviceKeysStoreProvider)
        .updateKeyring(
          old.listId,
          (_) => SurpriseKeyring([
            SurpriseKey(
              personId: 'leo',
              epoch: 1,
              bytes: List<int>.filled(32, 42),
              audience: [old.deviceId],
            ),
          ]),
        );
    worker.calls.clear();
    await sync.syncNow();
    expect(worker.calls['DELETE list'] ?? 0, 0);
    expect(worker.hasList(old.syncId), isTrue);
    expect((await store.readSyncV2())!.syncId, old.syncId);
    expect(a.container.read(syncControllerProvider).phase, SyncPhase.synced);
  });

  test('privacy: removing a peer preserves rejected remote slots', () async {
    final (a, b) = await pairedV2();
    final sync = a.container.read(syncControllerProvider.notifier);
    final old = (await a.container.read(familyStoreProvider).readSyncV2())!;
    final peer = (await b.container.read(familyStoreProvider).readSyncV2())!;
    worker.plantRawSlotForTesting(old.syncId, 'nora', old.deviceId, 'AAAA');
    worker.calls.clear();
    await sync.removeDevice(peer.deviceId);
    expect(worker.devicesOf(old.syncId)[peer.deviceId], isTrue);
    expect(worker.calls['DELETE list'] ?? 0, 0);
    expect(worker.hasList(old.syncId), isTrue);
  });

  test('privacy: an ongoing pairing defers last-phone retirement', () async {
    final (a, b) = await pairedV2();
    final store = a.container.read(familyStoreProvider);
    final old = (await store.readSyncV2())!;
    final sync = a.container.read(syncControllerProvider.notifier);
    sync.setV2Pairing(true);
    await b.container.read(syncControllerProvider.notifier).stopSyncing();
    await sync.syncNow();
    expect(worker.hasList(old.syncId), isTrue);
    expect((await store.readSyncV2())!.syncId, old.syncId);
    sync.setV2Pairing(false);
    await sync.syncNow();
    expect(worker.hasList(old.syncId), isFalse);
  });

  for (final refusal in [
    'cas',
    'devices_active',
    'lost_response',
    'partial_500',
    'pairing',
  ]) {
    test('privacy: last-phone retirement handles $refusal conservatively', () async {
      var intercept = false;
      var deletes = 0;
      late SyncController sync;
      final transport = SyncV2Client(
        base: Uri.parse('https://sync.test'),
        sendRequest: (method, uri, {body, headers = const {}}) async {
          if (intercept &&
              method == 'DELETE' &&
              RegExp(r'^/v2/lists/[^/]+$').hasMatch(uri.path)) {
            deletes++;
            if (refusal == 'cas') {
              expect(headers['If-Match'], isNotNull);
              return SyncResponse(412, const {'etag': '"99"'}, Uint8List(0));
            }
            if (refusal == 'devices_active') {
              return SyncResponse(
                409,
                const {},
                Uint8List.fromList(utf8.encode('{"error":"devices_active"}')),
              );
            }
            if (refusal == 'lost_response' || refusal == 'partial_500') {
              await worker.send(method, uri, body: body, headers: headers);
              if (refusal == 'partial_500') {
                return SyncResponse(
                  500,
                  const {},
                  Uint8List.fromList(utf8.encode('{"error":"internal"}')),
                );
              }
              throw const SyncTransportException(
                SyncFailure.network,
                'lost response',
              );
            }
          }
          final response = await worker.send(
            method,
            uri,
            body: body,
            headers: headers,
          );
          // Pairing starts while the retirement GET is in flight.
          if (intercept &&
              refusal == 'pairing' &&
              method == 'GET' &&
              RegExp(r'^/v2/lists/[^/]+$').hasMatch(uri.path)) {
            sync.setV2Pairing(true);
          }
          return response;
        },
      );
      final (a, b) = await pairedV2(hostTransport: transport);
      sync = a.container.read(syncControllerProvider.notifier);
      final store = a.container.read(familyStoreProvider);
      final old = (await store.readSyncV2())!;
      // No socket in this fixture: A observes B's departure only on this round.
      await b.container.read(syncControllerProvider.notifier).stopSyncing();
      intercept = true;
      await sync.syncNow();
      // Publishing names may queue a follow-up round. If DELETE already
      // succeeded, that round can observe Gone and finish local retirement.
      expect(
        a.container.read(syncControllerProvider).phase,
        refusal == 'lost_response' || refusal == 'partial_500'
            ? isIn([SyncPhase.synced, SyncPhase.waitingForPeer])
            : SyncPhase.synced,
      );
      if (refusal == 'lost_response' || refusal == 'partial_500') {
        expect(worker.hasList(old.syncId), isFalse);
      } else {
        expect(worker.hasList(old.syncId), isTrue);
        expect((await store.readSyncV2())!.syncId, old.syncId);
      }
      expect(deletes, refusal == 'pairing' ? 0 : greaterThan(0));
      intercept = false;
      sync.setV2Pairing(false);
      await sync.syncNow();
      expect(worker.hasList(old.syncId), isFalse);
      expect((await store.readSyncV2())!.syncId, isNot(old.syncId));
    });
  }

  test(
    'privacy: a pending revocation never triggers last-phone deletion',
    () async {
      var offline = false;
      var deletes = 0;
      final transport = SyncV2Client(
        base: Uri.parse('https://sync.test'),
        sendRequest: (method, uri, {body, headers = const {}}) async {
          if (offline && uri.path.endsWith('/revoke')) {
            throw const SyncTransportException(SyncFailure.network, 'offline');
          }
          if (method == 'DELETE' &&
              RegExp(r'^/v2/lists/[^/]+$').hasMatch(uri.path)) {
            deletes++;
          }
          return worker.send(method, uri, body: body, headers: headers);
        },
      );
      final (a, b) = await pairedV2(hostTransport: transport);
      final sync = a.container.read(syncControllerProvider.notifier);
      final store = a.container.read(familyStoreProvider);
      final old = (await store.readSyncV2())!;
      final peer = (await b.container.read(familyStoreProvider).readSyncV2())!;
      offline = true;
      await expectLater(
        sync.removeDevice(peer.deviceId),
        throwsA(isA<SyncTransportException>()),
      );
      await sync.syncNow();
      expect(
        V2SyncState.fromJson(await store.readSyncV2State()).pendingRevocations,
        contains(peer.deviceId),
      );
      expect(deletes, 0);
      expect(worker.hasList(old.syncId), isTrue);
      offline = false;
      await sync.syncNow();
      expect(worker.hasList(old.syncId), isFalse);
      expect((await store.readSyncV2())!.syncId, isNot(old.syncId));
    },
  );

  test('privacy: installation acknowledgement survives restart and removes the invitation', () async {
    var failAcknowledgement = true;
    final base = worker.client();
    final client = SyncV2Client(
      base: base.base,
      sendRequest: (method, uri, {body, headers = const {}}) async {
        if (failAcknowledgement &&
            method == 'DELETE' &&
            uri.path.endsWith('/checkpoint')) {
          throw const SyncTransportException(SyncFailure.network, 'offline');
        }
        return worker.send(method, uri, body: body, headers: headers);
      },
    );
    final (_, b) = await pairedV2(guestTransport: client);
    var store = b.container.read(familyStoreProvider);
    final pending = (await store.pendingInviteAcknowledgement())!;
    final keys = (await b.container.read(deviceKeysStoreProvider).read())!;
    expect(
      await client.pollInviteResult(
        pending['inviteId']!,
        credential: keys.serviceCredential,
      ),
      isA<V2InviteApproved>(),
    );
    b.restart();
    b.container.read(syncControllerProvider);
    await b.container.read(familyControllerProvider.future);
    store = b.container.read(familyStoreProvider);
    expect(await store.pendingInviteAcknowledgement(), pending);
    failAcknowledgement = false;
    await b.container.read(syncControllerProvider.notifier).syncNow();
    await eventually(
      () async => await store.pendingInviteAcknowledgement() == null,
      reason: 'installation acknowledged',
    );
    expect(
      await client.pollInviteResult(
        pending['inviteId']!,
        credential: keys.serviceCredential,
      ),
      isA<V2InviteGone>(),
    );
  });

  test('ataque (hallazgo 2): una lista v2 borrada no deja a los móviles sin '
      'salida: estrenan generación y pueden volver a invitar', () async {
    final (a, b) = await pairedV2();
    final storeB = b.container.read(familyStoreProvider);
    final old = (await storeB.readSyncV2())!.syncId;
    final oldKey = b.container
        .read(familyControllerProvider.notifier)
        .familyKey;
    worker.expireListForTesting(old);
    expect(worker.hasList(old), isFalse);
    // B lo ve al sincronizar: syncId, clave y registro nuevos, sin subir nada.
    await b.container.read(syncControllerProvider.notifier).syncNow();
    final fresh = (await storeB.readSyncV2())!;
    expect(fresh.syncId, isNot(old));
    expect(
      b.container.read(familyControllerProvider.notifier).familyKey,
      isNot(oldKey),
    );
    expect(await storeB.readPendingV2(), isNull);
    expect(
      b.container.read(syncControllerProvider).phase,
      SyncPhase.waitingForPeer,
    );
    expect(worker.hasList(fresh.syncId), isFalse);
    expect(titles(b), titles(a));
    // Y puede volver a invitar: crear el syncId nuevo no es 410.
    await hostWithPerson(b);
    final host = b.container.read(pairingV2HostProvider.notifier);
    await host.start(guestPerson: kGuestGiver);
    expect(
      b.container.read(pairingV2HostProvider).phase,
      PairingV2HostPhase.waiting,
    );
    expect(worker.hasList(fresh.syncId), isTrue);
    host.dismiss();
  });

  test('ataque (hallazgo 2): «Borrar todo» con otros móviles solo saca a '
      'este; la lista sigue para los demás', () async {
    final (a, b) = await pairedV2();
    final storeB = b.container.read(familyStoreProvider);
    final identityB = (await storeB.readSyncV2())!;
    final sync = identityB.syncId;
    final idA = a.container.read(familyControllerProvider).value!.identity!;
    // B sigue sincronizando aunque se quede solo, como al activar recuperación.
    await storeB.enableRemoteSync();
    expect(worker.devicesOf(sync), {
      idA.node: false,
      identityB.deviceId: false,
    });
    await a.container.read(eraseAllProvider).eraseServerCopy();
    expect(worker.hasList(sync), isTrue);
    expect(worker.devicesOf(sync), {idA.node: true, identityB.deviceId: false});
    expect(worker.calls['DELETE list'], isNull);
    await b.container.read(syncControllerProvider.notifier).syncNow();
    expect(b.container.read(syncControllerProvider).phase, SyncPhase.synced);
    expect((await storeB.readSyncV2())!.syncId, sync);
    expect(worker.hasList(sync), isTrue);
  });

  test('«Borrar todo» relee tras un 412 y sale si entró otro móvil', () async {
    String? stoppedPath;
    var joined = false;
    final steps = <(String, int)>[];
    final transport = SyncV2Client(
      base: Uri.parse('https://sync.test'),
      openSocket: worker.socket,
      sendRequest: (method, uri, {body, headers = const {}}) async {
        if (method == 'DELETE' && uri.path == stoppedPath && !joined) {
          joined = true;
          worker.addCredentialForTesting(
            uri.pathSegments.last,
            'nora-phone',
            Uint8List.fromList(List.filled(32, 77)),
            advanceVersion: true,
          );
        }
        final response = await worker.send(
          method,
          uri,
          body: body,
          headers: headers,
        );
        if (uri.path == stoppedPath || uri.path == '$stoppedPath/revoke') {
          steps.add((method, response.status));
        }
        return response;
      },
    );
    final a = await phone(transport: transport);
    await a.container
        .read(familyControllerProvider.notifier)
        .createFamily(deviceName: 'Aritz');
    await hostWithPerson(a);
    await a.container
        .read(pairingV2HostProvider.notifier)
        .start(guestPerson: kGuestGiver);
    final old = (await a.container.read(familyStoreProvider).readSyncV2())!;
    expect(worker.devicesOf(old.syncId), {old.deviceId: false});
    await a.container.read(syncControllerProvider.notifier).setEnabled(false);
    stoppedPath = '/v2/lists/${old.syncId}';

    await a.container.read(eraseAllProvider).eraseServerCopy();

    expect(steps, [
      ('GET', 200),
      ('GET', 304), // The merge rechecks the same ETag before deletion.
      ('DELETE', 412),
      ('GET', 200),
      ('POST', 200),
    ]);
    expect(worker.hasList(old.syncId), isTrue);
    expect(worker.devicesOf(old.syncId), {
      old.deviceId: true,
      'nora-phone': false,
    });
  });

  test('ataque (hallazgo 7): una migración a medias nunca usa como clave v2 '
      'la que ya tenía el móvil; con pendiente, termina con la suya', () async {
    final a = await phone();
    final famA = a.container.read(familyControllerProvider.notifier);
    await a.container.read(familyControllerProvider.future);
    await famA.createFamily(deviceName: 'Aritz');
    final id = a.container.read(familyControllerProvider).value!.identity!;
    final store = a.container.read(familyStoreProvider);
    final v1Key = famA.familyKey!;
    // El documento ya dice v2 (cortada tras guardarlo, o la marca llegó por
    // la lista v1), con la clave de siempre y sin identidad v2.
    final marked = a.container.read(familyControllerProvider).value!.doc.set(
      HlcClock(node: id.node),
      Collections.meta,
      kProtocolRecordId,
      {kProtocolVersionField: kSyncProtocolV2},
    );
    await famA.installV2(
      listId: id.listId,
      node: id.node,
      key: v1Key,
      doc: marked,
    );
    await hostWithPerson(a);
    final host = a.container.read(pairingV2HostProvider.notifier);
    await host.start(guestPerson: kGuestGiver);
    expect(await store.readSyncV2(), isNotNull);
    expect(famA.familyKey, isNot(v1Key));
    expect(await store.readPendingV2(), isNull);
    host.dismiss();

    // Con un pendiente guardado, se termina con esa clave y ese syncId.
    final b = await phone();
    final famB = b.container.read(familyControllerProvider.notifier);
    await b.container.read(familyControllerProvider.future);
    await famB.createFamily(deviceName: 'Leo');
    final idB = b.container.read(familyControllerProvider).value!.identity!;
    final storeB = b.container.read(familyStoreProvider);
    final pending = await PendingV2.fresh(fromV1: true);
    // The state a migration leaves when cut right after the document: both
    // writes under the v2 lock, as the app does (`ensureV2FamilyWithinLock`).
    // Outside it, B's own background sync could run in between and, seeing a
    // pending over a v1 document, rightly discard it.
    await b.container.read(v2FamilyLockProvider).run(() async {
      await storeB.savePendingV2(pending.toJson());
      await famB.installV2(
        listId: idB.listId,
        node: idB.node,
        key: famB.familyKey!,
        doc: b.container.read(familyControllerProvider).value!.doc.set(
          HlcClock(node: idB.node),
          Collections.meta,
          kProtocolRecordId,
          {kProtocolVersionField: kSyncProtocolV2},
        ),
      );
    });
    await b.container.read(syncControllerProvider.notifier).syncNow();
    expect((await storeB.readSyncV2())!.syncId, pending.syncId);
    expect(famB.familyKey, pending.key);
    expect(await storeB.readPendingV2(), isNull);
  });

  test('ataque (hallazgo 5): «Sustituir y unirme» no borra nada hasta estar '
      'dentro de la familia nueva', () async {
    final a = await phone();
    final famA = a.container.read(familyControllerProvider.notifier);
    await a.container.read(familyControllerProvider.future);
    await famA.createFamily(deviceName: 'Aritz');
    final b = await phone();
    final famB = b.container.read(familyControllerProvider.notifier);
    await b.container.read(familyControllerProvider.future);
    await famB.createFamily(deviceName: 'Leo');
    await famB.upsertRecipient(
      const Recipient(id: 'leo', name: 'Leo', colorIndex: 1, archived: false),
    );
    final keysStoreB = b.container.read(deviceKeysStoreProvider);
    final keysBefore = await keysStoreB.read() ?? await keysStoreB.create();
    final listB = b.container.read(familyControllerProvider).value!.identity!;
    await hostWithPerson(a);
    final host = a.container.read(pairingV2HostProvider.notifier);
    await host.start(guestPerson: kGuestGiver);
    final link = a.container.read(pairingV2HostProvider).link!;
    final inviteId = link.substring(link.indexOf('#') + 1);
    final guest = b.container.read(pairingV2GuestProvider.notifier);
    bool stillB() {
      final fam = b.container.read(familyControllerProvider).value!;
      return fam.identity!.listId == listB.listId &&
          fam.fullView.recipients.any((r) => r.id == 'leo');
    }

    await guest.begin(inviteId);
    expect(
      b.container.read(pairingV2GuestProvider).phase,
      PairingV2GuestPhase.confirmReplace,
    );
    await guest.confirmReplace();
    // 1.0.6: no hay que elegir persona; responde con la de quien invita.
    expect(
      b.container.read(pairingV2GuestProvider).phase,
      PairingV2GuestPhase.waitingCode,
    );
    // Confirmado el reemplazo, todo sigue igual: ni la lista ni las claves.
    expect(stillB(), isTrue);
    expect(
      (await keysStoreB.read())!.publicKeys.signing,
      keysBefore.publicKeys.signing,
    );
    await guest.choosePerson(null);
    await eventually(
      () =>
          b.container.read(pairingV2GuestProvider).phase ==
          PairingV2GuestPhase.compare,
      reason: 'B enseña el código',
    );
    // «No coinciden» en B: se queda como estaba.
    guest.cancel();
    expect(stillB(), isTrue);
    expect(
      (await keysStoreB.read())!.publicKeys.signing,
      keysBefore.publicKeys.signing,
    );
    await host.cancel();

    // Otra vez, hasta el final: solo al entrar se sustituye.
    await host.start(guestPerson: kGuestGiver);
    final again = a.container.read(pairingV2HostProvider).link!;
    await guest.begin(again.substring(again.indexOf('#') + 1));
    await guest.confirmReplace();
    await eventually(
      () =>
          a.container.read(pairingV2HostProvider).phase ==
              PairingV2HostPhase.compare &&
          b.container.read(pairingV2GuestProvider).phase ==
              PairingV2GuestPhase.compare,
      reason: 'los dos enseñan el código',
    );
    guest.confirmCode();
    expect(stillB(), isTrue, reason: 'aún sin aprobar');
    await host.confirm();
    await eventually(
      () =>
          b.container.read(pairingV2GuestProvider).phase ==
          PairingV2GuestPhase.done,
      reason: 'B dentro',
    );
    final famNow = b.container.read(familyControllerProvider).value!;
    expect(
      famNow.identity!.listId,
      a.container.read(familyControllerProvider).value!.identity!.listId,
    );
    expect(famNow.fullView.recipients.any((r) => r.id == 'leo'), isFalse);
    expect(famNow.identity!.deviceName, 'Leo');
    expect(
      (await keysStoreB.read())!.publicKeys.signing,
      isNot(keysBefore.publicKeys.signing),
    );
  });

  // ----------------------------------------------- lista de móviles (v2)

  /// A (anfitrión) conecta a [guestPhone] por v2 con [personId] (null:
  /// «Elegir después»). Los dos terminan dentro.
  Future<void> connectV2(
    FakePhone a,
    FakePhone guestPhone, {
    String? personId,
    bool replace = false,
    bool scanQr = false,
  }) async {
    await hostWithPerson(a);
    final host = a.container.read(pairingV2HostProvider.notifier);
    await host.start(guestPerson: personId ?? kGuestGiver);
    final link = a.container.read(pairingV2HostProvider).link!;
    final guest = guestPhone.container.read(pairingV2GuestProvider.notifier);
    final inviteId = scanQr
        ? parseInvite(link, expectedHost: kTestHost)
        : inviteIdFromUri(link, kTestHost)!;
    await guest.begin(inviteId);
    if (replace) await guest.confirmReplace();
    await eventually(
      () =>
          a.container.read(pairingV2HostProvider).phase ==
              PairingV2HostPhase.compare &&
          guestPhone.container.read(pairingV2GuestProvider).phase ==
              PairingV2GuestPhase.compare,
      reason: 'los dos enseñan el código',
    );
    await host.confirm();
    if (personId != null) await host.confirmPerson();
    guest.confirmCode();
    await eventually(
      () =>
          guestPhone.container.read(pairingV2GuestProvider).phase ==
          PairingV2GuestPhase.done,
      reason: 'el invitado dentro',
    );
    host.dismiss();
  }

  Future<List<FamilyDeviceRow>?> rowsOf(FakePhone p) => p.container
      .read(familyDeviceRowsProvider.future)
      .timeout(const Duration(seconds: 10));

  Future<(WebPairingGuest, String)> pairWeb(
    FakePhone phone,
    String person,
  ) async {
    final local = (await phone.container.read(
      FutureProvider(AppSyncV2Local.load).future,
    ))!;
    final client = worker.client();
    final web = await WebPairingGuest.create(transport: client);
    final host = await PairingV2Host.start(
      transport: client,
      local: local,
      lock: phone.container.read(v2FamilyLockProvider),
      web: web.qr,
      guestPerson: person,
    );
    await web.poll();
    final answer = (await host.poll())!;
    await web.poll();
    expect(web.code, answer.code);
    web.confirmCode();
    await host.confirm(confirmedPersonId: person);
    await web.poll();
    final joined = web.joined!;
    await client.releaseInviteCheckpoint(
      web.qr.inviteId,
      credential: web.keys.serviceCredential,
    );
    return (web, joined.identity.deviceId);
  }

  Future<PersonView> firstWebView(WebPairingGuest web) async {
    final client = worker.client();
    final vault = VaultService(
      store: MemoryVaultStore(),
      guard: GuardClient(base: client.base, send: worker.send),
      crypto: FastTestCrypto(),
      persist: () async => false,
    );
    await web.enroll(vault, '123456');
    PersonView? firstView;
    late final WebSyncEngine engine;
    engine = WebSyncEngine(
      transport: client,
      vault: vault,
      queue: PendingQueue(vault),
      onChanged: () => firstView ??= engine.personView,
    );
    try {
      await engine.sync();
      return firstView!;
    } finally {
      engine.stop();
    }
  }

  Future<FakePhone> familyOwner({
    FileStore? disk,
    MemoryFileStore? files,
    MemorySecretStore? secrets,
    SyncV2Transport? transport,
    V2FamilyLock? lock,
    SyncTiming timing = kFastTiming,
  }) async {
    final a = await phone(
      disk: disk,
      files: files,
      secrets: secrets,
      transport: transport,
      lock: lock,
      timing: timing,
    );
    final fam = a.container.read(familyControllerProvider.notifier);
    await a.container.read(familyControllerProvider.future);
    await fam.createFamily(deviceName: 'Aritz');
    for (final (id, name, color) in [
      ('aritz', 'Aritz', 0),
      ('nora', 'Nora', 1),
      ('leo', 'Leo', 2),
    ]) {
      await fam.upsertRecipient(
        Recipient(id: id, name: name, colorIndex: color, archived: false),
      );
    }
    await fam.setSelfRecipient('aritz');
    return a;
  }

  /// Hasta que el invitado confirma el código y el anfitrión aprueba.
  Future<void> approveV2(FakePhone a, FakePhone guestPhone) async {
    await hostWithPerson(a);
    final host = a.container.read(pairingV2HostProvider.notifier);
    await host.start(guestPerson: 'leo');
    final link = a.container.read(pairingV2HostProvider).link!;
    final guest = guestPhone.container.read(pairingV2GuestProvider.notifier);
    await guest.begin(link.substring(link.indexOf('#') + 1));
    await eventually(
      () =>
          a.container.read(pairingV2HostProvider).phase ==
              PairingV2HostPhase.compare &&
          guestPhone.container.read(pairingV2GuestProvider).phase ==
              PairingV2GuestPhase.compare,
      reason: 'los dos enseñan el código',
    );
    guest.confirmCode();
    await host.confirm();
    await host.confirmPerson();
  }

  for (final scanQr in [true, false]) {
    test(
      'una familia nueva RG 4 se empareja por ${scanQr ? 'QR' : 'enlace'}',
      () async {
        final previous = newFamiliesStartInCommonV4;
        newFamiliesStartInCommonV4 = true;
        addTearDown(() => newFamiliesStartInCommonV4 = previous);
        final aritz = await familyOwner();
        final leo = await phone();
        final host = aritz.container.read(pairingV2HostProvider.notifier);
        await host.start(guestPerson: 'leo');
        expect(
          aritz.container.read(pairingV2HostProvider).needsPrivacyNotice,
          isTrue,
        );
        expect(worker.createdLists, 0);
        await aritz.container
            .read(syncControllerProvider.notifier)
            .acceptSurpriseMigrationNotice();
        // Con el aviso aceptado, el reintento de la hoja sigue con la misma
        // persona, sin volver a elegirla.
        await host.retryAfterNotice();
        expect(
          aritz.container.read(pairingV2HostProvider).phase,
          PairingV2HostPhase.waiting,
        );
        expect(
          aritz.container.read(pairingV2HostProvider).guestPersonId,
          'leo',
        );
        await connectV2(aritz, leo, personId: 'leo', scanQr: scanQr);

        final aritzStore = aritz.container.read(familyStoreProvider);
        final leoStore = leo.container.read(familyStoreProvider);
        final sid = (await aritzStore.readSyncV2())!.syncId;
        expect((await leoStore.readSyncV2())?.syncId, sid);
        expect(
          await leoStore.readCommonFormatFloor(),
          kCommonEnvelopeV4Version,
        );
        expect(await leoStore.readCommonKeyMode(), CommonKeyMode.simple);
        expect(await leoStore.readCommonKeys(), isNull);
        expect(worker.minCommonFormatOf(sid), kCommonEnvelopeV4Version);
        expect(worker.devicesOf(sid), hasLength(2));
        expect(worker.createdLists, 1);
      },
    );
  }

  for (final createList in [true, false]) {
    test(
      'QA 56: Retry-After when creating ${createList ? 'the list' : 'an invitation'}',
      () async {
        final transport = SyncV2Client(
          base: Uri.parse('https://sync.test'),
          sendRequest: (method, uri, {body, headers = const {}}) {
            if (createList
                ? method == 'PUT' && headers['If-Match'] == '"0"'
                : method == 'POST' && uri.path.endsWith('/invites')) {
              worker.rateLimitNext = 601;
            }
            return worker.send(method, uri, body: body, headers: headers);
          },
          openSocket: worker.socket,
        );
        newFamiliesStartInCommonV4 = true;
        final aritz = await familyOwner(transport: transport);
        await acceptRg4PrivacyNotice(aritz);
        await aritz.container
            .read(pairingV2HostProvider.notifier)
            .start(guestPerson: 'nora');
        final state = aritz.container.read(pairingV2HostProvider);
        expect(state.phase, PairingV2HostPhase.failed);
        expect(state.rateLimited, isTrue);
        expect(state.retryAfter, const Duration(seconds: 601));
        expect(
          pairingRateLimitText(AppLocalizationsEn(), state.retryAfter),
          'Too many attempts. Wait 11 minutes.',
        );
      },
    );
  }

  test('the first invitation can create immediately after correcting the clock', () async {
    final service = DateTime.utc(2026, 12, 30, 12);
    var now = service;
    await withClock(Clock(() => now), () async {
      var creationRequests = 0;
      var sendDate = true;
      final transport = SyncV2Client(
        base: worker.client().base,
        serverClock: HttpSyncClock(),
        sendRequest: (method, uri, {body, headers = const {}}) async {
          if (method == 'PUT' && headers['If-Match'] == '"0"') {
            creationRequests++;
          }
          final response = await worker.send(method, uri, body: body, headers: headers);
          return SyncResponse(
            response.status,
            {...response.headers, if (sendDate) 'date': HttpDate.format(service)},
            response.body,
          );
        },
      );
      final aritz = await familyOwner(transport: transport);
      now = service.add(const Duration(days: 3));
      await aritz.container.read(pairingV2HostProvider.notifier).start(guestPerson: 'leo');
      expect(creationRequests, 0);
      final store = aritz.container.read(familyStoreProvider);
      expect(V2SyncState.fromJson(await store.readSyncV2State()).createSent, isFalse);

      now = service;
      sendDate = false;
      aritz.restart();
      await aritz.container.read(familyControllerProvider.future);
      await aritz.container.read(pairingV2HostProvider.notifier).start(guestPerson: 'leo');
      expect(creationRequests, 1);
      expect(worker.createdLists, 1);
      expect(aritz.container.read(pairingV2HostProvider).phase, PairingV2HostPhase.waiting);
    });
  });

  test('RG 4 polls for remote changes while writes are paused', () async {
    newFamiliesStartInCommonV4 = true;
    final aritz = await familyOwner();
    await acceptRg4PrivacyNotice(aritz);
    var refuseWrite = false;
    var refused = 0;
    var attempts = 0;
    var reads = 0;
    final leo = await phone(
      timing: const SyncTiming(
        invitePoll: Duration(milliseconds: 45),
        watchPollIntervals: [Duration(milliseconds: 120)],
      ),
      transport: SyncV2Client(
        base: worker.client().base,
        sendRequest: (method, uri, {body, headers = const {}}) {
          if (uri.path.startsWith('/v2/lists/')) {
            if (method == 'GET' && uri.pathSegments.length == 3) reads++;
            if (method == 'PUT' &&
                (uri.pathSegments.length == 3 || uri.path.endsWith('/common'))) {
              attempts++;
              if (refuseWrite) {
                refused++;
                refuseWrite = false;
                return Future.value(SyncResponse(
                  429,
                  {'retry-after': '3600'},
                  utf8.encode('{"error":"rate_limited"}'),
                ));
              }
            }
          }
          return worker.send(method, uri, body: body, headers: headers);
        },
      ),
    );
    await connectV2(aritz, leo, personId: 'leo');
    await acceptRg4PrivacyNotice(leo);
    final leoSync = leo.container.read(syncControllerProvider.notifier);
    await leoSync.syncNow();
    refuseWrite = true;
    await leo.container.read(familyControllerProvider.notifier).upsertRecipient(
      const Recipient(id: 'local', name: 'Leo', colorIndex: 2, archived: false),
    );
    await leoSync.syncNow();
    expect(refused, 1);
    final writesBefore = attempts;
    await aritz.container.read(familyControllerProvider.notifier).upsertRecipient(
      const Recipient(id: 'remote', name: 'Nora', colorIndex: 1, archived: false),
    );
    await aritz.container.read(syncControllerProvider.notifier).syncNow();
    await eventually(
      () => leo.container.read(familyControllerProvider).value!.doc.record(
        Collections.recipients, 'remote',
      ) != null,
      reason: 'the foreground poll downloads the edit during Retry-After',
    );
    expect(attempts, writesBefore);
    expect(leoSync.hasUnsentChanges, isTrue);
    final binding = WidgetsBinding.instance;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    try {
      await leoSync.waitForCurrentSync();
      final pausedReads = reads;
      await Future<void>.delayed(const Duration(milliseconds: 450));
      expect(reads, pausedReads);
    } finally {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }
    await leoSync.waitForCurrentSync();
    final identity = (await leo.container.read(familyStoreProvider).readSyncV2())!;
    final prefs = leo.container.read(sharedPreferencesProvider);
    final key = 'sync.rateLimit.${identity.listId}';
    final saved = prefs.getString('$key.write')!;
    final stamp = saved.substring(identity.syncId.length + 1);
    await prefs.setString(key, '${identity.syncId}:write:$stamp');
    await prefs.remove('$key.write');
    await prefs.remove('sync.installationLimit.write');
    leo.restart();
    await leo.container.read(familyControllerProvider.future);
    await leo.container.read(syncControllerProvider.notifier).syncNow();
    expect(attempts, writesBefore);
  });

  for (final removeWeb in [false, true]) {
    test(
      'QA 56: pair again after removing Nora (remove web: $removeWeb)',
      () async {
        newFamiliesStartInCommonV4 = true;
        final aritz = await familyOwner();
        final nora = await phone();
        final leo = await phone();
        await acceptRg4PrivacyNotice(aritz);
        await connectV2(aritz, nora, personId: 'nora');
        await connectV2(aritz, leo, personId: 'leo');
        await acceptRg4PrivacyNotice(leo);
        final aritzSync = aritz.container.read(syncControllerProvider.notifier);
        final noraSync = nora.container.read(syncControllerProvider.notifier);
        final leoSync = leo.container.read(syncControllerProvider.notifier);
        await acceptRg4PrivacyNotice(nora);
        final a = (await aritz.container.read(
          FutureProvider(AppSyncV2Local.load).future,
        ))!;
        final n = (await nora.container.read(
          FutureProvider(AppSyncV2Local.load).future,
        ))!;
        final client = worker.client();
        final web = await WebPairingGuest.create(transport: client);
        final pairing = await PairingV2Host.start(
          transport: client,
          local: n,
          lock: nora.container.read(v2FamilyLockProvider),
          web: web.qr,
          guestPerson: 'nora',
        );
        await web.poll();
        final answer = (await pairing.poll())!;
        await web.poll();
        expect(web.code, answer.code);
        web.confirmCode();
        await pairing.confirm(confirmedPersonId: 'nora');
        await web.poll();
        final joined = web.joined!;
        final webId = joined.identity.deviceId;
        final webAuth = V2Auth(
          syncId: joined.identity.syncId,
          deviceId: webId,
          credential: web.keys.serviceCredential,
        );
        V2Auth auth(AppSyncV2Local local) => V2Auth(
          syncId: local.identity.syncId,
          deviceId: local.identity.deviceId,
          credential: local.keys.serviceCredential,
        );
        await client.releaseInviteCheckpoint(
          web.qr.inviteId,
          credential: web.keys.serviceCredential,
        );
        await noraSync.syncNow();
        await aritzSync.syncNow();
        await leoSync.syncNow();
        final snapshot = (await client.getList(auth(a)) as V2GetOk).snapshot;
        final doc = (await openCommonEnvelopeV4Simple(
          snapshot.common,
          expectedListId: a.identity.listId,
          expectedSyncId: a.identity.syncId,
          familyKey: a.familyKey,
          purpose: FamilyDocPurpose.sync,
        )).doc;
        final webDoc = doc.set(
          HlcClock(node: webId, last: doc.maxStamp),
          Collections.recipients,
          'nora',
          {'colorIndex': 4},
        );
        expect(
          await client.putCommon(
            webAuth,
            version: snapshot.version,
            common: await sealCommonEnvelopeV4Simple(
              doc: webDoc,
              syncId: a.identity.syncId,
              writer: webId,
              revision: snapshot.version + 1,
              familyKey: a.familyKey,
              purpose: FamilyDocPurpose.sync,
            ),
          ),
          isA<V2WriteOk>(),
        );

        await aritzSync.removeDevice(n.identity.deviceId);
        final afterRemoval =
            (await client.getList(auth(a)) as V2GetOk).snapshot;
        expect(
          afterRemoval.devices.singleWhere((d) => d.deviceId == webId).revoked,
          isTrue,
        );
        if (removeWeb) await aritzSync.removeDevice(webId);
        final freshWeb = await WebPairingGuest.create(transport: client);
        for (final qr in [null, freshWeb.qr]) {
          final host = await PairingV2Host.start(
            transport: client,
            local: a,
            lock: aritz.container.read(v2FamilyLockProvider),
            web: qr,
            guestPerson: qr == null ? 'nora' : 'aritz',
            inviteCopy: false,
          );
          expect(host.inviteId, isNotEmpty);
          await host.cancel();
        }
        await leo.container
            .read(familyControllerProvider.notifier)
            .upsertRecipient(
              const Recipient(
                id: 'leo-added',
                name: 'Leo',
                colorIndex: 2,
                archived: false,
              ),
            );
        await leoSync.syncNow();
        await aritzSync.syncNow();
        final synced = await a.common();
        expect(
          synced.record(Collections.recipients, 'leo-added')?['name'],
          'Leo',
        );
        expect(synced.record(Collections.recipients, 'nora')?['colorIndex'], 4);
      },
    );
  }

  test(
    'QA 57: after removing the last peer and its web, reopen and connect a web',
    () async {
      newFamiliesStartInCommonV4 = true;
      final aritz = await familyOwner();
      final nora = await phone();
      await acceptRg4PrivacyNotice(aritz);
      await connectV2(aritz, nora, personId: 'nora');
      await acceptRg4PrivacyNotice(nora);
      final (web, webId) = await pairWeb(nora, 'nora');
      final beforeRemoval = aritz.container.read(familyStoreProvider);
      final old = (await beforeRemoval.readSyncV2())!;
      expect(
        await aritz.container
            .read(familyControllerProvider.notifier)
            .upsertGift(
              const Gift(
                id: 'nora-gift',
                recipientId: 'nora',
                title: 'Libro',
                status: GiftStatus.idea,
                rawStatus: 'idea',
                surprise: true,
                year: 2026,
              ),
            ),
        isTrue,
      );
      final identity = (await beforeRemoval.load())!.identity;
      // Prepare a phone with history that can retire its temporary online copy.
      await beforeRemoval.saveIdentity(identity.withFormerSelf({'nora'}));
      final peer = (await nora.container
          .read(familyStoreProvider)
          .readSyncV2())!;
      await nora.container
          .read(syncControllerProvider.notifier)
          .waitForCurrentSync();
      final sync = aritz.container.read(syncControllerProvider.notifier);
      await sync.removeDevice(peer.deviceId);
      await sync.waitForCurrentSync();
      expect(worker.hasList(old.syncId), isFalse);
      await expectLater(
        worker.client().getList(
          V2Auth(
            syncId: old.syncId,
            deviceId: webId,
            credential: web.keys.serviceCredential,
          ),
        ),
        completion(isA<V2GetNotFound>()),
      );

      aritz.restart();
      final reopened = aritz.container;
      final store = reopened.read(familyStoreProvider);
      expect((await store.readSyncV2())!.syncId, isNot(old.syncId));
      expect((await store.load())!.identity.selfRecipientId, 'aritz');
      expect((await store.load())!.identity.formerSelf, contains('nora'));
      expect((await store.readRegistry())!.records.single.personId, 'aritz');
      expect(await reopened.read(selfPersonSelectionProvider.future), (
        canChoose: false,
        fixed: true,
      ));
      final controller = reopened.read(syncControllerProvider.notifier);
      expect(await controller.needsSurpriseMigrationNotice(), isFalse);
      final freshWeb = await WebPairingGuest.create(transport: worker.client());
      final host = reopened.read(pairingV2HostProvider.notifier);
      await host.startWeb(freshWeb.qr.url(), guestPerson: 'aritz');
      final state = reopened.read(pairingV2HostProvider);
      expect(
        state.phase,
        PairingV2HostPhase.waiting,
        reason: state.failureCode,
      );
      expect(state.needsPrivacyNotice, isFalse);
      await freshWeb.poll();
      await eventually(
        () =>
            reopened.read(pairingV2HostProvider).phase ==
            PairingV2HostPhase.compare,
        reason: 'the new web reaches code comparison',
      );
      await freshWeb.poll();
      expect(freshWeb.code, reopened.read(pairingV2HostProvider).code);
      freshWeb.confirmCode();
      await host.confirm();
      await host.confirmPerson();
      expect(
        reopened.read(pairingV2HostProvider).phase,
        PairingV2HostPhase.done,
      );
      await freshWeb.poll();
      expect(freshWeb.joined?.personId, 'aritz');
      expect(
        freshWeb.joined!.common.record(Collections.surprises, 'nora-gift'),
        isNotNull,
      );
      final projection = await firstWebView(freshWeb);
      expect(projection.ownPeople, {'aritz', 'nora'});
      expect(projection.giftRecord('nora-gift'), isNull);
    },
  );

  test('RG 4 epoch family can invite again after the last removal', () async {
    final aritz = await familyOwner();
    final store = aritz.container.read(familyStoreProvider);
    final local = await aritz.container.read(
      FutureProvider(ensureV2Family).future,
    );
    final lock = aritz.container.read(v2FamilyLockProvider);
    final client = worker.client();
    // Prepare an existing RG 2 generation and serve its signed RG 4 common.
    // This fake relay has no migration inventory endpoint.
    final engine = SyncV2Engine(
      transport: client,
      local: local,
      withinRoundLock: lock.run,
    );
    await lock.run(() async {
      await store.raiseCommonFormatFloor(2);
      await engine.ensureCreated();
      await SurpriseMigration.accept(local);
      final common = await local.common();
      final view = await (await local.registry()).viewFor(
        me: local.identity.deviceId,
        mySigningKey: local.keys.publicKeys.signing,
        livePeople: livePeopleOf(common),
      );
      final keys = (await local.readCommonKeys())!;
      worker.setCommonForTesting(
        local.identity.syncId,
        await sealCommonEnvelopeV4Epoch(
          doc: common,
          candidate: keys.keyring.entry(keys.lastKid!)!.candidate,
          writer: view.self,
          revision: keys.revision + 1,
          signer: local.keys,
          purpose: FamilyDocPurpose.sync,
        ),
        minCommonFormat: kCommonEnvelopeV4Version,
      );
    });
    await engine.sync();
    expect(await store.readCommonFormatFloor(), kCommonEnvelopeV4Version);
    expect(await store.readCommonKeyMode(), CommonKeyMode.epoch);
    final old = local.identity.syncId;

    final nora = await phone();
    await connectV2(aritz, nora, personId: 'nora');
    await acceptRg4PrivacyNotice(nora);
    final (web, webId) = await pairWeb(nora, 'nora');
    expect(
      await nora.container
          .read(familyControllerProvider.notifier)
          .upsertGift(
            const Gift(
              id: 'aritz-gift',
              recipientId: 'aritz',
              title: 'Libro',
              status: GiftStatus.idea,
              rawStatus: 'idea',
              surprise: true,
              year: 2026,
            ),
          ),
      isTrue,
    );
    await nora.container.read(syncControllerProvider.notifier).syncNow();
    final peer = (await nora.container.read(familyStoreProvider).readSyncV2())!;
    final sync = aritz.container.read(syncControllerProvider.notifier);
    await sync.removeDevice(peer.deviceId);
    await sync.waitForCurrentSync();

    expect(worker.hasList(old), isTrue);
    expect((await store.readSyncV2())!.syncId, old);
    expect(worker.devicesOf(old)[peer.deviceId], isTrue);
    expect(worker.devicesOf(old)[webId], isTrue);
    await expectLater(
      client.getList(
        V2Auth(
          syncId: old,
          deviceId: webId,
          credential: web.keys.serviceCredential,
        ),
      ),
      throwsA(
        isA<SyncTransportException>().having(
          (error) => error.failure,
          'failure',
          SyncFailure.unauthorized,
        ),
      ),
    );
    expect(
      (await store.load())!.doc.record(Collections.surprises, 'aritz-gift'),
      isNotNull,
    );
    expect(
      (await aritz.container.read(personViewProvider.future)).snapshot!.view
          .giftRecord('aritz-gift'),
      isNull,
    );

    final host = aritz.container.read(pairingV2HostProvider.notifier);
    await host.start(guestPerson: 'leo');
    expect(
      aritz.container.read(pairingV2HostProvider).phase,
      PairingV2HostPhase.waiting,
    );
    await host.cancel();
    expect(worker.hasList(old), isTrue);

    final (freshWeb, freshWebId) = await pairWeb(aritz, 'aritz');
    final joined = freshWeb.joined!;
    expect(joined.personId, 'aritz');
    expect(joined.commonMode, CommonKeyMode.epoch);
    expect(
      joined.common.record(Collections.surprises, 'aritz-gift'),
      isNotNull,
    );
    final webView = PersonView.web(
      joined.common,
      pairingMobile: await joined.registry.viewFor(
        me: local.identity.deviceId,
        mySigningKey: local.keys.publicKeys.signing,
        livePeople: livePeopleOf(joined.common),
        rules: IdentityRules.common4,
      ),
      webDeviceId: freshWebId,
      localPersonId: joined.personId,
    );
    expect(webView.hasApprovedIdentity, isTrue);
    expect(webView.giftRecord('aritz-gift'), isNull);
    final leo = await phone();
    await connectV2(aritz, leo, personId: 'leo');
    expect(
      (await leo.container.read(familyStoreProvider).readSyncV2())!.syncId,
      old,
    );
  });

  for (final sameSession in [false, true]) {
    test('RG 4 automatic retirement keeps the fixed person after a lost DELETE '
        '${sameSession ? 'and WebSocket close 4404' : 'and restart'}', () async {
      newFamiliesStartInCommonV4 = true;
      var lostResponse = false;
      var offline = false;
      var watching = false;
      var gone = false;
      final transport = SyncV2Client(
        base: Uri.parse('https://sync.test'),
        openSocket: sameSession
            ? (uri, protocols) => worker.socket(uri, protocols).map((event) {
                if (event is SyncOpenEvent) watching = true;
                // The socket adapter delivers close code 4404 as SyncGoneEvent.
                if (event is SyncGoneEvent) gone = true;
                return event;
              })
            : null,
        sendRequest: (method, uri, {body, headers = const {}}) async {
          if (offline) {
            throw const SyncTransportException(SyncFailure.network, 'offline');
          }
          final automaticDelete =
              method == 'DELETE' && headers['X-Automatic-Retirement'] == 'true';
          if (automaticDelete) offline = true;
          final response = await worker.send(
            method,
            uri,
            body: body,
            headers: headers,
          );
          if (automaticDelete) {
            expect(response.status, 204);
            lostResponse = true;
            throw const SyncTransportException(
              SyncFailure.network,
              'lost response',
            );
          }
          return response;
        },
      );
      final aritz = await familyOwner(
        transport: transport,
        timing: const SyncTiming(
          debounce: Duration(days: 1),
          backoff: [Duration(milliseconds: 80)],
          invitePoll: Duration(milliseconds: 30),
          inviteHostPoll: Duration(milliseconds: 30),
        ),
      );
      final nora = await phone();
      await acceptRg4PrivacyNotice(aritz);
      await connectV2(aritz, nora, personId: 'nora');
      final store = aritz.container.read(familyStoreProvider);
      final old = (await store.readSyncV2())!.syncId;
      final peer = (await nora.container
          .read(familyStoreProvider)
          .readSyncV2())!;
      await nora.container
          .read(syncControllerProvider.notifier)
          .waitForCurrentSync();
      final sync = aritz.container.read(syncControllerProvider.notifier);
      // Resolve the original pairing's cleanup before testing retirement alone.
      await sync.dropV2InviteCopy(onlyMarked: true);
      await sync.syncNow();
      if (sameSession) await eventually(() => watching);
      await sync.removeDevice(peer.deviceId);
      await sync.waitForCurrentSync();
      expect(lostResponse, isTrue);
      expect(worker.hasList(old), isFalse);
      expect((await store.readSyncV2())!.syncId, old);

      if (sameSession) {
        await eventually(() {
          return gone &&
              aritz.container.read(syncControllerProvider).phase ==
                  SyncPhase.offline;
        }, reason: '4404 starts reconciliation while the network is down');
        offline = false;
        await eventually(
          () async => (await store.readSyncV2())!.syncId != old,
          reason: 'sync retries the retirement in the same session',
        );
        await sync.waitForCurrentSync();
      } else {
        offline = false;
        aritz.restart();
        await aritz.container.read(syncControllerProvider.notifier).syncNow();
      }
      final reopened = aritz.container;
      final reopenedSync = reopened.read(syncControllerProvider.notifier);
      final reopenedStore = reopened.read(familyStoreProvider);
      expect((await reopenedStore.readSyncV2())!.syncId, isNot(old));
      expect((await reopenedStore.load())!.identity.selfRecipientId, 'aritz');
      expect(await reopened.read(selfPersonSelectionProvider.future), (
        canChoose: false,
        fixed: true,
      ));
      expect(await reopenedSync.needsSurpriseMigrationNotice(), isFalse);
      final source = await reopened.read(generationStoreProvider).open(old);
      expect(
        await source.family.pendingAutomaticRetirementVersion(old),
        isNull,
      );
    });
  }

  for (final scenario in [
    'preflight 404',
    'recovery_active',
    'explicit leave',
  ]) {
    test('RG 4 automatic retirement clears the intent after $scenario', () async {
      newFamiliesStartInCommonV4 = true;
      String? oldPath;
      var oldListReads = 0;
      var automaticDeletes = 0;
      var leaving = false;
      var reconciling = false;
      final reconciliationStarted = Completer<void>();
      final releaseReconciliation = Completer<void>();
      late FamilyStore store;
      late String old;
      final transport = SyncV2Client(
        base: Uri.parse('https://sync.test'),
        sendRequest: (method, uri, {body, headers = const {}}) async {
          if (uri.path == oldPath) {
            if (method == 'GET' &&
                reconciling &&
                headers.containsKey('If-None-Match')) {
              reconciling = false;
              reconciliationStarted.complete();
              await releaseReconciliation.future;
              return SyncResponse(
                404,
                const {},
                Uint8List.fromList(utf8.encode('{"error":"not_found"}')),
              );
            }
            if (method == 'GET' && leaving) {
              expect(
                await store.pendingAutomaticRetirementVersion(old),
                isNull,
              );
              throw const SyncTransportException(
                SyncFailure.network,
                'offline',
              );
            }
            if (method == 'GET' &&
                scenario == 'preflight 404' &&
                ++oldListReads == 2) {
              expect(
                await store.pendingAutomaticRetirementVersion(old),
                isNull,
              );
              // Expire the copy between the sync round and its retirement GET.
              final expired = await worker.send(
                'DELETE',
                uri,
                headers: {...headers, 'If-Match': '"${worker.versionOf(old)}"'},
              );
              expect(expired.status, 204);
            }
            if (method == 'DELETE' &&
                headers['X-Automatic-Retirement'] == 'true') {
              automaticDeletes++;
              final version = await store.pendingAutomaticRetirementVersion(
                old,
              );
              expect(headers['If-Match'], '"$version"');
              if (scenario == 'explicit leave') {
                throw const SyncTransportException(
                  SyncFailure.network,
                  'lost response',
                );
              }
              return SyncResponse(
                409,
                const {},
                Uint8List.fromList(utf8.encode('{"error":"recovery_active"}')),
              );
            }
          }
          return worker.send(method, uri, body: body, headers: headers);
        },
      );
      final aritz = await familyOwner(transport: transport);
      final nora = await phone();
      await acceptRg4PrivacyNotice(aritz);
      await connectV2(aritz, nora, personId: 'nora');
      store = aritz.container.read(familyStoreProvider);
      old = (await store.readSyncV2())!.syncId;
      final sync = aritz.container.read(syncControllerProvider.notifier);
      await sync.dropV2InviteCopy(onlyMarked: true);
      await sync.waitForCurrentSync();
      await nora.container.read(syncControllerProvider.notifier).leaveFamily();
      oldPath = '/v2/lists/$old';
      await sync.syncNow();

      if (scenario == 'preflight 404') {
        expect(oldListReads, 2);
        expect(automaticDeletes, 0);
      } else {
        expect(automaticDeletes, greaterThan(0));
        if (scenario == 'explicit leave') {
          expect(await store.pendingAutomaticRetirementVersion(old), isNotNull);
          reconciling = true;
          final round = sync.syncNow();
          await reconciliationStarted.future;
          leaving = true;
          final leaveResult = expectLater(
            sync.leaveFamily(),
            throwsA(isA<SyncTransportException>()),
          );
          releaseReconciliation.complete();
          await round;
          await leaveResult;
          leaving = false;
          expect((await store.readSyncV2())!.syncId, old);
        }
        expect(await store.pendingAutomaticRetirementVersion(old), isNull);
        final expired = await worker.client().deleteList(
          V2Auth(
            syncId: old,
            deviceId: (await store.readSyncV2())!.deviceId,
            credential:
                (await aritz.container.read(deviceKeysStoreProvider).read())!
                    .serviceCredential,
          ),
          version: worker.versionOf(old)!,
        );
        expect(expired, isA<V2WriteOk>());
        await sync.syncNow();
      }

      expect((await store.readSyncV2())!.syncId, isNot(old));
      final identity = (await store.load())!.identity;
      // The list is gone and nobody removed this phone: it stays the same.
      expect(identity.selfRecipientId, 'aritz');
      expect(identity.inheritedSharedList, isFalse);
      expect(identity.formerSelf, contains('aritz'));
      expect(await sync.needsSurpriseMigrationNotice(), isFalse);
      final source = await aritz.container
          .read(generationStoreProvider)
          .open(old);
      expect(
        await source.family.pendingAutomaticRetirementVersion(old),
        isNull,
      );
    });
  }

  test(
    'QA 57: a web that forgets its credential disappears from rows',
    () async {
      newFamiliesStartInCommonV4 = true;
      final aritz = await familyOwner();
      final nora = await phone();
      await acceptRg4PrivacyNotice(aritz);
      await connectV2(aritz, nora, personId: 'nora');
      final (web, webId) = await pairWeb(aritz, 'aritz');
      final sync = aritz.container.read(syncControllerProvider.notifier);
      await sync.syncNow();
      expect(
        (await rowsOf(aritz))!.map((row) => row.deviceId),
        contains(webId),
      );
      final identity = web.joined!.identity;
      await worker.client().revoke(
        V2Auth(
          syncId: identity.syncId,
          deviceId: webId,
          credential: web.keys.serviceCredential,
        ),
        webId,
      );
      await sync.syncNow();
      expect(
        (await rowsOf(aritz))!.map((row) => row.deviceId),
        isNot(contains(webId)),
      );
      aritz.restart();
      expect(
        (await rowsOf(aritz))!.map((row) => row.deviceId),
        isNot(contains(webId)),
      );
    },
  );

  test('QA 57: web approval keeps the 429 Retry-After', () async {
    newFamiliesStartInCommonV4 = true;
    final transport = SyncV2Client(
      base: Uri.parse('https://sync.test'),
      sendRequest: (method, uri, {body, headers = const {}}) {
        if (method == 'POST' && uri.path.endsWith('/approve')) {
          worker.rateLimitNext = 61;
        }
        return worker.send(method, uri, body: body, headers: headers);
      },
    );
    final aritz = await familyOwner(transport: transport);
    await acceptRg4PrivacyNotice(aritz);
    final web = await WebPairingGuest.create(transport: worker.client());
    final host = aritz.container.read(pairingV2HostProvider.notifier);
    await host.startWeb(web.qr.url(), guestPerson: 'aritz');
    await web.poll();
    await eventually(
      () =>
          aritz.container.read(pairingV2HostProvider).phase ==
          PairingV2HostPhase.compare,
      reason: 'the web reaches code comparison',
    );
    await web.poll();
    web.confirmCode();
    await host.confirm();
    await host.confirmPerson();
    final state = aritz.container.read(pairingV2HostProvider);
    expect(state.phase, PairingV2HostPhase.failed);
    expect(state.approveFailed, isTrue);
    expect(state.rateLimited, isTrue);
    expect(state.retryAfter, const Duration(seconds: 61));
  });

  test(
    'RG 4: salir y volver por QR conserva los regalos y el historial',
    () async {
      newFamiliesStartInCommonV4 = true;
      final aritz = await familyOwner();
      final secrets = _ActivationSecrets();
      final formerNora = await phone(secrets: secrets);
      final other = await phone();
      await acceptRg4PrivacyNotice(aritz);
      await connectV2(aritz, formerNora, personId: 'nora');
      await connectV2(aritz, other, personId: 'leo');

      final host = aritz.container.read(familyControllerProvider.notifier);
      await host.upsertRecipient(
        const Recipient(
          id: 'aritz-other',
          name: 'Aritz',
          colorIndex: 2,
          archived: false,
        ),
      );
      for (final (id, person) in [
        ('nora-gift', 'nora'),
        ('leo-gift', 'leo'),
        ('other-gift', 'aritz-other'),
      ]) {
        expect(
          await host.upsertGift(
            Gift(
              id: id,
              recipientId: person,
              title: 'Libro',
              status: GiftStatus.idea,
              rawStatus: 'idea',
              surprise: person != 'aritz-other',
              year: 2026,
            ),
          ),
          isTrue,
        );
      }
      await aritz.container.read(syncControllerProvider.notifier).syncNow();
      final guestSync = formerNora.container.read(
        syncControllerProvider.notifier,
      );
      await guestSync.syncNow();
      final store = formerNora.container.read(familyStoreProvider);
      Set<String> giftsIn(FamilyDoc doc) => {
        for (final collection in [Collections.gifts, Collections.surprises])
          for (final record in doc.recordsIn(collection))
            if (!record.isDeleted) record.id,
      };
      const gifts = ['nora-gift', 'leo-gift', 'other-gift'];
      expect(giftsIn((await store.load())!.doc), containsAll(gifts));
      final departed = (await store.readSyncV2())!;

      await guestSync.stopSyncing();
      final generations = formerNora.container.read(generationStoreProvider);
      final localId = (await generations.activeSyncId())!;
      expect(localId, isNot(departed.syncId));
      expect((await store.load())!.identity.formerSelf, contains('nora'));

      secrets.rejectNextActivation = true;
      await connectV2(
        aritz,
        formerNora,
        personId: 'leo',
        replace: true,
        scanQr: true,
      );
      expect(secrets.rejectNextActivation, isFalse);
      expect(await generations.activeSyncId(), departed.syncId);
      final rejoined = (await store.load())!;
      expect(rejoined.identity.node, isNot(departed.deviceId));
      expect(rejoined.identity.selfRecipientId, 'leo');
      expect(rejoined.identity.formerSelf, contains('nora'));
      final visible = await formerNora.container.read(
        personViewProvider.future,
      );
      expect(visible.snapshot!.view.ownPeople, {'nora', 'leo'});
      expect(visible.snapshot!.view.giftRecord('nora-gift'), isNull);
      expect(visible.snapshot!.view.giftRecord('leo-gift'), isNull);
      expect(visible.snapshot!.view.giftRecord('other-gift'), isNotNull);
      expect(giftsIn(rejoined.doc), containsAll(gifts));
      final source = await generations.open(localId);
      expect(giftsIn((await source.family.load())!.doc), containsAll(gifts));

      await acceptRg4PrivacyNotice(formerNora);
      final web = await WebPairingGuest.create(transport: worker.client());
      final container = formerNora.container;
      final browserHost = container.read(pairingV2HostProvider.notifier);
      await browserHost.startWeb(web.qr.url());
      expect(
        container.read(pairingV2HostProvider).phase,
        PairingV2HostPhase.waiting,
      );
      await web.poll();
      await eventually(
        () =>
            container.read(pairingV2HostProvider).phase ==
            PairingV2HostPhase.compare,
      );
      await web.poll();
      expect(web.code, container.read(pairingV2HostProvider).code);
      web.confirmCode();
      await browserHost.confirm();
      await browserHost.confirmPerson();
      expect(
        container.read(pairingV2HostProvider).phase,
        PairingV2HostPhase.done,
      );
      await web.poll();
      expect(giftsIn(web.joined!.common), containsAll(gifts));
      final projection = await firstWebView(web);
      expect(projection.giftRecord('nora-gift'), isNull);
      expect(projection.giftRecord('leo-gift'), isNull);
      expect(projection.giftRecord('other-gift'), isNotNull);
      expect(projection.ownPeople, {'nora', 'leo'});
    },
  );

  test('RG 4: una vuelta en silencio sin novedades renueva la hora de '
      '«Sincronizado hace N min»', () async {
    final previous = newFamiliesStartInCommonV4;
    newFamiliesStartInCommonV4 = true;
    addTearDown(() => newFamiliesStartInCommonV4 = previous);
    final aritz = await familyOwner();
    final leo = await phone();
    expect(
      await leo.container.read(identityRulesProvider.future),
      IdentityRules.legacy,
    );
    await aritz.container
        .read(pairingV2HostProvider.notifier)
        .start(guestPerson: 'leo');
    await aritz.container
        .read(syncControllerProvider.notifier)
        .acceptSurpriseMigrationNotice();
    await connectV2(aritz, leo, personId: 'leo');
    expect(
      await leo.container.read(identityRulesProvider.future),
      IdentityRules.common4,
    );
    final sync = aritz.container.read(syncControllerProvider.notifier);
    await sync.syncNow();
    await sync.syncNow();
    final before = aritz.container.read(syncControllerProvider);
    expect(before.phase, SyncPhase.synced);
    // Sin ningún cambio, pasados 16 minutos: «Sincronizar ahora» confirma
    // con el servidor y la hora avanza (antes se quedaba en «hace 16 min»).
    final later = Clock(() => DateTime.now().add(const Duration(minutes: 16)));
    await withClock(later, sync.syncNow);
    final after = aritz.container.read(syncControllerProvider);
    expect(after.phase, SyncPhase.synced);
    expect(
      after.lastSyncAt!.difference(before.lastSyncAt!),
      greaterThanOrEqualTo(const Duration(minutes: 15)),
    );
  });

  test(
    'F1: Nora incorpora a Leo tras el corte y los regaladores convergen',
    () async {
      final aritz = await familyOwner();
      final nora = await phone();
      final leo = await phone();
      await connectV2(aritz, nora, personId: 'nora');
      final a = aritz.container;
      final n = nora.container;
      final l = leo.container;
      final aSync = a.read(syncControllerProvider.notifier);
      final nSync = n.read(syncControllerProvider.notifier);
      final aFamily = a.read(familyControllerProvider.notifier);
      final aStore = a.read(familyStoreProvider);
      final identity = (await aStore.readSyncV2())!;
      final sid = identity.syncId;
      const book = Gift(
        id: 'legacy-surprise',
        recipientId: 'nora',
        title: 'Libro',
        status: GiftStatus.idea,
        rawStatus: 'idea',
        surprise: true,
        year: 2026,
      );
      await nSync.syncNow();
      await aSync.syncNow();
      expect(await aFamily.upsertGift(book), isTrue);
      await aSync.syncNow();
      await nSync.syncNow();

      // Reproduce el punto de partida de 1.0.10: Nora avala, Aritz es
      // el único que abre su slot y Leo aún carece de credencial.
      final slot = (await aStore.readSlots()).slotOf(
        'nora',
        identity.deviceId,
      )!;
      final aRing = await a
          .read(deviceKeysStoreProvider)
          .readKeyring(identity.listId);
      final nRing = await n
          .read(deviceKeysStoreProvider)
          .readKeyring(identity.listId);
      expect(
        aRing.keyFor('nora', slot.header.epoch, slot.header.kid),
        isNotNull,
      );
      expect(nRing.keyFor('nora', slot.header.epoch, slot.header.kid), isNull);
      expect(worker.devicesOf(sid), hasLength(2));
      final host = n.read(pairingV2HostProvider.notifier);
      await host.start(guestPerson: 'leo');
      final beforeCut = inviteIdFromUri(
        n.read(pairingV2HostProvider).link!,
        kTestHost,
      )!;
      final guest = l.read(pairingV2GuestProvider.notifier);
      await guest.begin(beforeCut);
      await eventually(
        () =>
            n.read(pairingV2HostProvider).phase == PairingV2HostPhase.compare &&
            l.read(pairingV2GuestProvider).phase == PairingV2GuestPhase.compare,
        reason: 'ambos confirman el código de la invitación anterior al corte',
      );

      // Publica el resultado de un corte ya cubierto con la rama que abrió
      // Aritz. El checkpoint y la admisión posteriores usan el flujo real.
      final common = a.read(familyControllerProvider).requireValue.doc;
      final secret = (await aStore.readScope('nora'))!
          .record(Collections.gifts, book.id)!;
      final full = FamilyDoc(
        listId: common.listId,
        collections: {
          ...common.collections,
          Collections.surprises: {book.id: secret},
        },
      );
      worker.setCommonForTesting(
        sid,
        await sealCommonEnvelopeV4Simple(
          doc: full,
          syncId: sid,
          writer: identity.deviceId,
          revision: worker.versionOf(sid)! + 1,
          familyKey: aFamily.familyKey!,
          purpose: FamilyDocPurpose.sync,
        ),
        minCommonFormat: kCommonEnvelopeV4Version,
      );
      guest.confirmCode();
      await host.confirm();
      await guest.pollNow();
      expect(n.read(pairingV2HostProvider).versionMismatch, isTrue);
      expect(
        l.read(pairingV2GuestProvider).phase,
        isNot(PairingV2GuestPhase.done),
      );
      expect(await l.read(familyStoreProvider).readSyncV2(), isNull);
      expect(worker.devicesOf(sid), hasLength(2));

      await nSync.acceptSurpriseMigrationNotice();
      await aSync.acceptSurpriseMigrationNotice();
      await connectV2(nora, leo, personId: 'leo');
      final lSync = l.read(syncControllerProvider.notifier);
      await lSync.resumeAfterPairing();
      await lSync.acceptSurpriseMigrationNotice();
      final lFamily = l.read(familyControllerProvider.notifier);
      expect(
        await lFamily.upsertGift(
          const Gift(
            id: 'new-surprise',
            recipientId: 'nora',
            title: 'Cometa',
            status: GiftStatus.idea,
            rawStatus: 'idea',
            surprise: true,
            year: 2026,
          ),
        ),
        isTrue,
      );
      final leoDoc = l.read(familyControllerProvider).requireValue.doc;
      expect(
        leoDoc.record(Collections.surprises, 'new-surprise')?['title'],
        'Cometa',
      );
      await lSync.syncNow();
      final committed = (await worker.client().getList(
        V2Auth(
          syncId: sid,
          deviceId: identity.deviceId,
          credential:
              (await a.read(deviceKeysStoreProvider).read())!.serviceCredential,
        ),
      ) as V2GetOk).snapshot;
      final opened = await openCommonEnvelopeV4Simple(
        committed.common,
        expectedListId: identity.listId,
        expectedSyncId: sid,
        familyKey: aFamily.familyKey!,
        purpose: FamilyDocPurpose.sync,
      );
      expect(
        opened.doc.record(Collections.surprises, book.id)?['title'],
        'Libro',
      );
      expect(
        opened.doc.record(Collections.surprises, 'new-surprise')?['title'],
        'Cometa',
        reason:
            'estado del escritor: ${l.read(syncControllerProvider).phase.name}',
      );
      await aSync.syncNow();
      await nSync.syncNow();
      for (final giver in [a, l]) {
        final projection = (await giver
            .read(familyControllerProvider.notifier)
            .currentPersonView())!;
        expect(projection.giftRecord(book.id)?['title'], 'Libro');
        expect(projection.giftRecord('new-surprise')?['title'], 'Cometa');
      }
      final noraView = (await n
          .read(familyControllerProvider.notifier)
          .currentPersonView())!;
      expect(noraView.giftRecord(book.id), isNull);
      expect(noraView.giftRecord('new-surprise'), isNull);
      expect((await l.read(familyStoreProvider).readSyncV2())?.syncId, sid);
      expect(worker.devicesOf(sid), hasLength(3));
      expect(worker.createdLists, 1);
    },
  );

  test('B7: tras el corte, el invitado nace con la marca y la clave común '
      'guardadas, y sincroniza', () async {
    final a = await familyOwner();
    await a.container.read(familyStoreProvider).raiseCommonFormatFloor(2);
    final b = await phone();
    await b.container.read(familyControllerProvider.future);
    await connectV2(a, b, personId: 'leo');
    final store = b.container.read(familyStoreProvider);
    expect(await store.readCommonFormatFloor(), 2);
    expect(await store.readCommonKeys(), isNotNull);
    expect(await store.commonKeysMarked(), isTrue);
    expect(
      V2SyncState.fromJson(await store.readSyncV2State()).commonFormatV2,
      isTrue,
    );
    expect(await store.readPendingV2(), isNull);
    await b.container.read(syncControllerProvider.notifier).syncNow();
    expect(
      b.container.read(syncControllerProvider).phase,
      isNot(SyncPhase.error),
    );
    expect(
      {
        for (final r
            in b.container
                .read(familyControllerProvider)
                .value!
                .fullView
                .recipients)
          r.id,
      },
      {'aritz', 'nora', 'leo', kGuestGiver},
    );
  });

  test(
    'un checkpoint dañado se reintenta con la misma invitación y credencial',
    () async {
      final a = await familyOwner();
      final b = await phone();
      await b.container.read(familyControllerProvider.future);
      String? inviteId;
      worker.tamper = (method, uri, response) {
        if (method == 'GET' &&
            uri.path.endsWith('/checkpoint') &&
            response.status == 200) {
          inviteId = uri.pathSegments[2];
          final json = response.json();
          return SyncResponse(
            200,
            response.headers,
            Uint8List.fromList(
              utf8.encode(
                jsonEncode({
                  ...json,
                  'common': encodeBase64Url(List<int>.filled(48, 1)),
                }),
              ),
            ),
          );
        }
        return response;
      };
      await approveV2(a, b);
      final guest = b.container.read(pairingV2GuestProvider.notifier);
      final keys = b.container.read(deviceKeysStoreProvider);
      final credential = (await keys.read())!.serviceCredential;
      await guest.pollNow();
      expect(inviteId, isNotNull);
      expect(await b.container.read(familyStoreProvider).readSyncV2(), isNull);
      expect(
        b.container.read(pairingV2GuestProvider).phase,
        PairingV2GuestPhase.waitingApproval,
      );
      expect((await keys.read())!.serviceCredential, orderedEquals(credential));
      guest.reset();
      await guest.begin(inviteId!);
      worker.tamper = null;
      await guest.pollNow();
      expect(
        await b.container.read(familyStoreProvider).readSyncV2(),
        isNotNull,
      );
      expect((await keys.read())!.serviceCredential, orderedEquals(credential));
    },
  );

  test('M3: cancelar después de que el anfitrión apruebe y volver a '
      'emparejar no da credential_exists', () async {
    final a = await familyOwner();
    final b = await phone();
    await b.container.read(familyControllerProvider.future);
    // El invitado no llega a ver la aprobación (sigue esperando).
    worker.tamper = (method, uri, response) =>
        uri.path.endsWith('/result') && response.status == 200
        ? SyncResponse(
            202,
            response.headers,
            Uint8List.fromList(
              utf8.encode(
                jsonEncode({
                  'status': 'pending',
                  'reveal': response.json()['reveal'],
                }),
              ),
            ),
          )
        : response;
    await approveV2(a, b);
    await eventually(
      () =>
          a.container.read(pairingV2HostProvider).phase ==
          PairingV2HostPhase.done,
      reason: 'aprobado en el servidor',
    );
    b.container.read(pairingV2GuestProvider.notifier).cancel();
    worker.tamper = null;
    a.container.read(pairingV2HostProvider.notifier).dismiss();
    await connectV2(a, b, personId: 'leo');
    final syncId =
        (await b.container.read(familyStoreProvider).readSyncV2())!.syncId;
    // El anfitrión, el que se canceló y el de ahora.
    expect(worker.devicesOf(syncId).keys, hasLength(3));
  });

  test('P1 (M3, B2): una instalación cortada antes del documento se deshace '
      'y cambia la credencial al volver a emparejar', () async {
    final a = await familyOwner();
    await a.container.read(familyStoreProvider).raiseCommonFormatFloor(2);
    final secrets = _CrashOnceSecrets('family.syncV2State');
    final b = await phone(secrets: secrets);
    await b.container.read(familyControllerProvider.future);
    await approveV2(a, b);
    await eventually(
      () =>
          b.container.read(pairingV2GuestProvider).phase ==
          PairingV2GuestPhase.failed,
      reason: 'la instalación se corta',
    );
    final store = b.container.read(familyStoreProvider);
    expect(await store.readPendingV2(), isNotNull);
    expect(await store.readCommonKeys(), isNotNull);
    final first = (await b.container.read(deviceKeysStoreProvider).read())!
        .serviceCredential;
    a.container.read(pairingV2HostProvider.notifier).dismiss();
    await connectV2(a, b, personId: 'leo');
    final keys = (await b.container.read(deviceKeysStoreProvider).read())!;
    expect(keys.serviceCredential, isNot(first));
    expect(await store.readPendingV2(), isNull);
    expect(await store.readSyncV2(), isNotNull);
    expect(await store.readCommonFormatFloor(), 2);
    final syncId = (await store.readSyncV2())!.syncId;
    // El anfitrión, el fantasma y el de ahora.
    expect(worker.devicesOf(syncId).keys, hasLength(3));
  });

  test('B7: un reinicio durante la instalación termina con la marca antes '
      'de la identidad, sin volver a emparejar', () async {
    final a = await familyOwner();
    await a.container.read(familyStoreProvider).raiseCommonFormatFloor(2);
    final secrets = _CrashOnceSecrets('family.commonFormatFloor');
    final b = await phone(secrets: secrets);
    await b.container.read(familyControllerProvider.future);
    await approveV2(a, b);
    await eventually(
      () =>
          b.container.read(pairingV2GuestProvider).phase ==
          PairingV2GuestPhase.failed,
      reason: 'la instalación se corta',
    );
    var store = b.container.read(familyStoreProvider);
    expect(await store.readCommonKeys(), isNotNull, reason: 'claves antes');
    // La vuelta siguiente (aquí o tras reiniciar) termina el pendiente: la
    // identidad nunca está sin la marca.
    if (await store.readSyncV2() != null) {
      expect(await store.readCommonFormatFloor(), 2);
    } else {
      expect(await store.readPendingV2(), isNotNull);
    }
    b.restart();
    await b.container.read(familyControllerProvider.future);
    await b.container.read(syncControllerProvider.notifier).syncNow();
    store = b.container.read(familyStoreProvider);
    expect(await store.readCommonFormatFloor(), 2);
    expect(await store.readSyncV2(), isNotNull);
    expect(await store.readPendingV2(), isNull);
    expect(
      worker.devicesOf((await store.readSyncV2())!.syncId).keys,
      hasLength(2),
    );
  });

  for (final version in [3, 4, 7]) {
    test('ronda 4: aprobación v$version deja incompatibilidad propia en el '
        'estado del invitado sin instalar la familia', () async {
      final a = await familyOwner();
      final b = await phone();
      await b.container.read(familyControllerProvider.future);
      await hostWithPerson(a);
      final host = a.container.read(pairingV2HostProvider.notifier);
      await host.start(guestPerson: kGuestGiver);
      final link = a.container.read(pairingV2HostProvider).link!;
      final guest = b.container.read(pairingV2GuestProvider.notifier);
      await guest.begin(link.substring(link.indexOf('#') + 1));
      await eventually(
        () =>
            a.container.read(pairingV2HostProvider).phase ==
                PairingV2HostPhase.compare &&
            b.container.read(pairingV2GuestProvider).phase ==
                PairingV2GuestPhase.compare,
      );
      worker.tamper = (method, uri, response) {
        if (uri.path.endsWith('/result') && response.status == 200) {
          final json = response.json();
          if (json['package'] is Map) {
            return SyncResponse(
              response.status,
              response.headers,
              Uint8List.fromList(
                utf8.encode(
                  jsonEncode({
                    ...json,
                    'package': {...json['package'] as Map, 'v': version},
                  }),
                ),
              ),
            );
          }
        }
        return response;
      };
      guest.confirmCode();
      await host.confirm();
      await eventually(
        () =>
            b.container.read(pairingV2GuestProvider).phase ==
            PairingV2GuestPhase.failed,
      );
      expect(
        b.container.read(pairingV2GuestProvider).failureCode,
        'approval:PairingV2VersionMismatchException',
      );
      expect(b.container.read(pairingV2GuestProvider).versionMismatch, isTrue);
      expect(await b.container.read(familyStoreProvider).readSyncV2(), isNull);
    });
  }

  for (final crash in [false, true]) {
    test(
      'ronda 2: controlador y almacén recuperan revocación ${crash ? "tras guardar solo la operación" : "sin red y sin pareja"}',
      () async {
        var offline = false;
        final lock = _ObservedFamilyLock();
        final secrets = _RevocationSecrets();
        final dir = await Directory.systemTemp.createTemp('regalos_revoke');
        addTearDown(() => dir.delete(recursive: true));
        final disk = DirectoryFileStore(
          () async => dir,
          excludeFromBackupHook: (_) async {},
        );
        final client = worker.client();
        final transport = SyncV2Client(
          base: client.base,
          sendRequest: (method, uri, {body, headers = const {}}) async {
            if (offline && uri.path.endsWith('/revoke')) {
              throw const SyncTransportException(
                SyncFailure.network,
                'sin red',
              );
            }
            return worker.send(method, uri, body: body, headers: headers);
          },
        );
        final a = await familyOwner(
          disk: disk,
          secrets: secrets,
          transport: transport,
          lock: lock,
        );
        final b = await phone();
        await b.container.read(familyControllerProvider.future);
        await connectV2(a, b, personId: 'leo');
        final controller = a.container.read(syncControllerProvider.notifier);
        await controller.setEnabled(false);
        await b.container
            .read(syncControllerProvider.notifier)
            .setEnabled(false);
        final store = a.container.read(familyStoreProvider);
        final identity = (await store.readSyncV2())!;
        final other = (await b.container
            .read(familyStoreProvider)
            .readSyncV2())!;
        // Keep a live web credential while this test inspects the old signed
        // registry after recovery. With no other access the copy now retires.
        worker.addCredentialForTesting(
          identity.syncId,
          'nora-web',
          Uint8List(32),
          role: 'web',
        );
        final keys = (await a.container.read(deviceKeysStoreProvider).read())!;
        final anchor = RegistryAnchor(
          deviceId: identity.deviceId,
          signingKey: keys.publicKeys.signing,
        );
        final before = (await store.readRegistry(anchor: anchor))!;
        final view = await before.viewFor(
          me: identity.deviceId,
          mySigningKey: keys.publicKeys.signing,
          livePeople: {'aritz', 'nora', 'leo'},
        );
        final initial = SurpriseKey(
          personId: 'nora',
          epoch: view.epoch,
          bytes: List.filled(32, 42),
          audience: view.entitledDevices('nora'),
        );
        await a.container
            .read(deviceKeysStoreProvider)
            .updateKeyring(identity.listId, (_) => SurpriseKeyring([initial]));
        offline = true;
        secrets.crash = crash;
        // Mientras otra operación v2 mantiene la cola, quitar un móvil no
        // puede leer ni escribir el estado. Después se inyecta el cierre.
        final gate = _WriteGate();
        addTearDown(gate.release);
        final holding = lock.run(gate.pause);
        await gate.entered.future;
        final requested = lock.nextRequest();
        final removal = expectLater(
          controller.removeDevice(other.deviceId),
          throwsA(anyOf(isA<SyncTransportException>(), isA<StateError>())),
        );
        try {
          await requested.timeout(const Duration(seconds: 3));
          expect(
            V2SyncState.fromJson(await store.readSyncV2State())
                .pendingRevocations,
            isEmpty,
          );
        } finally {
          gate.release();
        }
        await holding;
        await removal;
        final pending = V2SyncState.fromJson(await store.readSyncV2State());
        expect(pending.pendingRevocations, contains(other.deviceId));
        if (crash) {
          expect(
            (await store.readRegistry(anchor: anchor))!.sameAs(before),
            isTrue,
            reason: 'el cierre sucede antes de escribir la declaración en el registro',
          );
        } else {
          final after = await (await store.readRegistry(anchor: anchor))!
              .viewFor(
                me: identity.deviceId,
                mySigningKey: keys.publicKeys.signing,
                livePeople: {'aritz', 'nora', 'leo'},
              );
          expect(after.paired, isFalse);
        }
        expect(worker.devicesOf(identity.syncId)[other.deviceId], isFalse);
        a.restart();
        await a.container.read(familyControllerProvider.future);
        final restarted = a.container.read(syncControllerProvider.notifier);
        await eventually(
          () =>
              a.container.read(syncControllerProvider).phase ==
              SyncPhase.disabled,
          reason: 'al reabrir se cargan las preferencias de sincronización',
        );
        offline = false;
        await restarted.setEnabled(true);
        await restarted.syncNow();
        final recoveredStore = a.container.read(familyStoreProvider);
        final recovered = (await recoveredStore.readRegistry(anchor: anchor))!;
        final after = await recovered.viewFor(
          me: identity.deviceId,
          mySigningKey: keys.publicKeys.signing,
          livePeople: {'aritz', 'nora', 'leo'},
        );
        expect(after.revoked, contains(other.deviceId));
        expect(
          after.epoch,
          view.epoch + 1,
          reason: 'reaplicar la declaración firmada no abre otra época',
        );
        expect(worker.devicesOf(identity.syncId)[other.deviceId], isTrue);
        final finalState = V2SyncState.fromJson(
          await recoveredStore.readSyncV2State(),
        );
        expect(finalState.pendingRevocations, isEmpty);
        expect(finalState.revocationOperations, isEmpty);
        final rotated = await a.container
            .read(deviceKeysStoreProvider)
            .readKeyring(identity.listId);
        expect(rotated.latestFor('nora')!.epoch, after.epoch);
        expect(rotated.latestFor('nora')!.kid, isNot(initial.kid));
        final got = await client.getList(
          V2Auth(
            syncId: identity.syncId,
            deviceId: identity.deviceId,
            credential: keys.serviceCredential,
          ),
        ) as V2GetOk;
        final published = await DeviceRegistry.fromJsonVerified(
          got.snapshot.registry,
          anchor: anchor,
        );
        expect(
          (await published.viewFor(
            me: identity.deviceId,
            mySigningKey: keys.publicKeys.signing,
            livePeople: const {},
          )).revoked,
          contains(other.deviceId),
        );
        // Repetir la recuperación no cambia la época ni recrea la operación.
        await restarted.syncNow();
        expect(
          V2SyncState.fromJson(await recoveredStore.readSyncV2State())
              .revocationOperations,
          isEmpty,
        );
      },
    );
  }

  test('B1: a phone paired after a revocation is not blocked by the old-epoch '
      'slot of a phone that has not synced since', () async {
    final host = await familyOwner();
    var staleOffline = false;
    final stale = await phone(
      transport: SyncV2Client(
        base: Uri.parse('https://sync.test'),
        sendRequest: (method, uri, {body, headers = const {}}) async =>
            staleOffline
            ? SyncResponse(503, const {}, Uint8List(0))
            : await worker.send(method, uri, body: body, headers: headers),
        openSocket: worker.socket,
      ),
    );
    final removed = await phone();
    final nora = await phone();
    final guest = await phone();
    for (final p in [stale, removed, nora, guest]) {
      await p.container.read(familyControllerProvider.future);
    }
    await connectV2(host, stale, personId: 'leo');
    await connectV2(host, removed, personId: 'leo');
    await connectV2(host, nora, personId: 'nora');
    final hostSync = host.container.read(syncControllerProvider.notifier);
    final staleSync = stale.container.read(syncControllerProvider.notifier);
    final removedSync = removed.container.read(syncControllerProvider.notifier);
    await nora.container.read(syncControllerProvider.notifier).syncNow();
    await hostSync.syncNow();
    await staleSync.syncNow();
    await removedSync.syncNow();
    await hostSync.syncNow();
    await staleSync.syncNow();
    Gift surprise(String id, String title) => Gift(
      id: id,
      recipientId: 'nora',
      title: title,
      status: GiftStatus.idea,
      rawStatus: 'idea',
      surprise: true,
      year: 2026,
    );
    expect(
      await stale.container
          .read(familyControllerProvider.notifier)
          .upsertGift(surprise('stale-gift', 'Libro')),
      isTrue,
    );
    expect(
      await removed.container
          .read(familyControllerProvider.notifier)
          .upsertGift(surprise('removed-gift', 'Lento QA')),
      isTrue,
    );
    await staleSync.syncNow();
    await removedSync.syncNow();
    await hostSync.syncNow();
    // «stale» no vuelve a sincronizar: su slot se queda en la época de
    // antes de la revocación, cuya clave el móvil nuevo no recibe.
    staleOffline = true;
    final staleStore = stale.container.read(familyStoreProvider);
    final staleIdentity = (await staleStore.readSyncV2())!;
    final staleId = staleIdentity.deviceId;
    final removedId =
        (await removed.container.read(familyStoreProvider).readSyncV2())!
            .deviceId;
    await hostSync.removeDevice(removedId);
    await hostSync.syncNow();
    await connectV2(host, guest, personId: 'leo');
    final guestSync = guest.container.read(syncControllerProvider.notifier);
    await guestSync.syncNow();
    await hostSync.syncNow();
    await guestSync.syncNow();

    final guestStore = guest.container.read(familyStoreProvider);
    final staleSlot = (await guestStore.readSlots()).slotOf('nora', staleId)!;
    final guestDoc = guest.container
        .read(familyControllerProvider)
        .requireValue
        .doc;
    final verified = (await guestStore.readVerifiedRegistry(guestDoc))!;
    expect(verified.view.explicitlyRevoked, contains(removedId));
    expect(verified.view.entitled(staleId, 'nora'), isNotNull);
    expect(staleSlot.header.epoch, lessThan(verified.view.epoch));
    final ring = await guest.container
        .read(deviceKeysStoreProvider)
        .readKeyring(staleIdentity.listId);
    expect(
      ring.keyFor('nora', staleSlot.header.epoch, staleSlot.header.kid),
      isNull,
    );

    final projection = (await guest.container.read(
      authorizedProjectionProvider.future,
    ))!;
    final opened = projection.openedScopes['nora']!;
    expect(opened.unreadableWriters, isEmpty);
    expect(opened.coveredWriters, [staleId]);
    expect(opened.parts.keys, isNot(contains(staleId)));
    expect(opened.parts.keys, isNot(contains(removedId)));
    // Lo del slot viejo llega por el slot del anfitrión, que sí lo abrió.
    expect(opened.doc.record(Collections.gifts, 'stale-gift'), isNotNull);
    final access = await guest.container.read(
      giftRecipientAccessProvider.future,
    );
    expect(
      access.singleWhere((a) => a.recipient.id == 'nora').canSelect,
      isTrue,
    );
    final controller = guest.container.read(familyControllerProvider.notifier);
    expect(await controller.upsertGift(surprise('new-gift', 'Cometa')), isTrue);
    expect(
      await controller.setGiftStatus(
        'stale-gift',
        GiftStatus.bought,
        recipientId: 'nora',
      ),
      isTrue,
    );
    final updated = (await guest.container.read(
      authorizedProjectionProvider.future,
    ))!;
    final doc = updated.openedScopes['nora']!.doc;
    expect(doc.record(Collections.gifts, 'new-gift'), isNotNull);
    expect(doc.record(Collections.gifts, 'stale-gift')?['status'], 'bought');

    // Un slot de ese mismo escritor que nadie ha fusionado todavía (más
    // nuevo que el `seen` del anfitrión) vuelve a bloquear.
    final staleKeys = (await stale.container
        .read(deviceKeysStoreProvider)
        .read())!;
    final staleRing = await stale.container
        .read(deviceKeysStoreProvider)
        .readKeyring(staleIdentity.listId);
    final oldKey = staleRing.keyFor(
      'nora',
      staleSlot.header.epoch,
      staleSlot.header.kid,
    )!;
    final newer = await SealedSlot.seal(
      writerKeys: staleKeys,
      writer: staleId,
      revision: staleSlot.header.revision + 1,
      key: oldKey,
      policy: staleSlot.header.policy,
      doc: FamilyDoc.empty(staleIdentity.listId),
    );
    final (withNewer, _) = await (await guestStore.readSlots()).acceptVerified(
      newer,
      view: verified.view,
    );
    await guestStore.saveSlots(withNewer);
    guest.container.invalidate(localRegistryReadProvider);
    final blocked = (await guest.container.read(
      authorizedProjectionProvider.future,
    ))!;
    expect(blocked.openedScopes['nora']!.unreadableWriters, [staleId]);
    expect(blocked.openedScopes['nora']!.coveredWriters, isEmpty);
    final blockedAccess = await guest.container.read(
      giftRecipientAccessProvider.future,
    );
    final noraAccess = blockedAccess.singleWhere(
      (a) => a.recipient.id == 'nora',
    );
    expect(noraAccess.canSelect, isFalse);
    expect(noraAccess.reason, ProtectedPersonReason.unreadableSlot);
    await expectLater(
      controller.upsertGift(surprise('blocked-gift', 'Puzle')),
      throwsA(isA<ProtectedPersonException>()),
    );
  });

  test('B1: a phone paired after revocation can edit secret gifts', () async {
    final host = await familyOwner();
    final writer = await phone();
    final nora = await phone();
    final guest = await phone();
    for (final phone in [writer, nora, guest]) {
      await phone.container.read(familyControllerProvider.future);
    }
    await connectV2(host, writer, personId: 'leo');
    await connectV2(host, nora, personId: 'nora');
    final hostSync = host.container.read(syncControllerProvider.notifier);
    final writerSync = writer.container.read(syncControllerProvider.notifier);
    await nora.container.read(syncControllerProvider.notifier).syncNow();
    await hostSync.syncNow();
    await writerSync.syncNow();

    const surprise = Gift(
      id: 'secret-gift',
      recipientId: 'nora',
      title: 'Libro',
      status: GiftStatus.idea,
      rawStatus: 'idea',
      surprise: true,
      year: 2026,
    );
    final writerController = writer.container.read(
      familyControllerProvider.notifier,
    );
    expect(await writerController.upsertGift(surprise), isTrue);
    await writerSync.syncNow();
    await hostSync.syncNow();
    final writerStore = writer.container.read(familyStoreProvider);
    final identity = (await writerStore.readSyncV2())!;
    final writerSlot = (await writerStore.readSlots()).slotOf(
      'nora',
      identity.deviceId,
    )!;
    final revokedSlot = 'nora/${identity.deviceId}';
    expect(worker.slotVersions(identity.syncId), contains(revokedSlot));

    await hostSync.removeDevice(identity.deviceId);
    await connectV2(host, guest, personId: 'leo');
    final guestSync = guest.container.read(syncControllerProvider.notifier);
    await guestSync.syncNow();
    expect(worker.slotVersions(identity.syncId), contains(revokedSlot));

    final guestStore = guest.container.read(familyStoreProvider);
    final guestDoc = guest.container
        .read(familyControllerProvider)
        .requireValue
        .doc;
    final verified = (await guestStore.readVerifiedRegistry(guestDoc))!;
    expect(verified.view.explicitlyRevoked, contains(identity.deviceId));
    final ring = await guest.container
        .read(deviceKeysStoreProvider)
        .readKeyring(identity.listId);
    expect(
      ring.keyFor('nora', writerSlot.header.epoch, writerSlot.header.kid),
      isNull,
    );
    final projection = (await guest.container.read(
      authorizedProjectionProvider.future,
    ))!;
    final opened = projection.openedScopes['nora']!;
    expect(opened.parts, isNot(contains(identity.deviceId)));
    expect(opened.unreadableWriters, isEmpty);
    final access = await guest.container.read(
      giftRecipientAccessProvider.future,
    );
    expect(
      access.singleWhere((a) => a.recipient.id == 'nora').canSelect,
      isTrue,
    );

    final controller = guest.container.read(familyControllerProvider.notifier);
    const newGift = Gift(
      id: 'new-secret-gift',
      recipientId: 'nora',
      title: 'Cometa',
      status: GiftStatus.idea,
      rawStatus: 'idea',
      surprise: true,
      year: 2026,
    );
    expect(await controller.upsertGift(newGift), isTrue);
    expect(
      await controller.setGiftStatus(newGift.id, GiftStatus.bought),
      isTrue,
    );
    final updated = (await guest.container.read(
      authorizedProjectionProvider.future,
    ))!;
    expect(
      updated.openedScopes['nora']!.doc.record(
        Collections.gifts,
        newGift.id,
      )?['status'],
      'bought',
    );

    // A verified, active writer can still have a slot whose key never arrived.
    final hostId =
        (await host.container.read(familyStoreProvider).readSyncV2())!.deviceId;
    final hostKeys = (await host.container
        .read(deviceKeysStoreProvider)
        .read())!;
    final knownSlot = (await guestStore.readSlots()).slotOf('nora', hostId)!;
    final alternateKey = SurpriseKey(
      personId: 'nora',
      epoch: verified.view.epoch,
      bytes: List<int>.filled(32, 7),
      audience: verified.view.entitledDevices('nora'),
    );
    final unreadable = await SealedSlot.seal(
      writerKeys: hostKeys,
      writer: hostId,
      revision: knownSlot.header.revision + 1,
      key: alternateKey,
      policy: knownSlot.header.policy,
      doc: opened.doc,
    );
    final (slots, _) = await (await guestStore.readSlots()).acceptVerified(
      unreadable,
      view: verified.view,
    );
    await guestStore.saveSlots(slots);
    guest.container.invalidate(localRegistryReadProvider);
    final blocked = (await guest.container.read(
      authorizedProjectionProvider.future,
    ))!;
    expect(blocked.openedScopes['nora']!.unreadableWriters, [hostId]);
    final blockedAccess = await guest.container.read(
      giftRecipientAccessProvider.future,
    );
    final noraAccess = blockedAccess.singleWhere(
      (a) => a.recipient.id == 'nora',
    );
    expect(noraAccess.canSelect, isFalse);
    expect(noraAccess.reason, ProtectedPersonReason.unreadableSlot);
    final rejected = throwsA(
      isA<ProtectedPersonException>().having(
        (error) => error.reason,
        'reason',
        ProtectedPersonReason.unreadableSlot,
      ),
    );
    await expectLater(controller.upsertGift(surprise), rejected);
    await expectLater(
      controller.setGiftStatus(
        newGift.id,
        GiftStatus.arrived,
        recipientId: 'nora',
      ),
      rejected,
    );
  });

  test(
    'ronda 2: A empareja B, B empareja C; revocar B permite reconfirmar C',
    () async {
      final a = await familyOwner();
      final b = await phone();
      final c = await phone();
      await b.container.read(familyControllerProvider.future);
      await c.container.read(familyControllerProvider.future);
      await connectV2(a, b, personId: 'leo');
      await connectV2(b, c, personId: 'nora');
      final controller = a.container.read(syncControllerProvider.notifier);
      await controller.syncNow();
      await controller.setEnabled(false);
      await b.container.read(syncControllerProvider.notifier).setEnabled(false);
      await c.container.read(syncControllerProvider.notifier).setEnabled(false);
      final store = a.container.read(familyStoreProvider);
      final identity = (await store.readSyncV2())!;
      final bId =
          (await b.container.read(familyStoreProvider).readSyncV2())!.deviceId;
      final cId =
          (await c.container.read(familyStoreProvider).readSyncV2())!.deviceId;
      final keys = (await a.container.read(deviceKeysStoreProvider).read())!;
      final anchor = RegistryAnchor(
        deviceId: identity.deviceId,
        signingKey: keys.publicKeys.signing,
      );
      final change = await controller.removeDevice(bId);
      expect(change.orphans.map((d) => d.deviceId), contains(cId));
      expect(
        worker.devicesOf(identity.syncId)[cId],
        isFalse,
        reason: 'un huérfano legítimo conserva su credencial',
      );
      final registry = (await store.readRegistry(anchor: anchor))!;
      final view = await registry.viewFor(
        me: identity.deviceId,
        mySigningKey: keys.publicKeys.signing,
        livePeople: {'aritz', 'nora', 'leo'},
      );
      final cRecord = registry.records.firstWhere((r) => r.deviceId == cId);
      final approved = await approveDevice(
        registry: registry,
        view: view,
        myKeys: keys,
        record: cRecord,
      );
      await store.saveRegistry(approved.registry);
      await controller.setEnabled(true);
      await c.container.read(syncControllerProvider.notifier).setEnabled(true);
      await c.container.read(syncControllerProvider.notifier).setEnabled(false);
      // C también confirma de vuelta a A; la confianza no se hereda de B.
      final cStore = c.container.read(familyStoreProvider);
      final cKeys = (await c.container.read(deviceKeysStoreProvider).read())!;
      final cAnchor = RegistryAnchor(
        deviceId: cId,
        signingKey: cKeys.publicKeys.signing,
      );
      final cRegistry = (await cStore.readRegistry(anchor: cAnchor))!;
      final cView = await cRegistry.viewFor(
        me: cId,
        mySigningKey: cKeys.publicKeys.signing,
        livePeople: {'aritz', 'nora', 'leo'},
      );
      expect(
        cView.detached.map((d) => d.deviceId),
        contains(identity.deviceId),
      );
      final confirmedBack = await approveDevice(
        registry: cRegistry,
        view: cView,
        myKeys: cKeys,
        record: cRegistry.records.firstWhere(
          (r) => r.deviceId == identity.deviceId,
        ),
      );
      await cStore.saveRegistry(confirmedBack.registry);
      await c.container.read(syncControllerProvider.notifier).setEnabled(true);
      expect(c.container.read(syncControllerProvider).phase, SyncPhase.synced);
      await controller.syncNow();
      expect((await rowsOf(a))!.map((r) => r.deviceId), contains(cId));
    },
  );

  test(
    '11: instalar persiste minVersion antes de la primera sincronización',
    () async {
      final a = await familyOwner();
      final secrets = _ApprovalStateSecrets();
      final b = await phone(secrets: secrets);
      await b.container.read(familyControllerProvider.future);
      int? signedFloor;
      worker.tamper = (method, uri, response) {
        if (uri.path.endsWith('/result') && response.status == 200) {
          signedFloor =
              (response.json()['package'] as Map)['minVersion'] as int;
        }
        return response;
      };
      await connectV2(a, b, personId: 'leo');
      expect(secrets.installedVersions, isNotEmpty);
      expect(
        secrets.installedVersions.first,
        isNotNull,
        reason: 'el suelo de rollback se guarda al instalar, antes de reanudar',
      );
      expect(secrets.installedVersions.first, greaterThanOrEqualTo(2));
      expect(
        secrets.installedVersions.first,
        greaterThanOrEqualTo(signedFloor!),
      );
    },
  );

  test(
    'filas de móviles (provider real): al emparejar entra el invitado con '
    'su persona y un tercero que entra las refresca tras sincronizar',
    () async {
      final a = await familyOwner();
      final b = await phone();
      final c = await phone();
      await b.container.read(familyControllerProvider.future);
      await c.container.read(familyControllerProvider.future);
      // Con la familia aún en v1 no hay lista v2.
      expect(await rowsOf(a), isNull);
      final subA = a.container.listen(familyDeviceRowsProvider, (_, _) {});
      addTearDown(subA.close);

      await connectV2(a, b, personId: 'nora');
      await eventually(
        () async => (await rowsOf(a))?.length == 2,
        reason: 'el anfitrión ve a los dos móviles',
      );
      final rowsA = (await rowsOf(a))!;
      expect(rowsA.first.isSelf, isTrue);
      expect(rowsA.first.deviceName, 'Aritz');
      expect(rowsA.first.personId, 'aritz');
      expect(rowsA.last.isSelf, isFalse);
      expect(rowsA.last.personId, 'nora');

      // B llega a saber de A; luego C entra por A y B solo se entera al
      // sincronizar (cambia solo el registro).
      await a.container.read(syncControllerProvider.notifier).syncNow();
      await b.container.read(syncControllerProvider.notifier).syncNow();
      final subB = b.container.listen(familyDeviceRowsProvider, (_, _) {});
      addTearDown(subB.close);
      expect((await rowsOf(b))!, hasLength(2));
      await connectV2(a, c, personId: 'leo');
      await a.container.read(syncControllerProvider.notifier).syncNow();
      await eventually(
        () async => (await rowsOf(a))?.length == 3,
        reason: 'el anfitrión ve a los tres móviles',
      );
      await b.container.read(syncControllerProvider.notifier).syncNow();
      await eventually(
        () async => (await rowsOf(b))?.length == 3,
        reason: 'B refresca las filas tras sincronizar',
      );
      final rowsB = (await rowsOf(b))!;
      expect(rowsB.first.isSelf, isTrue);
      expect({for (final r in rowsB) r.personId}, {'aritz', 'nora', 'leo'});
      // Las personas con móvil salen de la misma lectura.
      expect(await b.container.read(devicePersonIdsProvider.future), {
        'aritz',
        'nora',
        'leo',
      });
    },
  );

  test('emparejar enciende la sincronización apagada del anfitrión', () async {
    final a = await familyOwner();
    final b = await phone();
    await b.container.read(familyControllerProvider.future);
    final listId = a.container
        .read(familyControllerProvider)
        .value!
        .identity!
        .listId;
    await eventually(
      () =>
          a.container.read(syncControllerProvider).phase != SyncPhase.noFamily,
      reason: 'A ya conoce su lista',
    );
    await a.container.read(syncControllerProvider.notifier).setEnabled(false);
    final prefs = a.container.read(sharedPreferencesProvider);
    expect(prefs.getStringList('sync.offLists'), contains(listId));
    expect(a.container.read(syncControllerProvider).phase, SyncPhase.disabled);

    await connectV2(a, b);
    await eventually(
      () =>
          a.container.read(syncControllerProvider).phase != SyncPhase.disabled,
      reason: 'emparejar enciende la sincronización del anfitrión',
    );
    expect(
      prefs.getStringList('sync.offLists') ?? const <String>[],
      isNot(contains(listId)),
    );
  });

  test('«Sustituir y unirme»: la lista nueva del invitado queda encendida y '
      'la preferencia de la anterior no se toca', () async {
    final a = await familyOwner();
    final b = await phone();
    final famB = b.container.read(familyControllerProvider.notifier);
    await b.container.read(familyControllerProvider.future);
    await famB.createFamily(deviceName: 'Leo');
    final oldList = b.container
        .read(familyControllerProvider)
        .value!
        .identity!
        .listId;
    await eventually(
      () =>
          b.container.read(syncControllerProvider).phase != SyncPhase.noFamily,
      reason: 'B ya conoce su lista',
    );
    await b.container.read(syncControllerProvider.notifier).setEnabled(false);
    final prefs = b.container.read(sharedPreferencesProvider);
    expect(prefs.getStringList('sync.offLists'), [oldList]);

    await connectV2(a, b, replace: true);
    final newList = b.container
        .read(familyControllerProvider)
        .value!
        .identity!
        .listId;
    expect(newList, isNot(oldList));
    await eventually(
      () =>
          b.container.read(syncControllerProvider).phase != SyncPhase.disabled,
      reason: 'la lista nueva queda encendida',
    );
    expect(prefs.getStringList('sync.offLists'), [oldList]);
  });
  // ------------------------------- antes de tiendas (hallazgos 6, 13, 14)

  test('ataque (hallazgo 6): un anfitrión con el mismo listId y sin la '
      'clave v1 no entra como «la misma lista»', () async {
    // B: familia v1 con datos.
    final b = await phone();
    final famB = b.container.read(familyControllerProvider.notifier);
    await b.container.read(familyControllerProvider.future);
    await famB.createFamily(deviceName: 'Leo');
    await famB.upsertRecipient(
      const Recipient(id: 'leo', name: 'Leo', colorIndex: 1, archived: false),
    );
    final listB = b.container.read(familyControllerProvider).value!.identity!;
    // A copia el listId (público) de B, con otra clave, y lo pasa a v2.
    final a = await phone();
    await a.container.read(familyControllerProvider.future);
    await a.container
        .read(familyControllerProvider.notifier)
        .joinFamily(
          payload: PairingPayload(
            listId: listB.listId,
            key: await FamilyKey.generate(),
            deviceName: 'Leo',
          ),
          deviceName: 'Intruso',
        );
    await hostWithPerson(a);
    final host = a.container.read(pairingV2HostProvider.notifier);
    await host.start(guestPerson: kGuestGiver);
    await host.confirmMigration();
    final link = a.container.read(pairingV2HostProvider).link!;
    expect(
      a.container.read(familyControllerProvider).value!.identity!.listId,
      listB.listId,
    );
    final guest = b.container.read(pairingV2GuestProvider.notifier);
    await guest.begin(link.substring(link.indexOf('#') + 1));
    // Sin la prueba de la clave v1 es otra familia: sustituir, con
    // confirmación, y sin enseñar las personas de B.
    expect(
      b.container.read(pairingV2GuestProvider).phase,
      PairingV2GuestPhase.confirmReplace,
    );
    final fam = b.container.read(familyControllerProvider).value!;
    expect(fam.identity!.node, listB.node);
    expect(fam.fullView.recipients.map((r) => r.id), ['leo']);
    guest.cancel();
    await host.cancel();
  });

  test('ataque (hallazgo 6): un móvil que ya está en v2 nunca entra como '
      '«la misma lista»', () async {
    final a = await familyOwner();
    final b = await phone();
    await b.container.read(familyControllerProvider.future);
    await connectV2(a, b, personId: 'nora');
    final before = b.container.read(familyControllerProvider).value!;
    // Otra invitación con el mismo listId: B ya es v2 y tiene que confirmar
    // que sustituye; no se queda con su nodo ni enseña sus personas.
    await hostWithPerson(a);
    final host = a.container.read(pairingV2HostProvider.notifier);
    await host.start(guestPerson: kGuestGiver);
    final link = a.container.read(pairingV2HostProvider).link!;
    final guest = b.container.read(pairingV2GuestProvider.notifier);
    await guest.begin(link.substring(link.indexOf('#') + 1));
    expect(
      b.container.read(pairingV2GuestProvider).phase,
      PairingV2GuestPhase.confirmReplace,
    );
    await guest.confirmReplace();
    // 1.0.6: responde con la persona de quien invita, sin elegir nada.
    final choose = b.container.read(pairingV2GuestProvider);
    expect(choose.phase, PairingV2GuestPhase.waitingCode);
    expect(choose.people, isEmpty);
    expect(
      b.container.read(familyControllerProvider).value!.identity!.node,
      before.identity!.node,
      reason: 'nada cambia hasta entrar',
    );
    guest.cancel();
    await host.cancel();
  });

  test('ataque (hallazgo 13): un móvil en v2 rechaza un QR v1 con la clave '
      'sin tocar nada', () async {
    final a = await familyOwner();
    final b = await phone();
    await b.container.read(familyControllerProvider.future);
    await connectV2(a, b, personId: 'nora');
    final store = b.container.read(familyStoreProvider);
    final v2Before = (await store.readSyncV2())!;
    final keyBefore = b.container
        .read(familyControllerProvider.notifier)
        .familyKey;
    final listId = b.container
        .read(familyControllerProvider)
        .value!
        .identity!
        .listId;
    // Quien tenga la clave v1 (o cualquiera, con el listId) enseña un QR v1.
    final qr = PairingPayload(
      listId: listId,
      key: await FamilyKey.generate(),
      deviceName: 'Intruso',
    ).toQrText();
    await expectLater(
      b.container.read(pairingServiceProvider).joinFromQr(qr),
      throwsA(isA<V1PairingOnV2Exception>()),
    );
    expect((await store.readSyncV2())!.syncId, v2Before.syncId);
    expect(
      b.container.read(familyControllerProvider.notifier).familyKey,
      keyBefore,
    );
    expect(
      b.container.read(familyControllerProvider).value!.identity!.paired,
      isTrue,
    );
  });

  test(
    'a killed open invitation is already marked and cleaned on restart',
    () async {
      final a = await familyOwner();
      await hostWithPerson(a);
      await a.container
          .read(pairingV2HostProvider.notifier)
          .start(guestPerson: kGuestGiver);
      final store = a.container.read(familyStoreProvider);
      final sid = (await store.readSyncV2())!.syncId;
      expect(
        a.container
            .read(sharedPreferencesProvider)
            .getString('sync.v2InviteCopy'),
        sid,
      );
      expect(worker.hasList(sid), isTrue);
      // Dispose without cancel/dismiss, as when the OS kills the process.
      a.restart();
      await a.container.read(familyControllerProvider.future);
      a.container.read(syncControllerProvider);
      await eventually(
        () => !worker.hasList(sid),
        reason: 'startup cleans the marked invitation',
      );
      await eventually(
        () async =>
            (await a.container.read(familyStoreProvider).readSyncV2())!
                .syncId !=
            sid,
        reason: 'startup rotates the retired generation',
      );
    },
  );

  test('ataque (hallazgo 14): cancelar una invitación no deja la lista en el '
      'servidor, también si la red falla al cancelar', () async {
    final a = await familyOwner();
    final store = a.container.read(familyStoreProvider);
    await hostWithPerson(a);
    final host = a.container.read(pairingV2HostProvider.notifier);
    await host.start(guestPerson: kGuestGiver);
    final first = (await store.readSyncV2())!.syncId;
    expect(worker.hasList(first), isTrue, reason: 'subió para invitar');
    await host.cancel();
    expect(worker.hasList(first), isFalse);
    // Su syncId ya no vuelve: hay generación nueva y no ha subido nada.
    final second = (await store.readSyncV2())!.syncId;
    expect(second, isNot(first));
    expect(worker.hasList(second), isFalse);
    expect(
      a.container.read(familyControllerProvider).value!.fullView.recipients,
      hasLength(4), // también quien solo regala (kGuestGiver)
      reason: 'lo local se queda',
    );

    // Otra vez, ahora sin red al cancelar: queda apuntada y se borra al
    // volver a abrir la app.
    await host.start(guestPerson: kGuestGiver);
    expect(
      a.container.read(pairingV2HostProvider).phase,
      PairingV2HostPhase.waiting,
    );
    expect(worker.hasList(second), isTrue);
    worker.offline = true;
    await host.cancel();
    expect(worker.hasList(second), isTrue);
    worker.offline = false;
    a.restart();
    await a.container.read(familyControllerProvider.future);
    a.container.read(syncControllerProvider);
    await eventually(
      () => !worker.hasList(second),
      reason: 'el reintento la borra',
    );
    await eventually(
      () async =>
          (await a.container.read(familyStoreProvider).readSyncV2())!.syncId !=
          second,
      reason: 'y estrena generación',
    );
  });

  test('hallazgo 14: con otro móvil dentro, la lista se queda', () async {
    final a = await familyOwner();
    final b = await phone();
    await b.container.read(familyControllerProvider.future);
    await connectV2(a, b, personId: 'nora');
    final syncId =
        (await a.container.read(familyStoreProvider).readSyncV2())!.syncId;
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(worker.hasList(syncId), isTrue);
    // Una invitación cancelada con otro móvil ya dentro tampoco la borra.
    await hostWithPerson(a);
    final host = a.container.read(pairingV2HostProvider.notifier);
    await host.start(guestPerson: kGuestGiver);
    await host.cancel();
    expect(worker.hasList(syncId), isTrue);
    expect(
      (await a.container.read(familyStoreProvider).readSyncV2())!.syncId,
      syncId,
    );
  });
  SyncResponse jsonResponse(SyncResponse r, Map<String, Object?> body) =>
      SyncResponse(
        r.status,
        r.headers,
        Uint8List.fromList(utf8.encode(jsonEncode(body))),
      );

  test('un 404 o 410 HTML en sync conserva la familia y un 404 del Worker '
      'estrena generación', () async {
    final a = await familyOwner();
    final b = await phone();
    await b.container.read(familyControllerProvider.future);
    await connectV2(a, b, personId: 'nora');
    final store = a.container.read(familyStoreProvider);
    final sync = a.container.read(syncControllerProvider.notifier);
    await sync.syncNow();
    final before = (await store.readSyncV2())!;
    final path = '/v2/lists/${before.syncId}';
    const retryDelay = Duration(seconds: 5);
    var timeOffset = Duration.zero;
    final retryClock = Clock(() => DateTime.now().add(timeOffset));
    var status = 404;
    var workerError = false;
    worker.tamper = (method, uri, r) => method == 'GET' && uri.path == path
        ? SyncResponse(
            status,
            const {'retry-after': '5'},
            Uint8List.fromList(
              utf8.encode(
                workerError
                    ? '{"error":"not_found"}'
                    : '<html>Not found</html>',
              ),
            ),
          )
        : r;
    for (final ambiguousStatus in [404, 410]) {
      status = ambiguousStatus;
      await withClock(retryClock, sync.syncNow);
      expect(a.container.read(syncControllerProvider).issue, SyncIssue.server);
      expect((await store.readSyncV2())!.syncId, before.syncId);
      expect((await store.readSyncV2())!.deviceId, before.deviceId);
      expect(
        a.container
            .read(familyControllerProvider)
            .requireValue
            .identity!
            .paired,
        isTrue,
      );
      timeOffset += retryDelay;
    }

    status = 404;
    workerError = true;
    await withClock(retryClock, sync.syncNow);
    expect((await store.readSyncV2())!.syncId, isNot(before.syncId));
    expect(
      a.container.read(syncControllerProvider).phase,
      SyncPhase.waitingForPeer,
    );
  });

  test('sync no reintenta un protocolo incompatible y solo pide actualizar '
      'si la familia requiere un formato posterior', () async {
    final a = await familyOwner();
    final b = await phone();
    await b.container.read(familyControllerProvider.future);
    await connectV2(a, b, personId: 'nora');
    // The fake Worker counts reads for the shared list from both phones.
    await b.container.read(syncControllerProvider.notifier).setEnabled(false);
    final sync = a.container.read(syncControllerProvider.notifier);
    await sync.syncNow();
    final before = (await a.container.read(familyStoreProvider).readSyncV2())!;
    var calls = 0;
    Object minimum = 'unexpected';
    worker.tamper = (method, uri, r) {
      if (method != 'GET' || uri.path != '/v2/lists/${before.syncId}') {
        return r;
      }
      calls++;
      return jsonResponse(r, {...r.json(), 'minCommonFormat': minimum});
    };

    await sync.syncNow();
    expect(a.container.read(syncControllerProvider).issue, SyncIssue.protocol);
    final beforeBackoff = calls;
    await Future<void>.delayed(const Duration(milliseconds: 220));
    expect(calls, beforeBackoff);

    minimum = 3;
    await sync.syncNow();
    expect(
      a.container.read(syncControllerProvider).issue,
      SyncIssue.updateRequired,
    );
  });

  // Los cambios locales y los avisos del Worker pueden iniciar otra vuelta
  // por su cuenta. Estas pruebas observan el temporizador de reintento.
  final retryTiming = SyncTiming(
    debounce: const Duration(days: 1),
    backoff: kFastTiming.backoff,
    inviteHostPoll: kFastTiming.inviteHostPoll,
  );

  SyncV2Client hostClientWithResponseOverride(
    SyncResponse Function(String method, Uri uri, SyncResponse response)
    overrideResponse, {
    Stream<SyncEvent> Function(Uri, List<String>)? openSocket,
  }) => SyncV2Client(
    base: Uri.parse('https://sync.test'),
    sendRequest: (method, uri, {body, headers = const {}}) async {
      final response = await worker.send(
        method,
        uri,
        body: body,
        headers: headers,
      );
      return overrideResponse(method, uri, response);
    },
    openSocket:
        openSocket ??
        (uri, protocols) =>
            worker.socket(uri, protocols).where((e) => e is! SyncVersionEvent),
  );

  test('sync asks for an update on a persistent renewal conflict and retries '
      'a temporary one', () async {
    String? listPath;
    String? conflict = 'renewal_upgrade_required';
    var reads = 0;
    final a = await familyOwner(
      timing: retryTiming,
      transport: hostClientWithResponseOverride((method, uri, response) {
        if (method != 'GET' || uri.path != listPath) return response;
        reads++;
        final code = conflict;
        if (code == null) return response;
        return jsonResponse(SyncResponse(409, const {}, Uint8List(0)), {
          'error': code,
        });
      }),
    );
    final b = await phone();
    await b.container.read(familyControllerProvider.future);
    await connectV2(a, b, personId: 'nora');
    await b.container.read(syncControllerProvider.notifier).setEnabled(false);
    final sync = a.container.read(syncControllerProvider.notifier);
    await sync.syncNow();
    final before = (await a.container.read(familyStoreProvider).readSyncV2())!;
    listPath = '/v2/lists/${before.syncId}';

    await sync.syncNow();
    expect(
      a.container.read(syncControllerProvider).issue,
      SyncIssue.updateRequired,
    );
    final beforeBackoff = reads;
    await Future<void>.delayed(const Duration(milliseconds: 220));
    expect(reads, beforeBackoff);

    conflict = 'renewal_frozen';
    await sync.syncNow();
    expect(a.container.read(syncControllerProvider).phase, SyncPhase.error);
    final failedRead = reads;
    conflict = null;
    await eventually(
      () => a.container.read(syncControllerProvider).phase == SyncPhase.synced,
    );
    expect(reads, greaterThan(failedRead));
  });

  for (final status in [408, 429, 503]) {
    test(
      'HTTP $status Retry-After survives socket versions and local edits',
      () async {
        String? listPath;
        int? versionBeforeRetry;
        const delay = Duration(seconds: 3);
        final elapsed = Stopwatch();
        final retried = Completer<Duration>();
        final socketVersion = Completer<void>();
        final a = await familyOwner(
          transport: hostClientWithResponseOverride(
            (method, uri, response) {
              if (method != 'GET' || uri.path != listPath) return response;
              if (!elapsed.isRunning) {
                elapsed.start();
                return SyncResponse(status, {
                  'retry-after': '${delay.inSeconds}',
                }, Uint8List(0));
              }
              if (!retried.isCompleted) retried.complete(elapsed.elapsed);
              return response;
            },
            openSocket: (uri, protocols) {
              return worker.socket(uri, protocols).map((event) {
                final version = versionBeforeRetry;
                if (elapsed.isRunning &&
                    version != null &&
                    event is SyncVersionEvent &&
                    event.version > version &&
                    !socketVersion.isCompleted) {
                  socketVersion.complete();
                }
                return event;
              });
            },
          ),
        );
        final b = await phone();
        await b.container.read(familyControllerProvider.future);
        await connectV2(a, b, personId: 'nora');
        final sync = a.container.read(syncControllerProvider.notifier);
        await sync.syncNow();
        final before = (await a.container
            .read(familyStoreProvider)
            .readSyncV2())!;
        listPath = '/v2/lists/${before.syncId}';
        versionBeforeRetry = worker.versionOf(before.syncId);
        expect(versionBeforeRetry, isNotNull);

        await sync.syncNow();
        expect(
          a.container.read(syncControllerProvider).issue,
          status == 429 ? SyncIssue.rateLimited : SyncIssue.server,
        );
        const remote = Gift(
          id: 'remote-gift',
          recipientId: 'leo',
          title: 'Libro',
          status: GiftStatus.idea,
          rawStatus: 'idea',
          surprise: false,
          year: 2026,
        );
        await b.container
            .read(familyControllerProvider.notifier)
            .upsertGift(remote);
        await b.container.read(syncControllerProvider.notifier).syncNow();
        await socketVersion.future.timeout(delay);
        const local = Gift(
          id: 'local-gift',
          recipientId: 'leo',
          title: 'Botas',
          status: GiftStatus.idea,
          rawStatus: 'idea',
          surprise: false,
          year: 2026,
        );
        await a.container
            .read(familyControllerProvider.notifier)
            .upsertGift(local);
        expect(titles(a), contains(local.title));
        await Future<void>.delayed(kFastTiming.debounce * 2);
        expect(elapsed.elapsed, lessThan(delay));
        expect(retried.isCompleted, isFalse);
        expect(
          await retried.future.timeout(const Duration(seconds: 5)),
          greaterThanOrEqualTo(delay),
        );
        await eventually(
          () =>
              a.container.read(syncControllerProvider).phase ==
              SyncPhase.synced,
        );
        expect(titles(a), contains(remote.title));
        await b.container.read(syncControllerProvider.notifier).syncNow();
        expect(titles(b), contains(local.title));
      },
    );
  }

  test('hallazgo 14: el servidor manda; con otra credencial viva o una '
      'versión que cambia (412), la lista se queda', () async {
    var staleDeletes = false;
    final a = await familyOwner(
      transport: SyncV2Client(
        base: Uri.parse('https://sync.test'),
        sendRequest: (method, uri, {body, headers = const {}}) async {
          // El DELETE no llega a la lista: otra escritura se ha adelantado.
          if (staleDeletes &&
              method == 'DELETE' &&
              RegExp(r'^/v2/lists/[^/]+$').hasMatch(uri.path)) {
            return SyncResponse(412, const {'etag': '"99"'}, Uint8List(0));
          }
          return worker.send(method, uri, body: body, headers: headers);
        },
        openSocket: worker.socket,
      ),
    );
    final store = a.container.read(familyStoreProvider);
    await hostWithPerson(a);
    final host = a.container.read(pairingV2HostProvider.notifier);
    final prefs = a.container.read(sharedPreferencesProvider);
    bool isList(String method, Uri uri, String want) =>
        method == want && RegExp(r'^/v2/lists/[^/]+$').hasMatch(uri.path);

    // 1. El registro local dice «solo», pero el servidor tiene otra
    //    credencial sin revocar: no se borra y la marca se quita.
    await host.start(guestPerson: kGuestGiver);
    final syncId = (await store.readSyncV2())!.syncId;
    worker.tamper = (method, uri, r) {
      if (!isList(method, uri, 'GET') || r.status != 200) return r;
      final body = r.json();
      return jsonResponse(r, {
        ...body,
        'devices': [
          ...body['devices']! as List,
          {'deviceId': 'intruso', 'revoked': false},
        ],
      });
    };
    await host.cancel();
    expect(worker.hasList(syncId), isTrue);
    expect((await store.readSyncV2())!.syncId, syncId);
    expect(prefs.getString('sync.v2InviteCopy'), isNull);

    // 2. La versión cambia entre el GET y el DELETE (412 cada vez): no se
    //    borra ni se estrena generación; queda apuntada para reintentar.
    await host.start(guestPerson: kGuestGiver);
    worker.tamper = null;
    staleDeletes = true;
    await host.cancel();
    expect(worker.hasList(syncId), isTrue);
    expect((await store.readSyncV2())!.syncId, syncId);
    expect(prefs.getString('sync.v2InviteCopy'), syncId);
    worker.tamper = null;
  });

  test('cerrar y reabrir «Invitar» con el borrado en vuelo no borra la lista '
      'nueva', () async {
    final a = await familyOwner();
    final store = a.container.read(familyStoreProvider);
    await hostWithPerson(a);
    final host = a.container.read(pairingV2HostProvider.notifier);
    await host.start(guestPerson: kGuestGiver);
    final syncId = (await store.readSyncV2())!.syncId;
    // Se cierra (el DELETE de la invitación sale) y se vuelve a abrir antes
    // de que vuelva.
    host.dismiss();
    await host.start(guestPerson: kGuestGiver);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final state = a.container.read(pairingV2HostProvider);
    expect(state.phase, PairingV2HostPhase.waiting);
    expect((await store.readSyncV2())!.syncId, syncId);
    expect(worker.hasList(syncId), isTrue, reason: 'la nueva la necesita');
    await host.cancel();
    expect(worker.hasList(syncId), isFalse);
  });

  test(
    'una respuesta de aprobación perdida conserva el aval y el checkpoint',
    () async {
      final a = await familyOwner();
      final b = await phone();
      await b.container.read(familyControllerProvider.future);
      final store = a.container.read(familyStoreProvider);
      await hostWithPerson(a);
      final host = a.container.read(pairingV2HostProvider.notifier);
      await host.start(guestPerson: kGuestGiver);
      final syncId = (await store.readSyncV2())!.syncId;
      final link = a.container.read(pairingV2HostProvider).link!;
      final guest = b.container.read(pairingV2GuestProvider.notifier);
      await guest.begin(link.substring(link.indexOf('#') + 1));
      await eventually(
        () =>
            a.container.read(pairingV2HostProvider).phase ==
                PairingV2HostPhase.compare &&
            b.container.read(pairingV2GuestProvider).phase ==
                PairingV2GuestPhase.compare,
        reason: 'los dos enseñan el código',
      );
      var lost = false;
      var checked = false;
      worker.tamper = (method, uri, response) {
        if (method == 'POST' &&
            uri.path.endsWith('/approve') &&
            response.status == 200) {
          lost = true;
          return SyncResponse(503, const {}, Uint8List(0));
        }
        if (method == 'GET' &&
            uri.pathSegments.length == 5 &&
            uri.pathSegments[3] == 'invites' &&
            response.status == 200 &&
            response.json()['approved'] == true) {
          checked = true;
        }
        return response;
      };
      await host.confirm();
      worker.tamper = null;
      expect(lost, isTrue);
      expect(checked, isTrue);
      expect(
        a.container.read(pairingV2HostProvider).phase,
        PairingV2HostPhase.done,
      );
      guest.confirmCode();
      await guest.pollNow();
      final joined = (await b.container
          .read(familyStoreProvider)
          .readSyncV2())!;
      expect(joined.syncId, syncId);
      expect(worker.devicesOf(syncId)[joined.deviceId], isFalse);
      expect(worker.hasList(syncId), isTrue);
      expect((await store.readSyncV2())!.syncId, syncId);
    },
  );

  test('ataque (hallazgo 6): un móvil v2 no es «misma lista» ni con una '
      'prueba hecha con su propia clave de la familia', () async {
    final a = await familyOwner();
    final b = await phone();
    await b.container.read(familyControllerProvider.future);
    await connectV2(a, b, personId: 'nora');
    final keyB = b.container.read(familyControllerProvider.notifier).familyKey!;
    await hostWithPerson(a);
    final host = a.container.read(pairingV2HostProvider.notifier);
    await host.start(guestPerson: kGuestGiver);
    final link = a.container.read(pairingV2HostProvider).link!;
    final inviteId = link.substring(link.indexOf('#') + 1);
    final offer = await PairingOffer.fromJson(
      (await worker.client().getOffer(inviteId)).offer,
    );
    final proof = encodeBase64Url(v1ListProof(keyB, offer));
    worker.tamper = (method, uri, r) {
      if (method != 'GET' || !uri.path.endsWith('/offer') || r.status != 200) {
        return r;
      }
      final body = r.json();
      return jsonResponse(r, {
        ...body,
        'offer': {
          ...Map<String, Object?>.from(body['offer']! as Map),
          kV1ProofField: proof,
        },
      });
    };
    final guest = b.container.read(pairingV2GuestProvider.notifier);
    await guest.begin(inviteId);
    worker.tamper = null;
    expect(
      b.container.read(pairingV2GuestProvider).phase,
      PairingV2GuestPhase.confirmReplace,
    );
    await guest.confirmReplace();
    expect(b.container.read(pairingV2GuestProvider).people, isEmpty);
    guest.cancel();
    await host.cancel();
  });

  test('hallazgo 6: un móvil que migró sin estar emparejado en v1 también '
      'prueba su clave v1', () async {
    final a = await phone();
    final famA = a.container.read(familyControllerProvider.notifier);
    await a.container.read(familyControllerProvider.future);
    await famA.createFamily(deviceName: 'Aritz');
    await famA.upsertRecipient(
      const Recipient(id: 'nora', name: 'Nora', colorIndex: 0, archived: false),
    );
    final idA = a.container.read(familyControllerProvider).value!.identity!;
    // B leyó el QR v1 de A, pero A no llegó a verlo (sigue sin emparejar).
    final b = await phone();
    await b.container.read(familyControllerProvider.future);
    await b.container
        .read(familyControllerProvider.notifier)
        .joinFamily(
          payload: PairingPayload(
            listId: idA.listId,
            key: famA.familyKey!,
            deviceName: 'Aritz',
          ),
          deviceName: 'Leo',
        );
    await b.container
        .read(familyControllerProvider.notifier)
        .upsertRecipient(
          const Recipient(
            id: 'nora',
            name: 'Nora',
            colorIndex: 0,
            archived: false,
          ),
        );
    expect(idA.paired, isFalse);
    await hostWithPerson(a);
    final host = a.container.read(pairingV2HostProvider.notifier);
    await host.start(guestPerson: kGuestGiver);
    expect(await a.container.read(familyStoreProvider).readLegacyV1(), isNull);
    final link = a.container.read(pairingV2HostProvider).link!;
    final guest = b.container.read(pairingV2GuestProvider.notifier);
    await guest.begin(link.substring(link.indexOf('#') + 1));
    // La misma lista: no pide sustituir nada y responde ya (1.0.6: con la
    // persona de quien invita).
    final choose = b.container.read(pairingV2GuestProvider);
    expect(choose.phase, PairingV2GuestPhase.waitingCode);
    guest.cancel();
    await host.cancel();
  });
  test('cancelar y cerrar la pantalla con el borrado de la invitación en '
      'vuelo sigue borrando la lista y suelta el emparejamiento', () async {
    Completer<void>? hold;
    final a = await familyOwner(
      transport: SyncV2Client(
        base: Uri.parse('https://sync.test'),
        sendRequest: (method, uri, {body, headers = const {}}) async {
          if (method == 'DELETE' && uri.path.contains('/invites/')) {
            await hold?.future;
          }
          return worker.send(method, uri, body: body, headers: headers);
        },
        openSocket: worker.socket,
      ),
    );
    final store = a.container.read(familyStoreProvider);
    await hostWithPerson(a);
    final host = a.container.read(pairingV2HostProvider.notifier);
    await host.start(guestPerson: kGuestGiver);
    final syncId = (await store.readSyncV2())!.syncId;
    expect(worker.hasList(syncId), isTrue);
    hold = Completer<void>();
    final cancelling = host.cancel();
    // Se cierra la pantalla con el DELETE retenido.
    host.dismiss();
    hold.complete();
    await cancelling;
    expect(worker.hasList(syncId), isFalse, reason: 'la copia se borra');
    expect(
      a.container.read(pairingV2HostProvider).phase,
      PairingV2HostPhase.idle,
    );
    // Sin emparejamiento en marcha, una vuelta con el móvil solo no habla
    // con el servidor: no vuelve a crear la lista.
    final puts = worker.calls['PUT list'] ?? 0;
    await a.container.read(syncControllerProvider.notifier).syncNow();
    expect(worker.calls['PUT list'] ?? 0, puts);
    expect(
      a.container.read(syncControllerProvider).phase,
      SyncPhase.waitingForPeer,
    );
  });

  /// [b] entra, sustituyendo su familia v2, en la de [host].
  Future<void> replaceInto(FakePhone host, FakePhone b) async {
    await hostWithPerson(host);
    final h = host.container.read(pairingV2HostProvider.notifier);
    await h.start(guestPerson: kGuestGiver);
    final link = host.container.read(pairingV2HostProvider).link!;
    final guest = b.container.read(pairingV2GuestProvider.notifier);
    await guest.begin(link.substring(link.indexOf('#') + 1));
    expect(
      b.container.read(pairingV2GuestProvider).phase,
      PairingV2GuestPhase.confirmReplace,
    );
    await guest.confirmReplace();
    await eventually(
      () =>
          host.container.read(pairingV2HostProvider).phase ==
              PairingV2HostPhase.compare &&
          b.container.read(pairingV2GuestProvider).phase ==
              PairingV2GuestPhase.compare,
      reason: 'los dos enseñan el código',
    );
    guest.confirmCode();
    await h.confirm();
    await eventually(
      () =>
          b.container.read(pairingV2GuestProvider).phase ==
          PairingV2GuestPhase.done,
      reason: 'dentro de la nueva',
    );
    h.dismiss();
  }

  Future<void> replaceWithLegacyOffer(FakePhone host, FakePhone guest) async {
    worker.tamper = (method, uri, response) {
      if (method != 'GET' ||
          !uri.path.endsWith('/offer') ||
          response.status != 200) {
        return response;
      }
      final body = response.json();
      final offer = Map<String, Object?>.from(body['offer'] as Map)
        ..remove('syncId')
        ..remove('commonFormat')
        ..remove('minCommonFormat')
        ..remove('commonSig');
      return jsonResponse(response, {...body, 'offer': offer});
    };
    try {
      await replaceInto(host, guest);
    } finally {
      worker.tamper = null;
    }
  }

  test('reconnecting with a legacy offer retires the old identity of the same copy', () async {
    final aritz = await familyOwner();
    String? oldBearer;
    var offline = false;
    final nora = await phone(
      transport: SyncV2Client(
        base: Uri.parse('https://sync.test'),
        sendRequest: (method, uri, {body, headers = const {}}) {
          if (offline && headers['Authorization'] == oldBearer) {
            throw const SyncTransportException(SyncFailure.network, 'offline');
          }
          return worker.send(method, uri, body: body, headers: headers);
        },
      ),
    );
    await connectV2(aritz, nora, personId: 'nora');
    final old = (await nora.container.read(
      FutureProvider(AppSyncV2Local.load).future,
    ))!;
    final sid = old.identity.syncId;
    final (web, webId) = await pairWeb(nora, 'nora');
    oldBearer = 'Bearer ${encodeBase64Url(old.keys.serviceCredential)}';
    offline = true;
    await replaceWithLegacyOffer(aritz, nora);
    final current = (await nora.container
        .read(familyStoreProvider)
        .readSyncV2())!;
    expect(current.syncId, sid);
    expect(current.deviceId, isNot(old.identity.deviceId));
    for (var restart = 0; restart < 2; restart++) {
      nora.restart();
      await nora.container.read(familyControllerProvider.future);
      expect(
        await nora.container.read(replacementDeparturePendingProvider.future),
        isTrue,
      );
    }
    offline = false;
    await eventually(() async {
      await nora.container
          .read(syncControllerProvider.notifier)
          .retryReplacementDepartures();
      return worker.devicesOf(sid)[old.identity.deviceId] == true;
    });
    expect(worker.devicesOf(sid)[current.deviceId], isFalse);
    expect(worker.devicesOf(sid)[webId], isTrue);
    await expectLater(
      worker.client().getList(
        V2Auth(
          syncId: sid,
          deviceId: webId,
          credential: web.keys.serviceCredential,
        ),
      ),
      throwsA(
        isA<SyncTransportException>().having(
          (error) => error.failure,
          'failure',
          SyncFailure.unauthorized,
        ),
      ),
    );
    final version = worker.versionOf(sid)!;
    await aritz.container
        .read(familyControllerProvider.notifier)
        .upsertRecipient(
          const Recipient(
            id: 'leo',
            name: 'Leo',
            colorIndex: 6,
            archived: false,
          ),
        );
    await aritz.container.read(syncControllerProvider.notifier).syncNow();
    expect(worker.versionOf(sid), greaterThan(version));
  });

  test(
    'a cut after saving the replacement document leaves an owned workspace',
    () async {
      final aritz = await familyOwner();
      final leo = await familyOwner();
      final files = FaultyFiles();
      final secrets = FaultySecrets();
      final nora = await phone(files: files, secrets: secrets);
      await connectV2(aritz, nora, personId: 'nora');
      final original = (await nora.container
          .read(familyStoreProvider)
          .readSyncV2())!;
      String? prefix;
      files.fault = (operation, name) {
        if (operation == 'after' &&
            name.startsWith('generation.') &&
            name.endsWith('family.doc')) {
          prefix = name.substring(0, name.length - 'family.doc'.length);
          throw StateError('cut after staging the replacement document');
        }
      };
      final host = leo.container.read(pairingV2HostProvider.notifier);
      await hostWithPerson(leo);
      await host.start(guestPerson: kGuestGiver);
      final guest = nora.container.read(pairingV2GuestProvider.notifier);
      await guest.begin(
        inviteIdFromUri(
          leo.container.read(pairingV2HostProvider).link!,
          kTestHost,
        )!,
      );
      await guest.confirmReplace();
      await eventually(
        () =>
            nora.container.read(pairingV2GuestProvider).phase ==
            PairingV2GuestPhase.compare,
      );
      guest.confirmCode();
      await host.confirm();
      await eventually(() => prefix != null);
      files.fault = null;
      for (var restart = 0; restart < 2; restart++) {
        nora.restart();
        await nora.container.read(familyControllerProvider.future);
        expect(
          (await nora.container.read(familyStoreProvider).readSyncV2())!.syncId,
          original.syncId,
        );
      }
      expect(await files.read('$prefix$recoveryWorkspaceAgeFile'), isNotNull);
      final legacy = LegacyFamilyStorage(secrets, files);
      expect(await legacy.files.listNames(), contains('${prefix}family.doc'));
      expect(await legacy.secrets.listKeys(), contains('${prefix}device.keys'));
      nora.restart();
      const neighbor = 'families.AAAAAAAAAAAAAAAAAAAAAA.';
      final otherDoc = (await leo.files.read('family.doc'))!;
      final otherSecrets = {
        for (final entry in leo.secrets.values.entries)
          '$neighbor${entry.key}': entry.value,
      };
      await files.writeAtomic('${neighbor}family.doc', otherDoc);
      secrets.values.addAll(otherSecrets);
      final remover = FamilyRemover(
        secrets: secrets,
        files: files,
        index: FamilyIndexStore(secrets: secrets, files: files),
        clearPreferences: (_) async {},
      );
      final entry = await remover.adopt(
        listId: original.listId,
        node: original.deviceId,
        syncId: original.syncId,
      );
      await remover.leave(entry, exit: null, onlyHere: true);
      await remover.resume(entry.withState(FamilyEntryState.deleting));
      expect(
        (await files.listNames()).where((name) => name.startsWith(prefix!)),
        isEmpty,
      );
      expect(
        (await secrets.listKeys()).where((name) => name.startsWith(prefix!)),
        isEmpty,
      );
      expect(
        await files.read('${neighbor}family.doc'),
        orderedEquals(otherDoc),
      );
      expect(
        secrets.values,
        containsPair(otherSecrets.keys.first, otherSecrets.values.first),
      );
    },
  );

  for (final scenario in [
    'revoked elsewhere',
    'revoked without receipt header',
    'erase online',
    'erase offline',
    'erase cut',
    'retry after',
    'retry after clock correction',
  ]) {
    test('archived browser and departure: $scenario', () async {
      var now = DateTime.now();
      var elapsed = Duration.zero;
      final correctingClock = scenario == 'retry after clock correction';
      await withClock(Clock(() => now), () async {
        newFamiliesStartInCommonV4 = true;
        final aritz = await familyOwner();
        final leo = await familyOwner();
        String? oldBearer;
        String? oldPath;
        var failOld = false;
        var limited = false;
        var oldRequests = 0;
        final cut = Completer<void>();
        final onWire = Completer<void>();
        final nora = await phone(
          monotonic: correctingClock ? () => elapsed : null,
          transport: SyncV2Client(
            base: Uri.parse('https://sync.test'),
            sendRequest: (method, uri, {body, headers = const {}}) async {
              if (method == 'GET' &&
                  uri.path == oldPath &&
                  headers['Authorization'] == oldBearer) {
                oldRequests++;
                if (limited) {
                  throw SyncTransportException(
                    SyncFailure.rateLimited,
                    'rate limited',
                    retryAfter: Duration(seconds: correctingClock ? 1 : 300),
                  );
                }
                if (failOld) {
                  throw const SyncTransportException(
                    SyncFailure.network,
                    'offline',
                  );
                }
                if (scenario == 'erase cut') {
                  if (!onWire.isCompleted) onWire.complete();
                  await cut.future;
                }
              }
              return worker.send(method, uri, body: body, headers: headers);
            },
          ),
        );
        addTearDown(() {
          if (!cut.isCompleted) cut.complete();
        });
        await acceptRg4PrivacyNotice(aritz);
        await acceptRg4PrivacyNotice(leo);
        await connectV2(aritz, nora, personId: 'nora');
        await acceptRg4PrivacyNotice(nora);
        final old = (await nora.container.read(
          FutureProvider(AppSyncV2Local.load).future,
        ))!;
        final sid = old.identity.syncId;
        final (_, webId) = await pairWeb(nora, 'nora');
        await nora.container.read(syncControllerProvider.notifier).syncNow();
        oldPath = '/v2/lists/$sid';
        oldBearer = 'Bearer ${encodeBase64Url(old.keys.serviceCredential)}';
        failOld = true;
        limited = scenario.startsWith('retry after');
        await replaceInto(leo, nora);
        final active = (await nora.container
            .read(familyStoreProvider)
            .readSyncV2())!;
        expect(active.syncId, isNot(sid));
        expect(
          await nora.container.read(replacementDeparturePendingProvider.future),
          isTrue,
        );
        expect(worker.devicesOf(sid)[webId], isFalse);
        switch (scenario) {
          case 'revoked elsewhere':
          case 'revoked without receipt header':
            worker.silentDepartures =
                scenario == 'revoked without receipt header';
            final host = (await aritz.container.read(
              FutureProvider(AppSyncV2Local.load).future,
            ))!;
            await worker.client().revoke(
              V2Auth(
                syncId: sid,
                deviceId: host.identity.deviceId,
                credential: host.keys.serviceCredential,
              ),
              old.identity.deviceId,
            );
            failOld = false;
            for (var restart = 0; restart < 2; restart++) {
              nora.restart();
              await nora.container.read(familyControllerProvider.future);
              await nora.container
                  .read(syncControllerProvider.notifier)
                  .retryReplacementDepartures();
            }
            expect(
              await nora.container
                  .read(syncControllerProvider.notifier)
                  .stopSyncingForRemoval(),
              FamilyRemoteExit.pending,
            );
            expect(worker.devicesOf(active.syncId)[active.deviceId], isTrue);
            expect(worker.devicesOf(sid)[webId], isFalse);
            final tried = oldRequests;
            await nora.container
                .read(syncControllerProvider.notifier)
                .retryReplacementDepartures();
            expect(oldRequests, tried);
          case 'retry after clock correction':
            expect(oldRequests, greaterThan(0));
            final tried = oldRequests;
            failOld = false;
            limited = false;
            nora.restart();
            await nora.container.read(familyControllerProvider.future);
            final sync = nora.container.read(syncControllerProvider.notifier);
            await sync.retryReplacementDepartures();
            expect(oldRequests, tried);
            now = now.subtract(const Duration(hours: 2));
            elapsed += const Duration(seconds: 2);
            await eventually(
              () => oldRequests > tried &&
                  worker.devicesOf(sid)[old.identity.deviceId] == true,
              reason: 'archived departure retries after the monotonic deadline',
            );
            expect(worker.devicesOf(sid)[old.identity.deviceId], isTrue);
            expect(worker.devicesOf(sid)[webId], isTrue);
          case 'retry after':
            expect(oldRequests, greaterThan(0));
            final tried = oldRequests;
            limited = false;
            failOld = false;
            await replaceInto(aritz, nora);
            expect(
              (await nora.container.read(familyStoreProvider).readSyncV2())!
                  .syncId,
              sid,
            );
            nora.restart();
            await nora.container.read(familyControllerProvider.future);
            await nora.container
                .read(syncControllerProvider.notifier)
                .retryReplacementDepartures();
            expect(oldRequests, tried);
            expect(worker.devicesOf(sid)[old.identity.deviceId], isFalse);
            now = now.add(const Duration(minutes: 5, seconds: 1));
            nora.restart();
            await nora.container.read(familyControllerProvider.future);
            await nora.container
                .read(syncControllerProvider.notifier)
                .retryReplacementDepartures();
            expect(oldRequests, greaterThan(tried));
            expect(worker.devicesOf(sid)[old.identity.deviceId], isTrue);
          default:
            failOld = scenario == 'erase offline';
            final erased = nora.container.read(eraseAllProvider).erase();
            if (scenario == 'erase cut') {
              await onWire.future.timeout(const Duration(seconds: 10));
              expect(await nora.files.read(confirmedEraseFile), isNotNull);
              final lost = erased.then<void>((_) {}, onError: (Object _) {});
              nora.restart();
              try {
                final erase = nora.container.read(installationEraseProvider);
                await erase.resume();
                final notice = await erase.readNotice();
                expect(notice?.web, isTrue);
                await erase.acknowledgeNotice(notice!);
              } finally {
                cut.complete();
                await lost;
              }
            } else {
              final result = await erased;
              if (failOld) {
                expect(result, EraseAllResult.webUnconfirmed);
                expect(worker.devicesOf(sid)[webId], isFalse);
              } else {
                expect(result, EraseAllResult.complete);
                expect(worker.devicesOf(sid)[webId], isTrue);
              }
            }
            expect(
              (await nora.files.listNames()).where(
                (name) => name.endsWith('family.doc'),
              ),
              isEmpty,
            );
        }
      });
    });
  }

  for (final oldWriter in [false, true]) {
    test(
      'archived departure delivers ${oldWriter ? 'gift 65' : 'eleven scopes'}',
      () async {
        var now = DateTime.now();
        await withClock(Clock(() => now), () async {
          final aritz = await familyOwner(
            transport: SyncV2Client(
              base: Uri.parse('https://sync.test'),
              sendRequest: worker.send,
            ),
          );
          final leo = await familyOwner();
          String? oldPath;
          var offline = false;
          final nora = await phone(
            transport: SyncV2Client(
              base: Uri.parse('https://sync.test'),
              sendRequest: (method, uri, {body, headers = const {}}) async {
                if (offline &&
                    oldPath != null &&
                    uri.path.startsWith(oldPath)) {
                  throw const SyncTransportException(
                    SyncFailure.network,
                    'offline',
                  );
                }
                return worker.send(method, uri, body: body, headers: headers);
              },
            ),
          );
          final people = [
            if (oldWriter) 'leo' else for (var i = 0; i < 11; i++) 'leo-$i',
          ];
          final host = aritz.container.read(familyControllerProvider.notifier);
          for (final person in people.where((person) => person != 'leo')) {
            await host.upsertRecipient(
              Recipient(
                id: person,
                name: 'Leo',
                colorIndex: 2,
                archived: false,
              ),
            );
          }
          await connectV2(aritz, nora, personId: 'nora');
          final (_, webId) = await pairWeb(nora, 'nora');
          final old = (await nora.container.read(
            FutureProvider(AppSyncV2Local.load).future,
          ))!;
          final other = (await aritz.container.read(
            FutureProvider(AppSyncV2Local.load).future,
          ))!;
          final sid = old.identity.syncId;
          final view = await localView(old);
          oldPath = '/v2/lists/$sid';
          offline = true;
          final stamp = HlcClock(
            node: old.node,
            last: (await old.common()).maxStamp,
          );
          await old.updateKeyring(
            (existing) => SurpriseKeyring([
              ...existing.keys,
              for (final person in people)
                SurpriseKey.generate(person, view.epoch, audience: [old.node]),
            ]),
          );
          for (final person in people) {
            var scope = FamilyDoc.empty(old.identity.listId);
            for (var i = 0; i < (oldWriter ? 65 : 1); i++) {
              scope = scope.set(
                stamp,
                Collections.gifts,
                '$person-gift-${i.toString().padLeft(2, '0')}',
                {
                  'recipientId': person,
                  'title': 'Libro',
                  'status': 'idea',
                  'year': 2026,
                },
              );
            }
            await old.saveScope(person, scope);
          }
          await replaceInto(leo, nora);
          offline = false;
          for (var restart = 0; restart < 2; restart++) {
            nora.restart();
            await nora.container.read(familyControllerProvider.future);
            await nora.container
                .read(syncControllerProvider.notifier)
                .retryReplacementDepartures();
            if (oldWriter) {
              expect(worker.devicesOf(sid)[old.node], isFalse);
              expect(worker.devicesOf(sid)[webId], isFalse);
            }
          }
          if (oldWriter) {
            final generations = nora.container.read(generationStoreProvider);
            expect(
              await generations.pendingReplacementDepartures(),
              contains(sid),
            );
            final archive = (await generations.openReplacementDeparture(sid))!
                .context;
            final sent = (await archive.family.readSlots())
                .slotOf('leo', old.node)!;
            await aritz.container
                .read(syncControllerProvider.notifier)
                .syncNow();
            final received = (await other.readScope('leo'))!;
            expect(liveSurpriseGifts(received), 64);
            // An updated writer announces its per-person capacity in an
            // authenticated slot. The list-wide capability alone is insufficient.
            final header = sent.header;
            final key = (await other.readKeyring()).keyFor(
              'leo',
              header.epoch,
              header.kid,
            )!;
            final slot = await SealedSlot.seal(
              writerKeys: other.keys,
              writer: other.node,
              revision: (await other.slots()).nextRevision(
                'leo',
                other.node,
                nowMillis: now.millisecondsSinceEpoch,
              ),
              key: key,
              policy: header.policy,
              doc: received,
            );
            final client = worker.client();
            final auth = V2Auth(
              syncId: sid,
              deviceId: other.node,
              credential: other.keys.serviceCredential,
            );
            await eventually(() async {
              final snapshot = (await client.getList(auth) as V2GetOk).snapshot;
              return await client.putList(
                auth,
                version: snapshot.version,
                body: V2SnapshotUpload(
                  common: snapshot.common,
                  registry: snapshot.registry as Map<String, Object?>,
                  keyPackages: snapshot.keyPackages,
                  slots: [
                    V2SlotChange(
                      personId: 'leo',
                      deviceId: other.node,
                      data: slot.bytes,
                    ),
                  ],
                ),
              ) is V2WriteOk;
            }, reason: 'capacity-aware slot is on the old copy');
            now = DateTime.fromMillisecondsSinceEpoch(
              header.revision + kSlotCadence.inMilliseconds + 1000,
            );
            await nora.container
                .read(syncControllerProvider.notifier)
                .retryReplacementDepartures();
          }
          await eventually(
            () => worker.devicesOf(sid)[old.node] == true &&
                worker.devicesOf(sid)[webId] == true,
            timeout: const Duration(seconds: 45),
            reason: 'both archived credentials are revoked',
          );
          await aritz.container.read(syncControllerProvider.notifier).syncNow();
          for (final person in people) {
            expect(
              liveSurpriseGifts((await other.readScope(person))!),
              oldWriter ? 65 : 1,
            );
          }
        });
      },
    );
  }

  test(
    'sustituir desde un móvil v2 que estaba solo borra su lista vieja',
    () async {
      final b = await familyOwner();
      await hostWithPerson(b);
      await b.container
          .read(pairingV2HostProvider.notifier)
          .start(guestPerson: kGuestGiver);
      final old = (await b.container.read(familyStoreProvider).readSyncV2())!;
      expect(worker.hasList(old.syncId), isTrue);
      final c = await familyOwner();
      await replaceInto(c, b);
      expect(worker.hasList(old.syncId), isFalse);
      final now = (await b.container.read(familyStoreProvider).readSyncV2())!;
      expect(now.syncId, isNot(old.syncId));
    },
  );

  test('sustituir desde un móvil v2 con otros dentro conserva su lista y '
      'solo revoca la credencial propia', () async {
    final a = await familyOwner();
    final b = await phone();
    await b.container.read(familyControllerProvider.future);
    await connectV2(a, b, personId: 'nora');
    final old = (await b.container.read(familyStoreProvider).readSyncV2())!;
    final hostId =
        (await a.container.read(familyStoreProvider).readSyncV2())!.deviceId;
    final c = await familyOwner();
    // La sincronización de A puede retirar su copia cuando se queda solo.
    // Espera a comprobar primero qué operaciones hizo B al salir.
    final entered = Completer<void>();
    final release = Completer<void>();
    final held = a.container.read(v2FamilyLockProvider).run(() {
      entered.complete();
      return release.future;
    });
    await entered.future;
    try {
      await replaceInto(c, b);
      expect(worker.hasList(old.syncId), isTrue);
      final devices = worker.devicesOf(old.syncId);
      expect(devices[old.deviceId], isTrue, reason: 'B sale');
      expect(devices[hostId], isFalse, reason: 'A sigue dentro');
    } finally {
      release.complete();
      await held;
    }
  });

  for (final scenario in ['unchanged', 'stale version', 'failed local write']) {
    test(
      'RG 4: the last phone keeps a write only the web sent ($scenario)',
      () async {
        newFamiliesStartInCommonV4 = true;
        final disk = _DepartureDisk();
        Future<void> Function()? beforeRevoke;
        final aritz = await familyOwner(
          files: disk,
          transport: SyncV2Client(
            base: Uri.parse('https://sync.test'),
            sendRequest: (method, uri, {body, headers = const {}}) async {
              if (method == 'POST' && uri.path.endsWith('/revoke')) {
                final before = beforeRevoke;
                beforeRevoke = null;
                await before?.call();
              }
              return worker.send(method, uri, body: body, headers: headers);
            },
          ),
        );
        await hostWithPerson(aritz);
        await acceptRg4PrivacyNotice(aritz);
        final sync = aritz.container.read(syncControllerProvider.notifier);
        final host = aritz.container.read(pairingV2HostProvider.notifier);
        await host.start(guestPerson: kGuestGiver);
        final (web, webId) = await pairWeb(aritz, 'aritz');
        host.dismiss();
        sync.setV2Pairing(true);
        await sync.syncNow();
        await sync.suspendForRecovery();
        final joined = web.joined!;
        final sid = joined.identity.syncId;
        var changed = joined.common;
        Future<void> webWrite(int color) async {
          final current = worker.versionOf(sid)!;
          changed = changed.set(
            HlcClock(node: webId, last: changed.maxStamp),
            Collections.recipients,
            'leo',
            {'colorIndex': color},
          );
          expect(
            await worker.client().putCommon(
              V2Auth(
                syncId: sid,
                deviceId: webId,
                credential: web.keys.serviceCredential,
              ),
              version: current,
              common: await sealCommonEnvelopeV4Simple(
                doc: changed,
                syncId: sid,
                writer: webId,
                revision: current + 1,
                familyKey: joined.familyKey,
                purpose: FamilyDocPurpose.sync,
              ),
            ),
            isA<V2WriteOk>(),
          );
        }

        await webWrite(6);

        final before =
            (await aritz.container.read(familyStoreProvider).load())!.doc;
        expect(
          before
              .record(Collections.recipients, 'leo')
              ?.field('colorIndex')
              ?.value,
          2,
        );
        if (scenario == 'stale version') beforeRevoke = () => webWrite(5);
        if (scenario == 'failed local write') {
          disk.failNextDocWrite = true;
          await expectLater(sync.stopSyncing(), throwsStateError);
          expect(disk.failNextDocWrite, isFalse);
          expect(worker.devicesOf(sid)[webId], isFalse);
        }
        await sync.stopSyncing();
        expect(worker.hasList(sid), isFalse);
        aritz.restart();
        await aritz.container.read(familyControllerProvider.future);
        final saved =
            (await aritz.container.read(familyStoreProvider).load())!.doc;
        expect(
          saved
              .record(Collections.recipients, 'leo')
              ?.field('colorIndex')
              ?.value,
          scenario == 'stale version' ? 5 : 6,
        );
      },
    );
  }

  for (final offline in [false, true]) {
    test(
      'RG 4: replacement hands off the last web write (offline: $offline)',
      () async {
        newFamiliesStartInCommonV4 = true;
        final relay = RecoveryWorker();
        worker = relay.worker;
        final aritz = await familyOwner();
        String? oldPath;
        var oldPuts = 0;
        var failOld = false;
        final nora = await phone(
          recovery: relay,
          transport: SyncV2Client(
            base: Uri.parse('https://sync.test'),
            sendRequest: (method, uri, {body, headers = const {}}) {
              if (failOld && uri.path == oldPath) {
                throw const SyncTransportException(
                  SyncFailure.network,
                  'offline',
                );
              }
              if (method == 'PUT' && uri.path == oldPath) oldPuts++;
              return relay.syncSend(method, uri, body: body, headers: headers);
            },
          ),
        );
        await acceptRg4PrivacyNotice(aritz);
        await connectV2(aritz, nora, personId: 'nora');
        await acceptRg4PrivacyNotice(nora);
        final leo = await phone();
        await connectV2(aritz, leo, personId: 'leo');
        await acceptRg4PrivacyNotice(leo);
        await leo.container.read(syncControllerProvider.notifier).stopSyncing();
        final aritzSync = aritz.container.read(syncControllerProvider.notifier);
        aritzSync.setV2Pairing(true);
        await aritzSync.suspendForRecovery();
        final (web, webId) = await pairWeb(nora, 'nora');
        await nora.container.read(syncControllerProvider.notifier).syncNow();

        final joined = web.joined!;
        final oldId = joined.identity.syncId;
        final store = nora.container.read(familyStoreProvider);
        final departing = (await store.readSyncV2())!.deviceId;
        final recovery = nora.container.read(
          recoveryApplicationProvider.notifier,
        );
        final code = await recovery.createCode();
        await recovery.confirmCreatedCode(code);
        expect(relay.recoveries.liveIds, hasLength(1));
        final aritzStore = aritz.container.read(familyStoreProvider);
        expect(
          (await aritzStore.readRegistry())!.records.map((r) => r.deviceId),
          isNot(contains(webId)),
        );
        final release = Completer<void>();
        final entered = Completer<void>();
        final held = aritz.container.read(v2FamilyLockProvider).run(() {
          entered.complete();
          return release.future;
        });
        await entered.future;
        try {
          final current = worker.versionOf(oldId)!;
          final doc = joined.common;
          final webCommon = await sealCommonEnvelopeV4Simple(
            doc: doc.set(
              HlcClock(node: webId, last: doc.maxStamp),
              Collections.recipients,
              'nora',
              {'colorIndex': 4},
            ),
            syncId: oldId,
            writer: webId,
            revision: current + 1,
            familyKey: joined.familyKey,
            purpose: FamilyDocPurpose.sync,
          );
          expect(
            await worker.client().putCommon(
              V2Auth(
                syncId: oldId,
                deviceId: webId,
                credential: web.keys.serviceCredential,
              ),
              version: current,
              common: webCommon,
            ),
            isA<V2WriteOk>(),
          );

          oldPath = '/v2/lists/$oldId';
          failOld = offline;
          await replaceInto(leo, nora);
          expect((await store.readSyncV2())!.syncId, isNot(oldId));
          if (offline) {
            expect(
              await nora.container.read(
                replacementDeparturePendingProvider.future,
              ),
              isTrue,
            );
            expect(worker.devicesOf(oldId), containsPair(departing, false));
            expect(worker.devicesOf(oldId), containsPair(webId, false));
            expect(relay.recoveries.liveIds, hasLength(1));
            nora.restart();
            await nora.container.read(familyControllerProvider.future);
            expect(
              await nora.container.read(
                replacementDeparturePendingProvider.future,
              ),
              isTrue,
            );
            nora.restart();
            failOld = false;
            final restarted = nora.container.read(
              syncControllerProvider.notifier,
            );
            await nora.container.read(familyControllerProvider.future);
            await restarted.syncNow();
          }
          await eventually(
            () => worker.devicesOf(oldId)[departing] == true,
            reason: 'the old departure was retried',
          );
          expect(oldPuts, greaterThan(0));
          expect(worker.commonOf(oldId), isNot(webCommon));
          expect(worker.devicesOf(oldId), containsPair(departing, true));
          expect(worker.devicesOf(oldId), containsPair(webId, true));
          expect(relay.recoveries.liveIds, isEmpty);
          final reconnected = nora.container.read(familyStoreProvider);
          final newCopy = (await reconnected.load())!.doc;
          expect(
            newCopy
                .record(Collections.recipients, 'nora')
                ?.field('colorIndex')
                ?.value,
            1,
          );
          await eventually(
            () async => !await nora.container.read(
              replacementDeparturePendingProvider.future,
            ),
            reason: 'the old departure is no longer pending',
          );
        } finally {
          release.complete();
          await held;
        }
        aritz.restart();
        final survivor = aritz.container.read(syncControllerProvider.notifier);
        survivor.setV2Pairing(true);
        await aritz.container.read(familyControllerProvider.future);
        await survivor.syncNow();
        final oldStore = aritz.container.read(familyStoreProvider);
        final saved = (await oldStore.load())!.doc;
        expect(
          saved
              .record(Collections.recipients, 'nora')
              ?.field('colorIndex')
              ?.value,
          4,
        );
        final version = worker.versionOf(oldId)!;
        await aritz.container
            .read(familyControllerProvider.notifier)
            .upsertRecipient(
              const Recipient(
                id: 'leo',
                name: 'Leo',
                colorIndex: 6,
                archived: false,
              ),
            );
        await survivor.syncNow();
        expect(worker.versionOf(oldId), greaterThan(version));
        expect((await oldStore.readSyncV2())!.syncId, oldId);
      },
    );
  }
}

class _ApprovalStateSecrets extends MemorySecretStore {
  final installedVersions = <Object?>[];

  @override
  Future<void> write(String key, String value) async {
    if (key == 'family.syncV2State') {
      final state = jsonDecode(value) as Map;
      if (state['c'] == true) installedVersions.add(state['v']);
    }
    await super.write(key, value);
  }
}

Future<FamilyKey?> _v1Key(FamilyStore store) async {
  final raw = await store.readLegacyV1();
  return raw is Map ? FamilyKey.fromBase64Url(raw['k'] as String) : null;
}

// Observa la petición, antes de esperar turno. No cambia el orden de la cola.
class _ObservedFamilyLock extends V2FamilyLock {
  Completer<void>? _requested;

  Future<void> nextRequest() => (_requested = Completer<void>()).future;

  @override
  Future<T> run<T>(Future<T> Function() transaction) {
    final requested = _requested;
    _requested = null;
    requested?.complete();
    return super.run(transaction);
  }
}

class _WriteGate {
  final entered = Completer<void>();
  final _resume = Completer<void>();

  Future<void> pause() async {
    entered.complete();
    await _resume.future;
  }

  void release() {
    if (!_resume.isCompleted) _resume.complete();
  }
}

class _RegistryDisk extends MemoryFileStore {
  _WriteGate? gate;
  Future<void> Function()? afterRegistry;

  @override
  Future<void> writeAtomic(String name, Uint8List bytes) async {
    if (name == 'family.registry') {
      final waiting = gate;
      gate = null;
      await waiting?.pause();
    }
    await super.writeAtomic(name, bytes);
    if (name == 'family.registry') await afterRegistry?.call();
  }
}

class _DepartureDisk extends MemoryFileStore {
  bool failNextDocWrite = false;

  @override
  Future<void> writeAtomic(String name, Uint8List bytes) async {
    if (failNextDocWrite && name.endsWith('family.doc')) {
      failNextDocWrite = false;
      throw StateError('interrupted document write');
    }
    await super.writeAtomic(name, bytes);
  }
}

class _VersionSecrets extends MemorySecretStore {
  _WriteGate? gate;
  final versions = <int>[];

  @override
  Future<void> write(String key, String value) async {
    if (key == 'family.syncV2State') {
      final waiting = gate;
      gate = null;
      await waiting?.pause();
      final state = V2SyncState.fromJson(jsonDecode(value));
      if (state.version != null) versions.add(state.version!);
    }
    await super.write(key, value);
  }
}

class _RevocationSecrets extends MemorySecretStore {
  bool crash = false;

  @override
  Future<void> write(String key, String value) async {
    await super.write(key, value);
    if (crash &&
        key == 'family.syncV2State' &&
        V2SyncState.fromJson(jsonDecode(value)).pendingRevocations.isNotEmpty) {
      crash = false;
      throw StateError('cierre justo después de persistir la intención');
    }
  }
}

/// Un almacén seguro que falla una vez al escribir [key] (un cierre justo
/// antes de esa escritura).
class _CrashOnceSecrets extends MemorySecretStore {
  _CrashOnceSecrets(this.key);

  final String key;
  bool _crashed = false;

  @override
  Future<void> write(String key, String value) async {
    if (!_crashed && key == this.key) {
      _crashed = true;

      throw StateError('cierre justo antes de escribir $key');
    }
    await super.write(key, value);
  }
}

class _ActivationSecrets extends MemorySecretStore {
  bool rejectNextActivation = false;

  @override
  Future<void> write(String key, String value) async {
    if (key == generationDirectoryKey && rejectNextActivation) {
      rejectNextActivation = false;
      throw StateError('cierre antes de activar la generación');
    }
    await super.write(key, value);
  }
}
