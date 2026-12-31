import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../theme/regalos_tokens.dart';
import 'close_route.dart';
import 'confirm_dialog.dart';

/// Un formulario abierto que puede tener algo escrito y sin guardar. Lo que
/// llega de fuera y puede cambiar de grupo (una invitación, un aviso) pregunta
/// antes por él ([settleUnsavedForms]).
class UnsavedForm {
  /// Crea la ficha de un formulario.
  UnsavedForm({
    required this.hasChanges,
    required this.busy,
    required this.save,
    required this.discard,
  });

  /// Si tiene algo que se perdería al irse.
  final bool Function() hasChanges;

  /// Si está guardando o borrando: entonces se espera, sin preguntar.
  final bool Function() busy;

  /// Lo mismo que su «Guardar». `true` si ha quedado guardado y se cierra.
  final Future<bool> Function() save;

  /// Se cierra sin guardar.
  final VoidCallback discard;
}

/// Los formularios abiertos de esta sesión, en el orden en que se abrieron.
class UnsavedForms {
  final _forms = <UnsavedForm>[];

  /// Un formulario se abre.
  void add(UnsavedForm form) => _forms.add(form);

  /// Un formulario se va.
  void remove(UnsavedForm form) => _forms.remove(form);

  /// El de más arriba con algo pendiente, o `null`.
  UnsavedForm? get pending {
    for (final form in _forms.reversed) {
      if (form.busy() || form.hasChanges()) return form;
    }
    return null;
  }
}

/// Los formularios abiertos.
final unsavedFormsProvider = Provider<UnsavedForms>((ref) => UnsavedForms());

/// Cierra lo que [context] tenga abierto encima (selectores y preguntas), para
/// que guardar o descartar actúe sobre su propia hoja.
void closeAboveOwnRoute(BuildContext context) {
  final route = ModalRoute.of(context);
  if (route == null || route.isCurrent || !route.isActive) return;
  route.navigator?.popUntil((other) => identical(other, route));
}

enum _Choice { save, discard }

/// Pregunta por lo que haya a medias antes de irse: guardar, descartar o
/// seguir editando. `false` si la persona sigue editando, algo no se puede
/// guardar o se está guardando.
Future<bool> settleUnsavedForms(
  BuildContext context,
  UnsavedForms forms, {
  required String body,
}) async {
  for (var form = forms.pending; form != null; form = forms.pending) {
    if (form.busy() || !context.mounted) return false;
    final choice = await showRegalosDialog<_Choice>(
      context,
      avoidKeyboard: false,
      builder: (_) => _UnsavedDialog(body: body),
    );
    switch (choice) {
      case _Choice.save:
        if (!await form.save()) return false;
      case _Choice.discard:
        form.discard();
      case null:
        return false;
    }
  }
  return true;
}

class _UnsavedDialog extends StatelessWidget {
  const _UnsavedDialog({required this.body});

  final String body;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    return RegalosDialogSurface(
      scrollable: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              l10n.inviteUnsavedTitle,
              style: t.styles.screenTitleSmall,
            ),
          ),
          const SizedBox(height: 8),
          Text(body, style: t.styles.body),
          const SizedBox(height: 20),
          FilledButton(
            style: regalosDialogPrimaryStyle(t),
            onPressed: () => closeOwnRoute(context, _Choice.save),
            child: Text(l10n.actionSave),
          ),
          const SizedBox(height: 8),
          FilledButton(
            style: regalosDialogDangerStyle(t),
            onPressed: () => closeOwnRoute(context, _Choice.discard),
            child: Text(l10n.actionDiscard),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            style: regalosDialogCancelStyle(t),
            onPressed: () => closeOwnRoute(context),
            child: Text(l10n.giftKeepEditing),
          ),
        ],
      ),
    );
  }
}

/// Apunta una hoja de edición ([SheetFrame]) como formulario abierto mientras
/// está montada: «Guardar» es [onSave] y descartar, cerrarla.
class UnsavedSheet extends StatefulWidget {
  /// Crea la marca.
  const UnsavedSheet({
    super.key,
    required this.hasChanges,
    required this.onSave,
    required this.child,
  });

  /// Si lo escrito se perdería al irse.
  final bool Function() hasChanges;

  /// El «Guardar» de la hoja.
  final VoidCallback? onSave;

  /// La hoja.
  final Widget child;

  @override
  State<UnsavedSheet> createState() => _UnsavedSheetState();
}

class _UnsavedSheetState extends State<UnsavedSheet> {
  /// `null` en una hoja montada sin proveedores (las pruebas sueltas).
  UnsavedForms? _forms;
  late final UnsavedForm _form = UnsavedForm(
    hasChanges: () => _open && widget.hasChanges(),
    busy: () => false,
    save: _save,
    discard: _discard,
  );
  ModalRoute<Object?>? _route;

  bool get _open => mounted && (_route?.isActive ?? false);

  @override
  void initState() {
    super.initState();
    _forms = context
        .findAncestorWidgetOfExactType<UncontrolledProviderScope>()
        ?.container
        .read(unsavedFormsProvider);
    _forms?.add(_form);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  Future<bool> _save() async {
    closeAboveOwnRoute(context);
    widget.onSave?.call();
    return !_open;
  }

  void _discard() {
    closeAboveOwnRoute(context);
    closeRoute(_route);
  }

  @override
  void dispose() {
    _forms?.remove(_form);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
