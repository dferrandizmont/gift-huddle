import '../../web_device/application/web_app_provider.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/format/dates.dart';
import '../../../core/platform/gifts_secure_scope.dart';
import '../../../core/format/money.dart';
import '../../../core/layout/content_gutter.dart';
import '../../../core/layout/content_width.dart';
import '../../../core/layout/large_text.dart';
import '../../../core/layout/pane_scope.dart';
import '../../../core/layout/two_pane.dart';
import '../../../core/layout/window_class.dart';
import '../../../core/motion/animated_rows.dart';
import '../../../core/motion/avatar_hero.dart';
import '../../../core/motion/completion_ring.dart';
import '../../../core/motion/delivered_sweep.dart';
import '../../../core/motion/haptics.dart';
import '../../../core/motion/rect_flight.dart';
import '../../../core/motion/highlight_flash.dart';
import '../../../core/motion/sheen.dart';
import '../../../core/motion/sheet_motion.dart';
import '../../../core/motion/stagger.dart';
import '../../../core/motion/state_switcher.dart';
import '../../../core/motion/value_switcher.dart';
import '../../../core/platform/user_link.dart';
import '../../../core/sync/model.dart';
import '../../../core/sync/wish.dart';
import '../../../core/sync/wish_plan.dart';
import '../../../core/theme/regalos_motion.dart';
import '../../../core/theme/regalos_shape.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/budget_meter.dart';
import '../../../core/widgets/choice_grid.dart';
import '../../../core/widgets/desktop_add_gift_button.dart';
import '../../../core/widgets/dot_line.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/filter_pill.dart';
import '../../../core/widgets/fold_box.dart';
import '../../../core/widgets/gift_row.dart';
import '../../../core/widgets/gift_status_map.dart';
import '../../../core/widgets/giver_dot.dart';
import '../../../core/widgets/occasion_icons.dart';
import '../../../core/theme/accent_palette.dart' show AccentPalette;
import '../../../core/widgets/person_avatar.dart' show PersonAvatar;
import '../../../core/widgets/pointer_surface.dart';
import '../../../core/widgets/screen_header.dart';
import '../../../core/widgets/secret_block.dart';
import '../../../core/widgets/section_header.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../core/widgets/tabler_icons.dart';
import '../../../core/widgets/wish_row.dart';
import '../../../core/widgets/settings_icons.dart';
import '../../../core/widgets/stroke_icon.dart';
import '../../../l10n/app_localizations.dart';
import '../../groups/application/groups_view_provider.dart';
import '../../groups/presentation/group_flows.dart';
import '../../groups/presentation/group_selector.dart';
import '../../groups/presentation/groups_view_data.dart';
import '../../family/application/common_v4_notices.dart';
import '../../deliveries/presentation/content_fade.dart';
import '../../deliveries/presentation/delivery_actions.dart';
import '../../deliveries/presentation/delivery_widgets.dart';
import '../../deliveries/presentation/fold_section.dart';
import '../../deliveries/presentation/history_view.dart';
import '../../family/application/deliveries.dart';
import '../../family/application/edition_providers.dart'
    show editionCompletionIdeasProvider, editionWorkViewProvider;
import '../../family/application/family_actions.dart';
import '../../family/application/family_providers.dart';
import '../../family/application/gift_logic.dart';
import '../../family/application/gifts_notice.dart';
import '../../family/application/hidden_gifts.dart';
import '../../family/application/remote_change.dart';
import '../../family/domain/next_occasion.dart';
import '../../family/presentation/family_texts.dart';
import '../../family/presentation/gifts_pending.dart';
import '../../family/presentation/pending_gifts_sheet.dart';
import '../../family/presentation/person_sheet.dart';
import '../../family/presentation/protection_sheet.dart';
import '../../family/presentation/secret_blocks.dart';
import '../application/delivered_arm.dart';
import '../application/pending_gift_status.dart';
import '../application/person_completion.dart';
import '../../web_board/application/board_metrics.dart';
import '../../web_board/presentation/board_cursor.dart';
import '../../web_board/presentation/board_gift_table.dart';
import 'gift_actions.dart';
import 'wish_plan_note.dart';
import 'gift_editor_screen.dart';
import 'gift_link_actions.dart';
import 'wish_claim_problem.dart' show wishNoticeInsetProvider;
import '../../sync/presentation/removed_phone.dart';
import 'revoked_notice.dart';
import 'wish_editor.dart';
import '../../../core/widgets/close_route.dart';

/// Desde cuántos deseos sin coger una ocasión (o «Sin ocasión») los junta
/// aparte, tras sus regalos, bajo «Deseos sin coger».
const int kWishBlockFrom = 6;

/// La lista de regalos de una persona: secciones por ocasión, filtros, mini
/// presupuesto de la casa y botón para añadir.
///
/// En la lista de otra persona, una ocasión con [kWishBlockFrom] deseos sin
/// coger o más enseña primero los regalos y después el bloque «Deseos sin
/// coger». El bloque no se deshace si durante la visita quedan menos: dura
/// hasta salir de la lista o quedar vacío.
class PersonListScreen extends ConsumerStatefulWidget {
  /// Crea la pantalla. [initialFilter] llega desde la rejilla de la familia.
  const PersonListScreen({
    super.key,
    required this.recipientId,
    this.initialFilter = const GiftFilter(),
    this.fromFamily = false,
    this.boardTable = false,
  });

  /// Si es la tabla del tablero de la web de escritorio
  /// (la guía de diseño de escritorio, «Persona»): a todo el
  /// ancho, con cabecera de columnas y las columnas que caben.
  final bool boardTable;

  /// Persona de la lista.
  final String recipientId;

  /// Filtros con que se abre.
  final GiftFilter initialFilter;

  /// Si se abrió desde Reparto (con `push`): el botón de atrás y la
  /// miga de pan dicen entonces Reparto y no Personas.
  final bool fromFamily;

  @override
  ConsumerState<PersonListScreen> createState() => _PersonListScreenState();
}

class _PersonListScreenState extends ConsumerState<PersonListScreen>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  late GiftFilter _filter = widget.initialFilter;

  // La cabecera que se pliega al bajar por la lista (0 entera, 1 plegada):
  // la tarjeta de presupuesto, los filtros y el resumen de debajo del nombre
  // se van y quedan el avatar y el nombre; vuelven al subir.
  late final AnimationController _fold = AnimationController(vsync: this);
  // Donde anotó su orden para las flechas, para borrarlo al irse.
  BoardGiftCursor? _order;
  final ScrollController _scroll = ScrollController();
  final GlobalKey _foldKey = GlobalKey();

  // Si el «+» flotante se esconde: al bajar por la lista se va y al subir
  // vuelve (lógica aparte de la cabecera plegable: vale también con la lista
  // sin cabecera que plegar).
  final ValueNotifier<bool> _fabHidden = ValueNotifier<bool>(false);
  double _lastPixels = 0;
  double _run = 0;
  bool _foldEnabled = true;

  /// Si la cabecera va hacia plegada (o ya lo está).
  bool _foldTarget = false;

  /// Lo que hay que bajar en un sentido para plegar o desplegar la cabecera;
  /// así vale también el desplazamiento lento o el de la rueda del ratón.
  static const double _foldRun = 24;
  static const double _unfoldRun = 16;

  /// Lo que hay que bajar para esconder el «+» y lo que hay que subir para
  /// que vuelva.
  static const double _fabHideRun = 24;
  static const double _fabShowRun = 12;

  /// Cuánto margen de lista debe quedar al plegar: si no, al plegarse la lista
  /// dejaría de desplazarse y no se podría volver a desplegar.
  static const double _foldRoom = 96;

  /// El alto que pide la página para dejar la cabecera, el presupuesto y los
  /// filtros fuera de la lista. Con menos (un móvil apaisado, media pantalla,
  /// una ventana baja, la letra muy grande) bajan dentro de ella. Todo eso
  /// crece con la letra ([scale]), y un aviso ([notice]) suma lo suyo; con la
  /// letra normal no cambia nada. [groupLine] es la línea propia del nombre del
  /// grupo, con varios. Las medidas, en `person_room_sweep_test.dart`.
  static double _roomNeeded(
    double scale, {
    required double width,
    required bool notice,
    required bool groupLine,
    required bool history,
  }) {
    // Hasta el doble, la cabecera fija con su plegado todavía deja sitio en un
    // móvil en vertical (bastan 700 de alto), salvo en los muy estrechos,
    // donde todo se parte en más líneas; por encima del doble, la cabecera
    // crece más que la página y va todo en la lista.
    final need = scale <= 1.3
        ? 440.0
        : scale <= 2 && width >= 340
        ? (600 * scale - 300).clamp(500.0, 700.0)
        : math.max(500.0, 600 * scale - 300);
    // El nombre del grupo y el selector de historial son una fila más cada uno
    // en lo que queda fijo.
    final fixed =
        need +
        (groupLine ? GroupNameLabel.heightFor(scale) : 0) +
        (history ? math.max(40, 30 * scale) : 0);
    return notice && scale > 1.15 ? fixed + 120 * scale : fixed;
  }

  /// El alto de la página y el de la ventana, medidos sin teclado: esta
  /// pantalla no tiene campos, así que el teclado es de lo que la tapa.
  double? _room;

  /// La forma en que se pintó (todo dentro de la lista; también la cabecera) y
  /// lo que mide lo que bajó, para no perder el sitio al cambiar.
  (bool, bool)? _laidOut;
  final GlobalKey _topKey = GlobalKey();
  double _topExtent = 0;

  // Avisos a las filas: cuál iluminar al guardar y por cuáles pasa la ola de
  // luz al completar a la persona.
  final HighlightSignal _highlight = HighlightSignal();
  final LightWaveSignal _wave = LightWaveSignal();

  /// Solo en la tabla del tablero: la marca del teclado lleva la lista hasta su
  /// fila.
  BoardCursorReveal? _cursorReveal;
  final GlobalKey<SheenState> _budgetSheen = GlobalKey<SheenState>();

  // Se aumenta en cada celebración; el último cambio de «completa» llegó por
  // sincronización si `_quiet`.
  int _celebration = 0;
  bool _quiet = false;

  // Para saber si lo que cambia en la lista llegó de otro móvil.
  int _seenRemote = 0;

  // Las ocasiones que en esta visita ya juntan sus deseos sin coger aparte.
  final Set<String> _wishBlocks = <String>{};

  // La persona se ha visto alguna vez en esta página.
  bool _had = false;

  // La ventana de la última vez, para saber si ha cambiado (girar, pantalla
  // partida) y no es solo el teclado.
  Size? _viewSize;

  @override
  void initState() {
    super.initState();
    _modeFade = ContentFade(this);
    _yearFade = ContentFade(this);
    _scroll.addListener(_onScrollTick);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _viewSize = View.of(context).physicalSize;
  }

  @override
  void didChangeMetrics() {
    final size = View.of(context).physicalSize;
    if (size == _viewSize) {
      return;
    }
    _viewSize = size;
    _holdPlace();
  }

  @override
  void didChangeTextScaleFactor() => _holdPlace();

  /// Al girar o cambiar la letra, la lista guarda su posición en píxeles
  /// ([_keepPlace] la corrige si la cabecera cambia de sitio). Con la letra muy
  /// grande eso no basta: las filas cambian de alto y puede no quedar ningún
  /// regalo en pantalla. Entonces vuelve el primero que se veía.
  void _holdPlace() {
    if (!_scroll.hasClients || _scroll.position.pixels <= 0) {
      return;
    }
    final row = _firstRowInView();
    if (row == null) {
      return;
    }
    // Dos fotogramas: en el primero se reparte la ventana nueva y [_keepPlace]
    // corrige la posición; en el segundo se mira lo que ha quedado.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final box = row.mounted ? row.renderObject : null;
        if (mounted &&
            box != null &&
            box.attached &&
            _scroll.hasClients &&
            _firstRowInView() == null) {
          _scroll.position.ensureVisible(box);
        }
      });
      WidgetsBinding.instance.scheduleFrame();
    });
  }

  /// La fila de regalo más alta de las que se ven en la lista.
  Element? _firstRowInView() {
    final viewport = _scroll.position.context.notificationContext
        ?.findRenderObject();
    if (viewport is! RenderBox || !viewport.hasSize) {
      return null;
    }
    final view = viewport.localToGlobal(Offset.zero) & viewport.size;
    Element? first;
    var firstTop = double.infinity;
    void visit(Element element) {
      if (element.widget is! GiftRow) {
        element.visitChildren(visit);
        return;
      }
      final box = element.renderObject;
      if (box is! RenderBox || !box.hasSize) {
        return;
      }
      final row = box.localToGlobal(Offset.zero) & box.size;
      if (row.bottom > view.top + 24 &&
          row.top < view.bottom - 24 &&
          row.top < firstTop) {
        first = element;
        firstTop = row.top;
      }
    }

    (context as Element).visitChildren(visit);
    return first;
  }

  /// Pliega (`true`) o despliega la cabecera con un movimiento suave: al
  /// plegarse, sin rebote; al volver, con `snap`. Con «Reducir movimiento»,
  /// 150 ms de fundido.
  void _setFolded(bool folded) {
    if (!mounted || (_fold.value == (folded ? 1 : 0) && !_fold.isAnimating)) {
      return;
    }
    _foldTarget = folded;
    final reduce = RegalosMotion.of(context).reduce;
    if (folded) {
      _fold.animateTo(
        1,
        duration: reduce
            ? RegalosMotion.fade
            : const Duration(milliseconds: 240),
        curve: reduce ? Curves.linear : RegalosCurves.fold,
      );
    } else {
      _fold.animateTo(
        0,
        duration: reduce ? RegalosMotion.fade : RegalosSprings.snapDuration,
        curve: reduce ? Curves.linear : RegalosCurves.snap,
      );
    }
  }

  /// La cabecera, el presupuesto y los filtros entran en la lista o salen de
  /// ella (al girar, al cambiar la letra): las mismas filas siguen a la vista.
  /// Lo que ya se había bajado pasa de contar sin lo de arriba a contar con
  /// ello, o al revés; desde el principio, se queda en el principio.
  void _keepPlace({required bool wasInList, required bool isInList}) {
    if (!_scroll.hasClients) {
      return;
    }
    final from = _scroll.position.pixels;
    final before = wasInList ? _topExtent : 0.0;
    if (from <= 0) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) {
        return;
      }
      final after = isInList
          ? _topKey.currentContext?.size?.height ?? before
          : 0.0;
      final position = _scroll.position;
      position.jumpTo(
        math.max(0, math.min(from - before + after, position.maxScrollExtent)),
      );
    });
  }

  /// Lo que se pliega al bajar: la tarjeta de presupuesto y los filtros, más
  /// el resumen de debajo del nombre.
  double _foldedExtent() {
    final box = _foldKey.currentContext?.findRenderObject();
    final own = box is RenderBox && box.hasSize ? box.size.height : 240;
    return own + 48;
  }

  /// La cabecera entera y el «+» a la vista: la lista está arriba sin que
  /// nadie la haya subido.
  void _unfoldAtTop() {
    _lastPixels = 0;
    _run = 0;
    _fabHidden.value = false;
    if (_foldTarget) {
      _setFolded(false);
    }
  }

  /// Si la lista cambia de alto (girar, la letra, filtrar, borrar) y se queda
  /// arriba, no hay gesto que lo avise: la corrección no pasa por
  /// [_onScrollTick]. Solo llega cuando cambian las medidas.
  bool _onListMetrics(ScrollMetricsNotification notification) {
    if (notification.depth == 0 && notification.metrics.pixels <= 0) {
      _unfoldAtTop();
    }
    return false;
  }

  void _onScrollTick() {
    if (!_scroll.hasClients) {
      return;
    }
    final pos = _scroll.position;
    final delta = pos.pixels - _lastPixels;
    _lastPixels = pos.pixels;
    if (pos.pixels <= 0) {
      _run = 0;
      _fabHidden.value = false;
      if (_foldEnabled) {
        _setFolded(false);
      }
      return;
    }
    // Fuera de rango (el rebote de iOS al llegar al final) no cuenta: al
    // volver no despliega la cabecera ni devuelve el «+». Lo que la lista se
    // corrige sola al cambiar de alto no avisa, así que tampoco los mueve.
    if (delta == 0 || pos.outOfRange) {
      return;
    }
    if (delta.sign != _run.sign) {
      _run = 0;
    }
    _run += delta;
    // El «+»: se va al bajar (solo si la lista se desplaza), vuelve al subir
    // y al llegar al final, para poder pulsarlo.
    if (pos.maxScrollExtent <= 0 || pos.pixels >= pos.maxScrollExtent) {
      _fabHidden.value = false;
    } else if (_run > _fabHideRun) {
      _fabHidden.value = true;
    } else if (_run < -_fabShowRun) {
      _fabHidden.value = false;
    }
    if (!_foldEnabled) {
      return;
    }
    if (_run > _foldRun) {
      if (pos.maxScrollExtent >= _foldedExtent() + _foldRoom) {
        _setFolded(true);
      }
    } else if (_run < -_unfoldRun) {
      _setFolded(false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _order?.unregister(this);
    _scroll.dispose();
    _fold.dispose();
    _fabHidden.dispose();
    _highlight.dispose();
    _cursorReveal?.dispose();
    _wave.dispose();
    _modeFade.dispose();
    _yearFade.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(PersonListScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Otra persona es otra visita.
    if (oldWidget.recipientId != widget.recipientId) {
      _wishBlocks.clear();
      _history = false;
      _historyYear = null;
      _showDelivered = false;
      _deliveredSeen = null;
    }
  }

  // La ficha enseña el historial en vez de la lista, y el año que se mira.
  bool _history = false;
  int? _historyYear;

  // Fundidos cortos al pasar de «Regalos» a «Historial» y al cambiar de año.
  late final ContentFade _modeFade;
  late final ContentFade _yearFade;

  void _showMode(bool history) {
    if (history == _history) return;
    _modeFade.run(context);
    setState(() => _history = history);
  }

  // «Entregados (n)» desplegado, y cuántos había, para iluminarlo al crecer.
  bool _showDelivered = false;
  int? _deliveredSeen;

  /// Lleva ideas de otro año a la celebración que viene.
  void _carry(Set<String> ids) => unawaited(
    DeliveryNotices.of(context).run(
      (service) => service.carryIdeas(ids),
      (l10n, count) => l10n.ideasMoved(count),
      buzz: true,
    ),
  );

  /// Abre el editor y, al volver, ilumina la fila guardada.
  Future<void> _openEditor({
    Gift? gift,
    String? recipientId,
    String? occasionId,
    String? giverId,
  }) async {
    final saved = await openGiftEditor(
      context,
      gift: gift,
      recipientId: recipientId,
      occasionId: occasionId,
      giverId: giverId,
    );
    if (saved != null && mounted) {
      _highlight.highlight(saved);
    }
  }

  /// Abre el editor de un deseo nuevo de [personId] (la persona de este
  /// dispositivo) y, al volver, ilumina la fila guardada.
  Future<void> _addWish(String personId) async {
    final saved = await openWishEditor(context, recipientId: personId);
    if (saved != null && mounted) {
      _highlight.highlight(saved);
    }
  }

  /// Abre el formulario de un deseo visible para [personId], cuyo bloque está
  /// cerrado en este móvil: «Visible para» fijo y la sorpresa apagada.
  Future<void> _suggestWish(String personId) async {
    final saved = await openGiftEditor(
      context,
      recipientId: personId,
      suggestVisible: true,
    );
    if (saved != null && mounted) {
      _highlight.highlight(saved);
    }
  }

  /// Abre el deseo propio [wish] para cambiarlo.
  Future<void> _editWish(Wish wish) async {
    final saved = await openWishEditor(
      context,
      wish: wish,
      recipientId: wish.recipientId,
    );
    if (saved != null && mounted) {
      _highlight.highlight(saved);
    }
  }

  /// Abre el editor para añadir un regalo a [personId], con la ocasión y quien
  /// regala de los filtros puestos (o con [occasionId], si se pide una).
  Future<void> _addGift(String personId, {String? occasionId}) async {
    // En el móvil de la propia persona no se apuntan regalos para ella, solo
    // deseos.
    if (ref.read(wishReaderProvider) == personId) {
      return _addWish(personId);
    }
    // Quien solo regala (1.0.6) no recibe regalos.
    if (ref.read(familyFullViewProvider).recipientsById[personId]?.noGifts ==
        true) {
      return;
    }
    return _openEditor(
      recipientId: personId,
      occasionId:
          occasionId ??
          (_filter.occasionId == null ||
                  _filter.occasionId == GiftFilter.kNoOccasion
              ? null
              : _filter.occasionId),
      giverId: _filter.giverId == null || _filter.giverId == kUnassignedGiver
          ? null
          : _filter.giverId,
    );
  }

  /// Cuando la persona pasa de incompleta a completa decide si celebra: solo
  /// si lo provocó una acción del usuario (la casilla, el selector o el
  /// editor armaron la celebración justo antes de guardar).
  void _onCompletion(PersonCompletion? before, PersonCompletion now) {
    final armed = ref
        .read(celebrationArmedProvider.notifier)
        .consume(widget.recipientId);
    final crossed = !(before?.complete ?? false) && now.complete;
    _quiet = !armed;
    if (!crossed || !armed || now.occasion == null) {
      return;
    }
    // La celebración: háptica, ola de luz por las filas de esa ocasión y
    // brillo sobre el presupuesto (el arco y el sello los pone el avatar).
    // La vibración llega con el sello (250 ms) y manda sobre la de la casilla
    // que aún espere su turno.
    ref
        .read(hapticsProvider)
        .play(HapticLevel.success, after: context.hapticSeal, supersede: true);
    final ids = <String>[
      for (final g in ref.read(familyViewProvider).giftsFor(widget.recipientId))
        if (g.occasionId == now.occasion!.id) g.id,
    ];
    _wave.wave(ids);
    _budgetSheen.currentState?.play(delay: const Duration(milliseconds: 410));
    _celebration++;
  }

  /// Nombre de la pestaña desde la que se llegó.
  String _originName(AppLocalizations l10n) =>
      widget.fromFamily ? l10n.navFamily : l10n.navPeople;

  void _back() => context.canPop() ? context.pop() : context.go('/people');

  Future<void> _editPerson(Recipient person) async {
    final l10n = AppLocalizations.of(context);
    final result = await showPersonSheet(
      context,
      initial: person,
      defaultColorIndex: person.colorIndex,
    );
    if (result != null && mounted) {
      final gone = recordGoneNotice(context, person.name);
      if (!await saveRecipient(ref, l10n, result, original: person)) gone();
    }
  }

  Future<void> _openFilters() async {
    await showRegalosSheet<void>(
      context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _FiltersSheet(
        initial: _filter,
        onChanged: (f) => setState(() => _filter = f),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => GiftsSecureScope(
    // Una persona cuyos regalos este móvil no enseña (solo el bloque fijo) no
    // enseña regalos.
    enabled: !ref.watch(lockedPeopleProvider).contains(widget.recipientId),
    child: _buildScreen(context),
  );

  Widget _buildScreen(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final view = ref.watch(familyViewProvider);
    final full = ref.watch(familyFullViewProvider);
    final budget = ref.watch(budgetProvider);
    final person = full.recipientsById[widget.recipientId];
    // Persona con regalos en secreto que este móvil no puede ver: ni lista, ni
    // cifras, ni filtros; solo el bloque fijo.
    final locked = ref.watch(lockedPeopleProvider).contains(widget.recipientId);
    final web = ref.watch(webAppProvider);
    final ownHidden = ref
        .watch(surprisesBlockPeopleProvider)
        .contains(widget.recipientId);
    // La persona de este dispositivo apunta deseos, no regalos para sí: lo
    // decide quién mira, no si sus regalos están ocultos (un móvil sin
    // emparejar aún no oculta nada y ya es el de su persona).
    final ownPerson = ref.watch(wishReaderProvider) == widget.recipientId;
    // Se repinta al recoger o cambiar los pendientes de la web.
    ref.watch(visiblePendingSecretGiftIdsProvider);
    // Quien solo regala (1.0.6) no recibe regalos: aquí no se añade ninguno.
    final canAdd = person?.noGifts != true;
    final canSuggest = ref.watch(canSuggestWishProvider(widget.recipientId));
    ref.listen<PersonCompletion>(
      personCompletionProvider(widget.recipientId),
      _onCompletion,
    );
    final completion = ref.watch(personCompletionProvider(widget.recipientId));
    // Lo que cambia en la lista y llegó de otro móvil entra en silencio.
    final remote = ref.watch(remoteChangeProvider);
    final fromRemote = remote != _seenRemote;
    _seenRemote = remote;
    // En tablet todo va en una columna de 640 centrada en el panel (720 o 880
    // si es el panel de detalle de dos paneles). La lista lleva el margen como
    // relleno (`ContentListView`), para que se siga desplazando al arrastrar
    // por los lados; lo demás se limita con `ContentWidth`. En el móvil el
    // margen es cero y nada cambia.
    final isDetail = PaneScope.roleOf(context) == PaneRole.detail;
    // Con dos paneles (escritorio): el botón de añadir va en la cabecera, las
    // filas en columnas si caben y la persona sin regalos lleva su bloque.
    final desktop = isDetail;
    final table = widget.boardTable && desktop;
    final columnWidth = table ? double.infinity : detailColumnWidth(context);
    // En la tabla del tablero, la tarjeta ocupa el ancho de la tabla (sus
    // bordes, con el mismo margen de 16, caen sobre los de la cabecera) hasta
    // un máximo de 1200 de tarjeta (más los dos márgenes), pegada a la
    // izquierda: en ventanas muy anchas las barras no se hacen eternas.
    Widget narrowColumn(Widget child) => table
        ? Align(
            alignment: Alignment.topLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: _kBudgetCardMax + 32),
              child: child,
            ),
          )
        : ContentWidth(maxWidth: columnWidth, child: child);
    // En el detalle de dos paneles la lista de la persona es la raíz: sin
    // flecha de volver (la lista de personas está a la vista), salvo que se
    // viniera de Reparto.
    final VoidCallback? onBack = isDetail && !widget.fromFamily ? null : _back;
    Widget column(Widget child) =>
        ContentWidth(maxWidth: columnWidth, child: child);
    if (person != null) {
      _had = true;
    } else if (_had && ModalRoute.isCurrentOf(context) != false) {
      // Borrada con la página abierta (desde Ajustes, o en otro móvil): no
      // queda una ficha vacía, se vuelve a la lista. Con la familia sin leer
      // todavía tampoco hay persona, y eso no es un borrado.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_had) return;
        final family = ref.read(familyStateProvider);
        if (family == null ||
            family.fullView.recipientsById.containsKey(widget.recipientId)) {
          return;
        }
        _had = false;
        _back();
      });
    }
    if (person == null) {
      return Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              column(
                WithGroupName(
                  child: ScreenHeader(
                    title: _originName(l10n),
                    onBack: _back,
                    backLabel: l10n.backTo(_originName(l10n)),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    final now = clock.now();
    // Los deseos (ADR 0010): la persona los ve sin estado; quien abre su
    // bloque, con lo que han hecho los demás. Un deseo cogido se ve una vez,
    // como su plan (un regalo); la web no proyecta los planes como regalos y
    // se pintan desde las filas del motor.
    final planRows = ref.watch(wishPlanStateRowsProvider(person.id));
    final planRowOf = <String, WishPlanRow>{
      for (final row in planRows)
        for (final plan in row.plans) plan.planId: row,
    };
    final wishEntries = ref.watch(wishEntriesProvider(person.id));
    final freeWishes = ref.watch(freeWishCountsProvider).ofPerson(person.id);
    // Quitado este móvil de la familia, la lista no está vacía: está oculta.
    final hidden = ref.watch(giftsHiddenByRemovalProvider);
    // Mientras se comprueba un cambio en los móviles (o si no se han podido
    // leer), que falten regalos no quiere decir que no haya.
    final reading = ref.watch(giftsNoticeProvider);
    // Con los regalos ocultos, uno nuevo lo estaría también: no se ofrece.
    final offerAdd = canAdd && !ref.watch(giftAddingBlockedProvider);
    // Quitado de la familia, no se apuntan deseos (ni propios ni para otra
    // persona) aunque quede algo a la vista.
    final removed = ref.watch(phoneRemovedProvider);
    // Una persona cuyos regalos este móvil no enseña (solo su bloque) no
    // enseña ninguno: queda su lista de deseos.
    // Los de ahora, los que quedaron sin entregar, los ya entregados y las
    // ideas del año pasado, con los deseos cogidos de la web.
    final lists = locked
        ? const EditionLists()
        : ref.watch(personListsProvider(person.id));
    final history = locked
        ? const <int, List<HistoryEntry>>{}
        : ref.watch(personHistoryProvider(person.id));
    final showHistory = _history && history.isNotEmpty;
    final current = [
      ...lists.active,
      ...lists.pendingBefore,
      ...lists.delivered,
    ];
    final gifts = [...current, ...lists.oldIdeas];
    final onlyOldIdeas = current.isEmpty && lists.oldIdeas.isNotEmpty;
    final shown = [
      for (final g in gifts)
        if (_filter.matches(g, view: view)) g,
    ];
    final shownWishes = [
      for (final e in wishEntries)
        if ((e.actions.isOwner || e.actions.plans.isEmpty) &&
            _filter.matches(_wishAsGift(e.wish), view: view))
          e,
    ];
    // Hay algo que enseñar (aunque un filtro lo esconda).
    final hasAny = gifts.isNotEmpty || wishEntries.isNotEmpty;
    final entries = <_ListEntry>[
      for (final g in shown) _ListEntry.gift(g),
      for (final e in shownWishes) _ListEntry.wish(e),
    ]..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    final reader = ref.watch(wishReaderProvider);
    final occasions = ref.watch(occasionsProvider);
    final occasionsById = {for (final o in occasions) o.id: o};
    final givers = view.giversById;
    final people = full.recipientsById;
    final labels = OccasionLabels(l10n, people);
    final age = ageText(l10n, person, now);
    final palette = t.personColors(person.colorIndex);
    final pastel = palette.surfaceOf(t.isDark);

    // Secciones: una por celebración, por orden de fecha, y al final «sin
    // ocasión». Junto a la de ahora puede haber ya apuntado algo para la del
    // año que viene: cada una va en la suya.
    final byOccasion = <String, List<_ListEntry>>{};
    int? editionYearOf(_ListEntry e) {
      final gift = e.gift;
      return gift == null
          ? null
          : editionOf(gift, full.occasionsById[gift.occasionId])?.year;
    }

    final activeIds = {for (final g in lists.active) g.id};
    for (final e in entries) {
      if (e.gift != null && !activeIds.contains(e.gift!.id)) continue;
      final key = occasionsById.containsKey(e.occasionId)
          ? e.occasionId!
          : GiftFilter.kNoOccasion;
      byOccasion.putIfAbsent(key, () => <_ListEntry>[]).add(e);
    }
    // Entran de arriba abajo (§1.6): la tarjeta de presupuesto es el 0, los
    // filtros el 1 y luego cada cabecera de sección y cada fila. Las filas
    // llevan clave estable (el id del regalo) para que el estado de su casilla
    // no salte de una a otra al filtrar.
    var order = 2;
    // El contenido de cada fila se crea al construirse (una lista larga solo
    // construye las que se ven); su orden de entrada se calcula antes.
    AnimatedRowItem item(String id, Widget Function(int index) build) {
      final index = order++;
      return AnimatedRowItem.builder(id: id, builder: (_) => build(index));
    }

    AnimatedRowItem giftRow(Gift g, {Widget? below}) => item(
      g.id,
      (index) => _entrance(
        index,
        _below(
          below == null || table
              ? below
              : DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border(bottom: BorderSide(color: t.separator)),
                  ),
                  child: below,
                ),
          HighlightFlash(
            id: g.id,
            signal: _highlight,
            color: pastel,
            child: LightWave(
              id: g.id,
              signal: _wave,
              color: pastel.withValues(alpha: 0.4),
              // La fila pinta el estado recién puesto, aún sin guardar.
              child: Consumer(
                builder: (_, rowRef, _) {
                  final status = shownGiftStatus(rowRef, g);
                  // La casilla que da luz: al entregar por una acción del
                  // usuario, el pastel barre la fila desde la casilla.
                  return DeliveredSweep(
                    delivered: status == GiftStatus.delivered,
                    consumeArm: () =>
                        ref.read(deliveredArmsProvider).consume(g.id),
                    color: pastel,
                    child: _row(
                      context,
                      g,
                      givers,
                      people,
                      l10n,
                      desktop,
                      status: status,
                      statusEditable: canChangeGiftStatus(rowRef, g),
                      table: table,
                      // Con acción debajo, la raya va tras la acción.
                      bordered: below == null,
                      planRow: planRowOf[g.id],
                      reader: reader,
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    AnimatedRowItem row(_ListEntry entry) {
      final wishEntry = entry.wish;
      if (wishEntry != null) {
        return item(
          wishEntry.wish.id,
          (index) => _entrance(
            index,
            HighlightFlash(
              id: wishEntry.wish.id,
              signal: _highlight,
              color: pastel,
              child: _wishRow(
                context,
                wishEntry,
                l10n,
                table: table,
                palette: palette,
                columns: desktop && !table,
              ),
            ),
          ),
        );
      }
      return giftRow(entry.gift!);
    }

    AnimatedRowItem section(String id, String title, [String? trailing]) =>
        item(
          id,
          (index) => _entrance(
            index,
            _sectionInset(
              table,
              SectionHeader(
                title: title,
                trailing: trailing,
                padding: table
                    ? const EdgeInsets.fromLTRB(0, 10, 0, 6)
                    : const EdgeInsets.fromLTRB(16, 10, 16, 6),
              ),
            ),
          ),
        );

    final sections = <AnimatedRowItem>[];
    final ordered = occasionsByNextDate([
      for (final o in occasions)
        if (byOccasion.containsKey(o.id)) o,
    ], now);
    // Se cuentan sin los filtros, para que filtrar no rehaga la lista. En la
    // lista propia no hay «sin coger»: la persona no lo sabe.
    final freeCounts = <String, int>{};
    for (final entry in wishEntries) {
      final id = entry.wish.occasionId;
      final occasion = occasionsById.containsKey(id)
          ? id!
          : GiftFilter.kNoOccasion;
      if (!ownPerson && _isFree(entry)) {
        freeCounts[occasion] = (freeCounts[occasion] ?? 0) + 1;
      }
    }
    _wishBlocks.removeWhere((id) => !freeCounts.containsKey(id));
    _wishBlocks.addAll([
      for (final MapEntry(:key, :value) in freeCounts.entries)
        if (value >= kWishBlockFrom) key,
    ]);
    // Las filas de una sección, con sus deseos sin coger aparte si toca.
    void addRows(String id, List<_ListEntry> inOccasion) {
      if (!_wishBlocks.contains(id)) {
        sections.addAll(inOccasion.map(row));
        return;
      }
      final free = [
        for (final e in inOccasion)
          if (e.wish != null && _isFree(e.wish!)) e,
      ];
      sections.addAll([
        for (final e in inOccasion)
          if (e.wish == null || !_isFree(e.wish!)) row(e),
      ]);
      if (free.isNotEmpty) {
        sections
          ..add(
            item(
              'section-wishes-$id',
              (index) => _entrance(
                index,
                _sectionInset(
                  table,
                  SectionHeader.sub(
                    title: l10n.wishFreeHeading,
                    count: free.length,
                    padding: table
                        ? const EdgeInsets.fromLTRB(0, 14, 0, 6)
                        : const EdgeInsets.fromLTRB(16, 14, 16, 6),
                  ),
                ),
              ),
            ),
          )
          ..addAll(free.map(row));
      }
    }

    for (final o in ordered) {
      final all = byOccasion[o.id]!;
      final years = {for (final e in all) ?editionYearOf(e)}.toList()..sort();
      // Con una sola, el año se dice si no es la de ahora: recién pasada la
      // Navidad, lo nuevo ya es de la siguiente.
      final here = currentEditionYear(o, now);
      if (years.isEmpty ||
          (years.length == 1 && (here == null || years.single == here))) {
        sections.add(
          section(
            'section-${o.id}',
            labels.of(o),
            shortDayMonth(o.month, o.day, l10n.localeName),
          ),
        );
        addRows(o.id, all);
        continue;
      }
      // Los deseos son para la que viene: van con la última.
      for (final year in years) {
        final date = celebrationIn(o, year);
        sections.add(
          section(
            'section-${o.id}-$year',
            occasionWithYear(l10n, people, o, year),
            date == null
                ? shortDayMonth(o.month, o.day, l10n.localeName)
                : shortDayMonth(date.month, date.day, l10n.localeName),
          ),
        );
        addRows(o.id, [
          for (final e in all)
            if ((editionYearOf(e) ?? years.last) == year) e,
        ]);
      }
    }
    if (byOccasion[GiftFilter.kNoOccasion] case final List<_ListEntry> none) {
      sections.add(section('section-none', l10n.giftNoOccasion));
      addRows(GiftFilter.kNoOccasion, none);
    }

    // Lo demás de la ficha, por debajo de lo de ahora.
    int byTitle(Gift a, Gift b) =>
        a.title.toLowerCase().compareTo(b.title.toLowerCase());
    List<Gift> shownOf(List<Gift> list) {
      final ids = {for (final g in list) g.id};
      return [
        for (final g in shown)
          if (ids.contains(g.id)) g,
      ]..sort(byTitle);
    }

    final pendingBefore = shownOf(lists.pendingBefore);
    if (pendingBefore.isNotEmpty) {
      final from = {
        for (final g in pendingBefore)
          editionOf(g, full.occasionsById[g.occasionId])?.year,
      };
      sections
        ..add(
          section(
            'section-pending',
            from.length == 1 && from.single != null
                ? l10n.pendingBeforeYear(from.single!)
                : l10n.pendingBefore,
          ),
        )
        ..addAll(pendingBefore.map(giftRow));
    }
    final oldIdeas = shownOf(lists.oldIdeas);
    // El plan de un deseo no se pasa de año (pasarlo no haría nada): se ve,
    // sin la acción.
    final planIds = ref.watch(editionWorkViewProvider).planGiftIds;
    final movable = [
      for (final g in oldIdeas)
        if (!planIds.contains(g.id)) g,
    ];
    if (oldIdeas.isNotEmpty) {
      // El año al que irían: el de la próxima celebración de su ocasión.
      int? yearFor(Gift g) {
        final occasion = full.occasionsById[g.occasionId];
        return occasion == null ? null : nextDateOf(occasion, now)?.year;
      }

      final targets = {for (final g in movable) yearFor(g)};
      final all = targets.length == 1 ? targets.single : null;
      sections.add(
        item(
          'section-old-ideas',
          (index) => _entrance(
            index,
            _sectionInset(
              table,
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SectionHeader(
                    title: l10n.oldIdeasTitle,
                    trailing: l10n.giftCount(oldIdeas.length),
                    bordered: false,
                    padding: EdgeInsets.fromLTRB(
                      table ? 0 : 16,
                      14,
                      table ? 0 : 16,
                      0,
                    ),
                  ),
                  if (movable.isNotEmpty)
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: table ? 0 : 8),
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton(
                          key: const ValueKey<String>('old-ideas-all'),
                          onPressed: () =>
                              _carry({for (final g in movable) g.id}),
                          child: Text(
                            all == null
                                ? l10n.oldIdeasMoveAllNext
                                : l10n.oldIdeasMoveAll(all),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      for (final g in oldIdeas) {
        if (planIds.contains(g.id)) {
          sections.add(giftRow(g));
          continue;
        }
        final year = yearFor(g);
        sections.add(
          giftRow(
            g,
            below: Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: Semantics(
                  button: true,
                  label: l10n.oldIdeaMoveLabel(g.title),
                  excludeSemantics: true,
                  onTap: () => _carry({g.id}),
                  child: TextButton(
                    key: ValueKey<String>('old-idea-${g.id}'),
                    onPressed: () => _carry({g.id}),
                    child: Text(
                      year == null
                          ? l10n.oldIdeaMoveNext
                          : l10n.oldIdeaMove(
                              occasionWithYear(
                                l10n,
                                people,
                                full.occasionsById[g.occasionId]!,
                                year,
                              ),
                            ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      }
    }
    final delivered = shownOf(lists.delivered);
    if (delivered.isNotEmpty) {
      sections.add(
        item(
          'section-delivered',
          (index) => _entrance(
            index,
            _sectionInset(
              table,
              HighlightFlash(
                id: 'section-delivered',
                signal: _highlight,
                color: pastel,
                reveal: false,
                withSheen: false,
                child: FoldHeader(
                  key: const ValueKey<String>('fold-delivered'),
                  label: l10n.deliveredFold(delivered.length),
                  count: delivered.length,
                  open: _showDelivered,
                  onToggle: () =>
                      setState(() => _showDelivered = !_showDelivered),
                  padding: EdgeInsets.symmetric(horizontal: table ? 0 : 16),
                ),
              ),
            ),
          ),
        ),
      );
      if (_showDelivered) sections.addAll(delivered.map(giftRow));
    }
    // Lo que se acaba de entregar va a parar ahí.
    final seen = _deliveredSeen;
    if (seen != null && lists.delivered.length > seen && !fromRemote) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _highlight.highlight('section-delivered');
      });
    }
    _deliveredSeen = lists.delivered.length;

    if (table) {
      // El orden de las flechas del teclado: el de la tabla.
      final visibleGiftIds = {for (final gift in shown) gift.id};
      (_order ??= ref.read<BoardGiftCursor>(boardGiftCursorProvider)).register(
        this,
        [
          for (final s in sections)
            if (!s.id.startsWith('section-') && visibleGiftIds.contains(s.id))
              s.id,
        ],
        visible: () =>
            mounted && TickerMode.getValuesNotifier(this.context).value.enabled,
      );
    }
    // Las dos tiras cuentan lo comprado sobre el total de los regalos (precio
    // real o, si falta, el previsto): la de la persona, de todos sus regalos
    // pague quien pague; la de la casa, de lo que cuenta como gasto de casa.
    // Sin presupuesto por persona, la barra nunca pasa a rojo.
    final personTotals = budget.ofRecipientAllGivers(person.id);
    final houseTotals = budget.total;
    double fraction(BudgetTotals totals) => totals.expectedCents > 0
        ? (totals.boughtCents / totals.expectedCents).clamp(0.0, 1.0)
        : 0;
    String money(int cents) => formatCents(cents, l10n.localeName);

    final editButton = Semantics(
      button: true,
      label: l10n.personEdit,
      excludeSemantics: true,
      onTap: () => _editPerson(person),
      child: Tooltip(
        message: l10n.personEdit,
        excludeFromSemantics: true,
        child: SizedBox.square(
          dimension: 44,
          child: InkResponse(
            onTap: () => _editPerson(person),
            child: Center(
              child: StrokeIcon(AppIcons.edit, size: 22, color: t.text),
            ),
          ),
        ),
      ),
    );

    // Con dos paneles, «Añadir regalo» va en la cabecera, relleno, junto a
    // «Editar»; no hay «+» flotante. Con la letra de accesibilidad en una
    // tablet, solo el «+».
    final compactActions =
        desktop &&
        MediaQuery.textScalerOf(context).scale(16) > 32 &&
        MediaQuery.sizeOf(context).width < RegalosBreakpoints.desktop;
    final addButton = Padding(
      padding: const EdgeInsets.only(right: 4),
      child: DesktopAddGiftButton(
        key: const ValueKey<String>('add-gift-header'),
        compact: compactActions,
        onPressed: () => _addGift(person.id),
      ),
    );

    // El bloque fijo de una persona cuyos regalos este móvil no enseña.
    // Sin lista que desplazar (sin regalos, o nada con ese filtro) tampoco.
    // Mientras se espera a los regalos, la cabecera se queda como estaba.
    if (!locked &&
        !reading.pending &&
        entries.isEmpty &&
        (_foldTarget || _fabHidden.value)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _unfoldAtTop();
      });
    }
    final lockedBlock = _entrance(
      0,
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        child: SecretBlockCard(
          key: ValueKey<String>('secret-block:${person.id}'),
          name: person.name,
          colorIndex: person.colorIndex,
          web: web,
          // El bloque fijo de la propia persona (ADR 0010):
          // se llama «Sorpresas» y no dice nada de lo que
          // hay detrás.
          title: ownHidden ? l10n.surprisesTitle : null,
          // La persona de este móvil (1.0.6): en él no se
          // ven sus regalos y solo otra persona puede
          // cambiarlo. En la web, «este ordenador».
          note: ownHidden
              ? (web
                    ? l10n.ownGiftsHiddenBodyWeb(person.name)
                    : l10n.ownGiftsHiddenBody(person.name))
              : null,
        ),
      ),
    );

    // Con el bloque de la persona cerrado en este móvil (sin su clave) no se
    // le puede guardar una sorpresa, pero sí sugerirle un deseo visible: el
    // botón abre el formulario con «Visible para» fijo.
    final suggestOnly =
        locked && !ownPerson && offerAdd && canSuggest && !removed;
    final suggestButton = Padding(
      padding: const EdgeInsets.only(right: 4),
      child: DesktopAddGiftButton(
        key: const ValueKey<String>('suggest-wish-header'),
        compact: compactActions,
        label: l10n.wishSuggest,
        onPressed: () => _suggestWish(person.id),
      ),
    );

    // La persona de este dispositivo apunta sus deseos con el mismo botón.
    final wishButton = Padding(
      padding: const EdgeInsets.only(right: 4),
      child: DesktopAddGiftButton(
        key: const ValueKey<String>('add-wish-header'),
        compact: compactActions,
        label: l10n.wishAdd,
        onPressed: () => _addWish(person.id),
      ),
    );

    String? occasionName(String? id) => id == null
        ? null
        : (id == GiftFilter.kNoOccasion
              ? l10n.giftNoOccasion
              : (occasionsById[id] == null
                    ? null
                    : labels.of(occasionsById[id]!)));

    // El grupo abierto, con varios; en el panel de detalle lo dice la lista.
    final groups =
        PaneScope.roleOf(context) != PaneRole.detail &&
            ref.watch(hasSeveralGroupsProvider)
        ? watchGroups(context, ref)
        : null;
    // Con letra muy grande o en una ventana baja, una línea más desbordaba la
    // cabecera, que no se desplaza.
    final tight =
        MediaQuery.textScalerOf(context).scale(14) >= 14 * 1.5 ||
        MediaQuery.sizeOf(context).height < RegalosBreakpoints.minHeight;

    // Regalos en secreto de esta persona (el estado, si está pedida o activa)
    // y los pendientes de guardar.
    final notices = <Widget>[
      column(
        ProtectionRow(
          personId: person.id,
          onlyWhenProtected: true,
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
        ),
      ),
      column(PendingGiftsNotice(personId: person.id)),
      // Con la lista a la vista, por qué le falta algo (vacía, lo dice el
      // hueco de los regalos).
      if (entries.isNotEmpty)
        column(
          const GiftsUnavailableNote(
            // Sin poder leer no hay tarjeta debajo: los filtros no se pegan.
            padding: EdgeInsets.fromLTRB(16, 6, 16, 8),
          ),
        ),
    ];
    // La tarjeta de presupuesto y los filtros: se pliegan al bajar.
    final summary = <Widget>[
      if (history.isNotEmpty)
        narrowColumn(
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
            child: PersonModeToggle(history: showHistory, onChanged: _showMode),
          ),
        ),
      // Actualizando guarda su sitio; sin poder leer, un hueco gris no dice
      // nada y empujaría lo que sí lo explica.
      // Con los regalos ocultos, unas cifras a cero dirían que no se ha
      // gastado nada.
      if (!showHistory &&
          !hidden &&
          !(desktop && !hasAny && !reading.pending) &&
          reading != GiftsNotice.unavailable)
        narrowColumn(
          _entrance(
            0,
            Container(
              margin: const EdgeInsets.fromLTRB(16, 6, 16, 0),
              decoration: BoxDecoration(
                color: t.surface,
                borderRadius: RegalosShape.card,
              ),
              child: Sheen(
                key: _budgetSheen,
                borderRadius: RegalosShape.card,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 11, 14, 13),
                  child: GiftFigure(
                    hidden: reading.pending,
                    child: _BudgetPair(
                      person: BudgetMeter(
                        label: person.name,
                        leadLabel: l10n.budgetBought,
                        valueText: (
                          spent: money(personTotals.boughtCents),
                          planned: money(personTotals.expectedCents),
                          ofWord: l10n.budgetOf,
                        ),
                        spentOnlyLabel: personTotals.expectedCents > 0
                            ? null
                            : l10n.budgetBought,
                        fraction: fraction(personTotals),
                        semanticLabel: l10n.budgetBoughtBarLabel(
                          money(personTotals.boughtCents),
                          money(personTotals.expectedCents),
                        ),
                        barHeight: table ? 10 : 4,
                        barRadius: table ? 4 : null,
                        entrance: table,
                      ),
                      house: BudgetMeter(
                        label: l10n.budgetHouseTotal,
                        leadLabel: l10n.budgetBought,
                        valueText: (
                          spent: money(houseTotals.boughtCents),
                          planned: money(houseTotals.expectedCents),
                          ofWord: l10n.budgetOf,
                        ),
                        spentOnlyLabel: houseTotals.expectedCents > 0
                            ? null
                            : l10n.budgetBought,
                        fraction: fraction(houseTotals),
                        semanticLabel: l10n.budgetBoughtBarLabel(
                          money(houseTotals.boughtCents),
                          money(houseTotals.expectedCents),
                        ),
                        barHeight: table ? 10 : 4,
                        barRadius: table ? 4 : null,
                        entrance: table,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      // Sobre una lista que no se puede leer no hay nada que filtrar.
      if (!showHistory &&
          !(desktop && !hasAny && !reading.pending) &&
          !(reading == GiftsNotice.unavailable && entries.isEmpty))
        column(
          _entrance(
            1,
            Padding(
              // En la tabla del tablero, a 16 como el avatar, la
              // tarjeta y la tabla.
              padding: EdgeInsets.symmetric(horizontal: table ? 16 : 12),
              child: SizedBox(
                width: double.infinity,
                child: Wrap(
                  spacing: 8,
                  children: [
                    FilterPill(
                      label: l10n.filtersButton,
                      icon: AppIcons.filter,
                      haptic: false,
                      onTap: _openFilters,
                    ),
                    if (_filter.occasionId != null) ...[
                      FilterPill(
                        label: occasionName(_filter.occasionId) ?? '',
                        selected: true,
                        trailingIcon: AppIcons.close,
                        semanticLabel: l10n.filterRemove(
                          occasionName(_filter.occasionId) ?? '',
                        ),
                        onTap: () => setState(
                          () => _filter = _filter.copyWith(clearOccasion: true),
                        ),
                      ),
                    ],
                    if (_filter.giverId != null) ...[
                      FilterPill(
                        label: giverNameFor(l10n, givers[_filter.giverId]),
                        selected: true,
                        trailingIcon: AppIcons.close,
                        semanticLabel: l10n.filterRemove(
                          giverNameFor(l10n, givers[_filter.giverId]),
                        ),
                        onTap: () => setState(
                          () => _filter = _filter.copyWith(clearGiver: true),
                        ),
                      ),
                    ],
                    if (_filter.status != null) ...[
                      StatusChip(
                        status: _filter.status!.visualStatus,
                        selected: true,
                        onTap: () => setState(
                          () => _filter = _filter.copyWith(clearStatus: true),
                        ),
                      ),
                    ],
                    FilterPill(
                      label: l10n.filterNeedsBuy,
                      selected: _filter.needsBuy,
                      onTap: () => setState(
                        () => _filter = _filter.copyWith(
                          needsBuy: !_filter.needsBuy,
                        ),
                      ),
                    ),
                    FilterPill(
                      label: l10n.filterNeedsWrap,
                      selected: _filter.needsWrap,
                      onTap: () => setState(
                        () => _filter = _filter.copyWith(
                          needsWrap: !_filter.needsWrap,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
    ];
    // Lo de debajo del nombre: en la cabecera o, con poco alto, en la lista.
    final subtitle = locked
        ? (age == null && wishEntries.isEmpty
              ? null
              : DotLine(
                  style: t.styles.meta,
                  parts: [
                    if (age != null) DotPart(age),
                    if (wishEntries.isNotEmpty)
                      DotPart(l10n.wishCount(wishEntries.length)),
                  ],
                ))
        : !canAdd
        // Quien solo regala (1.0.6): sin cuenta de regalos.
        ? DotLine(
            style: t.styles.meta,
            parts: [
              if (age != null) DotPart(age),
              DotPart(l10n.personNoGiftsLabel),
            ],
          )
        : reading.pending && gifts.isEmpty
        // Sin la cifra: lo que hay en su sitio.
        ? _pendingSubtitle(
            l10n,
            t,
            age: age,
            slot: giftsSlotText(
              l10n,
              reading,
              reconnect: ref.watch(giftsReconnectProvider),
            ),
            wishText: freeWishes == 0 ? null : l10n.wishCount(freeWishes),
          )
        : _Subtitle(
            age: age,
            count: onlyOldIdeas ? lists.oldIdeas.length : current.length,
            // Solo quedan ideas de otro año: no es «Sin regalos».
            text: hidden
                ? l10n.giftsHiddenTitle
                : onlyOldIdeas
                ? l10n.personOldIdeasCount(lists.oldIdeas.length)
                : l10n.giftCount(current.length),
            // Los deseos sin coger, aparte de los regalos.
            wishText: freeWishes == 0 ? null : l10n.wishCount(freeWishes),
          );
    // «Todo comprado» no se dice mientras falte algo por leer.
    final complete = completion.complete && !reading.pending;
    final completionLine = completion.total > 0 && completion.occasion != null
        ? GiftFigure(
            hidden: reading.pending,
            child: _CompletionLine(
              completion: completion,
              ideas: ref
                  .watch(editionCompletionIdeasProvider(person.id))
                  .where((g) => g.occasionId == completion.occasion!.id)
                  .length,
              occasionName: _completionName(
                l10n,
                labels.of(completion.occasion!),
                completion.occasion!,
                now,
                lists.pendingBefore,
              ),
            ),
          )
        : null;
    // Sin nada que enseñar y sin poder decir que no hay nada: el hueco de los
    // regalos dice qué pasa.
    final waiting = reading.pending && entries.isEmpty;
    // Los avisos de encima de la lista (regalos en secreto, pendientes de
    // guardar): suman alto.
    final notice =
        reading == GiftsNotice.unavailable && entries.isNotEmpty ||
        !locked &&
            ((ref.watch(protectionAvailableProvider) &&
                    (ref
                            .watch(giftRecipientAccessProvider)
                            .value
                            ?.any(
                              (a) =>
                                  a.recipient.id == widget.recipientId &&
                                  a.isProtected,
                            ) ??
                        false)) ||
                hasPendingGiftsNotice(ref, widget.recipientId));
    // Lo que se ve depende del alto que hay: si cambia sin cambiar de forma
    // (el teclado de una hoja de encima) no se reconstruye nada.
    (bool, bool, bool)? shape;
    late Widget page;

    return Scaffold(
      // El «+» se queda a 16 del borde derecho de la columna, no del panel.
      // Con dos paneles no hay «+»: «Añadir regalo» va en la cabecera.
      floatingActionButtonLocation: ContentFabLocation(columnWidth),
      floatingActionButton:
          desktop ||
              (locked && !ownPerson && !suggestOnly) ||
              !offerAdd ||
              (removed && ownPerson)
          ? null
          : ValueListenableBuilder<bool>(
              valueListenable: _fabHidden,
              builder: (context, hiddenByScroll, child) =>
                  ContentFloatingButton(
                    // Con navegación accesible (lector de pantalla, teclado)
                    // el «+» no se esconde: tendría que aparecer para llegar
                    // a él.
                    hidden:
                        hiddenByScroll &&
                        !MediaQuery.accessibleNavigationOf(context),
                    child: child!,
                  ),
              // El nombre lo lleva el propio nodo del botón, no solo la ayuda
              // flotante: el lector de pantalla no debe oír «Botón» a secas
              // (QA 1.0.7, m4).
              child: Semantics(
                button: true,
                label: suggestOnly
                    ? l10n.wishSuggest
                    : (ownPerson ? l10n.wishAdd : l10n.giftAdd),
                excludeSemantics: true,
                onTap: () => suggestOnly
                    ? _suggestWish(person.id)
                    : (ownPerson ? _addWish(person.id) : _addGift(person.id)),
                child: FloatingActionButton(
                  heroTag: null,
                  tooltip: suggestOnly
                      ? l10n.wishSuggest
                      : (ownPerson ? l10n.wishAdd : l10n.giftAdd),
                  onPressed: () => suggestOnly
                      ? _suggestWish(person.id)
                      : (ownPerson ? _addWish(person.id) : _addGift(person.id)),
                  child: StrokeIcon(
                    AppIcons.plus,
                    size: 26,
                    color: t.onFill,
                    strokeWidth: 2.4,
                  ),
                ),
              ),
            ),
      body: StaggerScope(
        color: t.bg,
        // En dos paneles el detalle ya cambia con su propio eje: no repite
        // la entrada escalonada.
        animate: PaneScope.roleOf(context) != PaneRole.detail,
        child: GiftsAnnouncer(
          // Con solo deseos a la vista, el aviso va en la cabecera.
          enabled: gifts.isEmpty && entries.isNotEmpty,
          child: SafeArea(
            bottom: false,
            child: LayoutBuilder(
              builder: (_, room) {
                final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
                if (_room == null || View.of(context).viewInsets.bottom == 0) {
                  _room = room.maxHeight;
                }
                final height = _room!;
                final needed = _roomNeeded(
                  scale,
                  width: room.maxWidth,
                  notice: notice,
                  // Con letra grande el grupo va donde «Personas»: no suma.
                  groupLine: groups != null && !(tight && onBack != null),
                  history: history.isNotEmpty,
                );
                final short = !desktop && height < needed;
                // En el panel de detalle de una tablet con letra grande y la
                // ventana baja: la lista se quedaba sin sitio. Aquí se mira la
                // ventana, no la página, y el panel es más estrecho: un margen.
                final window = MediaQuery.sizeOf(context).height;
                final cramped =
                    short ||
                    desktop && isLargeText(context) && window < needed + 60;
                // Ni la cabecera deja sitio: también ella baja a la lista. En
                // horizontal con la letra muy grande, con ella fija no cabía
                // entera ni una fila de regalo.
                final tiny =
                    short && height < 132 + (scale > 2 ? 75 : 30) * scale;
                // Lo de debajo del nombre baja con lo demás cuando la cabecera
                // tiene que quedarse corta.
                final slim = short || cramped && window < 280 * scale;
                // La cabecera solo se pliega en una sola columna (móvil y
                // tablet vertical) y con una lista que se desplace. Con poco
                // alto no hay nada que plegar: va todo en la lista.
                _foldEnabled = !desktop && !locked && !short;
                if (!_foldEnabled && _fold.value != 0) {
                  WidgetsBinding.instance.addPostFrameCallback(
                    (_) => _setFolded(false),
                  );
                }
                final laidOut = (cramped && !locked, tiny);
                if (_laidOut != null && _laidOut != laidOut) {
                  _keepPlace(wasInList: _laidOut!.$1, isInList: laidOut.$1);
                }
                _laidOut = laidOut;
                if (shape == (slim, cramped, tiny)) return page;
                shape = (slim, cramped, tiny);
                // Dónde va el grupo, con varios: en su línea encima de la
                // cabecera; con la letra grande o una ventana baja, donde
                // «Personas»; y si la cabecera tiene que quedarse corta, lo
                // primero de la lista.
                final groupInHeader = !slim && tight && onBack != null
                    ? groups?.open.name
                    : null;
                final header = ScreenHeader(
                  eyebrow: onBack == null || slim
                      ? null
                      : groupInHeader ?? l10n.navPeople,
                  eyebrowSemanticsLabel: groupInHeader == null
                      ? null
                      : l10n.groupsNameLabelSemantics(groupInHeader),
                  title: person.name,
                  folded: _fold,
                  subtitleWidget: slim ? null : subtitle,
                  footer: slim ? null : completionLine,
                  onBack: onBack,
                  keepBackInPane: onBack != null,
                  backLabel: onBack == null
                      ? null
                      : l10n.backTo(_originName(l10n)),
                  // El avatar vuela desde la fila de Personas; la cabecera no se
                  // escalona (el título entra con la pantalla).
                  leading: CompletionAvatar(
                    avatarSize: 46,
                    fraction: completion.total == 0
                        ? 0
                        : completion.bought / completion.total,
                    complete: complete,
                    celebration: _celebration,
                    quiet: _quiet,
                    showRing:
                        completion.total > 0 &&
                        !(reading.pending && completion.complete),
                    // En el tablero de la web, el avatar de la barra lateral
                    // vuela hasta aquí (`FlightTarget`); en el resto no hay
                    // salida pendiente y no hace nada.
                    child: FlightTarget(
                      flightKey: AvatarHero.flightKeyFor(person.id),
                      ghost: (context, size) => PersonAvatar(
                        name: person.name,
                        colorIndex: person.colorIndex,
                        size: size.shortestSide,
                      ),
                      child: AvatarHero(
                        personId: person.id,
                        name: person.name,
                        colorIndex: person.colorIndex,
                        size: 46,
                      ),
                    ),
                  ),
                  actions: [
                    if (desktop && !locked && !ownPerson && offerAdd) addButton,
                    if (desktop && suggestOnly) suggestButton,
                    if (desktop && ownPerson && offerAdd && !removed)
                      wishButton,
                    editButton,
                  ],
                );
                // Lo que baja dentro de la lista y se desplaza con las filas.
                final underName = <Widget>[
                  if (tiny) column(header),
                  if (slim &&
                      (groups != null ||
                          subtitle != null ||
                          completionLine != null))
                    column(
                      _ScrolledSummary(
                        groups: groups,
                        subtitle: subtitle,
                        completionLine: completionLine,
                      ),
                    ),
                ];
                final top = cramped && !locked
                    ? Column(
                        key: _topKey,
                        children: [...underName, ...notices, ...summary],
                      )
                    : null;
                if (top != null) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    final size = _topKey.currentContext?.size;
                    if (size != null) {
                      _topExtent = size.height;
                    }
                  });
                }
                Widget scrolling(Widget child) => top == null
                    ? child
                    : ContentListView(
                        maxWidth: columnWidth,
                        padding: const EdgeInsets.only(bottom: 88),
                        children: [top, child],
                      );
                return page = Column(
                  children: [
                    if (!tiny)
                      column(
                        slim || groupInHeader != null
                            ? header
                            : WithGroupName(child: header),
                      ),
                    if (locked && entries.isEmpty && ownHidden)
                      // La lista de deseos vacía de la propia persona: el bloque fijo
                      // arriba y, debajo, el vacío de siempre con su acción. Todo en
                      // una lista: con letra grande o en horizontal se desplaza.
                      Expanded(
                        child: ContentListView(
                          maxWidth: columnWidth,
                          padding: const EdgeInsets.only(bottom: 88),
                          children: [
                            ...underName,
                            lockedBlock,
                            const SizedBox(height: 16),
                            if (reading.pending)
                              const GiftsPending()
                            else
                              StaggerItem(
                                index: 1,
                                child: EmptyState(
                                  // Quitado del grupo, sus deseos pueden
                                  // estar y no verse: no se dice que no hay.
                                  icon: removed
                                      ? SettingsIcons.cloudOff
                                      : tablerStar,
                                  color: t.bg,
                                  title: removed
                                      ? l10n.wishHiddenTitle
                                      : l10n.wishEmptyTitle,
                                  message: removed
                                      ? l10n.giftsHiddenBody
                                      : l10n.wishEmptyMessage,
                                  action: removed
                                      ? null
                                      : DesktopAddGiftButton(
                                          key: const ValueKey<String>(
                                            'empty-wish-add',
                                          ),
                                          label: l10n.wishAdd,
                                          onPressed: () => _addWish(person.id),
                                        ),
                                ),
                              ),
                          ],
                        ),
                      )
                    else if (locked)
                      Expanded(
                        child: ContentListView(
                          maxWidth: columnWidth,
                          padding: const EdgeInsets.only(bottom: 88),
                          children: [
                            ...underName,
                            lockedBlock,
                            if (entries.isNotEmpty)
                              AnimatedRows(
                                rows: sections,
                                deleted: ref.watch(recentlyDeletedProvider),
                                quiet: fromRemote,
                                onDeletedGone: (id) => ref
                                    .read(recentlyDeletedProvider.notifier)
                                    .clear(id),
                              ),
                          ],
                        ),
                      )
                    else ...[
                      if (!cramped) ...[
                        ...notices,
                        FoldBox(
                          key: _foldKey,
                          folded: _fold,
                          child: Column(children: summary),
                        ),
                      ],
                      Expanded(
                        child: FadeTransition(
                          opacity: _modeFade.opacity,
                          child: showHistory
                              ? ContentListView(
                                  key: const ValueKey<String>('person-history'),
                                  maxWidth: columnWidth,
                                  padding: const EdgeInsets.only(bottom: 88),
                                  children: [
                                    ?top,
                                    if (lists.pendingBefore.isNotEmpty)
                                      Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                          16,
                                          4,
                                          16,
                                          4,
                                        ),
                                        child: TextButton(
                                          onPressed: () => _showMode(false),
                                          child: Text(
                                            l10n.historyStillPending(
                                              lists.pendingBefore.length,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ...historyChildren(
                                      context,
                                      history: history,
                                      year: history.containsKey(_historyYear)
                                          ? _historyYear!
                                          : historyStartYear(history, now),
                                      onYear: (year) {
                                        _yearFade.run(context);
                                        setState(() => _historyYear = year);
                                      },
                                      fade: _yearFade.opacity,
                                      people: people,
                                      rowOf: (g) => _row(
                                        context,
                                        g,
                                        givers,
                                        people,
                                        l10n,
                                        desktop,
                                        status: g.status,
                                        statusEditable: false,
                                        planRow: planRowOf[g.id],
                                        reader: reader,
                                      ),
                                    ),
                                  ],
                                )
                              : StateSwitcher(
                                  // Con el presupuesto dentro de la lista no hay fundido
                                  // hacia un estado sin filas ni desde él: las dos copias
                                  // compartirían la tarjeta y su clave.
                                  key: ValueKey<String>(
                                    top == null ||
                                            (hasAny && entries.isNotEmpty)
                                        ? ''
                                        : (waiting
                                              ? 'waiting'
                                              : (hasAny
                                                    ? 'no-results'
                                                    : 'empty')),
                                  ),
                                  stateKey: waiting
                                      ? 'waiting'
                                      : !hasAny
                                      ? 'empty'
                                      : (entries.isEmpty
                                            ? 'no-results'
                                            : 'list'),
                                  child: waiting
                                      ? scrolling(const GiftsPending())
                                      : !hasAny
                                      ? (desktop
                                            ? column(
                                                _EmptyPerson(
                                                  title: hidden
                                                      ? l10n.giftsHiddenTitle
                                                      : l10n.giftsEmptyTitle(
                                                          person.name,
                                                        ),
                                                  message: hidden
                                                      ? l10n.giftsHiddenBody
                                                      : canAdd
                                                      ? l10n.giftsEmptyMessage
                                                      : l10n.giftsEmptyOnlyGivesMessage,
                                                  occasions: [
                                                    for (final next
                                                        in ref
                                                            .watch(
                                                              upcomingOccasionsProvider,
                                                            )
                                                            .where(
                                                              (n) =>
                                                                  n.occasion.recipientId ==
                                                                      null ||
                                                                  n.occasion.recipientId ==
                                                                      person.id,
                                                            )
                                                            .take(
                                                              offerAdd ? 3 : 0,
                                                            ))
                                                      (
                                                        id: next.occasion.id,
                                                        label: labels.of(
                                                          next.occasion,
                                                        ),
                                                        date: shortDate(
                                                          next.date,
                                                          l10n.localeName,
                                                        ),
                                                      ),
                                                  ],
                                                  onAdd: offerAdd
                                                      ? () =>
                                                            _addGift(person.id)
                                                      : null,
                                                  onAddFor: (id) => _addGift(
                                                    person.id,
                                                    occasionId: id,
                                                  ),
                                                ),
                                              )
                                            : scrolling(
                                                EmptyState(
                                                  // Apaisado, más ancho: menos líneas.
                                                  maxWidth: top == null
                                                      ? 320
                                                      : 480,
                                                  icon: hidden
                                                      ? SettingsIcons.cloudOff
                                                      : AppIcons.people,
                                                  color: t.bg,
                                                  title: hidden
                                                      ? l10n.giftsHiddenTitle
                                                      : l10n.giftsEmptyTitle(
                                                          person.name,
                                                        ),
                                                  message: hidden
                                                      ? l10n.giftsHiddenBody
                                                      : canAdd
                                                      ? l10n.giftsEmptyMessage
                                                      : l10n.giftsEmptyOnlyGivesMessage,
                                                ),
                                              ))
                                      : entries.isEmpty
                                      ? scrolling(
                                          Center(
                                            child: Column(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Text(
                                                  l10n.filterNoResults,
                                                  style: t.styles.body,
                                                ),
                                                TextButton(
                                                  onPressed: () => setState(
                                                    () => _filter =
                                                        const GiftFilter(),
                                                  ),
                                                  child: Text(l10n.filterClear),
                                                ),
                                              ],
                                            ),
                                          ),
                                        )
                                      : _TableFrame(
                                          enabled: table,
                                          withData: {
                                            if (shown.any(
                                              (g) => _filled(g.store),
                                            ))
                                              BoardColumn.store,
                                            if (shown.any(
                                              (g) => _filled(g.size),
                                            ))
                                              BoardColumn.size,
                                            if (shown.any(
                                              (g) =>
                                                  _filled(g.note) ||
                                                  _filled(g.requestNote) ||
                                                  g.requestedBy != null,
                                            ))
                                              BoardColumn.note,
                                            if (shown.any(
                                              (g) => _filled(g.url),
                                            ))
                                              BoardColumn.link,
                                          },
                                          child: _list(
                                            noticeRoom:
                                                !desktop &&
                                                lists.delivered.isNotEmpty,
                                            table: table,
                                            columnWidth: columnWidth,
                                            rows: sections,
                                            quiet: fromRemote,
                                            header: top,
                                            footer:
                                                desktop &&
                                                    offerAdd &&
                                                    !ownPerson
                                                ? _AddGiftInline(
                                                    onTap: () =>
                                                        _addGift(person.id),
                                                  )
                                                : null,
                                          ),
                                        ),
                                ),
                        ),
                      ),
                    ],
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  /// La línea bajo el nombre sin la cifra de regalos, que no se sabe: en su
  /// sitio, «Actualizando…» o «No disponible» (y nada mientras se espera,
  /// guardando la línea).
  static Widget _pendingSubtitle(
    AppLocalizations l10n,
    RegalosTokens t, {
    required String? age,
    required String slot,
    required String? wishText,
  }) {
    final parts = <String>[?age, if (slot.isNotEmpty) slot, ?wishText];
    return DotLine(
      style: t.styles.meta,
      parts: [
        for (final part in parts.isEmpty ? const ['\u00A0'] : parts)
          DotPart(part),
      ],
    );
  }

  /// La lista principal. Es perezosa: solo construye las filas que se ven.
  Widget _list({
    required bool table,
    required double columnWidth,
    required List<AnimatedRowItem> rows,
    required bool quiet,
    required Widget? header,
    required Widget? footer,
    required bool noticeRoom,
  }) {
    final padding = EdgeInsets.only(
      bottom:
          (noticeRoom ? deliveryNoticeRoom(context) : 88) +
          ref.watch(wishNoticeInsetProvider),
    );
    final deleted = ref.watch(recentlyDeletedProvider);
    void gone(String id) =>
        ref.read(recentlyDeletedProvider.notifier).clear(id);
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: _onListMetrics,
      child: ContentSliverView(
        controller: _scroll,
        maxWidth: columnWidth,
        padding: padding,
        semanticChildCount:
            rows.length + (header == null ? 0 : 1) + (footer == null ? 0 : 1),
        slivers: [
          if (header != null) SliverToBoxAdapter(child: header),
          SliverAnimatedRows(
            rows: rows,
            deleted: deleted,
            quiet: quiet,
            onDeletedGone: gone,
            highlight: _highlight,
            reveal: table
                ? _cursorReveal ??= BoardCursorReveal(
                    ref.read(boardGiftCursorProvider),
                  )
                : null,
          ),
          if (footer != null) SliverToBoxAdapter(child: footer),
        ],
      ),
    );
  }

  /// La fila de un deseo que nadie ha cogido (o de uno propio).
  Widget _wishRow(
    BuildContext context,
    WishEntry entry,
    AppLocalizations l10n, {
    required bool table,
    required AccentPalette palette,
    required bool columns,
  }) {
    final wish = entry.wish;
    final actions = entry.actions;
    final detail = [
      if (wish.size != null) l10n.giftSizeLine(wish.size!),
      ?wish.description,
    ].join(' · ');
    return Builder(
      builder: (rowContext) => WishRow(
        accent: palette,
        columnsFrom: columns ? kGiftColumnsFrom : null,
        title: wish.title,
        detail: detail.isEmpty ? null : detail,
        // La persona nunca ve estado; quien abre el bloque, que está libre.
        stateText: actions.isOwner || actions.state == null
            ? null
            : l10n.wishAvailableNote,
        actionLabel: actions.canClaim ? l10n.wishClaim : null,
        // El contexto de la fila: si el aviso de un fallo la taparía, la lista
        // sube hasta dejarla a la vista.
        onAction: actions.canClaim
            ? () => claimWishFlow(context, ref, wish, rowContext: rowContext)
            : null,
        onTap: actions.canEdit
            ? () => _editWish(wish)
            : () => openWishDetail(
                context,
                person: wish.recipientId,
                wishId: wish.id,
              ),
        table: table,
      ),
    );
  }

  Widget _row(
    BuildContext context,
    Gift gift,
    Map<String, Giver> givers,
    Map<String, Recipient> people,
    AppLocalizations l10n,
    bool desktop, {
    required GiftStatus status,
    required bool statusEditable,
    bool table = false,
    bool bordered = true,
    WishPlanRow? planRow,
    String? reader,
  }) {
    // El plan de un deseo que cogió otra persona se ve y no se toca: ni con
    // el toque, ni con la pulsación larga, ni con accesibilidad.
    final VoidCallback? advance = statusEditable
        ? () => advanceGiftStatus(context, ref, gift)
        : null;
    final VoidCallback? pick = statusEditable
        ? () => showGiftStatusPicker(context, ref, gift)
        : null;
    final giver = gift.giverId == null ? null : givers[gift.giverId];
    // Un deseo que alguien ha cogido: se marca como deseo y dice en qué
    // punto está (cogido, dos reservas o quitado de la lista).
    final planNote = wishPlanNoteText(l10n, planRow, gift.id, people, reader);
    final planWarning = planRow?.state == WishPlanState.conflictingClaims;
    final by = gift.requestedBy;
    // La web (1.0.6): cambios en un regalo en secreto que el móvil de su
    // persona aún no ha recogido. En el móvil, siempre vacío.
    final pending = ref
        .read(visiblePendingSecretGiftIdsProvider)
        .contains(gift.id);
    final requester = switch (by) {
      RequestedByRecipient(:final recipientId) => people[recipientId]?.name,
      RequestedByName(:final name) => name,
      null => null,
    };
    final noteParts = <String>[
      ?planNote,
      if (requester != null) l10n.giftRequestedBy(requester),
      ?gift.requestNote,
      if (gift.size != null) l10n.giftSizeLine(gift.size!),
    ];
    if (table) {
      final noteTable = <String>[
        ?planNote,
        if (requester != null) l10n.giftRequestedBy(requester),
        ?gift.requestNote,
        ?gift.note,
      ];
      return BoardGiftTableRow(
        giftId: gift.id,
        name: gift.title,
        status: status.visualStatus,
        giverName: giverNameFor(l10n, giver),
        giverColorIndex: giver?.colorIndex,
        price: giftPriceText(l10n, gift),
        store: gift.store,
        size: gift.size,
        note: noteTable.isEmpty ? null : noteTable.join(' · '),
        url: gift.url,
        tags: [
          if (planRow != null) l10n.wishTag,
          if (pending) l10n.webSecretsPending,
          // Un deseo cogido lleva solo «Deseo» (QA 1.0.7, m2).
          if (gift.surprise && planRow == null) l10n.giftTagSurprise,
          if (by != null) l10n.giftTagRequest,
        ],
        tagHints: {
          if (pending) l10n.webSecretsPending: l10n.webSecretsPendingLong,
        },
        onTap: () {
          ref.read(boardGiftCursorProvider).set(gift.id);
          _openEditor(gift: gift);
        },
        onStatusTap: advance,
        onStatusLongPress: pick,
      );
    }
    final linkHost = gift.url == null ? null : userLinkHost(gift.url!);
    return GiftRow(
      bordered: bordered,
      columnsFrom: desktop ? kGiftColumnsFrom : null,
      name: gift.title,
      giverName: giverNameFor(l10n, giver),
      giverColorIndex: giver?.colorIndex,
      status: status.visualStatus,
      price: giftPriceText(l10n, gift),
      note: noteParts.isEmpty ? null : noteParts.join(' · '),
      noteWarning: planWarning,
      tags: [
        if (planRow != null) l10n.wishTag,
        if (pending) l10n.webSecretsPending,
        if (gift.surprise && planRow == null) l10n.giftTagSurprise,
        if (by != null) l10n.giftTagRequest,
      ],
      tagHints: {
        if (pending) l10n.webSecretsPending: l10n.webSecretsPendingLong,
      },
      linkHost: linkHost,
      linkLabel: linkHost == null ? null : '${l10n.giftLinkOpen}: $linkHost',
      onLinkTap: gift.url == null
          ? null
          : () => openGiftLink(context, ref, gift.url!),
      onTap: () => _openEditor(gift: gift),
      onStatusTap: advance,
      onStatusLongPress: pick,
    );
  }
}

bool _filled(String? text) => text != null && text.trim().isNotEmpty;

/// [row] y, si la hay, su acción debajo.
Widget _below(Widget? below, Widget row) => below == null
    ? row
    : Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [row, below],
      );

/// Una fila de la lista de la persona: un regalo o un deseo.
class _ListEntry {
  const _ListEntry.gift(Gift this.gift) : wish = null;
  const _ListEntry.wish(WishEntry this.wish) : gift = null;

  final Gift? gift;
  final WishEntry? wish;

  String get title => gift?.title ?? wish!.wish.title;

  String? get occasionId => gift?.occasionId ?? wish?.wish.occasionId;
}

/// Si este móvil sabe que nadie ha cogido el deseo: no es propio y su bloque,
/// abierto, lo da por libre.
bool _isFree(WishEntry entry) =>
    !entry.actions.isOwner && entry.actions.state == WishPlanState.available;

/// Un deseo con la forma de un regalo sin estado propio, solo para pasar los
/// filtros de la lista (ocasión, y los demás como una idea sin asignar).
Gift _wishAsGift(Wish wish) => Gift(
  id: wish.id,
  recipientId: wish.recipientId,
  title: wish.title,
  occasionId: wish.occasionId,
  status: GiftStatus.idea,
  rawStatus: GiftStatus.idea.name,
  size: wish.size,
  surprise: false,
  year: wish.year,
);

/// Un bloque que entra ([StaggerItem]) con su pintado guardado por dentro: la
/// entrada solo mueve y funde la capa, no lo repinta en cada fotograma.
Widget _entrance(int index, Widget child) =>
    StaggerItem(index: index, child: child);

/// En la tabla del tablero, las cabeceras de sección van inset 16 por cada
/// lado: su filete y su texto quedan a la altura de los de las filas y del
/// título de la pantalla.
Widget _sectionInset(bool table, Widget child) => table
    ? Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: child)
    : child;

/// El ancho máximo de la tarjeta de gastos sobre la tabla del tablero.
const double _kBudgetCardMax = 1200;

/// El ancho de fila de regalo desde el que el detalle de escritorio pone las
/// filas en columnas.
const double kGiftColumnsFrom = 720;

/// La última fila de la lista de regalos de escritorio: «Añadir regalo» en
/// línea.
class _AddGiftInline extends StatelessWidget {
  const _AddGiftInline({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    return Semantics(
      button: true,
      label: l10n.giftAdd,
      excludeSemantics: true,
      onTap: onTap,
      child: PointerSurface(
        radius: BorderRadius.zero,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            height: 52,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  StrokeIcon(
                    AppIcons.plus,
                    size: 18,
                    color: t.ink,
                    strokeWidth: 2.2,
                  ),
                  const SizedBox(width: 12),
                  Text(
                    l10n.giftAdd,
                    style: t.styles.label.copyWith(color: t.ink),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// El bloque de una persona sin regalos en el detalle de escritorio: arriba, a
/// la izquierda y a 32 de la cabecera (no flota en el centro del panel). El
/// título, una frase, «Añadir regalo» y sus próximas ocasiones como botones
/// que abren el editor con la ocasión puesta.
class _EmptyPerson extends StatelessWidget {
  const _EmptyPerson({
    required this.title,
    required this.message,
    required this.occasions,
    required this.onAdd,
    required this.onAddFor,
  });

  final String title;
  final String message;
  final List<({String id, String label, String date})> occasions;
  final VoidCallback? onAdd;
  final ValueChanged<String> onAddFor;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 32, 16, 24),
      child: Align(
        alignment: AlignmentDirectional.topStart,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(
                  title,
                  style: t.styles.rowTitle.copyWith(
                    fontSize: 18,
                    height: 24 / 18,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                message,
                style: t.styles.body.copyWith(color: t.textSecondary),
              ),
              if (onAdd != null) ...[
                const SizedBox(height: 16),
                DesktopAddGiftButton(onPressed: onAdd!),
              ],
              if (occasions.isNotEmpty) ...[
                const SizedBox(height: 28),
                Text(l10n.giftsEmptyOccasionsHint, style: t.styles.meta),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final o in occasions)
                      OutlinedButton(
                        onPressed: () => onAddFor(o.id),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(44, 44),
                          foregroundColor: t.text,
                          side: BorderSide(color: t.controlBorder),
                          shape: const RoundedRectangleBorder(
                            borderRadius: RegalosShape.button,
                          ),
                        ),
                        child: Text('${o.label} · ${o.date}'),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Con poco alto, lo que era la cabecera bajo el nombre, ya dentro de la
/// lista. El grupo comparte línea con la edad y la cuenta: en una línea
/// propia, con la letra grande el primer regalo quedaba a más de un gesto.
class _ScrolledSummary extends StatelessWidget {
  const _ScrolledSummary({this.groups, this.subtitle, this.completionLine});

  final GroupsViewData? groups;
  final Widget? subtitle;
  final Widget? completionLine;

  /// Desde este ancho caben los dos en una línea.
  static const double _inlineWidth = 480;

  /// Lo de debajo del nombre; con un solo grupo, esto es todo.
  Widget _lines(List<Widget> children) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 2),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final groups = this.groups;
    if (groups == null) return _lines([?subtitle, ?completionLine]);
    return LayoutBuilder(
      builder: (_, room) {
        final inline = room.maxWidth >= _inlineWidth;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (inline)
              Row(
                children: [
                  Flexible(child: GroupNameLabel(data: groups)),
                  if (subtitle case final subtitle?)
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: room.maxWidth / 2),
                      child: Padding(
                        padding: const EdgeInsets.only(right: 16),
                        child: subtitle,
                      ),
                    ),
                ],
              )
            else
              GroupNameLabel(data: groups),
            if (completionLine != null || (!inline && subtitle != null))
              _lines([if (!inline) ?subtitle, ?completionLine]),
          ],
        );
      },
    );
  }
}

/// El subtítulo de la cabecera («7 años · 4 regalos»), con la cifra de
/// regalos rodando cuando cambia.
class _Subtitle extends StatelessWidget {
  const _Subtitle({
    required this.age,
    required this.count,
    required this.text,
    this.wishText,
  });

  final String? age;
  final int count;
  final String text;

  /// «4 deseos», tras los regalos, o `null` si no hay ninguno sin coger.
  final String? wishText;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    // La primera línea del resumen: «3 años · 10 regalos · 5 deseos», con el
    // separador siempre al final de un trozo y nunca al principio de línea.
    return DotLine(
      style: t.styles.meta,
      parts: [
        if (age != null) DotPart(age!),
        // Sin regalos pero con deseos: solo «4 deseos», sin «Sin regalos ·»
        // (decisión de Daniel, 26-11, QA 1.0.7 m11).
        if (count == 0 && wishText != null)
          DotPart(wishText!)
        else ...[
          DotPart(text, rollValue: count),
          if (wishText != null) DotPart(wishText!),
        ],
      ],
    );
  }
}

/// El nombre de la ocasión en la línea de lo comprado. Justo después de
/// celebrarla, o con algo suyo de antes aún sin entregar, «Navidad» a secas
/// podría ser cualquiera de las dos: lleva el año.
String _completionName(
  AppLocalizations l10n,
  String name,
  Occasion occasion,
  DateTime now,
  List<Gift> pendingBefore,
) {
  final next = nextDateOf(occasion, now)?.year;
  if (next == null) return name;
  final ambiguous =
      currentEditionYear(occasion, now) != next ||
      pendingBefore.any((g) => g.occasionId == occasion.id);
  return ambiguous ? l10n.occasionOfYear(name, next) : name;
}

/// «Reyes · 2 de 3 comprados», o «Todo comprado para Reyes» cuando la persona
/// está completa. Al completarse, el viejo sale subiendo y el nuevo entra.
class _CompletionLine extends StatelessWidget {
  const _CompletionLine({
    required this.completion,
    required this.occasionName,
    required this.ideas,
  });

  final PersonCompletion completion;
  final String occasionName;

  /// Las ideas de la misma celebración, que no cuentan para completarla.
  final int ideas;

  /// «Reyes · 2 de 3 comprados» en dos trozos (la ocasión y la cuenta), para
  /// que, si no cabe, corte entre ellos con el «·» al final del primero.
  Widget _progress(AppLocalizations l10n, RegalosTokens t) {
    final full = l10n.personCompletionProgress(
      occasionName,
      completion.bought,
      completion.total,
    );
    const separator = ' · ';
    final split =
        full.startsWith(occasionName) &&
        full.startsWith(separator, occasionName.length);
    return DotLine(
      style: t.styles.meta,
      parts: split
          ? [
              DotPart(occasionName),
              DotPart(
                full.substring(occasionName.length + separator.length),
                rollValue: completion.bought,
              ),
            ]
          : [
              DotPart(
                full,
                rollValue: completion.bought,
                rollSearchFrom: occasionName.length,
              ),
            ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final done = completion.complete;
    return ValueSwitcher(
      dy: 5,
      child: done
          ? Text(
              ideas == 0
                  ? l10n.personCompletionDone(occasionName)
                  : l10n.personCompletionDoneIdeas(occasionName, ideas),
              key: const ValueKey('completion-done'),
              style: t.styles.metaStrong.copyWith(
                color: t.ink,
                fontWeight: FontWeight.w600,
              ),
            )
          : KeyedSubtree(
              key: const ValueKey('completion-progress'),
              child: _progress(l10n, t),
            ),
    );
  }
}

/// Hoja con los filtros de ocasión, quién regala y estado.
class _FiltersSheet extends ConsumerStatefulWidget {
  const _FiltersSheet({required this.initial, required this.onChanged});

  final GiftFilter initial;
  final ValueChanged<GiftFilter> onChanged;

  @override
  ConsumerState<_FiltersSheet> createState() => _FiltersSheetState();
}

class _FiltersSheetState extends ConsumerState<_FiltersSheet> {
  late GiftFilter _filter = widget.initial;

  void _set(GiftFilter f) {
    setState(() => _filter = f);
    widget.onChanged(f);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final occasions = ref.watch(occasionsProvider);
    final labels = OccasionLabels(
      l10n,
      ref.watch(familyFullViewProvider).recipientsById,
    );
    final view = ref.watch(familyViewProvider);
    final givers = view.givers;
    // Los adornos de las celdas: un icono, «cualquiera» y «sin».
    ChoiceLeadingBuilder icon(IconData data, double size) =>
        (color, _) => Icon(data, size: size, color: color);
    ChoiceLeadingBuilder any(double size) =>
        icon(Icons.grid_view_outlined, size);
    ChoiceLeadingBuilder none(double size) =>
        icon(Icons.horizontal_rule_rounded, size);
    Widget group(String title) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Semantics(header: true, child: Text(title, style: t.styles.label)),
    );
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              child: Text(
                l10n.filtersSheetTitle,
                style: t.styles.screenTitleSmall,
              ),
            ),
            const SizedBox(height: 12),
            // Tres rejillas como las del editor: una opción por celda, con su
            // adorno delante.
            group(l10n.fieldOccasion),
            ChoiceGrid(
              items: [
                ChoiceGridItem(
                  label: l10n.filterAnyOccasion,
                  leading: any(20),
                  selected: _filter.occasionId == null,
                  onTap: () => _set(_filter.copyWith(clearOccasion: true)),
                ),
                for (final o in occasions)
                  ChoiceGridItem(
                    label: labels.of(o),
                    leading: (color, _) => OccasionKindIcon(
                      o.kind,
                      customIcon: o.icon,
                      size: 20,
                      color: color,
                    ),
                    selected: _filter.occasionId == o.id,
                    onTap: () => _set(_filter.copyWith(occasionId: o.id)),
                  ),
                ChoiceGridItem(
                  label: l10n.giftNoOccasion,
                  leading: none(20),
                  selected: _filter.occasionId == GiftFilter.kNoOccasion,
                  onTap: () => _set(
                    _filter.copyWith(occasionId: GiftFilter.kNoOccasion),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            group(l10n.fieldGiver),
            ChoiceGrid(
              items: [
                ChoiceGridItem(
                  label: l10n.filterAnyGiver,
                  leading: any(20),
                  selected: _filter.giverId == null,
                  onTap: () => _set(_filter.copyWith(clearGiver: true)),
                ),
                for (final g in givers)
                  ChoiceGridItem(
                    label: giverNameFor(l10n, g),
                    leading: (_, _) => SizedBox.square(
                      dimension: 20,
                      child: Center(
                        child: GiverDot(colorIndex: g.colorIndex, size: 12),
                      ),
                    ),
                    selected: view.resolveGiver(_filter.giverId)?.id == g.id,
                    onTap: () => _set(_filter.copyWith(giverId: g.id)),
                  ),
                ChoiceGridItem(
                  label: l10n.giverUnassigned,
                  leading: none(20),
                  selected: _filter.giverId == kUnassignedGiver,
                  onTap: () =>
                      _set(_filter.copyWith(giverId: kUnassignedGiver)),
                ),
              ],
            ),
            const SizedBox(height: 16),
            group(l10n.fieldStatus),
            ChoiceGrid(
              leadingSize: kStatusChoiceGlyph,
              leadingGap: kStatusChoiceGap,
              items: [
                ChoiceGridItem(
                  label: l10n.filterAnyStatus,
                  leading: any(kStatusChoiceGlyph),
                  selected: _filter.status == null,
                  onTap: () => _set(_filter.copyWith(clearStatus: true)),
                ),
                for (final s in GiftStatus.values)
                  statusChoice(
                    l10n,
                    s,
                    selected: _filter.status == s,
                    onTap: () => _set(_filter.copyWith(status: s)),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: _filter.isActive
                      ? () => _set(const GiftFilter())
                      : null,
                  child: Text(l10n.filterClear),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () => closeOwnRoute(context),
                  child: Text(l10n.actionDone),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// La tabla de regalos del tablero: la cabecera de columnas, fija, y la lista
/// debajo; las dos leen del mismo reparto de columnas, que sale del ancho. Con
/// [enabled] en falso (la lista de siempre) no hace nada.
class _TableFrame extends StatelessWidget {
  const _TableFrame({
    required this.enabled,
    required this.withData,
    required this.child,
  });

  final bool enabled;

  /// Las columnas opcionales de las que alguna fila visible tiene dato.
  final Set<BoardColumn> withData;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!enabled) {
      return child;
    }
    return LayoutBuilder(
      builder: (context, box) => BoardTableScope(
        columns: BoardTableColumns.forWidth(box.maxWidth, withData: withData),
        child: Column(
          children: [
            const BoardGiftTableHeader(),
            Expanded(child: child),
          ],
        ),
      ),
    );
  }
}

/// Las dos barras de la tarjeta de presupuesto, una al lado de la otra. Con la
/// letra de accesibilidad, media tarjeta no da ni para una palabra
/// («Househol/d»): van una debajo de la otra.
class _BudgetPair extends StatelessWidget {
  const _BudgetPair({required this.person, required this.house});

  final BudgetMeter person;
  final BudgetMeter house;

  /// La palabra más ancha de los rótulos de las dos barras, con la letra del
  /// sistema (las cifras ya las ajusta la propia barra).
  double _widestWord(BuildContext context) {
    final t = RegalosTokens.of(context);
    final base = DefaultTextStyle.of(context).style;
    var width = 0.0;
    void measure(String? text, TextStyle style) {
      for (final word in (text ?? '').split(' ')) {
        final painter = TextPainter(
          text: TextSpan(text: word, style: base.merge(style)),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1,
        )..layout();
        width = math.max(width, painter.width);
        painter.dispose();
      }
    }

    for (final meter in [person, house]) {
      measure(meter.label, t.styles.meta);
      measure(meter.leadLabel, t.styles.meta);
    }
    return width;
  }

  @override
  Widget build(BuildContext context) {
    // En Android la letra grande no llega a doblar los 16: se mide si cada
    // palabra cabe en media tarjeta.
    return LayoutBuilder(
      builder: (context, box) {
        final stacked =
            MediaQuery.textScalerOf(context).scale(16) > 32 ||
            _widestWord(context) > (box.maxWidth - 20) / 2;
        return stacked
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [person, const SizedBox(height: 14), house],
              )
            : Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: person),
                  const SizedBox(width: 20),
                  Expanded(child: house),
                ],
              );
      },
    );
  }
}
