import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/recovery.dart';
import 'package:regalos/core/sync/recovery_locator.dart';
import 'package:regalos/features/family/application/self_person_gate.dart';
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/data/recovery_store.dart';
import 'package:regalos/features/sync/application/recovery_providers.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/data/recovery_transport.dart';
import 'package:regalos/features/sync/data/sync_transport.dart';
import 'package:regalos/features/sync/data/sync_transport_v2.dart';

import '../helpers/groups_harness.dart';
import '../helpers/joining_harness.dart';
import '../helpers/phone_harness.dart';
import '../sync/sync_harness.dart' show eventually;

RecoveryApplication recovery(PhoneHarness phone) =>
    phone.family.read(recoveryApplicationProvider.notifier);

SyncController sync(PhoneHarness phone) =>
    phone.family.read(syncControllerProvider.notifier);

Future<RecoveryCode> prepareCode(PhoneHarness phone, String person) async {
  await phone.family.read(selfPersonGateActionsProvider).choose(person);
  await phone.connect();
  final app = recovery(phone);
  try {
    final display = await app.createCode();
    await app.confirmCreatedCode(display);
    await sync(phone).waitForCurrentSync();
    return RecoveryCode.fromQrText(display.qrText);
  } on RecoveryApplicationException catch (error) {
    fail('Could not prepare recovery: ${error.code}');
  }
}

Future<RecoveryResponse> lookup(GroupsWorker worker, RecoveryCode code) async {
  final locator = await deriveRecoveryLocator(code);
  return worker.recoveries.send(
    RecoveryRequest(
      'GET',
      '/v2/recoveries/${locator.recoveryId}',
      headers: {'X-Recovery-Cap': locator.readCap},
    ),
  );
}

class RecoveryRelay extends GroupsWorker {
  bool loseClaim = false;
  final claims = <RecoveryRequest>[];
  final receipts = <Object?>[];

  @override
  Future<RecoveryResponse> sendRecovery(RecoveryRequest request) async {
    final response = await super.sendRecovery(request);
    if (request.path.endsWith('/claim')) {
      claims.add(request);
      if (response.status == 200) {
        receipts.add(response.body);
        if (loseClaim) {
          loseClaim = false;
          offline = true;
          throw const SyncTransportException(
            SyncFailure.network,
            'lost response',
          );
        }
      }
    }
    return response;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  PhoneHarness phone(GroupsWorker worker) {
    final phone = PhoneHarness(familyOverrides: joiningOverrides(worker));
    addTearDown(phone.kill);
    return phone;
  }

  test('removing a group retires just its recovery', () async {
    final relay = GroupsWorker();
    final owner = phone(relay);
    await owner.firstGroup();
    final list = owner.opened.listId;
    final retained = await prepareCode(owner, 'Aritz');
    final other = await owner.addGroup('Primos', currentName: 'Casa');
    await owner.addPerson('Leo');
    final retired = await prepareCode(owner, 'Leo');
    final keptDoc = owner.bytes(where: (name) => name == 'family.doc');
    expect(keptDoc, isNotEmpty);
    expect((await lookup(relay, retained)).status, 200);
    expect((await lookup(relay, retired)).status, 200);

    await owner.actions.remove(other);
    await owner.quiet();
    expect(owner.opened.listId, list);
    expect(owner.people, {'Aritz'});
    expect(owner.bytes(where: (name) => name == 'family.doc'), keptDoc);
    expect((await lookup(relay, retired)).status, 404);
    expect((await lookup(relay, retained)).status, 200);

    final empty = phone(relay);
    await empty.start();
    try {
      await recovery(empty).restoreCode(retired);
    } on RecoveryApplicationException catch (error) {
      expect(error.code, 'not_found');
    }
    expect(empty.opened.hasFamily, isFalse);
    await recovery(empty).restoreCode(retained);
    expect(empty.opened.listId, list);
    expect(empty.people, {'Aritz'});
  });

  test('a lost claim response transfers one device in only one group', () async {
    final relay = RecoveryRelay();
    final owner = phone(relay);
    final partner = phone(relay);
    final claimant = phone(relay);
    await owner.firstGroup();
    final first = owner.openId;
    await owner.addPerson('Nora');
    final code = await prepareCode(owner, 'Aritz');
    final list = owner.opened.listId;
    final owned = (await owner.family.read(familyStoreProvider).readSyncV2())!;
    final keys = (await owner.family.read(deviceKeysStoreProvider).read())!;
    final previous = V2Auth(
      syncId: owned.syncId,
      deviceId: owned.deviceId,
      credential: keys.serviceCredential,
    );

    await partner.firstGroup();
    await partner.joinOpenGroup(owner, guestPerson: 'Nora');
    expect(partner.opened.listId, list);
    await sync(partner).waitForCurrentSync();

    final other = await owner.addGroup('Primos', currentName: 'Casa');
    expect(other, isNot(first));
    await owner.addPerson('Leo');
    final untouched = owner.opened.doc.toJson();
    await claimant.start();
    relay.loseClaim = true;
    await expectLater(
      recovery(claimant).restoreCode(code),
      throwsA(
        isA<RecoveryApplicationException>().having(
          (error) => error.retryable,
          'retryable',
          isTrue,
        ),
      ),
    );
    expect(relay.receipts, hasLength(1));
    expect(
      await claimant.family.read(recoveryStoreProvider).readRestore(),
      isNotNull,
    );
    final claimedRevision = (relay.receipts.single as Map)['revision'];
    await claimant.kill();
    relay.offline = false;
    await expectLater(
      relay.recorded.getList(previous),
      throwsA(
        isA<V2ForbiddenException>().having(
          (error) => error.code,
          'code',
          'credential_replaced',
        ),
      ),
    );
    await claimant.start();
    await eventually(() => claimant.opened.hasFamily);
    expect(relay.receipts, [relay.receipts.first, relay.receipts.first]);
    expect(
      jsonEncode(relay.claims.last.body) == jsonEncode(relay.claims.first.body),
      isTrue,
      reason: 'the retry sends the exact saved operation',
    );
    expect(
      (await lookup(relay, code)).body,
      containsPair('revision', claimedRevision),
    );
    final installed = (await claimant.family
        .read(familyStoreProvider)
        .readSyncV2())!;
    expect(
      (installed.listId, installed.syncId, installed.deviceId),
      (list, owned.syncId, owned.deviceId),
    );
    expect(claimant.people, {'Aritz', 'Nora'});
    await partner.addPerson('Leo');
    try {
      await eventually(() async {
        await sync(partner).syncNow();
        await sync(claimant).syncNow();
        return claimant.people.contains('Leo');
      }, reason: 'the remaining mobile can send updates to the recovered one');
    } on StateError {
      fail(
        'Partner: ${partner.family.read(syncControllerProvider)}; '
        'claimant: ${claimant.family.read(syncControllerProvider)}; '
        'server version: ${relay.versionOf(owned.syncId)}; '
        'requests: ${relay.requests.reversed.take(12).map((r) => (r.method, Uri.parse(r.path).pathSegments.length))}',
      );
    }
    expect(claimant.people, {'Aritz', 'Nora', 'Leo'});
    expect(owner.openId, other);
    expect(owner.opened.doc.toJson(), untouched);
  });
}
