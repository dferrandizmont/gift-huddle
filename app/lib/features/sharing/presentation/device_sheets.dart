import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

import '../../../core/motion/haptics.dart';
import '../../../core/motion/sheet_motion.dart';
import '../../../core/motion/success_mark.dart';
import '../../../core/theme/regalos_motion.dart';
import '../../../core/theme/regalos_shape.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/close_route.dart';
import '../../../core/widgets/confirm_dialog.dart';
import '../../../core/widgets/settings_icons.dart';
import '../../../core/widgets/settings_row.dart';
import '../../../core/widgets/sheet_parts.dart';
import '../../../core/widgets/soft_note.dart';
import '../../../l10n/app_localizations.dart';
import '../../sync/application/family_device_review.dart';
import '../../sync/application/family_devices.dart' show FamilyDeviceRow;
import '../../sync/application/family_device_rows.dart'
    show familyDeviceRowsProvider;
import '../../sync/application/pairing_v2_controller.dart';
import '../../sync/application/v2_health_provider.dart';
import '../../sync/presentation/identity_rules_ui.dart';

// Hojas de «Móviles de la familia» (fase 3, lote 2): el detalle de un móvil,
// con quitarlo o aprobarlo, y la bandeja «Revisar móviles». Todo es de un solo
// móvil a la vez: nunca se aprueba ni se quita en bloque.

/// El nombre con que se enseña un móvil: la persona, si la tiene y se
/// conoce; si no, el nombre del móvil; si tampoco, «Otro móvil» (o «Este
/// móvil» para el propio). Una web se llama «Web de Nora» (o «Web»).
///
/// Con las reglas nuevas ([phoneOf], RG 4) un móvil con persona se llama
/// «Móvil de Nora»: la persona es de quien es el móvil, no el móvil mismo.
String deviceTitle(
  AppLocalizations l10n,
  FamilyDeviceRow row, {
  required Map<String, String> people,
  required String selfName,
  bool phoneOf = false,
}) {
  final person = people[row.personId]?.trim();
  if (row.isWeb) {
    return person != null && person.isNotEmpty
        ? l10n.devicesWebOf(person)
        : l10n.devicesWebTitle;
  }
  final deviceName = (row.isSelf ? selfName : row.deviceName)?.trim();
  final fallback = row.isSelf ? l10n.devicesThisPhone : l10n.devicesOtherPhone;
  if (person != null && person.isNotEmpty) {
    return phoneOf ? l10n.devicesPhoneOf(person) : person;
  }
  return deviceName != null && deviceName.isNotEmpty ? deviceName : fallback;
}

/// Los móviles (o webs) que saldrían con el mismo título —dos «Móvil de
/// Nora»—, numerados desde 1 por cuándo llegó su nombre a la familia y, a
/// igualdad o sin él, por id: cada móvil de la familia les da el mismo número.
/// Los de título único no están.
Map<String, int> deviceNumbers(
  AppLocalizations l10n,
  Iterable<FamilyDeviceRow> rows, {
  required Map<String, String> people,
  required String selfName,
  bool phoneOf = false,
}) {
  final byTitle = <String, List<FamilyDeviceRow>>{};
  for (final row in rows) {
    final title = deviceTitle(
      l10n,
      row,
      people: people,
      selfName: selfName,
      phoneOf: phoneOf,
    );
    (byTitle[title] ??= []).add(row);
  }
  final numbers = <String, int>{};
  for (final same in byTitle.values) {
    if (same.length < 2) continue;
    same.sort((a, b) {
      final at = a.namedAt, bt = b.namedAt;
      final byTime = at != null && bt != null
          ? at.compareTo(bt)
          : (at != null ? -1 : (bt != null ? 1 : 0));
      return byTime != 0 ? byTime : a.deviceId.compareTo(b.deviceId);
    });
    for (final (index, row) in same.indexed) {
      numbers[row.deviceId] = index + 1;
    }
  }
  return numbers;
}

/// El título con su número, si lo lleva: «Móvil de Nora · 2».
String numberedDeviceTitle(String title, int? number) =>
    number == null ? title : '$title · $number';

/// El nombre propio del móvil (su modelo o el que se escribió) cuando el
/// título no lo dice ya: para distinguir dos móviles de la misma persona.
String? deviceOwnName(
  FamilyDeviceRow row, {
  required String title,
  required String selfName,
}) {
  final name = (row.isSelf ? selfName : row.deviceName)?.trim();
  return name == null || name.isEmpty || name == title ? null : name;
}

/// La frase del estado de un móvil en la lista y en su hoja.
String deviceStatusLabel(
  AppLocalizations l10n,
  FamilyDeviceStatus status, {
  bool common4 = false,
}) => switch (status) {
  FamilyDeviceStatus.active => l10n.deviceStatusActive,
  FamilyDeviceStatus.noPerson =>
    common4 ? l10n.identityPeerNoPerson : l10n.deviceStatusNoPerson,
  FamilyDeviceStatus.reconfirm => l10n.deviceStatusReconfirm,
  FamilyDeviceStatus.pending => l10n.deviceStatusPending,
  FamilyDeviceStatus.frozen => l10n.deviceStatusFrozen,
};

/// Sin aval en las reglas nuevas (RG 4): la web es del móvil que la emparejó.
String? webDeviceStatusHint(
  AppLocalizations l10n,
  FamilyDeviceRow row, {
  bool common4 = false,
}) {
  if (row.isInactiveWeb) {
    return common4 ? l10n.identityWebInactiveHint : l10n.devicesWebInactiveHint;
  }
  if (row.needsWebVouch && !common4) return l10n.devicesWebUnconfirmedHint;
  return null;
}

/// Si el subtítulo de [entry] en la lista es el de «conectado» a secas
/// («Conectado a esta familia», «Ordenador conectado a esta familia»), sin otra
/// incidencia más grave (aprobación, confirmar de quién es, persona sin elegir,
/// web sin aval o inactiva). Solo entonces el cambio de formato de las
/// sorpresas lo sustituye por «Conectado · Falta abrir o actualizar»: el resto
/// se queda como está y va primero.
bool connectedPlainly(FamilyDeviceEntry entry, {bool common4 = false}) {
  final row = entry.row;
  if (row.isSelf || row.isInactiveWeb) return false;
  if (row.needsWebVouch && !common4) return false;
  if (common4) return entry.status != FamilyDeviceStatus.noPerson || row.isWeb;
  return entry.status == FamilyDeviceStatus.active ||
      (entry.status == FamilyDeviceStatus.noPerson && row.isWeb);
}

/// Cómo acaba una hoja de móvil, para que la pantalla avise o siga.
enum DeviceSheetResult {
  /// Se aprobó el móvil.
  approved,

  /// Se quitó el móvil.
  removed,

  /// Se quitó y quedaron móviles sueltos por confirmar: sigue la bandeja.
  removedWithOrphans,

  /// Se quitó de este móvil pero falta cortar su acceso en el servidor: se
  /// hará con la siguiente conexión.
  removedCutPending,

  /// Lo mismo, y además quedaron móviles sueltos por confirmar.
  removedCutPendingWithOrphans,

  /// No se pudo quitar: el móvil sigue en la lista. La hoja ya estaba
  /// cerrada, así que lo avisa la pantalla.
  removeFailed,
}

/// La hoja se cerró al confirmar «Quitar móvil» y el corte sigue en marcha:
/// el resultado llega cuando termine, para que la pantalla de debajo avise.
class _RemovalStarted {
  const _RemovalStarted(this.result);

  final Future<DeviceSheetResult?> result;
}

/// Abre la hoja de [entry] (su detalle, con quitarlo o aprobarlo). [people]
/// son los nombres por id de persona.
///
/// Al confirmar «Quitar móvil» la hoja se cierra al momento (cortar el acceso
/// espera a la red y la lista de debajo ya no lleva ese móvil); el resultado
/// llega cuando termina el corte, así que [context] es el de la pantalla de
/// debajo: se sigue usando después de cerrar la hoja.
///
/// Con [startInReview] y una petición por revisar, la hoja se abre ya en ella
/// («¿Este móvil es de Leo?», con aprobar y quitar) y no en el detalle.
Future<DeviceSheetResult?> showDeviceDetailSheet(
  BuildContext context, {
  required FamilyDeviceEntry entry,
  required Map<String, String> people,
  required String selfName,
  bool startInReview = false,
}) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final popped = await showRegalosSheet<Object>(
    context,
    flat: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => _DeviceSheet(
      entry: entry,
      people: people,
      selfName: selfName,
      startInReview: startInReview,
      anchor: context,
      container: container,
    ),
  );
  return switch (popped) {
    _RemovalStarted(:final result) => await result,
    final DeviceSheetResult result => result,
    _ => null,
  };
}

/// Abre la bandeja «Revisar móviles».
Future<void> showDeviceReviewSheet(
  BuildContext context, {
  required Map<String, String> people,
}) => showRegalosSheet<void>(
  context,
  flat: true,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => _ReviewSheet(people: people),
);

// --------------------------------------------------------------- acciones

enum _Outcome {
  cancelled,
  done,

  /// Quitado aquí, falta cortar el acceso en el servidor.
  cutPending,

  /// La ficha que se enseñó ya no es la del móvil: hay que volver a mirar.
  changed,
  failed,
}

enum _Fail { none, approve, remove }

/// El resultado de «Permitir desbloquear otra vez» en la hoja de una web.
enum _Resume { none, done, failed }

/// Cómo acaba [_removeFlow] para la pantalla, ya con la hoja cerrada.
DeviceSheetResult? _removalResult((_Outcome, List<DeviceReviewItem>) flow) {
  final (outcome, orphans) = flow;
  return switch (outcome) {
    _Outcome.done =>
      orphans.isEmpty
          ? DeviceSheetResult.removed
          : DeviceSheetResult.removedWithOrphans,
    _Outcome.cutPending =>
      orphans.isEmpty
          ? DeviceSheetResult.removedCutPending
          : DeviceSheetResult.removedCutPendingWithOrphans,
    // Cancelado a medias (el reintento): no hay nada que avisar.
    _Outcome.cancelled => null,
    _Outcome.changed || _Outcome.failed => DeviceSheetResult.removeFailed,
  };
}

/// Aviso N7 (si toca), consecuencias y, al confirmar, quita [deviceId].
/// Los huérfanos quedan recordados para la bandeja.
///
/// [read] lee los proveedores (`ref.read` o el de un contenedor) y no se toca
/// ningún `WidgetRef`: el flujo puede seguir después de cerrar la hoja que lo
/// lanzó. [onConfirmed] se llama una vez, en cuanto se confirma y antes de
/// esperar a la red. [abandoned] dice si quien lo lanzó ya no está (la hoja se
/// cerró a mano): antes de confirmar, entonces no se abre ningún diálogo.
Future<(_Outcome, List<DeviceReviewItem>)> _removeFlow(
  BuildContext context,
  T Function<T>(ProviderListenable<T>) read,
  String deviceId, {
  bool retried = false,
  bool web = false,
  VoidCallback? onConfirmed,
  bool Function()? abandoned,
}) async {
  final l10n = AppLocalizations.of(context);
  final actions = read(familyDeviceActionsProvider);
  final haptics = read(hapticsProvider);
  final DeviceRemovalPreview preview;
  try {
    preview = await actions.previewRemoval(deviceId);
  } on Object {
    haptics.error();
    return (_Outcome.failed, const <DeviceReviewItem>[]);
  }
  if (!context.mounted || (abandoned?.call() ?? false)) {
    return (_Outcome.cancelled, const <DeviceReviewItem>[]);
  }
  if (preview.selfWouldWait) {
    haptics.warning();
    final go = await showRegalosConfirm(
      context,
      title: l10n.deviceRemoveWaitTitle,
      body: l10n.deviceRemoveWaitBody,
      confirmLabel: l10n.deviceRemoveWaitAction,
      cancelLabel: l10n.actionCancel,
    );
    if (!go || !context.mounted || (abandoned?.call() ?? false)) {
      return (_Outcome.cancelled, const <DeviceReviewItem>[]);
    }
  }
  haptics.warning();
  final pending =
      read(deviceReviewProvider).value?.of(deviceId)?.isPending ?? false;
  final sure = await showRegalosConfirm(
    context,
    title: web
        ? l10n.deviceRemoveWebConfirmTitle
        : l10n.deviceRemoveConfirmTitle,
    // Un móvil que aún espera aprobación avisa de que lo que hizo mientras
    // tanto puede no llegar.
    body: web
        ? l10n.deviceRemoveWebConfirmBody
        : (pending
              ? l10n.deviceRemoveConfirmBodyPending
              : l10n.deviceRemoveConfirmBody),
    confirmLabel: web
        ? l10n.deviceRemoveWebConfirmAction
        : l10n.deviceRemoveConfirmAction,
    cancelLabel: l10n.actionCancel,
  );
  if (!sure || !context.mounted) {
    return (_Outcome.cancelled, const <DeviceReviewItem>[]);
  }
  onConfirmed?.call();
  try {
    final orphans = await actions.remove(
      deviceId,
      selfWaitAccepted: preview.selfWouldWait,
    );
    haptics.success();
    return (_Outcome.done, orphans);
  } on DeviceRemovalChangedException {
    // Entre el aviso y el botón cambió la situación: se pregunta de nuevo.
    if (retried || !context.mounted) {
      haptics.error();
      return (_Outcome.failed, const <DeviceReviewItem>[]);
    }
    return _removeFlow(
      context,
      read,
      deviceId,
      retried: true,
      web: web,
      onConfirmed: onConfirmed,
      abandoned: abandoned,
    );
  } on DeviceRemovalPendingException catch (e) {
    haptics.warning();
    return (_Outcome.cutPending, e.orphans);
  } on Object {
    haptics.error();
    return (_Outcome.failed, const <DeviceReviewItem>[]);
  }
}

Future<_Outcome> _approveFlow(WidgetRef ref, DeviceReviewItem item) async {
  final haptics = ref.read(hapticsProvider);
  try {
    await ref
        .read(familyDeviceActionsProvider)
        .approve(item.deviceId, recordDigest: item.recordDigest);
    haptics.success();
    return _Outcome.done;
  } on DeviceRecordChangedException {
    haptics.warning();
    return _Outcome.changed;
  } on Object {
    haptics.error();
    return _Outcome.failed;
  }
}

String _reasonText(AppLocalizations l10n, DeviceReviewItem item) {
  final base = switch (item.reason) {
    DeviceReviewReason.newcomer => l10n.deviceApproveNewcomer,
    DeviceReviewReason.personChanged => l10n.deviceApprovePersonChanged,
    DeviceReviewReason.orphan => l10n.deviceApproveOrphan,
    DeviceReviewReason.detached => l10n.deviceApproveDetached,
    DeviceReviewReason.frozen => l10n.deviceApproveFrozen,
  };
  // Una ficha con cambios de persona, sea cual sea el motivo de la revisión,
  // al aprobarla da derecho a avalar a otros móviles.
  return item.canVouch && item.reason != DeviceReviewReason.personChanged
      ? '$base ${l10n.deviceApproveCanVouch}'
      : base;
}

// ------------------------------------------------------- piezas comunes

/// «¿Este móvil es de Leo?» con su explicación, aprobar, quitar y, si se da,
/// «Después». Es el mismo cuerpo en la hoja de un móvil y en la bandeja.
class _ReviewBody extends StatelessWidget {
  const _ReviewBody({
    required this.item,
    required this.personName,
    required this.busy,
    required this.error,
    this.notice,
    required this.onApprove,
    required this.onRemove,
    this.onLater,
    this.isWeb = false,
  });

  /// Si el dispositivo es una web: al aprobarla recibe las claves de los
  /// regalos en secreto de los demás (B9, ADR 0009) y se avisa.
  final bool isWeb;

  final DeviceReviewItem item;
  final String? personName;
  final bool busy;
  final String? error;
  final String? notice;
  final VoidCallback onApprove;
  final VoidCallback onRemove;
  final VoidCallback? onLater;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    const buttonShape = RoundedRectangleBorder(
      borderRadius: RegalosShape.button,
    );
    final named = personName != null && personName!.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _reasonText(l10n, item),
            style: t.styles.body.copyWith(color: t.textSecondary),
          ),
          if (isWeb) ...[
            const SizedBox(height: 12),
            SoftNote(
              icon: SettingsIcons.lock,
              text: l10n.webApproveSecretsNotice,
            ),
          ],
          if (notice != null) ...[
            const SizedBox(height: 12),
            Semantics(
              liveRegion: true,
              child: Text(
                notice!,
                style: t.styles.meta.copyWith(color: t.text),
              ),
            ),
          ],
          if (error != null) ...[
            const SizedBox(height: 12),
            Semantics(
              liveRegion: true,
              child: Text(
                error!,
                style: t.styles.meta.copyWith(color: t.danger),
              ),
            ),
          ],
          const SizedBox(height: 16),
          FilledButton(
            style: FilledButton.styleFrom(
              minimumSize: const Size(44, 48),
              shape: buttonShape,
            ),
            onPressed: busy ? null : onApprove,
            child: Text(
              named
                  ? l10n.deviceApproveYes(personName!)
                  : l10n.deviceApproveYesNoPerson,
            ),
          ),
          const SizedBox(height: 8),
          FilledButton(
            style: FilledButton.styleFrom(
              minimumSize: const Size(44, 48),
              backgroundColor: t.dangerSoft,
              foregroundColor: t.danger,
              shape: buttonShape,
            ),
            onPressed: busy ? null : onRemove,
            child: Text(l10n.deviceRemoveTitle),
          ),
          if (onLater != null) ...[
            const SizedBox(height: 8),
            OutlinedButton(
              style: OutlinedButton.styleFrom(
                foregroundColor: t.text,
                minimumSize: const Size(44, 48),
                side: BorderSide(color: t.controlBorder),
                shape: buttonShape,
              ),
              onPressed: busy ? null : onLater,
              child: Text(l10n.deviceApproveLater),
            ),
          ],
        ],
      ),
    );
  }
}

String _question(AppLocalizations l10n, String? personName) =>
    personName != null && personName.isNotEmpty
    ? l10n.deviceApproveQuestion(personName)
    : l10n.deviceApproveQuestionNoPerson;

// --------------------------------------------------- hoja de un móvil

enum _Step { detail, review }

/// Qué hacer en un dispositivo que aún no ha completado el cambio de formato
/// (nunca dice que tenga una versión vieja ni que haya rechazado el aviso).
/// Se despliega y se pliega con `fold` y se funde; con «Reducir movimiento»,
/// solo el fundido.
class _FormatPendingNote extends StatelessWidget {
  const _FormatPendingNote({required this.show, required this.text});

  final bool show;
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    final motion = RegalosMotion.of(context);
    return AnimatedSize(
      duration: motion.duration(RegalosCurves.foldDuration),
      curve: motion.curve(RegalosCurves.fold),
      alignment: Alignment.topCenter,
      child: AnimatedSwitcher(
        duration: RegalosMotion.fade,
        child: !show
            ? const SizedBox(key: ValueKey<bool>(false), width: double.infinity)
            : Padding(
                key: const ValueKey<bool>(true),
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                // Puede aparecer con la hoja abierta (llega por sincronización).
                child: Semantics(
                  container: true,
                  liveRegion: true,
                  child: Text(
                    text,
                    style: t.styles.body.copyWith(color: t.textSecondary),
                  ),
                ),
              ),
      ),
    );
  }
}

class _DeviceSheet extends ConsumerStatefulWidget {
  const _DeviceSheet({
    required this.entry,
    required this.people,
    required this.selfName,
    required this.anchor,
    required this.container,
    this.startInReview = false,
  });

  final FamilyDeviceEntry entry;
  final Map<String, String> people;
  final String selfName;

  /// Abre ya en la petición, si la hay.
  final bool startInReview;

  /// El contexto de la pantalla de debajo: sigue vivo cuando la hoja se cierra.
  final BuildContext anchor;

  /// Los proveedores, para seguir quitando después de cerrar la hoja.
  final ProviderContainer container;

  @override
  ConsumerState<_DeviceSheet> createState() => _DeviceSheetState();
}

class _DeviceSheetState extends ConsumerState<_DeviceSheet> {
  late _Step _step =
      widget.startInReview &&
          widget.entry.review != null &&
          !widget.entry.row.isWeb &&
          !widget.entry.isSelf
      ? _Step.review
      : _Step.detail;
  bool _back = false;
  bool _busy = false;
  _Fail _failed = _Fail.none;
  // La ficha que se está enseñando: lo que se avala es esa, no otra.
  late DeviceReviewItem? _item = widget.entry.review;
  bool _changed = false;
  _Resume _resumed = _Resume.none;
  // La hoja ya se está cerrando porque se confirmó quitar el móvil.
  bool _closing = false;

  void _go(_Step step, {bool back = false}) => setState(() {
    _step = step;
    _back = back;
    _failed = _Fail.none;
  });

  // El móvil publicó otra ficha mientras la hoja estaba abierta: se enseña la
  // nueva, con aviso, y se vuelve a preguntar.
  void _showChanged(DeviceReviewItem current) => setState(() {
    _item = current;
    _changed = true;
    _busy = false;
    _step = _Step.review;
    _back = false;
    _failed = _Fail.none;
  });

  Future<void> _reread() async {
    ref.invalidate(deviceReviewProvider);
    DeviceReview? review;
    try {
      review = await ref.read(deviceReviewProvider.future);
    } on Object {
      review = null;
    }
    if (!mounted) return;
    final current = review?.of(widget.entry.row.deviceId);
    if (current != null) {
      _showChanged(current);
    } else {
      setState(() {
        _busy = false;
        _failed = _Fail.approve;
      });
    }
  }

  // Cierra la hoja al confirmar, sin esperar a la red: la lista de debajo ya
  // no lleva el móvil y la hoja no puede quedarse enseñando uno que no está.
  // El resultado (hecho, corte pendiente o fallo) lo avisa la pantalla cuando
  // llegue, y si falla el móvil sigue en la lista.
  Future<void> _remove() async {
    setState(() {
      _busy = true;
      _failed = _Fail.none;
    });
    // La hoja puede estar ya bajando (tocada fuera): solo se cierra la suya.
    final route = ModalRoute.of(context);
    Future<(_Outcome, List<DeviceReviewItem>)>? flow;
    // Los diálogos y los reintentos usan el contexto de la pantalla de debajo
    // y los proveedores del contenedor: nada de esto depende de la hoja.
    flow = _removeFlow(
      widget.anchor,
      widget.container.read,
      widget.entry.row.deviceId,
      web: widget.entry.row.isWeb,
      // Hasta confirmar, cerrar la hoja a mano cancela: no se abre después
      // ningún diálogo. Tras confirmar, el flujo sigue sin la hoja (N7).
      abandoned: () => !_closing && !mounted,
      onConfirmed: () {
        if (_closing || !mounted) return;
        _closing = true;
        closeRoute(route, _RemovalStarted(flow!.then(_removalResult)));
      },
    );
    final (outcome, orphans) = await flow;
    // Ya se cerró al confirmar: el resultado va por la pantalla.
    if (_closing || !mounted) return;
    switch (outcome) {
      case _Outcome.done:
      case _Outcome.cutPending:
        closeRoute(route, _removalResult((outcome, orphans)));
      case _Outcome.cancelled:
        setState(() => _busy = false);
      case _Outcome.changed:
      case _Outcome.failed:
        setState(() {
          _busy = false;
          _failed = _Fail.remove;
        });
    }
  }

  /// Quita la suspensión de la guarda de esta web (con confirmación). No
  /// borra nada ni cambia ningún secreto.
  Future<void> _resumeWeb() async {
    final l10n = AppLocalizations.of(context);
    ref.read(hapticsProvider).warning();
    final go = await showRegalosConfirm(
      context,
      title: l10n.deviceWebResumeTitle,
      body: l10n.deviceWebResumeBody,
      confirmLabel: l10n.deviceWebResumeConfirm,
      cancelLabel: l10n.actionCancel,
    );
    if (!go || !mounted) return;
    setState(() {
      _busy = true;
      _resumed = _Resume.none;
    });
    var result = _Resume.done;
    try {
      await ref
          .read(pairingV2HostProvider.notifier)
          .resumeWebUnlock(widget.entry.row.deviceId);
    } on Object {
      result = _Resume.failed;
    }
    if (!mounted) return;
    final haptics = ref.read(hapticsProvider);
    result == _Resume.done ? haptics.success() : haptics.error();
    setState(() {
      _busy = false;
      _resumed = result;
    });
  }

  Future<void> _approve(DeviceReviewItem item) async {
    setState(() {
      _busy = true;
      _failed = _Fail.none;
    });
    final outcome = await _approveFlow(ref, item);
    if (!mounted) return;
    if (outcome == _Outcome.done) {
      closeRoute(ModalRoute.of(context), DeviceSheetResult.approved);
    } else if (outcome == _Outcome.changed) {
      await _reread();
    } else {
      setState(() {
        _busy = false;
        _failed = _Fail.approve;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final deviceId = widget.entry.row.deviceId;
    final rows = ref.watch(familyDeviceRowsProvider).value;
    // Sin aprobaciones en las reglas nuevas (RG 4): nada que revisar.
    final common4 = ref.watch(identityIsCommon4Provider);
    final currentReview = common4
        ? DeviceReview.empty
        : ref.watch(deviceReviewProvider).value ?? DeviceReview.empty;
    final entry = rows == null
        ? widget.entry
        : familyDeviceEntries(
                rows,
                currentReview,
              ).where((entry) => entry.row.deviceId == deviceId).firstOrNull ??
              widget.entry;
    final title = deviceTitle(
      l10n,
      entry.row,
      people: widget.people,
      selfName: widget.selfName,
      phoneOf: common4,
    );
    // Si otro se llama igual, el número de la lista y su propio nombre.
    final number = deviceNumbers(
      l10n,
      rows ?? const <FamilyDeviceRow>[],
      people: widget.people,
      selfName: widget.selfName,
      phoneOf: common4,
    )[deviceId];
    final name = numberedDeviceTitle(title, number);
    final ownName = number == null
        ? null
        : deviceOwnName(entry.row, title: title, selfName: widget.selfName);
    final webHint = webDeviceStatusHint(l10n, entry.row, common4: common4);
    // Antes del corte al formato nuevo de las sorpresas: este dispositivo aún
    // no lo ha anunciado. Solo depende de credenciales y formato.
    final formatPending =
        !common4 &&
        !entry.isSelf &&
        !entry.row.isInactiveWeb &&
        (ref
                .watch(v2HealthProvider)
                .value
                ?.formatPendingDevices
                .contains(deviceId) ??
            false);
    final formatLabel = formatPending && connectedPlainly(entry)
        ? l10n.devicesFormatPendingHint
        : null;
    final status = webHint == null
        ? deviceStatusLabel(
            l10n,
            common4 && entry.status != FamilyDeviceStatus.noPerson
                ? FamilyDeviceStatus.active
                : entry.status,
            common4: common4,
          )
        : null;
    final review = common4 ? null : _item;
    final owner = widget.people[entry.row.personId]?.trim();
    final reviewPerson = widget.people[review?.personId]?.trim();
    ref.listen(deviceReviewProvider, (previous, next) {
      final shown = _item;
      final current = next.value?.of(deviceId);
      if (shown != null &&
          current != null &&
          current.recordDigest != shown.recordDigest) {
        _showChanged(current);
      }
    });
    final List<Widget> children;
    switch (_step) {
      case _Step.detail:
        children = [
          SheetHeading(title: name, subtitle: status),
          Divider(height: 1, thickness: 1, color: t.separator),
          if (ownName != null)
            MergeSemantics(
              child: SettingsRow(
                title: l10n.deviceDetailName,
                value: ownName,
                chevron: false,
              ),
            ),
          // «De quién es» y «Estado» solo informan: la persona de un móvil la
          // firma ese móvil (aquí no se cambia; con las reglas nuevas queda
          // fija al unirse y la propia se cambia en Ajustes), así que no
          // llevan flecha ni efecto de toque, y los lectores de pantalla las
          // leen de una vez («De quién es, Nora»), sin anunciarlas como botón.
          MergeSemantics(
            child: SettingsRow(
              title: l10n.deviceDetailOwner,
              value: owner != null && owner.isNotEmpty
                  ? owner
                  : (common4
                        ? l10n.identityPeerNoPerson
                        : l10n.deviceDetailNoPerson),
              chevron: false,
            ),
          ),
          MergeSemantics(
            child: SettingsRow(
              title: l10n.deviceDetailStatus,
              hint: webHint,
              value: formatLabel ?? status,
              animateHint: true,
              chevron: false,
            ),
          ),
          _FormatPendingNote(
            show: formatPending,
            text: entry.row.isWeb
                ? l10n.deviceFormatPendingWeb
                : l10n.deviceFormatPendingPhone,
          ),
          if (entry.isSelf)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Text(
                l10n.deviceDetailSelfNote,
                style: t.styles.body.copyWith(color: t.textSecondary),
              ),
            )
          else ...[
            // Una web no se aprueba ni cambia de persona desde esta hoja: solo
            // se le puede quitar la suspensión o quitarla.
            if (entry.row.isWeb) ...[
              SettingsRow(
                icon: SettingsIcons.refresh,
                title: l10n.deviceWebResume,
                hint: l10n.deviceWebResumeHint,
                chevron: false,
                onTap: _busy ? null : _resumeWeb,
              ),
              if (_resumed != _Resume.none)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      _resumed == _Resume.done
                          ? l10n.deviceWebResumeDone
                          : l10n.deviceWebResumeError,
                      style: t.styles.meta.copyWith(
                        color: _resumed == _Resume.done ? t.text : t.danger,
                      ),
                    ),
                  ),
                ),
            ] else if (review != null)
              SettingsRow(
                icon: SettingsIcons.shield,
                title: l10n.deviceApproveYesNoPerson,
                onTap: _busy ? null : () => _go(_Step.review),
              ),
            SettingsRow(
              icon: SettingsIcons.leave,
              title: entry.row.isWeb
                  ? l10n.deviceRemoveWebTitle
                  : l10n.deviceRemoveTitle,
              hint: entry.row.isWeb
                  ? l10n.deviceRemoveWebHint
                  : l10n.deviceRemoveHint,
              danger: true,
              chevron: false,
              onTap: _busy ? null : _remove,
            ),
            if (_failed == _Fail.remove)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    entry.row.isWeb
                        ? l10n.deviceRemoveWebError
                        : l10n.deviceRemoveError,
                    style: t.styles.meta.copyWith(color: t.danger),
                  ),
                ),
              ),
          ],
        ];
      case _Step.review:
        children = [
          SheetHeading(
            title: _question(l10n, reviewPerson),
            backLabel: l10n.backTo(name),
            onBack: () => _go(_Step.detail, back: true),
          ),
          _ReviewBody(
            item: review!,
            isWeb: widget.entry.row.isWeb,
            personName: reviewPerson,
            busy: _busy,
            notice: _changed ? l10n.deviceChangedNotice : null,
            error: _failed == _Fail.none
                ? null
                : (_failed == _Fail.approve
                      ? l10n.deviceApproveError
                      : l10n.deviceRemoveError),
            onApprove: () => _approve(review),
            onRemove: _remove,
          ),
        ];
    }
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 12),
        child: SheetSteps(
          step: _step,
          back: _back,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ),
    );
  }
}

// ------------------------------------------------------------- bandeja

class _ReviewSheet extends ConsumerStatefulWidget {
  const _ReviewSheet({required this.people});

  final Map<String, String> people;

  @override
  ConsumerState<_ReviewSheet> createState() => _ReviewSheetState();
}

class _ReviewSheetState extends ConsumerState<_ReviewSheet> {
  // Cuántos se han dejado «para después» en esta vuelta: el actual es el
  // siguiente del orden de la bandeja, dando la vuelta.
  int _offset = 0;
  bool _busy = false;
  _Fail _failed = _Fail.none;
  bool _resolved = false;
  // Móviles cuya ficha cambió mientras la bandeja estaba abierta.
  final Set<String> _changedIds = {};
  String? _notice;

  // Lo que ya se ha resuelto en esta hoja (id y ficha). Se oculta al momento:
  // la bandeja no espera a releer el registro para pasar al siguiente móvil
  // ni para decir «Todo revisado». Si el móvil publica otra ficha, la clave
  // ya no coincide y vuelve a salir.
  final Set<String> _resolvedKeys = {};

  static String _keyOf(DeviceReviewItem item) =>
      '${item.deviceId}|${item.recordDigest}';

  Future<void> _after(
    Future<_Outcome> action,
    _Fail onFail, {
    DeviceReviewItem? item,
  }) async {
    setState(() {
      _busy = true;
      _failed = _Fail.none;
      _notice = null;
    });
    final outcome = await action;
    if (!mounted) return;
    if (outcome == _Outcome.changed && item != null) {
      // Otra ficha: se vuelve a leer y se pregunta de nuevo con aviso.
      _changedIds.add(item.deviceId);
      ref.invalidate(deviceReviewProvider);
    }
    final resolved = outcome == _Outcome.done || outcome == _Outcome.cutPending;
    setState(() {
      _busy = false;
      _failed = outcome == _Outcome.failed ? onFail : _Fail.none;
      if (outcome == _Outcome.cutPending) {
        _notice = AppLocalizations.of(context).deviceRemovedPendingSnack;
      }
      if (resolved) {
        _resolved = true;
        if (item != null) _resolvedKeys.add(_keyOf(item));
      }
    });
  }

  Future<void> _remove(DeviceReviewItem item) => _after(
    () async {
      final (outcome, _) = await _removeFlow(context, ref.read, item.deviceId);
      return outcome;
    }(),
    _Fail.remove,
    item: item,
  );

  void _later(int count) {
    if (count <= 1) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _offset++;
      _failed = _Fail.none;
      _notice = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final review = ref.watch(deviceReviewProvider).value ?? DeviceReview.empty;
    ref.listen(deviceReviewProvider, (previous, next) {
      final before = previous?.value;
      final after = next.value;
      if (before == null || after == null) return;
      for (final item in after.items) {
        final old = before.of(item.deviceId);
        if (old != null && old.recordDigest != item.recordDigest) {
          setState(() => _changedIds.add(item.deviceId));
        }
      }
    });
    final items = [
      for (final item in review.items)
        if (!_resolvedKeys.contains(_keyOf(item))) item,
    ];
    final index = items.isEmpty ? 0 : _offset % items.length;
    final current = items.isEmpty ? null : items[index];
    final Object step;
    final List<Widget> children;
    if (current == null) {
      step = 'done';
      children = [
        SheetHeading(title: l10n.deviceReviewOpen),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_resolved) const Center(child: SuccessMark(size: 56)),
              if (_resolved) const SizedBox(height: 14),
              Text(
                l10n.deviceReviewDoneTitle,
                textAlign: TextAlign.center,
                style: t.styles.screenTitleSmall,
              ),
              const SizedBox(height: 6),
              Text(
                l10n.deviceReviewDoneBody,
                textAlign: TextAlign.center,
                style: t.styles.body.copyWith(color: t.textSecondary),
              ),
              const SizedBox(height: 16),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  foregroundColor: t.text,
                  minimumSize: const Size(44, 48),
                  side: BorderSide(color: t.controlBorder),
                  shape: const RoundedRectangleBorder(
                    borderRadius: RegalosShape.button,
                  ),
                ),
                onPressed: () => Navigator.of(context).pop(),
                child: Text(l10n.actionUnderstood),
              ),
            ],
          ),
        ),
      ];
    } else {
      step = current.deviceId;
      final person = widget.people[current.personId]?.trim();
      final row = ref
          .watch(familyDeviceRowsProvider)
          .value
          ?.where((r) => r.deviceId == current.deviceId)
          .firstOrNull;
      // Dos móviles de la misma persona se distinguen por el nombre del móvil,
      // si ha llegado por la sincronización; si no, solo por su lugar en la
      // bandeja («1 de 2»).
      final deviceName = row?.deviceName?.trim();
      final named = deviceName != null && deviceName.isNotEmpty;
      children = [
        SheetHeading(
          title: _question(l10n, person),
          subtitle: items.length > 1
              ? (named
                    ? l10n.deviceReviewProgressNamed(
                        deviceName,
                        index + 1,
                        items.length,
                      )
                    : l10n.deviceReviewProgress(index + 1, items.length))
              : (named ? deviceName : null),
        ),
        _ReviewBody(
          item: current,
          isWeb: row?.isWeb ?? false,
          personName: person,
          busy: _busy,
          notice: _changedIds.contains(current.deviceId)
              ? l10n.deviceChangedNotice
              : _notice,
          error: _failed == _Fail.none
              ? null
              : (_failed == _Fail.approve
                    ? l10n.deviceApproveError
                    : l10n.deviceRemoveError),
          onApprove: () =>
              _after(_approveFlow(ref, current), _Fail.approve, item: current),
          onRemove: () => _remove(current),
          onLater: () => _later(items.length),
        ),
      ];
    }
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 12),
        child: SheetSteps(
          step: step,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ),
    );
  }
}
