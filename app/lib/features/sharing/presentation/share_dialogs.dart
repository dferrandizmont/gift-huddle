import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/widgets/confirm_dialog.dart';
import '../../../l10n/app_localizations.dart';
import '../../../app/root_navigator.dart'
    show rootNavigationProvider, transferredNavigationProvider;
import '../../family/application/family_controller.dart';
import '../../family/domain/family_errors.dart';
import '../../family/presentation/family_texts.dart';
import '../../groups/application/groups_view_provider.dart'
    show hasSeveralGroupsProvider;
import '../../groups/presentation/group_flows.dart' show importIntoGroup;
import '../../sync/presentation/invite_link_listener.dart';
import '../application/incoming_share.dart';
import 'share_error_text.dart';
import '../../../core/widgets/close_route.dart';

/// Antes de combinar una copia: dice que puede borrar y pregunta. Devuelve
/// `true` solo si se confirma.
Future<bool> confirmCopyMerge(BuildContext context) {
  final l10n = AppLocalizations.of(context);
  return showRegalosConfirm(
    context,
    title: l10n.copyMergeTitle,
    body: l10n.copyMergeBody,
    confirmLabel: l10n.copyMergeConfirm,
    cancelLabel: l10n.actionCancel,
    destructive: false,
  );
}

/// Avisa de lo que trajo un envío: «3 regalos nuevos, 2 cambiados».
Future<void> showImportSummaryDialog(
  BuildContext context,
  ImportSummary summary,
) {
  final l10n = AppLocalizations.of(context);
  return showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(l10n.incomingTitle),
      content: Text(importSummaryText(l10n, summary)),
      actions: [
        TextButton(
          onPressed: () => closeOwnRoute(dialogContext),
          child: Text(l10n.actionDone),
        ),
      ],
    ),
  );
}

/// Avisa de por qué no se pudo abrir un envío.
Future<void> showImportErrorDialog(BuildContext context, Object error) {
  final l10n = AppLocalizations.of(context);
  return showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(l10n.incomingFailedTitle),
      content: Text(shareErrorMessage(l10n, error)),
      actions: [
        TextButton(
          onPressed: () => closeOwnRoute(dialogContext),
          child: Text(l10n.actionClose),
        ),
      ],
    ),
  );
}

/// Escucha los envíos que abren la app desde fuera (un fichero `.regalos`,
/// un enlace) y enseña su resultado o su error.
///
/// Va dentro de la app, con [navigatorKey] el del router, para poder abrir el
/// aviso por encima de cualquier pantalla.
class IncomingShareListener extends ConsumerStatefulWidget {
  /// Crea el escuchador.
  const IncomingShareListener({
    super.key,
    required this.navigatorKey,
    required this.child,
  });

  /// Navegador raíz donde se abre el aviso.
  final GlobalKey<NavigatorState> navigatorKey;

  /// La app.
  final Widget child;

  @override
  ConsumerState<IncomingShareListener> createState() =>
      _IncomingShareListenerState();
}

class _IncomingShareListenerState extends ConsumerState<IncomingShareListener> {
  bool _showing = false;
  bool _scheduled = false;
  late final _navigatorObserver = ref.read(rootNavigationProvider).observer;
  late final _transferred = ref.read(transferredNavigationProvider);

  @override
  void initState() {
    super.initState();
    _navigatorObserver.addListener(_retryWhenReady);
    _transferred.observer.addListener(_retryWhenReady);
    _retryWhenReady();
  }

  @override
  void dispose() {
    _navigatorObserver.removeListener(_retryWhenReady);
    _transferred.observer.removeListener(_retryWhenReady);
    super.dispose();
  }

  void _retryWhenReady() {
    if (_scheduled) return;
    _scheduled = true;
    // Un envío que llegó antes de montar la interfaz.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (mounted) {
        _handle(ref.read(incomingShareProvider));
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  Future<void> _handle(IncomingShareEvent? event) async {
    if (event == null || _showing) {
      return;
    }
    // No consumir el aviso hasta que termine la redirección de bienvenida.
    if (ref.read(familyControllerProvider).isLoading) return;
    // Con varios grupos y este pasado a otro móvil, su pantalla tapa la app:
    // lo que llegue se dice encima de ella, no debajo.
    final navigator =
        _transferred.key.currentContext != null &&
            ref.read(hasSeveralGroupsProvider)
        ? _transferred.key
        : widget.navigatorKey;
    final dialogContext = navigator.currentContext;
    if (dialogContext == null) {
      return;
    }
    // Con varios grupos puede acabar cambiando de grupo: no mientras haya algo
    // abierto encima (un regalo a medio escribir, una hoja). Espera a que se
    // cierre.
    final several = ref.read(hasSeveralGroupsProvider);
    if (event is IncomingNeedsGroup &&
        several &&
        (navigator.currentState?.canPop() ?? true)) {
      return;
    }
    _showing = true;
    ref.read(incomingShareProvider.notifier).consume();
    try {
      switch (event) {
        case IncomingImported(:final summary):
          await showImportSummaryDialog(dialogContext, summary);
        case IncomingFailed(:final error):
          await showImportErrorDialog(dialogContext, error);
        case IncomingNeedsGroup(:final copy, :final listId):
          if (several) {
            await importIntoGroup(dialogContext, ref, copy, listId);
          } else {
            final incoming = ref.read(incomingShareProvider.notifier);
            if (await confirmCopyMerge(dialogContext) && mounted) {
              await incoming.importConfirmed(copy);
            }
          }
      }
    } finally {
      _showing = false;
      // Another one may have been waiting for this to be closed.
      if (mounted) _retryWhenReady();
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<IncomingShareEvent?>(incomingShareProvider, (_, next) {
      _retryWhenReady();
    });
    ref.listen(familyControllerProvider, (_, _) => _retryWhenReady());
    return InviteLinkListener(
      navigatorKey: widget.navigatorKey,
      child: widget.child,
    );
  }
}
