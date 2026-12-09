import 'package:clock/clock.dart';

import '../domain/review_policy.dart';
import '../domain/review_ports.dart';

class ReviewService {
  ReviewService({
    required this._preferences,
    required this._store,
    required bool isWeb,
    required bool isStoreBuild,
    required this._version,
    required this._clock,
  }) : _enabled = !isWeb && isStoreBuild;

  final ReviewPreferences _preferences;
  final StoreReview _store;
  final bool _enabled;
  final String _version;
  final Clock _clock;
  Future<void> _pending = Future<void>.value();

  Future<void> checkOpportunity({required bool Function() canPresent}) => _run(
    () async {
      if (!canPresent()) return;
      final state = await _preferences.readState();
      if (!canPresent() ||
          !ReviewPolicy.shouldAsk(
            state: state,
            now: _clock.now(),
            version: _version,
          ) ||
          !await _store.isAvailable() ||
          !canPresent()) {
        return;
      }

      await _preferences.writeState(state.requestedAt(_clock.now(), _version));
      if (!canPresent()) {
        // The write can outlast the foreground screen. No attempt was sent.
        await _preferences.writeState(state);
        return;
      }
      await _store.requestReview(canPresent: canPresent);
    },
  );

  Future<void> _run(Future<void> Function() action) {
    if (!_enabled) return Future<void>.value();
    return _pending = _pending.then((_) async {
      try {
        await action();
      } on Object {
        // A preference or store failure must not affect app use.
      }
    });
  }
}
