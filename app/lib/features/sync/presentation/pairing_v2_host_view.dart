import 'dart:async';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import '../../../core/motion/haptics.dart';
import '../../../core/motion/stagger.dart';
import '../../../core/motion/success_mark.dart';
import '../../../core/theme/regalos_shape.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/confirm_dialog.dart';
import '../../../core/widgets/sheet_parts.dart';
import '../../../core/widgets/soft_note.dart';
import '../../../core/widgets/stroke_icon.dart';
import '../../../l10n/app_localizations.dart';
import '../../family/application/family_providers.dart'
    show
        familyFullViewProvider,
        familyStateProvider,
        giftRecipientAccessProvider;
import '../../groups/application/groups_view_provider.dart'
    show hasSeveralGroupsProvider;
import '../../groups/presentation/group_plate.dart';
import '../../sharing/presentation/pairing_qr_view.dart';
import '../application/family_device_rows.dart';
import '../application/family_devices.dart' show FamilyDeviceRow;
import '../application/pairing_v2_controller.dart';
import 'code_card.dart';
import 'identity_rules_ui.dart';
import 'person_picker.dart';
import 'surprise_notice.dart';
import 'sync_texts.dart';
import 'who_are_you_step.dart';

/// El emparejamiento v2 desde el móvil que invita: el QR («Está aquí») o el
/// enlace («Está lejos»), el número que hay que comparar y el resultado.
///
/// Al montarse empieza una invitación si no hay ninguna en marcha; al
/// desmontarse la cancela. No lleva ninguna clave: quien lee el QR o abre el
/// enlace solo puede pedir entrada, y entra cuando los dos móviles muestran el
/// mismo número y este pulsa «Coinciden» (y, si dice ser de alguien, «Sí, es
/// de…»). Si la familia sigue en v1 con otros móviles, antes de nada pregunta
/// si se pasa a la sincronización nueva, que no se puede deshacer.
class PairingV2HostView extends ConsumerStatefulWidget {
  /// Crea la vista. Con [far] enseña el enlace para compartir en lugar del
  /// QR.
  const PairingV2HostView({super.key, this.far = false});

  /// Si el otro móvil está lejos: se comparte el enlace en lugar de enseñar
  /// el QR.
  final bool far;

  @override
  ConsumerState<PairingV2HostView> createState() => _PairingV2HostViewState();
}

class _PairingV2HostViewState extends ConsumerState<PairingV2HostView> {
  late final PairingV2HostController _controller;
  bool _asking = false;
  bool _noticing = false;

  /// Con varios grupos, el enlace no se crea al abrir: antes se dice a qué
  /// grupo va y se pide que se cree (ADR 0012).
  late bool _confirmGroup = widget.far && ref.read(hasSeveralGroupsProvider);

  /// Los móviles con nombre cuando se dio acceso (1.0.6, QA m3): cuando
  /// aparece otro, el invitado ha terminado y «Acceso enviado» se cierra
  /// solo.
  Set<String> _namedAtDone = const <String>{};
  bool _closing = false;

  Set<String> _namedOthers() => {
    for (final r
        in ref.read(familyDeviceRowsProvider).value ??
            const <FamilyDeviceRow>[])
      if (!r.isSelf && (r.deviceName?.trim().isNotEmpty ?? false)) r.deviceId,
  };

  @override
  void initState() {
    super.initState();
    // Guardado ya: en `dispose` no se puede leer con `ref`.
    _controller = ref.read(pairingV2HostProvider.notifier);
    // El estado no se toca mientras se construye el árbol.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          !_confirmGroup &&
          ref.read(pairingV2HostProvider).phase == PairingV2HostPhase.idle) {
        // 1.0.6: primero se elige para quién es el móvil nuevo.
        unawaited(_controller.choose());
      }
    });
  }

  @override
  void dispose() {
    final controller = _controller;
    // Fuera del desmontaje del árbol; si el contenedor ya no existe (cierre
    // de la app o de una prueba) no hay nada que cancelar.
    scheduleMicrotask(() {
      try {
        controller.dismiss();
      } on Object {
        // Sin contenedor: nada que reposar.
      }
    });
    super.dispose();
  }

  /// Si [name] es de alguien que este móvil fue antes: no puede invitar a otro
  /// móvil para esa persona (su protección no se puede poner desde aquí).
  bool _wasThisPhone(String name) {
    final identity = ref.watch(familyStateProvider)?.identity;
    if (identity == null || name.isEmpty) return false;
    return ref
        .watch(familyFullViewProvider)
        .recipients
        .any(
          (p) =>
              p.name == name &&
              p.id != identity.selfRecipientId &&
              identity.formerSelf.contains(p.id),
        );
  }

  /// Pasar a v2 no se puede deshacer: se pregunta antes (hallazgo 8). Si se
  /// cancela, la hoja se cierra sin haber tocado nada.
  Future<void> _askMigration() async {
    if (_asking) return;
    _asking = true;
    final l10n = AppLocalizations.of(context);
    final go = await showRegalosConfirm(
      context,
      title: l10n.pairingV2MigrateTitle,
      body: l10n.pairingV2MigrateBody,
      confirmLabel: l10n.pairingV2MigrateContinue,
      cancelLabel: l10n.actionCancel,
    );
    _asking = false;
    if (!mounted) return;
    if (go) {
      await _controller.confirmMigration();
    } else {
      _controller.dismiss();
      await Navigator.of(context).maybePop();
    }
  }

  /// Falta aceptar el aviso de las sorpresas (RG 4): se enseña aquí mismo, sin
  /// el error genérico, y al aceptarlo el emparejamiento se reintenta solo.
  Future<void> _askNotice() async {
    if (_noticing) return;
    _noticing = true;
    final accepted = await showSurpriseNotice(context);
    _noticing = false;
    if (!mounted || !accepted) return;
    await _controller.retryAfterNotice();
  }

  Future<void> _share(BuildContext context, String link) async {
    final l10n = AppLocalizations.of(context);
    final box = context.findRenderObject();
    final origin = box is RenderBox && box.hasSize
        ? box.localToGlobal(Offset.zero) & box.size
        : null;
    try {
      await SharePlus.instance.share(
        ShareParams(
          text: l10n.inviteShareText(link),
          sharePositionOrigin: origin,
        ),
      );
    } on Object {
      // El botón sigue a mano para intentarlo otra vez.
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    ref.listen<PairingV2HostState>(pairingV2HostProvider, (previous, next) {
      if (next.phase == PairingV2HostPhase.confirmMigration &&
          previous?.phase != PairingV2HostPhase.confirmMigration) {
        unawaited(_askMigration());
      }
      if (next.phase == PairingV2HostPhase.failed &&
          next.needsPrivacyNotice &&
          !(previous?.phase == PairingV2HostPhase.failed &&
              previous!.needsPrivacyNotice)) {
        unawaited(_askNotice());
      }
      if (next.phase == PairingV2HostPhase.done &&
          previous?.phase != PairingV2HostPhase.done) {
        _namedAtDone = _namedOthers();
        _closing = false;
      }
    });
    // El invitado ha terminado de conectarse: su nombre llega con su primera
    // copia. La hoja se cierra sola.
    ref.listen<AsyncValue<List<FamilyDeviceRow>?>>(familyDeviceRowsProvider, (
      previous,
      next,
    ) {
      if (_closing ||
          ref.read(pairingV2HostProvider).phase != PairingV2HostPhase.done) {
        return;
      }
      if (_namedOthers().difference(_namedAtDone).isNotEmpty) {
        _closing = true;
        unawaited(Navigator.of(context).maybePop());
      }
    });
    final state = ref.watch(pairingV2HostProvider);
    final group = watchSharedGroupName(context, ref);
    final Widget body;
    final name = state.guestPersonName ?? '';
    final confirming =
        _confirmGroup &&
        group != null &&
        state.phase == PairingV2HostPhase.idle;
    switch (state.phase) {
      case PairingV2HostPhase.idle when confirming:
        body = _CreateLink(
          name: group,
          onCreate: () {
            setState(() => _confirmGroup = false);
            unawaited(_controller.choose());
          },
        );
      case PairingV2HostPhase.choosePerson:
        body = _ChoosePerson(
          people: state.people,
          selfPersonId: state.selfPersonId,
          needsSelf: state.needsWhoAreYou,
          onChoose: (id) => _controller.start(guestPerson: id),
          onNew: (name, {required noGifts}) =>
              _controller.startForNewPerson(name, noGifts: noGifts),
          // Con persona ya, vuelve a la lista para elegir la del móvil nuevo.
          onSelfAnswered: _controller.choose,
        );
      case PairingV2HostPhase.idle:
      case PairingV2HostPhase.confirmMigration:
      case PairingV2HostPhase.preparing:
        body = _Progress(text: l10n.pairingV2Preparing);
      case PairingV2HostPhase.waiting:
        body = _Waiting(
          link: state.link ?? '',
          group: group,
          far: widget.far,
          onShare: (box) => _share(box, state.link ?? ''),
          onCancel: _controller.cancel,
        );
      case PairingV2HostPhase.compare:
        body = _Compare(
          code: state.code ?? '',
          hostPicked: state.hostPicked,
          personName: state.guestPersonName,
          busy: false,
          group: group,
          onMatch: _controller.confirm,
          onNoMatch: _controller.cancel,
        );
      case PairingV2HostPhase.confirmPerson:
        body = _ConfirmPerson(
          name: state.guestPersonName ?? '',
          busy: false,
          onYes: _controller.confirmPerson,
          onNo: _controller.cancel,
        );
      case PairingV2HostPhase.approving:
        // Se queda en el paso desde el que se aprobó, con el indicador.
        body = state.guestPersonId != null && !state.hostPicked
            ? _ConfirmPerson(
                name: state.guestPersonName ?? '',
                busy: true,
                onYes: () {},
                onNo: () {},
              )
            : _Compare(
                code: state.code ?? '',
                hostPicked: state.hostPicked,
                personName: state.guestPersonName,
                busy: true,
                group: group,
                onMatch: () {},
                onNoMatch: () {},
              );
      case PairingV2HostPhase.done:
        body = _Done(far: widget.far, group: group);
      case PairingV2HostPhase.cancelled:
        body = _Failure(
          text: l10n.pairingV2HostCancelled,
          onRestart: _controller.choose,
        );
      case PairingV2HostPhase.failed when state.needsPrivacyNotice:
        // Por si hay que volver a leerlo: la hoja del aviso no se cierra sin
        // aceptar, pero este botón la abre otra vez en cualquier caso.
        body = _Failure(
          text: l10n.pairingV2NoticeNeeded,
          actionLabel: l10n.pairingV2NoticeRead,
          onRestart: _askNotice,
        );
      case PairingV2HostPhase.failed when state.rateLimited:
        body = _RateLimited(
          retryAt: state.retryAt,
          retryAfter: state.retryAfter,
          onRestart: _controller.choose,
        );
      case PairingV2HostPhase.failed:
        body = _Failure(
          text: state.protectFailed && _wasThisPhone(name)
              ? l10n.pairingV2FormerSelf(name)
              : state.needsSelfPerson
              ? l10n.inviteForNeedsSelf
              : state.hostPending
              ? l10n.selfWaitingHint
              : state.protectFailed
              ? l10n.pairingV2ProtectFailed(name)
              : state.guestOutdated
              ? l10n.pairingV2GuestOutdated
              : state.approveFailed
              ? l10n.pairingV2ApproveFailed
              : state.notReady
              ? l10n.pairingV2NotReady
              : l10n.pairingV2HostFailed,
          onRestart: _controller.choose,
        );
    }
    // Cada fase entra con el mismo cambio de paso que las hojas, y la altura
    // se ajusta con `snap`. Aprobar es el mismo paso que aquel desde el que
    // se aprueba; avisar de la migración, el mismo que preparar.
    final step = switch (state.phase) {
      PairingV2HostPhase.approving =>
        state.guestPersonId != null && !state.hostPicked
            ? PairingV2HostPhase.confirmPerson
            : PairingV2HostPhase.compare,
      PairingV2HostPhase.idle ||
      PairingV2HostPhase.confirmMigration => PairingV2HostPhase.preparing,
      final phase => phase,
    };
    // La placa se queda quieta mientras cambian los pasos; al terminar, bien o
    // mal, ya no hay acceso que dar y se va.
    final verb = switch (step) {
      PairingV2HostPhase.done ||
      PairingV2HostPhase.cancelled ||
      PairingV2HostPhase.failed => null,
      PairingV2HostPhase.compare => l10n.groupsAccessMatch,
      _ => l10n.groupsAccessGiving,
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (verb != null)
          GroupPlate(
            verb: verb,
            // Cambiar de grupo anula la invitación: se ofrece antes de
            // enseñar el código de dar acceso, y solo con el enlace.
            change:
                widget.far &&
                (step == PairingV2HostPhase.choosePerson ||
                    step == PairingV2HostPhase.preparing ||
                    step == PairingV2HostPhase.waiting ||
                    confirming),
          ),
        SheetSteps(step: confirming ? 'group' : step, child: body),
      ],
    );
  }
}

/// Antes de crear el enlace, con varios grupos: a cuál va y que el nombre no
/// viaja en el mensaje.
class _CreateLink extends StatelessWidget {
  const _CreateLink({required this.name, required this.onCreate});

  final String name;
  final VoidCallback onCreate;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l10n.inviteIntro, style: t.styles.body),
        const SizedBox(height: 8),
        Text(
          l10n.groupsNameNotSent(name),
          style: t.styles.meta.copyWith(color: t.textSecondary),
        ),
        const SizedBox(height: 20),
        FilledButton(
          onPressed: onCreate,
          child: Text(l10n.groupsCreateLink(name), textAlign: TextAlign.center),
        ),
      ],
    );
  }
}

class _Progress extends StatelessWidget {
  const _Progress({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CircularProgressIndicator(),
          const SizedBox(height: 16),
          Text(text, style: t.styles.body, textAlign: TextAlign.center),
        ],
      ),
    );
  }
}

/// «¿Para quién es el móvil nuevo?» (1.0.6) y, antes, «¿Quién eres?» si este
/// móvil no es de nadie. Elegir a alguien que aún no tenía los regalos en
/// secreto lo avisa antes de seguir ([PersonPicker]).
///
/// Con las reglas nuevas (RG 4) quien invita elige siempre a alguien: de la
/// lista o una persona nueva, sin «Nadie». Esa persona queda fija en el móvil
/// nuevo.
class _ChoosePerson extends ConsumerWidget {
  const _ChoosePerson({
    required this.people,
    required this.selfPersonId,
    required this.needsSelf,
    required this.onChoose,
    required this.onNew,
    required this.onSelfAnswered,
  });

  final List<PairingV2Person> people;
  final String? selfPersonId;
  final bool needsSelf;
  final ValueChanged<String> onChoose;
  final void Function(String name, {required bool noGifts}) onNew;
  final VoidCallback onSelfAnswered;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    if (needsSelf) {
      return WhoAreYouStep(people: people, onAnswered: onSelfAnswered);
    }
    final common4 = ref.watch(identityIsCommon4Provider);
    // Quien ya tiene los regalos en secreto, o solo regala, o es la persona de
    // este móvil, no recibe el aviso. Sin saberlo todavía, se avisa.
    final access = ref.watch(giftRecipientAccessProvider).value;
    String? noticeFor(String id) {
      if (id == selfPersonId) return null;
      final found = access?.where((a) => a.recipient.id == id).firstOrNull;
      if (found != null && (found.isProtected || found.recipient.noGifts)) {
        return null;
      }
      final name = people.where((p) => p.id == id).firstOrNull?.name;
      return name == null ? null : l10n.inviteForSecretNotice(name);
    }

    return PersonPicker(
      title: l10n.inviteForTitle,
      body: common4 ? l10n.identityInviteBody : l10n.inviteForBody,
      people: people,
      notOnListLabel: common4
          ? l10n.identityInviteNew
          : l10n.inviteForNotOnList,
      nobodyLabel: common4 ? null : l10n.inviteForNobody,
      nameLabel: l10n.inviteForNameLabel,
      noticeFor: noticeFor,
      newNotice: l10n.inviteForSecretNotice,
      // La persona de este móvil lleva su nota (1.0.6, QA m6); no sale
      // elegida: quien invita decide.
      thisPhonePersonId: selfPersonId,
      // El mismo nombre que alguien de la lista pregunta si es esa persona
      // antes de crear otra igual (QA 1.0.7, m8).
      sameNameAsk: SameNameAsk(
        title: l10n.personSameNameTitle,
        body: l10n.inviteForSameNameBody,
        yes: l10n.inviteForSameNameYes,
        no: l10n.personSameNameOther,
      ),
      onPerson: onChoose,
      onNew: onNew,
    );
  }
}

class _Waiting extends StatelessWidget {
  const _Waiting({
    required this.link,
    required this.far,
    required this.onShare,
    required this.onCancel,
    this.group,
  });

  final String link;

  /// El nombre del grupo, con varios.
  final String? group;
  final bool far;
  final void Function(BuildContext) onShare;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final maxSide = PairingQrView.maxSideOf(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (far) ...[
          Semantics(
            header: true,
            child: Text(
              l10n.pairingV2FarTitle,
              style: t.styles.screenTitleSmall,
            ),
          ),
          const SizedBox(height: 8),
          Text(l10n.pairingV2FarBody, style: t.styles.body),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: t.soft,
              borderRadius: RegalosShape.card,
            ),
            child: SelectableText(
              link,
              style: t.styles.body.copyWith(color: t.textOnSoft),
            ),
          ),
          if (group != null) ...[
            const SizedBox(height: 6),
            Text(
              l10n.groupsNameNotSent(group!),
              style: t.styles.meta.copyWith(color: t.textSecondary),
            ),
          ],
          const SizedBox(height: 12),
          Builder(
            builder: (box) => FilledButton(
              onPressed: () => onShare(box),
              child: Text(l10n.pairingV2Share),
            ),
          ),
        ] else
          Center(
            child: LayoutBuilder(
              builder: (context, constraints) => PairingQrFrame(
                data: link,
                side: math.min(constraints.maxWidth, maxSide),
              ),
            ),
          ),
        // Con varios grupos la hoja dice arriba a cuál da acceso el código, y
        // cómo leerlo pasa aquí.
        if (!far && group != null) ...[
          const SizedBox(height: 12),
          Text(
            l10n.showQrIntro,
            style: t.styles.meta,
            textAlign: TextAlign.center,
          ),
        ],
        const SizedBox(height: 16),
        WarningBox(l10n.pairingV2NoticeExpires),
        const SizedBox(height: 12),
        Text(
          l10n.pairingV2WaitingHere,
          style: t.styles.meta,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 8),
        Text(
          l10n.pairingV2HostUpdateHint,
          style: t.styles.meta,
          textAlign: TextAlign.center,
        ),
        if (far) ...[
          const SizedBox(height: 8),
          TextButton(onPressed: onCancel, child: Text(l10n.inviteCancel)),
        ],
      ],
    );
  }
}

class _Compare extends StatelessWidget {
  const _Compare({
    required this.code,
    required this.busy,
    required this.onMatch,
    required this.onNoMatch,
    this.hostPicked = false,
    this.personName,
    this.group,
  });

  /// El nombre del grupo, con varios: el botón lo repite.
  final String? group;
  final String code;
  final bool hostPicked;
  final String? personName;
  final bool busy;
  final VoidCallback onMatch;
  final VoidCallback onNoMatch;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(
            l10n.pairingV2CompareTitle,
            style: t.styles.screenTitleSmall,
          ),
        ),
        const SizedBox(height: 8),
        Text(l10n.pairingV2HostCompareBody, style: t.styles.body),
        const SizedBox(height: 16),
        VerificationCodeCard(
          label: l10n.inviteCodeLabel,
          code: code,
          confirmed: busy,
        ),
        if (hostPicked && personName != null) ...[
          const SizedBox(height: 12),
          SoftNote(
            icon: AppIcons.people,
            text: l10n.pairingV2HostCompareFor(personName!),
          ),
        ],
        if (hostPicked) ...[
          const SizedBox(height: 12),
          Text(
            personName == null
                ? l10n.pairingV2AccessAll
                : l10n.pairingV2Access(personName!),
            style: t.styles.body,
          ),
        ],
        const SizedBox(height: 20),
        if (busy) ...[
          const Center(child: CircularProgressIndicator()),
          const SizedBox(height: 8),
          Text(
            l10n.pairingV2Approving,
            style: t.styles.meta,
            textAlign: TextAlign.center,
          ),
        ] else ...[
          FilledButton(
            onPressed: onMatch,
            child: Text(
              group == null
                  ? l10n.pairingV2Match
                  : l10n.groupsMatchGive(group!),
              textAlign: TextAlign.center,
            ),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: onNoMatch,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(44, 48),
              foregroundColor: t.text,
              side: BorderSide(color: t.controlBorder),
              shape: const RoundedRectangleBorder(
                borderRadius: RegalosShape.button,
              ),
            ),
            child: Text(l10n.pairingV2NoMatch),
          ),
        ],
      ],
    );
  }
}

/// «Este móvil dice ser de…»: se confirma aparte de los códigos
/// (hallazgo 3). «No es suyo» cancela la invitación.
class _ConfirmPerson extends StatelessWidget {
  const _ConfirmPerson({
    required this.name,
    required this.busy,
    required this.onYes,
    required this.onNo,
  });

  final String name;
  final bool busy;
  final VoidCallback onYes;
  final VoidCallback onNo;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(
            l10n.pairingV2ClaimTitle(name),
            style: t.styles.screenTitleSmall,
          ),
        ),
        const SizedBox(height: 8),
        Text(l10n.pairingV2ClaimBody, style: t.styles.body),
        const SizedBox(height: 8),
        Text(l10n.pairingV2Access(name), style: t.styles.body),
        const SizedBox(height: 20),
        if (busy) ...[
          const Center(child: CircularProgressIndicator()),
          const SizedBox(height: 8),
          Text(
            l10n.pairingV2Approving,
            style: t.styles.meta,
            textAlign: TextAlign.center,
          ),
        ] else ...[
          FilledButton(
            onPressed: onYes,
            child: Text(l10n.pairingV2ClaimYes(name)),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: onNo,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(44, 48),
              foregroundColor: t.text,
              side: BorderSide(color: t.controlBorder),
              shape: const RoundedRectangleBorder(
                borderRadius: RegalosShape.button,
              ),
            ),
            child: Text(l10n.pairingV2ClaimNo),
          ),
        ],
      ],
    );
  }
}

class _Done extends StatefulWidget {
  const _Done({required this.far, this.group});

  final bool far;
  final String? group;

  @override
  State<_Done> createState() => _DoneState();
}

class _DoneState extends State<_Done> {
  @override
  void initState() {
    super.initState();
    // La vibración de éxito llega con el sello (250 ms), cuando el visto se
    // dibuja; con «Reducir movimiento», al momento. Este aviso no es el de
    // «Se ha conectado otro móvil» del QR v1, que sale cuando el otro móvil
    // ya ha entrado.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        context.haptics.success(after: context.hapticSeal);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final far = widget.far;
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    // El mismo sello que la hoja de «Emparejados»: el cuadro rebota, el visto
    // se dibuja y el texto y el botón entran detrás, a 40 ms.
    return StaggerScope(
      step: const Duration(milliseconds: 40),
      delay: const Duration(milliseconds: 140),
      maxItems: 2,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Center(child: SuccessMark(size: 64)),
            const SizedBox(height: 14),
            StaggerItem(
              index: 0,
              dy: 8,
              child: Semantics(
                liveRegion: true,
                child: Text(
                  widget.group == null
                      ? l10n.pairingV2HostDone
                      : l10n.groupsAccessSent(widget.group!),
                  style: t.styles.screenTitleSmall,
                  textAlign: TextAlign.center,
                ),
              ),
            ),
            if (far) ...[
              const SizedBox(height: 20),
              StaggerItem(
                index: 1,
                dy: 8,
                child: FilledButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                  child: Text(l10n.actionDone),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// El servidor pide una pausa a quien invita: cuánto queda, contado aquí como
/// para quien se une, y «Volver a empezar» cuando acaba.
class _RateLimited extends StatefulWidget {
  const _RateLimited({
    required this.retryAt,
    required this.retryAfter,
    required this.onRestart,
  });

  /// Cuándo se puede repetir; sin plazo, ya.
  final DateTime? retryAt;
  final Duration? retryAfter;
  final VoidCallback onRestart;

  @override
  State<_RateLimited> createState() => _RateLimitedState();
}

class _RateLimitedState extends State<_RateLimited> {
  Timer? _tick;

  Duration get _left {
    final at = widget.retryAt;
    return at == null ? Duration.zero : at.difference(clock.now());
  }

  @override
  void initState() {
    super.initState();
    if (_left > Duration.zero) {
      _tick = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (_left <= Duration.zero) timer.cancel();
        setState(() {});
      });
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final left = _left;
    final waiting = left > Duration.zero;
    final announced = pairingRateLimitText(l10n, widget.retryAfter);
    // La cuenta solo para esperas cortas: las de una hora o más no son un
    // plazo exacto y se dicen como hasta ahora.
    final counting =
        waiting &&
        (widget.retryAfter ?? Duration.zero) < const Duration(hours: 1);
    final text = widget.retryAt != null && !waiting
        ? l10n.pairingRateLimitOver
        : counting
        ? l10n.lockWait(countdownText(left))
        : announced;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // La cuenta no se anuncia segundo a segundo.
        Semantics(
          liveRegion: true,
          label: counting ? announced : text,
          excludeSemantics: true,
          child: WarningBox(text),
        ),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: waiting ? null : widget.onRestart,
          child: Text(l10n.joinInviteRestart),
        ),
      ],
    );
  }
}

class _Failure extends StatelessWidget {
  const _Failure({
    required this.text,
    required this.onRestart,
    this.actionLabel,
  });

  final String text;
  final VoidCallback? onRestart;
  final String? actionLabel;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(liveRegion: true, child: WarningBox(text)),
        if (onRestart != null) ...[
          const SizedBox(height: 16),
          FilledButton(
            onPressed: onRestart,
            child: Text(actionLabel ?? l10n.joinInviteRestart),
          ),
        ],
      ],
    );
  }
}
