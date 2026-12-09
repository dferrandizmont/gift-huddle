import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/review/domain/review_policy.dart';

void main() {
  final now = DateTime.utc(2026, 12, 8, 12);
  final lastRequest = now.subtract(const Duration(days: 90));

  bool shouldAsk(ReviewState state) =>
      ReviewPolicy.shouldAsk(state: state, now: now, version: '1.0.13');

  test('allows the first request with no history', () {
    expect(shouldAsk(const ReviewState()), isTrue);
  });

  test('allows a third attempt after exactly 90 days on a new version', () {
    expect(
      shouldAsk(
        ReviewState(
          count: 2,
          lastRequestedAt: lastRequest,
          lastRequestedVersion: '1.0.12',
        ),
      ),
      isTrue,
    );
  });

  test('requires fewer than three requests', () {
    expect(
      shouldAsk(
        ReviewState(
          count: 3,
          lastRequestedAt: lastRequest,
          lastRequestedVersion: '1.0.12',
        ),
      ),
      isFalse,
    );
  });

  test('requires 90 elapsed days since the previous request', () {
    expect(
      shouldAsk(
        ReviewState(
          count: 1,
          lastRequestedAt: lastRequest.add(const Duration(milliseconds: 1)),
          lastRequestedVersion: '1.0.12',
        ),
      ),
      isFalse,
    );
  });

  test('allows at most one attempt per version even after 90 days', () {
    expect(
      shouldAsk(
        ReviewState(
          count: 1,
          lastRequestedAt: lastRequest,
          lastRequestedVersion: '1.0.13',
        ),
      ),
      isFalse,
    );
  });

  test('treats a history without a version as a different version', () {
    expect(
      shouldAsk(ReviewState(count: 2, lastRequestedAt: lastRequest)),
      isTrue,
    );
  });
}
