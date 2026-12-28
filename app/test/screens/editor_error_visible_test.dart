// Pruebas de iOS de la 1.0.18: guardar no salía y no se veía por qué. Con
// cualquier tamaño, con o sin teclado y con o sin animaciones, después de un
// guardado que no sale se ven el primer campo que falla y su aviso, por encima
// del botón y del teclado.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/wish_plan.dart';
import 'package:regalos/features/family/application/protection_providers.dart'
    show projectedPlansByWishProvider, wishPlanRowsProvider;
import 'package:regalos/features/family/application/wish_providers.dart';
import 'package:regalos/features/gifts/presentation/gift_editor_screen.dart';
import 'package:regalos/features/gifts/presentation/wish_editor.dart';

import '../groups/group_test_support.dart' show severalGroups;
import '../helpers/fonts.dart';
import '../helpers/screens.dart';

const _noPerson = 'Elige para quién es el regalo.';
const _noTitle = 'Escribe qué regalo es.';
const _badPrice = 'Escribe un importe, por ejemplo 12,50.';
const _badLink = 'El enlace de compra no es válido.';

/// Una ventana con sus márgenes y su teclado.
class _Device {
  const _Device(
    this.name,
    this.size,
    this.keyboard, {
    this.padding = EdgeInsets.zero,
  });

  final String name;
  final Size size;
  final double keyboard;
  final EdgeInsets padding;
}

const _landscape17e = _Device(
  '17e apaisado',
  Size(844, 390),
  200,
  padding: EdgeInsets.fromLTRB(47, 0, 47, 21),
);
const _landscapeXR = _Device(
  'XR apaisado',
  Size(896, 414),
  200,
  padding: EdgeInsets.fromLTRB(48, 0, 48, 21),
);
const _portrait17e = _Device(
  '17e en vertical',
  Size(390, 844),
  336,
  padding: EdgeInsets.only(top: 47, bottom: 34),
);
const _iPad = _Device(
  'iPad apaisado',
  Size(1180, 820),
  400,
  padding: EdgeInsets.only(top: 24, bottom: 20),
);
const _android = _Device(
  'Android apaisado',
  Size(915, 412),
  240,
  padding: EdgeInsets.only(top: 40),
);

const _devices = [_landscape17e, _landscapeXR, _portrait17e, _iPad, _android];

FakeViewPadding _padding(WidgetTester tester, EdgeInsets p) {
  final ratio = tester.view.devicePixelRatio;
  return FakeViewPadding(
    left: p.left * ratio,
    top: p.top * ratio,
    right: p.right * ratio,
    bottom: p.bottom * ratio,
  );
}

void _view(WidgetTester tester, _Device device) {
  tester.view.padding = _padding(tester, device.padding);
  tester.view.viewPadding = _padding(tester, device.padding);
  addTearDown(tester.view.resetPadding);
  addTearDown(tester.view.resetViewPadding);
  addTearDown(tester.view.resetViewInsets);
}

/// El teclado sube o baja cuadro a cuadro, como el sistema. Tapa el margen de
/// abajo.
Future<void> _keyboard(WidgetTester tester, _Device device, bool up) async {
  final ratio = tester.view.devicePixelRatio;
  final from = tester.view.viewInsets.bottom / ratio;
  final to = up ? device.keyboard : 0.0;
  if (from == to) return;
  for (var i = 1; i <= 5; i++) {
    final height = from + (to - from) * i / 5;
    tester.view.viewInsets = FakeViewPadding(bottom: height * ratio);
    tester.view.padding = _padding(
      tester,
      height > 0 ? device.padding.copyWith(bottom: 0) : device.padding,
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// El teclado hace lo que haya pedido la app: sube si un campo lo tiene, baja
/// si lo ha soltado.
Future<void> _follow(WidgetTester tester, _Device device) async {
  await settle(tester);
  await _keyboard(tester, device, tester.testTextInput.isVisible);
  await settle(tester);
}

ScrollPosition _position(WidgetTester tester, Finder editor) => tester
    .state<ScrollableState>(
      find
          .descendant(
            of: find.descendant(of: editor, matching: find.byType(ListView)),
            matching: find.byType(Scrollable),
          )
          .first,
    )
    .position;

/// Toca «Guardar», esté fijo abajo o al final del formulario.
Future<void> _save(WidgetTester tester, _Device device, Finder editor) async {
  final save = find.descendant(
    of: editor,
    matching: find.widgetWithText(FilledButton, 'Guardar'),
  );
  if (save.hitTestable().evaluate().isEmpty) {
    final position = _position(tester, editor);
    for (var i = 0; i < 60 && save.hitTestable().evaluate().isEmpty; i++) {
      position.jumpTo(
        (position.pixels + 80).clamp(0, position.maxScrollExtent),
      );
      await tester.pump();
    }
  }
  await tester.tap(save.hitTestable());
  await tester.pump();
  await _follow(tester, device);
}

/// Lo que se ve de la lista del editor: entre la cabecera y el botón, y sobre
/// el teclado.
Rect _visible(WidgetTester tester, _Device device, Finder editor) {
  final list = tester.getRect(
    find.descendant(of: editor, matching: find.byType(ListView)),
  );
  final keyboard = tester.view.viewInsets.bottom / tester.view.devicePixelRatio;
  return Rect.fromLTRB(
    list.left,
    list.top,
    list.right,
    list.bottom.clamp(0, device.size.height - keyboard),
  );
}

/// [message] se ve entero y, si [field] cabe con él, también [field].
void _expectSeen(
  WidgetTester tester,
  _Device device,
  Finder editor,
  Finder field,
  String message,
) {
  expect(tester.takeException(), isNull);
  final text = find.descendant(
    of: editor,
    matching: find.text(message, skipOffstage: false),
    skipOffstage: false,
  );
  final position = _position(tester, editor);
  expect(
    text,
    findsWidgets,
    reason:
        'sin aviso montado, en ${position.pixels}/${position.maxScrollExtent}',
  );
  final box = _visible(tester, device, editor);
  final notice = tester.getRect(text.first);
  expect(
    notice.top,
    greaterThanOrEqualTo(box.top - 0.5),
    reason: '$notice $box',
  );
  expect(
    notice.bottom,
    lessThanOrEqualTo(box.bottom + 0.5),
    reason: 'aviso $notice, visible $box',
  );
  expect(field, findsOneWidget, reason: 'sin campo montado');
  final rect = tester.getRect(field);
  if (rect.height <= box.height) {
    expect(
      rect.top,
      greaterThanOrEqualTo(box.top - 0.5),
      reason: 'campo $rect, visible $box',
    );
    expect(
      rect.bottom,
      lessThanOrEqualTo(box.bottom + 0.5),
      reason: 'campo $rect, visible $box',
    );
  }
}

final _editor = find.byWidgetPredicate(
  (w) => w is GiftEditorScreen || w is WishEditor || w is WishPlanEditor,
);
final _title = find.widgetWithText(TextField, 'Regalo');
final _price = find.widgetWithText(TextField, 'Previsto');

Future<void> _type(
  WidgetTester tester,
  _Device device,
  Finder field,
  String text,
) async {
  if (field.evaluate().isEmpty) {
    final position = _position(tester, _editor);
    position.jumpTo(0);
    await tester.pump();
    while (field.evaluate().isEmpty &&
        position.pixels < position.maxScrollExtent) {
      position.jumpTo(
        (position.pixels + 80).clamp(0, position.maxScrollExtent),
      );
      await tester.pump();
    }
  }
  await tester.ensureVisible(field);
  await tester.pump();
  await tester.tap(field);
  await tester.pump();
  await tester.enterText(field, text);
  await _follow(tester, device);
}

/// Abre el editor de un regalo nuevo y deja el teclado bajado.
Future<Finder> _openGift(
  WidgetTester tester,
  _Device device, {
  String? recipientId = 'leo',
}) async {
  openGiftEditor(
    rootContext(tester),
    recipientId: recipientId,
    chooseRecipient: recipientId == null,
  );
  await settle(tester);
  FocusManager.instance.primaryFocus?.unfocus();
  await settle(tester);
  return find.byType(GiftEditorScreen);
}

Future<void> _top(WidgetTester tester, Finder editor) async {
  _position(tester, editor).jumpTo(0);
  await tester.pump();
}

Future<void> _bottom(WidgetTester tester, Finder editor) async {
  final position = _position(tester, editor);
  for (var i = 0; i < 4; i++) {
    position.jumpTo(position.maxScrollExtent);
    await tester.pump();
  }
}

const _plan = WishPlan(
  planId: 'p1',
  recipientId: 'aritz',
  sourceWishId: 'wbike',
  claimantPersonId: 'nora',
  title: 'Bicicleta roja',
  status: GiftStatus.decided,
  giverId: 'us',
);

void _still(WidgetTester tester) {
  tester.platformDispatcher.accessibilityFeaturesTestValue =
      const FakeAccessibilityFeatures(disableAnimations: true);
  addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
}

void main() {
  setUpAll(loadInter);

  for (final device in _devices) {
    for (final scale in const [1.0, 1.35, 2.0]) {
      for (final (reduce, several) in [
        (false, false),
        (true, false),
        // Con varios grupos el editor de regalo lleva su nombre en la
        // cabecera.
        if (scale != 1.35) (false, true),
      ]) {
        final where =
            '${device.name}, letra $scale'
            '${reduce ? ', sin animaciones' : ''}'
            '${several ? ', con varios grupos' : ''}';
        final groups = several ? severalGroups : <Override>[];

        Future<void> start(WidgetTester tester, phone) async {
          if (reduce) _still(tester);
          await seedSample(tester, phone);
          await pumpRegalos(tester, phone);
        }

        screenTest(
          '$where: un precio mal escrito se ve, guardando desde arriba con el '
          'teclado en «Regalo»',
          (tester, phone) async {
            await start(tester, phone);
            final editor = await _openGift(tester, device);
            _view(tester, device);
            await tester.pump();
            await _type(tester, device, _title, 'Puzle');
            await _type(tester, device, _price, '12..5');
            FocusManager.instance.primaryFocus?.unfocus();
            await _follow(tester, device);
            await _top(tester, editor);
            await tester.tap(_title);
            await tester.pump();
            await _follow(tester, device);
            await _top(tester, editor);
            await _save(tester, device, editor);
            _expectSeen(tester, device, editor, _price, _badPrice);
          },
          size: device.size,
          textScale: scale,
          overrides: groups,
        );

        screenTest(
          '$where: sin persona se ve que falta elegirla',
          (tester, phone) async {
            await start(tester, phone);
            final editor = await _openGift(tester, device, recipientId: null);
            _view(tester, device);
            await tester.pump();
            await _type(tester, device, _title, 'Puzle');
            await _bottom(tester, editor);
            await _save(tester, device, editor);
            _expectSeen(
              tester,
              device,
              editor,
              find.byKey(const ValueKey('recipient-picker')),
              _noPerson,
            );
          },
          size: device.size,
          textScale: scale,
          overrides: groups,
        );

        screenTest(
          '$where: sin título, guardando desde abajo, se ve el aviso',
          (tester, phone) async {
            await start(tester, phone);
            final editor = await _openGift(tester, device);
            _view(tester, device);
            await tester.pump();
            await _bottom(tester, editor);
            await _save(tester, device, editor);
            _expectSeen(tester, device, editor, _title, _noTitle);
          },
          size: device.size,
          textScale: scale,
          overrides: groups,
        );

        // Los editores de deseos no dicen el grupo.
        if (several) continue;

        screenTest(
          '$where: un deseo sin título, guardando desde abajo, se ve el aviso',
          (tester, phone) async {
            await start(tester, phone);
            openWishEditor(rootContext(tester), recipientId: 'aritz');
            await settle(tester);
            FocusManager.instance.primaryFocus?.unfocus();
            await settle(tester);
            final editor = find.byType(WishEditor);
            _view(tester, device);
            await tester.pump();
            await _bottom(tester, editor);
            await _save(tester, device, editor);
            _expectSeen(
              tester,
              device,
              editor,
              find
                  .descendant(of: editor, matching: find.byType(TextField))
                  .first,
              _noTitle,
            );
          },
          size: device.size,
          textScale: scale,
        );

        screenTest(
          '$where: un precio o un enlace mal escritos en un plan se ven',
          (tester, phone) async {
            await start(tester, phone);
            openWishPlanEditor(
              rootContext(tester),
              person: 'aritz',
              plan: _plan,
            );
            await settle(tester);
            final editor = find.byType(WishPlanEditor);
            _view(tester, device);
            await tester.pump();
            final price = find.widgetWithText(TextField, 'Previsto');
            final link = find.widgetWithText(TextField, 'Enlace de compra');
            await _bottom(tester, editor);
            await _type(tester, device, link, 'no es un enlace');
            await _save(tester, device, editor);
            _expectSeen(tester, device, editor, link, _badLink);
            await _type(tester, device, price, '12..5');
            await _bottom(tester, editor);
            await _save(tester, device, editor);
            _expectSeen(tester, device, editor, price, _badPrice);
          },
          size: device.size,
          textScale: scale,
          overrides: [
            wishReaderProvider.overrideWithValue('nora'),
            wishPlanRowsProvider.overrideWith(
              (ref, person) => [
                if (person == 'aritz')
                  const WishPlanRow(
                    recipientId: 'aritz',
                    sourceWishId: 'wbike',
                    state: WishPlanState.claimed,
                    plans: [_plan],
                    wish: null,
                  ),
              ],
            ),
            projectedPlansByWishProvider.overrideWithValue({
              'wbike': [_plan],
            }),
          ],
        );
      }
    }
  }
}
