import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/review/application/review_service.dart';
import 'package:regalos/features/review/domain/review_policy.dart';
import 'package:regalos/features/review/domain/review_ports.dart';

void main() {
  final now = DateTime(2026, 12, 8, 12);
  late FakeReviewPreferences preferences;
  late FakeStoreReview store;
  late bool canPresent;

  ReviewService service({bool isWeb = false, bool isStoreBuild = true}) =>
      ReviewService(
        preferences: preferences,
        store: store,
        isWeb: isWeb,
        isStoreBuild: isStoreBuild,
        version: '1.0.13',
        clock: Clock.fixed(now),
      );

  Future<void> check(ReviewService review) =>
      review.checkOpportunity(canPresent: () => canPresent);

  setUp(() {
    preferences = FakeReviewPreferences();
    store = FakeStoreReview();
    canPresent = true;
  });

  test('checks availability and persists before dispatching once', () async {
    store.onCheck = () async => expect(preferences.writes, 0);
    store.onRequest = () {
      expect(preferences.state.count, 1);
      expect(preferences.state.lastRequestedAt, now.toUtc());
      expect(preferences.state.lastRequestedVersion, '1.0.13');
    };
    final review = service();
    await Future.wait([check(review), check(review)]);
    expect(store.checks, 1);
    expect(store.requests, 1);
  });

  test('never reads history outside mobile store builds', () async {
    for (final review in [service(isWeb: true), service(isStoreBuild: false)]) {
      await check(review);
    }
    expect(preferences.reads, 0);
    expect(preferences.writes, 0);
    expect(store.checks, 0);
  });

  test('skips history and availability when presentation is blocked', () async {
    canPresent = false;
    await check(service());
    expect(preferences.reads, 0);
    expect(store.checks, 0);
  });

  test('checks history before availability', () async {
    preferences.state = ReviewState(count: 3, lastRequestedAt: now);
    await check(service());
    expect(preferences.reads, 1);
    expect(preferences.writes, 0);
    expect(store.checks, 0);
  });

  test('does not consume an attempt when the store is unavailable', () async {
    store.available = false;
    await check(service());
    expect(store.checks, 1);
    expect(store.requests, 0);
    expect(preferences.writes, 0);
  });

  test('blocks the request if a screen opens during availability', () async {
    final ready = Completer<void>();
    final reply = Completer<void>();
    store.onCheck = () async {
      ready.complete();
      await reply.future;
    };
    final pending = check(service());
    await ready.future;
    canPresent = false;
    reply.complete();
    await pending;
    expect(store.requests, 0);
    expect(preferences.writes, 0);
  });

  test(
    'restores history if a screen opens while writing the attempt',
    () async {
      final before = preferences.state;
      preferences.onWrite = () => canPresent = false;
      await check(service());
      expect(store.requests, 0);
      expect(preferences.state, same(before));
    },
  );

  test(
    'skips on write failure and counts a request dispatched to the store',
    () async {
      final review = service();
      preferences.onWrite = () => throw StateError('write failed');
      await check(review);
      expect(store.requests, 0);
      preferences.onWrite = null;
      store.onRequest = () => throw StateError('request failed');
      await check(review);
      await check(review);
      expect(store.requests, 1);
      expect(preferences.state.count, 1);
    },
  );
}

class FakeReviewPreferences implements ReviewPreferences {
  ReviewState state = const ReviewState();
  int reads = 0;
  int writes = 0;
  void Function()? onWrite;

  @override
  Future<ReviewState> readState() async {
    reads++;
    return state;
  }

  @override
  Future<void> writeState(ReviewState value) async {
    writes++;
    onWrite?.call();
    state = value;
  }
}

class FakeStoreReview implements StoreReview {
  bool available = true;
  int checks = 0;
  int requests = 0;
  Future<void> Function()? onCheck;
  void Function()? onRequest;

  @override
  Future<bool> isAvailable() async {
    checks++;
    await onCheck?.call();
    return available;
  }

  @override
  Future<void> requestReview({required bool Function() canPresent}) async {
    if (!canPresent()) return;
    requests++;
    onRequest?.call();
  }
}
