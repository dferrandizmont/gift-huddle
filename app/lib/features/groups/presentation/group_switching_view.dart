/// La pantalla mientras se cambia de grupo: solo nombres, nunca personas ni
/// regalos de ninguno de los dos. Atrás no hace nada hasta que termina.
library;

import 'package:flutter/material.dart';

import '../../../core/theme/regalos_motion.dart';
import '../../../core/theme/regalos_shape.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../l10n/app_localizations.dart';
import 'group_widgets.dart';

/// En qué va el cambio.
enum GroupSwitchStep {
  /// Guardando el grupo que se deja.
  saving,

  /// Intentando enviar lo pendiente del que se deja.
  sending,

  /// Abriendo el elegido.
  opening,
}

/// Cambiando a [name].
class GroupSwitchingView extends StatelessWidget {
  /// Crea la pantalla.
  const GroupSwitchingView({
    super.key,
    required this.name,
    this.leavingName,
    this.step = GroupSwitchStep.opening,
  });

  /// El grupo que se abre.
  final String name;

  /// El que se deja; sin él (se acaba de quitar) solo se dice que se abre.
  final String? leavingName;

  /// En qué va.
  final GroupSwitchStep step;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final motion = RegalosMotion.of(context);
    final leaving = leavingName;
    final title = l10n.groupsSwitchingTitle(name);
    final detail = switch (step) {
      GroupSwitchStep.saving when leaving != null => l10n.groupsSwitchingSaving(
        leaving,
      ),
      GroupSwitchStep.sending when leaving != null =>
        l10n.groupsSwitchingSending(leaving),
      _ => l10n.groupsSwitchingWait,
    };
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        GroupMark(name, big: true),
        const SizedBox(height: 16),
        Text(
          title,
          textAlign: TextAlign.center,
          style: t.styles.screenTitleSmall,
        ),
        const SizedBox(height: 4),
        AnimatedSwitcher(
          duration: RegalosMotion.fade,
          child: Text(
            detail,
            key: ValueKey<String>(detail),
            textAlign: TextAlign.center,
            style: t.styles.meta,
          ),
        ),
        const SizedBox(height: 20),
        // Con «Reducir movimiento» no hay barra que vaya y venga.
        SizedBox(
          width: 120,
          height: 3,
          child: motion.reduce
              ? null
              : ExcludeSemantics(
                  child: LinearProgressIndicator(
                    minHeight: 3,
                    borderRadius: RegalosShape.bar,
                    color: t.ink,
                    backgroundColor: t.track,
                  ),
                ),
        ),
      ],
    );
    return PopScope(
      canPop: false,
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(32),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: Semantics(
                  container: true,
                  liveRegion: true,
                  label: '$title. $detail',
                  excludeSemantics: true,
                  child: TweenAnimationBuilder<double>(
                    tween: Tween<double>(begin: 0, end: 1),
                    duration: motion.duration(RegalosSprings.snapDuration),
                    curve: motion.curve(RegalosCurves.snap),
                    child: content,
                    builder: (context, v, child) => Opacity(
                      opacity: v.clamp(0.0, 1.0),
                      child: Transform.translate(
                        offset: Offset(0, motion.reduce ? 0 : 12 * (1 - v)),
                        child: child,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
