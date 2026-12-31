// Una copia puede borrar: se avisa y se pregunta antes de combinarla, venga
// del portapapeles o de un fichero abierto desde fuera (ADR 0001).
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/family/application/family_providers.dart';
import 'package:regalos/features/lock/application/lock_controller.dart';
import 'package:regalos/features/sharing/application/incoming_share.dart';
import 'package:regalos/features/sharing/application/pairing_service.dart';
import 'package:regalos/features/sharing/application/share_service.dart';
import 'package:regalos/l10n/app_localizations.dart';
import 'package:regalos/l10n/app_localizations_ca.dart';
import 'package:regalos/l10n/app_localizations_en.dart';
import 'package:regalos/l10n/app_localizations_es.dart';

import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';

const String _title = '¿Combinar la copia con tu lista?';
const String _gift = 'Pijama de astronautas, talla 8';

Future<void> _wait(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 500)),
  );
  await settle(tester);
}

/// Este móvil y otro con la misma lista; en el otro se borra [_gift] y se
/// guarda una copia, que todavía no ha llegado aquí.
Future<Uint8List> _copyWithDeletion(
  WidgetTester tester,
  FakePhone phone,
) async {
  final other = FakePhone();
  addTearDown(other.dispose);
  await seedSample(tester, other);
  await tester.runAsync(() async {
    final qr = await other.container
        .read(pairingServiceProvider)
        .qrTextForPairing();
    await phone.container
        .read(pairingServiceProvider)
        .joinFromQr(qr, deviceName: 'Móvil de prueba');
    await phone.container.read(lockControllerProvider.notifier).skipSetup();
    // La primera copia trae la lista entera.
    final full = await other.container
        .read(shareServiceProvider)
        .buildEnvelope();
    await phone.container
        .read(shareServiceProvider)
        .importEnvelopeBytes(full);
  });
  await tester.runAsync(() => familyOf(other).deleteGift('g1'));
  return (await tester.runAsync(
    () => other.container.read(shareServiceProvider).buildEnvelope(),
  ))!;
}

bool _hasGift(FakePhone phone) =>
    phone.container
        .read(familyFullViewProvider)
        .allGifts
        .any((g) => g.title == _gift);

Future<void> _open(WidgetTester tester, Uint8List bytes) async {
  await tester.runAsync(
    () => tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      kIncomingChannel.name,
      const StandardMethodCodec().encodeMethodCall(MethodCall('onFile', bytes)),
      (_) {},
    ),
  );
  await _wait(tester);
}

void main() {
  const tall = Size(390, 1500);

  screenTest('un fichero de fuera que borra: avisa antes y se puede cancelar', (
    tester,
    phone,
  ) async {
    final bytes = await _copyWithDeletion(tester, phone);
    await pumpRegalos(tester, phone);

    await _open(tester, bytes);
    expect(find.text(_title), findsOneWidget);
    expect(find.textContaining('puede quitar regalos'), findsOneWidget);
    expect(_hasGift(phone), isTrue, reason: 'aún sin aplicar');

    await tapText(tester, 'Cancelar');
    await _wait(tester);
    expect(find.text(_title), findsNothing);
    expect(_hasGift(phone), isTrue);

    await _open(tester, bytes);
    await tapText(tester, 'Combinar');
    await _wait(tester);
    expect(find.text('Cambios recibidos'), findsOneWidget);
    expect(_hasGift(phone), isFalse);
  }, size: tall);

  screenTest('pegar una copia que borra: avisa antes y se puede cancelar', (
    tester,
    phone,
  ) async {
    final bytes = await _copyWithDeletion(tester, phone);
    // El texto que se pega es la copia en base64url.
    final text = base64Url.encode(bytes).replaceAll('=', '');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => call.method == 'Clipboard.getData'
          ? <String, Object?>{'text': text}
          : null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await pumpRegalos(tester, phone);
    await tester.tap(find.text('Ajustes').last);
    await settle(tester);
    await tapText(tester, 'Copia para otro móvil');

    Future<void> paste() async {
      await tapText(tester, 'Abrir una copia');
      await tapText(tester, 'Pegar desde el portapapeles');
      await _wait(tester);
    }

    await paste();
    expect(find.text(_title), findsOneWidget);
    expect(_hasGift(phone), isTrue);
    await tapText(tester, 'Cancelar');
    await _wait(tester);
    expect(_hasGift(phone), isTrue);

    await paste();
    await tapText(tester, 'Combinar');
    await _wait(tester);
    expect(_hasGift(phone), isFalse);
  }, size: tall);

  test('los textos que anuncian la combinación hablan de los borrados', () {
    final cases = <(AppLocalizations, String)>[
      (AppLocalizationsEs(), 'borr'),
      (AppLocalizationsCa(), 'borr|esborr|elimina'),
      (AppLocalizationsEn(), 'delet'),
    ];
    for (final (l10n, word) in cases) {
      for (final text in [l10n.backupRestoreSubtitle, l10n.groupsImportHint]) {
        expect(
          text,
          matches(RegExp(word, caseSensitive: false)),
          reason: '${l10n.localeName}: $text',
        );
      }
    }
  });
}
