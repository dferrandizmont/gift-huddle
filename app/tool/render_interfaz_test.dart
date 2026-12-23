// Capturas de las pantallas de la interfaz 1.1 (móvil claro, oscuro y con
// letra ×2; tablet en las dos orientaciones), con datos de muestra y las
// fuentes de la app.
// Ejecutar: flutter test tool/render_interfaz_test.dart
// Variables: SHOTS_OUT (carpeta de salida; por defecto build/screens/interfaz),
// SHOTS_ONLY (nombres de pantalla separados por comas) y SHOTS_VARIANTS
// (variantes separadas por comas). Está fuera de test/ para que la suite
// normal no escriba estas capturas.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/app.dart';
import 'package:regalos/core/sync/wish.dart';
import 'package:regalos/core/sync/wish_plan.dart';
import 'package:regalos/core/widgets/settings_row.dart';
import 'package:regalos/features/family/application/family_providers.dart';
import 'package:regalos/features/recovery/presentation/recovery_screen.dart';
import 'package:regalos/features/sync/application/recovery_providers.dart';

import '../test/helpers/fake_recovery.dart';
import '../test/helpers/memory_stores.dart';
import '../test/helpers/screens.dart';

String get _out =>
    Platform.environment['SHOTS_OUT'] ?? 'build/screens/interfaz';

bool _wanted(String env, String value) {
  final only = Platform.environment[env];
  return only == null || only.split(',').contains(value);
}

/// Una variante de captura: ventana, letra y tema.
class _Variant {
  const _Variant(
    this.name,
    this.size, {
    this.textScale = 1,
    this.brightness = Brightness.light,
    this.pixelRatio = 2,
  });

  final String name;
  final Size size;
  final double textScale;
  final Brightness brightness;
  final double pixelRatio;

  bool get tablet => size.width >= 600;
}

const _variants = [
  _Variant('movil', Size(390, 844)),
  _Variant('movil-oscuro', Size(390, 844), brightness: Brightness.dark),
  _Variant('movil-x2', Size(390, 844), textScale: 2),
  _Variant('tablet-vertical', Size(800, 1280), pixelRatio: 1),
  _Variant('tablet-horizontal', Size(1280, 800), pixelRatio: 1),
];

Future<void> _loadFonts() async {
  final flutterRoot =
      Platform.environment['FLUTTER_ROOT'] ??
      File(Platform.resolvedExecutable).parent.parent.parent.parent.path;
  final dir = '$flutterRoot/bin/cache/artifacts/material_fonts';
  final roboto = FontLoader('Roboto');
  for (final f in const ['regular', 'medium', 'bold']) {
    final bytes = File('$dir/roboto-$f.ttf').readAsBytesSync();
    roboto.addFont(Future.value(ByteData.sublistView(bytes)));
  }
  await roboto.load();
  final inter = FontLoader('Inter');
  for (final f in const ['Regular', 'Medium', 'SemiBold', 'Bold']) {
    final bytes = File('assets/fonts/inter/Inter-$f.ttf').readAsBytesSync();
    inter.addFont(Future.value(ByteData.sublistView(bytes)));
  }
  await inter.load();
  final icons = FontLoader('MaterialIcons')
    ..addFont(
      Future.value(
        ByteData.sublistView(
          File('$dir/materialicons-regular.otf').readAsBytesSync(),
        ),
      ),
    );
  await icons.load();
}

Future<void> _capture(
  WidgetTester tester,
  _Variant variant,
  String name,
) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pump();
  final boundary = tester.renderObject(
    find.byKey(const ValueKey('shot')),
  ) as RenderRepaintBoundary;
  final bytes = await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: variant.pixelRatio);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data!.buffer.asUint8List();
  });
  File('$_out/$name-${variant.name}.png')
    ..createSync(recursive: true)
    ..writeAsBytesSync(bytes!);
}

Future<void> _pump(WidgetTester tester, FakePhone phone) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: phone.container,
      child: const RepaintBoundary(key: ValueKey('shot'), child: RegalosApp()),
    ),
  );
  await settle(tester);
}

Wish _wish(String id, String title, String occasion, {String? size}) => Wish(
  id: id,
  recipientId: 'nora',
  authorPersonId: 'nora',
  suggested: false,
  title: title,
  year: 2026,
  occasionId: occasion,
  size: size,
);

/// Siete deseos sin coger de Nora para Reyes y dos para Papá Noel.
final List<Wish> _wishes = [
  _wish('w1', 'Bicicleta con ruedines', 'seed-kings', size: '14'),
  _wish('w2', 'Caja de acuarelas', 'seed-kings'),
  _wish('w3', 'Disfraz de astronauta', 'seed-kings', size: '4'),
  _wish('w4', 'Granja de animales', 'seed-kings'),
  _wish('w5', 'Mochila pequeña', 'seed-kings'),
  _wish('w6', 'Pelota de playa', 'seed-kings'),
  _wish('w7', 'Zapatillas con luces', 'seed-kings', size: '27'),
  _wish('w8', 'Cometa de colores', 'seed-santa'),
  _wish('w9', 'Libro de volcanes', 'seed-santa'),
];

/// Aritz mira la lista de Nora y puede coger sus deseos.
List<Override> _wishOverrides() => [
  wishReaderProvider.overrideWithValue('aritz'),
  visibleWishesForProvider.overrideWith(
    (ref, person) => [
      for (final w in _wishes)
        if (w.recipientId == person) w,
    ],
  ),
  wishPlanRowsProvider.overrideWith(
    (ref, person) => [
      for (final w in _wishes)
        if (w.recipientId == person)
          WishPlanRow(
            recipientId: person,
            sourceWishId: w.id,
            state: WishPlanState.available,
            plans: const [],
            wish: w,
          ),
    ],
  ),
];

/// Una pantalla en cada variante que pida.
void _screen(
  String name,
  Future<void> Function(
    WidgetTester tester,
    FakePhone phone,
    _Variant variant,
    Future<void> Function(String name) shot,
  )
  body, {
  List<Override> Function()? overrides,
}) {
  if (!_wanted('SHOTS_ONLY', name)) return;
  for (final variant in _variants) {
    if (!_wanted('SHOTS_VARIANTS', variant.name)) continue;
    screenTest(
      '$name ${variant.name}',
      (tester, phone) async {
        debugDisableShadows = false;
        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.alwaysTouch;
        try {
          await body(
            tester,
            phone,
            variant,
            (shot) => _capture(tester, variant, shot),
          );
        } finally {
          debugDisableShadows = true;
        }
      },
      size: variant.size,
      textScale: variant.textScale,
      brightness: variant.brightness,
      overrides: overrides?.call() ?? const <Override>[],
    );
  }
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder.first);
  await tester.pump();
  await tester.tap(finder.first);
  await settle(tester);
}

Future<void> _openTab(WidgetTester tester, String label) =>
    _tap(tester, find.text(label).hitTestable().last);

/// La lista vertical que se ve en la mitad derecha de la ventana.
ScrollPosition _mainList(WidgetTester tester) {
  final lists = find
      .byWidgetPredicate(
        (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
      )
      .hitTestable();
  return tester.state<ScrollableState>(lists.last).position;
}

void main() {
  setUpAll(_loadFonts);

  _screen('personas', (tester, phone, variant, shot) async {
    await seedSample(tester, phone);
    await _pump(tester, phone);
    await shot('personas');
  });

  _screen('persona-deseos', (tester, phone, variant, shot) async {
    await seedSample(tester, phone);
    await _pump(tester, phone);
    await _tap(tester, find.text('Nora'));
    await shot('persona-deseos');
    final list = _mainList(tester);
    list.jumpTo((list.maxScrollExtent).clamp(0, 330));
    await settle(tester);
    await shot('persona-deseos-abajo');
  }, overrides: _wishOverrides);

  _screen('reparto', (tester, phone, variant, shot) async {
    await seedSample(tester, phone);
    await _pump(tester, phone);
    await _openTab(tester, 'Reparto');
    if (find.text('Todas').evaluate().isNotEmpty) {
      await _tap(tester, find.text('Todas'));
    }
    await shot('reparto-rejilla');
    await _tap(tester, find.bySemanticsLabel('Por ocasión'));
    await shot('reparto-ocasion');
  });

  _screen('reparto-6', (tester, phone, variant, shot) async {
    await seedSample(tester, phone, extraPeople: 3);
    await _pump(tester, phone);
    await _openTab(tester, 'Reparto');
    if (find.text('Todas').evaluate().isNotEmpty) {
      await _tap(tester, find.text('Todas'));
    }
    await shot('reparto-rejilla-6');
  });

  _screen('ajustes', (tester, phone, variant, shot) async {
    await seedSample(tester, phone);
    await _pump(tester, phone);
    await _openTab(tester, 'Ajustes');
    await shot('ajustes');
    await _tap(tester, find.widgetWithText(SettingsRow, 'Este móvil es de'));
    await shot('ajustes-de-quien');
  });

  _screen('ajustes-detalle', (tester, phone, variant, shot) async {
    await seedSample(tester, phone);
    await _pump(tester, phone);
    await _openTab(tester, 'Ajustes');
    await _tap(tester, find.widgetWithText(SettingsRow, 'Personas'));
    await shot('ajustes-personas');
  });

  _screen(
    'recuperacion',
    (tester, phone, variant, shot) async {
      await seedSample(tester, phone);
      await _pump(tester, phone);
      await _openTab(tester, 'Ajustes');
      await _tap(
        tester,
        find.widgetWithText(SettingsRow, 'Código de recuperación'),
      );
      await shot('recuperacion');
      final how = find.descendant(
        of: find.byType(RecoveryScreen),
        matching: find.text('Cómo funciona'),
      );
      if (how.evaluate().isNotEmpty) {
        await _tap(tester, how);
        await shot('recuperacion-abierta');
      }
    },
    overrides: () => [
      recoveryApplicationProvider.overrideWith(FakeRecovery.new),
    ],
  );
}
