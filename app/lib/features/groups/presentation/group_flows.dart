/// Lo que pasa al tocar algo de los grupos: une las pantallas aprobadas con
/// lo que sabe hacer el móvil ([GroupActions]).
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/layout/pane_scope.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/close_route.dart';
import '../../../core/widgets/confirm_dialog.dart';
import '../../../core/widgets/regalos_snack_bar.dart';
import '../../../l10n/app_localizations.dart';
import '../../family/application/self_recipient_provider.dart';
import '../../family/data/family_index.dart' show FamilyRemoteExit;
import '../../family/data/family_index_migration.dart'
    show FamilyIndexPublication;
import '../../family/data/family_removal.dart' show FamilyExitUnconfirmed;
import '../../settings/presentation/verify_owner.dart';
import '../../sharing/presentation/sync_stop_text.dart';
import '../../sync/application/family_device_rows.dart';
import '../../sync/application/family_devices.dart';
import '../../sync/application/recovery_providers.dart';
import '../../sync/application/sync_controller.dart';
import '../../sync/domain/sync_status.dart';
import '../../sync/presentation/join_invite_screen.dart';
import '../application/group_join.dart';
import '../application/groups_view_provider.dart';
import '../application/phone_groups.dart';
import 'group_add_sheet.dart';
import 'group_broken_screen.dart';
import 'group_import_sheet.dart';
import 'group_manage_screens.dart';
import 'group_name_sheet.dart';
import 'group_remove_dialogs.dart';
import 'group_selector.dart';
import 'group_widgets.dart';
import 'groups_view_data.dart';

/// Los grupos con un nombre siempre: el que aún no tiene lo dice.
GroupsViewData namedGroups(AppLocalizations l10n, GroupsViewData data) {
  if (!data.hasSeveral || data.groups.every((g) => g.name.isNotEmpty)) {
    return data;
  }
  return GroupsViewData(
    openId: data.openId,
    reservedSlots: data.reservedSlots,
    groups: [
      for (final g in data.groups)
        g.name.isNotEmpty
            ? g
            : GroupSummary(
                id: g.id,
                name: l10n.groupsUnnamed,
                sync: g.sync,
                recovery: g.recovery,
                otherDevices: g.otherDevices,
                otherPhones: g.otherPhones,
              ),
    ],
  );
}

/// Los grupos para pintar, o `null` si no hay móvil o grupo.
GroupsViewData? watchGroups(BuildContext context, WidgetRef ref) {
  final data = ref.watch(groupsViewProvider);
  return data == null ? null : namedGroups(AppLocalizations.of(context), data);
}

GroupsViewData? _read(BuildContext context, WidgetRef ref) {
  final data = ref.read(groupsViewProvider);
  return data == null ? null : namedGroups(AppLocalizations.of(context), data);
}

void _say(BuildContext context, String text) =>
    showRegalosSnackBar(context, SnackBar(content: Text(text)));

/// Lo elegido en el selector.
Future<void> runGroupChoice(
  BuildContext context,
  WidgetRef ref,
  GroupSelectorChoice choice,
) async {
  switch (choice) {
    case SwitchGroupChoice(:final id):
      final group = _read(context, ref)?.groups.where((g) => g.id == id);
      // De uno que no se abre se enseña qué se puede hacer.
      if (group?.firstOrNull?.sync == GroupSyncState.cannotOpen) {
        await openGroupBroken(context, id);
      } else {
        await switchGroup(context, ref, id);
      }
    case CreateGroupChoice():
      await createGroup(context, ref);
    case JoinGroupChoice():
      await joinGroup(context, ref);
    case ManageGroupsChoice():
      await openGroupsManage(context);
  }
}

/// Cambia de grupo. Si sale bien esta pantalla ya no existe.
Future<void> switchGroup(BuildContext context, WidgetRef ref, String id) async {
  final l10n = AppLocalizations.of(context);
  final result = await ref.read(groupActionsProvider)?.switchTo(id);
  // De un grupo que no se abre avisa el propio móvil.
  if (result == GroupResult.failed && context.mounted) {
    _say(context, l10n.groupsActionFailed);
  }
}

/// Abre la pantalla de un grupo que no se abre, por encima de las pestañas.
Future<void> openGroupBroken(BuildContext context, String id) => Navigator.of(
  context,
  rootNavigator: true,
).push(MaterialPageRoute<void>(builder: (_) => GroupBrokenPage(id: id)));

/// Vuelve a probar un grupo que no se abre, leyéndolo todo de nuevo y, antes,
/// buscando otra vez los grupos guardados. No borra nada.
Future<void> _searchAgain(
  BuildContext context,
  WidgetRef ref,
  String id,
) async {
  final l10n = AppLocalizations.of(context);
  final result = await ref.read(groupActionsProvider)?.check(id, search: true);
  if (!context.mounted) return;
  _say(context, switch (result) {
    GroupResult.done => l10n.groupsSearched,
    GroupResult.broken => l10n.groupsStillBroken,
    _ => l10n.groupsActionFailed,
  });
  if (result == GroupResult.done) Navigator.of(context).pop();
}

/// «Añadir otro grupo»: crear uno vacío o unirse a uno. Si no caben más, lo
/// dice.
Future<void> addGroup(BuildContext context, WidgetRef ref) async {
  final data = _read(context, ref);
  if (data == null) return;
  // Una entrada a medias ocupa un sitio: se puede seguir con ella aunque ya no
  // quepan más.
  final halfway = ref.read(groupJoinProvider).halfway;
  if (data.isFull && halfway) return joinGroup(context, ref);
  GroupJoinWay? way;
  final choice = await showGroupAddSheet(
    context,
    data,
    onWay: (chosen) => way = chosen,
  );
  if (choice == null || !context.mounted) return;
  switch (choice) {
    case GroupAddChoice.create:
      await createGroup(context, ref);
    case GroupAddChoice.join:
      await joinGroup(context, ref, way: way);
    case GroupAddChoice.manage:
      await openGroupsManage(context);
  }
}

/// «Unirme a un grupo»: por QR o por enlace. Con una entrada a medias, vuelve
/// a ella. Con [way] ya elegido en «Añadir otro grupo», no se pregunta otra vez.
Future<void> joinGroup(
  BuildContext context,
  WidgetRef ref, {
  GroupJoinWay? way,
}) async {
  if (ref.read(groupJoinProvider).halfway) return openGroupJoin(context);
  if (_read(context, ref)?.isFull ?? false) return addGroup(context, ref);
  final chosen = way ?? await showGroupJoinSheet(context);
  if (chosen == null || !context.mounted) return;
  switch (chosen) {
    case GroupJoinWay.qr:
      await context.push('/join');
    case GroupJoinWay.link:
      await openGroupJoin(context);
  }
}

/// La pantalla de unirse, por encima de las pestañas.
Future<void> openGroupJoin(BuildContext context) => Navigator.of(
  context,
  rootNavigator: true,
).push(MaterialPageRoute<void>(builder: (_) => const JoinInviteScreen()));

/// Comprueba que se puede añadir otro, pide los nombres y lo crea.
Future<void> createGroup(BuildContext context, WidgetRef ref) async {
  final actions = ref.read(groupActionsProvider);
  final data = _read(context, ref);
  if (actions == null || data == null) return;
  if (data.isFull) return addGroup(context, ref);
  while (true) {
    final index = await actions.prepareToAdd();
    if (!context.mounted) return;
    if (index == FamilyIndexPublication.published) break;
    if (!await _explainBlocked(context, index)) return;
    if (!context.mounted) return;
  }
  final ready = _read(context, ref) ?? data;
  final names = await showGroupNamingSheet(
    context,
    ready,
    selfName: ref.read(selfRecipientProvider)?.name ?? '',
  );
  if (names == null || !context.mounted) return;
  final l10n = AppLocalizations.of(context);
  final result = await actions.create(
    name: names.newName,
    currentName: names.currentName,
    selfName: names.selfName,
    // El nombre del móvil solo viaja si alguien lo ha escrito para ese grupo:
    // ni el modelo ni el que tenga en otro.
    deviceName: '',
  );
  if (!context.mounted) return;
  switch (result) {
    case GroupResult.done:
      break;
    case GroupResult.nameTaken:
      _say(context, l10n.groupsNameTaken);
    case GroupResult.full:
      _say(context, l10n.groupsLimitHint(kMaxGroups));
    case GroupResult.broken || GroupResult.failed:
      _say(context, l10n.groupsActionFailed);
  }
}

/// Por qué no se puede añadir otro grupo.
String groupBlockedText(AppLocalizations l10n, FamilyIndexPublication? index) =>
    switch (index) {
      FamilyIndexPublication.operation => l10n.groupsAddBlockedOperation,
      FamilyIndexPublication.otherData => l10n.groupsAddBlockedOther,
      FamilyIndexPublication.damaged => l10n.groupsAddBlockedDamaged,
      _ => l10n.groupsAddBlockedStorage,
    };

/// Por qué no se puede añadir otro. Devuelve `true` para volver a intentarlo.
Future<bool> _explainBlocked(
  BuildContext context,
  FamilyIndexPublication index,
) async {
  final l10n = AppLocalizations.of(context);
  final operation = index == FamilyIndexPublication.operation;
  final body = groupBlockedText(l10n, index);
  // Lo que no se arregla solo no ofrece reintentar en vano.
  final retry = switch (index) {
    FamilyIndexPublication.otherData || FamilyIndexPublication.damaged => false,
    _ => true,
  };
  final again = await showGroupMessageDialog(
    context,
    title: l10n.groupsAddBlockedTitle,
    body: body,
    retryLabel: retry ? l10n.lockRetry : null,
    otherLabel: operation ? l10n.groupsAddBlockedOperationAction : null,
    onOther: () {
      // Por encima de las pestañas puede estar «Grupos en este móvil».
      Navigator.of(
        context,
        rootNavigator: true,
      ).popUntil((route) => route.isFirst);
      context.go('/settings/recovery');
    },
  );
  return again;
}

/// Un aviso con una salida: cerrar y, si viene al caso, reintentar (`true`) u
/// otra acción.
Future<bool> showGroupMessageDialog(
  BuildContext context, {
  required String title,
  required String body,
  String? retryLabel,
  String? otherLabel,
  VoidCallback? onOther,
}) async {
  final result = await showRegalosDialog<bool>(
    context,
    avoidKeyboard: false,
    builder: (dialogContext) {
      final l10n = AppLocalizations.of(dialogContext);
      final t = RegalosTokens.of(dialogContext);
      void close([bool again = false]) => closeOwnRoute(dialogContext, again);
      return RegalosDialogSurface(
        scrollable: true,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              header: true,
              child: Text(title, style: t.styles.screenTitleSmall),
            ),
            const SizedBox(height: 8),
            Text(body, style: t.styles.body),
            const SizedBox(height: 20),
            if (retryLabel != null) ...[
              FilledButton(
                style: regalosDialogPrimaryStyle(t),
                onPressed: () => close(true),
                child: Text(retryLabel, textAlign: TextAlign.center),
              ),
              const SizedBox(height: 8),
            ],
            if (otherLabel != null) ...[
              OutlinedButton(
                style: regalosDialogCancelStyle(t),
                onPressed: () {
                  close();
                  onOther?.call();
                },
                child: Text(otherLabel, textAlign: TextAlign.center),
              ),
              const SizedBox(height: 8),
            ],
            OutlinedButton(
              autofocus: true,
              style: regalosDialogCancelStyle(t),
              onPressed: close,
              child: Text(l10n.actionClose),
            ),
          ],
        ),
      );
    },
  );
  return result ?? false;
}

/// Abre «Grupos en este móvil», por encima de las pestañas.
Future<void> openGroupsManage(BuildContext context) =>
    Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        settings: const RouteSettings(name: _kManage),
        builder: (_) => const GroupsManagePage(),
      ),
    );

const String _kManage = 'groups-manage';

/// «Grupos en este móvil», conectada.
class GroupsManagePage extends ConsumerWidget {
  /// Crea la pantalla.
  const GroupsManagePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = watchGroups(context, ref);
    if (data == null) return const Scaffold();
    return GroupsManageScreen(
      data: data,
      onBack: () => Navigator.of(context).pop(),
      onAdd: () => unawaited(addGroup(context, ref)),
      onOpenDetail: (id) => unawaited(
        Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => GroupDetailPage(id: id)),
        ),
      ),
    );
  }
}

/// La ficha de un grupo, conectada.
class GroupDetailPage extends ConsumerStatefulWidget {
  /// Crea la pantalla.
  const GroupDetailPage({super.key, required this.id});

  /// El grupo.
  final String id;

  @override
  ConsumerState<GroupDetailPage> createState() => _GroupDetailPageState();
}

class _GroupDetailPageState extends ConsumerState<GroupDetailPage> {
  bool _busy = false;

  Future<void> _run(Future<void> Function() task) async {
    if (_busy) return;
    _busy = true;
    try {
      await task();
    } finally {
      _busy = false;
    }
  }

  Future<void> _rename() => _run(() async {
    final data = _read(context, ref);
    final group = data?.groups.where((g) => g.id == widget.id).firstOrNull;
    if (data == null || group == null) return;
    final name = await showGroupRenameSheet(context, data, group);
    if (name == null || !mounted) return;
    final l10n = AppLocalizations.of(context);
    final result = await ref
        .read(groupActionsProvider)
        ?.rename(widget.id, name);
    if (!mounted || result == GroupResult.done) return;
    _say(
      context,
      result == GroupResult.nameTaken
          ? l10n.groupsNameTaken
          : l10n.groupsActionFailed,
    );
  });

  Future<void> _stopSync() => _run(() async {
    final l10n = AppLocalizations.of(context);
    var rowsKnown = true;
    List<FamilyDeviceRow>? rows;
    try {
      rows = await ref.read(familyDeviceRowsProvider.future);
    } on Object {
      rowsKnown = false;
    }
    if (!mounted) return;
    final sure = await showRegalosConfirm(
      context,
      title: l10n.syncStopConfirmTitle,
      body: syncStopBody(
        l10n,
        recovery: ref.read(recoveryStatusProvider),
        rows: rows,
        rowsKnown: rowsKnown,
      ),
      confirmLabel: l10n.syncStopTitle,
      cancelLabel: l10n.actionCancel,
    );
    if (!sure || !mounted) return;
    var text = l10n.syncStopError;
    try {
      final exit = await ref
          .read(syncControllerProvider.notifier)
          .stopSyncing();
      if (exit != FamilyRemoteExit.pending) text = l10n.syncStopDone;
    } on Object {
      // Se dice y se puede repetir.
    }
    if (mounted) _say(context, text);
  });

  @override
  Widget build(BuildContext context) {
    final data = watchGroups(context, ref);
    if (data == null) return const Scaffold();
    final open = widget.id == data.openId;
    final syncs =
        open &&
        ref.watch(
          syncControllerProvider.select(
            (s) => s.active && s.phase != SyncPhase.waitingForPeer,
          ),
        );
    return GroupDetailScreen(
      data: data,
      groupId: widget.id,
      onBack: () => Navigator.of(context).pop(),
      onRename: _rename,
      onSwitch: () =>
          unawaited(_run(() => switchGroup(context, ref, widget.id))),
      onSeeProblem: () => unawaited(openGroupBroken(context, widget.id)),
      onRemove: () =>
          unawaited(_run(() async => removeGroup(context, ref, widget.id))),
      onStopSync: syncs ? _stopSync : null,
    );
  }
}

/// «Quitar este grupo del móvil», desde su ficha o desde su pantalla cuando no
/// se abre: si no se abría se vuelve a probar, después se confirma, se pide el
/// PIN y se quita. Devuelve `true` si resultó que se abre y por eso se queda.
Future<bool> removeGroup(BuildContext context, WidgetRef ref, String id) async {
  var data = _read(context, ref);
  var group = data?.groups.where((g) => g.id == id).firstOrNull;
  final actions = ref.read(groupActionsProvider);
  if (data == null || group == null || actions == null) return false;
  final l10n = AppLocalizations.of(context);
  // Antes de ofrecer quitar uno que no se abre, se vuelve a probar: quitado
  // así no sale del servidor.
  if (group.sync == GroupSyncState.cannotOpen) {
    // Buscando otra vez los grupos: si lo que está mal es el índice, se abre.
    final result = await actions.check(id, search: true);
    if (!context.mounted) return false;
    if (result != GroupResult.broken) {
      _say(
        context,
        result == GroupResult.done
            ? l10n.groupsOpensAgain(group.name)
            : l10n.groupsActionFailed,
      );
      return result == GroupResult.done;
    }
    data = _read(context, ref);
    group = data?.groups.where((g) => g.id == id).firstOrNull;
    if (data == null || group == null) return false;
  }
  if (!await showGroupRemoveDialog(context, data, group) || !context.mounted) {
    return false;
  }
  try {
    final owner = await verifyOwner(
      context,
      ref,
      title: l10n.groupsRemoveRow,
      message: l10n.groupsRemovePin(group.name),
      biometricReason: l10n.groupsRemoveBiometric,
    );
    if (!owner || !context.mounted) return false;
  } on Object {
    // Sin poder leer el bloqueo no se sabe si es su dueño: no se quita.
    if (context.mounted) _say(context, l10n.groupsRemoveFailed(group.name));
    return false;
  }
  // Uno que no se abre ya se ha confirmado como «solo de este móvil», y se
  // vuelve a probar justo antes de borrarlo.
  final unopenable = group.sync == GroupSyncState.cannotOpen;
  var onlyHere = unopenable;
  final removed = group;
  while (true) {
    if (!context.mounted) return false;
    final outcome = await showGroupRemovingDialog(
      context,
      removed,
      () => actions.remove(id, onlyHere: onlyHere, onlyIfBroken: unopenable),
    );
    if (!context.mounted) return false;
    if (outcome == GroupRemoveOutcome.done) break;
    if (outcome == GroupRemoveOutcome.opensAgain) {
      _say(context, l10n.groupsOpensAgain(removed.name));
      return true;
    }
    if (outcome == GroupRemoveOutcome.failed) {
      _say(context, l10n.groupsRemoveFailed(removed.name));
      return false;
    }
    final choice = await showGroupRemoveOfflineDialog(context, removed);
    if (choice == GroupOfflineChoice.retryLater || !context.mounted) {
      return false;
    }
    if (!await showGroupRemoveHereOnlyDialog(context, removed)) return false;
    onlyHere = true;
  }
  // Quitar otro deja esta ficha sin nada que enseñar; y si solo queda uno,
  // tampoco hay nada que gestionar.
  if (!context.mounted) return false;
  final several = ref.read(hasSeveralGroupsProvider);
  // La pantalla de un grupo que no se abre también se abre desde el selector,
  // sin «Grupos en este móvil» debajo: entonces se vuelve al principio.
  Navigator.of(context).popUntil(
    (route) => route.isFirst || several && route.settings.name == _kManage,
  );
  return false;
}

/// La pantalla de un grupo que no se abre, conectada.
class GroupBrokenPage extends ConsumerStatefulWidget {
  /// Crea la pantalla.
  const GroupBrokenPage({super.key, required this.id});

  /// El grupo.
  final String id;

  @override
  ConsumerState<GroupBrokenPage> createState() => _GroupBrokenPageState();
}

class _GroupBrokenPageState extends ConsumerState<GroupBrokenPage> {
  bool _busy = false;

  Future<void> _run(Future<void> Function() task) async {
    if (_busy) return;
    _busy = true;
    try {
      await task();
    } finally {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = watchGroups(context, ref);
    final group = data?.groups.where((g) => g.id == widget.id).firstOrNull;
    if (data == null || group == null) return const Scaffold();
    return GroupBrokenScreen(
      name: group.name,
      onBack: () => Navigator.of(context).pop(),
      // Si no se abre, lo dice el propio móvil.
      onRetry: () =>
          unawaited(_run(() => switchGroup(context, ref, widget.id))),
      onRecover: () => unawaited(
        showGroupSheet<void>(
          context,
          builder: (sheetContext) => GroupRecoverHelpContent(
            name: group.name,
            onClose: () => closeOwnRoute(sheetContext),
          ),
        ),
      ),
      onSearch: () =>
          unawaited(_run(() => _searchAgain(context, ref, widget.id))),
      onOpenAnother: () => unawaited(
        _run(() async {
          final choice = await showGroupSheet<GroupSelectorChoice>(
            context,
            builder: (sheetContext) => GroupSelectorContent(
              data: data,
              onChoice: (choice) => closeOwnRoute(sheetContext, choice),
            ),
          );
          // Elegir este otra vez no cambia de pantalla.
          if (choice == null ||
              !context.mounted ||
              choice is SwitchGroupChoice && choice.id == widget.id) {
            return;
          }
          await runGroupChoice(context, ref, choice);
        }),
      ),
      onRemove: () => unawaited(
        _run(() async {
          final navigator = Navigator.of(context);
          // Ya se abre: esta pantalla no tiene nada que contar.
          if (await removeGroup(context, ref, widget.id) && context.mounted) {
            navigator.pop();
          }
        }),
      ),
    );
  }
}

/// Cómo acabó de quitarse un grupo.
enum GroupRemoveOutcome {
  /// Quitado, o decidido y terminando.
  done,

  /// No se sabe si el móvil salió del grupo en el servidor.
  unconfirmed,

  /// No se ha hecho nada.
  failed,

  /// Iba a quitarse porque no se abría, y se abre: no se ha borrado nada.
  opensAgain,
}

/// Quita el grupo mientras lo dice; no se puede cerrar hasta que acaba.
Future<GroupRemoveOutcome> showGroupRemovingDialog(
  BuildContext context,
  GroupSummary group,
  Future<void> Function() remove,
) async {
  final result = await showRegalosDialog<GroupRemoveOutcome>(
    context,
    avoidKeyboard: false,
    builder: (_) => _GroupRemovingDialog(name: group.name, remove: remove),
  );
  // Al quitar el grupo abierto, el diálogo se va con toda su app.
  return result ?? GroupRemoveOutcome.done;
}

class _GroupRemovingDialog extends StatefulWidget {
  const _GroupRemovingDialog({required this.name, required this.remove});

  final String name;
  final Future<void> Function() remove;

  @override
  State<_GroupRemovingDialog> createState() => _GroupRemovingDialogState();
}

class _GroupRemovingDialogState extends State<_GroupRemovingDialog> {
  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  Future<void> _run() async {
    var outcome = GroupRemoveOutcome.done;
    try {
      await widget.remove();
    } on GroupOpensAgain {
      outcome = GroupRemoveOutcome.opensAgain;
    } on FamilyExitUnconfirmed {
      outcome = GroupRemoveOutcome.unconfirmed;
    } on Object {
      outcome = GroupRemoveOutcome.failed;
    }
    if (!mounted) return;
    // Este aviso, y no lo que se haya abierto encima: sin botón ni «atrás»,
    // se quedaría para siempre.
    closeRoute(ModalRoute.of(context), outcome);
  }

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    return PopScope(
      canPop: false,
      child: RegalosDialogSurface(
        child: Semantics(
          liveRegion: true,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(
              children: [
                SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: t.danger,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    AppLocalizations.of(context).groupsRemoving(widget.name),
                    style: t.styles.body,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Con varios grupos, pregunta a cuál va una copia que dice ser de la lista
/// [listId] y la entrega. Quien la recibe la vuelve a comprobar antes de
/// mezclar nada.
Future<void> importIntoGroup(
  BuildContext context,
  WidgetRef ref,
  Uint8List copy,
  String listId,
) async {
  final actions = ref.read(groupActionsProvider);
  if (actions == null) return;
  final accepting = await actions.accepting(listId);
  if (!context.mounted) return;
  final data = _read(context, ref);
  if (data == null) return;
  final id = await showGroupImportSheet(context, data, acceptingIds: accepting);
  if (id == null || !context.mounted) return;
  final l10n = AppLocalizations.of(context);
  final result = await actions.importInto(id, copy);
  if (result == GroupResult.failed && context.mounted) {
    _say(context, l10n.groupsActionFailed);
  }
}

/// Encima del título de una pantalla, el nombre del grupo abierto. Con uno
/// solo, [child] tal cual; en el panel de detalle también, porque la lista de
/// al lado ya lo dice.
class WithGroupName extends ConsumerWidget {
  /// Crea la envoltura.
  const WithGroupName({super.key, required this.child});

  /// La cabecera.
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (PaneScope.roleOf(context) == PaneRole.detail) return child;
    if (!ref.watch(hasSeveralGroupsProvider)) return child;
    final data = watchGroups(context, ref);
    if (data == null || !data.hasSeveral) return child;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GroupNameLabel(data: data),
        child,
      ],
    );
  }
}

/// La cabecera de Personas: el selector encima y, debajo, si el grupo tiene
/// cambios sin enviar. Con un solo grupo, [child] tal cual.
class WithGroupSelector extends ConsumerWidget {
  /// Crea la envoltura.
  const WithGroupSelector({super.key, required this.child});

  /// La cabecera.
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(hasSeveralGroupsProvider)) return child;
    final data = watchGroups(context, ref);
    if (data == null || !data.hasSeveral) return child;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GroupSelector(
          data: data,
          onChoice: (choice) => unawaited(runGroupChoice(context, ref, choice)),
        ),
        child,
        GroupPendingNote(data: data),
      ],
    );
  }
}
