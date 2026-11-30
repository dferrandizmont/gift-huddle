import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:cryptography_flutter/cryptography_flutter.dart';
import 'package:flutter/foundation.dart';

/// Selecciona AES-GCM nativo antes de construir los almacenes y algoritmos.
void enableMobileCryptography() {
  if (kIsWeb) return;
  if (defaultTargetPlatform != TargetPlatform.android &&
      defaultTargetPlatform != TargetPlatform.iOS) {
    return;
  }
  // El registrador Dart de Flutter ya se ejecutó antes de main. Se conserva
  // el canal nativo de AES y se vuelven a usar las firmas deterministas de Dart.
  Cryptography.instance = _MobileAesCryptography();
}

class _MobileAesCryptography extends DartCryptography {
  @override
  AesGcm aesGcm({
    int secretKeyLength = 32,
    int nonceLength = AesGcm.defaultNonceLength,
  }) {
    final fallback = super.aesGcm(
      secretKeyLength: secretKeyLength,
      nonceLength: nonceLength,
    );
    if (nonceLength != AesGcm.defaultNonceLength) return fallback;
    return FlutterAesGcm(secretKeyLength: secretKeyLength, fallback: fallback);
  }
}
