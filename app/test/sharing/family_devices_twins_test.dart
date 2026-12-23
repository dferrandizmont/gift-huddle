// QA 1.0.16, m2: dos móviles de la misma persona se veían iguales en «Móviles
// de la familia» y en su hoja, y se quitaba el que no era. Ahora llevan un
// número y su propio nombre.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/sync/application/family_devices.dart';

import '../helpers/fake_sync_server.dart';
import '../sync/invite_approval_view_test.dart' show phoneSize;
import '../sync/sync_harness.dart';
import 'family_devices_list_test.dart' show markV2, v2App;

Hlc _at(int millis) => Hlc(millis: millis, counter: 0, node: 'n');

void main() {
  testWidgets('dos móviles de Nora llevan número y nombre; el único, no', (
    tester,
  ) async {
    phoneSize(tester);
    final server = FakeSyncServer();
    late SyncPhone a;
    await tester.runAsync(() async {
      a = await SyncPhone.create(server);
      await a.createFamily('Pixel de Aritz');
      for (final name in ['Aritz', 'Nora']) {
        await a.family.upsertRecipient(
          Recipient(
            id: name.toLowerCase(),
            name: name,
            colorIndex: 0,
            archived: false,
          ),
        );
      }
    });
    addTearDown(a.dispose);
    await tester.runAsync(() => markV2(a));
    await tester.pumpWidget(
      v2App(a.c, [
        const FamilyDeviceRow(
          deviceId: 'a',
          isSelf: true,
          personId: 'aritz',
          deviceName: 'Pixel de Aritz',
        ),
        // El orden de la lista es por nombre; el número, por antigüedad.
        FamilyDeviceRow(
          deviceId: 'n2',
          isSelf: false,
          personId: 'nora',
          deviceName: 'Emulador',
          namedAt: _at(2000),
        ),
        FamilyDeviceRow(
          deviceId: 'n1',
          isSelf: false,
          personId: 'nora',
          deviceName: 'OnePlus NE2215',
          namedAt: _at(1000),
        ),
      ]),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));

    expect(find.text('Aritz'), findsOneWidget);
    expect(find.text('Este móvil'), findsOneWidget);
    expect(find.text('Nora · 1'), findsOneWidget);
    expect(find.text('Nora · 2'), findsOneWidget);
    expect(
      find.text('OnePlus NE2215 · Conectado a esta familia'),
      findsOneWidget,
    );
    expect(find.text('Emulador · Conectado a esta familia'), findsOneWidget);

    await tester.tap(find.text('Nora · 2'));
    await tester.pumpAndSettle();
    final sheet = find.byType(BottomSheet);
    Finder inSheet(String text) =>
        find.descendant(of: sheet, matching: find.text(text));
    expect(inSheet('Nora · 2'), findsOneWidget);
    expect(inSheet('Nombre'), findsOneWidget);
    expect(inSheet('Emulador'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('dos iguales sin nombre propio se distinguen por el número', (
    tester,
  ) async {
    phoneSize(tester);
    final server = FakeSyncServer();
    late SyncPhone a;
    await tester.runAsync(() async {
      a = await SyncPhone.create(server);
      await a.createFamily('Pixel de Aritz');
    });
    addTearDown(a.dispose);
    await tester.runAsync(() => markV2(a));
    await tester.pumpWidget(
      v2App(a.c, const [
        FamilyDeviceRow(deviceId: 'a', isSelf: true, deviceName: 'Pixel'),
        FamilyDeviceRow(deviceId: 'y', isSelf: false),
        FamilyDeviceRow(deviceId: 'x', isSelf: false),
      ]),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text('Otro móvil · 1'), findsOneWidget);
    expect(find.text('Otro móvil · 2'), findsOneWidget);
    expect(find.text('Pixel de Aritz'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
