import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:cryptography_flutter/cryptography_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'mobile_ed25519.dart';
import 'task_runner.dart';

/// Selecciona los algoritmos nativos antes de construir los almacenes.
void enableMobileCryptography() {
  if (defaultTargetPlatform != TargetPlatform.android &&
      defaultTargetPlatform != TargetPlatform.iOS) {
    return;
  }
  final platform = Platform.isIOS
      ? TargetPlatform.iOS
      : Platform.isAndroid
      ? TargetPlatform.android
      : null;
  if (platform != null) {
    final token = RootIsolateToken.instance!;
    configureTaskWorker(() {
      try {
        BackgroundIsolateBinaryMessenger.ensureInitialized(token);
      } catch (_) {
        // Ed25519 can use the main isolate's messenger if setup fails.
      }
      Cryptography.instance = _DeviceCryptography(platform: platform);
    });
  }
  Cryptography.instance = _DeviceCryptography(
    nativeAes: true,
    platform: platform,
  );
}

class _DeviceCryptography extends DartCryptography {
  _DeviceCryptography({this.nativeAes = false, required this.platform});

  final bool nativeAes;
  final TargetPlatform? platform;

  @override
  Ed25519 ed25519() =>
      platform == null ? super.ed25519() : MobileEd25519(platform!);

  @override
  AesGcm aesGcm({
    int secretKeyLength = 32,
    int nonceLength = AesGcm.defaultNonceLength,
  }) {
    final fallback = super.aesGcm(
      secretKeyLength: secretKeyLength,
      nonceLength: nonceLength,
    );
    if (!nativeAes || nonceLength != AesGcm.defaultNonceLength) return fallback;
    return FlutterAesGcm(secretKeyLength: secretKeyLength, fallback: fallback);
  }
}
