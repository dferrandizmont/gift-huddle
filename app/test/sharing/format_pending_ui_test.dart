// Antes del corte al formato nuevo de las sorpresas (RG 4, ADR 0011): qué dice
// Móviles de la familia de los dispositivos que aún no lo han anunciado. La
// fila lleva «Conectado · Falta abrir o actualizar» y una marca; su hoja
// explica qué hacer (móvil o web); un aviso bajo la tarjeta de estado lo
// cuenta; si falta este móvil, ofrece «Leer el aviso». Todo depende solo de
// credenciales y formato (igual con cero que con veinte sorpresas) y nunca
// afirma que alguien tenga una versión vieja o rechazara el aviso.
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/theme/theme.dart' hide GiftStatus;
import 'package:regalos/features/sharing/presentation/share_screen.dart';
import 'package:regalos/features/sync/application/family_device_review.dart';
import 'package:regalos/features/sync/application/family_device_rows.dart';
import 'package:regalos/features/sync/application/family_devices.dart';
import 'package:regalos/features/sync/application/v2_health_provider.dart';
import 'package:regalos/features/sync/presentation/identity_rules_ui.dart'
    show identityIsCommon4Provider;
import 'package:regalos/l10n/app_localizations.dart';
import 'package:regalos/l10n/app_localizations_ca.dart';
import 'package:regalos/l10n/app_localizations_en.dart';

import '../helpers/fake_sync_server.dart';
import '../sync/invite_approval_view_test.dart' show phoneSize;
import '../sync/sync_harness.dart';
import 'family_devices_list_test.dart' show markV2;

class _HealthState extends Notifier<V2Health> {
  @override
  V2Health build() => V2Health();

  void set(V2Health health) => state = health;
}

final _healthState = NotifierProvider<_HealthState, V2Health>(_HealthState.new);

class _RowsState extends Notifier<List<FamilyDeviceRow>> {
  @override
  List<FamilyDeviceRow> build() => const [];

  void set(List<FamilyDeviceRow> rows) => state = rows;
}

final _rowsState = NotifierProvider<_RowsState, List<FamilyDeviceRow>>(
  _RowsState.new,
);

const _self = FamilyDeviceRow(
  deviceId: 'a',
  isSelf: true,
  personId: 'aritz',
  deviceName: 'Pixel de Aritz',
);
const _nora = FamilyDeviceRow(deviceId: 'n', isSelf: false, personId: 'nora');
const _leo = FamilyDeviceRow(deviceId: 'l', isSelf: false, personId: 'leo');
const _web = FamilyDeviceRow(
  deviceId: 'w',
  isSelf: false,
  personId: 'nora',
  isWeb: true,
);

const _mark = ValueKey<String>('device-format-mark');

class _Screen {
  _Screen(this.container);

  final ProviderContainer container;

  void health(V2Health health) =>
      container.read(_healthState.notifier).set(health);

  void rows(List<FamilyDeviceRow> rows) =>
      container.read(_rowsState.notifier).set(rows);
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 150));
  }
}

Future<_Screen> _open(
  WidgetTester tester,
  V2Health health,
  List<FamilyDeviceRow> rows, {
  bool reduceMotion = false,
  double textScale = 1,
  Locale locale = const Locale('es'),
  DeviceReview review = DeviceReview.empty,
  bool common4 = false,
  bool withGift = false,
}) async {
  phoneSize(tester);
  late SyncPhone a;
  await tester.runAsync(() async {
    a = await SyncPhone.create(FakeSyncServer());
    await a.createFamily('Pixel de Aritz');
    for (final name in ['Aritz', 'Nora', 'Leo']) {
      await a.family.upsertRecipient(
        Recipient(
          id: name.toLowerCase(),
          name: name,
          colorIndex: 0,
          archived: false,
        ),
      );
    }
    if (withGift) {
      for (var i = 0; i < 20; i++) {
        await a.family.upsertGift(
          Gift(
            id: 'regalo-$i',
            recipientId: 'leo',
            title: 'Bufanda $i',
            status: GiftStatus.idea,
            rawStatus: 'idea',
            surprise: true,
            year: 2026,
          ),
        );
      }
    }
    await markV2(a);
  });
  addTearDown(a.dispose);
  a.c.read(_healthState.notifier).set(health);
  a.c.read(_rowsState.notifier).set(rows);
  final router = GoRouter(
    routes: [GoRoute(path: '/', builder: (_, _) => const ShareScreen())],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: a.c,
      child: ProviderScope(
        overrides: [
          familyDeviceRowsProvider.overrideWith(
            (ref) async => ref.watch(_rowsState),
          ),
          deviceReviewProvider.overrideWith((ref) async => review),
          v2HealthProvider.overrideWith((ref) async => ref.watch(_healthState)),
          if (common4) identityIsCommon4Provider.overrideWith((ref) => true),
        ],
        child: MediaQuery(
          data: MediaQueryData(
            size: const Size(390, 900),
            disableAnimations: reduceMotion,
            textScaler: TextScaler.linear(textScale),
          ),
          child: MaterialApp.router(
            locale: locale,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: AppLocalizations.supportedLocales,
            theme: buildTheme(AccentId.lavender.palette, Brightness.light),
            routerConfig: router,
          ),
        ),
      ),
    ),
  );
  await _settle(tester);
  return _Screen(a.c);
}

AppLocalizations _l10n(WidgetTester tester) =>
    AppLocalizations.of(tester.element(find.byType(ShareScreen)));

/// Cuántas marcas de «falta abrir o actualizar» se ven (opacidad 1).
int _visibleMarks(WidgetTester tester) => tester
    .widgetList<AnimatedOpacity>(
      find.descendant(
        of: find.byKey(_mark),
        matching: find.byType(AnimatedOpacity),
      ),
    )
    .where((o) => o.opacity == 1)
    .length;

const _hint = 'Conectado · Falta abrir o actualizar';
const _plain = 'Conectado a esta familia';
const _title = 'Un dispositivo aún no ha completado el cambio';
const _tap = 'Toca el dispositivo marcado para ver qué hacer.';
const _webNote =
    'Hasta entonces, los cambios en secreto desde la web pasan primero por tu '
    'móvil.';

void main() {
  group('fila del dispositivo', () {
    testWidgets('el móvil pendiente dice «Conectado · Falta abrir o '
        'actualizar» y lleva la marca; los demás no', (tester) async {
      await _open(tester, V2Health(formatPendingDevices: const ['n']), const [
        _self,
        _nora,
        _leo,
      ]);
      expect(find.text(_hint), findsOneWidget);
      expect(find.text(_plain), findsOneWidget, reason: 'Leo, sin marca');
      expect(_visibleMarks(tester), 1);
      // El aviso lo cuenta, sin sumar la frase del web ni nada más.
      expect(find.text(_title), findsOneWidget);
      expect(find.text(_tap), findsOneWidget);
      expect(find.text(_webNote), findsNothing);
      // Sin «versión vieja», «rechazó» ni nada que acuse a nadie.
      expect(find.textContaining('vieja'), findsNothing);
      expect(find.textContaining('rechaz'), findsNothing);
    });

    testWidgets('sin pendientes o en RG 4: ni marca ni aviso', (tester) async {
      await _open(tester, V2Health(), const [_self, _nora]);
      expect(find.text(_hint), findsNothing);
      expect(find.text(_title), findsNothing);
      expect(_visibleMarks(tester), 0);
      await tester.pumpWidget(const SizedBox());

      // Aunque la salud trajera ids (no debería), en RG 4 se calla.
      await _open(tester, V2Health(formatPendingDevices: const ['n']), const [
        _self,
        _nora,
      ], common4: true);
      expect(find.text(_hint), findsNothing);
      expect(find.text(_title), findsNothing);
      expect(_visibleMarks(tester), 0);
    });

    testWidgets('otra incidencia más grave de la fila va primero', (
      tester,
    ) async {
      // Nora espera aprobación: la fila dice eso, sin marca, y el aviso del
      // cambio de formato calla porque ya hay móviles por revisar.
      await _open(
        tester,
        V2Health(formatPendingDevices: const ['n']),
        const [_self, _nora],
        review: const DeviceReview([
          DeviceReviewItem(
            deviceId: 'n',
            personId: 'nora',
            reason: DeviceReviewReason.personChanged,
            recordDigest: 'd1',
          ),
        ]),
      );
      expect(find.text('Espera aprobación'), findsOneWidget);
      expect(find.text(_hint), findsNothing);
      expect(_visibleMarks(tester), 0);
      expect(find.text('Hay móviles por revisar'), findsOneWidget);
      expect(find.text(_title), findsNothing);
    });

    testWidgets('una web sin avale conserva su aviso propio', (tester) async {
      await _open(tester, V2Health(formatPendingDevices: const ['w']), const [
        _self,
        FamilyDeviceRow(
          deviceId: 'w',
          isSelf: false,
          personId: 'nora',
          isWeb: true,
          needsWebVouch: true,
        ),
      ]);
      expect(find.text(_hint), findsNothing);
      expect(_visibleMarks(tester), 0);
    });

    testWidgets('al completarse el cambio la marca, la frase y el aviso se '
        'van solos', (tester) async {
      final screen = await _open(
        tester,
        V2Health(formatPendingDevices: const ['n']),
        const [_self, _nora],
      );
      expect(find.text(_hint), findsOneWidget);
      screen.health(V2Health());
      await _settle(tester);
      expect(find.text(_hint), findsNothing);
      expect(find.text(_plain), findsOneWidget);
      expect(find.text(_title), findsNothing);
      expect(_visibleMarks(tester), 0);
    });
  });

  group('hoja del dispositivo', () {
    testWidgets('un móvil: estado y qué hacer, sin acusar a nadie', (
      tester,
    ) async {
      await _open(tester, V2Health(formatPendingDevices: const ['n']), const [
        _self,
        _nora,
      ]);
      await tester.tap(find.text('Nora'));
      await _settle(tester);
      final l10n = _l10n(tester);
      expect(find.text(l10n.deviceFormatPendingPhone), findsOneWidget);
      expect(
        find.text(
          'Actualiza Gift Huddle si hay una versión nueva y abre la app con '
          'conexión a internet. Si aparece el aviso «Cómo se guardan las '
          'sorpresas», léelo y pulsa «Aceptar y continuar» si estás de '
          'acuerdo. Espera a que termine la sincronización.',
        ),
        findsOneWidget,
      );
      expect(find.text(l10n.deviceFormatPendingWeb), findsNothing);
      // El estado de la hoja (título + fila Estado) dice lo mismo que la fila.
      expect(find.text(_hint), findsWidgets);
      expect(find.text(l10n.surprisesV4NoticeTitle), findsNothing);
    });

    testWidgets('una web: abre y desbloquea el navegador', (tester) async {
      await _open(tester, V2Health(formatPendingDevices: const ['w']), const [
        _self,
        _web,
      ]);
      await tester.tap(find.text('Web de Nora'));
      await _settle(tester);
      expect(
        find.text(
          'Abre y desbloquea Gift Huddle en este navegador. Si aparece el '
          'aviso «Cómo se guardan las sorpresas», léelo y acéptalo si estás de '
          'acuerdo. Espera a que termine la sincronización.',
        ),
        findsOneWidget,
      );
      expect(find.text(_l10n(tester).deviceFormatPendingPhone), findsNothing);
    });

    testWidgets('un móvil sin pendiente no lleva la explicación', (
      tester,
    ) async {
      await _open(tester, V2Health(), const [_self, _nora]);
      await tester.tap(find.text('Nora'));
      await _settle(tester);
      expect(find.text(_l10n(tester).deviceFormatPendingPhone), findsNothing);
    });
  });

  group('aviso bajo la tarjeta de estado', () {
    testWidgets('con una web conectada añade que pasa por el móvil', (
      tester,
    ) async {
      await _open(tester, V2Health(formatPendingDevices: const ['n']), const [
        _self,
        _nora,
        _web,
      ]);
      expect(find.text(_title), findsOneWidget);
      expect(find.text(_webNote), findsOneWidget);
    });

    testWidgets('en plural cuenta los dispositivos', (tester) async {
      await _open(
        tester,
        V2Health(formatPendingDevices: const ['n', 'l', 'w']),
        const [_self, _nora, _leo, _web],
      );
      expect(
        find.text('3 dispositivos aún no han completado el cambio'),
        findsOneWidget,
      );
      expect(_visibleMarks(tester), 3);
      expect(find.text(_tap), findsOneWidget);
    });

    testWidgets('si un pendiente no tiene fila visible no manda tocar el '
        'dispositivo marcado', (tester) async {
      await _open(
        tester,
        V2Health(formatPendingDevices: const ['n', 'fantasma']),
        const [_self, _nora],
      );
      expect(
        find.text('2 dispositivos aún no han completado el cambio'),
        findsOneWidget,
      );
      expect(find.text(_tap), findsNothing);
      expect(
        find.text(
          'Abre o actualiza Gift Huddle en los demás dispositivos de la '
          'familia.',
        ),
        findsOneWidget,
      );
      expect(_visibleMarks(tester), 1);
    });

    testWidgets('lo que se ve es igual con cero que con veinte sorpresas', (
      tester,
    ) async {
      Future<List<String>> texts({required bool gifts}) async {
        await _open(
          tester,
          V2Health(formatPendingDevices: const ['n', 'w']),
          const [_self, _nora, _web],
          withGift: gifts,
        );
        final all = tester
            .widgetList<Text>(find.byType(Text))
            .map((t) => t.data ?? '')
            .where((s) => s.isNotEmpty)
            .toList();
        await tester.pumpWidget(const SizedBox());
        return all;
      }

      final none = await texts(gifts: false);
      final many = await texts(gifts: true);
      expect(many, none);
    });

    testWidgets('«Reducir movimiento»: aparece y se va sin animar el hueco', (
      tester,
    ) async {
      final screen = await _open(
        tester,
        V2Health(formatPendingDevices: const ['n']),
        const [_self, _nora],
        reduceMotion: true,
      );
      expect(find.text(_title), findsOneWidget);
      expect(_visibleMarks(tester), 1);
      screen.health(V2Health());
      await tester.pump();
      // Sin «Reducir movimiento» el hueco se pliega; con él, solo un fundido
      // de 150 ms: el aviso sigue en el árbol mientras se funde, no se mueve.
      await tester.pump(const Duration(milliseconds: 60));
      await _settle(tester);
      expect(find.text(_title), findsNothing);
      expect(find.text(_hint), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('letra grande: sin desbordes', (tester) async {
      await _open(
        tester,
        V2Health(formatPendingDevices: const ['n', 'w']),
        const [_self, _nora, _web],
        textScale: 2,
      );
      expect(
        find.text('2 dispositivos aún no han completado el cambio'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('este móvil pendiente', () {
    testWidgets('ofrece «Leer el aviso» en lugar del aviso de los demás y '
        'abre el aviso de sorpresas', (tester) async {
      await _open(
        tester,
        V2Health(selfFormatPending: true, formatPendingDevices: const ['n']),
        const [_self, _nora],
      );
      expect(
        find.text('Este móvil aún no ha completado el cambio'),
        findsOneWidget,
      );
      expect(find.text(_title), findsNothing);
      expect(find.text('Leer el aviso'), findsOneWidget);
      // Los demás siguen marcados en su fila.
      expect(find.text(_hint), findsOneWidget);
      await tester.ensureVisible(find.text('Leer el aviso'));
      await tester.tap(find.text('Leer el aviso'));
      await _settle(tester);
      expect(
        find.byKey(const ValueKey<String>('surprise-notice-accept')),
        findsOneWidget,
      );
      expect(find.text('Cómo se guardan las sorpresas'), findsWidgets);
    });

    testWidgets('otra incidencia más grave (revocado) va primero', (
      tester,
    ) async {
      await _open(
        tester,
        V2Health(selfFormatPending: true, revokedByOthers: true),
        const [_self],
      );
      expect(find.text('Leer el aviso'), findsNothing);
    });
  });

  group('textos en los tres idiomas', () {
    test('plural, hint y frases clave', () {
      final ca = AppLocalizationsCa();
      final en = AppLocalizationsEn();
      expect(
        ca.devicesFormatPendingTitle(1),
        'Un dispositiu encara no ha completat el canvi',
      );
      expect(
        ca.devicesFormatPendingTitle(3),
        '3 dispositius encara no han completat el canvi',
      );
      expect(
        en.devicesFormatPendingTitle(1),
        "One device hasn't finished switching over yet",
      );
      expect(
        en.devicesFormatPendingTitle(2),
        "2 devices haven't finished switching over yet",
      );
      expect(
        ca.devicesFormatPendingHint,
        'Connectat · Falta obrir o actualitzar',
      );
      expect(en.devicesFormatPendingHint, 'Connected · Open or update the app');
      expect(ca.devicesFormatPendingRead, "Llegir l'avís");
      expect(en.devicesFormatPendingRead, 'Read the notice');
      expect(
        ca.devicesFormatPendingWebNote,
        'Fins aleshores, els canvis en secret des de la web passen primer pel '
        'teu mòbil.',
      );
      // Los nombres del aviso y del botón son los de siempre de cada idioma.
      expect(ca.deviceFormatPendingPhone, contains(ca.surprisesV4NoticeTitle));
      expect(ca.deviceFormatPendingPhone, contains(ca.surprisesV4NoticeAccept));
      expect(en.deviceFormatPendingPhone, contains(en.surprisesV4NoticeTitle));
      expect(en.deviceFormatPendingPhone, contains(en.surprisesV4NoticeAccept));
      expect(ca.deviceFormatPendingWeb, contains(ca.surprisesV4NoticeTitle));
      expect(en.deviceFormatPendingWeb, contains(en.surprisesV4NoticeTitle));
    });

    for (final code in ['ca', 'en']) {
      testWidgets('la pantalla sale en $code · aviso y marca', (tester) async {
        await _open(
          tester,
          V2Health(formatPendingDevices: const ['n', 'w']),
          const [_self, _nora, _web],
          locale: Locale(code),
        );
        final l10n = _l10n(tester);
        expect(find.text(l10n.devicesFormatPendingTitle(2)), findsOneWidget);
        expect(find.text(l10n.devicesFormatPendingWebNote), findsOneWidget);
        expect(find.text(l10n.devicesFormatPendingHint), findsNWidgets(2));
        expect(_visibleMarks(tester), 2);
      });
    }
  });
}
