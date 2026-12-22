// Las teclas del PIN no se mueven (QA 1.0.16, M1): en apaisado el aviso de PIN
// erróneo ensanchaba la columna del título y empujaba el teclado; el primer
// dígito lo quitaba y las teclas volvían mientras se escribía.
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/lock/application/lock_controller.dart';
import 'package:regalos/features/lock/data/pin_vault.dart';
import 'package:regalos/features/lock/presentation/lock_screen.dart';
import 'package:regalos/features/lock/presentation/pin_pad.dart';
import 'package:regalos/features/lock/presentation/pin_setup_screen.dart';
import 'package:regalos/features/settings/presentation/pin_verify_screen.dart';
import 'package:regalos/l10n/app_localizations.dart';

import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart';
import '../helpers/pump_app.dart';
import '../helpers/screens.dart' show settle;

/// Apaisado, apaisado estrecho y vertical.
const _sizes = [Size(800, 360), Size(640, 360), Size(390, 844)];
const _scales = [1.0, 2.0];
const _locales = ['es', 'ca', 'en'];

Finder get _keys =>
    find.descendant(of: find.byType(PinPad), matching: find.byType(InkWell));

/// El sitio de cada tecla.
List<Rect> _rects(WidgetTester tester) => [
  for (final element in _keys.evaluate())
    tester.getRect(find.byElementPredicate((e) => e == element)),
];

/// Pulsa los dígitos sin desplazar la pantalla, que movería lo que se mide.
Future<void> _press(WidgetTester tester, String digits) async {
  for (final digit in digits.split('')) {
    tester
        .widget<InkWell>(
          find.ancestor(
            of: find.descendant(
              of: find.byType(PinPad),
              matching: find.text(digit),
            ),
            matching: find.byType(InkWell),
          ),
        )
        .onTap!();
    await tester.pump();
  }
}

/// Las teclas siguen donde estaban en [before], sin desbordes.
void _expectSame(WidgetTester tester, List<Rect> before, String when) {
  expect(tester.takeException(), isNull, reason: when);
  expect(_rects(tester), before, reason: when);
}

/// En apaisado las once teclas se ven enteras sin desplazar.
void _expectReachable(WidgetTester tester, Size size) {
  final rects = _rects(tester);
  expect(rects, hasLength(11));
  if (size.width < size.height) {
    return;
  }
  for (final rect in rects) {
    expect(rect.left, greaterThanOrEqualTo(0));
    expect(rect.right, lessThanOrEqualTo(size.width));
    expect(rect.top, greaterThanOrEqualTo(0));
    expect(rect.bottom, lessThanOrEqualTo(size.height));
  }
}

AppLocalizations _l10n(WidgetTester tester) =>
    AppLocalizations.of(tester.element(find.byType(PinPad)));

void main() {
  setUpAll(loadInter);

  for (final size in _sizes) {
    for (final scale in _scales) {
      for (final language in _locales) {
        final name =
            '${size.width.round()}×${size.height.round()} x$scale $language';

        Future<void> pump(WidgetTester tester, Widget screen) async {
          await pumpThemed(
            tester,
            screen,
            locale: Locale(language),
            textScale: scale,
            surfaceSize: size,
          );
          await settle(tester);
        }

        testWidgets('bloqueo, las teclas no se mueven ($name)', (tester) async {
          final phone = FakePhone();
          addTearDown(phone.dispose);
          await tester.runAsync(() async {
            await phone.container
                .read(familyControllerProvider.notifier)
                .createFamily(deviceName: 'A');
            await phone.container
                .read(lockControllerProvider.notifier)
                .setPin('4821');
          });
          phone.restart();
          await pump(
            tester,
            UncontrolledProviderScope(
              container: phone.container,
              child: const LockScreen(),
            ),
          );
          _expectReachable(tester, size);
          final before = _rects(tester);
          final l10n = _l10n(tester);

          for (var failures = 1; failures <= kPinFreeAttempts; failures++) {
            await _press(tester, '0000');
            await settle(tester);
            final last = failures == kPinFreeAttempts;
            expect(
              last
                  ? find.textContaining(l10n.lockWait('').split(' ').first)
                  : find.text(l10n.lockWrongPin(kPinFreeAttempts - failures)),
              findsOneWidget,
            );
            _expectSame(tester, before, 'fallo $failures');
            if (!last) {
              await _press(tester, '1');
              await settle(tester);
              _expectSame(tester, before, 'primer dígito tras $failures');
              tester.widget<PinPad>(find.byType(PinPad)).onBackspace();
              await tester.pump();
            }
          }
          // El contador de la espera, para que no quede pendiente.
          await tester.pumpWidget(const SizedBox.shrink());
        });

        testWidgets('pedir el PIN, las teclas no se mueven ($name)', (
          tester,
        ) async {
          final results = <PinCheck>[
            const PinWrong(failures: 1),
            const PinWrong(failures: kPinFreeAttempts - 1),
            PinWrong(
              failures: kPinFreeAttempts,
              waitUntil: clock.now().add(kPinFirstWait),
            ),
            PinLockedOut(waitUntil: clock.now().add(kPinMaxWait)),
          ];
          var next = 0;
          await pump(
            tester,
            Builder(
              builder: (context) {
                final l10n = AppLocalizations.of(context);
                return PinVerifyScreen(
                  title: l10n.securityDisableTitle,
                  message: l10n.securityDisablePrompt,
                  pinLength: 4,
                  onSubmit: (_) async => results[next++],
                );
              },
            ),
          );
          _expectReachable(tester, size);
          final before = _rects(tester);

          for (var i = 0; i < results.length; i++) {
            await _press(tester, '0000');
            tester.widget<FilledButton>(find.byType(FilledButton)).onPressed!();
            await settle(tester);
            _expectSame(tester, before, 'aviso $i');
            await _press(tester, '1');
            await settle(tester);
            _expectSame(tester, before, 'primer dígito tras el aviso $i');
            tester.widget<PinPad>(find.byType(PinPad)).onBackspace();
            await tester.pump();
          }
        });

        testWidgets('crear el PIN, las teclas no se mueven ($name)', (
          tester,
        ) async {
          final phone = FakePhone();
          addTearDown(phone.dispose);
          await pump(
            tester,
            UncontrolledProviderScope(
              container: phone.container,
              child: PinSetupScreen(onPinChosen: (_) async {}, onSkip: () {}),
            ),
          );
          _expectReachable(tester, size);
          final before = _rects(tester);
          Future<void> next() async {
            tester.widget<FilledButton>(find.byType(FilledButton)).onPressed!();
            await settle(tester);
          }

          await _press(tester, '1234');
          await next();
          _expectSame(tester, before, 'repetir el PIN');
          await _press(tester, '5678');
          await next();
          expect(find.text(_l10n(tester).pinMismatch), findsOneWidget);
          _expectSame(tester, before, 'los PIN no coinciden');
          await _press(tester, '1');
          await settle(tester);
          _expectSame(tester, before, 'primer dígito tras no coincidir');
        });
      }
    }
  }
}
