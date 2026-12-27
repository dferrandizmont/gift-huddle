// Creating the first code of a new family through the real screens and the real
// engine, when nobody has accepted yet how the surprises are kept.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/data/recovery_store.dart';
import 'package:regalos/features/family/data/recovery_wordlist_loader.dart';
import 'package:regalos/features/sync/application/recovery_providers.dart';
import 'package:regalos/features/sync/data/sync_config.dart';
import 'package:regalos/features/sync/presentation/surprise_notice.dart';

import '../helpers/fake_sync_server.dart';
import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';
import '../sync/recovery_engine_test.dart' show RecoveryWorker;
import '../sync/sync_harness.dart' show kFastTiming;
import 'recovery_ui_test.dart' show openRecoveryRow;

const _wait = 'Ya las he guardado';

void main() {
  late RecoveryWorker w;

  void noticeTest(
    String name,
    Future<void> Function(WidgetTester tester, FakePhone phone) body,
  ) {
    w = RecoveryWorker();
    final server = w;
    screenTest(
      name,
      (tester, phone) async {
        w = server;
        // The asset cache keeps a load that began in the previous test.
        await tester.runAsync(() async {
          rootBundle.clear();
          await loadRecoveryWordlist();
        });
        await body(tester, phone);
      },
      size: const Size(390, 1100),
      syncHost: null,
      overrides: [
        syncHostProvider.overrideWithValue('sync.test'),
        invitationOriginProvider.overrideWithValue(''),
        syncTransportProvider.overrideWithValue(FakeSyncServer().connect()),
        syncV2TransportProvider.overrideWithValue(server.client),
        recoveryTransportProvider.overrideWithValue(server),
        syncTimingProvider.overrideWithValue(kFastTiming),
      ],
    );
  }

  /// Lets the real work go on until [finder] is on screen.
  Future<void> until(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 600 && finder.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(finder, findsWidgets);
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> start(WidgetTester tester, FakePhone phone) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    await openRecoveryRow(tester);
    await tapText(tester, 'Crear código de recuperación');
    await tester.tap(find.text('Continuar'));
  }

  Future<bool> nothingHalfDone(WidgetTester tester, FakePhone phone) async =>
      (await tester.runAsync(() async {
        final family = phone.container.read(familyStoreProvider);
        final identity = await family.readSyncV2();
        final journal = phone.container.read(recoveryStoreProvider);
        return await family.readRecoverySetup() == null &&
            !await family.recoveryActivationPending() &&
            (identity == null ||
                await journal.readMaintenance(identity.syncId) == null &&
                    await journal.readMaterial(identity.syncId) == null);
      }))!;

  noticeTest('it asks for the notice, waits, and goes on to the words', (
    tester,
    phone,
  ) async {
    await start(tester, phone);
    await until(tester, find.byType(SurpriseNoticeSheet));
    expect(await nothingHalfDone(tester, phone), isTrue);
    await tester.tap(find.text('Aceptar y continuar'));
    await until(tester, find.text(_wait));
    expect(find.text('Sin conexión'), findsNothing);
    expect(find.byType(SurpriseNoticeSheet), findsNothing);
  });

  noticeTest('without accepting, it says what is missing and leaves nothing '
      'half done', (tester, phone) async {
    await start(tester, phone);
    await until(tester, find.byType(SurpriseNoticeSheet));
    Navigator.of(tester.element(find.byType(SurpriseNoticeSheet))).pop(false);
    await until(tester, find.text('Falta aceptar el aviso'));
    expect(find.text('Sin conexión'), findsNothing);
    expect(await nothingHalfDone(tester, phone), isTrue);
    await tester.tap(find.text('Continuar'));
    await until(tester, find.byType(SurpriseNoticeSheet));
    await tester.tap(find.text('Aceptar y continuar'));
    await until(tester, find.text(_wait));
  });

  noticeTest('after an error, «Continuar» goes on with the same code', (
    tester,
    phone,
  ) async {
    await start(tester, phone);
    await until(tester, find.byType(SurpriseNoticeSheet));
    w.offline = true;
    await tester.tap(find.text('Aceptar y continuar'));
    await until(tester, find.text('Sin conexión'));
    w.offline = false;
    await tester.tap(find.text('Continuar'));
    await until(tester, find.text(_wait));
    expect(find.text('Hay otra operación en marcha'), findsNothing);
  });
}
