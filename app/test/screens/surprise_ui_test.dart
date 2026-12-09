// La interfaz de las sorpresas en RG 4 (ADR 0011): el aviso previo al primer
// envío con la clave familiar y el bloque fijo «Sorpresas» de la propia
// persona, que no cambia con cero o con veinte sorpresas.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/theme/theme.dart';
import 'package:regalos/features/family/application/family_providers.dart';
import 'package:regalos/features/family/presentation/secret_blocks.dart';
import 'package:regalos/features/sync/application/surprise_migration.dart'
    show SurpriseMigrationStatus;
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/domain/sync_status.dart';
import 'package:regalos/features/sync/presentation/surprise_notice.dart';
import 'package:regalos/l10n/app_localizations.dart';
import 'package:regalos/core/sync/envelope.dart';

import '../helpers/fonts.dart';
import '../helpers/pump_app.dart';
import '../sync/protected_harness.dart';
import '../sync/v4_phone_harness.dart';

class _FakeSync extends SyncController {
  static int accepted = 0;
  static bool failNext = false;
  static bool hangNext = false;

  @override
  SyncStatus build() => const SyncStatus(SyncPhase.idle);

  @override
  Future<void> acceptSurpriseMigrationNotice() async {
    if (failNext) {
      failNext = false;
      throw StateError('no se pudo guardar');
    }
    if (hangNext) {
      hangNext = false;
      // No termina nunca: el servidor o el disco no contestan.
      await Completer<void>().future;
    }
    accepted++;
  }
}

class _FakeStatus extends SurpriseMigrationStatusController {
  @override
  SurpriseMigrationStatus build() => SurpriseMigrationStatus.idle;
}

void main() {
  setUpAll(loadInter);
  setUp(() {
    _FakeSync.accepted = 0;
    _FakeSync.failNext = false;
    _FakeSync.hangNext = false;
  });

  group('aviso previo (surprisesV4Notice)', () {
    Future<ProviderContainer> pumpHost(
      WidgetTester tester, {
      Locale locale = const Locale('es'),
      bool reduceMotion = false,
    }) async {
      final key = GlobalKey<NavigatorState>();
      final container = ProviderContainer(
        overrides: [
          syncControllerProvider.overrideWith(_FakeSync.new),
          surpriseMigrationStatusProvider.overrideWith(_FakeStatus.new),
        ],
      );
      addTearDown(container.dispose);
      tester.view
        ..physicalSize = const Size(390, 844)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            navigatorKey: key,
            locale: locale,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: AppLocalizations.supportedLocales,
            theme: buildTheme(AccentId.lavender.palette, Brightness.light),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(disableAnimations: reduceMotion),
              child: SurpriseNoticeListener(navigatorKey: key, child: child!),
            ),
            home: const Scaffold(body: Text('inicio')),
          ),
        ),
      );
      return container;
    }

    void ask(ProviderContainer c) => c
        .read(surpriseMigrationStatusProvider.notifier)
        .set(SurpriseMigrationStatus.noticeRequired);

    testWidgets('sale cuando el motor lo pide, con «Más información» que lleva '
        'a la explicación de privacidad y «Aceptar y continuar»', (
      tester,
    ) async {
      final c = await pumpHost(tester);
      expect(find.text('Cómo se guardan las sorpresas'), findsNothing);
      ask(c);
      await tester.pumpAndSettle();
      final l10n = AppLocalizations.of(
        tester.element(find.byType(Scaffold).first),
      );
      expect(find.text(l10n.surprisesV4NoticeTitle), findsOneWidget);
      for (final text in [
        l10n.surprisesV4NoticePoint1Title,
        l10n.surprisesV4NoticePoint1Body,
        l10n.surprisesV4NoticePoint2Title,
        l10n.surprisesV4NoticePoint2Body,
        l10n.surprisesV4NoticePoint3Title,
        l10n.surprisesV4NoticePoint3Body,
        l10n.surprisesV4NoticePoint4Title,
        l10n.surprisesV4NoticePoint4Body,
      ]) {
        expect(find.text(text), findsOneWidget);
      }
      expect(find.text(l10n.surprisesV4NoticeAccept), findsOneWidget);
      // Sin emojis, cifras ni nombres: el mismo texto para todos.
      expect(
        find.byKey(const ValueKey<String>('surprise-notice-body')),
        findsOneWidget,
      );
      await tester.tap(find.text(l10n.surprisesV4NoticeLearnMore));
      await tester.pumpAndSettle();
      expect(find.text(l10n.syncPrivacyNote), findsOneWidget);
      expect(find.text(l10n.surprisesV4NoticeAccept), findsNothing);
      await tester.tap(find.text(l10n.actionBack));
      await tester.pumpAndSettle();
      expect(find.text(l10n.surprisesV4NoticePoint1Body), findsOneWidget);
      await tester.tap(find.text(l10n.surprisesV4NoticeAccept));
      await tester.pumpAndSettle();
      expect(_FakeSync.accepted, 1);
      expect(find.text(l10n.surprisesV4NoticeTitle), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('no se puede cerrar sin aceptar: ni tocando fuera, ni '
        'arrastrando, ni con «atrás»', (tester) async {
      final c = await pumpHost(tester);
      ask(c);
      await tester.pumpAndSettle();
      final l10n = AppLocalizations.of(
        tester.element(find.byType(Scaffold).first),
      );
      final title = l10n.surprisesV4NoticeTitle;
      expect(find.text(title), findsOneWidget);
      await tester.tapAt(const Offset(195, 40));
      await tester.pumpAndSettle();
      expect(find.text(title), findsOneWidget, reason: 'tocar fuera');
      await tester.fling(find.text(title), const Offset(0, 400), 2000);
      await tester.pumpAndSettle();
      expect(find.text(title), findsOneWidget, reason: 'arrastrar');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text(title), findsOneWidget, reason: 'atrás');
      await tester.pump(const Duration(seconds: 3));
      expect(find.text(title), findsOneWidget);
      expect(_FakeSync.accepted, 0);
      await tester.tap(find.text(l10n.surprisesV4NoticeAccept));
      await tester.pumpAndSettle();
      expect(_FakeSync.accepted, 1);
      expect(find.text(title), findsNothing);
    });

    testWidgets('si no se pudo guardar la aceptación, la hoja sigue abierta '
        'con el error y se puede reintentar', (tester) async {
      final c = await pumpHost(tester);
      ask(c);
      await tester.pumpAndSettle();
      final l10n = AppLocalizations.of(
        tester.element(find.byType(Scaffold).first),
      );
      _FakeSync.failNext = true;
      await tester.tap(find.text(l10n.surprisesV4NoticeAccept));
      await tester.pumpAndSettle();
      expect(find.text(l10n.surprisesV4NoticeTitle), findsOneWidget);
      expect(find.text(l10n.surprisesV4NoticeFailed), findsOneWidget);
      await tester.tap(find.text(l10n.surprisesV4NoticeAccept));
      await tester.pumpAndSettle();
      expect(_FakeSync.accepted, 1);
      expect(find.text(l10n.surprisesV4NoticeTitle), findsNothing);
    });

    testWidgets('si guardar la aceptación no termina nunca, la hoja enseña '
        'el progreso, deja leer «Más información» y, pasado el tiempo máximo, '
        'enseña el error y deja reintentar', (tester) async {
      final c = await pumpHost(tester);
      ask(c);
      await tester.pumpAndSettle();
      final l10n = AppLocalizations.of(
        tester.element(find.byType(Scaffold).first),
      );
      final progress = find.byKey(
        const ValueKey<String>('surprise-notice-progress'),
      );
      expect(progress, findsNothing);
      _FakeSync.hangNext = true;
      await tester.tap(find.text(l10n.surprisesV4NoticeAccept));
      await tester.pump(const Duration(milliseconds: 200));
      // Ocupada: indicador de progreso, sin error, y «Más información» sigue
      // disponible.
      expect(progress, findsOneWidget);
      expect(find.text(l10n.surprisesV4NoticeFailed), findsNothing);
      final more = tester.widget<TextButton>(
        find.byKey(const ValueKey<String>('surprise-notice-more')),
      );
      expect(more.onPressed, isNotNull);
      await tester.pump(kSurpriseAcceptTimeout - const Duration(seconds: 1));
      expect(progress, findsOneWidget, reason: 'aún dentro del tiempo máximo');
      expect(find.text(l10n.surprisesV4NoticeFailed), findsNothing);
      // Pasado el tiempo máximo: error, sin progreso y con el botón libre.
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(milliseconds: 500));
      expect(progress, findsNothing);
      expect(find.text(l10n.surprisesV4NoticeTitle), findsOneWidget);
      expect(find.text(l10n.surprisesV4NoticeFailed), findsOneWidget);
      final accept = tester.widget<FilledButton>(
        find.byKey(const ValueKey<String>('surprise-notice-accept')),
      );
      expect(accept.onPressed, isNotNull);
      await tester.tap(find.text(l10n.surprisesV4NoticeAccept));
      await tester.pumpAndSettle();
      expect(_FakeSync.accepted, 1);
      expect(find.text(l10n.surprisesV4NoticeTitle), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('el motor lo vuelve a pedir tras aceptar: sale otra vez', (
      tester,
    ) async {
      final c = await pumpHost(tester);
      ask(c);
      await tester.pumpAndSettle();
      final l10n = AppLocalizations.of(
        tester.element(find.byType(Scaffold).first),
      );
      await tester.tap(find.text(l10n.surprisesV4NoticeAccept));
      await tester.pumpAndSettle();
      expect(find.text(l10n.surprisesV4NoticeTitle), findsNothing);
      c
          .read(surpriseMigrationStatusProvider.notifier)
          .set(SurpriseMigrationStatus.idle);
      ask(c);
      await tester.pumpAndSettle();
      expect(find.text(l10n.surprisesV4NoticeTitle), findsOneWidget);
    });

    for (final locale in const ['es', 'ca', 'en']) {
      testWidgets('con «reducir movimiento» el aviso se funde ($locale)', (
        tester,
      ) async {
        final c = await pumpHost(
          tester,
          locale: Locale(locale),
          reduceMotion: true,
        );
        ask(c);
        await tester.pumpAndSettle();
        final l10n = AppLocalizations.of(
          tester.element(find.byType(Scaffold).first),
        );
        expect(find.text(l10n.surprisesV4NoticeTitle), findsOneWidget);
        expect(find.text(l10n.surprisesV4NoticeAccept), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('el bloque «Sorpresas» de Nora', () {
    testWidgets('tiene el mismo tamaño, posición y texto accesible con 0 o '
        'con 20 sorpresas', (tester) async {
      final family = (await tester.runAsync(Family.create))!;
      final familyKey = (await tester.runAsync(FamilyKey.generate))!;
      final results = <({Rect rect, String label, List<String> texts})>[];
      for (final count in const [0, 20]) {
        final phone = (await tester.runAsync(
          () => installV4Phone(
            family,
            family.nora,
            v4SampleDoc(v4BaseDoc(), surprisesForNora: count),
            familyKey,
            addTearDown,
          ),
        ))!;
        // Todo lo asíncrono se lee antes de pintar, fuera del reloj falso.
        await tester.runAsync(() async {
          await phone.container.read(localRegistryViewProvider.future);
          await phone.container.read(authorizedProjectionProvider.future);
        });
        await pumpThemed(
          tester,
          UncontrolledProviderScope(
            container: phone.container,
            child: Consumer(
              builder: (context, ref, _) =>
                  SecretBlockList(people: ref.watch(lockedRecipientsProvider)),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 500));
        final block = find.byKey(const ValueKey<String>('secret-block:nora'));
        expect(block, findsOneWidget);
        final texts = [
          for (final t in tester.widgetList<Text>(
            find.descendant(of: block, matching: find.byType(Text)),
          ))
            t.data ?? '',
        ];
        results.add((
          rect: tester.getRect(block),
          label: tester.getSemantics(block).label,
          texts: texts,
        ));
        // Ni cifras ni fechas, haya las sorpresas que haya.
        expect(
          texts.any((t) => RegExp(r'\d').hasMatch(t)),
          isFalse,
          reason: 'el bloque no cuenta nada',
        );
        expect(texts.first, 'Sorpresas');
        expect(tester.takeException(), isNull);
      }
      expect(results[1].rect, results[0].rect);
      expect(results[1].label, results[0].label);
      expect(results[1].texts, results[0].texts);
      expect(results[0].label, startsWith('Sorpresas.'));
    });
  });
}
