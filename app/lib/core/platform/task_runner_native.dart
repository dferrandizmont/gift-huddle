import 'dart:async';
import 'dart:isolate';

// El isolate tiene su propia instancia de Cryptography y no registra plugins:
// sus algoritmos siguen en Dart puro, sin necesitar un messenger.
Future<T> runTask<T>(FutureOr<T> Function() task) => Isolate.run(task);
