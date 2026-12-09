import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/app_info.dart';
import '../../../core/platform/secure_screen.dart';
import '../../family/data/storage_providers.dart';
import '../data/local_review_preferences.dart';
import '../data/store_review_stub.dart'
    if (dart.library.io) '../data/store_review_native.dart';
import 'review_service.dart';

bool get isStoreReviewEnabled =>
    kStoreBuild &&
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

final reviewEnabledProvider = Provider<bool>((ref) => isStoreReviewEnabled);

final reviewOpportunityProvider = Provider<ReviewOpportunity>((ref) {
  final opportunity = ReviewOpportunity();
  ref.onDispose(opportunity.dispose);
  return opportunity;
});

/// One pending return to People, scoped to the current uninterrupted session.
class ReviewOpportunity extends ChangeNotifier {
  final _confirmations = ValueNotifier<int>(0);
  int _generation = 0;
  String? _familyId;
  bool _disposed = false;

  int get generation => _generation;
  bool get isArmed => _familyId != null;
  String? get pendingFamilyId => _familyId;
  bool get isWaitingForConfirmation => _confirmations.value > 0;
  Listenable get confirmationChanges => _confirmations;

  /// Holds review checks until Add gift has decided whether to show a notice.
  VoidCallback waitForConfirmation() {
    _confirmations.value++;
    return () {
      if (!_disposed) _confirmations.value--;
    };
  }

  void arm(String familyId, int generation) {
    if (generation != _generation || _familyId == familyId) return;
    _familyId = familyId;
    notifyListeners();
  }

  String? take() {
    final familyId = _familyId;
    _familyId = null;
    return familyId;
  }

  void discard() {
    _generation++;
    _familyId = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _confirmations.dispose();
    super.dispose();
  }
}

class ReviewVisibility extends ChangeNotifier {
  bool _isLockGateClear = false;
  int _openPinRoutes = 0;
  final _currentPeopleLists = <Object>{};

  set isLockGateClear(bool clear) => _isLockGateClear = clear;

  bool get canPresent => _isLockGateClear && _openPinRoutes == 0;
  bool get hasCurrentPeopleList => _currentPeopleLists.isNotEmpty;

  void setPeopleListVisible(Object list, bool visible) {
    final changed = visible
        ? _currentPeopleLists.add(list)
        : _currentPeopleLists.remove(list);
    if (changed) notifyListeners();
  }

  void trackPinRoute(TransitionRoute<void> route) {
    _openPinRoutes++;
    // The popped route stays visible until its exit transition finishes.
    unawaited(
      route.completed.then((_) {
        _openPinRoutes--;
      }),
    );
  }
}

final reviewVisibilityProvider = Provider<ReviewVisibility>((ref) {
  final visibility = ReviewVisibility();
  ref.onDispose(visibility.dispose);
  return visibility;
});

final localReviewPreferencesProvider = Provider<LocalReviewPreferences>(
  (ref) => LocalReviewPreferences(ref.watch(fileStoreProvider)),
);

final reviewServiceProvider = Provider<ReviewService>(
  (ref) => ReviewService(
    preferences: ref.watch(localReviewPreferencesProvider),
    store: createStoreReview(),
    isWeb: kIsWeb,
    isStoreBuild: ref.watch(reviewEnabledProvider),
    version: kAppVersion,
    clock: clock,
  ),
);
