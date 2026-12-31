// QA 1.1.0 F2: el diálogo de «Borrar todo» daba a entender que una web
// conectada conservaba la lista, y este móvil desconecta antes las que él
// conectó (ADR 0012). Sin red, la salida puede quedar sin confirmar y el móvil
// se borra igualmente: no se promete de antemano.
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/l10n/app_localizations.dart';
import 'package:regalos/l10n/app_localizations_ca.dart';
import 'package:regalos/l10n/app_localizations_en.dart';
import 'package:regalos/l10n/app_localizations_es.dart';

void main() {
  final cases = <(AppLocalizations, String, String, String)>[
    (
      AppLocalizationsEs(),
      'intentará desconectar los navegadores que conectaste con él',
      'Si no se puede confirmar',
      'confirme',
    ),
    (
      AppLocalizationsCa(),
      'intentarà desconnectar els navegadors que hi vas connectar',
      'Si no es pot confirmar',
      'confirmi',
    ),
    (
      AppLocalizationsEn(),
      'will try to disconnect the browsers you connected with it',
      'If that cannot be confirmed',
      'confirms',
    ),
  ];

  for (final (l10n, webs, anyway, confirmed) in cases) {
    test('antes de salir, intenta desconectar sus webs (${l10n.localeName})', () {
      for (final text in [
        l10n.eraseAllConfirmServer,
        l10n.eraseAllConfirmGroupsServer,
      ]) {
        expect(text, contains(webs));
        expect(text, contains(anyway));
      }
    });

    test('el código deja de valer con la baja confirmada (${l10n.localeName})', () {
      expect(l10n.eraseAllConfirmRecovery, contains(confirmed));
      expect(l10n.eraseAllConfirmRecoveryGroups, contains(confirmed));
    });
  }

  test('sin confirmar la salida, se nombra también el código', () {
    final es = AppLocalizationsEs();
    for (final text in [
      es.eraseAllStillListedBody,
      es.eraseAllStillListedGroups,
      es.eraseAllWebStillOpenBody,
      es.eraseAllWebStillOpenGroups,
    ]) {
      expect(text, contains('código'));
    }
  });
}
