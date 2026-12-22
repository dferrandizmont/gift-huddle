import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/app_info.dart';
import '../../../core/platform/external_link.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/confirm_dialog.dart';
import '../../../core/widgets/regalos_snack_bar.dart';
import '../../../l10n/app_localizations.dart';
import '../application/web_app_provider.dart';
import '../application/web_device_providers.dart';

/// El aviso de privacidad previo a RG 4 (ADR 0011), en la web.
///
/// Mientras `privacyNoticeRequired` es cierto, enseña un diálogo modal con el
/// texto de «Cómo se guardan las sorpresas»: lo que reciben los dispositivos de
/// la familia, lo que oculta la app y lo que no puede leer el servidor. **El
/// mismo texto y el mismo momento para toda persona**: ni cambia con las
/// sorpresas que haya ni dice si las hay.
///
/// No se cierra con Esc, atrás ni tocando fuera: la web no anuncia el formato 4
/// hasta que se acepta. Se abre sobre la raíz de la navegación, así que lo
/// tapa todo (también el panel del editor del tablero). Si la sesión se
/// bloquea o se desmonta, se retira con ella: el aviso no es un secreto, pero
/// no puede quedar encima de la pantalla del PIN ni aceptarse sin sesión.
///
/// Fuera de la web no hace nada.
class WebPrivacyNoticeHost extends ConsumerStatefulWidget {
  /// Crea el anfitrión del aviso.
  const WebPrivacyNoticeHost({super.key});

  @override
  ConsumerState<WebPrivacyNoticeHost> createState() =>
      _WebPrivacyNoticeHostState();
}

class _WebPrivacyNoticeHostState extends ConsumerState<WebPrivacyNoticeHost> {
  Route<void>? _route;
  bool _closing = false;

  /// La aceptación ya está guardada, pero el estado de la web (que se recarga
  /// aparte) puede tardar en decirlo: mientras tanto el aviso no vuelve.
  bool _accepted = false;

  @override
  void initState() {
    super.initState();
    _syncAfterFrame();
  }

  /// Abre o retira el diálogo según lo que falte, fuera de la fase de
  /// construcción (una ruta no se empuja ni se quita mientras se construye).
  void _syncAfterFrame() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _closing) return;
      if (!_required) {
        _accepted = false;
        _hide();
      } else if (!_accepted) {
        _show();
      }
    });
  }

  bool get _required =>
      ref.read(webAppProvider) &&
      ref.read(webDeviceStateProvider).privacyNoticeRequired;

  @override
  void dispose() {
    _closing = true;
    final route = _route;
    if (route != null) {
      // Fuera de la fase de desmontaje: quitar una ruta toca el `Navigator`.
      final navigator = route.navigator;
      scheduleMicrotask(() {
        if (route.isActive) navigator?.removeRoute(route);
      });
    }
    super.dispose();
  }

  void _show() {
    if (_route != null || _closing || !mounted) return;
    // Se leen aquí: el diálogo va en la raíz de la navegación y no tiene por
    // qué colgar del mismo `ProviderScope`.
    final accept = ref.read(webPrivacyNoticeAcceptProvider);
    final opener = ref.read(externalLinkOpenerProvider);
    unawaited(
      showRegalosDialog<void>(
        context,
        avoidKeyboard: false,
        builder: (dialogContext) {
          // Mientras se cierra también se reconstruye: ya no es el actual.
          final route = ModalRoute.of(dialogContext) as Route<void>?;
          if (route?.isActive ?? false) _route = route;
          return WebPrivacyNoticeDialog(
            accept: () async {
              await accept();
              _accepted = true;
            },
            opener: opener,
          );
        },
      ).then((_) {
        _route = null;
        // Retirado por otra cosa (un cierre de ventanas por un cambio de
        // identidad): si sigue faltando, vuelve en el siguiente cuadro.
        if (!_closing && mounted) _syncAfterFrame();
      }),
    );
  }

  void _hide() {
    final route = _route;
    if (route != null && route.isActive) {
      route.navigator?.removeRoute(route);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!ref.watch(webAppProvider)) return const SizedBox.shrink();
    ref.listen<bool>(
      webDeviceStateProvider.select((s) => s.privacyNoticeRequired),
      (previous, required) => _syncAfterFrame(),
    );
    return const SizedBox.shrink();
  }
}

/// El diálogo del aviso: título, texto, «Más información» y «Aceptar y
/// continuar». [accept] guarda la aceptación (el motor la persiste en la
/// bóveda cifrada); mientras guarda, el botón queda apagado, y si falla, el
/// aviso sigue ahí para intentarlo otra vez.
class WebPrivacyNoticeDialog extends StatefulWidget {
  /// Crea el diálogo.
  const WebPrivacyNoticeDialog({
    super.key,
    required this.accept,
    required this.opener,
  });

  /// Guarda la aceptación.
  final Future<void> Function() accept;

  /// Abre la política de privacidad fuera de la app.
  final ExternalLinkOpener opener;

  @override
  State<WebPrivacyNoticeDialog> createState() => _WebPrivacyNoticeDialogState();
}

class _WebPrivacyNoticeDialogState extends State<WebPrivacyNoticeDialog> {
  bool _busy = false;

  /// Abre la política en el idioma de la app; si no se puede, copia el enlace.
  Future<void> _learnMore() async {
    final l10n = AppLocalizations.of(context);
    final url = privacyPolicyUrl(l10n.localeName).toString();
    if (await widget.opener.open(url)) return;
    await Clipboard.setData(ClipboardData(text: url));
    if (mounted) {
      showRegalosSnackBar(
        context,
        SnackBar(content: Text(l10n.aboutPrivacyPolicyCopied)),
      );
    }
  }

  Future<void> _accept() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.accept();
      // Si el estado llegó antes, el anfitrión ya lo ha retirado.
      if (mounted && (ModalRoute.of(context)?.isActive ?? false)) {
        Navigator.of(context).pop();
      }
    } on Object {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    return PopScope(
      canPop: false,
      child: Semantics(
        namesRoute: true,
        label: l10n.surprisesV4NoticeTitle,
        child: RegalosDialogSurface(
          scrollable: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(
                  l10n.surprisesV4NoticeTitle,
                  style: t.styles.screenTitleSmall,
                ),
              ),
              const SizedBox(height: 8),
              Text(l10n.surprisesV4NoticeBody, style: t.styles.body),
              const SizedBox(height: 20),
              DialogButtonRow(
                cancelLabel: l10n.surprisesV4NoticeLearnMore,
                confirmLabel: l10n.surprisesV4NoticeAccept,
                cancel: OutlinedButton(
                  style: regalosDialogCancelStyle(t),
                  onPressed: _learnMore,
                  child: Text(l10n.surprisesV4NoticeLearnMore),
                ),
                confirm: FilledButton(
                  style: regalosDialogPrimaryStyle(t),
                  onPressed: _busy ? null : _accept,
                  child: Text(l10n.surprisesV4NoticeAccept),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
