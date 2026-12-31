import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../features/family/data/family_index.dart' show familyIndexTraces;
import '../features/family/data/generation_storage.dart'
    show LegacyFamilyStorage, confirmedEraseFile;
import '../features/family/data/storage.dart';
import '../features/settings/application/installation_erase.dart'
    show pendingEraseNoticeFile;

/// Marca de que esta instalación ya ha arrancado alguna vez: un fichero vacío
/// entre los ficheros privados de la app (Application Support), junto al
/// documento cifrado.
///
/// Se borra al desinstalar la app y, como todo lo que escribe
/// `FileStore.writeAtomic`, **no entra en las copias de seguridad de iOS**:
/// al restaurar una copia falta, igual que el documento, y el arranque se
/// trata como el primero tras instalar. Si falta es el primer arranque tras
/// instalar (o tras actualizar desde una versión que aún no la ponía).
/// «Borrar todo» la conserva.
const String kInstallMarkerFileName = 'install.started';

/// La marca de las versiones anteriores, en las preferencias. Las
/// preferencias (`NSUserDefaults`) sí viajan en las copias de seguridad de
/// iOS, así que al restaurar una copia en el mismo iPhone la marca volvía y
/// las claves y el PIN viejos del llavero reaparecían. Ya solo se lee para
/// migrar: si está, se crea el fichero y se quita.
const String kLegacyInstallMarkerKey = 'install.started';

/// El fichero del documento cifrado de la familia (el de `FamilyStore`). Se
/// borra al desinstalar: si existe, la app ya se estaba usando.
const String kFamilyDocFileName = 'family.doc';

enum InstallationRecognition { existing, cleaned, pending }

/// Primer arranque tras instalar en iPhone: vacía el almacén seguro.
///
/// El llavero de iOS sobrevive a desinstalar la app, así que al reinstalarla
/// seguirían ahí la clave de la familia, la identidad y el PIN de la
/// instalación anterior. Aquí se borran antes de que nada los lea, para que
/// una instalación nueva empiece de cero (política de privacidad, apartado 6).
///
/// - Solo en iOS. En Android el almacén seguro va en los datos de la app
///   (cifrado con una clave del Keystore), que se borran al desinstalar, y la
///   app no entra en copias de seguridad ni en traspasos a otro móvil.
/// - La marca es el fichero [kInstallMarkerFileName], que no viaja en las
///   copias de seguridad: restaurar una copia cuenta como instalar de nuevo.
/// - Si falta el fichero pero está la marca antigua de las preferencias
///   ([kLegacyInstallMarkerKey]), es una actualización: no se toca nada, se
///   crea el fichero y se quita la preferencia, para que no viaje en las
///   copias que se hagan desde ahora.
/// - Si falta la marca pero ya hay huellas locales de la familia, se conserva
///   el llavero y se pone la marca para proteger los datos existentes.
/// - En iOS hay que reconocer la instalación y, si es nueva, verificar el
///   vaciado antes de abrirla. Una actualización acreditada puede abrirse
///   aunque falle la migración de su marca.
///
/// [wipeSecureStorage] debe vaciar el llavero y verificar que queda vacío.
Future<InstallationRecognition> recognizeInstallation({
  required SharedPreferences prefs,
  required FileStore files,
  required Future<void> Function() wipeSecureStorage,
  bool? isIOS,
}) async {
  final ios = isIOS ?? (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS);
  var knownInstallation = !ios;
  var readFailed = false;
  Future<bool> probe(Future<bool> Function() read) async {
    try {
      return await read();
    } on Object {
      readFailed = true;
      return false;
    }
  }

  try {
    final legacy = await probe(
      () async => prefs.getBool(kLegacyInstallMarkerKey) ?? false,
    );
    final marked = await probe(
      () async => await files.read(kInstallMarkerFileName) != null,
    );
    knownInstallation = knownInstallation || legacy || marked;
    if (!knownInstallation) {
      knownInstallation = await probe(
        () async => await files.read(kFamilyDocFileName) != null,
      );
      if (!knownInstallation && files is ListableFileStore) {
        knownInstallation = await probe(
          () async => (await files.listNames()).any(_installationTrace),
        );
      }
    }
    if (!knownInstallation) {
      if (readFailed || files is! ListableFileStore) {
        return InstallationRecognition.pending;
      }
      await wipeSecureStorage();
    }
    if (!marked) {
      await files.writeAtomic(kInstallMarkerFileName, Uint8List(0));
    }
    if (legacy) await prefs.remove(kLegacyInstallMarkerKey);
    return knownInstallation
        ? InstallationRecognition.existing
        : InstallationRecognition.cleaned;
  } on Object {
    return knownInstallation
        ? InstallationRecognition.existing
        : InstallationRecognition.pending;
  }
}

// The physical inventory can find files that individual reads missed.
bool _installationTrace(String name) {
  final file = name.endsWith('.tmp')
      ? name.substring(0, name.length - 4)
      : name;
  return file == kInstallMarkerFileName ||
      file == pendingEraseNoticeFile ||
      file == confirmedEraseFile ||
      familyIndexTraces.contains(file) ||
      LegacyFamilyStorage.knows(file, file: true) ||
      file.startsWith('families.') ||
      file.startsWith('generation.') ||
      file.startsWith('recovery.read.');
}
