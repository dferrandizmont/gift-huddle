import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../theme/regalos_motion.dart';
import '../theme/regalos_tokens.dart';
import 'highlight_flash.dart';

/// Los ids de lo que el usuario acaba de borrar, para que [AnimatedRows] use
/// la salida de borrado (tinte, desplazamiento y plegado de 220 ms) y no el
/// pliegue normal de un filtro (§2.10 de la guía de movimiento).
///
/// La acción de borrar rellena el conjunto *antes* de borrar el dato; las
/// filas lo vacían al terminar de salir.
class RecentlyDeleted extends Notifier<Set<String>> {
  @override
  Set<String> build() => const <String>{};

  /// Apunta [id] como borrado ahora mismo.
  void add(String id) => state = {...state, id};

  /// Quita [id] (la fila ya salió).
  void clear(String id) {
    if (state.contains(id)) {
      state = {...state}..remove(id);
    }
  }
}

/// Dónde se apunta lo recién borrado.
final recentlyDeletedProvider = NotifierProvider<RecentlyDeleted, Set<String>>(
  RecentlyDeleted.new,
);

/// Una fila de [AnimatedRows]: su [id] estable y su contenido.
///
/// Con [AnimatedRowItem.builder] el contenido se crea cuando la fila se
/// construye: en una lista larga las filas fuera de pantalla no crean widgets.
@immutable
class AnimatedRowItem {
  /// Crea la fila con su contenido ya hecho.
  const AnimatedRowItem({
    required this.id,
    required Widget this._child,
    this.holds,
  }) : _builder = null;

  /// Crea la fila con su contenido por hacer.
  const AnimatedRowItem.builder({
    required this.id,
    required WidgetBuilder this._builder,
    this.holds,
  }) : _child = null;

  /// Identifica la fila entre un cambio y el siguiente (su clave).
  final String id;

  /// Los ids que se iluminan dentro de la fila, además del suyo (un bloque con
  /// varios regalos): [SliverAnimatedRows] lo usa para llevar la lista hasta
  /// ella cuando aún no está construida.
  final Set<String>? holds;

  final Widget? _child;
  final WidgetBuilder? _builder;

  /// El contenido.
  Widget build(BuildContext context) => _child ?? _builder!(context);
}

/// Una columna de filas que se despliegan al llegar y se pliegan al irse
/// (§2.6 de la guía de movimiento).
///
/// Compara las filas con las del cambio anterior por [AnimatedRowItem.id]:
/// - las que llegan se despliegan con `snap` (altura y fundido, 375 ms);
/// - las que se van se pliegan con `fold` en 180 ms y luego se quitan;
/// - las que están en [deleted] (un borrado, no un filtro) se tiñen de
///   rojo claro en 90 ms, se desplazan 16 px a la izquierda y se pliegan en
///   220 ms con `fold`;
/// - con [quiet] (cambios que llegan por sincronización) las filas entran
///   solo con fundido `soft`, sin desplegarse ni rebotar;
/// - la primera vez no se anima nada.
///
/// Con «Reducir movimiento» las filas aparecen y desaparecen con un fundido
/// de 150 ms, sin cambiar de altura.
class AnimatedRows extends StatefulWidget {
  /// Crea la columna.
  const AnimatedRows({
    super.key,
    required this.rows,
    this.deleted = const <String>{},
    this.quiet = false,
    this.onDeletedGone,
    this.exitChildren = const <String, Widget>{},
    this.leaveDelay = const Duration(milliseconds: 250),
  });

  /// Las filas, en orden.
  final List<AnimatedRowItem> rows;

  /// Los ids que se acaban de borrar.
  final Set<String> deleted;

  /// Si el cambio llegó por sincronización: entran solo con fundido `soft`.
  final bool quiet;

  /// Se llama con el id de una fila borrada cuando acabó de salir.
  final ValueChanged<String>? onDeletedGone;

  /// Lo que enseña, por id, una fila que sale por un cambio (no por un
  /// borrado): su contenido ya con el cambio que la saca de esta lista (por
  /// ejemplo, la casilla ya en «comprado»). Si hay uno, la fila lo recibe, lo
  /// enseña [leaveDelay] y entonces se pliega.
  final Map<String, Widget> exitChildren;

  /// Cuánto se ve el último cambio de una fila que sale con [exitChildren].
  final Duration leaveDelay;

  @override
  State<AnimatedRows> createState() => _AnimatedRowsState();
}

enum _Mode { stable, entering, enteringQuiet, leaving, leavingDelete }

class _Entry {
  _Entry(this.item, this.mode);

  AnimatedRowItem item;
  _Mode mode;
  Duration delay = Duration.zero;

  /// Lo que enseña mientras sale, si no es lo último que se vio.
  WidgetBuilder? exit;

  /// Lo último construido: una fila que sale no vuelve a crear su contenido
  /// con datos que ya no están.
  Widget? last;

  String get id => item.id;

  bool get entering => mode == _Mode.entering || mode == _Mode.enteringQuiet;

  bool get leaving => mode == _Mode.leaving || mode == _Mode.leavingDelete;

  Widget build(BuildContext context) => leaving
      ? last ??= (exit ?? item.build)(context)
      : last = item.build(context);
}

/// Las filas de ahora a partir de las de antes ([old]) y las que llegan
/// ([rows]): las nuevas entran, las que faltan se quedan saliendo detrás de la
/// que tenían delante y las que vuelven a medias se recuperan.
List<_Entry> _diffRows(
  List<_Entry> old,
  List<AnimatedRowItem> rows, {
  required Set<String> deleted,
  required bool quiet,
  required WidgetBuilder? Function(String id) exitFor,
  required Duration leaveDelay,
}) {
  final known = {for (final e in old) e.id: e};
  final arriving = quiet ? _Mode.enteringQuiet : _Mode.entering;
  final next = <_Entry>[];
  for (final row in rows) {
    final existing = known[row.id];
    if (existing == null) {
      next.add(_Entry(row, arriving));
      continue;
    }
    existing.item = row;
    if (existing.leaving) {
      // Volvió (Deshacer) mientras se plegaba.
      existing
        ..delay = Duration.zero
        ..exit = null
        ..mode = arriving;
    }
    next.add(existing);
  }
  // Las que se van se quedan detrás de la fila que tenían delante.
  final newIds = {for (final r in rows) r.id};
  for (var i = 0; i < old.length; i++) {
    final gone = old[i];
    if (newIds.contains(gone.id)) {
      continue;
    }
    var at = 0;
    for (var j = i - 1; j >= 0; j--) {
      final before = next.indexOf(old[j]);
      if (before >= 0) {
        at = before + 1;
        break;
      }
    }
    if (!gone.leaving) {
      final wasDeleted = deleted.contains(gone.id);
      gone.mode = wasDeleted ? _Mode.leavingDelete : _Mode.leaving;
      final exit = exitFor(gone.id);
      if (!wasDeleted && exit != null) {
        gone
          ..exit = exit
          ..last = null
          ..delay = leaveDelay;
      }
    }
    next.insert(at, gone);
  }
  return next;
}

class _AnimatedRowsState extends State<AnimatedRows> {
  late List<_Entry> _entries = [
    for (final r in widget.rows) _Entry(r, _Mode.stable),
  ];

  @override
  void didUpdateWidget(AnimatedRows oldWidget) {
    super.didUpdateWidget(oldWidget);
    _entries = _diffRows(
      _entries,
      widget.rows,
      deleted: widget.deleted,
      quiet: widget.quiet,
      exitFor: (id) {
        final exit = widget.exitChildren[id];
        return exit == null ? null : (_) => exit;
      },
      leaveDelay: widget.leaveDelay,
    );
  }

  void _settled(String id) {
    if (!mounted) {
      return;
    }
    final entry = _entries.where((e) => e.id == id).firstOrNull;
    if (entry != null && entry.entering) {
      setState(() => entry.mode = _Mode.stable);
    }
  }

  void _gone(String id) {
    if (!mounted) {
      return;
    }
    final entry = _entries.where((e) => e.id == id).firstOrNull;
    if (entry == null || !entry.leaving) {
      return;
    }
    setState(() => _entries.remove(entry));
    widget.onDeletedGone?.call(id);
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final e in _entries)
        _AnimatedRow(
          key: ValueKey(e.id),
          mode: e.mode,
          onGone: () => _gone(e.id),
          onSettled: () => _settled(e.id),
          leaveDelay: e.delay,
          child: e.build(context),
        ),
    ],
  );
}

/// [AnimatedRows] como sliver, para listas largas: las mismas filas y las
/// mismas animaciones, pero solo se construyen las que se ven (y las de justo
/// alrededor).
///
/// Lo que cambia al haber filas sin construir:
/// - una que se va o se borra sin estar construida se quita al momento (y se
///   llama a [onDeletedGone]);
/// - una que llega donde no se ve entra ya entera: no se despliega al
///   desplazarse hasta ella;
/// - con [highlight], si la fila que hay que iluminar no está construida, la
///   lista se desplaza hasta ella (por su índice y la altura media) y brilla
///   al llegar.
class SliverAnimatedRows extends StatefulWidget {
  /// Crea el sliver.
  const SliverAnimatedRows({
    super.key,
    required this.rows,
    this.deleted = const <String>{},
    this.quiet = false,
    this.onDeletedGone,
    this.exitChildren = const <String, WidgetBuilder>{},
    this.leaveDelay = const Duration(milliseconds: 250),
    this.highlight,
    this.reveal,
    this.semanticIndexOffset = 0,
  });

  /// Las filas, en orden.
  final List<AnimatedRowItem> rows;

  /// Los ids que se acaban de borrar.
  final Set<String> deleted;

  /// Si el cambio llegó por sincronización: entran solo con fundido `soft`.
  final bool quiet;

  /// Se llama con el id de una fila borrada cuando acabó de salir.
  final ValueChanged<String>? onDeletedGone;

  /// Como [AnimatedRows.exitChildren], con el contenido por hacer.
  final Map<String, WidgetBuilder> exitChildren;

  /// Cuánto se ve el último cambio de una fila que sale con [exitChildren].
  final Duration leaveDelay;

  /// Los avisos de «ilumina esta fila» a los que hay que llevar la lista.
  final HighlightSignal? highlight;

  /// Como [highlight], pero solo para llevar la lista hasta la fila: nadie más
  /// escucha este canal y la fila no brilla (la marca del teclado).
  final HighlightSignal? reveal;

  /// Cuántos elementos de la lista van delante (para el lector de pantalla).
  final int semanticIndexOffset;

  @override
  State<SliverAnimatedRows> createState() => _SliverAnimatedRowsState();
}

class _SliverAnimatedRowsState extends State<SliverAnimatedRows> {
  /// La altura de una fila cuando todavía no hay ninguna que medir.
  static const double _rowGuess = 60;

  late List<_Entry> _entries = [
    for (final r in widget.rows) _Entry(r, _Mode.stable),
  ];

  /// Las filas construidas ahora mismo, por id.
  final Map<String, _AnimatedRowState> _built = <String, _AnimatedRowState>{};

  /// El aviso hasta cuya fila se está desplazando la lista.
  HighlightCue? _revealing;

  bool _sweepScheduled = false;

  @override
  void initState() {
    super.initState();
    widget.highlight?.addListener(_scheduleReveal);
    widget.reveal?.addListener(_scheduleReveal);
  }

  @override
  void didUpdateWidget(SliverAnimatedRows oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.highlight != widget.highlight) {
      oldWidget.highlight?.removeListener(_scheduleReveal);
      widget.highlight?.addListener(_scheduleReveal);
    }
    if (oldWidget.reveal != widget.reveal) {
      oldWidget.reveal?.removeListener(_scheduleReveal);
      widget.reveal?.addListener(_scheduleReveal);
    }
    final before = _entries;
    final known = {for (final e in before) e.id};
    final atStart = before.isEmpty || _built.containsKey(before.first.id);
    _entries = _diffRows(
      before,
      widget.rows,
      deleted: widget.deleted,
      quiet: widget.quiet,
      exitFor: (id) => widget.exitChildren[id],
      leaveDelay: widget.leaveDelay,
    );
    _dropOffscreen(known, atStart: atStart);
    _scheduleSweep();
    if ((widget.reveal?.pending ?? widget.highlight?.pending) != null) {
      _scheduleReveal();
    }
  }

  /// Quita ya las filas que salen sin estar construidas y deja enteras las que
  /// llegan donde no se van a ver: sin esto, muchas filas plegadas a la vez
  /// obligarían a construir la lista entera.
  void _dropOffscreen(Set<String> known, {required bool atStart}) {
    final gone = <String>[];
    _entries.removeWhere((e) {
      final drop = e.leaving && !_built.containsKey(e.id);
      if (drop) {
        gone.add(e.id);
      }
      return drop;
    });
    final first = math.max(
      0,
      _entries.indexWhere((e) => _built.containsKey(e.id)),
    );
    final height = MediaQuery.maybeSizeOf(context)?.height ?? 800;
    // Las que caben en una pantalla y su margen.
    final fit = ((height + 500) / 44).ceil();
    var animated = 0;
    for (var i = 0; i < _entries.length; i++) {
      final e = _entries[i];
      if (!e.entering || known.contains(e.id)) {
        continue;
      }
      if ((i < first && !atStart) || i > first + fit || animated >= fit) {
        e.mode = _Mode.stable;
      } else {
        animated++;
      }
    }
    if (gone.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          gone.forEach(widget.onDeletedGone ?? (_) {});
        }
      });
    }
  }

  /// Tras el fotograma, lo que entraba o salía y no ha quedado construido se da
  /// por terminado: nadie va a animarlo.
  void _scheduleSweep() {
    if (_sweepScheduled) {
      return;
    }
    _sweepScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _sweepScheduled = false;
      if (!mounted) {
        return;
      }
      final gone = <String>[];
      for (final e in _entries) {
        if (_built.containsKey(e.id)) {
          continue;
        }
        if (e.entering) {
          e.mode = _Mode.stable;
        } else if (e.leaving) {
          gone.add(e.id);
        }
      }
      if (gone.isEmpty) {
        return;
      }
      setState(() => _entries.removeWhere((e) => gone.contains(e.id)));
      gone.forEach(widget.onDeletedGone ?? (_) {});
    });
  }

  void _attach(String id, _AnimatedRowState row) => _built[id] = row;

  void _detach(String id, _AnimatedRowState row) {
    if (_built[id] == row) {
      _built.remove(id);
      _scheduleSweep();
    }
  }

  void _settled(String id) {
    if (!mounted) {
      return;
    }
    final entry = _entries.where((e) => e.id == id).firstOrNull;
    if (entry != null && entry.entering) {
      setState(() => entry.mode = _Mode.stable);
    }
  }

  void _gone(String id) {
    if (!mounted) {
      return;
    }
    final entry = _entries.where((e) => e.id == id).firstOrNull;
    if (entry == null || !entry.leaving) {
      return;
    }
    setState(() => _entries.remove(entry));
    widget.onDeletedGone?.call(id);
  }

  void _scheduleReveal() {
    WidgetsBinding.instance
      ..addPostFrameCallback((_) => _reveal())
      ..scheduleFrame();
  }

  /// Lleva la lista hasta la fila que hay que iluminar si aún no está
  /// construida; al construirse, ella misma afina el sitio y brilla.
  Future<void> _reveal() async {
    final reveal = widget.reveal;
    final signal = reveal?.pending != null ? reveal : widget.highlight;
    final cue = signal?.pending;
    if (!mounted || signal == null || cue == null || _revealing == cue) {
      return;
    }
    _revealing = cue;
    // Con filas de alturas distintas el primer salto puede quedarse corto:
    // cada intento mide mejor.
    for (var attempt = 0; attempt < 8; attempt++) {
      if (!mounted || signal.pending != cue) {
        break;
      }
      final index = _entries.indexWhere(
        (e) =>
            !e.leaving &&
            (e.id == cue.id || (e.item.holds?.contains(cue.id) ?? false)),
      );
      // Si ya está construida se ilumina sola; si todavía no ha llegado, se
      // vuelve a mirar cuando cambien las filas.
      final row = index < 0 ? null : _built[_entries[index].id];
      if (index < 0 || row != null) {
        if (row != null && signal == reveal) {
          signal.reached(cue);
          // Aquí nadie brilla, así que nadie afina: si hubo que saltar, la
          // lista acaba con la fila en el medio.
          if (attempt > 0) {
            final motion = RegalosMotion.of(context);
            unawaited(
              Scrollable.ensureVisible(
                row.context,
                alignment: 0.5,
                duration: motion.reduce
                    ? Duration.zero
                    : const Duration(milliseconds: 150),
              ),
            );
          }
        }
        break;
      }
      final position = Scrollable.maybeOf(context)?.position;
      final sliver = context.findRenderObject();
      if (position == null ||
          sliver is! RenderSliver ||
          !position.hasContentDimensions) {
        break;
      }
      final target = _offsetOf(index, sliver, position);
      if (RegalosMotion.of(context).reduce) {
        position.jumpTo(target);
      } else {
        await position.animateTo(
          target,
          duration: RegalosSprings.snapDuration,
          curve: RegalosCurves.snap,
        );
      }
      await WidgetsBinding.instance.endOfFrame;
      // Si la persona se ha puesto a desplazar, se le deja.
      if (!mounted || position.userScrollDirection != ScrollDirection.idle) {
        break;
      }
    }
    if (_revealing == cue) {
      _revealing = null;
    }
  }

  /// Dónde desplazarse para que la fila [index] quede hacia la mitad: desde la
  /// fila construida más cercana o, sin ninguna, desde el principio del sliver.
  double _offsetOf(int index, RenderSliver sliver, ScrollPosition position) {
    var total = 0.0;
    var measured = 0;
    int? nearest;
    RenderBox? nearestBox;
    for (var i = 0; i < _entries.length; i++) {
      final row = _built[_entries[i].id];
      final box = row?.context.findRenderObject();
      if (box is! RenderBox || !box.hasSize || box.size.height == 0) {
        continue;
      }
      total += box.size.height;
      measured++;
      if (nearest == null || (i - index).abs() < (nearest - index).abs()) {
        nearest = i;
        nearestBox = box;
      }
    }
    final average = measured == 0 ? _rowGuess : total / measured;
    final from = nearestBox == null
        ? sliver.constraints.precedingScrollExtent + index * average
        : RenderAbstractViewport.of(nearestBox)
                  .getOffsetToReveal(nearestBox, 0)
                  .offset +
              (index - nearest!) * average;
    return (from - (position.viewportDimension - average) / 2).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
  }

  @override
  void dispose() {
    widget.highlight?.removeListener(_scheduleReveal);
    widget.reveal?.removeListener(_scheduleReveal);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final indexOf = <String, int>{
      for (var i = 0; i < _entries.length; i++) _entries[i].id: i,
    };
    return SliverList(
      delegate: SliverChildBuilderDelegate(
        (context, i) {
          final e = _entries[i];
          return _AnimatedRow(
            key: ValueKey<String>(e.id),
            mode: e.mode,
            onGone: () => _gone(e.id),
            onSettled: () => _settled(e.id),
            leaveDelay: e.delay,
            onAttach: (row) => _attach(e.id, row),
            onDetach: (row) => _detach(e.id, row),
            child: e.build(context),
          );
        },
        childCount: _entries.length,
        semanticIndexOffset: widget.semanticIndexOffset,
        findChildIndexCallback: (key) =>
            key is ValueKey<String> ? indexOf[key.value] : null,
      ),
    );
  }
}

class _AnimatedRow extends StatefulWidget {
  const _AnimatedRow({
    super.key,
    required this.mode,
    required this.onGone,
    required this.onSettled,
    required this.leaveDelay,
    required this.child,
    this.onAttach,
    this.onDetach,
  });

  final _Mode mode;
  final VoidCallback onGone;

  /// La fila se ha construido o se ha desmontado (solo en el sliver).
  final ValueChanged<_AnimatedRowState>? onAttach;
  final ValueChanged<_AnimatedRowState>? onDetach;

  /// La entrada terminó: la fila pasa a `stable`.
  final VoidCallback onSettled;

  /// Cuánto espera una fila que se va antes de plegarse (para que se vea su
  /// último cambio).
  final Duration leaveDelay;
  final Widget child;

  @override
  State<_AnimatedRow> createState() => _AnimatedRowState();
}

class _AnimatedRowState extends State<_AnimatedRow>
    with SingleTickerProviderStateMixin {
  static const Duration _deleteDuration = Duration(milliseconds: 310);
  static const double _tintShare = 90 / 310;

  // La presencia de la fila: 1 es entera y 0 es plegada. Es el valor que se ve
  // (la altura y la opacidad), así que invertir a medias parte de lo que se
  // ve y conserva la velocidad.
  late final AnimationController _controller = AnimationController(
    vsync: this,
    value: 1,
    animationBehavior: AnimationBehavior.preserve,
  )..addStatusListener(_onStatus);
  bool _reduce = false;
  bool _initialized = false;

  bool get _leaving =>
      widget.mode == _Mode.leaving || widget.mode == _Mode.leavingDelete;

  @override
  void initState() {
    super.initState();
    widget.onAttach?.call(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduce = RegalosMotion.of(context).reduce;
    if (!_initialized) {
      _initialized = true;
      _apply(widget.mode, first: true);
    }
  }

  @override
  void didUpdateWidget(_AnimatedRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mode != widget.mode) {
      _apply(widget.mode, previous: oldWidget.mode);
    }
  }

  /// La presencia que se ve ahora con el modo [mode] (en un borrado el valor
  /// del controlador es tiempo, no altura).
  double _visible(_Mode mode, double v) {
    if (mode == _Mode.leavingDelete && !_reduce) {
      final e = 1 - v;
      final fold = ((e - _tintShare) / (1 - _tintShare)).clamp(0.0, 1.0);
      return 1 - RegalosCurves.fold.transform(fold);
    }
    return v;
  }

  void _apply(_Mode mode, {bool first = false, _Mode? previous}) {
    final velocity = _controller.isAnimating ? _controller.velocity : 0.0;
    if (previous == _Mode.leavingDelete) {
      // Deshacer a mitad de un borrado: se parte de la altura que se ve.
      _controller.value = _visible(previous!, _controller.value);
    }
    switch (mode) {
      case _Mode.stable:
        break;
      case _Mode.entering:
      case _Mode.enteringQuiet:
        if (first) {
          _controller.value = 0;
        }
        if (_reduce) {
          _controller.animateTo(
            1,
            duration: RegalosMotion.fade,
            curve: Curves.linear,
          );
        } else if (mode == _Mode.entering) {
          // El muelle sigue desde donde esté y con la velocidad que llevara.
          _controller.animateWith(
            SpringSimulation(
              RegalosSprings.snap,
              _controller.value,
              1,
              first ? 0 : velocity,
              snapToEnd: true,
            ),
          );
        } else {
          _controller.animateTo(
            1,
            duration: RegalosSprings.softDuration,
            curve: RegalosCurves.soft,
          );
        }
      case _Mode.leaving:
        final fold = _reduce ? RegalosMotion.fade : RegalosCurves.foldDuration;
        final wait = _reduce ? Duration.zero : widget.leaveDelay;
        if (wait == Duration.zero) {
          _controller.animateBack(
            0,
            duration: fold,
            curve: _reduce ? Curves.linear : RegalosCurves.fold,
          );
        } else {
          // La espera va en la curva: la fila se queda entera, enseñando su
          // último cambio, y luego se pliega.
          final total = wait + fold;
          _controller.animateBack(
            0,
            duration: total,
            curve: Interval(
              wait.inMicroseconds / total.inMicroseconds,
              1,
              curve: RegalosCurves.fold,
            ),
          );
        }
      case _Mode.leavingDelete:
        _controller
          ..value = _reduce ? _controller.value : 1
          ..animateBack(
            0,
            duration: _reduce ? RegalosMotion.fade : _deleteDuration,
            curve: Curves.linear,
          );
    }
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && _leaving) {
      _tell(widget.onGone);
    } else if (status == AnimationStatus.completed &&
        (widget.mode == _Mode.entering || widget.mode == _Mode.enteringQuiet)) {
      // Entera: deja de ser una fila que entra (si no, su recorte seguiría
      // cortando lo que la mueva, como un reorden).
      _tell(widget.onSettled);
    }
  }

  /// Avisa a la lista. Una fila que ya está donde iba (se iba y vuelve con la
  /// pestaña oculta, sin haberse movido) termina en el acto, a mitad de
  /// construirse: entonces el aviso espera a que acabe el fotograma.
  void _tell(VoidCallback callback) {
    final scheduler = SchedulerBinding.instance;
    if (scheduler.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      scheduler.addPostFrameCallback((_) => callback());
    } else {
      callback();
    }
  }

  @override
  void dispose() {
    widget.onDetach?.call(this);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, child) {
        final mode = widget.mode;
        final leaving = _leaving;
        final v = _controller.value.clamp(0.0, 1.0);
        // Siempre la misma estructura, para no desmontar la fila; en reposo
        // todo es neutro (sin altura fija, opacidad 1, sin recorte).
        double? height;
        var opacity = 1.0;
        var tint = 0.0;
        var fold = 0.0;
        if (_reduce || mode == _Mode.enteringQuiet) {
          // Solo se funde: la fila conserva su altura.
          opacity = v;
        } else if (mode == _Mode.leavingDelete) {
          final e = 1 - v;
          tint = (e / _tintShare).clamp(0.0, 1.0);
          fold = ((e - _tintShare) / (1 - _tintShare)).clamp(0.0, 1.0);
          height = opacity = 1 - RegalosCurves.fold.transform(fold);
        } else if (v < 1) {
          height = opacity = v;
        }
        final rowTint = tint > 0
            ? RegalosTokens.of(context).dangerRow
            : const Color(0x00000000);
        return IgnorePointer(
          ignoring: leaving,
          child: ExcludeSemantics(
            excluding: leaving,
            child: ClipRect(
              clipBehavior: height == null ? Clip.none : Clip.hardEdge,
              child: Align(
                alignment: AlignmentDirectional.topStart,
                heightFactor: height?.clamp(0.0, 1.0),
                child: Opacity(
                  opacity: opacity.clamp(0.0, 1.0),
                  child: Transform.translate(
                    offset: Offset(-16 * fold, 0),
                    child: ColoredBox(
                      color: Color.lerp(
                        rowTint.withValues(alpha: 0),
                        rowTint,
                        tint,
                      )!,
                      child: child,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
