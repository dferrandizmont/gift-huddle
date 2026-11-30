/// El identificador único de esta compilación de la web, puesto por
/// `tool/build_web.sh` con `--dart-define=WEB_BUILD_ID=...`
/// (`<versión>+<build>-<sha de git>[-dirty]-<UTC>`). Vacío en una compilación
/// hecha con otra orden (depuración, pruebas, un `flutter build web` a pelo):
/// entonces el avisador de versión nueva recurre a `version.json` y al `ETag`.
const String kWebBuildId = String.fromEnvironment('WEB_BUILD_ID');

/// La versión de la compilación («1.0.7»), de `pubspec.yaml`.
const String kWebVersion = String.fromEnvironment('WEB_VERSION');

/// El número de compilación («48»), de `pubspec.yaml`.
const String kWebBuildNumber = String.fromEnvironment('WEB_BUILD_NUMBER');

/// Lo que enseña la etiqueta de versión («1.0.7 (48)»): la versión y, si hay,
/// el número de compilación; `null` sin versión.
String? webBuildLabel(String version, String build) {
  final v = version.trim();
  final b = build.trim();
  if (v.isEmpty) return null;
  return b.isEmpty ? v : '$v ($b)';
}
