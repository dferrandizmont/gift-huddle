import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/theme.dart';

/// What is still to be done, in a strip of its own above the app: [child] gets
/// the room below it, so that no button of any screen is ever under it. It looks
/// like the notices that go by themselves.
class GroupNoticeStrip extends StatelessWidget {
  /// Crea la franja. Sin [text] no ocupa nada.
  const GroupNoticeStrip({
    super.key,
    required this.child,
    this.text,
    this.actionLabel,
    this.onAction,
  });

  /// La app.
  final Widget child;

  /// Lo que falta por hacer.
  final String? text;

  /// Cómo seguir.
  final String? actionLabel;

  /// Sigue.
  final VoidCallback? onAction;

  /// Con el teclado fuera, por debajo de este alto la franja se quita: lo que
  /// queda es para lo que se escribe.
  static const double _typingRoom = 480;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final t = RegalosTokens.of(context);
    final keyboard = media.viewInsets.bottom;
    final shown =
        text != null &&
        (keyboard == 0 || media.size.height - keyboard >= _typingRoom);
    final strip = shown
        ? AnnotatedRegion<SystemUiOverlayStyle>(
            value: Theme.of(context).brightness == Brightness.dark
                ? SystemUiOverlayStyle.light
                : SystemUiOverlayStyle.dark,
            child: ColoredBox(
              color: t.bg,
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(15, 5, 15, 5),
                  child: ConstrainedBox(
                    // Con la letra muy grande y poco alto, el texto se desplaza
                    // dentro y el botón se queda a la vista.
                    constraints: BoxConstraints(
                      maxHeight: math.max(112, media.size.height * 0.5),
                    ),
                    child: _Notice(
                      text: text!,
                      actionLabel: actionLabel!,
                      onAction: onAction!,
                    ),
                  ),
                ),
              ),
            ),
          )
        : const SizedBox(width: double.infinity);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (RegalosMotion.of(context).reduce)
          strip
        else
          AnimatedSize(
            duration: RegalosCurves.foldDuration,
            curve: RegalosCurves.fold,
            alignment: Alignment.topCenter,
            child: strip,
          ),
        Expanded(
          // Un nodo propio para la app: el velo de una hoja o de un diálogo
          // calla para el lector de pantalla todo lo pintado antes que él hasta
          // el primer nodo que lo contiene, y sin este callaría la franja.
          child: Semantics(
            container: true,
            explicitChildNodes: true,
            child: LayoutBuilder(
              builder: (context, room) {
                // Lo que la franja ha quitado por arriba: la barra de estado ya
                // no cae sobre la app.
                final taken = math.max(0.0, media.size.height - room.maxHeight);
                EdgeInsets below(EdgeInsets insets) =>
                    insets.copyWith(top: math.max(0.0, insets.top - taken));
                return MediaQuery(
                  data: media.copyWith(
                    size: Size(media.size.width, media.size.height - taken),
                    padding: below(media.padding),
                    viewPadding: below(media.viewPadding),
                  ),
                  child: child,
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

/// El aviso, con los colores, la forma y la letra de los demás.
class _Notice extends StatelessWidget {
  const _Notice({
    required this.text,
    required this.actionLabel,
    required this.onAction,
  });

  final String text;
  final String actionLabel;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final notices = theme.snackBarTheme;
    final label = TextPainter(
      text: TextSpan(text: actionLabel, style: theme.textTheme.labelLarge),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final actionWidth = label.width + 32;
    label.dispose();
    final message = SingleChildScrollView(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Semantics(
        container: true,
        liveRegion: true,
        child: Text(text, style: notices.contentTextStyle),
      ),
    );
    final action = TextButton(
      onPressed: onAction,
      style: TextButton.styleFrom(
        foregroundColor: notices.actionTextColor,
        minimumSize: const Size(48, 48),
      ),
      child: Text(actionLabel),
    );
    return Material(
      color: notices.backgroundColor,
      shape: notices.shape,
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 4, 8, 4),
        child: LayoutBuilder(
          builder: (context, room) {
            final beside = actionWidth <= room.maxWidth * 0.35;
            // Una sola caja que cambia de eje: al girar el móvil o cambiar la
            // letra no se rehace nada, y el lector de pantalla no repite el
            // aviso ni se pierde el foco del botón.
            return Flex(
              direction: beside ? Axis.horizontal : Axis.vertical,
              mainAxisSize: beside ? MainAxisSize.max : MainAxisSize.min,
              crossAxisAlignment: beside
                  ? CrossAxisAlignment.center
                  : CrossAxisAlignment.stretch,
              children: [
                Flexible(
                  fit: beside ? FlexFit.tight : FlexFit.loose,
                  child: message,
                ),
                SizedBox(width: beside ? 8 : 0),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  widthFactor: beside ? 1 : null,
                  heightFactor: 1,
                  child: action,
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
