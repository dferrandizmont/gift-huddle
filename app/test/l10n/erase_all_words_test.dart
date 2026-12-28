// QA 1.1.0 F2: el diálogo de «Borrar todo» daba a entender que una web
// conectada conservaba la lista, y este móvil desconecta antes las que él
// conectó (ADR 0012).
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/l10n/app_localizations.dart';
import 'package:regalos/l10n/app_localizations_ca.dart';
import 'package:regalos/l10n/app_localizations_en.dart';
import 'package:regalos/l10n/app_localizations_es.dart';

void main() {
  final cases = <(AppLocalizations, String)>[
    (AppLocalizationsEs(), 'desconecta las webs que conectaste con él'),
    (AppLocalizationsCa(), 'desconnecta les webs que hi vas connectar'),
    (
      AppLocalizationsEn(),
      'disconnects the web browsers you connected with it',
    ),
  ];

  for (final (l10n, webs) in cases) {
    test('antes de salir, desconecta sus webs (${l10n.localeName})', () {
      expect(l10n.eraseAllConfirmServer, contains(webs));
      expect(l10n.eraseAllConfirmGroupsServer, contains(webs));
    });
  }
}
