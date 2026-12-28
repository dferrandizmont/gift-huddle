import 'package:flutter/material.dart';

import '../../../core/format/dates.dart';
import '../../../core/sync/model.dart';
import '../../../core/theme/regalos_motion.dart';
import '../../../core/theme/regalos_shape.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/section_header.dart';
import '../../../l10n/app_localizations.dart';
import '../../family/application/deliveries.dart';
import '../../family/presentation/family_texts.dart';
import 'edition_widgets.dart';

/// El selector de la ficha de una persona: «Regalos» (la lista de ahora) o
/// «Historial» (lo recibido cada año).
class PersonModeToggle extends StatelessWidget {
  /// Crea el selector.
  const PersonModeToggle({
    super.key,
    required this.history,
    required this.onChanged,
  });

  /// Si se ve el historial.
  final bool history;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final motion = RegalosMotion.of(context);

    Widget segment(bool value, String label) {
      final selected = value == history;
      return Expanded(
        child: Semantics(
          container: true,
          button: true,
          inMutuallyExclusiveGroup: true,
          selected: selected,
          label: label,
          excludeSemantics: true,
          onTap: () => onChanged(value),
          child: InkWell(
            key: ValueKey<String>(value ? 'mode-history' : 'mode-gifts'),
            onTap: () => onChanged(value),
            borderRadius: RegalosShape.chip,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Center(
                heightFactor: 1,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  child: Text(
                    label,
                    textAlign: TextAlign.center,
                    style: t.styles.label.copyWith(
                      color: selected ? t.ink : t.textSecondary,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: t.surface,
        borderRadius: RegalosShape.card,
      ),
      child: Stack(
        children: [
          Positioned.fill(
            child: AnimatedAlign(
              duration: motion.reduce
                  ? Duration.zero
                  : RegalosSprings.snapDuration,
              curve: RegalosCurves.snap,
              alignment: history
                  ? AlignmentDirectional.centerEnd
                  : AlignmentDirectional.centerStart,
              child: FractionallySizedBox(
                widthFactor: 0.5,
                heightFactor: 1,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: t.selection,
                    border: Border.all(color: t.selectionEdge),
                    borderRadius: RegalosShape.chip,
                  ),
                ),
              ),
            ),
          ),
          Material(
            type: MaterialType.transparency,
            child: Row(
              children: [
                segment(false, l10n.personTabGifts),
                segment(true, l10n.personTabHistory),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Lo que ha recibido una persona en un año: el selector de año, cuántos fueron
/// y sus celebraciones, cada una con sus regalos ([rowOf]).
List<Widget> historyChildren(
  BuildContext context, {
  required Map<int, List<HistoryEntry>> history,
  required int year,
  required ValueChanged<int> onYear,
  required Map<String, Recipient> people,
  required Widget Function(Gift gift) rowOf,
  required Animation<double> fade,
}) {
  final l10n = AppLocalizations.of(context);
  final t = RegalosTokens.of(context);
  final labels = OccasionLabels(l10n, people);
  final entries = history[year] ?? const <HistoryEntry>[];
  final received = entries.fold<int>(0, (n, e) => n + e.gifts.length);
  final years = history.keys.toList()..sort((a, b) => b.compareTo(a));
  // Los años se quedan; lo de debajo entra con un fundido.
  final content = <Widget>[
    Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: Text(
        years.length < 2
            ? '$year · ${l10n.historyReceived(received)}'
            : l10n.historyReceived(received),
        style: t.styles.meta,
      ),
    ),
    for (final entry in entries) ...[
      SectionHeader(
        title: entry.occasion == null
            ? l10n.giftNoOccasion
            : labels.of(entry.occasion!),
        trailing: entry.date == null
            ? null
            : shortDate(entry.date!, l10n.localeName),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
      ),
      for (final gift in [
        ...entry.gifts,
      ]..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase())))
        // La fila se hace al verse: un año puede traer muchas.
        KeyedSubtree(
          key: ValueKey<String>('history-${gift.id}'),
          child: Builder(builder: (_) => rowOf(gift)),
        ),
    ],
  ];
  return [
    EditionYearSelector(
      years: years,
      selected: year,
      onChanged: onYear,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
    ),
    for (final child in content)
      FadeTransition(key: child.key, opacity: fade, child: child),
  ];
}
