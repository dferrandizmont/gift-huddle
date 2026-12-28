import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:shared_preferences/shared_preferences.dart';

import 'app/installation_container.dart';
import 'app/licenses.dart';
import 'app/phone.dart';
import 'app/phone_app.dart';
import 'app/web_bootstrap.dart';
import 'core/platform/mobile_cryptography.dart';
import 'core/prefs/shared_preferences_provider.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  enableMobileCryptography();
  registerAppLicenses();
  if (kIsWeb) {
    runWebApp();
    return;
  }
  final prefs = await SharedPreferences.getInstance();
  final phone = startPhone(
    InstallationContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    ),
  );
  runApp(PhoneApp(phone: phone));
}

/// Pone en marcha el móvil sin esperarlo: el primer fotograma sale enseguida,
/// tapado, y lo demás (el bloqueo, el índice y la familia) se lee a la vez.
/// Las sustituciones de [familyOverrides] son para las pruebas.
@visibleForTesting
PhoneController startPhone(
  InstallationContainer installation, {
  List<Override> familyOverrides = const [],
}) {
  final phone = PhoneController(installation, familyOverrides: familyOverrides);
  unawaited(phone.start());
  return phone;
}

void runWebApp() => runApp(const WebBootstrap());
