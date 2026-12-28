import 'dart:async';
import 'dart:typed_data';

/// The family of this operation is no longer open: its answer came too late.
class FamilySessionClosedException implements Exception {
  /// Creates the error.
  const FamilySessionClosedException();

  @override
  String toString() => 'FamilySessionClosedException';
}

/// One opening of one family (ADR 0012): what used to be global in memory, and
/// the gate that stops late answers.
///
/// Opening the family again makes a new session, so nothing from the previous
/// one survives, not even with the same list, person and gift ids.
class FamilySession {
  final _inFlight = <Future<void>>{};
  bool _closed = false;

  /// Slots downloaded by a round that did not finish, exactly as received and
  /// still unverified, by (list, resource, resource version). Shared by the
  /// engines that this family creates and closes.
  final pendingSlotDownloads = <String, Uint8List>{};

  /// Guests that this process is approving right now. Their pending mark was
  /// not left by an interrupted run.
  final confirmingGuests = <String>{};

  /// Whether the family was closed.
  bool get isClosed => _closed;

  /// Runs a storage operation, or refuses it once the family was closed.
  Future<T> run<T>(Future<T> Function() operation) {
    if (_closed) return Future.error(const FamilySessionClosedException());
    final result = operation();
    late final Future<void> done;
    done = result.then<void>(
      (_) => _inFlight.remove(done),
      onError: (Object _) {
        _inFlight.remove(done);
      },
    );
    _inFlight.add(done);
    return result;
  }

  /// Refuses every later operation and forgets the state in memory. Completes
  /// when the operations already handed to the storage have finished, so the
  /// family can be opened again without racing them.
  Future<void> close() async {
    _closed = true;
    pendingSlotDownloads.clear();
    confirmingGuests.clear();
    await Future.wait(_inFlight.toList());
  }
}
