import 'review_policy.dart';

abstract interface class ReviewPreferences {
  Future<ReviewState> readState();
  Future<void> writeState(ReviewState state);
}

abstract interface class StoreReview {
  Future<bool> isAvailable();

  /// Rechecks visibility immediately before invoking the platform.
  Future<void> requestReview({required bool Function() canPresent});
}
