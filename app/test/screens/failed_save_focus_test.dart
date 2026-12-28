// Guardar sin éxito: el foco va al campo que falla, el aviso va en color de
// error y se quita al corregir, y el teclado que la app cierra no se reabre
// solo. Un editor que se cierra solo con cambios escritos lo dice.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/root_navigator.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/wish_plan.dart';
import 'package:regalos/core/theme/regalos_tokens.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/family_providers.dart';
import 'package:regalos/features/family/presentation/giver_sheet.dart';
import 'package:regalos/features/family/presentation/occasion_sheet.dart';
import 'package:regalos/features/family/presentation/person_sheet.dart';
import 'package:regalos/features/gifts/presentation/gift_editor_screen.dart';
import 'package:regalos/features/gifts/presentation/wish_editor.dart';
import 'package:regalos/features/occasions/presentation/budget_sheet.dart';

import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart';
import '../helpers/other_phone.dart';
import '../helpers/screens.dart';

const _plan = WishPlan(
  planId: 'p1',
  recipientId: 'aritz',
  sourceWishId: 'w1',
  claimantPersonId: 'nora',
  title: 'Bicicleta roja',
  status: GiftStatus.decided,
);

class _Archived extends FamilyController {
  @override
  Future<GiftWriteResult> upsertGiftResult(Gift gift, {Gift? original}) async =>
      GiftWriteResult.giverArchived;
}

/// Si el campo (o el botón) con el foco está dentro de [finder].
bool _focusedIn(WidgetTester tester, Finder finder) {
  final focus = FocusManager.instance.primaryFocus?.context;
  if (focus == null) return false;
  final target = tester.element(finder);
  if (focus == target) return true;
  var inside = false;
  focus.visitAncestorElements((e) {
    inside = e == target;
    return !inside;
  });
  return inside;
}

Future<void> _start(WidgetTester tester, FakePhone phone) async {
  await seedSample(tester, phone);
  await pumpRegalos(tester, phone);
}

Future<void> _save(WidgetTester tester) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await settle(tester);
  final save = find.widgetWithText(FilledButton, 'Guardar');
  await tester.ensureVisible(save);
  await tester.pump();
  await tester.tap(save);
  await settle(tester);
}

Future<void> _keyboard(WidgetTester tester, double from, double to) async {
  final ratio = tester.view.devicePixelRatio;
  for (var i = 1; i <= 5; i++) {
    final height = from + (to - from) * i / 5;
    tester.view.viewInsets = FakeViewPadding(bottom: height * ratio);
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  setUpAll(loadInter);

  screenTest('el deseo sin título: el foco va al título', (tester, phone) async {
    await _start(tester, phone);
    openWishEditor(rootNavigatorKey.currentContext!, recipientId: 'aritz');
    await settle(tester);
    await _save(tester);
    expect(
      _focusedIn(
        tester,
        find
            .descendant(
              of: find.byType(WishEditor),
              matching: find.byType(TextField),
            )
            .first,
      ),
      isTrue,
    );
  });

  screenTest(
    'el plan con un precio que no vale: el foco va a ese precio',
    (tester, phone) async {
      await _start(tester, phone);
      openWishPlanEditor(
        rootNavigatorKey.currentContext!,
        person: 'aritz',
        plan: _plan,
      );
      await settle(tester);
      final actual = find.widgetWithText(TextField, 'Precio real');
      await tester.ensureVisible(actual);
      await tester.enterText(actual, '12..5');
      await _save(tester);
      expect(_focusedIn(tester, actual), isTrue);
      await tester.enterText(actual, '12,5');
      await settle(tester);
      expect(find.text('Escribe un importe, por ejemplo 12,50.'), findsNothing);
    },
    overrides: [
      wishReaderProvider.overrideWithValue('nora'),
      wishPlanRowsProvider.overrideWith(
        (ref, person) => [
          if (person == 'aritz')
            const WishPlanRow(
              recipientId: 'aritz',
              sourceWishId: 'w1',
              state: WishPlanState.claimed,
              plans: [_plan],
              wish: null,
            ),
        ],
      ),
      projectedPlansByWishProvider.overrideWithValue({
        'w1': [_plan],
      }),
    ],
  );

  for (final (name, open, field) in [
    (
      'la persona',
      (BuildContext c) => showPersonSheet(c, defaultColorIndex: 0),
      'Nombre',
    ),
    (
      'quien regala',
      (BuildContext c) => showGiverSheet(c, defaultColorIndex: 0),
      'Nombre',
    ),
    ('la ocasión', (BuildContext c) => showOccasionSheet(c), 'Nombre'),
  ]) {
    screenTest('$name sin nombre: el foco va al nombre', (tester, phone) async {
      await _start(tester, phone);
      open(rootNavigatorKey.currentContext!);
      await settle(tester);
      await _save(tester);
      expect(
        _focusedIn(tester, find.widgetWithText(TextField, field)),
        isTrue,
      );
    });
  }

  screenTest('el presupuesto que no vale: el foco va al importe', (
    tester,
    phone,
  ) async {
    await _start(tester, phone);
    final occasions = phone.container.read(familyViewProvider).occasions;
    showBudgetSheet(
      rootNavigatorKey.currentContext!,
      occasion: occasions.first,
      nameOf: (o) => o.name,
    );
    await settle(tester);
    final field = find.byKey(const ValueKey<String>('budget-sheet-field'));
    await tester.enterText(field, '1.2.3.4,,');
    await _save(tester);
    expect(_focusedIn(tester, field), isTrue);
  });

  screenTest(
    'la ocasión sin fecha: el aviso y el borde van en color de error, con el '
    'foco en el botón de la fecha',
    (tester, phone) async {
      await _start(tester, phone);
      showOccasionSheet(rootNavigatorKey.currentContext!);
      await settle(tester);
      await tester.enterText(
        find.widgetWithText(TextField, 'Nombre'),
        'Merienda',
      );
      await _save(tester);
      final notice = tester.widget<Text>(find.text('Elige una fecha.'));
      final t = RegalosTokens.of(
        tester.element(find.text('Elige una fecha.')),
      );
      expect(notice.style!.color, t.danger);
      final button = find.widgetWithText(OutlinedButton, 'Elegir fecha');
      final side = tester
          .widget<OutlinedButton>(button)
          .style!
          .side!
          .resolve(<WidgetState>{});
      expect(side!.color, t.danger);
      expect(_focusedIn(tester, button), isTrue);
    },
  );

  screenTest('el error del precio se quita en cuanto el importe vale', (
    tester,
    phone,
  ) async {
    await _start(tester, phone);
    openGiftEditor(rootNavigatorKey.currentContext!, recipientId: 'aritz');
    await settle(tester);
    await tester.enterText(
      find.widgetWithText(TextField, 'Regalo'),
      'Cometa',
    );
    final price = find.widgetWithText(TextField, 'Previsto');
    await tester.scrollUntilVisible(
      price,
      80,
      scrollable: find
          .descendant(
            of: find.byType(GiftEditorScreen),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.enterText(price, '12..5');
    await _save(tester);
    expect(find.text('Escribe un importe, por ejemplo 12,50.'), findsOneWidget);
    await tester.enterText(price, '12,5');
    await settle(tester);
    expect(find.text('Escribe un importe, por ejemplo 12,50.'), findsNothing);
  });

  screenTest(
    'apaisado, un guardado que no sale no reabre el teclado al volver arriba',
    (tester, phone) async {
      await _start(tester, phone);
      openGiftEditor(rootNavigatorKey.currentContext!, recipientId: 'aritz');
      await settle(tester);
      final ratio = tester.view.devicePixelRatio;
      tester.view.padding = FakeViewPadding(top: 50 * ratio);
      tester.view.viewPadding = FakeViewPadding(top: 50 * ratio);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      addTearDown(tester.view.resetViewInsets);
      final editor = find.byType(GiftEditorScreen);
      await tester.enterText(
        find.widgetWithText(TextField, 'Regalo'),
        'Cometa',
      );
      await _keyboard(tester, 0, 247);
      await settle(tester);
      final list = find
          .descendant(
            of: find.descendant(of: editor, matching: find.byType(ListView)),
            matching: find.byType(Scrollable),
          )
          .first;
      final save = find.descendant(
        of: editor,
        matching: find.widgetWithText(FilledButton, 'Guardar'),
      );
      await tester.scrollUntilVisible(save, 60, scrollable: list);
      await settle(tester);
      await tester.tap(save);
      await tester.pump();
      expect(tester.testTextInput.isVisible, isFalse);
      await _keyboard(tester, 247, 0);
      await settle(tester);
      tester.state<ScrollableState>(list).position.jumpTo(0);
      await settle(tester);
      expect(find.text('Cometa'), findsOneWidget);
      expect(tester.testTextInput.isVisible, isFalse);
    },
    size: const Size(919, 411),
    overrides: [familyControllerProvider.overrideWith(_Archived.new)],
  );

  for (final typed in const [true, false]) {
    screenTest(
      typed
          ? 'el regalo abierto pasa a quien lo mira con algo escrito: un '
                'diálogo dice que no se ha guardado, sin decir para quién es'
          : 'sin nada escrito basta el aviso',
      (tester, phone) async {
        await _start(tester, phone);
        await driveAsync(
          tester,
          () => phone.container
              .read(familyControllerProvider.notifier)
              .setSelfRecipient('nora'),
        );
        await settle(tester);
        if (find.text('Entendido').evaluate().isNotEmpty) {
          await tester.tap(find.text('Entendido'));
          await settle(tester);
        }
        final gift = phone.container
            .read(familyFullViewProvider)
            .allGifts
            .firstWhere((g) => g.recipientId == 'aritz');
        openGiftEditor(rootNavigatorKey.currentContext!, gift: gift);
        await settle(tester);
        if (typed) {
          await tester.enterText(
            find.widgetWithText(TextField, 'Regalo'),
            'Texto a medias',
          );
        }
        await driveAsync(
          tester,
          () => changedElsewhere(
            phone,
            (doc, clock) => doc.set(clock, Collections.gifts, gift.id, {
              'recipientId': 'nora',
            }),
          ),
        );
        await settle(tester);
        expect(find.byType(GiftEditorScreen), findsNothing);
        expect(find.text('Texto a medias'), findsNothing);
        expect(
          find.text('Este regalo ya no se puede ver en este móvil.'),
          findsOneWidget,
        );
        final lost = find.text('Lo que habías cambiado no se ha guardado.');
        expect(lost, typed ? findsOneWidget : findsNothing);
        expect(find.byType(SnackBar), typed ? findsNothing : findsOneWidget);
      },
    );
  }
}
