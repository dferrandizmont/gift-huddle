import 'dart:async';

/// The turn of a [V2FamilyLock.runSoon] with a limit did not come in time.
class V2FamilyBusy implements Exception {
  const V2FamilyBusy();
}

/// Cola compartida por las transacciones sobre el estado local de una familia.
/// No es reentrante: dentro de [run] se usan los motores sin volver a tomarla.
/// Un fallo llega al llamador y no impide ejecutar la siguiente transacción.
class V2FamilyLock {
  /// How long a person can wait for a request of the transaction ahead.
  static const patience = Duration(seconds: 1);

  Future<void> _tail = Future<void>.value();

  /// Those who asked with [runSoon] and have run out of patience.
  int _tired = 0;
  final _requests = <void Function()>{};

  /// Toma la cola hasta que termina [transaction], también si lanza un error.
  Future<T> run<T>(Future<T> Function() transaction) {
    final result = _tail.then((_) => transaction());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  /// Like [run], with somebody in front of the screen: the requests that the
  /// transactions ahead make with [whileNobodyWaits] are given up after
  /// [patience].
  ///
  /// If its turn does not come before [within], it throws [V2FamilyBusy] and
  /// [transaction] never runs.
  Future<T> runSoon<T>(Future<T> Function() transaction, {Duration? within}) {
    if (within != null) return _runWithin(within, transaction);
    var tired = false;
    final timer = Timer(patience, () {
      tired = true;
      _tired++;
      for (final giveUp in [..._requests]) {
        giveUp();
      }
    });
    return run(() {
      timer.cancel();
      if (tired) _tired--;
      return transaction();
    });
  }

  Future<T> _runWithin<T>(Duration limit, Future<T> Function() transaction) {
    final answer = Completer<T>();
    final giveUp = Timer(
      limit,
      () => answer.completeError(const V2FamilyBusy(), StackTrace.current),
    );
    unawaited(
      runSoon(() async {
        if (answer.isCompleted) return;
        giveUp.cancel();
        try {
          answer.complete(await transaction());
        } on Object catch (error, stack) {
          answer.completeError(error, stack);
        }
      }),
    );
    return answer.future;
  }

  /// A request made with the lock taken. If somebody gets tired of waiting it
  /// throws [gaveUp], as if the network had been cut: the server may have
  /// received it, so it is only for those who survive a lost answer.
  Future<T> whileNobodyWaits<T>(
    Future<T> Function() request, {
    required Object gaveUp,
  }) {
    if (_tired > 0) return Future.error(gaveUp, StackTrace.current);
    final answer = Completer<T>();
    void giveUp() {
      if (!answer.isCompleted) answer.completeError(gaveUp, StackTrace.current);
    }

    _requests.add(giveUp);
    Future.sync(request)
        .then(
          (value) {
            if (!answer.isCompleted) answer.complete(value);
          },
          onError: (Object error, StackTrace stack) {
            if (!answer.isCompleted) answer.completeError(error, stack);
          },
        )
        .whenComplete(() => _requests.remove(giveUp));
    return answer.future;
  }
}
