import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/layout/content_width.dart';
import '../core/layout/window_class.dart';
import '../core/motion/stagger.dart';
import '../core/theme/regalos_tokens.dart';
import '../core/widgets/danger_button.dart';
import '../core/widgets/settings_icons.dart';
import '../features/groups/application/phone_groups.dart';
import '../features/recovery/presentation/recovery_parts.dart';
import '../features/settings/application/erase_all.dart' show EraseAllResult;
import '../features/settings/presentation/erase_all_dialog.dart';
import '../l10n/app_localizations.dart';
import 'phone.dart';
import 'phone_state.dart';

/// What the phone shows when it cannot open its family. It says that nothing
/// was deleted and offers what can be done; none of it deletes anything but
/// «Erase everything», with its own warnings.
class PhoneRepairScreen extends StatefulWidget {
  const PhoneRepairScreen({
    super.key,
    required this.phone,
    required this.repair,
  });

  final PhoneController phone;
  final PhoneRepair repair;

  @override
  State<PhoneRepairScreen> createState() => _PhoneRepairScreenState();
}

/// Its own navigator, for the dialogs: there is no family to provide one.
class _PhoneRepairScreenState extends State<PhoneRepairScreen>
    with WidgetsBindingObserver {
  final _navigator = GlobalKey<NavigatorState>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// «Back» closes a dialog before leaving the app.
  @override
  Future<bool> didPopRoute() async =>
      await _navigator.currentState?.maybePop() ?? false;

  @override
  Widget build(BuildContext context) => Navigator(
    key: _navigator,
    onGenerateRoute: (_) => MaterialPageRoute<void>(
      builder: (_) => _RepairPage(phone: widget.phone, repair: widget.repair),
    ),
  );
}

class _RepairPage extends ConsumerStatefulWidget {
  const _RepairPage({required this.phone, required this.repair});

  final PhoneController phone;
  final PhoneRepair repair;

  @override
  ConsumerState<_RepairPage> createState() => _RepairPageState();
}

class _RepairPageState extends ConsumerState<_RepairPage> {
  bool _busy = false;
  bool _failed = false;

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await action();
    } on Object {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final phone = widget.phone;
    final recovery = widget.repair == PhoneRepair.recovery;
    final rebuild = widget.repair == PhoneRepair.familyIndex;
    // Only what the index says, if it can be read.
    final groups = ref.watch(phoneGroupsProvider);
    final name = groups?.groups
        .where((group) => group.id == groups.openId)
        .firstOrNull
        ?.name;
    final others = [
      for (final group in groups?.groups ?? const <PhoneGroup>[])
        if (group.id != groups?.openId && !group.leaving) group,
    ];
    return Scaffold(
      body: SafeArea(
        child: StaggerScope(
          maxItems: 3,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
            children: [
              ContentWidth(
                maxWidth: RegalosLayout.onboardingColumn,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    StaggerItem(
                      index: 0,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: RecoveryBadge(
                          icon: SettingsIcons.refresh,
                          size: 56,
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    StaggerItem(
                      index: 1,
                      child: Semantics(
                        liveRegion: true,
                        child: RecoveryHeading(
                          title: recovery
                              ? l10n.repairRecoveryTitle
                              : others.isNotEmpty &&
                                    name != null &&
                                    name.isNotEmpty
                              ? l10n.repairGroupTitle(name)
                              : l10n.repairTitle,
                          body: recovery
                              ? l10n.repairRecoveryBody
                              : l10n.repairBody,
                        ),
                      ),
                    ),
                    const SizedBox(height: 24),
                    StaggerItem(
                      index: 2,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          FilledButton(
                            onPressed: _busy
                                ? null
                                : () => _run(
                                    recovery
                                        ? phone.startRecoveryAgain
                                        : rebuild
                                        ? phone.rebuildIndex
                                        : phone.retry,
                                  ),
                            child: Text(
                              recovery
                                  ? l10n.repairStartAgain
                                  : rebuild
                                  ? l10n.repairRebuild
                                  : l10n.lockRetry,
                            ),
                          ),
                          if (recovery || rebuild) ...[
                            const SizedBox(height: 12),
                            OutlinedButton(
                              onPressed: _busy ? null : () => _run(phone.retry),
                              child: Text(l10n.lockRetry),
                            ),
                          ],
                          if (_failed) ...[
                            const SizedBox(height: 16),
                            Semantics(
                              liveRegion: true,
                              child: Text(
                                l10n.repairRebuildFailed,
                                style: t.styles.body,
                              ),
                            ),
                          ],
                          if (others.isNotEmpty) ...[
                            const SizedBox(height: 24),
                            Text(
                              l10n.repairOtherGroups,
                              style: t.styles.body.copyWith(
                                color: t.textSecondary,
                              ),
                            ),
                            for (final group in others) ...[
                              const SizedBox(height: 12),
                              OutlinedButton(
                                onPressed: _busy
                                    ? null
                                    : () =>
                                          _run(() => phone.openOther(group.id)),
                                child: Text(
                                  l10n.groupsOpenNamed(
                                    group.name.isEmpty
                                        ? l10n.groupsUnnamed
                                        : group.name,
                                  ),
                                  textAlign: TextAlign.center,
                                ),
                              ),
                            ],
                          ],
                          if (!recovery) ...[
                            const SizedBox(height: 24),
                            Text(
                              l10n.repairOtherPhone,
                              style: t.styles.body.copyWith(
                                color: t.textSecondary,
                              ),
                            ),
                          ],
                          const SizedBox(height: 24),
                          DangerButton(
                            label: l10n.eraseAllTitle,
                            onPressed: () {
                              if (_busy) return;
                              unawaited(
                                runEraseAllHere(
                                  context,
                                  ref,
                                  lockIsBack: phone.lockIsBack,
                                  erase: () async {
                                    EraseAllResult? result;
                                    await _run(() async {
                                      result = await phone.eraseAll();
                                    });
                                    return result;
                                  },
                                  shownNavigator: phone.shownNavigator,
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
