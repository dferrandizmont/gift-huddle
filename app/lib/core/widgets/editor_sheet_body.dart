import 'package:flutter/material.dart';

import '../motion/card_sheet_route.dart';
import '../theme/regalos_tokens.dart';

/// Antes de decir que no se ha podido guardar: con poco alto sobre el teclado
/// (apaisado) el aviso sale cortado o queda detrás, así que se cierra el
/// teclado. Lo escrito no se toca y, con sitio de sobra, no hace nada.
void closeKeyboardIfShort(BuildContext context) {
  // De la ventana y no de `MediaQuery`: no deja al editor colgado de cada
  // cuadro del teclado.
  final view = View.of(context);
  final keyboard = view.viewInsets.bottom;
  if (keyboard <= 0) return;
  final free = view.physicalSize.height - view.viewPadding.top - keyboard;
  if (free < EditorSheetBody.shortHeight * view.devicePixelRatio) {
    FocusManager.instance.primaryFocus?.unfocus();
  }
}

/// La hoja de un editor: cabecera, formulario y el botón principal fijo abajo.
///
/// Con poco alto (apaisado con el teclado) la cabecera y el botón dejaban al
/// formulario sin sitio: se salía de la hoja y el campo con el foco quedaba
/// tapado por «Guardar» (QA 1.0.16). Ahí la cabecera pasa a desplazarse con el
/// formulario, que la pone primero con [ShortSheetHeader], y el botón se ciñe.
/// Con menos aún (un teclado acoplado de lado a lado, QA 1.0.17) ni el botón
/// cabe fijo sin cortar el campo: baja al final del formulario
/// ([ShortSheetFooter]).
class EditorSheetBody extends StatelessWidget {
  /// Monta la hoja.
  const EditorSheetBody({
    super.key,
    required this.header,
    required this.body,
    this.primary,
    this.headerExtra = 0,
  });

  /// La cabecera.
  final Widget header;

  /// El formulario: una lista cuyo primer hijo es un [ShortSheetHeader] y el
  /// último un [ShortSheetFooter].
  final Widget body;

  /// El botón principal, o `null` si no hay.
  final Widget? primary;

  /// Lo que la cabecera mide de más (con varios grupos, el nombre del abierto):
  /// la forma corta llega antes, y el formulario no se queda sin sitio.
  final double headerExtra;

  /// Por debajo de este alto la cabecera ya no va fija: es el de un móvil
  /// apaisado con el teclado abierto.
  static const double shortHeight = 240;

  /// Por debajo de este alto el botón tampoco va fijo: es lo que piden juntos
  /// un campo entero y el botón, que crecen con la letra ([textScale]).
  static double pinnedHeight(double textScale) => 72 + 44 * textScale;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    Widget footer(EdgeInsets padding) => Container(
      padding: padding,
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: t.separator)),
      ),
      child: SizedBox(width: double.infinity, child: primary),
    );
    // Todo hecho fuera del `LayoutBuilder`: mientras el teclado sube solo
    // elige entre lo mismo, sin rehacer nada de dentro.
    final handle = CardSheetHandle(child: header);
    final tall = primary == null
        ? null
        : footer(const EdgeInsets.fromLTRB(16, 8, 16, 12));
    final tight = primary == null
        ? null
        : footer(const EdgeInsets.fromLTRB(16, 4, 16, 4));
    final form = Expanded(child: body);
    // Cambia con la letra, no con el teclado.
    final pinned = pinnedHeight(
      MediaQuery.textScalerOf(context).scale(16) / 16,
    );
    return Scaffold(
      body: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, box) {
            final short = box.maxHeight < shortHeight + headerExtra;
            final loose = primary != null && box.maxHeight < pinned;
            return _ShortSheetScope(
              header: short ? header : null,
              footer: loose ? primary : null,
              child: Column(
                children: [
                  short ? const SizedBox.shrink() : handle,
                  form,
                  ?(loose ? null : (short ? tight : tall)),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// El primer hijo de la lista de un editor: el margen de arriba del
/// formulario y, cuando [EditorSheetBody] no tiene alto para la cabecera fija,
/// la cabecera. Así la lista no lleva margen arriba y la cabecera cae en el
/// mismo sitio de las dos formas. Fuera de una [EditorSheetBody] no ocupa nada.
///
/// Está siempre, para que los campos no cambien de sitio en la lista (y no
/// pierdan el foco) al pasar de una forma a la otra.
class ShortSheetHeader extends StatelessWidget {
  /// Crea el hueco.
  const ShortSheetHeader({super.key});

  /// El margen de la lista: a los lados, el que la cabecera no lleva; arriba,
  /// el que pone este hueco.
  static const double _margin = 16;

  @override
  Widget build(BuildContext context) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<_ShortSheetScope>();
    if (scope == null) return const SizedBox.shrink();
    final header = scope.header;
    return Padding(
      padding: const EdgeInsets.only(bottom: _margin),
      child: header == null
          ? null
          : Transform.translate(
              offset: const Offset(-_margin, 0),
              child: header,
            ),
    );
  }
}

/// El último hijo de la lista de un editor: el botón principal cuando
/// [EditorSheetBody] no tiene alto para dejarlo fijo. Si lo tiene, no ocupa
/// nada.
class ShortSheetFooter extends StatelessWidget {
  /// Crea el hueco.
  const ShortSheetFooter({super.key});

  @override
  Widget build(BuildContext context) {
    final footer = context
        .dependOnInheritedWidgetOfExactType<_ShortSheetScope>()
        ?.footer;
    if (footer == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: SizedBox(width: double.infinity, child: footer),
    );
  }
}

class _ShortSheetScope extends InheritedWidget {
  const _ShortSheetScope({
    required this.header,
    required this.footer,
    required super.child,
  });

  final Widget? header;
  final Widget? footer;

  @override
  bool updateShouldNotify(_ShortSheetScope old) =>
      header != old.header || footer != old.footer;
}
