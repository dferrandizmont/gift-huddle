// La web con regalos en secreto (1.0.6, ADR 0009): los avisos según lo que
// puede hacer (volver a conectar, abrir el móvil, ordenador compartido, cambios
// descartados), la marca «Pendiente de tu móvil» y el aviso antes de olvidar
// este ordenador. Español e inglés, claro y oscuro, escritorio y móvil, con
// letra grande y sin movimiento.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/prefs/shared_preferences_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:regalos/features/family/application/common_v4_notices.dart';
import 'package:regalos/features/family/application/protection_providers.dart'
    show webPendingSecretGiftIdsProvider;
import 'package:regalos/features/web_device/application/web_app_provider.dart';
import 'package:regalos/features/web_device/application/web_device_providers.dart';
import 'package:regalos/features/web_device/application/web_secrets.dart'
    show WebSecretsState;
import 'package:regalos/features/web_device/application/web_sync_engine.dart'
    show WebSyncStatus;
import 'package:regalos/features/web_device/presentation/web_secrets_notice.dart';
import 'package:regalos/features/web_device/presentation/web_settings_section.dart';
import 'package:regalos/features/web_device/presentation/web_status_strip.dart';

import '../../helpers/fonts.dart';
import 'gate_test_support.dart';

WebDeviceState _state({
  WebSecretsState secrets = WebSecretsState.off,
  int dropped = 0,
  int pending = 0,
  int held = 0,
  int heldPlans = 0,
  List<String> heldNames = const [],
  bool commonV4 = false,
}) => WebDeviceState(
  status: WebSyncStatus.confirmed,
  hasRoots: true,
  setAsideChanges: 0,
  persistenceDenied: false,
  secrets: secrets,
  droppedSecretChanges: dropped,
  pendingSecretGifts: pending,
  heldSecretChanges: held,
  heldInboxNames: heldNames,
  heldPlanChanges: heldPlans,
  commonV4: commonV4,
);

/// Un estado que la prueba puede cambiar.
class _Holder extends Notifier<WebDeviceState> {
  @override
  WebDeviceState build() => _state();

  void set(WebDeviceState next) => state = next;
}

final _holder = NotifierProvider<_Holder, WebDeviceState>(_Holder.new);

/// Las preferencias del navegador de la prueba: se comparten entre sesiones
/// (contenedores) a propósito, como el almacenamiento local de verdad.
late SharedPreferences _prefs;

List<Override> _overrides() => [
  sharedPreferencesProvider.overrideWithValue(_prefs),
  webAppProvider.overrideWithValue(true),
  webDeviceStateProvider.overrideWith((ref) => ref.watch(_holder)),
];

Future<ProviderContainer> _pump(
  WidgetTester tester,
  Widget child, {
  Locale locale = const Locale('es'),
  Size size = desktopSize,
  Brightness brightness = Brightness.light,
  bool reduce = false,
  double textScale = 1,
}) async {
  ProviderContainer? container;
  await pumpWeb(
    tester,
    Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: ProviderScope(
          overrides: _overrides(),
          child: Consumer(
            builder: (context, ref, _) {
              container = ProviderScope.containerOf(context);
              return Scaffold(body: SingleChildScrollView(child: child));
            },
          ),
        ),
      ),
    ),
    locale: locale,
    size: size,
    brightness: brightness,
    reduce: reduce,
  );
  return container!;
}

void _set(ProviderContainer c, WebDeviceState s) =>
    c.read(_holder.notifier).set(s);

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}

void main() {
  setUpAll(loadInter);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    _prefs = await SharedPreferences.getInstance();
  });

  group('avisos de los regalos en secreto', () {
    testWidgets('sin nada que decir no ocupan sitio', (tester) async {
      await _pump(tester, const WebStatusStrip());
      expect(find.byType(WebSecretsNotice), findsOneWidget);
      expect(
        tester.getSize(find.byType(WebSecretsNotice)).height,
        0,
        reason: 'ni un hueco',
      );
    });

    testWidgets('cada estado dice lo suyo y se puede volver a quitar', (
      tester,
    ) async {
      final c = await _pump(tester, const WebSecretsNotice());
      final l10n = l10nOf(tester);

      _set(c, _state(secrets: WebSecretsState.reconnect));
      await _settle(tester);
      expect(find.text(l10n.webSecretsReconnect), findsOneWidget);
      // Es un problema, no un aviso que se cierre.
      expect(find.text(l10n.actionUnderstood), findsNothing);

      _set(c, _state(secrets: WebSecretsState.waitingKeys));
      await _settle(tester);
      expect(find.text(l10n.webSecretsReconnect), findsNothing);
      expect(find.text(l10n.webSecretsWaitingPhone), findsOneWidget);

      _set(c, _state(secrets: WebSecretsState.open));
      await _settle(tester);
      expect(find.text(l10n.webSecretsWaitingPhone), findsNothing);
      expect(find.text(l10n.webSecretsSharedComputer), findsOneWidget);
      await tester.tap(find.text(l10n.actionUnderstood));
      await _settle(tester);
      expect(find.text(l10n.webSecretsSharedComputer), findsNothing);

      // Sin nada abierto no hay aviso de ordenador compartido.
      _set(c, _state());
      await _settle(tester);
      expect(find.byType(TextButton), findsNothing);
    });

    testWidgets('el aviso de ordenador compartido, cerrado, no vuelve a salir '
        'tras bloquear ni tras recargar, y sí tras olvidar este ordenador', (
      tester,
    ) async {
      Future<ProviderContainer> session() async {
        // Una sesión desbloqueada nueva: contenedor nuevo, mismo navegador.
        await tester.pumpWidget(const SizedBox.shrink());
        final c = await _pump(tester, const WebSecretsNotice());
        _set(c, _state(secrets: WebSecretsState.open));
        await _settle(tester);
        return c;
      }

      var c = await session();
      final l10n = l10nOf(tester);
      expect(find.text(l10n.webSecretsSharedComputer), findsOneWidget);
      await tester.tap(find.text(l10n.actionUnderstood));
      await _settle(tester);
      expect(find.text(l10n.webSecretsSharedComputer), findsNothing);
      expect(_prefs.getBool(kWebSecretsSharedNoticeSeenKey), isTrue);

      // Bloqueo por inactividad y nuevo desbloqueo, o recarga: no sale.
      c = await session();
      expect(find.text(l10n.webSecretsSharedComputer), findsNothing);
      expect(c.read(webSecretsNoticeDismissedProvider).sharedComputer, isTrue);

      // Olvidar este ordenador borra la marca (VaultService.onForgotten) y
      // al emparejarlo de nuevo vuelve a salir.
      await _prefs.remove(kWebSecretsSharedNoticeSeenKey);
      await session();
      expect(find.text(l10n.webSecretsSharedComputer), findsOneWidget);
    });

    testWidgets('con la marca puesta el aviso no sale ni en el primer '
        'fotograma', (tester) async {
      await _prefs.setBool(kWebSecretsSharedNoticeSeenKey, true);
      final c = await _pump(tester, const WebSecretsNotice());
      _set(c, _state(secrets: WebSecretsState.open));
      await tester.pump();
      expect(find.text(l10nOf(tester).webSecretsSharedComputer), findsNothing);
    });

    testWidgets('el aviso de cambios descartados sigue siendo por sesión', (
      tester,
    ) async {
      final c = await _pump(tester, const WebSecretsNotice());
      _set(c, _state(dropped: 2));
      await _settle(tester);
      await tester.tap(find.text(l10nOf(tester).actionUnderstood));
      await _settle(tester);
      expect(find.text(l10nOf(tester).webSecretsDropped(2)), findsNothing);
      expect(_prefs.getKeys(), isEmpty);
    });

    testWidgets('los cambios descartados se cuentan, se cierran y un descarte '
        'nuevo vuelve a avisar', (tester) async {
      final c = await _pump(tester, const WebSecretsNotice());
      final l10n = l10nOf(tester);
      _set(c, _state(dropped: 1));
      await _settle(tester);
      expect(find.text(l10n.webSecretsDropped(1)), findsOneWidget);
      await tester.tap(find.text(l10n.actionUnderstood));
      await _settle(tester);
      expect(find.text(l10n.webSecretsDropped(1)), findsNothing);
      _set(c, _state(dropped: 3));
      await _settle(tester);
      expect(find.text(l10n.webSecretsDropped(3)), findsOneWidget);
    });

    testWidgets('el buzón retenido por el servidor dice para quién y que se '
        'reintenta solo', (tester) async {
      final c = await _pump(tester, const WebSecretsNotice());
      final l10n = l10nOf(tester);
      _set(c, _state(heldNames: ['Leo', 'Nora']));
      await _settle(tester);
      expect(find.text(l10n.webSecretsHeld('Leo, Nora')), findsOneWidget);
      expect(find.textContaining('Se vuelve a intentar solo.'), findsOneWidget);
      _set(c, _state());
      await _settle(tester);
      expect(find.textContaining('Se vuelve a intentar solo.'), findsNothing);
    });

    group('cambios en secreto que esperan a pasar por el móvil', () {
      const es =
          'Abre Gift Huddle en tu móvil para que estos cambios lleguen a la '
          'familia.';

      testWidgets('solo con cambios pendientes y antes del corte a RG 4', (
        tester,
      ) async {
        final c = await _pump(tester, const WebSecretsNotice());
        expect(find.text(es), findsNothing);

        _set(c, _state(secrets: WebSecretsState.open, pending: 2));
        await _settle(tester);
        expect(find.text(es), findsOneWidget);
        // Un aviso informativo, sin botón de cerrar propio.
        expect(
          find.byType(TextButton),
          findsOneWidget,
          reason: 'el compartido',
        );

        // Con 2 o con 20 la frase es la misma: no cuenta ni nombra nada.
        _set(c, _state(secrets: WebSecretsState.open, pending: 20));
        await _settle(tester);
        expect(find.text(es), findsOneWidget);

        _set(c, _state(secrets: WebSecretsState.open));
        await _settle(tester);
        expect(find.text(es), findsNothing);
      });

      testWidgets('en RG 4 calla y no repite «abre la app en tu móvil»', (
        tester,
      ) async {
        final c = await _pump(tester, const WebSecretsNotice());
        _set(
          c,
          _state(secrets: WebSecretsState.open, pending: 1, commonV4: true),
        );
        await _settle(tester);
        expect(find.text(es), findsNothing);

        _set(c, _state(secrets: WebSecretsState.waitingKeys, pending: 1));
        await _settle(tester);
        expect(find.text(es), findsNothing);
        expect(
          find.text(l10nOf(tester).webSecretsWaitingPhone),
          findsOneWidget,
        );
      });

      for (final locale in const ['ca', 'en']) {
        testWidgets('sale en $locale', (tester) async {
          final c = await _pump(
            tester,
            const WebSecretsNotice(),
            locale: Locale(locale),
          );
          _set(c, _state(secrets: WebSecretsState.open, pending: 1));
          await _settle(tester);
          expect(
            find.text(l10nOf(tester).webFormatPendingPhone),
            findsOneWidget,
          );
        });
      }

      testWidgets('sin movimiento, entra y sale con un fundido', (
        tester,
      ) async {
        final c = await _pump(tester, const WebSecretsNotice(), reduce: true);
        _set(c, _state(secrets: WebSecretsState.open, pending: 1));
        await _settle(tester);
        expect(find.text(es), findsOneWidget);
        _set(c, _state());
        await _settle(tester);
        expect(find.text(es), findsNothing);
      });
    });

    for (final locale in const ['es', 'ca', 'en']) {
      testWidgets('los cambios de deseos cogidos que esperan a los demás '
          'móviles se cuentan y se van solos · $locale', (tester) async {
        final c = await _pump(
          tester,
          const WebSecretsNotice(),
          locale: Locale(locale),
        );
        final l10n = l10nOf(tester);
        _set(c, _state(heldPlans: 1));
        await _settle(tester);
        expect(find.text(l10n.webPlansHeld(1)), findsOneWidget);
        // Sin «Entendido»: se aplican solos al actualizarse los móviles.
        expect(find.byType(TextButton), findsNothing);
        _set(c, _state(heldPlans: 3));
        await _settle(tester);
        expect(find.text(l10n.webPlansHeld(3)), findsOneWidget);
        _set(c, _state());
        await _settle(tester);
        expect(find.text(l10n.webPlansHeld(3)), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('el texto en español dice que esperan a los demás móviles', (
      tester,
    ) async {
      final c = await _pump(tester, const WebSecretsNotice());
      _set(c, _state(heldPlans: 2));
      await _settle(tester);
      expect(
        find.text(
          '2 cambios en deseos cogidos esperan a que se actualicen los demás '
          'móviles de la familia.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('fuera de la web no sale nada', (tester) async {
      await pumpWeb(
        tester,
        ProviderScope(
          overrides: [
            webAppProvider.overrideWithValue(false),
            webDeviceStateProvider.overrideWithValue(
              _state(secrets: WebSecretsState.reconnect),
            ),
          ],
          child: const Scaffold(body: WebSecretsNotice()),
        ),
      );
      expect(find.byType(TextButton), findsNothing);
      expect(find.textContaining('móvil'), findsNothing);
    });

    for (final size in [desktopSize, phoneSize]) {
      for (final locale in const ['es', 'en']) {
        for (final brightness in Brightness.values) {
          for (final variant in const [
            (big: false, reduce: false),
            (big: true, reduce: false),
            (big: false, reduce: true),
          ]) {
            testWidgets(
              'caben los cuatro a la vez · $locale ${brightness.name} '
              '${size.width.toInt()}${variant.big ? ' x2' : ''}'
              '${variant.reduce ? ' sin movimiento' : ''}',
              (tester) async {
                final c = await _pump(
                  tester,
                  const WebSecretsNotice(),
                  locale: Locale(locale),
                  size: size,
                  brightness: brightness,
                  reduce: variant.reduce,
                  textScale: variant.big ? 2 : 1,
                );
                // Estados que no se dan a la vez de verdad (el aviso de
                // conexión y el de claves), para medir lo más alto posible.
                _set(
                  c,
                  _state(
                    secrets: WebSecretsState.open,
                    dropped: 4,
                    heldPlans: 2,
                  ),
                );
                await _settle(tester);
                final l10n = l10nOf(tester);
                expect(
                  find.text(l10n.webSecretsSharedComputer),
                  findsOneWidget,
                );
                expect(find.text(l10n.webSecretsDropped(4)), findsOneWidget);
                expect(find.text(l10n.webPlansHeld(2)), findsOneWidget);
                expect(tester.takeException(), isNull);
                _set(c, _state(secrets: WebSecretsState.reconnect));
                await _settle(tester);
                expect(find.text(l10n.webSecretsReconnect), findsOneWidget);
                expect(tester.takeException(), isNull);
              },
            );
          }
        }
      }
    }
  });

  group('antes de olvidar este ordenador', () {
    Widget page(FakeGateActions actions, {int pending = 0}) => Scaffold(
      body: ListView(
        children: [
          WebSettingsSection(actions: actions, pendingSecretChanges: pending),
        ],
      ),
    );

    for (final locale in const ['es', 'en']) {
      testWidgets('con cambios sin recoger, el diálogo lo avisa · $locale', (
        tester,
      ) async {
        final actions = FakeGateActions();
        await pumpWeb(
          tester,
          page(actions, pending: 2),
          locale: Locale(locale),
        );
        final l10n = l10nOf(tester);
        await tester.tap(find.text(l10n.webSettingsForget));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(find.text(l10n.webSettingsForgetTitle), findsOneWidget);
        expect(find.textContaining(l10n.webSettingsForgetBody), findsOneWidget);
        expect(
          find.textContaining(l10n.webForgetPendingSecrets),
          findsOneWidget,
        );
        // Sigue pidiendo confirmación.
        expect(actions.calls, isNot(contains('forgetComputer')));
        await tester.tap(find.text(l10n.webSettingsForgetConfirm));
        await tester.pump();
        expect(actions.calls, ['forgetComputer']);
      });
    }

    testWidgets('sin cambios sin recoger, el diálogo es el de siempre', (
      tester,
    ) async {
      await pumpWeb(tester, page(FakeGateActions()));
      final l10n = l10nOf(tester);
      await tester.tap(find.text(l10n.webSettingsForget));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text(l10n.webSettingsForgetBody), findsOneWidget);
      expect(find.textContaining(l10n.webForgetPendingSecrets), findsNothing);
    });
  });

  group('avisos de RG 4 (ADR 0011) frente al formato anterior', () {
    late ProviderContainer container;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      _prefs = await SharedPreferences.getInstance();
      container = ProviderContainer(overrides: _overrides());
    });
    tearDown(() => container.dispose());

    test('olvidar el ordenador: antes suma pendientes y retenidos; en RG 4, '
        'solo lo propio sin confirmar (1), sin contar los retenidos', () {
      container.read(_holder.notifier).set(_state(pending: 2, held: 3));
      expect(container.read(webForgetPendingChangesProvider), 5);
      container
          .read(_holder.notifier)
          .set(_state(pending: 1, held: 3, commonV4: true));
      expect(container.read(webForgetPendingChangesProvider), 1);
      container
          .read(_holder.notifier)
          .set(_state(pending: 0, held: 3, commonV4: true));
      expect(container.read(webForgetPendingChangesProvider), 0);
    });

    test('la marca «Pendiente» solo existe en el formato anterior', () {
      final other = ProviderContainer(
        overrides: [
          ..._overrides(),
          webPendingSecretGiftIdsProvider.overrideWithValue(const {'g2'}),
        ],
      );
      addTearDown(other.dispose);
      expect(other.read(isCommonV4AnyProvider), isFalse);
      expect(other.read(visiblePendingSecretGiftIdsProvider), {'g2'});
      other.read(_holder.notifier).set(_state(commonV4: true));
      expect(other.read(isCommonV4AnyProvider), isTrue);
      expect(other.read(visiblePendingSecretGiftIdsProvider), isEmpty);
    });

    for (final v4 in [false, true]) {
      testWidgets('el diálogo de olvidar, ${v4 ? 'RG 4' : 'formato anterior'}: '
          'con retenidos y sin cambios propios', (tester) async {
        final actions = FakeGateActions();
        late ProviderContainer c;
        await pumpWeb(
          tester,
          Builder(
            builder: (context) => ProviderScope(
              overrides: _overrides(),
              child: Consumer(
                builder: (context, ref, _) {
                  c = ProviderScope.containerOf(context);
                  return Scaffold(
                    body: ListView(
                      children: [
                        WebSettingsSection(
                          actions: actions,
                          pendingSecretChanges: ref.watch(
                            webForgetPendingChangesProvider,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        );
        c.read(_holder.notifier).set(_state(held: 2, commonV4: v4));
        await tester.pump();
        final l10n = l10nOf(tester);
        await tester.tap(find.text(l10n.webSettingsForget));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        // Antes, los retenidos avisaban; en RG 4 el aviso solo sale si hay
        // cambios propios sin confirmar.
        expect(
          find.textContaining(l10n.webForgetPendingSecrets),
          v4 ? findsNothing : findsOneWidget,
        );
      });
    }
  });
}
