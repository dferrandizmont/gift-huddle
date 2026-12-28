import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/motion/animated_status_glyph.dart';
import '../../../core/sync/model.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/gift_status_l10n.dart';
import '../../../core/widgets/gift_status_map.dart';
import '../../../l10n/app_localizations.dart';
import '../../family/application/family_providers.dart';
import '../../family/presentation/family_texts.dart';
import '../../gifts/application/pending_gift_status.dart';
import '../../gifts/presentation/gift_actions.dart';
import 'delivery_widgets.dart';

/// Un regalo en las secciones de una celebración: su casilla (que avanza de
/// estado, como en la lista de la persona), el nombre y, debajo, para quién y
/// quién lo da. Tocarlo lo abre.
class GiftLine extends ConsumerWidget {
  /// Crea la fila.
  const GiftLine({
    super.key,
    required this.gift,
    required this.onOpen,
    this.padding = const EdgeInsets.only(left: 4, right: 16),
    this.person,
    this.trailing,
  });

  final Gift gift;

  /// Para quién es, si la sección no va por personas.
  final String? person;

  /// Lo que va al final de la fila (un botón «Pasar a 2027», un precio).
  final Widget? trailing;

  final VoidCallback onOpen;

  /// El margen de la fila.
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final giver = ref.watch(familyViewProvider).resolveGiver(gift.giverId);
    final giverName = giverNameFor(l10n, giver);
    final status = shownGiftStatus(ref, gift).visualStatus;
    final editable = canChangeGiftStatus(ref, gift);
    void advance() => advanceGiftStatus(context, ref, gift);

    return Padding(
      padding: padding,
      child: Row(
        children: [
          Semantics(
            container: true,
            button: editable,
            label: '${status.label(l10n)}: ${gift.title}',
            excludeSemantics: true,
            onTap: editable ? advance : null,
            child: SizedBox.square(
              dimension: 44,
              child: InkResponse(
                onTap: editable ? advance : null,
                onLongPress: editable
                    ? () => showGiftStatusPicker(context, ref, gift)
                    : null,
                customBorder: const CircleBorder(),
                child: Center(
                  child: AnimatedStatusGlyph(status: status, size: 22),
                ),
              ),
            ),
          ),
          Expanded(
            child: Semantics(
              container: true,
              button: true,
              label: [gift.title, ?person, giverName].join('. '),
              excludeSemantics: true,
              onTap: onOpen,
              child: InkWell(
                onTap: onOpen,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(gift.title, style: t.styles.body),
                        GiftMeta(
                          before: [?person],
                          giverName: giverName,
                          giverColorIndex: giver?.colorIndex,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}
