@Timeout(Duration(minutes: 2))
library;

import 'dart:io';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/prefs/shared_preferences_provider.dart';
import 'package:regalos/core/sync/access_policy.dart';
import 'package:regalos/core/sync/common_envelope_v4.dart';
import 'package:regalos/core/sync/device_registry.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/family_candidate.dart';
import 'package:regalos/core/sync/family_envelope.dart';
import 'package:regalos/core/sync/family_key_bundle.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/pairing_v2.dart' show SyncIdentityV2;
import 'package:regalos/core/sync/wish_plan.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/family_providers.dart';
import 'package:regalos/features/family/application/gift_search.dart';
import 'package:regalos/features/family/application/person_view_provider.dart';
import 'package:regalos/features/family/application/self_recipient_provider.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/sync/application/common_v2.dart' show CommonKeyState;
import 'package:regalos/features/sync/application/family_device_actions.dart';
import 'package:regalos/features/sync/application/family_device_review.dart';
import 'package:regalos/features/sync/application/family_device_rows.dart';
import 'package:regalos/features/sync/application/pairing_v2_controller.dart';
import 'package:regalos/features/sync/application/surprise_migration.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/application/v2_health_provider.dart';
import 'package:regalos/features/sync/data/sync_config.dart';
import 'package:regalos/features/sync/domain/sync_status.dart';

import '../helpers/fake_sync_server.dart';
import '../helpers/fake_worker_v2.dart';
import '../helpers/host_person.dart';
import '../helpers/memory_stores.dart';
import '../helpers/pump_app.dart';
import 'fixtures/family_1010_migration.dart';
import 'fixtures/mobile_surprise_migration_harness.dart';
import 'protected_harness.dart';
import 'sync_harness.dart';
import 'v2_harness.dart' show MemoryV2Phone;
import 'v4_phone_harness.dart';

// ---------------------------------------------------------------------------
// Escáner léxico ligero para la prueba de guardia de `viewFor(rules: ...)`.
// ---------------------------------------------------------------------------

bool _isIdentChar(int codeUnit) =>
    (codeUnit >= 0x41 && codeUnit <= 0x5A) || // A-Z
    (codeUnit >= 0x61 && codeUnit <= 0x7A) || // a-z
    (codeUnit >= 0x30 && codeUnit <= 0x39) || // 0-9
    codeUnit == 0x5F || // _
    codeUnit == 0x24; // $

bool _isWhitespace(int codeUnit) =>
    codeUnit == 0x20 ||
    codeUnit == 0x09 ||
    codeUnit == 0x0A ||
    codeUnit == 0x0D;

final class _Cursor {
  _Cursor(this.source);

  final String source;
  int index = 0;
  int line = 1;

  bool get eof => index >= source.length;
  int peek([int offset = 0]) =>
      index + offset < source.length ? source.codeUnitAt(index + offset) : -1;

  int advance() {
    final c = source.codeUnitAt(index++);
    if (c == 0x0A) line++;
    return c;
  }

  bool startsWith(String text) => source.startsWith(text, index);

  void skipLineComment() {
    while (!eof && peek() != 0x0A) {
      advance();
    }
  }

  void skipBlockComment() {
    // Dart admite comentarios de bloque anidados /* /* ... */ */.
    var depth = 1;
    advance(); // /
    advance(); // *
    while (!eof && depth > 0) {
      if (startsWith('/*')) {
        depth++;
        advance();
        advance();
      } else if (startsWith('*/')) {
        depth--;
        advance();
        advance();
      } else {
        advance();
      }
    }
  }

  bool trySkipTrivia() {
    var skipped = false;
    while (!eof) {
      if (_isWhitespace(peek())) {
        advance();
        skipped = true;
      } else if (startsWith('//')) {
        skipLineComment();
        skipped = true;
      } else if (startsWith('/*')) {
        skipBlockComment();
        skipped = true;
      } else {
        break;
      }
    }
    return skipped;
  }

  bool trySkipString() {
    var raw = false;
    var quoteOffset = 0;
    if (peek() == 0x72 /* r */ &&
        (peek(1) == 0x27 || peek(1) == 0x22) &&
        (index == 0 || !_isIdentChar(source.codeUnitAt(index - 1)))) {
      raw = true;
      quoteOffset = 1;
    }
    final q = peek(quoteOffset);
    if (q != 0x27 && q != 0x22) return false;
    final quoteChar = String.fromCharCode(q);
    final triple =
        peek(quoteOffset + 1) == q && peek(quoteOffset + 2) == q;
    if (raw) advance();
    if (triple) {
      final delimiter = quoteChar * 3;
      advance();
      advance();
      advance();
      while (!eof) {
        if (!raw && peek() == 0x5C) {
          advance();
          if (!eof) advance();
        } else if (startsWith(delimiter)) {
          advance();
          advance();
          advance();
          break;
        } else {
          advance();
        }
      }
    } else {
      advance();
      while (!eof) {
        if (!raw && peek() == 0x5C) {
          advance();
          if (!eof) advance();
        } else if (peek() == q) {
          advance();
          break;
        } else {
          advance();
        }
      }
    }
    return true;
  }

  String readIdent() {
    final start = index;
    while (!eof && _isIdentChar(peek())) {
      advance();
    }
    return source.substring(start, index);
  }
}

List<({int line, bool hasRules})> _findViewForCalls(String source) {
  final calls = <({int line, bool hasRules})>[];
  final cursor = _Cursor(source);

  while (!cursor.eof) {
    if (cursor.trySkipTrivia() || cursor.trySkipString()) continue;
    if (_isIdentChar(cursor.peek())) {
      final callLine = cursor.line;
      final ident = cursor.readIdent();
      if (ident == 'viewFor') {
        final savedIndex = cursor.index;
        final savedLine = cursor.line;
        cursor.trySkipTrivia();
        if (!cursor.eof && cursor.peek() == 0x28 /* ( */) {
          cursor.advance(); // consume '('
          var parenDepth = 1;
          var braceDepth = 0;
          var bracketDepth = 0;
          var hasRules = false;
          while (!cursor.eof && parenDepth > 0) {
            if (cursor.trySkipTrivia() || cursor.trySkipString()) continue;
            final ch = cursor.peek();
            if (ch == 0x28 /* ( */) {
              parenDepth++;
              cursor.advance();
            } else if (ch == 0x29 /* ) */) {
              parenDepth--;
              cursor.advance();
            } else if (ch == 0x7B /* { */) {
              braceDepth++;
              cursor.advance();
            } else if (ch == 0x7D /* } */) {
              if (braceDepth > 0) braceDepth--;
              cursor.advance();
            } else if (ch == 0x5B /* [ */) {
              bracketDepth++;
              cursor.advance();
            } else if (ch == 0x5D /* ] */) {
              if (bracketDepth > 0) bracketDepth--;
              cursor.advance();
            } else if (_isIdentChar(ch)) {
              final argIdent = cursor.readIdent();
              if (parenDepth == 1 &&
                  braceDepth == 0 &&
                  bracketDepth == 0 &&
                  argIdent == 'rules') {
                final lookIndex = cursor.index;
                final lookLine = cursor.line;
                cursor.trySkipTrivia();
                if (!cursor.eof && cursor.peek() == 0x3A /* : */) {
                  hasRules = true;
                }
                cursor.index = lookIndex;
                cursor.line = lookLine;
              }
            } else {
              cursor.advance();
            }
          }
          calls.add((line: callLine, hasRules: hasRules));
        } else {
          cursor.index = savedIndex;
          cursor.line = savedLine;
        }
      }
    } else {
      cursor.advance();
    }
  }
  return calls;
}

bool _isExcludedFromViewForGuard(String relPosixPath) =>
    relPosixPath == 'core/sync/device_registry.dart' ||
    relPosixPath.startsWith('dev/') ||
    relPosixPath == 'surprise_migration.dart' ||
    relPosixPath.endsWith('/surprise_migration.dart') ||
    relPosixPath == 'legacy_surprise_sources.dart' ||
    relPosixPath.endsWith('/legacy_surprise_sources.dart');

Directory _resolveAppLibDir() {
  final direct = Directory('lib');
  if (direct.existsSync()) return direct;
  final nested = Directory('app/lib');
  if (nested.existsSync()) return nested;
  throw StateError(
    'No se encontró el directorio app/lib desde ${Directory.current.path}',
  );
}

String _relativePosixPath(Directory root, File file) {
  final rootPath = root.absolute.path.replaceAll('\\', '/');
  final filePath = file.absolute.path.replaceAll('\\', '/');
  final prefix = rootPath.endsWith('/') ? rootPath : '$rootPath/';
  return filePath.startsWith(prefix)
      ? filePath.substring(prefix.length)
      : filePath;
}

/// Worker de migración que resuelve el digest de la ficha de mayor `seq` de
/// cada dispositivo (un móvil que cambió de persona antes del corte tiene
/// varias fichas en el registro).
class _LatestRecordMigrationWorker extends MigrationTestWorker {
  @override
  String record(String writer) {
    final records = (registry['records'] as List)
        .map(DeviceRecord.fromJson)
        .where((r) => r.deviceId == writer)
        .toList()
      ..sort((a, b) => a.seq.compareTo(b.seq));
    return records.last.digest;
  }
}

/// Before Christmas: its gifts of 2026 belong to the next celebration.
Future<void> Function() _inNovember(Future<void> Function() body) =>
    () => withClock(Clock.fixed(DateTime(2026, 11, 25, 12)), body);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // -------------------------------------------------------------------------
  // Escenario 1 · Guardia de `viewFor(` con `rules:` explícito.
  // -------------------------------------------------------------------------
  group('Escenario 1 · Guardia de viewFor(rules:)', () {
    test('el escáner distingue llamadas válidas, omitidas, anidadas y comentarios', () {
      const sample = '''
// viewFor(me: 'x')
/* viewFor(me: 'y') /* nested viewFor(me: 'z') */ */
const text = 'viewFor(me: "literal")';
const raw = r"viewFor(me: 'raw')";
Future<void> f(dynamic reg) async {
  await reg.viewFor(
    me: 'a',
    rules: IdentityRules.common4,
  );
  await reg.viewFor(
    me: 'b',
    mySigningKey: key,
  );
  await reg.viewFor(
    me: helper(rules: IdentityRules.common4),
    extra: {'rules': 1},
  );
}
''';
      final found = _findViewForCalls(sample);
      expect(found, hasLength(3));
      expect(found[0].hasRules, isTrue);
      expect(found[1].hasRules, isFalse);
      expect(found[2].hasRules, isFalse);
    });

    test(
      'ninguna llamada a viewFor( en app/lib omite rules: salvo las exclusiones',
      () {
        final libDir = _resolveAppLibDir();
        final dartFiles = libDir
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => f.path.endsWith('.dart'))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));

        var scannedFiles = 0;
        var checkedCalls = 0;
        final violations = <String>[];

        for (final file in dartFiles) {
          final rel = _relativePosixPath(libDir, file);
          if (_isExcludedFromViewForGuard(rel)) continue;
          scannedFiles++;
          final source = file.readAsStringSync();
          if (!source.contains('viewFor')) continue;
          for (final call in _findViewForCalls(source)) {
            checkedCalls++;
            if (!call.hasRules) {
              violations.add('lib/$rel:${call.line}');
            }
          }
        }

        expect(
          scannedFiles,
          greaterThan(50),
          reason: 'la guardia debe recorrer todo app/lib',
        );
        expect(
          checkedCalls,
          greaterThan(20),
          reason: 'debe comprobar las llamadas reales a viewFor( de producción',
        );
        expect(
          violations,
          isEmpty,
          reason:
              'Llamadas a viewFor( sin parámetro rules: explícito:\n'
              '${violations.join('\n')}',
        );
      },
    );
  });

  // -------------------------------------------------------------------------
  // Ayudas de aplicación con FakeWorkerV2 (Escenarios 2 y 6).
  // -------------------------------------------------------------------------
  group('Escenarios 2 y 6 · Emparejamiento QR, revocación y primera elección RG 4', () {
    late FakeSyncServer v1;
    late FakeWorkerV2 worker;

    setUp(() {
      final previous = newFamiliesStartInCommonV4;
      newFamiliesStartInCommonV4 = true;
      addTearDown(() => newFamiliesStartInCommonV4 = previous);
      v1 = FakeSyncServer();
      worker = FakeWorkerV2();
    });

    Future<FakePhone> createPhone() async {
      final prefs = await mockPrefs();
      final p = FakePhone(
        prefs: prefs,
        syncHost: null,
        extraOverrides: [
          syncHostProvider.overrideWithValue(kTestHost),
          invitationOriginProvider.overrideWithValue(''),
          syncTransportProvider.overrideWithValue(v1.connect()),
          syncV2TransportProvider.overrideWithValue(worker.client()),
          syncTimingProvider.overrideWithValue(kFastTiming),
        ],
      );
      addTearDown(p.dispose);
      p.container.read(syncControllerProvider);
      p.container.read(sharedPreferencesProvider);
      return p;
    }

    FamilyController familyOf(FakePhone p) =>
        p.container.read(familyControllerProvider.notifier);

    SyncController syncOf(FakePhone p) =>
        p.container.read(syncControllerProvider.notifier);

    Future<FakePhone> createOwner() async {
      final owner = await createPhone();
      final fam = familyOf(owner);
      await owner.container.read(familyControllerProvider.future);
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
      return owner;
    }

    Future<void> connectByQr(
      FakePhone host,
      FakePhone guestPhone, {
      required String personId,
    }) async {
      await hostWithPerson(host);
      final h = host.container.read(pairingV2HostProvider.notifier);
      await h.start(guestPerson: personId);
      final link = host.container.read(pairingV2HostProvider).link!;
      final guest = guestPhone.container.read(pairingV2GuestProvider.notifier);
      await guest.begin(link.substring(link.indexOf('#') + 1));
      await eventually(
        () =>
            host.container.read(pairingV2HostProvider).phase ==
                PairingV2HostPhase.compare &&
            guestPhone.container.read(pairingV2GuestProvider).phase ==
                PairingV2GuestPhase.compare,
        reason: 'anfitrión e invitado enseñan el código de comparación',
      );
      await h.confirm();
      await h.confirmPerson();
      guest.confirmCode();
      await eventually(
        () =>
            guestPhone.container.read(pairingV2GuestProvider).phase ==
            PairingV2GuestPhase.done,
        reason: 'el invitado termina de entrar por QR',
      );
      h.dismiss();
    }

    Future<String> selfDeviceId(FakePhone p) async =>
        (await p.container.read(familyDeviceRowsProvider.future))!
            .firstWhere((r) => r.isSelf)
            .deviceId;

    Future<List<String>> activeDeviceIds(FakePhone p) async => [
      for (final r in (await p.container.read(familyDeviceRowsProvider.future))!)
        r.deviceId,
    ];

    Future<void> expectNoPauseOrReview(FakePhone p) async {
      final health = await p.container.read(v2HealthProvider.future);
      expect(health.commonPendingWriter, isNull);
      expect(health.pendingSelfPerson, isNull);
      expect(health.pausedFromPerson, isNull);
      expect(health.pausedToPerson, isNull);
      expect(health.commonBlocked, isFalse);
      expect(
        (await p.container.read(deviceReviewProvider.future)).isEmpty,
        isTrue,
      );
    }

    // -----------------------------------------------------------------------
    // Escenario 2 · RG 4: ficha nueva con otra persona sigue miembro;
    // un revocado no.
    // -----------------------------------------------------------------------
    test(
      'Escenario 2 · en RG 4 un móvil admitido por QR que publica otra persona '
      'sigue miembro tras sincronizar; uno revocado no',
      () async {
        final host = await createOwner();
        final guest = await createPhone();
        final observer = await createPhone();
        await guest.container.read(familyControllerProvider.future);
        await observer.container.read(familyControllerProvider.future);

        await acceptRg4PrivacyNotice(host);
        await connectByQr(host, guest, personId: 'nora');
        await acceptRg4PrivacyNotice(guest);
        await syncOf(guest).syncNow();
        await syncOf(host).syncNow();

        await connectByQr(host, observer, personId: 'leo');
        await acceptRg4PrivacyNotice(observer);
        for (final p in [observer, host, guest, observer]) {
          await syncOf(p).syncNow();
        }

        final syncId = (await host.container
            .read(familyStoreProvider)
            .readSyncV2())!.syncId;
        expect(worker.minCommonFormatOf(syncId), kCommonEnvelopeV4Version);
        for (final p in [host, guest, observer]) {
          expect(p.container.read(syncControllerProvider).phase, SyncPhase.synced);
        }

        final guestId = await selfDeviceId(guest);
        expect(await activeDeviceIds(host), contains(guestId));
        expect(await activeDeviceIds(observer), contains(guestId));

        // El móvil admitido por QR (Nora) publica una ficha nueva (seq 2) con
        // otra persona (Leo), sin segundo aval.
        final guestStore = guest.container.read(familyStoreProvider);
        final guestFamily = await guest.container.read(
          familyControllerProvider.future,
        );
        final guestSnap = (await guestStore.readVerifiedRegistry(
          guestFamily.doc,
        ))!;
        expect(guestSnap.view.rules, IdentityRules.common4);
        final changed = await changePerson(
          registry: guestSnap.registry,
          view: guestSnap.view,
          myKeys: guestSnap.keys,
          personId: 'leo',
        );
        expect(changed.rotates, isFalse);
        expect(changed.orphans, isEmpty);
        final newRecordDigest = changed.registry.records
            .singleWhere((r) => r.deviceId == guestId && r.seq == 2)
            .digest;
        await guestStore.saveRegistry(changed.registry);
        guest.container.invalidate(localRegistryReadProvider);
        await guest.container.read(personViewProvider.future);

        // Además escribe un regalo tras el cambio para confirmar sincronización
        // viva sin pausa.
        expect(
          await familyOf(guest).upsertGift(
            const Gift(
              id: 'after-change-gift',
              recipientId: 'aritz',
              title: 'Lámpara',
              status: GiftStatus.idea,
              rawStatus: 'idea',
              surprise: false,
              year: 2026,
            ),
          ),
          isTrue,
        );

        await syncOf(guest).syncNow();
        await syncOf(host).syncNow();
        await syncOf(observer).syncNow();

        // Para anfitrión y observador, sigue siendo miembro con la nueva persona
        // sin aval al nuevo digest ni revisión pendiente.
        for (final peer in [host, observer]) {
          final peerFamily = await peer.container.read(
            familyControllerProvider.future,
          );
          final peerStore = peer.container.read(familyStoreProvider);
          final peerSnap = (await peerStore.readVerifiedRegistry(
            peerFamily.doc,
          ))!;
          expect(peerSnap.view.rules, IdentityRules.common4);
          final member = peerSnap.view.member(guestId);
          expect(member, isNotNull);
          expect(member!.personId, 'leo');
          expect(member.recordDigest, newRecordDigest);
          expect(peerSnap.view.pending, isEmpty);
          expect(
            peerSnap.registry.vouches.map((v) => v.recordDigest),
            isNot(contains(newRecordDigest)),
          );
          expect(
            peerFamily.doc.record(
              Collections.surprises,
              'after-change-gift',
            )?['title'],
            'Lámpara',
          );
          final row = (await peer.container.read(
            familyDeviceRowsProvider.future,
          ))!.singleWhere((r) => r.deviceId == guestId);
          expect(row.personId, 'leo');
          await expectNoPauseOrReview(peer);
        }

        // Ahora el anfitrión revoca a ese móvil: tras sincronizar deja de ser
        // miembro tanto en el anfitrión como en el otro móvil y en el Worker.
        await host.container.read(familyDeviceActionsProvider).remove(guestId);
        await syncOf(observer).syncNow();

        expect(worker.devicesOf(syncId)[guestId], isTrue);
        for (final peer in [host, observer]) {
          final view = (await peer.container.read(
            localRegistryViewProvider.future,
          ))!;
          expect(view.rules, IdentityRules.common4);
          expect(view.member(guestId), isNull);
          expect(view.revoked, contains(guestId));
          expect(await activeDeviceIds(peer), isNot(contains(guestId)));
        }

        // Incluso si el móvil revocado firma una ficha posterior (seq 3), la
        // vista RG 4 sigue excluyéndolo.
        final forgedNext = await DeviceRecord.create(
          keys: guestSnap.keys,
          listId: guestFamily.doc.listId,
          deviceId: guestId,
          personId: 'aritz',
          seq: 3,
        );
        final observerStore = observer.container.read(familyStoreProvider);
        final observerFamily = await observer.container.read(
          familyControllerProvider.future,
        );
        final observerSnap = (await observerStore.readVerifiedRegistry(
          observerFamily.doc,
        ))!;
        final withSeq3 = await observerSnap.registry.withRecord(forgedNext);
        final afterSeq3 = await withSeq3.viewFor(
          me: observerSnap.view.me,
          mySigningKey: observerSnap.keys.publicKeys.signing,
          livePeople: livePeopleOf(observerFamily.doc),
          rules: IdentityRules.common4,
        );
        expect(afterSeq3.member(guestId), isNull);
        expect(afterSeq3.revoked, contains(guestId));
      },
    );

    // -----------------------------------------------------------------------
    // Escenario 6 · Primera elección RG 4 («Nadie» -> persona) persiste tras
    // reiniciar y un segundo cambio lanza SelfPersonFixedException.
    // -----------------------------------------------------------------------
    test(
      'Escenario 6a · en familia RG 4 emparejada, la primera elección desde '
      'Nadie persiste tras reiniciar y un segundo cambio lanza SelfPersonFixedException',
      () async {
        final host = await createOwner();
        final guest = await createPhone();
        await guest.container.read(familyControllerProvider.future);

        await acceptRg4PrivacyNotice(host);
        await connectByQr(host, guest, personId: 'nora');
        await acceptRg4PrivacyNotice(guest);
        await syncOf(guest).syncNow();
        await syncOf(host).syncNow();

        final guestId = await selfDeviceId(guest);
        // Simula un móvil admitido que llegó a RG 4 en «Nadie» (sin persona).
        final guestStore = guest.container.read(familyStoreProvider);
        final guestFamily = await guest.container.read(
          familyControllerProvider.future,
        );
        final snap = (await guestStore.readVerifiedRegistry(guestFamily.doc))!;
        final unassigned = await changePerson(
          registry: snap.registry,
          view: snap.view,
          myKeys: snap.keys,
          personId: null,
        );
        await guestStore.saveRegistry(unassigned.registry);
        await guestStore.saveIdentity(
          guestFamily.identity!.withSelfRecipient(null),
        );
        // Reinicio limpio para arrancar exactamente en «Nadie».
        guest.restart();
        guest.container.read(syncControllerProvider);
        guest.container.read(sharedPreferencesProvider);
        final beforeChoice = await guest.container.read(
          familyControllerProvider.future,
        );
        await guest.container.read(personViewProvider.future);
        expect(beforeChoice.identity!.selfRecipientId, isNull);
        final selBefore = await guest.container.read(
          selfPersonSelectionProvider.future,
        );
        expect(selBefore.canChoose, isTrue);
        expect(selBefore.fixed, isFalse);
        expect(guest.container.read(canChooseSelfPersonProvider), isTrue);
        expect(guest.container.read(selfPersonFixedProvider), isFalse);

        // Primera elección: «Nadie» -> Leo.
        expect(
          await familyOf(guest).changeSelfPerson('leo'),
          ChangeSelfPersonResult.accepted,
        );
        await eventually(() async {
          final hostView = await host.container.read(
            localRegistryViewProvider.future,
          );
          return hostView?.member(guestId)?.personId == 'leo';
        }, reason: 'el anfitrión recibe la primera elección de Leo');

        // Reinicio tras la primera elección: debe persistir y quedar fijada.
        guest.restart();
        guest.container.read(syncControllerProvider);
        guest.container.read(sharedPreferencesProvider);
        final afterRestart = await guest.container.read(
          familyControllerProvider.future,
        );
        await guest.container.read(personViewProvider.future);
        final selAfter = await guest.container.read(
          selfPersonSelectionProvider.future,
        );
        expect(afterRestart.identity!.selfRecipientId, 'leo');
        expect(
          await guest.container.read(familyStoreProvider).readSelfRecipient(),
          'leo',
        );
        expect(guest.container.read(selfRecipientIdProvider), 'leo');
        expect(selAfter.canChoose, isFalse);
        expect(selAfter.fixed, isTrue);
        expect(guest.container.read(canChooseSelfPersonProvider), isFalse);
        expect(guest.container.read(selfPersonFixedProvider), isTrue);

        final restartedView = (await guest.container.read(
          localRegistryViewProvider.future,
        ))!;
        expect(restartedView.rules, IdentityRules.common4);
        expect(restartedView.selfApproved, isTrue);
        expect(restartedView.myPerson, 'leo');

        // Repetir la misma elección es idempotente; cualquier cambio distinto o
        // vaciado lanza SelfPersonFixedException.
        expect(
          await familyOf(guest).changeSelfPerson('leo'),
          ChangeSelfPersonResult.unchanged,
        );
        await expectLater(
          familyOf(guest).changeSelfPerson('nora'),
          throwsA(isA<SelfPersonFixedException>()),
        );
        await expectLater(
          familyOf(guest).changeSelfPerson(null),
          throwsA(isA<SelfPersonFixedException>()),
        );
        await expectLater(
          familyOf(guest).createSelfPerson('Aritz'),
          throwsA(isA<SelfPersonFixedException>()),
        );
      },
    );

    test(
      'Escenario 6b · en familia local RG 4, primera elección desde Nadie '
      'persiste tras reiniciar y un segundo cambio lanza SelfPersonFixedException',
      () async {
        final local = FakePhone(prefs: await mockPrefs());
        addTearDown(local.dispose);
        final fam = local.container.read(familyControllerProvider.notifier);
        await local.container.read(familyControllerProvider.future);
        await fam.createFamily(deviceName: 'Nora');
        await fam.upsertRecipient(
          const Recipient(
            id: 'nora',
            name: 'Nora',
            colorIndex: 0,
            archived: false,
          ),
        );
        await fam.upsertRecipient(
          const Recipient(
            id: 'leo',
            name: 'Leo',
            colorIndex: 1,
            archived: false,
          ),
        );
        expect(
          (await local.container.read(familyControllerProvider.future))
              .identity!
              .selfRecipientId,
          isNull,
        );
        expect(
          (await local.container.read(selfPersonSelectionProvider.future))
              .canChoose,
          isTrue,
        );

        expect(
          await fam.changeSelfPerson('nora'),
          ChangeSelfPersonResult.accepted,
        );

        local.restart();
        final reloaded = await local.container.read(
          familyControllerProvider.future,
        );
        final sel = await local.container.read(
          selfPersonSelectionProvider.future,
        );
        expect(reloaded.identity!.selfRecipientId, 'nora');
        expect(sel.canChoose, isFalse);
        expect(sel.fixed, isTrue);

        final famAfter = local.container.read(familyControllerProvider.notifier);
        expect((await famAfter.currentPersonView())?.personId, 'nora');
        expect(
          await famAfter.changeSelfPerson('nora'),
          ChangeSelfPersonResult.unchanged,
        );
        await expectLater(
          famAfter.changeSelfPerson('leo'),
          throwsA(isA<SelfPersonFixedException>()),
        );
        await expectLater(
          famAfter.changeSelfPerson(null),
          throwsA(isA<SelfPersonFixedException>()),
        );
        await expectLater(
          famAfter.createSelfPerson('Aritz'),
          throwsA(isA<SelfPersonFixedException>()),
        );
      },
    );
  });

  // -------------------------------------------------------------------------
  // Escenario 3 · Móvil que pasó de Nora a Leo: no ve regalos ordinarios,
  // sorpresas ni planes de ninguna de las dos personas (lista, búsqueda,
  // Reparto y presupuesto).
  // -------------------------------------------------------------------------
  group('Escenario 3 · Historial Nora -> Leo en lista, búsqueda, Reparto y presupuesto', () {
    test(
      'oculta regalos ordinarios, sorpresas y planes de Nora y Leo en todos '
      'los providers, también tras reiniciar',
      _inNovember(() async {
        final family = await Family.create();
        final familyKey = await FamilyKey.generate();
        var doc = v4BaseDoc();
        final clock = HlcClock(node: family.aritz.id, last: doc.maxStamp);

        // Ocasión activa para verificar Reparto filtrado y presupuesto.
        doc = doc.set(clock, Collections.occasions, 'seed-santa', {
          'kind': 'santa',
          'name': 'Papá Noel',
          'month': 12,
          'day': 25,
          'recurring': true,
          'archived': false,
        });

        // Política explícita hideOwnGifts: false para Nora (no debe desocultar
        // a una persona histórica) y hideOwnGifts: true para Leo.
        doc = writePublishedPolicy(
          doc,
          clock,
          'nora',
          const PolicyState(hideOwnGifts: false, rev: 1),
        );
        doc = writePublishedPolicy(
          doc,
          clock,
          'leo',
          const PolicyState(hideOwnGifts: true, rev: 1),
        );

        Map<String, Object?> ordinaryGift(
          String recipient,
          String title, {
          required int plannedCents,
          required int actualCents,
        }) => {
          ...giftFields(recipient, title, plannedCents: plannedCents),
          'occasionId': 'seed-santa',
          'status': 'bought',
          'actualCents': actualCents,
          'surprise': false,
        };

        Map<String, Object?> surpriseGift(
          String recipient,
          String title, {
          required int plannedCents,
        }) => {
          ...giftFields(recipient, title, plannedCents: plannedCents),
          'occasionId': 'seed-santa',
          'status': 'idea',
          'surprise': true,
        };

        // Control (Aritz): ordinario + sorpresa + deseo con plan -> visibles.
        doc = doc
            .set(
              clock,
              Collections.gifts,
              'ord-aritz',
              ordinaryGift(
                'aritz',
                'Ajedrez Aritz',
                plannedCents: 2000,
                actualCents: 1500,
              ),
            )
            .set(
              clock,
              Collections.surprises,
              'surp-aritz',
              surpriseGift('aritz', 'Telescopio Aritz', plannedCents: 3000),
            )
            .set(clock, Collections.wishes, 'wish-aritz', {
              'recipientId': 'aritz',
              'authorPersonId': 'aritz',
              'title': 'Brújula Aritz',
              'suggested': false,
              'year': 2026,
              'occasionId': 'seed-santa',
            })
            .set(clock, Collections.wishPlans, 'plan-aritz', {
              'recipientId': 'aritz',
              'sourceWishId': 'wish-aritz',
              'claimantPersonId': 'leo',
              'title': 'Brújula Aritz',
              'giverId': 'nosotros',
              'status': 'decided',
              'plannedCents': 4000,
              'store': 'Tienda Aritz',
              'giverNote': 'Nota Aritz',
            });

        // Nora (persona histórica): ordinario + sorpresa + plan -> ocultos.
        doc = doc
            .set(
              clock,
              Collections.gifts,
              'ord-nora',
              ordinaryGift(
                'nora',
                'Bufanda Nora',
                plannedCents: 1100,
                actualCents: 1100,
              ),
            )
            .set(
              clock,
              Collections.surprises,
              'surp-nora',
              surpriseGift('nora', 'Reloj Nora', plannedCents: 1300),
            )
            .set(clock, Collections.wishes, 'wish-nora', {
              'recipientId': 'nora',
              'authorPersonId': 'nora',
              'title': 'Acuarelas Nora',
              'suggested': false,
              'year': 2026,
              'occasionId': 'seed-santa',
            })
            .set(clock, Collections.wishPlans, 'plan-nora', {
              'recipientId': 'nora',
              'sourceWishId': 'wish-nora',
              'claimantPersonId': 'aritz',
              'title': 'Acuarelas Nora',
              'giverId': 'nosotros',
              'status': 'decided',
              'plannedCents': 1700,
              'store': 'Papelería secreta Nora',
              'giverNote': 'Nota secreta Nora',
            });

        // Leo (persona actual tras el cambio): ordinario + sorpresa + plan -> ocultos.
        doc = doc
            .set(
              clock,
              Collections.gifts,
              'ord-leo',
              ordinaryGift(
                'leo',
                'Patinete Leo',
                plannedCents: 1900,
                actualCents: 1900,
              ),
            )
            .set(
              clock,
              Collections.surprises,
              'surp-leo',
              surpriseGift('leo', 'Cometa Leo', plannedCents: 2300),
            )
            .set(clock, Collections.wishes, 'wish-leo', {
              'recipientId': 'leo',
              'authorPersonId': 'leo',
              'title': 'Bicicleta Leo',
              'suggested': false,
              'year': 2026,
              'occasionId': 'seed-santa',
            })
            .set(clock, Collections.wishPlans, 'plan-leo', {
              'recipientId': 'leo',
              'sourceWishId': 'wish-leo',
              'claimantPersonId': 'aritz',
              'title': 'Bicicleta Leo',
              'giverId': 'nosotros',
              'status': 'decided',
              'plannedCents': 2900,
              'store': 'Taller secreto Leo',
              'giverNote': 'Nota secreta Leo',
            });

        final phone = await installV4Phone(
          family,
          family.nora,
          doc,
          familyKey,
          addTearDown,
        );

        // El móvil de Nora publica una ficha nueva pasando a Leo (RG 4).
        final snap = (await phone.store.readVerifiedRegistry(phone.common))!;
        final updated = await changePerson(
          registry: snap.registry,
          view: snap.view,
          myKeys: snap.keys,
          personId: 'leo',
        );
        await phone.store.saveRegistry(updated.registry);
        phone.container.invalidate(localRegistryReadProvider);

        Future<void> verifyAllSurfacesHidden(V4Phone p) async {
          final read = await p.container.read(personViewProvider.future);
          final pv = read.snapshot!.view;
          expect(pv.hasApprovedIdentity, isTrue);
          expect(pv.personId, 'leo');
          expect(pv.ownPeople, {'nora', 'leo'});
          expect(p.container.read(ownHiddenPeopleProvider), {'nora', 'leo'});
          expect(
            p.container.read(secretBlocksProvider).map((b) => b.personId).toSet(),
            {'nora', 'leo'},
          );

          const expectedVisibleIds = {'ord-aritz', 'surp-aritz', 'plan-aritz'};

          // 1. Lista y planes.
          expect(p.container.read(giftsForProvider('nora')), isEmpty);
          expect(p.container.read(giftsForProvider('leo')), isEmpty);
          expect(
            p.container.read(giftsForProvider('aritz')).map((g) => g.id).toSet(),
            expectedVisibleIds,
          );
          expect(
            p.container.read(personGiftCountsProvider('nora')),
            (total: 0, pending: 0),
          );
          expect(
            p.container.read(personGiftCountsProvider('leo')),
            (total: 0, pending: 0),
          );
          expect(
            p.container.read(personGiftCountsProvider('aritz')),
            (total: 3, pending: 2),
          );
          expect(
            p.container
                .read(familyFullViewProvider)
                .allGifts
                .map((g) => g.id)
                .toSet(),
            expectedVisibleIds,
          );
          expect(p.container.read(wishPlanRowsProvider('nora')), isEmpty);
          expect(p.container.read(wishPlanRowsProvider('leo')), isEmpty);
          expect(p.container.read(wishPlanStateRowsProvider('nora')), isEmpty);
          expect(p.container.read(wishPlanStateRowsProvider('leo')), isEmpty);
          expect(
            p.container
                .read(wishPlanStateRowsProvider('aritz'))
                .expand((row) => row.plans)
                .map((plan) => plan.planId),
            ['plan-aritz'],
          );
          // Los deseos visibles siguen siendo visibles, pero sin planes ni estado.
          for (final hidden in ['nora', 'leo']) {
            final entry = p.container.read(wishEntriesProvider(hidden)).single;
            expect(entry.actions.plans, isEmpty);
            expect(entry.actions.state, isNull);
            expect(entry.actions.canClaim, isFalse);
          }
          final aritzWishEntry = p.container
              .read(wishEntriesProvider('aritz'))
              .single;
          expect(
            aritzWishEntry.actions.plans.map((plan) => plan.planId),
            ['plan-aritz'],
          );
          expect(aritzWishEntry.actions.state, WishPlanState.claimed);

          // 2. Búsqueda (ni regalos ni campos privados de planes de Nora o Leo).
          for (final query in [
            'Bufanda',
            'Reloj',
            'Papelería secreta',
            'Nota secreta Nora',
            'Patinete',
            'Cometa',
            'Taller secreto',
            'Nota secreta Leo',
            'Nora',
            'Leo',
          ]) {
            expect(
              p.container.read(giftSearchProvider(query)),
              isEmpty,
              reason: 'la búsqueda de "$query" no debe devolver regalos ni planes',
            );
          }
          for (final secretQuery in [
            'Papelería secreta',
            'Nota secreta Nora',
            'Taller secreto',
            'Nota secreta Leo',
          ]) {
            expect(
              p.container.read(searchResultsProvider(secretQuery)).wishes,
              isEmpty,
              reason: 'datos privados del plan no deben casar en "$secretQuery"',
            );
          }
          expect(
            p.container
                .read(giftSearchProvider('Ajedrez'))
                .map((g) => g.id),
            ['ord-aritz'],
          );
          expect(
            p.container
                .read(giftSearchProvider('Telescopio'))
                .map((g) => g.id),
            ['surp-aritz'],
          );
          expect(
            p.container
                .read(giftSearchProvider('Tienda Aritz'))
                .map((g) => g.id),
            ['plan-aritz'],
          );

          // 3. Reparto (todas las ocasiones y ocasión concreta).
          expect(
            p.container
                .read(repartoFamilyViewProvider(null))
                .gifts
                .map((g) => g.id)
                .toSet(),
            expectedVisibleIds,
          );
          expect(
            p.container
                .read(repartoFamilyViewProvider('seed-santa'))
                .gifts
                .map((g) => g.id)
                .toSet(),
            expectedVisibleIds,
          );
          final grid = p.container.read(familyGridProvider);
          final santaGrid = p.container.read(
            familyGridForOccasionProvider('seed-santa'),
          );
          for (final g in [grid, santaGrid]) {
            expect(g.cell('nora', 'nosotros').giftCount, 0);
            expect(g.cell('nora', 'nosotros').plannedCents, 0);
            expect(g.cell('leo', 'nosotros').giftCount, 0);
            expect(g.cell('leo', 'nosotros').plannedCents, 0);
            expect(g.cell('aritz', 'nosotros').giftCount, 3);
          }

          // 4. Presupuesto.
          final budget = p.container.read(budgetProvider);
          expect(budget.ofRecipient('nora'), const BudgetTotals());
          expect(budget.ofRecipientAllGivers('nora'), const BudgetTotals());
          expect(budget.ofRecipient('leo'), const BudgetTotals());
          expect(budget.ofRecipientAllGivers('leo'), const BudgetTotals());
          expect(budget.ofRecipient('aritz').plannedCents, 2000 + 3000 + 4000);
          expect(budget.total.plannedCents, 2000 + 3000 + 4000);
          expect(budget.total.spentCents, 1500);
        }

        await verifyAllSurfacesHidden(phone);

        // Tras reiniciar el móvil, ambas identidades siguen ocultas en todas
        // las vistas.
        phone.phone.restart();
        await phone.container.read(familyControllerProvider.future);
        await phone.container.read(personViewProvider.future);
        await verifyAllSurfacesHidden(phone);
      }),
    );
  });

  // -------------------------------------------------------------------------
  // Escenario 5 · Familia RG 2 con móvil pendiente -> aval -> corte -> en RG 4
  // queda miembro con la persona de su última ficha, sin pausa.
  // -------------------------------------------------------------------------
  group('Escenario 5 · RG 2 pendiente -> aval -> corte -> RG 4 sin pausa', () {
    test(
      'un pendiente en RG 2 bloquea el corte hasta recibir aval, y tras cortar '
      'a RG 4 queda miembro con su última ficha sin pausa',
      () async {
        // Un checkpoint RG 2 completo para estos móviles, con un regalo
        // ordinario y una lápida que deben sobrevivir al corte.
        const syncId = Family1010Migration.syncId;
        final host = await Phone.create('aritz-phone', 'aritz', 1);
        final other = await Phone.create('leo-phone', 'leo', 2);
        final guest = await Phone.create('nora-phone', 'nora', 3);
        final mobilesRegistry = await registryOf([host, other, guest]);
        final hostView = await host.viewOf(mobilesRegistry);
        final familyKey = await FamilyKey.generate();
        final clock = HlcClock(node: host.id);
        final common = commonWithPeople(clock)
            .set(
              clock,
              Collections.gifts,
              'pre-cut-gift',
              giftFields('aritz', 'Libro'),
            )
            .delete(clock, Collections.gifts, 'deleted-gift');

        MigrationTestPhone mobile(Phone phone) => MigrationTestPhone.fromPhone(
          MemoryV2Phone.fromFixture(
            identity: SyncIdentityV2(
              listId: common.listId,
              syncId: syncId,
              deviceId: phone.id,
            ),
            keys: phone.keys,
            familyKey: familyKey,
            doc: common,
            reg: mobilesRegistry,
            person: phone.self,
          ),
        );

        final candidate = await FamilyCandidate.generate(
          hostView,
          keys: host.keys,
          syncId: syncId,
        );
        final packages = await FamilyKeyBundle.sealForAudience(
          sender: host.keys,
          view: hostView,
          syncId: syncId,
          candidate: candidate,
        );

        final worker = _LatestRecordMigrationWorker()
          ..version = 2
          ..floor = 2
          ..common = await sealFamilyEnvelope(
            doc: common,
            candidate: candidate,
            writer: hostView.self,
            revision: 1,
            signer: host.keys,
          )
          ..registry = mobilesRegistry.toJson()
          ..packages = packages.map((p) => p.toJson()).toList();
        final aritz = mobile(host);
        final leo = mobile(other);
        final nora = mobile(guest);
        await aritz.saveCommonKeys(
          CommonKeyState(
            keyring: FamilyKeyring.empty.withOwnCandidate(candidate),
          ),
        );
        final phones = [aritz, leo, nora];
        for (final p in phones) {
          worker.capabilities[p.identity.deviceId] = 2;
        }

        // Vuelta inicial en RG 2: todos quedan con suelo 2 y clave común RG 2.
        for (final p in phones) {
          await p.engine(worker).sync();
          expect(p.formatFloor, 2);
        }

        // En RG 2, el móvil de Nora cambia de persona a Leo -> queda pendiente.
        final pendingChange = await changePerson(
          registry: nora.reg,
          view: await nora.view(),
          myKeys: nora.keys,
          personId: 'leo',
        );
        nora.reg = pendingChange.registry;
        final noraPendingView = await nora.view();
        expect(noraPendingView.selfApproved, isFalse);
        expect(noraPendingView.myPerson, 'leo');
        final latestDigest = noraPendingView.self.recordDigest;

        await nora.engine(worker).sync();
        await aritz.engine(worker).sync();
        await leo.engine(worker).sync();

        final aritzLegacyView = await aritz.view();
        final pendingEntry = aritzLegacyView.pending.singleWhere(
          (d) => d.deviceId == nora.node,
        );
        expect(pendingEntry.recordDigest, latestDigest);
        expect(pendingEntry.personId, 'leo');

        // Aceptar la migración con un móvil pendiente no corta mientras falte
        // el aval (T0 §1).
        for (final p in phones) {
          await SurpriseMigration.accept(p);
        }
        for (var round = 0; round < 3; round++) {
          for (final p in phones) {
            await p.engine(worker).sync();
          }
        }
        expect(worker.floor, 2);
        expect(worker.cutWrites, 0);

        // Aval explícito en RG 2 mediante la acción de producción.
        await approveFamilyDevice(
          local: aritz,
          deviceId: nora.node,
          recordDigest: latestDigest,
        );
        await aritz.engine(worker).sync();
        await nora.engine(worker).sync();
        expect((await nora.view()).selfApproved, isTrue);

        // Convergencia hasta el corte a RG 4 por época.
        for (var round = 0; round < 12 && worker.floor < 4; round++) {
          for (final p in phones) {
            await p.engine(worker).sync();
            if (worker.floor == 4) break;
          }
        }
        expect(
          worker.floor,
          kCommonEnvelopeV4Version,
          reason: 'capabilities: ${worker.capabilities}, '
              'inventories: ${worker.inventories.keys.toList()}, '
              'requests: ${worker.requests.length}',
        );
        expect(worker.mode, CommonKeyMode.epoch.wireValue);
        expect(worker.cutWrites, 1);

        // Vuelta tras el corte en los tres móviles.
        Future<RegistryView> common4ViewOf(MigrationTestPhone p) =>
            p.reg.viewFor(
              me: p.node,
              mySigningKey: p.keys.publicKeys.signing,
              livePeople: livePeopleOf(p.doc),
              rules: IdentityRules.common4,
            );

        for (final p in phones) {
          await p.engine(worker).sync();
          expect(p.formatFloor, kCommonEnvelopeV4Version);
          expect(p.keyMode, CommonKeyMode.epoch);
          for (final id in ['pre-cut-gift', 'deleted-gift']) {
            expect(
              p.doc.record(Collections.gifts, id)?.fields,
              common.record(Collections.gifts, id)!.fields,
            );
          }

          final view = await common4ViewOf(p);
          final member = view.member(nora.node);
          expect(member, isNotNull);
          expect(member!.personId, 'leo');
          expect(member.recordDigest, latestDigest);
          expect(view.pending, isEmpty);

          final rawHealth = (await p.readState()).health;
          expect(rawHealth?.commonPendingWriter, isNull);
          expect(rawHealth?.pendingSelfPerson, isNull);
          expect(rawHealth?.pausedFromPerson, isNull);
          expect(rawHealth?.pausedToPerson, isNull);
          expect(rawHealth?.commonBlocked ?? false, isFalse);
          if (rawHealth != null) {
            final v4Health = rawHealth.forCommon4(
              revokedByRegistry: view.revokedByOthers,
              isKnownDevice: (id) => view.member(id) != null,
            );
            expect(v4Health.commonPendingWriter, isNull);
            expect(v4Health.pendingSelfPerson, isNull);
            expect(v4Health.pausedFromPerson, isNull);
            expect(v4Health.pausedToPerson, isNull);
            expect(v4Health.commonBlocked, isFalse);
          }
        }

        final noraV4 = await common4ViewOf(nora);
        expect(noraV4.selfApproved, isTrue);
        expect(noraV4.myPerson, 'leo');

        // Ya en RG 4, el aval manual de revisión queda deshabilitado.
        await expectLater(
          approveFamilyDevice(local: aritz, deviceId: nora.node),
          throwsA(isA<RegistryException>()),
        );

        // El móvil sincroniza con normalidad en RG 4 sin pausa.
        nora.addGift('post-cut-gift', 'aritz', 'Estuche');
        await nora.engine(worker).sync();
        final aritzAfter = await aritz.engine(worker).sync();
        expect(aritzAfter.remoteConfirmed, isTrue);
        expect(aritz.doc.record(Collections.gifts, 'post-cut-gift'), isNotNull);
      },
    );
  });
}
