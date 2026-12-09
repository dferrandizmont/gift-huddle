/// Installation-local store review attempts.
class ReviewState {
  const ReviewState({
    this.count = 0,
    this.lastRequestedAt,
    this.lastRequestedVersion,
  });

  final int count;
  final DateTime? lastRequestedAt;
  final String? lastRequestedVersion;

  ReviewState requestedAt(DateTime now, String version) => ReviewState(
    count: count + 1,
    lastRequestedAt: now.toUtc(),
    lastRequestedVersion: version,
  );
}

abstract final class ReviewPolicy {
  static const _maximumRequests = 3;
  static const _cooldown = Duration(days: 90);

  static bool shouldAsk({
    required ReviewState state,
    required DateTime now,
    required String version,
  }) {
    final last = state.lastRequestedAt;
    return state.count < _maximumRequests &&
        state.lastRequestedVersion != version &&
        (last == null || now.difference(last) >= _cooldown);
  }
}
