import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/layout/window_class.dart';
import '../../../core/theme/regalos_motion.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../l10n/app_localizations.dart';
import '../application/web_app_provider.dart';
import '../application/web_version_check.dart';
import '../application/web_version_provider.dart';

/// El texto de la versión («1.0.7 (48)»): pequeño y apagado, en una sola línea,
/// con la voz de «Versión 1.0.7 (48)» para el lector de pantalla y un fundido
/// al aparecer.
///
/// Lleva su propio `Material` transparente: fuera de uno (la pantalla de
/// bloqueo y lo que va por encima del navegador no lo tienen) el texto cogería
/// el estilo de aviso de Flutter, con doble subrayado amarillo.
class WebVersionText extends StatelessWidget {
  /// Crea el texto de [version].
  const WebVersionText({super.key, required this.version, this.fit = false});

  /// Lo que se enseña («1.0.7 (48)»).
  final String version;

  /// Si se encoge para caber en un hueco estrecho (el raíl plegado).
  final bool fit;

  /// El alto de la línea.
  static const double height = 14;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final motion = RegalosMotion.of(context);
    final style = t.styles.caption.copyWith(
      fontSize: 11,
      height: height / 11,
      decoration: TextDecoration.none,
    );
    Widget text = Text(version, maxLines: 1, softWrap: false, style: style);
    if (fit) text = FittedBox(fit: BoxFit.scaleDown, child: text);
    return Semantics(
      label: AppLocalizations.of(context).webVersionLabel(version),
      excludeSemantics: true,
      child: Material(
        type: MaterialType.transparency,
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(begin: 0, end: 1),
          duration: motion.duration(RegalosMotion.fade),
          builder: (context, opacity, child) =>
              Opacity(opacity: opacity, child: child),
          child: text,
        ),
      ),
    );
  }
}

/// La versión abierta abajo a la izquierda de la pantalla de bloqueo (la de la
/// app la lleva el pie del raíl y de la barra lateral: [WebVersionLine]).
///
/// Sale de la misma lectura con la que el avisador de versión nueva sabe qué
/// versión es esta: mientras no se sepa, no se ve nada. No recibe toques. En
/// una ventana compacta (móvil, también apaisado) no hay sitio sin tapar el
/// teclado del PIN, así que no se muestra.
class WebVersionLabel extends StatelessWidget {
  /// Crea la etiqueta.
  const WebVersionLabel({super.key, required this.check});

  /// El avisador de la página, que guarda la versión.
  final WebVersionCheck check;

  /// El margen a los bordes de la ventana.
  static const double margin = 8;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: check,
      builder: (context, _) {
        final version = check.loadedVersion;
        if (version == null || WindowClass.of(context) == WindowClass.compact) {
          return const SizedBox.shrink();
        }
        final media = MediaQuery.of(context);
        return Align(
          alignment: AlignmentDirectional.bottomStart,
          child: Padding(
            padding: EdgeInsetsDirectional.only(
              start: margin + media.viewPadding.left,
              bottom: margin + media.viewPadding.bottom,
            ),
            child: IgnorePointer(child: WebVersionText(version: version)),
          ),
        );
      },
    );
  }
}

/// La versión abierta al pie del raíl lateral y de la barra lateral del
/// tablero, bajo el estado de guardado: una fila propia, así que ni se pisa con
/// «Guardado» ni tapa nada. Fuera de la web, sin versión leída o en una ventana
/// compacta no ocupa nada.
class WebVersionLine extends ConsumerWidget {
  /// Crea la fila. [centered] para el raíl; [compact] es la barra plegada.
  const WebVersionLine({
    super.key,
    this.centered = false,
    this.compact = false,
  });

  /// Si va centrada (el raíl) o a la izquierda (la barra lateral).
  final bool centered;

  /// Con la barra lateral plegada a un raíl, el texto se encoge para caber.
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final check = ref.watch(webVersionCheckProvider);
    if (check == null ||
        !ref.watch(webAppProvider) ||
        WindowClass.of(context) == WindowClass.compact) {
      return const SizedBox.shrink();
    }
    return ListenableBuilder(
      listenable: check,
      builder: (context, _) {
        final version = check.loadedVersion;
        if (version == null) return const SizedBox.shrink();
        return Padding(
          padding: EdgeInsets.fromLTRB(
            centered || compact ? 4 : 20,
            0,
            centered || compact ? 4 : 16,
            10,
          ),
          child: Align(
            alignment: centered || compact
                ? Alignment.center
                : AlignmentDirectional.centerStart,
            child: WebVersionText(version: version, fit: centered || compact),
          ),
        );
      },
    );
  }
}
