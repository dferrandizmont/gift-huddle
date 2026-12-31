import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/format/dates.dart';
import '../../../core/layout/large_text.dart';
import '../../../core/layout/window_class.dart';
import '../../../core/motion/page_physics.dart';
import '../../../core/motion/rolling_number.dart';
import '../../../core/sync/model.dart';
import '../../../core/theme/app_scrollbar.dart' show MouseDragScroll;
import '../../../core/theme/app_typography.dart' show CountdownSize;
import '../../../core/theme/occasion_theme.dart';
import '../../../core/theme/regalos_motion.dart';
import '../../../core/theme/regalos_shape.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/theme/vispera.dart';
import '../../../core/widgets/fit_text.dart';
import '../../../core/widgets/pointer_surface.dart';
import '../../../l10n/app_localizations.dart';
import '../../family/application/edition_providers.dart';
import '../../family/application/family_providers.dart';
import '../../family/application/gift_logic.dart';
import '../../family/application/gifts_notice.dart';
import '../../family/application/hidden_gifts.dart';
import '../../family/domain/next_occasion.dart';
import '../../family/presentation/family_texts.dart';
import '../../family/presentation/gifts_pending.dart';
import '../../family/presentation/secret_blocks.dart';
import '../../occasions/application/occasion_year_request.dart';
import '../../occasions/presentation/occasion_detail_screen.dart';
import '../../occasions/presentation/occasion_expand_route.dart';
import '../../settings/application/appearance_provider.dart';
import 'vispera_gift_art.dart';

/// Lo que dice la portada de una celebración: las tres cuentas o, si no se
/// pueden o no se deben decir, una línea.
@immutable
class CoverFigures {
  const CoverFigures.counts({
    required this.toBuy,
    required this.toArrive,
    required this.toWrap,
  }) : line = null,
       counted = true;

  const CoverFigures.line(this.line)
    : toBuy = 0,
      toArrive = 0,
      toWrap = 0,
      counted = false;

  final bool counted;

  /// Decididos sin comprar. Las ideas no cuentan.
  final int toBuy;

  /// Comprados que aún no han llegado.
  final int toArrive;

  /// En casa y sin envolver.
  final int toWrap;

  /// En lugar de las cuentas; `null` si no hay nada que decir.
  final String? line;
}

/// Las cuentas de la celebración que viene, con los mismos filtros que la
/// pantalla de la ocasión y, además, sin nadie cuyos regalos este móvil no
/// enseña: la portada no puede contar ni insinuar una sorpresa.
final coverFiguresProvider = Provider.family
    .autoDispose<CoverFigures, (NextOccasion, AppLocalizations)>((ref, key) {
      final (next, l10n) = key;
      final occasion = next.occasion;
      final locked = ref.watch(lockedPeopleProvider);
      final reading = ref.watch(giftsNoticeProvider);
      // La celebración de alguien cerrado aquí no dice nada.
      if (locked.contains(occasion.recipientId)) {
        return const CoverFigures.line(null);
      }
      if (ref.watch(giftsHiddenByRemovalProvider)) {
        return CoverFigures.line(l10n.giftsHiddenTitle);
      }
      if (reading.pending) {
        final slot = giftsSlotText(
          l10n,
          reading,
          reconnect: ref.watch(giftsReconnectProvider),
        );
        return CoverFigures.line(slot.trim().isEmpty ? null : slot);
      }
      final active = ref.watch(familyViewProvider).recipientsById;
      final gifts = [
        for (final gift in ref.watch(
          editionGiftsProvider((occasionId: occasion.id, year: next.date.year)),
        ))
          if (active.containsKey(gift.recipientId) &&
              !locked.contains(gift.recipientId))
            gift,
      ];
      if (gifts.isEmpty) {
        final wishes = ref
            .watch(freeWishCountsProvider)
            .ofOccasion(occasion.id);
        if (wishes > 0) return CoverFigures.line(l10n.wishCount(wishes));
        // Con alguien cerrado no se afirma que no haya regalos.
        return CoverFigures.line(
          locked.isEmpty ? l10n.occasionNoGiftsYet : null,
        );
      }
      return CoverFigures.counts(
        toBuy: gifts.where((g) => g.status == GiftStatus.decided).length,
        toArrive: gifts.where((g) => g.status == GiftStatus.bought).length,
        toWrap: gifts.where(needsWrapping).length,
      );
    });

/// La portada de «Víspera» en Personas, en lugar del carrusel: la próxima
/// celebración con su fecha, los días y el dibujo de su fiesta, en su color, y
/// debajo lo que falta. Las demás celebraciones se pasan deslizando.
class VisperaCover extends ConsumerStatefulWidget {
  const VisperaCover({super.key, required this.items});

  final List<NextOccasion> items;

  @override
  ConsumerState<VisperaCover> createState() => _VisperaCoverState();
}

class _VisperaCoverState extends ConsumerState<VisperaCover> {
  // Sin `keepScrollOffset`: la lista de Personas guarda su posición en el
  // `PageStorage` y esto, que va dentro, escribiría en el mismo sitio.
  final ScrollController _scroll = ScrollController(keepScrollOffset: false);
  int _page = 0;
  double _width = 0;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification is ScrollUpdateNotification && _width > 0) {
      final page = (notification.metrics.pixels / _width).round().clamp(
        0,
        widget.items.length - 1,
      );
      if (page != _page) setState(() => _page = page);
    }
    return false;
  }

  /// Al girar el móvil cambia el ancho: se vuelve a la misma celebración.
  void _keepPage(double width) {
    if (width == _width) return;
    final first = _width == 0;
    _width = width;
    if (first) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) _scroll.jumpTo(_page * _width);
    });
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    if (items.isEmpty) return const _EmptyCover();
    if (_page >= items.length) _page = items.length - 1;
    final reduce = RegalosMotion.of(context).reduce;
    final themed = ref.watch(
      appearanceProvider.select((a) => a.occasionThemes),
    );
    // La raya de la celebración que se ve va en su tinta.
    var t = RegalosTokens.of(context);
    if (themed) {
      t = t.copyWith(
        occasion: OccasionTheme.forOccasion(items[_page].occasion),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: LayoutBuilder(
        builder: (context, box) {
          _keepPage(box.maxWidth);
          if (items.length == 1) {
            return _CoverPage(next: items.single, width: box.maxWidth);
          }
          return Column(
            children: [
              NotificationListener<ScrollNotification>(
                onNotification: _onScroll,
                child: MouseDragScroll(
                  child: SingleChildScrollView(
                    key: const ValueKey<String>('vispera-pages'),
                    controller: _scroll,
                    scrollDirection: Axis.horizontal,
                    physics: RegalosPagePhysics(reduce: reduce),
                    // Todas miden como la que más.
                    child: IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final next in items)
                            SizedBox(
                              width: box.maxWidth,
                              child: _CoverPage(
                                key: ValueKey<String>(next.occasion.id),
                                next: next,
                                width: box.maxWidth,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              _Marks(count: items.length, current: _page, color: t.ink),
            ],
          );
        },
      ),
    );
  }
}

/// Qué celebración se ve: una raya por cada una, como las de avance.
class _Marks extends StatelessWidget {
  const _Marks({
    required this.count,
    required this.current,
    required this.color,
  });

  final int count;
  final int current;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final motion = RegalosMotion.of(context);
    return ExcludeSemantics(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (var i = 0; i < count; i++)
            Flexible(
              child: AnimatedContainer(
                key: ValueKey<String>('vispera-mark-$i'),
                duration: motion.duration(RegalosSprings.softDuration),
                curve: motion.curve(RegalosCurves.soft),
                width: i == current ? 20 : 10,
                height: 4,
                margin: const EdgeInsets.symmetric(horizontal: 3),
                decoration: BoxDecoration(
                  color: i == current ? color : t.track,
                  borderRadius: RegalosShape.hairline,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// La escala de letra de las cifras grandes: crecen, pero como mucho 1,3.
TextScaler _figureScaler(BuildContext context) =>
    MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.3);

/// El título de la portada al tamaño al que cabe en [width] sin partir
/// ninguna palabra y en tres líneas como mucho: baja desde el de [style] hasta
/// [min]. Una palabra que ni así cabe se acorta con «…».
({String text, double size}) fitCoverTitle(
  String title, {
  required TextStyle style,
  required TextScaler scaler,
  required double width,
  int maxLines = 3,
  double min = 18,
}) {
  TextPainter painter(String text, double size, {int? lines}) => TextPainter(
    text: TextSpan(
      text: text,
      style: style.copyWith(fontSize: size),
    ),
    textDirection: TextDirection.ltr,
    textScaler: scaler,
    maxLines: lines,
  )..layout(maxWidth: lines == 1 ? double.infinity : width);

  double widthOf(String word, double size) {
    final p = painter(word, size, lines: 1);
    final w = p.width;
    p.dispose();
    return w;
  }

  final words = title.split(RegExp(r'\s+'));
  var size = style.fontSize!;
  while (size > min) {
    if (words.every((word) => widthOf(word, size) <= width)) {
      final p = painter(title, size);
      final lines = p.computeLineMetrics().length;
      p.dispose();
      if (lines <= maxLines) return (text: title, size: size);
    }
    size -= 1;
  }
  final short = [
    for (final word in words)
      if (widthOf(word, min) <= width)
        word
      else
        () {
          var letters = word.characters;
          while (letters.isNotEmpty && widthOf('$letters…', min) > width) {
            letters = letters.skipLast(1);
          }
          return '$letters…';
        }(),
  ];
  return (text: short.join(' '), size: min);
}

class _CoverPage extends ConsumerStatefulWidget {
  const _CoverPage({super.key, required this.next, required this.width});

  final NextOccasion next;

  /// El ancho de la página, medido fuera: las páginas van dentro de un
  /// `IntrinsicHeight` y no pueden medirse solas.
  final double width;

  @override
  ConsumerState<_CoverPage> createState() => _CoverPageState();
}

class _CoverPageState extends ConsumerState<_CoverPage> {
  // De aquí parte el vuelo hasta el detalle de la ocasión.
  final GlobalKey _cardKey = GlobalKey();
  final GlobalKey _numberKey = GlobalKey();

  /// En una ventana baja (el móvil apaisado) la portada va en dos zonas y
  /// baja, para que la lista se vea.
  bool get _short =>
      MediaQuery.sizeOf(context).height < RegalosBreakpoints.minHeight;

  /// Los tokens de esta celebración: con «Temas de ocasión», en su color.
  RegalosTokens _tokens(bool themed) {
    final t = RegalosTokens.of(context);
    if (!themed) return t;
    return t.copyWith(
      occasion: OccasionTheme.forOccasion(widget.next.occasion),
    );
  }

  TextStyle _numberStyle(RegalosTokens t) => t.styles
      .countdownNumber(CountdownSize.large, t.ink)
      .copyWith(
        fontSize: _short ? 36 : 72,
        height: 1,
        fontWeight: FontWeight.w600,
        letterSpacing: _short ? -1.5 : -3,
      );

  void _open() {
    final next = widget.next;
    final occasion = next.occasion;
    ref
        .read(occasionYearRequestProvider.notifier)
        .ask(occasion.id, next.date.year);
    final t = _tokens(ref.read(appearanceProvider).occasionThemes);
    final navigator = Navigator.of(context, rootNavigator: true);
    final root = navigator.context.findRenderObject();
    final card = root == null ? null : measureRect(_cardKey, root);
    final number = root == null ? null : measureRect(_numberKey, root);
    if (card == null || number == null) {
      context.push('/occasions/${occasion.id}?from=people');
      return;
    }
    final style = _numberStyle(t);
    unawaited(
      navigator.push<void>(
        OccasionExpandRoute(
          reduce: RegalosMotion.of(context).reduce,
          source: OccasionExpandSource(
            cardKey: _cardKey,
            numberKey: _numberKey,
            card: card,
            number: number,
            days: next.days,
            numberStyle: style.copyWith(
              fontSize: _figureScaler(context).scale(style.fontSize!),
            ),
            soft: t.soft,
            surface: t.bg,
          ),
          builder: (_) =>
              OccasionDetailScreen(occasionId: occasion.id, fromPeople: true),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final themed = ref.watch(
      appearanceProvider.select((a) => a.occasionThemes),
    );
    final t = _tokens(themed);
    final next = widget.next;
    final people = ref.watch(familyFullViewProvider).recipientsById;
    final figures = ref.watch(coverFiguresProvider((next, l10n)));
    final title = occasionTitle(
      l10n,
      next.occasion,
      personName: people[next.occasion.recipientId]?.name,
    );
    final date = fullDate(next.date, l10n.localeName);
    final today = next.days == 0;
    final unit = l10n.daysUnit(next.days);
    final when = today ? l10n.occasionDaysLeft(0) : '${next.days} $unit';
    final scaler = _figureScaler(context);
    final short = _short;
    // Con letra muy grande el texto se queda con todo el ancho; algo grande,
    // el dibujo le cede sitio.
    final large = isLargeText(context);
    final bigger = MediaQuery.textScalerOf(context).scale(16) > 16 * 1.15;

    // En una ventana baja, la portada y las cuentas van lado a lado.
    final beside = short && figures.counted;
    const gap = 10.0;
    const shortArt = 76.0;
    // La cifra de la portada baja va a la derecha del título, en su hueco.
    const shortCount = 112.0;
    final inner = widget.width - 32;
    final surfaceWidth = beside ? (inner - gap) * 3 / 5 : inner;
    // El dibujo solo cabe en la portada baja si sobra ancho.
    final artInShort = !bigger && surfaceWidth >= 420;
    final titleWidth = short
        ? surfaceWidth - 28 - shortCount - 10 - (artInShort ? shortArt + 8 : 0)
        : surfaceWidth - 38;

    final titleStyle = DefaultTextStyle.of(context).style
        .merge(t.styles.screenTitle)
        .copyWith(color: t.ink, fontSize: short ? 22 : 30, height: 1.1);
    final fit = fitCoverTitle(
      title,
      style: titleStyle,
      scaler: MediaQuery.textScalerOf(context),
      width: titleWidth,
      maxLines: short ? 2 : 3,
      min: short ? 16 : 18,
    );
    final heading = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          fit.text,
          maxLines: short ? 2 : 3,
          overflow: TextOverflow.ellipsis,
          style: titleStyle.copyWith(fontSize: fit.size),
        ),
        const SizedBox(height: 4),
        Text(date, style: t.styles.meta.copyWith(color: t.ink)),
        if (figures.line case final line?) ...[
          const SizedBox(height: 6),
          Text(
            line,
            style: t.styles.meta.copyWith(
              color: t.ink,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ],
    );
    // La cifra y «días»; hoy, solo «Hoy». Si no caben, encogen juntas.
    final countdown = MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: scaler),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: short
            ? AlignmentDirectional.centerEnd
            : AlignmentDirectional.bottomStart,
        child: today
            ? Text(
                when,
                key: _numberKey,
                style: _numberStyle(t).copyWith(fontSize: short ? 34 : 56),
              )
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  RollingNumber(
                    key: _numberKey,
                    value: next.days,
                    style: _numberStyle(t),
                    rollFromEmpty: true,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    unit,
                    style: t.styles.label.copyWith(
                      color: t.ink,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
      ),
    );
    final art = VisperaGiftArt(look: themed ? t.occasion : null);

    final surface = _CoverSurface(
      surfaceKey: _cardKey,
      color: t.soft,
      short: short,
      label: [when, title, date, ?figures.line].join('. '),
      onTap: _open,
      child: short
          ? Row(
              children: [
                Expanded(child: heading),
                const SizedBox(width: 10),
                SizedBox(width: shortCount, child: countdown),
                if (artInShort) ...[
                  const SizedBox(width: 8),
                  SizedBox(width: shortArt, child: art),
                ],
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                heading,
                const SizedBox(height: 12),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(flex: 11, child: countdown),
                    if (!large) ...[
                      const SizedBox(width: 8),
                      Expanded(
                        flex: bigger ? 8 : 10,
                        child: Align(
                          alignment: Alignment.bottomRight,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 190),
                            child: art,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
      child: beside
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(flex: 3, child: surface),
                const SizedBox(width: gap),
                Expanded(
                  flex: 2,
                  child: _Tiles(
                    figures: figures,
                    onTap: _open,
                    width: (inner - gap) * 2 / 5,
                    short: true,
                  ),
                ),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: surface),
                if (figures.counted) ...[
                  const SizedBox(height: 10),
                  _Tiles(figures: figures, onTap: _open, width: inner),
                ],
              ],
            ),
    );
  }
}

/// El recuadro grande de la portada: se toca entero.
class _CoverSurface extends StatelessWidget {
  const _CoverSurface({
    required this.label,
    required this.onTap,
    required this.child,
    this.surfaceKey,
    this.color,
    this.short = false,
  });

  /// El pastel de la celebración; sin él, el del tema.
  final Color? color;

  /// La portada baja de una ventana apaisada.
  final bool short;
  final String label;
  final VoidCallback onTap;
  final Widget child;
  final Key? surfaceKey;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    return Semantics(
      container: true,
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: PointerSurface(
        child: Material(
          key: surfaceKey,
          color: color ?? t.soft,
          borderRadius: RegalosShape.card,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Container(
              constraints: BoxConstraints(minHeight: short ? 88 : 204),
              padding: short
                  ? const EdgeInsets.fromLTRB(16, 10, 12, 10)
                  : const EdgeInsets.fromLTRB(22, 20, 16, 18),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

/// Las tres cuentas, en sus tres pasteles. Con letra muy grande, una debajo
/// de otra.
class _Tiles extends StatelessWidget {
  const _Tiles({
    required this.figures,
    required this.onTap,
    required this.width,
    this.short = false,
  });

  final CoverFigures figures;
  final VoidCallback onTap;

  /// El ancho de las tres juntas.
  final double width;

  /// Al lado de la portada baja: siempre en fila.
  final bool short;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final stacked =
        !short && MediaQuery.textScalerOf(context).scale(16) > 16 * 1.5;
    final t = RegalosTokens.of(context);
    var labelStyle = t.styles.meta.copyWith(color: t.textOnSoft);
    if (!stacked) {
      // Cada cuenta se queda con un tercio, menos sus márgenes.
      final room = (width - 16) / 3 - 12;
      final effective = DefaultTextStyle.of(context).style.merge(labelStyle);
      var factor = 1.0;
      for (final label in [
        l10n.familyLegendToBuy,
        l10n.sectionToArrive,
        l10n.boardLaneWrap,
      ]) {
        final fit = FitText.measure(
          text: label,
          effective: effective,
          scaler: MediaQuery.textScalerOf(context),
          direction: Directionality.of(context),
          maxWidth: room,
          normalFloor: 0.8,
        );
        if (fit.factor < factor) factor = fit.factor;
      }
      if (factor < 1) {
        labelStyle = labelStyle.copyWith(
          fontSize: effective.fontSize! * factor,
        );
      }
    }
    final tiles = [
      _Tile(
        key: const ValueKey<String>('vispera-to-buy'),
        count: figures.toBuy,
        label: l10n.familyLegendToBuy,
        pair: kVisperaWarm,
        onTap: onTap,
        row: stacked,
        labelStyle: labelStyle,
      ),
      _Tile(
        key: const ValueKey<String>('vispera-to-arrive'),
        count: figures.toArrive,
        label: l10n.sectionToArrive,
        pair: kVisperaCool,
        onTap: onTap,
        row: stacked,
        labelStyle: labelStyle,
      ),
      _Tile(
        key: const ValueKey<String>('vispera-to-wrap'),
        count: figures.toWrap,
        label: l10n.boardLaneWrap,
        pair: t.accent as VisperaPair,
        onTap: onTap,
        row: stacked,
        labelStyle: labelStyle,
      ),
    ];
    if (stacked) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, tile) in tiles.indexed) ...[
            if (i > 0) const SizedBox(height: 8),
            tile,
          ],
        ],
      );
    }
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, tile) in tiles.indexed) ...[
            if (i > 0) const SizedBox(width: 8),
            Expanded(child: tile),
          ],
        ],
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({
    super.key,
    required this.count,
    required this.label,
    required this.pair,
    required this.onTap,
    required this.row,
    required this.labelStyle,
  });

  final int count;
  final String label;

  /// El de los tres rótulos, al tamaño en que ninguno parte una palabra.
  final TextStyle labelStyle;
  final VisperaPair pair;
  final VoidCallback onTap;

  /// La cifra al lado del rótulo (apiladas) en vez de encima.
  final bool row;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final number = MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: _figureScaler(context)),
      child: RollingNumber(
        value: count,
        style: t.styles.stat.copyWith(
          color: t.text,
          fontSize: 26,
          height: 1.15,
        ),
      ),
    );
    final text = Text(
      label,
      textAlign: row ? TextAlign.start : TextAlign.center,
      style: labelStyle,
    );
    return Semantics(
      container: true,
      button: true,
      label: '$count $label',
      excludeSemantics: true,
      onTap: onTap,
      child: PointerSurface(
        child: Material(
          color: pair.surfaceOf(t.isDark),
          borderRadius: RegalosShape.chip,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: 6,
                vertical:
                    MediaQuery.sizeOf(context).height <
                        RegalosBreakpoints.minHeight
                    ? 6
                    : 12,
              ),
              child: row
                  ? Row(
                      children: [
                        const SizedBox(width: 8),
                        number,
                        const SizedBox(width: 12),
                        Expanded(child: text),
                      ],
                    )
                  : Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [number, const SizedBox(height: 4), text],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Sin celebraciones a la vista: la portada lo dice y lleva a Ocasiones.
class _EmptyCover extends StatelessWidget {
  const _EmptyCover();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final large = isLargeText(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
      child: _CoverSurface(
        label: '${l10n.emptyOccasionsTitle}. ${l10n.emptyOccasionsMessage}',
        onTap: () => context.go('/occasions'),
        child: Row(
          children: [
            Expanded(
              flex: 11,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  FitText(
                    l10n.emptyOccasionsTitle,
                    style: t.styles.screenTitleSmall.copyWith(color: t.ink),
                    normalFloor: 0.6,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    l10n.emptyOccasionsMessage,
                    style: t.styles.meta.copyWith(color: t.ink),
                  ),
                ],
              ),
            ),
            if (!large) ...[
              const SizedBox(width: 8),
              Expanded(
                flex: 10,
                child: Align(
                  alignment: Alignment.bottomRight,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: 210),
                    child: VisperaGiftArt(),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
