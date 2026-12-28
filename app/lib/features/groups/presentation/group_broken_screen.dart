/// Un grupo que no se abre: qué se puede hacer con él sin borrar nada, y cómo
/// recuperarlo en otro móvil.
library;

import 'package:flutter/material.dart';

import '../../../core/layout/window_class.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/danger_button.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/sheet_parts.dart';
import '../../../core/widgets/tabler_icons.dart';
import '../../../l10n/app_localizations.dart';

/// La pantalla de un grupo que no se abre. Solo habla de él: aquí se puede
/// quitar ese grupo, nunca borrar todo.
class GroupBrokenScreen extends StatelessWidget {
  /// Crea la pantalla.
  const GroupBrokenScreen({
    super.key,
    required this.name,
    required this.onBack,
    required this.onRetry,
    required this.onRecover,
    required this.onSearch,
    required this.onOpenAnother,
    required this.onRemove,
  });

  /// El nombre del grupo.
  final String name;

  /// Volver a donde se estaba.
  final VoidCallback onBack;

  /// «Reintentar».
  final VoidCallback onRetry;

  /// «Recuperar con mi código»: explica cómo.
  final VoidCallback onRecover;

  /// «Volver a buscar los grupos».
  final VoidCallback onSearch;

  /// «Abrir otro grupo».
  final VoidCallback onOpenAnother;

  /// «Quitar este grupo del móvil».
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    Widget label(String text) => Text(text, textAlign: TextAlign.center);
    final size = MediaQuery.sizeOf(context);
    return Scaffold(
      appBar: AppBar(leading: BackButton(onPressed: onBack)),
      body: SafeArea(
        top: false,
        child: EmptyState(
          color: t.bg,
          // Apaisado: los botones van al lado y «Reintentar» se ve sin
          // deslizar, por grande que sea el texto.
          beside:
              size.height < RegalosBreakpoints.minHeight &&
              size.width >= RegalosBreakpoints.medium,
          icon: tablerAlertTriangle,
          title: l10n.groupsBrokenTitle(name),
          message: l10n.groupsBrokenBody,
          action: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FilledButton(onPressed: onRetry, child: label(l10n.lockRetry)),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: onRecover,
                child: label(l10n.groupsBrokenRecover),
              ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: onSearch,
                child: label(l10n.groupsSearchAgain),
              ),
              TextButton(
                onPressed: onOpenAnother,
                child: label(l10n.groupsOpenAnother),
              ),
              const SizedBox(height: 8),
              DangerButton(label: l10n.groupsRemoveRow, onPressed: onRemove),
            ],
          ),
        ),
      ),
    );
  }
}

/// La hoja de «Recuperar con mi código»: aquí no se puede, y cómo hacerlo en
/// otro móvil.
class GroupRecoverHelpContent extends StatelessWidget {
  /// Crea el contenido.
  const GroupRecoverHelpContent({
    super.key,
    required this.name,
    required this.onClose,
  });

  /// El nombre del grupo.
  final String name;

  /// Cerrar la hoja.
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final steps = [
      l10n.groupsRecoverStep1,
      l10n.groupsRecoverStep2(l10n.obRestoreBackup),
      l10n.groupsRecoverStep3(name),
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetHeading(
          title: l10n.groupsBrokenRecover,
          subtitle: l10n.groupsRecoverOnlyEmpty,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(l10n.groupsRecoverNothingReplaced, style: t.styles.body),
              const SizedBox(height: 8),
              for (final (i, step) in steps.indexed)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: MergeSemantics(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${i + 1}. ', style: t.styles.body),
                        Expanded(child: Text(step, style: t.styles.body)),
                      ],
                    ),
                  ),
                ),
              const SizedBox(height: 20),
              FilledButton(onPressed: onClose, child: Text(l10n.actionClose)),
            ],
          ),
        ),
      ],
    );
  }
}
