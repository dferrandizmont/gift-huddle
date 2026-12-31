/// Migración de la caja y cola antigua del navegador hacia RG 4 (ADR 0011).
///
/// Cubre dos responsabilidades separadas:
/// 1. Subida coordinada de IndexedDB (v1 -> v2) y marcado duradero de la caja
///    bajo Web Lock exclusivo con dos pestañas: la pestaña antigua guarda y
///    libera voluntariamente antes de que la nueva pida `indexedDB.open` a v2.
/// 2. Reconciliación única de entradas heredadas de la cola y del buzón web
///    (`s`, `ps`, `x`, buzones sin respuesta, entradas apartadas, borrados con
///    «Deshacer», públicas y privadas con `inboxPerson`), revalidando autoría y
///    retirando cada entrada solo tras verificar un común RG 4 confirmado.
library;

import '../../../core/sync/access_policy.dart';
import '../../../core/sync/device_keys.dart' show kSyncIdPattern;
import '../../../core/sync/device_registry.dart';
import '../../../core/sync/family_doc.dart';
import '../../../core/sync/legacy_contribution.dart';
import '../../../core/sync/model.dart';
import '../../../core/sync/person_view.dart';
import '../../../core/sync/protected_envelope.dart';
import '../../../core/sync/wish.dart';
import '../../../core/sync/wish_boundary.dart';
import '../data/vault_store.dart';
import 'pending_queue.dart';
import 'vault_service.dart';
import 'web_secrets.dart';
import 'web_session_platform.dart';

/// Marcas autenticadas (`s`, `ps`, `x`) observadas en slots de móviles propios
/// para este dispositivo web, persistidas para reconciliar el buzón una vez al
/// cruzar al común RG 4 aunque los slots heredados ya no estén en el Worker.
const String kWebInboxOutcomesField = 'webInboxOutcomes';

/// Marca duradera de que el historial de buzones heredados ya se reconcilió
/// contra RG 4.
const String kWebLegacyReconciledField = 'legacyInboxReconciled';

/// Resultado de intentar coordinar la subida de IndexedDB v1 -> v2 y la
/// migración de la caja bajo Web Lock exclusivo.
enum WebVaultUpgradeStatus {
  /// Otra pestaña mantiene el Web Lock: no se pide subir la versión de
  /// IndexedDB ni se fuerza el relevo.
  waitingForOtherTab,

  /// La caja y el almacén ya estaban en v2 o acaban de migrarse atómicamente.
  ready,
}

/// Resultado de [WebVaultUpgradeCoordinator.upgradeWhenExclusive].
final class WebVaultUpgradeResult {
  const WebVaultUpgradeResult({
    required this.status,
    this.lease,
    this.migrated = false,
  });

  final WebVaultUpgradeStatus status;

  /// Concesión exclusiva del Web Lock cuando [status] es
  /// [WebVaultUpgradeStatus.ready].
  final SessionLease? lease;

  /// `true` si esta llamada ejecutó la transacción de migración de v1 -> v2.
  final bool migrated;
}

/// Coordina la subida segura de la caja del navegador con dos pestañas
/// (ADR 0011):
/// - La pestaña antigua guarda borrador/cola de forma duradera, cierra su
///   identificador de IndexedDB y libera el Web Lock voluntariamente.
/// - La pestaña nueva espera sin forzar relevos, sin temporizadores y sin usar
///   `blocked` como confirmación de guardado. Solo tras adquirir el Web Lock
///   abre IndexedDB en [kCurrentVaultDbVersion], desbloquea la caja (si toca)
///   leyendo el último estado duradero y ejecuta la migración en una sola
///   transacción atómica.
class WebVaultUpgradeCoordinator {
  WebVaultUpgradeCoordinator({
    required this.platform,
    required this.vault,
    required this.queue,
    required this.openUpgradedStore,
  });

  final SessionPlatform platform;
  final VaultService vault;
  final PendingQueue queue;
  final Future<VaultStore> Function() openUpgradedStore;

  /// Ruta voluntaria de la pestaña antigua antes de ceder el Web Lock:
  /// ejecuta [savePendingWork] (p. ej. guardar un editor abierto en la cola),
  /// espera a que las operaciones pendientes de [vault] terminen, cierra el
  /// almacén v1 y libera [lease].
  static Future<void> saveAndReleaseLegacyTab({
    required VaultService vault,
    required SessionLease lease,
    Future<void> Function()? savePendingWork,
  }) async {
    if (savePendingWork != null) {
      await savePendingWork();
    }
    await vault.serial(() async {});
    vault.lock();
    vault.store.close();
    await lease.release();
  }

  /// Intenta adquirir el Web Lock exclusivo sin forzar relevo. Si otra pestaña
  /// lo retiene, devuelve [WebVaultUpgradeStatus.waitingForOtherTab] sin tocar
  /// IndexedDB ni disparar `versionchange`.
  ///
  /// Cuando logra el bloqueo exclusivo:
  /// 1. Si el almacén sigue por debajo de [kCurrentVaultDbVersion], cierra el
  ///    handle actual y abre [openUpgradedStore].
  /// 2. Si la caja está cerrada y se aporta [pin], la desbloquea leyendo el
  ///    último estado duradero (incluido lo que acaba de guardar la pestaña
  ///    antigua y cualquier cambio de PIN pendiente).
  /// 3. Si la caja está abierta y aún no lleva [kWebVaultSchemaV2], sella la
  ///    migración de cola + marca de esquema en una sola transacción atómica.
  Future<WebVaultUpgradeResult> upgradeWhenExclusive({
    String? pin,
    bool releaseLeaseOnError = true,
  }) async {
    final lease = await platform.acquire();
    if (lease == null) {
      return const WebVaultUpgradeResult(
        status: WebVaultUpgradeStatus.waitingForOtherTab,
      );
    }
    try {
      if (vault.store.schemaVersion < kCurrentVaultDbVersion) {
        await vault.upgradeStore(openUpgradedStore);
      }
      if (vault.status != VaultStatus.open && pin != null) {
        await vault.unlock(pin);
      }
      final migrated = await markOpenVault(vault, queue);
      return WebVaultUpgradeResult(
        status: WebVaultUpgradeStatus.ready,
        lease: lease,
        migrated: migrated,
      );
    } catch (_) {
      if (releaseLeaseOnError) {
        await lease.release();
      }
      rethrow;
    }
  }

  /// Called with the session lock held, after the last durable box was opened.
  static Future<bool> markOpenVault(
    VaultService vault,
    PendingQueue queue,
  ) async {
    if (vault.status != VaultStatus.open || vault.isMigratedVault) return false;
    await queue.rewriteAtomic(
      plan: (entries, data) => (
        entries: _preserveLegacyClassification(entries),
        acknowledgements: const {},
        data: {...data, kWebVaultSchemaField: kWebVaultSchemaV2},
      ),
    );
    return true;
  }

  /// Al migrar la estructura de la caja a v2 (antes incluso de cruzar a RG 4),
  /// conserva íntegras todas las entradas y asegura que ninguna entrada
  /// privada sin destinatario pueda perder su clasificación y salir como regalo
  /// público.
  static Map<String, PendingEntry?> _preserveLegacyClassification(
    List<PendingEntry> entries,
  ) {
    final updates = <String, PendingEntry?>{};
    for (final entry in entries) {
      if (!entry.commonV4 &&
          !entry.setAside &&
          entry.kind == PendingKind.privateScope &&
          (entry.inboxPerson == null || entry.inboxPerson!.isEmpty)) {
        updates[entry.id] = entry.copyWith(setAside: true);
      }
    }
    return updates;
  }
}

/// Un buzón sellado por la web en el formato heredado (`kWebInboxField`).
final class WebInboxRecord {
  const WebInboxRecord({
    required this.epoch,
    required this.revision,
    required this.ids,
    this.kid,
    this.sha256,
  });

  final int epoch;
  final int revision;
  final Set<String> ids;

  /// `kid` con el que se selló el buzón (si se conoce, para el inventario de
  /// migración previo al corte).
  final String? kid;

  /// Resumen SHA-256 base64url del sobre del buzón (si se conoce).
  final String? sha256;

  SlotVersion get version => SlotVersion(epoch, revision);

  Map<String, Object?> toJson() => {
    'e': epoch,
    'r': revision,
    'ids': (ids.toList()..sort()),
    'kid': ?kid,
    'sha256': ?sha256,
  };
}

/// Parsea `kWebInboxField` (compatible con 1.0.6–1.0.10 y con los metadatos
/// opcionales `kid`/`sha256`).
Map<String, List<WebInboxRecord>> parseWebInboxHistory(Object? raw) => {
  if (raw is Map)
    for (final e in raw.entries)
      if (e.key is String && e.value is List)
        e.key as String: [
          for (final item in e.value as List)
            if (item is Map &&
                item['e'] is int &&
                item['r'] is int &&
                item['ids'] is List)
              WebInboxRecord(
                epoch: item['e'] as int,
                revision: item['r'] as int,
                ids: {...(item['ids'] as List).whereType<String>()},
                kid: item['kid'] is String ? item['kid'] as String : null,
                sha256: item['sha256'] is String
                    ? item['sha256'] as String
                    : null,
              ),
        ],
};

/// Serializa el historial de buzones para guardarlo en la caja cifrada.
Map<String, Object?> encodeWebInboxHistory(
  Map<String, List<WebInboxRecord>> history,
) => {
  for (final e in history.entries)
    if (e.value.isNotEmpty)
      e.key: [for (final h in e.value) h.toJson()],
};

/// Resultado autenticado observado en el slot de un móvil propio de la persona
/// de esta web (`s[web]`, `ps[web]`, `x[web]`).
final class WebInboxOutcome {
  const WebInboxOutcome({
    required this.phoneDeviceId,
    required this.seen,
    this.planSeen,
    this.rejected,
    this.wishPlansCapable = false,
  });

  final String phoneDeviceId;
  final SlotVersion seen;
  final SlotVersion? planSeen;
  final SlotVersion? rejected;
  final bool wishPlansCapable;

  Map<String, Object?> toJson() => {
    'phone': phoneDeviceId,
    's': [seen.epoch, seen.revision],
    'ps': ?(planSeen == null ? null : [planSeen!.epoch, planSeen!.revision]),
    if (rejected != null) 'x': [rejected!.epoch, rejected!.revision],
    if (wishPlansCapable) 'wp': true,
  };

  static WebInboxOutcome? fromJson(Object? raw) {
    if (raw is! Map || raw['phone'] is! String) return null;
    final seen = _parseSlotVersion(raw['s']);
    if (seen == null) return null;
    return WebInboxOutcome(
      phoneDeviceId: raw['phone'] as String,
      seen: seen,
      planSeen: _parseSlotVersion(raw['ps']),
      rejected: _parseSlotVersion(raw['x']),
      wishPlansCapable: raw['wp'] == true,
    );
  }

  static SlotVersion? _parseSlotVersion(Object? raw) {
    if (raw is! List || raw.length != 2) return null;
    final epoch = raw[0];
    final revision = raw[1];
    if (epoch is! int || revision is! int || epoch < 1 || revision < 0) {
      return null;
    }
    return SlotVersion(epoch, revision);
  }
}

/// Parsea `kWebInboxOutcomesField` guardado en la caja cifrada.
Map<String, List<WebInboxOutcome>> parseWebInboxOutcomes(Object? raw) => {
  if (raw is Map)
    for (final e in raw.entries)
      if (e.key is String && e.value is List)
        e.key as String: [
          for (final item in e.value as List) ?WebInboxOutcome.fromJson(item),
        ],
};

/// Serializa `kWebInboxOutcomesField` para la caja cifrada.
Map<String, Object?> encodeWebInboxOutcomes(
  Map<String, List<WebInboxOutcome>> outcomes,
) => {
  for (final e in outcomes.entries)
    if (e.value.isNotEmpty)
      e.key: [for (final o in e.value) o.toJson()],
};

/// Extrae las marcas autenticadas (`s`, `ps`, `x`) de los slots de móviles
/// propios abiertos en [secrets] para [webDeviceId] y las combina con las ya
/// guardadas en [existing].
Map<String, List<WebInboxOutcome>> mergeInboxOutcomesFromSecrets({
  required Map<String, List<WebInboxOutcome>> existing,
  required WebSecrets secrets,
  required String webDeviceId,
}) {
  final byPerson = <String, Map<String, WebInboxOutcome>>{
    for (final e in existing.entries)
      e.key: {for (final o in e.value) o.phoneDeviceId: o},
  };
  for (final opened in secrets.opened.entries) {
    final person = opened.key;
    for (final part in opened.value.parts.entries) {
      final writer = part.key;
      if (writer == webDeviceId || !secrets.ownPhone(writer)) continue;
      final seen = part.value.seen[webDeviceId];
      if (seen == null) continue;
      final next = WebInboxOutcome(
        phoneDeviceId: writer,
        seen: seen,
        planSeen: part.value.planInboxSeen[webDeviceId],
        rejected: part.value.rejectedInboxes[webDeviceId],
        wishPlansCapable: part.value.wishPlans >= kWishPlanCapability,
      );
      final map = byPerson[person] ??= <String, WebInboxOutcome>{};
      final prev = map[writer];
      if (prev == null || _newerOrEqual(next.seen, prev.seen)) {
        map[writer] = next;
      }
    }
  }
  return {
    for (final e in byPerson.entries)
      if (e.value.isNotEmpty) e.key: e.value.values.toList(),
  };
}

bool _newerOrEqual(SlotVersion a, SlotVersion b) =>
    a.epoch > b.epoch || (a.epoch == b.epoch && a.revision >= b.revision);

/// Resultado puro de reconciliar las entradas heredadas de la cola web contra
/// un común RG 4 confirmado y autenticado.
final class LegacyWebQueueReconciliation {
  const LegacyWebQueueReconciliation({
    required this.entryUpdates,
    required this.acknowledgements,
    required this.discardedCount,
    required this.deliveredCount,
    required this.convertedCount,
    required this.setAsideCount,
    required this.clearLegacyInboxHistory,
  });

  /// Mapa de cambios por id de entrada: un [PendingEntry] sustituye la entrada
  /// en la cola; `null` la retira junto con su acuse en [acknowledgements].
  final Map<String, PendingEntry?> entryUpdates;

  /// Acuses duraderos para cada entrada retirada en [entryUpdates].
  final Map<String, Object> acknowledgements;

  /// Entradas apartadas tras verificar un rechazo del móvil (`x[web]`).
  final int discardedCount;

  /// Entradas retiradas al comprobar su cobertura en el común RG 4 confirmado.
  final int deliveredCount;

  /// Entradas heredadas convertidas a deltas RG 4 (`commonV4: true`).
  final int convertedCount;

  /// Entradas conservadas cifradas y apartadas (nunca descartadas ni
  /// publicadas como regalos públicos).
  final int setAsideCount;

  /// `true` cuando ya no quedan entradas heredadas sin reconciliar contra el
  /// historial de buzones.
  final bool clearLegacyInboxHistory;

  bool get hasChanges =>
      entryUpdates.isNotEmpty ||
      acknowledgements.isNotEmpty ||
      clearLegacyInboxHistory;
}

/// A field-only edit keeps the recipient from the original gift. Supply its
/// stamped field when the current record matches the queued recipient.
FamilyDoc rg4DeltaOn(PendingEntry entry, FamilyDoc base) {
  final delta = _bindSurpriseRecipients(entry, base);
  final collections = {
    for (final c in delta.collections.entries) c.key: {...c.value},
  };
  for (final MapEntry(key: id, value: move) in entry.moves.entries) {
    final from = move.sourceIn(delta);
    if (from == null) continue;
    for (final target in [Collections.gifts, Collections.surprises]) {
      final gift = delta.record(target, id);
      if (gift == null ||
          gift.isDeleted ||
          gift['recipientId'] != move.toPerson) {
        continue;
      }
      final links = giftRelocationDelta(
        listId: delta.listId,
        from: from,
        to: (target, id),
        gift: gift,
      ).collections[Collections.giftRelocations]!;
      (collections[Collections.giftRelocations] ??= {}).addAll(links);
      collections[from.$1]?.remove(from.$2);
    }
  }
  // The pending entry keeps the original recipient and stamp. The witness
  // uses the physical ID after rebasing and can be rebuilt after a restart.
  var witnessedDeletion = false;
  for (final collection in [Collections.gifts, Collections.surprises]) {
    for (final record
        in collections[collection]?.values ?? const <SyncRecord>[]) {
      final people = entry.giftPeople[record.id];
      final stamp = record.field(kDeletedField)?.stamp;
      if (!record.isDeleted || stamp == null || people?.length != 1) continue;
      final person = people!.single;
      final witness = giftDeletionWitness(
        (collection, record.id),
        stamp,
        person: delta.record(Collections.recipients, person)?.isDeleted == true
            ? person
            : null,
      );
      (collections[Collections.giftRelocations] ??= {})[witness.id] = witness;
      witnessedDeletion = true;
    }
  }
  if (entry.moves.isEmpty && !witnessedDeletion) return delta;
  collections.removeWhere((_, records) => records.isEmpty);
  return FamilyDoc(listId: delta.listId, collections: collections);
}

FamilyDoc _bindSurpriseRecipients(PendingEntry entry, FamilyDoc base) {
  final surprises = entry.delta.collections[Collections.surprises];
  if (surprises == null) return entry.delta;
  final bound = Map<String, SyncRecord>.of(surprises);
  var changed = false;
  for (final record in surprises.values) {
    if (record.isDeleted || record.fields.containsKey('recipientId')) continue;
    final recipient = base
        .record(Collections.surprises, record.id)
        ?.fields['recipientId'];
    final expected =
        entry.giftPeople[record.id]?.toSet() ?? {?entry.legacyInboxPerson};
    if (recipient?.value is String &&
        expected.length == 1 &&
        expected.contains(recipient!.value)) {
      bound[record.id] = SyncRecord(
        id: record.id,
        fields: {...record.fields, 'recipientId': recipient},
      );
      changed = true;
    }
  }
  return changed
      ? FamilyDoc(
          listId: entry.delta.listId,
          collections: {
            ...entry.delta.collections,
            Collections.surprises: bound,
          },
        )
      : entry.delta;
}

/// Comprueba si un común RG 4 confirmado ya cubre exactamente el delta de
/// [entry]. Una entrada apartada o con ventana de «Deshacer» abierta jamás se
/// considera cubierta.
bool isEntryCoveredByConfirmedRg4(
  PendingEntry entry,
  FamilyDoc confirmedRg4, {
  Set<(String, String)> confirmedGiftTombstones = const {},
}) {
  if (entry.setAside || entry.publishAfter != null) return false;
  if (entry.delta.collections.values.every((m) => m.isEmpty)) return false;
  final delta = rg4DeltaOn(entry, confirmedRg4);
  if (delta.collections.containsKey(Collections.giftRelocations)) {
    return confirmedRg4.covers(delta);
  }
  // A gift tombstone may be the source half of a move.
  for (final collection in [Collections.gifts, Collections.surprises]) {
    for (final record in delta.recordsIn(collection)) {
      final saved = confirmedRg4.record(collection, record.id);
      if (record.isDeleted || saved == null || !saved.isDeleted) continue;
      final deleted = saved.field(kDeletedField)!.stamp;
      if (!entry.newGifts.contains(record.id) ||
          !confirmedGiftTombstones.contains((collection, record.id)) ||
          (confirmedRg4.relocatedGiftAt(record.id) == null &&
              record.fields.values.any((field) => field.stamp >= deleted))) {
        return false;
      }
    }
  }
  if (confirmedRg4.covers(delta)) return true;
  if (confirmedRg4.listId != delta.listId) return false;
  return delta.collections.entries.every(
    (collection) => collection.value.values.every((record) {
      final current = confirmedRg4.record(collection.key, record.id);
      if (current == null) return false;
      final deletion = current.fields[kDeletedField];
      return (current.isDeleted &&
              !current.hasTombstoneContent &&
              deletion != null &&
              record.fields.values.every(
                (field) => deletion.stamp.compareTo(field.stamp) >= 0,
              )) ||
          confirmedRg4.covers(
            FamilyDoc(
              listId: entry.delta.listId,
              collections: {
                collection.key: {record.id: record},
              },
            ),
          );
    }),
  );
}

/// Finds queued deletions whose stamp and complete effect are on the server.
Set<(String, String)> confirmedLocalGiftTombstones(
  Iterable<PendingEntry> newestFirst,
  FamilyDoc confirmed,
) {
  final tombstones = <(String, String)>{};
  for (final entry in newestFirst) {
    final ends = <(String, String)>{};
    for (final collection in [Collections.gifts, Collections.surprises]) {
      for (final record in entry.delta.recordsIn(collection)) {
        if (!record.isDeleted) continue;
        final saved = confirmed.record(collection, record.id);
        final linked =
            confirmed.relocatedGiftAt(record.id) != null &&
            entry.moves.values.any(
              (move) => move.sourceIn(entry.delta) == (collection, record.id),
            );
        if (saved != null &&
            saved.isDeleted &&
            (linked ||
                saved.field(kDeletedField)!.stamp ==
                    record.field(kDeletedField)!.stamp)) {
          ends.add((collection, record.id));
        }
      }
    }
    if (ends.isNotEmpty &&
        isEntryCoveredByConfirmedRg4(
          entry,
          confirmed,
          confirmedGiftTombstones: tombstones,
        )) {
      tombstones.addAll(ends);
    }
  }
  return tombstones;
}

/// Reconcilia todas las entradas de la cola web al cruzar (o reabrir) RG 4:
/// - Entradas públicas, privadas (`privateScope`), antiguas con `inboxPerson`,
///   apartadas (`setAside`), borrados con «Deshacer» (`undoGiftId`/`publishAfter`),
///   buzones enviados sin respuesta y buzones recogidos/rechazados (`s`, `ps`, `x`).
/// - Revalida autoría de deseos propios y planes con [personView].
/// - Nunca pierde una entrada ni la convierte en regalo público al perder su
///   clasificación: ante duda o falta de derecho la deja cifrada y apartada.
/// - Retira entradas cubiertas por el común RG 4 y aparta rechazos verificados.
LegacyWebQueueReconciliation reconcileLegacyWebQueue({
  required List<PendingEntry> entries,
  required FamilyDoc confirmedRg4,
  required PersonView personView,
  required Map<String, List<WebInboxRecord>> inboxHistory,
  required Map<String, List<WebInboxOutcome>> inboxOutcomes,
  required Set<String> blockedPeople,
  required Set<String> ownPeople,
  RegistryView? registryView,
  String? syncId,
  String? owner,
  String? ownerRecord,
  int? confirmedVersion,
}) {
  final updates = <String, PendingEntry?>{};
  final acks = <String, Object>{};
  var discarded = 0;
  var delivered = 0;
  var converted = 0;
  var setAside = 0;
  final pendingInboxPeople = <String>{};
  var working = confirmedRg4;

  final allOwn = {...personView.ownPeople, ...ownPeople};
  final livePeople = livePeopleOf(confirmedRg4);

  for (final entry in entries) {
    if (entry.setAside) {
      setAside++;
      continue;
    }

    if (entry.commonV4) {
      if (isEntryCoveredByConfirmedRg4(entry, confirmedRg4)) {
        updates[entry.id] = null;
        acks[entry.id] = webQueueReceipt(
          entry,
          syncId: syncId,
          confirmedVersion: confirmedVersion,
        );
        delivered++;
      } else if (entry.publishAfter == null) {
        working = working.merge(rg4DeltaOn(entry, working));
      }
      continue;
    }

    if (entry.isLegacyPrivate) {
      final target = entry.inboxPerson;
      if (target == null || target.isEmpty) {
        // Clasificación perdida: jamás publicar como regalo público ni borrar.
        updates[entry.id] = entry.copyWith(setAside: true);
        setAside++;
        continue;
      }
      if (allOwn.contains(target)) {
        // Nunca publicar sorpresas ni planes de la propia persona.
        updates[entry.id] = entry.copyWith(setAside: true);
        setAside++;
        continue;
      }
      final history = (inboxHistory[target] ?? const <WebInboxRecord>[])
          .where((row) => row.ids.contains(entry.id))
          .toList();

      // Match only the exact signed revision reported by an authorized phone.
      final hasPlans =
          (entry.delta.collections[ScopeCollections.wishPlans] ?? const {})
              .isNotEmpty;
      final inboxVerdict = _inboxOutcomeFor(
        entryId: entry.id,
        hasPlans: hasPlans,
        history: history,
        outcomes: inboxOutcomes[target] ?? const [],
      );
      if (inboxVerdict.verdict == _InboxVerdict.rejected) {
        updates[entry.id] = entry.copyWith(setAside: true);
        acks[entry.id] = webQueueReceipt(
          entry.copyWith(
            migrationSource: webQueueSource(
              entry,
              syncId: syncId,
              owner: owner,
              ownerRecord: ownerRecord,
            ),
          ),
          syncId: syncId,
          confirmedVersion: confirmedVersion,
          inbox: inboxVerdict.row,
          rejected: true,
        );
        discarded++;
        continue;
      }

      // Revalidar la autoría antes de comprobar o convertir el delta RG 4.
      if (!personView.hasApprovedIdentity || personView.personId == null) {
        // Sin identidad web avalada todavía: conservar cifrado sin publicar ni
        // descartar hasta revalidar.
        if (history.isNotEmpty) pendingInboxPeople.add(target);
        continue;
      }
      if (!livePeople.contains(target)) {
        updates[entry.id] = entry.copyWith(setAside: true);
        setAside++;
        continue;
      }

      final conversion = _convertLegacyPrivateToRg4(
        entry: entry,
        targetPerson: target,
        confirmedRg4: working,
        webPersonId: personView.personId!,
        ownPeople: allOwn,
      );
      if (conversion.invalid) {
        updates[entry.id] = entry.copyWith(setAside: true);
        setAside++;
        continue;
      }
      if (conversion.unresolved) {
        if (history.isNotEmpty) pendingInboxPeople.add(target);
        continue;
      }
      final nextEntry = entry.copyWith(
        delta: conversion.delta!,
        kind: PendingKind.publicChange,
        clearInboxPerson: true,
        commonV4: true,
        legacyInboxPerson: target,
        migrationSource: webQueueSource(
          entry,
          syncId: syncId,
          owner: owner,
          ownerRecord: ownerRecord,
        ),
      );
      if (isEntryCoveredByConfirmedRg4(nextEntry, confirmedRg4)) {
        updates[entry.id] = null;
        acks[entry.id] = webQueueReceipt(
          nextEntry,
          syncId: syncId,
          confirmedVersion: confirmedVersion,
          inbox: inboxVerdict.row ?? (history.isEmpty ? null : history.last),
        );
        delivered++;
      } else if (history.isNotEmpty) {
        // A missing outcome can be an offline rejection, and s/ps alone
        // does not show what survived the cut. Retain the original evidence.
        pendingInboxPeople.add(target);
      } else {
        updates[entry.id] = nextEntry;
        if (entry.publishAfter == null) {
          working = working.merge(rg4DeltaOn(nextEntry, working));
        }
        converted++;
      }
      continue;
    }

    // 3) Entrada pública heredada (`kind == publicChange && inboxPerson == null`).
    final publicCheck = _revalidateLegacyPublicEntry(
      entry: entry,
      confirmedRg4: working,
      personView: personView,
      blockedPeople: blockedPeople,
      ownPeople: allOwn,
      registryView: registryView,
    );
    if (publicCheck == _PublicCheck.deferUntilApproved) {
      continue;
    }
    if (publicCheck == _PublicCheck.setAside) {
      updates[entry.id] = entry.copyWith(setAside: true);
      setAside++;
      continue;
    }
    final nextEntry = entry.copyWith(
      commonV4: true,
      migrationSource: webQueueSource(
        entry,
        syncId: syncId,
        owner: owner,
        ownerRecord: ownerRecord,
      ),
    );
    if (isEntryCoveredByConfirmedRg4(nextEntry, confirmedRg4)) {
      updates[entry.id] = null;
      acks[entry.id] = webQueueReceipt(
        nextEntry,
        syncId: syncId,
        confirmedVersion: confirmedVersion,
      );
      delivered++;
    } else {
      updates[entry.id] = nextEntry;
      if (entry.publishAfter == null) {
        working = working.merge(nextEntry.delta);
      }
      converted++;
    }
  }

  return LegacyWebQueueReconciliation(
    entryUpdates: updates,
    acknowledgements: acks,
    discardedCount: discarded,
    deliveredCount: delivered,
    convertedCount: converted,
    setAsideCount: setAside,
    clearLegacyInboxHistory:
        pendingInboxPeople.isEmpty && inboxHistory.isNotEmpty,
  );
}

/// Canonical source fields shared by the inventory and the durable receipt.
Map<String, Object?> webQueueRecords(PendingEntry entry) => {
  'delta': entry.delta.toJson(),
  'kind': entry.isLegacyPrivate ? 'private' : 'public',
  'newGifts': (entry.newGifts.toList()..sort()),
  'newPlans': (entry.newPlans.toList()..sort()),
  'giftPeople': entry.giftPeople,
  'setAside': entry.setAside,
  'undoGiftId': ?entry.undoGiftId,
  'publishAfter': ?entry.publishAfter?.millisecondsSinceEpoch,
};

LegacyInventoryEntry webQueueInventoryEntry(PendingEntry entry) {
  final id = kSyncIdPattern.hasMatch(entry.id)
      ? entry.id
      : legacyMigrationDigest({'queueEntry': entry.id});
  final person = entry.inboxPerson ?? entry.legacyInboxPerson;
  return LegacyInventoryEntry(
    id: id,
    kind: 'webQueue',
    // Without provenance this opaque ID represents an unresolved source.
    personId: person != null && kSyncIdPattern.hasMatch(person) ? person : id,
    revision: entry.queueRevision ?? 0,
    sha256: legacyMigrationDigest(webQueueRecords(entry)),
  );
}

Map<String, Object?> webQueueSource(
  PendingEntry entry, {
  String? syncId,
  String? owner,
  String? ownerRecord,
}) {
  final descriptor = {
    'listId': entry.delta.listId,
    'syncId': ?syncId,
    'owner': ?owner,
    'ownerRecord': ?ownerRecord,
    ...webQueueInventoryEntry(entry).toJson(),
  };
  return {...descriptor, 'sourceId': legacyMigrationDigest(descriptor)};
}

Map<String, Object?> webQueueReceipt(
  PendingEntry entry, {
  required String? syncId,
  required int? confirmedVersion,
  WebInboxRecord? inbox,
  bool rejected = false,
}) => {
  ...(entry.migrationSource ?? webQueueSource(entry, syncId: syncId)),
  'version': ?confirmedVersion,
  'rg4': true,
  if (rejected) 'rejected': true else 'covered': true,
  if (inbox != null)
    'inbox': {
      'personId': ?(entry.inboxPerson ?? entry.legacyInboxPerson),
      'epoch': inbox.epoch,
      'revision': inbox.revision,
      'kid': ?inbox.kid,
      'sha256': ?inbox.sha256,
    },
};

enum _InboxVerdict { none, delivered, rejected }

({_InboxVerdict verdict, WebInboxRecord? row}) _inboxOutcomeFor({
  required String entryId,
  required bool hasPlans,
  required List<WebInboxRecord> history,
  required List<WebInboxOutcome> outcomes,
}) {
  WebInboxRecord? declared;
  WebInboxRecord? accepted;
  for (final outcome in outcomes) {
    final seen = outcome.seen;
    if (hasPlans &&
        outcome.rejected != seen &&
        (!outcome.wishPlansCapable || outcome.planSeen != seen)) {
      continue;
    }
    WebInboxRecord? matched;
    for (final h in history) {
      if (h.epoch == seen.epoch && h.revision == seen.revision) {
        matched = h;
        break;
      }
    }
    if (matched == null || !matched.ids.contains(entryId)) continue;
    declared = matched;
    if (outcome.rejected != seen) accepted = matched;
  }
  if (accepted != null) {
    return (verdict: _InboxVerdict.delivered, row: accepted);
  }
  if (declared != null) return (verdict: _InboxVerdict.rejected, row: declared);
  return (verdict: _InboxVerdict.none, row: null);
}

({FamilyDoc? delta, bool invalid, bool unresolved}) _convertLegacyPrivateToRg4({
  required PendingEntry entry,
  required String targetPerson,
  required FamilyDoc confirmedRg4,
  required String webPersonId,
  required Set<String> ownPeople,
}) {
  // Solo regalos (migrados a `surprises`) y planes (`wishPlans`) pueden salir
  // de una entrada privada heredada. Cualquier otra colección se aparta.
  for (final c in entry.delta.collections.entries) {
    if (c.value.isEmpty) continue;
    if (c.key != Collections.gifts && c.key != ScopeCollections.wishPlans) {
      return (delta: null, invalid: true, unresolved: false);
    }
  }

  final surprises = <String, SyncRecord>{};
  final rawGifts = entry.delta.collections[Collections.gifts];
  if (rawGifts != null && rawGifts.isNotEmpty) {
    for (final r in rawGifts.values) {
      final people = <String>{
        ...?entry.giftPeople[r.id],
        if (r['recipientId'] case final String id) id,
        if (confirmedRg4.record(Collections.surprises, r.id)?['recipientId']
            case final String id)
          id,
        if (confirmedRg4.record(Collections.gifts, r.id)?['recipientId']
            case final String id)
          id,
      };
      if (people.isEmpty ||
          people.any((p) => p != targetPerson || ownPeople.contains(p))) {
        return (delta: null, invalid: true, unresolved: false);
      }
      final existingSurprise = confirmedRg4.record(Collections.surprises, r.id);
      final existingPublic = confirmedRg4.record(Collections.gifts, r.id);
      if (existingPublic != null && !existingPublic.isDeleted) {
        // Conflicto de clasificación: el mismo id existe vivo como regalo
        // público. Apartar en vez de duplicar o filtrar.
        return (delta: null, invalid: true, unresolved: false);
      }
      final isNew = entry.newGifts.contains(r.id);
      if (!isNew && existingSurprise == null && !r.isDeleted) {
        return (delta: null, invalid: false, unresolved: true);
      }
      final cleanedFields = <String, FieldValue>{
        for (final f in r.fields.entries)
          if (f.key != kWebNewField) f.key: f.value,
      };
      if (cleanedFields.isEmpty) continue;
      if (cleanedFields.keys.any(kWishPlanOnlyFields.contains)) {
        return (delta: null, invalid: true, unresolved: false);
      }
      surprises[r.id] = SyncRecord(id: r.id, fields: cleanedFields).scrubbed();
    }
  }

  final plans = <String, SyncRecord>{};
  final rawPlans = entry.delta.collections[ScopeCollections.wishPlans];
  if (rawPlans != null && rawPlans.isNotEmpty) {
    for (final r in rawPlans.values) {
      final existingPlan = confirmedRg4.record(Collections.wishPlans, r.id);
      final recipient = r['recipientId'] ?? existingPlan?['recipientId'];
      if (recipient != targetPerson || ownPeople.contains(recipient)) {
        return (delta: null, invalid: true, unresolved: false);
      }
      final claimant =
          r['claimantPersonId'] ?? existingPlan?['claimantPersonId'];
      if (claimant != webPersonId) {
        return (delta: null, invalid: true, unresolved: false);
      }
      final isNew = entry.newPlans.contains(r.id);
      if (!isNew && existingPlan == null && !r.isDeleted) {
        return (delta: null, invalid: false, unresolved: true);
      }
      final cleanedFields = <String, FieldValue>{
        for (final f in r.fields.entries)
          if (f.key != kWebNewField) f.key: f.value,
      };
      if (cleanedFields.isEmpty) continue;
      plans[r.id] = SyncRecord(id: r.id, fields: cleanedFields).scrubbed();
    }
  }

  if (surprises.isEmpty && plans.isEmpty) {
    return (delta: null, invalid: false, unresolved: true);
  }
  return (
    delta: FamilyDoc(
      listId: entry.delta.listId,
      collections: {
        if (surprises.isNotEmpty) Collections.surprises: surprises,
        if (plans.isNotEmpty) Collections.wishPlans: plans,
      },
    ),
    invalid: false,
    unresolved: false,
  );
}

enum _PublicCheck { ok, setAside, deferUntilApproved }

_PublicCheck _revalidateLegacyPublicEntry({
  required PendingEntry entry,
  required FamilyDoc confirmedRg4,
  required PersonView personView,
  required Set<String> blockedPeople,
  required Set<String> ownPeople,
  required RegistryView? registryView,
}) {
  const allowedPublicCollections = {
    Collections.recipients,
    Collections.givers,
    Collections.occasions,
    Collections.gifts,
    Collections.wishes,
    Collections.meta,
  };
  for (final c in entry.delta.collections.entries) {
    if (c.value.isEmpty) continue;
    if (!allowedPublicCollections.contains(c.key)) {
      return _PublicCheck.setAside;
    }
    if (c.key == Collections.meta && c.value.containsKey('protocol')) {
      return _PublicCheck.setAside;
    }
  }

  // Revalidar borrados de personas contra dispositivos conectados.
  final deletedPeople = <String>{
    for (final r
        in (entry.delta.collections[Collections.recipients] ?? const {}).values)
      if (r.isDeleted) r.id,
  };
  if (deletedPeople.isNotEmpty) {
    if (registryView == null) return _PublicCheck.deferUntilApproved;
    for (final person in deletedPeople) {
      if (ownPeople.contains(person) ||
          registryView.members.any(
            (id) => registryView.member(id)!.personId == person,
          )) {
        return _PublicCheck.setAside;
      }
    }
  }

  // Ningún regalo de una persona protegida, bloqueada, propia o ya trasladado
  // a `surprises` puede publicarse en `Collections.gifts` (salvo lápida limpia
  // de cascada al borrar a esa persona).
  final merged = confirmedRg4.merge(entry.delta);
  final rawGifts = entry.delta.collections[Collections.gifts];
  if (rawGifts != null) {
    for (final r in rawGifts.values) {
      if (r.fields.keys.any(kWishPlanOnlyFields.contains)) {
        return _PublicCheck.setAside;
      }
      if (confirmedRg4.record(Collections.surprises, r.id) != null) {
        return _PublicCheck.setAside;
      }
      final people = <String>{
        ...?entry.giftPeople[r.id],
        if (confirmedRg4.record(Collections.gifts, r.id)?['recipientId']
            case final String id)
          id,
        if (r['recipientId'] case final String id) id,
        if (merged.record(Collections.gifts, r.id)?['recipientId']
            case final String id)
          id,
      };
      for (final p in people) {
        final hides =
            ownPeople.contains(p) ||
            blockedPeople.contains(p) ||
            publishedPolicy(confirmedRg4, p)?.hideOwnGifts == true;
        if (!hides) continue;
        final isCleanRecipientCascade =
            r.isDeleted &&
            !r.hasTombstoneContent &&
            deletedPeople.contains(p) &&
            !ownPeople.contains(p);
        if (!isCleanRecipientCascade) {
          return _PublicCheck.setAside;
        }
      }
    }
  }

  // Revalidar autoría de deseos propios (o lápidas de deseos en cascada de
  // borrado de persona).
  final rawWishes = entry.delta.collections[Collections.wishes];
  if (rawWishes != null && rawWishes.isNotEmpty) {
    for (final r in rawWishes.values) {
      final result = merged.record(Collections.wishes, r.id);
      if (result == null || validateWishRecord(result) != null) {
        return _PublicCheck.setAside;
      }
      final existing = confirmedRg4.record(Collections.wishes, r.id);
      final recipient =
          (existing?['recipientId'] ?? result['recipientId']) as String?;
      final isCascadeWishDelete =
          r.isDeleted && recipient != null && deletedPeople.contains(recipient);
      if (isCascadeWishDelete) continue;
      if (!personView.hasApprovedIdentity || personView.personId == null) {
        return _PublicCheck.deferUntilApproved;
      }
      final me = personView.personId!;
      if (existing == null) {
        if (result.isDeleted ||
            result['recipientId'] != me ||
            result['authorPersonId'] != me ||
            result['suggested'] != false) {
          return _PublicCheck.setAside;
        }
      } else {
        if (existing['recipientId'] != me) {
          return _PublicCheck.setAside;
        }
        if (!result.isDeleted &&
            (result['recipientId'] != existing['recipientId'] ||
                result['authorPersonId'] != existing['authorPersonId'] ||
                result['suggested'] != existing['suggested'])) {
          return _PublicCheck.setAside;
        }
      }
    }
  }

  return _PublicCheck.ok;
}
