import 'package:flutter/material.dart';

import '../../../core/format/dates.dart';
import '../../../core/motion/success_mark.dart';
import '../../../core/sync/model.dart';
import '../../../core/theme/occasion_theme.dart';
import '../../../core/theme/regalos_motion.dart';
import '../../../core/theme/regalos_shape.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/dot_line.dart';
import '../../../core/widgets/giver_dot.dart';
import '../../../l10n/app_localizations.dart';
import '../../family/presentation/family_texts.dart';
import '../../family/application/deliveries.dart';

/// El cuadrito del color de una ocasión, delante de su nombre.
class OccasionSwatch extends StatelessWidget {
  /// Crea el cuadrito.
  const OccasionSwatch({super.key, required this.occasion});

  /// Su ocasión; `null`, el gris de «Sin ocasión».
  final Occasion? occasion;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final o = occasion;
    final palette = o == null
        ? null
        : t.occasionLook(OccasionTheme.forOccasion(o)).palette;
    final size = MediaQuery.textScalerOf(context).scale(10).clamp(10.0, 18.0);
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: palette == null
              ? t.textSecondary
              : (t.isDark ? palette.tintaD : palette.tinta),
          borderRadius: BorderRadius.circular(RegalosShape.barRadius),
        ),
      ),
    );
  }
}

/// La casilla cuadrada de la hoja de entregas: marcada, sin marcar o, en un
/// grupo, a medias ([value] `null`). Solo se dibuja: tocar y decirlo al lector
/// es de la fila que la lleva.
class TickBox extends StatelessWidget {
  /// Crea la casilla.
  const TickBox({super.key, required this.value});

  /// Marcada, sin marcar o a medias.
  final bool? value;

  /// Lado de la casilla.
  static const double size = 22;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final reduce = RegalosMotion.of(context).reduce;
    final on = value != false;
    return ExcludeSemantics(
      child: AnimatedContainer(
        duration: reduce ? Duration.zero : RegalosMotion.fade,
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: on ? t.fill : t.fill.withValues(alpha: 0),
          borderRadius: BorderRadius.circular(RegalosShape.tinyRadius),
          border: Border.all(color: on ? t.ink : t.ideaStroke, width: 1.75),
        ),
        child: value == null
            ? Center(child: Container(width: 10, height: 2, color: t.onFill))
            : value!
            ? Center(
                child: DrawnCheck(color: t.onFill, size: 16, strokeWidth: 3),
              )
            : null,
      ),
    );
  }
}

/// La línea de debajo de un regalo: en qué está (y para quién) y, con su
/// punto de color, quién lo da. Lo que no cabe baja entero.
class GiftMeta extends StatelessWidget {
  /// Crea la línea.
  const GiftMeta({
    super.key,
    required this.before,
    required this.giverName,
    this.giverColorIndex,
  });

  /// Lo que va antes de quien regala.
  final List<String> before;

  /// Quién lo da.
  final String giverName;

  /// Su color; `null`, sin asignar.
  final int? giverColorIndex;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final style = t.styles.meta;
    final space = MediaQuery.textScalerOf(context).scale(4);
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: space,
      children: [
        for (final part in before) Text('$part${DotLine.glue}', style: style),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            GiverDot(colorIndex: giverColorIndex),
            SizedBox(width: space + 1),
            Flexible(child: Text(giverName, style: style)),
          ],
        ),
      ],
    );
  }
}

/// El nombre de la ocasión con el año de su celebración: «Navidad 2027».
String occasionWithYear(
  AppLocalizations l10n,
  Map<String, Recipient> people,
  Occasion occasion,
  int year,
) => l10n.occasionOfYear(OccasionLabels(l10n, people).of(occasion), year);

/// «Tió · 24 de diciembre», con el año si [withYear] (hay dos celebraciones de
/// la misma ocasión, o ya es de hace mucho).
String celebrationTitle(
  AppLocalizations l10n,
  Map<String, Recipient> people,
  DeliverySection section, {
  required bool withYear,
}) {
  final date = withYear
      ? fullDate(section.date, l10n.localeName)
      : longDayMonth(section.date.month, section.date.day, l10n.localeName);
  return '${OccasionLabels(l10n, people).of(section.occasion)} · $date';
}

/// Si [section] necesita el año para no confundirse con otra.
bool celebrationNeedsYear(
  DeliverySection section,
  List<DeliverySection> all,
  DateTime now,
) =>
    now.difference(section.date).inDays > 300 ||
    all.any((s) => s != section && s.occasion.id == section.occasion.id);
