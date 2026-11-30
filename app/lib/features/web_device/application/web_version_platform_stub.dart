import 'web_version_check.dart';

/// Fuera del navegador (pruebas, móvil) no hay nada que vigilar.
WebVersionPlatform? createWebVersionPlatform() => null;
