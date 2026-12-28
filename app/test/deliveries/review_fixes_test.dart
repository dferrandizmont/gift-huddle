// Los fallos de la revisión de las pantallas de entregas: cada prueba falla
// sin su arreglo.
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/app.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/format/money.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/theme/accent_palette.dart';
import 'package:regalos/core/theme/app_theme.dart';
import 'package:regalos/features/deliveries/presentation/history_view.dart';
import 'package:regalos/features/family/application/deliveries.dart';
import 'package:regalos/features/family/application/wish_providers.dart';
import 'package:regalos/features/family/domain/next_occasion.dart';
import 'package:regalos/features/people/presentation/countdown_carousel.dart';
import 'package:regalos/features/web_board/application/board_metrics.dart';
import 'package:regalos/features/web_board/application/gift_editor_panel.dart';
import 'package:regalos/features/web_board/presentation/board_lanes_view.dart';
import 'package:regalos/features/web_device/application/web_app_provider.dart';
import 'package:regalos/features/web_device/application/web_device_providers.dart';
import 'package:regalos/features/web_device/application/web_sync_engine.dart'
    show WebSyncStatus;
import 'package:regalos/l10n/app_localizations.dart';

import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';
import '../web_device/presentation/gate_test_support.dart';
import 'delivery_fakes.dart';

final _lastYear = DateTime(2025, 11, 2, 11);
final _afterChristmas = DateTime(2026, 12, 27, 11);
final _february = DateTime(2027, 2, 10, 11);

Finder _key(String value) => find.byKey(ValueKey<String>(value));

List<Override> _web() => [
  webAppProvider.overrideWithValue(true),
  webGateActionsProvider.overrideWithValue(FakeGateActions()),
  webDeviceStateProvider.overrideWithValue(
    const WebDeviceState(
      status: WebSyncStatus.confirmed,
      hasRoots: true,
      setAsideChanges: 0,
      persistenceDenied: false,
    ),
  ),
];

Future<void> _mountWeb(
  WidgetTester tester,
  FakePhone phone,
  String path,
) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: phone.container,
      child: const RegalosApp(webSession: true),
    ),
  );
  await settle(tester);
  phone.container.read(routerProvider).go(path);
  await settle(tester);
}

Future<void> _go(WidgetTester tester, FakePhone phone, String path) async {
  phone.container.read(routerProvider).go(path);
  await settle(tester);
}

/// Apunta (o cambia) un regalo «desde otro sitio», a la hora [at].
Future<void> _write(
  WidgetTester tester,
  FakePhone phone,
  DateTime at,
  Gift gift,
) => withClock(
  Clock.fixed(at),
  () => tester.runAsync(() => familyOf(phone).upsertGift(gift)),
);

Gift _gift(
  String id,
  String title, {
  String recipient = 'aritz',
  GiftStatus status = GiftStatus.bought,
  String occasion = 'seed-tio',
  int? cents,
}) => Gift(
  id: id,
  recipientId: recipient,
  title: title,
  giverId: 'us',
  occasionId: occasion,
  status: status,
  rawStatus: status.name,
  plannedCents: cents,
  surprise: false,
  year: 2026,
);

Future<Gift> _read(WidgetTester tester, FakePhone phone, String id) async {
  final state = await familyState(tester, phone);
  return state.view.gifts.firstWhere((g) => g.id == id);
}

Future<void> _openReview(WidgetTester tester, FakePhone phone) async {
  await tapText(tester, 'Ocasiones');
  await tester.tap(_key('delivery-review'));
  await settle(tester);
}

/// Si la fila [id] de la hoja está marcada.
bool _ticked(WidgetTester tester, String id) =>
    tester
        .widget<Semantics>(
          find
              .descendant(
                of: _key('delivery-row-$id'),
                matching: find.byType(Semantics),
              )
              .first,
        )
        .properties
        .checked ??
    false;

/// Una celebración de [year] con un regalo, para llenar la tarjeta.
DeliverySection _section(int year) => DeliverySection(
  edition: (occasionId: 'seed-tio', year: year),
  occasion: kTio,
  date: DateTime(year, 12, 24),
  people: [
    (person: kAritz, rows: [row(fakeGift('s$year', 'Regalo $year'))]),
  ],
  notBought: const [],
);

void main() {
  setUpAll(loadInter);

  screenTest('lo que llega con la hoja abierta entra sin marcar, y lo que '
      'cambia de persona hay que volver a marcarlo', (tester, phone) async {
    await seedSample(tester, phone);
    await withClock(Clock.fixed(_afterChristmas), () async {
      await pumpRegalos(tester, phone);
      await _openReview(tester, phone);
      expect(find.text('Marcar 2 como entregados'), findsOneWidget);

      await _write(tester, phone, kToday, _gift('late', 'Trineo'));
      await settle(tester);
      expect(find.text('Marcar 2 como entregados'), findsOneWidget);

      final pyjamas = await _read(tester, phone, 'g1');
      await _write(
        tester,
        phone,
        kToday,
        _gift('g1', pyjamas.title, recipient: 'nora', status: pyjamas.status),
      );
      await settle(tester);
      expect(find.text('Marcar 1 como entregado'), findsOneWidget);
      await tester.scrollUntilVisible(
        _key('delivery-row-late'),
        -100,
        scrollable: find.byType(Scrollable).last,
      );
      expect(_ticked(tester, 'late'), isFalse);
    });
  });

  screenTest(
    'en el tablero, los carriles llevan solo la celebración que se mira y lo '
    'de antes va aparte',
    (tester, phone) async {
      // Visto dos días después de la Navidad de 2027: el pijama se apuntó
      // para la de 2026, «Peonza» para esta y «Trineo» para la que viene. Se
      // escribe en orden: el reloj de los cambios no va hacia atrás.
      final later = DateTime(2027, 12, 27, 11);
      await seedSample(tester, phone);
      await _write(tester, phone, DateTime(2027, 6), _gift('cur', 'Peonza'));
      await _write(tester, phone, later, _gift('next', 'Trineo'));
      await withClock(Clock.fixed(later), () async {
        await _mountWeb(tester, phone, '/occasions/seed-tio');
        final lanes = find.byType(BoardLanesView);
        Finder inLanes(String text) =>
            find.descendant(of: lanes, matching: find.text(text));
        expect(inLanes('Peonza'), findsOneWidget);
        expect(inLanes('Trineo'), findsNothing);
        expect(inLanes('Pijama de astronautas, talla 8'), findsNothing);
        await tester.tap(_key('board-earlier'));
        await settle(tester);
        expect(find.text('Pijama de astronautas, talla 8'), findsOneWidget);
      });
    },
    size: const Size(1440, 900),
    overrides: _web(),
  );

  screenTest(
    'los atajos no mueven un regalo de un año que ya no se ve',
    (tester, phone) async {
      await seedSample(tester, phone);
      await _mountWeb(tester, phone, '/occasions/seed-tio');
      Future<void> right() async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await settle(tester);
      }

      final cursor = phone.container.read(boardGiftCursorProvider);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(tester);
      final id = cursor.current!;
      final before = (await _read(tester, phone, id)).status;
      await tester.tap(_key('edition-year-2027'));
      await settle(tester);
      expect(cursor.current, isNull);
      await right();
      expect((await _read(tester, phone, id)).status, before);
      // Ni marcado por otro camino.
      cursor.set(id);
      await right();
      expect((await _read(tester, phone, id)).status, before);
    },
    size: const Size(1440, 900),
    overrides: _web(),
  );

  screenTest('la tarjeta no cuenta lo que ha cogido otra persona', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    await tapText(tester, 'Ocasiones');
    expect(
      find.descendant(
        of: _key('delivery-card-seed-tio-2025'),
        matching: find.text('2 regalos'),
      ),
      findsOneWidget,
    );
  }, overrides: deliveryOverrides(review: () => [tioSection()]));

  screenTest('en otro año no se ofrece apuntar: quedaría en otro', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    await _go(tester, phone, '/occasions/seed-tio');
    // En noviembre de 2026 la que viene es la de 2026.
    expect(find.byType(FloatingActionButton), findsOneWidget);
    await tester.tap(_key('edition-year-2027'));
    await settle(tester);
    expect(find.byType(FloatingActionButton), findsNothing);
  });

  screenTest(
    'en el tablero, N hace lo mismo que el botón: en otro año, nada',
    (tester, phone) async {
      await seedSample(tester, phone);
      await _mountWeb(tester, phone, '/occasions/seed-tio');
      final panel = phone.container.read(giftEditorPanelProvider);
      await tester.tap(_key('edition-year-2027'));
      await settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
      await settle(tester);
      expect(panel.isOpen, isFalse);
      await tester.tap(_key('edition-year-2026'));
      await settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
      await settle(tester);
      expect(panel.isOpen, isTrue);
    },
    size: const Size(1440, 900),
    overrides: _web(),
  );

  screenTest('con solo lo de la que viene, la ficha dice de qué año es', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    final pyjamas = await _read(tester, phone, 'g1');
    await _write(
      tester,
      phone,
      _afterChristmas,
      _gift(
        'g1',
        pyjamas.title,
        recipient: pyjamas.recipientId,
        status: GiftStatus.delivered,
      ),
    );
    await _write(tester, phone, _afterChristmas, _gift('next', 'Trineo'));
    await withClock(Clock.fixed(_afterChristmas), () async {
      await pumpRegalos(tester, phone);
      await _go(tester, phone, '/people/aritz');
      await tester.scrollUntilVisible(
        find.text('Tió 2027'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      // Irse a mitad de un fundido no deja nada en marcha.
      await tester.scrollUntilVisible(
        _key('mode-history'),
        -200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(_key('mode-history'));
      await tester.pump(const Duration(milliseconds: 20));
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    });
  });

  var review = [tioSection()];
  screenTest('lo que se fue con la hoja vacía vuelve sin marcar', (
    tester,
    phone,
  ) async {
    Future<void> show(List<DeliverySection> sections) async {
      review = sections;
      phone.container.invalidate(deliveryReviewProvider);
      await settle(tester);
    }

    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    await _openReview(tester, phone);
    expect(_ticked(tester, 'd1'), isTrue);
    await show([]);
    await show([tioSection()]);
    expect(_ticked(tester, 'd1'), isFalse);
  }, overrides: deliveryOverrides(review: () => review));

  screenTest('recién pasada, se apunta en ella y en la que viene', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await withClock(Clock.fixed(_afterChristmas), () async {
      await pumpRegalos(tester, phone);
      await _go(tester, phone, '/occasions/seed-tio');
      expect(find.byType(FloatingActionButton), findsOneWidget);
      await tester.tap(_key('edition-year-2027'));
      await settle(tester);
      expect(find.byType(FloatingActionButton), findsOneWidget);
    });
  });

  screenTest(
    'en el tablero, contra el límite va lo gastado por casa',
    (tester, phone) async {
      await seedSample(tester, phone);
      await _mountWeb(tester, phone, '/occasions/seed-tio');
      expect(
        find.textContaining(
          'Gastado ${formatCents(0, 'es')} de ${formatCents(10000, 'es')}',
        ),
        findsOneWidget,
      );
    },
    size: const Size(1440, 900),
    overrides: [
      ..._web(),
      ...deliveryOverrides(
        editionGifts: (edition) => [
          fakeGift('a', 'Peonza', status: GiftStatus.idea, planned: 11000),
        ],
        totals: (edition) => const BudgetTotals(budgetCents: 10000),
      ),
    ],
  );

  screenTest('la ficha separa dos celebraciones de la misma ocasión', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await _write(tester, phone, _afterChristmas, _gift('next', 'Trineo'));
    await withClock(Clock.fixed(_afterChristmas), () async {
      await pumpRegalos(tester, phone);
      await _go(tester, phone, '/people/aritz');
      for (final year in [2026, 2027]) {
        await tester.scrollUntilVisible(
          find.text('Tió $year'),
          200,
          scrollable: find.byType(Scrollable).last,
        );
      }
    });
  });

  screenTest(
    'el plan de un deseo no se ofrece para pasarlo de año',
    (tester, phone) async {
      await seedSample(tester, phone);
      await withClock(Clock.fixed(_february), () async {
        await pumpRegalos(tester, phone);
        await _go(tester, phone, '/people/aritz');
        await tester.scrollUntilVisible(
          find.text('Patinete del deseo'),
          200,
          scrollable: find.byType(Scrollable).last,
        );
        await settle(tester);
        expect(_key('old-idea-plan'), findsNothing);
      });
    },
    overrides: [
      allWebPlanGiftsProvider.overrideWith(
        (ref, person) => person != 'aritz'
            ? const []
            : [
                fakeGift(
                  'plan',
                  'Patinete del deseo',
                  status: GiftStatus.idea,
                  noted: _lastYear,
                ),
              ],
      ),
    ],
  );

  screenTest(
    'con muchas celebraciones pendientes, la tarjeta enseña tres y «y N más»',
    (tester, phone) async {
      await seedSample(tester, phone);
      await pumpRegalos(tester, phone);
      await tapText(tester, 'Ocasiones');
      expect(_key('delivery-card-seed-tio-2018'), findsNothing);
      expect(_key('delivery-card-seed-tio-2025'), findsOneWidget);
      await tester.tap(find.text('y 5 más'));
      await settle(tester);
      expect(_key('delivery-mark'), findsOneWidget);
      // La hoja construye sus filas al verse.
      expect(
        tester.widget<ListView>(_key('delivery-list')).childrenDelegate,
        isA<SliverChildBuilderDelegate>(),
      );
    },
    overrides: deliveryOverrides(
      review: () => [for (var y = 2018; y <= 2025; y++) _section(y)],
    ),
  );

  screenTest(
    'con muchas pendientes, en una ventana baja siguen viéndose los carriles',
    (tester, phone) async {
      await seedSample(tester, phone);
      await _mountWeb(tester, phone, '/occasions/seed-tio');
      expect(tester.takeException(), isNull);
      expect(find.textContaining('y 10 más'), findsOneWidget);
      expect(
        tester.getSize(find.byType(BoardLanesView)).height,
        greaterThan(80),
      );
    },
    size: const Size(1280, 560),
    overrides: [
      ..._web(),
      ...deliveryOverrides(
        review: () => [for (var y = 2015; y <= 2025; y++) _section(y)],
        editionGifts: (edition) => const [],
      ),
    ],
  );

  screenTest('la cuenta atrás habla de la celebración que viene', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    final date = DateTime(2027, 12, 24);
    Future<void> show() async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: phone.container,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('es'),
            theme: buildTheme(AccentId.lavender.palette, Brightness.light),
            home: Scaffold(
              body: UpcomingOccasionRow(
                next: NextOccasion(occasion: kTio, date: date, days: 361),
              ),
            ),
          ),
        ),
      );
      await settle(tester);
    }

    await withClock(Clock.fixed(DateTime(2026, 12, 28, 11)), () async {
      await show();
      expect(find.textContaining('Sin regalos'), findsOneWidget);
      await _write(
        tester,
        phone,
        DateTime(2026, 12, 28, 11),
        _gift('next', 'Trineo'),
      );
      await show();
      expect(find.textContaining('1 de 1'), findsOneWidget);
    });
  });

  testWidgets('el historial solo hace las filas que se ven', (tester) async {
    var built = 0;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('es'),
        theme: buildTheme(AccentId.lavender.palette, Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (context) => ListView(
              children: historyChildren(
                context,
                history: {
                  2025: [
                    (
                      edition: (occasionId: 'seed-tio', year: 2025),
                      occasion: kTio,
                      date: DateTime(2025, 12, 24),
                      gifts: [
                        for (var i = 0; i < 300; i++)
                          fakeGift('h$i', 'Regalo $i'),
                      ],
                    ),
                  ],
                },
                year: 2025,
                onYear: (_) {},
                people: const {},
                fade: const AlwaysStoppedAnimation<double>(1),
                rowOf: (g) {
                  built++;
                  return SizedBox(height: 56, child: Text(g.title));
                },
              ),
            ),
          ),
        ),
      ),
    );
    expect(built, greaterThan(0));
    expect(built, lessThan(60));
  });

  screenTest(
    'en el tablero, una celebración pasada solo hace las filas que se ven',
    (tester, phone) async {
      await seedSample(tester, phone);
      await _mountWeb(tester, phone, '/occasions/seed-tio');
      await tester.tap(_key('edition-year-2025'));
      await settle(tester);
      final rows = find.textContaining('Regalo ').evaluate().length;
      expect(rows, greaterThan(0));
      expect(rows, lessThan(60));
    },
    size: const Size(1440, 900),
    overrides: [
      ..._web(),
      ...deliveryOverrides(
        years: (_) => const [2026, 2025],
        editionGifts: (edition) => edition.year != 2025
            ? const []
            : [for (var i = 0; i < 300; i++) fakeGift('b$i', 'Regalo $i')],
      ),
    ],
  );

  screenTest('el Año Nuevo Chino recién pasado enseña su fecha', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await tester.runAsync(
      () => familyOf(phone).upsertOccasion(
        const Occasion(
          id: 'cny',
          kind: OccasionKind.chineseNewYear,
          rawKind: 'chineseNewYear',
          name: '',
          month: 2,
          day: 17,
          recurring: true,
          archived: false,
        ),
      ),
    );
    await withClock(Clock.fixed(DateTime(2026, 2, 18, 11)), () async {
      await pumpRegalos(tester, phone);
      await _go(tester, phone, '/occasions/cny');
      expect(find.textContaining('17 de febrero'), findsOneWidget);
    });
  });

  screenTest('«aparte, sin marcar» solo mientras no hay ninguna marcada', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await pumpRegalos(tester, phone);
    await tapText(tester, 'Ocasiones');
    await tester.tap(_key('delivery-review'));
    await settle(tester);
    expect(find.text('aparte, sin marcar'), findsOneWidget);
    await tester.ensureVisible(_key('delivery-rest-seed-tio-2025'));
    await tester.tap(_key('delivery-rest-seed-tio-2025'));
    await settle(tester);
    expect(find.text('aparte, sin marcar'), findsNothing);
    expect(
      find.bySemanticsLabel(RegExp('^Sin comprar e ideas, 1 de 1 marcado')),
      findsOneWidget,
    );
  }, overrides: deliveryOverrides(review: () => [tioSection()]));
}
