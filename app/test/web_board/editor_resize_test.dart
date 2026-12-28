// Estrechar la ventana por debajo de 1280 (o acercar el zoom) desmonta el panel
// del editor: lo escrito y sin guardar pasa a la hoja que usa ese ancho, y al
// ensanchar vuelve al panel. El borrador vive solo en memoria.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/app.dart';
import 'package:regalos/app/root_navigator.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/widgets/picker_field.dart';
import 'package:regalos/features/family/application/family_providers.dart';
import 'package:regalos/features/gifts/presentation/gift_editor_screen.dart';
import 'package:regalos/features/gifts/presentation/wish_editor.dart';
import 'package:regalos/features/web_board/application/gift_editor_panel.dart';
import 'package:regalos/features/web_board/presentation/board_editor_host.dart';
import 'package:regalos/features/web_board/presentation/board_lanes_view.dart';
import 'package:regalos/features/web_device/application/web_app_provider.dart';
import 'package:regalos/features/web_device/application/web_device_providers.dart';
import 'package:regalos/features/web_device/application/web_sync_engine.dart'
    show WebSyncStatus;

import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';
import '../web_device/presentation/gate_test_support.dart';

const _wide = Size(1280, 720);
const _narrow = Size(1000, 720);

List<Override> _web() => [
  webAppProvider.overrideWithValue(true),
  webGateActionsProvider.overrideWithValue(FakeGateActions()),
  webDeviceStateProvider.overrideWithValue(
    const WebDeviceState(
      status: WebSyncStatus.confirmed,
      hasRoots: true,
      setAsideChanges: 0,
      persistenceDenied: false,
    ),
  ),
];

Future<void> _pumpApp(WidgetTester tester, FakePhone phone) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: phone.container,
      child: const RegalosApp(webSession: true),
    ),
  );
  await settle(tester);
}

Future<void> _mount(WidgetTester tester, FakePhone phone) async {
  await seedSample(tester, phone);
  await _pumpApp(tester, phone);
}

Future<void> _resize(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  await settle(tester);
}

/// Lo que hace el bloqueo con PIN de la web (y desconectar el navegador): la
/// app entera se desmonta; al desbloquear se vuelve a montar.
Future<void> _lockAndUnlock(WidgetTester tester, FakePhone phone) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await settle(tester);
  await _pumpApp(tester, phone);
}

final _editor = find.byType(GiftEditorScreen);

final _inPanel = find.descendant(
  of: find.byType(BoardEditorHost),
  matching: find.byType(GiftEditorScreen),
);

Finder get _fields =>
    find.descendant(of: _editor, matching: find.byType(TextField));

List<String> _texts(WidgetTester tester) => [
  for (final field in tester.widgetList<TextField>(_fields))
    field.controller!.text,
];

/// El campo con el foco: su texto y su cursor.
(String, TextSelection)? _focused() {
  final controller = FocusManager.instance.primaryFocus?.context
      ?.findAncestorStateOfType<EditableTextState>()
      ?.widget
      .controller;
  return controller == null ? null : (controller.text, controller.selection);
}

Finder _inEditor(String text) => find.descendant(
  of: _editor,
  matching: find.text(text, skipOffstage: false),
  skipOffstage: false,
);

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder.first);
  await settle(tester);
  await tester.tap(finder.first);
  await settle(tester);
}

Finder _card(String title) => find.descendant(
  of: find.widgetWithText(BoardGiftRow, title),
  matching: find.text(title),
);

/// El selector abierto, en hoja o en desplegable (los tipos son privados).
final _picker = find.byWidgetPredicate((widget) {
  final type = widget.runtimeType.toString();
  return type.startsWith('_PickerSheet<') || type.startsWith('_PickerPanel<');
}, skipOffstage: false);

Iterable<Gift> _gifts(FakePhone phone) =>
    phone.container.read(familyFullViewProvider).allGifts;

bool _discardAsked() =>
    find.text('¿Descartar los cambios?').evaluate().isNotEmpty;

void main() {
  setUpAll(loadInter);

  screenTest(
    'un regalo nuevo a medias pasa a la hoja al estrechar y vuelve al panel al '
    'ensanchar, las veces que haga falta, y se guarda entero',
    (tester, phone) async {
      await _mount(tester, phone);
      openGiftEditor(rootNavigatorKey.currentContext!, recipientId: 'aritz');
      await settle(tester);
      expect(_inPanel, findsOneWidget);
      await tester.enterText(_fields.first, 'Cometa');
      await _tap(tester, _inEditor('Comprado'));
      await _tap(tester, _inEditor('Más detalles'));
      final store = find.descendant(
        of: _editor,
        matching: find.widgetWithText(TextField, 'Tienda'),
      );
      await tester.ensureVisible(store);
      await tester.enterText(store, 'Juguetes Sol');
      tester.widget<TextField>(store).controller!.selection =
          const TextSelection.collapsed(offset: 3);
      await tester.pump();
      final texts = _texts(tester);
      final focused = _focused();
      expect(focused, (
        'Juguetes Sol',
        const TextSelection.collapsed(offset: 3),
      ));

      for (var round = 0; round < 3; round++) {
        await _resize(tester, _narrow);
        expect(find.byType(BoardEditorHost), findsNothing);
        expect(_editor, findsOneWidget, reason: 'hoja $round');
        expect(_texts(tester), texts, reason: 'hoja $round');
        expect(_focused(), focused, reason: 'hoja $round');
        expect(_discardAsked(), isFalse);

        await _resize(tester, _wide);
        expect(_inPanel, findsOneWidget, reason: 'panel $round');
        expect(_editor, findsOneWidget, reason: 'panel $round');
        expect(_texts(tester), texts, reason: 'panel $round');
        expect(_focused(), focused, reason: 'panel $round');
      }

      // Guardar en la hoja: se guarda todo y no vuelve a abrirse nada.
      await _resize(tester, _narrow);
      await _tap(tester, _inEditor('Guardar'));
      expect(_editor, findsNothing);
      final gift = _gifts(phone).singleWhere((g) => g.title == 'Cometa');
      expect(gift.recipientId, 'aritz');
      expect(gift.status, GiftStatus.bought);
      expect(gift.store, 'Juguetes Sol');
      await _resize(tester, _wide);
      expect(_editor, findsNothing);
      expect(tester.takeException(), isNull);
    },
    size: _wide,
    overrides: _web(),
  );

  screenTest(
    'un regalo que ya estaba: en la hoja sigue preguntando antes de descartar y '
    'al guardar en el panel queda lo escrito',
    (tester, phone) async {
      await _mount(tester, phone);
      const title = 'Libro de dinosaurios con solapas';
      await _tap(tester, _card(title));
      await tester.enterText(_fields.first, 'Atlas');

      await _resize(tester, _narrow);
      expect(_texts(tester).first, 'Atlas');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(_discardAsked(), isTrue);
      await _tap(tester, find.text('Seguir editando'));
      expect(_texts(tester).first, 'Atlas');

      await _resize(tester, _wide);
      expect(_inPanel, findsOneWidget);
      await _tap(tester, _inEditor('Guardar'));
      expect(_editor, findsNothing);
      expect(_gifts(phone).singleWhere((g) => g.id == 'g2').title, 'Atlas');

      // Descartado en la hoja: no queda nada que recuperar.
      await _tap(tester, _card('Atlas'));
      await tester.enterText(_fields.first, 'Globo');
      await _resize(tester, _narrow);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      await _tap(tester, find.widgetWithText(FilledButton, 'Descartar'));
      expect(_editor, findsNothing);
      await _resize(tester, _wide);
      expect(_editor, findsNothing);
      expect(_gifts(phone).singleWhere((g) => g.id == 'g2').title, 'Atlas');
    },
    size: _wide,
    overrides: _web(),
  );

  screenTest(
    'con la pregunta de descartar abierta al estrechar, se va y queda el editor',
    (tester, phone) async {
      await _mount(tester, phone);
      await _tap(tester, _card('Libro de dinosaurios con solapas'));
      await tester.enterText(_fields.first, 'Atlas');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(_discardAsked(), isTrue);
      await _resize(tester, _narrow);
      expect(_discardAsked(), isFalse);
      expect(_texts(tester).first, 'Atlas');
      expect(tester.takeException(), isNull);
    },
    size: _wide,
    overrides: _web(),
  );

  // Un selector abierto («Para quién», «Quién regala», la ocasión) no puede
  // quedarse debajo de la hoja que recoge el editor, ni encima de la nada.
  for (final mouse in [false, true]) {
    for (final label in ['Para quién', 'Quién regala', 'Ocasión']) {
      for (final dirty in [true, false]) {
        screenTest(
          'con el selector «$label» abierto (${mouse ? 'con' : 'sin'} ratón, '
          '${dirty ? 'con' : 'sin'} cambios), estrechar no deja nada debajo',
          (tester, phone) async {
            await _mount(tester, phone);
            if (mouse) {
              final pointer = await tester.createGesture(
                kind: PointerDeviceKind.mouse,
              );
              await pointer.addPointer(location: Offset.zero);
              addTearDown(pointer.removePointer);
            }
            openGiftEditor(
              rootNavigatorKey.currentContext!,
              recipientId: 'aritz',
            );
            await settle(tester);
            if (dirty) await tester.enterText(_fields.first, 'Cometa');
            await _tap(
              tester,
              find.ancestor(
                of: _inEditor(label),
                matching: find.byType(PickerField<String>),
              ),
            );
            expect(_picker, findsOneWidget);

            await _resize(tester, _narrow);
            expect(_picker, findsNothing);
            expect(_editor, dirty ? findsOneWidget : findsNothing);
            if (dirty) {
              // La hoja del editor es la de arriba: se escribe y se guarda.
              await tester.enterText(_fields.first, 'Globo');
              await _tap(tester, _inEditor('Guardar'));
              expect(_gifts(phone).map((g) => g.title), contains('Globo'));
            }
            expect(_editor, findsNothing);
            expect(_picker, findsNothing);
            expect(tester.takeException(), isNull);
          },
          size: _wide,
          overrides: _web(),
        );
      }
    }
  }

  // F9 (1.0.18): con la hoja abierta en estrecho, Atrás del navegador movía la
  // pantalla de debajo y la hoja se quedaba.
  screenTest(
    'Atrás del navegador con el editor en hoja: pregunta antes de descartar y '
    'la pantalla de debajo no se mueve',
    (tester, phone) async {
      await _mount(tester, phone);
      final router = phone.container.read(routerProvider);
      router.go('/people');
      await settle(tester);
      final before = router.routeInformationProvider.value;
      router.go('/settings');
      await settle(tester);
      final here = router.state.uri.path;
      await settle(tester);
      openGiftEditor(rootNavigatorKey.currentContext!, recipientId: 'aritz');
      await settle(tester);
      await tester.enterText(_fields.first, 'Cometa');

      Future<void> back() async {
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          'flutter/navigation',
          const JSONMethodCodec().encodeMethodCall(
            MethodCall('pushRouteInformation', {
              'location': before.uri.toString(),
              'state': before.state,
            }),
          ),
          (_) {},
        );
        await settle(tester);
      }

      await back();
      expect(_discardAsked(), isTrue);
      expect(router.state.uri.path, here);
      expect(_editor, findsOneWidget);

      // Otro Atrás cierra la pregunta, no la hoja.
      await back();
      expect(_discardAsked(), isFalse);
      expect(router.state.uri.path, here);
      expect(_texts(tester).first, 'Cometa');

      // Descartado el cambio, Atrás vuelve a navegar como siempre.
      await back();
      await tester.tap(find.text('Descartar'));
      await settle(tester);
      expect(_editor, findsNothing);
      await back();
      expect(router.state.uri.path, before.uri.path);
      expect(tester.takeException(), isNull);
    },
    size: _narrow,
    overrides: _web(),
  );

  // F8 (1.0.18): con un selector abierto en la hoja, al ensanchar el editor se
  // quedaba en la hoja aunque el selector se cerrara después.
  for (final label in ['Para quién', 'Quién regala', 'Ocasión']) {
    screenTest(
      'ensanchar con el selector «$label» abierto en la hoja: al cerrarlo, el '
      'editor vuelve al panel con lo escrito',
      (tester, phone) async {
        await _mount(tester, phone);
        openGiftEditor(rootNavigatorKey.currentContext!, recipientId: 'aritz');
        await settle(tester);
        await tester.enterText(_fields.first, 'Cometa');
        await _resize(tester, _narrow);
        await _tap(
          tester,
          find.ancestor(
            of: _inEditor(label),
            matching: find.byType(PickerField<String>),
          ),
        );
        expect(_picker, findsOneWidget);

        await _resize(tester, _wide);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await settle(tester);

        expect(_picker, findsNothing);
        expect(_inPanel, findsOneWidget);
        expect(_editor, findsOneWidget);
        expect(_texts(tester).first, 'Cometa');
        expect(tester.takeException(), isNull);
      },
      size: _wide,
      overrides: _web(),
    );
  }

  screenTest(
    'sin cambios, al estrechar el panel se cierra como siempre',
    (tester, phone) async {
      await _mount(tester, phone);
      await _tap(tester, _card('Libro de dinosaurios con solapas'));
      await _resize(tester, _narrow);
      expect(_editor, findsNothing);
      await _resize(tester, _wide);
      expect(_editor, findsNothing);
    },
    size: _wide,
    overrides: _web(),
  );

  screenTest(
    'el bloqueo descarta el borrador, esté en el panel o en la hoja',
    (tester, phone) async {
      await _mount(tester, phone);
      final panel = phone.container.read(giftEditorPanelProvider);
      for (final size in [_wide, _narrow]) {
        await _resize(tester, _wide);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
        await settle(tester);
        await tester.enterText(_fields.first, 'Cometa');
        await _resize(tester, size);
        expect(_editor, findsOneWidget);

        await _lockAndUnlock(tester, phone);
        expect(_editor, findsNothing, reason: '$size');
        expect(panel.isOpen, isFalse);
        await _resize(tester, _narrow);
        expect(_editor, findsNothing, reason: '$size estrecha');
        await _resize(tester, _wide);
        expect(_editor, findsNothing, reason: '$size ancha');
      }
      expect(tester.takeException(), isNull);
    },
    size: _wide,
    overrides: _web(),
  );

  screenTest(
    'un editor abierto ya estrecho sigue en su hoja al ensanchar',
    (tester, phone) async {
      await _mount(tester, phone);
      await _resize(tester, _narrow);
      phone.container.read(routerProvider).go('/people/aritz');
      await settle(tester);
      await _tap(tester, find.text('Patinete'));
      await tester.enterText(_fields.first, 'Cometa');
      await _resize(tester, _wide);
      expect(_inPanel, findsNothing);
      expect(_texts(tester).first, 'Cometa');
      await _resize(tester, _narrow);
      expect(_texts(tester).first, 'Cometa');
    },
    size: _wide,
    overrides: _web(),
  );

  screenTest(
    'el editor de un deseo conserva lo escrito al cruzar en los dos sentidos',
    (tester, phone) async {
      await _mount(tester, phone);
      for (final (from, to) in [(_wide, _narrow), (_narrow, _wide)]) {
        await _resize(tester, from);
        openWishEditor(rootNavigatorKey.currentContext!, recipientId: 'aritz');
        await settle(tester);
        final title = find
            .descendant(
              of: find.byType(WishEditor),
              matching: find.byType(TextField),
            )
            .first;
        await tester.enterText(title, 'Telescopio');
        for (final size in [to, from, to]) {
          await _resize(tester, size);
          expect(
            tester.widget<TextField>(title).controller!.text,
            'Telescopio',
          );
        }
        // La pantalla de debajo cambia y se queda con el foco: se vuelve al
        // campo como lo haría quien escribe.
        await _tap(tester, title);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await settle(tester);
        await _tap(tester, find.widgetWithText(FilledButton, 'Descartar'));
        expect(find.byType(WishEditor), findsNothing);
      }
      expect(tester.takeException(), isNull);
    },
    size: _wide,
    overrides: _web(),
  );
}
