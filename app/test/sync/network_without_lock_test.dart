// The family is not held while the server does not answer: an edit is written
// without waiting for the first upload, on any phone.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/sync/application/app_sync_v2_local.dart'
    show v2FamilyLockProvider;
import 'package:regalos/features/sync/application/pairing_v2_controller.dart'
    show ensureV2FamilyWithinLock;
import 'package:regalos/features/sync/application/sync_controller.dart';

import '../helpers/groups_harness.dart';
import '../helpers/memory_stores.dart';
import '../helpers/pump_app.dart';
import 'sync_harness.dart' show eventually;

const _prompt = Duration(milliseconds: 2500);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late GroupsWorker worker;
  late Directory temp;
  setUp(() {
    worker = GroupsWorker();
    temp = Directory.systemTemp.createTempSync('network-without-lock');
  });
  tearDown(() {
    worker.release();
    temp.deleteSync(recursive: true);
  });

  Future<FakePhone> phone() async {
    final p = FakePhone(
      temp: temp,
      prefs: await mockPrefs(),
      syncHost: null,
      extraOverrides: worker.overrides,
    );
    addTearDown(p.dispose);
    p.container.read(syncControllerProvider);
    await p.container.read(familyControllerProvider.future);
    await p.container
        .read(familyControllerProvider.notifier)
        .createFamily(deviceName: 'Aritz');
    return p;
  }

  Future<String> publishable(FakePhone p, {bool shared = true}) =>
      p.container.read(
        Provider(
          (ref) => ref.read(v2FamilyLockProvider).run(() async {
            final local = await ensureV2FamilyWithinLock(ref);
            if (shared) await ref.read(familyStoreProvider).enableRemoteSync();
            return local.identity.syncId;
          }),
        ),
      );

  Future<void> edit(FakePhone p, String name) => p.container
      .read(familyControllerProvider.notifier)
      .upsertRecipient(
        Recipient(id: name, name: name, colorIndex: 0, archived: false),
      );

  Future<void> promptly(Future<void> Function() task) async {
    final watch = Stopwatch()..start();
    await task().timeout(
      const Duration(seconds: 6),
      onTimeout: () => fail('it waits for the network'),
    );
    expect(watch.elapsed, lessThan(_prompt));
  }

  void stallFirstUpload() => worker
    ..hold = Completer<void>()
    ..holds = isFirstUpload;

  test(
    'an edit during the first upload is written at once, and sent',
    () async {
      final p = await phone();
      final syncId = await publishable(p);
      final sync = p.container.read(syncControllerProvider.notifier);
      stallFirstUpload();
      await sync.acceptSurpriseMigrationNotice();
      await eventually(() => worker.waiting > 0, reason: 'the first upload');
      await promptly(() => edit(p, 'Nora'));
      final stored = await p.container.read(familyStoreProvider).load();
      expect(jsonEncode(stored!.doc.toJson()), contains('Nora'));
      final before = worker.versionOf(syncId)!;
      worker.release();
      await eventually(
        () => !sync.hasUnsentChanges && worker.versionOf(syncId)! > before,
        reason: 'the edit goes out in the next upload',
      );
    },
  );

  test('the copy of a cancelled invitation does not outlive it, even if its '
      'upload was on its way', () async {
    final p = await phone();
    final syncId = await publishable(p, shared: false);
    final sync = p.container.read(syncControllerProvider.notifier);
    stallFirstUpload();
    worker.holdRequests = true;
    sync.setV2Pairing(true);
    await sync.markV2InviteCopy(syncId);
    await sync.acceptSurpriseMigrationNotice();
    await eventually(() => worker.waiting > 0, reason: 'the first upload');
    sync.setV2Pairing(false);
    final dropped = sync.dropV2InviteCopy();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    worker.release();
    await dropped;
    await sync.waitForCurrentSync();
    expect(worker.hasList(syncId), isFalse);
  });
}
