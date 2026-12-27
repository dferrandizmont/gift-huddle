import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../theme/regalos_motion.dart';
import '../theme/regalos_tokens.dart';
import 'flat_fade.dart';

/// El contenedor de las pestañas (§2.7 de la guía de movimiento):
/// como el `indexedStack` de go_router (todas las ramas montadas, solo la
/// activa a la vista y con animaciones), pero el contenido que llega se
/// funde en [duration] (100 ms) para que no parpadee. Nada se mueve: iOS tampoco
/// anima el cambio de pestaña, y en escritorio cambiar de pestaña tiene que
/// notarse inmediato.
///
/// Lo que ya estaba montado no repite su entrada (su `StaggerScope` o la
/// entrada de sus paneles ya acabaron): solo se funde la pestaña entera. La
/// primera pestaña aparece sin nada. Con «Reducir movimiento» el fundido es de
/// 150 ms. Cambiar el tamaño de la ventana no lo dispara.
///
/// Las ramas que no se ven siguen al día de los datos, pero no del tamaño: se
/// vuelven a medir al volver a ellas ([_HeldWhileHidden]). Lo que se anima al
/// cambiar el ancho no lo hace en ese fotograma ([justReturned]).
class FadingBranchContainer extends StatefulWidget {
  /// Crea el contenedor.
  const FadingBranchContainer({
    super.key,
    required this.currentIndex,
    required this.children,
  });

  /// La rama activa.
  final int currentIndex;

  /// Las ramas, en orden.
  final List<Widget> children;

  /// Lo que dura el fundido de la pestaña que llega.
  static const Duration duration = Duration(milliseconds: 100);

  /// Si la rama de [context] vuelve a verse en este mismo fotograma: lo que
  /// se mide ahora ya tenía que estar así, y quien anima un cambio de ancho lo
  /// pone sin animación (si no, se vería irse lo que había antes de que la
  /// ventana cambiara). Solo se lee: no crea dependencia ni reconstruye nada.
  static bool justReturned(BuildContext context) =>
      context
          .getInheritedWidgetOfExactType<_BranchReturn>()
          ?.state
          ._returning ??
      false;

  @override
  State<FadingBranchContainer> createState() => _FadingBranchContainerState();
}

class _FadingBranchContainerState extends State<FadingBranchContainer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: FadingBranchContainer.duration,
    value: 1,
    animationBehavior: AnimationBehavior.preserve,
  );

  @override
  void didUpdateWidget(FadingBranchContainer old) {
    super.didUpdateWidget(old);
    if (old.currentIndex != widget.currentIndex) {
      _fade
        ..duration = RegalosMotion.of(context).reduce
            ? RegalosMotion.fade
            : FadingBranchContainer.duration
        ..forward(from: 0);
    }
  }

  @override
  void dispose() {
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        for (var i = 0; i < widget.children.length; i++)
          Offstage(
            offstage: i != widget.currentIndex,
            child: TickerMode(
              enabled: i == widget.currentIndex,
              // Todas llevan el mismo envoltorio, para no perder su estado.
              child: _HeldWhileHidden(
                shown: i == widget.currentIndex,
                child: _BranchEntrance(
                  animation: i == widget.currentIndex
                      ? _fade
                      : kAlwaysCompleteAnimation,
                  child: widget.children[i],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// El fundido de una pestaña que llega.
class _BranchEntrance extends StatelessWidget {
  const _BranchEntrance({required this.animation, required this.child});

  final Animation<double> animation;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatingBoundary(
    // Detrás solo está el fondo del armazón: sin capa fuera de pantalla. El
    // contenido no se repinta (cada página tiene su propio límite).
    animation: animation,
    child: FlatFade(
      opacity: animation,
      color: Theme.of(context).extension<RegalosTokens>()?.bg,
      child: child,
    ),
  );
}

/// Una rama escondida conserva el sitio y el `MediaQuery` que tenía al dejar de
/// verse: `Offstage` no la pinta, pero la mediría entera en cada fotograma de
/// un cambio de tamaño (la ventana, el teclado, el editor que empuja el
/// tablero). Al volver a verse recibe los de ahora, en ese mismo fotograma.
class _HeldWhileHidden extends StatefulWidget {
  const _HeldWhileHidden({required this.shown, required this.child});

  final bool shown;
  final Widget child;

  @override
  State<_HeldWhileHidden> createState() => _HeldWhileHiddenState();
}

class _HeldWhileHiddenState extends State<_HeldWhileHidden> {
  MediaQueryData? _held;

  // Solo durante el fotograma en el que vuelve a verse.
  bool _returning = false;

  @override
  void didUpdateWidget(_HeldWhileHidden old) {
    super.didUpdateWidget(old);
    if (widget.shown && !old.shown) {
      _returning = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _returning = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final now = MediaQuery.of(context);
    final data = widget.shown ? now : _held ?? now;
    _held = data;
    return _BranchReturn(
      state: this,
      child: MediaQuery(
        data: data,
        child: _HeldLayout(shown: widget.shown, child: widget.child),
      ),
    );
  }
}

/// Da a la rama el estado que sabe si acaba de volver a verse.
class _BranchReturn extends InheritedWidget {
  const _BranchReturn({required this.state, required super.child});

  final _HeldWhileHiddenState state;

  @override
  bool updateShouldNotify(_BranchReturn old) => false;
}

class _HeldLayout extends SingleChildRenderObjectWidget {
  const _HeldLayout({required this.shown, required super.child});

  final bool shown;

  @override
  _RenderHeldLayout createRenderObject(BuildContext context) =>
      _RenderHeldLayout(shown);

  @override
  void updateRenderObject(BuildContext context, _RenderHeldLayout box) =>
      box.shown = shown;
}

class _RenderHeldLayout extends RenderProxyBox {
  _RenderHeldLayout(this._shown);

  bool _shown;
  set shown(bool value) {
    if (value != _shown) {
      _shown = value;
      markNeedsLayout();
    }
  }

  @override
  void performLayout() {
    final child = this.child;
    // Con el sitio fijado por fuera, la rama es su propio límite de
    // maquetación: lo que cambie dentro se mide sin pasar por aquí.
    if (_shown || child == null || !child.hasSize || !constraints.isTight) {
      super.performLayout();
    } else {
      size = constraints.biggest;
    }
  }
}
