/// De qué grupo se trata, dicho en grande en cada paso que da acceso
/// (ADR 0012): invitar, comparar el código, el QR y conectar la web. Invitar al
/// grupo equivocado es el error más grave que se puede cometer aquí.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/regalos_shape.dart';
import '../../../core/theme/regalos_tokens.dart';
import '../../../core/widgets/person_avatar.dart';
import '../../../l10n/app_localizations.dart';
import '../../family/application/family_providers.dart' show recipientsProvider;
import '../application/groups_view_provider.dart';
import 'group_flows.dart' show namedGroups, runGroupChoice, watchGroups;
import 'group_selector.dart' show showGroupSelector;

/// El nombre del grupo abierto cuando hay varios. Con uno solo, `null`: no hay
/// nada con lo que confundirlo y no se nombra.
String? watchSharedGroupName(BuildContext context, WidgetRef ref) {
  if (!ref.watch(hasSeveralGroupsProvider)) return null;
  final data = watchGroups(context, ref);
  return data == null || !data.hasSeveral ? null : data.open.name;
}

/// La placa del grupo abierto: qué va a pasar ([verb]), su nombre en grande,
/// quién hay dentro y cuántos móviles tienen ya acceso. Con un solo grupo no
/// ocupa nada.
class GroupPlate extends ConsumerWidget {
  /// Crea la placa.
  const GroupPlate({
    super.key,
    required this.verb,
    this.change = false,
    this.details = true,
    this.padding = const EdgeInsets.only(bottom: 16),
  });

  /// La frase sobre el nombre («Vas a dar acceso a»).
  final String verb;

  /// Si ofrece elegir otro grupo («No es este grupo»). Donde ya se está dando
  /// acceso no: se cancela y se empieza de nuevo.
  final bool change;

  /// Si dice quién hay dentro y cuántos móviles.
  final bool details;

  /// El aire alrededor, solo cuando la placa sale.
  final EdgeInsets padding;

  /// Cuántas personas se dibujan.
  static const int _maxAvatars = 4;

  Future<void> _change(BuildContext context, WidgetRef ref) async {
    final raw = ref.read(groupsViewProvider);
    if (raw == null) return;
    final data = namedGroups(AppLocalizations.of(context), raw);
    final choice = await showGroupSelector(context, data);
    if (choice != null && context.mounted) {
      await runGroupChoice(context, ref, choice);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final name = watchSharedGroupName(context, ref);
    if (name == null) return const SizedBox(width: double.infinity);
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final people = [
      for (final r in ref.watch(recipientsProvider))
        if (!r.archived) r,
    ];
    final open = watchGroups(context, ref)?.open;
    final phones = open?.otherPhones;
    // Los navegadores se cuentan aparte: no son otro móvil.
    final browsers = (open?.otherDevices ?? 0) - (phones ?? 0);
    final small = t.styles.meta.copyWith(color: t.textOnSoft);
    return Padding(
      padding: padding,
      child: Container(
        width: double.infinity,
        padding: EdgeInsets.fromLTRB(16, 14, 16, change ? 4 : 14),
        decoration: BoxDecoration(
          color: t.soft,
          borderRadius: RegalosShape.card,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            MergeSemantics(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(verb, style: small),
                  const SizedBox(height: 2),
                  Text(
                    name,
                    style: t.styles.screenTitle.copyWith(color: t.ink),
                  ),
                  if (details) ...[
                    const SizedBox(height: 8),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        if (people.isNotEmpty) ...[
                          ExcludeSemantics(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              spacing: 4,
                              children: [
                                // Con un borde de fondo: un avatar del mismo
                                // tono que la placa no se confunde con ella.
                                for (final r in people.take(_maxAvatars))
                                  DecoratedBox(
                                    decoration: BoxDecoration(
                                      color: t.surface,
                                      borderRadius: BorderRadius.circular(
                                        PersonAvatar.radiusFor(24) + 1,
                                      ),
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.all(1),
                                      child: PersonAvatar(
                                        name: r.name,
                                        colorIndex: r.colorIndex,
                                        size: 24,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                        ],
                        Expanded(
                          child: Text(
                            people.isEmpty
                                ? l10n.groupsAccessNobody
                                : [for (final r in people) r.name].join(', '),
                            style: small,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                    if (phones != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        browsers > 0
                            ? l10n.groupsAccessWithBrowsers(
                                phones + 1,
                                browsers,
                              )
                            : l10n.groupsAccessPhones(phones + 1),
                        style: small,
                      ),
                    ],
                  ],
                ],
              ),
            ),
            if (change)
              TextButton(
                style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  minimumSize: const Size(44, 44),
                  alignment: AlignmentDirectional.centerStart,
                  foregroundColor: t.ink,
                  textStyle: t.styles.metaStrong.copyWith(
                    decoration: TextDecoration.underline,
                  ),
                ),
                onPressed: () => unawaited(_change(context, ref)),
                child: Text(l10n.groupsNotThisGroup),
              ),
          ],
        ),
      ),
    );
  }
}
