import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/device/device_name.dart';
import '../../../core/motion/haptics.dart';
import '../../../core/motion/success_mark.dart';
import '../../../core/theme/theme.dart';
import '../../../core/widgets/regalos_snack_bar.dart';
import '../../../core/widgets/sheet_parts.dart';
import '../../../core/widgets/soft_note.dart';
import '../../../core/widgets/stroke_icon.dart';
import '../../../core/widgets/tabler_icons.dart';
import '../../../l10n/app_localizations.dart';
import '../../sharing/presentation/connection_help.dart';
import '../../sync/presentation/code_card.dart';
import '../../sync/presentation/join_invite_screen.dart';
import '../application/group_join.dart';
import '../application/groups_view_provider.dart';
import '../application/phone_groups.dart';
import 'group_flows.dart';
import 'group_name_sheet.dart';
import 'group_plate.dart';
import 'group_widgets.dart';
import 'groups_view_data.dart';

/// Unirse a otro grupo sin tocar los que hay (ADR 0012, fase E): enseña dónde
/// está la entrada ([groupJoinProvider]) y manda lo que se decide a
/// [GroupJoinActions]. Cerrarla no corta lo que ya se ha pedido.
///
/// Cada estado dice lo mismo en el mismo orden: en qué punto está (el título),
/// qué hay que hacer ahora y, mientras está a medias, que lo que ya se tiene no
/// cambia. Los estados están en la guía de diseño de los grupos,
/// «Unirse».
class GroupJoinView extends ConsumerStatefulWidget {
  /// Crea la vista.
  const GroupJoinView({
    super.key,
    required this.inviteId,
    required this.deviceName,
    required this.onExit,
    this.resuming = false,
    this.asksName = false,
  });

  /// Nadie ha escrito aún el nombre de este móvil: si no hay sitio, se pide con
  /// el límite, que la entrada seguirá sola.
  final bool asksName;

  /// La invitación que se quiere abrir, si hay una.
  final String? inviteId;

  /// Se vuelve a la entrada que quedó a medias. [inviteId], si es otra, no se
  /// pide: solo se dice que hay que terminar antes la primera.
  final bool resuming;

  /// El nombre de este móvil, escrito para ese grupo.
  final String deviceName;

  /// Volver a empezar.
  final VoidCallback onExit;

  @override
  ConsumerState<GroupJoinView> createState() => _GroupJoinViewState();
}

class _GroupJoinViewState extends ConsumerState<GroupJoinView> {
  late final GroupJoinActions _join = ref.read(groupJoinActionsProvider)!;
  bool _watching = false;
  int _attempt = 0;
  final _deviceName = TextEditingController();

  /// Antes de pedir esta invitación, lo que haya en [groupJoinProvider] es de
  /// un intento anterior: no se pinta.
  late bool _asking = !widget.resuming && widget.inviteId != null;

  @override
  void initState() {
    super.initState();
    // El estado no se toca mientras se construye el árbol.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _watching = true;
      _join.watch();
      final invite = widget.inviteId;
      if (invite == null) return;
      if (widget.resuming && !ref.read(groupJoinProvider).halfway) return;
      unawaited(
        _join.begin(
          invite,
          name: AppLocalizations.of(context).groupJoinDefaultName,
          deviceName: widget.deviceName,
          asked: !widget.asksName,
        ).then((_) {
          // There was room after all: back to the form, that asks.
          if (mounted &&
              widget.asksName &&
              ref.read(groupJoinProvider).phase == GroupJoinPhase.idle) {
            widget.onExit();
          }
        }),
      );
      setState(() => _asking = false);
    });
  }

  @override
  void dispose() {
    _deviceName.dispose();
    final join = _join;
    if (_watching) scheduleMicrotask(join.unwatch);
    super.dispose();
  }

  Future<void> _cancel() => _join.cancel();

  /// Antes de haber pedido nada no hay nada que contar: se vuelve al
  /// formulario.
  Future<void> _cancelOpening() async {
    await _join.cancel();
    if (mounted) widget.onExit();
  }

  Future<void> _open(GroupNames names) async {
    final l10n = AppLocalizations.of(context);
    final result = await _join.open(
      name: names.newName,
      currentName: names.currentName,
    );
    // Si sale bien, esta pantalla se va con el grupo que se deja.
    if (result == GroupResult.done || !mounted) return;
    setState(() => _attempt++);
    showRegalosSnackBar(
      context,
      SnackBar(
        content: Text(
          result == GroupResult.nameTaken
              ? l10n.groupsNameTaken
              : l10n.groupsActionFailed,
        ),
      ),
    );
  }

  /// La invitación es de un grupo que ya está aquí. Si al abrirlo resulta que
  /// este móvil está fuera de él, o con [reconnect], esa misma invitación sirve
  /// para volver.
  Future<void> _openKnown(String id, {bool reconnect = false}) async {
    final navigator = Navigator.of(context, rootNavigator: true);
    final router = GoRouter.maybeOf(context);
    if (ref.read(phoneGroupsProvider)?.openId != id) {
      if (widget.inviteId case final invite?) {
        _join.returnTo(
          id,
          invite,
          deviceName: widget.deviceName,
          reconnect: reconnect,
        );
      }
      await switchGroup(context, ref, id);
      return;
    }
    navigator.popUntil((route) => route.isFirst);
    router?.go('/people');
  }

  void _reconnect() => unawaited(
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => JoinInviteScreen(
          initialInvite: widget.inviteId,
          deviceName: widget.deviceName,
          reconnect: true,
        ),
      ),
    ),
  );

  /// El paso nuevo se lee desde arriba: si el anterior se había desplazado, se
  /// vuelve.
  void _toTop() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final position = Scrollable.maybeOf(context)?.position;
      if (position == null || position.pixels <= 0) return;
      if (RegalosMotion.of(context).reduce) {
        position.jumpTo(0);
      } else {
        unawaited(
          position.animateTo(
            0,
            duration: RegalosCurves.foldDuration,
            curve: RegalosCurves.fold,
          ),
        );
      }
    });
  }

  /// Los pasos que entran como uno nuevo: confirmar el código no lo es, las
  /// cifras no se mueven.
  static GroupJoinPhase _stepOf(GroupJoinPhase phase) => switch (phase) {
    GroupJoinPhase.waitingApproval => GroupJoinPhase.compare,
    GroupJoinPhase.idle => GroupJoinPhase.opening,
    final other => other,
  };

  Widget _known(AppLocalizations l10n, GroupJoinState state) {
    final id = state.groupId!;
    final isOpen = ref.watch(
      phoneGroupsProvider.select((g) => g?.openId == id),
    );
    // Volver a él es en su sitio: si no está abierto, primero se abre.
    final way = ref.watch(knownGroupWayProvider);
    void reconnect() =>
        isOpen ? _reconnect() : unawaited(_openKnown(id, reconnect: true));
    final name = state.name.isEmpty ? l10n.groupsUnnamed : state.name;
    final disconnected = ref.watch(knownGroupDisconnectedProvider);
    return _Stage(
      mark: GroupMark(name, big: true),
      title: name,
      body: switch (way) {
        KnownGroupWay.reconnect when disconnected =>
          l10n.groupJoinKnownDisconnected,
        KnownGroupWay.reconnect =>
          '${l10n.groupJoinKnown} ${l10n.groupJoinKnownOut}',
        KnownGroupWay.either when state.copy == InvitedCopy.other =>
          '${l10n.groupJoinKnown} ${l10n.groupJoinKnownOtherCopy}',
        _ => l10n.groupJoinKnown,
      },
      children: [
        if (state.leftoverDevice) _leftover(l10n),
        const SizedBox(height: 20),
        if (way == KnownGroupWay.reconnect)
          _Primary(label: l10n.groupReconnectTitle, onPressed: reconnect)
        else
          _Primary(
            label: l10n.groupsOpenNamed(name),
            onPressed: () => unawaited(_openKnown(id)),
          ),
        if (way == KnownGroupWay.either) ...[
          const SizedBox(height: 8),
          _Secondary(label: l10n.groupReconnectTitle, onPressed: reconnect),
        ],
      ],
    );
  }

  /// Ya está en el móvil: se celebra y se le pone nombre, y al que ya había si
  /// era el único.
  Widget _naming(AppLocalizations l10n, GroupJoinState state) {
    final data = ref.watch(groupsViewProvider);
    if (data == null) return const _Spinner();
    final t = RegalosTokens.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Center(child: SuccessMark(size: 56)),
        const SizedBox(height: 14),
        Semantics(
          header: true,
          liveRegion: true,
          child: Text(
            l10n.groupsJoinedTitle,
            style: t.styles.screenTitleSmall,
            textAlign: TextAlign.center,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          l10n.groupsJoinedHint,
          style: t.styles.body,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 20),
        GroupNamingForm(
          key: ValueKey<int>(_attempt),
          mode: GroupNamingMode.joined,
          embedded: true,
          data: GroupsViewData(
            openId: data.openId,
            reservedSlots: data.reservedSlots,
            groups: [
              for (final group in data.groups)
                if (group.id != state.groupId) group,
            ],
          ),
          onSubmit: (names) => unawaited(_open(names)),
        ),
      ],
    );
  }

  /// El otro móvil llegó a dar acceso: puede enseñar este como conectado, y se
  /// dice dónde quitarlo.
  Widget _leftover(AppLocalizations l10n) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: WarningBox(l10n.groupJoinLeftover(l10n.settingsShare)),
  );

  /// No se ha entrado: por qué, cómo seguir y que lo de siempre está igual.
  Widget _ended(
    AppLocalizations l10n,
    GroupJoinState state, {
    required String title,
    required String body,
    String? action,
    VoidCallback? onAction,
    bool offline = false,
    Widget? field,
  }) {
    final t = RegalosTokens.of(context);
    final count = ref.watch(
      phoneGroupsProvider.select((g) => g?.groups.length ?? 1),
    );
    return _Stage(
      mark: const _AlertMark(),
      title: title,
      body: body,
      children: [
        if (state.leftoverDevice) _leftover(l10n),
        if (field != null) ...[const SizedBox(height: 16), field],
        const SizedBox(height: 20),
        _Primary(
          label: action ?? l10n.joinInviteRestart,
          onPressed: onAction ?? widget.onExit,
        ),
        if (offline) ...[
          const SizedBox(height: 8),
          const ConnectionHelpButton(),
        ],
        const SizedBox(height: 16),
        Text(
          l10n.groupJoinUntouched(count),
          style: t.styles.meta.copyWith(color: t.textSecondary),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final live = ref.watch(groupJoinProvider);
    final state = _asking ? const GroupJoinState(GroupJoinPhase.opening) : live;
    ref.listen(groupJoinProvider.select((s) => _stepOf(s.phase)), (_, next) {
      _toTop();
      if (next == GroupJoinPhase.done) {
        context.haptics.success(after: context.hapticSeal);
      }
    });
    final shared = watchSharedGroupName(context, ref);
    // Read while the invitation is, so that what is offered for a group that is
    // already here does not change under the finger.
    ref.listen(openCopySharedProvider, (_, _) {});
    final body = switch (state.phase) {
      GroupJoinPhase.idle || GroupJoinPhase.opening => _Stage(
        title: l10n.groupJoinReading,
        children: [
          const _Spinner(),
          TextButton(onPressed: _cancelOpening, child: Text(l10n.actionCancel)),
        ],
      ),
      GroupJoinPhase.waitingCode => _Stage(
        title: l10n.groupJoinWaitingTitle,
        body: l10n.pairingV2GuestWaitingCode,
        children: [
          const SizedBox(height: 8),
          Text(l10n.groupJoinKeepOpen, style: t.styles.body),
          const SizedBox(height: 16),
          SoftNote(icon: AppIcons.people, text: l10n.pairingV2GuestAssigned),
          const _Spinner(),
          TextButton(onPressed: _cancel, child: Text(l10n.actionCancel)),
        ],
      ),
      GroupJoinPhase.compare || GroupJoinPhase.waitingApproval => _Compare(
        code: state.code ?? '',
        waiting: state.phase == GroupJoinPhase.waitingApproval,
        onMatch: _join.confirmCode,
        onNoMatch: _cancel,
      ),
      GroupJoinPhase.installing => _Stage(
        title: l10n.groupJoinInstallingTitle,
        body: l10n.groupJoinInstallingBody,
        children: const [_Spinner()],
      ),
      GroupJoinPhase.done => _naming(l10n, state),
      GroupJoinPhase.known => _known(l10n, state),
      GroupJoinPhase.full => _ended(
        l10n,
        state,
        title: l10n.groupsLimitTitle(kMaxGroups),
        body: l10n.groupsLimitHint(kMaxGroups),
        action: l10n.groupsManage,
        field: widget.asksName
            // Se guarda según se escribe: el sitio se puede hacer desde
            // cualquier parte, no solo desde el botón de abajo.
            ? DeviceNameField(
                controller: _deviceName,
                onChanged: (typed) =>
                    _join.nameWaiting(deviceNameToSend(ref, typed)),
              )
            : null,
        // Al quedar sitio la trae delante `GroupNoticeListener`.
        onAction: () {
          if (widget.asksName) {
            _join.nameWaiting(deviceNameToSend(ref, _deviceName.text));
          }
          unawaited(openGroupsManage(context));
        },
      ),
      GroupJoinPhase.blocked => _ended(
        l10n,
        state,
        title: l10n.groupsAddBlockedTitle,
        body: groupBlockedText(l10n, state.blocked),
      ),
      GroupJoinPhase.cancelled => _ended(
        l10n,
        state,
        title: l10n.groupJoinCancelledTitle,
        body: l10n.pairingV2GuestCancelled,
      ),
      GroupJoinPhase.gone => _ended(
        l10n,
        state,
        title: l10n.groupJoinGoneTitle,
        body: l10n.groupJoinGoneBody,
      ),
      GroupJoinPhase.failed when state.versionMismatch => _ended(
        l10n,
        state,
        title: l10n.groupJoinUpdateTitle,
        body: l10n.pairingV2VersionMismatch,
      ),
      GroupJoinPhase.failed when state.notReady => _ended(
        l10n,
        state,
        title: l10n.groupJoinOfflineTitle,
        body: l10n.joinInviteNetwork,
        offline: true,
      ),
      GroupJoinPhase.failed => _ended(
        l10n,
        state,
        title: l10n.groupJoinFailedTitle,
        body: l10n.joinInviteUnknown,
      ),
    };
    final underway =
        state.halfway ||
        state.phase == GroupJoinPhase.opening ||
        state.phase == GroupJoinPhase.idle;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Note(
          show: state.otherInvitation && state.halfway,
          text: l10n.groupJoinOneAtATime,
        ),
        _Note(
          show: state.notReady && state.halfway,
          text: l10n.groupJoinRetrying,
        ),
        SheetSteps(step: _stepOf(state.phase), child: body),
        if (underway) ...[
          const SizedBox(height: 16),
          Text(
            shared == null
                ? l10n.groupJoinInvitedBody
                : l10n.groupJoinAddedBeside(shared),
            style: t.styles.meta.copyWith(color: t.textSecondary),
            textAlign: TextAlign.center,
          ),
        ],
      ],
    );
  }
}

/// Lo que ya hay en el móvil y lo que llega, uno debajo del otro: que el grupo
/// de la invitación se añade y los demás se quedan como están, a la vista antes
/// de pedir nada.
class GroupsBesideCard extends ConsumerWidget {
  /// Crea la tarjeta.
  const GroupsBesideCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final data = watchGroups(context, ref);
    if (data == null) return const SizedBox.shrink();
    Widget row(Widget mark, String name, String status) => MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            mark,
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    name,
                    style: t.styles.rowTitle.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    status,
                    style: t.styles.meta.copyWith(color: t.textSecondary),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    Widget tile(StrokeIconBuilder icon, Color background, Color ink) =>
        Container(
          width: 40,
          height: 40,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: background,
            borderRadius: RegalosShape.chip,
          ),
          child: StrokeIcon(icon, color: ink, strokeWidth: 1.9),
        );
    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: t.separator),
        borderRadius: RegalosShape.card,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Con uno solo, su nombre no se ha visto nunca: es «el que ya
          // tienes».
          if (!data.hasSeveral)
            row(
              tile(AppIcons.people, t.soft, t.textOnSoft),
              l10n.groupsCurrentNameField,
              l10n.groupJoinNoChange,
            )
          else
            for (final group in data.groups)
              row(
                GroupMark(group.name, big: true),
                group.name,
                l10n.groupJoinNoChange,
              ),
          Divider(height: 1, thickness: 1, color: t.separator),
          row(
            tile(AppIcons.plus, t.fill, t.onFill),
            l10n.groupJoinDefaultName,
            l10n.groupJoinAdded,
          ),
        ],
      ),
    );
  }
}

/// Un paso de la entrada: la marca, en qué punto está, qué hay que hacer y lo
/// demás.
class _Stage extends StatelessWidget {
  const _Stage({
    required this.title,
    this.mark,
    this.body,
    this.children = const <Widget>[],
  });

  final Widget? mark;
  final String title;
  final String? body;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (mark != null) ...[
          Align(alignment: AlignmentDirectional.centerStart, child: mark),
          const SizedBox(height: 14),
        ],
        Semantics(
          header: true,
          liveRegion: true,
          child: Text(title, style: t.styles.screenTitleSmall),
        ),
        if (body != null) ...[
          const SizedBox(height: 8),
          Text(body!, style: t.styles.body),
        ],
        ...children,
      ],
    );
  }
}

/// Las seis cifras, lo más grande de la pantalla, y si coinciden. Con
/// [waiting] ya se ha dicho que sí: las cifras se quedan y cambia lo de
/// alrededor.
class _Compare extends StatelessWidget {
  const _Compare({
    required this.code,
    required this.waiting,
    required this.onMatch,
    required this.onNoMatch,
  });

  final String code;
  final bool waiting;
  final VoidCallback onMatch;
  final VoidCallback onNoMatch;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final actions = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (waiting) ...[
          const _Spinner(height: 16),
          Semantics(
            liveRegion: true,
            child: Text(
              l10n.pairingV2GuestWaitingApproval,
              style: t.styles.body,
              textAlign: TextAlign.center,
            ),
          ),
          const SizedBox(height: 8),
          TextButton(onPressed: onNoMatch, child: Text(l10n.actionCancel)),
        ] else ...[
          _Primary(label: l10n.pairingV2Match, onPressed: onMatch),
          const SizedBox(height: 8),
          _Secondary(label: l10n.pairingV2NoMatch, onPressed: onNoMatch),
        ],
      ],
    );
    return _Stage(
      title: waiting ? l10n.groupJoinApprovalTitle : l10n.pairingV2CompareTitle,
      children: [
        if (!waiting) ...[
          const SizedBox(height: 8),
          Text(l10n.pairingV2GuestCompareBody, style: t.styles.body),
        ],
        const SizedBox(height: 16),
        VerificationCodeCard(
          label: l10n.inviteCodeLabel,
          code: code,
          confirmed: waiting,
          size: CountdownSize.large,
        ),
        const SizedBox(height: 20),
        // Sin «Reducir movimiento», lo de debajo cambia de alto sin saltos.
        if (RegalosMotion.of(context).reduce)
          actions
        else
          AnimatedSize(
            duration: RegalosCurves.foldDuration,
            curve: RegalosCurves.fold,
            alignment: Alignment.topCenter,
            child: actions,
          ),
      ],
    );
  }
}

class _Primary extends StatelessWidget {
  const _Primary({required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => FilledButton(
    onPressed: onPressed,
    child: Text(label, textAlign: TextAlign.center),
  );
}

/// La otra salida, debajo de [_Primary].
class _Secondary extends StatelessWidget {
  const _Secondary({required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(44, 48),
        foregroundColor: t.text,
        side: BorderSide(color: t.controlBorder),
        shape: const RoundedRectangleBorder(borderRadius: RegalosShape.button),
      ),
      child: Text(label, textAlign: TextAlign.center),
    );
  }
}

/// Algo ha ido mal o no se puede: el triángulo en su cuadro.
class _AlertMark extends StatelessWidget {
  const _AlertMark();

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    return Container(
      width: 48,
      height: 48,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: t.soft, borderRadius: RegalosShape.card),
      child: StrokeIcon(
        tablerAlertTriangle,
        size: 24,
        color: t.textOnSoft,
        strokeWidth: 1.9,
      ),
    );
  }
}

class _Spinner extends StatelessWidget {
  const _Spinner({this.height = 28});

  final double height;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.symmetric(vertical: height),
    child: const Center(child: CircularProgressIndicator(strokeWidth: 2.4)),
  );
}

/// Un aviso sobre el paso, que entra y sale estirando el hueco.
class _Note extends StatelessWidget {
  const _Note({required this.show, required this.text});

  final bool show;
  final String text;

  @override
  Widget build(BuildContext context) {
    final child = show
        ? Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Semantics(liveRegion: true, child: WarningBox(text)),
          )
        : const SizedBox(width: double.infinity);
    if (RegalosMotion.of(context).reduce) return child;
    return AnimatedSize(
      duration: RegalosCurves.foldDuration,
      curve: RegalosCurves.fold,
      alignment: Alignment.topCenter,
      child: child,
    );
  }
}
