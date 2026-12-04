import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/format/money.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/protected_doc.dart'
    show ProtectedPersonException, ProtectedPersonReason;
import 'package:regalos/core/sync/wish_plan.dart';
import 'package:regalos/core/widgets/status_checkbox.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/wish_providers.dart';
import 'package:regalos/features/family/presentation/reparto_sheet.dart';

import '../helpers/screens.dart';
import 'family_grid_test.dart' show openFamily;
import 'family_grid_tablet_test.dart' show cellOf;

/// Un controlador cuyo cambio de estado lanza lo que diga [savedLocally].
class _ProtectedStatusFamily extends FamilyController {
  static bool savedLocally = false;

  @override
  Future<bool> setGiftStatus(
    String id,
    GiftStatus status, {
    String? recipientId,
  }) => throw ProtectedPersonException(
    'aritz',
    reason: ProtectedPersonReason.unreadableSlot,
    savedLocally: savedLocally,
  );
}

/// Un controlador cuyo guardado de quién regala tarda y se rechaza.
class _FailingGiverFamily extends FamilyController {
  static int delayMs = 300;

  @override
  Future<GiftWriteResult> setGiftGiver(String giftId, String? giverId) async {
    await Future<void>.delayed(Duration(milliseconds: delayMs));
    return GiftWriteResult.giftUnavailable;
  }
}

/// Un controlador que guarda el primer cambio de estado y rechaza el segundo
/// (el de «Deshacer»).
class _UndoRejectedFamily extends FamilyController {
  int _calls = 0;

  @override
  Future<bool> setGiftStatus(
    String id,
    GiftStatus status, {
    String? recipientId,
  }) {
    if (_calls++ == 0) {
      return super.setGiftStatus(id, status, recipientId: recipientId);
    }
    throw const ProtectedPersonException(
      'aritz',
      reason: ProtectedPersonReason.unreadableSlot,
    );
  }
}

/// La casilla de estado de los regalos de la hoja de una celda de Reparto:
/// avanza el estado como en la lista de la persona.
void main() {
  const pijama = 'Pijama de astronautas, talla 8';
  const label = 'Cambiar estado de $pijama. Estado actual: Llegó';
  const notSaved =
      'No se ha guardado: este regalo ya no está disponible en este móvil.';
  const protectedRejection =
      'No se puede abrir una parte de los regalos de Aritz. '
      'No se ha cambiado nada: recupera el acceso antes de seguir. '
      'No se ha guardado el regalo.';

  Future<Gift> gift(WidgetTester tester, dynamic phone, String title) async {
    final state = await familyState(tester, phone);
    return state.view.gifts.firstWhere((g) => g.title == title);
  }

  Future<void> openSheet(WidgetTester tester, dynamic phone) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    await openFamily(tester);
    await tester.tap(
      find.bySemanticsLabel(RegExp('^Nosotros para Aritz: 2 regalos')),
    );
    await settle(tester);
    expect(find.byKey(kRepartoSheetKey), findsOneWidget);
  }

  Finder inSheet(Finder f) =>
      find.descendant(of: find.byKey(kRepartoSheetKey), matching: f);

  screenTest(
    'tocar la casilla de un regalo en la hoja avanza el estado, avisa y '
    '«Deshacer» lo devuelve',
    (tester, phone) async {
      await openSheet(tester, phone);
      expect((await gift(tester, phone, pijama)).status, GiftStatus.arrived);

      // Zona táctil de 44 por 44 como mínimo, separada del título.
      final box = inSheet(find.byType(StatusCheckbox)).first;
      final size = tester.getSize(box);
      expect(size.width, greaterThanOrEqualTo(44));
      expect(size.height, greaterThanOrEqualTo(44));
      expect(
        tester.getTopRight(box).dx,
        lessThanOrEqualTo(tester.getTopLeft(inSheet(find.text(pijama))).dx),
      );

      await tester.tap(inSheet(find.bySemanticsLabel(label)));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect((await gift(tester, phone, pijama)).status, GiftStatus.wrapped);
      // El aviso va encima de la hoja (su «Deshacer» recibe el toque).
      expect(find.text('$pijama: Envuelto'), findsOneWidget);
      expect(
        inSheet(
          find.bySemanticsLabel(
            'Cambiar estado de $pijama. Estado actual: Envuelto',
          ),
        ),
        findsOneWidget,
      );

      await tester.tap(find.text('Deshacer'));
      await settle(tester);
      expect((await gift(tester, phone, pijama)).status, GiftStatus.arrived);
      // La hoja sigue abierta.
      expect(find.byKey(kRepartoSheetKey), findsOneWidget);
    },
    size: const Size(390, 1500),
  );

  screenTest(
    'en horizontal con la isla a la izquierda, la hoja deja su contenido '
    'fuera del recorte y la casilla de estado recibe el toque',
    (tester, phone) async {
      const island = 59.0;
      tester.view
        ..padding = const FakeViewPadding(left: island)
        ..viewPadding = const FakeViewPadding(left: island);
      addTearDown(() {
        tester.view
          ..resetPadding()
          ..resetViewPadding();
      });
      await openSheet(tester, phone);

      // El fondo llega hasta el borde; el contenido, no.
      expect(tester.getTopLeft(find.byKey(kRepartoSheetKey)).dx, 0);
      final box = inSheet(find.byType(StatusCheckbox)).first;
      expect(tester.getTopLeft(box).dx, greaterThanOrEqualTo(island));
      expect(
        tester.getTopLeft(inSheet(find.text(pijama))).dx,
        greaterThanOrEqualTo(island),
      );
      expect(
        tester.getTopLeft(inSheet(find.text('Aritz'))).dx,
        greaterThanOrEqualTo(island),
      );

      expect((await gift(tester, phone, pijama)).status, GiftStatus.arrived);
      await tester.tap(inSheet(find.bySemanticsLabel(label)));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect((await gift(tester, phone, pijama)).status, GiftStatus.wrapped);
    },
    size: const Size(852, 393),
  );

  screenTest(
    'el margen de la isla no se pierde ni se duplica según venga de padding '
    'o de viewPadding',
    (tester, phone) async {
      const island = 59.0;
      addTearDown(() {
        tester.view
          ..resetPadding()
          ..resetViewPadding();
      });
      await openSheet(tester, phone);
      double left() =>
          tester.getTopLeft(inSheet(find.byType(StatusCheckbox)).first).dx;
      final base = left();

      Future<void> cutout({double padding = 0, double viewPadding = 0}) async {
        tester.view
          ..padding = FakeViewPadding(left: padding)
          ..viewPadding = FakeViewPadding(left: viewPadding);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
      }

      // Solo `viewPadding` (el teclado se come `padding`, no `viewPadding`).
      await cutout(viewPadding: island);
      expect(left(), base + island);
      // Los dos a la vez: se suma una sola vez, no dos.
      await cutout(padding: island, viewPadding: island);
      expect(left(), base + island);
      // Solo `padding`.
      await cutout(padding: island);
      expect(left(), base + island);
      // Sin recorte vuelve a su sitio.
      await cutout();
      expect(left(), base);
    },
    size: const Size(852, 393),
  );

  screenTest(
    'en vertical, sin recorte lateral, la hoja mantiene su margen de 16',
    (tester, phone) async {
      await openSheet(tester, phone);
      final box = inSheet(find.byType(StatusCheckbox)).first;
      expect(tester.getTopLeft(box).dx, lessThan(32));
    },
    size: const Size(390, 1500),
  );

  /// Lo que dice la hoja de «Sin asignar» cuando ya no queda nada en la vista.
  const noneLeft = 'Ya no quedan regalos sin asignar para Aritz aquí';

  Gift newGift(String id, String title, {String? occasion}) => Gift(
    id: id,
    recipientId: 'aritz',
    title: title,
    giverId: null,
    occasionId: occasion,
    status: GiftStatus.idea,
    rawStatus: 'idea',
    plannedCents: 1500,
    surprise: false,
    year: 2026,
  );

  Future<void> giveTo(WidgetTester tester, String chip, String person) async {
    await tester.tap(
      find.bySemanticsLabel(RegExp('^Quién regala: $chip')).first,
    );
    await settle(tester);
    await tester.tap(inSheet(find.text(person)));
    await settle(tester);
    await settle(tester);
  }

  screenTest(
    'al dar el último regalo sin asignar desde su hoja, el título lo dice '
    'sin hablar de todos los regalos',
    (tester, phone) async {
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      await openFamily(tester);
      await tester.tap(find.bySemanticsLabel('1 sin asignar'));
      await settle(tester);
      expect(inSheet(find.text(noneLeft)), findsNothing);
      await giveTo(tester, 'Sin asignar', 'Tío Pere');
      expect(inSheet(find.text(noneLeft)), findsOneWidget);
      expect(find.byKey(kRepartoSheetKey), findsOneWidget);
    },
    size: const Size(390, 1500),
  );

  screenTest(
    'si entra un regalo sin asignar con la hoja abierta, no dice que no '
    'queda ninguno y lo cuenta y lo lista',
    (tester, phone) async {
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      await openFamily(tester);
      await tester.tap(find.bySemanticsLabel('1 sin asignar'));
      await settle(tester);
      await giveTo(tester, 'Sin asignar', 'Tío Pere');
      expect(inSheet(find.text(noneLeft)), findsOneWidget);

      unawaited(
        phone.container
            .read(familyControllerProvider.notifier)
            .upsertGift(newGift('g-new', 'Cometa')),
      );
      await settle(tester);
      expect(inSheet(find.text(noneLeft)), findsNothing);
      expect(inSheet(find.text('Cometa')), findsOneWidget);
      expect(inSheet(find.textContaining('1 regalo ·')), findsOneWidget);
    },
    size: const Size(390, 1500),
  );

  screenTest(
    'con una ocasión elegida, la hoja cuenta lo de esa ocasión: un regalo '
    'sin asignar de otra no cambia el mensaje',
    (tester, phone) async {
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      await openFamily(tester);
      await tester.ensureVisible(find.text('Reyes').first);
      await settle(tester);
      await tester.tap(find.text('Reyes').first);
      await settle(tester);
      await tester.tap(find.bySemanticsLabel('1 sin asignar'));
      await settle(tester);
      await giveTo(tester, 'Sin asignar', 'Tío Pere');
      expect(inSheet(find.text(noneLeft)), findsOneWidget);

      // Otra ocasión (Tió): fuera de lo que se ve, no cuenta.
      unawaited(
        phone.container
            .read(familyControllerProvider.notifier)
            .upsertGift(newGift('g-tio', 'Cometa', occasion: 'seed-santa')),
      );
      await settle(tester);
      expect(inSheet(find.text(noneLeft)), findsOneWidget);
      // Uno de Reyes sí.
      unawaited(
        phone.container
            .read(familyControllerProvider.notifier)
            .upsertGift(newGift('g-rey', 'Peonza', occasion: 'seed-kings')),
      );
      await settle(tester);
      expect(inSheet(find.text(noneLeft)), findsNothing);
    },
    size: const Size(390, 1500),
  );

  screenTest(
    'la cabecera de una celda cuenta lo que tiene ahora (importe exacto) y '
    'pasa a vacía al quedarse sin regalos, con los sin asignar a mano',
    (tester, phone) async {
      await openSheet(tester, phone);
      // Importes distintos: la estación (49,99 gastado) y el pijama (24) son
      // de «Nosotros» para Aritz; el resumen suma 73,99.
      expect(
        inSheet(
          find.textContaining('2 regalos · ${formatCents(7399, 'es')} ·'),
        ),
        findsOneWidget,
      );

      // Se reparte el último de la lista (el pijama): queda la estación.
      await tester.tap(
        find.bySemanticsLabel(RegExp('^Quién regala: Nosotros')).last,
      );
      await settle(tester);
      await tester.tap(inSheet(find.text('Tío Pere')));
      await settle(tester);
      await settle(tester);
      expect(
        inSheet(find.textContaining('1 regalo · ${formatCents(4999, 'es')} ·')),
        findsOneWidget,
      );
      expect(inSheet(find.textContaining('2 regalos ·')), findsNothing);

      await giveTo(tester, 'Nosotros', 'Yayos de Terrassa');
      expect(
        inSheet(find.text('Aún no hay regalos de Nosotros para Aritz')),
        findsOneWidget,
      );
      // La pista manda tocar «Sin asignar» en un regalo: el patinete, que
      // sigue sin asignar, está en la lista con ese chip.
      expect(
        inSheet(find.textContaining('Toca «Sin asignar» en un regalo')),
        findsOneWidget,
      );
      expect(inSheet(find.text('Patinete')), findsOneWidget);
      expect(inSheet(find.text(pijama)), findsOneWidget);
      await giveTo(tester, 'Sin asignar', 'Nosotros');
      expect((await gift(tester, phone, 'Patinete')).giverId, 'us');
      // La celda ya no está vacía y el patinete sigue en la lista.
      expect(inSheet(find.textContaining('1 regalo ·')), findsOneWidget);
      expect(inSheet(find.text('Patinete')), findsOneWidget);
    },
    size: const Size(390, 1500),
  );

  screenTest(
    'añadir un regalo desde la hoja por el editor: al volver, la hoja lo '
    'lista y cuenta 3 regalos',
    (tester, phone) async {
      await openSheet(tester, phone);
      expect(inSheet(find.textContaining('2 regalos ·')), findsOneWidget);

      await tester.tap(inSheet(find.text('Añadir regalo')));
      await settle(tester);
      expect(find.text('Nuevo regalo'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'Regalo'),
        'Linterna frontal',
      );
      await tapText(tester, 'Guardar');
      await settle(tester);

      expect(find.byKey(kRepartoSheetKey), findsOneWidget);
      expect(inSheet(find.text('Linterna frontal')), findsOneWidget);
      expect(inSheet(find.textContaining('3 regalos ·')), findsOneWidget);
      expect(inSheet(find.textContaining('2 regalos ·')), findsNothing);
    },
    size: const Size(390, 1500),
  );

  screenTest(
    'en la hoja, la pulsación larga de la casilla abre el selector y tocar '
    'el título no cambia el estado',
    (tester, phone) async {
      await openSheet(tester, phone);

      await tester.longPress(inSheet(find.bySemanticsLabel(label)));
      await settle(tester);
      expect(find.text('Estado de $pijama'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await settle(tester);
      expect(find.text('Estado de $pijama'), findsNothing);

      // El título sigue abriendo el regalo, sin tocar su estado.
      await tester.tap(inSheet(find.text(pijama)));
      await settle(tester);
      expect((await gift(tester, phone, pijama)).status, GiftStatus.arrived);
      expect(find.byType(TextField), findsWidgets);
    },
    size: const Size(390, 1500),
  );

  screenTest(
    'el selector abierto desde la hoja se cierra si el regalo se borra, y no '
    'escribe nada',
    (tester, phone) async {
      await openSheet(tester, phone);
      await tester.longPress(inSheet(find.bySemanticsLabel(label)));
      await settle(tester);
      expect(find.text('Estado de $pijama'), findsOneWidget);

      final id = (await gift(tester, phone, pijama)).id;
      await driveAsync(tester, () => familyOf(phone).deleteGift(id));
      await settle(tester);

      // El selector se fue solo; el regalo sigue borrado y la hoja abierta.
      expect(find.text('Estado de $pijama'), findsNothing);
      expect(find.byKey(kRepartoSheetKey), findsOneWidget);
      final state = await familyState(tester, phone);
      expect(state.view.gifts.where((g) => g.id == id), isEmpty);
      expect(tester.takeException(), isNull);
    },
    size: const Size(390, 1500),
  );

  screenTest(
    'una escritura protegida que ya quedó guardada en este móvil cuenta como '
    'guardada: avisa con «Deshacer», sin errores',
    (tester, phone) async {
      _ProtectedStatusFamily.savedLocally = true;
      await openSheet(tester, phone);
      await tester.tap(inSheet(find.bySemanticsLabel(label)));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('$pijama: Envuelto'), findsOneWidget);
      expect(find.text('Deshacer'), findsOneWidget);
    },
    overrides: [
      familyControllerProvider.overrideWith(_ProtectedStatusFamily.new),
    ],
    size: const Size(390, 1500),
  );

  screenTest(
    'una escritura protegida rechazada avisa de que no se guardó, sin '
    'errores ni «Deshacer»',
    (tester, phone) async {
      _ProtectedStatusFamily.savedLocally = false;
      await openSheet(tester, phone);
      await tester.tap(inSheet(find.bySemanticsLabel(label)));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.text(protectedRejection), findsOneWidget);
      expect(find.text('Deshacer'), findsNothing);
      expect((await gift(tester, phone, pijama)).status, GiftStatus.arrived);
    },
    overrides: [
      familyControllerProvider.overrideWith(_ProtectedStatusFamily.new),
    ],
    size: const Size(390, 1500),
  );

  screenTest(
    'si el guardado de quién regala falla al cerrar la hoja enseguida, el '
    'aviso sigue en pantalla cuando la hoja ya no está',
    (tester, phone) async {
      await openSheet(tester, phone);
      await tester.tap(
        find.bySemanticsLabel(RegExp('^Quién regala: Nosotros')).first,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(inSheet(find.bySemanticsLabel('Tío Pere')));
      await tester.pump();
      // Se cierra tocando fuera antes de que acabe de plegarse y guardar.
      await tester.tapAt(const Offset(195, 20));
      await settle(tester);

      expect(find.byKey(kRepartoSheetKey), findsNothing);
      expect(find.text(notSaved), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    overrides: [familyControllerProvider.overrideWith(_FailingGiverFamily.new)],
    size: const Size(390, 1500),
  );

  screenTest(
    'el detector de cierre de detrás de la hoja no añade una acción de toque '
    'sin nombre: solo queda «Cerrar»',
    (tester, phone) async {
      await openSheet(tester, phone);

      // Sin plan, la casilla se puede usar.
      expect(inSheet(find.bySemanticsLabel(label)), findsOneWidget);

      // Solo el velo (con su «Cerrar») lleva una acción de toque que cubra la
      // pantalla; el detector de debajo de la hoja no añade otra.
      final window = tester.view.physicalSize;
      final covering = <String>[];
      void visit(SemanticsNode n) {
        final data = n.getSemanticsData();
        final big =
            n.rect.width >= window.width * 0.8 &&
            n.rect.height >= window.height * 0.5;
        if (big && data.hasAction(SemanticsAction.tap)) {
          covering.add(data.label);
        }
        n.visitChildren((c) {
          visit(c);
          return true;
        });
      }

      visit(tester.getSemantics(find.byType(MaterialApp).first));
      expect(covering.where((l) => l == 'Cerrar'), hasLength(1));
      // El nodo que envuelve al velo, sin nombre, ya estaba; no hay un tercero.
      expect(covering, hasLength(2), reason: '$covering');
    },
    size: const Size(390, 1500),
  );

  screenTest(
    'la casilla de un deseo cogido por otra persona no ofrece cambiar el '
    'estado',
    (tester, phone) async {
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      await openFamily(tester);
      await tester.tap(
        find.bySemanticsLabel(RegExp('^Nosotros para Aritz: 2 regalos')),
      );
      await settle(tester);
      // Solo el otro regalo se puede cambiar; el del plan ajeno enseña el
      // estado sin acción.
      expect(
        inSheet(find.bySemanticsLabel(RegExp('^Cambiar estado de '))),
        findsOneWidget,
      );
      expect(inSheet(find.bySemanticsLabel('Estado: Llegó')), findsOneWidget);
      await tester.tap(inSheet(find.bySemanticsLabel('Estado: Llegó')));
      await settle(tester);
      expect(find.text('Deshacer'), findsNothing);
      expect(tester.takeException(), isNull);
    },
    overrides: [
      wishReaderProvider.overrideWithValue('leo'),
      wishPlanOfGiftProvider.overrideWith(
        (ref, id) => id == 'g1'
            ? const WishPlan(
                planId: 'p1',
                recipientId: 'aritz',
                sourceWishId: 'w1',
                claimantPersonId: 'nora',
                title: pijama,
                status: GiftStatus.arrived,
                giverId: 'us',
              )
            : null,
      ),
    ],
    size: const Size(390, 1500),
  );

  screenTest(
    'en una ventana ancha, el selector de estado se centra en el mismo panel '
    'que la hoja',
    (tester, phone) async {
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      await openFamily(tester);
      await tester.tap(cellOf('aritz', 'us'));
      await settle(tester);
      final sheet = tester.getRect(find.byKey(kRepartoSheetKey));
      expect(sheet.width, 560);

      await tester.longPress(inSheet(find.bySemanticsLabel(label)));
      await settle(tester);
      expect(find.text('Estado de $pijama'), findsOneWidget);
      final picker = tester.getRect(find.byType(BottomSheet));
      expect(picker.center.dx, closeTo(sheet.center.dx, 0.5));
    },
    size: const Size(800, 1280),
  );
  screenTest(
    'si «Deshacer» se rechaza, avisa de que no se guardó y el estado sigue '
    'cambiado',
    (tester, phone) async {
      await openSheet(tester, phone);
      await tester.tap(inSheet(find.bySemanticsLabel(label)));
      await settle(tester);
      expect((await gift(tester, phone, pijama)).status, GiftStatus.wrapped);
      await tester.tap(find.text('Deshacer'));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.text(protectedRejection), findsOneWidget);
      expect((await gift(tester, phone, pijama)).status, GiftStatus.wrapped);
    },
    overrides: [familyControllerProvider.overrideWith(_UndoRejectedFamily.new)],
    size: const Size(390, 1500),
  );

  screenTest(
    'si el guardado de quién regala ya había empezado al cerrar la hoja, '
    'espera a verlo acabar y su aviso no se pierde',
    (tester, phone) async {
      _FailingGiverFamily.delayMs = 1000;
      addTearDown(() => _FailingGiverFamily.delayMs = 300);
      await openSheet(tester, phone);
      await tester.tap(
        find.bySemanticsLabel(RegExp('^Quién regala: Nosotros')).first,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(inSheet(find.bySemanticsLabel('Tío Pere')));
      // El chip cambia y la fila se pliega (~560 ms): el guardado ya corre.
      await tester.pump(const Duration(milliseconds: 700));
      await tester.tapAt(const Offset(195, 20));
      // El guardado tarda 1 s en rechazarse: la hoja lo espera para irse.
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(kRepartoSheetKey), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);

      expect(find.byKey(kRepartoSheetKey), findsNothing);
      expect(find.text(notSaved), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    overrides: [familyControllerProvider.overrideWith(_FailingGiverFamily.new)],
    size: const Size(390, 1500),
  );

  screenTest(
    'si el selector se reconstruye mientras se va, no cierra la hoja de '
    'debajo',
    (tester, phone) async {
      await openSheet(tester, phone);
      await tester.longPress(inSheet(find.bySemanticsLabel(label)));
      await settle(tester);
      final id = (await gift(tester, phone, pijama)).id;
      await driveAsync(tester, () => familyOf(phone).deleteGift(id));
      // Con el selector yéndose, un cambio de medidas lo reconstruye.
      await tester.pump(const Duration(milliseconds: 40));
      tester.view.physicalSize = const Size(391, 1500);
      await tester.pump(const Duration(milliseconds: 40));
      await settle(tester);

      expect(find.text('Estado de $pijama'), findsNothing);
      expect(find.byKey(kRepartoSheetKey), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    size: const Size(390, 1500),
  );
}
