import 'package:clock/clock.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/sync/access_policy.dart';
import '../../../core/sync/model.dart' show Collections, FamilyView;
import '../../../core/sync/person_view.dart';
import '../../../core/sync/protected_doc.dart'
    show AuthorizedProjection, SecretBlock;
import '../../../core/sync/wish_plan.dart';
import '../../sync/application/sync_controller.dart'
    show localRegistryReadProvider;
import '../data/family_store.dart';
import 'family_controller.dart';

/// Lo que ve una identidad en una familia RG 4 (ADR 0011): la `PersonView` y
/// quién la pidió. Todo lo que se pinta (listas, archivados, búsqueda,
/// duplicados, Reparto, presupuesto, contadores, avisos y planes) sale de esta
/// misma vista; ningún camino pinta el documento íntegro.
class PersonViewSnapshot {
  PersonViewSnapshot(this.view, this.viewer, this.policies);

  final int _currentYear = clock.now().year;

  /// La vista de la identidad.
  final PersonView view;

  /// A quién corresponde: lista, móvil, persona de «Yo» y su historial. Si
  /// cambia, la vista anterior no sirve ni un fotograma.
  final String viewer;

  /// Las políticas publicadas (solo quién tiene la protección activada, nunca
  /// contenido): las lee la capa de pantalla para marcar regalos protegidos.
  final Map<String, PolicyState> policies;

  /// Si lo que se ve es lo mismo: misma identidad y mismos contenidos
  /// observables. Los relojes y los registros ocultos no cuentan.
  bool sameAs(PersonViewSnapshot other) =>
      viewer == other.viewer &&
      view.sameVisibleContents(
        other.view,
        currentYear: _currentYear,
        otherCurrentYear: other._currentYear,
      ) &&
      _samePolicies(other.policies);

  bool _samePolicies(Map<String, PolicyState> other) =>
      policies.length == other.length &&
      policies.entries.every((e) {
        final o = other[e.key];
        return o != null &&
            o.hideOwnGifts == e.value.hideOwnGifts &&
            o.rev == e.value.rev;
      });

  /// Las personas propias de esta identidad cuyo bloque «Sorpresas» sale fijo.
  /// Solo ids: sin números, ni fechas, ni regalos.
  Set<String> get lockedPeople => !view.hasApprovedIdentity && view.canWrite
      ? const <String>{}
      : {
          for (final person in view.doc.recordsIn(Collections.recipients))
            if (!person.isDeleted && view.ownPeople.contains(person.id))
              person.id,
        };

  /// La proyección con la forma de siempre para las pantallas. Sus regalos
  /// secretos son las sorpresas de otras personas y los planes visibles; el
  /// bloque de lo propio no abre nada.
  AuthorizedProjection toProjection({required Set<String> extraLocked}) {
    final year = clock.now().year;
    final parts = view.viewDocument(currentYear: year);
    return _PersonViewProjection(
      view,
      year,
      doc: parts.doc,
      secretGiftIds: {
        ...view.doc.collections[Collections.surprises]!.keys,
        ...parts.planGiftIds,
      },
      lockedBlocks: [
        for (final id in {...lockedPeople, ...extraLocked}.toList()..sort())
          SecretBlock(id),
      ],
      policies: policies,
      plansByWish: view.plansByWish,
      planGiftIds: parts.planGiftIds,
    );
  }
}

/// Lo que sabe [personViewProvider]: la vista RG 4 o, antes del corte (y en la
/// web), ninguna. Un valor siempre no nulo distingue «ya se sabe que es el
/// formato anterior» de «todavía no se ha leído».
class PersonViewRead {
  const PersonViewRead(this.snapshot);

  /// Antes del corte.
  static const PersonViewRead legacy = PersonViewRead(null);

  /// La vista de esta identidad, o `null` antes del corte.
  final PersonViewSnapshot? snapshot;

  /// Si lo que se ve es lo mismo.
  bool sameAs(PersonViewRead other) {
    final a = snapshot;
    final b = other.snapshot;
    if (a == null || b == null) return a == b;
    return a.sameAs(b);
  }
}

class _PersonViewProjection extends AuthorizedProjection {
  _PersonViewProjection(
    this._personView,
    this._currentYear, {
    required super.doc,
    required super.secretGiftIds,
    required super.lockedBlocks,
    required super.policies,
    required super.plansByWish,
    required super.planGiftIds,
  }) : super(openedScopes: const {});

  final PersonView _personView;
  final int _currentYear;

  late final FamilyView _typedView = _personView.toFamilyView(
    currentYear: _currentYear,
  );

  @override
  FamilyView get view => _typedView;

  @override
  List<WishPlanRow> wishPlanRowsFor(String recipientId) =>
      _personView.wishPlanRows(recipientId);
}

/// La vista de la identidad de este móvil en una familia RG 4, o `null` en el
/// formato anterior (y en la web, que tiene la suya). Solo avisa cuando cambia
/// algo que se ve: un cambio ajeno que no toca lo visible no emite nada.
final personViewProvider =
    AsyncNotifierProvider<PersonViewNotifier, PersonViewRead>(
      PersonViewNotifier.new,
    );

class PersonViewNotifier extends AsyncNotifier<PersonViewRead> {
  _ResumeObserver? _observer;

  @override
  Future<PersonViewRead> build() async {
    // Se vuelve a calcular cuando cambia la familia, su identidad, los
    // regalos a la espera de borrarse o la lectura del registro (vuelta de
    // sincronización, cambio de persona, baja de un móvil).
    ref.watch(
      familyControllerProvider.select(
        (state) => (
          state.value?.doc,
          state.value?.identity,
          state.value?.hiddenGiftIds,
          state.value?.authorizationRevision,
        ),
      ),
    );
    final buildRef = ref;
    final registry = buildRef.watch(localRegistryReadProvider.future);
    _watchResume();
    // Let recovery finish before projecting the registry. Watching the future
    // keeps its completion from restarting this build while it is still loading.
    try {
      await registry;
    } on Object {
      // The projection handles incomplete or ambiguous identity evidence.
    }
    if (!buildRef.mounted) return PersonViewRead.legacy;
    return readPersonViewNow(buildRef);
  }

  /// Al volver de segundo plano se vuelve a pedir la vista: nada de lo que
  /// había antes de salir se da por bueno hasta comprobarlo.
  void _watchResume() {
    if (_observer != null) return;
    final binding = WidgetsBinding.instance;
    final observer = _ResumeObserver(() {
      if (ref.mounted) ref.invalidateSelf();
    });
    _observer = observer;
    binding.addObserver(observer);
    ref.onDispose(() {
      binding.removeObserver(observer);
      _observer = null;
    });
  }

  /// Una recarga con la vista anterior a la vista no avisa de nada y, al
  /// llegar la nueva, solo avisa si lo que se ve es distinto.
  @override
  bool updateShouldNotify(
    AsyncValue<PersonViewRead> previous,
    AsyncValue<PersonViewRead> next,
  ) {
    if (next.isLoading && next.hasValue && !next.hasError) return false;
    if (next is AsyncData<PersonViewRead> && previous.hasValue) {
      return !previous.requireValue.sameAs(next.requireValue);
    }
    return true;
  }
}

/// Calcula ahora la vista de la identidad de este móvil (sin suscribirse a
/// nada): la usan [personViewProvider] y quien necesita el valor actual, no el
/// último que se emitió.
Future<PersonViewRead> readPersonViewNow(Ref ref) async {
  final family = ref.read(familyControllerProvider).value;
  final identity = family?.identity;
  if (family == null || identity == null) return PersonViewRead.legacy;
  if (!ref.read(familyStoreProvider).supportsSecretScopes) {
    return PersonViewRead.legacy;
  }
  final view = await ref
      .read(familyControllerProvider.notifier)
      .currentPersonView();
  if (view == null) return PersonViewRead.legacy;
  return PersonViewRead(
    PersonViewSnapshot(view, viewerKeyOf(identity), family.commonPolicies),
  );
}

/// Clave de quién mira: lista, móvil, persona de «Yo», si está emparejado y
/// las personas de las que dejó de ser.
String viewerKeyOf(FamilyIdentity identity) => [
  identity.listId,
  identity.node,
  identity.selfRecipientId ?? '',
  identity.paired ? '1' : '0',
  identity.inheritedSharedList ? '1' : '0',
  ([...identity.formerSelf]..sort()).join(','),
].join('|');

class _ResumeObserver with WidgetsBindingObserver {
  _ResumeObserver(this.onResume);
  final VoidCallback onResume;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) onResume();
  }
}
