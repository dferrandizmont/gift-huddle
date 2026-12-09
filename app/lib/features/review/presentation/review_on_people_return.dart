import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/root_navigator.dart';
import '../../../app/router.dart';
import '../../../core/layout/pane_selection.dart';
import '../../family/application/family_controller.dart';
import '../../family/application/family_providers.dart';
import '../../lock/application/lock_controller.dart';
import '../../recovery/application/recovery_hold.dart';
import '../../sync/application/recovery_providers.dart';
import '../../sync/application/replace_join_hold.dart';
import '../../sync/application/surprise_migration.dart'
    show SurpriseMigrationStatus;
import '../../sync/application/sync_controller.dart'
    show surpriseMigrationStatusProvider;
import '../../sync/presentation/who_are_you_gate.dart'
    show selfPersonRequiredProvider;
import '../application/review_providers.dart';

/// Consumes a local save's opportunity on the first return to People.
class ReviewOnPeopleReturn extends ConsumerStatefulWidget {
  const ReviewOnPeopleReturn({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<ReviewOnPeopleReturn> createState() =>
      _ReviewOnPeopleReturnState();
}

class _ReviewOnPeopleReturnState extends ConsumerState<ReviewOnPeopleReturn>
    with WidgetsBindingObserver {
  final _binding = WidgetsBinding.instance;
  late final _router = ref.read(routerProvider).routerDelegate;
  late final _opportunity = ref.read(reviewOpportunityProvider);
  late final _visibility = ref.read(reviewVisibilityProvider);
  bool _wasOnPeople = false;
  bool _waitForListDeparture = false;
  int _rootClosuresAtSave = 0;
  Route<dynamic>? _coverAtSave;
  bool _scheduled = false;
  int _peopleVisit = 0;

  @override
  void initState() {
    super.initState();
    _binding.addObserver(this);
    _opportunity.addListener(_onArmed);
    _router.addListener(_onRouteChanged);
    _visibility.addListener(_onPeopleListChanged);
    rootNavigatorObserver.addListener(_schedule);
    peopleNavigatorObserver.addListener(_schedule);
    _wasOnPeople = _isPeopleRoute();
  }

  @override
  void dispose() {
    _binding.removeObserver(this);
    _opportunity.removeListener(_onArmed);
    _router.removeListener(_onRouteChanged);
    _visibility.removeListener(_onPeopleListChanged);
    rootNavigatorObserver.removeListener(_schedule);
    peopleNavigatorObserver.removeListener(_schedule);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        _schedule();
      case AppLifecycleState.inactive:
        break;
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        _discard();
    }
  }

  void _discard() {
    _coverAtSave = null;
    _waitForListDeparture = false;
    _opportunity.discard();
  }

  void _onArmed() {
    _rootClosuresAtSave = rootNavigatorObserver.completedClosures;
    // An editor can open over the People route. Wait for it to finish closing.
    _coverAtSave =
        _isPeopleRoute() && rootNavigatorKey.currentState?.canPop() == true
        ? rootNavigatorObserver.topRoute
        : null;
    // A quick edit in the tablet detail can leave the list visible at save.
    _waitForListDeparture =
        _coverAtSave == null &&
        _isPeopleRoute() &&
        _visibility.hasCurrentPeopleList;
    _schedule();
  }

  void _onRouteChanged() {
    final onPeople = _isPeopleRoute();
    if (_wasOnPeople && !onPeople) {
      _peopleVisit++;
      _coverAtSave = null;
      _waitForListDeparture = false;
    }
    _wasOnPeople = onPeople;
    _schedule();
  }

  void _onPeopleListChanged() {
    if (!_visibility.hasCurrentPeopleList) _peopleVisit++;
    _schedule();
  }

  void _schedule() {
    if (!_opportunity.isArmed || _scheduled) return;
    _scheduled = true;
    _binding.addPostFrameCallback((_) {
      _scheduled = false;
      if (mounted) _check();
    });
    _binding.ensureVisualUpdate();
  }

  void _check() {
    final navigator = rootNavigatorKey.currentState;
    if (navigator == null || !_isPeopleRoute()) return;
    if (!_visibility.hasCurrentPeopleList) {
      _waitForListDeparture = false;
      return;
    }
    if (_isRouteClosing ||
        _binding.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    // A root overlay can close without the list losing its place in its tab.
    if (_waitForListDeparture &&
        (rootNavigatorObserver.completedClosures == _rootClosuresAtSave ||
            navigator.canPop())) {
      return;
    }
    if (_coverAtSave?.isActive == true) return;
    _coverAtSave = null;
    final listId = _opportunity.pendingFamilyId;
    if (listId == null) return;
    final canPresent = _canPresent(listId);
    // The first return spends the opportunity even if a notice blocks it.
    _opportunity.take();
    if (!canPresent) return;
    final generation = _opportunity.generation;
    final visit = _peopleVisit;
    unawaited(
      ref
          .read(reviewServiceProvider)
          .checkOpportunity(
            canPresent: () =>
                mounted &&
                generation == _opportunity.generation &&
                visit == _peopleVisit &&
                _canPresent(listId),
          ),
    );
  }

  bool _isPeopleRoute() {
    final routes = _router.currentConfiguration;
    if (routes.isEmpty) return false;
    final location = routes.last.matchedLocation;
    return location == AppRoutes.people ||
        (location.startsWith('${AppRoutes.people}/') &&
            ref.read(paneSelectionProvider).twoPanes.value &&
            ref.read(recipientsProvider).isNotEmpty);
  }

  bool get _isRouteClosing =>
      rootNavigatorObserver.isClosingRoute ||
      peopleNavigatorObserver.isClosingRoute;

  bool _canPresent(String listId) {
    if (!_visibility.canPresent ||
        _binding.lifecycleState != AppLifecycleState.resumed ||
        rootNavigatorKey.currentState?.canPop() != false ||
        _isRouteClosing ||
        ref.read(familyControllerProvider).asData?.value.listId != listId ||
        !_isPeopleRoute() ||
        !_visibility.hasCurrentPeopleList ||
        ref.read(recoveryHoldProvider).value ||
        ref.read(replaceJoinHoldProvider).value) {
      return false;
    }
    final lock = ref.read(lockControllerProvider).asData?.value;
    if (lock == null || lock.locked || lock.needsSetup) return false;

    final recovery = ref.read(recoveryStatusProvider);
    return !recovery.installationTransferred &&
        recovery.readiness != RecoveryReadiness.transferred &&
        !ref.read(selfPersonRequiredProvider) &&
        ref.read(surpriseMigrationStatusProvider) !=
            SurpriseMigrationStatus.noticeRequired &&
        !_hasVisibleNotice();
  }

  // ScaffoldMessenger has no getter for the current notice. Inspect the
  // mounted foreground subtree only when a review could be presented.
  bool _hasVisibleNotice() {
    var found = false;
    void visit(Element element) {
      if (found) return;
      final widget = element.widget;
      if (widget is Offstage && widget.offstage) return;
      if (widget is SnackBar || widget is MaterialBanner) {
        found = true;
        return;
      }
      element.visitChildElements(visit);
    }

    context.visitChildElements(visit);
    return found;
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(
      familyControllerProvider.select((state) => state.value?.listId),
      (previous, next) {
        if (previous != next) _discard();
      },
    );
    ref.listen(lockControllerProvider, (_, next) {
      final lock = next.asData?.value;
      if (lock == null || lock.locked || lock.needsSetup) {
        _discard();
      }
    });
    return widget.child;
  }
}

/// Reports when the current People pane is showing its list.
class ReviewPeopleList extends ConsumerStatefulWidget {
  const ReviewPeopleList({
    super.key,
    required this.showingList,
    required this.child,
  });

  final bool showingList;
  final Widget child;

  @override
  ConsumerState<ReviewPeopleList> createState() => _ReviewPeopleListState();
}

class _ReviewPeopleListState extends ConsumerState<ReviewPeopleList> {
  late final _visibility = ref.read(reviewVisibilityProvider);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reportVisibility();
  }

  @override
  void didUpdateWidget(ReviewPeopleList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.showingList != widget.showingList) _reportVisibility();
  }

  void _reportVisibility() {
    final isCurrent = ModalRoute.isCurrentOf(context) ?? false;
    _visibility.setPeopleListVisible(this, widget.showingList && isCurrent);
  }

  @override
  void dispose() {
    _visibility.setPeopleListVisible(this, false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
