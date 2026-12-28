// La ficha de una persona con varios grupos en una ventana baja: el nombre del
// grupo no puede quitar a los regalos el sitio que les dio la 1.0.18.
import 'dart:math' show min;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/widgets/gift_row.dart';
import 'package:regalos/core/widgets/screen_header.dart';
import 'package:regalos/features/gifts/presentation/person_list_screen.dart';
import 'package:regalos/features/groups/application/groups_view_provider.dart';
import 'package:regalos/features/groups/presentation/group_selector.dart';
import 'package:regalos/features/groups/presentation/groups_view_data.dart';

import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart' show FakePhone;
import '../helpers/screens.dart';

const Size _phoneLandscape = Size(915, 412);
const Size _smallLandscape = Size(800, 360);
const Size _portrait = Size(360, 780);
const Size _tallPortrait = Size(414, 896);
const String _group = 'Familia de Girona y Olot y los primos';

final _groups = GroupsViewData(
  openId: 'a',
  groups: const [
    GroupSummary(id: 'a', name: _group),
    GroupSummary(id: 'b', name: 'Amigos de la universidad'),
    GroupSummary(id: 'c', name: 'Casa'),
    GroupSummary(id: 'd', name: 'Trabajo'),
  ],
);

final _several = [
  hasSeveralGroupsProvider.overrideWithValue(true),
  groupsViewProvider.overrideWithValue(_groups),
];

Future<void> _openLeo(WidgetTester tester, FakePhone phone) async {
  const padding = FakeViewPadding(left: 32, top: 24, bottom: 24);
  tester.view
    ..padding = padding
    ..viewPadding = padding;
  await seedSample(tester, phone);
  await tester.runAsync(() async {
    await familyOf(phone).deleteGift('g9');
    await familyOf(phone).upsertGift(
      const Gift(
        id: 'leo0',
        recipientId: 'leo',
        title: 'Tren de madera',
        giverId: 'us',
        occasionId: 'seed-kings',
        status: GiftStatus.idea,
        rawStatus: 'idea',
        plannedCents: 3100,
        surprise: false,
        year: 2026,
      ),
    );
  });
  await pumpRegalos(tester, phone);
  phone.container.read(routerProvider).go('/people/leo');
  await settle(tester);
}

Finder _inPage(Finder finder) =>
    find.descendant(of: find.byType(PersonListScreen), matching: finder);

Finder _list() => _inPage(
  find.byWidgetPredicate(
    (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
  ),
).first;

bool _whole(WidgetTester tester, Finder finder) {
  if (finder.evaluate().isEmpty) return false;
  final view = tester.getRect(_list());
  final rect = tester.getRect(finder.first);
  return rect.top >= view.top - 0.5 && rect.bottom <= view.bottom + 0.5;
}

/// Desplaza hasta dejar [finder] arriba y devuelve el largo del gesto.
Future<double> _swipeTo(WidgetTester tester, Finder finder) async {
  if (_whole(tester, finder)) return 0;
  final position = tester.state<ScrollableState>(_list()).position;
  final start = position.pixels;
  while (finder.evaluate().isEmpty &&
      position.pixels < position.maxScrollExtent) {
    position.jumpTo(min(position.pixels + 60, position.maxScrollExtent));
    await tester.pump();
  }
  final top = tester.getRect(finder.first).top - tester.getRect(_list()).top;
  position.jumpTo(min(position.pixels + top, position.maxScrollExtent));
  await settle(tester);
  return position.pixels - start;
}

void main() {
  setUpAll(loadInter);

  for (final size in [_phoneLandscape, _smallLandscape]) {
    for (final scale in [1.0, 2.0]) {
      final where = '${size.width.round()}×${size.height.round()} ×$scale';
      screenTest(
        'apaisado $where con varios grupos: el grupo encabeza la lista y el '
        'regalo se ve entero',
        (tester, phone) async {
          await _openLeo(tester, phone);
          // Encabeza la lista y no está en la cabecera, que no puede crecer.
          final label = find.descendant(
            of: _list(),
            matching: find.byType(GroupNameLabel),
          );
          expect(label, findsOneWidget);
          expect(_inPage(find.byType(GroupNameLabel)), findsOneWidget);
          expect(
            _inPage(
              find.descendant(
                of: find.byType(ScreenHeader),
                matching: find.textContaining('Familia'),
              ),
            ),
            findsNothing,
          );
          final gift = _inPage(find.byType(GiftRow));
          expect(await _swipeTo(tester, gift), lessThan(size.height));
          expect(_whole(tester, gift), isTrue);
          expect(tester.getRect(_list()).height, greaterThan(size.height * .4));
          expect(tester.takeException(), isNull);
        },
        size: size,
        textScale: scale,
        overrides: _several,
      );
    }
  }

  screenTest(
    'en vertical a la letra normal va encima de la cabecera',
    (tester, phone) async {
      await _openLeo(tester, phone);
      expect(_inPage(find.byType(GroupNameLabel)), findsOneWidget);
      expect(
        find.descendant(of: _list(), matching: find.byType(GroupNameLabel)),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
    size: _portrait,
    overrides: _several,
  );

  screenTest(
    'en un móvil pequeño con letra doble encabeza la lista, como lo demás',
    (tester, phone) async {
      await _openLeo(tester, phone);
      expect(
        find.descendant(of: _list(), matching: find.byType(GroupNameLabel)),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
    size: _portrait,
    textScale: 2,
    overrides: _several,
  );

  screenTest(
    'en vertical con letra doble ocupa el sitio de «Personas»',
    (tester, phone) async {
      await _openLeo(tester, phone);
      expect(_inPage(find.byType(GroupNameLabel)), findsNothing);
      expect(
        _inPage(
          find.descendant(
            of: find.byType(ScreenHeader),
            matching: find.text(_group),
          ),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
    size: _tallPortrait,
    textScale: 2,
    overrides: _several,
  );

  screenTest(
    'girar con varios grupos: baja a la lista y vuelve, sin duplicarse',
    (tester, phone) async {
      await _openLeo(tester, phone);
      for (final size in [_phoneLandscape, _portrait]) {
        tester.view.physicalSize = size;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        await settle(tester);
        expect(_inPage(find.byType(GroupNameLabel)), findsOneWidget);
        expect(
          find.descendant(of: _list(), matching: find.byType(GroupNameLabel)),
          size == _portrait ? findsNothing : findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      }
    },
    size: _portrait,
    overrides: _several,
  );
}
