import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/motion/animated_rows.dart';
import '../../../core/motion/sheet_motion.dart';
import '../../../core/platform/gifts_secure_scope.dart';
import '../../../core/sync/model.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/close_route.dart';
import '../../../core/widgets/section_header.dart';
import '../../../core/widgets/stroke_icon.dart';
import '../../../l10n/app_localizations.dart';
import '../../deliveries/presentation/edition_widgets.dart';
import '../../deliveries/presentation/fold_section.dart';
import '../../deliveries/presentation/gift_line.dart';
import '../../family/application/deliveries.dart';
import '../../family/application/family_providers.dart';
import '../../gifts/presentation/gift_editor_screen.dart';

/// El ancho de lectura de una celebración en el tablero.
const double _kColumn = 720;

/// Una celebración que no es la de los carriles: lo que quedó por llegar y por
/// entregar, lo que no se compró y lo entregado, en una columna.
class BoardEditionList extends ConsumerWidget {
  /// Crea la lista.
  const BoardEditionList({super.key, required this.edition});

  final EditionKey edition;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final view = ref.watch(familyViewProvider);
    final gifts = ref.watch(editionGiftsProvider(edition));
    // El mapa de personas, una vez: no por cada regalo.
    final people = view.recipientsById;
    // Cada fila se construye al verse.
    AnimatedRowItem line(Gift g) => AnimatedRowItem.builder(
      id: g.id,
      builder: (_) => GiftLine(
        gift: g,
        person: people[g.recipientId]?.name ?? '',
        onOpen: () => openGiftEditor(context, gift: g),
        // La columna ya lleva el margen del tablero.
        padding: EdgeInsets.zero,
      ),
    );
    List<AnimatedRowItem> section(String id, String title, List<Gift> list) =>
        list.isEmpty
        ? const []
        : [
            AnimatedRowItem(
              id: id,
              child: SectionHeader(
                title: title,
                trailing: l10n.giftCount(list.length),
                bordered: false,
                padding: const EdgeInsets.fromLTRB(0, 14, 0, 4),
              ),
            ),
            for (final g in list) line(g),
          ];
    final notBought = [
      for (final g in gifts)
        if (!g.status.isBoughtOrLater) g,
    ];
    final delivered = [
      for (final g in gifts)
        if (g.status == GiftStatus.delivered) g,
    ];
    return Align(
      alignment: Alignment.topLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _kColumn),
        child: CustomScrollView(
          key: ValueKey<String>('board-edition-${edition.year}'),
          slivers: [
            if (gifts.isEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Text(l10n.occasionNoGifts, style: t.styles.body),
                ),
              ),
            SliverAnimatedRows(
              rows: [
                ...section('to-arrive', l10n.sectionToArrive, [
                  for (final g in gifts)
                    if (g.status == GiftStatus.bought) g,
                ]),
                ...section('to-give', l10n.sectionToGive, [
                  for (final g in gifts)
                    if (g.status == GiftStatus.arrived ||
                        g.status == GiftStatus.wrapped)
                      g,
                ]),
              ],
            ),
            SliverPadding(
              padding: const EdgeInsets.only(bottom: 24),
              sliver: SliverList.list(
                children: [
                  if (notBought.isNotEmpty)
                    FoldSection(
                      label: l10n.sectionNotBought(notBought.length),
                      padding: EdgeInsets.zero,
                      rows: [for (final g in notBought) line(g)],
                    ),
                  if (delivered.isNotEmpty)
                    FoldSection(
                      label: l10n.deliveredFold(delivered.length),
                      padding: EdgeInsets.zero,
                      rows: [for (final g in delivered) line(g)],
                    ),
                  ReceivedByPerson(
                    people: view.recipients,
                    gifts: gifts,
                    inset: 0,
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

/// Lo entregado de una celebración: los carriles solo llevan lo que falta.
/// Tocar un regalo cierra la hoja y lo abre en el tablero.
Future<void> openDeliveredSheet(BuildContext context, EditionKey edition) =>
    _openGiftsSheet(context, (ref, l10n) {
      final delivered = [
        for (final g in ref.watch(editionGiftsProvider(edition)))
          if (g.status == GiftStatus.delivered) g,
      ];
      return (title: l10n.deliveredFold(delivered.length), gifts: delivered);
    });

/// Lo que quedó sin entregar de celebraciones anteriores de [occasionId], que
/// no va en los carriles.
Future<void> openEarlierSheet(
  BuildContext context,
  String occasionId, {
  required String title,
}) => _openGiftsSheet(context, (ref, l10n) {
  final earlier = [
    for (final p in ref.watch(familyViewProvider).recipients)
      for (final g in ref.watch(personListsProvider(p.id)).pendingBefore)
        if (g.occasionId == occasionId) g,
  ];
  return (title: '$title (${earlier.length})', gifts: earlier);
});

typedef _SheetContent = ({String title, List<Gift> gifts});

Future<void> _openGiftsSheet(
  BuildContext context,
  _SheetContent Function(WidgetRef ref, AppLocalizations l10n) content,
) async {
  final gift = await showRegalosSheet<Gift>(
    context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => GiftsSecureScope(child: _GiftsSheet(content)),
  );
  if (gift != null && context.mounted) {
    await openGiftEditor(context, gift: gift);
  }
}

class _GiftsSheet extends ConsumerWidget {
  const _GiftsSheet(this.content);

  final _SheetContent Function(WidgetRef ref, AppLocalizations l10n) content;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final people = ref.watch(familyViewProvider).recipientsById;
    final (:title, :gifts) = content(ref, l10n);
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.8,
      ),
      child: ListView.builder(
        shrinkWrap: true,
        padding: const EdgeInsets.only(bottom: 16),
        itemCount: gifts.length + 1,
        itemBuilder: (context, i) {
          if (i == 0) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(title, style: t.styles.screenTitleSmall),
                    ),
                  ),
                  IconButton(
                    tooltip: l10n.actionClose,
                    onPressed: () => closeRoute(ModalRoute.of(context)),
                    icon: StrokeIcon(AppIcons.close, size: 22, color: t.text),
                  ),
                ],
              ),
            );
          }
          final g = gifts[i - 1];
          return GiftLine(
            key: ValueKey<String>('sheet-gift-${g.id}'),
            gift: g,
            person: people[g.recipientId]?.name,
            onOpen: () => closeRoute(ModalRoute.of(context), g),
          );
        },
      ),
    );
  }
}
