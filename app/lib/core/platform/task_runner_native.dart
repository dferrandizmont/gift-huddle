import 'dart:async';
import 'dart:isolate';

import 'package:meta/meta.dart';

const _defaultWorkerTimeout = Duration(minutes: 2);
var _workerTimeout = _defaultWorkerTimeout;
SendPort? _caller;
void Function()? _initializeWorker;
_TaskWorker? _worker;

Future<T> runTask<T>(FutureOr<T> Function() task) {
  if (_caller != null) return Future.sync(task);
  // Startup belongs to the worker's lifetime. Later calls may use other zones.
  try {
    return (_worker ??= Zone.root.run<_TaskWorker>(_TaskWorker.new)).run(task);
  } catch (error, stack) {
    return Future.error(_TaskWorkerFailure(error), stack);
  }
}

void configureTaskWorker(void Function() initialize) {
  if (_worker != null) throw StateError('The task worker is already running');
  _initializeWorker = initialize;
}

bool get hasConfiguredTaskWorker => _initializeWorker != null;

bool isTaskWorkerFailure(Object error) =>
    error is _TaskWorkerFailure || error is IsolateSpawnException;

bool get isTaskWorker => _caller != null;

@visibleForTesting
void resetTaskWorkerForTesting({Duration timeout = _defaultWorkerTimeout}) {
  _worker?._close(StateError('Task worker reset'), StackTrace.current);
  _initializeWorker = null;
  _workerTimeout = timeout;
}

typedef _Task = FutureOr<Object?> Function();
typedef _Job = (int, _Task);
typedef _Result = (Object?, StackTrace?);

class _TaskWorkerFailure implements Exception {
  const _TaskWorkerFailure(this.cause);

  final Object cause;

  @override
  String toString() => cause.toString();
}

/// Runs a platform operation on the isolate that owns the worker.
Future<T> runOnTaskCaller<T>(FutureOr<T> Function() task) async {
  final caller = _caller;
  if (caller == null) return await task();
  final reply = ReceivePort();
  try {
    _sendRequest(caller, (reply.sendPort, task));
    return _resultValue<T>(await reply.first as _Result);
  } finally {
    reply.close();
  }
}

T _resultValue<T>(_Result result) {
  final (value, stack) = result;
  if (stack != null) Error.throwWithStackTrace(value!, stack);
  return value as T;
}

void _sendRequest(SendPort port, Object request) {
  try {
    port.send(request);
  } catch (error, stack) {
    Error.throwWithStackTrace(_TaskWorkerFailure(error), stack);
  }
}

bool _sendResult(SendPort port, Object Function(_Result) wrap, _Result result) {
  try {
    port.send(wrap(result));
    return true;
  } on ArgumentError catch (_, stack) {
    final error = _TaskWorkerFailure(StateError('Unsendable task result'));
    port.send(wrap((error, stack)));
    return false;
  }
}

Future<_Result> _perform(_Task task) async {
  try {
    return (await task(), null);
  } catch (error, stack) {
    return (error, stack);
  }
}

class _TaskWorker {
  _TaskWorker() {
    _replies.handler = _receive;
    _watchdog = _startWatchdog();
    unawaited(_spawn());
  }

  final _replies = RawReceivePort();
  // Carry errors as values across zones. Each waiter throws in its own zone.
  final _ready = Completer<_Result>();
  final _pending = <int, Completer<_Result>>{};
  Isolate? _isolate;
  Timer? _watchdog;
  _Result? _failure;
  var _nextJob = 0;

  Future<void> _spawn() async {
    try {
      final isolate = await Isolate.spawn(
        _serveTasks,
        (_replies.sendPort, _initializeWorker),
        onExit: _replies.sendPort,
        onError: _replies.sendPort,
        debugName: 'Gift Huddle tasks',
      );
      if (_failure == null) {
        _isolate = isolate;
      } else {
        isolate.kill(priority: Isolate.immediate);
      }
    } catch (error, stack) {
      _close(error, stack);
    }
  }

  Future<T> run<T>(FutureOr<T> Function() task) async {
    final requests = _resultValue<SendPort>(await _ready.future);
    if (_failure case final failure?) return _resultValue<T>(failure);
    final id = _nextJob++;
    final reply = _pending[id] = Completer<_Result>();
    _watchdog ??= _startWatchdog();
    try {
      _sendRequest(requests, (id, task));
      return _resultValue<T>(await reply.future);
    } finally {
      if (_pending.remove(id) != null && _pending.isEmpty) _cancelWatchdog();
    }
  }

  Timer _startWatchdog() => Zone.root.createTimer(_workerTimeout, () {
    _close(
      TimeoutException('Task worker made no progress', _workerTimeout),
      StackTrace.current,
    );
  });

  void _cancelWatchdog() {
    _watchdog?.cancel();
    _watchdog = null;
  }

  void _recordProgress() {
    _cancelWatchdog();
    if (_pending.isNotEmpty) _watchdog = _startWatchdog();
  }

  void _receive(Object? message) {
    switch (message) {
      case final SendPort port:
        _cancelWatchdog();
        _ready.complete((port, null));
      case (final int id, final _Result result):
        _pending.remove(id)?.complete(result);
        _recordProgress();
      case (final SendPort port, final _Task task):
        unawaited(_runOnCaller(port, task));
      case [final String error, final String stack]:
        _close(RemoteError(error, stack), StackTrace.fromString(stack));
      case null:
        _close(StateError('The task worker has stopped'), StackTrace.current);
    }
  }

  Future<void> _runOnCaller(SendPort port, _Task task) async {
    final result = await _perform(task);
    if (_failure != null) return;
    final sent = _sendResult(port, (result) => result, result);
    if (sent && result.$2 == null) _recordProgress();
  }

  void _close(Object error, StackTrace stack) {
    if (_failure != null) return;
    final failure = _failure = (_TaskWorkerFailure(error), stack);
    _cancelWatchdog();
    _isolate?.kill(priority: Isolate.immediate);
    _replies.close();
    if (identical(_worker, this)) _worker = null;
    if (!_ready.isCompleted) _ready.complete(failure);
    for (final reply in _pending.values) {
      reply.complete(failure);
    }
    _pending.clear();
  }
}

Future<void> _serveTasks((SendPort, void Function()?) startup) async {
  final replies = startup.$1;
  _caller = replies;
  startup.$2?.call();
  final requests = ReceivePort();
  replies.send(requests.sendPort);
  // Serial work limits peak memory, including when a job yields awaiting a
  // platform call. Nested tasks run inline in this isolate.
  await for (final (id, task) in requests.cast<_Job>()) {
    _sendResult(replies, (result) => (id, result), await _perform(task));
  }
}
