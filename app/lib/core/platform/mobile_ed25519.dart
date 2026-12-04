import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter/services.dart';

import '../sync/device_keys.dart' show SignatureVerifierUnavailable;
import 'task_runner.dart' show taskWith;
import 'task_runner_native.dart' show isTaskWorker, runOnTaskCaller;

/// Ed25519 over raw 32-byte seeds and public keys, with RFC 8032 signatures.
class MobileEd25519 extends Ed25519 {
  const MobileEd25519(
    this.platform, {
    this.channelTimeout = const Duration(seconds: 10),
  }) : super.constructor();

  final TargetPlatform platform;
  final Duration channelTimeout;

  @override
  Future<SimpleKeyPairData> newKeyPairFromSeed(List<int> seed) async {
    final seedBytes = Uint8List.fromList(seed);
    final publicKey = await _call<Uint8List>('publicKey', {
      'seed': seedBytes,
    }, 32);
    return SimpleKeyPairData(
      seedBytes,
      publicKey: SimplePublicKey(publicKey, type: keyPairType),
      type: keyPairType,
    );
  }

  @override
  Future<Signature> sign(List<int> message, {required KeyPair keyPair}) async {
    // The record digest includes the signature. Re-signing the same record
    // must keep its digest; CryptoKit uses randomized Ed25519 signing.
    if (platform == TargetPlatform.iOS) {
      return DartEd25519().sign(message, keyPair: keyPair);
    }
    final key = await (keyPair as SimpleKeyPair).extract();
    final signature = await _call<Uint8List>('sign', {
      'seed': Uint8List.fromList(key.bytes),
      'message': _channelBytes(message),
    }, 64);
    return Signature(signature, publicKey: key.publicKey);
  }

  @override
  Future<bool> verify(List<int> message, {required Signature signature}) async {
    final key = (signature.publicKey as SimplePublicKey).bytes;
    final bytes = signature.bytes;
    if (key.length != 32 || bytes.length != 64) return false;
    try {
      return await _call<bool>('verify', {
        'publicKey': _channelBytes(key),
        'message': _channelBytes(message),
        'signature': _channelBytes(bytes),
      });
    } on PlatformException catch (_, stack) {
      Error.throwWithStackTrace(const SignatureVerifierUnavailable(), stack);
    } on MissingPluginException catch (_, stack) {
      Error.throwWithStackTrace(const SignatureVerifierUnavailable(), stack);
    }
  }

  Uint8List _channelBytes(List<int> bytes) =>
      bytes is Uint8List ? bytes : Uint8List.fromList(bytes);

  Future<T> _call<T>(
    String method,
    Map<String, Uint8List> args, [
    int? length,
  ]) async {
    final call = taskWith((method, args, channelTimeout, length), _invoke<T>);
    if (!isTaskWorker) return call();
    try {
      return await call();
    } catch (_) {
      return runOnTaskCaller(call);
    }
  }
}

const _channel = MethodChannel('com.dferrandizmont.regalos/ed25519');

Future<T> _invoke<T>(
  (String, Map<String, Uint8List>, Duration, int?) input,
) async {
  final (method, args, timeout, length) = input;
  final value = await _channel
      .invokeMethod<Object>(method, args)
      .timeout(timeout);
  if (value is! T || (value is Uint8List && value.length != length)) {
    throw PlatformException(code: 'invalid_ed25519_response');
  }
  return value;
}
