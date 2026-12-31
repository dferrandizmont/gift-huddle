import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../../core/theme/occasion_theme.dart';
import '../../../core/theme/regalos_shape.dart';
import '../../../core/theme/regalos_motion.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/theme/vispera.dart';
import '../../../core/widgets/svg_path.dart';
import '../../../core/widgets/vispera_icons.dart';

/// El dibujo de línea de la portada de «Víspera», uno por tipo de ocasión:
/// trazo fino y un relleno de acento. Es propio y en vector. Los destellos y
/// los trazos sueltos se dibujan al entrar.
class VisperaGiftArt extends StatefulWidget {
  const VisperaGiftArt({super.key, this.look, this.minStroke});

  /// La ocasión ya resuelta para Víspera; sin ella (sin celebraciones o con
  /// «Temas de ocasión» apagado), el regalo en el verde del tema.
  final OccasionTheme? look;

  /// El grosor mínimo del trazo en puntos de pantalla, para los dibujos
  /// pequeños del tablero de la web; sin él, el trazo encoge con el dibujo.
  final double? minStroke;

  /// El lienzo del dibujo.
  static const Size canvas = Size(180, 176);

  @override
  State<VisperaGiftArt> createState() => _VisperaGiftArtState();
}

class _VisperaGiftArtState extends State<VisperaGiftArt>
    with SingleTickerProviderStateMixin {
  late final AnimationController _draw = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 700),
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (RegalosMotion.of(context).reduce) {
      _draw.value = 1;
    } else {
      _draw.forward();
    }
  }

  @override
  void dispose() {
    _draw.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final look = widget.look;
    final palette = look?.palette;
    return ExcludeSemantics(
      child: AspectRatio(
        aspectRatio: VisperaGiftArt.canvas.width / VisperaGiftArt.canvas.height,
        child: CustomPaint(
          painter: _ScenePainter(
            scene: _sceneOf(look),
            line: palette?.inkOf(t.isDark) ?? t.ink,
            paper: t.surface,
            accent: palette is VisperaTone
                ? palette.artFillOf(t.isDark)
                : kVisperaWarm.surfaceOf(t.isDark),
            dark: t.isDark,
            minStroke: widget.minStroke,
            draw: _draw,
          ),
        ),
      ),
    );
  }
}

/// Con qué se rellena una figura; el trazo lo llevan todas menos [line].
enum _Fill { none, paper, accent, line, wood, red, band }

/// Las figuras de un dibujo, de atrás adelante, y los trazos que se dibujan
/// al entrar.
class _Scene {
  _Scene(this.shapes, this.strokes);

  final List<(_Fill, Path)> shapes;
  final List<Path> strokes;
}

(_Fill, Path) _none(String d) => (_Fill.none, parseSvgPath(d));
(_Fill, Path) _paper(String d) => (_Fill.paper, parseSvgPath(d));
(_Fill, Path) _accent(String d) => (_Fill.accent, parseSvgPath(d));
(_Fill, Path) _solid(String d) => (_Fill.line, parseSvgPath(d));
(_Fill, Path) _wood(String d) => (_Fill.wood, parseSvgPath(d));
(_Fill, Path) _red(String d) => (_Fill.red, parseSvgPath(d));
(_Fill, Path) _band(String d) => (_Fill.band, parseSvgPath(d));

String _circle(num x, num y, num r) =>
    'M${x - r} ${y}a$r $r 0 1 0 ${2 * r} 0a$r $r 0 1 0 ${-2 * r} 0Z';

/// El suelo y las ramas.
const String _ground = 'M16 156h150';
const String _branches =
    'M32 154Q35 117 8 91M27 126Q5 122 5 107q15 2 22 19Z'
    'M28 123q-5-21 7-30 6 14-7 30ZM32 141q-19 2-23-9 13-3 23 9Z'
    'M143 133q6-38 27-58M153 105q-6-21 6-30 5 12-6 30Z'
    'M148 120q8-21 25-21-3 15-25 21Z';

/// Los destellos.
final Path _sparkles = parseSvgPath(
  'M25 42q0 12 10 12-10 0-10 12 0-12-10-12 10 0 10-12Z'
  'M146 9q0 12 10 12-10 0-10 12 0-12-10-12 10 0 10-12Z'
  'M159 49v10M154 54h10M44 11v10M39 16h10',
);

/// El regalo: las genéricas y sin ocasión.
final _Scene _gift = _Scene(
  [
    _none('$_ground$_branches'),
    _paper('M45 85h90v71H45zM39 71h102v17H39z'),
    _accent(
      'M82 71h16v85H82zM90 71Q44 69 49 48c4-17 26-9 41 23Z'
      'M90 71q53 0 49-24c-4-18-32-11-49 24Z',
    ),
  ],
  [
    parseSvgPath(
      'M90 71Q56 45 52 59M90 71q38-29 44-12M90 71q-15 28-33 35'
      'M90 71q9 21 29 24M72 34q-3-9-9-13M89 41l-2-26M102 34l6-10',
    ),
    _sparkles,
  ],
);

/// Navidad: el abeto con su estrella, las bolas y dos paquetes.
final _Scene _santa = _Scene(
  [
    _none(_ground),
    _none('M82 142v14M98 142v14'),
    _paper('M90 34L66 70h11L56 104h13L46 142h88L111 104h13L103 70h11Z'),
    _accent(
      'M90 10l4.7 9.6 10.6 1.5-7.7 7.5 1.8 10.5L90 34.2'
      'l-9.4 4.9 1.8-10.5-7.7-7.5 10.6-1.5Z',
    ),
    _accent(_circle(78, 92, 5)),
    _accent(_circle(105, 124, 5)),
    _accent(_circle(73, 130, 5)),
    _accent(_circle(99, 80, 4)),
    _paper('M16 134h24v22H16zM13 126h30v8H13z'),
    _accent('M25 126h6v30h-6z'),
    _paper('M140 138h24v18h-24z'),
    _accent('M149 138h6v18h-6z'),
  ],
  [parseSvgPath('M71 75q19 14 40 1M63 111q27 18 55-3'), _sparkles],
);

/// El Tió: el tronco con cara, patas y barretina.
final _Scene _tio = _Scene(
  [
    _none(_ground),
    _none('M46 140l-8 16M82 140l8 16M136 144l6 12'),
    _wood('M62 88h76c12 0 21 13 21 29s-9 29-21 29H62Z'),
    _paper('M138 88c-9 3-14 14-14 29s5 26 14 29c12 0 21-13 21-29s-9-29-21-29Z'),
    _none('M140 104c-5 3-6 8-6 13s2 11 6 13 8-6 8-13-3-13-8-13Z'),
    _wood(_circle(62, 117, 32)),
    _solid(_circle(51, 112, 3)),
    _solid(_circle(73, 112, 3)),
    _red(_circle(62, 122, 6)),
    _none('M47 132q15 13 30 0'),
    // La barretina: caída hacia un lado y con su faja oscura, sin borla.
    _red(
      'M34 92C33 64 50 47 76 47c28 0 52 12 58 34 4 14 3 28-4 36-9 2-17-6-15-18'
      ' 2-14-9-24-23-18l2 11Z',
    ),
    _band('M31 90q31-17 64 0l-2 11q-30-13-60 0Z'),
  ],
  [parseSvgPath('M104 100h20M108 134h13M96 141h9M141 108v18'), _sparkles],
);

/// Reyes: las tres coronas bajo la estrella.
final _Scene _kings = _Scene(
  [
    _none(_ground),
    _paper('M14 150v-36l10 12 11-23 10 23 9-10v34Z'),
    _paper('M126 150v-34l9 10 10-23 11 23 10-12v36Z'),
    _accent('M60 150V96l15 18 15-34 15 34 15-18v54Z'),
    _none('M60 138h60M14 140h40M126 140h40'),
    _paper(_circle(60, 92, 4)),
    _paper(_circle(90, 76, 5)),
    _paper(_circle(120, 92, 4)),
    _paper(_circle(35, 99, 3.5)),
    _paper(_circle(145, 99, 3.5)),
    _accent('M80 6q3 21 21 24-18 3-21 24-3-21-21-24 18-3 21-24Z'),
  ],
  [
    parseSvgPath('M108 25q28 3 49 27M105 38q18 4 32 18'),
    parseSvgPath(
      'M28 36q0 11 9 11-9 0-9 11 0-11-9-11 9 0 9-11Z'
      'M163 76v10M158 81h10M40 9v10M35 14h10',
    ),
  ],
);

/// Cumpleaños: la tarta con velas y un globo.
final _Scene _birthday = _Scene(
  [
    _none(_ground),
    _paper('M34 156v-34q0-6 6-6h82q6 0 6 6v34Z'),
    _paper('M52 116V94q0-6 6-6h46q6 0 6 6v22Z'),
    _accent(
      'M34 130q11.75 13 23.5 0t23.5 0 23.5 0 23.5 0v-8q0-6-6-6'
      'H40q-6 0-6 6Z',
    ),
    _none('M64 88V68M81 88V62M98 88V68'),
    _accent('M64 50q8 10 0 16-8-6 0-16Z'),
    _accent('M81 44q8 10 0 16-8-6 0-16Z'),
    _accent('M98 50q8 10 0 16-8-6 0-16Z'),
    _accent('M150 30c-13 0-21 10-21 23s11 25 21 25 21-12 21-25-8-23-21-23Z'),
    _none('M146 83l4-5 4 5Z'),
  ],
  [
    parseSvgPath('M150 83q-10 18 2 32t-5 30M140 46q2-6 8-7'),
    parseSvgPath(
      'M24 56q0 12 10 12-10 0-10 12 0-12-10-12 10 0 10-12Z'
      'M36 14v10M31 19h10M119 24v10M114 29h10',
    ),
  ],
);

/// Año Nuevo chino: dos farolillos.
final _Scene _lanterns = _Scene(
  [
    _none('M14 18h152M76 18v24M150 18v36'),
    _accent(
      'M60 51C40 58 32 72 32 92s8 34 28 41h32c20-7 28-21 28-41s-8-34-28-41Z',
    ),
    _none(
      'M64 51c-10 10-14 24-14 41s4 31 14 41M88 51c10 10 14 24 14 41'
      's-4 31-14 41M76 51v82',
    ),
    _paper('M60 42h32v9H60zM60 133h32v9H60z'),
    _accent(
      'M141 59c-12 5-16 13-16 22s4 17 16 22h18c12-5 16-13 16-22'
      's-4-17-16-22Z',
    ),
    _none('M150 59v44'),
    _paper('M141 54h18v5h-18zM141 103h18v5h-18z'),
  ],
  [
    parseSvgPath(
      'M76 142v20M68 148v14M84 148v14M150 108v18M144 112v11M156 112v11',
    ),
    parseSvgPath(
      'M20 46q0 11 9 11-9 0-9 11 0-11-9-11 9 0 9-11Z'
      'M126 34v10M121 39h10M22 128v10M17 133h10',
    ),
  ],
);

/// Boda: las dos alianzas.
final _Scene _rings = _Scene(
  [
    _none('$_ground$_branches'),
    _none('${_circle(70, 120, 34)}${_circle(70, 120, 27)}'),
    _none('${_circle(110, 120, 34)}${_circle(110, 120, 27)}'),
    _accent('M98 76l12-13 12 13-12 14Z'),
    _accent('M60 66l-13-12c-8-8 4-21 13-9 9-12 21 1 13 9Z'),
  ],
  [parseSvgPath('M110 54v-12M124 61l8-9M96 61l-8-9'), _sparkles],
);

/// Aniversario: dos copas que brindan.
final _Scene _toast = _Scene(
  [
    _none(_ground),
    _paper('M46 46l36 6-7 43c-2 11-10 17-19 15s-14-10-13-21Z'),
    _accent('M45 66l34 6-4 23c-2 11-10 17-19 15s-14-10-13-21Z'),
    _none('M58 110l-7 43M34 150l34 6'),
    _paper('M134 46l-36 6 7 43c2 11 10 17 19 15s14-10 13-21Z'),
    _accent('M135 66l-34 6 4 23c2 11 10 17 19 15s14-10 13-21Z'),
    _none('M122 110l7 43M146 150l-34 6'),
    _accent(_circle(63, 27, 4)),
    _accent(_circle(117, 30, 3)),
  ],
  [parseSvgPath('M90 38V20M80 40l-8-11M100 40l8-11'), _sparkles],
);

/// Sant Jordi: la rosa sobre el libro abierto.
final _Scene _rose = _Scene(
  [
    _none('M90 130V74'),
    _paper('M90 108q-24 2-31-18 22-4 31 18Z'),
    _paper('M90 98q20 0 29-20-22-2-29 20Z'),
    _accent(
      'M90 20c18 0 29 11 29 26 0 18-15 29-29 29S61 64 61 46c0-15 11-26 29-26Z',
    ),
    _paper('M90 130q-30-16-66-6v30q36-10 66 4 30-14 66-4v-30q-36-10-66 6Z'),
    _none('M90 130v28'),
  ],
  [
    parseSvgPath(
      'M90 42c8 0 11 12 0 14-14 2-18-18-2-24 18-6 33 16 18 30'
      'M62 46q9 23 30 20M36 134q20-5 42 3M102 137q22-8 42-3',
    ),
    _sparkles,
  ],
);

/// San Valentín: el corazón atravesado por una flecha y otro pequeño.
final _Scene _hearts = _Scene(
  [
    _none('$_ground$_branches'),
    _none('M20 132l134-78M154 54h-17M154 54l-8 15M20 132l3-15M20 132l15 3'),
    _accent('M84 144L42 104C14 74 52 34 84 70c32-36 70 4 42 34Z'),
    _paper('M92 40L78 27c-9-9 5-23 14-10 9-13 23 1 14 10Z'),
  ],
  [parseSvgPath('M56 82q6-8 16-4'), _sparkles],
);

/// Bautizo o nacimiento: el móvil de cuna.
final _Scene _mobile = _Scene(
  [
    _none('M90 6v27M30 45q60-24 120 0M32 45v36M90 34v60M148 45v26'),
    _accent('M38 81a20 20 0 1 0 14 31c-19 3-30-16-14-31Z'),
    _accent(
      'M90 94l6.5 13.5 14.8 2-10.8 10.3 2.6 14.7L90 127.5'
      'l-13.1 7 2.6-14.7-10.8-10.3 14.8-2Z',
    ),
    _paper('M148 100l-15-14c-10-10 5-25 15-11 10-14 25 1 15 11Z'),
    _none(_ground),
    _paper('M38 156c0-13 18-17 26-8 6-16 36-16 42 0 10-8 30-4 30 8Z'),
  ],
  [_sparkles],
);

/// Comunión: el cáliz y la forma.
final _Scene _chalice = _Scene(
  [
    _none('$_ground$_branches'),
    _paper('M56 68h68c0 30-14 47-34 47S56 98 56 68Z'),
    _none('M58 82h64M90 115v30M82 128h16'),
    _paper('M62 156q4-12 28-12t28 12Z'),
    _accent(_circle(90, 44, 19)),
    _none('M90 34v20M83 41h14'),
  ],
  [
    parseSvgPath('M90 18V7M67 25l-9-9M113 25l9-9M62 44H49M118 44h13'),
    parseSvgPath('M44 11v10M39 16h10M150 27v10M145 32h10'),
  ],
);

/// Graduación: el birrete sobre el diploma.
final _Scene _graduation = _Scene(
  [
    _none(_ground),
    _paper('M52 80v32q38 25 76 0V80'),
    _accent('M90 38l72 28-72 28-72-28Z'),
    _none('M160 67v43'),
    _accent('M155 110h10l5 23h-20Z'),
    _paper('M36 136h94v20H36z'),
    _none('M130 136c9 0 9 20 0 20'),
    _accent('M76 136h13v20H76z'),
  ],
  [_sparkles],
);

/// «Otra»: su icono elegido dentro de un medallón.
final Map<String, _Scene> _custom = {
  for (final entry in kVisperaCustomIcons.entries)
    entry.key: _Scene(
      [
        _none('$_ground$_branches'),
        _accent(_circle(90, 96, 48)),
        (_Fill.none, _iconAt(entry.value, const Offset(60, 66), 2.5)),
      ],
      [_sparkles],
    ),
};

/// El trazo de [icon] (rejilla de 24) llevado al lienzo.
Path _iconAt(void Function(Path path) icon, Offset at, double scale) {
  final path = Path();
  icon(path);
  return path.transform(
    Float64List.fromList([
      scale, 0, 0, 0, //
      0, scale, 0, 0,
      0, 0, 1, 0,
      at.dx, at.dy, 0, 1,
    ]),
  );
}

_Scene _sceneOf(OccasionTheme? look) => switch (look?.art) {
  OccasionArt.santa => _santa,
  OccasionArt.tio => _tio,
  OccasionArt.kings => _kings,
  OccasionArt.birthday => _birthday,
  OccasionArt.chineseNewYear => _lanterns,
  OccasionArt.wedding => _rings,
  OccasionArt.anniversary => _toast,
  OccasionArt.santJordi => _rose,
  OccasionArt.valentine => _hearts,
  OccasionArt.baptism => _mobile,
  OccasionArt.communion => _chalice,
  OccasionArt.graduation => _graduation,
  OccasionArt.custom =>
    _custom[kOccasionIcons.entries
            .where((e) => e.value == look!.icon)
            .firstOrNull
            ?.key] ??
        _gift,
  null => _gift,
};

class _ScenePainter extends CustomPainter {
  _ScenePainter({
    required this.scene,
    required this.line,
    required this.paper,
    required this.accent,
    required this.dark,
    required this.draw,
    this.minStroke,
  }) : super(repaint: draw);

  final bool dark;
  final double? minStroke;

  final _Scene scene;
  final Color line;
  final Color paper;
  final Color accent;
  final Animation<double> draw;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / VisperaGiftArt.canvas.width;
    canvas.scale(scale);
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = switch (minStroke) {
        final min? when 1.75 * scale < min => min / scale,
        _ => 1.75,
      }
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = line;
    for (final (fill, path) in scene.shapes) {
      final color = switch (fill) {
        _Fill.paper => paper,
        _Fill.accent => accent,
        _Fill.line => line,
        _Fill.wood => Color(dark ? 0xFF755231 : 0xFFE9C590),
        _Fill.red => Color(dark ? 0xFFA93B31 : 0xFFCC4B3F),
        _Fill.band => Color(dark ? 0xFF15120F : 0xFF2B2622),
        _Fill.none => null,
      };
      if (color != null) canvas.drawPath(path, Paint()..color = color);
      if (fill != _Fill.line) canvas.drawPath(path, stroke);
    }
    final progress = Curves.easeOutCubic.transform(draw.value);
    for (final path in scene.strokes) {
      if (progress >= 1) {
        canvas.drawPath(path, stroke);
        continue;
      }
      for (final metric in path.computeMetrics()) {
        canvas.drawPath(
          metric.extractPath(0, metric.length * progress),
          stroke,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_ScenePainter old) =>
      old.scene != scene ||
      old.minStroke != minStroke ||
      old.line != line ||
      old.paper != paper ||
      old.accent != accent ||
      old.dark != dark;
}

/// El dibujo de una ocasión en una ficha cuadrada de su color, para las
/// cabeceras del tablero de la web.
class VisperaArtTile extends StatelessWidget {
  const VisperaArtTile({super.key, this.look, this.size = 56});

  /// La ocasión ya resuelta para Víspera; sin ella, el regalo en el verde.
  final OccasionTheme? look;
  final double size;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final palette = look?.palette;
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        padding: const EdgeInsets.all(3),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: palette?.surfaceOf(t.isDark) ?? t.soft,
          borderRadius: RegalosShape.card,
        ),
        child: VisperaGiftArt(
          key: ValueKey<String>('vispera-art-${look?.id}'),
          look: look,
          minStroke: 0.9,
        ),
      ),
    );
  }
}
