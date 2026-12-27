import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../theme/regalos_motion.dart';
import '../theme/regalos_shape.dart';
import '../theme/regalos_tokens.dart';
import 'person_avatar.dart' show personPalette;
import 'settings_icons.dart';
import 'stroke_icon.dart';

// El bloque secreto (fase 3, lote 6): lo que ocupa el lugar de los regalos de
// una persona protegida en un móvil que no tiene derecho a verlos. Es una
// pieza de tamaño y dibujo fijos: ni cifras, ni filas, ni nada que dependa de
// lo que hay detrás. Las barras borrosas son siempre las mismas.

/// Los anchos de las barras borrosas del fondo: fijos, sin relación con
/// ningún dato.
const List<double> _kBars = <double>[0.82, 0.56, 0.7];

class _BlurredBars extends StatelessWidget {
  const _BlurredBars({
    required this.colorIndex,
    required this.bars,
    this.barHeight = 10,
    this.inset = 12,
  });

  final int colorIndex;
  final int bars;
  final double barHeight;
  final double inset;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final palette = personPalette(colorIndex);
    return ExcludeSemantics(
      child: CustomPaint(
        painter: _BlurredBarsPainter(
          tint: palette.surfaceOf(t.isDark),
          track: t.track,
          bars: bars,
          barHeight: barHeight,
          inset: inset,
          direction: Directionality.of(context),
        ),
      ),
    );
  }
}

/// Las barras borrosas del fondo de un bloque en secreto, repartidas como en
/// una columna con `spaceEvenly` dentro del margen [inset].
///
/// Cada barra se desenfoca al pintarse (`MaskFilter`, que no necesita capa ni
/// filtro de imagen en cada fotograma); el aspecto es el de desenfocar el
/// conjunto, que es lo que hacía antes un `ImageFiltered`.
class _BlurredBarsPainter extends CustomPainter {
  const _BlurredBarsPainter({
    required this.tint,
    required this.track,
    required this.bars,
    required this.barHeight,
    required this.inset,
    required this.direction,
  });

  final Color tint;
  final Color track;
  final int bars;
  final double barHeight;
  final double inset;
  final TextDirection direction;

  @override
  void paint(Canvas canvas, Size size) {
    final width = math.max(0.0, size.width - inset * 2);
    final gap =
        math.max(0.0, size.height - inset * 2 - bars * barHeight) / (bars + 1);
    const blur = MaskFilter.blur(BlurStyle.normal, 5);
    var top = inset + gap;
    for (var i = 0; i < bars; i++) {
      final length = width * _kBars[i % _kBars.length];
      final left = direction == TextDirection.rtl
          ? size.width - inset - length
          : inset;
      canvas.drawRRect(
        RRect.fromLTRBR(
          left,
          top,
          left + length,
          top + barHeight,
          const Radius.circular(3),
        ),
        Paint()
          ..color = i.isEven ? tint : track
          ..maskFilter = blur,
      );
      top += barHeight + gap;
    }
  }

  @override
  bool shouldRepaint(_BlurredBarsPainter old) =>
      old.tint != tint ||
      old.track != track ||
      old.bars != bars ||
      old.barHeight != barHeight ||
      old.inset != inset ||
      old.direction != direction;
}

/// La frase del bloque: «Este móvil no los muestra.» o, en la web ([web]),
/// «Este ordenador no los muestra.».
String secretBlockNoteText(AppLocalizations l10n, {bool web = false}) =>
    web ? l10n.secretBlockNoteWeb : l10n.secretBlockNote;

/// El texto de lectura de pantalla de un bloque: título y frase, sin cifras.
/// Con [web], la frase habla de este ordenador.
String secretBlockLabel(
  AppLocalizations l10n,
  String name, {
  bool web = false,
  String? title,
}) =>
    '${title ?? l10n.secretBlockTitle(name)}. '
    '${secretBlockNoteText(l10n, web: web)}';

/// El bloque «Regalos en secreto para [name]»: tamaño fijo, fondo borroso y
/// candado. Con [onTap] se puede tocar (abre la ficha de la persona).
class SecretBlockCard extends StatelessWidget {
  /// Crea el bloque de la persona llamada [name].
  const SecretBlockCard({
    super.key,
    required this.name,
    this.colorIndex = 0,
    this.onTap,
    this.note,
    this.title,
    this.web = false,
  });

  /// Otro título en lugar de «Regalos en secreto para [name]»: el bloque fijo
  /// de la propia persona se llama «Sorpresas» (ADR 0010): ni cifras, ni
  /// fechas, ni ocasión.
  final String? title;

  /// Nombre de la persona protegida.
  final String name;

  /// Si es la web: la frase dice «este ordenador» en lugar de «este móvil».
  final bool web;

  /// Otra frase en lugar de «Este móvil no los muestra.»: el bloque de la
  /// persona de este móvil (1.0.6) dice que en él no se ven sus regalos y que
  /// solo otra persona puede cambiarlo.
  final String? note;

  /// Su color.
  final int colorIndex;

  /// Si se toca.
  final VoidCallback? onTap;

  /// Alto fijo del bloque.
  static const double height = 88;

  /// De 88 como mínimo: con letra grande o con [note] crece para que quepa el
  /// texto, nunca por lo que hay detrás (ni cifras ni filas).
  Widget _sized(Widget child) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: height),
    child: child,
  );

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    // Con letra grande no se recorta nada: el bloque crece lo que haga falta.
    final large = MediaQuery.textScalerOf(context).scale(16) > 16 * 1.3;
    final card = ClipRRect(
      borderRadius: RegalosShape.card,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: t.surface,
          borderRadius: RegalosShape.card,
          border: Border.all(color: t.separator),
        ),
        child: _sized(
          // `passthrough`: el contenido recibe el alto mínimo (88) y no solo
          // lo que mide; si no, un `Stack` suelto lo pegaba al borde de
          // arriba y el candado y los textos se quedaban fuera del centro.
          Stack(
            fit: StackFit.passthrough,
            children: [
              Positioned.fill(
                child: _BlurredBars(colorIndex: colorIndex, bars: 3),
              ),
              Positioned.fill(
                child: ColoredBox(color: t.surface.withValues(alpha: 0.55)),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 14,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    ExcludeSemantics(
                      child: Container(
                        width: 40,
                        height: 40,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: t.soft,
                          borderRadius: RegalosShape.chip,
                        ),
                        child: StrokeIcon(
                          SettingsIcons.lock,
                          size: 22,
                          color: t.textOnSoft,
                          strokeWidth: 1.9,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title ?? l10n.secretBlockTitle(name),
                            maxLines: large ? null : 2,
                            overflow: large
                                ? TextOverflow.visible
                                : TextOverflow.ellipsis,
                            textAlign: TextAlign.start,
                            style: t.styles.rowTitle.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            note ?? secretBlockNoteText(l10n, web: web),
                            textAlign: TextAlign.start,
                            maxLines: note == null && !large ? 2 : null,
                            overflow: note == null && !large
                                ? TextOverflow.ellipsis
                                : TextOverflow.visible,
                            style: t.styles.meta,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return Semantics(
      container: true,
      button: onTap != null,
      // El lector de pantalla dice lo mismo que se ve: con otro título (el
      // bloque «Sorpresas» de la propia persona) no dice «regalos en secreto».
      label: note == null
          ? secretBlockLabel(l10n, name, web: web, title: title)
          : '${title ?? l10n.secretBlockTitle(name)}. $note',
      excludeSemantics: true,
      onTap: onTap,
      child: onTap == null
          ? card
          : GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              child: card,
            ),
    );
  }
}

/// El candado y el título de una [SecretStrip]. El título nunca se parte a
/// mitad de palabra (QA 1.0.7, c1: «Surp/rises» en la franja estrecha de la
/// propia persona en Reparto): si la palabra más larga no cabe junto al
/// candado, se quita el candado; si ni así cabe, se encoge, y si aun así no,
/// una sola línea con «…». Con la letra grande (QA 1.0.9, m1: «Sor…» a 1,5×) se
/// encoge más que con la letra normal, pero nunca por debajo del tamaño mínimo
/// que tendría con la letra normal: la letra grande no acaba siendo más pequeña.
class _StripLabel extends StatelessWidget {
  const _StripLabel({
    required this.text,
    required this.style,
    required this.iconColor,
  });

  final String text;
  final TextStyle style;
  final Color iconColor;

  static const double _icon = 16;
  static const double _gap = 6;

  /// Hasta cuánto se encoge el título antes de pasar a «…».
  static const double _minScale = 0.8;

  /// Con la letra grande, cuántas veces la normal tiene que seguir midiendo
  /// una palabra encogida para hacerle sitio al candado.
  static const double _lockedSize = 1.5;

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    // Cuánto puede encogerse el título: con la letra normal, hasta 0,8; con la
    // letra grande, hasta el mismo tamaño mínimo que con la letra normal, nunca
    // por debajo (la letra grande no puede acabar más pequeña que la normal).
    final base = style.fontSize ?? 12;
    final scaled = scaler.scale(base);
    final minScale = scaled > base
        ? math.min(_minScale, base * _minScale / scaled)
        : _minScale;
    // Se mide con lo que pintará `Text`, que hereda el espaciado y la letra
    // gruesa: medida sin ellos, la palabra «cabía» y salía partida.
    var effective = DefaultTextStyle.of(context).style.merge(style);
    if (MediaQuery.boldTextOf(context)) {
      effective = effective.merge(const TextStyle(fontWeight: FontWeight.bold));
    }
    final words = text.trim().split(RegExp(r'\s+'));
    double longest(TextStyle measured) {
      var widest = 0.0;
      for (final word in words) {
        final painter = TextPainter(
          text: TextSpan(text: word, style: measured),
          textDirection: direction,
          textScaler: scaler,
          maxLines: 1,
        )..layout();
        widest = widest < painter.width ? painter.width : widest;
        painter.dispose();
      }
      return widest;
    }

    return LayoutBuilder(
      builder: (context, box) {
        final word = longest(effective);
        final room = box.maxWidth;
        final label = Text(
          text,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: style,
        );
        final shrunk = FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            text,
            maxLines: 1,
            softWrap: false,
            textAlign: TextAlign.center,
            style: style,
          ),
        );
        Widget locked(Widget title) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            StrokeIcon(
              SettingsIcons.lock,
              size: _icon,
              color: iconColor,
              strokeWidth: 1.9,
            ),
            const SizedBox(width: _gap),
            Flexible(child: title),
          ],
        );
        if (word + _icon + _gap <= room) return locked(label);
        // Una sola palabra con la letra grande: antes que soltar el candado,
        // se encoge un poco.
        if (words.length == 1 &&
            scaled > base &&
            word * math.min(1, base * _lockedSize / scaled) + _icon + _gap <=
                room) {
          return locked(shrunk);
        }
        if (word <= room) return label;
        // El suelo del encogido se mide sin lo heredado: `FittedBox` encoge lo
        // que haga falta y en la franja más estrecha no debe pasar a «…».
        if (longest(style) * minScale <= room) return shrunk;
        return Text(
          text,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: style,
        );
      },
    );
  }
}

/// El alto de una [SecretStrip] bajo un nombre: 36, y con letra grande lo que
/// pidan sus [lines] líneas (con 36 el texto salía cortado por abajo).
double secretStripHeight(BuildContext context, {required int lines}) {
  final scaler = MediaQuery.textScalerOf(context);
  return scaler.scale(16) <= 16 * 1.3
      ? 36
      : math.max(36, scaler.scale(12) * 1.2 * lines + 8);
}

/// La versión en franja del bloque, para el hueco de las celdas de una fila de
/// Reparto: el mismo fondo borroso y el candado, en una línea.
///
/// Entra y sale con un fundido suave ([shown]); con «Reducir movimiento», de
/// 150 ms. Nunca se mueve ni cambia de tamaño.
class SecretStrip extends StatelessWidget {
  /// Crea la franja de la persona llamada [name].
  const SecretStrip({
    super.key,
    required this.shown,
    required this.name,
    this.colorIndex = 0,
    this.onTap,
    this.title,
    this.web = false,
  });

  /// Otro título en lugar de «Regalos en secreto para [name]» («Sorpresas»
  /// en el bloque de la propia persona).
  final String? title;

  /// Si hay que enseñarla.
  final bool shown;

  /// Si es la web: la lectura de pantalla dice «este ordenador».
  final bool web;

  /// Nombre de la persona protegida.
  final String name;

  /// Su color.
  final int colorIndex;

  /// Si se toca.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final motion = RegalosMotion.of(context);
    final face = ClipRRect(
      borderRadius: RegalosShape.card,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: t.surface,
          borderRadius: RegalosShape.card,
        ),
        child: Stack(
          children: [
            Positioned.fill(
              child: _BlurredBars(
                colorIndex: colorIndex,
                bars: 2,
                barHeight: 7,
                inset: 6,
              ),
            ),
            Positioned.fill(
              child: ColoredBox(color: t.surface.withValues(alpha: 0.55)),
            ),
            Padding(
              // Con la letra grande cada punto de ancho cuenta: el margen baja
              // de 8 a 2 para que la palabra quepa sin «…».
              padding: EdgeInsets.symmetric(
                horizontal: MediaQuery.textScalerOf(context).scale(12) > 12
                    ? 2
                    : 8,
              ),
              child: Center(
                child: _StripLabel(
                  text: title ?? l10n.secretBlockTitle(name),
                  style: t.styles.caption.copyWith(
                    fontSize: 12,
                    height: 1.2,
                    fontWeight: FontWeight.w600,
                    color: t.text,
                  ),
                  iconColor: t.textOnSoft,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    return IgnorePointer(
      ignoring: !shown,
      child: AnimatedOpacity(
        opacity: shown ? 1 : 0,
        duration: motion.duration(RegalosSprings.softDuration),
        curve: motion.curve(Curves.easeOut),
        child: ExcludeSemantics(
          excluding: !shown,
          child: Semantics(
            container: true,
            button: onTap != null,
            label: secretBlockLabel(l10n, name, web: web, title: title),
            excludeSemantics: true,
            onTap: onTap,
            child: onTap == null
                ? face
                : GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onTap,
                    child: face,
                  ),
          ),
        ),
      ),
    );
  }
}
