import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/layout/content_width.dart';
import '../../../core/layout/window_class.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../family/application/family_controller.dart';
import '../../family/application/self_recipient_provider.dart';
import '../../web_device/application/web_app_provider.dart';
import '../../../l10n/app_localizations.dart';
import 'identity_rules_ui.dart';
import 'person_picker.dart';
import 'who_are_you_step.dart';

/// Si este móvil tiene que decir quién es antes de seguir: la familia ya usa
/// las reglas sin aprobaciones (RG 4) y este móvil no es de nadie.
///
/// Pasa tras el corte en un móvil que estaba en «Nadie». Una vez dicho, la
/// persona queda fija y la pregunta no vuelve.
final selfPersonRequiredProvider = Provider<bool>((ref) {
  if (ref.watch(webAppProvider)) return false;
  if (!ref.watch(identityIsCommon4Provider)) return false;
  if (ref.watch(familyControllerProvider).value?.identity == null) {
    return false;
  }
  final choice = ref.watch(selfPersonSelectionProvider).value;
  return choice != null && choice.canChoose && !choice.fixed;
});

/// Lo que se espera antes de abrir la pantalla: así una elección que se está
/// guardando (el primer uso, un móvil que acaba de entrar) no la hace
/// parpadear. Quien de verdad está en «Nadie» tarda un segundo y medio más.
const Duration _settle = Duration(milliseconds: 1500);

/// «¿Quién eres tú?» tras el corte, para quien estaba en «Nadie» (RG 4): una
/// sola pantalla, sin reglas ni aprobaciones, que no se cierra sin elegir (ni
/// con «atrás») y que tapa la app entera: detrás no se ve ningún regalo. Con
/// una hoja o un diálogo abiertos, espera.
class SelfPersonRequiredListener extends ConsumerStatefulWidget {
  /// Crea el escuchador. [navigatorKey] es el navegador raíz.
  const SelfPersonRequiredListener({
    super.key,
    required this.navigatorKey,
    required this.child,
  });

  /// Navegador raíz: su contexto tiene los textos y abre la pantalla.
  final GlobalKey<NavigatorState> navigatorKey;

  /// La app.
  final Widget child;

  @override
  ConsumerState<SelfPersonRequiredListener> createState() =>
      _SelfPersonRequiredListenerState();
}

class _SelfPersonRequiredListenerState
    extends ConsumerState<SelfPersonRequiredListener> {
  Timer? _timer;
  bool _open = false;

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _schedule([Duration wait = _settle]) {
    _timer?.cancel();
    _timer = Timer(wait, () {
      if (mounted) _check();
    });
  }

  void _check() {
    if (_open || !ref.read(selfPersonRequiredProvider)) return;
    final navigator = widget.navigatorKey.currentState;
    if (navigator == null) {
      _schedule(const Duration(seconds: 1));
      return;
    }
    if (_overlayOnTop(navigator)) {
      _schedule(const Duration(seconds: 2));
      return;
    }
    _open = true;
    unawaited(
      showSelfPersonRequired(navigator).whenComplete(() {
        _open = false;
        if (mounted) _schedule();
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
    ref.listen<bool>(selfPersonRequiredProvider, (_, required) {
      if (required) _schedule();
    });
    return widget.child;
  }
}

/// La pantalla abierta en cada navegador raíz: no se apila otra.
final Expando<Future<void>> _showing = Expando<Future<void>>('who are you');

/// Abre «¿Quién eres tú?» sin salida: solo se cierra al responder. Si ya hay
/// una abierta, devuelve la misma.
Future<void> showSelfPersonRequired(NavigatorState navigator) {
  final open = _showing[navigator];
  if (open != null) return open;
  final next = navigator
      .push<void>(
        MaterialPageRoute<void>(
          fullscreenDialog: true,
          builder: (_) => const SelfPersonRequiredPage(),
        ),
      )
      .whenComplete(() {
        _showing[navigator] = null;
      });
  return _showing[navigator] = next;
}

/// La pantalla: el mismo diseño que los pasos del primer uso (título, la
/// pregunta de siempre y «Continuar» fijo abajo) y, si otro camino ya dejó a
/// este móvil con persona, se cierra sola.
class SelfPersonRequiredPage extends ConsumerStatefulWidget {
  /// Crea la pantalla.
  const SelfPersonRequiredPage({super.key});

  @override
  ConsumerState<SelfPersonRequiredPage> createState() =>
      _SelfPersonRequiredPageState();
}

class _SelfPersonRequiredPageState
    extends ConsumerState<SelfPersonRequiredPage> {
  final PersonPickerController _controller = PersonPickerController();
  bool _closed = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _close() {
    if (_closed || !mounted) return;
    _closed = true;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<bool>(selfPersonRequiredProvider, (_, required) {
      if (!required) _close();
    });
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    return PopScope(
      canPop: false,
      child: Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  child: ContentWidth(
                    maxWidth: RegalosLayout.onboardingColumn,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 32, 20, 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Semantics(
                            header: true,
                            child: Text(
                              l10n.identityWhoTitle,
                              style: t.styles.screenTitle,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            l10n.identityWhoBody,
                            style: t.styles.body.copyWith(
                              color: t.textSecondary,
                            ),
                          ),
                          const SizedBox(height: 16),
                          WhoAreYouStep(
                            controller: _controller,
                            showHeader: false,
                            showContinue: false,
                            onAnswered: _close,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.only(top: 8, bottom: 12),
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: t.separator)),
                ),
                child: ContentWidth(
                  maxWidth: RegalosLayout.onboardingColumn,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        ListenableBuilder(
                          listenable: _controller,
                          builder: (context, _) => FilledButton(
                            key: const ValueKey<String>(
                              'selfPersonRequiredNext',
                            ),
                            onPressed: _controller.canContinue
                                ? () => unawaited(_controller.submit())
                                : null,
                            child: Text(l10n.pairingV2ChooseContinue),
                          ),
                        ),
                      ],
                    ),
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
