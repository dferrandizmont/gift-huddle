// La casilla responde en el mismo fotograma del toque: pinta el estado pedido
// sin esperar a guardar ni a reproyectar, y vuelve atrás si no se guarda.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/motion/animated_status_glyph.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/widgets/gift_status_map.dart';
import 'package:regalos/core/widgets/status_checkbox.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/family_providers.dart';
import 'package:regalos/features/gifts/application/pending_gift_status.dart';
import 'package:regalos/features/lock/application/lock_controller.dart';

import '../helpers/memory_stores.dart' show FakePhone;
import '../helpers/screens.dart';

/// El guardado del estado espera a [gate] y, con [fail], dice que el regalo ya
/// no está.
class _GatedFamily extends FamilyController {
  static Completer<void>? gate;
  static bool fail = false;

  @override
  Future<bool> setGiftStatus(
    String id,
    GiftStatus status, {
    String? recipientId,
  }) async {
    final waiting = gate;
    if (waiting != null) await waiting.future;
    if (fail) return false;
    return super.setGiftStatus(id, status, recipientId: recipientId);
  }
}

const _title = 'Bici de 20" con cambios';

final _gated = [familyControllerProvider.overrideWith(_GatedFamily.new)];

/// El estado con el que se pinta la casilla de [title].
GiftStatus _shown(WidgetTester tester, [String title = _title]) {
  final box = tester.widget<StatusCheckbox>(_box(title));
  return GiftStatus.values.firstWhere((s) => s.visualStatus == box.status);
}

Finder _box([String title = _title]) => find
    .byWidgetPredicate((w) => w is StatusCheckbox && w.itemName == title)
    .first;

GiftStatus _saved(FakePhone phone) => _statusOf(phone, 'g4');

GiftStatus _statusOf(FakePhone phone, String id) => phone.container
    .read(familyFullViewProvider)
    .allGifts
    .singleWhere((g) => g.id == id)
    .status;

Map<String, GiftStatus> _pending(FakePhone phone) =>
    phone.container.read(pendingGiftStatusProvider);

Future<void> _openAritz(WidgetTester tester, FakePhone phone) async {
  _GatedFamily.gate = null;
  _GatedFamily.fail = false;
  await seedSample(tester, phone);
  await pumpRegalos(tester, phone);
  await tapText(tester, 'Aritz');
}

Future<void> _tapBox(WidgetTester tester) async {
  await tester.tap(_box());
  await tester.pump();
}

void main() {
  final bought = GiftStatus.decided.next!;
  final after = bought.next!;

  screenTest('la casilla cambia en el mismo fotograma del toque', (
    tester,
    phone,
  ) async {
    await _openAritz(tester, phone);
    _GatedFamily.gate = Completer<void>();
    expect(_shown(tester), GiftStatus.decided);

    await _tapBox(tester);
    expect(_shown(tester), bought);
    expect(_saved(phone), GiftStatus.decided);

    _GatedFamily.gate!.complete();
    await settle(tester);
    expect(_shown(tester), bought);
    expect(_saved(phone), bought);
    expect(_pending(phone), isEmpty);
  }, overrides: _gated);

  screenTest(
    'dos toques seguidos avanzan dos estados y Deshacer vuelve al anterior',
    (tester, phone) async {
      await _openAritz(tester, phone);
      _GatedFamily.gate = Completer<void>();
      await _tapBox(tester);
      await _tapBox(tester);
      expect(_shown(tester), after);
      expect(_saved(phone), GiftStatus.decided);

      _GatedFamily.gate!.complete();
      _GatedFamily.gate = null;
      await settle(tester);
      expect(_saved(phone), after);
      expect(_shown(tester), after);
      expect(_pending(phone), isEmpty);

      _GatedFamily.gate = Completer<void>();
      await tester.tap(find.text('Deshacer'));
      await tester.pump();
      expect(_shown(tester), bought);
      expect(_saved(phone), after);
      _GatedFamily.gate!.complete();
      await settle(tester);
      expect(_saved(phone), bought);
      expect(_pending(phone), isEmpty);
    },
    overrides: _gated,
  );

  screenTest('si no se guarda, la casilla vuelve atrás y avisa', (
    tester,
    phone,
  ) async {
    await _openAritz(tester, phone);
    _GatedFamily.gate = Completer<void>();
    _GatedFamily.fail = true;
    await _tapBox(tester);
    expect(_shown(tester), bought);

    _GatedFamily.gate!.complete();
    await settle(tester);
    expect(_shown(tester), GiftStatus.decided);
    expect(_saved(phone), GiftStatus.decided);
    expect(_pending(phone), isEmpty);
    expect(find.byType(SnackBar), findsOneWidget);
    expect(find.text('Deshacer'), findsNothing);
  }, overrides: _gated);

  screenTest('al bloquear la app se vacía lo pendiente', (tester, phone) async {
    await _openAritz(tester, phone);
    final lock = phone.container.read(lockControllerProvider.notifier);
    await driveAsync(tester, () => lock.setPin('1234'));
    await settle(tester);
    _GatedFamily.gate = Completer<void>();
    await _tapBox(tester);
    expect(_pending(phone), {'g4': bought});

    await driveAsync(tester, lock.lockNow);
    await tester.pump();
    expect(phone.container.read(lockControllerProvider).value?.locked, isTrue);
    expect(_pending(phone), isEmpty);
    _GatedFamily.gate!.complete();
    await settle(tester);
    expect(_pending(phone), isEmpty);
    expect(tester.takeException(), isNull);
  }, overrides: _gated);

  screenTest('si el regalo desaparece se olvida lo pendiente', (
    tester,
    phone,
  ) async {
    await _openAritz(tester, phone);
    _GatedFamily.gate = Completer<void>();
    await _tapBox(tester);
    await driveAsync(tester, () => familyOf(phone).deleteGift('g4'));
    await settle(tester);
    expect(_pending(phone), isEmpty);
    _GatedFamily.gate!.complete();
    await settle(tester);
    expect(_pending(phone), isEmpty);
    expect(tester.takeException(), isNull);
  }, overrides: _gated);

  screenTest(
    'en la ocasión, la fila y el bloque de la persona cambian a la vez',
    (tester, phone) async {
      _GatedFamily.gate = null;
      _GatedFamily.fail = false;
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      phone.container.read(routerProvider).go('/occasions/seed-kings');
      await settle(tester);
      _GatedFamily.gate = Completer<void>();
      int painted(GiftStatus status) => tester
          .widgetList<AnimatedStatusGlyph>(find.byType(AnimatedStatusGlyph))
          .where((g) => g.status == status.visualStatus)
          .length;
      final boughtBefore = painted(bought);

      // La fila de «Por comprar» tiene su propio botón.
      await tester.tap(find.bySemanticsLabel('Marcar como comprado: $_title'));
      await tester.pump();
      // La casilla de «Por comprar» y el dibujo del bloque de Aritz.
      expect(painted(bought), boughtBefore + 2);

      _GatedFamily.gate!.complete();
      await settle(tester);
      expect(_saved(phone), bought);
      expect(_pending(phone), isEmpty);
    },
    size: const Size(390, 1900),
    overrides: _gated,
  );
}
