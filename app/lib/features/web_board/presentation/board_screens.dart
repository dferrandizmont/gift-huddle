import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/format/money.dart';
import '../../../core/layout/pane_scope.dart';
import '../../../core/sync/model.dart';
import '../../../core/theme/occasion_theme.dart';
import '../../../core/theme/regalos_motion.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/desktop_add_gift_button.dart';
import '../../../core/widgets/header_button.dart';
import '../../../core/widgets/person_avatar.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/picker_field.dart';
import '../../../core/widgets/regalos_snack_bar.dart';
import '../../../core/widgets/release_text_focus.dart';
import '../../../core/widgets/stroke_icon.dart';
import '../../../l10n/app_localizations.dart';
import '../../deliveries/presentation/content_fade.dart';
import '../../deliveries/presentation/delivery_review_sheet.dart';
import '../../deliveries/presentation/edition_widgets.dart';
import '../../deliveries/presentation/pending_deliveries_card.dart';
import '../../family/application/deliveries.dart';
import '../../family/application/family_controller.dart';
import '../../family/application/family_providers.dart';
import '../../family/application/gift_logic.dart';
import '../../family/domain/next_occasion.dart';
import '../../family/presentation/family_texts.dart';
import '../../family/presentation/occasion_sheet.dart';
import '../../gifts/presentation/gift_editor_screen.dart';
import '../../gifts/presentation/person_list_screen.dart';
import '../../occasions/application/occasion_add_action.dart';
import '../../occasions/application/occasion_rows.dart';
import '../../occasions/application/occasion_year_request.dart';
import '../../occasions/presentation/budget_parts.dart';
import '../../occasions/presentation/budget_sheet.dart';
import '../../occasions/presentation/occasion_garland.dart';
import '../../people/presentation/vispera_gift_art.dart';
import '../../settings/application/appearance_provider.dart';
import '../application/board_lanes.dart';
import '../application/board_occasion_order.dart';
import '../application/board_metrics.dart';
import 'board_budget_view.dart';
import 'board_editions.dart';
import 'board_lanes_view.dart';
import 'board_occasion_strip.dart';
import 'board_page.dart';
import 'board_scope.dart';

/// El tablero «Hoy» (la guía de diseño de escritorio, A): arriba, las
/// próximas ocasiones; debajo, «Qué toca ahora», con los regalos repartidos
/// por lo que falta a cada uno.
class BoardHomeScreen extends ConsumerWidget {
  /// Crea la pantalla.
  const BoardHomeScreen({super.key});

  /// Cuántas ocasiones salen como mucho en la tira de «Hoy» (en una ventana
  /// estrecha caben menos, y una sola fila).
  static const int stripCount = 8;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final count = ref.watch(boardCountProvider);
    final occasions = ref.watch(occasionsProvider);
    final upcoming = boardOccasionOrder(occasions, clock.now());
    final shown = upcoming.take(stripCount).toList();
    // Las que muestra Ocasiones, con las que ya pasaron: si son más que las de
    // la tira, «Ver todas» lleva a ellas.
    final total = boardOccasionOrder(
      occasions,
      clock.now(),
      includePassed: true,
    ).length;
    final date = DateFormat.MMMMEEEEd(l10n.localeName).format(clock.now());
    final people = ref.watch(recipientsProvider);
    // La persona elegida en el filtro; si ya no existe (se archivó o se
    // borró), se ven todas.
    final filter = ref.watch(boardPersonFilterProvider);
    final personId = people.any((p) => p.id == filter) ? filter : null;
    return BoardCoveredGuard(
      child: BoardPage(
        title: l10n.boardToday,
        subtitle: l10n.boardSubtitle(date, count.bought, count.total),
        actions: [
          // El filtro por persona sube a la fila del título, junto a «Añadir
          // regalo».
          if (people.length > 1)
            ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 200, maxWidth: 260),
              child: _PersonFilter(
                key: const ValueKey<String>('board-person-filter'),
                people: people,
                value: personId,
                onChanged: (id) =>
                    ref.read(boardPersonFilterProvider.notifier).choose(id),
              ),
            ),
          DesktopAddGiftButton(
            key: const ValueKey<String>('board-add-gift'),
            onPressed: () => openGiftEditor(context, chooseRecipient: true),
          ),
        ],
        body: BoardLanesView(
          personId: personId,
          onAdd: (lane) => openGiftEditor(
            context,
            chooseRecipient: true,
            status: lane.status,
          ),
        ),
        children: [
          const _BoardPending(),
          BoardOccasionStrip(
            occasions: shown,
            cover: true,
            onOpen: (o) {
              askNextEdition(ref, o);
              context.go('/occasions/${o.id}');
            },
            endAction: total > shown.length
                ? _SeeAllButton(
                    key: const ValueKey<String>('board-see-all'),
                    count: total,
                    onTap: () => context.go('/occasions'),
                  )
                : null,
          ),
          const SizedBox(height: 12),
        ],
      ),
    );
  }
}

/// «Ver todas (N)» al final de la tira de «Hoy»: un botón de texto, no otra
/// tarjeta, que lleva a Ocasiones.
class _SeeAllButton extends StatelessWidget {
  const _SeeAllButton({super.key, required this.count, required this.onTap});

  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return TextButton(
      onPressed: onTap,
      style: TextButton.styleFrom(
        minimumSize: const Size(44, 44),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        tapTargetSize: MaterialTapTargetSize.padded,
      ),
      child: Text(l10n.boardSeeAll(count), maxLines: 1),
    );
  }
}

/// El selector de persona de «Hoy»: «Todas las personas» o una de la lista.
class _PersonFilter extends StatelessWidget {
  const _PersonFilter({
    super.key,
    required this.people,
    required this.value,
    required this.onChanged,
  });

  final List<Recipient> people;

  /// La persona elegida, o `null` si se ven todas.
  final String? value;
  final ValueChanged<String?> onChanged;

  /// El valor de «Todas las personas» (el selector no admite `null`).
  static const String _all = '';

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    // Del alto de los botones de la cabecera (48), no de un campo de formulario
    // (52).
    return Theme(
      data: theme.copyWith(
        inputDecorationTheme: theme.inputDecorationTheme.copyWith(
          constraints: const BoxConstraints(
            minHeight: DesktopAddGiftButton.height,
          ),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 12,
          ),
        ),
      ),
      child: PickerField<String>(
        label: l10n.boardPersonFilter,
        value: value ?? _all,
        options: [
          PickerOption(value: _all, label: l10n.boardPersonFilterAll),
          for (final p in people)
            PickerOption(
              value: p.id,
              label: p.name,
              leading: PersonAvatar(
                name: p.name,
                colorIndex: p.colorIndex,
                size: 28,
              ),
            ),
        ],
        onChanged: (id) => onChanged(id == _all ? null : id),
      ),
    );
  }
}

/// Ocasiones en el tablero: la tira con todas las ocasiones y, debajo, el mismo
/// tablero filtrado por la elegida, con su fecha editable. Sin ninguna
/// ocasión, su estado vacío. Con [kBudgetRowId] abre el presupuesto
/// ([BoardBudgetScreen]), que tiene su entrada propia en la barra lateral.
class BoardOccasionsScreen extends ConsumerStatefulWidget {
  /// Crea la pantalla; sin [selected] se elige la próxima ocasión.
  const BoardOccasionsScreen({super.key, this.selected});

  /// La fila elegida: una ocasión o [kBudgetRowId].
  final String? selected;

  @override
  ConsumerState<BoardOccasionsScreen> createState() =>
      _BoardOccasionsScreenState();
}

class _BoardOccasionsScreenState extends ConsumerState<BoardOccasionsScreen>
    with SingleTickerProviderStateMixin {
  // Los carriles o la lista entran con un fundido al cambiar de año.
  late final ContentFade _yearFade;

  // El atajo del teclado apunta lo mismo que el botón.
  late final OccasionAddAction _addAction;

  @override
  void initState() {
    super.initState();
    _yearFade = ContentFade(this);
    _addAction = ref.read(occasionAddActionProvider);
    _serve(ref.read(occasionYearRequestProvider));
  }

  /// Enseña el año que pide [request]: el que cuenta la tarjeta tocada.
  void _serve(OccasionYearRequest? request) {
    if (request == null) return;
    _years[request.occasionId] = _asked[request.occasionId] = request.year;
    final requests = ref.read(occasionYearRequestProvider.notifier);
    // Un proveedor no se toca mientras se monta o se avisa.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => requests.served(request),
    );
  }

  @override
  void dispose() {
    _addAction.clear(this);
    _yearFade.dispose();
    super.dispose();
  }

  // El año que se mira de cada ocasión; sin él, el que toca ahora.
  final Map<String, int> _years = {};

  // El que pidió la tarjeta: sale aunque aún no tenga regalos.
  final Map<String, int> _asked = {};

  String? get selected => widget.selected;

  // El regalo que se acaba de apuntar desde una ocasión.
  String? _added;

  /// Apunta un regalo desde la celebración que se mira.
  Future<void> _addGift(EditionKey edition, {GiftStatus? status}) async {
    final saved = await openGiftEditor(
      context,
      occasionId: edition.occasionId,
      chooseRecipient: true,
      status: status,
    );
    if (saved != null && mounted) setState(() => _added = saved);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(occasionYearRequestProvider, (_, request) {
      if (request == null) return;
      final shown = _years[request.occasionId];
      if (shown != null && shown != request.year) _yearFade.run(context);
      setState(() => _serve(request));
    });
    if (selected == kBudgetRowId) {
      return const BoardBudgetScreen();
    }
    final l10n = AppLocalizations.of(context);
    final occasions = ref.watch(occasionsProvider);
    final people = ref.watch(familyFullViewProvider).recipientsById;
    final now = clock.now();
    final byId = {for (final o in occasions) o.id: o};
    final order = boardOccasionOrder(occasions, now, includePassed: true);
    final chosenId = byId.containsKey(selected)
        ? selected
        : (nextOccasionRowId(occasions, now) ?? order.firstOrNull?.id);
    // El id de la URL vale aunque la ocasión esté archivada (se llega desde el
    // presupuesto): solo se sustituye por la próxima si ya no existe.
    final occasion =
        ref
            .watch(familyFullViewProvider)
            .occasions
            .where((o) => o.id == selected)
            .firstOrNull ??
        byId[chosenId];
    void open(String id) {
      final tapped = byId[id];
      if (tapped != null) askNextEdition(ref, tapped);
      context.go('/occasions/$id');
    }

    Future<void> addOccasion() async {
      final result = await showOccasionSheet(context);
      if (result != null) {
        await ref
            .read(familyControllerProvider.notifier)
            .upsertOccasion(result);
      }
    }

    // La celebración que se mira: en los carriles va la de ahora; las demás,
    // en una lista.
    EditionKey? edition;
    var current = 0;
    var years = const <int>[];
    if (occasion != null) {
      current = currentEditionYear(occasion, now) ?? occasion.year ?? now.year;
      years = {
        current,
        ?_asked[occasion.id],
        ...ref.watch(occasionYearsProvider(occasion.id)),
      }.toList()..sort((a, b) => b.compareTo(a));
      final chosen = _years[occasion.id];
      var year = chosen != null && years.contains(chosen) ? chosen : current;
      // Apuntado desde una celebración ya pasada, el regalo es de la
      // siguiente: en cuanto llega, el tablero va al año en que ha quedado.
      final added = _added;
      if (added != null) {
        bool has(int y) => ref
            .watch(editionGiftsProvider((occasionId: occasion.id, year: y)))
            .any((g) => g.id == added);
        final found = has(year) ? year : years.where(has).firstOrNull;
        if (found != null) {
          _added = null;
          if (found != year) _years[occasion.id] = year = found;
        }
      }
      edition = (occasionId: occasion.id, year: year);
    }
    // Solo en la que viene y en la que acaba de pasar: en otro año quedaría
    // guardado en otro.
    final offersAdd =
        occasion != null &&
        (edition!.year == current ||
            nextDateOf(occasion, now)?.year == edition.year);
    if (occasion != null) {
      _addAction.show(
        this,
        occasion.id,
        offersAdd ? () => _addGift(edition!) : null,
      );
    } else {
      _addAction.clear(this);
    }

    // Lo que quedó sin entregar de años anteriores va aparte, como en el
    // móvil: en los carriles, solo la celebración que se mira.
    final earlier = occasion != null && edition!.year == current
        ? [
            for (final p in ref.watch(familyViewProvider).recipients)
              for (final g
                  in ref.watch(personListsProvider(p.id)).pendingBefore)
                if (g.occasionId == occasion.id) g,
          ]
        : const <Gift>[];

    final Widget body = occasion != null && edition!.year != current
        ? BoardEditionList(edition: edition)
        : occasion != null
        ? BoardLanesView(
            edition: edition,
            subtitle: BoardRowSubtitle.perOccasion,
            onAdd: (lane) => _addGift(edition!, status: lane.status),
          )
        // Sin ninguna ocasión: el estado vacío de siempre.
        : EmptyState(
            icon: AppIcons.occasions,
            title: l10n.emptyOccasionsTitle,
            message: l10n.emptyOccasionsMessage,
          );

    return BoardCoveredGuard(
      child: BoardPage(
        title: l10n.navOccasions,
        subtitle: l10n.boardOccasionsHint,
        actions: [
          HeaderIconButton(
            size: 48,
            icon: AppIcons.plus,
            label: l10n.occasionNew,
            onTap: addOccasion,
          ),
        ],
        body: FadeTransition(opacity: _yearFade.opacity, child: body),
        children: [
          const _BoardPending(),
          if (order.isNotEmpty)
            BoardOccasionStrip(
              occasions: order,
              selectedId: occasion?.id,
              onOpen: (o) => open(o.id),
            ),
          if (occasion == null)
            const SizedBox(height: 16)
          else
            _OccasionHeader(
              occasion: occasion,
              title: OccasionLabels(l10n, people).of(occasion),
              edition: edition!,
              years: years,
              past: edition.year < current,
              offersAdd: offersAdd,
              earlier: earlier,
              onYear: (year) {
                // La marca del teclado se queda en el año que se deja.
                ref.read(boardGiftCursorProvider).clear();
                _yearFade.run(context);
                setState(() {
                  _years[occasion.id] = year;
                  _added = null;
                });
              },
              onAdd: () => _addGift(edition!),
            ),
        ],
      ),
    );
  }
}

/// «Entregas pendientes», arriba del tablero y a la medida de una tarjeta. En
/// una ventana baja (un portátil) va en una franja: entera, dejaba los carriles
/// sin sitio.
class _BoardPending extends StatelessWidget {
  const _BoardPending();

  @override
  Widget build(BuildContext context) {
    final band = MediaQuery.sizeOf(context).height < 860;
    return Align(
      alignment: Alignment.centerLeft,
      child: SizedBox(
        width: band ? 600 : 480,
        child: PendingDeliveriesCard(
          padding: const EdgeInsets.only(bottom: 12),
          band: band,
        ),
      ),
    );
  }
}

/// El presupuesto de la casa en el tablero (la entrada «Presupuesto» de la
/// barra lateral): su cabecera y, debajo, la pantalla de siempre.
class BoardBudgetScreen extends ConsumerWidget {
  /// Crea la pantalla.
  const BoardBudgetScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    return BoardCoveredGuard(
      child: BoardPage(
        title: l10n.budgetTitle,
        subtitle: budgetSubtitleText(l10n, ref.watch(budgetProvider)),
        // El presupuesto es una pantalla entera con su propio
        // desplazamiento: llena el alto que queda, pegada a la izquierda y
        // sin cabecera propia (la del tablero hace de título).
        body: const BoardBudgetView(),
      ),
    );
  }
}

/// La cabecera de la ocasión elegida: su nombre, cuánto falta, cuántos
/// regalos hay comprados y cuánto suman, y a la derecha cambiar la fecha,
/// editarla y añadir un regalo.
class _OccasionHeader extends ConsumerWidget {
  const _OccasionHeader({
    required this.occasion,
    required this.title,
    required this.edition,
    required this.years,
    required this.past,
    required this.offersAdd,
    required this.earlier,
    required this.onYear,
    required this.onAdd,
  });

  final Occasion occasion;
  final String title;

  /// La celebración que se mira y las que se pueden mirar.
  final EditionKey edition;
  final List<int> years;
  final bool past;

  /// Si desde aquí se apunta un regalo.
  final bool offersAdd;

  /// Lo que quedó sin entregar de celebraciones anteriores.
  final List<Gift> earlier;
  final ValueChanged<int> onYear;
  final VoidCallback onAdd;

  Future<void> _editBudget(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context);
    final cents = ref.read(editionTotalsProvider(edition)).budgetCents;
    final service = ref.read(deliveryServiceProvider);
    final choice = await showBudgetSheet(
      context,
      occasion: occasion.copyWith(budgetCents: cents),
      nameOf: (_) => l10n.occasionOfYear(title, edition.year),
      budgetOf: (_) => cents,
    );
    if (choice == null) return;
    try {
      await service.setBudget(edition, choice.cents);
    } on Object {
      if (context.mounted) {
        showRegalosSnackBar(
          context,
          SnackBar(content: Text(l10n.deliveryFailed)),
        );
      }
    }
  }

  /// «Pendientes de 2025», o «Pendientes de antes» si son de varios años.
  String _earlierTitle(AppLocalizations l10n) {
    final years = {for (final g in earlier) editionOf(g, occasion)?.year};
    final only = years.length == 1 ? years.single : null;
    return only == null ? l10n.pendingBefore : l10n.pendingBeforeYear(only);
  }

  /// Si la fecha de la ocasión se puede cambiar a mano: la del Año Nuevo Chino
  /// se calcula y la de un cumpleaños sale de la persona.
  bool get _dateEditable =>
      occasion.kind != OccasionKind.chineseNewYear &&
      occasion.kind != OccasionKind.birthday;

  Future<void> _changeDate(
    BuildContext context,
    WidgetRef ref,
    FocusNode focus,
  ) async {
    final controller = ref.read(familyControllerProvider.notifier);
    final now = clock.now();
    final current =
        nextDateOf(occasion, now) ??
        DateTime(occasion.year ?? now.year, occasion.month, occasion.day);
    final first = DateTime(now.year - 1);
    final last = DateTime(now.year + 10, 12, 31);
    releaseTextFocus(to: focus);
    final picked = await showDatePicker(
      context: context,
      initialDate: current,
      firstDate: current.isBefore(first) ? current : first,
      lastDate: current.isAfter(last) ? current : last,
    );
    if (picked == null) {
      return;
    }
    await controller.upsertOccasion(
      Occasion(
        id: occasion.id,
        kind: occasion.kind,
        rawKind: occasion.rawKind,
        name: occasion.name,
        month: picked.month,
        day: picked.day,
        year: occasion.recurring ? occasion.year : picked.year,
        recurring: occasion.recurring,
        recipientId: occasion.recipientId,
        archived: occasion.archived,
        color: occasion.color,
        icon: occasion.icon,
        budgetCents: occasion.budgetCents,
      ),
      original: occasion,
    );
  }

  Future<void> _edit(BuildContext context, WidgetRef ref) async {
    final result = await showOccasionSheet(
      context,
      initial: occasion,
      initialName: title,
    );
    if (result != null) {
      await ref
          .read(familyControllerProvider.notifier)
          .upsertOccasion(result, original: occasion);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final gifts = ref.watch(editionGiftsProvider(edition));
    final count = countOf(gifts);
    final cents = centsOf(gifts);
    final delivered = gifts
        .where((g) => g.status == GiftStatus.delivered)
        .length;
    final totals = ref.watch(editionTotalsProvider(edition));
    final budget = totals.budgetCents;
    final canReview = ref
        .watch(deliveryReviewProvider)
        .any((s) => s.occasion.id == occasion.id);
    final now = clock.now();
    final days = daysUntil(occasion, now);
    final next = nextDateOf(occasion, now);
    final date = celebrationIn(occasion, edition.year);
    final parts = <String>[
      if (days == null)
        l10n.occasionPassed
      else if (next?.year == edition.year)
        l10n.occasionDaysLeft(days),
      DateFormat.MMMMd(l10n.localeName)
          .format(date ?? DateTime(2028, occasion.month, occasion.day)),
      if (count.total == 0)
        l10n.boardNoGiftsYet
      else
        boughtSummaryText(l10n, count),
      // Contra el límite va lo gastado por casa, no lo que suman todos los
      // regalos (ideas y lo que paga otra persona no cuentan).
      if (budget != null)
        '${l10n.budgetSpent} '
            '${formatCents(totals.spentCents, l10n.localeName)} '
            '${l10n.budgetOf} ${formatCents(budget, l10n.localeName)}'
      else if (cents > 0)
        formatCents(cents, l10n.localeName),
      ?inheritedBudgetText(
        l10n,
        occasion,
        edition.year == currentEditionYear(occasion, now) ? edition.year : null,
      ),
    ];
    // La guirnalda de la ficha bajo la cabecera, en la tinta de la ocasión
    // (Navidad y Tió, Reyes y cumpleaños), que se dibuja pieza a pieza al
    // abrirla; con los temas de ocasión apagados, no sale.
    final themed = ref.watch(
      appearanceProvider.select((a) => a.occasionThemes),
    );
    final occasionTheme = OccasionTheme.forOccasion(occasion);
    final look = t.occasionLook(occasionTheme);
    final motif = themed ? GarlandMotif.forTheme(look) : null;
    final heading = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Semantics(
              header: true,
              child: Text(
                edition.year == now.year
                    ? title
                    : l10n.occasionOfYear(title, edition.year),
                style: t.styles.screenTitle,
              ),
            ),
            EditionYearSelector(
              years: years,
              selected: edition.year,
              onChanged: onYear,
              padding: EdgeInsets.zero,
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(parts.join(' · '), style: t.styles.meta),
      ],
    );
    // Con sitio, el título a la izquierda y las acciones a la derecha; si no
    // caben a la vez, las acciones bajan.
    final header = Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 16,
      runSpacing: 10,
      children: [
        // Con Víspera, el dibujo de la fiesta delante del nombre.
        if (t.vispera)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              VisperaArtTile(look: themed ? look : null),
              const SizedBox(width: 12),
              Flexible(child: heading),
            ],
          )
        else
          heading,
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (canReview)
              FilledButton(
                key: const ValueKey<String>('board-review'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(44, DesktopAddGiftButton.height),
                ),
                onPressed: () =>
                    openDeliveryReview(context, occasionId: occasion.id),
                child: Text(l10n.deliveryReviewAction),
              ),
            if (earlier.isNotEmpty)
              OutlinedButton(
                key: const ValueKey<String>('board-earlier'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(44, DesktopAddGiftButton.height),
                ),
                onPressed: () => openEarlierSheet(
                  context,
                  occasion.id,
                  title: _earlierTitle(l10n),
                ),
                child: Text('${_earlierTitle(l10n)} (${earlier.length})'),
              ),
            if (delivered > 0)
              OutlinedButton(
                key: const ValueKey<String>('board-delivered'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(44, DesktopAddGiftButton.height),
                ),
                onPressed: () => openDeliveredSheet(context, edition),
                child: Text(l10n.deliveredFold(delivered)),
              ),
            OutlinedButton(
              key: const ValueKey<String>('board-budget'),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(44, DesktopAddGiftButton.height),
              ),
              onPressed: () => _editBudget(context, ref),
              child: Text(
                budget == null ? l10n.budgetSetAction : l10n.budgetEditAction,
              ),
            ),
            if (_dateEditable && !past)
              _ChangeDateButton(
                label: l10n.boardChangeDate,
                onPressed: (focus) => _changeDate(context, ref, focus),
              ),
            HeaderIconButton(
              size: 48,
              icon: AppIcons.edit,
              label: l10n.occasionEdit,
              onTap: () => _edit(context, ref),
            ),
            if (offersAdd)
              DesktopAddGiftButton(
                key: const ValueKey<String>('board-occasion-add-gift'),
                onPressed: onAdd,
              ),
          ],
        ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          if (motif != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: DrawnGarland(
                key: ValueKey<String>('board-garland-${occasion.id}'),
                motif: motif,
                tokens: RegalosTokens.resolve(
                  accent: t.accent,
                  brightness: t.brightness,
                  occasion: occasionTheme,
                  occasionColors: t.occasionColors,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// «Cambiar fecha»: con su propio foco, que se libera con él, para que al
/// cerrar el calendario el foco vuelva al botón y Tab siga hacia «Editar».
class _ChangeDateButton extends StatefulWidget {
  const _ChangeDateButton({required this.label, required this.onPressed});

  final String label;
  final void Function(FocusNode focus) onPressed;

  @override
  State<_ChangeDateButton> createState() => _ChangeDateButtonState();
}

class _ChangeDateButtonState extends State<_ChangeDateButton> {
  final FocusNode _focus = FocusNode(debugLabel: 'BoardChangeDate');

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => OutlinedButton(
    key: const ValueKey<String>('board-change-date'),
    focusNode: _focus,
    // Del alto de «Añadir regalo» y de los botones de icono.
    style: OutlinedButton.styleFrom(
      minimumSize: const Size(44, DesktopAddGiftButton.height),
    ),
    onPressed: () => widget.onPressed(_focus),
    child: Text(widget.label),
  );
}

/// La lista de una persona dentro del tablero: la de siempre, con el diseño
/// del panel de detalle (sin flecha de volver y con «Añadir regalo» en la
/// cabecera), que entra con un desplazamiento de 8 px y un fundido. Al llegar
/// desde la barra lateral, su avatar vuela hasta la cabecera.
class BoardPersonPage extends StatelessWidget {
  /// Crea la pantalla.
  const BoardPersonPage({
    super.key,
    required this.personId,
    this.fromFamily = false,
    this.initialFilter = const GiftFilter(),
  });

  /// La persona.
  final String personId;

  /// Si se llegó desde Reparto: la flecha de volver sigue.
  final bool fromFamily;

  /// Los filtros con que se abre.
  final GiftFilter initialFilter;

  @override
  Widget build(BuildContext context) {
    // La tabla llena el ancho, desde el mismo margen izquierdo que el título de
    // Hoy y de Ocasiones (la cabecera de la lista lleva 16 de relleno propio).
    // Con el editor superpuesto, el margen derecho reserva el sitio del editor
    // (la tabla pierde columnas en vez de quedar debajo).
    final margin = BoardScope.marginOf(context);
    final inset = BoardScope.overlayInsetOf(context);
    return Padding(
      padding: EdgeInsets.only(
        left: margin - 16,
        right: math.max(margin - 16, inset),
      ),
      child: PaneScope(
        role: PaneRole.detail,
        child: BoardEntrance(
          key: ValueKey<String>('board-person-$personId'),
          child: PersonListScreen(
            recipientId: personId,
            fromFamily: fromFamily,
            initialFilter: initialFilter,
            boardTable: true,
          ),
        ),
      ),
    );
  }
}

/// La entrada de una pantalla del tablero: un fundido y un desplazamiento de
/// 8 px en horizontal (eje compartido), en 220 ms. Con «Reducir movimiento»,
/// solo el fundido de 150 ms.
class BoardEntrance extends StatelessWidget {
  /// Crea la entrada.
  const BoardEntrance({super.key, required this.child});

  /// La pantalla.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final reduce = RegalosMotion.of(context).reduce;
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: reduce ? RegalosMotion.fade : const Duration(milliseconds: 220),
      curve: reduce ? Curves.linear : Curves.easeOutCubic,
      child: child,
      builder: (context, value, child) => Opacity(
        opacity: value,
        child: Transform.translate(
          offset: Offset(reduce ? 0 : 8 * (1 - value), 0),
          child: child,
        ),
      ),
    );
  }
}
