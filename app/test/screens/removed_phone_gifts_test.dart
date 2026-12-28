// QA 1.0.16, m1: un móvil quitado de la familia decía «tus datos siguen en este
// móvil» y sus listas «Sin regalos». Las listas vacías dicen ahora que los
// regalos están ocultos y por qué.
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/protected_doc.dart' show SecretBlock;
import 'package:regalos/core/widgets/hidden_gifts_note.dart';
import 'package:regalos/core/widgets/stroke_icon.dart';
import 'package:regalos/features/family/application/hidden_gifts.dart';
import 'package:regalos/features/family/application/protection_providers.dart';
import 'package:regalos/features/family/application/wish_providers.dart';
import 'package:regalos/features/family/presentation/reparto_grid.dart';
import 'package:regalos/features/gifts/presentation/gift_editor_screen.dart';
import 'package:regalos/features/family/presentation/secret_blocks.dart';
import 'package:regalos/features/lock/application/lock_controller.dart';
import 'package:regalos/features/occasions/application/occasion_add_action.dart';
import 'package:regalos/features/sync/application/sync_controller.dart'
    show syncProjectionRevokedProvider;
import 'package:regalos/features/sync/presentation/removed_phone.dart';

import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';

const _why =
    'Este móvil ya no está en el grupo. Para verlos, conéctalo de nuevo en '
    'persona con otro móvil del grupo.';

/// La familia como se queda al quitar el móvil: las personas, sin regalos.
Future<void> _seedPeople(WidgetTester tester, FakePhone phone) async {
  await tester.runAsync(() async {
    final family = familyOf(phone);
    await family.createFamily(deviceName: 'Móvil de prueba');
    await family.upsertRecipient(
      const Recipient(
        id: 'aritz',
        name: 'Aritz',
        colorIndex: 0,
        archived: false,
      ),
    );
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

Future<void> _go(WidgetTester tester, FakePhone phone, String path) async {
  phone.container.read(routerProvider).go(path);
  await settle(tester);
}

/// Cualquier botón de añadir un regalo (o un deseo) que esté a la vista.
void _expectNoAdd(String where) {
  expect(find.byType(FloatingActionButton), findsNothing, reason: where);
  for (final text in ['Añadir regalo', 'Añadir', 'Añadir deseo']) {
    expect(find.text(text), findsNothing, reason: '$where: $text');
    expect(find.byTooltip(text), findsNothing, reason: '$where: $text');
  }
}

/// Quitado el móvil, lo nuevo saldría ya oculto: no se ofrece apuntarlo.
Future<void> _walkWithoutAdding(WidgetTester tester, FakePhone phone) async {
  await _seedPeople(tester, phone);
  await pumpRegalos(tester, phone);
  for (final path in [
    '/people',
    '/people/aritz',
    '/occasions',
    '/occasions/seed-kings',
    '/family',
  ]) {
    await _go(tester, phone, path);
    _expectNoAdd(path);
  }
  // Reparto, en la rejilla: la celda vacía no lleva «+», no promete añadir y
  // no abre su hoja.
  final grid = find.byType(RepartoGrid);
  expect(
    find.descendant(
      of: grid,
      matching: find.byWidgetPredicate(
        (w) => w is StrokeIcon && w.builder == AppIcons.plus,
      ),
    ),
    findsNothing,
  );
  expect(find.bySemanticsLabel(RegExp('añadir regalo')), findsNothing);
  await tester.tap(
    find.bySemanticsLabel('Nosotros, Aritz: Regalos ocultos'),
    warnIfMissed: false,
  );
  await settle(tester);
  _expectNoAdd('celda de Reparto');
  expect(find.textContaining('Añadir regalo'), findsNothing);
  // Y por ocasión.
  await tester.tap(find.bySemanticsLabel('Por ocasión'));
  await settle(tester);
  _expectNoAdd('Reparto por ocasión');
  expect(find.textContaining('Nada todavía en'), findsNothing);
  expect(find.textContaining(_why), findsWidgets);
  expect(tester.takeException(), isNull);
}

void main() {
  screenTest(
    'quitado el móvil, la cabecera de mi lista no ofrece añadir un deseo',
    (tester, phone) async {
      await _seedPeople(tester, phone);
      await pumpRegalos(tester, phone);
      await _go(tester, phone, '/people/aritz');
      expect(phone.container.read(giftAddingBlockedProvider), isFalse);
      expect(
        find.byKey(const ValueKey<String>('add-wish-header')),
        findsNothing,
      );
    },
    size: const Size(1536, 864),
    overrides: [
      wishReaderProvider.overrideWithValue('aritz'),
      phoneRemovedProvider.overrideWithValue(true),
    ],
  );

  screenTest(
    'mientras se comprueba la salida, una ocasión no ofrece añadir un regalo',
    (tester, phone) async {
      await _seedPeople(tester, phone);
      await pumpRegalos(tester, phone);
      await _go(tester, phone, '/occasions/seed-kings');
      expect(phone.container.read(giftsHiddenByRemovalProvider), isFalse);
      expect(find.byType(FloatingActionButton), findsNothing);
      expect(
        phone.container.read(occasionAddActionProvider).run('seed-kings'),
        isTrue,
      );
      await settle(tester);
      expect(find.byType(GiftEditorScreen), findsNothing);
    },
    overrides: [giftAddingBlockedProvider.overrideWithValue(true)],
  );

  for (final (name, size) in [
    ('móvil', const Size(400, 900)),
    ('tablet de dos paneles', const Size(1280, 800)),
  ]) {
    screenTest(
      'quitado el móvil, en $name no se ofrece añadir regalos',
      _walkWithoutAdding,
      size: size,
      overrides: [
        syncProjectionRevokedProvider.overrideWith((ref) async => true),
      ],
    );
  }

  screenTest(
    'quitado el móvil, las listas vacías dicen que los regalos están ocultos',
    (tester, phone) async {
      await _seedPeople(tester, phone);
      await pumpRegalos(tester, phone);

      // Personas.
      expect(find.byType(HiddenGiftsNote), findsOneWidget);
      expect(find.textContaining(_why), findsOneWidget);
      expect(find.textContaining('Regalos ocultos'), findsWidgets);
      expect(find.textContaining('Sin regalos'), findsNothing);

      // La lista de Aritz.
      await tapText(tester, 'Aritz');
      expect(find.text('Regalos ocultos'), findsWidgets);
      expect(find.text(_why), findsOneWidget);
      expect(find.text('Aún no hay regalos para Aritz'), findsNothing);
      expect(find.textContaining('Sin regalos'), findsNothing);

      // Ocasiones, presupuesto y «Quién regala».
      await _go(tester, phone, '/occasions');
      expect(find.byType(HiddenGiftsNote), findsOneWidget);
      expect(find.textContaining('Sin regalos'), findsNothing);
      await _go(tester, phone, '/occasions/seed-kings');
      expect(find.textContaining(_why), findsOneWidget);
      expect(find.textContaining('Sin regalos'), findsNothing);
      expect(find.textContaining('no hay regalos'), findsNothing);
      await _go(tester, phone, '/occasions/budget');
      expect(find.text(_why), findsOneWidget);
      await _go(tester, phone, '/family');
      expect(find.byType(HiddenGiftsNote), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    overrides: [
      syncProjectionRevokedProvider.overrideWith((ref) async => true),
    ],
  );

  // QA 1.0.17, m2: con un bloque secreto a la vista, el detalle de la ocasión
  // seguía contando ceros y diciendo que no había nada que comprar.
  for (final (name, size) in [
    ('móvil', const Size(400, 900)),
    ('tablet de dos paneles', const Size(1280, 800)),
  ]) {
    screenTest(
      'quitado el móvil, en $name el detalle de una ocasión solo dice que los '
      'regalos están ocultos',
      (tester, phone) async {
        await _seedPeople(tester, phone);
        await pumpRegalos(tester, phone);
        await _go(tester, phone, '/occasions/seed-kings');
        expect(find.textContaining(_why), findsWidgets);
        for (final text in [
          'Pendiente de comprar',
          'por envolver',
          'por llegar',
          'No hay compras pendientes',
        ]) {
          expect(find.textContaining(text), findsNothing, reason: text);
        }
        expect(tester.takeException(), isNull);
      },
      size: size,
      overrides: [
        syncProjectionRevokedProvider.overrideWith((ref) async => true),
        secretBlocksProvider.overrideWithValue(const [SecretBlock('aritz')]),
      ],
    );
  }

  // I7: ni cifras a cero junto a «regalos ocultos» ni «Añadir persona».
  for (final (name, size) in [
    ('móvil', const Size(400, 900)),
    ('tablet de dos paneles', const Size(1280, 800)),
  ]) {
    screenTest(
      'quitado el móvil, en $name no hay cifras de gasto ni se añaden personas',
      (tester, phone) async {
        await _seedPeople(tester, phone);
        await pumpRegalos(tester, phone);
        expect(find.bySemanticsLabel('Añadir persona'), findsNothing);
        expect(find.textContaining('Gasto de casa'), findsNothing);
        await _go(tester, phone, '/people/aritz');
        expect(find.textContaining('Gasto de casa'), findsNothing);
        expect(find.textContaining('Comprado'), findsNothing);
        expect(find.textContaining('0\u00a0€'), findsNothing);
        await _go(tester, phone, '/settings/people');
        expect(find.text('Añadir persona'), findsNothing);
        expect(tester.takeException(), isNull);
      },
      size: size,
      overrides: [
        syncProjectionRevokedProvider.overrideWith((ref) async => true),
      ],
    );
  }

  // QA 1.0.20, m3: en la página de la propia persona decía que no había
  // apuntado ningún deseo, con los deseos ocultos.
  screenTest(
    'quitado el móvil, la lista propia no dice que no hay deseos',
    (tester, phone) async {
      await _seedPeople(tester, phone);
      await pumpRegalos(tester, phone);
      await _go(tester, phone, '/people/aritz');
      expect(find.text('Aún no has apuntado ningún deseo'), findsNothing);
      expect(find.text('Deseos ocultos'), findsOneWidget);
      expect(find.text(_why), findsOneWidget);
      _expectNoAdd('lista propia');
      expect(tester.takeException(), isNull);
    },
    overrides: [
      syncProjectionRevokedProvider.overrideWith((ref) async => true),
      lockedPeopleProvider.overrideWithValue(const {'aritz'}),
      surprisesBlockPeopleProvider.overrideWithValue(const {'aritz'}),
    ],
  );

  screenTest('con el móvil en la familia, las listas dicen lo de siempre', (
    tester,
    phone,
  ) async {
    await _seedPeople(tester, phone);
    await pumpRegalos(tester, phone);
    expect(find.byType(HiddenGiftsNote), findsNothing);
    expect(find.textContaining('Sin regalos'), findsWidgets);
    await tapText(tester, 'Aritz');
    expect(find.text('Aún no hay regalos para Aritz'), findsOneWidget);
    expect(find.textContaining('ocultos'), findsNothing);
  });
}
