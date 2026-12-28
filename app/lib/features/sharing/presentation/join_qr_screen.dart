import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/device/device_name.dart';
import '../../../core/layout/content_width.dart';
import '../../../core/layout/window_class.dart';
import '../../../core/theme/regalos_motion.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/screen_header.dart';
import '../../../l10n/app_localizations.dart';
import '../../family/application/family_providers.dart'
    show familyStateProvider;
import '../../groups/application/group_join.dart' show groupJoinActionsProvider;
import '../../groups/application/groups_view_provider.dart'
    show hasSeveralGroupsProvider;
import '../../groups/presentation/group_plate.dart';
import '../../sync/application/pairing_v2_controller.dart';
import '../../sync/data/sync_config.dart';
import '../../sync/invites/invite_link.dart';
import '../../sync/presentation/join_invite_screen.dart';
import 'qr_camera_scanner.dart';
import 'scan_viewfinder.dart';
import '../../../core/widgets/regalos_snack_bar.dart';

/// Construye el lector de códigos. Recibe lo que lee en [onCode]. Las pruebas
/// lo sustituyen: no hay cámara.
typedef ScannerBuilder = Widget Function(
  BuildContext context,
  ValueChanged<String> onCode,
);

/// Lector de códigos que usa la pantalla; las pruebas lo sustituyen.
final scannerBuilderProvider = Provider<ScannerBuilder?>((ref) => null);

/// «Unirme con QR»: lee el código del otro móvil y entra en su familia.
///
/// En el móvil, la cámara ocupa lo que queda bajo el nombre. En tablet
/// (la guía de diseño para tablet, §3) va en un cuadro de [cameraMaxSide]
/// como mucho: en vertical, centrado en una columna de 520 con el texto
/// debajo; en horizontal, a la izquierda del texto en una columna de 720.
class JoinQrScreen extends ConsumerStatefulWidget {
  /// Crea la pantalla.
  const JoinQrScreen({super.key, this.deviceName = '', this.reconnect = false});

  /// Para volver a conectar el grupo abierto, no para entrar en otro.
  final bool reconnect;

  /// Nombre confirmado en la bienvenida, si se pasó por su campo editable.
  final String deviceName;

  /// Lado máximo del cuadro de la cámara en tablet.
  static const double cameraMaxSide = 480;

  /// Lado mínimo del cuadro de la cámara en tablet: si la ventana es más baja,
  /// la pantalla se desplaza.
  static const double cameraMinSide = 240;

  /// Ancho mínimo del texto cuando va a la derecha de la cámara.
  static const double sideTextMinWidth = 280;

  @override
  ConsumerState<JoinQrScreen> createState() => _JoinQrScreenState();
}

class _JoinQrScreenState extends ConsumerState<JoinQrScreen> {
  late final TextEditingController _name = TextEditingController(
    text: widget.deviceName,
  );
  final GlobalKey<ScanViewfinderState> _finder =
      GlobalKey<ScanViewfinderState>();

  // La cámara y el campo cambian de sitio entre el móvil, la tablet en
  // vertical y en horizontal: con clave, girar no reinicia la cámara ni
  // pierde el foco del campo.
  final GlobalKey _cameraKey = GlobalKey(debugLabel: 'join-camera');
  final GlobalKey _nameKey = GlobalKey(debugLabel: 'join-name');
  bool _busy = false;

  /// Si el permiso de cámara está denegado: sin cámara no hay visor.
  bool _denied = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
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

  /// Abre la invitación v2 leída del QR en la pantalla de entrar con un
  /// número; al volver sin haber entrado, el lector queda listo otra vez.
  Future<void> _openV2(String inviteId, Rect? codeRect) async {
    setState(() => _busy = true);
    final reduce = RegalosMotion.of(context).reduce;
    _finder.currentState?.lock(codeRect);
    // Las esquinas recorren el 70 % de su muelle antes de pasar a la pantalla
    // de comparar el número, igual que con la hoja de éxito.
    await Future<void>.delayed(ScanViewfinder.followUp(reduce: reduce));
    if (!mounted) {
      return;
    }
    await Navigator.of(context, rootNavigator: true).push<void>(
      MaterialPageRoute<void>(
        // Sin ningún grupo se llega desde la bienvenida (1.0.6: título y
        // «volver» de ese camino). Con uno, el de la invitación se añade
        // aparte o, con `reconnect`, es el mismo que vuelve.
        builder: (_) => JoinInviteScreen(
          initialInvite: inviteId,
          fromWelcome: ref.read(familyStateProvider)?.hasFamily != true,
          fromQr: true,
          reconnect: widget.reconnect,
          deviceName: deviceNameToSend(ref, _name.text),
        ),
      ),
    );
    if (mounted) {
      _finder.currentState?.reset();
      setState(() => _busy = false);
    }
  }

  /// Se leyó un código. [codeRect] es dónde está en el visor, si se sabe: las
  /// esquinas se cierran sobre él mientras se une. El lector de la app no lo
  /// sabe (ZXing solo da el texto): se cierran hacia el centro.
  Future<void> _onCode(String text, [Rect? codeRect]) async {
    if (_busy) {
      return;
    }
    // Con la sincronización v2 el QR es un enlace de invitación sin clave: se
    // entra comparando un número con el otro móvil (ADR 0004).
    if (ref.read(pairingV2AvailableProvider)) {
      final inviteId = _inviteIdOf(text);
      if (inviteId != null) {
        await _openV2(inviteId, codeRect);
        return;
      }
    }
    final l10n = AppLocalizations.of(context);
    // El QR antiguo lleva la clave de la familia y entraría sin persona: el
    // otro móvil tiene que actualizarse y enseñar una invitación (ADR 0012).
    final ours = text.contains(RegExp('regalos|gifthuddle'));
    showRegalosSnackBar(
      context,
      SnackBar(
        content: Text(
          ours ? l10n.pairingV2VersionMismatch : l10n.pairErrorInvalidCode,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final custom = ref.watch(scannerBuilderProvider);
    // El lector real (ZXing, sin servicios de Google) y el de las pruebas solo
    // dan el texto del código.
    Widget scanner(BuildContext context) =>
        custom?.call(context, _onCode) ??
        QrCameraScanner(
          onCode: _onCode,
          // El visor entra cuando la cámara ya da imagen.
          onReady: () => WidgetsBinding.instance.addPostFrameCallback(
            (_) => _finder.currentState?.begin(),
          ),
          onDeniedChanged: (denied) {
            if (mounted) {
              setState(() => _denied = denied);
            }
          },
        );
    final window = WindowClass.of(context);
    final compact = window == WindowClass.compact;
    // Con un grupo ya en el móvil: el que llega se añade aparte, y se dice.
    final hasFamily = ref.watch(
      familyStateProvider.select((state) => state?.hasFamily ?? false),
    );
    final beside =
        hasFamily &&
            !widget.reconnect &&
            ref.watch(groupJoinActionsProvider) != null
        ? (ref.watch(hasSeveralGroupsProvider)
              ? l10n.groupJoinSheetHint
              : l10n.groupJoinInvitedBody)
        : null;
    final header = ScreenHeader(
      title: widget.reconnect ? l10n.groupReconnectTitle : l10n.shareJoinTitle,
      // En tablet la frase acompaña a la cámara, con el campo del nombre.
      subtitle: compact ? l10n.joinIntro : null,
      backLabel: l10n.actionBack,
      onBack: () => context.canPop() ? context.pop() : context.go('/people'),
    );
    final name = KeyedSubtree(
      key: _nameKey,
      child: DeviceNameField(controller: _name),
    );
    final about = <Widget>[
      if (widget.reconnect)
        GroupPlate(
          verb: l10n.groupReconnectPlate,
          details: false,
          padding: const EdgeInsets.only(bottom: 12),
        ),
      if (beside != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text(
            beside,
            style: t.styles.meta.copyWith(color: t.textSecondary),
          ),
        ),
    ];
    final camera = KeyedSubtree(
      key: _cameraKey,
      child: Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: Colors.black,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            scanner(context),
            if (_busy)
              const ColoredBox(
                color: Color(0x88000000),
                child: Center(child: CircularProgressIndicator()),
              ),
            // Encima de todo: las esquinas se ven al leer. Con el permiso
            // denegado no hay nada que enmarcar.
            if (!_denied)
              IgnorePointer(
                child: ScanViewfinder(key: _finder, autoStart: custom != null),
              ),
          ],
        ),
      ),
    );
    if (compact) {
      return Scaffold(
        body: SafeArea(
          // La cámara ocupa lo que queda bajo el texto y el campo. Si con la
          // letra grande no queda sitio, se desplaza todo en vez de cortarse.
          child: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    header,
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [...about, name],
                      ),
                    ),
                  ],
                ),
              ),
              SliverLayoutBuilder(
                builder: (context, constraints) => SliverToBoxAdapter(
                  child: SizedBox(
                    height: math.max(
                      JoinQrScreen.cameraMinSide + 16,
                      constraints.viewportMainAxisExtent -
                          constraints.precedingScrollExtent,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                      child: camera,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    final sideBySide = window == WindowClass.expanded;
    final column = sideBySide
        ? RegalosLayout.detailMaxWidth
        : RegalosLayout.onboardingColumn;
    final text = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ...about,
        Text(l10n.joinIntro, style: t.styles.body),
        const SizedBox(height: 12),
        name,
      ],
    );
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            ContentWidth(maxWidth: column, child: header),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  const margin = EdgeInsets.fromLTRB(20, 12, 20, 16);
                  const gap = 24.0;
                  final inner =
                      math.min(constraints.maxWidth, column) -
                      margin.horizontal;
                  // El cuadro cabe entero a la vista si la ventana da para
                  // ello; si no, se queda en el mínimo y la pantalla se
                  // desplaza.
                  final room =
                      constraints.maxHeight -
                      margin.vertical -
                      (sideBySide ? 0 : _textReserve);
                  final side = math.max(
                    JoinQrScreen.cameraMinSide,
                    math.min(
                      JoinQrScreen.cameraMaxSide,
                      math.min(
                        room,
                        sideBySide
                            ? inner - gap - JoinQrScreen.sideTextMinWidth
                            : inner,
                      ),
                    ),
                  );
                  final box = SizedBox.square(dimension: side, child: camera);
                  return SingleChildScrollView(
                    child: ContentWidth(
                      maxWidth: column,
                      child: Padding(
                        padding: margin,
                        child: sideBySide
                            ? Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  box,
                                  const SizedBox(width: gap),
                                  Expanded(child: text),
                                ],
                              )
                            : Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Center(child: box),
                                  const SizedBox(height: 16),
                                  text,
                                ],
                              ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Lo que se guarda de alto para el texto y el campo que van bajo la cámara
/// en la tablet en vertical, al decidir el lado del cuadro.
const double _textReserve = 150;
