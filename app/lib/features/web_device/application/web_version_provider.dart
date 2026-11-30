import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'web_version_check.dart';

/// El avisador de versión nueva de la página (el que guarda `WebBootstrap`),
/// para lo que vive dentro de la sesión, como la versión al pie del raíl.
/// `null` fuera de la web real.
final webVersionCheckProvider = Provider<WebVersionCheck?>((ref) => null);
