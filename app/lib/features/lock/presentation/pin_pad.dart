import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../../../core/layout/content_width.dart';
import '../../../core/layout/window_class.dart';
import '../../../core/motion/haptics.dart';
import '../../../core/motion/shake.dart';
import '../../../core/theme/regalos_motion.dart';
import '../../../core/theme/regalos_shape.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/stroke_icon.dart';
import '../../../core/widgets/tabler_icons.dart';
import '../../../l10n/app_localizations.dart';
import '../data/pin_vault.dart';
import '../data/biometrics.dart';
import 'biometric_labels.dart';

/// Máximo de dígitos del PIN.
const int kPinMaxLength = kPinMaxDigits;

/// Mínimo de dígitos del PIN.
const int kPinMinLength = kPinMinDigits;

/// Cuánto tarda en vaciarse un punto al borrar.
const Duration _kDotClear = Duration(milliseconds: 120);

/// Cuánto tarda en vaciarse la fila entera tras un error.
const Duration _kDotClearAfterError = Duration(milliseconds: 180);

/// Cuánto dura el aviso en rojo del anillo con «Reducir movimiento».
const Duration _kReduceErrorTint = Duration(milliseconds: 600);

/// Lo que dura el latido de un punto cuando el PIN es correcto, y lo que se
/// retrasa cada punto respecto al anterior (§1+.4).
const Duration _kWavePulse = Duration(milliseconds: 260);
const Duration _kWaveStep = Duration(milliseconds: 40);

/// Cuánto crece un punto en lo más alto de su latido (1 a 1,35).
const double _kWavePeak = 0.35;

/// Puntos que muestran cuántos dígitos hay escritos.
///
/// Cada punto es un anillo fijo con un relleno interior: al escribir un dígito
/// el relleno crece de 0,4 a 1 con `bounce`; al borrar se encoge a 0 con `fold`
/// en [clearDuration]. Los puntos son círculos (permitido). Con «Reducir
/// movimiento» el relleno solo se funde en 150 ms.
class PinDots extends StatelessWidget {
  /// Crea los puntos.
  const PinDots({
    super.key,
    required this.count,
    this.total = kPinMaxLength,
    this.clearDuration = _kDotClear,
    this.error = false,
    this.wave,
  });

  /// Dígitos escritos.
  final int count;

  /// Cuántos puntos se dibujan: la longitud del PIN, si se conoce.
  final int total;

  /// El avance (0 a 1) de la ola del PIN correcto: cada punto late 260 ms, con
  /// 40 ms de desfase entre uno y otro. Sin ola, `null`.
  final Animation<double>? wave;

  /// Lo que tarda en vaciarse un punto.
  final Duration clearDuration;

  /// Si los anillos van teñidos de error (con «Reducir movimiento» el
  /// temblor se sustituye por esto).
  final bool error;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    // Un solo nodo para toda la fila: los seis puntos son solo dibujo y no se
    // anuncian uno a uno.
    return Semantics(
      container: true,
      label: l10n.lockPinProgress(count, total),
      excludeSemantics: true,
      child: ExcludeSemantics(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < total; i++)
              _PinDot(
                index: i,
                total: total,
                filled: i < count,
                clearDuration: clearDuration,
                error: error,
                wave: wave,
              ),
          ],
        ),
      ),
    );
  }
}

class _PinDot extends StatefulWidget {
  const _PinDot({
    required this.index,
    required this.total,
    required this.filled,
    required this.clearDuration,
    required this.error,
    required this.wave,
  });

  final int index;
  final int total;
  final Animation<double>? wave;
  final bool filled;
  final Duration clearDuration;
  final bool error;

  @override
  State<_PinDot> createState() => _PinDotState();
}

class _PinDotState extends State<_PinDot> with SingleTickerProviderStateMixin {
  late final AnimationController _fill = AnimationController.unbounded(
    vsync: this,
    value: widget.filled ? 1 : 0,
  );

  /// Si el último cambio fue rellenar (la opacidad sube con la escala) o
  /// vaciar (la opacidad baja con ella).
  bool _filling = true;
  bool _fade = false;

  @override
  void didUpdateWidget(_PinDot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.filled == widget.filled) {
      return;
    }
    _filling = widget.filled;
    _fade = RegalosMotion.of(context).reduce;
    _fill.stop();
    if (widget.filled) {
      if (_fade) {
        _fill
          ..value = 0
          ..animateTo(1, duration: RegalosMotion.fade, curve: Curves.linear);
      } else {
        _fill
          ..value = 0.4
          ..animateWith(
            SpringSimulation(RegalosSprings.bounce, 0.4, 1, 0, snapToEnd: true),
          );
      }
    } else if (widget.clearDuration == Duration.zero) {
      _fill.value = 0;
    } else {
      _fill.animateTo(
        0,
        duration: _fade ? RegalosMotion.fade : widget.clearDuration,
        curve: _fade ? Curves.linear : RegalosCurves.fold,
      );
    }
  }

  @override
  void dispose() {
    _fill.dispose();
    super.dispose();
  }

  /// El latido de este punto en la ola: de 1 a 1,35 y a 1 con `easeInOut`.
  double _pulse() {
    final wave = widget.wave;
    if (wave == null) {
      return 1;
    }
    final total = _waveDuration(widget.total).inMicroseconds;
    final local =
        (wave.value * total - (_kWaveStep * widget.index).inMicroseconds) /
        _kWavePulse.inMicroseconds;
    if (local <= 0 || local >= 1) {
      return 1;
    }
    final half = local < 0.5 ? local * 2 : (1 - local) * 2;
    return 1 + _kWavePeak * Curves.easeInOut.transform(half);
  }

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final errorColor = t.danger;
    return AnimatedContainer(
      // Con «Reducir movimiento» el error tiñe el anillo en 150 ms.
      duration: RegalosMotion.fade,
      width: 14,
      height: 14,
      margin: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: widget.error ? errorColor : t.chipBorder,
          width: 1.5,
        ),
      ),
      child: AnimatedBuilder(
        animation: widget.wave == null
            ? _fill
            : Listenable.merge([_fill, widget.wave]),
        builder: (context, _) {
          final v = _fill.value;
          if (v <= 0.001) {
            return const SizedBox.shrink();
          }
          final fillCircle = AnimatedContainer(
            duration: RegalosMotion.fade,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: widget.error ? errorColor : t.ink,
            ),
          );
          // Con «Reducir movimiento» solo se funde: nada escala.
          if (RegalosMotion.of(context).reduce) {
            return Opacity(opacity: v.clamp(0.0, 1.0), child: fillCircle);
          }
          final opacity = (_filling ? (v - 0.4) / 0.6 : v).clamp(0.0, 1.0);
          return Opacity(
            opacity: opacity,
            child: Transform.scale(scale: v * _pulse(), child: fillCircle),
          );
        },
      ),
    );
  }
}

/// Lo que dura la ola de [total] puntos.
Duration _waveDuration(int total) => _kWaveStep * (total - 1) + _kWavePulse;

/// Los puntos del PIN con su respuesta al error: [ShakeX] y, con «Reducir
/// movimiento», el anillo teñido de error (§1.4 de
/// la guía de movimiento).
///
/// Con una `GlobalKey<PinDisplayState>`, [PinDisplayState.fail] lanza el
/// temblor y la háptica fuerte, mantiene los puntos llenos mientras tiembla y
/// los vacía a la vez en 180 ms con `fold` al acabar (560 ms). El primer
/// dígito nuevo corta el temblor y vacía los puntos al momento.
class PinDisplay extends StatefulWidget {
  /// Crea los puntos con su temblor.
  const PinDisplay({
    super.key,
    required this.count,
    this.total = kPinMaxLength,
  });

  /// Dígitos escritos.
  final int count;

  /// Longitud del PIN.
  final int total;

  @override
  State<PinDisplay> createState() => PinDisplayState();
}

/// El estado de [PinDisplay]: [fail].
class PinDisplayState extends State<PinDisplay>
    with SingleTickerProviderStateMixin {
  final GlobalKey<ShakeXState> _shake = GlobalKey<ShakeXState>();
  late final AnimationController _wave = AnimationController(
    vsync: this,
    animationBehavior: AnimationBehavior.preserve,
  );
  Timer? _timer;

  /// Cuántos puntos se siguen viendo llenos mientras dura el error.
  int? _held;
  bool _tint = false;
  Duration _clear = _kDotClear;

  /// El PIN era erróneo: tiembla, vibra fuerte y, al acabar, se vacía. [filled]
  /// es cuántos puntos estaban llenos. La vibración de
  /// error sale con el temblor.
  void fail(int filled) {
    _timer?.cancel();
    context.haptics.error();
    final reduce = RegalosMotion.of(context).reduce;
    setState(() {
      _held = filled;
      _tint = reduce;
      _clear = _kDotClearAfterError;
    });
    if (!reduce) {
      _shake.currentState?.shake();
    }
    _timer = Timer(reduce ? _kReduceErrorTint : RegalosShake.duration, () {
      _timer = null;
      if (mounted) {
        setState(() {
          _held = null;
          _tint = false;
        });
      }
    });
  }

  /// El PIN era correcto: los puntos se quedan llenos y laten uno tras otro
  /// (1 a 1,35 a 1 en 260 ms, 40 ms de desfase), como una ola de izquierda a
  /// derecha mientras el candado se va. [filled] es cuántos puntos estaban
  /// llenos. Con «Reducir movimiento» no hace nada.
  void succeed(int filled) {
    if (!mounted || RegalosMotion.of(context).reduce) {
      return;
    }
    _timer?.cancel();
    final total = _waveDuration(widget.total);
    setState(() {
      _held = filled;
      _tint = false;
      _clear = _kDotClearAfterError;
    });
    _wave.duration = total;
    unawaited(
      _wave.forward(from: 0).whenComplete(() {
        if (mounted) {
          setState(() => _held = null);
        }
      }),
    );
  }

  @override
  void didUpdateWidget(PinDisplay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.count == widget.count) {
      return;
    }
    if (_held == null) {
      // Escribir o borrar a mano vuelve al ritmo normal de 120 ms.
      _clear = _kDotClear;
    } else if (widget.count > 0) {
      // Se escribió otro dígito durante el error: corta el temblor y vacía los
      // puntos al momento.
      _timer?.cancel();
      _timer = null;
      _shake.currentState?.cancel();
      _held = null;
      _tint = false;
      _clear = Duration.zero;
    }
    // Con el error en curso y `count == 0` (quien llama ya vació su PIN), los
    // puntos siguen llenos hasta que acabe el temblor.
  }

  @override
  void dispose() {
    _timer?.cancel();
    _wave.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ShakeX(
    key: _shake,
    child: PinDots(
      count: _held ?? widget.count,
      total: widget.total,
      clearDuration: _clear,
      error: _tint,
      wave: _wave.isAnimating ? _wave : null,
    ),
  );
}

/// Los avisos que pueden salir al probar un PIN, para que [PinTextSlot] guarde
/// el sitio del más largo: intentos que quedan, erróneo sin más y la cuenta
/// atrás de la espera (con las cifras más anchas).
List<String> pinErrorTexts(AppLocalizations l10n) => [
  l10n.lockWrongPin(1),
  l10n.lockWrongPin(kPinFreeAttempts - 1),
  l10n.lockWrongPinNow,
  l10n.lockWait('88:88'),
];

/// Un texto que aparece, cambia o se va sin mover el teclado: su sitio mide
/// desde el principio lo que el más alto de [texts] a este ancho y con esta
/// letra.
class PinTextSlot extends StatelessWidget {
  /// Crea el hueco.
  const PinTextSlot({
    super.key,
    required this.texts,
    required this.style,
    required this.child,
    this.padding = EdgeInsets.zero,
    this.minHeight = 0,
  });

  /// Todos los textos que pueden salir en el hueco.
  final List<String> texts;

  /// El estilo con el que [child] los escribe, centrados.
  final TextStyle style;

  /// El margen que [child] pone alrededor del texto.
  final EdgeInsetsGeometry padding;

  /// El alto del hueco aunque los textos midan menos.
  final double minHeight;

  /// Lo que se ve.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // Lo mismo que hace `Text` con el estilo.
    var resolved = DefaultTextStyle.of(context).style.merge(style);
    if (MediaQuery.boldTextOf(context)) {
      resolved = resolved.merge(const TextStyle(fontWeight: FontWeight.bold));
    }
    final scaler = MediaQuery.textScalerOf(context);
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: minHeight),
      child: Stack(
        alignment: Alignment.topCenter,
        children: [
          // Solo miden: ni se ven, ni se leen, ni se tocan (`RichText` para
          // que tampoco cuenten como texto de la pantalla).
          for (final text in texts)
            Visibility(
              visible: false,
              maintainSize: true,
              maintainState: true,
              maintainAnimation: true,
              child: Padding(
                padding: padding,
                child: RichText(
                  text: TextSpan(text: text, style: resolved),
                  textAlign: TextAlign.center,
                  textScaler: scaler,
                ),
              ),
            ),
          child,
        ],
      ),
    );
  }
}

/// Coloca el bloque del PIN (título, puntos y teclado) en su pantalla
/// (la guía de diseño para tablet, §3 «Bloqueo y PIN»).
///
/// - **En el móvil** (ventana compacta) no cambia nada: el bloque va donde
///   dice [compactAlignment], con [compactPadding].
/// - **Desde 600 dp**, centrado y un poco por encima del centro, con el ancho
///   que tiene en el móvil ([maxWidth]): ni las teclas ni los textos se
///   estiran.
/// - Con la ventana ancha pero de menos de [minHeight] de alto se queda como
///   en el móvil, arriba y con desplazamiento.
///
/// El árbol es el mismo en los tres casos (solo cambian la alineación, el
/// margen y el ancho máximo), así que girar la tablet no pierde lo escrito ni
/// corta el temblor o la ola de los puntos. Cruzar el corte no se anima.
class PinBlock extends StatelessWidget {
  /// Crea el bloque.
  const PinBlock({
    super.key,
    required this.child,
    this.compactAlignment = Alignment.center,
    this.compactPadding = const EdgeInsets.symmetric(
      horizontal: 24,
      vertical: 16,
    ),
  });

  /// Alto de ventana desde el que el bloque se centra.
  static const double minHeight = 560;

  /// Ancho máximo del bloque, con sus márgenes: el del móvil de las maquetas.
  static const double maxWidth = 390;

  /// Dónde queda el bloque desde 600 dp: centrado, un 6 % del alto por encima
  /// del centro en la tablet en vertical (maqueta B).
  static const Alignment wideAlignment = Alignment(0, -0.2);

  /// El margen del bloque desde 600 dp.
  static const EdgeInsets widePadding = EdgeInsets.symmetric(
    horizontal: 24,
    vertical: 16,
  );

  /// Con el sitio de menos de este alto (un móvil apaisado: 308 a 412 dp) el
  /// teclado no cabe debajo del título, así que [PinSplit] los pone al lado.
  static const double sideBySideMaxHeight = 480;

  /// Ancho mínimo del sitio para poner el título y el teclado uno al lado del
  /// otro: el teclado mide 288 y el texto necesita unos 240.
  static const double sideBySideMinWidth = 560;

  /// El margen del bloque con el teclado al lado del título: poco arriba y
  /// abajo, porque el alto es lo que falta.
  static const EdgeInsets sideBySidePadding = EdgeInsets.symmetric(
    horizontal: 24,
    vertical: 8,
  );

  /// Ancho mínimo, en una tablet en horizontal con la letra muy grande, para
  /// poner el título al lado del teclado: debajo no se llegaba a las últimas
  /// teclas sin desplazar.
  static const double largeTextMinWidth = 840;

  /// El ancho de la columna del título al lado del teclado en ese caso.
  static const double largeTextHeaderWidth = 440;

  /// Si en esta ventana el bloque va centrado (ni compacta ni baja).
  static bool isCentered(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return WindowClass.fromSize(size) != WindowClass.compact &&
        size.height >= minHeight;
  }

  /// Dónde va el bloque en el móvil.
  final AlignmentGeometry compactAlignment;

  /// El margen del bloque en el móvil.
  final EdgeInsetsGeometry compactPadding;

  /// El bloque: una columna con el título, los puntos y el teclado.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final centered = isCentered(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        // Se mide el sitio que queda (bajo la barra de «volver», si la hay),
        // no la ventana.
        final low =
            !centered &&
            constraints.maxWidth >= sideBySideMinWidth &&
            constraints.maxHeight < sideBySideMaxHeight;
        // Tablet en horizontal con la letra de accesibilidad: también al
        // lado, con las teclas de siempre.
        final largeText =
            centered &&
            constraints.maxWidth >= largeTextMinWidth &&
            constraints.maxWidth > constraints.maxHeight &&
            MediaQuery.textScalerOf(context).scale(14) > 28;
        return PinLayoutScope(
          sideBySide: low || largeText,
          lowKeys: low,
          child: Align(
            alignment: centered
                ? wideAlignment
                : (low ? Alignment.center : compactAlignment),
            child: ContentWidth(
              maxWidth: centered && !largeText ? maxWidth : double.infinity,
              child: SingleChildScrollView(
                padding: centered
                    ? widePadding
                    : (low ? sideBySidePadding : compactPadding),
                child: child,
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Le dice a [PinSplit] y a [PinPad] si el teclado va al lado del título y,
/// en un móvil apaisado ([lowKeys]), con las teclas más bajas.
class PinLayoutScope extends InheritedWidget {
  /// Crea el ámbito.
  const PinLayoutScope({
    super.key,
    required this.sideBySide,
    bool? lowKeys,
    required super.child,
  }) : lowKeys = lowKeys ?? sideBySide;

  /// Si el título y el teclado van uno al lado del otro.
  final bool sideBySide;

  /// Si las teclas van más bajas (por defecto, cuando va al lado).
  final bool lowKeys;

  /// Si el sitio de [context] pide las teclas bajas.
  static bool lowKeysOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<PinLayoutScope>()
          ?.lowKeys ??
      false;

  /// Si el sitio de [context] es de teclado al lado del título.
  static bool sideBySideOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<PinLayoutScope>()
          ?.sideBySide ??
      false;

  @override
  bool updateShouldNotify(PinLayoutScope oldWidget) =>
      sideBySide != oldWidget.sideBySide || lowKeys != oldWidget.lowKeys;
}

/// La parte del PIN que tiene teclado: el [header] (título, puntos y mensajes),
/// el [pad] y un [footer] opcional (botones y avisos).
///
/// **En vertical y en tablet** es la columna de siempre: [header], 8 de hueco,
/// [pad] y [footer]. **En un móvil apaisado** (`PinBlock` mide menos de 480 de
/// alto) el teclado, que mide más que la pantalla, pasa a la derecha y el
/// título y el pie quedan a su izquierda, así que se llega a todas las teclas
/// sin desplazar. La columna del título tiene ancho fijo y el teclado va
/// arriba de la fila: un aviso no lo mueve. Las tres piezas llevan una
/// `GlobalKey`: al girar conservan lo escrito y el temblor de los puntos.
class PinSplit extends StatefulWidget {
  /// Crea la disposición.
  const PinSplit({
    super.key,
    required this.header,
    required this.pad,
    this.footer,
  });

  /// Título, puntos y mensajes.
  final Widget header;

  /// El teclado ([PinPad]).
  final Widget pad;

  /// Lo que va debajo del teclado (con su propio hueco de arriba), si algo.
  final Widget? footer;

  @override
  State<PinSplit> createState() => _PinSplitState();
}

class _PinSplitState extends State<PinSplit> {
  final GlobalKey _headerKey = GlobalKey();
  final GlobalKey _padKey = GlobalKey();
  final GlobalKey _footerKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final header = KeyedSubtree(key: _headerKey, child: widget.header);
    final pad = KeyedSubtree(key: _padKey, child: widget.pad);
    final footer = widget.footer == null
        ? null
        : KeyedSubtree(key: _footerKey, child: widget.footer!);
    if (PinLayoutScope.sideBySideOf(context)) {
      final low = PinLayoutScope.lowKeysOf(context);
      return Row(
        mainAxisSize: MainAxisSize.min,
        // Arriba: si el título crece más que el teclado (letra grande), las
        // teclas se quedan a la vista.
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Flexible(
            // Ancho fijo, no el de su texto: un aviso más largo que el título
            // ensanchaba la columna y empujaba el teclado.
            child: SizedBox(
              width: low ? 320 : PinBlock.largeTextHeaderWidth,
              // Centrada con el teclado mientras mida menos que él.
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  minHeight: PinPad.compactHeight,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [header, ?footer],
                ),
              ),
            ),
          ),
          const SizedBox(width: 32),
          pad,
        ],
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [header, const SizedBox(height: 8), pad, ?footer],
    );
  }
}

/// Teclado numérico de 3 por 4. Con [onBiometric] la tecla de abajo a la
/// izquierda lanza la huella o el rostro.
class PinPad extends StatelessWidget {
  /// Crea el teclado.
  const PinPad({
    super.key,
    required this.onDigit,
    required this.onBackspace,
    this.onBiometric,
    this.biometricKind = BiometricKind.generic,
    this.enabled = true,
  });

  /// Se pulsa un dígito (`'0'` a `'9'`).
  final ValueChanged<String> onDigit;

  /// Se pulsa borrar.
  final VoidCallback onBackspace;

  /// Se pulsa el botón biométrico; sin él no hay botón.
  final VoidCallback? onBiometric;

  /// Qué biometría tiene el dispositivo: pone nombre e icono al botón.
  final BiometricKind biometricKind;

  /// Si las teclas responden.
  final bool enabled;

  /// Lo que mide el teclado de ancho (tres teclas con su hueco): el botón de
  /// debajo puede ocupar lo mismo para no cambiar de ancho al cambiar su texto.
  static const double width = 3 * (_keyWidth + 2 * _keyGap);

  /// Lo que mide de alto en un móvil apaisado (cuatro filas).
  static const double compactHeight =
      4 * (_keyHeightCompact + 2 * _keyGapCompact);

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final l10n = AppLocalizations.of(context);
    // En un móvil apaisado las teclas son más bajas para que las cuatro filas
    // quepan (4 × 56 = 224 dp).
    final keyHeight = PinLayoutScope.lowKeysOf(context)
        ? _keyHeightCompact
        : _keyHeight;
    Widget digit(String d) => _Key(
      height: keyHeight,
      label: d,
      onTap: enabled ? () => onDigit(d) : null,
      // Con la letra muy grande el dígito no cabe en la tecla baja (50 dp) y
      // salía cortado: se encoge dentro, sin mover las teclas.
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          d,
          style: t.styles.screenTitle.copyWith(
            fontSize: 26,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final row in const [
          ['1', '2', '3'],
          ['4', '5', '6'],
          ['7', '8', '9'],
        ])
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [for (final d in row) digit(d)],
          ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (onBiometric != null)
              _Key(
                height: keyHeight,
                label: biometricKind.button(l10n),
                onTap: enabled ? onBiometric : null,
                filled: true,
                child: StrokeIcon(
                  biometricKind == BiometricKind.face
                      ? tablerFaceId
                      : tablerFingerprint,
                  size: 30,
                  // En «Víspera» la tecla llena ya es la tinta.
                  color: t.vispera ? t.onFill : t.ink,
                  strokeWidth: 1.5,
                ),
              )
            else
              const SizedBox(width: _keyWidth + 2 * _keyGap),
            digit('0'),
            _Key(
              height: keyHeight,
              label: l10n.lockBackspace,
              onTap: enabled ? onBackspace : null,
              child: StrokeIcon(
                tablerBackspace,
                size: 28,
                color: t.text,
                strokeWidth: 1.5,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

const double _keyWidth = 84;
const double _keyHeight = 66;

/// El alto de las teclas con el teclado al lado del título (móvil apaisado):
/// 50 dp más el hueco de 3 por arriba y por abajo; cabe en 308 dp y sigue por
/// encima de los 48 de un objetivo táctil.
const double _keyHeightCompact = 50;
const double _keyGap = 6;
const double _keyGapCompact = 3;

class _Key extends StatefulWidget {
  const _Key({
    required this.label,
    required this.onTap,
    required this.child,
    required this.height,
    this.filled = false,
  });

  final double height;
  final String label;
  final VoidCallback? onTap;
  final Widget child;

  /// La tecla de la huella: relleno del acento y borde a juego.
  final bool filled;

  @override
  State<_Key> createState() => _KeyState();
}

class _KeyState extends State<_Key> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    // Respuesta inmediata, sin escala: el fondo se tiñe en 80 ms al pulsar y
    // vuelve con `soft`. Con «Reducir movimiento» el regreso es de 150 ms.
    final reduce = RegalosMotion.of(context).reduce;
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: _keyGap,
        vertical: widget.height < _keyHeight ? _keyGapCompact : _keyGap,
      ),
      child: Semantics(
        button: true,
        enabled: widget.onTap != null,
        label: widget.label,
        excludeSemantics: true,
        onTap: widget.onTap,
        // El `Material` recorta con la forma de la tecla (rectángulo de
        // radio 8); el tinte de pulsación va dentro, sobre su fondo.
        child: Material(
          color: widget.filled ? t.fill : t.surface,
          shape: RoundedRectangleBorder(
            borderRadius: RegalosShape.key,
            side: BorderSide(
              color: widget.filled ? t.swatchBorder : t.separator,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: widget.onTap,
            splashFactory: NoSplash.splashFactory,
            highlightColor: Colors.transparent,
            hoverColor: Colors.transparent,
            onHighlightChanged: (down) {
              if (_pressed != down) {
                setState(() => _pressed = down);
              }
            },
            customBorder: const RoundedRectangleBorder(
              borderRadius: RegalosShape.key,
            ),
            child: AnimatedContainer(
              duration: _pressed
                  ? const Duration(milliseconds: 80)
                  : (reduce ? RegalosMotion.fade : RegalosSprings.softDuration),
              curve: _pressed || reduce ? Curves.linear : RegalosCurves.soft,
              color: _pressed ? t.soft : t.soft.withValues(alpha: 0),
              width: _keyWidth,
              height: widget.height,
              alignment: Alignment.center,
              child: widget.child,
            ),
          ),
        ),
      ),
    );
  }
}
