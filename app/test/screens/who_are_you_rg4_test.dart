// Plan B de identidad (1.0.11): «¿Quién eres tú?» sin «Nadie» al crear la
// familia y, tras el corte, la hoja única para quien no es de nadie. Los
// nombres de muestra son Aritz, Nora y Leo.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show Provider;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/data/generation_store.dart'
    show generationStoreProvider;
import 'package:regalos/features/family/presentation/gifts_pending.dart'
    show giftsReconnectProvider;
import 'package:regalos/features/family/application/self_recipient_provider.dart';
import 'package:regalos/features/lock/application/lock_controller.dart';
import 'package:regalos/features/onboarding/presentation/onboarding_screen.dart';
import 'package:regalos/features/sync/application/pairing_v2_controller.dart'
    show ensureV2Family;

import '../helpers/memory_stores.dart' show FakePhone;
import '../helpers/screens.dart';

Future<void> _addPerson(WidgetTester tester, String name) async {
  await tapText(tester, 'Añadir persona');
  await tester.enterText(find.widgetWithText(TextField, 'Nombre'), name);
  await tapText(tester, 'Guardar');
}

/// El bloqueo de la app sin PIN, como al terminar el primer uso.
Future<void> _skipLock(WidgetTester tester, FakePhone phone) => driveAsync(
  tester,
  () => phone.container.read(lockControllerProvider.notifier).skipSetup(),
);

/// La hoja espera un momento a que nada se esté guardando antes de salir.
Future<void> _waitForSheet(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.pump(const Duration(milliseconds: 1600));
    await settle(tester);
  }
}

const _aritz = Recipient(
  id: 'aritz',
  name: 'Aritz',
  colorIndex: 0,
  archived: false,
);
const _nora = Recipient(
  id: 'nora',
  name: 'Nora',
  colorIndex: 1,
  archived: false,
);

void main() {
  group('primer uso: ¿Quién eres tú?', () {
    screenTest('tras las personas pregunta quién eres, sin «Nadie»', (
      tester,
      phone,
    ) async {
      await pumpRegalos(tester, phone);
      await tapText(tester, 'Empezar');
      await _addPerson(tester, 'Aritz');
      await _addPerson(tester, 'Nora');
      await tapText(tester, 'Siguiente');

      expect(find.text('¿Quién eres tú?'), findsOneWidget);
      expect(
        find.textContaining('Los regalos para ti quedan ocultos en este móvil'),
        findsOneWidget,
      );
      // La lista que se acaba de escribir, y escribir el propio nombre.
      expect(find.text('Aritz'), findsOneWidget);
      expect(find.text('Nora'), findsOneWidget);
      expect(find.text('Escribir mi nombre'), findsOneWidget);
      // En una familia nueva no hay «Nadie».
      expect(find.text('Nadie'), findsNothing);
      expect(find.text('Nadie: solo regala'), findsNothing);
      // Sin elegir no se avanza.
      final next = find.widgetWithText(FilledButton, 'Siguiente');
      expect(next, findsOneWidget);
      expect(tester.widget<FilledButton>(next).onPressed, isNull);
      // Hay un paso más que antes: seis.
      expect(find.text('Paso 3 de 6'), findsOneWidget);
    });

    screenTest('elegir a alguien de la lista sigue con quién regala', (
      tester,
      phone,
    ) async {
      await pumpRegalos(tester, phone);
      await tapText(tester, 'Empezar');
      await _addPerson(tester, 'Aritz');
      await tapText(tester, 'Siguiente');
      await tapText(tester, 'Aritz');
      await tapText(tester, 'Siguiente');
      expect(find.text('¿Quién regala?'), findsOneWidget);
      expect(find.text('Paso 4 de 6'), findsOneWidget);
      // Al volver, la elección sigue marcada.
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.text('¿Quién eres tú?'), findsOneWidget);
      final next = find.widgetWithText(FilledButton, 'Siguiente');
      expect(tester.widget<FilledButton>(next).onPressed, isNotNull);
    });

    screenTest(
      'escribir el nombre propio también vale, y se recuerda al volver',
      (tester, phone) async {
        await pumpRegalos(tester, phone);
        await tapText(tester, 'Empezar');
        await _addPerson(tester, 'Aritz');
        await tapText(tester, 'Siguiente');
        await tapText(tester, 'Escribir mi nombre');
        await tester.enterText(
          find.widgetWithText(TextField, 'Tu nombre'),
          'Daniel',
        );
        await settle(tester);
        await tapText(tester, 'Siguiente');
        expect(find.text('¿Quién regala?'), findsOneWidget);
        await tester.binding.handlePopRoute();
        await settle(tester);
        expect(find.text('¿Quién eres tú?'), findsOneWidget);
        expect(find.widgetWithText(TextField, 'Tu nombre'), findsOneWidget);
        expect(find.text('Daniel'), findsOneWidget);
      },
    );

    screenTest('quitar a quien se había elegido descarta la elección', (
      tester,
      phone,
    ) async {
      await pumpRegalos(tester, phone);
      await tapText(tester, 'Empezar');
      await _addPerson(tester, 'Aritz');
      await _addPerson(tester, 'Nora');
      await tapText(tester, 'Siguiente');
      await tapText(tester, 'Nora');
      await tapText(tester, 'Siguiente');
      // Atrás hasta las personas y quita a Nora.
      await tester.binding.handlePopRoute();
      await settle(tester);
      await tester.binding.handlePopRoute();
      await settle(tester);
      await tester.tap(find.bySemanticsLabel('Quitar Nora'));
      await settle(tester);
      await tapText(tester, 'Siguiente');
      expect(find.text('¿Quién eres tú?'), findsOneWidget);
      final next = find.widgetWithText(FilledButton, 'Siguiente');
      expect(tester.widget<FilledButton>(next).onPressed, isNull);
    });
  });

  group('commitOnboarding con la persona de este móvil', () {
    screenTest('la persona elegida de la lista queda asignada y fija', (
      tester,
      phone,
    ) async {
      final protected = <String>[];
      await driveAsync(
        tester,
        () async => commitOnboarding(
          familyOf(phone),
          OnboardingDraft(people: [_aritz, _nora])..selfPersonId = 'aritz',
          deviceName: 'Móvil',
          region: 'ES',
          protect: (id) async => protected.add(id),
        ),
      );
      await settleSaved(tester);
      expect(phone.container.read(selfRecipientIdProvider), 'aritz');
      expect(protected, ['aritz']);
      final choice = await driveAsync(
        tester,
        () => phone.container.read(selfPersonSelectionProvider.future),
      );
      expect(choice.fixed, isTrue);
      expect(choice.canChoose, isFalse);
    });

    screenTest('el nombre escrito da de alta a la persona y la asigna', (
      tester,
      phone,
    ) async {
      await driveAsync(
        tester,
        () async => commitOnboarding(
          familyOf(phone),
          OnboardingDraft(people: [_aritz])..selfName = '  Daniel ',
          deviceName: 'Móvil',
          region: 'ES',
        ),
      );
      await settleSaved(tester);
      final state = familyOf(phone).state.value!;
      final self = phone.container.read(selfRecipientProvider);
      expect(self?.name, 'Daniel');
      expect(
        state.fullView.recipients.map((r) => r.name),
        containsAll(['Aritz', 'Daniel']),
      );
    });
  });

  group('tras el corte, para quien está en «Nadie»', () {
    screenTest('una sola hoja pregunta quién eres, sin cierre ni «Nadie»', (
      tester,
      phone,
    ) async {
      // Una familia nueva sin persona asignada: lo mismo que un móvil que
      // estaba en «Nadie» cuando la familia pasó a las reglas nuevas.
      await driveAsync(
        tester,
        () async => commitOnboarding(
          familyOf(phone),
          OnboardingDraft(people: [_aritz, _nora]),
          deviceName: 'Móvil',
          region: 'ES',
        ),
      );
      await _skipLock(tester, phone);
      await pumpRegalos(tester, phone);
      await _waitForSheet(tester);

      expect(find.text('¿Quién eres tú?'), findsOneWidget);
      expect(find.text('Aritz'), findsWidgets);
      expect(find.text('Nadie'), findsNothing);
      expect(find.text('Escribir mi nombre'), findsOneWidget);
      // No se cierra con «atrás».
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.text('¿Quién eres tú?'), findsOneWidget);

      // Elegir y continuar la cierra y deja la persona fija.
      await tester.tap(find.text('Nora').last);
      await settle(tester);
      await tester.tap(
        find.byKey(const ValueKey<String>('selfPersonRequiredNext')),
      );
      await settleSaved(tester);
      expect(find.text('¿Quién eres tú?'), findsNothing);
      expect(phone.container.read(selfRecipientIdProvider), 'nora');
      final choice = await driveAsync(
        tester,
        () => phone.container.read(selfPersonSelectionProvider.future),
      );
      expect(choice.fixed, isTrue);
    }, asksSelfPerson: true);

    screenTest(
      'con solo historial local pregunta quién eres, no pide reconectar, y '
      'después se ven los regalos normales',
      (tester, phone) async {
        await driveAsync(tester, () async {
          final family = familyOf(phone);
          await commitOnboarding(
            family,
            OnboardingDraft(people: [_aritz, _nora])..selfPersonId = 'nora',
            deviceName: 'Móvil',
            region: 'ES',
          );
          await family.upsertGift(
            const Gift(
              id: 'kite',
              recipientId: 'aritz',
              title: 'Cometa',
              status: GiftStatus.idea,
              rawStatus: 'idea',
              surprise: false,
              year: 2026,
            ),
          );
          // La identidad de sincronización que tenía antes del reinicio.
          final prepare = Provider((ref) => () => ensureV2Family(ref));
          await phone.container.read(prepare)();
          // Compartida con otro móvil: al reiniciar no se sigue como solo suya.
          await family.markPaired(peerName: 'Aritz');
          // Lo que dejaba el reinicio local de una versión anterior: la lista
          // en una generación nueva, sin nadie asignado.
          await phone.container
              .read(generationStoreProvider)
              .startLocalGeneration();
          phone.restart();
          await phone.container.read(familyControllerProvider.future);
        });
        await _skipLock(tester, phone);
        await pumpRegalos(tester, phone);
        await _waitForSheet(tester);

        expect(
          (await familyState(tester, phone)).identity!.inheritedSharedList,
          isTrue,
        );
        expect(find.text('¿Quién eres tú?'), findsOneWidget);
        expect(phone.container.read(giftsReconnectProvider), isFalse);
        expect(find.text('Vuelve a conectar este móvil'), findsNothing);

        await tester.tap(find.text('Nora').last);
        await settle(tester);
        await tester.tap(
          find.byKey(const ValueKey<String>('selfPersonRequiredNext')),
        );
        await settleSaved(tester);
        await _waitForSheet(tester);
        expect(find.text('¿Quién eres tú?'), findsNothing);
        expect(phone.container.read(giftsReconnectProvider), isFalse);
        expect(find.text('Vuelve a conectar este móvil'), findsNothing);
        phone.container.read(routerProvider).go('/people/aritz');
        await settle(tester);
        expect(find.text('Cometa'), findsWidgets);
      },
      asksSelfPerson: true,
    );

    screenTest('con persona ya asignada no se pregunta nada', (
      tester,
      phone,
    ) async {
      await driveAsync(
        tester,
        () async => commitOnboarding(
          familyOf(phone),
          OnboardingDraft(people: [_aritz, _nora])..selfPersonId = 'aritz',
          deviceName: 'Móvil',
          region: 'ES',
        ),
      );
      await _skipLock(tester, phone);
      await pumpRegalos(tester, phone);
      await _waitForSheet(tester);
      expect(find.text('¿Quién eres tú?'), findsNothing);
    }, asksSelfPerson: true);
  });
}
