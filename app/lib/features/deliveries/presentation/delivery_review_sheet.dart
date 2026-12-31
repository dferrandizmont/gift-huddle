import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/layout/large_text.dart';
import '../../../core/motion/sheet_motion.dart';
import '../../../core/platform/gifts_secure_scope.dart';
import '../../../core/sync/model.dart';
import '../../../core/theme/regalos_shape.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/close_route.dart';
import '../../../core/widgets/gift_status_l10n.dart';
import '../../../core/widgets/gift_status_map.dart';
import '../../../core/widgets/person_avatar.dart';
import '../../../core/widgets/settings_icons.dart';
import '../../../core/widgets/soft_note.dart';
import '../../../core/widgets/status_checkbox.dart';
import '../../../core/widgets/stroke_icon.dart';
import '../../../l10n/app_localizations.dart';
import '../../family/application/deliveries.dart';
import '../../family/application/family_providers.dart';
import '../../family/application/gifts_notice.dart';
import '../../family/presentation/family_texts.dart';
import 'delivery_actions.dart';
import 'delivery_widgets.dart';

/// Abre «Revisar entregas» y, si se pulsa «Marcar», guarda y avisa en la
/// pantalla de [context]. Con [occasionId], solo las celebraciones de esa
/// ocasión.
Future<void> openDeliveryReview(
  BuildContext context, {
  String? occasionId,
}) async {
  // La tarjeta que la abre puede desaparecer en cuanto se guarde.
  final notices = DeliveryNotices.of(context);
  final selected = await showRegalosSheet<Map<String, DeliverySelection>>(
    context,
    isScrollControlled: true,
    useSafeArea: true,
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height * 0.92,
    ),
    builder: (_) => GiftsSecureScope(child: _ReviewSheet(occasionId)),
  );
  if (selected == null || selected.isEmpty) return;
  await notices.run(
    (service) => service.deliver(selected.keys.toSet(), reviewed: selected),
    (l10n, count) => l10n.deliveryDone(count),
    buzz: true,
  );
}

class _ReviewSheet extends ConsumerStatefulWidget {
  const _ReviewSheet(this.occasionId);

  final String? occasionId;

  @override
  ConsumerState<_ReviewSheet> createState() => _ReviewSheetState();
}

class _ReviewSheetState extends ConsumerState<_ReviewSheet> {
  /// Lo marcado de cada fila: se decide una vez, al abrir, y desde entonces
  /// solo lo cambia quien mira. Junto a ello, lo que se miraba al decidirlo:
  /// la celebración, para quién es y su estado.
  final Map<String, ({DeliverySelection seen, bool on})> _ticks = {};
  bool _opened = false;

  /// Pone al día [_ticks] con lo que hay ahora. Lo que llega después, por
  /// ejemplo de otro móvil, entra sin marcar; lo que cambia de celebración, de
  /// persona o de estado hay que volver a marcarlo; lo que se va, se olvida.
  void _reconcile(List<DeliverySection> sections, {required bool reading}) {
    // Mientras se lee la lista no se olvida lo marcado.
    if (sections.isEmpty && (reading || !_opened)) return;
    final present = <String>{};
    for (final section in sections) {
      for (final row in [
        for (final p in section.people) ...p.rows,
        ...section.notBought,
      ]) {
        final seen = deliverySelectionOf(row.gift, section.occasion);
        present.add(row.gift.id);
        if (_ticks[row.gift.id]?.seen == seen) continue;
        _ticks[row.gift.id] = (seen: seen, on: !_opened && row.selected);
      }
    }
    _ticks.removeWhere((id, _) => !present.contains(id));
    _opened = true;
  }

  bool _on(DeliveryRow row) =>
      row.editable && (_ticks[row.gift.id]?.on ?? false);

  void _set(DeliveryRow row, bool on) {
    final tick = _ticks[row.gift.id];
    if (tick != null) _ticks[row.gift.id] = (seen: tick.seen, on: on);
  }

  /// Marca todo [rows] o, si ya lo está, lo desmarca.
  void _toggleAll(Iterable<DeliveryRow> rows) {
    final editable = rows.where((r) => r.editable).toList();
    final on = !editable.every(_on);
    setState(() {
      for (final row in editable) {
        _set(row, on);
      }
    });
  }

  void _toggle(DeliveryRow row) => setState(() => _set(row, !_on(row)));

  /// Marcado, sin marcar o a medias; y cuántos de cuántos.
  ({bool? value, int on, int total}) _group(Iterable<DeliveryRow> rows) {
    var total = 0;
    var on = 0;
    for (final row in rows) {
      if (!row.editable) continue;
      total++;
      if (_on(row)) on++;
    }
    return (
      value: on == 0 ? false : (on == total ? true : null),
      on: on,
      total: total,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final sections = [
      for (final s in ref.watch(deliveryReviewProvider))
        if (widget.occasionId == null || s.occasion.id == widget.occasionId) s,
    ];
    final people = ref.watch(familyFullViewProvider).recipientsById;
    final view = ref.watch(familyViewProvider);
    final now = clock.now();
    _reconcile(
      sections,
      reading: ref.watch(giftsNoticeProvider) != GiftsNotice.ready,
    );
    final ready = [
      for (final s in sections)
        for (final p in s.people) ...p.rows,
    ];
    final chosen = {
      for (final row in [
        ...ready,
        for (final section in sections) ...section.notBought,
      ])
        if (_on(row)) row.gift.id: _ticks[row.gift.id]!.seen,
    };
    final all = _group(ready);
    final stillBought = ready
        .where((r) => r.editable && r.gift.status == GiftStatus.bought)
        .length;

    // Cada entrada dice cómo se construye su fila: solo se hacen las que se
    // ven, aunque haya cientos.
    final list = <Widget Function()>[
      () => Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 8, 4),
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  l10n.deliveryReviewAction,
                  style: t.styles.screenTitleSmall,
                ),
              ),
            ),
            IconButton(
              tooltip: l10n.actionClose,
              onPressed: () => closeRoute(ModalRoute.of(context)),
              icon: StrokeIcon(AppIcons.close, size: 22, color: t.text),
            ),
          ],
        ),
      ),
      if (stillBought > 0)
        () => Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
          child: SoftNote(
            icon: SettingsIcons.info,
            text: l10n.deliveryBoughtNote(stillBought),
          ),
        ),
      if (all.total > 0)
        () => _GroupRow(
          key: const ValueKey<String>('delivery-select-all'),
          value: all.value,
          label:
              '${l10n.deliverySelectAll}. '
              '${l10n.deliveryCountOf(all.on, all.total)}',
          onTap: () => _toggleAll(ready),
          title: Text(
            l10n.deliverySelectAll,
            style: t.styles.rowTitle.copyWith(
              color: t.ink,
              fontWeight: FontWeight.w600,
            ),
          ),
          trailing: l10n.deliveryCountOf(all.on, all.total),
          bordered: true,
        ),
      if (sections.isEmpty)
        () => Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
          child: Text(l10n.deliveryNothingLeft, style: t.styles.body),
        ),
    ];

    String giverName(Gift g) =>
        giverNameFor(l10n, view.resolveGiver(g.giverId));

    Widget giftRow(DeliveryRow row, {String? person}) => _ReviewRow(
      key: ValueKey<String>('delivery-row-${row.gift.id}'),
      row: row,
      selected: _on(row),
      person: person,
      giverName: giverName(row.gift),
      giverColorIndex: view.resolveGiver(row.gift.giverId)?.colorIndex,
      onTap: () => _toggle(row),
    );

    for (final section in sections) {
      final rows = [for (final p in section.people) ...p.rows];
      final group = _group(rows);
      final title = celebrationTitle(
        l10n,
        people,
        section,
        withYear: celebrationNeedsYear(section, sections, now),
      );
      // A la vista, corto; el lector de pantalla dice qué se cuenta.
      final count = l10n.deliveryTickedOf(group.on, group.total);
      final shortCount = l10n.deliveryCountOf(group.on, group.total);
      list.add(
        () => Padding(
          padding: const EdgeInsets.only(top: 8),
          child: _GroupRow(
            key: ValueKey<String>(
              'delivery-section-${section.occasion.id}-${section.edition.year}',
            ),
            value: group.total == 0 ? null : group.value,
            showBox: group.total > 0,
            header: true,
            label: group.total == 0 ? title : '$title. $count',
            onTap: group.total == 0 ? null : () => _toggleAll(rows),
            leading: OccasionSwatch(occasion: section.occasion),
            title: Text(title, style: t.styles.sectionTitle),
            trailing: group.total == 0 ? null : shortCount,
          ),
        ),
      );
      for (final (:person, rows: mine) in section.people) {
        final own = _group(mine);
        final ownCount = l10n.deliveryCountOf(own.on, own.total);
        list.add(
          () => _GroupRow(
            key: ValueKey<String>(
              'delivery-person-${section.occasion.id}-'
              '${section.edition.year}-${person.id}',
            ),
            value: own.total == 0 ? null : own.value,
            showBox: own.total > 0,
            label: own.total == 0 ? person.name : '${person.name}. $ownCount',
            onTap: own.total == 0 ? null : () => _toggleAll(mine),
            leading: PersonAvatar(
              name: person.name,
              colorIndex: person.colorIndex,
              size: 24,
            ),
            title: Text(
              person.name,
              style: t.styles.rowTitleCompact.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            trailing: own.total == 0 ? null : ownCount,
          ),
        );
        list.addAll([for (final row in mine) () => giftRow(row)]);
      }
      if (section.notBought.isNotEmpty) {
        final others = _group(section.notBought);
        // «Aparte, sin marcar» solo mientras sea verdad; después, la cuenta.
        final none = others.on == 0;
        final said = none
            ? l10n.deliveryNotBoughtHint
            : l10n.deliveryTickedOf(others.on, others.total);
        list
          ..add(
            () => Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
              child: Divider(height: 1, color: t.separator),
            ),
          )
          ..add(
            () => _GroupRow(
              key: ValueKey<String>(
                'delivery-rest-${section.occasion.id}-${section.edition.year}',
              ),
              value: others.total == 0 ? null : others.value,
              showBox: others.total > 0,
              header: true,
              label: '${l10n.deliveryNotBought}, $said',
              onTap: others.total == 0
                  ? null
                  : () => _toggleAll(section.notBought),
              title: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                children: [
                  Text(
                    l10n.deliveryNotBought,
                    style: t.styles.rowTitleCompact.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (none)
                    Text(l10n.deliveryNotBoughtHint, style: t.styles.meta),
                ],
              ),
              trailing: none
                  ? null
                  : l10n.deliveryCountOf(others.on, others.total),
            ),
          )
          ..addAll([
            for (final row in section.notBought)
              () => giftRow(row, person: people[row.gift.recipientId]?.name),
          ]);
      }
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: ListView.builder(
            key: const ValueKey<String>('delivery-list'),
            shrinkWrap: true,
            padding: const EdgeInsets.only(bottom: 8),
            itemCount: list.length,
            itemBuilder: (_, i) => list[i](),
          ),
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: t.separator)),
          ),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton(
                  key: const ValueKey<String>('delivery-mark'),
                  onPressed: chosen.isEmpty
                      ? null
                      : () => closeRoute(ModalRoute.of(context), chosen),
                  child: Text(
                    l10n.deliveryMarkAction(chosen.length),
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Una fila que marca un grupo entero: todo, una celebración, una persona o
/// «Sin comprar e ideas».
class _GroupRow extends StatelessWidget {
  const _GroupRow({
    super.key,
    required this.value,
    required this.label,
    required this.onTap,
    required this.title,
    this.showBox = true,
    this.header = false,
    this.leading,
    this.trailing,
    this.bordered = false,
  });

  final bool? value;
  final String label;
  final VoidCallback? onTap;
  final Widget title;

  /// Sin nada que marcar (todo reservado) no lleva casilla.
  final bool showBox;

  /// Si es la cabecera de un bloque, para el lector de pantalla.
  final bool header;
  final Widget? leading;
  final String? trailing;
  final bool bordered;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    return Semantics(
      container: true,
      header: header,
      button: onTap != null,
      enabled: showBox ? onTap != null : null,
      checked: showBox ? value ?? false : null,
      mixed: showBox && value == null ? true : null,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
          decoration: bordered
              ? BoxDecoration(
                  border: Border(bottom: BorderSide(color: t.separator)),
                )
              : null,
          child: Row(
            children: [
              if (showBox) ...[
                TickBox(value: value),
                const SizedBox(width: 14),
              ],
              if (leading != null) ...[leading!, const SizedBox(width: 10)],
              // Con la letra grande la cuenta baja: a un lado dejaba el
              // nombre partido letra a letra.
              Expanded(
                child: trailing != null && isLargeText(context)
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          title,
                          Text(trailing!, style: t.styles.meta),
                        ],
                      )
                    : title,
              ),
              if (trailing != null && !isLargeText(context)) ...[
                const SizedBox(width: 8),
                Text(trailing!, style: t.styles.meta),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Un regalo de la hoja: su casilla, su nombre y, debajo, en qué está y quién
/// lo da. Uno reservado por otra persona se ve sin casilla y lo dice.
class _ReviewRow extends StatelessWidget {
  const _ReviewRow({
    super.key,
    required this.row,
    required this.selected,
    required this.giverName,
    required this.onTap,
    this.giverColorIndex,
    this.person,
  });

  final DeliveryRow row;
  final bool selected;
  final String giverName;
  final int? giverColorIndex;

  /// Para quién es, en la lista sin agrupar por persona.
  final String? person;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final gift = row.gift;
    final status = gift.status.visualStatus;
    final stays = row.editable && !selected && gift.status == GiftStatus.bought;
    final note = !row.editable
        ? l10n.deliveryClaimed
        : (stays ? l10n.deliveryStaysPending : null);
    final VoidCallback? tap = row.editable ? onTap : null;
    return Semantics(
      container: true,
      button: tap != null,
      enabled: row.editable ? true : null,
      checked: row.editable ? selected : null,
      label: [
        gift.title,
        ?person,
        status.label(l10n),
        giverName,
        ?note,
      ].join('. '),
      onTap: tap,
      excludeSemantics: true,
      child: InkWell(
        onTap: tap,
        borderRadius: RegalosShape.button,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 52),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
            child: Row(
              children: [
                if (row.editable)
                  TickBox(value: selected)
                else
                  const SizedBox(width: TickBox.size),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(gift.title, style: t.styles.rowTitleCompact),
                      GiftMeta(
                        before: [status.label(l10n), ?person],
                        giverName: giverName,
                        giverColorIndex: giverColorIndex,
                      ),
                      if (note != null)
                        Text(
                          note,
                          style: t.styles.meta.copyWith(
                            color: t.text,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                StatusGlyph(status: status, size: 22),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
