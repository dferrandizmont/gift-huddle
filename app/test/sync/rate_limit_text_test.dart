import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/sync/presentation/sync_texts.dart';
import 'package:regalos/l10n/app_localizations_es.dart';

void main() {
  final l10n = AppLocalizationsEs();

  test('sin espera conocida pide esperar un poco', () {
    expect(pairingRateLimitText(l10n, null), l10n.pairingRateLimitWait);
  });

  test('una espera corta dice los minutos', () {
    expect(
      pairingRateLimitText(l10n, const Duration(minutes: 12)),
      l10n.pairingRateLimitMinutes(12),
    );
  });

  test('solo el tope exacto del relay evita prometer minutos', () {
    expect(
      pairingRateLimitText(l10n, const Duration(hours: 1)),
      l10n.pairingRateLimitLong,
    );
    expect(
      pairingRateLimitText(l10n, const Duration(seconds: 3599)),
      l10n.pairingRateLimitMinutes(60),
    );
    expect(
      pairingRateLimitText(l10n, const Duration(hours: 3)),
      l10n.pairingRateLimitMinutes(180),
    );
  });
}
