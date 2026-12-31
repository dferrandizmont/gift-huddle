// Segunda ronda del código de recuperación en la interfaz: las salidas de la
// lista traspasada, la recuperación a medias en la bienvenida, el PIN antes de
// enseñar, sustituir o quitar, cancelar según la fase y el bloqueo de capturas.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/widgets/settings_row.dart';
import 'package:regalos/features/family/application/protection_providers.dart';
import 'package:regalos/features/lock/presentation/pin_pad.dart';
import 'package:regalos/features/recovery/presentation/recovery_restore_screen.dart';
import 'package:regalos/features/recovery/presentation/transferred_gate.dart';
import 'package:regalos/features/sync/application/recovery_providers.dart';

import '../helpers/screens.dart';
import 'recovery_ui_test.dart'
    show
        clipboardWrites,
        createUntilWords,
        display,
        fake,
        openRecover,
        openRecoveryRow,
        pasteAll,
        recoveryTest,
        spin;
import 'settings_test.dart' show openSettings;

const _pendingNotClaimed = RecoveryStatus(
  RecoveryReadiness.needsAttention,
  phase: RecoveryPhase.needsAttention,
  cause: 'network',
);

const _pendingClaimed = RecoveryStatus(
  RecoveryReadiness.needsAttention,
  phase: RecoveryPhase.needsAttention,
  cause: 'missing_common_keyring',
  claimSent: true,
);

Future<void> typePin(WidgetTester tester, String pin) async {
  for (final digit in pin.split('')) {
    await tester.tap(find.text(digit));
    await tester.pump();
  }
}

/// Da tiempo a lo real (comprobar el PIN, almacenes) y repinta.
Future<void> real(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 300)),
  );
  await spin(tester, 4);
}

/// Los campos de las 24 palabras: solo los de la pantalla de recuperar, no el
/// buscador de la app que queda tapada debajo de la puerta.
Finder get _words => find.descendant(
  of: find.byType(RecoveryRestoreScreen),
  matching: find.byType(TextField),
);

void main() {
  group('la copia que la app pone al día sola', () {
    recoveryTest(
      'no se ofrece cancelar lo que no se cancela',
      (tester, phone) async {
        await seedSample(tester, phone);
        await pumpRegalos(tester, phone);
        await openSettings(tester);
        final row = find.widgetWithText(SettingsRow, 'Código de recuperación');
        await tester.ensureVisible(row);
        await tester.pump();
        await tester.tap(row);
        await spin(tester);
        expect(find.text('Preparando la copia…'), findsOneWidget);
        expect(find.text('Cancelar la preparación'), findsNothing);
      },
      initial: const RecoveryStatus(
        RecoveryReadiness.updatePending,
        canCancel: false,
      ),
    );

    recoveryTest(
      'si hoy no caben más copias se dice, y qué hacer',
      (tester, phone) async {
        await seedSample(tester, phone);
        await pumpRegalos(tester, phone);
        await openRecoveryRow(tester);
        expect(
          find.text('El código todavía no cubre el último cambio'),
          findsOneWidget,
        );
        expect(
          find.textContaining('conserva este móvil y abre la app mañana'),
          findsOneWidget,
        );
        expect(find.text('Preparando la copia…'), findsNothing);
        expect(find.text('Código preparado'), findsNothing);
        expect(find.text('Cancelar la preparación'), findsNothing);
        // Alguien puede conocer las palabras: anularlo no espera a mañana.
        final remove = find.widgetWithText(SettingsRow, 'Borrar el código');
        await tester.scrollUntilVisible(
          remove,
          120,
          scrollable: find
              .ancestor(
                of: find.text('El código todavía no cubre el último cambio'),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        expect(tester.widget<SettingsRow>(remove).onTap, isNotNull);
        expect(tester.takeException(), isNull);
      },
      initial: const RecoveryStatus(
        RecoveryReadiness.updatePending,
        canCancel: false,
        postponed: true,
      ),
      size: const Size(320, 700),
      textScale: 2,
    );
  });

  recoveryTest(
    'cambiar el código demasiadas veces en un día no es falta de conexión',
    (tester, phone) async {
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      await openRecoveryRow(tester);
      expect(find.text('Demasiados intentos por ahora'), findsOneWidget);
      expect(find.text('Preparando la copia…'), findsNothing);
      expect(find.text('Sin conexión'), findsNothing);
      expect(find.text('Cancelar la preparación'), findsOneWidget);
    },
    initial: const RecoveryStatus(
      RecoveryReadiness.updatePending,
      cause: 'rate_limited',
    ),
  );

  recoveryTest(
    'lista traspasada: a quien no ve sus regalos no se le dice que no tiene',
    (tester, phone) async {
      await seedSample(tester, phone, extraPeople: 2);
      await pumpRegalos(tester, phone);
      Finder inside(String text) => find.descendant(
        of: find.byType(TransferredScreen),
        matching: find.text(text, skipOffstage: false),
        skipOffstage: false,
      );
      expect(inside('Regalos ocultos'), findsOneWidget);
      // La otra persona sin regalos, que no se oculta, lo sigue diciendo.
      expect(inside('Sin regalos'), findsOneWidget);
    },
    initial: const RecoveryStatus(RecoveryReadiness.transferred),
    overrides: [
      ownHiddenPeopleProvider.overrideWithValue({'extra0'}),
    ],
  );

  group('lista traspasada: salidas', () {
    recoveryTest('«Borrar todo de este móvil» pide confirmación', (
      tester,
      phone,
    ) async {
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      await tester.tap(find.text('Borrar los datos de esta app'));
      await settle(tester);
      expect(find.text('¿Borrar todo?'), findsOneWidget);
      expect(find.text('Continuar'), findsOneWidget);
    }, initial: const RecoveryStatus(RecoveryReadiness.transferred));
  });

  group('recuperación a medias en la bienvenida', () {
    recoveryTest(
      'avisa, no deja crear ni unirse y reanuda en la pantalla de recuperar',
      (tester, phone) async {
        await pumpRegalos(tester, phone);
        expect(find.text('Recuperación pendiente'), findsOneWidget);
        expect(
          tester
              .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Empezar'),
              )
              .onPressed,
          isNull,
        );
        final resume = find.text('Reanudar');
        await tester.ensureVisible(resume);
        await tester.pump();
        await tester.tap(resume);
        await settle(tester);
        // Se ve el estado real, no el formulario.
        expect(_words, findsNothing);
      },
      initial: _pendingNotClaimed,
    );

    recoveryTest(
      'cancelar antes de la reclamación: texto de datos temporales',
      (tester, phone) async {
        await pumpRegalos(tester, phone);
        final cancel = find.text('Cancelar la recuperación');
        await tester.ensureVisible(cancel);
        await tester.pump();
        await tester.tap(cancel);
        await settle(tester);
        expect(find.textContaining('datos temporales'), findsOneWidget);
        expect(
          find.textContaining('ya solo puedes consultar la lista'),
          findsNothing,
        );
        await tester.tap(find.text('Cancelar recuperación'));
        await settle(tester);
        expect(fake.calls, contains('abandon'));
        expect(find.text('Recuperación pendiente'), findsNothing);
      },
      initial: _pendingNotClaimed,
    );

    recoveryTest('cancelar después de la reclamación: dice que no se deshace', (
      tester,
      phone,
    ) async {
      await pumpRegalos(tester, phone);
      final cancel = find.text('Cancelar la recuperación');
      await tester.ensureVisible(cancel);
      await tester.pump();
      await tester.tap(cancel);
      await settle(tester);
      expect(find.textContaining('Si cancelas, seguirá así'), findsOneWidget);
      expect(find.textContaining('datos temporales'), findsNothing);
    }, initial: _pendingClaimed);

    recoveryTest(
      'salir de la pantalla de recuperar a medias pregunta y no pierde nada',
      (tester, phone) async {
        await pumpRegalos(tester, phone);
        final resume = find.text('Reanudar');
        await tester.ensureVisible(resume);
        await tester.pump();
        await tester.tap(resume);
        await settle(tester);
        await tester.tap(find.bySemanticsLabel('Atrás'));
        await settle(tester);
        expect(find.text('¿Salir de la recuperación?'), findsOneWidget);
        await tester.tap(find.text('Seguir aquí'));
        await settle(tester);
        expect(fake.calls, isNot(contains('abandon')));
        await tester.tap(find.bySemanticsLabel('Atrás'));
        await settle(tester);
        await tester.tap(find.text('Salir'));
        await settle(tester);
        // Vuelve a la bienvenida, con el aviso todavía.
        expect(find.text('Recuperación pendiente'), findsOneWidget);
        expect(fake.calls, isNot(contains('abandon')));
      },
      initial: _pendingNotClaimed,
    );

    recoveryTest(
      'una recuperación que sigue al abrir se puede reanudar o cancelar',
      (tester, phone) async {
        await pumpRegalos(tester, phone);
        final resume = find.text('Reanudar');
        await tester.ensureVisible(resume);
        await tester.pump();
        await tester.tap(resume);
        await spin(tester, 10);
        expect(find.text('Recuperando la lista'), findsOneWidget);
        expect(find.text('Reanudar'), findsOneWidget);
        expect(find.text('Cancelar la recuperación'), findsOneWidget);
      },
      initial: const RecoveryStatus(
        RecoveryReadiness.updatePending,
        phase: RecoveryPhase.downloading,
        claimSent: true,
      ),
    );
  });

  group('PIN o huella', () {
    recoveryTest('las palabras guardadas no se consumen hasta pasar el PIN', (
      tester,
      phone,
    ) async {
      fake.reclaim = display;
      await seedSample(tester, phone, pin: true);
      await pumpRegalos(tester, phone);
      await openRecoveryRow(tester);
      await tester.tap(find.text('Crear código de recuperación'));
      await real(tester);
      // Se sabe que hay palabras, sin consumirlas.
      expect(fake.calls, contains('has'));
      await tester.tap(find.text('Continuar'));
      await real(tester);
      expect(
        find.text('Escribe tu PIN para ver las palabras.'),
        findsOneWidget,
      );
      expect(fake.calls, isNot(contains('take')));
      // El PIN guardado tiene cuatro dígitos: tanto el dibujo como la
      // etiqueta usan esa longitud antes de mostrar las palabras.
      expect(
        tester
            .widget<Row>(
              find.descendant(
                of: find.byType(PinDots),
                matching: find.byType(Row),
              ),
            )
            .children,
        hasLength(4),
      );
      expect(find.bySemanticsLabel('PIN: 0 de 4 dígitos'), findsOneWidget);
      await typePin(tester, '1234');
      expect(find.bySemanticsLabel('PIN: 4 de 4 dígitos'), findsOneWidget);
      await typePin(tester, '5');
      expect(find.bySemanticsLabel('PIN: 4 de 4 dígitos'), findsOneWidget);
      await tester.tap(find.text('Continuar'));
      await real(tester);
      await settle(tester);
      expect(fake.calls, contains('take'));
      expect(find.text('Tus 24 palabras'), findsOneWidget);
    });

    recoveryTest('quitar el código pide el PIN después de confirmar', (
      tester,
      phone,
    ) async {
      await seedSample(tester, phone, pin: true);
      await pumpRegalos(tester, phone);
      await openRecoveryRow(tester);
      await tapText(tester, 'Borrar el código');
      await tapText(tester, 'Borrar código');
      await real(tester);
      expect(
        find.text('Escribe tu PIN para borrar el código.'),
        findsOneWidget,
      );
      expect(fake.calls, isNot(contains('retire')));
      await typePin(tester, '1234');
      await tester.tap(find.text('Continuar'));
      await real(tester);
      await settle(tester);
      expect(fake.calls, contains('retire'));
    }, initial: const RecoveryStatus(RecoveryReadiness.prepared));
  });

  group('pegar y cancelar', () {
    recoveryTest('el atajo de pegar también limpia un código válido', (
      tester,
      phone,
    ) async {
      await pumpRegalos(tester, phone);
      await openRecover(tester);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.getData') {
            return {'text': display.words.join(' ')};
          }
          if (call.method == 'Clipboard.setData') {
            clipboardWrites.add((call.arguments as Map)['text'] as String);
          }
          return null;
        },
      );
      await tester.tap(find.byType(TextField).first);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await spin(tester);
      expect(find.text('24 de 24 palabras'), findsOneWidget);
      expect(clipboardWrites, ['']);
    });

    recoveryTest('pegar desde un campo también limpia un código válido', (
      tester,
      phone,
    ) async {
      await pumpRegalos(tester, phone);
      await openRecover(tester);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.hasStrings') return {'value': true};
          if (call.method == 'Clipboard.getData') {
            return {'text': display.words.join(' ')};
          }
          if (call.method == 'Clipboard.setData') {
            clipboardWrites.add((call.arguments as Map)['text'] as String);
          }
          return null;
        },
      );
      await tester.longPress(find.byType(TextField).first);
      await spin(tester);
      final menu = tester.widget<AdaptiveTextSelectionToolbar>(
        find.byType(AdaptiveTextSelectionToolbar),
      );
      menu.buttonItems!
          .singleWhere((item) => item.type == ContextMenuButtonType.paste)
          .onPressed!();
      await spin(tester);
      expect(find.text('24 de 24 palabras'), findsOneWidget);
      expect(clipboardWrites, ['']);
    });

    recoveryTest('conserva el contenido que reemplazó el código copiado', (
      tester,
      phone,
    ) async {
      await pumpRegalos(tester, phone);
      await openRecover(tester);
      var reads = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.getData') {
            return {
              'text': reads++ == 0 ? display.words.join(' ') : 'Texto nuevo',
            };
          }
          if (call.method == 'Clipboard.setData') {
            clipboardWrites.add((call.arguments as Map)['text'] as String);
          }
          return null;
        },
      );
      await pasteAll(tester, display.words.join(' '));
      expect(find.text('24 de 24 palabras'), findsOneWidget);
      expect(clipboardWrites, isEmpty);
      expect(reads, 2);
    });

    recoveryTest('pegar texto ajeno de 24 palabras lo conserva', (
      tester,
      phone,
    ) async {
      await pumpRegalos(tester, phone);
      await openRecover(tester);
      await pasteAll(tester, List.filled(24, 'invalida123').join(' '));
      expect(clipboardWrites, isEmpty);
    });

    recoveryTest('pegar las 24 palabras vacía el portapapeles', (
      tester,
      phone,
    ) async {
      await pumpRegalos(tester, phone);
      await openRecover(tester);
      await pasteAll(tester, display.words.join(' '));
      expect(find.text('24 de 24 palabras'), findsOneWidget);
      expect(clipboardWrites, ['']);
    });

    recoveryTest('una preparación atascada se cancela con confirmación', (
      tester,
      phone,
    ) async {
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      await openSettings(tester);
      final row = find.widgetWithText(SettingsRow, 'Código de recuperación');
      await tester.ensureVisible(row);
      await tester.pump();
      await tester.tap(row);
      await spin(tester);
      expect(find.text('Cancelar la preparación'), findsOneWidget);
      await tester.tap(find.text('Cancelar la preparación'));
      await spin(tester);
      expect(find.text('¿Cancelar la preparación del código?'), findsOneWidget);
      await tester.tap(find.text('Cancelar preparación'));
      await spin(tester, 8);
      expect(fake.calls, contains('cancelMaintenance'));
    }, initial: const RecoveryStatus(RecoveryReadiness.updatePending));

    recoveryTest(
      'una recuperación a medias se cancela desde el estado de Ajustes',
      (tester, phone) async {
        await seedSample(tester, phone);
        await pumpRegalos(tester, phone);
        await openRecoveryRow(tester);
        expect(find.text('Cancelar la recuperación'), findsOneWidget);
        await tester.tap(find.text('Cancelar la recuperación'));
        await settle(tester);
        expect(find.textContaining('Si cancelas, seguirá así'), findsOneWidget);
        await tester.tap(find.text('Cancelar recuperación'));
        await settle(tester);
        expect(fake.calls, contains('abandon'));
      },
      initial: _pendingClaimed,
    );
  });

  group('bloqueo de capturas', () {
    recoveryTest('en Android se bloquea solo mientras se ven las palabras', (
      tester,
      phone,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final calls = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('com.dferrandizmont.regalos/incoming'),
        (call) async {
          calls.add('${call.method}:${call.arguments}');
          return null;
        },
      );
      try {
        await createUntilWords(tester, phone);
        expect(calls, contains('setSecure:true'));
        expect(calls.where((c) => c == 'setSecure:false'), isEmpty);
        // El QR también está bajo el bloqueo y el aviso no dice nada raro.
        expect(find.textContaining('no puede bloquear'), findsNothing);
        await tapText(tester, 'Ya las he guardado');
        final asked = RegExp(r'\d+')
            .allMatches(
              tester
                  .widgetList<Text>(find.textContaining('Escribe las palabras'))
                  .first
                  .data!,
            )
            .map((m) => int.parse(m[0]!))
            .toList();
        for (var i = 0; i < 3; i++) {
          await tester.enterText(
            find.byType(TextField).at(i),
            display.words[asked[i] - 1],
          );
        }
        await tapText(tester, 'Comprobar');
        // Al salir de las palabras, se quita.
        expect(calls.last, 'setSecure:false');
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    recoveryTest('en iPhone el aviso dice que no se pueden bloquear', (
      tester,
      phone,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        await createUntilWords(tester, phone);
        expect(find.textContaining('no puede bloquear'), findsOneWidget);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });

  group('puerta: atrás en la lista traspasada', () {
    const transferred = RecoveryStatus(
      RecoveryReadiness.transferred,
      installationTransferred: true,
    );

    recoveryTest('el botón atrás del sistema cierra el aviso y luego sale', (
      tester,
      phone,
    ) async {
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      final exits = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'SystemNavigator.pop') {
            exits.add(call.method);
          }
          return null;
        },
      );
      await tester.tap(find.text('Borrar los datos de esta app'));
      await settle(tester);
      expect(find.text('Cancelar'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.text('Cancelar'), findsNothing);
      expect(exits, isEmpty);
      // Ya en la pantalla de solo lectura, atrás sale de la app.
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(exits, ['SystemNavigator.pop']);
    }, initial: transferred);
  });

  group('atrás con una ruta apilada bajo la puerta', () {
    recoveryTest(
      'el atrás del sistema es de la puerta y no saca las rutas de debajo',
      (tester, phone) async {
        await seedSample(tester, phone);
        // En un móvil real, el despachador de atrás del router ya está
        // registrado en el binding cuando nace la puerta: aquí se registra
        // antes de montar la app para que el orden sea el peor.
        final router = phone.container.read(routerProvider);
        WidgetsBinding.instance.addObserver(
          router.backButtonDispatcher as RootBackButtonDispatcher,
        );
        addTearDown(
          () => WidgetsBinding.instance.removeObserver(
            router.backButtonDispatcher as RootBackButtonDispatcher,
          ),
        );
        await pumpRegalos(tester, phone);
        final exits = <String>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'SystemNavigator.pop') {
              exits.add(call.method);
            }
            return null;
          },
        );
        // Ajustes › Código de recuperación: una ruta apilada en la app.
        await openRecoveryRow(tester);
        final stacked = router.routerDelegate.currentConfiguration.uri
            .toString();
        expect(router.canPop(), isTrue);
        // Mientras se mira, la lista se pasa a otro móvil: sale la puerta.
        fake.push(const RecoveryStatus(RecoveryReadiness.transferred));
        await settle(tester);
        expect(find.byType(TransferredScreen), findsOneWidget);
        await tester.tap(find.text('Borrar los datos de esta app'));
        await settle(tester);
        expect(find.text('Cancelar'), findsOneWidget);
        // Atrás cierra el aviso...
        await tester.binding.handlePopRoute();
        await settle(tester);
        expect(find.text('Cancelar'), findsNothing);
        expect(find.byType(TransferredScreen), findsOneWidget);
        expect(exits, isEmpty);
        // ...y no ha tocado la ruta de debajo.
        expect(router.canPop(), isTrue);
        expect(
          router.routerDelegate.currentConfiguration.uri.toString(),
          stacked,
        );
        // Ya en la pantalla de solo lectura, atrás sale de la app y deja la
        // ruta de debajo donde estaba.
        await tester.binding.handlePopRoute();
        await settle(tester);
        expect(exits, ['SystemNavigator.pop']);
        expect(router.canPop(), isTrue);
        expect(
          router.routerDelegate.currentConfiguration.uri.toString(),
          stacked,
        );
      },
    );
  });

  group('«necesita atención» tiene salida', () {
    recoveryTest(
      'un fallo cerrado se descarta con «Entendido»',
      (tester, phone) async {
        await seedSample(tester, phone);
        await pumpRegalos(tester, phone);
        await openRecoveryRow(tester);
        expect(find.text('Hay que revisar el código'), findsOneWidget);
        expect(find.text('Reintentar'), findsNothing);
        await tester.tap(find.text('Entendido'));
        await settle(tester);
        expect(fake.calls, contains('dismiss'));
        expect(find.text('Crear código de recuperación'), findsOneWidget);
      },
      initial: const RecoveryStatus(
        RecoveryReadiness.needsAttention,
        cause: 'recovery_retired',
        canDismissFailure: true,
      ),
    );

    recoveryTest(
      'tras cancelar una preparación con palabras pendientes se pide el PIN '
      'antes de verlas',
      (tester, phone) async {
        fake.reclaim = display;
        await seedSample(tester, phone, pin: true);
        await pumpRegalos(tester, phone);
        await openSettings(tester);
        final row = find.widgetWithText(SettingsRow, 'Código de recuperación');
        await tester.ensureVisible(row);
        await tester.pump();
        await tester.tap(row);
        await spin(tester);
        await tester.tap(find.text('Cancelar la preparación'));
        await spin(tester);
        await tester.tap(find.text('Cancelar preparación'));
        await real(tester);
        await spin(tester, 8);
        expect(fake.calls, contains('cancelMaintenance'));
        expect(fake.calls, contains('has'));
        // Se abre la pantalla de crear, sin consumir las palabras.
        expect(find.text('Continuar'), findsOneWidget);
        expect(fake.calls, isNot(contains('take')));
        await tester.tap(find.text('Continuar'));
        await real(tester);
        expect(
          find.text('Escribe tu PIN para ver las palabras.'),
          findsOneWidget,
        );
        expect(fake.calls, isNot(contains('take')));
      },
      initial: const RecoveryStatus(RecoveryReadiness.updatePending),
    );
  });

  group('bloqueo de capturas, tercera ronda', () {
    recoveryTest(
      'el bloqueo se pide al abrir recuperar y dura toda la pantalla',
      (tester, phone) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        final calls = <String>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('com.dferrandizmont.regalos/incoming'),
          (call) async {
            calls.add('${call.method}:${call.arguments}');
            return null;
          },
        );
        try {
          await pumpRegalos(tester, phone);
          await openRecover(tester);
          expect(calls.where((c) => c.startsWith('setSecure')), [
            'setSecure:true',
          ]);
          expect(find.byType(TextField), findsNWidgets(24));
          await tester.tap(find.bySemanticsLabel('Atrás'));
          await settle(tester);
          expect(calls.last, 'setSecure:false');
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  });
}
