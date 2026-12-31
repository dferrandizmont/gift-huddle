/// Poner y cambiar el nombre privado de un grupo: al crearlo, al unirse y al
/// renombrarlo. Aquí solo se valida el nombre; quien llama guarda.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/regalos_shape.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/sheet_parts.dart';
import '../../../l10n/app_localizations.dart';
import 'group_widgets.dart';
import 'groups_view_data.dart';
import '../../../core/widgets/close_route.dart';

/// De dónde viene el nombre que se pide.
enum GroupNamingMode {
  /// Crear un grupo vacío.
  create,

  /// Ponerle nombre al grupo al que se acaba de unir.
  joined,
}

/// Los nombres escritos, ya normalizados.
@immutable
class GroupNames {
  /// Crea los nombres.
  const GroupNames({required this.newName, this.currentName, this.selfName});

  /// El del grupo nuevo.
  final String newName;

  /// El del que ya había, solo al pasar de uno a dos; `null` si no se pedía.
  final String? currentName;

  /// Quién es este móvil en el grupo nuevo, solo al crearlo.
  final String? selfName;

  @override
  bool operator ==(Object other) =>
      other is GroupNames &&
      other.newName == newName &&
      other.currentName == currentName &&
      other.selfName == selfName;

  @override
  int get hashCode => Object.hash(newName, currentName, selfName);
}

/// Pide el nombre de un grupo nuevo. Con un solo grupo en [data] pide también
/// el del que ya había (propone «Casa»). Al crear pregunta además quién es este
/// móvil en el grupo nuevo (propone [selfName]). Devuelve `null` si se cierra o
/// se cancela, y entonces no se crea nada.
Future<GroupNames?> showGroupNamingSheet(
  BuildContext context,
  GroupsViewData data, {
  GroupNamingMode mode = GroupNamingMode.create,
  String selfName = '',
}) => showGroupSheet<GroupNames>(
  context,
  builder: (sheetContext) => GroupNamingForm(
    data: data,
    mode: mode,
    selfName: selfName,
    onCancel: mode == GroupNamingMode.create
        ? () => closeOwnRoute(sheetContext)
        : null,
    onSubmit: (names) => closeOwnRoute(sheetContext, names),
  ),
);

/// El formulario de [showGroupNamingSheet].
class GroupNamingForm extends StatefulWidget {
  /// Crea el formulario.
  const GroupNamingForm({
    super.key,
    required this.data,
    required this.onSubmit,
    this.mode = GroupNamingMode.create,
    this.embedded = false,
    this.selfName = '',
    this.onCancel,
  });

  /// El nombre que se propone en «Tu nombre».
  final String selfName;

  /// Se cierra sin crear nada; `null` no pinta «Cancelar».
  final VoidCallback? onCancel;

  /// Si va dentro de una pantalla que ya pone el título y los márgenes: sin
  /// cabecera y sin abrir el teclado solo.
  final bool embedded;

  /// Los grupos de ahora, sin el que se va a añadir.
  final GroupsViewData data;

  /// De dónde viene.
  final GroupNamingMode mode;

  /// Se llama una vez, con nombres válidos.
  final ValueChanged<GroupNames> onSubmit;

  @override
  State<GroupNamingForm> createState() => _GroupNamingFormState();
}

class _GroupNamingFormState extends State<GroupNamingForm> {
  final TextEditingController _current = TextEditingController();
  final TextEditingController _name = TextEditingController();
  final FocusNode _nameFocus = FocusNode();
  late final TextEditingController _self = TextEditingController(
    text: widget.selfName,
  );
  final FocusNode _selfFocus = FocusNode();
  bool _seeded = false;
  bool _sent = false;

  /// Si se nombran los dos: solo al pasar de un grupo a dos.
  bool get _both => !widget.data.hasSeveral;

  /// Al crear se pregunta antes quién es este móvil: después, el grupo nuevo ya
  /// no dejaría volver sin contestar.
  bool get _asksSelf => widget.mode == GroupNamingMode.create;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_seeded) return;
    _seeded = true;
    if (!_both) return;
    // El que ya había conserva el nombre que tuviera; si no tiene, «Casa».
    final name = widget.data.open.name;
    _current.text = name.isEmpty
        ? AppLocalizations.of(context).groupsDefaultName
        : name;
  }

  @override
  void dispose() {
    _current.dispose();
    _name.dispose();
    _nameFocus.dispose();
    _self.dispose();
    _selfFocus.dispose();
    super.dispose();
  }

  List<String> get _others =>
      _both ? [_current.text] : widget.data.namesExcept(null);

  GroupNameProblem? get _currentProblem =>
      _both ? groupNameProblem(_current.text, const []) : null;

  GroupNameProblem? get _nameProblem => groupNameProblem(_name.text, _others);

  bool get _valid =>
      _currentProblem == null &&
      _nameProblem == null &&
      (!_asksSelf || _self.text.trim().isNotEmpty);

  void _submit() {
    if (_sent || !_valid) return;
    _sent = true;
    widget.onSubmit(
      GroupNames(
        newName: normalizeGroupName(_name.text),
        currentName: _both ? normalizeGroupName(_current.text) : null,
        selfName: _asksSelf ? _self.text.trim() : null,
      ),
    );
  }

  void _suggest(String value) {
    _name.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
    _nameFocus.requestFocus();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final joined = widget.mode == GroupNamingMode.joined;
    final title = joined
        ? l10n.groupsJoinedTitle
        : (_both ? l10n.groupsNameBothTitle : l10n.groupsNameOneTitle);
    final hint = joined
        ? l10n.groupsJoinedHint
        : (_both ? l10n.groupsNameBothHint : l10n.groupsNameOneHint);
    final typed = normalizeGroupName(_name.text);
    final suggestions = [
      l10n.groupsSuggestionCousins,
      l10n.groupsSuggestionFriends,
      l10n.groupsSuggestionWork,
    ].where((s) => groupNameProblem(s, _others) == null).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!widget.embedded) SheetHeading(title: title, subtitle: hint),
        Padding(
          padding: widget.embedded
              ? const EdgeInsets.only(top: 4)
              : const EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_both) ...[
                GroupNameField(
                  key: const ValueKey<String>('groups-current-name'),
                  label: l10n.groupsCurrentNameField,
                  controller: _current,
                  onChanged: () => setState(() {}),
                  onSubmitted: _nameFocus.requestFocus,
                  action: TextInputAction.next,
                ),
                const SizedBox(height: 14),
              ],
              GroupNameField(
                key: const ValueKey<String>('groups-new-name'),
                label: _both ? l10n.groupsNewNameField : l10n.groupsNameField,
                controller: _name,
                focusNode: _nameFocus,
                autofocus: !widget.embedded,
                error: _nameProblem == GroupNameProblem.taken
                    ? l10n.groupsNameTaken
                    : null,
                onChanged: () => setState(() {}),
                action: _asksSelf ? TextInputAction.next : TextInputAction.done,
                onSubmitted: _asksSelf ? _selfFocus.requestFocus : _submit,
              ),
              if (suggestions.isNotEmpty) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final s in suggestions)
                      OutlinedButton(
                        onPressed: () => _suggest(s),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(48, 36),
                          tapTargetSize: MaterialTapTargetSize.padded,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          textStyle: t.styles.metaStrong,
                        ),
                        child: Text(s),
                      ),
                  ],
                ),
              ],
              if (_asksSelf) ...[
                const SizedBox(height: 14),
                TextField(
                  key: const ValueKey<String>('groups-self-name'),
                  controller: _self,
                  focusNode: _selfFocus,
                  textCapitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.done,
                  decoration: InputDecoration(
                    labelText: l10n.whoAreYouNameLabel,
                    helperText: l10n.groupsSelfNameHint,
                    helperMaxLines: 5,
                  ),
                  onChanged: (_) => setState(() {}),
                  onEditingComplete: () {},
                  onSubmitted: (_) => _submit(),
                ),
              ],
              const SizedBox(height: 16),
              FilledButton(
                key: const ValueKey<String>('groups-name-submit'),
                onPressed: _valid ? _submit : null,
                style: FilledButton.styleFrom(
                  shape: const RoundedRectangleBorder(
                    borderRadius: RegalosShape.button,
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                ),
                child: Text(
                  joined
                      ? l10n.groupsSaveAndOpen
                      : (typed.isEmpty
                            ? l10n.groupsCreateButton
                            : l10n.groupsCreateNamed(typed)),
                  textAlign: TextAlign.center,
                ),
              ),
              if (widget.onCancel != null) ...[
                const SizedBox(height: 4),
                TextButton(
                  style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                  onPressed: widget.onCancel,
                  child: Text(l10n.actionCancel),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// Un campo de nombre de grupo: como mucho [kGroupNameMaxLength] caracteres.
class GroupNameField extends StatelessWidget {
  /// Crea el campo.
  const GroupNameField({
    super.key,
    required this.label,
    required this.controller,
    required this.onChanged,
    required this.onSubmitted,
    this.focusNode,
    this.error,
    this.autofocus = false,
    this.action = TextInputAction.done,
  });

  /// La etiqueta.
  final String label;

  /// El texto.
  final TextEditingController controller;

  /// El foco.
  final FocusNode? focusNode;

  /// El error, bajo el campo.
  final String? error;

  /// Si recibe el foco al abrirse.
  final bool autofocus;

  /// La tecla del teclado.
  final TextInputAction action;

  /// Cambia el texto.
  final VoidCallback onChanged;

  /// Se pulsa la tecla de acción.
  final VoidCallback onSubmitted;

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    focusNode: focusNode,
    autofocus: autofocus,
    textInputAction: action,
    textCapitalization: TextCapitalization.sentences,
    inputFormatters: [LengthLimitingTextInputFormatter(kGroupNameMaxLength)],
    decoration: InputDecoration(
      labelText: label,
      errorText: error,
      errorMaxLines: 3,
    ),
    onChanged: (_) => onChanged(),
    // La tecla «siguiente» no debe cerrar el teclado antes de tiempo.
    onEditingComplete: () {},
    onSubmitted: (_) => onSubmitted(),
  );
}

/// Cambia el nombre de [group]. Devuelve el nombre nuevo, normalizado, o `null`
/// si se cierra o no cambia.
Future<String?> showGroupRenameSheet(
  BuildContext context,
  GroupsViewData data,
  GroupSummary group,
) => showGroupSheet<String>(
  context,
  builder: (sheetContext) => GroupRenameForm(
    name: group.name,
    otherNames: data.namesExcept(group.id),
    onSubmit: (name) =>
        closeOwnRoute(sheetContext, name == group.name ? null : name),
    onCancel: () => closeOwnRoute(sheetContext),
  ),
);

/// El formulario de [showGroupRenameSheet].
class GroupRenameForm extends StatefulWidget {
  /// Crea el formulario.
  const GroupRenameForm({
    super.key,
    required this.name,
    required this.otherNames,
    required this.onSubmit,
    required this.onCancel,
  });

  /// El nombre de ahora.
  final String name;

  /// Los de los demás grupos.
  final List<String> otherNames;

  /// Se llama una vez, con un nombre válido.
  final ValueChanged<String> onSubmit;

  /// Se cierra sin guardar.
  final VoidCallback onCancel;

  @override
  State<GroupRenameForm> createState() => _GroupRenameFormState();
}

class _GroupRenameFormState extends State<GroupRenameForm> {
  late final TextEditingController _name = TextEditingController.fromValue(
    TextEditingValue(
      text: widget.name,
      // Entero elegido: escribir lo sustituye.
      selection: TextSelection(baseOffset: 0, extentOffset: widget.name.length),
    ),
  );
  bool _sent = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  GroupNameProblem? get _problem =>
      groupNameProblem(_name.text, widget.otherNames);

  void _submit() {
    if (_sent || _problem != null) return;
    _sent = true;
    widget.onSubmit(normalizeGroupName(_name.text));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        SheetHeading(
          title: l10n.groupsRenameTitle,
          subtitle: l10n.groupsRenameHint,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              GroupNameField(
                label: l10n.groupsNameField,
                controller: _name,
                autofocus: true,
                error: _problem == GroupNameProblem.taken
                    ? l10n.groupsNameTaken
                    : null,
                onChanged: () => setState(() {}),
                onSubmitted: _submit,
              ),
              const SizedBox(height: 16),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 4,
                children: [
                  TextButton(
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: widget.onCancel,
                    child: Text(l10n.actionCancel),
                  ),
                  FilledButton(
                    onPressed: _problem == null ? _submit : null,
                    child: Text(l10n.actionSave),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}
