import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/root_navigator.dart';
import '../../../core/widgets/regalos_snack_bar.dart';
import '../../../l10n/app_localizations.dart';
import '../../../core/widgets/unsaved_forms.dart';
import '../../lock/application/lock_gate_state.dart';
import '../../sync/application/recovery_providers.dart';
import '../../sync/presentation/join_invite_screen.dart';
import '../../sync/presentation/who_are_you_gate.dart';
import '../application/group_join.dart';
import '../application/groups_view_provider.dart';
import '../application/phone_groups.dart';
import 'group_flows.dart' show openGroupJoin, switchGroup;
import 'group_notice_strip.dart';
import 'groups_view_data.dart' show kMaxGroups;

/// Si la pantalla de «traspasada a otro móvil» tapa la app.
final _transferredProvider = Provider<bool>(
  (ref) => ref.watch(
    recoveryStatusProvider.select(
      (s) =>
          s.installationTransferred ||
          s.readiness == RecoveryReadiness.transferred,
    ),
  ),
);

/// Cuenta una vez lo que acaba de pasar con los grupos, en el que ha quedado
/// abierto. En uno recién creado pregunta enseguida de quién es el móvil. Lo que
/// se va solo sale abajo; lo que falta por hacer se queda en una franja propia
/// ([GroupNoticeStrip]), encima de la app.
class GroupNoticeListener extends ConsumerStatefulWidget {
  /// Crea el escuchador. [navigatorKey] es el navegador raíz.
  const GroupNoticeListener({
    super.key,
    required this.navigatorKey,
    required this.child,
  });

  /// Navegador raíz.
  final GlobalKey<NavigatorState> navigatorKey;

  /// La app.
  final Widget child;

  @override
  ConsumerState<GroupNoticeListener> createState() =>
      _GroupNoticeListenerState();
}

class _GroupNoticeListenerState extends ConsumerState<GroupNoticeListener> {
  late final _observer = ref.read(rootNavigationProvider).observer;
  bool _scheduled = false;

  /// What is still to be done, in the strip until it is done.
  GroupNotice? _waiting;

  void _done() {
    if (_waiting != null) setState(() => _waiting = null);
  }

  @override
  void initState() {
    super.initState();
    _observer.addListener(_later);
    if (ref.read(phoneGroupsProvider)?.notice != null || _hasRoom) _later();
    // Only the group that an invitation has opened asks whether it is out.
    final back = _returning();
    if (back != null && back.reconnect) {
      _later();
    } else if (back != null) {
      ref.listenManual(outOfOpenGroupProvider, (_, out) {
        if (out) _later();
      }, fireImmediately: true);
    }
  }

  /// An invitation waits for a place, and there is one: what is being removed
  /// keeps its own until it is really gone.
  bool get _hasRoom {
    final phone = ref.read(phoneGroupsProvider);
    return phone != null &&
        phone.groups.length + phone.reserved < kMaxGroups &&
        ref.read(groupJoinActionsProvider)?.waiting() != null;
  }

  GroupReturn? _returning({bool take = false}) {
    final id = ref.read(phoneGroupsProvider)?.openId;
    return id == null
        ? null
        : ref.read(groupJoinActionsProvider)?.returning(id, take: take);
  }

  @override
  void dispose() {
    _observer.removeListener(_later);
    super.dispose();
  }

  void _later() {
    if (_scheduled ||
        (ref.read(phoneGroupsProvider)?.notice == null &&
            _returning() == null &&
            !_hasRoom)) {
      return;
    }
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted) return;
      _tell();
      _comeBack();
      _goOn();
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  /// An invitation opened this group to connect it again, or this phone turns
  /// out to be out of it: it is done with that same invitation.
  void _comeBack() {
    final navigator = widget.navigatorKey.currentState;
    final back = _returning();
    if (back == null ||
        navigator == null ||
        ref.read(lockGateContentProvider) != LockGateContent.none ||
        ref.read(joinInvitePresenceProvider).isActive ||
        !(back.reconnect || ref.read(outOfOpenGroupProvider)) ||
        // Su identidad pasó a otro móvil: aquí es de solo lectura.
        ref.read(_transferredProvider)) {
      return;
    }
    _returning(take: true);
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => JoinInviteScreen(
            initialInvite: back.inviteId,
            deviceName: back.deviceName,
            reconnect: true,
          ),
        ),
      ),
    );
  }

  /// The invitation that did not fit comes back, in front of whatever screen
  /// the place was made from. What is open on top of it (a dialog, a sheet, a
  /// screen that does not let itself be closed) is answered first. It goes on
  /// by itself only if the person had already asked to join; if not, its form
  /// waits for them.
  void _goOn() {
    final navigator = widget.navigatorKey.currentState;
    if (!_hasRoom ||
        navigator == null ||
        ref.read(lockGateContentProvider) != LockGateContent.none ||
        ref.read(_transferredProvider) ||
        ref.read(rootNavigationProvider).hasPopup) {
      return;
    }
    final presence = ref.read(joinInvitePresenceProvider);
    if (presence.isHeld(navigator, _observer)) return;
    final join = ref.read(groupJoinActionsProvider)!;
    final invitation = join.waiting(take: true)!;
    if (presence.bringToFront(navigator)) {
      if (!invitation.asked) {
        presence.showForm(navigator, invitation);
        return;
      }
      unawaited(
        join.begin(
          invitation.inviteId,
          name: AppLocalizations.of(navigator.context).groupJoinDefaultName,
          deviceName: invitation.deviceName,
        ),
      );
      return;
    }
    // Its screen went with the group that was open.
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => invitation.asked
              ? JoinInviteScreen(
                  initialInvite: invitation.inviteId,
                  deviceName: invitation.deviceName,
                  asked: true,
                )
              : JoinInviteScreen(
                  initialInvite: invitation.inviteId,
                  typedName: invitation.deviceName,
                ),
        ),
      ),
    );
  }

  void _tell() {
    final notice = ref.read(phoneGroupsProvider)?.notice;
    final navigator = widget.navigatorKey.currentState;
    if (notice == null ||
        navigator == null ||
        ref.read(lockGateContentProvider) != LockGateContent.none) {
      return;
    }
    ref.read(phoneGroupsProvider.notifier).consumeNotice();
    final l10n = AppLocalizations.of(navigator.context);
    final text = switch (notice) {
      GroupAddedNotice(:final name) => l10n.groupsAddedNotice(name),
      GroupJoinedNotice(:final name) => l10n.groupJoinedNotice(name),
      GroupJoinHalfwayNotice() => l10n.groupJoinHalfwayNotice,
      GroupJoinLostNotice() => l10n.groupJoinLostNotice,
      GroupPendingNotice(:final name) => l10n.groupsPendingNotice(name),
      GroupRemovedNotice(:final name) => l10n.groupsRemovedNotice(name),
      GroupBrokenNotice(:final name) => l10n.groupsBrokenNotice(name),
    };
    if (notice is GroupAddedNotice && ref.read(selfPersonRequiredProvider)) {
      unawaited(showSelfPersonRequired(navigator));
    }
    // Lo que falta por hacer se queda; lo que ya está hecho se va solo.
    if (notice is GroupJoinHalfwayNotice ||
        notice is GroupJoinedNotice && notice.again) {
      setState(() => _waiting = notice);
      return;
    }
    // Ya ha entrado, o ya no puede: no queda ningún código que comparar.
    if (notice is GroupJoinedNotice || notice is GroupJoinLostNotice) _done();
    showRegalosSnackBar(
      navigator.context,
      SnackBar(
        content: Text(text),
        // Ya está, pero sin abrir: quien no sepa dónde buscarlo lo abre desde
        // aquí.
        action: notice is GroupJoinedNotice
            ? SnackBarAction(
                label: l10n.groupJoinNoticeOpen,
                onPressed: () async {
                  if (await _clearOfForms()) _openJoined(notice.id);
                },
              )
            : null,
        duration: notice is GroupJoinedNotice
            ? const Duration(seconds: 8)
            : const Duration(seconds: 4),
      ),
    );
  }

  void _continue() {
    final now = widget.navigatorKey.currentContext;
    if (now != null) unawaited(openGroupJoin(now));
  }

  /// Desde un aviso se puede acabar en otro grupo: con algo a medias, antes se
  /// guarda o se descarta.
  Future<bool> _clearOfForms() async {
    final context = widget.navigatorKey.currentContext;
    if (context == null) return false;
    final forms = ref.read(unsavedFormsProvider);
    if (forms.pending == null) return true;
    return await settleUnsavedForms(
          context,
          forms,
          body: AppLocalizations.of(context).groupUnsavedBody,
        ) &&
        mounted;
  }

  /// El ámbito de foco del navegador cierra el Tab sobre sí mismo y la franja
  /// queda fuera de él: mientras la hay, al acabar la pantalla sigue por ella.
  void _tabThroughStrip(bool shown) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final navigator = widget.navigatorKey.currentContext;
      if (navigator == null) return;
      FocusScope.of(
        navigator,
        createDependency: false,
      ).traversalEdgeBehavior = shown
          ? TraversalEdgeBehavior.parentScope
          : TraversalEdgeBehavior.closedLoop;
    });
  }

  /// Abre el grupo que se acaba de añadir. Si nadie le ha puesto nombre, pasa
  /// antes por donde se le pone.
  void _openJoined(String id) {
    final now = widget.navigatorKey.currentContext;
    if (now == null) return;
    if (ref.read(groupJoinActionsProvider)?.nameAgain(id) ?? false) {
      unawaited(openGroupJoin(now));
      return;
    }
    final groups = ref.read(phoneGroupsProvider)?.groups;
    if (groups?.any((g) => g.id == id) ?? false) {
      unawaited(switchGroup(now, ref, id));
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(
      phoneGroupsProvider.select((g) => g?.notice),
      (_, _) => _later(),
    );
    ref.listen(
      phoneGroupsProvider.select(
        (g) => g == null ? null : g.groups.length + g.reserved,
      ),
      (_, _) => _later(),
    );
    ref.listen(lockGateContentProvider, (_, _) => _later());
    ref.listen(groupJoinProvider.select((join) => join.phase), (_, phase) {
      // Comparado por otro camino, o ya no hay entrada.
      if (_waiting is GroupJoinHalfwayNotice &&
          phase != GroupJoinPhase.waitingCode &&
          phase != GroupJoinPhase.compare) {
        _done();
      }
    });
    ref.listen(phoneGroupsProvider, (before, after) {
      if (_waiting case GroupJoinedNotice(:final id)) {
        String? named(PhoneGroups? phone) =>
            phone?.groups.where((group) => group.id == id).firstOrNull?.name;
        final was = named(before);
        // Abierto, con otro nombre o quitado del móvil.
        if (after?.openId == id || was != null && named(after) != was) _done();
      }
    });
    // Detrás de «traspasada a otro móvil» seguir no se vería: espera también.
    ref.listen(_transferredProvider, (_, _) => _later());
    final covered = ref.watch(_transferredProvider);
    final waiting =
        !covered && ref.watch(lockGateContentProvider) == LockGateContent.none
        ? _waiting
        : null;
    final l10n = waiting == null ? null : AppLocalizations.of(context);
    _tabThroughStrip(waiting != null);
    Future<void> act(VoidCallback then) async {
      // Si se sigue editando, el aviso se queda para volver a él.
      if (!await _clearOfForms()) return;
      _done();
      then();
    }

    return GroupNoticeStrip(
      text: switch (waiting) {
        GroupJoinHalfwayNotice() => l10n!.groupJoinHalfwayNotice,
        GroupJoinedNotice(:final name) => l10n!.groupJoinedNotice(name),
        _ => null,
      },
      actionLabel: switch (waiting) {
        GroupJoinHalfwayNotice() => l10n!.groupJoinContinue,
        GroupJoinedNotice() => l10n!.groupJoinNoticeOpen,
        _ => null,
      },
      onAction: switch (waiting) {
        GroupJoinHalfwayNotice() => () => act(_continue),
        GroupJoinedNotice(:final id) => () => act(() => _openJoined(id)),
        _ => null,
      },
      child: widget.child,
    );
  }
}
