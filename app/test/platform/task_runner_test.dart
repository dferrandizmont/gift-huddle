import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/platform/task_runner.dart';
import 'package:regalos/core/platform/task_runner_inline.dart' as inline;
import 'package:regalos/core/platform/task_runner_native.dart'
    show resetTaskWorkerForTesting, runOnTaskCaller;
import 'package:regalos/core/sync/device_keys.dart';

class _WorkerCryptography extends DartCryptography {
  final verifier = _WorkerVerifier();

  @override
  Ed25519 ed25519() => verifier;
}

class _WorkerVerifier extends DartEd25519 {
  int calls = 0;

  @override
  Future<bool> verify(List<int> message, {required Signature signature}) {
    calls++;
    return super.verify(message, signature: signature);
  }
}

void main() {
  tearDown(resetTaskWorkerForTesting);

  test(
    'native tasks reuse a worker and nested tasks stay in that worker',
    () async {
      configureTaskWorker(() => Cryptography.instance = _WorkerCryptography());
      final current = Isolate.current.controlPort;
      final workers = await Future.wait([
        runTask(() => Isolate.current.controlPort),
        runTask(() => runTask(() => Isolate.current.controlPort)),
      ]);
      expect(workers.toSet(), hasLength(1));
      expect(workers.first, isNot(current));
      expect(await runTask(() => Isolate.current.controlPort), workers.first);
      expect(await runTask(() async => 42), 42);

      final keys = await DeviceKeys.generate();
      const message = [1, 2, 3];
      final signature = await keys.sign(message);
      final publicKey = keys.publicKeys.signing;
      // The caller and a nested task both use the same verifier and cache.
      expect(
        await verifyDeviceSignature(
          message: message,
          signature: signature,
          signingPublicKey: publicKey,
        ),
        isTrue,
      );
      final (valid, calls) = await runTask(
        taskWith((signature, publicKey), ((Uint8List, Uint8List) bytes) async {
          final valid = await verifyDeviceSignature(
            message: message,
            signature: bytes.$1,
            signingPublicKey: bytes.$2,
          );
          return (
            valid,
            (Cryptography.instance as _WorkerCryptography).verifier.calls,
          );
        }),
      );
      expect((valid, calls), (true, 1));
    },
  );
  test(
    'startup failure reaches all guarded zones and a new worker starts',
    () async {
      configureTaskWorker(() => throw StateError('broken initializer'));
      Future<Object> guardedCaller() {
        final result = Completer<Object>();
        runZonedGuarded(() => unawaited(runTask(() => 1)), (error, _) {
          result.complete(error);
        });
        return result.future;
      }

      final errors = await Future.wait([guardedCaller(), guardedCaller()])
          .timeout(const Duration(seconds: 5));
      expect(errors, everyElement(predicate<Object>(isTaskWorkerFailure)));
      expect(errors.first.toString(), contains('broken initializer'));
      configureTaskWorker(() {});
      expect(await runTask(() => 42), 42);
    },
  );

  test(
    'worker startup failures keep signature verification retryable',
    () async {
      final keys = await DeviceKeys.generate();
      const message = [1, 2, 3];
      final signature = await keys.sign(message);
      Future<bool> verify() => verifyDeviceSignature(
        message: message,
        signature: signature,
        signingPublicKey: keys.publicKeys.signing,
      );

      final unsendable = ReceivePort();
      addTearDown(unsendable.close);
      // Isolate.spawn rejects an initializer that captures a receive port.
      configureTaskWorker(() => unsendable.close());
      await expectLater(verify(), throwsA(isA<SignatureVerifierUnavailable>()));

      configureTaskWorker(() {});
      await expectLater(
        withTaskRunner(
          <T>(FutureOr<T> Function() task) async =>
              throw IsolateSpawnException('Worker could not start'),
          verify,
        ),
        throwsA(isA<SignatureVerifierUnavailable>()),
      );
      expect(await verify(), isTrue);
    },
  );

  test(
    'a stalled operation on the caller fails the queue and replaces the worker',
    () async {
      resetTaskWorkerForTesting(timeout: const Duration(milliseconds: 800));
      final before = await runTask(() => Isolate.current.controlPort);
      final exited = ReceivePort();
      addTearDown(exited.close);
      Isolate(before).addOnExitListener(exited.sendPort);
      final started = ReceivePort();
      addTearDown(started.close);
      final stalled = runTask(
        taskWith(
          started.sendPort,
          (port) => runOnTaskCaller(
            taskWith(port, (port) {
              port.send(true);
              return Completer<int>().future;
            }),
          ),
        ),
      );
      final stalledError = expectLater(
        stalled,
        throwsA(predicate<Object>(isTaskWorkerFailure)),
      );
      await started.first;
      final queued = [runTask(() => 3), runTask(() => 7)];
      await Future.wait([
        stalledError,
        for (final job in queued)
          expectLater(job, throwsA(predicate<Object>(isTaskWorkerFailure))),
      ]);
      await exited.first.timeout(const Duration(seconds: 5));
      final after = await runTask(() => Isolate.current.controlPort);
      expect(after, isNot(before));
      expect(await runTask(() => 42), 42);
    },
  );

  test('inline tasks schedule asynchronously and propagate failures', () async {
    var ran = false;
    final task = inline.runTask(() {
      ran = true;
      return 42;
    });
    expect(ran, isFalse);
    expect(await task, 42);
    expect(await inline.runTask(() async => 7), 7);
    await expectLater(
      inline.runTask(() => throw const FormatException('bad')),
      throwsFormatException,
    );
    expect(await runTask(() => 8), 8);
    await expectLater(
      runTask(() => throw const FormatException('bad')),
      throwsFormatException,
    );
  });
}
