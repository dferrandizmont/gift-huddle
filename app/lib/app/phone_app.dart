import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/theme/app_theme.dart';
import '../core/theme/regalos_motion.dart';
import '../core/widgets/focus_ring.dart';
import '../features/family/application/family_controller.dart';
import '../features/groups/presentation/group_switching_view.dart';
import '../features/lock/application/lock_gate_state.dart';
import '../features/lock/presentation/lock_gate.dart';
import '../features/settings/application/appearance_provider.dart';
import '../features/settings/application/locale_provider.dart';
import '../features/settings/presentation/erase_all_dialog.dart';
import '../l10n/app_localizations.dart';
import 'app.dart';
import 'phone.dart';
import 'phone_repair_screen.dart';
import 'phone_state.dart';

/// The app on the phone (ADR 0012): what belongs to the installation, the lock
/// above all, around the family that is open or the repair.
///
/// The family is mounted as soon as there is a container, covered: when the
/// lock goes away the list is already painted.
class PhoneApp extends StatelessWidget {
  const PhoneApp({super.key, required this.phone});

  final PhoneController phone;

  @override
  Widget build(BuildContext context) =>
      phone.installation.scope(child: _PhoneShell(phone: phone));
}

class _PhoneShell extends ConsumerWidget {
  const _PhoneShell({required this.phone});

  final PhoneController phone;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appearance = ref.watch(appearanceProvider);
    final palette = appearance.accent.palette;
    final reduce = MediaQueryData.fromView(View.of(context)).disableAnimations;
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      onGenerateTitle: (context) => AppLocalizations.of(context).appTitle,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      locale: ref.watch(localeProvider),
      theme: buildTheme(palette, Brightness.light),
      darkTheme: buildTheme(palette, Brightness.dark),
      themeMode: appearance.themeMode,
      themeAnimationStyle: reduce
          ? const AnimationStyle(
              duration: RegalosMotion.fade,
              curve: Curves.linear,
            )
          : AnimationStyle(
              duration: RegalosSprings.softDuration,
              curve: RegalosCurves.theme,
            ),
      // No navigator here: the family has its own, and so has the repair.
      builder: (context, _) => FocusRingOverlay(
        child: LockGate(child: _PhoneContent(phone: phone)),
      ),
    );
  }
}

class _PhoneContent extends ConsumerStatefulWidget {
  const _PhoneContent({required this.phone});

  final PhoneController phone;

  @override
  ConsumerState<_PhoneContent> createState() => _PhoneContentState();
}

class _PhoneContentState extends ConsumerState<_PhoneContent>
    with WidgetsBindingObserver {
  // Registered before the router of any family: «back» asks here first.
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.phone.eraseNotice.addListener(_sayErased);
    _sayErased();
  }

  @override
  void dispose() {
    widget.phone.eraseNotice.removeListener(_sayErased);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// An erase cut short has just finished: what it leaves to be said goes over
  /// the first use.
  void _sayErased() {
    final notice = widget.phone.takeEraseNotice();
    if (notice == null) return;
    final phone = widget.phone;
    unawaited(
      sayEraseNotice(
        notice,
        shownNavigator: phone.shownNavigator,
        ready: () async =>
            await phone.families.current?.read(familyControllerProvider.future),
      ),
    );
  }

  /// While the group is changing, «back» does nothing.
  @override
  Future<bool> didPopRoute() async => ref.read(phoneSwitchProvider) != null;

  @override
  Widget build(BuildContext context) {
    final phone = widget.phone;
    final (:family, :repair) = ref.watch(
      phoneStateProvider.select((s) => (family: s.family, repair: s.repair)),
    );
    if (repair != null) {
      // Not even built behind the lock: it could tell what is wrong inside.
      final open = ref.watch(
        lockGateContentProvider.select((c) => c == LockGateContent.none),
      );
      return open
          ? PhoneRepairScreen(
              key: ValueKey(repair),
              phone: phone,
              repair: repair,
            )
          : const SizedBox.shrink();
    }
    if (family == null) return const SizedBox.shrink();
    final switching = ref.watch(phoneSwitchProvider);
    // The structure is always the same: starting or ending a change must not
    // build the family again.
    return Stack(
      fit: StackFit.expand,
      children: [
        ExcludeFocus(
          excluding: switching != null,
          child: AbsorbPointer(
            absorbing: switching != null,
            child: UncontrolledProviderScope(
              key: ObjectKey(family),
              container: family,
              child: const RegalosApp(insidePhone: true),
            ),
          ),
        ),
        // Normally the other list simply takes the place of this one.
        AnimatedSwitcher(
          duration: RegalosMotion.fade,
          layoutBuilder: (current, previous) =>
              Stack(fit: StackFit.expand, children: [...previous, ?current]),
          child: switching != null && switching.shown
              ? GroupSwitchingView(
                  name: switching.name.isEmpty
                      ? AppLocalizations.of(context).groupsUnnamed
                      : switching.name,
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }
}
