import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:go_router/go_router.dart';

import '../../../app/root_navigator.dart';
import '../../../core/prefs/family_preferences.dart';
import '../../../core/device/device_name.dart';
import '../../../core/layout/content_width.dart';
import '../../../core/layout/window_class.dart';
import '../../../core/theme/theme.dart';
import '../../../core/widgets/screen_header.dart';
import '../../../core/widgets/sheet_parts.dart';
import '../../../l10n/app_localizations.dart';
import '../../family/application/family_controller.dart';
import '../../family/application/family_providers.dart'
    show familyStateProvider;
import '../../family/application/own_gifts_notice.dart'
    show markOwnGiftsHiddenSeen;
import '../../groups/application/group_join.dart';
import '../../groups/application/phone_groups.dart';
import '../../groups/application/groups_view_provider.dart'
    show hasSeveralGroupsProvider;
import '../../groups/presentation/group_join_view.dart';
import '../../groups/presentation/group_plate.dart';
import '../../groups/presentation/groups_view_data.dart' show kMaxGroups;
import '../../sharing/presentation/paired_sheet.dart';
import '../application/pairing_v2_controller.dart';
import '../data/sync_config.dart';
import '../invites/invite_link.dart';
import 'pairing_v2_guest_view.dart';

/// Tracks joins opened from links, Settings or QR until their views unmount.
/// External links must not mount another view sharing the pairing controller.
class JoinInvitePresence {
  final _owners = <Object>{};

  /// La ruta de cada pantalla abierta, para cerrarlas si la entrada acaba
  /// sin ninguna que la recoja ([closeAll]).
  final _routes = <Object, Route<dynamic>>{};

  /// Lo que hace cada pantalla abierta con un enlace que llega ([offer]).
  final _takers = <Object, bool Function(String)>{};

  /// Ofrece a la pantalla de unirse que se ve el enlace que acaba de llegar:
  /// lo coge si está en el formulario o su invitación ya no sirve.
  bool offer(String inviteId) {
    for (final entry in _takers.entries) {
      if (_routes[entry.key]?.isCurrent == true && entry.value(inviteId)) {
        return true;
      }
    }
    return false;
  }

  bool get isActive => _owners.isNotEmpty;

  MapEntry<Object, Route<dynamic>>? _screenIn(NavigatorState navigator) =>
      _routes.entries
          .where(
            (e) =>
                e.value.isActive &&
                e.value.navigator == navigator &&
                // Reconnecting the open group is not the screen that waits.
                !(e.key as _JoinInviteScreenState).widget.reconnect,
          )
          .firstOrNull;

  /// Si para traer al frente la pantalla de unirse habría que cerrar algo que
  /// no se deja: un formulario a medias, un borrado en curso.
  bool isHeld(NavigatorState navigator, RouteClosingObserver routes) {
    final screen = _screenIn(navigator);
    return screen != null && !routes.canCloseDownTo(screen.value);
  }

  /// Quita lo que haya encima de la pantalla de unirse. `false` si no hay
  /// ninguna en [navigator].
  bool bringToFront(NavigatorState navigator) {
    final screen = _screenIn(navigator);
    if (screen == null) return false;
    navigator.popUntil((other) => identical(other, screen.value));
    return true;
  }

  /// La pantalla de unirse de [navigator] vuelve a su formulario con
  /// [invitation], que la persona aún no ha pedido.
  void showForm(NavigatorState navigator, GroupWaiting invitation) {
    final screen = _screenIn(navigator)?.key;
    if (screen is _JoinInviteScreenState) screen._showForm(invitation);
  }

  /// Quita de [navigator] las pantallas de unirse que sigan abiertas (las
  /// páginas del router no: esas las quita `go`).
  void closeAll(NavigatorState navigator) {
    for (final route in _routes.values.toList()) {
      if (route.isActive &&
          route.navigator == navigator &&
          route.settings is! Page) {
        navigator.removeRoute(route);
      }
    }
  }
}

final joinInvitePresenceProvider = Provider<JoinInvitePresence>(
  (ref) => JoinInvitePresence(),
);

/// Lo que dice la hoja final del móvil que entra (1.0.6): de quién es este
/// móvil y que no verá sus regalos, si se conoce el nombre de la persona que
/// eligió quien invitó; si aún no ha llegado la lista, la frase de siempre.
String joinedBody(WidgetRef ref, AppLocalizations l10n) => _joinedBody(
  ref.read,
  l10n,
  ref.read(pairingV2GuestProvider).assignedPersonId,
);

/// [joinedBody] leyendo del contenedor: vale también sin un `ref` montado
/// (la pantalla que entra ya se ha cerrado, [finishJoin]). [assignedPersonId]
/// es la persona de esa entrada si ya se leyó (el emparejamiento puede haber
/// vuelto a reposo); si no, se lee ahora.
String joinedBodyFrom(
  ProviderContainer container,
  AppLocalizations l10n, {
  String? assignedPersonId,
}) => _joinedBody(
  container.read,
  l10n,
  assignedPersonId ?? container.read(pairingV2GuestProvider).assignedPersonId,
);

String _joinedBody(
  T Function<T>(ProviderListenable<T> provider) read,
  AppLocalizations l10n,
  String? id,
) {
  String? name;
  if (id != null) {
    final family = read(familyControllerProvider).value;
    for (final r in family?.fullView.recipients ?? const []) {
      if (r.id == id && r.name.trim().isNotEmpty) name = r.name.trim();
    }
  }
  return name == null
      ? l10n.pairingV2GuestDoneBody
      : l10n.pairingV2GuestDoneFor(name);
}

/// Ya dentro de la familia: Personas y la hoja final (`joinDoneTitle`).
///
/// [route] es la pantalla que entra en [navigator], si aún está: se quita
/// solo esa, nunca la de encima o la de debajo. Sin ella (se cerró mientras
/// se instalaba la familia) se va igual a Personas con [router] y la hoja sale
/// sobre el navegador raíz. Todo lo que hace falta se guarda antes: no se lee
/// ningún `context` que pueda estar ya desactivado.
Future<void> finishJoin({
  required ProviderContainer container,
  required AppLocalizations l10n,
  required GoRouter? router,
  NavigatorState? navigator,
  Route<dynamic>? route,
  String? body,
  String? assignedPersonId,
}) async {
  final rootKey = container.read(rootNavigationProvider).key;
  // [body] solo lo trae la entrada v1; en v2 se dice de quién es el móvil.
  final sheetBody =
      body ??
      joinedBodyFrom(container, l10n, assignedPersonId: assignedPersonId);
  // La hoja final dice que no verá sus regalos: el aviso de una vez no se
  // repite, pero solo si la hoja llega a salir.
  final hidesOwnGifts =
      body == null && sheetBody != l10n.pairingV2GuestDoneBody;
  if (navigator != null &&
      navigator.mounted &&
      route != null &&
      route.isActive) {
    if (route.isCurrent) {
      navigator.pop();
    } else if (route.settings is! Page) {
      // Algo encima (un diálogo): se quita la pantalla que entra, debajo. Las
      // páginas del router las quita `go`.
      navigator.removeRoute(route);
    }
  }
  router?.go('/people');
  await WidgetsBinding.instance.endOfFrame;
  final sheetContext =
      rootKey.currentContext ??
      (navigator != null && navigator.mounted
          ? navigator.overlay?.context
          : null);
  if (sheetContext != null && sheetContext.mounted) {
    // La misma hoja de éxito que al emparejar con el QR (momento L).
    final shown = showPairedSheet(
      sheetContext,
      title: l10n.joinDoneTitle,
      body: sheetBody,
    );
    if (hidesOwnGifts) {
      markOwnGiftsHiddenSeen(container.read(familyPreferencesProvider));
    }
    await shown;
  }
}

/// Ajustes › Compartir › Unirme con un enlace: pega el enlace de invitación,
/// espera la aprobación, compara el código con quien invitó y entra.
class JoinInviteScreen extends ConsumerStatefulWidget {
  /// Crea la pantalla. [initialInvite] es lo que ya se sabe del enlace (por
  /// ejemplo, el id que trajo un App Link): rellena el campo.
  const JoinInviteScreen({
    super.key,
    this.initialInvite,
    this.fromWelcome = false,
    this.fromQr = false,
    this.reconnect = false,
    this.asked = false,
    this.deviceName = '',
    this.typedName = '',
  });

  /// Nombre escrito para este móvil sin haber pedido entrar aún: rellena el
  /// campo y el formulario espera a su botón.
  final String typedName;

  /// Si [initialInvite] ya se pidió, con [deviceName] tal cual, y ahora puede
  /// seguir: no se vuelve a preguntar nada.
  final bool asked;

  /// Para volver a conectar el grupo abierto en su sitio. Si no, y ya hay un
  /// grupo en el móvil, el de la invitación se añade aparte.
  final bool reconnect;

  /// Si se abrió al leer un QR (1.0.6): el título no habla de enlaces.
  final bool fromQr;

  /// Si se abrió desde la bienvenida, antes de tener ninguna lista: la
  /// cabecera no habla de Ajustes › Compartir y «volver» vuelve a la
  /// bienvenida.
  final bool fromWelcome;

  /// Texto con el que se rellena el campo del enlace.
  final String? initialInvite;

  /// Nombre ya escrito o aceptado en la bienvenida o en el lector de QR.
  final String deviceName;

  @override
  ConsumerState<JoinInviteScreen> createState() => _JoinInviteScreenState();
}

class _JoinInviteScreenState extends ConsumerState<JoinInviteScreen> {
  late final JoinInvitePresence _presence;
  late final TextEditingController _link = TextEditingController(
    text: widget.initialInvite ?? '',
  );
  late final TextEditingController _name = TextEditingController(
    text: widget.deviceName.isEmpty ? widget.typedName : widget.deviceName,
  );

  /// Si este móvil aún no tiene familia al abrirse (bienvenida, lector de QR o
  /// un enlace de invitación en una instalación nueva): no hay «Móviles de la
  /// familia» a la que volver, así que la cabecera no lo nombra. Se fija al
  /// abrir: «Sustituir y unirme» pasa un momento sin familia y no cambia nada.
  late final bool _beforeFamily =
      widget.fromWelcome || ref.read(familyStateProvider)?.hasFamily == false;

  /// Si el grupo de la invitación se añade a los que ya hay. Se fija al abrir.
  late final bool _adds =
      !widget.reconnect &&
      !_beforeFamily &&
      ref.read(groupJoinActionsProvider) != null;

  /// Lo que necesita [finishJoin], guardado mientras la pantalla está activa:
  /// «hecho» puede llegar con su elemento desactivado o en plena salida, y
  /// entonces ya no se lee nada con `ref` ni con el `context` (M1).
  ProviderContainer? _container;
  GoRouter? _router;
  NavigatorState? _navigator;
  Route<dynamic>? _route;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _container = ProviderScope.containerOf(context, listen: false);
    _router = GoRouter.maybeOf(context);
    _navigator = Navigator.maybeOf(context);
    final route = _route = ModalRoute.of(context);
    if (route != null) _presence._routes[this] = route;
  }

  @override
  void dispose() {
    _presence._owners.remove(this);
    _presence._routes.remove(this);
    _presence._takers.remove(this);
    _link.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isNotEmpty && mounted) {
      setState(() => _link.text = text);
    }
  }

  // Se entra comparando un número (ADR 0004).

  /// El id de la invitación que ya se está abriendo en v2; null: se pide el
  /// enlace.
  String? _v2Invite;
  String? _v2Error;

  /// El nombre de este móvil tal como estaba al pulsar «Pedir entrada» (o el
  /// que ya venía confirmado): no se vuelve a leer del campo después, porque
  /// la sugerencia del modelo puede llegar en medio. Vacío también vale.
  String _v2Name = '';

  /// Llegó con una invitación y los cuatro sitios están ocupados: se abre sin
  /// preguntar nada, que es como se sabe si es de un grupo que ya está y, si no,
  /// se dice el límite de entrada.
  bool _atLimit = false;

  bool get _noRoom {
    final phone = ref.read(phoneGroupsProvider);
    return phone != null && phone.groups.length + phone.reserved >= kMaxGroups;
  }

  @override
  void initState() {
    super.initState();
    _presence = ref.read(joinInvitePresenceProvider);
    _presence._owners.add(this);
    _presence._takers[this] = _takeLink;
    final initial = widget.initialInvite;
    // Con el nombre ya escrito o aceptado (bienvenida, lector de QR) se abre la
    // invitación sin más. Con un enlace que llega solo (App Link) no: antes la
    // persona ve el campo del nombre de este móvil, con el modelo propuesto, y
    // pulsa «Pedir entrada». El enlace ya está en [_link].
    if (initial != null &&
        (widget.asked || widget.deviceName.trim().isNotEmpty) &&
        ref.read(pairingV2AvailableProvider)) {
      _v2Invite = _inviteIdOf(initial);
      _v2Name = widget.asked
          ? widget.deviceName
          : deviceNameToSend(ref, widget.deviceName);
    }
    if (_v2Invite == null &&
        initial != null &&
        _adds &&
        !_halfway &&
        _noRoom &&
        ref.read(pairingV2AvailableProvider)) {
      _v2Invite = _inviteIdOf(initial);
      _atLimit = _v2Invite != null;
    }
  }

  /// Un enlace nuevo con esta pantalla abierta: si la invitación de antes ha
  /// caducado o ha fallado (o aún no se ha pedido ninguna), se rellena el
  /// formulario con él, sin tener que salir. A media entrada no se toca nada.
  bool _takeLink(String inviteId) {
    if (!mounted || !ref.read(pairingV2AvailableProvider)) return false;
    if (_v2Invite != null &&
        !const {
          PairingV2GuestPhase.gone,
          PairingV2GuestPhase.failed,
          PairingV2GuestPhase.cancelled,
        }.contains(ref.read(pairingV2GuestProvider).phase)) {
      return false;
    }
    setState(() {
      _link.text = inviteId;
      _v2Invite = null;
      _v2Error = null;
    });
    return true;
  }

  String? _inviteIdOf(String text) {
    try {
      return parseInvite(
        text,
        expectedHost: ref.read(syncEndpointProvider)?.invitationHost,
      );
    } on InviteFormatException {
      return null;
    }
  }

  void _askV2() {
    FocusScope.of(context).unfocus();
    final id = _inviteIdOf(_link.text);
    final name = deviceNameToSend(ref, _name.text);
    setState(() {
      _v2Name = name;
      final l10n = AppLocalizations.of(context);
      final available = ref.read(pairingV2AvailableProvider);
      _v2Error = id == null
          ? l10n.joinInviteBadLink
          : !available
          ? l10n.joinInviteUnavailable
          : null;
      _v2Invite = available ? id : null;
    });
  }

  /// Se llegó con la invitación ya en la mano (un enlace que se tocó) y aún no
  /// se ha pedido nada.
  bool get _invited =>
      _adds &&
      widget.initialInvite != null &&
      !widget.fromQr &&
      !_again &&
      !_halfway &&
      _v2Invite == null;

  /// Se volvió al formulario después de un intento.
  bool _again = false;

  void _startAgain() {
    // La que ya no vale, o no coincidía, no se propone otra vez.
    final phase = ref.read(groupJoinProvider).phase;
    if (phase == GroupJoinPhase.gone || phase == GroupJoinPhase.cancelled) {
      _link.clear();
    }
    setState(() {
      _v2Invite = null;
      _halfway = false;
      _again = true;
      _atLimit = false;
    });
  }

  void _showForm(GroupWaiting invitation) {
    if (_inviteIdOf(_link.text) != invitation.inviteId) {
      _link.text = invitation.inviteId;
    }
    if (invitation.deviceName.isNotEmpty) _name.text = invitation.deviceName;
    setState(() {
      _v2Invite = null;
      _halfway = false;
      _atLimit = false;
    });
  }

  Widget _v2Body(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final invite = _v2Invite;
    if (_adds && (invite != null || _halfway)) {
      return GroupJoinView(
        key: ValueKey<String?>(invite),
        inviteId: invite ?? widget.initialInvite,
        resuming: invite == null,
        deviceName: _v2Name,
        asksName: _atLimit,
        onExit: _startAgain,
      );
    }
    if (invite != null) {
      return PairingV2GuestView(
        key: ValueKey<String>(invite),
        inviteId: invite,
        deviceName: _v2Name,
        onDone: () {
          final container = _container;
          // Una sola vez por entrada: la recoge esta vista o, si ya no hay
          // ninguna, la app (`InviteLinkListener`).
          if (container == null ||
              !container.read(pairingV2GuestProvider.notifier).claimDone()) {
            return;
          }
          unawaited(
            finishJoin(
              container: container,
              l10n: l10n,
              router: _router,
              navigator: _navigator,
              route: _route,
            ),
          );
        },
        onExit: () => setState(() => _v2Invite = null),
      );
    }
    final invited = _invited;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_adds) ...[
          Text(
            ref.watch(hasSeveralGroupsProvider)
                ? l10n.groupJoinSheetHint
                : l10n.groupJoinInvitedBody,
            style: t.styles.body,
          ),
          const SizedBox(height: 12),
          const GroupsBesideCard(),
          const SizedBox(height: 16),
        ],
        // Quien ha tocado el enlace no tiene que verlo ni pegarlo.
        if (!invited) ...[
          Text(l10n.joinInviteIntro, style: t.styles.body),
          const SizedBox(height: 16),
          TextField(
            controller: _link,
            keyboardType: TextInputType.url,
            autocorrect: false,
            enableSuggestions: false,
            minLines: 1,
            maxLines: 3,
            decoration: InputDecoration(
              labelText: l10n.joinInviteFieldLabel,
              suffixIcon: TextButton(
                onPressed: _paste,
                child: Text(l10n.joinInvitePaste),
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],
        DeviceNameField(controller: _name),
        if (_v2Error != null) ...[
          const SizedBox(height: 12),
          Text(_v2Error!, style: t.styles.body),
        ],
        const SizedBox(height: 20),
        FilledButton(
          onPressed: _askV2,
          child: Text(l10n.joinInviteAsk, textAlign: TextAlign.center),
        ),
        if (invited) ...[
          const SizedBox(height: 4),
          TextButton(
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: () => Navigator.of(context).maybePop(),
            child: Text(l10n.groupJoinNotNow),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final inside = _v2Invite != null || (_adds && _halfway);
    // Al volver a conectar, de qué grupo se trata no se pierde de vista.
    final body = widget.reconnect
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              GroupPlate(
                verb: AppLocalizations.of(context).groupReconnectPlate,
                details: false,
              ),
              _v2Body(context),
            ],
          )
        : _v2Body(context);
    return _frame(context, body, inside ? 'guest' : 'entry', inside ? 1 : 0);
  }

  /// Al abrir había una entrada a medias, o un grupo al que ponerle nombre: se
  /// vuelve ahí.
  late bool _halfway = switch (ref.read(groupJoinProvider)) {
    final join => join.halfway || join.phase == GroupJoinPhase.done,
  };

  /// El orden del paso de ahora y si el último cambio volvió atrás (un fallo
  /// devuelve al formulario): el paso entra desde el lado contrario.
  int _stepOrder = 0;
  bool _stepBack = false;

  Widget _frame(BuildContext context, Widget body, Object step, int order) {
    if (order != _stepOrder) {
      _stepBack = order < _stepOrder;
      _stepOrder = order;
    }
    final l10n = AppLocalizations.of(context);
    final header = ContentWidth(
      maxWidth: RegalosLayout.onboardingColumn,
      child: ScreenHeader(
        eyebrow: _beforeFamily || _adds ? null : l10n.settingsShare,
        title: widget.reconnect
            ? l10n.groupReconnectTitle
            : _adds
            ? _invited || _atLimit && !widget.fromQr
                  ? l10n.groupJoinInvitedTitle
                  : l10n.groupsJoin
            : widget.fromQr
            ? l10n.joinQrPairingTitle
            : l10n.joinInviteRowTitle,
        backLabel: _beforeFamily || _adds
            ? l10n.actionBack
            : l10n.backTo(l10n.settingsShare),
        onBack: () => widget.fromWelcome && !context.canPop()
            ? context.go('/welcome')
            : Navigator.of(context).maybePop(),
      ),
    );
    final content = ContentWidth(
      maxWidth: RegalosLayout.onboardingColumn,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
        child: SheetSteps(
          step: step,
          back: _stepBack,
          distance: 24,
          child: body,
        ),
      ),
    );
    // Apaisado o con la letra muy grande la cabecera dejaría sin sitio al
    // paso: se desplaza con él.
    final short =
        MediaQuery.sizeOf(context).height <
        280 * MediaQuery.textScalerOf(context).scale(1);
    return Scaffold(
      body: SafeArea(
        bottom: false,
        // En tablet, una columna de 520 centrada, como el primer uso
        // (la guía de diseño para tablet, §3); en el móvil cabe entera.
        child: short
            ? SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [header, content],
                ),
              )
            : Column(
                children: [
                  header,
                  Expanded(child: SingleChildScrollView(child: content)),
                ],
              ),
      ),
    );
  }
}
