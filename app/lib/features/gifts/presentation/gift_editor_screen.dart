import 'dart:async';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/widgets/browser_back_guard.dart';
import '../../../core/format/money.dart';
import '../../../core/platform/gifts_secure_scope.dart';
import '../../../core/format/money_input.dart';
import '../../../core/layout/window_class.dart';
import '../../../core/motion/animated_rows.dart';
import '../../../core/motion/card_sheet_route.dart';
import '../../../core/motion/haptics.dart';
import '../../../core/motion/sheet_motion.dart';
import '../../../core/motion/success_mark.dart';
import '../../../core/motion/unfold_section.dart';
import '../../../core/motion/value_switcher.dart';
import '../../../core/platform/user_link.dart';
import '../../../core/sync/model.dart';
import '../../../core/sync/wish.dart' show VisibleWishPatch;
import '../../../core/sync/protected_doc.dart'
    show ProtectedPersonException, ProtectedPersonReason;
import '../../../core/theme/occasion_theme.dart';
import '../../../core/theme/regalos_motion.dart';
import '../../../core/theme/regalos_shape.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/choice_grid.dart';
import '../../../core/widgets/confirm_dialog.dart';
import '../../../core/widgets/danger_button.dart';
import '../../../core/widgets/giver_dot.dart';
import '../../../core/widgets/edge_swipe_back.dart';
import '../../../core/widgets/editor_sheet_body.dart';
import '../../../core/widgets/error_reveal.dart';
import '../../../core/widgets/link_icon_button.dart';
import '../../../core/widgets/more_details.dart';
import '../../../core/widgets/occasion_icons.dart';
import '../../../core/widgets/person_avatar.dart';
import '../../../core/widgets/picker_field.dart';
import '../../../core/widgets/regalos_snack_bar.dart';
import '../../../core/widgets/screen_header.dart';
import '../../../core/widgets/sheet_frame.dart';
import '../../../core/widgets/sheet_parts.dart' show WarningBox;
import '../../../core/widgets/stroke_icon.dart';
import '../../../core/widgets/tabler_icons.dart';
import '../../../l10n/app_localizations.dart';
import '../../../core/widgets/unsaved_forms.dart';
import '../../groups/presentation/group_flows.dart';
import '../../groups/presentation/group_selector.dart';
import '../../groups/application/groups_view_provider.dart';
import '../../family/application/deliveries.dart';
import '../../family/application/family_actions.dart';
import '../../family/application/family_controller.dart';
import '../../family/application/family_providers.dart';
import '../../family/application/gift_logic.dart';
import '../../family/application/hidden_gifts.dart';
import '../../family/application/wish_service.dart';
import '../../family/application/self_recipient_provider.dart';
import '../../family/domain/next_occasion.dart';
import '../../family/presentation/family_texts.dart';
import '../../family/presentation/giver_person_flow.dart';
import '../../family/presentation/giver_picker.dart' show PickerChip;
import '../../family/presentation/pending_gifts_sheet.dart';
import '../../family/presentation/person_sheet.dart';
import '../../family/presentation/protection_texts.dart';
import '../../lock/application/lock_controller.dart';
import '../../web_board/application/gift_editor_panel.dart';
import '../../web_board/application/web_board.dart';
import '../../sync/presentation/delete_reach.dart';
import '../../web_device/application/web_app_provider.dart';
import '../../web_device/application/web_device_providers.dart';
import '../../web_device/application/web_pending_work.dart';
import '../../web_device/presentation/web_operation_guard.dart'
    show isLocalSaveFailure;
import '../application/delivered_arm.dart';
import '../application/person_completion.dart';
import '../domain/store_from_url.dart';
import 'gift_actions.dart';
import 'gift_link_actions.dart';
import 'editor_footer_row.dart';
import 'pending_gift_delete.dart';
import 'revoked_notice.dart';
import 'wish_editor.dart'
    show openWishEditor, openWishPlanEditor, showWishProblem;
import '../../../core/widgets/close_route.dart';

const _editorAutofillHints = kIsWeb ? null : <String>[];

/// Si el editor de una ventana de escritorio (desde 1280) es un diálogo: solo
/// en la web. Las pruebas lo cambian sin montar toda la web.
final giftEditorAsDialogProvider = Provider<bool>(
  (ref) => ref.watch(webAppProvider),
);

/// Abre el editor de regalo: como una tarjeta que sube desde abajo, por encima
/// de la barra de navegación (§2.1 de la guía de movimiento), o,
/// en la web con una ventana de escritorio (desde 1280), como un diálogo centrado
/// (`showCardDialog`). Con [gift] edita ese regalo; sin él, crea uno nuevo.
///
/// Con [chooseRecipient] (el botón «Añadir regalo» de las pestañas) el editor
/// empieza con la elección de persona arriba, sin ninguna marcada salvo que
/// haya una sola o venga una en [recipientId].
///
/// Con [suggestVisible] (la ficha de una persona cuyo bloque está cerrado) el
/// formulario solo guarda un deseo visible para [recipientId]: «Visible para»
/// va encendido y fijo, y la sorpresa, apagada con su motivo.
///
/// [suggestedOccasionId] es la ocasión que viene propuesta sin que nadie la
/// haya pedido: no se queda puesta para quien no la celebra.
///
/// Devuelve el id del regalo guardado, o `null` si no se guardó nada (se
/// cerró o se borró).
Future<String?> openGiftEditor(
  BuildContext context, {
  Gift? gift,
  String? recipientId,
  String? occasionId,
  String? giverId,
  GiftStatus? status,
  bool chooseRecipient = false,
  bool suggestVisible = false,
  String? suggestedOccasionId,
}) {
  // En el móvil de la propia persona no se apuntan regalos para ella, solo
  // deseos (ADR 0010): si la persona de este móvil es la única que puede
  // recibir el regalo (o viene ya elegida), el alta pasa directa al editor de
  // deseos, con la ocasión de origen; si se elige después, en cualquier
  // selector, el editor se cierra llevando lo escrito y se abre el de deseos.
  // Quitado el móvil de la familia, lo nuevo saldría ya oculto: las pantallas
  // no lo ofrecen y los atajos de teclado no abren nada.
  if (gift == null &&
      ProviderScope.containerOf(context).read(giftsHiddenByRemovalProvider)) {
    return Future.value();
  }
  if (gift == null) {
    final reader = ProviderScope.containerOf(context).read(wishReaderProvider);
    if (reader != null) {
      final people = ProviderScope.containerOf(context)
          .read(familyFullViewProvider)
          .recipients;
      final active = [
        for (final p in people)
          if (!p.archived) p,
      ];
      final String? chosen =
          recipientId ?? (active.length == 1 ? active.first.id : null);
      if (chosen == reader) {
        return openWishEditor(
          context,
          recipientId: reader,
          draft: VisibleWishPatch(occasionId: occasionId),
        );
      }
      // Sin nadie elegido, el editor propondría a la primera persona de la
      // lista: si es la de este móvil y hay más gente, se elige a mano.
      if (recipientId == null &&
          !chooseRecipient &&
          people.firstOrNull?.id == reader) {
        chooseRecipient = true;
      }
    }
  }
  // Recién borrado: no se abre, se dice (con «Deshacer»).
  if (gift != null && showPendingDeleteNotice(context, gift)) {
    return Future.value();
  }
  final handoff = <(String, VisibleWishPatch)>[];
  // Si el editor cambia de sitio, la pantalla que lo abrió puede no estar ya.
  final navigator = Navigator.maybeOf(context, rootNavigator: true);
  return _openGiftEditorFrame(
    context,
    gift: gift,
    recipientId: recipientId,
    occasionId: occasionId,
    giverId: giverId,
    status: status,
    chooseRecipient: chooseRecipient,
    suggestVisible: suggestVisible,
    suggestedOccasionId: suggestedOccasionId,
    onOwnPerson: (id, draft) => handoff.add((id, draft)),
  ).then((id) async {
    if (handoff.isNotEmpty) {
      final (person, draft) = handoff.first;
      if (context.mounted) {
        return openWishEditor(context, recipientId: person, draft: draft);
      }
      if (navigator != null && navigator.mounted) {
        return openWishEditor(
          navigator.context,
          recipientId: person,
          draft: draft,
        );
      }
    }
    return id;
  });
}

/// Si [openGiftEditor] enseñaría [gift] (o un regalo nuevo) en el panel fijo
/// del tablero. El panel no es una ruta: una hoja abierta lo taparía, así que
/// quien lo abre desde una tiene que cerrarla antes.
bool giftEditorOpensInPanel(BuildContext context, {Gift? gift}) {
  final container = ProviderScope.containerOf(context);
  if (gift != null && container.read(wishPlanOfGiftProvider(gift.id)) != null) {
    return false;
  }
  return container.read(giftEditorPanelProvider).hosted &&
      container.read(webBoardEnabledProvider) &&
      boardWidth(MediaQuery.sizeOf(context).width);
}

Future<String?> _openGiftEditorFrame(
  BuildContext context, {
  void Function(String personId, VisibleWishPatch draft)? onOwnPerson,
  Gift? gift,
  String? recipientId,
  String? occasionId,
  String? giverId,
  GiftStatus? status,
  bool chooseRecipient = false,
  bool suggestVisible = false,
  String? suggestedOccasionId,
}) {
  // Un deseo que alguien ha cogido se ve como un regalo, pero se edita con su
  // plan (ADR 0010): lo suyo es quién regala, el estado y lo privado.
  if (gift != null) {
    final plan = ProviderScope.containerOf(context)
        .read(wishPlanOfGiftProvider(gift.id));
    if (plan != null) {
      return openWishPlanEditor(
        context,
        person: plan.recipientId,
        plan: plan,
      ).then((_) => null);
    }
  }
  // RG 4 (ADR 0011): un regalo que ya no está en la vista de esta identidad
  // (una ruta directa a uno oculto, una fila vieja tras cambiar «Yo») no abre
  // el editor ni deja nada de su contenido en pantalla.
  if (gift != null) {
    final readers = ProviderScope.containerOf(context);
    if (readers.read(isCommonV4ViewProvider) &&
        !readers
            .read(familyFullViewProvider)
            .allGifts
            .any((candidate) => candidate.id == gift.id)) {
      return Future<String?>.value();
    }
  }
  // En el tablero de la web de escritorio (desde 1280) el editor es el panel
  // fijo de la derecha: no tapa nada y se puede pasar de un regalo a otro.
  if (giftEditorOpensInPanel(context)) {
    final panel = ProviderScope.containerOf(context)
        .read(giftEditorPanelProvider);
    return panel.open(
      gift: gift,
      recipientId: recipientId,
      occasionId: occasionId,
      giverId: giverId,
      status: status,
      chooseRecipient: chooseRecipient,
      onOwnPerson: onOwnPerson,
    );
  }
  // En la web, desde 1280 de ventana el editor es un diálogo de 880 con el formulario en
  // dos columnas; por debajo, la hoja que sube desde abajo (640), como en el
  // móvil.
  // Solo en la web (el navegador de un ordenador): una tablet en horizontal
  // también mide 1280, pero lleva la tarjeta de 640 centrada del diseño D.
  final dialog =
      RegalosLayout.isDesktop(MediaQuery.sizeOf(context).width) &&
      ProviderScope.containerOf(context).read(giftEditorAsDialogProvider);
  // Los avisos que el editor enseña al irse (el «Deshacer» de un borrado)
  // caen sobre la pantalla de origen: llevan su hueco sobre el «+».
  final originClearance = SnackBarClearance.of(context);
  Widget editor(BuildContext _) => SnackBarOriginClearance(
    bottom: originClearance,
    child: GiftEditorScreen(
      gift: gift,
      initialRecipientId: recipientId,
      initialOccasionId: occasionId,
      initialGiverId: giverId,
      initialStatus: status,
      chooseRecipient: chooseRecipient,
      suggestVisible: suggestVisible,
      suggestedOccasionId: suggestedOccasionId,
      onOwnPerson: onOwnPerson,
      asDialog: dialog,
    ),
  );
  return dialog
      ? showCardDialog<String>(context, builder: editor)
      : showCardSheet<String>(context, builder: editor);
}

/// Abre en la hoja de siempre el editor que el panel del tablero deja a medias
/// porque la ventana se ha estrechado, con lo que tenía escrito. Si el panel
/// vuelve con cambios sin guardar, el editor regresa a él.
///
/// Si la app se va (bloqueo, desconexión) o la web pide antes un aval, el
/// borrador se descarta.
void carryGiftEditor(
  BuildContext context,
  ProviderContainer container,
  GiftEditorPanelController panel,
  GiftEditorRequest request,
) {
  // Se llama a mitad de un desmontaje: ni [context] ni [container] (que puede
  // estar ya cerrado) se miran hasta después. Y la pantalla estrecha que
  // sustituye al panel pide el foco al acabar el fotograma: la hoja se abre en
  // el siguiente, para quedarse ella con él.
  _afterNextFrame(() {
    final draft = request.draft;
    if (!context.mounted ||
        draft is! _EditorDraft ||
        container.read(webDeviceStateProvider).needsVoucher) {
      panel.finish(request);
      return;
    }
    final navigator = Navigator.of(context, rootNavigator: true);
    _closeEditorPopups(navigator, draft.dialogs);
    if (panel.takeBack(request)) return;
    var returned = false;
    showCardSheet<String>(
      context,
      builder: (sheet) => GiftEditorScreen(
        gift: request.gift,
        initialRecipientId: request.recipientId,
        initialOccasionId: request.occasionId,
        initialGiverId: request.giverId,
        initialStatus: request.status,
        chooseRecipient: request.chooseRecipient,
        onOwnPerson: request.onOwnPerson,
        draft: draft,
        onReturnToPanel: (latest) {
          request.draft = latest;
          if (!panel.takeBack(request)) return false;
          returned = true;
          Navigator.of(sheet).pop();
          return true;
        },
      ),
    ).then((id) {
      if (!returned) panel.finish(request, id);
    });
  });
}

void _afterNextFrame(VoidCallback then) {
  final binding = WidgetsBinding.instance;
  binding.addPostFrameCallback((_) {
    binding.addPostFrameCallback((_) => then());
    binding.scheduleFrame();
  });
}

/// Cierra lo que el editor tenía abierto encima (selectores y preguntas) al
/// irse con su sitio. [open] es su registro, vivo: lo que ya se cerró solo (un
/// desplegable que pierde su campo) no está. Nunca quita una pantalla.
void _closeEditorPopups(NavigatorState navigator, Map<Object, String?> open) {
  var left = open.length;
  if (left == 0) return;
  navigator.popUntil((route) => route is! PopupRoute || left-- <= 0);
}

/// Lo que un editor de regalo lleva escrito y elegido, para volver a montarlo
/// igual en otro sitio. Solo en memoria.
class _EditorDraft implements GiftEditorDraft {
  const _EditorDraft({
    required this.pendingWork,
    required this.work,
    required this.texts,
    required this.recipientId,
    required this.giverId,
    required this.giverPersonId,
    required this.occasionId,
    required this.status,
    required this.surprise,
    required this.visible,
    required this.isRequest,
    required this.requestedBy,
    required this.moreOpen,
    required this.storeTouched,
    required this.autoStore,
    required this.tried,
    required this.rejected,
    required this.focused,
    required this.dialogs,
  });

  /// Los campos, en el orden de `_fields`, con su cursor.
  final List<TextEditingValue> texts;
  final String recipientId;
  final String giverId;
  final String? giverPersonId;
  final String occasionId;
  final GiftStatus status;
  final bool surprise;
  final bool visible;
  final bool isRequest;
  final String requestedBy;
  final bool moreOpen;
  final bool storeTouched;
  final String? autoStore;
  final bool tried;
  final String? rejected;

  /// El campo con el foco, o `null`.
  final int? focused;

  /// El registro de lo que el editor tenía abierto encima.
  final Map<Object, String?> dialogs;

  /// La identidad del borrador en lo que la web no debe perder: viaja con él,
  /// así un guardado que falló sigue contando en el sitio nuevo.
  final WebPendingWork? pendingWork;
  final Object? work;

  @override
  void discard() {
    final token = work;
    if (token != null) pendingWork?.unregister(token);
  }
}

const String _none = '__none__';

/// El valor «ninguno» de los selectores del editor (sin ocasión, sin quien
/// regala): lo comparte el editor de deseos.
const String kPickerNone = _none;
const String _other = '__other__';

/// Prefijo del valor de una persona elegida como quién regala en el selector
/// (aún no es un quién regala: se crea o se recupera al guardar).
const String _personPrefix = '__person__:';

/// Editor de un regalo: nuevo o existente.
class GiftEditorScreen extends ConsumerStatefulWidget {
  /// Crea el editor.
  const GiftEditorScreen({
    super.key,
    this.gift,
    this.initialRecipientId,
    this.initialOccasionId,
    this.initialGiverId,
    this.initialStatus,
    this.chooseRecipient = false,
    this.onOwnPerson,
    this.suggestVisible = false,
    this.suggestedOccasionId,
    this.asDialog = false,
    this.asPanel = false,
    this.onClose,
    this.panelRequest,
    this.draft,
    this.onReturnToPanel,
  });

  /// En el panel, su petición: al desmontarse deja ahí lo no guardado.
  final GiftEditorRequest? panelRequest;

  /// Lo que se llevaba escrito al cambiar de sitio (de [carryGiftEditor]).
  final Object? draft;

  /// En la hoja de un editor que venía del panel: lo devuelve a él. `true` si
  /// el panel se ha quedado con lo escrito.
  final bool Function(Object draft)? onReturnToPanel;

  /// El regalo que se edita, o `null` para uno nuevo.
  final Gift? gift;

  /// Persona de un regalo nuevo.
  final String? initialRecipientId;

  /// Ocasión de un regalo nuevo.
  final String? initialOccasionId;

  /// La ocasión propuesta a un regalo nuevo (ver [openGiftEditor]).
  final String? suggestedOccasionId;

  /// Quién regala en un regalo nuevo.
  final String? initialGiverId;

  /// El estado con el que empieza un regalo nuevo (el del carril desde el que
  /// se añade en el tablero); sin él, «Idea».
  final GiftStatus? initialStatus;

  /// Si un regalo nuevo empieza por elegir la persona (arriba del todo y sin
  /// marcar ninguna si hay varias). Con un regalo existente no se usa.
  final bool chooseRecipient;

  /// Si el regalo nuevo solo puede guardarse como un deseo visible para la
  /// persona (su bloque de sorpresas está cerrado en este móvil): «Visible
  /// para» queda encendido y fijo, y la sorpresa apagada con su motivo.
  final bool suggestVisible;

  /// Lo que se llama si, en un regalo nuevo, se elige a la persona de este
  /// móvil (que no recibe regalos, solo deseos): con su id y lo escrito que
  /// vale para un deseo. Quien abre el editor abre entonces el de deseos.
  final void Function(String personId, VisibleWishPatch draft)? onOwnPerson;

  /// Si se abre como diálogo de escritorio (`showCardDialog`): sin flecha en la
  /// cabecera, con el alto de su contenido y «Cancelar» y «Guardar» abajo a la
  /// derecha. Si no, ocupa la hoja de `showCardSheet`, de alto completo.
  final bool asDialog;

  /// Si es el panel fijo de la derecha del tablero de la web de escritorio
  /// (la guía de diseño de escritorio, A): sin ruta que cerrar, así
  /// que al guardar, borrar o cancelar avisa por [onClose].
  final bool asPanel;

  /// Lo que se llama al cerrar el panel: con el id del regalo guardado o
  /// `null` si no se guardó nada. Solo con [asPanel].
  final ValueChanged<String?>? onClose;

  @override
  ConsumerState<GiftEditorScreen> createState() => _GiftEditorScreenState();
}

class _GiftEditorScreenState extends ConsumerState<GiftEditorScreen> {
  final _title = TextEditingController();
  final _planned = TextEditingController();
  final _actual = TextEditingController();
  final _store = TextEditingController();
  final _url = TextEditingController();
  final _note = TextEditingController();

  /// La descripción pública de «Visible para [persona]»: su propio borrador.
  /// Nunca comparte texto con [_note] (las notas son privadas): al encender o
  /// apagar el interruptor no se mueve nada de un campo al otro.
  final _description = TextEditingController();
  final _size = TextEditingController();
  final _requestNote = TextEditingController();
  final _requestName = TextEditingController();
  final _titleFocus = FocusNode();
  final _scroll = ScrollController();

  // Para llevar la vista hasta el primer campo con error al guardar.
  final _titleKey = GlobalKey();
  final _priceKey = GlobalKey();
  final _actualKey = GlobalKey();
  final _moreKey = GlobalKey();
  final _requestNameKey = GlobalKey();
  final _recipientKey = GlobalKey();
  final _rejectedKey = GlobalKey();

  /// Lleva la vista al motivo de un guardado que no sale.
  final _errorReveal = ErrorReveal();
  final _plannedFocus = FocusNode();
  final _actualFocus = FocusNode();
  final _requestNameFocus = FocusNode();

  late String _recipientId;
  String _giverId = _none;

  /// La persona elegida en la sección «Personas» del selector de quién regala;
  /// se asigna al guardar. Sustituye a [_giverId] mientras está elegida.
  String? _giverPersonId;
  String _occasionId = _none;
  GiftStatus _status = GiftStatus.idea;
  bool _surprise = false;

  /// Si «Más detalles» (precio real, tienda, enlace, talla y nota) está
  /// abierta. Se abre sola al editar un regalo que ya tiene alguno de esos
  /// datos y cuando el precio real no vale al guardar.
  bool _moreOpen = false;

  /// «Visible para [persona]» (ADR 0010): en vez de una sorpresa, un deseo
  /// que la persona ve. Solo en un regalo nuevo para alguien con móvil.
  bool _visible = false;
  bool _isRequest = false;
  String _requestedBy = _other;
  bool _tried = false;
  bool _busy = false;

  /// Si la persona ha escrito en «Tienda»: entonces el enlace ya no la rellena.
  bool _storeTouched = false;

  /// La tienda que rellenó el enlace y nadie ha tocado después; mientras siga
  /// así, un enlace distinto la cambia. `null` si no la rellenó el enlace.
  String? _autoStore;
  bool _saved = false;

  /// Si el regalo dejó de estar autorizado en este móvil: el formulario se
  /// retira y el editor se cierra solo.
  bool _revoked = false;
  bool _deleting = false;

  /// Los diálogos con contenido de un regalo abiertos encima del editor
  /// (borrar, regalo parecido), con el id del OTRO regalo que citan, si lo
  /// hay: se cierran si la autorización es incierta o ese regalo deja de verse.
  final Map<Object, String?> _dialogs = <Object, String?>{};

  /// Si el editor ya se está cerrando (no se vuelve a decidir nada).
  bool _closing = false;

  /// Abre un diálogo con contenido de un regalo y lo apunta mientras dure.
  Future<T> _trackedDialog<T>(
    Future<T> Function() open, {
    String? quotedGiftId,
  }) async {
    final token = Object();
    _dialogs[token] = quotedGiftId;
    try {
      return await open();
    } finally {
      _dialogs.remove(token);
    }
  }

  void _closeDialogs() {
    final count = _dialogs.length;
    _dialogs.clear();
    final root = Navigator.of(context, rootNavigator: true);
    for (var i = 0; i < count; i++) {
      root.pop();
    }
  }

  Gift? _originalDraft;

  /// Cómo estaba el formulario al abrirse, para saber si hay cambios sin
  /// guardar (el panel del tablero no se cierra al cambiar de pantalla con
  /// cambios a medias).
  String? _initialSignature;
  GiftEditorPanelController? _panelRef;

  String _signature() => [
    _recipientId,
    _title.text.trim(),
    _giverId,
    _giverPersonId ?? '',
    _occasionId,
    _status.name,
    _planned.text.trim(),
    _actual.text.trim(),
    _store.text.trim(),
    _url.text.trim(),
    _note.text.trim(),
    _description.text.trim(),
    _size.text.trim(),
    _surprise,
    _visible,
    _isRequest,
    _requestedBy,
    _requestName.text.trim(),
    _requestNote.text.trim(),
  ].join('');

  bool _isDirty() => _dirty;

  /// Al escribir o pegar el enlace: si «Tienda» está vacía y nadie la ha
  /// tocado, la rellena con la tienda que dice el sitio (sin red). Lo que haya
  /// escrito la persona no se cambia nunca.
  void _onUrlChanged(String text) {
    final guess = storeFromUrl(text);
    final current = _store.text;
    final mine = _autoStore != null && current == _autoStore;
    final free = !_storeTouched && current.trim().isEmpty;
    if (!mine && !free) {
      return;
    }
    final next = guess ?? '';
    if (next == current) {
      _autoStore = guess;
      return;
    }
    _autoStore = guess;
    _store.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
  }

  /// El botón «Abrir» del campo del enlace: se funde al aparecer y solo
  /// responde si el texto es un enlace `https` válido.
  Widget _openLinkButton(AppLocalizations l10n) {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _url,
      builder: (context, value, _) {
        final valid = userLinkUri(value.text) != null;
        return ExcludeFocus(
          excluding: !valid,
          child: IgnorePointer(
            ignoring: !valid,
            child: AnimatedOpacity(
              opacity: valid ? 1 : 0,
              duration: RegalosMotion.fade,
              curve: Curves.easeOut,
              child: LinkIconButton(
                icon: tablerExternalLink,
                label: l10n.giftLinkOpen,
                iconSize: 20,
                hitSize: 40,
                color: RegalosTokens.of(context).text,
                onTap: valid
                    ? () => openGiftLink(context, ref, value.text)
                    : null,
              ),
            ),
          ),
        );
      },
    );
  }

  bool get _dirty =>
      !_saved && _initialSignature != null && _signature() != _initialSignature;

  /// Por qué el guardado de un regalo para una persona protegida se rechazó
  /// (el formulario se conserva); `null` si no hay rechazo.
  String? _rejected;

  bool get _isNew => widget.gift == null;

  /// Si cerrar ahora perdería cambios que la persona hizo y aún no ha
  /// guardado. Guardando, borrando, ya cerrándose o con el acceso retirado
  /// (otro móvil movió el regalo) no se pregunta nada.
  bool get _needsConfirm =>
      _dirty && !_busy && !_deleting && !_closing && !_revoked;

  /// Mientras se guarda o se borra no se cierra nada a petición de la persona:
  /// la operación decide (si falla, el borrador sigue ahí; si acaba, ella cierra
  /// una sola vez).
  bool get _closeBlocked => _busy || _deleting || _closing || _saved;

  /// El cierre que pide la persona (flecha, «Cerrar», «Cancelar», Esc, el
  /// gesto de volver, arrastrar la hoja o tocar fuera): con cambios sin
  /// guardar pregunta antes de descartarlos.

  Future<void> _requestClose() async {
    if (_closeBlocked) {
      return;
    }
    if (_needsConfirm && !await _confirmDiscard()) {
      return;
    }
    if (!mounted || _closeBlocked || _revoked) {
      return;
    }
    _close();
  }

  Future<bool> _confirmDiscard() {
    final l10n = AppLocalizations.of(context);
    return _trackedDialog(
      () => showRegalosConfirm(
        context,
        title: l10n.giftDiscardTitle,
        body: l10n.giftDiscardBody,
        confirmLabel: l10n.actionDiscard,
        cancelLabel: l10n.giftKeepEditing,
      ),
    );
  }

  /// Cierra el editor: baja la hoja o el diálogo, o avisa al panel.
  void _close([String? result]) {
    _closing = true;
    if (widget.asPanel) {
      widget.onClose?.call(result);
    } else {
      Navigator.of(context).pop(result);
    }
  }

  /// Si la persona se elige arriba, antes que nada (regalo nuevo desde el
  /// botón «Añadir regalo»).
  bool get _choosing => _isNew && widget.chooseRecipient;

  Object? _workToken;
  WebPendingWork? _pendingWork;

  /// Si lo escrito pasa a otra instancia del editor: entonces su identidad en
  /// [_pendingWork] se va con ella y aquí no se da de baja.
  bool _handedOver = false;

  /// Si guarda o borra ahora: «Actualizar» de la web espera a que acabe (y no
  /// recarga mientras el editor esté abierto).
  bool get _working => _busy || _deleting;

  late final UnsavedForms _forms;

  /// Lo que se sabe de este editor desde fuera: una invitación o un aviso
  /// preguntan antes de dejarlo.
  late final UnsavedForm _unsaved = UnsavedForm(
    hasChanges: () => _dirty && !_closing && !_revoked,
    busy: () => _working && !_saved && !_closing,
    save: () async {
      if (!widget.asPanel) closeAboveOwnRoute(context);
      await _save();
      return _saved;
    },
    discard: () {
      if (!widget.asPanel) closeAboveOwnRoute(context);
      _close();
    },
  );

  @override
  void initState() {
    super.initState();
    _forms = ref.read(unsavedFormsProvider)..add(_unsaved);
    _pendingWork = ref.read(webPendingWorkProvider);
    final carried = widget.draft;
    _workToken = _pendingWork!.resume(
      carried is _EditorDraft ? carried.work : null,
      () => _working,
    );
    _plannedFocus.addListener(() => _tidyPrice(_planned, _plannedFocus));
    _actualFocus.addListener(() => _tidyPrice(_actual, _actualFocus));
    final g = widget.gift;
    final view = ref.read(familyFullViewProvider);
    final people = view.recipients;
    // Eligiendo, solo valen las personas activas y, si hay varias, ninguna
    // viene marcada: el regalo no va a la primera por defecto.
    final active = [
      for (final p in people)
        if (!p.archived) p,
    ];
    _recipientId =
        g?.recipientId ??
        widget.initialRecipientId ??
        (_choosing
            ? (active.length == 1 ? active.first.id : '')
            : (people.isEmpty ? '' : people.first.id));
    if (g != null) {
      _title.text = g.title;
      _giverId = g.giverId ?? _none;
      _occasionId = g.occasionId ?? _none;
      _status = g.status;
      _surprise = g.surprise;
      _store.text = g.store ?? '';
      _url.text = g.url ?? '';
      _note.text = g.note ?? '';
      _size.text = g.size ?? '';
      _requestNote.text = g.requestNote ?? '';
      _moreOpen =
          g.actualCents != null ||
          [
            g.store,
            g.url,
            g.note,
            g.size,
          ].any((v) => v?.trim().isNotEmpty == true);
      final by = g.requestedBy;
      _isRequest = by != null;
      switch (by) {
        case RequestedByRecipient(:final recipientId):
          _requestedBy = recipientId;
        case RequestedByName(:final name):
          _requestedBy = _other;
          _requestName.text = name;
        case null:
          break;
      }
    } else {
      final initialGiver = view.resolveGiver(widget.initialGiverId);
      _giverId = initialGiver?.recipientId == _recipientId
          ? _none
          : widget.initialGiverId ?? _none;
      _occasionId =
          widget.initialOccasionId ?? _proposedOccasion(view, _recipientId);
      _status = widget.initialStatus ?? GiftStatus.idea;
      // Con el bloque de la persona cerrado solo cabe un deseo visible.
      _visible = widget.suggestVisible;
    }
  }

  /// Si la persona ya eligió ocasión: la propuesta no la pisa.
  bool _occasionPicked = false;

  /// Si la persona ya tocó «Quién regala»: un «Sin asignar» elegido a mano no
  /// vuelve a traer la sugerencia.
  bool _giverPicked = false;

  /// La próxima ocasión que [recipientId] celebra, para sugerirla en su primer
  /// regalo: los cumpleaños de otras personas y las que no celebra no valen.
  Occasion? _nextOccasionFor(FamilyView view, String recipientId) {
    final recipient = view.recipientsById[recipientId];
    for (final next in ref.watch(upcomingOccasionsProvider)) {
      final o = next.occasion;
      if (o.archived ||
          (recipient?.skipsOccasion(o.id) ?? false) ||
          (o.kind == OccasionKind.birthday && o.recipientId != recipientId)) {
        continue;
      }
      return o;
    }
    return null;
  }

  /// La ocasión propuesta para [recipientId], o ninguna si no la celebra.
  String _proposedOccasion(FamilyView view, String recipientId) {
    final proposed = widget.suggestedOccasionId;
    if (proposed == null ||
        (view.recipientsById[recipientId]?.skipsOccasion(proposed) ?? false)) {
      return _none;
    }
    return proposed;
  }

  bool _pricesShown = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final g = widget.gift;
    if (!_pricesShown && g != null) {
      _pricesShown = true;
      _planned.text = g.plannedCents == null ? '' : _centsText(g.plannedCents!);
      _actual.text = g.actualCents == null ? '' : _centsText(g.actualCents!);
      // Compara valores del formulario: importes y textos ya normalizados,
      // sin convertir esa normalización en una edición del usuario.
      _originalDraft = _draft();
    }
    _initialSignature ??= _signature();
    // Depender de «es la de arriba» avisa aquí cuando vuelve a serlo.
    if (ModalRoute.isCurrentOf(context) == true && _returnPending) {
      _returnPending = false;
      _returnToPanel();
    }
    if (!widget.asPanel && _backGuard == null && ref.read(webAppProvider)) {
      _backGuard = ref.read(browserBackGuardProvider);
      _backGuard!.hold(_onBrowserBack);
    }
    // Se toma ya: al desmontarse ya no hay por dónde buscarlo.
    _rootNavigator = Navigator.maybeOf(context, rootNavigator: true);
    // Después de anotar cómo estaba al abrirse: lo traído cuenta como cambios.
    final draft = widget.draft;
    if (!_restored && draft is _EditorDraft) {
      _restored = true;
      _restore(draft);
    }
    if (widget.onReturnToPanel != null && _returnRef == null) {
      final panel = ref.read(giftEditorPanelProvider);
      panel.onHostBack = _returnToPanel;
      _returnRef = panel;
    }
    if (widget.asPanel && _panelRef == null) {
      final panel = ref.read(giftEditorPanelProvider);
      panel.dirtyCheck = _isDirty;
      panel.closeRequest = _requestClose;
      _panelRef = panel;
    }
  }

  bool _restored = false;
  NavigatorState? _rootNavigator;

  /// El nodo que envuelve el formulario entero.
  final _formFocus = FocusNode(skipTraversal: true);
  GiftEditorPanelController? _returnRef;

  List<TextEditingController> get _fields => [
    _title,
    _planned,
    _actual,
    _store,
    _url,
    _note,
    _description,
    _size,
    _requestNote,
    _requestName,
  ];

  _EditorDraft _snapshot() {
    final fields = _fields;
    // Solo si el foco está dentro del formulario: al desmontarse, lo de fuera
    // puede estar ya a medio desmontar y no se puede preguntar por ello.
    final primary = FocusManager.instance.primaryFocus;
    final focused = primary != null && primary.ancestors.contains(_formFocus)
        ? primary.context
              ?.findAncestorStateOfType<EditableTextState>()
              ?.widget
              .controller
        : null;
    final index = fields.indexWhere((c) => identical(c, focused));
    return _EditorDraft(
      pendingWork: _pendingWork,
      work: _workToken,
      texts: [for (final c in fields) c.value],
      recipientId: _recipientId,
      giverId: _giverId,
      giverPersonId: _giverPersonId,
      occasionId: _occasionId,
      status: _status,
      surprise: _surprise,
      visible: _visible,
      isRequest: _isRequest,
      requestedBy: _requestedBy,
      moreOpen: _moreOpen,
      storeTouched: _storeTouched,
      autoStore: _autoStore,
      tried: _tried,
      rejected: _rejected,
      focused: index < 0 ? null : index,
      dialogs: _dialogs,
    );
  }

  void _restore(_EditorDraft draft) {
    final fields = _fields;
    for (var i = 0; i < fields.length; i++) {
      fields[i].value = draft.texts[i].copyWith(composing: TextRange.empty);
    }
    _recipientId = draft.recipientId;
    _giverId = draft.giverId;
    _giverPersonId = draft.giverPersonId;
    _occasionId = draft.occasionId;
    _status = draft.status;
    _surprise = draft.surprise;
    _visible = draft.visible;
    _isRequest = draft.isRequest;
    _requestedBy = draft.requestedBy;
    _moreOpen = draft.moreOpen;
    _storeTouched = draft.storeTouched;
    _autoStore = draft.autoStore;
    _tried = draft.tried;
    _rejected = draft.rejected;
    final focused = draft.focused;
    if (focused != null) _refocus(fields[focused], draft.texts[focused]);
  }

  /// Devuelve el foco al campo de [controller] cuando ya está montado. El
  /// formulario es perezoso: si el campo queda lejos, baja hasta él.
  void _refocus(
    TextEditingController controller,
    TextEditingValue value, [
    int steps = 0,
  ]) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      EditableText? field;
      void visit(Element element) {
        final child = element.widget;
        if (child is EditableText && identical(child.controller, controller)) {
          field = child;
        } else if (field == null) {
          element.visitChildren(visit);
        }
      }

      context.visitChildElements(visit);
      if (field == null) {
        if (steps >= 12 || !_scroll.hasClients) return;
        final position = _scroll.position;
        if (position.pixels >= position.maxScrollExtent) return;
        _scroll.jumpTo(
          math.min(
            position.maxScrollExtent,
            position.pixels + position.viewportDimension * 0.8,
          ),
        );
        _refocus(controller, value, steps + 1);
        return;
      }
      field!.focusNode.requestFocus();
      // En el navegador, tomar el foco selecciona todo: se repone el cursor.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) controller.selection = value.selection;
      });
      WidgetsBinding.instance.scheduleFrame();
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  /// El panel ha reaparecido: con cambios sin guardar, el editor vuelve a él.
  /// Con otra cosa encima (un selector abierto) vuelve al cerrarse eso. Sin
  /// cambios se queda en su hoja.
  void _returnToPanel() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_needsConfirm) {
        return;
      }
      if (ModalRoute.isCurrentOf(context) != true) {
        _returnPending = true;
        return;
      }
      _returnPending = false;
      _handedOver = widget.onReturnToPanel!(_snapshot());
    });
  }

  BrowserBackGuard? _backGuard;

  /// Atrás del navegador: como el de Android, cierra lo de arriba (un selector,
  /// un diálogo o el propio editor, que pregunta antes).
  void _onBrowserBack() => _rootNavigator?.maybePop();

  /// El panel volvió con algo encima de esta hoja.
  bool _returnPending = false;

  @override
  void deactivate() {
    // Antes de desmontar los campos: todavía se sabe cuál tiene el foco.
    final request = widget.panelRequest;
    if (request != null) {
      final dirty = _needsConfirm;
      _handedOver =
          _panelRef?.stash(request, dirty ? _snapshot() : null) ?? false;
      // Sin nada que llevarse, lo que tuviera abierto no se queda suelto.
      final navigator = _rootNavigator;
      if (!dirty && navigator != null && _dialogs.isNotEmpty) {
        final open = _dialogs;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (navigator.mounted) _closeEditorPopups(navigator, open);
        });
      }
    }
    super.deactivate();
  }

  @override
  void dispose() {
    _forms.remove(_unsaved);
    _backGuard?.release(_onBrowserBack);
    final returning = _returnRef;
    if (returning != null && returning.onHostBack == _returnToPanel) {
      returning.onHostBack = null;
    }
    final token = _workToken;
    if (token != null && !_handedOver) _pendingWork?.unregister(token);
    // Otro editor del panel ya pudo ocupar el sitio: solo se suelta lo propio.
    final panel = _panelRef;
    if (panel != null && panel.dirtyCheck == _isDirty) {
      panel.dirtyCheck = null;
      panel.closeRequest = null;
    }
    for (final c in [
      _title,
      _planned,
      _actual,
      _store,
      _url,
      _note,
      _description,
      _size,
      _requestNote,
      _requestName,
    ]) {
      c.dispose();
    }
    _titleFocus.dispose();
    _formFocus.dispose();
    _plannedFocus.dispose();
    _actualFocus.dispose();
    _requestNameFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  String _centsText(int cents) {
    final euros = cents ~/ 100;
    final rest = cents % 100;
    if (rest == 0) {
      return '$euros';
    }
    final sep = Localizations.localeOf(context).languageCode == 'en'
        ? '.'
        : ',';
    return '$euros$sep${rest.toString().padLeft(2, '0')}';
  }

  String? _optional(TextEditingController c) {
    final text = c.text.trim();
    return text.isEmpty ? null : text;
  }

  /// `true` si el importe escrito no vale.
  bool _badPrice(TextEditingController c) {
    final text = c.text.trim();
    return text.isNotEmpty && _cents(c) == null;
  }

  /// El importe escrito en [c] en céntimos, con la coma y el punto valiendo
  /// de decimal (el idioma solo decide qué es un millar), o `null` si no vale.
  int? _cents(TextEditingController c) =>
      parseCents(c.text, locale: Localizations.localeOf(context).languageCode);

  /// Al salir de un campo de importe lo deja escrito como lo escribe el idioma
  /// («12.5» pasa a «12,50» en es y ca; en en, a «12.50»).
  void _tidyPrice(TextEditingController c, FocusNode focus) {
    if (focus.hasFocus || !mounted) {
      return;
    }
    final cents = c.text.trim().isEmpty ? null : _cents(c);
    if (cents == null) {
      return;
    }
    final tidy = _centsText(cents);
    if (c.text != tidy) {
      c.text = tidy;
    }
  }

  Gift? _build() {
    setState(() {
      _tried = true;
      // Un precio real que no vale se corrige a la vista.
      if (_badPrice(_actual)) _moreOpen = true;
    });
    if (_title.text.trim().isEmpty ||
        _recipientId.isEmpty ||
        _badPrice(_planned) ||
        _badPrice(_actual)) {
      return null;
    }
    if (_isRequest &&
        _requestedBy == _other &&
        _requestName.text.trim().isEmpty) {
      return null;
    }
    return _draft();
  }

  Gift _draft() {
    RequestedBy? requestedBy;
    if (_isRequest) {
      if (_requestedBy == _other) {
        final name = _requestName.text.trim();
        requestedBy = RequestedByName(name);
      } else {
        requestedBy = RequestedByRecipient(_requestedBy);
      }
    }
    return Gift(
      id: widget.gift?.id ?? newId(),
      recipientId: _recipientId,
      title: _title.text.trim(),
      giverId: _giverId == _none ? null : _giverId,
      occasionId: _occasionId == _none ? null : _occasionId,
      status: _status,
      rawStatus: _status.name,
      plannedCents: _planned.text.trim().isEmpty ? null : _cents(_planned),
      actualCents: _actual.text.trim().isEmpty ? null : _cents(_actual),
      store: _optional(_store),
      url: _optional(_url),
      note: _optional(_note),
      size: _optional(_size),
      requestedBy: requestedBy,
      requestNote: _isRequest ? _optional(_requestNote) : null,
      surprise: _surprise,
      year: widget.gift?.year ?? clock.now().year,
    );
  }

  /// El motivo por el que este móvil no puede guardar regalos para la persona
  /// [id], o `null` si puede. En un regalo que se edita, su persona de siempre
  /// no se bloquea aquí: si hace falta, el guardado lo explica.
  ProtectedPersonReason? _blockedReason(
    Map<String, GiftRecipientAccess> access,
    String id,
  ) {
    final a = access[id];
    if (a == null || a.canSelect) {
      return null;
    }
    if (widget.gift?.recipientId == id) {
      return null;
    }
    return a.reason;
  }

  /// Si se ofrece «Visible para»: un regalo nuevo para alguien que tiene
  /// móvil en la familia, desde un móvil (la web no sugiere deseos).
  bool _canSuggestFor(String recipientId) =>
      _isNew && ref.read(canSuggestWishProvider(recipientId));

  /// Si la persona elegida es la de este móvil: no se le apuntan regalos.
  bool get _isOwnPerson =>
      _isNew &&
      _recipientId.isNotEmpty &&
      ref.read(wishReaderProvider) == _recipientId;

  /// Guarda el formulario como un deseo visible para la persona (ADR 0010):
  /// título, ocasión, talla, enlace y descripción.
  Future<void> _saveVisible() async {
    setState(() => _tried = true);
    if (_title.text.trim().isEmpty) {
      ref.read(hapticsProvider).medium();
      unawaited(_showFirstError());
      return;
    }
    String? text(TextEditingController c) {
      final value = c.text.trim();
      return value.isEmpty ? null : value;
    }

    setState(() {
      _busy = true;
      _rejected = null;
    });
    final patch = VisibleWishPatch(
      title: _title.text.trim(),
      year: clock.now().year,
      occasionId: _occasionId == _none ? null : _occasionId,
      size: text(_size),
      url: text(_url),
      description: text(_description),
    );
    // La persona de este móvil no recibe regalos: lo suyo es un deseo propio.
    final service = ref.read(wishServiceProvider);
    // Si revienta (el disco, IndexedDB), es un «no se ha guardado» más: el
    // editor no se queda «guardando».
    WishResult result;
    try {
      result = _isOwnPerson
          ? await service.createOwn(patch)
          : await service.suggest(_recipientId, patch);
    } on Object {
      result = const WishResult.failed(WishProblem.failed);
    }
    if (!mounted) return;
    if (!result.ok) {
      setState(() => _busy = false);
      closeKeyboardIfShort(context);
      showWishProblem(
        context,
        ref,
        result,
        name:
            ref
                .read(familyFullViewProvider)
                .recipientsById[_recipientId]
                ?.name ??
            '',
      );
      return;
    }
    ref.read(hapticsProvider).light();
    setState(() => _saved = true);
    _close(result.wishId);
  }

  Future<void> _save() async {
    if (_busy || _deleting) {
      return;
    }
    // Un deseo visible para la persona no se guarda en su bloque secreto: no
    // necesita la clave privada que pide el resto de regalos.
    if (_isOwnPerson || (_visible && _canSuggestFor(_recipientId))) {
      return _saveVisible();
    }
    final access = {
      for (final a
          in ref.read(giftRecipientAccessProvider).value ??
              const <GiftRecipientAccess>[])
        a.recipient.id: a,
    };
    if (_blockedReason(access, _recipientId) != null) {
      // El aviso junto a la persona ya lo explica: solo un toque de error.
      ref.read(hapticsProvider).medium();
      return;
    }
    final gift = _build();
    if (gift == null) {
      // No se ha guardado nada: un toque de error y la vista va hasta el
      // primer campo que lo explica (con el muelle de la app, y sin viaje con
      // «Reducir movimiento»).
      ref.read(hapticsProvider).medium();
      unawaited(_showFirstError());
      return;
    }
    final l10n = AppLocalizations.of(context);
    final original = widget.gift;
    final titleChanged =
        original == null ||
        original.title != gift.title ||
        original.recipientId != gift.recipientId;
    if (titleChanged) {
      final view = ref.read(familyViewWithWishPlansProvider);
      final pairs = duplicatesOf(view, gift);
      if (pairs.isNotEmpty) {
        final pair = pairs.first;
        final other = pair.first.id == gift.id ? pair.second : pair.first;
        final person = view.recipientsById[gift.recipientId]?.name ?? '';
        final giver = giverNameFor(l10n, view.resolveGiver(other.giverId));
        final keep = await _trackedDialog(
          quotedGiftId: other.id,
          () => showRegalosDialog<bool>(
            context,
            builder: (dialogContext) {
              final dt = RegalosTokens.of(dialogContext);
              return RegalosDialogSurface(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(
                        l10n.giftDuplicateTitle,
                        style: dt.styles.screenTitleSmall,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      l10n.giftDuplicateBody(other.title, person, giver),
                      style: dt.styles.body,
                    ),
                    const SizedBox(height: 20),
                    DialogButtonRow(
                      cancelLabel: l10n.giftDuplicateReview,
                      confirmLabel: l10n.giftDuplicateSave,
                      cancel: OutlinedButton(
                        style: regalosDialogCancelStyle(dt),
                        onPressed: () => closeOwnRoute(dialogContext, false),
                        child: Text(l10n.giftDuplicateReview),
                      ),
                      confirm: FilledButton(
                        style: regalosDialogPrimaryStyle(dt),
                        onPressed: () => closeOwnRoute(dialogContext, true),
                        child: Text(l10n.giftDuplicateSave),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        );
        if (keep != true) {
          return;
        }
      }
    }
    setState(() {
      _busy = true;
      _rejected = null;
    });
    // Guardar es una acción del usuario: si completa a la persona, se celebra.
    ref.read(celebrationArmedProvider.notifier).arm(gift.recipientId);
    if (gift.status == GiftStatus.delivered &&
        widget.gift?.status != GiftStatus.delivered) {
      ref.read(deliveredArmsProvider).arm(gift.id);
    }
    try {
      final controller = ref.read(familyControllerProvider.notifier);
      final personId = _giverPersonId;
      final result = personId == null
          ? await controller.upsertGiftResult(gift, original: _originalDraft)
          : await controller.upsertGiftWithGiverPerson(
              gift,
              personId,
              original: _originalDraft,
            );
      if (mounted && result != GiftWriteResult.saved) {
        // Otro móvil cambió algo mientras se editaba: no se ha guardado nada,
        // el aviso dice por qué y no se dibuja el visto.
        setState(() => _busy = false);
        closeKeyboardIfShort(context);
        showRegalosSnackBar(
          context,
          SnackBar(
            content: Text(
              giftWriteResultText(l10n, result, web: ref.read(webAppProvider)),
            ),
          ),
        );
      } else if (mounted) {
        // Solo lo que hace la persona lleva háptica. El visto se dibuja
        // mientras la tarjeta baja: no se espera a que termine.
        ref.read(hapticsProvider).light();
        setState(() => _saved = true);
        _close(gift.id);
      }
    } on GiverPersonNeedsPublicAdd catch (e) {
      // El regalo pasó a ser secreto con la persona ya elegida: no se crea en
      // silencio. El formulario se conserva; tras el paso explícito, la
      // persona queda elegida y se guarda con «Guardar».
      if (!mounted) {
        return;
      }
      setState(() => _busy = false);
      final person = ref
          .read(familyFullViewProvider)
          .allRecipientsById[e.personId];
      if (person != null) {
        // La persona sigue elegida: al guardar se resuelve su quién regala.
        final added = await addPersonAsGiverExplicitly(context, ref, person);
        if (added != null && mounted) {
          setState(() => _giverPersonId = person.id);
        }
      }
    } on ProtectedPersonException catch (e) {
      if (!mounted) {
        return;
      }
      final name =
          ref.read(familyFullViewProvider).recipientsById[e.personId]?.name ??
          '';
      if (e.savedLocally) {
        _savedLocally(gift, e.personId);
      } else {
        // No se ha guardado nada y el formulario se conserva: el motivo, junto
        // a los campos.
        ref.read(hapticsProvider).medium();
        closeKeyboardIfShort(context);
        final message = protectedGiftRejectedText(
          l10n,
          e.reason,
          name,
          web: ref.read(webAppProvider),
        );
        setState(() {
          _busy = false;
          _rejected = message;
        });
        unawaited(_errorReveal.show(_rejectedKey, fromTop: true));
      }
    } on Object catch (error) {
      if (mounted) {
        setState(() => _busy = false);
        closeKeyboardIfShort(context);
        showRegalosSnackBar(
          context,
          SnackBar(
            content: Text(
              isLocalSaveFailure(error)
                  ? l10n.webLocalSaveFailed
                  : l10n.giftSaveError,
            ),
          ),
        );
      }
    } finally {
      // Acabado el guardado, con o sin rechazo, se vuelve a mirar si el
      // regalo sigue autorizado (durante el guardado no se decidía nada).
      if (mounted) {
        _scheduleAuthorizationCheck();
      }
    }
  }

  /// El regalo secreto quedó cifrado solo en este móvil: se cierra el editor y
  /// el aviso dice que está pendiente de guardar y compartir (sin afirmar que
  /// se haya compartido), con la puerta a los pendientes.
  void _savedLocally(Gift gift, String personId) {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final style = regalosSnackBarStyle(context);
    final root = Navigator.of(context, rootNavigator: true).context;
    final notice = regalosSnackBar(
      context,
      SnackBar(
        persist: false,
        duration: const Duration(seconds: 8),
        content: Text(l10n.giftSavedLocally),
        action: SnackBarAction(
          label: l10n.giftSavedLocallyAction,
          onPressed: () {
            if (root.mounted) {
              unawaited(showPendingGiftsSheet(root, personId: personId));
            }
          },
        ),
      ),
      besideRail: SheetPane.anchorOf(context) != null,
    );
    ref.read(hapticsProvider).warning();
    setState(() => _saved = true);
    _close(gift.id);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(notice, snackBarAnimationStyle: style);
  }

  /// Abre o cierra «Más detalles». Al abrir, sube la vista para que los
  /// campos nuevos queden a la vista cuando acaba de desplegarse.
  void _toggleMore() {
    ref.read(hapticsProvider).light();
    final opening = !_moreOpen;
    setState(() => _moreOpen = opening);
    if (!opening) return;
    final reduce = RegalosMotion.of(context).reduce;
    Future<void>.delayed(
      reduce ? const Duration(milliseconds: 200) : RegalosSprings.snapDuration,
      () {
        final target = _moreKey.currentContext;
        if (!mounted || !_moreOpen || target == null || !target.mounted) {
          return;
        }
        unawaited(
          Scrollable.ensureVisible(
            target,
            alignment: 0.02,
            duration: reduce ? Duration.zero : RegalosSprings.snapDuration,
            curve: RegalosCurves.snap,
          ),
        );
      },
    );
  }

  /// Los campos de «Más detalles» que ya tienen datos, para la fila plegada.
  String _moreSummary(AppLocalizations l10n, {required bool visible}) {
    bool has(TextEditingController c) => c.text.trim().isNotEmpty;
    return [
      if (!visible && has(_actual)) l10n.giftFieldActualPrice,
      if (!visible && has(_store)) l10n.giftFieldStore,
      if (has(_url)) l10n.giftFieldUrl,
      if (has(_size)) l10n.giftFieldSize,
      if (visible && has(_description)) l10n.wishFieldDescription,
      if (!visible && has(_note)) l10n.giftFieldNote,
    ].join(' · ');
  }

  /// Lleva la vista hasta el primer campo con error, de arriba abajo, con su
  /// aviso a la vista.
  Future<void> _showFirstError() async {
    if (_recipientId.isEmpty) {
      // Lo siguiente es elegir persona: con poco alto, sin teclado.
      closeKeyboardIfShort(context);
      await _errorReveal.show(_recipientKey, fromTop: true);
      return;
    }
    final (key, focus) = _title.text.trim().isEmpty
        ? (_titleKey, _titleFocus)
        : _badPrice(_planned)
        ? (_priceKey, _plannedFocus)
        : _badPrice(_actual)
        ? (_actualKey, _actualFocus)
        : (_requestNameKey, _requestNameFocus);
    await _errorReveal.show(key);
    // El cursor se queda en el campo que hay que corregir.
    if (mounted) {
      focus.requestFocus();
    }
  }

  /// Cambia la persona: si la ocasión elegida es el cumpleaños de otra, ya no
  /// pega y se quita.
  void _pickRecipient(String id) {
    // La persona de este móvil no recibe regalos, solo deseos (en cualquiera
    // de los selectores): el editor se cierra llevando título, ocasión, talla,
    // enlace y descripción (nunca la nota privada ni los precios) y se abre
    // el de deseos. Nada se guarda hasta que se pulse «Guardar» allí.
    final onOwn = widget.onOwnPerson;
    if (_isNew && onOwn != null && ref.read(wishReaderProvider) == id) {
      String? text(TextEditingController c) {
        final value = c.text.trim();
        return value.isEmpty ? null : value;
      }

      onOwn(
        id,
        VisibleWishPatch(
          title: text(_title),
          occasionId: _occasionId == _none ? null : _occasionId,
          size: text(_size),
          url: text(_url),
          description: text(_description),
        ),
      );
      _close();
      return;
    }
    setState(() {
      _recipientId = id;
      _visible = widget.suggestVisible && ref.read(canSuggestWishProvider(id));
      final view = ref.read(familyFullViewProvider);
      if (_giverId != widget.gift?.giverId &&
          view.resolveGiver(_giverId)?.recipientId == id) {
        _giverId = _none;
      }
      if (_giverPersonId == id) {
        _giverPersonId = null;
      }
      if (widget.suggestedOccasionId != null && !_occasionPicked) {
        _occasionId = _proposedOccasion(view, id);
      }
      if (_occasionId != _none) {
        for (final o in view.occasions) {
          if (o.id == _occasionId &&
              o.kind == OccasionKind.birthday &&
              o.recipientId != null &&
              o.recipientId != id) {
            _occasionId = _none;
          }
        }
      }
    });
    // Sin pedir el foco para el título: con el dedo o el ratón abriría el
    // teclado solo. Con Tab, `showAnchoredPicker` ya lleva el foco al campo
    // siguiente.
  }

  /// Cambia quién regala con lo elegido en el selector: un quién regala, «Sin
  /// asignar» o una persona de la sección «Personas». Elegir a una persona no
  /// crea nada todavía (se asigna al guardar), salvo el paso explícito de un
  /// regalo secreto, que se confirma aparte.
  Future<void> _pickGiver(
    String value,
    String? currentId,
    List<GiverPersonCandidate> candidates,
  ) async {
    if (!value.startsWith(_personPrefix)) {
      _giverPicked = true;
      if (value != currentId || _giverPersonId != null) {
        setState(() {
          _giverId = value;
          _giverPersonId = null;
        });
      }
      return;
    }
    final personId = value.substring(_personPrefix.length);
    final candidate = candidates
        .where((c) => c.person.id == personId)
        .firstOrNull;
    if (candidate == null) {
      return;
    }
    if (!candidate.needsPublicAdd) {
      setState(() => _giverPersonId = personId);
      return;
    }
    final added = await _trackedDialog(
      () => addPersonAsGiverExplicitly(context, ref, candidate.person),
    );
    if (added != null && mounted) {
      setState(() => _giverPersonId = personId);
    }
  }

  /// Sin ninguna persona: crea la primera con la hoja de siempre y la deja
  /// elegida.
  Future<void> _addPerson() async {
    final l10n = AppLocalizations.of(context);
    final people = ref.read(familyFullViewProvider).recipients;
    final result = await _trackedDialog(
      () => showPersonSheet(context, defaultColorIndex: people.length),
    );
    if (result == null || !mounted) {
      return;
    }
    await saveRecipient(ref, l10n, result);
    if (mounted) {
      _pickRecipient(result.id);
    }
  }

  Future<void> _delete() async {
    final l10n = AppLocalizations.of(context);
    final gift = widget.gift;
    if (gift == null || _busy || _deleting || _saved) {
      return;
    }
    final ok = await _trackedDialog(
      () => showRegalosConfirm(
        context,
        title: l10n.confirmDeleteTitle(gift.title),
        body: deleteReachesOthers(ref) ? l10n.confirmDeleteBody : '',
        confirmLabel: l10n.actionEliminate,
        cancelLabel: l10n.actionCancel,
      ),
    );
    if (!ok || !mounted || _busy || _deleting || _saved || _closing) {
      return;
    }
    // En móvil el regalo sigue visible hasta que se guarda la lápida. Todo
    // lo que necesita el aviso se toma antes de cerrar el editor.
    final controller = ref.read(familyControllerProvider.notifier);
    final web = ref.read(webAppProvider);
    final messenger = ScaffoldMessenger.of(context);
    final style = regalosSnackBarStyle(context);
    final clearance = SnackBarOriginClearance.of(context);
    final undoError = regalosSnackBar(
      context,
      SnackBar(content: Text(l10n.obSaveError)),
      clearance: clearance,
    );
    final unavailable = regalosSnackBar(
      context,
      SnackBar(content: Text(l10n.giftUndoUnavailable)),
      clearance: clearance,
    );
    final container = ProviderScope.containerOf(context, listen: false);
    final visibility = TickerMode.getValuesNotifier(context);
    bool canShowNotice() {
      if (!messenger.mounted) return false;
      if (web) return true;
      if (!visibility.value.enabled) return false;
      final lock = container.read(lockControllerProvider).asData?.value;
      return lock != null && !lock.locked && !lock.needsSetup;
    }

    // El aviso sale cuando el editor ya ha bajado: lo pinta la pantalla de
    // debajo, y si es la de las pestañas va centrado junto al raíl.
    SnackBar undoNotice(Duration duration) => regalosSnackBar(
      context,
      SnackBar(
        // Con acción, Flutter la deja fija hasta que se toca: que caduque,
        // siempre antes que el borrado pendiente (ver [FamilyController.undoWindow]).
        persist: false,
        duration: duration,
        content: Text(
          web
              ? l10n.giftDeletedNotice(gift.title)
              : l10n.giftDeletePendingNotice(gift.title),
        ),
        action: SnackBarAction(
          label: l10n.actionUndo,
          onPressed: () async {
            try {
              if (!await controller.undoDeleteGift(gift.id) &&
                  !web &&
                  canShowNotice()) {
                messenger.showSnackBar(
                  unavailable,
                  snackBarAnimationStyle: style,
                );
              }
            } on Object {
              if (web) rethrow;
              if (canShowNotice()) {
                messenger.showSnackBar(
                  undoError,
                  snackBarAnimationStyle: style,
                );
              }
            }
          },
        ),
      ),
      besideRail: SheetPane.anchorOf(context) != null,
      clearance: clearance,
    );
    ref.read(hapticsProvider).medium();
    if (web) ref.read(recentlyDeletedProvider.notifier).add(gift.id);
    setState(() => _deleting = true);
    var pending = false;
    try {
      pending = await controller.deleteGiftWithUndo(gift.id);
    } on Object {
      if (mounted && canShowNotice()) {
        showRegalosSnackBar(context, SnackBar(content: Text(l10n.deleteError)));
      }
    } finally {
      if (!pending) {
        // Falló o no borró nada: el regalo sigue ahí y se vuelve a mirar si
        // sigue autorizado.
        if (mounted) {
          setState(() => _deleting = false);
          _scheduleAuthorizationCheck();
        } else {
          _deleting = false;
        }
      }
    }
    if (!pending || !mounted) return;
    SnackBar? notice;
    if (canShowNotice()) {
      final commonV4 = ref.read(isCommonV4ViewProvider);
      final remaining = web
          ? FamilyController.undoNoticeDuration
          : (await controller.visibleGiftDeleteDeadline(gift.id))
                ?.difference(clock.now());
      if (!mounted) return;
      if (remaining == null || remaining <= Duration.zero) {
        notice = unavailable;
      } else {
        final projection = ref.read(authorizedProjectionProvider);
        if (web ||
            commonV4 ||
            (!projection.isLoading &&
                !projection.hasError &&
                ref
                    .read(familyFullViewProvider)
                    .allGifts
                    .any((g) => g.id == gift.id))) {
          notice = undoNotice(
            remaining < FamilyController.undoNoticeDuration
                ? remaining
                : FamilyController.undoNoticeDuration,
          );
        }
      }
    }
    _close();
    if (notice != null && canShowNotice()) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(notice, snackBarAnimationStyle: style);
    }
  }

  void _scheduleAuthorizationCheck() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkAuthorization());
  }

  /// Si el regalo que se edita ya no está en la proyección autorizada de este
  /// móvil (otro móvil lo movió a una persona protegida que es «Yo» aquí, por
  /// ejemplo), el editor se cierra solo, sin guardar y retirando el
  /// formulario, con un aviso. El regalo tiene que estar vivo en la vista
  /// autorizada: una lápida en el común (el regalo pasó a un ámbito secreto)
  /// tampoco vale. El cierre espera a que la proyección termine sin error
  /// y a que no haya un guardado en curso.
  void _checkAuthorization() {
    if (!mounted || _revoked || _closing) {
      return;
    }
    final projection = ref.read(authorizedProjectionProvider);
    final uncertain = projection.isLoading || projection.hasError;
    final view = ref.read(familyFullViewProvider);
    // Un diálogo con contenido de un regalo no sigue abierto con la
    // autorización incierta ni si el otro regalo que cita ya no se ve (también
    // al crear un regalo nuevo).
    if (_dialogs.isNotEmpty) {
      final visible = ref.read(familyViewWithWishPlansProvider);
      if (uncertain ||
          _dialogs.values.any(
            (id) => id != null && !visible.allGifts.any((g) => g.id == id),
          )) {
        _closeDialogs();
      }
    }
    final gift = widget.gift;
    if (gift == null || _saved || _busy || _deleting || uncertain) {
      return;
    }
    // La misma regla que la lista: el regalo tiene que estar en la vista
    // autorizada (un regalo vivo cuyo destinatario tiene lápida no está).
    if (ref.read(familyStateProvider) == null ||
        view.allGifts.any((g) => g.id == gift.id)) {
      return;
    }
    _revokeAccess();
  }

  void _revokeAccess() {
    // Antes de vaciar los campos: si había cambios sin guardar, se dice.
    final notice = revokedNotice(
      context,
      web: ref.read(webAppProvider),
      lost: _dirty,
      besideRail: SheetPane.anchorOf(context) != null,
    );
    for (final c in [
      _title,
      _planned,
      _actual,
      _store,
      _url,
      _note,
      _description,
      _size,
      _requestNote,
      _requestName,
    ]) {
      c.clear();
    }
    ref.read(hapticsProvider).warning();
    setState(() => _revoked = true);
    // Los diálogos con contenido del regalo se cierran con el editor.
    _closing = true;
    _closeDialogs();
    if (widget.asPanel) {
      widget.onClose?.call(null);
    } else {
      final route = ModalRoute.of(context);
      if (route != null && route.isCurrent) {
        Navigator.of(context).pop();
      } else if (route != null && route.isActive) {
        Navigator.of(context).removeRoute(route);
      }
    }
    notice();
  }

  @override
  Widget build(BuildContext context) =>
      GiftsSecureScope(child: _buildEditor(context));

  Widget _buildEditor(BuildContext context) {
    // En la web, lo que habla del propio dispositivo dice «este ordenador».
    final web = ref.watch(webAppProvider);
    ref.listen(familyStateProvider, (_, _) => _scheduleAuthorizationCheck());
    ref.listen(
      familyViewWithWishPlansProvider,
      (_, _) => _scheduleAuthorizationCheck(),
    );
    ref.listen(
      authorizedProjectionProvider,
      (_, _) => _scheduleAuthorizationCheck(),
    );
    if (_revoked) {
      return const SizedBox.expand();
    }
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final view = ref.watch(familyFullViewProvider);
    final projectionAsync = ref.watch(authorizedProjectionProvider);
    final projection = projectionAsync.value;
    // La vista autorizada también puede ser provisional mientras carga.
    // Comprueba el regalo aquí, antes del cierre que se decide tras pintar.
    final gift = widget.gift;
    final hideForm =
        gift != null &&
        (projectionAsync.hasError ||
            !view.allGifts.any((g) => g.id == gift.id) ||
            (_busy && !_saved));
    final labels = OccasionLabels(l10n, view.recipientsById);
    final people = view.recipients;
    final givers = view.selectableGiversFor(_recipientId);
    // Las personas de la familia que aún no son quién regala. En un regalo
    // secreto (o para una persona protegida) hay que añadirlas antes por un
    // paso explícito.
    final giftProtected =
        (widget.gift != null &&
            projection?.secretGiftIds.contains(widget.gift!.id) == true) ||
        projection?.policies[_recipientId]?.hideOwnGifts == true;
    final giverPeople = _recipientId.isEmpty
        ? const <GiverPersonCandidate>[]
        : personSectionOf(
            view.giverPersonCandidatesFor(
              _recipientId,
              protected: giftProtected,
            ),
          );
    // La persona elegida en «Personas» se resuelve con la vista de ahora: si
    // entre tanto tiene un quién regala activo (se dio de alta en otro móvil o
    // en el paso explícito), el campo muestra ese; si no, a la persona.
    final chosenPerson = _giverPersonId;
    final chosenGiver = chosenPerson == null
        ? null
        : view.giverForPerson(chosenPerson);
    final chosenActive = chosenGiver != null && !chosenGiver.archived
        ? (view.resolveGiver(chosenGiver.id)?.id ?? chosenGiver.id)
        : null;
    final chosenLabel = chosenPerson == null
        ? null
        : view.giverForPersonLabel(chosenPerson);
    final selectedGiver = view.resolveGiver(_giverId);
    final selectedIsAvailable = givers.any((g) => g.id == selectedGiver?.id);
    final historicalGiver =
        selectedIsAvailable || _giverId != widget.gift?.giverId
        ? null
        : selectedGiver;
    final occasions = [
      for (final o in view.occasions)
        if (!o.archived || o.id == widget.gift?.occasionId) o,
    ];
    // El primer regalo de una persona: la próxima ocasión y «Nosotros» se
    // sugieren bajo su campo, sin elegirlos por nadie.
    final firstGift =
        widget.gift == null &&
        _recipientId.isNotEmpty &&
        !view.allGifts.any((g) => g.recipientId == _recipientId);
    final nextOccasion = firstGift
        ? _nextOccasionFor(view, _recipientId)
        : null;
    final homeGiver = firstGift
        ? givers.where((g) => !g.archived && isDefaultUsGiver(g)).firstOrNull ??
              givers.where((g) => !g.archived && g.householdPays).firstOrNull
        : null;
    final unassigned = _giverId == _none && chosenPerson == null;
    // Regalos en secreto: las personas protegidas que este móvil no puede
    // elegir salen apagadas, con su motivo.
    final access = {
      for (final a
          in ref.watch(giftRecipientAccessProvider).value ??
              const <GiftRecipientAccess>[])
        a.recipient.id: a,
    };
    PickerOption<String> personOption(Recipient p, {required bool gated}) {
      // A quien se le puede sugerir un deseo visible se le puede elegir aunque
      // este móvil no pueda guardarle una sorpresa: el deseo no la necesita.
      // La persona de este móvil tampoco se bloquea: lo suyo son deseos, y al
      // elegirla se abre el editor de deseos.
      final reason =
          gated &&
              !(_isNew &&
                  (ref.watch(canSuggestWishProvider(p.id)) ||
                      ref.watch(wishReaderProvider) == p.id))
          ? _blockedReason(access, p.id)
          : null;
      return PickerOption(
        value: p.id,
        label: p.name,
        enabled: reason == null,
        hint: reason == null
            ? null
            : protectionReasonText(l10n, reason, p.name, web: web),
        leading: PersonAvatar(name: p.name, colorIndex: p.colorIndex, size: 28),
      );
    }

    final personOptions = [
      // Quien solo regala no es destinatario; solo se conserva en un regalo
      // que ya era suyo (historia).
      for (final p in people)
        if (!p.noGifts || p.id == widget.gift?.recipientId)
          // Un regalo nuevo no se apunta a una persona archivada (salvo que
          // ya esté elegida).
          if (!_isNew || !p.archived || p.id == _recipientId)
            personOption(p, gated: true),
    ];
    // Quien lo pidió puede ser cualquiera: ahí no se apaga a nadie.
    final requesterOptions = [
      for (final p in people)
        if (!_isNew || !p.archived || p.id == _recipientId)
          personOption(p, gated: false),
    ];
    final blockedReason = _blockedReason(access, _recipientId);
    final blockedName = people
        .where((p) => p.id == _recipientId)
        .map((p) => p.name)
        .firstOrNull;
    // Aviso junto a la persona cuando no se puede guardar para ella.
    final canSuggest =
        !web && _isNew && ref.watch(canSuggestWishProvider(_recipientId));
    final visible = canSuggest && _visible;
    final recipientNotice = UnfoldSection(
      show: blockedReason != null && !visible,
      child: Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Semantics(
          liveRegion: true,
          child: WarningBox(
            blockedReason == null
                ? ''
                : protectionReasonText(
                    l10n,
                    blockedReason,
                    blockedName ?? '',
                    web: web,
                  ),
          ),
        ),
      ),
    );
    final selfId = ref.watch(selfRecipientIdProvider);
    final ownRestricted =
        ref.watch(ownGiftRequestStateProvider).value ==
        OwnGiftRequestState.protectionRestricted;
    // Para qué año es, cuando no es este: la celebración que ya tiene el
    // regalo que se edita o, si no, la próxima.
    final today = clock.now();
    String occasionLabel(Occasion o) {
      final gift = widget.gift;
      final own = gift != null && gift.occasionId == o.id
          ? editionOf(gift, o)?.year
          : null;
      final year = own ?? nextDateOf(o, today)?.year ?? o.year;
      return year == null || year == today.year
          ? labels.of(o)
          : l10n.occasionOfYear(labels.of(o), year);
    }

    final occasionOptions = _occasionOptions(
      l10n,
      labels,
      occasions,
      t,
      labelOf: occasionLabel,
    );
    const gap = SizedBox(height: 16);

    final dialog = widget.asDialog;
    final panel = widget.asPanel;
    final title = _isNew ? l10n.giftEditorNewTitle : l10n.giftEditorEditTitle;
    // Ya guardado el botón se queda con su color: el visto sigue
    // dibujándose mientras baja la tarjeta.
    final VoidCallback? onSave = _saved
        ? () {}
        : (_busy || _deleting ? null : _save);
    // Guardar y borrar no se solapan: mientras una está en curso, la otra no
    // responde (en la hoja, el panel y el diálogo).
    final VoidCallback? onDelete = _busy || _saved || _deleting
        ? null
        : _delete;
    final saveChild = _saved
        ? DrawnCheck(color: t.onFill, size: 22, strokeWidth: 2.4)
        : Text(l10n.actionSave);
    final bodyList = LayoutBuilder(
      builder: (context, box) {
        // Dos columnas desde 1280 de ventana (la hoja de 880): lo
        // que identifica el regalo a la izquierda y su detalle a la
        // derecha. Por debajo, una columna, como siempre.
        final two =
            RegalosLayout.isDesktop(MediaQuery.sizeOf(context).width) &&
            box.maxWidth >= RegalosLayout.editorTwoColumnsMinWidth;
        final identity = <Widget>[
          // El guardado se rechazó: el motivo, arriba, y el formulario
          // intacto.
          UnfoldSection(
            key: _rejectedKey,
            show: _rejected != null,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Semantics(
                liveRegion: true,
                child: WarningBox(_rejected ?? ''),
              ),
            ),
          ),
          if (_choosing) ...[
            _RecipientChooser(
              key: _recipientKey,
              label: l10n.fieldFor,
              options: personOptions,
              value: _recipientId,
              invalid: _tried && _recipientId.isEmpty,
              onChanged: _pickRecipient,
              onAddPerson: _addPerson,
              track: (open) => _trackedDialog(open),
            ),
            recipientNotice,
            gap,
          ],
          TextField(
            autofillHints: _editorAutofillHints,
            key: _titleKey,
            controller: _title,
            focusNode: _titleFocus,
            // Solo al abrir: tras un guardado que no sale, el campo que vuelve
            // a montarse al subir la lista no reabre el teclado.
            autofocus:
                _isNew && !_tried && (!_choosing || _recipientId.isNotEmpty),
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.next,
            decoration: InputDecoration(
              labelText: l10n.giftFieldTitle,
              hintText: l10n.giftFieldTitleHint,
              errorText: _tried && _title.text.trim().isEmpty
                  ? l10n.giftFieldTitleRequired
                  : null,
            ),
            onChanged: (_) {
              if (_tried) {
                setState(() {});
              }
            },
          ),
          gap,
          // «Visible para [persona]» (ADR 0010): por defecto apagado, y es
          // una sorpresa como siempre.
          if (canSuggest) ...[
            SwitchRow(
              key: const ValueKey<String>('gift-visible-switch'),
              title: l10n.giftVisibleSwitch(blockedName ?? ''),
              // Fijo, se dice por qué no cabe una sorpresa.
              hint: widget.suggestVisible
                  ? l10n.giftVisibleNoSurprise(blockedName ?? '')
                  : l10n.giftVisibleHint(blockedName ?? ''),
              value: _visible,
              // Con el bloque cerrado no hay otra forma de guardar: fijo.
              onChanged: widget.suggestVisible
                  ? null
                  : (v) => setState(() => _visible = v),
            ),
            gap,
          ],
          if (!_choosing) ...[
            PickerField<String>(
              track: (open) => _trackedDialog(open),
              label: l10n.fieldFor,
              value: _recipientId,
              options: personOptions,
              onChanged: _pickRecipient,
            ),
            recipientNotice,
            gap,
          ],
          UnfoldSection(
            show: !visible,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                PickerField<String>(
                  track: (open) => _trackedDialog(open),
                  label: l10n.fieldGiver,
                  value: chosenPerson != null
                      ? (chosenActive ?? '$_personPrefix$chosenPerson')
                      : (selectedIsAvailable || historicalGiver != null
                            ? selectedGiver!.id
                            : _none),
                  options: [
                    PickerOption(
                      value: _none,
                      label: l10n.giverUnassigned,
                      leading: const GiverDot(size: 12),
                    ),
                    for (final g in givers)
                      PickerOption(
                        value: g.id,
                        label: giverNameFor(l10n, g),
                        leading: GiverDot(colorIndex: g.colorIndex, size: 12),
                      ),
                    if (historicalGiver != null)
                      PickerOption(
                        value: historicalGiver.id,
                        label: giverNameFor(l10n, historicalGiver),
                        leading: GiverDot(
                          colorIndex: historicalGiver.colorIndex,
                          size: 12,
                        ),
                        enabled: false,
                      ),
                    for (final c in giverPeople)
                      PickerOption(
                        value: '$_personPrefix${c.person.id}',
                        label: c.person.name,
                        group: l10n.giverPeopleSection,
                        hint: personCandidateHint(l10n, c),
                        leading: PersonAvatar(
                          name: c.person.name,
                          colorIndex: c.person.colorIndex,
                          size: 28,
                        ),
                      ),
                    // La elegida sigue ahí aunque ya no sea una candidata.
                    if (chosenPerson != null &&
                        chosenActive == null &&
                        chosenLabel != null &&
                        !giverPeople.any((c) => c.person.id == chosenPerson))
                      PickerOption(
                        value: '$_personPrefix$chosenPerson',
                        label: chosenLabel,
                        group: l10n.giverPeopleSection,
                        leading: PersonAvatar(
                          name: chosenLabel,
                          colorIndex:
                              view
                                  .allRecipientsById[chosenPerson]
                                  ?.colorIndex ??
                              0,
                          size: 28,
                        ),
                      ),
                  ],
                  onChanged: (v) =>
                      _pickGiver(v, selectedGiver?.id, giverPeople),
                ),
                _Suggestion(
                  chipKey: const ValueKey<String>('suggest-giver'),
                  show: homeGiver != null && unassigned && !_giverPicked,
                  label: homeGiver == null ? '' : giverNameFor(l10n, homeGiver),
                  color: t.giver(homeGiver?.colorIndex ?? 0),
                  onColor: t.giverOn(homeGiver?.colorIndex ?? 0),
                  onTap: () => setState(() {
                    _giverPicked = true;
                    _giverId = homeGiver!.id;
                    _giverPersonId = null;
                  }),
                ),
                gap,
              ],
            ),
          ),
          PickerField<String>(
            track: (open) => _trackedDialog(open),
            label: l10n.fieldOccasion,
            value: occasions.any((o) => o.id == _occasionId)
                ? _occasionId
                : _none,
            options: occasionOptions,
            onChanged: (v) => setState(() {
              _occasionPicked = true;
              _occasionId = v;
            }),
          ),
          _Suggestion(
            chipKey: const ValueKey<String>('suggest-occasion'),
            show:
                !visible &&
                nextOccasion != null &&
                _occasionId == _none &&
                !_occasionPicked,
            label: nextOccasion == null ? '' : labels.of(nextOccasion),
            color: t.ink,
            onColor: t.sheet,
            onTap: () => setState(() {
              _occasionPicked = true;
              _occasionId = nextOccasion!.id;
            }),
          ),
          gap,
          UnfoldSection(
            show: !visible,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    l10n.fieldStatus,
                    style: t.styles.label.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                const SizedBox(height: 8),
                ChoiceGrid(
                  leadingSize: kStatusChoiceGlyph,
                  leadingGap: kStatusChoiceGap,
                  items: [
                    for (final status in GiftStatus.values)
                      statusChoice(
                        l10n,
                        status,
                        selected: status == _status,
                        onTap: () => setState(() => _status = status),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ];
        final moreFields = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            UnfoldSection(
              show: !visible,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    autofillHints: _editorAutofillHints,
                    key: _actualKey,
                    controller: _actual,
                    focusNode: _actualFocus,
                    keyboardType: moneyKeyboard,
                    inputFormatters: moneyInputFormatters,
                    // El aviso se quita en cuanto el importe vale.
                    onChanged: (_) {
                      if (_tried) setState(() {});
                    },
                    decoration: InputDecoration(
                      labelText: l10n.giftFieldActualPrice,
                      suffixText: '€',
                      errorText: _tried && _badPrice(_actual)
                          ? l10n.giftPriceInvalid
                          : null,
                      errorMaxLines: 3,
                    ),
                  ),
                  gap,
                  TextField(
                    autofillHints: _editorAutofillHints,
                    controller: _store,
                    textCapitalization: TextCapitalization.sentences,
                    // Solo salta con lo que escribe la persona, no con el
                    // relleno del enlace: desde ahí, la tienda ya es suya.
                    onChanged: (_) {
                      _storeTouched = true;
                      _autoStore = null;
                    },
                    decoration: InputDecoration(labelText: l10n.giftFieldStore),
                  ),
                  gap,
                ],
              ),
            ),
            TextField(
              autofillHints: _editorAutofillHints,
              controller: _url,
              keyboardType: TextInputType.url,
              autocorrect: false,
              onChanged: _onUrlChanged,
              decoration: InputDecoration(
                labelText: l10n.giftFieldUrl,
                suffixIcon: _openLinkButton(l10n),
                suffixIconConstraints: const BoxConstraints(
                  minWidth: 48,
                  minHeight: 48,
                ),
              ),
            ),
            gap,
            TextField(
              autofillHints: _editorAutofillHints,
              controller: _size,
              decoration: InputDecoration(labelText: l10n.giftFieldSize),
            ),
            gap,
            TextField(
              autofillHints: _editorAutofillHints,
              // Un campo distinto para cada uso: la descripción pública y
              // la nota privada tienen cada una su borrador.
              key: ValueKey<String>(visible ? 'gift-description' : 'gift-note'),
              controller: visible ? _description : _note,
              minLines: 2,
              maxLines: 4,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                labelText: visible
                    ? l10n.wishFieldDescription
                    : l10n.giftFieldNote,
              ),
            ),
          ],
        );
        // Lo esencial a la vista: el precio previsto y los dos interruptores que
        // cambian cómo se enseña el regalo (encargo y sorpresa). El resto de
        // campos, opcionales, van plegados en «Más detalles».
        final details = <Widget>[
          UnfoldSection(
            show: !visible,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    l10n.giftPriceSection,
                    style: t.styles.label.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  key: _priceKey,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextField(
                        autofillHints: _editorAutofillHints,
                        controller: _planned,
                        focusNode: _plannedFocus,
                        keyboardType: moneyKeyboard,
                        inputFormatters: moneyInputFormatters,
                        onChanged: (_) {
                          if (_tried) setState(() {});
                        },
                        decoration: InputDecoration(
                          labelText: l10n.giftFieldPlanned,
                          suffixText: '€',
                          errorText: _tried && _badPrice(_planned)
                              ? l10n.giftPriceInvalid
                              : null,
                          errorMaxLines: 3,
                        ),
                      ),
                    ),
                  ],
                ),
                // Solo se rehace el aviso mientras se escribe el importe.
                ListenableBuilder(
                  listenable: Listenable.merge([_planned, _actual]),
                  builder: (context, _) => UnfoldSection(
                    show:
                        unassigned &&
                        ((_cents(_planned) ?? 0) > 0 ||
                            (_cents(_actual) ?? 0) > 0),
                    child: SizedBox(
                      width: double.infinity,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(2, 6, 0, 0),
                        child: Semantics(
                          liveRegion: true,
                          child: Text(
                            l10n.giftAmountNotCounted,
                            style: t.styles.meta,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                gap,
                SwitchRow(
                  title: l10n.giftRequestSwitch,
                  value: _isRequest,
                  onChanged: (v) => setState(() => _isRequest = v),
                ),
                // Los campos del pedido se despliegan al activar el
                // interruptor y se pliegan al apagarlo.
                UnfoldSection(
                  show: _isRequest,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SizedBox(height: 12),
                      PickerField<String>(
                        track: (open) => _trackedDialog(open),
                        label: l10n.giftRequestedByField,
                        value:
                            _requestedBy == _other ||
                                people.any((p) => p.id == _requestedBy)
                            ? _requestedBy
                            : _other,
                        options: [
                          ...requesterOptions,
                          PickerOption(
                            value: _other,
                            label: l10n.giftRequestedByOther,
                          ),
                        ],
                        onChanged: (v) => setState(() => _requestedBy = v),
                      ),
                      // Mientras la protección de la propia persona esté activa,
                      // este móvil no puede crear ni ver sus peticiones.
                      UnfoldSection(
                        show:
                            ownRestricted &&
                            selfId != null &&
                            _requestedBy == selfId,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Semantics(
                            liveRegion: true,
                            child: WarningBox(
                              web
                                  ? l10n.giftOwnRequestRestrictedWeb
                                  : l10n.giftOwnRequestRestricted,
                            ),
                          ),
                        ),
                      ),
                      UnfoldSection(
                        show: _requestedBy == _other,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: TextField(
                            autofillHints: _editorAutofillHints,
                            key: _requestNameKey,
                            controller: _requestName,
                            focusNode: _requestNameFocus,
                            textCapitalization: TextCapitalization.words,
                            decoration: InputDecoration(
                              labelText: l10n.giftRequestedByName,
                              errorText:
                                  _tried && _requestName.text.trim().isEmpty
                                  ? l10n.fieldNameRequired
                                  : null,
                            ),
                            onChanged: (_) {
                              if (_tried) {
                                setState(() {});
                              }
                            },
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        autofillHints: _editorAutofillHints,
                        controller: _requestNote,
                        minLines: 1,
                        maxLines: 3,
                        textCapitalization: TextCapitalization.sentences,
                        decoration: InputDecoration(
                          labelText: l10n.giftRequestNote,
                        ),
                      ),
                    ],
                  ),
                ),
                gap,
                SwitchRow(
                  title: l10n.giftSurpriseSwitch,
                  hint: l10n.giftSurpriseHint,
                  value: _surprise,
                  onChanged: (v) => setState(() => _surprise = v),
                ),
                gap,
              ],
            ),
          ),
          // Con las dos columnas (diálogo y panel anchos) cabe todo: sin
          // pliegue. En una columna, lo opcional va en «Más detalles».
          if (two)
            moreFields
          else
            MoreDetails(
              key: _moreKey,
              title: l10n.giftMoreDetails,
              open: _moreOpen,
              onToggle: _toggleMore,
              summary: _moreSummary(l10n, visible: visible),
              child: moreFields,
            ),
          // En el panel del tablero y en el diálogo de escritorio, «Borrar
          // regalo» va en el pie (a la izquierda, como botón de texto): al
          // final de la lista se cortaba con el pie al desplazarse.
          if (!_isNew && !panel && !dialog) ...[
            const SizedBox(height: 24),
            DangerButton(label: l10n.giftDelete, onPressed: onDelete),
          ],
        ];
        return ListView(
          controller: _scroll,
          scrollCacheExtent: _errorReveal.listCacheExtent,
          // En el diálogo la lista mide lo que su contenido y solo
          // se desplaza si no cabe en la ventana.
          shrinkWrap: dialog,
          padding: panel
              ? const EdgeInsets.fromLTRB(20, 8, 20, 24)
              : (dialog
                    ? const EdgeInsets.fromLTRB(24, 8, 24, 24)
                    // En la hoja, el margen de arriba lo pone
                    // [ShortSheetHeader].
                    : const EdgeInsets.fromLTRB(16, 0, 16, 24)),
          children: two
              ? [
                  const ShortSheetHeader(),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: identity,
                        ),
                      ),
                      const SizedBox(width: 24),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: details,
                        ),
                      ),
                    ],
                  ),
                  const ShortSheetFooter(),
                ]
              : [
                  const ShortSheetHeader(),
                  ...identity,
                  gap,
                  ...details,
                  const ShortSheetFooter(),
                ],
        );
      },
    );
    // Los campos del panel miden lo mismo que los de la hoja: 48 de alto, del
    // tema.
    final body = hideForm
        ? const SizedBox.expand()
        : _errorReveal.watch(bodyList);
    // Esc cierra el editor, como la «x» de la cabecera (la hoja no se cierra
    // tocando fuera: tiene datos sin guardar). Ya guardado o guardando, no. El
    // foco es de la tarjeta desde que se abre (en un regalo nuevo lo toma el
    // título): así Esc llega aunque no se haya tocado nada.
    // Volver (gesto, botón del sistema, Esc, arrastrar la hoja o tocar fuera)
    // pasa por aquí: con cambios sin guardar se pregunta antes de descartarlos.
    // El panel de la web no es una ruta: no hay nada que interceptar.
    return PopScope(
      canPop: widget.asPanel,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          unawaited(_requestClose());
        }
      },
      child: Focus(
        focusNode: _formFocus,
        autofocus: !(_isNew && (!_choosing || _recipientId.isNotEmpty)),
        skipTraversal: true,
        // Sin nodo de accesibilidad propio: uniría lo de debajo en uno solo.
        includeSemantics: false,
        onKeyEvent: (node, event) {
          if (event is! KeyDownEvent ||
              event.logicalKey != LogicalKeyboardKey.escape ||
              _busy ||
              _saved) {
            return KeyEventResult.ignored;
          }
          if (widget.asPanel) {
            unawaited(_requestClose());
          } else {
            unawaited(Navigator.of(context).maybePop());
          }
          return KeyEventResult.handled;
        },
        child: panel
            // Panel fijo de la derecha del tablero de la web: cabecera con su
            // «x», el formulario ocupando el alto y «Cancelar» y «Guardar»
            // abajo a la derecha. No tapa nada: la pantalla de al lado se
            // estrecha.
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  WithGroupName(
                    child: ScreenHeader(
                      title: title,
                      compactTitle: true,
                      actions: [
                        Semantics(
                          button: true,
                          label: l10n.actionClose,
                          excludeSemantics: true,
                          onTap: _busy || _saved ? null : _requestClose,
                          child: Tooltip(
                            message: l10n.actionClose,
                            excludeFromSemantics: true,
                            child: SizedBox.square(
                              dimension: 44,
                              child: InkResponse(
                                onTap: _busy || _saved ? null : _requestClose,
                                radius: 22,
                                child: Center(
                                  child: StrokeIcon(
                                    AppIcons.close,
                                    size: 22,
                                    color: t.text,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(child: body),
                  Container(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
                    decoration: BoxDecoration(
                      border: Border(top: BorderSide(color: t.separator)),
                    ),
                    child: EditorFooterRow(
                      start: _isNew
                          ? null
                          : DangerButton(
                              label: l10n.giftDelete,
                              onPressed: onDelete,
                              compact: true,
                            ),
                      end: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          TextButton(
                            onPressed: _busy || _saved ? null : _requestClose,
                            child: Text(l10n.actionCancel),
                          ),
                          const SizedBox(width: 8),
                          FilledButton(onPressed: onSave, child: saveChild),
                        ],
                      ),
                    ),
                  ),
                ],
              )
            : dialog
            // En escritorio es un diálogo: cabecera sin flecha, el formulario
            // con el alto de su contenido (y desplazable si no cabe) y
            // «Cancelar» y «Guardar» abajo a la derecha.
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  WithGroupName(
                    child: ScreenHeader(title: title, compactTitle: true),
                  ),
                  Flexible(child: body),
                  Container(
                    padding: const EdgeInsets.fromLTRB(24, 12, 24, 16),
                    decoration: BoxDecoration(
                      border: Border(top: BorderSide(color: t.separator)),
                    ),
                    child: EditorFooterRow(
                      start: _isNew
                          ? null
                          : DangerButton(
                              label: l10n.giftDelete,
                              onPressed: onDelete,
                              compact: true,
                            ),
                      end: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          TextButton(
                            onPressed: _busy || _saved ? null : _requestClose,
                            child: Text(l10n.actionCancel),
                          ),
                          const SizedBox(width: 8),
                          FilledButton(onPressed: onSave, child: saveChild),
                        ],
                      ),
                    ),
                  ),
                ],
              )
            : EdgeSwipeBack(
                onBack: () => unawaited(_requestClose()),
                enabled: !_closeBlocked,
                child: EditorSheetBody(
                  headerExtra: ref.watch(hasSeveralGroupsProvider)
                      ? GroupNameLabel.heightFor(
                          MediaQuery.textScalerOf(context).scale(16) / 16,
                        )
                      : 0,
                  header: WithGroupName(
                    child: ScreenHeader(
                      title: title,
                      onBack: () => unawaited(_requestClose()),
                      backLabel: l10n.actionClose,
                      compactTitle: true,
                    ),
                  ),
                  body: body,
                  primary: FilledButton(onPressed: onSave, child: saveChild),
                ),
              ),
      ),
    );
  }
}

/// La persona del regalo cuando se elige arriba del todo: el campo de
/// siempre, con el aviso si se intenta guardar sin elegir; y, si todavía no
/// hay ninguna persona, la invitación a crear la primera.
class _RecipientChooser extends StatelessWidget {
  const _RecipientChooser({
    super.key,
    required this.label,
    required this.options,
    required this.value,
    required this.invalid,
    required this.onChanged,
    required this.onAddPerson,
    required this.track,
  });

  final String label;
  final List<PickerOption<String>> options;
  final String value;
  final bool invalid;
  final ValueChanged<String> onChanged;
  final VoidCallback onAddPerson;

  /// Ver [PickerField.track].
  final Future<String?> Function(Future<String?> Function() open) track;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final Widget body;
    if (options.isEmpty) {
      body = Column(
        key: const ValueKey('recipient-none'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l10n.giftEditorNoPeople, style: t.styles.body),
          const SizedBox(height: 12),
          OutlinedButton(onPressed: onAddPerson, child: Text(l10n.obPeopleAdd)),
        ],
      );
    } else {
      body = PickerField<String>(
        key: const ValueKey('recipient-picker'),
        track: track,
        label: label,
        value: value,
        options: options,
        onChanged: onChanged,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ValueSwitcher(child: body),
        // El aviso entra desplegándose, sin saltos.
        UnfoldSection(
          show: invalid,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 6, 12, 0),
            child: Semantics(
              liveRegion: true,
              // Ancho completo y a la izquierda, como el error de «Regalo»
              // (`UnfoldSection` centra lo que no ocupa todo el ancho).
              child: SizedBox(
                width: double.infinity,
                child: Text(
                  l10n.giftRecipientRequired,
                  textAlign: TextAlign.start,
                  style: t.styles.meta.copyWith(color: t.danger),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Una sugerencia bajo su campo: se elige al tocarla y, si no se toca, no
/// cambia nada.
class _Suggestion extends StatelessWidget {
  const _Suggestion({
    required this.chipKey,
    required this.show,
    required this.label,
    required this.color,
    required this.onColor,
    required this.onTap,
  });

  final Key chipKey;
  final bool show;
  final String label;
  final Color color;
  final Color onColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    return UnfoldSection(
      show: show,
      child: SizedBox(
        width: double.infinity,
        child: Padding(
          padding: const EdgeInsets.only(left: 2),
          child: Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              // El chip ya dice que es una sugerencia.
              ExcludeSemantics(
                child: Text(l10n.editorSuggested, style: t.styles.meta),
              ),
              PickerChip(
                key: chipKey,
                label: label,
                hint: l10n.editorSuggested,
                color: color,
                onColor: onColor,
                selected: false,
                onTap: onTap,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Las ocasiones para la hoja de selección: «Sin ocasión» arriba, luego las
/// fiestas y después los cumpleaños, como en la pantalla Ocasiones.
List<PickerOption<String>> _occasionOptions(
  AppLocalizations l10n,
  OccasionLabels labels,
  List<Occasion> occasions,
  RegalosTokens t, {
  String Function(Occasion)? labelOf,
}) {
  final ordered = occasionsByNextDate(occasions, clock.now());
  PickerOption<String> option(Occasion o, String group) {
    final p = t.occasionLook(OccasionTheme.forOccasion(o)).palette;
    return PickerOption(
      value: o.id,
      label: labelOf?.call(o) ?? labels.of(o),
      group: group,
      leading: DecoratedBox(
        decoration: BoxDecoration(
          color: p.surfaceOf(t.isDark),
          borderRadius: RegalosShape.chip,
        ),
        child: SizedBox.square(
          dimension: 28,
          child: Center(
            child: OccasionKindIcon(
              o.kind,
              customIcon: o.icon,
              size: 18,
              color: p.inkOf(t.isDark),
            ),
          ),
        ),
      ),
    );
  }

  return [
    PickerOption(
      value: _none,
      label: l10n.giftNoOccasion,
      leading: DecoratedBox(
        decoration: BoxDecoration(
          color: t.track,
          borderRadius: RegalosShape.chip,
        ),
        child: SizedBox.square(
          dimension: 28,
          child: Icon(
            Icons.horizontal_rule_rounded,
            size: 18,
            color: t.textSecondary,
          ),
        ),
      ),
    ),
    for (final o in ordered)
      if (o.kind != OccasionKind.birthday)
        option(o, l10n.occasionsGroupCelebrations),
    for (final o in ordered)
      if (o.kind == OccasionKind.birthday)
        option(o, l10n.occasionsGroupBirthdays),
  ];
}

/// Las opciones del selector de ocasión del editor, para el de deseos.
List<PickerOption<String>> occasionPickerOptions(
  AppLocalizations l10n,
  OccasionLabels labels,
  List<Occasion> occasions,
  RegalosTokens t,
) => _occasionOptions(l10n, labels, occasions, t);
