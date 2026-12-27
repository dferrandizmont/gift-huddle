// Lo que se ve donde irían los regalos mientras no se puede decir qué hay
// (`giftsNoticeProvider`): nunca «no hay regalos», ceros ni «todo comprado».
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/regalos_motion.dart';
import '../../../core/theme/regalos_shape.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/settings_icons.dart';
import '../../../core/widgets/soft_note.dart';
import '../../../core/widgets/stroke_icon.dart';
import '../../../l10n/app_localizations.dart';
import '../../sync/application/sync_controller.dart'
    show localRegistryReadProvider, syncControllerProvider;
import '../application/family_controller.dart';
import '../application/gifts_notice.dart';
import '../application/person_view_provider.dart';
import '../application/protection_providers.dart'
    show authorizedProjectionProvider;

/// Lo que va en el sitio de la cifra de regalos de una fila: nada mientras se
/// espera y, después, «Actualizando…» o «No disponible».
String giftsSlotText(AppLocalizations l10n, GiftsNotice notice) =>
    switch (notice) {
      GiftsNotice.ready || GiftsNotice.holding => '',
      GiftsNotice.updating => l10n.giftsUpdatingShort,
      GiftsNotice.unavailable => l10n.giftsUnavailableShort,
    };

/// Una cifra de regalos que no se puede dar por buena: con [hidden] guarda su
/// sitio sin pintarse ni leerse, y al volver nace de nuevo (no rueda desde el
/// cero que había).
class GiftFigure extends StatelessWidget {
  /// Crea la cifra.
  const GiftFigure({super.key, required this.hidden, required this.child});

  /// Si no se puede enseñar.
  final bool hidden;

  /// La cifra.
  final Widget child;

  @override
  Widget build(BuildContext context) => Visibility(
    visible: !hidden,
    maintainSize: true,
    maintainAnimation: true,
    maintainState: true,
    child: KeyedSubtree(key: ValueKey<bool>(hidden), child: child),
  );
}

/// El hueco de los regalos: en blanco mientras se espera; luego, que se está
/// actualizando o que no se puede leer (con «Reintentar»).
///
/// El de por defecto va centrado, donde iría un estado vacío; [inline], a la
/// izquierda, donde iría una frase.
class GiftsPending extends ConsumerWidget {
  /// El centrado.
  const GiftsPending({super.key}) : inline = false;

  /// El de una frase.
  const GiftsPending.inline({super.key}) : inline = true;

  /// Si va en el sitio de una frase.
  final bool inline;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notice = ref.watch(giftsNoticeProvider);
    final t = RegalosTokens.of(context);
    final Widget content = switch (notice) {
      // La frase guarda su línea; el hueco centrado lo mide quien lo pone.
      GiftsNotice.ready || GiftsNotice.holding =>
        inline
            ? ExcludeSemantics(child: Text('\u00A0', style: t.styles.body))
            : const SizedBox.shrink(),
      GiftsNotice.updating => _Updating(inline: inline),
      GiftsNotice.unavailable =>
        inline ? const GiftsUnavailableNote() : const _Unavailable(),
    };
    final faded = AnimatedSwitcher(
      duration: RegalosMotion.fade,
      layoutBuilder: (current, previous) => Stack(
        alignment: inline ? AlignmentDirectional.centerStart : Alignment.center,
        children: [...previous, ?current],
      ),
      child: KeyedSubtree(key: ValueKey<GiftsNotice>(notice), child: content),
    );
    if (inline) return faded;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
          child: faded,
        ),
      ),
    );
  }
}

/// El indicador de «trabajando», como en el resto de la app: sin él con
/// «Reducir movimiento» (la frase ya lo dice).
class _Spinner extends StatelessWidget {
  const _Spinner(this.size);

  final double size;

  @override
  Widget build(BuildContext context) {
    final t = RegalosTokens.of(context);
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: size,
        child: CircularProgressIndicator(
          strokeWidth: 2,
          color: t.ink,
          backgroundColor: t.track,
        ),
      ),
    );
  }
}

class _Updating extends StatelessWidget {
  const _Updating({required this.inline});

  final bool inline;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final reduce = RegalosMotion.of(context).reduce;
    final text = Semantics(
      container: true,
      liveRegion: true,
      child: Text(
        l10n.giftsUpdatingList,
        textAlign: inline ? TextAlign.start : TextAlign.center,
        style: t.styles.body.copyWith(color: t.textSecondary),
      ),
    );
    if (inline) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!reduce) ...[const _Spinner(16), const SizedBox(width: 10)],
          Flexible(child: text),
        ],
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!reduce) ...[const _Spinner(24), const SizedBox(height: 14)],
        text,
      ],
    );
  }
}

/// No se han podido leer: que no se han borrado y qué hacer.
class _Unavailable extends StatelessWidget {
  const _Unavailable();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ExcludeSemantics(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: t.soft,
              borderRadius: RegalosShape.card,
            ),
            child: SizedBox.square(
              dimension: 64,
              child: Center(
                child: StrokeIcon(
                  SettingsIcons.cloudOff,
                  size: 30,
                  color: t.ink,
                  strokeWidth: 1.7,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 16),
        MergeSemantics(
          child: Semantics(
            liveRegion: true,
            child: Column(
              children: [
                Text(
                  l10n.giftsUnavailableTitle,
                  textAlign: TextAlign.center,
                  style: t.styles.rowTitle.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  l10n.giftsUnavailableBody,
                  textAlign: TextAlign.center,
                  style: t.styles.body.copyWith(color: t.textSecondary),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 20),
        const _Retry(),
      ],
    );
  }
}

/// La nota de «no se puede leer» que encabeza una pantalla cuyas filas siguen
/// a la vista. En cualquier otro caso no ocupa nada.
class GiftsUnavailableNote extends ConsumerWidget {
  /// Crea la nota.
  const GiftsUnavailableNote({super.key, this.padding = EdgeInsets.zero});

  /// El margen de la nota cuando se ve.
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(giftsNoticeProvider) != GiftsNotice.unavailable) {
      return const SizedBox.shrink();
    }
    final l10n = AppLocalizations.of(context);
    return Padding(
      padding: padding,
      child: Semantics(
        container: true,
        liveRegion: true,
        // A todo lo ancho, como las tarjetas de su columna.
        child: SizedBox(
          width: double.infinity,
          child: SoftNote(
            icon: SettingsIcons.cloudOff,
            text: '${l10n.giftsUnavailableTitle}. ${l10n.giftsUnavailableBody}',
            action: const _Retry(),
          ),
        ),
      ),
    );
  }
}

/// «Reintentar»: vuelve a leer lo del móvil y sincroniza.
class _Retry extends ConsumerStatefulWidget {
  const _Retry();

  @override
  ConsumerState<_Retry> createState() => _RetryState();
}

class _RetryState extends ConsumerState<_Retry> {
  bool _busy = false;

  Future<void> _run() async {
    setState(() => _busy = true);
    final sync = ref.read(syncControllerProvider.notifier);
    if (ref.read(familyControllerProvider).hasError) {
      ref.invalidate(familyControllerProvider);
    }
    ref
      ..invalidate(localRegistryReadProvider)
      ..invalidate(personViewProvider)
      ..invalidate(authorizedProjectionProvider);
    try {
      await sync.syncNow();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    return OutlinedButton(
      key: const ValueKey<String>('gifts-retry'),
      onPressed: _busy ? null : _run,
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(48, 48),
        foregroundColor: t.text,
        side: BorderSide(color: t.controlBorder),
        shape: const RoundedRectangleBorder(borderRadius: RegalosShape.button),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_busy && !RegalosMotion.of(context).reduce) ...[
            const _Spinner(16),
            const SizedBox(width: 10),
          ],
          Flexible(child: Text(l10n.healthRetry)),
        ],
      ),
    );
  }
}

/// En las pantallas cuyas filas dicen «Actualizando…» en el sitio de la cifra,
/// el único aviso para el lector de pantalla (si no, habría uno por fila o
/// ninguno). No pinta nada ni mueve nada.
class GiftsAnnouncer extends ConsumerWidget {
  /// Envuelve [child].
  const GiftsAnnouncer({super.key, required this.child, this.enabled = true});

  /// La pantalla.
  final Widget child;

  /// Si le falta algo que anunciar.
  final bool enabled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final say =
        enabled && ref.watch(giftsNoticeProvider) == GiftsNotice.updating;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        child,
        if (say)
          Positioned(
            left: 0,
            top: 0,
            child: Semantics(
              container: true,
              liveRegion: true,
              label: AppLocalizations.of(context).giftsUpdatingList,
              child: const SizedBox.square(dimension: 1),
            ),
          ),
      ],
    );
  }
}
