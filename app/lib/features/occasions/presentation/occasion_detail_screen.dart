import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/format/dates.dart';
import '../../../core/platform/gifts_secure_scope.dart';
import '../../../core/layout/content_gutter.dart';
import '../../../core/layout/content_width.dart';
import '../../../core/motion/animated_rows.dart';
import '../../../core/motion/animated_status_glyph.dart';
import '../../../core/motion/delivered_sweep.dart';
import '../../../core/motion/flat_fade.dart';
import '../../../core/motion/highlight_flash.dart';
import '../../../core/motion/rolling_number.dart';
import '../../../core/layout/pane_scope.dart';
import '../../../core/layout/two_pane.dart';
import '../../../core/motion/stagger.dart';
import '../../../core/sync/model.dart';
import '../../../core/sync/wish_plan.dart' show WishPlanState;
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/gift_status.dart' as visual;
import '../../../core/theme/occasion_theme.dart';
import '../../../core/theme/regalos_shape.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/budget_meter.dart';
import '../../../core/widgets/count_text.dart';
import '../../../core/widgets/countdown_card.dart';
import '../../../core/widgets/desktop_add_gift_button.dart';
import '../../../core/widgets/gift_status_l10n.dart';
import '../../../core/widgets/gift_status_map.dart';
import '../../../core/widgets/person_avatar.dart';
import '../../../core/widgets/regalos_snack_bar.dart';
import '../../../core/widgets/screen_header.dart';
import '../../../core/widgets/section_header.dart';
import '../../../core/widgets/status_checkbox.dart';
import '../../../core/widgets/tag_label.dart';
import '../../../core/widgets/wish_row.dart'
    show kWishStarSize, kWishStarStroke;
import '../../../core/widgets/tabler_icons.dart';
import 'occasion_expand_route.dart';
import 'occasion_garland.dart';
import '../../../core/widgets/stroke_icon.dart';
import '../../../core/layout/window_class.dart';
import '../../../l10n/app_localizations.dart';
import '../../groups/presentation/group_flows.dart';
import 'budget_parts.dart';
import '../../deliveries/presentation/content_fade.dart';
import '../../deliveries/presentation/delivery_review_sheet.dart';
import '../../deliveries/presentation/delivery_actions.dart';
import '../../deliveries/presentation/delivery_widgets.dart';
import '../../deliveries/presentation/edition_widgets.dart';
import '../../deliveries/presentation/fold_section.dart';
import '../../deliveries/presentation/gift_line.dart';
import '../../family/application/deliveries.dart';
import '../../family/application/family_controller.dart';
import '../../family/application/family_providers.dart';
import '../../family/application/gift_logic.dart';
import '../../family/application/gifts_notice.dart';
import '../../family/application/hidden_gifts.dart';
import '../../family/application/remote_change.dart';
import '../../family/domain/next_occasion.dart';
import '../../family/presentation/family_texts.dart';
import '../../family/presentation/gifts_pending.dart';
import '../../family/presentation/occasion_sheet.dart';
import '../../family/presentation/secret_blocks.dart';
import '../../gifts/application/delivered_arm.dart';
import '../../gifts/application/pending_gift_status.dart';
import '../../gifts/presentation/gift_actions.dart';
import '../../gifts/presentation/gift_editor_screen.dart';
import '../../gifts/presentation/wish_editor.dart';
import '../../gifts/presentation/wish_plan_note.dart';
import 'budget_sheet.dart';
import '../../settings/presentation/occasion_scope.dart';
import '../application/occasion_add_action.dart';
import '../application/occasion_year_request.dart';

/// El tema de una ocasión: el de su tipo (Papá Noel, Tió, Reyes, cumpleaños,
/// Año Nuevo Chino, boda...) o, en una ocasión «Otra», el de su color y su
/// icono.
OccasionTheme occasionThemeFor(Occasion occasion) =>
    OccasionTheme.forOccasion(occasion);

/// Si la ocasión es una de las tres entregas de Navidad, entre las que se
/// reparten los regalos.
bool isChristmasKind(Occasion o) =>
    o.kind == OccasionKind.tio ||
    o.kind == OccasionKind.santa ||
    o.kind == OccasionKind.kings;

/// La vista de una ocasión: cuenta atrás, qué recibe cada persona, lo que
/// falta por envolver y por llegar, y lo pendiente de comprar por tienda.
class OccasionDetailScreen extends ConsumerWidget {
  const OccasionDetailScreen({
    super.key,
    required this.occasionId,
    this.fromPeople = false,
  });

  final String occasionId;

  /// Abierta desde la cuenta atrás de Personas (con `push`): el atrás vuelve
  /// allí y su etiqueta lo dice.
  final bool fromPeople;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final occasion = ref
        .watch(familyFullViewProvider)
        .occasionsById[occasionId];
    final body = _Body(occasionId: occasionId, fromPeople: fromPeople);
    // Enseña los regalos de la ocasión: sin capturas en la versión de tienda.
    return GiftsSecureScope(
      child: occasion == null
          ? body
          : OccasionScope(occasion: occasionThemeFor(occasion), child: body),
    );
  }
}

class _Body extends ConsumerStatefulWidget {
  const _Body({required this.occasionId, required this.fromPeople});

  final String occasionId;
  final bool fromPeople;

  @override
  ConsumerState<_Body> createState() => _BodyState();
}

class _BodyState extends ConsumerState<_Body>
    with SingleTickerProviderStateMixin {
  String get occasionId => widget.occasionId;
  bool get fromPeople => widget.fromPeople;

  // Cuál iluminar al guardar un regalo desde esta pantalla.
  final HighlightSignal _highlight = HighlightSignal();

  // Para saber si lo que cambia en las filas llegó de otro móvil.
  int _seenRemote = 0;

  // La celebración que se mira; `null`, la que toca ahora.
  int? _year;

  // La que pidió la tarjeta por la que se llegó: su año sale aunque aún no
  // tenga regalos.
  int? _asked;

  // El regalo que se acaba de apuntar desde aquí.
  String? _added;

  // Lo que va bajo los años entra con un fundido al cambiar de año.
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

  /// Enseña el año que pide [request], si es para esta ocasión.
  bool _serve(OccasionYearRequest? request) {
    if (request == null || request.occasionId != occasionId) return false;
    _year = _asked = request.year;
    final requests = ref.read(occasionYearRequestProvider.notifier);
    // Un proveedor no se toca mientras se monta o se avisa.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => requests.served(request),
    );
    return true;
  }

  @override
  void dispose() {
    _addAction.clear(this);
    _highlight.dispose();
    _yearFade.dispose();
    super.dispose();
  }

  // La página, por debajo del hueco de los avisos: lo que se abre desde aquí
  // lo lee de este contexto, no del de la pantalla.
  final GlobalKey _page = GlobalKey();

  BuildContext get _below => _page.currentContext ?? context;

  /// Abre el editor y, al volver, ilumina la fila guardada.
  Future<void> _openEditor({Gift? gift, String? recipientId}) async {
    final saved = await openGiftEditor(
      _below,
      gift: gift,
      occasionId: occasionId,
      recipientId: recipientId,
    );
    if (saved != null && mounted) {
      if (gift == null) setState(() => _added = saved);
      _highlight.highlight(saved);
    }
  }

  void _back(BuildContext context) {
    // Abierto creciendo desde la tarjeta del carrusel: es una ruta del
    // `Navigator` raíz, no de go_router.
    if (OccasionExpandScope.peek(context) != null) {
      Navigator.of(context).pop();
      return;
    }
    context.canPop() ? context.pop() : context.go('/occasions');
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final full = ref.watch(familyFullViewProvider);
    // Lo que cambia y llegó de otro móvil entra en silencio.
    final remote = ref.watch(remoteChangeProvider);
    final fromRemote = remote != _seenRemote;
    _seenRemote = remote;
    final view = ref.watch(familyViewProvider);
    final occasion = full.occasionsById[occasionId];
    ref.listen(occasionYearRequestProvider, (_, request) {
      if (request?.occasionId != occasionId) return;
      if (request!.year != _year) _yearFade.run(context);
      setState(() => _serve(request));
    });
    // En tablet va en una columna de 640 centrada en el panel (o en la
    // ventana, si el detalle creció desde la cuenta atrás de Personas): el
    // margen es relleno de la lista (`ContentListView`). En el panel de
    // detalle de dos paneles, 720 u 880. En el móvil el margen es cero.
    final columnWidth = detailColumnWidth(context);
    // Con dos paneles el detalle es de escritorio: «Añadir regalo» va en la
    // cabecera (sin «+» flotante) y las casillas de resumen, en una fila.
    final panes = PaneScope.roleOf(context) == PaneRole.detail;
    // Con los regalos ocultos, uno nuevo lo estaría también: no se ofrece.
    final noAdding = ref.watch(giftsHiddenByRemovalProvider);
    // Ni mientras no se sabe si lo están.
    final noButton = ref.watch(giftAddingBlockedProvider);
    // Mientras falte algo por leer, ni «sin regalos», ni ceros, ni «no hay
    // compras pendientes».
    final reading = ref.watch(giftsNoticeProvider);
    if (occasion == null) {
      _addAction.clear(this);
      return Scaffold(
        body: SafeArea(
          child: ContentWidth(
            maxWidth: columnWidth,
            child: WithGroupName(
              child: ScreenHeader(
                title: l10n.navOccasions,
                onBack: () => _back(context),
                backLabel: l10n.backTo(
                  fromPeople ? l10n.navPeople : l10n.navOccasions,
                ),
              ),
            ),
          ),
        ),
      );
    }
    final now = clock.now();
    final locale = l10n.localeName;
    final days = daysUntil(occasion, now);
    final people = view.recipients;
    final peopleById = view.recipientsById;
    final givers = view.giversById;
    // Cada celebración tiene sus regalos: la de ahora (la última durante un
    // mes, después la siguiente) y las que se quieran mirar.
    final current =
        currentEditionYear(occasion, now) ?? occasion.year ?? now.year;
    final years = {
      current,
      ?_asked,
      ...ref.watch(occasionYearsProvider(occasion.id)),
    }.toList()..sort((a, b) => b.compareTo(a));
    var year = years.contains(_year) ? _year! : current;
    // Apuntado desde una celebración ya pasada, el regalo es de la
    // siguiente: en cuanto llega, la página va al año en que ha quedado.
    final added = _added;
    if (added != null) {
      bool has(int y) => ref
          .watch(editionGiftsProvider((occasionId: occasionId, year: y)))
          .any((g) => g.id == added);
      final found = has(year) ? year : years.where(has).firstOrNull;
      if (found != null) {
        _added = null;
        if (found != year) _year = year = found;
      }
    }
    final EditionKey edition = (occasionId: occasion.id, year: year);
    final arrived = editionHasArrived(edition, occasion, now);
    final isNext = nextDateOf(occasion, now)?.year == year;
    // Un regalo nuevo es para la celebración que viene: solo se ofrece en ella
    // y en la que acaba de pasar (desde ahí se salta a la que viene). En una
    // de otro año quedaría guardado en otra.
    final offersAdd = year == current || isNext;
    final editionGifts = [
      for (final g in ref.watch(editionGiftsProvider(edition)))
        if (peopleById.containsKey(g.recipientId)) g,
    ];
    final mine = [
      for (final g in editionGifts)
        if (g.status != GiftStatus.delivered) g,
    ];
    // Con entregados hay un plegado al final: se le deja sitio sobre el aviso.
    final hasDelivered = mine.length < editionGifts.length;
    final done = [
      for (final g in editionGifts)
        if (g.status == GiftStatus.delivered) g,
    ];
    // Lo que quedó sin entregar de celebraciones anteriores, a la vista en la
    // de ahora.
    final pendingBefore = year != current
        ? const <Gift>[]
        : [
            for (final p in people)
              for (final g
                  in ref.watch(personListsProvider(p.id)).pendingBefore)
                if (g.occasionId == occasion.id) g,
          ];
    // Quien lo ha cogido de un deseo, por regalo (la lista de la persona dice
    // lo mismo).
    final reader = ref.watch(wishReaderProvider);
    final fullPeople = full.allRecipientsById;
    final planNotes = <String, _PlanNote>{};
    for (final p in people) {
      final rows = ref.watch(wishPlanRowByPlanProvider(p.id));
      for (final g in mine) {
        final row = rows[g.id];
        if (g.recipientId != p.id || row == null) continue;
        final note = wishPlanNoteText(l10n, row, g.id, fullPeople, reader);
        if (note != null) {
          planNotes[g.id] = _PlanNote(
            note,
            row.state == WishPlanState.conflictingClaims,
          );
        }
      }
    }
    final birthdayPerson = occasion.kind == OccasionKind.birthday
        ? peopleById[occasion.recipientId]
        : null;
    _addAction.show(
      this,
      occasion.id,
      noButton || !offersAdd
          ? null
          : () => _openEditor(recipientId: birthdayPerson?.id),
    );

    // Las tres entregas de Navidad, por orden del calendario de la fiesta.
    final group = isChristmasKind(occasion)
        ? ([
            for (final o in view.occasions)
              if (isChristmasKind(o) && !o.archived) o,
          ]..sort(
            (a, b) => ((a.month == 1 ? 13 : a.month) * 100 + a.day).compareTo(
              (b.month == 1 ? 13 : b.month) * 100 + b.day,
            ),
          ))
        : <Occasion>[];

    // El reparto entre las entregas de esta misma Navidad: Reyes cae en el año
    // siguiente al del Tió y Papá Noel.
    final season = occasion.month == 1 ? year - 1 : year;
    final groupGifts = [
      for (final o in group)
        ...ref.watch(
          editionGiftsProvider((
            occasionId: o.id,
            year: o.month == 1 ? season + 1 : season,
          )),
        ),
    ];

    final toWrap = mine.where(needsWrapping).length;
    final toArrive = mine.where((g) => g.status == GiftStatus.bought).length;
    final decided = mine.where((g) => g.status == GiftStatus.decided).toList();
    final ideas = mine.where((g) => g.status == GiftStatus.idea).toList();
    // Quien tiene regalos en secreto que este móvil no ve no sale con cifras:
    // lleva el bloque fijo, en esta y en cualquier ocasión.
    final locked = ref.watch(lockedPeopleProvider);
    final lockedPeople = lockedPeopleFor(occasion, people, locked);
    // Los deseos de la ocasión (ADR 0010): los ve cualquiera, también la
    // persona; el que alguien ha cogido sale como su plan (un regalo).
    final wishesOf = <String, List<WishEntry>>{
      for (final p in people)
        p.id: [
          for (final e in ref.watch(wishEntriesProvider(p.id)))
            if (!arrived &&
                e.wish.occasionId == occasion.id &&
                (e.actions.isOwner || e.actions.plans.isEmpty))
              e,
        ],
    };
    final hasWishes = wishesOf.values.any((l) => l.isNotEmpty);
    // Con dos paneles, una ocasión sin regalos no enseña ceros ni secciones
    // vacías: un bloque arriba, a la izquierda, con lo que hacer. Si hay
    // personas en secreto, la ocasión no está vacía a la vista: lleva sus
    // bloques.
    // Con los regalos ocultos tampoco: se dice una vez y ya está; solo se
    // quedan los deseos, si los hay.
    final bare =
        mine.isEmpty &&
        done.isEmpty &&
        pendingBefore.isEmpty &&
        !hasWishes &&
        (lockedPeople.isEmpty || noAdding);

    // Pendiente de comprar, agrupado por tienda (sin tienda, al final).
    final byStore = <String, List<Gift>>{};
    for (final g in decided) {
      byStore.putIfAbsent(g.store?.trim() ?? '', () => <Gift>[]).add(g);
    }
    final stores = byStore.keys.toList()
      ..sort((a, b) {
        if (a.isEmpty != b.isEmpty) {
          return a.isEmpty ? 1 : -1;
        }
        return a.toLowerCase().compareTo(b.toLowerCase());
      });

    // La fecha es la de la celebración que se mira (la del Año Nuevo Chino
    // cambia cada año, y la que acaba de pasar no es la que viene).
    final celebrated = celebrationIn(occasion, year);
    final dayMonth = celebrated == null
        ? occasionDayMonth(occasion, now)
        : (month: celebrated.month, day: celebrated.day);
    // De otro año, con el año.
    final dateText = year == now.year || celebrated == null
        ? longDayMonth(dayMonth.month, dayMonth.day, locale)
        : fullDate(celebrated, locale);
    final subtitle = birthdayPerson == null
        ? dateText
        : [
            dateText,
            [
              birthdayPerson.name,
              // Los que cumple en esa celebración, no los de hoy.
              ?ageText(l10n, birthdayPerson, celebrated ?? now),
            ].join(', '),
          ].join(' · ');

    final editButton = Semantics(
      button: true,
      label: l10n.occasionEdit,
      excludeSemantics: true,
      onTap: () => _edit(context, occasion),
      child: Tooltip(
        message: l10n.occasionEdit,
        excludeFromSemantics: true,
        child: SizedBox.square(
          dimension: 44,
          child: InkResponse(
            onTap: () => _edit(context, occasion),
            child: Center(
              child: StrokeIcon(AppIcons.edit, size: 22, color: t.text),
            ),
          ),
        ),
      ),
    );

    // Personas con regalos en la ocasión (y, en un cumpleaños, la propia).
    final shownPeople = [
      for (final p in people)
        if ((!locked.contains(p.id) &&
                (mine.any((g) => g.recipientId == p.id) ||
                    birthdayPerson?.id == p.id)) ||
            wishesOf[p.id]!.isNotEmpty)
          p,
    ];

    // Los bloques entran de arriba abajo una sola vez por visita (§1.6). Si el
    // detalle crece desde la tarjeta del carrusel (momento K), la cabecera
    // (flecha, títulos, guirnalda y cuenta atrás) no se escalona: la pone el
    // vuelo, y las filas empiezan al 30 % de la ruta, a 24 ms entre bloques.
    final expand = OccasionExpandScope.maybeOf(context);
    final grows = expand != null && !expand.route.reduce;
    var order = 0;
    Widget block(Widget child) => _entrance(order++, child);
    Widget head(Widget child) => grows ? child : block(child);
    // Las filas crean su contenido al construirse (solo las que se ven); su
    // orden de entrada se calcula antes.
    AnimatedRowItem item(
      String id,
      Widget Function(int index) build, {
      Set<String>? holds,
    }) {
      final index = order++;
      return AnimatedRowItem.builder(
        id: id,
        holds: holds,
        builder: (_) => build(index),
      );
    }

    Widget giftFx(Gift g, Widget row) => _GiftFx(
      gift: g,
      person: peopleById[g.recipientId],
      highlight: _highlight,
      // La copia del bloque de la persona es la que lleva la lista hasta la
      // fila y da luz al entregar.
      reveal: false,
      sweep: false,
      child: row,
    );
    // Quién lo compra: quien cogió el deseo o, si no es «Nosotros», quien
    // regala.
    _PlanNote? buyer(Gift g) {
      final note = planNotes[g.id];
      if (note != null) return note;
      final giver = view.resolveGiver(g.giverId);
      return giver == null || isDefaultUsGiver(giver)
          ? null
          : _PlanNote(l10n.occasionBuyer(giverNameFor(l10n, giver)), false);
    }

    Widget buyRow(Gift g) => _BuyRow(
      gift: g,
      person: peopleById[g.recipientId]?.name ?? '',
      buyer: buyer(g),
      onOpen: () => _openEditor(gift: g),
    );
    Widget ideaRow(Gift g) => _IdeaRow(
      gift: g,
      person: peopleById[g.recipientId]?.name ?? '',
      giver: givers[g.giverId],
      onOpen: () => _openEditor(gift: g),
    );
    // Las filas que salen de «Por comprar» y de «Ideas» enseñan antes su
    // casilla ya barrida.
    WidgetBuilder leavingRow(Gift g, Widget row) =>
        (_) => _entrance(0, giftFx(g, row));

    Widget scaffold({required bool flying}) {
      // Se llama una vez por fotograma de estado (`flying` cambia al acabar el
      // viaje): los bloques conservan su orden.
      order = 0;
      // Lo de arriba de las personas, lo de en medio y las filas, en orden.
      final top = <Widget>[];
      final middle = <Widget>[];
      final peopleRows = <AnimatedRowItem>[];
      final buyRows = <AnimatedRowItem>[];
      final ideaRows = <AnimatedRowItem>[];
      final buyExits = <String, WidgetBuilder>{};
      final ideaExits = <String, WidgetBuilder>{};
      // Lo de una celebración que ya ha llegado: por llegar, por entregar y lo
      // que quedó de antes.
      final arriveRows = <AnimatedRowItem>[];
      final giveRows = <AnimatedRowItem>[];
      final oldRows = <AnimatedRowItem>[];
      final bottom = <Widget>[];
      String nameOf(Gift g) => peopleById[g.recipientId]?.name ?? '';
      Widget line(Gift g) => GiftLine(
        gift: g,
        person: nameOf(g),
        onOpen: () => _openEditor(gift: g),
      );
      AnimatedRowItem lineItem(Gift g) =>
          AnimatedRowItem(id: g.id, child: giftFx(g, line(g)));
      Widget sectionTitle(String text, int count) => SectionHeader(
        title: text,
        trailing: l10n.giftCount(count),
        bordered: false,
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
      );
      void sectionOf(
        List<AnimatedRowItem> rows,
        String id,
        String title,
        List<Gift> gifts,
      ) {
        if (gifts.isEmpty) return;
        rows
          ..add(
            AnimatedRowItem(id: id, child: sectionTitle(title, gifts.length)),
          )
          ..addAll(gifts.map(lineItem));
      }

      top.add(
        OccasionExpandReveal(
          child: WithGroupName(
            child: ScreenHeader(
              eyebrow: l10n.navOccasions,
              title: occasionTitle(
                l10n,
                occasion,
                personName: birthdayPerson?.name,
              ),
              subtitle: subtitle,
              onBack: () => _back(context),
              // Abierto creciendo desde la cuenta atrás de Personas es
              // una pantalla encima, aunque ocupe el panel de detalle:
              // la flecha es la salida.
              keepBackInPane: expand != null,
              backLabel: l10n.backTo(
                fromPeople ? l10n.navPeople : l10n.navOccasions,
              ),
              actions: [
                if (panes && !noButton && offersAdd)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: DesktopAddGiftButton(
                      key: const ValueKey<String>('add-gift-header'),
                      // Como en la ficha de una persona: con la letra de
                      // accesibilidad en una tablet, solo el «+».
                      compact:
                          MediaQuery.textScalerOf(context).scale(16) > 32 &&
                          MediaQuery.sizeOf(context).width <
                              RegalosBreakpoints.desktop,
                      onPressed: () =>
                          _openEditor(recipientId: birthdayPerson?.id),
                    ),
                  ),
                editButton,
                if (ref
                    .watch(deliveryReviewProvider)
                    .any((s) => s.occasion.id == occasion.id))
                  _OccasionMenu(
                    onReview: () =>
                        openDeliveryReview(_below, occasionId: occasion.id),
                  ),
              ],
            ),
          ),
        ),
      );
      top.addAll([
        if (GarlandMotif.forTheme(t.occasion) case final motif?)
          head(
            OccasionExpandReveal(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: DrawnGarland(motif: motif, tokens: t),
              ),
            ),
          )
        else if (t.ornament != null)
          head(OccasionExpandReveal(child: _Ornament(tokens: t))),
        if (years.length > 1)
          head(
            EditionYearSelector(
              years: years,
              selected: year,
              onChanged: (value) {
                _yearFade.run(context);
                setState(() {
                  _year = value;
                  _added = null;
                });
              },
            ),
          ),
      ]);
      // Hasta aquí (la cabecera y los años) no cambia con el año.
      final kept = top.length;
      top.addAll([
        if (days == null || isNext)
          head(
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: days == null
                  ? Text(l10n.occasionPassed, style: t.styles.body)
                  : CountdownCard(
                      days: days,
                      title: countdownTitleFor(
                        l10n,
                        occasion,
                        days,
                        peopleById,
                      ),
                      date: l10n.todayShort(now),
                      size: occasion.kind == OccasionKind.birthday
                          ? CountdownSize.large
                          : CountdownSize.medium,
                      flight: expand?.flight,
                    ),
            ),
          ),
        if (bare || noAdding)
          block(
            _NoGiftsBlock(
              // En el móvil ya está el «+» flotante.
              onAdd: panes && !noButton && offersAdd
                  ? () => _openEditor(recipientId: birthdayPerson?.id)
                  : null,
            ),
          )
        else if (!arrived)
          block(
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              // Sin poder leer, en vez de las casillas va qué pasa; mientras
              // tanto guardan su sitio, sin cifras, y ahí se dice.
              child: reading == GiftsNotice.unavailable
                  ? const GiftsUnavailableNote(padding: EdgeInsets.zero)
                  : Stack(
                      alignment: AlignmentDirectional.centerStart,
                      children: [
                        GiftFigure(
                          hidden: reading.pending,
                          child: panes
                              ? _SummaryTiles(
                                  ideas: ideas.length,
                                  decided: decided.length,
                                  toArrive: toArrive,
                                  toWrap: toWrap,
                                )
                              // Las dos casillas en una fila, de 300 como mucho
                              // cada una: en una columna ancha no se estiran.
                              : Row(
                                  children: [
                                    Flexible(
                                      child: ConstrainedBox(
                                        constraints: const BoxConstraints(
                                          maxWidth: 300,
                                        ),
                                        child: _StatCard(
                                          glyph: visual.GiftStatus.wrapped,
                                          count: toWrap,
                                          label: l10n.occasionToWrap,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Flexible(
                                      child: ConstrainedBox(
                                        constraints: const BoxConstraints(
                                          maxWidth: 300,
                                        ),
                                        child: _StatCard(
                                          glyph: visual.GiftStatus.bought,
                                          count: toArrive,
                                          label: l10n.occasionToArrive,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                        ),
                        if (reading.pending) const GiftsPending.inline(),
                      ],
                    ),
            ),
          ),
        if (!noAdding && !reading.pending)
          block(
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: EditionBudgetCard(
                note: inheritedBudgetText(
                  l10n,
                  occasion,
                  edition.year == currentEditionYear(occasion, clock.now())
                      ? edition.year
                      : null,
                ),
                totals: ref.watch(editionTotalsProvider(edition)),
                onEdit: () => _editBudget(
                  occasion,
                  edition,
                  ref.read(editionTotalsProvider(edition)).budgetCents,
                ),
              ),
            ),
          ),
      ]);
      if (arrived && !bare && !noAdding) {
        sectionOf(
          arriveRows,
          'arrive-header',
          l10n.sectionToArrive,
          mine.where((g) => g.status == GiftStatus.bought).toList(),
        );
        sectionOf(
          giveRows,
          'give-header',
          l10n.sectionToGive,
          mine.where((g) => g.status.index > GiftStatus.bought.index).toList(),
        );
        if (ref
            .watch(deliveryReviewProvider)
            .any((s) => s.occasion.id == occasion.id)) {
          top.add(
            block(
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: FilledButton(
                  key: const ValueKey<String>('occasion-review'),
                  onPressed: () =>
                      openDeliveryReview(_below, occasionId: occasion.id),
                  child: Text(
                    l10n.deliveryReviewAction,
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            ),
          );
        }
      }
      if (pendingBefore.isNotEmpty && !noAdding) {
        final from = {
          for (final g in pendingBefore) editionOf(g, occasion)?.year,
        };
        sectionOf(
          oldRows,
          'old-header',
          from.length == 1 && from.single != null
              ? l10n.pendingBeforeYear(from.single!)
              : l10n.pendingBefore,
          pendingBefore,
        );
      }
      if (!noAdding) {
        final notBought = arrived
            ? mine.where((g) => !g.status.isBoughtOrLater).toList()
            : const <Gift>[];
        if (notBought.isNotEmpty) {
          bottom.add(
            FoldSection(
              key: const ValueKey<String>('fold-not-bought'),
              label: l10n.sectionNotBought(notBought.length),
              quiet: fromRemote,
              rows: [for (final g in notBought) lineItem(g)],
            ),
          );
        }
        // Siempre montada: así, al entregar el primero, también se ilumina.
        if (done.isNotEmpty || mine.isNotEmpty) {
          bottom.add(
            Offstage(
              offstage: done.isEmpty,
              child: FoldSection(
                key: const ValueKey<String>('fold-delivered'),
                label: l10n.deliveredFold(done.length),
                quiet: fromRemote,
                rows: [for (final g in done) lineItem(g)],
              ),
            ),
          );
        }
        if (arrived) {
          bottom.add(ReceivedByPerson(people: people, gifts: editionGifts));
        }
      }
      if (!bare && !arrived) {
        top.addAll([
          block(
            SectionHeader(
              title: l10n.occasionPeopleSection,
              trailing: null,
              bordered: false,
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
            ),
          ),
          if (group.length > 1)
            block(
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: Wrap(
                  spacing: 16,
                  runSpacing: 4,
                  children: [
                    for (var i = 0; i < group.length; i++)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 10,
                            height: 10,
                            decoration: BoxDecoration(
                              color: _segmentColor(t, i, group.length),
                              borderRadius: BorderRadius.circular(3),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            occasionTitle(l10n, group[i]),
                            style: t.styles.caption,
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
          // Mientras falte algo por leer, lo dicen las casillas de arriba.
          if (shownPeople.isEmpty && lockedPeople.isEmpty && !reading.pending)
            block(
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: Text(
                  ref.watch(giftsHiddenByRemovalProvider)
                      ? '${l10n.giftsHiddenTitle}. ${l10n.giftsHiddenBody}'
                      : l10n.occasionNoGifts,
                  style: t.styles.meta,
                ),
              ),
            ),
        ]);
        for (final p in shownPeople) {
          final gifts = [
            for (final g in mine)
              if (g.recipientId == p.id) g,
          ];
          final wishes = wishesOf[p.id]!;
          peopleRows.add(
            item(
              'person-${p.id}',
              (index) => _entrance(
                index,
                _PersonBlock(
                  person: p,
                  gifts: gifts,
                  wishes: wishes,
                  notes: planNotes,
                  locked: locked.contains(p.id),
                  group: group,
                  allGifts: groupGifts,
                  givers: givers,
                  highlight: _highlight,
                  fromRemote: fromRemote,
                  onOpen: (g) => _openEditor(gift: g),
                ),
              ),
              holds: {
                for (final g in gifts) g.id,
                for (final e in wishes) e.wish.id,
              },
            ),
          );
        }
        middle.addAll([
          if (lockedPeople.isNotEmpty)
            block(
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: SecretBlockList(people: lockedPeople),
              ),
            ),
          if (!noAdding) ...[
            block(
              SectionHeader(
                title: l10n.occasionPendingBuySection,
                // Sin ninguno a la vista y con algo por leer, ni «Sin
                // regalos» ni «No hay compras pendientes».
                trailing: reading.pending && decided.isEmpty
                    ? null
                    : l10n.giftCount(decided.length),
                bordered: false,
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
              ),
            ),
            if (decided.isEmpty && !reading.pending)
              block(
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: Text(l10n.occasionPendingEmpty, style: t.styles.meta),
                ),
              ),
          ],
        ]);
        // Lo pendiente de comprar, por tienda: al marcar uno como comprado su
        // fila se pliega, y la tienda que se queda vacía con ella.
        for (final store in stores) {
          buyRows.add(
            item(
              'store-$store',
              (index) => _entrance(
                index,
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 2),
                  child: Semantics(
                    header: true,
                    child: Text(
                      store.isEmpty ? l10n.occasionStoreNone : store,
                      style: t.styles.label.copyWith(color: t.ink),
                    ),
                  ),
                ),
              ),
            ),
          );
          for (final g in byStore[store]!) {
            buyRows.add(
              item(g.id, (index) => _entrance(index, giftFx(g, buyRow(g)))),
            );
          }
        }
        if (ideas.isNotEmpty) {
          ideaRows.add(
            item(
              'ideas-header',
              (index) => _entrance(
                index,
                SectionHeader(
                  title: l10n.occasionIdeasSection,
                  trailing: l10n.giftCount(ideas.length),
                  bordered: false,
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                ),
              ),
            ),
          );
          for (final g in ideas) {
            ideaRows.add(
              item(g.id, (index) => _entrance(index, giftFx(g, ideaRow(g)))),
            );
          }
        }
        for (final g in mine) {
          if (g.status != GiftStatus.decided) {
            buyExits[g.id] = leavingRow(g, buyRow(g));
          }
          if (g.status != GiftStatus.idea) {
            ideaExits[g.id] = leavingRow(g, ideaRow(g));
          }
        }
      }
      // Los índices del lector de pantalla siguen de un sliver al siguiente.
      var semantic = 0;
      int counted(int count) {
        final from = semantic;
        semantic += count;
        return from;
      }

      Widget fixed(List<Widget> children) => SliverList(
        delegate: SliverChildListDelegate(
          children,
          semanticIndexOffset: counted(children.length),
        ),
      );
      final slivers = <Widget>[
        fixed(top.sublist(0, kept)),
        // Lo de cada año entra con un fundido.
        SliverFadeTransition(
          opacity: _yearFade.opacity,
          sliver: SliverMainAxisGroup(
            slivers: [
              fixed(top.sublist(kept)),
              for (final (key, rows) in [
                ('arrive-rows', arriveRows),
                ('give-rows', giveRows),
              ])
                SliverAnimatedRows(
                  key: ValueKey(key),
                  quiet: fromRemote,
                  rows: rows,
                  semanticIndexOffset: counted(rows.length),
                ),
              SliverAnimatedRows(
                key: const ValueKey('people-rows'),
                quiet: fromRemote,
                rows: peopleRows,
                highlight: _highlight,
                semanticIndexOffset: counted(peopleRows.length),
              ),
              fixed(middle),
              SliverAnimatedRows(
                key: const ValueKey('buy-rows'),
                quiet: fromRemote,
                exitChildren: buyExits,
                rows: buyRows,
                semanticIndexOffset: counted(buyRows.length),
              ),
              SliverAnimatedRows(
                key: const ValueKey('idea-rows'),
                quiet: fromRemote,
                exitChildren: ideaExits,
                rows: ideaRows,
                semanticIndexOffset: counted(ideaRows.length),
              ),
              SliverAnimatedRows(
                key: const ValueKey('old-rows'),
                quiet: fromRemote,
                rows: oldRows,
                semanticIndexOffset: counted(oldRows.length),
              ),
              fixed(bottom),
            ],
          ),
        ),
      ];
      final hasFab = !(flying || panes || noButton) && offersAdd;
      final page = Scaffold(
        // Mientras el detalle crece, el fondo lo pone el vuelo.
        backgroundColor: flying ? Colors.transparent : null,
        // El «+» se queda a 16 del borde derecho de la columna, no del panel.
        floatingActionButtonLocation: ContentFabLocation(columnWidth),
        floatingActionButton: !hasFab
            ? null
            : ContentFloatingButton(
                child: FloatingActionButton(
                  heroTag: null,
                  tooltip: l10n.giftAdd,
                  onPressed: () => _openEditor(recipientId: birthdayPerson?.id),
                  child: StrokeIcon(
                    AppIcons.plus,
                    size: 26,
                    color: t.onFill,
                    strokeWidth: 2.4,
                  ),
                ),
              ),
        // Mientras crece, detrás está el color del vuelo, no el de la pantalla.
        body: FlatBackdrop(
          flat: !flying,
          child: StaggerScope(
            color: t.bg,
            // En dos paneles el detalle ya cambia con su propio eje: no repite
            // la entrada escalonada.
            animate: PaneScope.roleOf(context) != PaneRole.detail,
            delay: grows ? const Duration(milliseconds: 110) : Duration.zero,
            child: SafeArea(
              bottom: false,
              child: ContentSliverView(
                maxWidth: columnWidth,
                semanticChildCount: semantic,
                // Sin barra inferior (tableta, web) la barra del sistema no deja
                // sitio: el último elemento acabaría debajo.
                padding: EdgeInsets.only(
                  bottom:
                      (hasFab && hasDelivered
                          ? deliveryNoticeRoom(context)
                          : 96) +
                      MediaQuery.paddingOf(context).bottom,
                ),
                slivers: slivers,
              ),
            ),
          ),
        ),
      );
      // Los avisos suben sobre el «+» en vez de taparlo.
      return SnackBarClearance(
        bottom: hasFab ? SnackBarClearance.overFab : 0,
        child: KeyedSubtree(key: _page, child: page),
      );
    }

    if (expand == null) {
      return scaffold(flying: false);
    }
    return ValueListenableBuilder<bool>(
      valueListenable: expand.flying,
      builder: (context, flying, _) => scaffold(flying: flying),
    );
  }

  /// El límite es de la celebración que se mira.
  Future<void> _editBudget(
    Occasion occasion,
    EditionKey edition,
    int? cents,
  ) async {
    final l10n = AppLocalizations.of(context);
    final shown = occasion.copyWith(budgetCents: cents);
    final name = occasionWithYear(
      l10n,
      ref.read(familyFullViewProvider).recipientsById,
      occasion,
      edition.year,
    );
    final service = ref.read(deliveryServiceProvider);
    final choice = await showBudgetSheet(
      context,
      occasion: shown,
      nameOf: (_) => name,
      budgetOf: (_) => cents,
    );
    if (choice == null) return;
    try {
      await service.setBudget(edition, choice.cents);
    } on Object {
      if (mounted) {
        showRegalosSnackBar(
          _below,
          SnackBar(content: Text(l10n.deliveryFailed)),
        );
      }
    }
  }

  Future<void> _edit(BuildContext context, Occasion occasion) async {
    final l10n = AppLocalizations.of(context);
    final people = ref.read(familyFullViewProvider).recipientsById;
    final result = await showOccasionSheet(
      context,
      initial: occasion,
      initialName: OccasionLabels(l10n, people).of(occasion),
    );
    if (result != null) {
      await ref
          .read(familyControllerProvider.notifier)
          .upsertOccasion(result, original: occasion);
    }
  }
}

/// El menú de la cabecera: revisar las entregas de esta ocasión.
class _OccasionMenu extends StatelessWidget {
  const _OccasionMenu({required this.onReview});

  final VoidCallback onReview;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    return PopupMenuButton<void>(
      key: const ValueKey<String>('occasion-menu'),
      tooltip: l10n.occasionMore,
      icon: StrokeIcon(AppIcons.moreHorizontal, size: 22, color: t.text),
      itemBuilder: (_) => [
        PopupMenuItem<void>(
          onTap: onReview,
          child: Text(l10n.deliveryReviewAction),
        ),
      ],
    );
  }
}

/// Un bloque que entra ([StaggerItem]) con su pintado guardado por dentro: la
/// entrada solo mueve y funde la capa, no lo repinta en cada fotograma.
Widget _entrance(int index, Widget child) =>
    StaggerItem(index: index, child: child);

/// Color de cada tramo del reparto: del pastel del acento a su tinta.
Color _segmentColor(RegalosTokens t, int index, int count) {
  final f = count <= 1 ? 1.0 : index / (count - 1);
  // En «Víspera» el relleno ya es la tinta: el degradado parte del pastel.
  final from = t.vispera ? Color.lerp(t.soft, t.ink, 0.2)! : t.fill;
  return Color.lerp(from, t.ink, f * 0.9 + 0.1)!;
}

class _Ornament extends StatelessWidget {
  const _Ornament({required this.tokens});

  final RegalosTokens tokens;

  @override
  Widget build(BuildContext context) {
    final line = tokens.ornamentLine ?? tokens.separator;
    return ExcludeSemantics(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: Row(
          children: [
            Expanded(child: Container(height: 1, color: line)),
            const SizedBox(width: 10),
            Transform.rotate(
              angle: 0.785398,
              child: Container(width: 8, height: 8, color: tokens.ornament),
            ),
            const SizedBox(width: 6),
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                color: tokens.ornamentAlt,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(child: Container(height: 1, color: line)),
          ],
        ),
      ),
    );
  }
}

/// Una ocasión sin regalos: arriba, a la izquierda y a 32 px de la cabecera
/// (no flotando en el centro), con la frase y, en dos paneles, el botón (en el
/// móvil ya está el «+» flotante).
class _NoGiftsBlock extends ConsumerWidget {
  const _NoGiftsBlock({required this.onAdd});

  final VoidCallback? onAdd;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final pending = ref.watch(
      giftsNoticeProvider.select((notice) => notice.pending),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 32, 16, 0),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (pending)
                const GiftsPending.inline()
              else
                Text(
                  ref.watch(giftsHiddenByRemovalProvider)
                      ? '${l10n.giftsHiddenTitle}. ${l10n.giftsHiddenBody}'
                      : l10n.occasionNoGifts,
                  style: t.styles.body,
                ),
              if (onAdd != null) ...[
                const SizedBox(height: 12),
                DesktopAddGiftButton(onPressed: onAdd!),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Las cuatro casillas de resumen del detalle de dos paneles, en una fila que
/// llena la columna (de la idea a lo que falta por envolver): idea, decidido,
/// por llegar y por envolver. Si la columna es estrecha (menos de 600), dos
/// filas de dos.
class _SummaryTiles extends StatelessWidget {
  const _SummaryTiles({
    required this.ideas,
    required this.decided,
    required this.toArrive,
    required this.toWrap,
  });

  final int ideas;
  final int decided;
  final int toArrive;
  final int toWrap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    String lower(String s) => s.toLowerCase();
    final tiles = [
      _StatCard(
        key: const ValueKey('tile-ideas'),
        glyph: visual.GiftStatus.idea,
        count: ideas,
        label: lower(l10n.statusIdea),
      ),
      _StatCard(
        key: const ValueKey('tile-decided'),
        glyph: visual.GiftStatus.decided,
        count: decided,
        label: lower(l10n.statusDecided),
      ),
      _StatCard(
        key: const ValueKey('tile-arrive'),
        glyph: visual.GiftStatus.bought,
        count: toArrive,
        label: l10n.occasionToArrive,
      ),
      _StatCard(
        key: const ValueKey('tile-wrap'),
        glyph: visual.GiftStatus.wrapped,
        count: toWrap,
        label: l10n.occasionToWrap,
      ),
    ];
    Widget row(List<Widget> items) => IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) const SizedBox(width: 10),
            Expanded(child: items[i]),
          ],
        ],
      ),
    );

    // Lo que necesita cada contador crece con la letra: su dibujo y su
    // rótulo sin partir palabras. Cuatro en fila, dos y dos o uno por línea.
    final tileWidth = 70 + 80 * MediaQuery.textScalerOf(context).scale(14) / 14;
    Widget column(List<Widget> items) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0) const SizedBox(height: 10),
          items[i],
        ],
      ],
    );
    return LayoutBuilder(
      builder: (context, box) {
        if (box.maxWidth >= math.max(600, 4 * tileWidth)) {
          return row(tiles);
        }
        if (box.maxWidth < 2 * tileWidth) {
          return column(tiles);
        }
        return Column(
          children: [
            row(tiles.sublist(0, 2)),
            const SizedBox(height: 10),
            row(tiles.sublist(2)),
          ],
        );
      },
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({
    super.key,
    required this.glyph,
    required this.count,
    required this.label,
  });

  final visual.GiftStatus glyph;
  final int count;
  final String label;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    return Semantics(
      container: true,
      label: '$count $label',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: t.surface,
          borderRadius: RegalosShape.card,
        ),
        child: Row(
          children: [
            StatusGlyph(status: glyph, size: 30),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  RollingNumber(
                    value: count,
                    style: t.styles.stat.copyWith(fontSize: 22, height: 1.1),
                  ),
                  Text(label, style: t.styles.meta),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Lo que dice de un deseo cogido su fila en la ocasión.
class _PlanNote {
  const _PlanNote(this.text, this.warning);

  final String text;

  /// Si es el aviso de dos reservas.
  final bool warning;
}

class _PersonBlock extends ConsumerWidget {
  const _PersonBlock({
    required this.person,
    required this.gifts,
    required this.wishes,
    required this.notes,
    required this.locked,
    required this.group,
    required this.allGifts,
    required this.givers,
    required this.highlight,
    required this.fromRemote,
    required this.onOpen,
  });

  final Recipient person;
  final List<Gift> gifts;

  /// Los deseos de la persona en esta ocasión.
  final List<WishEntry> wishes;

  /// Lo que dice de un deseo cogido (quién lo ha cogido o el aviso de dos
  /// reservas), por id de regalo.
  final Map<String, _PlanNote> notes;

  /// Si este móvil no enseña los regalos de la persona (solo su bloque):
  /// entonces no se cuentan, solo los deseos.
  final bool locked;
  final List<Occasion> group;
  final List<Gift> allGifts;
  final Map<String, Giver> givers;

  /// Por dónde llega el aviso de iluminar una fila.
  final HighlightSignal highlight;

  /// Si lo que cambia llegó de otro móvil (las filas entran en silencio).
  final bool fromRemote;

  /// Abre el editor de un regalo.
  final ValueChanged<Gift> onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final counts = [
      for (final o in group)
        allGifts
            .where((g) => g.recipientId == person.id && g.occasionId == o.id)
            .length,
    ];
    final total = counts.fold<int>(0, (a, b) => a + b);
    final hidden = ref.watch(giftsHiddenByRemovalProvider);
    final reading = ref.watch(giftsNoticeProvider);
    // Sin regalos a la vista y con algo por leer: no se cuentan.
    final unread = !locked && gifts.isEmpty && reading.pending;
    // Los deseos sin coger, aparte de los regalos (QA 1.0.7, m1): los cogidos
    // ya salen como regalos.
    final freeWishes = wishes
        .where((e) => !e.actions.isOwner && e.actions.plans.isEmpty)
        .length;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: t.separator)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              PersonAvatar(
                name: person.name,
                colorIndex: person.colorIndex,
                size: 34,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  person.name,
                  style: t.styles.rowTitle.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              // Oculto, lo dice la línea de debajo: no se repite aquí.
              if (locked || !hidden || freeWishes > 0)
                Text(
                  locked
                      ? l10n.wishCount(wishes.length)
                      : unread
                      ? [
                          if (freeWishes > 0) l10n.wishCount(freeWishes),
                          giftsSlotText(
                            l10n,
                            reading,
                            reconnect: ref.watch(giftsReconnectProvider),
                          ),
                        ].where((part) => part.isNotEmpty).join(' · ')
                      : giftsAndWishesText(l10n, gifts.length, freeWishes),
                  style: t.styles.meta,
                ),
            ],
          ),
          const SizedBox(height: 4),
          if (gifts.isEmpty && wishes.isEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 44, top: 2, bottom: 6),
              // La línea se guarda: lo que pasa va arriba, junto al nombre.
              child: Text(
                unread
                    ? '\u00A0'
                    : (hidden
                          ? l10n.giftsHiddenTitle
                          : l10n.occasionNoGiftsYet),
                style: t.styles.meta,
              ),
            ),
          // Un regalo que llega a la persona se despliega; uno que se borra se
          // pliega. La casilla va de un estado al siguiente con su barrido.
          AnimatedRows(
            key: const ValueKey('gift-rows'),
            quiet: fromRemote,
            rows: [
              for (final e in wishes)
                AnimatedRowItem(
                  id: e.wish.id,
                  child: _WishLine(entry: e),
                ),
              for (final g in gifts)
                AnimatedRowItem(
                  id: g.id,
                  child: _GiftFx(
                    gift: g,
                    person: person,
                    highlight: highlight,
                    // La fila pinta el estado recién puesto, aún sin guardar.
                    child: Consumer(
                      builder: (context, ref, _) {
                        final status = shownGiftStatus(ref, g).visualStatus;
                        return Semantics(
                          container: true,
                          button: true,
                          label:
                              '${g.title}. ${giverNameFor(l10n, givers[g.giverId])}. '
                              '${status.label(l10n)}'
                              '${notes[g.id] == null ? '' : '. ${notes[g.id]!.text}'}',
                          excludeSemantics: true,
                          onTap: () => onOpen(g),
                          child: InkWell(
                            onTap: () => onOpen(g),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 44),
                              child: Row(
                                children: [
                                  const SizedBox(width: 44),
                                  StatusHoverTip(
                                    status: status,
                                    child: AnimatedStatusGlyph(
                                      status: status,
                                      size: 22,
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(g.title, style: t.styles.body),
                                        if (notes[g.id]
                                            case final _PlanNote note)
                                          Text(
                                            note.text,
                                            key: ValueKey<String>(
                                              'occasion-plan-note-${g.id}',
                                            ),
                                            style: note.warning
                                                ? t.styles.metaWarning
                                                : t.styles.meta,
                                          ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
            ],
          ),
          if (group.length > 1 && total > 0) ...[
            const SizedBox(height: 4),
            Semantics(
              container: true,
              label: l10n.occasionSplitLabel(
                person.name,
                [
                  for (var i = 0; i < group.length; i++)
                    '${occasionTitle(l10n, group[i])} ${counts[i]}',
                ].join(', '),
              ),
              excludeSemantics: true,
              child: Padding(
                padding: const EdgeInsets.only(left: 44),
                child: Row(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          for (var i = 0; i < group.length; i++)
                            if (counts[i] > 0) ...[
                              if (i > 0 && counts.take(i).any((c) => c > 0))
                                const SizedBox(width: 2),
                              Expanded(
                                flex: counts[i],
                                child: Container(
                                  height: 6,
                                  decoration: BoxDecoration(
                                    color: _segmentColor(t, i, group.length),
                                    borderRadius: BorderRadius.circular(3),
                                  ),
                                ),
                              ),
                            ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(counts.join(' · '), style: t.styles.meta),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 4),
          ] else if (gifts.isNotEmpty) ...[
            // Una sola ocasión: cuántos de sus regalos están comprados. Con
            // solo ideas no hay nada que comprar: se dice cuántas, sin barra.
            Padding(
              padding: const EdgeInsets.fromLTRB(44, 6, 0, 4),
              child: switch (countOf(gifts)) {
                final count when count.progress != null => BudgetBar(
                  fraction: count.progress!,
                  semanticLabel: boughtSummaryText(l10n, count, long: true),
                ),
                final count => Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    boughtSummaryText(l10n, count),
                    style: t.styles.meta,
                  ),
                ),
              },
            ),
          ],
        ],
      ),
    );
  }
}

/// Un deseo en la ficha de la persona de la ocasión: su título y la etiqueta
/// «Deseo». La persona lo edita; los demás lo abren para cogerlo.
class _WishLine extends ConsumerWidget {
  const _WishLine({required this.entry});

  final WishEntry entry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final wish = entry.wish;
    void open() => entry.actions.canEdit
        ? openWishEditor(context, wish: wish, recipientId: wish.recipientId)
        : openWishDetail(context, person: wish.recipientId, wishId: wish.id);
    return Semantics(
      container: true,
      button: true,
      label: '${wish.title}. ${l10n.wishTag}',
      excludeSemantics: true,
      onTap: open,
      child: InkWell(
        onTap: open,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Row(
            children: [
              const SizedBox(width: 44),
              ExcludeSemantics(
                child: SizedBox.square(
                  dimension: 22,
                  child: Center(
                    child: StrokeIcon(
                      tablerStar,
                      size: kWishStarSize,
                      color: t.textSecondary,
                      strokeWidth: kWishStarStroke,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  children: [
                    Text(wish.title, style: t.styles.body),
                    TagLabel(l10n.wishTag),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BuyRow extends ConsumerWidget {
  const _BuyRow({
    required this.gift,
    required this.person,
    required this.onOpen,
    this.buyer,
  });

  final Gift gift;
  final String person;

  /// La línea de debajo del regalo: quién lo compra. Sin ella, la casa.
  final _PlanNote? buyer;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    // Marcar como comprado es lo mismo que tocar su casilla en la lista de la
    // persona: avanza de estado con su toque (que llega cuando la casilla
    // termina de barrer), el aviso con «Deshacer» y la fila se pliega.
    void buy() => advanceGiftStatus(context, ref, gift);
    final status = shownGiftStatus(ref, gift).visualStatus;
    // El plan de un deseo que cogió otra persona se ve y no se toca.
    final editable = canChangeGiftStatus(ref, gift);
    final VoidCallback? pick = editable
        ? () => showGiftStatusPicker(context, ref, gift)
        : null;

    return Container(
      constraints: const BoxConstraints(minHeight: 48),
      padding: const EdgeInsets.only(left: 4, right: 16),
      child: Row(
        children: [
          if (!editable)
            StatusCheckbox(status: status, itemName: gift.title)
          else
            Semantics(
              container: true,
              button: true,
              label: l10n.occasionMarkBought(gift.title),
              excludeSemantics: true,
              onTap: buy,
              child: SizedBox.square(
                dimension: 44,
                child: InkResponse(
                  onTap: buy,
                  customBorder: const CircleBorder(),
                  child: Center(
                    child: StatusHoverTip(
                      status: status,
                      child: AnimatedStatusGlyph(status: status, size: 24),
                    ),
                  ),
                ),
              ),
            ),
          Expanded(
            child: LongPressAfter(
              duration: kStatusLongPress,
              onLongPress: pick,
              child: InkWell(
                onTap: onOpen,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(gift.title, style: t.styles.body),
                            if (buyer case final _PlanNote note)
                              Text(
                                note.text,
                                key: ValueKey<String>(
                                  'occasion-buyer-${gift.id}',
                                ),
                                style: note.warning
                                    ? t.styles.metaWarning
                                    : t.styles.meta,
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(person, style: t.styles.meta),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _IdeaRow extends ConsumerWidget {
  const _IdeaRow({
    required this.gift,
    required this.person,
    required this.onOpen,
    this.giver,
  });

  final Gift gift;
  final String person;
  final Giver? giver;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = RegalosTokens.of(context);
    final editable = canChangeGiftStatus(ref, gift);
    final VoidCallback? pick = editable
        ? () => showGiftStatusPicker(context, ref, gift)
        : null;
    return Container(
      constraints: const BoxConstraints(minHeight: 48),
      padding: const EdgeInsets.only(left: 4, right: 16),
      child: Row(
        children: [
          StatusCheckbox(
            status: shownGiftStatus(ref, gift).visualStatus,
            itemName: gift.title,
            onTap: editable
                ? () => advanceGiftStatus(context, ref, gift)
                : null,
            onLongPress: pick,
          ),
          Expanded(
            child: LongPressAfter(
              duration: kStatusLongPress,
              onLongPress: pick,
              child: InkWell(
                onTap: onOpen,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      Expanded(child: Text(gift.title, style: t.styles.body)),
                      const SizedBox(width: 8),
                      Text(person, style: t.styles.meta),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Lo que se ve de un regalo al cambiar: el destello de «guardado» (con su
/// banda de luz) y la luz que barre la fila al entregarlo, ambos con el
/// pastel de su persona.
class _GiftFx extends ConsumerWidget {
  const _GiftFx({
    required this.gift,
    required this.person,
    required this.highlight,
    required this.child,
    this.reveal = true,
    this.sweep = true,
  });

  final Gift gift;
  final Recipient? person;
  final HighlightSignal highlight;
  final Widget child;

  /// Si el destello lleva la lista hasta la fila (solo en una copia por
  /// regalo: el regalo sale en el bloque de su persona y en «Por comprar» o
  /// «Ideas»).
  final bool reveal;

  /// Si la fila da luz al entregarse (solo en una copia, para no gastar el
  /// armado dos veces).
  final bool sweep;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = RegalosTokens.of(context);
    final palette = t.personColors(person?.colorIndex ?? 0);
    final pastel = palette.surfaceOf(t.isDark);
    return HighlightFlash(
      id: gift.id,
      signal: highlight,
      color: pastel,
      reveal: reveal,
      child: sweep
          ? DeliveredSweep(
              delivered: shownGiftStatus(ref, gift) == GiftStatus.delivered,
              consumeArm: () =>
                  ref.read(deliveredArmsProvider).consume(gift.id),
              color: pastel,
              child: child,
            )
          : child,
    );
  }
}
