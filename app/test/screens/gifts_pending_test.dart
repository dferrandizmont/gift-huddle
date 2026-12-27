// Mientras el móvil comprueba un cambio en los móviles de la familia los
// regalos se retienen, y las pantallas decían que no había ninguno (parecían
// perdidos). Ahora ninguna dice «no hay regalos», enseña ceros ni «todo
// comprado» si no está listo: espera 300 ms, dice que se actualiza o que no se
// puede leer, y vuelve sin pasar por el vacío.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/family/application/protection_providers.dart';
import 'package:regalos/features/lock/application/lock_controller.dart';

import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';

class _Reading extends Notifier<GiftsReadState> {
  @override
  GiftsReadState build() => GiftsReadState.ready;

  void set(GiftsReadState value) => state = value;
}

final _reading = NotifierProvider<_Reading, GiftsReadState>(_Reading.new);

final _overrides = [
  giftsReadStateProvider.overrideWith((ref) => ref.watch(_reading)),
];

const _updating = 'Actualizando la lista…';
const _unavailable = 'Ahora no se puede leer la lista';
const _notDeleted = 'Los regalos no se han borrado';

/// Lo que no puede decir ninguna pantalla mientras no está lista.
final _emptyTexts = <Pattern>[
  'Sin regalos',
  'Aún no hay regalos para',
  'Sin regalos todavía',
  'Todavía no hay regalos',
  'Nada todavía en',
  'Nada en ',
  'No hay compras pendientes',
  'Ningún regalo coincide',
  'todo comprado',
  'Todo comprado para',
  'Aún no has apuntado ningún deseo',
  'nada todavía, añadir regalo',
  RegExp(r'(^|\s)0\s?€'),
  RegExp(r'(^|\s)0 por comprar'),
];

bool _painted(Element element) {
  var painted = true;
  element.visitAncestorElements((ancestor) {
    final widget = ancestor.widget;
    if (widget is Visibility && !widget.visible) {
      painted = false;
      return false;
    }
    return true;
  });
  return painted;
}

/// Los textos que se ven (no los que guardan su sitio sin pintarse).
List<String> _visibleTexts() => [
  for (final element in find.byType(RichText).evaluate())
    if (_painted(element)) (element.widget as RichText).text.toPlainText(),
];

void _expectNoEmpty(WidgetTester tester, String where) {
  final texts = _visibleTexts();
  for (final pattern in _emptyTexts) {
    expect(
      texts.where((t) => t.contains(pattern)),
      isEmpty,
      reason: '$where: «$pattern»',
    );
  }
  for (final pattern in const [
    'Sin regalos',
    'nada todavía',
    'todo comprado',
  ]) {
    expect(
      find.semantics.byLabel(RegExp(pattern)),
      findsNothing,
      reason: '$where (lector de pantalla): «$pattern»',
    );
  }
}

/// Avanza el reloj de la prueba sin esperar a que todo pare (el indicador de
/// «actualizando» no para nunca).
Future<void> _advance(
  WidgetTester tester, [
  Duration time = const Duration(milliseconds: 900),
]) async {
  await tester.pump();
  for (var left = time; left > Duration.zero;) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    const step = Duration(milliseconds: 150);
    await tester.pump(left < step ? left : step);
    left -= step;
  }
}

void _set(FakePhone phone, GiftsReadState state) =>
    phone.container.read(_reading.notifier).set(state);

Future<void> _go(WidgetTester tester, FakePhone phone, String path) async {
  phone.container.read(routerProvider).go(path);
  await _advance(tester);
}

/// Las personas y las ocasiones, sin ningún regalo: como se queda la lista
/// cuando se retiene todo.
Future<void> _seedEmpty(WidgetTester tester, FakePhone phone) async {
  await tester.runAsync(() async {
    final family = familyOf(phone);
    await family.createFamily(deviceName: 'Móvil de prueba');
    for (final (id, name, color) in const [
      ('aritz', 'Aritz', 0),
      ('nora', 'Nora', 4),
    ]) {
      await family.upsertRecipient(
        Recipient(id: id, name: name, colorIndex: color, archived: false),
      );
    }
    await family.upsertGiver(
      const Giver(
        id: 'us',
        name: 'Nosotros',
        colorIndex: 0,
        householdPays: true,
        archived: false,
      ),
    );
    await family.seedDefaultOccasions('ES-CT');
    await phone.container.read(lockControllerProvider.notifier).skipSetup();
  });
}

const _paths = [
  '/people',
  '/people/aritz',
  '/occasions',
  '/occasions/seed-kings',
  '/occasions/budget',
  '/family',
];

Future<void> _walk(
  WidgetTester tester,
  FakePhone phone, {
  required void Function(String where) check,
  String? scrollFor,
}) async {
  // Con letra grande lo que se busca puede caer bajo el pliegue, en una lista
  // que aún no lo ha construido: se baja hasta él.
  Future<void> reveal() async {
    if (scrollFor == null) {
      return;
    }
    for (var i = 0; i < 6; i++) {
      if (find.textContaining(scrollFor).evaluate().isNotEmpty) {
        return;
      }
      await tester.drag(
        find.byType(Scrollable).hitTestable().first,
        const Offset(0, -200),
        warnIfMissed: false,
      );
      await _advance(tester, const Duration(milliseconds: 300));
    }
  }

  for (final path in _paths) {
    await _go(tester, phone, path);
    await reveal();
    check(path);
  }
  await tester.tap(find.bySemanticsLabel('Por ocasión'));
  await _advance(tester);
  await reveal();
  check('/family por ocasión');
}

/// Los avisos vivos que oye el lector de pantalla con ese texto.
int _liveRegions(String label) => find.semantics
    .byPredicate(
      (node) => node.flagsCollection.isLiveRegion && node.label.contains(label),
    )
    .evaluate()
    .length;

void main() {
  for (final (name, size, scale) in [
    ('móvil', const Size(390, 844), 1.0),
    ('móvil pequeño con la letra al máximo', const Size(320, 568), 2.0),
    ('tablet de dos paneles', const Size(1280, 800), 1.0),
  ]) {
    screenTest(
      'en $name, actualizando ninguna pantalla dice que no hay regalos',
      (tester, phone) async {
        await _seedEmpty(tester, phone);
        await pumpRegalos(tester, phone);
        _set(phone, GiftsReadState.updating);
        await _walk(
          tester,
          phone,
          scrollFor: 'Actualizando',
          check: (where) {
            _expectNoEmpty(tester, where);
            expect(
              find.textContaining('Actualizando'),
              findsWidgets,
              reason: where,
            );
            expect(tester.takeException(), isNull, reason: where);
          },
        );
        _set(phone, GiftsReadState.ready);
        await settle(tester);
      },
      size: size,
      textScale: scale,
      overrides: _overrides,
    );

    screenTest(
      'en $name, sin poder leer se dice que los regalos no se han borrado',
      (tester, phone) async {
        await _seedEmpty(tester, phone);
        await pumpRegalos(tester, phone);
        _set(phone, GiftsReadState.unavailable);
        await _walk(
          tester,
          phone,
          check: (where) {
            _expectNoEmpty(tester, where);
            expect(
              find.textContaining(_unavailable, skipOffstage: false),
              findsWidgets,
              reason: where,
            );
            expect(
              find.textContaining(_notDeleted, skipOffstage: false),
              findsWidgets,
              reason: where,
            );
            expect(
              find.text('Reintentar', skipOffstage: false),
              findsWidgets,
              reason: where,
            );
            expect(find.textContaining('nstal'), findsNothing, reason: where);
            // Sobre una lista que no se puede leer no hay nada que filtrar.
            expect(find.text('Falta comprar'), findsNothing, reason: where);
            expect(tester.takeException(), isNull, reason: where);
          },
        );
        _set(phone, GiftsReadState.ready);
        await settle(tester);
      },
      size: size,
      textScale: scale,
      overrides: _overrides,
    );
  }

  screenTest('antes de 300 ms no aparece nada, ni el aviso ni el vacío', (
    tester,
    phone,
  ) async {
    await _seedEmpty(tester, phone);
    await pumpRegalos(tester, phone);
    for (final path in _paths) {
      _set(phone, GiftsReadState.ready);
      await _go(tester, phone, path);
      _set(phone, GiftsReadState.updating);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.textContaining('Actualizando'), findsNothing, reason: path);
      _expectNoEmpty(tester, '$path antes de la espera');
      // Pasar a «no disponible» a media espera no la vuelve a empezar.
      _set(phone, GiftsReadState.unavailable);
      await tester.pump();
      expect(find.textContaining(_unavailable), findsNothing, reason: path);
      _set(phone, GiftsReadState.updating);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.textContaining('Actualizando'), findsWidgets, reason: path);
    }
    _set(phone, GiftsReadState.ready);
    await settle(tester);
  }, overrides: _overrides);

  screenTest('los regalos vuelven sin pasar por el vacío', (
    tester,
    phone,
  ) async {
    await _seedEmpty(tester, phone);
    await pumpRegalos(tester, phone);
    for (final path in _paths) {
      _set(phone, GiftsReadState.ready);
      await _go(tester, phone, path);
      _set(phone, GiftsReadState.updating);
      await _advance(tester);
      await driveAsync(
        tester,
        () => familyOf(phone).upsertGift(
          Gift(
            id: 'train-$path',
            recipientId: 'aritz',
            giverId: 'us',
            occasionId: 'seed-kings',
            title: 'Tren de madera',
            plannedCents: 3000,
            status: GiftStatus.decided,
            rawStatus: GiftStatus.decided.name,
            surprise: false,
            year: 2026,
          ),
        ),
      );
      await _advance(tester);
      _set(phone, GiftsReadState.ready);
      for (var frame = 0; frame < 30; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          _visibleTexts().where(
            (t) =>
                t.contains('Aún no hay regalos') ||
                t.contains('Todavía no hay regalos'),
          ),
          isEmpty,
          reason: '$path, fotograma $frame',
        );
      }
      expect(find.textContaining('Actualizando'), findsNothing, reason: path);
      await driveAsync(tester, () async {
        final family = familyOf(phone);
        await family.deleteGift('train-$path');
        await family.flushPendingDeletes();
      });
      await settle(tester);
    }
  }, overrides: _overrides);

  screenTest('listo y sin regalos, las pantallas lo siguen diciendo', (
    tester,
    phone,
  ) async {
    await _seedEmpty(tester, phone);
    await pumpRegalos(tester, phone);
    expect(find.textContaining('Sin regalos'), findsWidgets);
    await tapText(tester, 'Aritz');
    expect(find.text('Aún no hay regalos para Aritz'), findsOneWidget);
    phone.container.read(routerProvider).go('/occasions/budget');
    await settle(tester);
    expect(find.textContaining('Todavía no hay regalos'), findsOneWidget);
    expect(find.textContaining('Actualizando'), findsNothing);
  }, overrides: _overrides);

  screenTest(
    'un solo aviso para el lector de pantalla y, con menos movimiento, sin giro',
    (tester, phone) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      await _seedEmpty(tester, phone);
      await pumpRegalos(tester, phone);
      _set(phone, GiftsReadState.updating);
      await _walk(
        tester,
        phone,
        check: (where) {
          expect(_liveRegions(_updating), 1, reason: where);
          expect(
            find.byType(CircularProgressIndicator),
            findsNothing,
            reason: where,
          );
        },
      );
      _set(phone, GiftsReadState.ready);
      await settle(tester);
    },
    overrides: _overrides,
  );

  screenTest(
    'con regalos a la vista, lo que falta no es «todo comprado» ni un cero',
    (tester, phone) async {
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      _set(phone, GiftsReadState.updating);
      await _advance(tester);
      _expectNoEmpty(tester, 'Personas con regalos');
      await _go(tester, phone, '/occasions/budget');
      expect(find.text(_updating), findsOneWidget);
      expect(find.text('Por persona'), findsNothing);
      _set(phone, GiftsReadState.ready);
      await settle(tester);
      expect(find.text('Por persona'), findsOneWidget);
    },
    overrides: _overrides,
  );

  screenTest('buscando y sin poder leer, no dice que ningún regalo coincide', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    await tester.tap(
      find.byKey(const ValueKey<String>('people-gift-search-button')),
    );
    await settle(tester);
    await tester.enterText(
      find.byKey(const ValueKey<String>('people-gift-search')),
      'zzzz',
    );
    await settle(tester);
    expect(find.text('Ningún regalo coincide'), findsOneWidget);
    _set(phone, GiftsReadState.updating);
    await _advance(tester);
    expect(find.text('Ningún regalo coincide'), findsNothing);
    expect(find.text(_updating), findsOneWidget);
    _set(phone, GiftsReadState.ready);
    await settle(tester);
    expect(find.text('Ningún regalo coincide'), findsOneWidget);
  }, overrides: _overrides);
}
