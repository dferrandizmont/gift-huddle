import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/motion/haptics.dart';
import '../../../core/layout/pane_scope.dart';
import '../../../core/motion/stagger.dart';
import '../../../core/motion/value_switcher.dart';
import '../../../core/theme/regalos_motion.dart';
import '../../../core/theme/accent_palette.dart';
import '../../../core/theme/app_color.dart';
import '../../../core/theme/color_correction.dart';
import '../../../core/theme/neutral_palette.dart';
import '../../../core/theme/gift_status.dart';
import '../../../core/theme/regalos_shape.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/theme/vispera.dart';
import '../../../core/layout/window_class.dart';
import '../../../core/widgets/countdown_card.dart';
import '../../../core/widgets/gift_row.dart';
import '../../../core/widgets/regalos_switch.dart';
import '../../../core/widgets/screen_header.dart';
import '../../../core/widgets/spring_pulse.dart';
import '../../../core/widgets/section_header.dart';
import '../../../core/widgets/stroke_icon.dart';
import '../../../l10n/app_localizations.dart';
import '../../web_device/application/web_app_provider.dart';
import '../application/appearance_provider.dart';
import 'color_editor.dart';
import 'settings_column.dart';

/// Nombre del color en el idioma de la app.
extension AccentIdL10n on AccentId {
  String label(AppLocalizations l10n) => switch (this) {
    AccentId.lavender => l10n.accentLavender,
    AccentId.sage => l10n.accentSage,
    AccentId.peach => l10n.accentPeach,
    AccentId.sky => l10n.accentSky,
    AccentId.rose => l10n.accentRose,
    AccentId.butter => l10n.accentButter,
  };
}

/// Nombre de una casilla de «Color».
extension AppColorL10n on AppColor {
  String label(AppLocalizations l10n) => switch (this) {
    AppColor.forest => l10n.accentForest,
    AppColor.custom => l10n.accentCustom,
    _ => accentId!.label(l10n),
  };
}

extension AppearanceL10n on AppearanceSettings {
  /// Lo que dice la fila de Apariencia en Ajustes: el diseño si es «Víspera»
  /// y, si no, el color.
  String summary(AppLocalizations l10n) => vispera
      ? l10n.accentVispera
      : color == AppColor.custom
      ? l10n.accentCustomShort
      : color.label(l10n);

  /// Lo elegido en «Color», a la derecha de su cabecera.
  String colorName(AppLocalizations l10n) => color == AppColor.custom
      ? l10n.accentCustomValue(hexOfRgb(customColor!))
      : color.label(l10n);
}

/// Ajustes › Apariencia: diseño, color, tema, temas de ocasión y vista
/// previa.
class AppearanceScreen extends ConsumerWidget {
  const AppearanceScreen({super.key, this.embedded = false});

  /// Si va apilado en la columna de Ajustes del tablero de la web.
  final bool embedded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final settings = ref.watch(appearanceProvider);
    final notifier = ref.read(appearanceProvider.notifier);
    final haptics = ref.read(hapticsProvider);
    final hapticsOn = ref.watch(hapticsEnabledProvider);

    Future<void> pickCustom() async {
      // En la web ancha, un diálogo como los demás; en el resto, una hoja.
      final dialog =
          ref.read(webAppProvider) &&
          WindowClass.of(context) != WindowClass.compact;
      final rgb = await showColorEditor(
        context,
        design: settings.design,
        initial: settings.customColor ?? settings.color.seed,
        dialog: dialog,
      );
      if (rgb == null) return;
      haptics.selection();
      notifier.setCustomColor(rgb);
    }

    // Entran los bloques, no las piezas sueltas (§1.6): el diseño, el color,
    // el tema, los dos interruptores y la vista previa.
    var order = 0;
    final body = <Widget>[
      StaggerItem(
        index: order++,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SectionHeader(
              title: l10n.appearanceDesignSection,
              bordered: false,
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
            ),
            _DesignPicker(
              settings: settings,
              onSelected: (design) {
                if (design != settings.design) {
                  haptics.selection();
                }
                notifier.setDesign(design);
              },
            ),
          ],
        ),
      ),
      StaggerItem(
        index: order++,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _ColorHeader(
              title: l10n.appearanceColorSection,
              name: settings.colorName(l10n),
            ),
            _ColorGrid(
              settings: settings,
              onSelected: (color) {
                if (color != settings.color) {
                  haptics.selection();
                }
                notifier.setColor(color);
              },
              onCustom: pickCustom,
            ),
          ],
        ),
      ),
      StaggerItem(
        index: order++,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SectionHeader(
              title: l10n.appearanceThemeSection,
              bordered: false,
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            ),
            _ThemeModeSelector(
              selected: settings.themeMode,
              groupLabel: l10n.appearanceThemeGroup,
              onSelected: (mode) {
                if (mode != settings.themeMode) {
                  haptics.selection();
                }
                notifier.setThemeMode(mode);
              },
            ),
          ],
        ),
      ),
      StaggerItem(
        index: order++,
        child: _ToggleRow(
          title: l10n.appearanceOccasionTitle,
          hint: l10n.appearanceOccasionHint,
          value: settings.occasionThemes,
          topMargin: 14,
          onChanged: (v) => notifier.setOccasionThemes(enabled: v),
        ),
      ),
      StaggerItem(
        index: order++,
        child: _ToggleRow(
          title: l10n.appearanceHapticsTitle,
          topMargin: 0,
          topBorder: false,
          hint: l10n.appearanceHapticsHint,
          value: hapticsOn,
          onChanged: (v) {
            // Al encenderlas se nota; al apagarlas ya no suena nada.
            ref.read(hapticsEnabledProvider.notifier).set(enabled: v);
            if (v) {
              haptics.selection();
            }
          },
        ),
      ),
      StaggerItem(
        index: order++,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SectionHeader(
              title: l10n.appearancePreview,
              bordered: false,
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
            ),
            const _Preview(),
          ],
        ),
      ),
    ];
    if (embedded) {
      return StaggerScope(
        animate: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            EmbeddedSectionHeader(title: l10n.settingsAppearance),
            ...body,
          ],
        ),
      );
    }
    return Scaffold(
      body: StaggerScope(
        // En dos paneles el detalle ya cambia con su propio eje: no repite
        // la entrada escalonada.
        animate: PaneScope.roleOf(context) != PaneRole.detail,
        child: SafeArea(
          bottom: false,
          child: ListView(
            padding: settingsColumnPadding(context),
            children: [
              ScreenHeader(
                eyebrow: l10n.navSettings,
                title: l10n.settingsAppearance,
                backLabel: l10n.backTo(l10n.navSettings),
                onBack: () =>
                    context.canPop() ? context.pop() : context.go('/settings'),
              ),
              ...body,
            ],
          ),
        ),
      ),
    );
  }
}

/// Una fila con título, frase y un interruptor, entre dos filetes.
class _ToggleRow extends StatelessWidget {
  const _ToggleRow({
    required this.title,
    required this.hint,
    required this.value,
    required this.onChanged,
    this.topMargin = 14,
    this.topBorder = true,
  });

  final String title;
  final String hint;
  final bool value;
  final ValueChanged<bool> onChanged;
  final double topMargin;
  final bool topBorder;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    return Container(
      margin: EdgeInsets.only(top: topMargin),
      padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
      decoration: BoxDecoration(
        border: Border(
          top: topBorder ? BorderSide(color: t.separator) : BorderSide.none,
          bottom: BorderSide(color: t.separator),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ExcludeSemantics(
                  child: Text(title, style: t.styles.rowTitleCompact),
                ),
                Text(hint, style: t.styles.meta),
              ],
            ),
          ),
          const SizedBox(width: 8),
          RegalosSwitch(
            value: value,
            semanticLabel: title,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}

/// La cabecera de «Color»: como [SectionHeader], pero el nombre del color
/// elegido, a la derecha, se cruza con un fundido y 4 px de desplazamiento al
/// cambiar.
class _ColorHeader extends StatelessWidget {
  const _ColorHeader({required this.title, required this.name});

  final String title;
  final String name;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final width = PaneScope.widthOf(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(title, style: t.styles.sectionTitle),
            ),
          ),
          const SizedBox(width: 12),
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: width * 0.55),
            child: ValueSwitcher(
              alignment: Alignment.centerRight,
              child: Text(
                name,
                key: ValueKey<String>(name),
                style: t.styles.meta,
                textAlign: TextAlign.end,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Las dos casillas de «Diseño»: un dibujo pequeño de cada uno con el color
/// puesto y su nombre. Si el nombre no cabe al lado del dibujo (letra grande
/// en un móvil estrecho), las dos pasan a llevarlo debajo.
class _DesignPicker extends StatelessWidget {
  const _DesignPicker({required this.settings, required this.onSelected});

  final AppearanceSettings settings;
  final ValueChanged<AppDesign> onSelected;

  static const double _gap = 8;

  /// Lo que ocupa una casilla además del nombre, puesta en fila: márgenes,
  /// dibujo, visto y sus huecos.
  static const double _rowChrome = 10 + 46 + 10 + 4 + 18 + 10;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final labels = {
      AppDesign.classic: l10n.designClassic,
      AppDesign.vispera: l10n.accentVispera,
    };
    var widest = 0.0;
    for (final label in labels.values) {
      final painter = TextPainter(
        text: TextSpan(
          text: label,
          style: t.styles.rowTitleCompact.copyWith(fontWeight: FontWeight.w600),
        ),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      widest = math.max(widest, painter.width);
      painter.dispose();
    }
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: l10n.appearanceDesignGroup,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final stacked =
                widest + _rowChrome > (constraints.maxWidth - _gap) / 2;
            return Row(
              children: [
                for (final design in AppDesign.values) ...[
                  if (design.index > 0) const SizedBox(width: _gap),
                  Expanded(
                    child: _DesignTile(
                      design: design,
                      label: labels[design]!,
                      palette: appPalette(
                        design,
                        settings.color,
                        settings.customColor,
                      ),
                      selected: design == settings.design,
                      stacked: stacked,
                      onTap: () => onSelected(design),
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

class _DesignTile extends StatelessWidget {
  const _DesignTile({
    required this.design,
    required this.label,
    required this.palette,
    required this.selected,
    required this.stacked,
    required this.onTap,
  });

  final AppDesign design;
  final String label;
  final AccentPalette palette;
  final bool selected;
  final bool stacked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final motion = RegalosMotion.of(context);
    final sample = _DesignSample(design: design, palette: palette);
    final name = Text(
      label,
      maxLines: 1,
      style: t.styles.rowTitleCompact.copyWith(
        fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
      ),
    );
    final check = AnimatedOpacity(
      opacity: selected ? 1 : 0,
      duration: RegalosMotion.fade,
      child: StrokeIcon(
        AppIcons.check,
        size: 18,
        color: t.ink,
        strokeWidth: 2.4,
      ),
    );
    return Semantics(
      container: true,
      inMutuallyExclusiveGroup: true,
      enabled: true,
      checked: selected,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        key: ValueKey<String>('design-${design.name}'),
        onTap: onTap,
        borderRadius: RegalosShape.card,
        child: AnimatedContainer(
          duration: motion.duration(RegalosSprings.softDuration),
          curve: motion.curve(RegalosCurves.soft),
          constraints: const BoxConstraints(minHeight: 64),
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: selected ? t.soft : t.soft.withValues(alpha: 0),
            borderRadius: RegalosShape.card,
          ),
          // El borde va por encima para que elegir no mueva lo de dentro.
          foregroundDecoration: BoxDecoration(
            border: Border.all(
              color: selected ? t.ink : t.controlBorder,
              width: selected ? 2 : 1,
            ),
            borderRadius: RegalosShape.card,
          ),
          child: stacked
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(children: [sample, const Spacer(), check]),
                    const SizedBox(height: 6),
                    name,
                  ],
                )
              : Row(
                  children: [
                    const SizedBox(width: 2),
                    sample,
                    const SizedBox(width: 10),
                    Expanded(child: name),
                    const SizedBox(width: 4),
                    check,
                  ],
                ),
        ),
      ),
    );
  }
}

/// El dibujo de un diseño: su fondo, tres cuadrados y una raya del acento. El
/// clásico lleva el mismo pastel en los tres y la raya clara; Víspera, sus
/// tres pasteles y la raya llena.
class _DesignSample extends StatelessWidget {
  const _DesignSample({required this.design, required this.palette});

  final AppDesign design;
  final AccentPalette palette;

  @override
  Widget build(BuildContext context) {
    final dark = RegalosTokens.of(context).isDark;
    final accent = palette;
    final neutral = accent is VisperaAccent
        ? accent.neutralOf(dark)
        : (dark ? NeutralPalette.dark : NeutralPalette.light);
    final squares = accent is VisperaAccent
        ? [for (final pair in accent.people) pair.surfaceOf(dark)]
        : List.filled(3, palette.fillOf(dark));
    return Container(
      width: 46,
      height: 36,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: neutral.bg,
        border: Border.all(color: neutral.outline),
        borderRadius: RegalosShape.chip,
      ),
      child: Column(
        children: [
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, color) in squares.indexed) ...[
                  if (i > 0) const SizedBox(width: 2),
                  Expanded(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: color,
                        borderRadius: RegalosShape.hairline,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 4),
          Container(
            height: 5,
            decoration: BoxDecoration(
              color: accent is VisperaAccent
                  ? accent.keyOf(dark)
                  : palette.fillOf(dark),
              border: accent is VisperaAccent
                  ? null
                  : Border.all(color: palette.inkOf(dark)),
              borderRadius: RegalosShape.hairline,
            ),
          ),
        ],
      ),
    );
  }
}

/// Las ocho casillas de «Color», en dos filas de cuatro. No llevan nombre a la
/// vista: el del elegido va en la cabecera.
class _ColorGrid extends StatelessWidget {
  const _ColorGrid({
    required this.settings,
    required this.onSelected,
    required this.onCustom,
  });

  final AppearanceSettings settings;
  final ValueChanged<AppColor> onSelected;

  /// Tocar la casilla propia abre su editor, esté elegida o no.
  final VoidCallback onCustom;

  static const int _columns = 4;
  static const double _gap = 8;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    Widget cell(AppColor color) {
      final custom = color == AppColor.custom;
      final rgb = settings.customColor;
      return _ColorCell(
        color: color,
        label: color.label(l10n),
        value: custom && rgb != null ? hexOfRgb(rgb) : null,
        // Sin color propio todavía, la casilla no enseña ninguno.
        palette: custom && rgb == null
            ? null
            : appPalette(settings.design, color, rgb),
        selected: color == settings.color,
        onTap: custom ? onCustom : () => onSelected(color),
      );
    }

    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: l10n.appearanceColorGroup,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
        child: Column(
          children: [
            for (
              var row = 0;
              row < AppColor.values.length;
              row += _columns
            ) ...[
              if (row > 0) const SizedBox(height: _gap),
              Row(
                children: [
                  for (final (i, color)
                      in AppColor.values.skip(row).take(_columns).indexed) ...[
                    if (i > 0) const SizedBox(width: _gap),
                    Expanded(child: cell(color)),
                  ],
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Una casilla de color: el pastel, con una franja del color lleno al pie. Al
/// elegirla, el marco se ajusta alrededor con `snap` (y se abre al soltarla),
/// el visto entra con un rebote y, mientras se pulsa, la casilla se hunde un
/// poco. Con «Reducir movimiento» el marco y el visto solo se funden.
class _ColorCell extends StatefulWidget {
  const _ColorCell({
    required this.color,
    required this.label,
    required this.value,
    required this.palette,
    required this.selected,
    required this.onTap,
  });

  final AppColor color;
  final String label;

  /// El código del color propio, para el lector de pantalla.
  final String? value;

  /// `null` en la casilla propia sin color guardado.
  final AccentPalette? palette;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_ColorCell> createState() => _ColorCellState();
}

class _ColorCellState extends State<_ColorCell>
    with SingleTickerProviderStateMixin {
  /// 0 sin elegir, 1 elegida: manda el marco y la opacidad del visto.
  late final AnimationController _ring = AnimationController(
    vsync: this,
    value: widget.selected ? 1 : 0,
    animationBehavior: AnimationBehavior.preserve,
  );
  final GlobalKey<SpringPulseState> _check = GlobalKey<SpringPulseState>();
  bool _pressed = false;

  @override
  void didUpdateWidget(_ColorCell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected == widget.selected) {
      return;
    }
    final motion = RegalosMotion.of(context);
    if (widget.selected) {
      _ring.animateTo(
        1,
        duration: motion.duration(RegalosSprings.snapDuration),
        curve: motion.curve(RegalosCurves.snap),
      );
      _check.currentState?.play(from: 0.4);
    } else {
      _ring.animateTo(
        0,
        duration: motion.duration(RegalosCurves.foldDuration),
        curve: motion.curve(RegalosCurves.fold),
      );
    }
  }

  @override
  void dispose() {
    _ring.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final reduce = RegalosMotion.of(context).reduce;
    final custom = widget.color == AppColor.custom;
    final p = widget.palette;
    final dark = t.isDark;
    final ink = p?.inkOf(dark) ?? t.text;
    return Semantics(
      container: true,
      inMutuallyExclusiveGroup: true,
      enabled: true,
      checked: widget.selected,
      button: custom ? true : null,
      label: widget.label,
      value: widget.value,
      onTapHint: custom ? l10n.accentCustomOpenHint : null,
      onTap: widget.onTap,
      excludeSemantics: true,
      child: InkWell(
        key: ValueKey<String>('color-${widget.color.name}'),
        onTap: widget.onTap,
        onHighlightChanged: (down) {
          if (_pressed != down) {
            setState(() => _pressed = down);
          }
        },
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
        borderRadius: RegalosShape.chip,
        // Al pulsar se hunde en 80 ms y vuelve con `soft`.
        child: AnimatedScale(
          scale: _pressed && !reduce ? 0.95 : 1,
          duration: _pressed
              ? const Duration(milliseconds: 80)
              : RegalosSprings.softDuration,
          curve: _pressed ? Curves.linear : RegalosCurves.soft,
          child: SizedBox(
            height: 48,
            child: Stack(
              fit: StackFit.expand,
              clipBehavior: Clip.none,
              children: [
                DecoratedBox(
                  key: ValueKey<String>('swatch-${widget.color.name}'),
                  position: DecorationPosition.foreground,
                  decoration: BoxDecoration(
                    border: Border.all(color: p?.borderOf(dark) ?? t.outline),
                    borderRadius: RegalosShape.chip,
                  ),
                  child: ClipRRect(
                    borderRadius: RegalosShape.chip,
                    child: ColoredBox(
                      color: p?.fillOf(dark) ?? t.surface,
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: Container(
                          height: 9,
                          decoration: BoxDecoration(
                            color: p?.inkOf(dark),
                            gradient: p == null
                                ? const LinearGradient(colors: kHueColors)
                                : null,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                // El visto marca la elegida: no depende solo del marco.
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Center(
                    child: AnimatedBuilder(
                      animation: _ring,
                      builder: (context, child) => Opacity(
                        opacity: _ring.value.clamp(0.0, 1.0),
                        child: child,
                      ),
                      child: SpringPulse(
                        key: _check,
                        child: StrokeIcon(
                          AppIcons.check,
                          color: ink,
                          strokeWidth: 2.6,
                        ),
                      ),
                    ),
                  ),
                ),
                if (custom)
                  // Sin color, el lápiz solo y en el centro; con él, arriba a
                  // la derecha, para dejar sitio al visto.
                  Positioned(
                    top: p == null ? 11 : 5,
                    right: p == null ? 0 : 5,
                    left: p == null ? 0 : null,
                    child: Center(
                      child: StrokeIcon(AppIcons.edit, size: 16, color: ink),
                    ),
                  ),
                AnimatedBuilder(
                  animation: _ring,
                  builder: (context, _) {
                    final r = _ring.value.clamp(0.0, 1.0);
                    // Con «Reducir movimiento» el marco no crece: tiene su
                    // sitio y solo cambia el alfa.
                    final grow = reduce ? 1.0 : r;
                    if (r <= 0) return const SizedBox.shrink();
                    return Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Positioned(
                          key: ValueKey<String>(
                            'swatch-ring-${widget.color.name}',
                          ),
                          left: -4 * grow,
                          top: -4 * grow,
                          right: -4 * grow,
                          bottom: -4 * grow,
                          child: IgnorePointer(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                border: Border.all(
                                  color: t.text.withValues(alpha: r),
                                  width: 2,
                                ),
                                borderRadius: RegalosShape.card,
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// El selector de tema: un recuadro con el color de relleno que se desliza de
/// un segmento al otro con `snap` (cambio de forma, no un corte) y, a la vez,
/// el texto de cada segmento pasa de color. Con «Reducir movimiento» el
/// recuadro no viaja: cada segmento se funde en 150 ms.
class _ThemeModeSelector extends StatefulWidget {
  const _ThemeModeSelector({
    required this.selected,
    required this.groupLabel,
    required this.onSelected,
  });

  final ThemeMode selected;
  final String groupLabel;
  final ValueChanged<ThemeMode> onSelected;

  @override
  State<_ThemeModeSelector> createState() => _ThemeModeSelectorState();
}

class _ThemeModeSelectorState extends State<_ThemeModeSelector>
    with SingleTickerProviderStateMixin {
  static const List<ThemeMode> _modes = [
    ThemeMode.system,
    ThemeMode.light,
    ThemeMode.dark,
  ];

  /// Posición del recuadro en segmentos (0, 1 o 2); sin límites para dejar
  /// pasar el sobrepaso mínimo del muelle.
  late final AnimationController _pos = AnimationController.unbounded(
    vsync: this,
    value: _modes.indexOf(widget.selected).toDouble(),
    animationBehavior: AnimationBehavior.preserve,
  );

  /// De dónde viene y adónde va el último cambio (en segmentos). Con
  /// «Reducir movimiento» solo se funden esos dos: el del medio no parpadea
  /// al saltar de un extremo al otro.
  late double _from = _pos.value;
  late double _target = _pos.value;

  @override
  void didUpdateWidget(_ThemeModeSelector oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected == widget.selected) {
      return;
    }
    final target = _modes.indexOf(widget.selected).toDouble();
    // La velocidad del recuadro que ya iba de camino se conserva: tocar otro
    // segmento a mitad de viaje no frena en seco.
    final velocity = _pos.velocity;
    _from = _pos.value;
    _target = target;
    _pos.stop();
    if (RegalosMotion.of(context).reduce) {
      _pos.value = _from;
      _pos.animateTo(
        target,
        duration: RegalosMotion.fade,
        curve: Curves.linear,
      );
    } else {
      _pos.animateWith(
        SpringSimulation(
          RegalosSprings.snap,
          _pos.value,
          target,
          velocity,
          snapToEnd: true,
        ),
      );
    }
  }

  /// Cuánto cubre el recuadro al segmento [i] (0 a 1). Con movimiento, lo
  /// cerca que pasa el recuadro; con «Reducir movimiento», el progreso del
  /// fundido: sube el destino, baja el origen y el resto no se toca.
  double _coverOf(int i, {required bool reduce}) {
    if (!reduce) {
      return (1 - (_pos.value - i).abs()).clamp(0.0, 1.0);
    }
    final span = _target - _from;
    if (span == 0) {
      return i == _target ? 1 : 0;
    }
    final t = ((_pos.value - _from) / span).clamp(0.0, 1.0);
    if (i == _target) {
      return t;
    }
    return i == _from ? 1 - t : 0;
  }

  @override
  void dispose() {
    _pos.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final reduce = RegalosMotion.of(context).reduce;
    final labels = {
      ThemeMode.system: l10n.themeSystem,
      ThemeMode.light: l10n.themeLight,
      ThemeMode.dark: l10n.themeDark,
    };
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: widget.groupLabel,
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 16),
        padding: const EdgeInsets.all(2),
        decoration: BoxDecoration(
          border: Border.all(color: t.controlBorder),
          borderRadius: RegalosShape.chip,
        ),
        child: Stack(
          children: [
            // El recuadro que se desliza, debajo de los textos. Con reducir
            // movimiento, un relleno por segmento que sube y baja de opacidad.
            Positioned.fill(
              child: AnimatedBuilder(
                animation: _pos,
                builder: (context, _) {
                  final box = DecoratedBox(
                    decoration: BoxDecoration(
                      color: t.fill,
                      borderRadius: BorderRadius.circular(
                        RegalosShape.repartoChipRadius,
                      ),
                    ),
                  );
                  if (!reduce) {
                    return FractionallySizedBox(
                      key: const ValueKey<String>('theme-box'),
                      widthFactor: 1 / _modes.length,
                      alignment: Alignment(
                        -1 + 2 * _pos.value / (_modes.length - 1),
                        0,
                      ),
                      child: box,
                    );
                  }
                  return Row(
                    children: [
                      for (var i = 0; i < _modes.length; i++)
                        Expanded(
                          child: Opacity(
                            key: ValueKey<String>('theme-fill-$i'),
                            opacity: _coverOf(i, reduce: true),
                            child: box,
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
            AnimatedBuilder(
              animation: _pos,
              builder: (context, _) => Row(
                children: [
                  for (var i = 0; i < _modes.length; i++)
                    Expanded(
                      child: _Segment(
                        label: labels[_modes[i]]!,
                        selected: _modes[i] == widget.selected,
                        // 1 con el recuadro encima, 0 lejos: el color del
                        // texto sigue al recuadro.
                        cover: _coverOf(i, reduce: reduce),
                        onTap: () => widget.onSelected(_modes[i]),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Segment extends StatelessWidget {
  const _Segment({
    required this.label,
    required this.selected,
    required this.cover,
    required this.onTap,
  });

  final String label;
  final bool selected;

  /// Cuánto cubre el recuadro deslizante a este segmento (0 a 1).
  final double cover;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    return Semantics(
      container: true,
      inMutuallyExclusiveGroup: true,
      enabled: true,
      checked: selected,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(RegalosShape.repartoChipRadius),
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: t.styles.label.copyWith(
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: Color.lerp(t.text, t.onFill, cover),
            ),
          ),
        ),
      ),
    );
  }
}

/// Fila de regalo y cuenta atrás con el acento y el tema actuales.
class _Preview extends StatelessWidget {
  const _Preview();

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final locale = l10n.localeName;
    final today = clock.now();
    final price = NumberFormat.currency(
      locale: locale,
      symbol: '€',
      decimalDigits: 2,
    ).format(49.99);

    // Próximos Reyes (6 de enero).
    var kings = DateTime.utc(today.year, 1, 6);
    final todayUtc = DateTime.utc(today.year, today.month, today.day);
    if (kings.isBefore(todayUtc)) kings = DateTime.utc(today.year + 1, 1, 6);
    final days = kings.difference(todayUtc).inDays;

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        border: Border.all(color: t.separator),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        children: [
          GiftRow(
            name: l10n.previewGiftName,
            giverName: l10n.previewGiver,
            giverColorIndex: 0,
            price: price,
            status: GiftStatus.bought,
            bordered: false,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: CountdownCard(
              days: days,
              title: l10n.countdownDaysFor(days, l10n.previewOccasion),
              date: l10n.todayIs(today),
            ),
          ),
        ],
      ),
    );
  }
}
