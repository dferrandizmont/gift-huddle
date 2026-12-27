import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'board_editor_host.dart';

class _StepIntent extends Intent {
  const _StepIntent(this.delta);

  final int delta;
}

class _PageIntent extends Intent {
  const _PageIntent(this.delta);

  final int delta;
}

class _MoveIntent extends Intent {
  const _MoveIntent(this.delta);

  final int delta;
}

class _OpenIntent extends Intent {
  const _OpenIntent();
}

class _NewIntent extends Intent {
  const _NewIntent();
}

class _EscapeIntent extends Intent {
  const _EscapeIntent();
}

/// Los atajos del tablero de la web de escritorio
/// (la guía de diseño de escritorio, L6): ↑ y ↓ recorren los
/// regalos de la pantalla (los carriles de «Hoy» o la tabla de una persona; con
/// el editor abierto, el editor sigue a la marca), Intro abre el marcado,
/// Alt + ↑ y Alt + ↓ cambian de persona en la barra lateral, Ctrl o Cmd
/// con ← y → pasan el regalo marcado al carril anterior o al siguiente, N abre
/// «Nuevo regalo» y Esc cierra el editor (o quita la marca).
///
/// Ninguno actúa mientras se escribe en un campo. ↑, ↓ e Intro tampoco actúan
/// con el foco dentro del editor ni de un diálogo u hoja.
///
/// Valen también cuando el foco se ha quedado por encima del tablero (tras
/// pulsar una sección de la barra lateral, cerrar el editor o pinchar en un
/// hueco del panel después de escribir). Lo que pasa con un editor con cambios
/// sin guardar lo decide su panel, venga de donde venga la tecla.
class BoardKeyboard extends StatefulWidget {
  /// Crea los atajos.
  const BoardKeyboard({
    super.key,
    required this.onStep,
    required this.onPage,
    required this.onMove,
    required this.moveEnabled,
    required this.onOpen,
    required this.onNew,
    required this.onEscape,
    required this.escapeEnabled,
    required this.openEnabled,
    required this.child,
  });

  /// ↑ (-1) y ↓ (1): el regalo de al lado.
  final ValueChanged<int> onStep;

  /// Alt + ↑ (-1) y Alt + ↓ (1): la persona de al lado.
  final ValueChanged<int> onPage;

  /// Ctrl o Cmd con ← (-1) y → (1): pasa el regalo marcado al carril de al
  /// lado.
  final ValueChanged<int> onMove;

  /// Si hay un regalo marcado que mover de carril.
  final bool Function() moveEnabled;

  /// Intro: abre el regalo marcado.
  final VoidCallback onOpen;

  /// N.
  final VoidCallback onNew;

  /// Esc.
  final VoidCallback onEscape;

  /// Si Esc tiene algo que cerrar (el editor abierto o una marca).
  final bool Function() escapeEnabled;

  /// Si hay un regalo marcado que abrir con Intro.
  final bool Function() openEnabled;

  final Widget child;

  @override
  State<BoardKeyboard> createState() => _BoardKeyboardState();
}

class _BoardKeyboardState extends State<BoardKeyboard> {
  static const Map<ShortcutActivator, Intent>
  _shortcuts = <ShortcutActivator, Intent>{
    SingleActivator(LogicalKeyboardKey.arrowUp): _StepIntent(-1),
    SingleActivator(LogicalKeyboardKey.arrowDown): _StepIntent(1),
    SingleActivator(LogicalKeyboardKey.arrowUp, alt: true): _PageIntent(-1),
    SingleActivator(LogicalKeyboardKey.arrowDown, alt: true): _PageIntent(1),
    SingleActivator(LogicalKeyboardKey.arrowLeft, control: true): _MoveIntent(
      -1,
    ),
    SingleActivator(LogicalKeyboardKey.arrowRight, control: true): _MoveIntent(
      1,
    ),
    SingleActivator(LogicalKeyboardKey.arrowLeft, meta: true): _MoveIntent(-1),
    SingleActivator(LogicalKeyboardKey.arrowRight, meta: true): _MoveIntent(1),
    SingleActivator(LogicalKeyboardKey.enter): _OpenIntent(),
    SingleActivator(LogicalKeyboardKey.keyN): _NewIntent(),
    SingleActivator(LogicalKeyboardKey.escape): _EscapeIntent(),
  };

  /// Sin nodo de accesibilidad propio, y sin pedir el foco: solo recoge las
  /// teclas que le llegan de dentro.
  final FocusNode _node = FocusNode(
    debugLabel: 'BoardKeyboard',
    skipTraversal: true,
    canRequestFocus: false,
  );

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addEarlyKeyEventHandler(_onStrayKey);
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_onStrayKey);
    _node.dispose();
    super.dispose();
  }

  /// Las teclas con el foco por encima del tablero, donde los atajos no las
  /// verían. Va antes que los del sistema (que se quedarían las flechas); con
  /// el foco dentro del tablero, en un diálogo o en una hoja no hace nada.
  KeyEventResult _onStrayKey(KeyEvent event) {
    final context = _node.context;
    final focus = FocusManager.instance.primaryFocus;
    if (context == null || focus == null || !_node.ancestors.contains(focus)) {
      return KeyEventResult.ignored;
    }
    for (final MapEntry(key: activator, value: intent) in _shortcuts.entries) {
      if (!activator.accepts(event, HardwareKeyboard.instance)) {
        continue;
      }
      final action = Actions.maybeFind<Intent>(context, intent: intent);
      if (action == null || !action.isEnabled(intent)) {
        return KeyEventResult.ignored;
      }
      Actions.of(context).invokeAction(action, intent, context);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  static bool _typing() {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null) {
      return false;
    }
    return context.widget is EditableText ||
        context.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  /// Si el foco está en un sitio donde las flechas son del tablero: en
  /// ninguna parte en concreto o en cualquier control que no sea del editor
  /// ni de un diálogo o una hoja.
  static bool _boardFocus() {
    final focus = FocusManager.instance.primaryFocus;
    if (focus == null || focus is FocusScopeNode) {
      return true;
    }
    final context = focus.context;
    if (context == null || !context.mounted) {
      return true;
    }
    if (BoardEditorMarker.isInside(context)) {
      return false;
    }
    return ModalRoute.of(context) is! PopupRoute;
  }

  /// Si el foco no está en ningún control en concreto (Intro, en un botón, es
  /// del botón).
  static bool _noControl() {
    final focus = FocusManager.instance.primaryFocus;
    return focus == null || focus is FocusScopeNode;
  }

  @override
  Widget build(BuildContext context) {
    return Shortcuts(
      includeSemantics: false,
      shortcuts: _shortcuts,
      child: Actions(
        actions: <Type, Action<Intent>>{
          _StepIntent: _Guarded<_StepIntent>(
            enabled: (_) => !_typing() && _boardFocus(),
            onInvoke: (intent) => widget.onStep(intent.delta),
          ),
          _PageIntent: _Guarded<_PageIntent>(
            enabled: (_) => !_typing() && _boardFocus(),
            onInvoke: (intent) => widget.onPage(intent.delta),
          ),
          _MoveIntent: _Guarded<_MoveIntent>(
            enabled: (_) => !_typing() && _boardFocus() && widget.moveEnabled(),
            onInvoke: (intent) => widget.onMove(intent.delta),
          ),
          _OpenIntent: _Guarded<_OpenIntent>(
            enabled: (_) => !_typing() && _noControl() && widget.openEnabled(),
            onInvoke: (_) => widget.onOpen(),
          ),
          _NewIntent: _Guarded<_NewIntent>(
            enabled: (_) => !_typing(),
            onInvoke: (_) => widget.onNew(),
          ),
          _EscapeIntent: _Guarded<_EscapeIntent>(
            enabled: (_) => widget.escapeEnabled(),
            onInvoke: (_) => widget.onEscape(),
          ),
        },
        child: Focus(
          focusNode: _node,
          includeSemantics: false,
          skipTraversal: true,
          canRequestFocus: false,
          child: widget.child,
        ),
      ),
    );
  }
}

class _Guarded<T extends Intent> extends Action<T> {
  _Guarded({required this.enabled, required this.onInvoke});

  final bool Function(T intent) enabled;
  final void Function(T intent) onInvoke;

  @override
  bool isEnabled(T intent) => enabled(intent);

  @override
  Object? invoke(T intent) {
    onInvoke(intent);
    return null;
  }
}
