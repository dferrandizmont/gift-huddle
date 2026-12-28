// Segunda ronda de interfaz, familia y código de recuperación: cambio sin
// confirmar, cancelación, límite del servidor con hora, código que se quedó sin
// lista, móvil vacío sin salida, reconectar, móvil quitado, invitación frenada,
// la hora de la última sincronización y un solo «Sincronizando».
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/pairing_v2.dart' show PairingException;
import 'package:regalos/core/widgets/settings_row.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/protection_providers.dart';
import 'package:regalos/features/family/application/self_recipient_provider.dart';
import 'package:regalos/features/family/application/wish_providers.dart';
import 'package:regalos/features/sharing/presentation/join_qr_screen.dart';
import 'package:regalos/features/sync/application/pairing_v2_controller.dart';
import 'package:regalos/features/sync/application/recovery_providers.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/domain/sync_status.dart';
import 'package:regalos/features/sync/presentation/pairing_v2_guest_view.dart';
import 'package:regalos/features/web_device/presentation/connect_web_flow.dart';

import '../helpers/fake_recovery.dart';
import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';
import '../helpers/settings_column.dart';
import '../web_device/presentation/gate_test_support.dart' show l10nOf;
import '../web_device/presentation/mobile_web_support.dart';
import 'recovery_ui_test.dart'
    show
        fake,
        openRecover,
        openRecoveryRow,
        pasteAll,
        recoveryTest,
        spin,
        submit,
        display;
import 'settings_test.dart' show openSettings;

const _tall = Size(390, 1500);
const _land = Size(780, 360);

class _Sync extends SyncController {
  _Sync(this.status);

  final SyncStatus status;

  @override
  SyncStatus build() => status;
}

class _PausedGuest extends PairingV2GuestController {
  bool cancelled = false;

  @override
  PairingV2GuestState build() =>
      const PairingV2GuestState(PairingV2GuestPhase.idle);

  @override
  Future<void> begin(String inviteId, {String deviceName = ''}) async {
    state = PairingV2GuestState(
      PairingV2GuestPhase.opening,
      retryAt: clock.now().add(const Duration(seconds: 45)),
    );
  }

  @override
  void cancel() {
    cancelled = true;
    state = const PairingV2GuestState(PairingV2GuestPhase.cancelled);
  }

  @override
  void reset() {}
}

/// El código de recuperación con el aviso de que el de antes dejó de valer.
class _Departed extends FakeRecovery {
  _Departed() : super(initial: const RecoveryStatus(RecoveryReadiness.absent));

  String? departure = 'lista-antigua';

  @override
  Future<void> dismissDepartureNotice(String sid) async {
    calls.add('dismissDeparture:$sid');
    departure = null;
    ref.invalidate(recoveryDepartureNoticeProvider);
  }
}

List<Override> _removed() => [
  syncProjectionRevokedProvider.overrideWith((ref) async => true),
];

List<Override> _reconnect() => [
  giftsReadStateProvider.overrideWithValue(GiftsReadState.reconnectRequired),
];

Future<void> _openNora(WidgetTester tester, FakePhone phone) async {
  await seedSample(tester, phone);
  await pumpRegalos(tester, phone);
  await tester.ensureVisible(find.text('Nora').first);
  await tester.pump();
  await tapText(tester, 'Nora');
}

Future<void> _openDevices(WidgetTester tester, FakePhone phone) async {
  await seedSample(tester, phone);
  await tester.runAsync(() => familyOf(phone).markPaired(peerName: 'Nora'));
  await pumpRegalos(tester, phone);
  await openSettings(tester);
  await tapVisible(tester, find.text('Móviles de la familia'));
}

void main() {
  setUpAll(loadInter);

  group('código de recuperación', () {
    recoveryTest(
      'un cambio sin confirmar dice que las palabras anteriores siguen '
      'valiendo',
      (tester, phone) async {
        await seedSample(tester, phone);
        await pumpRegalos(tester, phone);
        await openSettings(tester);
        expect(find.text('Cambio sin confirmar'), findsOneWidget);
        await tapVisible(
          tester,
          find.widgetWithText(SettingsRow, 'Código de recuperación'),
        );
        expect(find.text('Falta confirmar las palabras nuevas'), findsOneWidget);
        expect(
          find.textContaining('Las palabras anteriores siguen valiendo'),
          findsOneWidget,
        );
        expect(find.textContaining('se creará un código nuevo'), findsNothing);
        expect(find.text('Continuar'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
      initial: const RecoveryStatus(
        RecoveryReadiness.confirmationPending,
        cause: 'rotation_confirmation_required',
      ),
      size: const Size(360, 900),
      textScale: 2,
    );

    recoveryTest(
      'mientras se cancela no se ofrece nada más',
      (tester, phone) async {
        await seedSample(tester, phone);
        await pumpRegalos(tester, phone);
        await openSettings(tester);
        final row = find.widgetWithText(SettingsRow, 'Código de recuperación');
        await tester.ensureVisible(row);
        await tester.pump();
        await tester.tap(row);
        // La tarjeta gira mientras cancela: no se puede esperar a que pare.
        await spin(tester, 10);
        expect(find.text('Cancelando la preparación…'), findsOneWidget);
        expect(find.textContaining('sigue valiendo'), findsOneWidget);
        expect(find.text('Borrar el código'), findsNothing);
        expect(find.text('Cancelar la preparación'), findsNothing);
        expect(find.text('Preparando la copia…'), findsNothing);
        expect(tester.takeException(), isNull);
      },
      initial: const RecoveryStatus(
        RecoveryReadiness.updatePending,
        cause: 'cancellation_pending',
        canCancel: false,
      ),
      size: _land,
    );

    final later = kToday.add(const Duration(days: 2));
    recoveryTest(
      'el límite del servidor dice a partir de cuándo, con el día si es otro',
      (tester, phone) async {
        await seedSample(tester, phone);
        await pumpRegalos(tester, phone);
        await openRecoveryRow(tester);
        expect(find.text('Demasiados intentos por ahora'), findsOneWidget);
        expect(
          find.textContaining(
            RegExp(r'Se podrá volver a intentar el \d+ de \w+ a las? \d'),
          ),
          findsOneWidget,
        );
        expect(find.textContaining('espera a mañana'), findsNothing);
        expect(tester.takeException(), isNull);
      },
      initial: RecoveryStatus(
        RecoveryReadiness.updatePending,
        cause: 'rate_limited',
        retryAt: later,
      ),
      size: const Size(320, 700),
      textScale: 2,
    );

    for (final (name, second, shown) in [
      ('en punto de minuto, esa hora', 0, '18:30'),
      ('con segundos de más, el minuto siguiente', 1, '18:31'),
    ]) {
      recoveryTest(
        'si es hoy, solo la hora: $name',
        (tester, phone) async {
          await seedSample(tester, phone);
          await pumpRegalos(tester, phone);
          await openRecoveryRow(tester);
          expect(
            find.textContaining('Se podrá volver a intentar a las $shown.'),
            findsOneWidget,
          );
        },
        initial: RecoveryStatus(
          RecoveryReadiness.updatePending,
          cause: 'rateLimited',
          retryAt: DateTime(
            kToday.year,
            kToday.month,
            kToday.day,
            18,
            30,
            second,
          ),
        ),
      );
    }

    final departed = _Departed();
    screenTest(
      'si el código dejó de valer al irse el último móvil se dice hasta que '
      'se da por leído',
      (tester, phone) async {
        await seedSample(tester, phone);
        await pumpRegalos(tester, phone);
        await openSettings(tester);
        final row = find.widgetWithText(SettingsRow, 'Código de recuperación');
        expect(
          find.descendant(of: row, matching: find.text('Ya no vale')),
          findsOneWidget,
        );
        await tapVisible(tester, row);
        expect(
          find.textContaining('salió de la familia el último móvil'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await tapVisible(tester, find.text('Entendido'));
        expect(departed.calls, contains('dismissDeparture:lista-antigua'));
        expect(
          find.textContaining('salió de la familia el último móvil'),
          findsNothing,
        );
        expect(find.text('Crear código de recuperación'), findsOneWidget);
      },
      size: _tall,
      textScale: 2,
      overrides: [
        recoveryApplicationProvider.overrideWith(() => departed),
        recoveryDepartureNoticeProvider.overrideWith(
          (ref) async => departed.departure,
        ),
      ],
    );

    recoveryTest(
      'en un móvil vacío, un código que ya no existe deja empezar una lista '
      'nueva',
      (tester, phone) async {
        await pumpRegalos(tester, phone);
        await openRecover(tester);
        fake.restoreFinal = const RecoveryStatus(
          RecoveryReadiness.needsAttention,
          cause: 'not_found',
        );
        await pasteAll(tester, display.words.join(' '));
        await tapVisible(tester, submit);
        await spin(tester);
        expect(find.text('Ese código no abre ninguna lista'), findsOneWidget);
        expect(find.text('Escribir otro código'), findsOneWidget);
        final start = find.text('Volver al inicio');
        expect(start, findsOneWidget);
        expect(tester.takeException(), isNull);
        await tapVisible(tester, start);
        await settle(tester);
        expect(
          find.text('Te damos la bienvenida a Gift Huddle'),
          findsOneWidget,
        );
      },
      size: _tall,
    );
  });

  group('volver a conectar este móvil', () {
    screenTest(
      'en la lista de una persona no dice «sin regalos» ni «no disponible» y '
      'el botón lleva a conectarlo',
      (tester, phone) async {
        await _openNora(tester, phone);
        await tester.pump(const Duration(milliseconds: 400));
        await settle(tester);
        expect(
          find.textContaining('Vuelve a conectar este móvil'),
          findsOneWidget,
        );
        expect(
          find.textContaining('Ahora no se puede leer la lista'),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
        await tapVisible(tester, find.text('Conectar este móvil'));
        expect(find.byType(JoinQrScreen), findsOneWidget);
      },
      size: _tall,
      textScale: 2,
      scanner: (context, onCode) => const SizedBox.expand(),
      overrides: _reconnect(),
    );

    screenTest(
      'las filas de Personas lo dicen en el sitio de la cifra',
      (tester, phone) async {
        await seedSample(tester, phone);
        await pumpRegalos(tester, phone);
        await tester.pump(const Duration(milliseconds: 400));
        await settle(tester);
        expect(find.textContaining('Lista no disponible'), findsNothing);
        expect(tester.takeException(), isNull);
      },
      size: _land,
      overrides: _reconnect(),
    );

    testWidgets('la web pide reconectar antes, no un fallo sin más', (
      tester,
    ) async {
      final host = FakeHost()
        ..startError = const PairingException('reconnect_mobile_first');
      ValueChanged<String>? scan;
      await pumpMobileWeb(
        tester,
        const ConnectWebScreen(),
        overrides: [
          familyControllerProvider.overrideWith(
            () => FakeFamily(null, 'nora'),
          ),
          selfPersonSelectionProvider.overrideWith(
            (ref) async => (canChoose: false, fixed: false),
          ),
          pairingV2HostProvider.overrideWith(() => host),
          scannerBuilderProvider.overrideWithValue((context, onCode) {
            scan = onCode;
            return const ColoredBox(color: Colors.black);
          }),
        ],
      );
      scan!(validWebQr);
      await settleMobile(tester);
      final l10n = l10nOf(tester);
      expect(find.text(l10n.connectWebReconnectFirst), findsOneWidget);
      expect(find.text(l10n.giftsReconnectAction), findsOneWidget);
      expect(find.text(l10n.connectWebFailed), findsNothing);
    });
  });

  group('móvil quitado', () {
    screenTest(
      'su persona no puede apuntar deseos nuevos',
      (tester, phone) async {
        await _openNora(tester, phone);
        expect(find.byType(FloatingActionButton), findsNothing);
        expect(find.text('Añadir deseo'), findsNothing);
        expect(find.byTooltip('Añadir deseo'), findsNothing);
        expect(tester.takeException(), isNull);
      },
      size: _tall,
      overrides: [
        ..._removed(),
        wishReaderProvider.overrideWithValue('nora'),
      ],
    );

    screenTest(
      'no ofrece conectar otro móvil ni la web, y sí conectarse otra vez',
      (tester, phone) async {
        await _openDevices(tester, phone);
        expect(find.text('Conectar otro móvil'), findsNothing);
        expect(find.text('Conectar la web'), findsNothing);
        expect(find.text('Más opciones'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
      size: _tall,
      overrides: [
        ..._removed(),
        syncControllerProvider.overrideWith(
          () => _Sync(const SyncStatus(SyncPhase.removed)),
        ),
      ],
    );
  });

  for (final size in [const Size(390, 844), _land]) {
    final guest = _PausedGuest();
    testWidgets('invitación frenada: cuenta atrás y «Cancelar» (${size.width})',
        (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpMobileWeb(
        tester,
        Scaffold(
          body: SingleChildScrollView(
            child: PairingV2GuestView(
              inviteId: 'x',
              onDone: () {},
              onExit: () {},
            ),
          ),
        ),
        size: size,
        overrides: [pairingV2GuestProvider.overrideWith(() => guest)],
      );
      expect(find.textContaining('Volveremos a intentarlo en 0:4'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('Cancelar'));
      await tester.pump();
      await tester.tap(find.text('Cancelar'));
      await settleMobile(tester);
      expect(guest.cancelled, isTrue);
      expect(find.textContaining('Volveremos a intentarlo'), findsNothing);
    });
  }

  screenTest(
    'sin red no dice «Todo al día» y conserva la hora de la última vez',
    (tester, phone) async {
      await _openDevices(tester, phone);
      expect(find.text('No se puede conectar'), findsOneWidget);
      expect(find.textContaining('Todo al día'), findsNothing);
      expect(find.textContaining('Sincronizado hace 5 min.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    size: _tall,
    textScale: 2,
    overrides: [
      syncControllerProvider.overrideWith(
        () => _Sync(
          SyncStatus(
            SyncPhase.offline,
            lastSyncAt: clock.now().subtract(const Duration(minutes: 5)),
          ),
        ),
      ),
    ],
  );

  screenTest(
    'con la tarjeta de móviles al lado, «Sincronizando» sale una vez',
    (tester, phone) async {
      await seedSample(tester, phone);
      await tester.runAsync(() => familyOf(phone).markPaired(peerName: 'Nora'));
      await pumpRegalos(tester, phone);
      await tester.tap(find.text('Ajustes').last);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }
      final row = find.widgetWithText(SettingsRow, 'Móviles de la familia');
      await tester.ensureVisible(row);
      await tester.pump();
      await tester.tap(row);
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }
      expect(
        find.textContaining(RegExp('[Ss]incronizando')),
        findsOneWidget,
      );
    },
    size: const Size(1180, 820),
    overrides: [
      syncControllerProvider.overrideWith(
        () => _Sync(const SyncStatus(SyncPhase.syncing)),
      ),
    ],
  );
}
