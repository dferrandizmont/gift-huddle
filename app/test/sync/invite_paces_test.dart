// The budget of the pairings of a phone, that is kept between processes.
import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/sync/application/invite_paces.dart';

class _Store implements InvitePaceStore {
  String? value;

  @override
  String? read() => value;

  @override
  void write(String? value) => this.value = value;
}

void main() {
  const minute = Duration(minutes: 1);
  final start = DateTime(2026, 12, 23, 12);
  late _Store store;
  setUp(() => store = _Store());

  T at<T>(Duration after, T Function() body) =>
      withClock(Clock.fixed(start.add(after)), body);

  test('what a lasting one sent counts in the next process; the rest only in '
      'this one', () {
    at(Duration.zero, () {
      final paces = InvitePaces(store);
      for (var i = 0; i < 25; i++) {
        paces.sent('AAAA', lasting: true);
      }
      paces.sent('BBBB');
      expect(store.value, isNot(contains('AAAA')));
    });
    at(const Duration(seconds: 20), () {
      final paces = InvitePaces(store);
      expect(paces.ages('AAAA', minute), hasLength(25));
      expect(paces.ages('BBBB', minute), isEmpty);
    });
    at(const Duration(seconds: 61), () {
      expect(InvitePaces(store).ages('AAAA', minute), isEmpty);
    });
  });

  test('a pause lasts what the server says, up to a minute, and a shorter one '
      'does not cut it', () {
    at(Duration.zero, () {
      InvitePaces(store)
        ..pause(const Duration(minutes: 30))
        ..pause(const Duration(seconds: 2));
    });
    at(const Duration(seconds: 50), () {
      final left = InvitePaces(store).paused;
      expect(left, const Duration(seconds: 10));
    });
    at(const Duration(seconds: 60), () {
      expect(InvitePaces(store).paused, Duration.zero);
    });
  });

  test('a clock that goes back stops nobody for longer', () {
    at(const Duration(days: 2), () {
      InvitePaces(store)
        ..sent('AAAA', lasting: true)
        ..pause(minute);
    });
    at(Duration.zero, () {
      final paces = InvitePaces(store);
      expect(paces.paused, Duration.zero);
      expect(paces.ages('AAAA', minute), isEmpty);
      expect(paces.roomFor(5, minute), Duration.zero);
    });
  });

  test('something that cannot be read is as nothing', () {
    for (final value in ['', '{', '[]', '{"sent":[1]}', '{"until":"x"}']) {
      store.value = value;
      final paces = InvitePaces(store);
      expect(paces.paused, Duration.zero);
      expect(paces.roomFor(1, minute), Duration.zero);
    }
  });
}
