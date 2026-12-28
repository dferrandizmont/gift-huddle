// Sea cual sea la ventana y la letra (de 1× a 3,2×, de 320 a 1024 de ancho, de
// 300 a 1300 de alto), con uno o varios grupos, la página de una persona no se
// desborda y se llega a todos los regalos (pruebas de iOS de la 1.0.18: con AX3 a AX5 en vertical la
// cabecera quedaba fija, no se desplazaba nada y no se llegaba a ninguno).
import 'dart:math' show max, min;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/widgets/gift_row.dart';
import 'package:regalos/features/family/application/hidden_gifts.dart';
import 'package:regalos/features/family/application/protection_providers.dart';
import 'package:regalos/features/family/presentation/protection_sheet.dart'
    show protectionAvailableProvider;
import 'package:regalos/features/gifts/presentation/person_list_screen.dart';

import '../groups/group_test_support.dart' show longGroupName, severalGroups;
import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart' show FakePhone;
import '../helpers/screens.dart';

const List<double> _scales = [1, 1.3, 1.35, 1.64, 2, 2.35, 2.76, 3.12, 3.2];
const List<double> _heights = [
  300,
  400,
  414,
  500,
  640,
  700,
  844,
  896,
  1000,
  1300,
];
const List<double> _widths = [320, 360, 390, 414, 430, 600, 800, 896, 1024];

/// Lo que cambia el alto de lo que va sobre la lista.
enum _Variant { priced, unpriced, huge, secret, removed }

/// La protección de Leo activa: sale la fila «Regalos en secreto».
List<Override> _secret() => [
  protectionAvailableProvider.overrideWithValue(true),
  giftRecipientAccessProvider.overrideWith(
    (ref) async => [
      const GiftRecipientAccess(
        recipient: Recipient(
          id: 'leo',
          name: 'Leo',
          colorIndex: 3,
          archived: false,
        ),
        status: PersonProtectionStatus.active,
        canSelect: true,
      ),
    ],
  ),
];

Future<void> _open(
  WidgetTester tester,
  FakePhone phone,
  _Variant variant,
) async {
  const padding = FakeViewPadding(top: 24, bottom: 24);
  tester.view
    ..padding = padding
    ..viewPadding = padding;
  await seedSample(tester, phone);
  await tester.runAsync(() async {
    await familyOf(phone).deleteGift('g9');
    final cents = switch (variant) {
      _Variant.unpriced => null,
      _Variant.huge => 123456700,
      _ => 3100,
    };
    for (var i = 0; i < 6; i++) {
      await familyOf(phone).upsertGift(
        Gift(
          id: 'leo$i',
          recipientId: 'leo',
          title: 'Tren de madera $i',
          giverId: 'us',
          occasionId: cents == null ? null : 'seed-kings',
          status: GiftStatus.idea,
          rawStatus: 'idea',
          plannedCents: cents,
          surprise: false,
          year: 2026,
        ),
      );
    }
  });
  await pumpRegalos(tester, phone);
  phone.container.read(routerProvider).go('/people/leo');
  await settle(tester);
}

/// Qué falla en esta ventana y esta letra, o `null`.
Future<String?> _check(
  WidgetTester tester,
  _Variant variant, {
  required bool several,
}) async {
  final thrown = tester.takeException();
  if (thrown != null) {
    return '$thrown'.split('\n').first;
  }
  final list = find.descendant(
    of: find.byType(PersonListScreen),
    matching: find.byWidgetPredicate(
      (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
    ),
  );
  if (list.evaluate().isEmpty) {
    return 'sin lista';
  }
  final view = tester.getRect(list.first);
  // Sitio de verdad para leer algo, o toda la ventana que queda.
  if (view.height < min(96, tester.view.physicalSize.height * 0.2)) {
    return 'lista de ${view.height.round()}';
  }
  if (variant == _Variant.removed) {
    return null;
  }
  final position = tester.state<ScrollableState>(list.first).position;
  final start = position.pixels;
  final row = find.descendant(
    of: find.byType(PersonListScreen),
    matching: find.byType(GiftRow),
  );
  position.jumpTo(0);
  await tester.pump();
  while (row.evaluate().isEmpty && position.pixels < position.maxScrollExtent) {
    position.jumpTo(min(position.pixels + 200, position.maxScrollExtent));
    await tester.pump();
  }
  String? problem;
  if (row.evaluate().isEmpty) {
    problem = 'ningún regalo';
  } else {
    final rect = tester.getRect(row.first);
    final now = tester.getRect(list.first);
    position.jumpTo(
      max(
        0,
        min(position.pixels + rect.top - now.top, position.maxScrollExtent),
      ),
    );
    await tester.pump();
    final top = tester.getRect(row.first).top;
    final box = tester.getRect(list.first);
    if (top < box.top - 1 || top > box.bottom - 24) {
      problem =
          'primer regalo en ${top.round()} (lista ${box.top.round()}-'
          '${box.bottom.round()})';
    }
  }
  problem ??= await _walk(tester, list.first, several: several);
  position.jumpTo(min(start, position.maxScrollExtent));
  await tester.pump();
  return tester.takeException() == null ? problem : 'error al desplazar';
}

/// Recorre la lista de arriba abajo: pasan los seis regalos y, con varios
/// grupos, el nombre del abierto está en algún sitio de la pantalla.
Future<String?> _walk(
  WidgetTester tester,
  Finder list, {
  required bool several,
}) async {
  Finder inPage(Finder finder) =>
      find.descendant(of: find.byType(PersonListScreen), matching: finder);
  final position = tester.state<ScrollableState>(list).position;
  final seen = <String>{};
  var named = false;
  position.jumpTo(0);
  await tester.pump();
  for (var i = 0; i < 200; i++) {
    final box = tester.getRect(list);
    for (var n = 0; n < 6; n++) {
      final title = inPage(find.text('Tren de madera $n'));
      if (title.evaluate().isEmpty) continue;
      final rect = tester.getRect(title.first);
      if (rect.bottom > box.top && rect.top < box.bottom) seen.add('$n');
    }
    // En dos paneles lo dice la lista de al lado, no la ficha.
    named = named || find.text(longGroupName).evaluate().isNotEmpty;
    if (position.pixels >= position.maxScrollExtent) break;
    position.jumpTo(
      min(position.pixels + max(20, box.height), position.maxScrollExtent),
    );
    await tester.pump();
  }
  if (seen.length < 6) return 'solo se llega a ${seen.length} regalos';
  if (several && !named) return 'no se ve el grupo';
  if (!several && named) return 'sale un grupo sin haber varios';
  return null;
}

void main() {
  setUpAll(loadInter);

  for (final (variant, several) in [
    for (final variant in _Variant.values) (variant, false),
    // Con varios grupos, lo que más alto pide y lo de siempre.
    (_Variant.priced, true),
    (_Variant.secret, true),
  ]) {
    for (final width in _widths) {
      screenTest(
        '${variant.name}${several ? ' con varios grupos' : ''}, '
        '${width.round()} de ancho: nunca se desborda y se llega a los regalos',
        (tester, phone) async {
          await _open(tester, phone, variant);
          final failures = <String>[];
          for (final height in _heights) {
            for (final scale in _scales) {
              tester.view.physicalSize = Size(width, height);
              tester.platformDispatcher.textScaleFactorTestValue = scale;
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 600));
              await tester.pump(const Duration(milliseconds: 600));
              final problem = await _check(tester, variant, several: several);
              if (problem != null) {
                failures.add('${height.round()} ×$scale: $problem');
              }
            }
          }
          expect(failures, isEmpty, reason: failures.join('\n'));
        },
        size: Size(width, 844),
        overrides: [
          if (several) ...severalGroups,
          if (variant == _Variant.secret) ..._secret(),
          if (variant == _Variant.removed)
            giftsHiddenByRemovalProvider.overrideWithValue(true),
        ],
      );
    }
  }
}
