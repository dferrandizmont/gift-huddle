import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../../l10n/app_localizations.dart';
import 'catalan_localizations.dart';

/// El delegado de textos de la app: el generado, con [CatalanLocalizations]
/// en catalán.
class RegalosLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const RegalosLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) =>
      AppLocalizations.delegate.isSupported(locale);

  @override
  Future<AppLocalizations> load(Locale locale) => locale.languageCode == 'ca'
      ? SynchronousFuture<AppLocalizations>(CatalanLocalizations())
      : AppLocalizations.delegate.load(locale);

  @override
  bool shouldReload(RegalosLocalizationsDelegate old) => false;
}
