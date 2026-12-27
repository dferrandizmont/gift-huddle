// Con poco alto (un móvil apaisado, media pantalla) la cabecera, el
// presupuesto y los filtros dejaban 33 px a la lista: una persona con uno o
// dos regalos no enseñaba ninguno (1.0.17). Ahí va todo dentro de la lista.
import 'dart:math' show min;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/protected_doc.dart' show SecretBlock;
import 'package:regalos/core/sync/wish.dart';
import 'package:regalos/core/widgets/empty_state.dart';
import 'package:regalos/core/widgets/fold_box.dart';
import 'package:regalos/core/widgets/gift_row.dart';
import 'package:regalos/core/widgets/screen_header.dart';
import 'package:regalos/core/widgets/wish_row.dart';
import 'package:regalos/features/family/application/protection_providers.dart';
import 'package:regalos/features/family/application/wish_providers.dart';
import 'package:regalos/features/gifts/presentation/person_list_screen.dart';

import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart' show FakePhone;
import '../helpers/screens.dart';

const Size _phoneLandscape = Size(915, 412);
const Size _smallLandscape = Size(800, 360);
const Size _portrait = Size(390, 844);

/// Los márgenes del sistema: la barra de estado, la de gestos y, apaisado, el
/// hueco de la cámara.
void _insets(WidgetTester tester) {
  const padding = FakeViewPadding(left: 32, top: 24, bottom: 24);
  tester.view
    ..padding = padding
    ..viewPadding = padding;
}

/// Leo con [count] regalos; con [budget], con precio y ocasión (la línea «n de
/// m comprados» bajo su nombre).
Future<void> _openLeo(
  WidgetTester tester,
  FakePhone phone,
  int count, {
  bool budget = true,
}) async {
  _insets(tester);
  await seedSample(tester, phone);
  await tester.runAsync(() async {
    await familyOf(phone).deleteGift('g9');
    for (var i = 0; i < count; i++) {
      await familyOf(phone).upsertGift(
        Gift(
          id: 'leo$i',
          recipientId: 'leo',
          title: 'Tren de madera $i',
          giverId: 'us',
          occasionId: budget ? 'seed-kings' : null,
          status: GiftStatus.idea,
          rawStatus: 'idea',
          plannedCents: budget ? 3100 : null,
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

Finder _inPage(Finder finder) =>
    find.descendant(of: find.byType(PersonListScreen), matching: finder);

/// Lo que se desplaza hacia abajo bajo la cabecera.
Finder _list() => _inPage(
  find.byWidgetPredicate(
    (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
  ),
).first;

/// El hueco que le queda.
Rect _viewport(WidgetTester tester) => tester.getRect(_list());

bool _whole(WidgetTester tester, Finder finder) {
  if (finder.evaluate().isEmpty) {
    return false;
  }
  final view = _viewport(tester);
  final rect = tester.getRect(finder.first);
  return rect.top >= view.top - 0.5 && rect.bottom <= view.bottom + 0.5;
}

/// Desplaza hasta dejar [finder] arriba del hueco y devuelve cuánto ha hecho
/// falta: el largo del gesto. Sin gesto si ya se ve entero.
Future<double> _swipeTo(WidgetTester tester, Finder finder) async {
  if (_whole(tester, finder)) {
    return 0;
  }
  final position = tester.state<ScrollableState>(_list()).position;
  final start = position.pixels;
  while (finder.evaluate().isEmpty &&
      position.pixels < position.maxScrollExtent) {
    position.jumpTo(min(position.pixels + 60, position.maxScrollExtent));
    await tester.pump();
  }
  final top = tester.getRect(finder.first).top - _viewport(tester).top;
  position.jumpTo(min(position.pixels + top, position.maxScrollExtent));
  await settle(tester);
  return position.pixels - start;
}

double? _folded(WidgetTester tester) {
  final header = tester.widget<ScreenHeader>(
    _inPage(find.byType(ScreenHeader)),
  );
  return header.folded?.value;
}

/// Lleva [text] al medio del hueco, desde el principio de la lista.
Future<void> _reveal(WidgetTester tester, String text) async {
  final position = tester.state<ScrollableState>(_list()).position;
  position.jumpTo(0);
  await tester.pump();
  while (find.text(text).evaluate().isEmpty &&
      position.pixels < position.maxScrollExtent) {
    position.jumpTo(min(position.pixels + 60, position.maxScrollExtent));
    await tester.pump();
  }
  await Scrollable.ensureVisible(
    tester.element(find.text(text)),
    alignment: 0.5,
  );
  await settle(tester);
}

/// La flecha y el nombre siguen arriba, y los filtros se alcanzan volviendo al
/// principio.
Future<void> _headerAndFiltersReachable(WidgetTester tester) async {
  expect(_inPage(find.text('Leo')).hitTestable(), findsWidgets);
  await _reveal(tester, 'Filtros');
  expect(find.text('Filtros').hitTestable(), findsOneWidget);
}

/// El móvil de Leo: ve sus [count] deseos, no sus regalos.
List<Override> _ownWishes(int count) => [
  wishReaderProvider.overrideWithValue('leo'),
  visibleWishesForProvider.overrideWith(
    (ref, person) => [
      if (person == 'leo')
        for (var i = 0; i < count; i++)
          Wish(
            id: 'w$i',
            recipientId: 'leo',
            authorPersonId: 'leo',
            suggested: false,
            title: 'Tren de madera $i',
            year: 2026,
          ),
    ],
  ),
  wishPlanRowsProvider.overrideWith((ref, person) => const []),
  projectedPlansByWishProvider.overrideWithValue(const {}),
  ownHiddenPeopleProvider.overrideWithValue({'leo'}),
  secretBlocksProvider.overrideWithValue([const SecretBlock('leo')]),
];

void main() {
  setUpAll(loadInter);

  for (final size in [_phoneLandscape, _smallLandscape]) {
    for (final scale in [1.0, 1.3, 2.0]) {
      final where = '${size.width.round()}×${size.height.round()} ×$scale';
      for (final (count, budget) in [
        (0, true),
        (1, true),
        (1, false),
        (2, true),
        (6, false),
        (6, true),
      ]) {
        screenTest(
          'apaisado $where, $count regalos${budget ? '' : ' sin precio'}: se '
          've el primero entero',
          (tester, phone) async {
            await _openLeo(tester, phone, count, budget: budget);
            if (count == 0) {
              final texts = _inPage(
                find.descendant(
                  of: find.byType(EmptyState),
                  matching: find.byType(Text),
                ),
              );
              await _swipeTo(tester, texts);
              expect(_whole(tester, texts.first), isTrue);
              expect(_whole(tester, texts.last), isTrue);
            } else {
              final first = _inPage(find.byType(GiftRow));
              // Un solo gesto: menos que el alto de la pantalla.
              expect(await _swipeTo(tester, first), lessThan(size.height));
              expect(_whole(tester, first), isTrue);
            }
            // La lista se queda con un trozo de verdad de la pantalla.
            expect(_viewport(tester).height, greaterThan(size.height * 0.4));
            expect(_folded(tester), 0);
            await _headerAndFiltersReachable(tester);
            expect(tester.takeException(), isNull);
          },
          size: size,
          textScale: scale,
        );
      }
    }
  }

  for (final size in [_phoneLandscape, _smallLandscape]) {
    for (final scale in [1.0, 2.0]) {
      for (final count in [0, 1]) {
        screenTest(
          'lista de deseos propia apaisada ${size.width.round()} ×$scale, '
          '$count deseos: se llega a ella',
          (tester, phone) async {
            await _openLeo(tester, phone, 0);
            final target = _inPage(
              count == 0
                  ? find.textContaining('ningún deseo')
                  : find.byType(WishRow),
            );
            await _swipeTo(tester, target);
            expect(_whole(tester, target), isTrue);
            expect(tester.takeException(), isNull);
          },
          size: size,
          textScale: scale,
          overrides: _ownWishes(count),
        );
      }
    }
  }

  screenTest('apaisado a la letra normal, el primer regalo ya se ve', (
    tester,
    phone,
  ) async {
    await _openLeo(tester, phone, 1);
    final view = _viewport(tester);
    final row = tester.getRect(_inPage(find.byType(GiftRow)));
    // Antes del gesto asoma: hay hueco de verdad para la lista.
    expect(view.height, greaterThan(200));
    expect(row.top, lessThan(view.bottom));
  }, size: _phoneLandscape);

  screenTest('sin resultados al filtrar apaisado, sin romperse', (
    tester,
    phone,
  ) async {
    await _openLeo(tester, phone, 1);
    await _reveal(tester, 'Falta envolver');
    await tester.tap(find.text('Falta envolver'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.takeException(), isNull);
    await settle(tester);
    await _reveal(tester, 'Quitar filtros');
    await tester.tap(find.text('Quitar filtros'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.takeException(), isNull);
    await settle(tester);
    expect(_inPage(find.byType(GiftRow)), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, size: _phoneLandscape);

  for (final count in [0, 1, 6]) {
    screenTest('girar y volver con $count regalos: todo como estaba', (
      tester,
      phone,
    ) async {
      await _openLeo(tester, phone, count);
      final header = tester.getRect(_inPage(find.byType(ScreenHeader)));
      final view = _viewport(tester);
      expect(_inPage(find.byType(FoldBox)), findsWidgets);
      for (final size in [_phoneLandscape, _portrait]) {
        tester.view.physicalSize = size;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(tester.takeException(), isNull);
        await settle(tester);
      }
      expect(tester.getRect(_inPage(find.byType(ScreenHeader))), header);
      expect(_viewport(tester), view);
      expect(_folded(tester), 0);
      expect(find.text('Filtros').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  screenTest('con la lista corta apaisada, arrastrar no pliega ni parpadea', (
    tester,
    phone,
  ) async {
    await _openLeo(tester, phone, 2);
    for (final dy in [-300.0, 80.0, -40.0, 300.0]) {
      await tester.dragFrom(_viewport(tester).center, Offset(0, dy));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        expect(_folded(tester), 0);
      }
    }
    await settle(tester);
    expect(tester.takeException(), isNull);
  }, size: _phoneLandscape);

  screenTest(
    'el teclado de una hoja de encima no cambia la forma de la página',
    (tester, phone) async {
      await _openLeo(tester, phone, 1);
      final foldable = _inPage(
        find.byWidgetPredicate((w) => w is FoldBox && w.key != null),
      );
      expect(foldable, findsOneWidget);
      tester.view.viewInsets = const FakeViewPadding(bottom: 420);
      await settle(tester);
      expect(foldable, findsOneWidget);
      tester.view.viewInsets = FakeViewPadding.zero;
      await settle(tester);
      expect(foldable, findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  screenTest(
    'móvil pequeño en vertical con la letra al doble: nada se desborda y se '
    'llega a los regalos',
    (tester, phone) async {
      await _openLeo(tester, phone, 1);
      final first = _inPage(find.byType(GiftRow));
      await _swipeTo(tester, first);
      expect(_whole(tester, first), isTrue);
      expect(tester.takeException(), isNull);
    },
    size: const Size(360, 640),
    textScale: 2,
  );

  for (final (size, scale) in const [
    (Size(390, 844), 1.0),
    (Size(390, 844), 2.0),
    (Size(360, 640), 1.0),
    (Size(360, 640), 1.3),
    (Size(320, 568), 1.0),
  ]) {
    screenTest(
      'en vertical ${size.width.round()}×${size.height.round()} ×$scale el '
      'presupuesto sigue fuera de la lista',
      (tester, phone) async {
        await _openLeo(tester, phone, 1);
        expect(
          _inPage(find.byWidgetPredicate((w) => w is FoldBox && w.key != null)),
          findsOneWidget,
        );
      },
      size: size,
      textScale: scale,
    );
  }

  for (final size in const [Size(800, 1280), Size(1280, 800)]) {
    screenTest('en una tablet ${size.width.round()}×${size.height.round()} el '
        'presupuesto sigue fuera de la lista', (tester, phone) async {
      await _openLeo(tester, phone, 1);
      expect(
        _inPage(find.byWidgetPredicate((w) => w is FoldBox && w.key != null)),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    }, size: size);
  }
}
