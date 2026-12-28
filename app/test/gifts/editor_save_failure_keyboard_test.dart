// QA 1.0.17: apaisado con el teclado acoplado quedan unos 90 puntos de hoja.
// Si guardar falla, el motivo se tiene que poder leer entero y lo escrito no se
// pierde.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/root_navigator.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/protected_doc.dart'
    show ProtectedPersonException, ProtectedPersonReason;
import 'package:regalos/core/sync/wish.dart';
import 'package:regalos/core/sync/wish_plan.dart';
import 'package:regalos/core/widgets/sheet_parts.dart' show WarningBox;
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/protection_providers.dart'
    show projectedPlansByWishProvider, wishPlanRowsProvider;
import 'package:regalos/features/family/application/wish_providers.dart';
import 'package:regalos/features/family/application/wish_service.dart';
import 'package:regalos/features/gifts/presentation/gift_editor_screen.dart';
import 'package:regalos/features/gifts/presentation/wish_editor.dart';

import '../helpers/fonts.dart';
import '../helpers/screens.dart';

const _phone = Size(923, 411);
const _statusBar = 53.0;
const _docked = 252.0;

/// Cómo falla el próximo guardado de un regalo.
enum _Fail { none, throws, rejected, protected }

class _Family extends FamilyController {
  static _Fail fail = _Fail.none;

  @override
  Future<GiftWriteResult> upsertGiftResult(Gift gift, {Gift? original}) async {
    switch (fail) {
      case _Fail.none:
        return super.upsertGiftResult(gift, original: original);
      case _Fail.throws:
        throw StateError('disco lleno');
      case _Fail.rejected:
        return GiftWriteResult.recipientUnavailable;
      case _Fail.protected:
        throw ProtectedPersonException(
          gift.recipientId,
          reason: ProtectedPersonReason.protectedPerson,
        );
    }
  }
}

/// Un servicio de deseos que no guarda y dice por qué.
class _Wishes implements WishService {
  WishProblem problem = WishProblem.failed;

  /// Si el guardado revienta en vez de decir por qué.
  bool throws = false;

  @override
  bool get canSuggest => true;

  @override
  bool get canConvertPlan => true;

  @override
  Future<WishResult> createOwn(VisibleWishPatch patch) async {
    if (throws) throw StateError('disco lleno');
    return WishResult.failed(problem);
  }

  @override
  Future<WishResult> suggest(String recipientId, VisibleWishPatch patch) async {
    if (throws) throw StateError('disco lleno');
    return WishResult.failed(problem);
  }

  @override
  Future<WishResult> editPlan(
    String person,
    String planId,
    PrivatePlanPatch patch,
  ) async => WishResult.failed(problem);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _wishes = _Wishes();

const _plan = WishPlan(
  planId: 'p1',
  recipientId: 'aritz',
  sourceWishId: 'wbike',
  claimantPersonId: 'nora',
  title: 'Bicicleta roja',
  status: GiftStatus.decided,
  giverId: 'us',
);

void _view(WidgetTester tester) {
  final ratio = tester.view.devicePixelRatio;
  tester.view.padding = FakeViewPadding(top: _statusBar * ratio);
  tester.view.viewPadding = FakeViewPadding(top: _statusBar * ratio);
  addTearDown(tester.view.resetPadding);
  addTearDown(tester.view.resetViewPadding);
  addTearDown(tester.view.resetViewInsets);
}

/// El teclado sube o baja cuadro a cuadro, como el sistema.
Future<void> _keyboard(WidgetTester tester, double from, double to) async {
  final ratio = tester.view.devicePixelRatio;
  for (var i = 1; i <= 5; i++) {
    final height = from + (to - from) * i / 5;
    tester.view.viewInsets = FakeViewPadding(bottom: height * ratio);
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Escribe en [field] con el teclado abierto, toca «Guardar» y, si la app
/// cierra el teclado, lo baja. Devuelve si lo ha cerrado.
Future<bool> _typeAndSave(
  WidgetTester tester,
  Finder editor,
  Finder field, {
  double keyboard = _docked,
  String typed = 'Cometa',
}) async {
  await tester.ensureVisible(field);
  await tester.pump();
  await tester.tap(field);
  await tester.pump();
  await tester.enterText(field, typed);
  await _keyboard(tester, 0, keyboard);
  await settle(tester);
  final save = find.descendant(
    of: editor,
    matching: find.widgetWithText(FilledButton, 'Guardar'),
  );
  if (save.hitTestable().evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      save,
      60,
      scrollable: find
          .descendant(
            of: find.descendant(of: editor, matching: find.byType(ListView)),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await settle(tester);
  }
  await tester.tap(save);
  await tester.pump();
  final closed = !tester.testTextInput.isVisible;
  if (closed) await _keyboard(tester, keyboard, 0);
  await settle(tester);
  return closed;
}

/// [notice] se ve entero entre la barra de estado y el teclado, o el borde de
/// abajo si ya no está, y lo escrito sigue ahí.
void _expectReadable(
  WidgetTester tester,
  Finder editor,
  Finder notice, {
  required bool keyboardClosed,
}) {
  expect(tester.takeException(), isNull);
  expect(editor, findsOneWidget);
  expect(notice, findsOneWidget);
  final rect = tester.getRect(notice);
  final bottom = _phone.height - (keyboardClosed ? 0 : _docked);
  expect(rect.top, greaterThanOrEqualTo(_statusBar + 12), reason: '$rect');
  expect(rect.bottom, lessThanOrEqualTo(bottom), reason: '$rect');
}

Future<Finder> _openGift(WidgetTester tester) async {
  openGiftEditor(rootNavigatorKey.currentContext!, recipientId: 'aritz');
  await settle(tester);
  return find.byType(GiftEditorScreen);
}

Future<Finder> _openWish(WidgetTester tester) async {
  openWishEditor(rootNavigatorKey.currentContext!, recipientId: 'aritz');
  await settle(tester);
  return find.byType(WishEditor);
}

final _giftTitle = find.widgetWithText(TextField, 'Regalo');
Finder _wishTitle(Finder editor) =>
    find.descendant(of: editor, matching: find.byType(TextField)).first;

const _giftNotices = {
  _Fail.throws: 'No se ha podido guardar el regalo',
  _Fail.rejected: 'No se ha guardado: la persona que iba a recibir',
  // El aviso de este va en el formulario, no en un aviso flotante.
  _Fail.protected: null,
};

const _wishNotices = {
  WishProblem.failed: 'No se ha podido guardar. Inténtalo',
  WishProblem.waitingApproval: 'Este dispositivo espera la aprobación',
};

void main() {
  setUpAll(loadInter);

  final overrides = [
    familyControllerProvider.overrideWith(_Family.new),
    wishServiceProvider.overrideWithValue(_wishes),
  ];

  for (final scale in const [1.0, 2.0]) {
    for (final MapEntry(key: fail, value: text) in _giftNotices.entries) {
      screenTest(
        'a letra $scale, el fallo «${fail.name}» de un regalo se lee y no '
        'pierde lo escrito',
        (tester, phone) async {
          _Family.fail = _Fail.none;
          await seedSample(tester, phone);
          await pumpRegalos(tester, phone);
          final editor = await _openGift(tester);
          _view(tester);
          await tester.pump();
          _Family.fail = fail;
          addTearDown(() => _Family.fail = _Fail.none);
          final closed = await _typeAndSave(tester, editor, _giftTitle);
          _expectReadable(
            tester,
            editor,
            find.descendant(
              of: editor,
              matching: text == null
                  ? find.byType(WarningBox)
                  : find.textContaining(text),
            ),
            keyboardClosed: closed,
          );
          await tester.scrollUntilVisible(
            _giftTitle,
            -60,
            scrollable: find
                .descendant(of: editor, matching: find.byType(Scrollable))
                .first,
          );
          expect(find.text('Cometa'), findsOneWidget);
        },
        size: _phone,
        textScale: scale,
        overrides: overrides,
      );
    }

    for (final MapEntry(key: problem, value: text) in _wishNotices.entries) {
      screenTest(
        'a letra $scale, el fallo «${problem.name}» de un deseo se lee y no '
        'pierde lo escrito',
        (tester, phone) async {
          _wishes.problem = problem;
          await seedSample(tester, phone);
          await pumpRegalos(tester, phone);
          final editor = await _openWish(tester);
          _view(tester);
          await tester.pump();
          final closed = await _typeAndSave(tester, editor, _wishTitle(editor));
          _expectReadable(
            tester,
            editor,
            find.descendant(of: editor, matching: find.textContaining(text)),
            keyboardClosed: closed,
          );
          await tester.scrollUntilVisible(
            find.text('Cometa'),
            -60,
            scrollable: find
                .descendant(of: editor, matching: find.byType(Scrollable))
                .first,
          );
          expect(find.text('Cometa'), findsOneWidget);
        },
        size: _phone,
        textScale: scale,
        overrides: overrides,
      );
    }
  }

  screenTest(
    'a letra 2.0, el fallo de un plan sobre un deseo se lee',
    (tester, phone) async {
      _wishes.problem = WishProblem.failed;
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      openWishPlanEditor(
        rootNavigatorKey.currentContext!,
        person: 'aritz',
        plan: _plan,
      );
      await settle(tester);
      final editor = find.byType(WishPlanEditor);
      _view(tester);
      await tester.pump();
      final field = find
          .descendant(of: editor, matching: find.byType(TextField))
          .first;
      final closed = await _typeAndSave(tester, editor, field, typed: '30');
      _expectReadable(
        tester,
        editor,
        find.descendant(
          of: editor,
          matching: find.textContaining('No se ha podido guardar'),
        ),
        keyboardClosed: closed,
      );
      await tester.scrollUntilVisible(
        find.text('30'),
        -60,
        scrollable: find
            .descendant(of: editor, matching: find.byType(Scrollable))
            .first,
      );
      expect(find.text('30'), findsOneWidget);
    },
    size: _phone,
    textScale: 2,
    overrides: [
      ...overrides,
      // Quien lo ha cogido, con el plan a la vista.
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

  // El editor de regalo también apunta deseos (visibles para su persona): si
  // eso revienta, se dice y el editor no se queda «guardando».
  screenTest(
    'un deseo que revienta desde el editor de regalo se dice y deja reintentar',
    (tester, phone) async {
      _wishes.throws = true;
      addTearDown(() => _wishes.throws = false);
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      openGiftEditor(
        rootNavigatorKey.currentContext!,
        recipientId: 'aritz',
        suggestVisible: true,
      );
      await settle(tester);
      final editor = find.byType(GiftEditorScreen);
      _view(tester);
      await tester.pump();
      final field = find
          .descendant(of: editor, matching: find.byType(TextField))
          .first;
      final closed = await _typeAndSave(tester, editor, field);
      _expectReadable(
        tester,
        editor,
        find.descendant(
          of: editor,
          matching: find.textContaining('No se ha podido guardar'),
        ),
        keyboardClosed: closed,
      );
      final save = tester.widget<FilledButton>(
        find.descendant(
          of: editor,
          matching: find.widgetWithText(FilledButton, 'Guardar'),
        ),
      );
      expect(save.onPressed, isNotNull);
      // Al volver arriba, lo escrito sigue y el teclado no se reabre solo.
      await tester.scrollUntilVisible(
        find.text('Cometa'),
        -60,
        scrollable: find
            .descendant(of: editor, matching: find.byType(Scrollable))
            .first,
      );
      await settle(tester);
      expect(find.text('Cometa'), findsOneWidget);
      expect(tester.testTextInput.isVisible, !closed);
    },
    size: _phone,
    overrides: [
      ...overrides,
      canSuggestWishProvider.overrideWith((ref, person) => true),
    ],
  );

  // En vertical hay sitio de sobra: el teclado se queda como estaba.
  screenTest(
    'en vertical, el aviso de un regalo sale sin cerrar el teclado',
    (tester, phone) async {
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      final editor = await _openGift(tester);
      _Family.fail = _Fail.throws;
      addTearDown(() => _Family.fail = _Fail.none);
      addTearDown(tester.view.resetViewInsets);
      final closed = await _typeAndSave(
        tester,
        editor,
        _giftTitle,
        keyboard: 300,
      );
      expect(closed, isFalse);
      expect(
        find.descendant(
          of: editor,
          matching: find.textContaining('No se ha podido guardar el regalo'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
    overrides: overrides,
  );

  screenTest(
    'en vertical, el aviso de un deseo sale sin cerrar el teclado',
    (tester, phone) async {
      _wishes.problem = WishProblem.failed;
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      final editor = await _openWish(tester);
      addTearDown(tester.view.resetViewInsets);
      final closed = await _typeAndSave(
        tester,
        editor,
        _wishTitle(editor),
        keyboard: 300,
      );
      expect(closed, isFalse);
      expect(
        find.descendant(
          of: editor,
          matching: find.textContaining('No se ha podido guardar. Inténtalo'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
    overrides: overrides,
  );
}
