// Los sondeos del emparejamiento en el móvil (1.0.2): con la pantalla abierta
// preguntan a 1-2 s (aquí, con tiempos cortos) y se paran en el acto al
// cancelar, al volver a empezar y al cerrar.
import 'dart:async';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/prefs/shared_preferences_provider.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/web_device/application/web_pairing_guest.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/sync/application/pairing_v2_controller.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/data/sync_config.dart';
import 'package:regalos/features/sync/data/sync_transport_common.dart';
import 'package:regalos/features/sync/data/sync_transport_v2.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_sync_server.dart';
import '../helpers/host_person.dart';
import '../helpers/fake_worker_v2.dart';
import '../helpers/memory_stores.dart';
import '../helpers/pump_app.dart';
import 'sync_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const firstInvite = 'AAAAAAAAAAAAAAAAAAAAAA';
  const secondInvite = 'BBBBBBBBBBBBBBBBBBBBBA';

  late FakeSyncServer v1;
  late FakeWorkerV2 worker;
  final requests = <String>[];

  /// If set, the next `/result` request waits for it.
  Completer<void>? holdResult;
  SyncResponse Function()? offerResponse;

  setUp(() {
    v1 = FakeSyncServer();
    worker = FakeWorkerV2();
    requests.clear();
    holdResult = null;
    offerResponse = null;
  });

  SyncV2Transport counting() => SyncV2Client(
    base: Uri.parse('https://sync.test'),
    sendRequest: (method, uri, {body, headers = const {}}) async {
      requests.add('$method ${uri.path}');
      if (method == 'GET' && uri.path.endsWith('/offer')) {
        final response = offerResponse;
        if (response != null) return response();
      }
      final hold = holdResult;
      if (hold != null && uri.path.endsWith('/result')) {
        holdResult = null;
        await hold.future;
      }
      return worker.send(method, uri, body: body, headers: headers);
    },
  );

  // Without automatic polls: each step is driven by the test.
  const manual = SyncTiming(
    debounce: Duration(days: 1),
    invitePoll: Duration(days: 1),
    inviteHostPoll: Duration(days: 1),
  );

  Future<FakePhone> phone({SyncTiming timing = kFastTiming}) async {
    final p = FakePhone(
      prefs: await mockPrefs(),
      syncHost: null,
      extraOverrides: [
        syncHostProvider.overrideWithValue(kTestHost),
        invitationOriginProvider.overrideWithValue(''),
        syncTransportProvider.overrideWithValue(v1.connect()),
        syncV2TransportProvider.overrideWithValue(counting()),
        syncTimingProvider.overrideWithValue(timing),
      ],
    );
    addTearDown(p.dispose);
    p.container.read(syncControllerProvider);
    p.container.read(sharedPreferencesProvider);
    await p.container.read(familyControllerProvider.future);
    return p;
  }

  Future<FakePhone> owner({SyncTiming timing = kFastTiming}) async {
    final a = await phone(timing: timing);
    final fam = a.container.read(familyControllerProvider.notifier);
    await fam.createFamily(deviceName: 'Aritz');
    await fam.upsertRecipient(
      const Recipient(id: 'nora', name: 'Nora', colorIndex: 1, archived: false),
    );
    await hostWithPerson(a);
    await acceptRg4PrivacyNotice(a);
    return a;
  }

  int invitePolls(String inviteId) =>
      requests.where((r) => r.endsWith('/invites/$inviteId')).length;

  FakePhone offerPhone(SharedPreferences prefs) {
    final p = FakePhone(
      prefs: prefs,
      extraOverrides: [
        syncV2TransportProvider.overrideWithValue(counting()),
        syncTimingProvider.overrideWithValue(manual),
      ],
    );
    addTearDown(p.dispose);
    return p;
  }

  test(
    'an offer pause applies to another link and survives reopening the app',
    () async {
      final prefs = await mockPrefs();
      final offers = <String>[];
      offerResponse = () {
        offers.add(requests.last);
        return offers.length == 1
            ? SyncResponse(429, {'retry-after': '40'}, Uint8List(0))
            : SyncResponse(
                404,
                const {},
                Uint8List.fromList('{"error":"not_found"}'.codeUnits),
              );
      };

      fakeAsync((time) {
        final p = offerPhone(prefs);
        final deadline = clock.now().add(const Duration(seconds: 40));
        PairingV2GuestController guest() =>
            p.container.read(pairingV2GuestProvider.notifier);
        PairingV2GuestState state() => p.container.read(pairingV2GuestProvider);

        unawaited(guest().begin(firstInvite));
        time.flushMicrotasks();
        expect(state().phase, PairingV2GuestPhase.opening);
        expect(state().retryAt, deadline);
        expect(guest().polling, isTrue);

        time.elapse(const Duration(seconds: 10));
        unawaited(guest().begin(secondInvite));
        time.flushMicrotasks();
        expect(offers, ['GET /v2/invites/$firstInvite/offer']);
        expect(state().retryAt, deadline);

        p.restart();
        unawaited(guest().begin(secondInvite));
        time.flushMicrotasks();
        expect(
          state().retryAt?.millisecondsSinceEpoch,
          deadline.millisecondsSinceEpoch,
        );
        time.elapse(const Duration(milliseconds: 29999));
        expect(offers, hasLength(1));
        time.elapse(const Duration(milliseconds: 1));
        expect(offers, [
          'GET /v2/invites/$firstInvite/offer',
          'GET /v2/invites/$secondInvite/offer',
        ]);
        expect(state().retryAt, isNull);
        expect(state().phase, PairingV2GuestPhase.gone);
      }, initialTime: DateTime.utc(2026, 12, 27));
    },
  );

  test('an offer without Retry-After backs off and can be cancelled', () async {
    final prefs = await mockPrefs();
    offerResponse = () => SyncResponse(429, const {}, Uint8List(0));
    fakeAsync((time) {
      final p = offerPhone(prefs);
      final guest = p.container.read(pairingV2GuestProvider.notifier);
      PairingV2GuestState state() => p.container.read(pairingV2GuestProvider);
      int offers() => requests.where((r) => r.endsWith('/offer')).length;
      unawaited(guest.begin(firstInvite));
      time.flushMicrotasks();
      expect(state().phase, PairingV2GuestPhase.opening);
      expect(state().retryAt, isNotNull);
      final firstDelay = state().retryAt!.difference(clock.now());
      expect(firstDelay.inMilliseconds, inInclusiveRange(2000, 2500));
      time.elapse(firstDelay);
      expect(offers(), 2);
      final secondDelay = state().retryAt!.difference(clock.now());
      expect(secondDelay.inMilliseconds, inInclusiveRange(4000, 5000));

      guest.cancel();
      expect(state().phase, PairingV2GuestPhase.cancelled);
      expect(state().retryAt, isNull);
      expect(guest.polling, isFalse);
      time.elapse(const Duration(seconds: 60));
      expect(offers(), 2);
    });
  });

  test(
    'guest withdrawal takes the phone from the code screen to cancelled',
    () async {
      final a = await owner();
      final guest = await WebPairingGuest.create(transport: counting());
      await hostWithPerson(a);
      final host = a.container.read(pairingV2HostProvider.notifier);
      await host.startWeb(
        guest.qr.url(origin: 'https://web.gifthuddle.app'),
        guestPerson: 'nora',
      );
      await guest.poll();
      await eventually(
        () =>
            a.container.read(pairingV2HostProvider).phase ==
            PairingV2HostPhase.compare,
        reason: 'phone shows the code',
      );
      guest.cancel();
      await eventually(
        () =>
            a.container.read(pairingV2HostProvider).phase ==
            PairingV2HostPhase.cancelled,
        reason: 'withdrawal ends the code comparison without approval',
      );
      expect(host.polling, isFalse);
      await host.confirm();
      expect(
        a.container.read(pairingV2HostProvider).phase,
        PairingV2HostPhase.cancelled,
      );
    },
  );

  test('the host polls by itself while waiting and stops on cancel, restart '
      'and close', () async {
    final a = await owner();
    await hostWithPerson(a);
    final host = a.container.read(pairingV2HostProvider.notifier);
    await host.start(guestPerson: kGuestGiver);
    expect(
      a.container.read(pairingV2HostProvider).phase,
      PairingV2HostPhase.waiting,
    );
    final link = a.container.read(pairingV2HostProvider).link!;
    final first = link.substring(link.indexOf('#') + 1);
    await eventually(() => invitePolls(first) >= 3, reason: 'polls');
    await eventually(() => host.polling, reason: 'a poll is scheduled');

    await host.cancel();
    expect(host.polling, isFalse);
    final local = await a.container.read(familyControllerProvider.future);
    expect(local.identity?.selfRecipientId, 'aritz');
    final afterCancel = invitePolls(first);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(invitePolls(first), afterCancel, reason: 'no poll after cancel');

    await acceptRg4PrivacyNotice(a);
    await host.start(guestPerson: kGuestGiver);
    final again = a.container.read(pairingV2HostProvider).link!;
    final second = again.substring(again.indexOf('#') + 1);
    await eventually(() => invitePolls(second) >= 1, reason: 'polls again');
    // Starting over stops the old run: only the new invitation is polled.
    final old = invitePolls(first);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(invitePolls(first), old);

    a.container.dispose();
    final closed = requests.length;
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(requests.length, closed, reason: 'no poll after close');
  });

  test(
    'the guest polls for the code at the fast rate and stops on cancel',
    () async {
      final a = await owner();
      final b = await phone();
      await hostWithPerson(a);
      final host = a.container.read(pairingV2HostProvider.notifier);
      await host.start(guestPerson: kGuestGiver);
      final link = a.container.read(pairingV2HostProvider).link!;
      final id2 = link.substring(link.indexOf('#') + 1);
      final guest = b.container.read(pairingV2GuestProvider.notifier);
      await guest.begin(id2);
      await eventually(() => guest.polling, reason: 'a poll is scheduled');
      await eventually(
        () =>
            b.container.read(pairingV2GuestProvider).phase ==
            PairingV2GuestPhase.compare,
        reason: 'the code arrives without waiting 4 s',
        timeout: const Duration(seconds: 3),
      );
      guest.confirmCode();
      await eventually(() => guest.polling, reason: 'a poll is scheduled');
      guest.cancel();
      expect(guest.polling, isFalse);
      final results = requests.where((r) => r.endsWith('/result')).length;
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(requests.where((r) => r.endsWith('/result')).length, results);
    },
  );

  test('item 2: a late answer to an old attempt does not stop or reset the '
      'polls of the new one', () async {
    final a = await owner(timing: manual);
    final c = await owner(timing: manual);
    final b = await phone(timing: manual);
    String inviteOf(FakePhone host) {
      final link = host.container.read(pairingV2HostProvider).link!;
      return link.substring(link.indexOf('#') + 1);
    }

    await hostWithPerson(a);
    await a.container
        .read(pairingV2HostProvider.notifier)
        .start(guestPerson: kGuestGiver);
    final guest = b.container.read(pairingV2GuestProvider.notifier);
    await guest.begin(inviteOf(a));
    await guest.choosePerson(null);
    // Attempt A asks for the code and its answer is held back.
    final hold = holdResult = Completer<void>();
    final stale = guest.pollNow();
    await Future<void>.delayed(Duration.zero);
    guest.cancel();
    // Attempt B, with another family's invitation.
    await hostWithPerson(c);
    await c.container
        .read(pairingV2HostProvider.notifier)
        .start(guestPerson: kGuestGiver);
    await guest.begin(inviteOf(c));
    await guest.choosePerson(null);
    expect(guest.polling, isTrue);
    expect(
      b.container.read(pairingV2GuestProvider).phase,
      PairingV2GuestPhase.waitingCode,
    );
    // A's answer arrives now (no code yet): it must not touch B.
    hold.complete();
    await stale;
    expect(guest.polling, isTrue, reason: "B's poll is still scheduled");
    expect(
      b.container.read(pairingV2GuestProvider).phase,
      PairingV2GuestPhase.waitingCode,
    );
    guest.cancel();
  });
}
