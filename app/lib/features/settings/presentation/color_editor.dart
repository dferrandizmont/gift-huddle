import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../../core/layout/window_class.dart';
import '../../../core/motion/sheet_motion.dart';
import '../../../core/theme/app_color.dart';
import '../../../core/theme/color_correction.dart';
import '../../../core/theme/regalos_shape.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/close_route.dart';
import '../../../core/widgets/confirm_dialog.dart';
import '../../../core/widgets/unsaved_forms.dart';
import '../../../l10n/app_localizations.dart';

/// Abre el editor del color propio y devuelve el color elegido (`0xRRGGBB`), o
/// `null` si se cancela: hasta «Usar este color» nada cambia.
///
/// Es una hoja; con [dialog] (la web ancha), un diálogo como los demás.
Future<int?> showColorEditor(
  BuildContext context, {
  required AppDesign design,
  required int initial,
  required bool dialog,
}) {
  if (dialog) {
    return showRegalosDialog<int>(
      context,
      builder: (_) => RegalosDialogSurface(
        scrollable: true,
        child: ColorEditor(design: design, initial: initial),
      ),
    );
  }
  return showRegalosSheet<int>(
    context,
    isScrollControlled: true,
    useSafeArea: true,
    // El tope va en la hoja y no en la columna de la ruta: la columna va
    // centrada y `useSafeArea` le restaba dentro los márgenes de la cámara o
    // de la barra lateral aunque no llegara a tocarlos (tumbada, 510 en vez
    // de 560).
    maxWidth: double.infinity,
    constraints: const BoxConstraints(maxWidth: RegalosLayout.sheetWidth),
    builder: (context) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: ColorEditor(design: design, initial: initial),
        ),
      ),
    ),
  );
}

enum _Field { hex, red, green, blue }

/// El color propio: el área de saturación y brillo, la barra de matiz, los
/// campos Hex y R, G, B (todos a la vez el mismo color) y la muestra de lo
/// pedido junto a lo que la app usará para que se lea.
class ColorEditor extends StatefulWidget {
  const ColorEditor({super.key, required this.design, required this.initial});

  /// El diseño puesto: de él sale cómo se corrige el color.
  final AppDesign design;

  /// El color con el que se abre (`0xRRGGBB`).
  final int initial;

  @override
  State<ColorEditor> createState() => _ColorEditorState();
}

class _ColorEditorState extends State<ColorEditor> {
  late int _rgb = widget.initial;

  /// Se guarda aparte del RGB: con saturación o brillo a cero el matiz se
  /// perdería al ir y volver.
  late Hsv _hsv = hsvOfRgb(widget.initial);

  late final Map<_Field, TextEditingController> _text = {
    for (final field in _Field.values)
      field: TextEditingController(text: _valueOf(field)),
  };
  late final Map<_Field, FocusNode> _focus = {
    for (final field in _Field.values)
      field: FocusNode(debugLabel: field.name)
        ..addListener(() => _onFocus(field)),
  };

  /// Los campos cuyo aviso se está enseñando.
  final Set<_Field> _wrong = {};

  @override
  void dispose() {
    for (final controller in _text.values) {
      controller.dispose();
    }
    for (final node in _focus.values) {
      node.dispose();
    }
    super.dispose();
  }

  String _valueOf(_Field field) => switch (field) {
    _Field.hex => hexOfRgb(_rgb),
    _Field.red => '${(_rgb >> 16) & 0xFF}',
    _Field.green => '${(_rgb >> 8) & 0xFF}',
    _Field.blue => '${_rgb & 0xFF}',
  };

  static int? _channel(String text) {
    final trimmed = text.trim();
    if (!RegExp(r'^\d{1,3}$').hasMatch(trimmed)) return null;
    final value = int.parse(trimmed);
    return value <= 255 ? value : null;
  }

  bool _valid(_Field field) => field == _Field.hex
      ? parseHexColor(_text[field]!.text) != null
      : _channel(_text[field]!.text) != null;

  /// Lo que ya no puede acabar siendo un valor: se dice sin esperar a que se
  /// salga del campo.
  bool _hopeless(_Field field) {
    final text = _text[field]!.text.trim();
    if (text.isEmpty) return false;
    if (field != _Field.hex) return _channel(text) == null;
    return !RegExp(r'^#?[0-9a-fA-F]{0,6}$').hasMatch(text);
  }

  /// Pone [rgb] en todo, menos en el campo desde el que se escribe.
  void _apply(int rgb, {Hsv? hsv, _Field? from}) {
    _rgb = rgb;
    if (hsv != null) {
      _hsv = hsv;
    } else {
      final read = hsvOfRgb(rgb);
      _hsv = (
        h: read.s == 0 || read.v == 0 ? _hsv.h : read.h,
        s: read.s,
        v: read.v,
      );
    }
    for (final field in _Field.values) {
      if (field == from) continue;
      _text[field]!.text = _valueOf(field);
      _wrong.remove(field);
    }
  }

  void _typed(_Field field) {
    setState(() {
      if (!_valid(field)) {
        _hopeless(field) ? _wrong.add(field) : _wrong.remove(field);
        return;
      }
      _wrong.remove(field);
      final text = _text[field]!.text;
      if (field == _Field.hex) {
        _apply(parseHexColor(text)!, from: field);
        return;
      }
      final shift = switch (field) {
        _Field.red => 16,
        _Field.green => 8,
        _ => 0,
      };
      _apply(
        (_rgb & ~(0xFF << shift)) | (_channel(text)! << shift),
        from: field,
      );
    });
  }

  void _onFocus(_Field field) {
    if (_focus[field]!.hasFocus || !mounted) return;
    setState(() {
      if (!_valid(field)) {
        _wrong.add(field);
      } else if (field == _Field.hex) {
        _text[field]!.text = _valueOf(field);
      }
    });
  }

  /// Se toca el área o la barra: el teclado se va y los campos vuelven a decir
  /// el color que se ve.
  void _picked(Hsv hsv) {
    setState(() => _apply(rgbOfHsv(hsv.h, hsv.s, hsv.v), hsv: hsv));
  }

  void _use() {
    final broken = _Field.values.where((f) => !_valid(f)).toList();
    if (broken.isNotEmpty) {
      setState(() => _wrong.addAll(broken));
      _focus[broken.first]!.requestFocus();
      return;
    }
    closeOwnRoute(context, _rgb);
  }

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final window = MediaQuery.sizeOf(context);
    // Cómo quedará: los mismos tokens que tendrá la app con este color.
    final next = RegalosTokens.resolve(
      accent: appPalette(widget.design, AppColor.custom, _rgb),
      brightness: t.brightness,
    );
    final title = Semantics(
      header: true,
      child: Text(l10n.accentCustom, style: t.styles.screenTitleSmall),
    );
    List<Widget> picker(double areaHeight) => [
      _ColorArea(
        height: areaHeight,
        hsv: _hsv,
        color: _opaque(_rgb),
        onChanged: _picked,
      ),
      const SizedBox(height: 4),
      _HueBar(hsv: _hsv, onChanged: _picked),
    ];
    final rest = [
      _fields(context),
      const SizedBox(height: 6),
      _Note(
        errors: [
          if (_wrong.contains(_Field.hex)) l10n.colorEditorHexError,
          if (_wrong.any((f) => f != _Field.hex)) l10n.colorEditorRgbError,
        ],
        verdict: _Verdict(requested: _rgb, tokens: next),
      ),
      const SizedBox(height: 12),
      _actions(context, next),
    ];
    final body = LayoutBuilder(
      builder: (context, constraints) {
        // Un móvil tumbado: el color a la izquierda y lo escrito a la derecha.
        // El título va sobre el color, para que los botones quepan sin
        // desplazar; la derecha no baja de 320, que es lo que piden los dos
        // botones en una fila en catalán.
        if (window.height < 520 && constraints.maxWidth >= 480) {
          // Cada columna es un grupo: el lector de pantalla acaba una antes
          // de empezar la otra, en vez de saltar por alturas.
          Widget column(List<Widget> children) => Semantics(
            container: true,
            explicitChildNodes: true,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          );
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: column([
                  title,
                  const SizedBox(height: 12),
                  ...picker(120),
                ]),
              ),
              const SizedBox(width: 16),
              SizedBox(
                width: math.max(
                  // Con la letra grande, lo que piden los campos en una fila.
                  math.max(320, _fieldNeeds(context).row),
                  (constraints.maxWidth - 16) / 2,
                ),
                child: column(rest),
              ),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            title,
            const SizedBox(height: 12),
            ...picker((window.height * 0.19).clamp(112.0, 168.0)),
            const SizedBox(height: 8),
            ...rest,
          ],
        );
      },
    );
    // Una invitación que llega a medias pregunta antes, como en las demás
    // hojas.
    return UnsavedSheet(
      hasChanges: () => _rgb != widget.initial,
      onSave: _use,
      child: body,
    );
  }

  /// El tipo de lo que se escribe en los campos.
  static TextStyle _fieldStyle(BuildContext context) =>
      RegalosTokens.of(context).styles.body
          .copyWith(fontFeatures: const [FontFeature.tabularFigures()]);

  /// Lo que piden a lo ancho el Hex y cada canal para enseñar su valor más
  /// ancho, y los cuatro en una fila con sus huecos.
  static ({double hex, double channel, double row}) _fieldNeeds(
    BuildContext context,
  ) {
    var style = Theme.of(context).textTheme.bodyLarge!
        .merge(_fieldStyle(context));
    if (MediaQuery.boldTextOf(context)) {
      style = style.copyWith(fontWeight: FontWeight.bold);
    }
    double need(String widest) {
      final painter = TextPainter(
        text: TextSpan(text: widest, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      final width = painter.width;
      painter.dispose();
      // A cada lado, el margen y los 4 que añade el borde; detrás, el cursor.
      return width + 2 * (_fieldInset + 4) + 3;
    }

    final hex = need('#DDDDDD');
    final channel = need('000');
    return (hex: hex, channel: channel, row: hex + 3 * channel + 3 * 8);
  }

  static const double _fieldInset = 6;

  Widget _fields(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    Widget field(_Field id, String label, String spoken) {
      final hex = id == _Field.hex;
      OutlineInputBorder? border(Color color, double width) =>
          _wrong.contains(id)
          ? OutlineInputBorder(
              borderRadius: RegalosShape.field,
              borderSide: BorderSide(color: t.danger, width: width),
            )
          : null;
      return TextField(
        key: ValueKey<String>('color-field-${id.name}'),
        controller: _text[id],
        focusNode: _focus[id],
        autocorrect: false,
        enableSuggestions: false,
        textCapitalization: hex
            ? TextCapitalization.characters
            : TextCapitalization.none,
        keyboardType: hex ? TextInputType.text : TextInputType.number,
        textInputAction: id == _Field.blue
            ? TextInputAction.done
            : TextInputAction.next,
        onChanged: (_) => _typed(id),
        onSubmitted: id == _Field.blue ? (_) => _use() : null,
        style: _fieldStyle(context),
        decoration: InputDecoration(
          // Se ve «R» y se lee «Rojo»: el nombre va en la propia etiqueta. Con
          // otro `Semantics` por fuera se leían los dos.
          label: Text(label, semanticsLabel: spoken),
          floatingLabelBehavior: FloatingLabelBehavior.always,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: _fieldInset,
            vertical: 14,
          ),
          enabledBorder: border(t.danger, 1),
          focusedBorder: border(t.danger, 1.5),
        ),
      );
    }

    final hex = field(_Field.hex, 'Hex', 'Hex');
    final channels = [
      field(_Field.red, 'R', l10n.colorEditorRed),
      field(_Field.green, 'G', l10n.colorEditorGreen),
      field(_Field.blue, 'B', l10n.colorEditorBlue),
    ];
    return Padding(
      // La etiqueta flotante asoma por encima del campo.
      padding: const EdgeInsets.only(top: 6),
      child: LayoutBuilder(
        builder: (context, constraints) {
          // En una fila solo si el Hex y las tres cifras de cada canal caben
          // sin recortarse con el tamaño de letra puesto; si no, el Hex arriba.
          final needs = _fieldNeeds(context);
          final oneRow =
              MediaQuery.textScalerOf(context).scale(15) / 15 <= 1.35 &&
              constraints.maxWidth >= needs.row;
          final row = Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (oneRow) ...[
                Expanded(flex: needs.hex.round(), child: hex),
                const SizedBox(width: 8),
              ],
              for (final (i, channel) in channels.indexed) ...[
                if (i > 0) const SizedBox(width: 8),
                Expanded(flex: needs.channel.round(), child: channel),
              ],
            ],
          );
          if (oneRow) return row;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [hex, const SizedBox(height: 12), row],
          );
        },
      ),
    );
  }

  Widget _actions(BuildContext context, RegalosTokens next) {
    final l10n = AppLocalizations.of(context);
    // Los botones ya van en el color que se está eligiendo.
    return Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 4,
      children: [
        TextButton(
          style: TextButton.styleFrom(foregroundColor: next.ink),
          onPressed: () => closeOwnRoute(context),
          child: Text(l10n.actionCancel),
        ),
        FilledButton(
          key: const ValueKey<String>('color-use'),
          style: FilledButton.styleFrom(
            backgroundColor: next.fill,
            foregroundColor: next.onFill,
          ),
          onPressed: _use,
          child: Text(l10n.colorEditorUse),
        ),
      ],
    );
  }
}

Color _opaque(int rgb) => Color(0xFF000000 | rgb);

int _rgbOf(Color color) => color.toARGB32() & 0xFFFFFF;

/// El hueco entre los campos y los botones: la nota del contraste o, si algo
/// no vale, el aviso. Mide siempre lo que el texto más largo que puede llegar a
/// enseñar con este ancho, idioma y tamaño de letra, así que nada se mueve
/// cuando la nota pasa de una línea a dos al arrastrar ni al salir un aviso.
class _Note extends StatelessWidget {
  const _Note({required this.errors, required this.verdict});

  final List<String> errors;
  final Widget verdict;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final meta = t.styles.meta;
    return LayoutBuilder(
      builder: (context, constraints) {
        double measure(InlineSpan span, double width) {
          var style = DefaultTextStyle.of(context).style.merge(meta);
          if (MediaQuery.boldTextOf(context)) {
            style = style.copyWith(fontWeight: FontWeight.bold);
          }
          final painter = TextPainter(
            text: TextSpan(style: style, children: [span]),
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
            textHeightBehavior: DefaultTextHeightBehavior.maybeOf(context),
            locale: Localizations.maybeLocaleOf(context),
          )..layout(maxWidth: width);
          final height = painter.height;
          painter.dispose();
          return height;
        }

        // El Hex y la cifra más anchos que caben en la frase.
        const hex = '#DDDDDD';
        const figure = '00.0';
        final sentences = [
          l10n.colorEditorAsIs(figure),
          l10n.colorEditorLighter(hex, figure),
          l10n.colorEditorDarker(hex, figure),
        ];
        final textWidth = math.max(
          0.0,
          constraints.maxWidth - _Verdict.besideText,
        );
        var verdictHeight = _Verdict.swatchHeight;
        for (final sentence in sentences) {
          verdictHeight = math.max(
            verdictHeight,
            measure(
              _Verdict.emphasised(sentence, [hex, '$figure:1']),
              textWidth,
            ),
          );
        }
        final errorsHeight = measure(
          TextSpan(
            text: '${l10n.colorEditorHexError}\n${l10n.colorEditorRgbError}',
          ),
          constraints.maxWidth,
        );
        // Con su margen: la nota va a 12 de los campos y el aviso a 6.
        final height = math.max(
          verdictHeight + 2 * _Verdict.inset + 6,
          errorsHeight,
        );
        return ConstrainedBox(
          constraints: BoxConstraints(minHeight: height),
          child: errors.isEmpty
              ? Padding(padding: const EdgeInsets.only(top: 6), child: verdict)
              : Semantics(
                  liveRegion: true,
                  child: Text(
                    errors.join('\n'),
                    style: meta.copyWith(color: t.danger),
                  ),
                ),
        );
      },
    );
  }
}

/// Lo pedido y lo que se usará, con su contraste.
class _Verdict extends StatelessWidget {
  const _Verdict({required this.requested, required this.tokens});

  final int requested;

  /// Los tokens de la app con ese color.
  final RegalosTokens tokens;

  static const double inset = 10;
  static const double swatchHeight = 36;
  static const double _halfWidth = 26;

  /// Lo que no es texto a lo ancho: los márgenes, las dos mitades, la raya y el
  /// hueco.
  static const double besideText = 2 * inset + 2 * _halfWidth + 1 + 10;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final used = _rgbOf(tokens.ink);
    final ratio = [
      contrastRatio(_rgbOf(tokens.onFill), _rgbOf(tokens.fill)),
      contrastRatio(used, _rgbOf(tokens.soft)),
      contrastRatio(used, _rgbOf(tokens.bg)),
    ].reduce(math.min);
    // Hacia abajo: un 4,46 no se anuncia como 4,5.
    final figure = NumberFormat(
      '0.0',
      l10n.localeName,
    ).format((ratio * 10).floor() / 10);
    final hex = hexOfRgb(used);
    final sentence = used == requested
        ? l10n.colorEditorAsIs(figure)
        : relativeLuminance(used) > relativeLuminance(requested)
        ? l10n.colorEditorLighter(hex, figure)
        : l10n.colorEditorDarker(hex, figure);
    Widget half(Color color, {required bool first}) => Container(
      width: _halfWidth,
      height: swatchHeight,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.horizontal(
          left: Radius.circular(first ? RegalosShape.chipRadius : 0),
          right: Radius.circular(first ? 0 : RegalosShape.chipRadius),
        ),
      ),
    );
    return Container(
      key: const ValueKey<String>('color-verdict'),
      padding: const EdgeInsets.all(inset),
      decoration: BoxDecoration(
        color: t.isDark ? t.bg : t.surface,
        borderRadius: RegalosShape.chip,
      ),
      child: Row(
        children: [
          ExcludeSemantics(
            child: DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                border: Border.all(color: t.separator),
                borderRadius: RegalosShape.chip,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  half(_opaque(requested), first: true),
                  // La raya dice que son dos aunque salgan iguales.
                  Container(width: 1, height: swatchHeight, color: t.bg),
                  half(tokens.ink, first: false),
                ],
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text.rich(
              emphasised(sentence, [hex, '$figure:1']),
              style: t.styles.meta.copyWith(color: t.text),
            ),
          ),
        ],
      ),
    );
  }

  /// [text] con cada trozo de [strong] en negrita.
  static TextSpan emphasised(String text, List<String> strong) {
    final spans = <TextSpan>[];
    var rest = text;
    for (final part in strong) {
      final at = rest.indexOf(part);
      if (at < 0) continue;
      spans
        ..add(TextSpan(text: rest.substring(0, at)))
        ..add(
          TextSpan(
            text: part,
            style: const TextStyle(
              fontWeight: FontWeight.w600,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        );
      rest = rest.substring(at + part.length);
    }
    spans.add(TextSpan(text: rest));
    return TextSpan(children: spans);
  }
}

/// El arrastre que se queda con el dedo desde que toca: dentro de una hoja, un
/// trazo hacia abajo elegiría la hoja y se la llevaría.
class _GrabPan extends PanGestureRecognizer {
  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    resolve(GestureDisposition.accepted);
  }
}

/// Una superficie que se toca y se arrastra y da el punto de 0 a 1 en cada
/// eje.
class _Drag extends StatelessWidget {
  const _Drag({required this.onPoint, required this.child, this.inset = 0});

  final ValueChanged<Offset> onPoint;

  /// Margen a los lados fuera del recorrido (la mitad del tirador).
  final double inset;
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      void at(Offset local) {
        final box = context.findRenderObject()! as RenderBox;
        final size = box.size;
        onPoint(
          Offset(
            ((local.dx - inset) / (size.width - 2 * inset)).clamp(0.0, 1.0),
            (local.dy / size.height).clamp(0.0, 1.0),
          ),
        );
      }

      return RawGestureDetector(
        excludeFromSemantics: true,
        behavior: HitTestBehavior.opaque,
        gestures: {
          _GrabPan: GestureRecognizerFactoryWithHandlers<_GrabPan>(
            _GrabPan.new,
            (pan) => pan
              ..onDown = ((d) => at(d.localPosition))
              ..onUpdate = ((d) => at(d.localPosition)),
          ),
        },
        child: child,
      );
    },
  );
}

/// El paso de una flecha: 1 %, o 10 % con mayúsculas.
double get _step => HardwareKeyboard.instance.isShiftPressed ? 0.1 : 0.01;

/// Saturación a lo ancho y brillo a lo alto. Con teclado, las flechas.
class _ColorArea extends StatefulWidget {
  const _ColorArea({
    required this.height,
    required this.hsv,
    required this.color,
    required this.onChanged,
  });

  final double height;
  final Hsv hsv;
  final Color color;
  final ValueChanged<Hsv> onChanged;

  @override
  State<_ColorArea> createState() => _ColorAreaState();
}

class _ColorAreaState extends State<_ColorArea> {
  final FocusNode _node = FocusNode(debugLabel: 'color-area');

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  void _move({double s = 0, double v = 0}) => widget.onChanged((
    h: widget.hsv.h,
    s: (widget.hsv.s + s).clamp(0.0, 1.0),
    v: (widget.hsv.v + v).clamp(0.0, 1.0),
  ));

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowLeft:
        _move(s: -_step);
      case LogicalKeyboardKey.arrowRight:
        _move(s: _step);
      case LogicalKeyboardKey.arrowUp:
        _move(v: _step);
      case LogicalKeyboardKey.arrowDown:
        _move(v: -_step);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final hsv = widget.hsv;
    String percent(double x) => '${(x.clamp(0.0, 1.0) * 100).round()} %';
    Widget slider(
      String key,
      String label,
      double value,
      void Function(double) move,
    ) => Expanded(
      child: Semantics(
        key: ValueKey<String>(key),
        container: true,
        slider: true,
        label: label,
        value: percent(value),
        increasedValue: percent(value + 0.05),
        decreasedValue: percent(value - 0.05),
        onIncrease: () => move(0.05),
        onDecrease: () => move(-0.05),
        child: const SizedBox.expand(),
      ),
    );
    return SizedBox(
      key: const ValueKey<String>('color-area'),
      height: widget.height,
      child: Focus(
        focusNode: _node,
        onKeyEvent: _onKey,
        includeSemantics: false,
        child: _Drag(
          onPoint: (p) {
            _node.requestFocus();
            widget.onChanged((h: hsv.h, s: p.dx, v: 1 - p.dy));
          },
          child: LayoutBuilder(
            builder: (context, constraints) => Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(
                  child: DecoratedBox(
                    position: DecorationPosition.foreground,
                    decoration: BoxDecoration(
                      border: Border.all(color: t.separator),
                      borderRadius: RegalosShape.card,
                    ),
                    child: ClipRRect(
                      borderRadius: RegalosShape.card,
                      child: CustomPaint(painter: _AreaPainter(hsv.h)),
                    ),
                  ),
                ),
                Positioned(
                  left: hsv.s * constraints.maxWidth - 11,
                  top: (1 - hsv.v) * widget.height - 11,
                  child: IgnorePointer(
                    child: Container(
                      key: const ValueKey<String>('color-area-thumb'),
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: widget.color,
                        border: Border.all(color: Colors.white, width: 3),
                        boxShadow: const [
                          BoxShadow(color: Color(0x73000000), spreadRadius: 1),
                          BoxShadow(
                            color: Color(0x4D000000),
                            blurRadius: 6,
                            offset: Offset(0, 2),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                Positioned.fill(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      slider(
                        'color-saturation',
                        l10n.colorEditorSaturation,
                        hsv.s,
                        (d) => _move(s: d),
                      ),
                      slider(
                        'color-brightness',
                        l10n.colorEditorBrightness,
                        hsv.v,
                        (d) => _move(v: d),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AreaPainter extends CustomPainter {
  const _AreaPainter(this.hue);

  final double hue;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final full = _opaque(rgbOfHsv(hue, 1, 1));
    canvas
      ..drawRect(
        rect,
        Paint()
          ..shader = LinearGradient(colors: [Colors.white, full])
              .createShader(rect),
      )
      ..drawRect(
        rect,
        Paint()
          ..shader = const LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            colors: [Color(0xFF000000), Color(0x00000000)],
          ).createShader(rect),
      );
  }

  @override
  bool shouldRepaint(_AreaPainter oldDelegate) => oldDelegate.hue != hue;
}

/// Las paradas del arco iris, para la barra de matiz y para la casilla del
/// color propio antes de elegirlo.
const List<Color> kHueColors = [
  Color(0xFFFF0000),
  Color(0xFFFFFF00),
  Color(0xFF00FF00),
  Color(0xFF00FFFF),
  Color(0xFF0000FF),
  Color(0xFFFF00FF),
  Color(0xFFFF0000),
];

/// El matiz. Con teclado, las flechas (1°, o 10° con mayúsculas), Inicio y Fin.
class _HueBar extends StatefulWidget {
  const _HueBar({required this.hsv, required this.onChanged});

  final Hsv hsv;
  final ValueChanged<Hsv> onChanged;

  static const double _thumb = 14;

  @override
  State<_HueBar> createState() => _HueBarState();
}

class _HueBarState extends State<_HueBar> {
  final FocusNode _node = FocusNode(debugLabel: 'color-hue');

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  /// No llega a 360, que es otra vez el rojo del principio y devolvería el
  /// tirador a la izquierda.
  void _set(double hue) => widget.onChanged((
    h: hue.clamp(0.0, 359.0),
    s: widget.hsv.s,
    v: widget.hsv.v,
  ));

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final step = HardwareKeyboard.instance.isShiftPressed ? 10.0 : 1.0;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowLeft || LogicalKeyboardKey.arrowDown:
        _set(widget.hsv.h - step);
      case LogicalKeyboardKey.arrowRight || LogicalKeyboardKey.arrowUp:
        _set(widget.hsv.h + step);
      case LogicalKeyboardKey.pageDown:
        _set(widget.hsv.h - 30);
      case LogicalKeyboardKey.pageUp:
        _set(widget.hsv.h + 30);
      case LogicalKeyboardKey.home:
        _set(0);
      case LogicalKeyboardKey.end:
        _set(359);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final hue = widget.hsv.h;
    String degrees(double x) => '${x.clamp(0.0, 359.0).round()}°';
    return Semantics(
      key: const ValueKey<String>('color-hue'),
      container: true,
      slider: true,
      label: l10n.colorEditorHue,
      value: degrees(hue),
      increasedValue: degrees(hue + 10),
      decreasedValue: degrees(hue - 10),
      onIncrease: () => _set(hue + 10),
      onDecrease: () => _set(hue - 10),
      child: SizedBox(
        height: 44,
        child: Focus(
          focusNode: _node,
          onKeyEvent: _onKey,
          includeSemantics: false,
          child: _Drag(
            inset: _HueBar._thumb / 2,
            onPoint: (p) {
              _node.requestFocus();
              _set(p.dx * 359);
            },
            child: LayoutBuilder(
              builder: (context, constraints) => Stack(
                children: [
                  Positioned(
                    left: 0,
                    right: 0,
                    top: 15,
                    height: 14,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(colors: kHueColors),
                        border: Border.all(color: t.separator),
                        borderRadius: RegalosShape.tiny,
                      ),
                    ),
                  ),
                  Positioned(
                    left: hue / 359 * (constraints.maxWidth - _HueBar._thumb),
                    top: 10,
                    width: _HueBar._thumb,
                    height: 24,
                    child: const DecoratedBox(
                      key: ValueKey<String>('color-hue-thumb'),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        border: Border.fromBorderSide(
                          BorderSide(color: Color(0x80000000)),
                        ),
                        borderRadius: RegalosShape.tiny,
                        boxShadow: [
                          BoxShadow(
                            color: Color(0x47000000),
                            blurRadius: 5,
                            offset: Offset(0, 2),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
