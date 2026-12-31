import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/router.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/protected_doc.dart' show SecretBlock;
import 'package:regalos/features/family/application/family_providers.dart';
import 'package:regalos/features/family/domain/next_occasion.dart';
import 'package:regalos/features/lock/application/lock_controller.dart';
import 'package:regalos/features/occasions/presentation/occasion_detail_screen.dart';
import 'package:regalos/features/people/presentation/countdown_carousel.dart';
import 'package:regalos/features/people/presentation/vispera_cover.dart';
import 'package:regalos/features/people/presentation/vispera_gift_art.dart';
import 'package:regalos/features/sync/application/sync_controller.dart'
    show syncProjectionRevokedProvider;
import 'package:regalos/l10n/app_localizations.dart';

import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart' show FakePhone;
import '../helpers/screens.dart';

// La portada de «Víspera» en Personas: qué dice en cada estado, que no cuenta
// nada de quien este móvil no enseña y que con otro color no está.

const Map<String, Object> _vispera = {
  'appearance.visperaUnlocked': true,
  'appearance.accent': 'vispera',
};

final AppLocalizations _l10n = lookupAppLocalizations(const Locale('es'));

const Key _toBuy = ValueKey<String>('vispera-to-buy');

Future<void> _open(WidgetTester tester, FakePhone phone) async {
  await pumpRegalos(tester, phone);
  phone.container.read(routerProvider).go('/people');
  await settle(tester);
}

/// Las cuentas de la celebración [id] tal como las daría la portada.
CoverFigures _figures(FakePhone phone, String id) {
  final next = phone.container
      .read(upcomingOccasionsProvider)
      .singleWhere((NextOccasion n) => n.occasion.id == id);
  return phone.container.read(coverFiguresProvider((next, _l10n)));
}

/// Una familia con una persona y sin ningún regalo.
Future<void> _noGifts(
  WidgetTester tester,
  FakePhone phone, {
  bool occasions = true,
  int? birthMonth,
  int? birthDay,
}) async {
  await tester.runAsync(() async {
    final family = familyOf(phone);
    await family.createFamily(deviceName: 'Móvil de prueba');
    await family.upsertRecipient(
      Recipient(
        id: 'nora',
        name: 'Nora',
        colorIndex: 0,
        birthMonth: birthMonth,
        birthDay: birthDay,
        archived: false,
      ),
    );
    if (occasions) await family.seedDefaultOccasions('ES-CT');
    await phone.container.read(lockControllerProvider.notifier).skipSetup();
  });
}

void main() {
  // Con la fuente de la app: las medidas son las de verdad.
  setUpAll(loadInter);

  screenTest('con Víspera, la portada sustituye al carrusel', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await _open(tester, phone);
    expect(find.byType(VisperaCover), findsOneWidget);
    expect(find.byType(CountdownCarousel), findsNothing);
    expect(find.byType(VisperaGiftArt), findsWidgets);
    expect(find.text(_l10n.familyLegendToBuy), findsWidgets);
    expect(find.text(_l10n.fieldFor), findsOneWidget);

    final kings = _figures(phone, 'seed-kings');
    expect(
      (kings.toBuy, kings.toArrive, kings.toWrap),
      (1, 2, 0),
      reason: 'las ideas no cuentan como «por comprar»',
    );
  }, prefs: _vispera);

  screenTest('con otro color no hay portada ni cambia Personas', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await _open(tester, phone);
    expect(find.byType(VisperaCover), findsNothing);
    expect(find.byType(CountdownCarousel), findsOneWidget);
    expect(find.byType(VisperaGiftArt), findsNothing);
    expect(find.text(_l10n.fieldFor), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('row-strokes:aritz')),
      findsNothing,
    );
  });

  screenTest('se pasa a las demás celebraciones deslizando', (
    tester,
    phone,
  ) async {
    await seedSample(tester, phone);
    await _open(tester, phone);
    final pages = find.byKey(const ValueKey<String>('vispera-pages'));
    final before = tester.getTopLeft(find.text('Navidad').first).dx;
    await tester.drag(pages, const Offset(-300, 0));
    await settle(tester);
    expect(tester.getTopLeft(find.text('Navidad').first).dx, lessThan(before));
  }, prefs: _vispera);

  screenTest('tocar una cuenta lleva a la celebración', (tester, phone) async {
    await seedSample(tester, phone);
    await _open(tester, phone);
    await tester.tap(find.byKey(_toBuy).first);
    await settle(tester);
    expect(find.byType(OccasionDetailScreen), findsOneWidget);
  }, prefs: _vispera);

  screenTest(
    'no cuenta nada de quien este móvil no enseña',
    (tester, phone) async {
      await seedSample(tester, phone);
      await _open(tester, phone);
      final kings = _figures(phone, 'seed-kings');
      // Sin Aritz, sus regalos de Reyes (uno decidido y uno comprado) salen
      // de las cuentas.
      expect((kings.toBuy, kings.toArrive, kings.toWrap), (0, 1, 0));
      expect(find.textContaining('Bici'), findsNothing);
    },
    prefs: _vispera,
    overrides: [
      secretBlocksProvider.overrideWithValue(const [SecretBlock('aritz')]),
    ],
  );

  screenTest(
    'el cumpleaños de una persona cerrada no dice nada',
    (tester, phone) async {
      await _noGifts(tester, phone, birthMonth: 11, birthDay: 20);
      await _open(tester, phone);
      final birthday = _figures(phone, 'birthday-nora');
      expect(birthday.counted, isFalse);
      expect(birthday.line, isNull);
    },
    prefs: _vispera,
    overrides: [
      secretBlocksProvider.overrideWithValue(const [SecretBlock('nora')]),
    ],
  );

  screenTest('sin regalos lo dice y no pone cifras', (tester, phone) async {
    await _noGifts(tester, phone);
    await _open(tester, phone);
    expect(find.text(_l10n.occasionNoGiftsYet), findsWidgets);
    expect(find.byKey(_toBuy), findsNothing);
  }, prefs: _vispera);

  screenTest(
    'con los regalos ocultos tras quitar el móvil no hay cifras',
    (tester, phone) async {
      await _noGifts(tester, phone);
      await _open(tester, phone);
      expect(find.text(_l10n.giftsHiddenTitle), findsWidgets);
      expect(find.text(_l10n.occasionNoGiftsYet), findsNothing);
      expect(find.byKey(_toBuy), findsNothing);
    },
    prefs: _vispera,
    overrides: [
      syncProjectionRevokedProvider.overrideWith((ref) async => true),
    ],
  );

  screenTest('el día de la celebración pone «Hoy»', (tester, phone) async {
    await _noGifts(tester, phone, birthMonth: 11, birthDay: 9);
    await _open(tester, phone);
    expect(
      find.descendant(
        of: find.byType(VisperaCover),
        matching: find.text(_l10n.occasionDaysLeft(0)),
      ),
      findsOneWidget,
    );
  }, prefs: _vispera);

  screenTest('sin celebraciones lo dice y lleva a Ocasiones', (
    tester,
    phone,
  ) async {
    await _noGifts(tester, phone, occasions: false);
    await _open(tester, phone);
    await tester.tap(find.text(_l10n.emptyOccasionsTitle));
    await settle(tester);
    expect(phone.container.read(routerProvider).state.uri.path, '/occasions');
  }, prefs: _vispera);

  screenTest(
    'con letra muy grande no hay dibujo y todo cabe',
    (tester, phone) async {
      await seedSample(tester, phone);
      await _open(tester, phone);
      expect(find.byType(VisperaGiftArt), findsNothing);
      expect(tester.takeException(), isNull);
    },
    textScale: 2,
    prefs: _vispera,
  );

  for (final (name, size) in const [
    ('móvil estrecho', Size(320, 640)),
    ('móvil apaisado', Size(844, 390)),
    ('tableta', Size(800, 1280)),
    ('tableta apaisada', Size(1280, 800)),
    ('escritorio ancho', Size(1920, 1080)),
  ]) {
    screenTest(
      'la portada cabe en $name',
      (tester, phone) async {
        await seedSample(tester, phone);
        await _open(tester, phone);
        expect(tester.takeException(), isNull);
      },
      size: size,
      textScale: 1.3,
      prefs: _vispera,
    );
  }
}
