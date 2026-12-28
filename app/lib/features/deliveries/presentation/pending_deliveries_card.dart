import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/regalos_shape.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../l10n/app_localizations.dart';
import '../../family/application/deliveries.dart';
import '../../family/application/family_providers.dart';
import 'delivery_review_sheet.dart';
import 'delivery_widgets.dart';

/// Cuántas celebraciones enseña la tarjeta: con más, el tablero y la lista se
/// quedaban sin sitio.
const int _kCardLines = 3;

/// «Entregas pendientes»: las celebraciones que ya han pasado y aún tienen algo
/// por entregar, y el botón que las revisa todas. Sin nada, no ocupa sitio.
class PendingDeliveriesCard extends ConsumerWidget {
  /// Crea la tarjeta, con [padding] alrededor cuando se ve.
  const PendingDeliveriesCard({
    super.key,
    this.padding = const EdgeInsets.fromLTRB(16, 0, 16, 10),
    this.band = false,
  });

  /// El hueco de alrededor.
  final EdgeInsetsGeometry padding;

  /// En una sola franja, para las ventanas bajas: la última celebración,
  /// cuántas hay más y el botón.
  final bool band;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sections = ref.watch(deliveryReviewProvider);
    if (sections.isEmpty) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final people = ref.watch(familyFullViewProvider).recipientsById;
    final now = clock.now();
    // Las más recientes; las de antes van en «y N más».
    final more = sections.length - _kCardLines;
    final shown = more > 0 ? sections.sublist(more) : sections;

    String titleOf(DeliverySection section) => celebrationTitle(
      l10n,
      people,
      section,
      withYear: celebrationNeedsYear(section, sections, now),
    );
    final heading = Semantics(
      header: true,
      child: Text(l10n.deliveryCardTitle, style: t.styles.sectionTitle),
    );
    final review = FilledButton(
      key: const ValueKey<String>('delivery-review'),
      onPressed: () => openDeliveryReview(context),
      child: Text(l10n.deliveryReviewAction, textAlign: TextAlign.center),
    );

    return Padding(
      padding: padding,
      child: Material(
        color: t.cardFill,
        shape: RoundedRectangleBorder(
          borderRadius: RegalosShape.card,
          side: BorderSide(color: t.separator),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: band
              ? Row(
                  children: [
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          heading,
                          Text(
                            [
                              titleOf(sections.last),
                              if (sections.length > 1)
                                l10n.deliveryCardMore(sections.length - 1),
                            ].join(' · '),
                            style: t.styles.meta,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    review,
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    heading,
                    const SizedBox(height: 4),
                    for (final section in shown)
                      _CelebrationLine(
                        key: ValueKey<String>(
                          'delivery-card-${section.occasion.id}-'
                          '${section.edition.year}',
                        ),
                        section: section,
                        title: titleOf(section),
                      ),
                    if (more > 0)
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton(
                          key: const ValueKey<String>('delivery-card-more'),
                          style: TextButton.styleFrom(
                            minimumSize: const Size(48, 48),
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                          ),
                          onPressed: () => openDeliveryReview(context),
                          child: Text(l10n.deliveryCardMore(more)),
                        ),
                      ),
                    const SizedBox(height: 8),
                    review,
                  ],
                ),
        ),
      ),
    );
  }
}

class _CelebrationLine extends StatelessWidget {
  const _CelebrationLine({
    super.key,
    required this.section,
    required this.title,
  });

  final DeliverySection section;
  final String title;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    // Solo lo que aquí se puede marcar: lo que ha cogido otra persona no
    // cuenta.
    final ready = section.people.fold<int>(
      0,
      (n, p) => n + p.rows.where((r) => r.editable).length,
    );
    // Una celebración donde solo queda lo que no se compró lo dice así.
    final count = ready > 0
        ? l10n.giftCount(ready)
        : l10n.sectionNotBought(
            section.notBought.where((r) => r.editable).length,
          );
    return Semantics(
      container: true,
      label: '$title. $count',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // A la altura de la primera línea, también cuando hay dos.
            SizedBox(
              height:
                  MediaQuery.textScalerOf(context)
                      .scale(t.styles.rowTitleCompact.fontSize!) *
                  (t.styles.rowTitleCompact.height ?? 1.4),
              child: Center(
                widthFactor: 1,
                child: OccasionSwatch(occasion: section.occasion),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                children: [
                  Text(title, style: t.styles.rowTitleCompact),
                  Text(count, style: t.styles.meta),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
