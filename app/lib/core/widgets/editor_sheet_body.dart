import 'package:flutter/material.dart';

import '../motion/card_sheet_route.dart';
import '../theme/regalos_tokens.dart';

/// La hoja de un editor: cabecera, formulario y el botón principal fijo abajo.
///
/// Con poco alto (apaisado con el teclado) la cabecera y el botón dejaban al
/// formulario sin sitio: se salía de la hoja y el campo con el foco quedaba
/// tapado por «Guardar» (QA 1.0.16). Ahí la cabecera pasa a desplazarse con el
/// formulario, que la pone primero con [ShortSheetHeader], y el botón se ciñe.
class EditorSheetBody extends StatelessWidget {
  /// Monta la hoja.
  const EditorSheetBody({
    super.key,
    required this.header,
    required this.body,
    this.primary,
  });

  /// La cabecera.
  final Widget header;

  /// El formulario: una lista cuyo primer hijo es un [ShortSheetHeader].
  final Widget body;

  /// El botón principal, o `null` si no hay.
  final Widget? primary;

  /// Por debajo de este alto la cabecera ya no va fija: es el de un móvil
  /// apaisado con el teclado abierto.
  static const double shortHeight = 240;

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
    return Scaffold(
      body: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, box) {
            final short = box.maxHeight < shortHeight;
            return _ShortSheetScope(
              header: short ? header : null,
              child: Column(
                children: [
                  short ? const SizedBox.shrink() : handle,
                  form,
                  ?(short ? tight : tall),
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

class _ShortSheetScope extends InheritedWidget {
  const _ShortSheetScope({required this.header, required super.child});

  final Widget? header;

  @override
  bool updateShouldNotify(_ShortSheetScope old) => header != old.header;
}
