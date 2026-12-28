import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/root_navigator.dart';
import '../../../core/motion/haptics.dart';
import '../../../core/theme/regalos_motion.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/close_route.dart';
import '../../../core/widgets/confirm_dialog.dart';
import '../../../core/widgets/regalos_snack_bar.dart';
import '../../../l10n/app_localizations.dart';
import '../../family/application/family_controller.dart';
import '../../groups/application/phone_groups.dart';
import '../../groups/presentation/groups_view_data.dart'
    show GroupRecoveryState;
import '../../sync/application/recovery_providers.dart';
import '../application/erase_all.dart';
import '../application/installation_erase.dart'
    show ConfirmedEraseIncomplete, EraseNotice;
import 'verify_owner.dart';

/// Clave del campo donde se escribe la palabra que confirma «Borrar todo»
/// (para las pruebas).
const Key kEraseAllFieldKey = ValueKey<String>('eraseAllField');

/// Clave del botón final de «Borrar todo» (para las pruebas).
const Key kEraseAllConfirmKey = ValueKey<String>('eraseAllConfirm');

/// «Borrar todo» de Ajustes, con doble confirmación.
///
/// 1. Un diálogo explica qué se borra, que no se puede deshacer y que los
///    demás móviles conservan su copia.
/// 2. Si hay PIN, se pide (o la huella o el rostro, si están activados, como
///    al desbloquear): sin él no se llega al último paso. Sin PIN configurado
///    no se pide nada.
/// 3. En el último paso hay que escribir una palabra («BORRAR») para que el
///    botón rojo se active. Entonces se borra ([EraseAll.erase]): si hay
///    sincronización, antes se intenta salir de la familia (hasta unos
///    segundos, y se dice).
///
/// Al acabar no hay familia y la app vuelve sola al primer uso. Si el
/// servidor no confirmó la salida, se dice allí que este móvil puede seguir
/// saliendo en los demás.
Future<void> runEraseAll(BuildContext context, WidgetRef ref) async {
  final l10n = AppLocalizations.of(context);
  final eraser = ref.read(eraseAllProvider);
  // El servicio se toma ya: la pantalla desaparece al borrar.
  final haptics = ref.read(hapticsProvider);
  // La pantalla de Ajustes desaparece al borrar: el aviso de un fallo sale
  // por el `ScaffoldMessenger` de la app.
  final messenger = ScaffoldMessenger.of(context);
  final snackStyle = regalosSnackBarStyle(context);
  // Con varios grupos, tras borrar la app vuelve a empezar en otro navegador.
  final shownNavigator = ref.read(shownNavigatorProvider);
  final container = ProviderScope.containerOf(context, listen: false);
  void sayFailed(String message) {
    if (!messenger.mounted) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message)),
        snackBarAnimationStyle: snackStyle,
      );
  }

  final phone = ref.read(phoneGroupsProvider);
  final several = phone?.hasSeveral ?? false;
  final hasServerCopy = eraser.hasServerCopy;
  var hasCode = false;
  if (hasServerCopy) {
    // Un segundo toque mientras se mira no apila otro diálogo.
    if (_readingCode) {
      return;
    }
    _readingCode = true;
    try {
      hasCode =
          await _hasRecoveryCode(container) ||
          several && _othersHaveCode(phone!);
    } finally {
      _readingCode = false;
    }
    if (!context.mounted) {
      return;
    }
  }
  final go = await showRegalosConfirm(
    context,
    title: l10n.eraseAllConfirmTitle,
    body: [
      _confirmBody(l10n, ref, server: hasServerCopy),
      if (hasCode)
        several
            ? l10n.eraseAllConfirmRecoveryGroups
            : l10n.eraseAllConfirmRecovery,
    ].join(' '),
    confirmLabel: l10n.eraseAllContinue,
    cancelLabel: l10n.actionCancel,
  );
  if (!go || !context.mounted) {
    return;
  }
  final bool verified;
  try {
    verified = await _verifyOwner(context, ref);
  } on Object {
    // No se sabe si hay PIN (el bloqueo no se pudo leer): no se borra.
    sayFailed(l10n.eraseAllFailed);
    return;
  }
  if (!verified || !context.mounted) {
    return;
  }
  // El resultado se guarda aquí: la pantalla (y con ella el diálogo) puede
  // irse antes de que termine el borrado, y entonces el diálogo no contesta.
  final erasing = Completer<EraseAllResult>();
  var started = false;
  final dialog = showRegalosDialog<bool>(
    context,
    builder: (_) => EraseAllDialog(
      eraser: eraser,
      several: several,
      onErasing: (future) {
        haptics.warning();
        started = true;
        erasing.complete(future);
      },
    ),
  );
  // El fallo lo cuenta quien espera el resultado, más abajo.
  await Future.any<void>([
    dialog,
    erasing.future.then((_) {}, onError: (_) {}),
  ]);
  if (!started) {
    return;
  }
  final EraseAllResult result;
  try {
    result = await erasing.future;
  } on ConfirmedEraseIncomplete {
    sayFailed(l10n.eraseIncomplete);
    return;
  } on Object {
    sayFailed(l10n.eraseAllFailed);
    return;
  }
  await _sayPending(
    result,
    several: several,
    shownNavigator: shownNavigator,
    ready: () => container.read(familyControllerProvider.future),
  );
}

/// Lo que queda por decir de un «Borrar todo» que se cortó y ha terminado al
/// volver a abrir la app: los mismos avisos, sobre el primer uso.
Future<void> sayEraseNotice(
  EraseNotice notice, {
  required NavigatorState? Function() shownNavigator,
  Future<void> Function()? ready,
}) => _sayPending(
  notice.web ? EraseAllResult.webUnconfirmed : EraseAllResult.serverUnconfirmed,
  several: notice.several,
  shownNavigator: shownNavigator,
  ready: ready,
);

/// Dice sobre el primer uso qué queda por hacer desde otro sitio, si algo.
Future<void> _sayPending(
  EraseAllResult result, {
  required bool several,
  required NavigatorState? Function() shownNavigator,
  Future<void> Function()? ready,
}) async {
  final String Function(AppLocalizations)? pending = switch (result) {
    EraseAllResult.complete => null,
    EraseAllResult.serverUnconfirmed =>
      (AppLocalizations l10n) => several
          ? l10n.eraseAllStillListedGroups
          : l10n.eraseAllStillListedBody,
    EraseAllResult.webUnconfirmed =>
      (AppLocalizations l10n) => several
          ? l10n.eraseAllWebStillOpenGroups
          : l10n.eraseAllWebStillOpenBody,
  };
  if (pending == null) {
    return;
  }
  // Sobre el primer uso, no sobre la pantalla que se va: un diálogo puesto
  // antes de que el router cambie de pantalla se iría con ella.
  try {
    await ready?.call();
  } on Object {
    // Sin poder releer la familia, el aviso sale igual.
  }
  NavigatorState? navigator;
  for (var frame = 0; frame < 20 && navigator == null; frame++) {
    await WidgetsBinding.instance.endOfFrame;
    navigator = shownNavigator();
  }
  if (navigator == null || !navigator.mounted) {
    return;
  }
  await showRegalosDialog<void>(
    navigator.context,
    builder: (_) => _StillListedDialog(body: pending),
  );
}

bool _readingCode = false;

/// Si este móvil tiene un código de recuperación que dejará de valer al
/// borrar. Se lee antes de preguntar: el estado solo se carga cuando alguien
/// lo pide.
Future<bool> _hasRecoveryCode(ProviderContainer container) async {
  try {
    await container
        .read(recoveryApplicationProvider.notifier)
        .refresh()
        .timeout(const Duration(seconds: 2));
  } on Object {
    // Sin respuesta a tiempo vale lo que ya se sabía.
  }
  final status = container.read(recoveryStatusProvider);
  return switch (status.readiness) {
    RecoveryReadiness.confirmationPending || RecoveryReadiness.prepared => true,
    // Con una fase hay una recuperación a medias, no un código de este móvil.
    RecoveryReadiness.updatePending => status.phase == null,
    _ => false,
  };
}

/// Si otro grupo del móvil tenía un código al dejarlo.
bool _othersHaveCode(PhoneGroups phone) => phone.groups.any(
  (group) =>
      group.id != phone.openId &&
      (group.seen?.recovery == GroupRecoveryState.ready.name ||
          group.seen?.recovery == GroupRecoveryState.unchecked.name),
);

/// Lo que se borra. Con varios grupos, dice cuáles.
String _confirmBody(
  AppLocalizations l10n,
  WidgetRef ref, {
  required bool server,
}) {
  final phone = ref.read(phoneGroupsProvider);
  final (body, copy) = phone != null && phone.hasSeveral
      ? (
          l10n.eraseAllConfirmGroups(
            [
              for (final group in phone.groups)
                group.name.isEmpty ? l10n.groupsUnnamed : group.name,
            ].join(', '),
          ),
          l10n.eraseAllConfirmGroupsServer,
        )
      : (l10n.eraseAllConfirmBody, l10n.eraseAllConfirmServer);
  return server ? '$body $copy' : body;
}

/// «Borrar todo» desde la reparación, cuando no hay familia que abrir: los
/// mismos avisos, el PIN y la palabra, sin copia del servidor que se pueda
/// retirar. [lockIsBack] dice si ha vuelto un PIN que al arrancar no constaba:
/// entonces la app ya está bloqueada y no se sigue. [erase] hace el borrado y
/// cuenta lo que pase si falla (y entonces devuelve `null`). Lo que el servidor
/// no confirmó se dice después, en [shownNavigator], como desde Ajustes.
Future<void> runEraseAllHere(
  BuildContext context,
  WidgetRef ref, {
  required Future<bool> Function() lockIsBack,
  required Future<EraseAllResult?> Function() erase,
  required NavigatorState? Function() shownNavigator,
}) async {
  final l10n = AppLocalizations.of(context);
  final haptics = ref.read(hapticsProvider);
  final several = ref.read(phoneGroupsProvider)?.hasSeveral ?? false;
  final go = await showRegalosConfirm(
    context,
    title: l10n.eraseAllConfirmTitle,
    body: _confirmBody(l10n, ref, server: false),
    confirmLabel: l10n.eraseAllContinue,
    cancelLabel: l10n.actionCancel,
  );
  if (!go || !context.mounted) return;
  try {
    if (await lockIsBack() || !context.mounted) return;
    if (!await _verifyOwner(context, ref)) return;
  } on Object {
    // Sin poder leer el bloqueo no se sabe si es su dueño: no se borra.
    return;
  }
  if (!context.mounted) return;
  final confirmed = await showRegalosDialog<bool>(
    context,
    builder: (_) => const EraseAllDialog(),
  );
  if (confirmed != true) return;
  haptics.warning();
  final result = await erase();
  if (result == null) return;
  await _sayPending(result, several: several, shownNavigator: shownNavigator);
}

/// El paso del PIN de «Borrar todo» ([verifyOwner]).
Future<bool> _verifyOwner(BuildContext context, WidgetRef ref) {
  final l10n = AppLocalizations.of(context);
  return verifyOwner(
    context,
    ref,
    title: l10n.eraseAllTitle,
    message: l10n.eraseAllPinPrompt,
    biometricReason: l10n.eraseAllBiometricReason,
  );
}

enum _Phase { typing, working }

/// El último paso de «Borrar todo»: escribir la palabra y esperar a que se
/// borre.
///
/// Se cierra con `true` cuando el borrado ha terminado (bien o mal: el
/// resultado llega por [onErasing]) y con `null` o `false` si se cancela.
class EraseAllDialog extends StatefulWidget {
  /// Crea el diálogo sobre [eraser]; sin él, solo pide la palabra.
  const EraseAllDialog({
    super.key,
    this.eraser,
    this.several = false,
    this.onErasing,
  });

  /// El borrado.
  final EraseAll? eraser;

  /// Si el móvil tiene varios grupos, para decirlo al salir de ellos.
  final bool several;

  /// El borrado que acaba de empezar.
  final ValueChanged<Future<EraseAllResult>>? onErasing;

  @override
  State<EraseAllDialog> createState() => _EraseAllDialogState();
}

class _EraseAllDialogState extends State<EraseAllDialog> {
  final TextEditingController _text = TextEditingController();
  _Phase _phase = _Phase.typing;
  bool _matches = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  /// La palabra vale sin distinguir mayúsculas ni espacios de más.
  void _onChanged(String value, String word) {
    final matches = value.trim().toUpperCase() == word.toUpperCase();
    if (matches != _matches) {
      setState(() => _matches = matches);
    }
  }

  /// Si antes de borrar hay que salir de la familia. Se mira una vez: al
  /// borrar deja de haber familia y el texto no debe cambiar.
  bool _leaving = false;

  Future<void> _erase() async {
    FocusManager.instance.primaryFocus?.unfocus();
    if (_phase != _Phase.typing) {
      return;
    }
    final eraser = widget.eraser;
    if (eraser == null) {
      closeOwnRoute(context, true);
      return;
    }
    setState(() {
      _leaving = eraser.hasServerCopy;
      _phase = _Phase.working;
    });
    final erasing = eraser.erase();
    widget.onErasing?.call(erasing);
    try {
      await erasing;
    } on Object {
      // El fallo lo dice quien abrió el diálogo.
    }
    if (mounted) {
      closeRoute(ModalRoute.of(context), true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final motion = RegalosMotion.of(context);
    final duration = motion.duration(const Duration(milliseconds: 200));
    final curve = motion.curve(RegalosCurves.fold);
    return PopScope(
      // Mientras se borra no se puede salir.
      canPop: _phase != _Phase.working,
      child: RegalosDialogSurface(
        scrollable: true,
        // Los dos estados se funden y el diálogo cambia de alto sin saltos.
        child: AnimatedSize(
          duration: duration,
          curve: curve,
          alignment: Alignment.topCenter,
          child: AnimatedSwitcher(
            duration: duration,
            switchInCurve: curve,
            switchOutCurve: curve,
            layoutBuilder: (current, previous) => Stack(
              alignment: Alignment.topCenter,
              children: [...previous, ?current],
            ),
            child: KeyedSubtree(
              key: ValueKey<_Phase>(_phase),
              child: switch (_phase) {
                _Phase.typing => _typing(context),
                _Phase.working => _working(context),
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _typing(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final word = l10n.eraseAllWord;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(l10n.eraseAllTypeTitle, style: t.styles.screenTitleSmall),
        ),
        const SizedBox(height: 8),
        Text(l10n.eraseAllTypeBody(word), style: t.styles.body),
        const SizedBox(height: 14),
        TextField(
          key: kEraseAllFieldKey,
          controller: _text,
          autofocus: true,
          autocorrect: false,
          enableSuggestions: false,
          textCapitalization: TextCapitalization.characters,
          textInputAction: TextInputAction.done,
          onChanged: (value) => _onChanged(value, word),
          onSubmitted: (_) {
            if (_matches) {
              unawaited(_erase());
            }
          },
          decoration: InputDecoration(
            labelText: l10n.eraseAllFieldLabel,
            hintText: word,
          ),
        ),
        const SizedBox(height: 20),
        DialogButtonRow(
          cancelLabel: l10n.actionCancel,
          confirmLabel: l10n.eraseAllTitle,
          cancel: OutlinedButton(
            style: regalosDialogCancelStyle(t),
            onPressed: () => closeOwnRoute(context, false),
            child: Text(l10n.actionCancel),
          ),
          confirm: FilledButton(
            key: kEraseAllConfirmKey,
            style: regalosDialogDangerStyle(t),
            onPressed: _matches ? _erase : null,
            child: Text(l10n.eraseAllTitle, textAlign: TextAlign.center),
          ),
        ),
      ],
    );
  }

  Widget _working(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          children: [
            SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2, color: t.danger),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                !_leaving
                    ? l10n.eraseAllWorking
                    : widget.several
                    ? l10n.eraseAllLeavingGroups
                    : l10n.eraseAllLeaving,
                style: t.styles.body,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// El móvil ya está borrado, pero el servidor no confirmó que saliera de la
/// familia.
class _StillListedDialog extends StatelessWidget {
  const _StillListedDialog({required this.body});

  /// Lo que queda por hacer: este móvil sigue en la familia, o además el
  /// navegador conectado desde él puede conservar el acceso.
  final String Function(AppLocalizations) body;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    return RegalosDialogSurface(
      scrollable: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            liveRegion: true,
            child: Text(
              l10n.eraseAllStillListedTitle,
              style: t.styles.screenTitleSmall,
            ),
          ),
          const SizedBox(height: 8),
          Text(body(l10n), style: t.styles.body),
          const SizedBox(height: 20),
          FilledButton(
            style: regalosDialogPrimaryStyle(t),
            onPressed: () => closeOwnRoute(context),
            child: Text(l10n.actionUnderstood),
          ),
        ],
      ),
    );
  }
}
