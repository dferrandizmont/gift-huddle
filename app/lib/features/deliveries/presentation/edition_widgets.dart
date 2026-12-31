import 'package:flutter/material.dart';

import '../../../core/format/money.dart';
import '../../../core/sync/model.dart';
import '../../../core/theme/regalos_shape.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/budget_meter.dart';
import '../../../core/widgets/person_avatar.dart';
import '../../../core/widgets/section_header.dart';
import '../../../l10n/app_localizations.dart';
import '../../occasions/presentation/budget_parts.dart';

/// Los años de una ocasión, para mirar otra celebración. Con uno solo no hay
/// nada que elegir y no sale.
class EditionYearSelector extends StatelessWidget {
  /// Crea el selector.
  const EditionYearSelector({
    super.key,
    required this.years,
    required this.selected,
    required this.onChanged,
    this.padding = const EdgeInsets.fromLTRB(16, 8, 16, 0),
  });

  /// Los años, los más nuevos primero.
  final List<int> years;
  final int selected;
  final ValueChanged<int> onChanged;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    if (years.length < 2) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    return Padding(
      padding: padding,
      child: Semantics(
        container: true,
        explicitChildNodes: true,
        label: l10n.occasionYearLabel,
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final year in years)
              Semantics(
                container: true,
                button: true,
                inMutuallyExclusiveGroup: true,
                selected: year == selected,
                label: '$year',
                onTap: () => onChanged(year),
                excludeSemantics: true,
                child: Material(
                  color: year == selected ? t.selection : Colors.transparent,
                  shape: RoundedRectangleBorder(
                    borderRadius: RegalosShape.chip,
                    side: BorderSide(
                      color: year == selected ? t.selectionEdge : t.chipBorder,
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    key: ValueKey<String>('edition-year-$year'),
                    onTap: () => onChanged(year),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minWidth: 64,
                        minHeight: 48,
                      ),
                      child: Center(
                        widthFactor: 1,
                        heightFactor: 1,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          child: Text(
                            '$year',
                            style: t.styles.label.copyWith(
                              color: year == selected ? t.ink : t.text,
                              fontWeight: year == selected
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// El presupuesto de una celebración: lo gastado de su límite y el botón que
/// lo pone o lo cambia.
class EditionBudgetCard extends StatelessWidget {
  /// Crea la tarjeta.
  const EditionBudgetCard({
    super.key,
    required this.totals,
    required this.onEdit,
    this.note,
    this.padding = const EdgeInsets.fromLTRB(16, 12, 16, 0),
  });

  /// De qué año viene el límite, si no es de este.
  final String? note;

  final BudgetTotals totals;
  final VoidCallback onEdit;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    String money(int cents) => formatCents(cents, l10n.localeName);
    final budget = totals.budgetCents;
    final status = budgetStatusText(l10n, money, totals);
    final spent = '${l10n.budgetSpent} ${money(totals.spentCents)}';
    return Padding(
      padding: padding,
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
        decoration: BoxDecoration(
          borderRadius: RegalosShape.card,
          border: Border.all(color: t.separator),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      budget == null
                          ? l10n.budgetNone
                          : '$spent ${l10n.budgetOf} ${money(budget)}',
                      style: t.styles.rowTitleCompact.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (status != null)
                      Text(
                        status,
                        style: (totals.leftCents ?? 0) < 0
                            ? t.styles.metaWarning
                            : t.styles.meta,
                      )
                    else if (budget == null && totals.spentCents > 0)
                      Text(spent, style: t.styles.meta),
                  ],
                ),
                TextButton(
                  key: const ValueKey<String>('edition-budget'),
                  onPressed: onEdit,
                  child: Text(
                    budget == null
                        ? l10n.budgetSetAction
                        : l10n.budgetEditAction,
                  ),
                ),
              ],
            ),
            if (budget != null)
              Padding(
                padding: const EdgeInsets.only(top: 6, right: 6),
                child: BudgetBar(
                  fraction: budgetFraction(totals),
                  radius: RegalosShape.barRadius,
                  semanticLabel: l10n.budgetBarLabel(
                    money(totals.spentCents),
                    money(budget),
                  ),
                ),
              ),
            // De dónde viene el límite, al final: tras lo que queda.
            if (note != null)
              Padding(
                padding: const EdgeInsets.only(top: 6, right: 6),
                child: Text(note!, style: t.styles.meta),
              ),
          ],
        ),
      ),
    );
  }
}

/// Cuántos regalos ha recibido ya cada persona en la celebración, con la barra
/// de los que tenía.
class ReceivedByPerson extends StatelessWidget {
  /// Crea la lista.
  const ReceivedByPerson({
    super.key,
    required this.people,
    required this.gifts,
    this.inset = 16,
  });

  /// El margen a los lados.
  final double inset;

  /// Las personas a la vista, en su orden.
  final List<Recipient> people;

  /// Los regalos de la celebración.
  final List<Gift> gifts;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final rows = <Widget>[];
    for (final person in people) {
      var total = 0;
      var given = 0;
      for (final gift in gifts) {
        if (gift.recipientId != person.id) continue;
        total++;
        if (gift.status == GiftStatus.delivered) given++;
      }
      if (given == 0) continue;
      final count = l10n.deliveryCountOf(given, total);
      final spoken = '${l10n.historyReceived(given)}, $count';
      rows.add(
        Semantics(
          key: ValueKey<String>('received-${person.id}'),
          container: true,
          label: '${person.name}. $spoken',
          excludeSemantics: true,
          child: Padding(
            padding: EdgeInsets.fromLTRB(inset, 6, inset, 6),
            child: Row(
              children: [
                PersonAvatar(
                  name: person.name,
                  colorIndex: person.colorIndex,
                  size: 28,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(person.name, style: t.styles.rowTitleCompact),
                      const SizedBox(height: 4),
                      BudgetBar(
                        fraction: given / total,
                        radius: RegalosShape.barRadius,
                        semanticLabel: spoken,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Text(count, style: t.styles.meta),
              ],
            ),
          ),
        ),
      );
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(
          title: l10n.sectionReceived,
          trailing: null,
          bordered: false,
          padding: EdgeInsets.fromLTRB(inset, 16, inset, 4),
        ),
        ...rows,
      ],
    );
  }
}
