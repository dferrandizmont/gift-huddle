import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/layout/content_width.dart';
import '../../../core/layout/window_class.dart';
import '../../../core/theme/theme.dart';
import '../../../core/widgets/screen_header.dart';
import '../../../core/widgets/sheet_parts.dart';
import '../../../l10n/app_localizations.dart';
import '../../groups/presentation/group_flows.dart' show WithGroupName;
import '../../settings/presentation/settings_column.dart';
import '../application/pairing_v2_controller.dart';
import 'pairing_v2_host_view.dart';

/// Ajustes › Móviles de la familia › Conectar otro móvil › Está lejos: crea
/// el enlace, lo comparte y quien lo abre entra comparando un número
/// (ADR 0004). Las invitaciones de la versión 1 se retiraron (ADR 0012).
class InviteScreen extends ConsumerWidget {
  /// Crea la pantalla.
  const InviteScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(pairingV2AvailableProvider)) {
      return _frame(context, const PairingV2HostView(far: true), 'v2');
    }
    return _frame(
      context,
      Text(
        AppLocalizations.of(context).joinInviteUnavailable,
        style: RegalosTokens.of(context).styles.body,
      ),
      'unavailable',
    );
  }

  Widget _frame(BuildContext context, Widget body, Object step) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            // La cabecera y el contenido, en la columna de Ajustes (560),
            // centrada: la cabecera con `ContentWidth` y lo que se desplaza
            // con el margen en su `padding`.
            ContentWidth(
              maxWidth: RegalosLayout.formColumn,
              child: WithGroupName(
                child: ScreenHeader(
                  eyebrow: l10n.settingsShare,
                  title: l10n.inviteRowTitle,
                  backLabel: l10n.backTo(l10n.settingsShare),
                  onBack: () => Navigator.of(context).maybePop(),
                ),
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: settingsColumnPadding(context, inset: 20, top: 16),
                child: SheetSteps(step: step, child: body),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
