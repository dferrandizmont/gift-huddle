import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/data/gift_delete_store.dart';
import 'package:regalos/features/family/data/storage_providers.dart';
import 'package:regalos/features/lock/application/lock_controller.dart';
import 'package:regalos/features/lock/presentation/lock_screen.dart';

import '../helpers/screens.dart';

class _PausedDeleteStore extends GiftDeleteStore {
  _PausedDeleteStore(super.secrets, super.files, this.started, this.wait);

  final Completer<void> started;
  final Future<void> wait;

  @override
  Future<void> save(
    FamilyIdentity identity,
    Map<String, GiftDeleteIntent> intents,
  ) async {
    if (intents.isNotEmpty && !started.isCompleted) {
      started.complete();
      await wait;
    }
    await super.save(identity, intents);
  }
}

class _FailingDeleteDocStore extends FamilyStore {
  _FailingDeleteDocStore({
    required super.secrets,
    required super.files,
    required super.deviceKeys,
  });

  bool failDeletion = false;
  final deletionSaved = Completer<void>();

  @override
  Future<void> saveDoc(FamilyDoc doc) async {
    final deletesScooter = doc.record(Collections.gifts, 'g5')?.isDeleted == true;
    if (failDeletion && deletesScooter) {
      throw StateError('disco lleno');
    }
    await super.saveDoc(doc);
    if (deletesScooter && !deletionSaved.isCompleted) {
      deletionSaved.complete();
    }
  }
}

Future<void> confirmScooterDeletion(WidgetTester tester) async {
  await tapText(tester, 'Patinete');
  await scrollTo(tester, find.text('Eliminar regalo'));
  await tapText(tester, 'Eliminar regalo');
  await tapText(tester, 'Eliminar');
}

Future<void> openAritz(WidgetTester tester) async {
  await tapText(tester, 'Aritz');
}

Future<void> scrollTo(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await settle(tester);
}

Future<Gift?> giftByTitle(
  WidgetTester tester,
  dynamic phone,
  String title,
) async {
  final state = await familyState(tester, phone);
  final found = state.view.gifts.where((g) => g.title == title);
  return found.isEmpty ? null : found.first;
}

void main() {
  const tall = Size(390, 1500);

  screenTest('el aviso de cambio de estado se va solo', (tester, phone) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    await openAritz(tester);
    final box = find.bySemanticsLabel(RegExp(r'^Cambiar estado de '));
    await tester.tap(box.first);
    await settle(tester);
    expect(find.text('Deshacer'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await settle(tester);
    expect(find.text('Deshacer'), findsNothing);
  });

  screenTest('añadir un regalo y avanzar su estado, con deshacer y selector', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    await openAritz(tester);

    // Secciones por ocasión, con su fecha, y las etiquetas.
    expect(find.text('Tió'), findsOneWidget);
    expect(find.text('Reyes'), findsOneWidget);
    expect(find.text('24 dic'), findsOneWidget);
    expect(find.text('Sorpresa'), findsOneWidget);
    expect(find.text('Encargo'), findsOneWidget);
    expect(find.text('Lo pidió Aritz'), findsOneWidget);
    expect(find.text('Sin asignar'), findsOneWidget);
    // El importe y, debajo, lo previsto (el precio nunca se parte).
    expect(find.text(eur('49,99 €')), findsOneWidget);
    expect(find.text(eur('previsto 55 €')), findsOneWidget);

    await tester.tap(find.byType(FloatingActionButton));
    await settle(tester);
    expect(find.text('Nuevo regalo'), findsOneWidget);
    // Sin título no se guarda.
    await tapText(tester, 'Guardar');
    expect(find.text('Escribe qué regalo es.'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextField, 'Regalo'),
      'Linterna frontal',
    );
    await tester.enterText(find.widgetWithText(TextField, 'Previsto'), '12,50');
    await tapText(tester, 'Guardar');

    var gift = await giftByTitle(tester, phone, 'Linterna frontal');
    expect(gift, isNotNull);
    expect(gift!.recipientId, 'aritz');
    expect(gift.plannedCents, 1250);
    expect(gift.status, GiftStatus.idea);
    expect(gift.year, 2026);

    // Tocar la casilla avanza un estado y avisa.
    final label = 'Cambiar estado de Linterna frontal. Estado actual: Idea';
    await scrollTo(tester, find.text('Linterna frontal'));
    await tester.tap(find.bySemanticsLabel(label));
    await settle(tester);
    expect(find.text('Linterna frontal: Decidido'), findsOneWidget);
    gift = await giftByTitle(tester, phone, 'Linterna frontal');
    expect(gift!.status, GiftStatus.decided);

    // Deshacer lo devuelve.
    await tapText(tester, 'Deshacer');
    gift = await giftByTitle(tester, phone, 'Linterna frontal');
    expect(gift!.status, GiftStatus.idea);

    // Pulsación larga: el selector de los seis estados.
    await tester.longPress(find.bySemanticsLabel(label));
    await settle(tester);
    expect(find.text('Estado de Linterna frontal'), findsOneWidget);
    final sheet = find.byType(BottomSheet);
    for (final name in [
      'Idea',
      'Decidido',
      'Comprado',
      'Llegó',
      'Envuelto',
      'Entregado',
    ]) {
      expect(
        find.descendant(of: sheet, matching: find.text(name)),
        findsOneWidget,
      );
    }
    await tester.tap(
      find.descendant(of: sheet, matching: find.text('Envuelto')),
    );
    await settle(tester);
    gift = await giftByTitle(tester, phone, 'Linterna frontal');
    expect(gift!.status, GiftStatus.wrapped);

    // Envuelto avanza a entregado; un regalo entregado ya no avanza: abre el
    // selector.
    await tester.tap(
      find.bySemanticsLabel(
        'Cambiar estado de Linterna frontal. Estado actual: Envuelto',
      ),
    );
    await settle(tester);
    gift = await giftByTitle(tester, phone, 'Linterna frontal');
    expect(gift!.status, GiftStatus.delivered);
    // Lo entregado se recoge en «Entregados»: se despliega para verlo.
    final fold = find.byKey(const ValueKey<String>('fold-delivered'));
    await tester.scrollUntilVisible(
      fold,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await settle(tester);
    await tester.tap(fold);
    await settle(tester);
    await tester.scrollUntilVisible(
      find.text('Linterna frontal'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await settle(tester);
    await tester.tap(
      find.bySemanticsLabel(
        'Cambiar estado de Linterna frontal. Estado actual: Entregado',
      ),
    );
    await settle(tester);
    expect(find.text('Estado de Linterna frontal'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await settle(tester);
    expect(find.text('Estado de Linterna frontal'), findsNothing);

    // Pulsación larga en el nombre (toda la fila): el mismo selector.
    await scrollTo(tester, find.text('Linterna frontal'));
    await tester.longPress(find.text('Linterna frontal'));
    await settle(tester);
    expect(find.text('Estado de Linterna frontal'), findsOneWidget);
  }, size: tall);

  screenTest('el editor guarda un encargo con una persona o con un nombre', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    await openAritz(tester);
    await tester.tap(find.byType(FloatingActionButton));
    await settle(tester);
    await tester.enterText(find.widgetWithText(TextField, 'Regalo'), 'Cojín');
    await scrollTo(tester, find.text('Es un encargo: lo pidió alguien'));
    await tapText(tester, 'Es un encargo: lo pidió alguien');
    expect(find.text('Quién lo pidió'), findsOneWidget);
    // Por defecto, un nombre libre.
    await tester.enterText(
      find.widgetWithText(TextField, 'Nombre de quien lo pidió'),
      'Abuela Carme',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Nota del encargo'),
      'de color azul',
    );
    await scrollTo(tester, find.text('Es una sorpresa'));
    await tapText(tester, 'Es una sorpresa');
    await tapText(tester, 'Guardar');

    var gift = await giftByTitle(tester, phone, 'Cojín');
    expect(gift!.requestedBy, const RequestedByName('Abuela Carme'));
    expect(gift.requestNote, 'de color azul');
    expect(gift.surprise, isTrue);
    expect(find.text('Lo pidió Abuela Carme · de color azul'), findsOneWidget);

    // Se edita y se cambia a una persona de la lista.
    await scrollTo(tester, find.text('Cojín'));
    await tapText(tester, 'Cojín');
    expect(find.text('Editar regalo'), findsOneWidget);
    await scrollTo(tester, find.text('Quién lo pidió'));
    await tester.tap(find.text('Otra persona…'));
    await settle(tester);
    await tester.tap(find.text('Nora').last);
    await settle(tester);
    expect(
      find.widgetWithText(TextField, 'Nombre de quien lo pidió'),
      findsNothing,
    );
    await tapText(tester, 'Guardar');
    gift = await giftByTitle(tester, phone, 'Cojín');
    expect(gift!.requestedBy, const RequestedByRecipient('nora'));
  }, size: tall);

  screenTest('avisa de un posible duplicado al guardar', (tester, phone) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    await tapText(tester, 'Nora');
    await tester.tap(find.byType(FloatingActionButton));
    await settle(tester);
    await tester.enterText(
      find.widgetWithText(TextField, 'Regalo'),
      'Puzle 48 piezas',
    );
    await tapText(tester, 'Guardar');
    expect(find.text('Posible duplicado'), findsOneWidget);
    expect(
      find.textContaining('Puede que este regalo ya esté en la lista'),
      findsOneWidget,
    );

    // Revisar vuelve al editor sin guardar.
    await tapText(tester, 'Revisar');
    expect(find.text('Nuevo regalo'), findsOneWidget);
    expect(await giftByTitle(tester, phone, 'Puzle 48 piezas'), isNull);

    // Guardar igualmente lo guarda.
    await tapText(tester, 'Guardar');
    await tapText(tester, 'Guardar igualmente');
    expect(await giftByTitle(tester, phone, 'Puzle 48 piezas'), isNotNull);
  }, size: tall);

  screenTest('borrar un regalo pide confirmación', (tester, phone) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    await openAritz(tester);
    await tapText(tester, 'Patinete');
    await scrollTo(tester, find.text('Eliminar regalo'));
    await tapText(tester, 'Eliminar regalo');
    // Antes de borrar, siempre un diálogo; mientras está abierto no se ha
    // borrado nada.
    expect(find.text('¿Eliminar «Patinete»?'), findsOneWidget);
    expect(
      find.text('Se elimina también en los móviles de tu grupo.'),
      findsOneWidget,
    );
    expect(await giftByTitle(tester, phone, 'Patinete'), isNotNull);

    await tapText(tester, 'Cancelar');
    expect(find.text('¿Eliminar «Patinete»?'), findsNothing);
    expect(await giftByTitle(tester, phone, 'Patinete'), isNotNull);

    await tapText(tester, 'Eliminar regalo');
    await tapText(tester, 'Eliminar');
    expect(await giftByTitle(tester, phone, 'Patinete'), isNotNull);
    expect(find.text('Patinete'), findsOneWidget);
    await flushDeletes(tester, phone);
    expect(await giftByTitle(tester, phone, 'Patinete'), isNull);
    // La fila se pliega después de confirmar y acaba quitándose.
    await tester.pumpAndSettle();
    expect(find.text('Patinete'), findsNothing);
  }, size: tall);

  screenTest('borrar un regalo: aviso con Deshacer y lápida al caducar', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    await openAritz(tester);
    await tapText(tester, 'Patinete');
    await scrollTo(tester, find.text('Eliminar regalo'));
    await tapText(tester, 'Eliminar regalo');
    await tapText(tester, 'Eliminar');
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.text('Se eliminará «Patinete»'), findsOneWidget);
    expect(find.text('Deshacer'), findsOneWidget);
    // Mientras el aviso está vivo la lápida no está escrita: el contenido
    // sigue visible y Deshacer cancela el borrado.
    var state = await familyState(tester, phone);
    expect(state.hiddenGiftIds, isEmpty);
    expect(state.doc.record('gifts', 'g5')!.isDeleted, isFalse);
    expect(state.doc.record('gifts', 'g5')!['title'], 'Patinete');
    expect(await giftByTitle(tester, phone, 'Patinete'), isNotNull);
    expect(find.text('Patinete'), findsOneWidget);

    // Deshacer: el regalo vuelve tal cual, sin lápida.
    await tapText(tester, 'Deshacer');
    state = await familyState(tester, phone);
    expect(state.hiddenGiftIds, isEmpty);
    expect(await giftByTitle(tester, phone, 'Patinete'), isNotNull);
    expect(find.text('Patinete'), findsOneWidget);

    // Borrar otra vez y pasar la app a segundo plano: se escribe la lápida
    // y ya no hay Deshacer que valga.
    await tapText(tester, 'Patinete');
    await scrollTo(tester, find.text('Eliminar regalo'));
    await tapText(tester, 'Eliminar regalo');
    await tapText(tester, 'Eliminar');
    await flushDeletes(tester, phone);
    state = await familyState(tester, phone);
    expect(state.hiddenGiftIds, isEmpty);
    expect(state.doc.record('gifts', 'g5')!.isDeleted, isTrue);
    expect(state.doc.canonicalJson(), isNot(contains('Patinete')));
    await settle(tester);
    expect(find.text('Patinete'), findsNothing);
  }, size: tall);

  for (final lockDuringSave in [true, false]) {
    late Completer<void> started;
    late Completer<void> release;
    screenTest(
      lockDuringSave
          ? 'el título del borrado no sale sobre el PIN si el guardado termina tarde'
          : 'un guardado más lento que el plazo no ofrece Deshacer',
      (tester, phone) async {
        started = Completer<void>();
        release = Completer<void>();
        addTearDown(() {
          if (!release.isCompleted) release.complete();
        });
        var now = kToday;
        await withClock(Clock(() => now), () async {
          await seedSample(tester, phone, pin: lockDuringSave);
          await pumpRegalos(tester, phone);
          await openAritz(tester);
          await confirmScooterDeletion(tester);
          expect(started.isCompleted, isTrue);
          expect(find.text('Deshacer'), findsNothing);
          if (lockDuringSave) {
            await driveAsync(
              tester,
              () => phone.container
                  .read(lockControllerProvider.notifier)
                  .lockNow(),
            );
            await settle(tester);
            expect(find.byType(LockScreen), findsOneWidget);
          } else {
            now = now.add(const Duration(seconds: 8));
          }
          release.complete();
          await settle(tester);
          expect(find.text('Se eliminará «Patinete»'), findsNothing);
          expect(find.text('Deshacer'), findsNothing);
          if (lockDuringSave) {
            expect(find.byType(LockScreen), findsOneWidget);
            expect(
              find.text('Ya no se puede deshacer la eliminación.'),
              findsNothing,
            );
            expect(await giftByTitle(tester, phone, 'Patinete'), isNotNull);
          } else {
            expect(
              find.text('Ya no se puede deshacer la eliminación.'),
              findsOneWidget,
            );
            expect(await giftByTitle(tester, phone, 'Patinete'), isNull);
          }
        });
      },
      size: tall,
      overrides: [
        giftDeleteStoreProvider.overrideWith(
          (ref) => _PausedDeleteStore(
            ref.read(secretStoreProvider),
            ref.read(fileStoreProvider),
            started,
            release.future,
          ),
        ),
      ],
    );
  }

  screenTest(
    'el temporizador avisa si falla y el borrado se puede reintentar',
    (tester, phone) async {
      final store =
          phone.container.read(familyStoreProvider) as _FailingDeleteDocStore;
      var now = kToday;
      await withClock(Clock(() => now), () async {
        await seedSample(tester, phone);
        await pumpRegalos(tester, phone);
        await openAritz(tester);
        await confirmScooterDeletion(tester);
        expect(find.text('Se eliminará «Patinete»'), findsOneWidget);

        store.failDeletion = true;
        now = now.add(FamilyController.undoWindow);
        await tester.pump(FamilyController.undoWindow);
        await settle(tester);
        expect(
          find.text('No se ha podido eliminar. Inténtalo de nuevo.'),
          findsOneWidget,
        );
        expect(await giftByTitle(tester, phone, 'Patinete'), isNotNull);

        store.failDeletion = false;
        await confirmScooterDeletion(tester);
        await driveAsync(tester, () => store.deletionSaved.future);
        await settle(tester);
        expect(await giftByTitle(tester, phone, 'Patinete'), isNull);
        expect(find.text('Patinete'), findsNothing);
      });
    },
    size: tall,
    overrides: [
      familyStoreProvider.overrideWith(
        (ref) => _FailingDeleteDocStore(
          secrets: ref.read(secretStoreProvider),
          files: ref.read(fileStoreProvider),
          deviceKeys: ref.read(deviceKeysStoreProvider),
        ),
      ),
    ],
  );

  screenTest('Deshacer avisa si una acción queda fuera de plazo', (
    tester,
    phone,
  ) async {
    var now = kToday;
    await withClock(Clock(() => now), () async {
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      await openAritz(tester);
      await confirmScooterDeletion(tester);
      expect(find.text('Deshacer'), findsOneWidget);
      now = now.add(FamilyController.undoWindow);
      await tapText(tester, 'Deshacer');
      expect(
        find.text('Ya no se puede deshacer la eliminación.'),
        findsOneWidget,
      );
    });
  }, size: tall);

  screenTest('los filtros: falta comprar, falta envolver y ocasión', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    await openAritz(tester);
    expect(find.text('Pijama de astronautas, talla 8'), findsOneWidget);

    await tapText(tester, 'Falta comprar');
    expect(find.text('Pijama de astronautas, talla 8'), findsNothing);
    expect(find.text('Estación de bomberos de bloques'), findsNothing);
    // El patinete es solo una idea: todavía no falta comprarlo.
    expect(find.text('Patinete'), findsNothing);
    expect(find.text('Bici de 20" con cambios'), findsOneWidget);

    await tapText(tester, 'Falta comprar');
    await tapText(tester, 'Falta envolver');
    expect(find.text('Pijama de astronautas, talla 8'), findsOneWidget);
    expect(find.text('Patinete'), findsNothing);
    await tapText(tester, 'Falta envolver');

    // Hoja de filtros: ocasión y quién regala.
    await tapText(tester, 'Filtros');
    expect(find.text('Filtrar regalos'), findsOneWidget);
    final sheet = find.byType(BottomSheet);
    await tester.tap(find.descendant(of: sheet, matching: find.text('Reyes')));
    await settle(tester);
    await tester.tap(
      find.descendant(of: sheet, matching: find.text('Nosotros')),
    );
    await settle(tester);
    await tapText(tester, 'Hecho');
    expect(find.bySemanticsLabel('Quitar filtro Reyes'), findsOneWidget);
    expect(find.text('Estación de bomberos de bloques'), findsOneWidget);
    expect(find.text('Patinete'), findsNothing);

    await tester.tap(find.bySemanticsLabel('Quitar filtro Nosotros'));
    await settle(tester);
    expect(find.text('Patinete'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Quitar filtro Reyes'));
    await settle(tester);
    expect(find.text('Pijama de astronautas, talla 8'), findsOneWidget);
  }, size: tall);

  screenTest('los filtros de compra, envoltorio y estado se sustituyen', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    await openAritz(tester);

    await tapText(tester, 'Falta comprar');
    await tapText(tester, 'Falta envolver');
    expect(find.text('Pijama de astronautas, talla 8'), findsOneWidget);
    expect(find.text('Patinete'), findsNothing);

    await tapText(tester, 'Filtros');
    final sheet = find.byType(BottomSheet);
    await tester.tap(find.descendant(of: sheet, matching: find.text('Reyes')));
    await settle(tester);
    await tester.tap(
      find.descendant(of: sheet, matching: find.text('Nosotros')),
    );
    await settle(tester);
    await tester.tap(
      find.descendant(of: sheet, matching: find.text('Comprado')),
    );
    await settle(tester);
    await tapText(tester, 'Hecho');
    expect(find.bySemanticsLabel('Quitar filtro Reyes'), findsOneWidget);
    expect(find.bySemanticsLabel('Quitar filtro Nosotros'), findsOneWidget);
    expect(find.text('Estación de bomberos de bloques'), findsOneWidget);
    expect(find.text('Patinete'), findsNothing);
  }, size: tall);

  screenTest('la casilla de Leo pasa de comprado a llegó', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    await tapText(tester, 'Leo');
    await tapLabel(tester, RegExp('Cambiar estado de Tren de madera'));
    // Leo tiene un regalo: ahora «Llegó».
    expect(find.text('Tren de madera: Llegó'), findsOneWidget);
    final state = await familyState(tester, phone);
    expect(state.view.gifts.where((g) => g.recipientId == 'leo').length, 1);
  }, size: tall);
}
