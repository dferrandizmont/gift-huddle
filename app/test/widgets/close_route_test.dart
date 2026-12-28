import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/lock/data/pin_vault.dart';
import 'package:regalos/features/settings/application/erase_all.dart';
import 'package:regalos/features/settings/presentation/erase_all_dialog.dart';
import 'package:regalos/features/settings/presentation/pin_verify_screen.dart';
import 'package:regalos/l10n/app_localizations_es.dart';

import '../helpers/pump_app.dart';

/// Lo que se cierra solo después de esperar se cierra a sí mismo, aunque
/// mientras tanto se haya abierto otra pantalla encima (una invitación).
void main() {
  final es = AppLocalizationsEs();
  const over = 'Una invitación';

  Future<(NavigatorState, Future<bool?>)> show(
    WidgetTester tester,
    Route<bool> Function(BuildContext context) route,
  ) async {
    await pumpThemed(tester, const Text('Debajo'));
    final context = tester.element(find.text('Debajo'));
    final navigator = Navigator.of(context);
    final result = navigator.push(route(context));
    await tester.pumpAndSettle();
    return (navigator, result);
  }

  Future<void> open(WidgetTester tester, NavigatorState navigator) async {
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text(over)),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text(over), findsOneWidget);
  }

  Future<void> expectOnlyTheOther(
    WidgetTester tester,
    NavigatorState navigator,
    Future<bool?> result,
  ) async {
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    // Not awaited: without an answer it would wait for ever.
    bool? answer;
    unawaited(result.then((value) => answer = value));
    await tester.pump();
    expect(answer, isTrue);
    expect(find.text(over), findsOneWidget, reason: 'it is not taken away');
    navigator.pop();
    await tester.pumpAndSettle();
    expect(find.text('Debajo'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }

  testWidgets('the PIN screen, with something opened while it was checked', (
    tester,
  ) async {
    final check = Completer<PinCheck>();
    final (navigator, result) = await show(
      tester,
      (_) => MaterialPageRoute<bool>(
        builder: (_) => PinVerifyScreen(
          title: 'PIN',
          message: '',
          pinLength: 4,
          onSubmit: (_) => check.future,
        ),
      ),
    );
    for (var i = 0; i < 4; i++) {
      await tester.tap(find.text('1'));
      await tester.pump();
    }
    await tester.tap(find.byType(FilledButton));
    await tester.pump();
    await open(tester, navigator);

    check.complete(const PinOk());
    await expectOnlyTheOther(tester, navigator, result);
    expect(find.byType(PinVerifyScreen), findsNothing);
  });

  testWidgets('«Erase everything», with something opened while the server was '
      'asked', (tester) async {
    final server = Completer<void>();
    final (navigator, result) = await show(
      tester,
      (context) => DialogRoute<bool>(
        context: context,
        builder: (_) => EraseAllDialog(eraser: _Eraser(server.future)),
      ),
    );
    await tester.enterText(find.byKey(kEraseAllFieldKey), es.eraseAllWord);
    await tester.pump();
    await tester.tap(find.byKey(kEraseAllConfirmKey));
    await tester.pump();
    await open(tester, navigator);

    server.complete();
    await expectOnlyTheOther(tester, navigator, result);
    expect(find.byType(EraseAllDialog), findsNothing);
  });
}

class _Eraser implements EraseAll {
  _Eraser(this.answer);

  final Future<void> answer;

  @override
  bool get hasServerCopy => true;

  @override
  Future<EraseAllResult> erase() async {
    await answer;
    return EraseAllResult.complete;
  }

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
