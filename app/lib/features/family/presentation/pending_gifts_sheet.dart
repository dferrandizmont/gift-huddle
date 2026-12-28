import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/motion/haptics.dart';
import '../../../core/motion/sheet_motion.dart';
import '../../../core/motion/success_mark.dart';
import '../../../core/motion/unfold_section.dart';
import '../../../core/sync/protected_doc.dart' show ProtectedPersonReason;
import '../../../core/theme/regalos_shape.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/person_avatar.dart';
import '../../../core/widgets/settings_icons.dart';
import '../../../core/widgets/sheet_parts.dart';
import '../../../core/widgets/stroke_icon.dart';
import '../../../l10n/app_localizations.dart';
import '../../sync/application/sync_controller.dart'
    show syncProjectionRevokedProvider;
import '../application/family_providers.dart';
import 'protection_actions.dart';
import 'protection_texts.dart';
import '../../../core/widgets/close_route.dart';

// Regalos pendientes de guardar o compartir (fase 3, lote 6): los que un móvil
// con derecho tiene cifrados solo en sí mismo porque no han cabido en el
// bloque secreto o en su cupo. La hoja los cuenta con claridad (si se pierde
// ese móvil, se pierden) y deja reintentar; el aviso discreto lleva a ella.

const RoundedRectangleBorder _buttonShape = RoundedRectangleBorder(
  borderRadius: RegalosShape.button,
);

/// Abre la hoja de regalos pendientes. Con [personId] enseña solo los de esa
/// persona; sin él, los de todas.
Future<void> showPendingGiftsSheet(BuildContext context, {String? personId}) =>
    showRegalosSheet<void>(
      context,
      flat: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => PendingGiftsSheet(personId: personId),
    );

bool _accessConfirmed(AsyncValue<bool> revoked) =>
    !revoked.isLoading && revoked.asData?.value == false;

List<PendingProtectedGift>? _pendingOf(
  PendingProtectedGiftsRead? pending,
  String? personId,
) {
  final gifts = pending?.gifts;
  if (gifts == null || personId == null) return gifts;
  return [
    for (final p in gifts)
      if (p.personId == personId) p,
  ];
}

PendingProtectedGiftsRead? _confirmedRead(
  AsyncValue<PendingProtectedGiftsRead> pending,
) => pending.isLoading ? null : pending.asData?.value;

/// Si [PendingGiftsNotice] tiene algo que decir de [personId].
bool hasPendingGiftsNotice(WidgetRef ref, String? personId) =>
    _accessConfirmed(ref.watch(syncProjectionRevokedProvider)) &&
    (_pendingOf(
          _confirmedRead(ref.watch(pendingProtectedGiftsProvider)),
          personId,
        )?.isNotEmpty ??
        false);

/// Aviso discreto «N regalos pendientes de guardar» con un «Ver» que abre la
/// hoja. No ocupa nada si no hay pendientes; aparece y se va con un
/// despliegue suave.
class PendingGiftsNotice extends ConsumerWidget {
  /// Crea el aviso; con [personId], solo de esa persona.
  const PendingGiftsNotice({
    super.key,
    this.personId,
    this.padding = const EdgeInsets.fromLTRB(16, 8, 16, 0),
  });

  /// La persona, o `null` para todas.
  final String? personId;

  /// El hueco alrededor, cuando se ve.
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!_accessConfirmed(ref.watch(syncProjectionRevokedProvider))) {
      return const SizedBox.shrink();
    }
    final pending = _pendingOf(
      _confirmedRead(ref.watch(pendingProtectedGiftsProvider)),
      personId,
    );
    if (pending == null) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final text =
        pending.any((p) => p.reason == ProtectedPersonReason.pendingShare)
        ? l10n.pendingGiftsShareNotice(pending.length)
        : l10n.pendingGiftsNotice(pending.length);
    void open() => showPendingGiftsSheet(context, personId: personId);
    return UnfoldSection(
      show: pending.isNotEmpty,
      child: pending.isEmpty
          ? const SizedBox.shrink()
          : Padding(
              padding: padding,
              child: Semantics(
                container: true,
                liveRegion: true,
                button: true,
                label: '$text. ${l10n.pendingGiftsNoticeAction}',
                excludeSemantics: true,
                onTap: open,
                child: InkWell(
                  onTap: open,
                  borderRadius: RegalosShape.card,
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 48),
                    padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
                    decoration: BoxDecoration(
                      color: t.surface,
                      borderRadius: RegalosShape.card,
                      border: Border.all(color: t.separator),
                    ),
                    child: Row(
                      children: [
                        ExcludeSemantics(
                          child: StrokeIcon(
                            SettingsIcons.lock,
                            size: 18,
                            color: t.textSecondary,
                            strokeWidth: 1.9,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(child: Text(text, style: t.styles.meta)),
                        const SizedBox(width: 8),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          child: Text(
                            l10n.pendingGiftsNoticeAction,
                            style: t.styles.metaStrong.copyWith(color: t.text),
                          ),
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

/// El contenido de la hoja de regalos pendientes.
class PendingGiftsSheet extends ConsumerStatefulWidget {
  /// Crea la hoja; con [personId], solo de esa persona.
  const PendingGiftsSheet({super.key, this.personId});

  /// La persona, o `null` para todas.
  final String? personId;

  @override
  ConsumerState<PendingGiftsSheet> createState() => _PendingGiftsSheetState();
}

enum _Result { still, failed }

class _PendingGiftsSheetState extends ConsumerState<PendingGiftsSheet> {
  final Set<String> _busy = <String>{};
  final Map<String, _Result> _results = <String, _Result>{};

  Future<void> _retry(String personId) async {
    final before = _confirmedRead(ref.read(pendingProtectedGiftsProvider));
    if (_busy.contains(personId) ||
        !_accessConfirmed(ref.read(syncProjectionRevokedProvider)) ||
        before?.gifts.any((gift) => gift.personId == personId) != true) {
      return;
    }
    setState(() {
      _busy.add(personId);
      _results.remove(personId);
    });
    _Result? result;
    var confirmed = false;
    try {
      await ref.read(protectionActionsProvider).retryPending(personId);
      if (!mounted) return;
      ref.invalidate(pendingProtectedGiftsProvider);
      final after = await ref.read(pendingProtectedGiftsProvider.future);
      confirmed = after.confirmedEmpty(personId);
      if (after.gifts.any((p) => p.personId == personId)) {
        result = _Result.still;
      }
    } on Object {
      result = _Result.failed;
    }
    if (!mounted) return;
    final canShowResult = _accessConfirmed(
      ref.read(syncProjectionRevokedProvider),
    );
    if (canShowResult) {
      final haptics = ref.read(hapticsProvider);
      if (confirmed) {
        haptics.success();
      } else if (result != null) {
        haptics.warning();
      }
    }
    setState(() {
      _busy.remove(personId);
      if (canShowResult && result != null) _results[personId] = result;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final revoked = ref.watch(syncProjectionRevokedProvider);
    final removed = !revoked.isLoading && revoked.asData?.value == true;
    final read = _accessConfirmed(revoked)
        ? _confirmedRead(ref.watch(pendingProtectedGiftsProvider))
        : null;
    final pending = _pendingOf(read, widget.personId);
    final done = read?.confirmedEmpty(widget.personId) == true;
    final hasGifts = pending != null && pending.isNotEmpty;
    final Widget content;
    if (removed) {
      content = Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: Semantics(
          liveRegion: true,
          child: Text(
            l10n.pendingGiftsRemovedBody,
            style: t.styles.body.copyWith(color: t.textSecondary),
          ),
        ),
      );
    } else if (read?.awaitingApproval == true) {
      content = Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: Semantics(
          liveRegion: true,
          child: Text(
            l10n.selfChangePendingTitle,
            style: t.styles.body.copyWith(color: t.textSecondary),
          ),
        ),
      );
    } else if (done) {
      content = Padding(
        key: const ValueKey<String>('pending-done'),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: Semantics(
          container: true,
          liveRegion: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Center(child: SuccessMark(size: 56)),
              const SizedBox(height: 14),
              Text(
                l10n.pendingGiftsDoneTitle,
                textAlign: TextAlign.center,
                style: t.styles.screenTitleSmall,
              ),
              const SizedBox(height: 6),
              Text(
                l10n.pendingGiftsDoneBody,
                textAlign: TextAlign.center,
                style: t.styles.body.copyWith(color: t.textSecondary),
              ),
            ],
          ),
        ),
      );
    } else if (hasGifts) {
      final people = ref.watch(familyFullViewProvider).recipientsById;
      final byPerson = <String, List<PendingProtectedGift>>{};
      for (final p in pending) {
        byPerson.putIfAbsent(p.personId, () => []).add(p);
      }
      content = Padding(
        key: const ValueKey<String>('pending-list'),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l10n.pendingGiftsIntro,
              style: t.styles.body.copyWith(color: t.textSecondary),
            ),
            for (final entry in byPerson.entries) ...[
              const SizedBox(height: 16),
              _PersonGroup(
                personId: entry.key,
                name: people[entry.key]?.name ?? '',
                colorIndex: people[entry.key]?.colorIndex ?? 0,
                gifts: entry.value,
                busy: _busy.contains(entry.key),
                result: _results[entry.key],
                onRetry: () => _retry(entry.key),
              ),
            ],
          ],
        ),
      );
    } else {
      content = const SizedBox.shrink();
    }
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetHeading(
              title: removed
                  ? l10n.pendingGiftsRemovedTitle
                  : l10n.pendingGiftsTitle,
            ),
            if (done || hasGifts)
              SheetSteps(step: done ? 'done' : 'list', child: content)
            else
              content,
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(
                  foregroundColor: t.text,
                  minimumSize: const Size(44, 48),
                  side: BorderSide(color: t.controlBorder),
                  shape: _buttonShape,
                ),
                onPressed: () => closeOwnRoute(context),
                child: Text(l10n.actionClose),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Los pendientes de una persona, con su motivo y su «Reintentar».
class _PersonGroup extends StatelessWidget {
  const _PersonGroup({
    required this.personId,
    required this.name,
    required this.colorIndex,
    required this.gifts,
    required this.busy,
    required this.result,
    required this.onRetry,
  });

  final String personId;
  final String name;
  final int colorIndex;
  final List<PendingProtectedGift> gifts;
  final bool busy;
  final _Result? result;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final reason = protectionReasonText(l10n, gifts.first.reason, name);
    return Semantics(
      container: true,
      explicitChildNodes: true,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: t.surface,
          borderRadius: RegalosShape.card,
          border: Border.all(color: t.separator),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                PersonAvatar(name: name, colorIndex: colorIndex, size: 32),
                const SizedBox(width: 10),
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      name,
                      style: t.styles.rowTitle.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            for (final p in gifts)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Text(
                  p.gift.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: t.styles.body,
                ),
              ),
            const SizedBox(height: 6),
            Text(reason, style: t.styles.meta),
            UnfoldSection(
              show:
                  result == _Result.failed ||
                  (result == _Result.still &&
                      gifts.first.reason != ProtectedPersonReason.pendingShare),
              child: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    result == _Result.failed
                        ? l10n.pendingGiftsRetryError
                        : l10n.pendingGiftsStill,
                    style: t.styles.meta.copyWith(color: t.text),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            FilledButton(
              key: ValueKey<String>('pending-retry:$personId'),
              style: FilledButton.styleFrom(
                minimumSize: const Size(44, 48),
                shape: _buttonShape,
              ),
              onPressed: busy ? null : onRetry,
              child: Text(
                busy ? l10n.pendingGiftsRetrying : l10n.pendingGiftsRetry,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
