// Fallos vistos en iOS: el aviso del código en «Borrar todo» (I3), «ahora» sin
// conexión (I8) y palabras partidas con la letra más grande (I10).
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/settings/application/erase_all.dart';
import 'package:regalos/features/sync/application/recovery_providers.dart';
import 'package:regalos/features/sync/domain/sync_status.dart';
import 'package:regalos/features/sync/presentation/sync_texts.dart';
import 'package:regalos/l10n/app_localizations.dart';
import 'package:regalos/l10n/app_localizations_ca.dart';
import 'package:regalos/l10n/app_localizations_en.dart';
import 'package:regalos/l10n/app_localizations_es.dart';

import '../helpers/fonts.dart';
import '../helpers/screens.dart';
import '../helpers/settings_column.dart';

/// Un móvil cuya lista tiene copia en el servidor.
class _ServerErase extends EraseAll {
  _ServerErase(super.ref);

  @override
  bool get hasServerCopy => true;
}

final _texts = <String, AppLocalizations>{
  'es': AppLocalizationsEs(),
  'ca': AppLocalizationsCa(),
  'en': AppLocalizationsEn(),
};

void _language(WidgetTester tester, String code) {
  tester.platformDispatcher.localesTestValue = [Locale(code)];
  tester.platformDispatcher.localeTestValue = Locale(code);
}

/// La palabra más larga de cada párrafo de [finder] cabe en su ancho.
void _expectWholeWords(WidgetTester tester, Finder finder) {
  expect(finder, findsWidgets);
  for (final element in finder.evaluate()) {
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(
        of: find.byElementPredicate((e) => e == element),
        matching: find.byType(RichText),
        matchRoot: true,
      ),
    );
    expect(
      paragraph.getMinIntrinsicWidth(double.infinity),
      lessThanOrEqualTo(paragraph.size.width + 0.5),
      reason: paragraph.text.toPlainText(),
    );
    expect(paragraph.didExceedMaxLines, isFalse);
  }
}

void main() {
  setUpAll(loadInter);

  for (final MapEntry(key: code, value: l10n) in _texts.entries) {
    for (final readiness in [
      RecoveryReadiness.prepared,
      RecoveryReadiness.confirmationPending,
      RecoveryReadiness.absent,
    ]) {
      final warns = readiness != RecoveryReadiness.absent;
      screenTest(
        '«Borrar todo» ($code, ${readiness.name}): '
        '${warns ? 'avisa' : 'no habla'} del código',
        (tester, phone) async {
          _language(tester, code);
          await seedSample(tester, phone);
          await pumpRegalos(tester, phone);
          await tester.tap(find.text(l10n.navSettings).last);
          await settle(tester);
          await tapVisible(tester, find.text(l10n.eraseAllTitle));
          await settle(tester);
          expect(
            find.textContaining(l10n.eraseAllConfirmServer),
            findsOneWidget,
          );
          expect(
            find.textContaining(l10n.eraseAllConfirmRecovery),
            warns ? findsOneWidget : findsNothing,
          );
          // Cada aviso en su párrafo: seguidos eran un muro de texto.
          expect(
            find.textContaining('\n\n${l10n.eraseAllConfirmServer}'),
            findsOneWidget,
          );
          await tapVisible(tester, find.text(l10n.actionCancel));
          expect(tester.takeException(), isNull);
        },
        size: const Size(390, 1500),
        overrides: [
          eraseAllProvider.overrideWith(_ServerErase.new),
          recoveryStatusProvider.overrideWithValue(RecoveryStatus(readiness)),
        ],
      );
    }

    test('sin conexión nunca dice «ahora» ($code)', () {
      final now = DateTime(2026, 12, 27, 10);
      withClock(Clock.fixed(now), () {
        SyncStatus offline(Duration ago) =>
            SyncStatus(SyncPhase.offline, lastSyncAt: now.subtract(ago));
        expect(
          syncLastTimeText(l10n, offline(const Duration(seconds: 20))),
          l10n.syncStatusSyncedRecently,
        );
        expect(l10n.syncStatusSyncedRecently, isNot(l10n.syncStatusSyncedNow));
        expect(
          syncLastTimeText(l10n, offline(const Duration(minutes: 3))),
          l10n.syncStatusSyncedMinutes(3),
        );
        expect(
          syncLastTimeText(l10n, const SyncStatus(SyncPhase.offline)),
          isNull,
        );
      });
    });

    for (final width in [320.0, 390.0]) {
      screenTest(
        'con la letra más grande no se parte la bienvenida ($code, $width)',
        (tester, phone) async {
          _language(tester, code);
          await pumpRegalos(tester, phone);
          _expectWholeWords(tester, find.text(l10n.obWelcomeTitle));
          expect(tester.takeException(), isNull);
        },
        size: Size(width, 844),
        textScale: 3.12,
      );

      screenTest(
        'con la letra más grande no se parte «Código de recuperación» ($code, '
        '$width)',
        (tester, phone) async {
          _language(tester, code);
          await seedSample(tester, phone);
          await pumpRegalos(tester, phone);
          await tester.tap(find.text(l10n.navSettings).last);
          await settle(tester);
          await tester.scrollUntilVisible(
            find.text(l10n.settingsRecovery),
            200,
            scrollable: find.byType(Scrollable).first,
          );
          await settle(tester);
          _expectWholeWords(tester, find.text(l10n.settingsRecovery));
          expect(tester.takeException(), isNull);
        },
        size: Size(width, 844),
        textScale: 3.12,
      );
    }
  }
}
