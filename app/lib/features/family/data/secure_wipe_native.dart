import 'storage_native.dart' show FlutterSecretStore;

/// Borra todo lo que la app tiene en el almacén seguro del sistema, con las
/// mismas opciones con las que se escribe ([FlutterSecretStore]). En iOS borra
/// las entradas del servicio de la app sea cual sea su accesibilidad.
Future<void> wipeSecureStorage() => FlutterSecretStore().eraseAllSecrets();
