// Pruebas de iOS de la 1.0.18 (iPhone XR, 414 × 896): con la letra de
// accesibilidad la página de una persona solo se movía desde la franja de
// abajo, o ni eso. Y al pasar de una forma a la otra (girar, cambiar la letra)
// no se pierde el sitio por el que se iba.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/widgets/gift_row.dart';
import 'package:regalos/features/gifts/presentation/person_list_screen.dart';

import '../groups/group_test_support.dart' show severalGroups;
import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart' show FakePhone;
import '../helpers/screens.dart';

Future<void> _open(WidgetTester tester, FakePhone phone, int gifts) async {
  const padding = FakeViewPadding(top: 48, bottom: 34);
  tester.view
    ..padding = padding
    ..viewPadding = padding;
  await seedSample(tester, phone);
  await tester.runAsync(() async {
    await familyOf(phone).deleteGift('g9');
    for (var i = 0; i < gifts; i++) {
      await familyOf(phone).upsertGift(
        Gift(
          id: 'leo$i',
          recipientId: 'leo',
          title: 'Tren de madera ${i.toString().padLeft(2, '0')}',
          giverId: 'us',
          status: GiftStatus.idea,
          rawStatus: 'idea',
          plannedCents: 3100,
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

final _list = find.descendant(
  of: find.byType(PersonListScreen),
  matching: find.byWidgetPredicate(
    (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
  ),
);

ScrollPosition _position(WidgetTester tester) =>
    tester.state<ScrollableState>(_list.first).position;

/// El primer regalo que asoma entero por arriba de la lista.
String? _first(WidgetTester tester) {
  final box = tester.getRect(_list.first);
  String? best;
  var top = double.infinity;
  for (final row in find.byType(GiftRow).evaluate()) {
    final render = row.renderObject! as RenderBox;
    final y = render.localToGlobal(Offset.zero).dy;
    if (y >= box.top - 1 && y < top && y < box.bottom) {
      top = y;
      final texts = find.descendant(
        of: find.byWidget(row.widget),
        matching: find.textContaining('Tren de madera'),
      );
      best = tester.widget<Text>(texts.first).data;
    }
  }
  return best;
}

Future<void> _resize(WidgetTester tester, Size size, double scale) async {
  tester.view.physicalSize = size;
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  await settle(tester);
}

void main() {
  setUpAll(loadInter);

  _cases(several: false);
  group('con varios grupos', () => _cases(several: true));
}

void _cases({required bool several}) {
  final overrides = several ? severalGroups : <Override>[];

  for (final scale in const [2.35, 2.76, 3.12]) {
    screenTest(
      'XR en vertical, letra $scale, 4 regalos: arrastrando desde el centro se '
      'llega al último',
      (tester, phone) async {
        await _open(tester, phone, 4);
        expect(tester.takeException(), isNull);
        final last = find.textContaining('Tren de madera 03');
        for (var i = 0; i < 30 && last.hitTestable().evaluate().isEmpty; i++) {
          await tester.dragFrom(const Offset(207, 450), const Offset(0, -250));
          await settle(tester);
        }
        expect(last.hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
      size: const Size(414, 896),
      textScale: scale,
      overrides: overrides,
    );
  }

  screenTest(
    'girar y volver deja a la vista el mismo regalo',
    (tester, phone) async {
      await _open(tester, phone, 20);
      final position = _position(tester);
      position.jumpTo(420);
      await settle(tester);
      final seen = _first(tester);
      expect(seen, isNotNull);
      final before = _position(tester).pixels;

      await _resize(tester, const Size(800, 414), 1);
      expect(tester.takeException(), isNull);
      expect(_first(tester), seen);

      await _resize(tester, const Size(414, 896), 1);
      expect(tester.takeException(), isNull);
      expect(_first(tester), seen);
      expect((_position(tester).pixels - before).abs(), lessThan(80));
    },
    size: const Size(414, 896),
    overrides: overrides,
  );

  screenTest(
    'desde el principio, girar se queda en el principio',
    (tester, phone) async {
      await _open(tester, phone, 20);
      await _resize(tester, const Size(800, 414), 1);
      expect(_position(tester).pixels, 0);
      await _resize(tester, const Size(414, 896), 1);
      expect(_position(tester).pixels, 0);
    },
    size: const Size(414, 896),
    overrides: overrides,
  );

  screenTest(
    'agrandar la letra y volver no pierde el sitio ni da vueltas',
    (tester, phone) async {
      await _open(tester, phone, 20);
      _position(tester).jumpTo(420);
      await settle(tester);

      await _resize(tester, const Size(414, 896), 2.35);
      expect(tester.takeException(), isNull);
      expect(_position(tester).pixels, greaterThan(420));

      await _resize(tester, const Size(414, 896), 1);
      expect(tester.takeException(), isNull);
      expect(_position(tester).pixels, closeTo(420, 80));
      expect(tester.binding.hasScheduledFrame, isFalse);
    },
    size: const Size(414, 896),
    overrides: overrides,
  );
}
