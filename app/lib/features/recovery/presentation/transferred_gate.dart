import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/root_navigator.dart' show transferredNavigationProvider;
import '../../../app/router.dart' show routerProvider;
import '../../../core/layout/content_width.dart';
import '../../../core/layout/window_class.dart';
import '../../../core/motion/stagger.dart';
import '../../../core/theme/regalos_motion.dart';
import '../../../core/theme/regalos_shape.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/confirm_dialog.dart';
import '../../../core/widgets/danger_button.dart';
import '../../../core/widgets/person_avatar.dart';
import '../../../core/widgets/regalos_snack_bar.dart';
import '../../../core/widgets/settings_icons.dart';
import '../../../core/widgets/tag_label.dart';
import '../../../l10n/app_localizations.dart';
import '../../family/application/family_providers.dart';
import '../../family/application/gifts_notice.dart';
import '../../family/presentation/gifts_pending.dart';
import '../../family/application/hidden_gifts.dart';
import '../../family/data/family_removal.dart';
import '../../groups/presentation/group_flows.dart';
import '../../sync/application/recovery_providers.dart';
import '../../settings/presentation/erase_all_dialog.dart';
import '../../settings/presentation/verify_owner.dart';
import 'recovery_parts.dart';

/// Tapa la app con la pantalla de solo lectura cuando la lista se ha pasado a
/// otro móvil o a otra app (`transferred`). La app queda montada debajo, sin
/// manos ni lectores de pantalla: no hay ninguna acción de edición.
class TransferredGate extends ConsumerStatefulWidget {
  /// Crea la puerta.
  const TransferredGate({super.key, required this.child});

  /// La app.
  final Widget child;

  @override
  ConsumerState<TransferredGate> createState() => _TransferredGateState();
}

class _TransferredGateState extends ConsumerState<TransferredGate> {
  late final _navigation = ref.read(transferredNavigationProvider);

  /// Con un aviso abierto, atrás lo cierra; en la pantalla de solo lectura,
  /// sale de la app.
  ///
  /// Lo recibe un [_BackPriority] que envuelve el navegador de la puerta: toma
  /// la prioridad del despachador del router, así que atrás es de la puerta
  /// mientras esté puesta, con cualquier ruta apilada debajo y sea cual sea el
  /// orden en que se registraron los observadores del binding.
  Future<bool> _onBack() async {
    final navigator = _navigation.key.currentState;
    if (navigator == null) {
      return false;
    }
    if (navigator.canPop()) {
      await navigator.maybePop();
    } else {
      await SystemNavigator.pop();
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    // La instalación pasada a otro móvil se mantiene durante las fases y los
    // errores de una recuperación confirmada antes de actualizar: la puerta no
    // se retira a mitad. Se quita al activar la recuperada, al quitar la copia
    // o al borrar todo.
    final transferred = ref.watch(
      recoveryStatusProvider.select(
        (status) =>
            status.installationTransferred ||
            status.readiness == RecoveryReadiness.transferred,
      ),
    );
    final motion = RegalosMotion.of(context);
    return Stack(
      fit: StackFit.passthrough,
      children: [
        TickerMode(
          enabled: !transferred,
          // Tapada, la app no recibe ni puntero ni foco (el Tab no entra en
          // su buscador) ni lectura de pantalla.
          child: ExcludeSemantics(
            excluding: transferred,
            child: ExcludeFocus(
              excluding: transferred,
              child: IgnorePointer(ignoring: transferred, child: widget.child),
            ),
          ),
        ),
        Positioned.fill(
          child: AnimatedSwitcher(
            duration: motion.duration(RegalosSprings.softDuration),
            switchInCurve: motion.curve(RegalosCurves.soft),
            switchOutCurve: motion.curve(RegalosCurves.fold),
            // A pantalla completa y con restricciones firmes: el navegador de
            // dentro ocupa todo el sitio.
            layoutBuilder: (current, previous) =>
                Stack(fit: StackFit.expand, children: [...previous, ?current]),
            // Un navegador propio para los avisos: la app (y su router) quedan
            // debajo, tapados.
            child: transferred
                ? _BackPriority(
                    dispatcher: ref.read(routerProvider).backButtonDispatcher,
                    onBackButtonPressed: _onBack,
                    child: Navigator(
                      key: _navigation.key,
                      observers: [_navigation.observer],
                      onGenerateRoute: (_) => MaterialPageRoute<void>(
                        builder: (_) => const TransferredScreen(),
                      ),
                    ),
                  )
                : const SizedBox.shrink(key: ValueKey('open')),
          ),
        ),
      ],
    );
  }
}

/// Lo que hace un `BackButtonListener`, para un sitio que no está dentro de un
/// `Router`: la puerta envuelve a la app y a su router, así que no puede pedir
/// el despachador con `Router.of`; se le da el del router ([dispatcher]).
///
/// Mientras esté puesto, el atrás del sistema llega a [onBackButtonPressed]
/// antes que al router de la app (un despachador hijo con prioridad).
class _BackPriority extends StatefulWidget {
  const _BackPriority({
    required this.dispatcher,
    required this.onBackButtonPressed,
    required this.child,
  });

  final BackButtonDispatcher dispatcher;
  final ValueGetter<Future<bool>> onBackButtonPressed;
  final Widget child;

  @override
  State<_BackPriority> createState() => _BackPriorityState();
}

class _BackPriorityState extends State<_BackPriority> {
  late final ChildBackButtonDispatcher _child;

  @override
  void initState() {
    super.initState();
    _child = widget.dispatcher.createChildBackButtonDispatcher()
      ..addCallback(widget.onBackButtonPressed);
    // El router de la app ya está registrado (nace en el mismo fotograma, en
    // un hijo anterior de la pila); si no, se espera a que lo esté.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _child.takePriority();
      }
    });
  }

  @override
  void dispose() {
    _child.removeCallback(widget.onBackButtonPressed);
    widget.dispatcher.forget(_child);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Esta app ya no se usa para la lista: se dice con calma y se deja ver lo que
/// había, sin ninguna acción.
class TransferredScreen extends ConsumerStatefulWidget {
  /// Crea la pantalla.
  const TransferredScreen({super.key});

  @override
  ConsumerState<TransferredScreen> createState() => _TransferredScreenState();
}

class _TransferredScreenState extends ConsumerState<TransferredScreen> {
  bool _busy = false;

  /// Quita solo esta copia: el PIN y los ajustes del móvil se quedan. Su lista
  /// vive en otro sitio, así que no hay nada que pedir al servidor.
  Future<void> _remove(Future<void> Function({bool onlyHere}) remove) async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    void failed() {
      if (!mounted) return;
      showRegalosSnackBar(
        context,
        SnackBar(content: Text(l10n.transferredRemoveFailed)),
      );
    }

    setState(() => _busy = true);
    try {
      final ok = await showRegalosConfirm(
        context,
        title: l10n.transferredRemoveTitle,
        body: l10n.transferredRemoveBody,
        confirmLabel: l10n.transferredRemoveConfirm,
        cancelLabel: l10n.actionCancel,
      );
      if (!ok || !mounted) return;
      final owner = await verifyOwner(
        context,
        ref,
        title: l10n.transferredRemove,
        message: l10n.transferredRemovePin,
        biometricReason: l10n.transferredRemoveBiometric,
      );
      if (!owner) return;
      await remove();
    } on Object {
      failed();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final remove = ref.watch(familyRemovalProvider);
    final l10n = AppLocalizations.of(context);
    final groups = watchGroups(context, ref);
    final view = ref.watch(familyViewProvider);
    // Lo que no se enseña no es que no exista: a quien le toca no se le dice
    // que no tiene regalos.
    final hiddenPeople = ref.watch(ownHiddenPeopleProvider);
    final allHidden = ref.watch(giftsHiddenByRemovalProvider);
    final reading = ref.watch(giftsNoticeProvider);
    return Scaffold(
      body: SafeArea(
        child: StaggerScope(
          maxItems: 4,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(0, 24, 0, 24),
            children: [
              ContentWidth(
                maxWidth: RegalosLayout.onboardingColumn,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      StaggerItem(
                        index: 0,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: RecoveryBadge(
                            icon: SettingsIcons.devices,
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
                            title: l10n.transferredTitle,
                            body: l10n.transferredBody,
                          ),
                        ),
                      ),
                      const SizedBox(height: 24),
                      // Los demás grupos de este móvil siguen como siempre.
                      if (groups != null)
                        for (final group in groups.groups)
                          if (group.id != groups.openId) ...[
                            FilledButton(
                              onPressed: _busy
                                  ? null
                                  : () => unawaited(
                                      switchGroup(context, ref, group.id),
                                    ),
                              child: Text(
                                l10n.groupsOpenNamed(group.name),
                                textAlign: TextAlign.center,
                              ),
                            ),
                            const SizedBox(height: 12),
                          ],
                      if (remove != null)
                        DangerButton(
                          label: l10n.transferredRemove,
                          onPressed: () => unawaited(_remove(remove)),
                        )
                      else
                        DangerButton(
                          label: l10n.transferredErase,
                          onPressed: () => runEraseAll(context, ref),
                        ),
                      const SizedBox(height: 24),
                      StaggerItem(
                        index: 2,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: TagLabel(l10n.transferredReadOnly),
                        ),
                      ),
                      const SizedBox(height: 8),
                      for (final person in view.recipients)
                        _PersonRow(
                          name: person.name,
                          colorIndex: person.colorIndex,
                          titles: [
                            for (final g in view.giftsFor(person.id)) g.title,
                          ],
                          hidden: allHidden || hiddenPeople.contains(person.id),
                          unreadText: reading.pending
                              ? giftsSlotText(l10n, reading)
                              : null,
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PersonRow extends StatelessWidget {
  const _PersonRow({
    required this.name,
    required this.colorIndex,
    required this.titles,
    required this.hidden,
    required this.unreadText,
  });

  final String name;
  final int colorIndex;
  final List<String> titles;

  /// Si este móvil no enseña los regalos de esta persona.
  final bool hidden;

  /// Con algo por leer, lo que va en vez de «Sin regalos».
  final String? unreadText;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: t.surface,
        borderRadius: RegalosShape.card,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          PersonAvatar(name: name, colorIndex: colorIndex),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name, style: t.styles.rowTitle),
                const SizedBox(height: 2),
                Text(
                  titles.isEmpty && unreadText != null
                      ? (unreadText!.isEmpty ? '\u00A0' : unreadText!)
                      : hidden && titles.isEmpty
                      ? l10n.giftsHiddenTitle
                      : l10n.giftCount(titles.length),
                  style: t.styles.meta,
                ),
                for (final title in titles)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      title,
                      style: t.styles.body.copyWith(color: t.textSecondary),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
