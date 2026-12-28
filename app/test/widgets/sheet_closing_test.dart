// I4: elegir en una hoja y tocar fuera mientras baja hacía un `pop` de más y
// se llevaba la pantalla de debajo.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/widgets/picker_field.dart';
import 'package:regalos/features/settings/presentation/language_row.dart';

import '../helpers/pump_app.dart';

void main() {
  Future<void> tapOutside(WidgetTester tester) async {
    await tester.tapAt(const Offset(195, 20));
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pumpAndSettle();
  }

  testWidgets('idioma: tocar fuera mientras la hoja se cierra no deja la '
      'pantalla negra', (tester) async {
    final scope = await scopeWith(
      const SizedBox(width: 390, height: 64, child: LanguageRow()),
    );
    await pumpThemed(tester, scope, surfaceSize: const Size(390, 844));
    await tester.tap(find.byType(LanguageRow));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Català'));
    // Casi al final de la pausa: la hoja aún está bajando cuando salta.
    await tester.pump(const Duration(milliseconds: 300));
    await tapOutside(tester);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.byType(LanguageRow), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('selector de un campo: tocar fuera durante la pausa no cierra '
      'la pantalla de debajo', (tester) async {
    await pumpThemed(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => showPickerSheet<String>(
            context,
            title: 'Quién regala',
            options: const [
              PickerOption(value: 'a', label: 'Aritz'),
              PickerOption(value: 'n', label: 'Nora'),
            ],
          ),
          child: const Text('Abrir'),
        ),
      ),
      surfaceSize: const Size(390, 844),
    );
    await tester.tap(find.text('Abrir'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Nora'));
    await tester.pump(const Duration(milliseconds: 80));
    await tapOutside(tester);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('Abrir'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
