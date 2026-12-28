// ADR 0012, fase B: contenedores independientes por familia, sesión abierta y
// respuestas tardías.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/family_sessions.dart';
import 'package:regalos/app/installation_container.dart';
import 'package:regalos/core/platform/document_exchange.dart';
import 'package:regalos/core/platform/link_source.dart';
import 'package:regalos/core/prefs/family_preferences.dart';
import 'package:regalos/core/prefs/shared_preferences_provider.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/pairing_v2.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/family_providers.dart';
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/family/data/family_scoped_storage.dart';
import 'package:regalos/features/family/data/family_session.dart';
import 'package:regalos/features/family/data/family_session_provider.dart';
import 'package:regalos/features/family/data/family_index.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/data/generation_store.dart';
import 'package:regalos/features/family/data/session_storage.dart';
import 'package:regalos/features/family/data/storage.dart';
import 'package:regalos/features/family/data/storage_providers.dart';
import 'package:regalos/features/lock/data/pin_vault.dart';
import 'package:regalos/features/sharing/application/incoming_share.dart';
import 'package:regalos/features/sync/application/app_sync_v2_local.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/data/sync_config.dart';
import 'package:regalos/features/sync/data/sync_transport_v2.dart';
import 'package:regalos/features/sync/domain/sync_status.dart';
import 'package:regalos/features/sync/invites/incoming_invite.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_document_exchange.dart';
import '../helpers/fake_sync_server.dart';
import '../helpers/fake_worker_v2.dart';
import '../helpers/memory_stores.dart';
import '../helpers/pump_app.dart' show mockPrefs;
import '../platform/link_source_test.dart' show FakeLinks;
import '../sync/protected_harness.dart'
    show Family, commonWithPeople, giftFields, kListId;
import '../sync/sync_harness.dart' show eventually, kFastTiming, kTestHost;

const _syncId = 'AAAAAAAAAAAAAAAAAAAAAA';
const _gift = 'same-gift';
const _casa = 'CASACASACASACASACASACA';
const _grande = 'GRANDEGRANDEGRANDEGRAN';

final _localProvider = FutureProvider<AppSyncV2Local?>(
  (ref) => AppSyncV2Local.load(ref),
);

class _Exchange extends FakeDocumentExchange {
  int receiving = 0;
  late Future<void> Function(Uint8List) receive;

  @override
  Future<void> startReceiving(Future<void> Function(Uint8List) receive) async {
    receiving++;
    this.receive = receive;
  }

  @override
  void stopReceiving() => receiving--;
}

/// Las respuestas del Worker esperan aquí mientras [hold] no sea null.
class _SlowWorker extends FakeWorkerV2 {
  Completer<void>? hold;
  int waiting = 0;

  SyncV2Client slowClient() => SyncV2Client(
    base: Uri.parse('https://sync.test'),
    sendRequest: (method, uri, {body, headers = const {}}) async {
      final response = await send(method, uri, body: body, headers: headers);
      final held = hold;
      if (held != null) {
        waiting++;
        await held.future;
      }
      return response;
    },
    openSocket: socket,
  );
}

/// Los datos de una familia: sus almacenes, su servidor y su contenedor.
class _Home {
  _Home(this.installation, this.title, {this.id})
    : sessions = FamilySessions(installation);

  final InstallationContainer installation;
  final FamilySessions sessions;
  final String title;

  /// Su raíz `families.<id>.`, o null si es la heredada, sin prefijo. Todas
  /// están en los mismos almacenes físicos.
  final String? id;
  late final secrets =
      installation.read(secretStoreProvider) as MemorySecretStore;
  late final files = installation.read(fileStoreProvider) as MemoryFileStore;
  final worker = _SlowWorker();

  ProviderContainer open({bool sync = false}) => sessions.open(
    localFamilyId: id,
    overrides: sync
        ? [
            syncHostProvider.overrideWithValue(kTestHost),
            syncTransportProvider.overrideWithValue(FakeSyncServer().connect()),
            syncV2TransportProvider.overrideWithValue(worker.slowClient()),
            syncTimingProvider.overrideWithValue(kFastTiming),
          ]
        : [syncHostProvider.overrideWithValue('')],
  );

  /// Mismos ids de lista, móvil, persona y regalo en las dos familias; solo
  /// cambian la clave y el contenido.
  Future<ProviderContainer> install(Family family, {bool sync = false}) async {
    final container = open(sync: sync);
    final member = family.aritz;
    final clock = HlcClock(node: member.id);
    await container.read(deviceKeysStoreProvider).restore(member.keys);
    final store = container.read(familyStoreProvider);
    await store.saveFamily(
      StoredFamily(
        identity: FamilyIdentity(
          listId: kListId,
          node: member.id,
          deviceName: 'Aritz',
          paired: true,
          selfRecipientId: member.self,
        ),
        key: await FamilyKey.generate(),
        doc: commonWithPeople(clock)
            .set(clock, Collections.meta, kProtocolRecordId, {
              kProtocolVersionField: kSyncProtocolV2,
            })
            .set(clock, Collections.gifts, _gift, {
              ...giftFields('leo', title),
              'surprise': false,
            }),
      ),
    );
    await store.saveSyncV2(
      SyncIdentityV2(listId: kListId, deviceId: member.id, syncId: _syncId),
    );
    await store.saveRegistry(family.registry);
    // Sin nadie más en el servidor, la app retiraría la copia al subirla.
    await store.enableRemoteSync();
    await container.read(familyControllerProvider.future);
    return container;
  }

  bool _mine(String name) => id == null
      ? !name.startsWith('families.')
      : name.startsWith('families.$id.');

  /// Lo suyo, con sus nombres físicos.
  Map<String, String> bytes() => {
    for (final e in secrets.values.entries)
      if (_mine(e.key)) 'secret ${e.key}': e.value,
    for (final e in files.files.entries)
      if (_mine(e.key)) 'file ${e.key}': base64Encode(e.value),
  };
}

String? _titleIn(ProviderContainer container) =>
    container
            .read(familyControllerProvider)
            .value
            ?.doc
            .record(Collections.gifts, _gift)?['title']
        as String?;

SyncRecord? _person(ProviderContainer container, String id) => container
    .read(familyControllerProvider)
    .value
    ?.doc
    .record(Collections.recipients, id);

Recipient _guest(String id) =>
    Recipient(id: id, name: 'Invitado', colorIndex: 3, archived: false);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late Family family;
  late SharedPreferences prefs;
  late FakeLinks links;
  late _Exchange exchange;
  late InstallationContainer installation;
  late _Home casa;
  late _Home grande;

  setUp(() async {
    family = await Family.create();
    prefs = await mockPrefs();
    links = FakeLinks(null);
    exchange = _Exchange();
    // Una raíz nueva necesita un índice con autoridad. Aparte, para comparar
    // solo lo que es de cada familia.
    final index = FamilyIndexStore(
      secrets: MemorySecretStore(),
      files: MemoryFileStore(),
    );
    await index.publish(FamilyIndex(selected: null, entries: const []));
    installation = InstallationContainer(
      overrides: [
        familyIndexStoreProvider.overrideWithValue(index),
        sharedPreferencesProvider.overrideWithValue(prefs),
        secretStoreProvider.overrideWithValue(MemorySecretStore()),
        fileStoreProvider.overrideWithValue(MemoryFileStore()),
        linkSourceProvider.overrideWithValue(links),
        documentExchangeProvider.overrideWithValue(exchange),
      ],
    );
    casa = _Home(installation, 'Patinete');
    grande = _Home(installation, 'Telescopio', id: _grande);
  });
  tearDown(() async {
    await casa.sessions.close();
    await grande.sessions.close();
    installation.dispose();
    await links.controller.close();
  });

  group('dos familias con los mismos ids', () {
    test('cada una ve y guarda lo suyo', () async {
      final a = await casa.install(family);
      final b = await grande.install(family);
      expect(_titleIn(a), 'Patinete');
      expect(_titleIn(b), 'Telescopio');

      final before = grande.bytes();
      await a
          .read(familyControllerProvider.notifier)
          .upsertRecipient(_guest('nuevo'));
      expect(_person(a, 'nuevo'), isNotNull);
      expect(_person(b, 'nuevo'), isNull);
      expect(grande.bytes(), before);
    });

    test('no comparten contenedor, sesión ni estado en memoria', () async {
      final a = await casa.install(family);
      final b = await grande.install(family);
      a.read(giftDeleteFailureProvider.notifier).report();
      a.read(yearFilterProvider.notifier);
      a.read(changesUnconfirmedProvider.notifier).set(true);
      final identity = (await a.read(familyStoreProvider).readSyncV2())!;
      noteSyncProjectionRevoked(a.read(Provider((ref) => ref)), identity);
      expect(a.read(giftDeleteFailureProvider), 1);
      expect(b.read(giftDeleteFailureProvider), 0);
      expect(b.read(changesUnconfirmedProvider), isFalse);
      expect(a.read(syncProjectionRevokedViewerProvider), isNotNull);
      expect(b.read(syncProjectionRevokedViewerProvider), isNull);
      expect(
        a.read(v2FamilyLockProvider),
        isNot(same(b.read(v2FamilyLockProvider))),
      );
      // Lo de la instalación, en cambio, es lo mismo en las dos.
      expect(a.read(pinVaultProvider), same(b.read(pinVaultProvider)));
      // Lo que llega de fuera, no: cada una ve su propia entrega.
      expect(a.read(linkSourceProvider), isNot(same(links)));
      expect(
        a.read(linkSourceProvider),
        isNot(same(b.read(linkSourceProvider))),
      );
    });

    test('los slots a medias y los invitados que se aprueban son de su '
        'familia', () async {
      final a = await casa.install(family);
      final b = await grande.install(family);
      final localA = (await a.read(_localProvider.future))!;
      final localB = (await b.read(_localProvider.future))!;
      expect(localA.identity.syncId, localB.identity.syncId);
      expect(localA.session, same(a.read(familySessionProvider)));
      expect(localB.session, same(b.read(familySessionProvider)));
      expect(localA.session, isNot(same(localB.session)));
      localA.session.pendingSlotDownloads['$_syncId|nora/x|1'] = Uint8List(1);
      expect(localB.session.pendingSlotDownloads, isEmpty);

      // El mismo invitado, con su marca de pendiente en las dos. Casa lo está
      // aprobando ahora; en la otra, la marca es de un cierre.
      const guest = 'guest-phone';
      for (final container in [a, b]) {
        await container
            .read(familyStoreProvider)
            .savePairingPendingGuest(guest);
        container.invalidate(_localProvider);
      }
      localA.session.confirmingGuests.add(guest);
      await a.read(_localProvider.future);
      await b.read(_localProvider.future);
      expect(
        await a.read(familyStoreProvider).readPairingPendingGuest(),
        guest,
      );
      expect(
        await b.read(familyStoreProvider).readPairingPendingGuest(),
        isNull,
      );
    });

    test('un fallo de sincronización y sus reintentos se quedan en su '
        'familia', () async {
      final a = await casa.install(family, sync: true);
      final b = await grande.install(family, sync: true);
      casa.worker.offline = true;
      final phases = <SyncPhase>[];
      a.listen(syncControllerProvider, (_, _) {});
      b.listen(syncControllerProvider, (_, next) => phases.add(next.phase));
      await eventually(
        () => a.read(syncControllerProvider).phase == SyncPhase.offline,
        reason: 'sin red en Casa',
      );
      await eventually(
        () => b.read(syncControllerProvider).phase == SyncPhase.synced,
        reason: 'la otra familia al día',
      );
      expect(phases, isNot(contains(SyncPhase.offline)));
      expect(casa.worker.createdLists, 0);
      expect(grande.worker.createdLists, 1);
    });
  });

  group('dos contenedores sobre los mismos almacenes físicos', () {
    for (final id in [null, _casa]) {
      test('${id == null ? 'la raíz heredada y una' : 'dos raíces'} con '
          'prefijo: ninguna alcanza a la otra', () async {
        final first = _Home(installation, 'Patinete', id: id);
        addTearDown(first.sessions.close);
        final homes = [first, grande];
        final opened = [for (final home in homes) await home.install(family)];
        expect(first.bytes(), isNotEmpty);
        expect(first.bytes().length, grande.bytes().length);

        for (final (i, home) in homes.indexed) {
          final other = homes[1 - i];
          final container = opened[i];
          final untouched = other.bytes();
          final names = await (container.read(
            familyRootFileStoreProvider,
          ) as ListableFileStore).listNames();
          final keys = await (container.read(
            familyRootSecretStoreProvider,
          ) as ListableSecretStore).listKeys();
          expect(names, contains('family.doc'));
          expect(
            [...names, ...keys].where((n) => n.startsWith('families')),
            isEmpty,
          );
          expect(names.length + keys.length, home.bytes().length);
          // Ni con el nombre físico de la otra.
          for (final foreign in [
            'families.$_grande.family.doc',
            'families.$_casa.family.doc',
          ]) {
            await expectLater(
              container.read(familyRootFileStoreProvider).read(foreign),
              throwsFormatException,
            );
            await expectLater(
              container.read(familyRootSecretStoreProvider).delete(foreign),
              throwsFormatException,
            );
          }

          final controller = container.read(familyControllerProvider.notifier);
          await controller.upsertRecipient(_guest('nuevo'));
          await controller.deleteGiftWithUndo(_gift);
          await controller.flushPendingDeletes();
          await container
              .read(generationStoreProvider)
              .pruneRecoveryWorkspaces(null);
          expect(other.bytes(), untouched);
          if (i == 0) {
            expect(_titleIn(opened[1]), other.title);
            expect(_person(opened[1], 'nuevo'), isNull);
          }
        }

        // Vaciar una familia deja la otra byte a byte.
        final kept = grande.bytes();
        await opened.first
            .read(v2FamilyLockProvider)
            .run(
              opened.first
                  .read(familyControllerProvider.notifier)
                  .resetLocalData,
            );
        expect(first.bytes().keys, isNot(contains(endsWith('family.doc'))));
        expect(grande.bytes(), kept);
        await grande.sessions.close();
        final again = grande.open();
        final state = await again.read(familyControllerProvider.future);
        expect(state.doc.record(Collections.recipients, 'nuevo'), isNotNull);
      });
    }

    test('cerrar una no detiene a la otra', () async {
      await casa.install(family);
      final b = await grande.install(family);
      await casa.sessions.close();
      final closed = casa.bytes();
      await b
          .read(familyControllerProvider.notifier)
          .upsertRecipient(_guest('nuevo'));
      expect(_person(b, 'nuevo'), isNotNull);
      expect(casa.bytes(), closed);
    });
  });

  group('al cerrar', () {
    test(
      'un ciclo de sincronización recién empezado acaba sin error',
      () async {
        final a = await casa.install(family, sync: true);
        final running = a.read(syncControllerProvider.notifier).syncNow();
        final closed = casa.sessions.close();
        await running;
        await closed;
      },
    );

    test('solo hay una abierta y la siguiente espera al cierre', () async {
      casa.open();
      expect(casa.sessions.open, throwsStateError);
      final closing = casa.sessions.close();
      expect(casa.sessions.current, isNull);
      expect(casa.sessions.open, throwsStateError);
      await closing;
      expect(casa.open(), same(casa.sessions.current));
    });

    test('una respuesta tardía del servidor no escribe nada', () async {
      final a = await casa.install(family, sync: true);
      a.listen(syncControllerProvider, (_, _) {});
      await eventually(
        () => a.read(syncControllerProvider).phase == SyncPhase.synced,
        reason: 'la primera vuelta',
      );
      final late_ = casa.worker.hold = Completer<void>();
      await a
          .read(familyControllerProvider.notifier)
          .upsertRecipient(_guest('pendiente'));
      await eventually(
        () => casa.worker.waiting > 0,
        reason: 'una petición en vuelo',
      );
      await casa.sessions.close();
      final before = casa.bytes();
      final prefsBefore = {for (final k in prefs.getKeys()) k: prefs.get(k)};
      final calls = Map.of(casa.worker.calls);

      casa.worker.hold = null;
      late_.complete();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(casa.bytes(), before);
      expect({for (final k in prefs.getKeys()) k: prefs.get(k)}, prefsBefore);
      expect(casa.worker.calls, calls, reason: 'ni pide nada más');

      // Al volver, lo que faltaba por enviar sigue ahí y se envía.
      final again = casa.open(sync: true);
      await again.read(familyControllerProvider.future);
      expect(_person(again, 'pendiente'), isNotNull);
      again.listen(syncControllerProvider, (_, _) {});
      await eventually(
        () => again.read(syncControllerProvider).phase == SyncPhase.synced,
        reason: 'la vuelta tras reabrir',
      );
    });

    test(
      'quien se quedó con el guardado de la familia tampoco escribe',
      () async {
        final a = await casa.install(family);
        final store = a.read(familyStoreProvider);
        final keys = a.read(deviceKeysStoreProvider);
        final answer = Completer<void>();
        final late_ = [
          answer.future.then((_) => store.savePairingPendingGuest('tarde')),
          answer.future.then((_) => store.disableRemoteSync()),
          answer.future.then((_) => keys.restore(family.leo.keys)),
        ];
        await casa.sessions.close();
        final before = casa.bytes();
        final refused = [
          for (final write in late_)
            expectLater(write, throwsA(isA<FamilySessionClosedException>())),
        ];
        answer.complete();
        await Future.wait(refused);
        expect(casa.bytes(), before);
      },
    );

    test('las ediciones ya pedidas llegan al disco', () async {
      final a = await casa.install(family);
      final controller = a.read(familyControllerProvider.notifier);
      casa.files.writeDelay = const Duration(milliseconds: 60);
      final results = <Object?>[];
      for (final id in ['uno', 'dos']) {
        unawaited(
          controller
              .upsertRecipient(_guest(id))
              .then<void>((_) => results.add(id), onError: results.add),
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await casa.sessions.close();
      final before = casa.bytes();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(casa.bytes(), before);
      expect(results, ['uno', 'dos']);

      casa.files.writeDelay = Duration.zero;
      final again = casa.open();
      final doc = (await again.read(familyControllerProvider.future)).doc;
      expect(doc.record(Collections.recipients, 'dos'), isNotNull);
      expect(doc.record(Collections.gifts, _gift)?['title'], 'Patinete');
    });

    test('lo que esperaba para enviarse sale antes de cerrar', () async {
      final a = await casa.install(family, sync: true);
      a.listen(syncControllerProvider, (_, _) {});
      await eventually(
        () => a.read(syncControllerProvider).phase == SyncPhase.synced,
        reason: 'la primera vuelta',
      );
      int uploads() => casa.worker.calls.entries
          .where((e) => e.key.startsWith('PUT'))
          .fold(0, (sum, e) => sum + e.value);
      final before = uploads();
      await a
          .read(familyControllerProvider.notifier)
          .upsertRecipient(_guest('ultima'));
      await casa.sessions.close();
      expect(uploads(), greaterThan(before));
    });

    test('las preferencias de cada raíz no se mezclan', () async {
      final a = casa.open().read(familyPreferencesProvider);
      final b = grande.open().read(familyPreferencesProvider);
      await prefs.setString('locale', 'ca');
      for (final (view, value) in [(a, 'casa'), (b, 'grande')]) {
        await view.setStringList('sync.offLists', [value]);
        await view.setString('sync.rateLimit.$kListId', value);
      }
      expect(a.getStringList('sync.offLists'), ['casa']);
      expect(b.getString('sync.rateLimit.$kListId'), 'grande');
      expect(
        prefs.getStringList(
          '${casa.id == null ? '' : 'families.${casa.id}.'}'
          'sync.offLists',
        ),
        ['casa'],
      );
      await b.clear();
      expect(b.getStringList('sync.offLists'), isNull);
      expect(a.getString('sync.rateLimit.$kListId'), 'casa');
      expect(prefs.getString('locale'), 'ca');
      await casa.sessions.close();
      expect(await a.setString('reparto.view', 'grid'), isFalse);
      expect(a.getString('reparto.view'), isNull);
    });

    test('no quedan temporizadores, escuchas ni conexiones', () async {
      final active = <Timer>{};
      final zone = Zone.current.fork(
        specification: ZoneSpecification(
          createTimer: (self, parent, zone, duration, run) {
            late final Timer timer;
            timer = parent.createTimer(zone, duration, () {
              active.remove(timer);
              run();
            });
            active.add(timer);
            return timer;
          },
        ),
      );
      Iterable<Timer> pending() => active.where((t) => t.isActive);
      installation.read(externalInboxProvider)
        ..start()
        ..isOpen = true;
      await zone.run(() async {
        final a = await casa.install(family, sync: true);
        a
          ..read(incomingShareProvider)
          ..read(incomingInviteProvider);
        a.listen(syncControllerProvider, (_, _) {});
        await eventually(
          () => casa.worker.watchers(_syncId) == 1,
          reason: 'el WebSocket',
        );
        // Un borrado con «Deshacer» y un reintento, los dos con su reloj.
        await a
            .read(familyControllerProvider.notifier)
            .deleteGiftWithUndo(_gift);
        casa.worker.offline = true;
        await eventually(
          () => a.read(syncControllerProvider).phase == SyncPhase.offline,
          reason: 'sin red',
        );
        expect(pending(), isNotEmpty);
        expect(links.controller.hasListener, isTrue);
        expect(exchange.receiving, 1);
        await casa.sessions.close();
      });
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(pending(), isEmpty);
      // Quien escucha a la plataforma es el móvil, una sola vez.
      expect(exchange.receiving, 1);
      expect(casa.worker.watchers(_syncId), 0);
      // Un fichero que ya venía de camino no llega a la familia cerrada.
      final closed = casa.bytes();
      await exchange.receive(Uint8List.fromList([1, 2, 3]));
      expect(casa.bytes(), closed);

      casa.worker.offline = false;
      final calls = Map.of(casa.worker.calls);
      binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(casa.worker.calls, calls);

      // El borrado pendiente es del diario: al reabrir sigue en su plazo.
      final again = casa.open();
      await again.read(familyControllerProvider.future);
      expect(
        again.read(familyFullViewProvider).allGifts.any((g) => g.id == _gift),
        isFalse,
      );
    });

    test('la sesión siguiente empieza sin el estado de la anterior', () async {
      final a = await casa.install(family);
      final previous = a.read(familySessionProvider);
      previous.pendingSlotDownloads['x'] = Uint8List(1);
      previous.confirmingGuests.add('guest');
      a.read(giftDeleteFailureProvider.notifier).report();
      await casa.sessions.close();
      expect(previous.isClosed, isTrue);
      expect(previous.pendingSlotDownloads, isEmpty);
      final again = casa.open();
      final next = again.read(familySessionProvider);
      expect(next, isNot(same(previous)));
      expect(next.pendingSlotDownloads, isEmpty);
      expect(next.confirmingGuests, isEmpty);
      expect(again.read(giftDeleteFailureProvider), 0);
      expect(
        (await again.read(familyControllerProvider.future)).hasFamily,
        isTrue,
      );
    });
  });

  group('los almacenes de la sesión', () {
    test('conservan las capacidades del almacén', () {
      final session = FamilySession();
      final physical = sessionSecretStore(session, MemorySecretStore());
      expect(physical, isA<ErasableSecretStore>());
      expect(physical, isA<ListableSecretStore>());
      final scoped = sessionSecretStore(
        session,
        FamilyScopedSecretStore(MemorySecretStore(), _casa),
      );
      expect(scoped, isA<ListableSecretStore>());
      expect(scoped, isNot(isA<ErasableSecretStore>()));
      final files = sessionFileStore(session, MemoryFileStore());
      expect(files, isA<ListableFileStore>());
      expect(files, isNot(isA<FileRevisionStore>()));
      expect(
        sessionFileStore(
          session,
          FamilyScopedFileStore(MemoryFileStore(), _casa),
        ),
        isA<FileRevisionStore>(),
      );
    });

    test('cerrados no leen ni escriben, y el cierre espera lo que ya estaba '
        'en el disco', () async {
      final session = FamilySession();
      final disk = MemoryFileStore(
        writeDelay: const Duration(milliseconds: 40),
      );
      final keychain = MemorySecretStore()..values['k'] = 'v';
      final files = sessionFileStore(session, disk);
      final secrets =
          sessionSecretStore(session, keychain) as ErasableSecretStore;
      final written = files.writeAtomic('a', Uint8List(1));
      final closed = session.close();
      final refused = throwsA(isA<FamilySessionClosedException>());
      await expectLater(files.writeAtomic('b', Uint8List(1)), refused);
      await expectLater(files.delete('a'), refused);
      await expectLater(files.read('a'), refused);
      await expectLater((files as ListableFileStore).listNames(), refused);
      await expectLater(secrets.read('k'), refused);
      await expectLater(secrets.write('k', 'w'), refused);
      await expectLater(secrets.delete('k'), refused);
      await expectLater(secrets.eraseAllSecrets(), refused);
      expect(disk.files, isEmpty);
      await closed;
      expect(disk.files.keys, ['a']);
      await written;
      expect(keychain.values, {'k': 'v'});
    });
  });
}
