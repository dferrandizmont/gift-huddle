import 'dart:async';

import 'package:meta/meta.dart';

import 'task_runner_inline.dart'
    if (dart.library.io) 'task_runner_native.dart'
    if (dart.library.js_interop) 'task_runner_inline.dart'
    as platform;

typedef TaskRunner = Future<T> Function<T>(FutureOr<T> Function() task);

/// Installs the mobile initializer before the first task starts.
void configureTaskWorker(void Function() initialize) =>
    platform.configureTaskWorker(initialize);

/// True on the mobile caller, so it can share verification with its worker.
bool get hasConfiguredTaskWorker => platform.hasConfiguredTaskWorker;

/// Whether task execution failed at the worker boundary.
bool isTaskWorkerFailure(Object error) => platform.isTaskWorkerFailure(error);

final _taskRunnerKey = Object();

Future<T> runTask<T>(FutureOr<T> Function() task) {
  TaskRunner? runner;
  // The override only exists with assertions on (tests); release builds
  // always use the platform runner.
  assert(() {
    runner = Zone.current[_taskRunnerKey] as TaskRunner?;
    return true;
  }());
  return (runner ?? platform.runTask)(task);
}

/// Overrides task execution for [body] and the asynchronous work it starts.
/// Tests only: it has no effect when assertions are off.
@visibleForTesting
R withTaskRunner<R>(TaskRunner runner, R Function() body) =>
    runZoned(body, zoneValues: {_taskRunnerKey: runner});

/// Binds only the input data and the worker function to an isolate task.
Future<T> Function() taskWith<A, T>(A input, FutureOr<T> Function(A) work) =>
    () async => work(input);
