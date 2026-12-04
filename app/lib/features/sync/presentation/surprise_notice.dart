import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/motion/sheet_motion.dart';
import '../../../core/theme/regalos_shape.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/confirm_dialog.dart'
    show regalosDialogPrimaryStyle;
import '../../../core/widgets/sheet_parts.dart';
import '../../../l10n/app_localizations.dart';
import '../application/surprise_migration.dart' show SurpriseMigrationStatus;
import '../application/sync_controller.dart';

/// Avisa de cómo se guardan las sorpresas (ADR 0011) antes del primer envío
/// con la clave familiar.
///
/// Lo pide el motor ([SurpriseMigrationStatus.noticeRequired]) y por eso sale
/// igual, con el mismo texto y en el mismo momento, en todos los móviles
/// aprobados: no depende de lo que haya en la lista ni de quién la mira. Con
/// una hoja o un diálogo abiertos (por ejemplo el emparejamiento), espera.
///
/// La hoja no se puede cerrar sin aceptar (ni tocando fuera, ni arrastrando,
/// ni con «atrás»), igual que en la web: así nunca queda a medias un
/// emparejamiento o una sincronización que la necesitan. Si no se pudo
/// guardar la aceptación, la hoja sigue abierta y se puede volver a pulsar.
class SurpriseNoticeListener extends ConsumerStatefulWidget {
  /// Crea el escuchador. [navigatorKey] es el navegador raíz.
  const SurpriseNoticeListener({
    super.key,
    required this.navigatorKey,
    required this.child,
  });

  /// Navegador raíz: su contexto tiene los textos y abre la hoja.
  final GlobalKey<NavigatorState> navigatorKey;

  /// La app.
  final Widget child;

  @override
  ConsumerState<SurpriseNoticeListener> createState() =>
      _SurpriseNoticeListenerState();
}

class _SurpriseNoticeListenerState extends ConsumerState<SurpriseNoticeListener>
    with WidgetsBindingObserver {
  Timer? _retry;
  bool _open = false;

  /// El motor lo pidió mientras la hoja seguía abierta: se mira otra vez al
  /// cerrarla (si no, el aviso aceptado no se repite sin cambios).
  bool _again = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _schedule();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _retry?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _schedule();
  }

  void _schedule() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) _check();
  });

  void _check() {
    if (_open) {
      _again = true;
      return;
    }
    if (ref.read(surpriseMigrationStatusProvider) !=
        SurpriseMigrationStatus.noticeRequired) {
      return;
    }
    final navigator = widget.navigatorKey.currentState;
    final context = widget.navigatorKey.currentContext;
    if (navigator == null || context == null) return;
    if (_overlayOnTop(navigator)) {
      _retry?.cancel();
      _retry = Timer(const Duration(seconds: 2), () {
        if (mounted) _check();
      });
      return;
    }
    _open = true;
    unawaited(
      showSurpriseNotice(context).whenComplete(() {
        _open = false;
        // La hoja solo se cierra al aceptar. Solo se vuelve a mirar si el
        // motor lo pidió de nuevo mientras estaba abierta.
        final again = _again;
        _again = false;
        if (again && mounted) _schedule();
      }),
    );
  }

  /// Si lo de más arriba es una hoja o un diálogo y no una pantalla.
  bool _overlayOnTop(NavigatorState navigator) {
    Route<dynamic>? top;
    navigator.popUntil((route) {
      top = route;
      return true;
    });
    return top != null && top is! PageRoute;
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<SurpriseMigrationStatus>(surpriseMigrationStatusProvider, (
      _,
      next,
    ) {
      if (next == SurpriseMigrationStatus.noticeRequired) _schedule();
    });
    return widget.child;
  }
}

/// La hoja abierta en cada navegador raíz (atada a él, para que un navegador
/// desmontado no deje a nadie esperando).
final Expando<Future<bool>> _showing = Expando<Future<bool>>('surprise notice');

/// Abre la hoja del aviso y devuelve si se aceptó. Solo se cierra al aceptar.
/// Si ya hay una abierta (por ejemplo, la del escuchador global y la del
/// emparejamiento a la vez), devuelve la misma en lugar de apilar otra.
Future<bool> showSurpriseNotice(BuildContext context) {
  final navigator = Navigator.of(context, rootNavigator: true);
  final open = _showing[navigator];
  if (open != null) return open;
  final next =
      showRegalosSheet<bool>(
        context,
        flat: true,
        isScrollControlled: true,
        useSafeArea: true,
        isDismissible: false,
        enableDrag: false,
        builder: (_) => const SurpriseNoticeSheet(),
      ).then((accepted) => accepted ?? false).whenComplete(() {
        _showing[navigator] = null;
      });
  return _showing[navigator] = next;
}

enum _Step { notice, details }

/// La hoja del aviso: qué cambia, «Aceptar y continuar» y «Más información»,
/// que abre en la misma hoja la explicación de privacidad de siempre.
class SurpriseNoticeSheet extends ConsumerStatefulWidget {
  /// Crea la hoja.
  const SurpriseNoticeSheet({super.key});

  @override
  ConsumerState<SurpriseNoticeSheet> createState() =>
      _SurpriseNoticeSheetState();
}

class _SurpriseNoticeSheetState extends ConsumerState<SurpriseNoticeSheet> {
  _Step _step = _Step.notice;
  bool _back = false;
  bool _busy = false;
  bool _failed = false;

  void _go(_Step step, {bool back = false}) => setState(() {
    _step = step;
    _back = back;
  });

  Future<void> _accept() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    final navigator = Navigator.of(context);
    try {
      await ref
          .read(syncControllerProvider.notifier)
          .acceptSurpriseMigrationNotice();
    } on Object {
      // Si no se pudo guardar, la hoja sigue abierta: no hay otra manera de
      // cerrarla, y así no se da por aceptado lo que no consta.
      if (mounted) {
        setState(() {
          _busy = false;
          _failed = true;
        });
      }
      return;
    }
    if (navigator.mounted) navigator.pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final backLabel = l10n.backTo(l10n.surprisesV4NoticeTitle);
    final List<Widget> children;
    switch (_step) {
      case _Step.notice:
        children = [
          SheetHeading(title: l10n.surprisesV4NoticeTitle),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  l10n.surprisesV4NoticeBody,
                  key: const ValueKey<String>('surprise-notice-body'),
                  style: t.styles.body.copyWith(color: t.textSecondary),
                ),
                if (_failed) ...[
                  const SizedBox(height: 12),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      l10n.surprisesV4NoticeFailed,
                      key: const ValueKey<String>('surprise-notice-failed'),
                      style: t.styles.body.copyWith(color: t.danger),
                    ),
                  ),
                ],
                const SizedBox(height: 20),
                FilledButton(
                  key: const ValueKey<String>('surprise-notice-accept'),
                  style: regalosDialogPrimaryStyle(t),
                  onPressed: _busy ? null : _accept,
                  child: Text(l10n.surprisesV4NoticeAccept),
                ),
                const SizedBox(height: 8),
                TextButton(
                  key: const ValueKey<String>('surprise-notice-more'),
                  style: TextButton.styleFrom(
                    foregroundColor: t.text,
                    minimumSize: const Size(44, 48),
                  ),
                  onPressed: _busy ? null : () => _go(_Step.details),
                  child: Text(l10n.surprisesV4NoticeLearnMore),
                ),
              ],
            ),
          ),
        ];
      case _Step.details:
        children = [
          SheetHeading(
            title: l10n.devicesPrivacyTitle,
            backLabel: backLabel,
            onBack: () => _go(_Step.notice, back: true),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  l10n.syncPrivacyNote,
                  key: const ValueKey<String>('surprise-notice-privacy'),
                  style: t.styles.body.copyWith(color: t.textSecondary),
                ),
                const SizedBox(height: 16),
                OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: t.text,
                    minimumSize: const Size(44, 48),
                    side: BorderSide(color: t.controlBorder),
                    shape: const RoundedRectangleBorder(
                      borderRadius: RegalosShape.button,
                    ),
                  ),
                  onPressed: () => _go(_Step.notice, back: true),
                  child: Text(l10n.actionBack),
                ),
              ],
            ),
          ),
        ];
    }
    return PopScope(
      canPop: false,
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 12),
          child: SheetSteps(
            step: _step,
            back: _back,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ),
      ),
    );
  }
}
