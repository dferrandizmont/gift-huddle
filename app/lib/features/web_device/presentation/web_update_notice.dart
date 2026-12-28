import 'package:flutter/material.dart';

import '../../../app/root_navigator.dart';
import '../../../core/layout/window_class.dart';
import '../../../core/theme/regalos_motion.dart';
import '../../../core/theme/regalos_shape.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/settings_icons.dart';
import '../../../core/widgets/stroke_icon.dart';
import '../../../l10n/app_localizations.dart';
import '../application/web_version_check.dart';
import 'web_version_label.dart';

/// Las claves del fundido y del desplazamiento de la entrada (para las
/// pruebas).
@visibleForTesting
const Key webUpdateNoticeFadeKey = ValueKey<String>('webUpdateNoticeFade');

/// Ver [webUpdateNoticeFadeKey].
@visibleForTesting
const Key webUpdateNoticeRiseKey = ValueKey<String>('webUpdateNoticeRise');

/// Dónde flota el aviso de versión nueva.
enum WebUpdatePlacement {
  /// Abajo y centrado. En un móvil, sobre la barra inferior de navegación.
  bottom,

  /// Arriba y centrado: la pantalla de bloqueo, que lleva el teclado del PIN
  /// abajo.
  top,
}

/// Pone el aviso de «Hay una versión nueva» flotando sobre [child] (el
/// navegador de la app o la pantalla de bloqueo), con el tema y los textos del
/// `MaterialApp` que lo contiene: se monta en su `builder`.
///
/// Solo ocupa el espacio de la tarjeta; el resto deja pasar los toques.
class WebUpdateNoticeLayer extends StatelessWidget {
  /// Lo que ocupa el botón «+» de las pantallas del móvil sobre la barra
  /// inferior: 16 de margen, 56 de alto y 16 de aire.
  static const double fabZone = 88;

  /// Crea la capa.
  const WebUpdateNoticeLayer({
    super.key,
    required this.check,
    required this.child,
    this.placement = WebUpdatePlacement.bottom,
    this.versionLabel = false,
    this.routes,
  });

  /// Las rutas del navegador de debajo: con una hoja o un diálogo abiertos, el
  /// aviso espera. Sin ellas, no espera a nada.
  final RouteClosingObserver? routes;

  /// Si lleva también la versión abierta abajo a la izquierda (la pantalla de
  /// bloqueo; la de la app va en el pie del raíl y de la barra lateral).
  final bool versionLabel;

  /// El avisador de la página.
  final WebVersionCheck check;

  /// Lo que hay debajo.
  final Widget child;

  /// Arriba o abajo.
  final WebUpdatePlacement placement;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned.fill(child: child),
        if (versionLabel) Positioned.fill(child: WebVersionLabel(check: check)),
        Positioned.fill(
          child: _UpdateNoticeHost(
            check: check,
            placement: placement,
            routes: routes,
          ),
        ),
      ],
    );
  }
}

class _UpdateNoticeHost extends StatefulWidget {
  const _UpdateNoticeHost({
    required this.check,
    required this.placement,
    required this.routes,
  });

  final WebVersionCheck check;
  final WebUpdatePlacement placement;
  final RouteClosingObserver? routes;

  @override
  State<_UpdateNoticeHost> createState() => _UpdateNoticeHostState();
}

class _UpdateNoticeHostState extends State<_UpdateNoticeHost>
    with SingleTickerProviderStateMixin {
  // 0 = fuera, 1 = en su sitio. Cada animación lleva su curva dentro.
  late final AnimationController _enter = AnimationController(
    vsync: this,
    // Se anima en los tests y en la web aunque el sistema pida menos: lo que
    // cambia con «Reducir movimiento» es la duración y el desplazamiento.
    animationBehavior: AnimationBehavior.preserve,
  );
  bool _mounted = false;

  /// Hay una hoja o un diálogo abiertos: abajo taparía sus botones, así que
  /// el aviso espera a que se cierren. Arriba (pantalla de bloqueo) no tapa.
  bool _covered = false;

  bool get _visible => widget.check.visible && !_covered;

  @override
  void initState() {
    super.initState();
    widget.check.addListener(_sync);
    widget.routes?.addListener(_onRoutes);
    _covered = _popupOnTop();
    _mounted = _visible;
    if (_mounted) _enter.value = 1;
  }

  bool _popupOnTop() {
    final route = widget.routes?.topRoute;
    return widget.placement == WebUpdatePlacement.bottom &&
        route is PopupRoute &&
        route.isActive;
  }

  // El navegador puede avisar a mitad de un build: se mira al acabar.
  void _onRoutes() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final covered = _popupOnTop();
      if (covered == _covered) return;
      _covered = covered;
      _sync();
      setState(() {});
    });
  }

  @override
  void didUpdateWidget(_UpdateNoticeHost old) {
    super.didUpdateWidget(old);
    if (old.routes != widget.routes) {
      old.routes?.removeListener(_onRoutes);
      widget.routes?.addListener(_onRoutes);
      _onRoutes();
    }
    if (old.check != widget.check) {
      old.check.removeListener(_sync);
      widget.check.addListener(_sync);
      _sync();
    }
  }

  @override
  void dispose() {
    widget.check.removeListener(_sync);
    widget.routes?.removeListener(_onRoutes);
    _enter.dispose();
    super.dispose();
  }

  void _sync() {
    if (!mounted) return;
    final motion = RegalosMotion.of(context);
    if (_visible) {
      if (!_mounted) setState(() => _mounted = true);
      _enter.animateTo(
        1,
        duration: motion.duration(RegalosSprings.snapDuration),
        curve: motion.curve(RegalosCurves.snap),
      );
    } else if (_mounted) {
      _enter
          .animateBack(
            0,
            duration: motion.duration(RegalosCurves.sheetExitDuration),
            curve: motion.curve(RegalosCurves.sheetExit),
          )
          .whenComplete(() {
            if (mounted && !_visible) {
              setState(() => _mounted = false);
            }
          });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_mounted) return const SizedBox.shrink();
    final motion = RegalosMotion.of(context);
    final media = MediaQuery.of(context);
    final top = widget.placement == WebUpdatePlacement.top;
    // Con el botón «+» abajo a la derecha (móvil y tablet en vertical) el aviso
    // queda por encima de su zona: 16 de margen, 56 de alto y 16 de aire; en el
    // móvil, además, sobre la barra inferior (68). Con dos paneles (840 o más)
    // no hay «+» flotante.
    final window = WindowClass.of(context);
    final clearance = top
        ? 0.0
        : switch (window) {
            WindowClass.compact =>
              RegalosSizes.navBarHeight + WebUpdateNoticeLayer.fabZone,
            WindowClass.medium => WebUpdateNoticeLayer.fabZone,
            WindowClass.expanded => 0.0,
          };
    final edge = MediaQuery.sizeOf(context).width < 480 ? 12.0 : 24.0;
    return Align(
      alignment: top ? Alignment.topCenter : Alignment.bottomCenter,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          edge + media.viewPadding.left,
          edge + (top ? media.viewPadding.top : 0),
          edge + media.viewPadding.right,
          edge + (top ? 0 : media.viewPadding.bottom + clearance),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: AnimatedBuilder(
            animation: _enter,
            builder: (context, child) {
              final v = _enter.value;
              final rise = motion.reduce ? 0.0 : (1 - v) * 16;
              return IgnorePointer(
                ignoring: !_visible,
                child: Opacity(
                  key: webUpdateNoticeFadeKey,
                  opacity: v.clamp(0.0, 1.0),
                  child: Transform.translate(
                    key: webUpdateNoticeRiseKey,
                    offset: Offset(0, top ? -rise : rise),
                    child: child,
                  ),
                ),
              );
            },
            child: _UpdateCard(check: widget.check),
          ),
        ),
      ),
    );
  }
}

class _UpdateCard extends StatelessWidget {
  const _UpdateCard({required this.check});

  final WebVersionCheck check;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final iconSize = MediaQuery.textScalerOf(context).scale(18);
    return Semantics(
      container: true,
      liveRegion: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: t.sheet,
          borderRadius: RegalosShape.card,
          border: Border.all(color: t.isDark ? t.sheetEdge : t.separator),
          boxShadow: [
            BoxShadow(
              color: t.shadow.withValues(alpha: t.isDark ? 0.5 : 0.14),
              blurRadius: 24,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: Material(
          type: MaterialType.transparency,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 10, 8),
            child: ListenableBuilder(
              listenable: check,
              builder: (context, _) {
                final busy = check.reloading;
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          width: iconSize + 14,
                          height: iconSize + 14,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: t.soft,
                            borderRadius: RegalosShape.chip,
                          ),
                          child: StrokeIcon(
                            SettingsIcons.refresh,
                            size: iconSize,
                            color: t.textOnSoft,
                            strokeWidth: 1.9,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.only(top: 5, right: 4),
                            child: Text(
                              l10n.webUpdateAvailable,
                              style: t.styles.label,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (check.blocked) ...[
                      const SizedBox(height: 8),
                      Padding(
                        padding: const EdgeInsets.only(left: 44, right: 4),
                        child: Text(
                          l10n.webUpdateBlocked,
                          style: t.styles.meta,
                        ),
                      ),
                    ],
                    const SizedBox(height: 4),
                    Align(
                      alignment: Alignment.centerRight,
                      child: Wrap(
                        alignment: WrapAlignment.end,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 4,
                        runSpacing: 4,
                        children: [
                          TextButton(
                            onPressed: busy ? null : check.dismiss,
                            child: Text(l10n.webUpdateLater),
                          ),
                          FilledButton(
                            onPressed: busy ? null : check.update,
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(44, 44),
                            ),
                            child: Text(l10n.webUpdateAction),
                          ),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
