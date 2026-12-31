// Ciclo de sincronización v2 (ADR 0004, fase 2b): instantánea atómica,
// reconciliación en orden (común, registro, paquetes, slots), rotación de
// claves de sorpresa en cada vuelta, un solo punto que decide publicar slots
// (`slotPublishDue`, pendiente 15) y subida condicional con `If-Match`.
//
// No depende de Flutter: lo local llega por [SyncV2Local], que en la app es
// el controlador de la familia y el almacén, y en las pruebas, memoria.
library;

import 'dart:convert';
import 'dart:math' show Random, max, min;
import 'dart:typed_data';

import 'package:clock/clock.dart';

import '../../../core/platform/task_runner.dart';
import '../../../core/sync/access_policy.dart';
import '../../../core/sync/common_envelope_v4.dart';
import '../../../core/sync/device_keys.dart';
import '../../../core/sync/device_registry.dart';
import '../../../core/sync/envelope.dart';
import '../../../core/sync/family_candidate.dart' show sha256Hex;
import '../../../core/sync/family_doc.dart';
import '../../../core/sync/family_envelope.dart'
    show
        EnvelopeMissingKeyException,
        isFamilyEnvelope,
        kFamilyEnvelopeVersion,
        openFamilyEnvelope;
import '../../../core/sync/family_key_bundle.dart' show FamilyKeyBundle;
import '../../../core/sync/hlc.dart';
import '../../../core/sync/key_bundle.dart';
import '../../../core/sync/model.dart' show Collections;
import '../../../core/sync/pairing_v2.dart';
import '../../../core/sync/protected_doc.dart';
import '../../../core/sync/protected_envelope.dart';
import '../../family/data/family_session.dart';
import '../../../core/sync/wish_boundary.dart'
    show FamilyDocPurpose, WishBoundary;
import '../../family/data/surprise_migration_journal.dart'
    show MigrationAttemptKind, MigrationAttemptResult;
import '../data/sync_transport.dart';
import '../data/sync_transport_v2.dart';
import '../domain/sync_clock.dart';
import 'common_v2.dart';
import 'common_v2_cutover.dart';
import 'surprise_migration.dart';
import 'v2_health.dart';

export '../../../core/sync/envelope.dart' show V2CommonUpdateRequired;

/// Por qué un slot del servidor no se baja ni se guarda (B2).
enum IgnoredSlotReason {
  /// Ningún móvil puede leerlo (`SealedSlot.parse` falla).
  unreadable,

  /// Su escritor está revocado de verdad en el registro: revocación firmada
  /// y sin ambigüedad.
  revoked,

  /// Su escritor no es ningún móvil del registro visto desde aquí
  /// (`view.device` es null): falso, ambiguo o revocado sin enlace. Se
  /// mantiene mientras siga sin serlo.
  unknownWriter,

  /// Buzón de una web que no es de la persona de este móvil (1.0.6, ADR
  /// 0009): solo lo recogen los móviles de su persona. No cuenta para nada.
  webInbox,
}

/// Un slot que sigue en el servidor (B2: nadie borra los ajenos) pero que
/// este móvil ignora mientras su versión no cambie.
class IgnoredSlot {
  /// Crea la entrada.
  const IgnoredSlot(this.version, this.reason);

  /// La versión de la lista que escribió el slot.
  final int version;

  /// Por qué se ignora.
  final IgnoredSlotReason reason;

  @override
  bool operator ==(Object other) =>
      other is IgnoredSlot &&
      other.version == version &&
      other.reason == reason;

  @override
  int get hashCode => Object.hash(version, reason);
}

/// Cada cuánto vuelve a bajar un móvil el buzón de una web propia que espera
/// (1.0.6, ADR 0009, B2).
const Duration kWebInboxRetry = Duration(hours: 1);

/// Lo que recuerda este móvil de la lista v2 entre una vuelta y otra.
class V2SyncState {
  /// Crea el estado.
  const V2SyncState({
    this.created = false,
    this.version,
    this.slotVersions = const <String, int>{},
    this.slotSignatures = const <String, String>{},
    this.ignoredSlots = const <String, IgnoredSlot>{},
    this.minSlotRevisions = const <String, int>{},
    this.deferred = const <String>{},
    this.pendingRevocations = const <String>{},
    this.pendingUnbackedRevocations = const <String>{},
    this.knownMembers = const <String>{},
    this.revocationOperations = const <String, Map<String, Object?>>{},
    this.retiredWebCommon,
    this.webRecoveryKeys,
    this.revokedWebCredentials = const {},
    this.webRecoveriesAwaitingUpload,
    this.preservedDiskSlots,
    this.keyPackageOutbox = const <Map<String, Object?>>[],
    this.health,
    this.commonFormatV2 = false,
    this.commonMigration = false,
    this.commonMigrationPut = false,
    this.createSent = false,
    this.unpublishedProtected = false,
    this.protectedScopeCheck,
    this.webInboxFloors = const <String, SlotVersion>{},
    this.webInboxRejected = const <String, SlotVersion>{},
    this.webPlanInboxSeen = const <String, SlotVersion>{},
    this.webInboxDone = const <String, int>{},
    this.webTombstoneDay = 0,
    this.webTombstoneCount = 0,
    this.webShares = const <String, String>{},
    this.webInboxWait = const <String, List<int>>{},
  });

  /// Claves de sorpresas entregadas a webs propias (1.0.6, ADR 0009):
  /// `web|ficha de la web|mi ficha|persona|época|kid` -> el paquete (JSON).
  /// Se vuelve a emitir si el paquete ya no está ni en el servidor ni en la
  /// outbox. Distingue el `kid`: dos candidatas con la misma audiencia son
  /// dos paquetes (revisión de seguridad, M2).
  final Map<String, String> webShares;

  /// Buzones de webs propias que esperan (sin clave, freno diario, escritor
  /// ilegible...): `persona/web` -> [versión de la lista, momento]. No se
  /// vuelven a bajar hasta que cambien o pase [kWebInboxRetry] (B2).
  final Map<String, List<int>> webInboxWait;

  bool hasDueWebInboxRetry(DateTime now) => webInboxWait.values.any(
    (waited) =>
        now.millisecondsSinceEpoch - waited[1] >= kWebInboxRetry.inMilliseconds,
  );

  /// La creación de la lista se ha enviado al menos una vez (1.0.6): se
  /// guarda **antes** de enviarla, así que aunque se pierda la respuesta se
  /// sabe que la ficha de este móvil pudo salir. Con ella ya no se sustituye
  /// la primera ficha al cambiar de persona en un móvil solo.
  final bool createSent;
  final bool unpublishedProtected;
  final String? protectedScopeCheck;

  /// De cada buzón de una web propia (`persona/web`), la última versión del
  /// slot (época y revisión) que ya está dentro del ámbito: la recogió este
  /// móvil o la declara (`s[web]`) el slot de otro móvil de la misma persona.
  /// Un buzón igual o más viejo no se vuelve a recoger (1.0.6, ADR 0009): el
  /// Worker no puede reponer uno viejo y nada resucita.
  final Map<String, SlotVersion> webInboxFloors;

  /// De cada buzón de una web propia (`persona/web`), la última versión que
  /// este móvil **rechazó entera** (más registros de los admitidos, de otra
  /// persona, con marcas del futuro...). Se declara en el slot (`x`) para que
  /// la web la dé por perdida y no por entregada. Una recogida posterior del
  /// mismo buzón la quita.
  final Map<String, SlotVersion> webInboxRejected;

  /// Versiones de [webInboxFloors] recogidas o rechazadas con soporte para
  /// planes. Viajan con la versión al retransmitirla entre móviles.
  final Map<String, SlotVersion> webPlanInboxSeen;

  /// Buzones de webs propias ya resueltos (recogidos, rechazados o viejos),
  /// con la versión de la lista que los escribió: no se vuelven a bajar
  /// mientras no cambien.
  final Map<String, int> webInboxDone;

  /// Día (UTC, días desde 1970) de [webTombstoneCount].
  final int webTombstoneDay;

  /// Lápidas de webs recogidas ese día ([kMaxWebTombstonesPerDay]).
  final int webTombstoneCount;

  /// Si la lista ya existe en el servidor (la creó este móvil o entró en
  /// ella).
  final bool created;

  /// La última versión completa que leyó o escribió. El servidor nunca puede
  /// servir una más vieja: sería un estado antiguo.
  final int? version;

  /// De cada slot (`persona/móvil`), la versión de la lista que lo escribió
  /// cuando este móvil lo bajó: solo se vuelven a bajar los que cambian.
  final Map<String, int> slotVersions;

  /// Signatures of the exact slot bytes fetched or acknowledged by the service.
  final Map<String, String> slotSignatures;

  /// Slots que siguen en el servidor pero que este móvil ignora (B2: nadie
  /// borra los ajenos), con la versión que los escribió y el motivo: no se
  /// guardan en local ni se vuelven a bajar mientras esa versión no cambie.
  final Map<String, IgnoredSlot> ignoredSlots;

  /// Revisiones de slot que el anfitrión ya conocía al emparejar (pendiente
  /// 13): un slot con una revisión menor es viejo y no se acepta.
  final Map<String, int> minSlotRevisions;

  /// Personas cuyo slot tocaba publicar pero no cupo en el `PUT`
  /// ([kV2MaxSlotsPerPut]): en la vuelta siguiente van las primeras.
  final Set<String> deferred;

  /// Revocaciones pendientes de cortar en el servidor, antes de publicar.
  final Set<String> pendingRevocations;

  /// Exact recovered common allowed to finish an interrupted re-seal.
  final ({String hash, String signingKey})? retiredWebCommon;

  /// Verified signing keys by web ID. A null value permanently closes the
  /// recovery for that web. A null map predates this history.
  final Map<String, String?>? webRecoveryKeys;

  /// Web credentials observed revoked in this RG 4 generation.
  final Set<String> revokedWebCredentials;

  /// Retirements awaiting a PUT in 1.0.11.
  final ({int version, Set<String> webs})? webRecoveriesAwaitingUpload;

  /// Resoluciones condicionales: cada intento debe volver a leer y verificar
  /// el registro remoto. Un respaldo sobrevenido cancela la intención.
  final Set<String> pendingUnbackedRevocations;

  /// Ids enlazados alguna vez por avales verificados desde este móvil.
  /// Sobreviven a la poda del registro: su ausencia posterior no permite
  /// cortar una credencial permanentemente. No conceden derechos ni avales.
  final Set<String> knownMembers;

  /// Registro con la declaración firmada de cada operación. Se conserva
  /// hasta publicar: permite recuperar un cierre antes de guardarlo.
  final Map<String, Map<String, Object?>> revocationOperations;

  /// Slots legibles ya procesados, por persona y escritor. Null indica que
  /// falta la pasada de actualización por los slots que ya estaban en disco.
  final Map<String, String>? preservedDiskSlots;

  /// Paquetes cifrados aún no aceptados por un PUT. Se guardan antes de
  /// actualizar la audiencia del llavero, en el mismo almacén seguro v2.
  final List<Map<String, Object?>> keyPackageOutbox;

  /// Observaciones que solo existen en la última instantánea del servicio.
  final V2Health? health;

  /// Interruptor de la clave común por época (ADR 0005, B3): con él, el
  /// común va en el sobre firmado (formato 2) sellado con candidatas del
  /// llavero común y repartido con paquetes v4, y la vía v3 `scope: family`
  /// queda cerrada. Apagado por defecto: lo enciende la migración (B4).
  /// La marca irreversible va aparte (`SyncV2Local.commonFormatFloor`): si
  /// este estado se pierde, la marca lo vuelve a encender.
  final bool commonFormatV2;

  /// El corte al formato 2 está a medias (ADR 0005, B4): se guarda antes de
  /// importar la clave histórica y de sellar nada, y se quita con la marca
  /// irreversible o si el corte ya no se puede hacer (no se había publicado
  /// nada en formato 2).
  final bool commonMigration;

  /// El `PUT` del corte ya se ha intentado (B4, tras la revisión de seguridad,
  /// B2): pudo entrar aunque no llegara la respuesta, así que desde aquí este
  /// móvil no vuelve a abrir nunca un formato 1. Si el corte no entró,
  /// reintenta sellando lo que tiene; lo que otros escribieron en formato 1
  /// vive en sus copias locales y entra cuando siguen el corte.
  final bool commonMigrationPut;

  /// Copia con cambios.
  V2SyncState copyWith({
    bool? created,
    int? version,
    Map<String, int>? slotVersions,
    Map<String, String>? slotSignatures,
    Map<String, IgnoredSlot>? ignoredSlots,
    Map<String, int>? minSlotRevisions,
    Set<String>? deferred,
    Set<String>? pendingRevocations,
    Set<String>? pendingUnbackedRevocations,
    Set<String>? knownMembers,
    Map<String, Map<String, Object?>>? revocationOperations,
    ({String hash, String signingKey})? retiredWebCommon,
    bool clearRetiredWebCommon = false,
    Map<String, String?>? webRecoveryKeys,
    Set<String>? revokedWebCredentials,
    bool clearWebRecoveriesAwaitingUpload = false,
    Map<String, String>? preservedDiskSlots,
    List<Map<String, Object?>>? keyPackageOutbox,
    V2Health? health,
    bool? commonFormatV2,
    bool? commonMigration,
    bool? commonMigrationPut,
    bool? createSent,
    bool? unpublishedProtected,
    String? protectedScopeCheck,
    Map<String, SlotVersion>? webInboxFloors,
    Map<String, SlotVersion>? webInboxRejected,
    Map<String, SlotVersion>? webPlanInboxSeen,
    Map<String, int>? webInboxDone,
    int? webTombstoneDay,
    int? webTombstoneCount,
    Map<String, String>? webShares,
    Map<String, List<int>>? webInboxWait,
  }) => V2SyncState(
    created: created ?? this.created,
    version: version ?? this.version,
    slotVersions: slotVersions ?? this.slotVersions,
    slotSignatures: slotSignatures ?? this.slotSignatures,
    ignoredSlots: ignoredSlots ?? this.ignoredSlots,
    minSlotRevisions: minSlotRevisions ?? this.minSlotRevisions,
    deferred: deferred ?? this.deferred,
    pendingRevocations: pendingRevocations ?? this.pendingRevocations,
    pendingUnbackedRevocations:
        pendingUnbackedRevocations ?? this.pendingUnbackedRevocations,
    knownMembers: knownMembers ?? this.knownMembers,
    revocationOperations: revocationOperations ?? this.revocationOperations,
    retiredWebCommon: clearRetiredWebCommon
        ? null
        : retiredWebCommon ?? this.retiredWebCommon,
    webRecoveryKeys: webRecoveryKeys ?? this.webRecoveryKeys,
    revokedWebCredentials: revokedWebCredentials == null
        ? this.revokedWebCredentials
        : {...this.revokedWebCredentials, ...revokedWebCredentials},
    webRecoveriesAwaitingUpload: clearWebRecoveriesAwaitingUpload
        ? null
        : webRecoveriesAwaitingUpload,
    preservedDiskSlots: preservedDiskSlots ?? this.preservedDiskSlots,
    keyPackageOutbox: keyPackageOutbox ?? this.keyPackageOutbox,
    health: health ?? this.health,
    commonFormatV2: commonFormatV2 ?? this.commonFormatV2,
    commonMigration: commonMigration ?? this.commonMigration,
    commonMigrationPut: commonMigrationPut ?? this.commonMigrationPut,
    createSent: createSent ?? this.createSent,
    unpublishedProtected: unpublishedProtected ?? this.unpublishedProtected,
    protectedScopeCheck: protectedScopeCheck ?? this.protectedScopeCheck,
    webInboxFloors: webInboxFloors ?? this.webInboxFloors,
    webInboxRejected: webInboxRejected ?? this.webInboxRejected,
    webPlanInboxSeen: webPlanInboxSeen ?? this.webPlanInboxSeen,
    webInboxDone: webInboxDone ?? this.webInboxDone,
    webTombstoneDay: webTombstoneDay ?? this.webTombstoneDay,
    webTombstoneCount: webTombstoneCount ?? this.webTombstoneCount,
    webShares: webShares ?? this.webShares,
    webInboxWait: webInboxWait ?? this.webInboxWait,
  );

  /// En JSON.
  Map<String, Object?> toJson() => <String, Object?>{
    'c': created,
    'v': ?version,
    's': slotVersions,
    if (slotSignatures.isNotEmpty) 'ss': slotSignatures,
    if (ignoredSlots.isNotEmpty)
      'ig': {
        for (final e in ignoredSlots.entries)
          e.key: [e.value.version, e.value.reason.name],
      },
    'm': minSlotRevisions,
    if (deferred.isNotEmpty) 'p': (deferred.toList()..sort()),
    if (pendingRevocations.isNotEmpty)
      'r': (pendingRevocations.toList()..sort()),
    if (pendingUnbackedRevocations.isNotEmpty)
      'ur': (pendingUnbackedRevocations.toList()..sort()),
    if (knownMembers.isNotEmpty) 'km': (knownMembers.toList()..sort()),
    if (keyPackageOutbox.isNotEmpty) 'o': keyPackageOutbox,
    if (revocationOperations.isNotEmpty) 'ro': revocationOperations,
    if (retiredWebCommon case final pinned?)
      'rw': [pinned.hash, pinned.signingKey],
    'wrk': ?webRecoveryKeys,
    if (webRecoveryKeys != null || revokedWebCredentials.isNotEmpty)
      'retiredWebs': (revokedWebCredentials.toList()..sort()),
    if (webRecoveriesAwaitingUpload case final awaiting?)
      'wru': [awaiting.version, (awaiting.webs.toList()..sort())],
    'ps': ?preservedDiskSlots,
    if (health != null) 'health': health!.toJson(),
    if (commonFormatV2) 'cf': true,
    if (commonMigration) 'cm': true,
    if (commonMigrationPut) 'cmp': true,
    if (createSent) 'cs': true,
    if (unpublishedProtected) 'unpublishedProtected': true,
    if (protectedScopeCheck != null) 'protectedScopeCheck': protectedScopeCheck,
    if (webInboxFloors.isNotEmpty)
      'wf': {
        for (final e in webInboxFloors.entries)
          e.key: [e.value.epoch, e.value.revision],
      },
    if (webInboxRejected.isNotEmpty)
      'wx': {
        for (final e in webInboxRejected.entries)
          e.key: [e.value.epoch, e.value.revision],
      },
    'wpf': {
      for (final e in webPlanInboxSeen.entries)
        e.key: [e.value.epoch, e.value.revision],
    },
    if (webInboxDone.isNotEmpty) 'wd': webInboxDone,
    if (webTombstoneCount > 0) 'wt': [webTombstoneDay, webTombstoneCount],
    if (webShares.isNotEmpty) 'ws': webShares,
    if (webInboxWait.isNotEmpty) 'ww': webInboxWait,
  };

  /// Lee [toJson]; lo que no se entiende se olvida (se vuelve a bajar).
  factory V2SyncState.fromJson(Object? json) {
    if (json is! Map) return const V2SyncState();
    Map<String, int> ints(Object? raw) => {
      if (raw is Map)
        for (final e in raw.entries)
          if (e.key is String && e.value is int && (e.value as int) >= 0)
            e.key as String: e.value as int,
    };
    Map<String, SlotVersion> inboxVersions(Object? raw) => {
      if (raw is Map)
        for (final e in raw.entries)
          if (e.key is String)
            if (e.value case [final int epoch, final int revision])
              e.key as String: SlotVersion(epoch, revision),
    };
    final v = json['v'];
    final p = json['p'];
    final wt = json['wt'];
    final awaiting = switch (json['wru']) {
      [final int version, final List webs] => (
        version: version,
        webs: webs.whereType<String>().toSet(),
      ),
      _ => null,
    };
    final webRecoveryKeys = switch (json['wrk']) {
      final Map keys => {
        for (final e in keys.entries)
          if (e.key is String && (e.value == null || e.value is String))
            e.key as String: e.value as String?,
      },
      _ => null,
    };
    final preserved = json['ps'];
    return V2SyncState(
      preservedDiskSlots: preserved is Map
          ? {
              for (final e in preserved.entries)
                if (e.key is String && e.value is String)
                  e.key as String: e.value as String,
            }
          : null,
      webInboxRejected: inboxVersions(json['wx']),
      webInboxFloors: inboxVersions(json['wf']),
      webPlanInboxSeen: inboxVersions(json['wpf']),
      // A previous version may have marked an unread plan as resolved.
      webInboxDone: json['wpf'] is Map ? ints(json['wd']) : const {},
      webShares: {
        if (json['ws'] is Map)
          for (final e in (json['ws'] as Map).entries)
            if (e.key is String && e.value is String)
              e.key as String: e.value as String,
      },
      webInboxWait: {
        if (json['ww'] is Map)
          for (final e in (json['ww'] as Map).entries)
            if (e.key is String &&
                e.value is List &&
                (e.value as List).length == 2 &&
                (e.value as List).every((x) => x is int))
              e.key as String: (e.value as List).cast<int>(),
      },
      webTombstoneDay: wt is List && wt.length == 2 && wt[0] is int
          ? wt[0] as int
          : 0,
      webTombstoneCount: wt is List && wt.length == 2 && wt[1] is int
          ? wt[1] as int
          : 0,
      health: json['health'] == null ? null : V2Health.fromJson(json['health']),
      created: json['c'] == true,
      commonFormatV2: json['cf'] == true,
      commonMigration: json['cm'] == true,
      commonMigrationPut: json['cmp'] == true,
      createSent: json['cs'] == true,
      unpublishedProtected: json['unpublishedProtected'] == true,
      protectedScopeCheck: json['protectedScopeCheck'] as String?,
      version: v is int && v >= 0 ? v : null,
      retiredWebCommon: switch (json['rw']) {
        [final String hash, final String key] => (hash: hash, signingKey: key),
        _ => null,
      },
      webRecoveryKeys: webRecoveryKeys,
      revokedWebCredentials: {
        if (json['retiredWebs'] case final List ids)
          ...ids.whereType<String>()
        else ...{
          if (json['revokedWebs'] case final List ids)
            ...ids.whereType<String>(),
          // In 1.0.11 only a known retirement could close an entry in wrk.
          for (final entry
              in (webRecoveryKeys ?? const <String, String?>{}).entries)
            if (entry.value == null) entry.key,
        },
        ...?awaiting?.webs,
      },
      webRecoveriesAwaitingUpload: awaiting,
      slotVersions: ints(json['s']),
      slotSignatures: {
        if (json['ss'] case final Map signatures)
          for (final entry in signatures.entries)
            if (entry.key is String && entry.value is String)
              entry.key as String: entry.value as String,
      },
      ignoredSlots: {
        if (json['ig'] is Map)
          for (final e in (json['ig'] as Map).entries)
            if (e.key is String &&
                e.value is List &&
                (e.value as List).length == 2 &&
                (e.value as List)[0] is int &&
                ((e.value as List)[0] as int) >= 0)
              for (final reason in IgnoredSlotReason.values)
                if (reason.name == (e.value as List)[1])
                  e.key as String: IgnoredSlot(
                    (e.value as List)[0] as int,
                    reason,
                  ),
      },
      minSlotRevisions: ints(json['m']),
      deferred: {
        if (p is List)
          for (final id in p)
            if (id is String) id,
      },
      pendingRevocations: {
        if (json['r'] is List)
          for (final id in json['r'] as List)
            if (id is String) id,
      },
      pendingUnbackedRevocations: {
        if (json['ur'] is List)
          for (final id in json['ur'] as List)
            if (id is String) id,
      },
      knownMembers: {
        if (json['km'] is List)
          for (final id in json['km'] as List)
            if (id is String) id,
      },
      keyPackageOutbox: [
        if (json['o'] is List)
          for (final p in json['o'] as List)
            if (p is Map) Map<String, Object?>.from(p),
      ],
      revocationOperations: {
        if (json['ro'] is Map)
          for (final e in (json['ro'] as Map).entries)
            if (e.key is String && e.value is Map)
              e.key as String: Map<String, Object?>.from(e.value as Map),
      },
    );
  }
}

/// Optional application reconciliation, after verified remote data is stored
/// and before any scope compaction or common publication.
abstract interface class ProtectionSyncLocal {
  Future<void> reconcileProtectionBeforePublish();
}

/// Publishes this phone's own name in the family list. Before RG 4 it is part
/// of [ProtectionSyncLocal]; the RG 4 round only needs this step.
abstract interface class DeviceNameSyncLocal {
  Future<void> publishDeviceName();
}

/// Durable writer floors and the irreversible service-credential gate.
abstract interface class RecoverySyncLocal {
  Future<void> assertSyncWritable();
  Future<void> markSyncTransferred();
  Future<int> slotRevisionFloor(String personId);
  Future<void> rememberSlotRevision(String personId, int revision);
}

class V2RecoveryInvalidationPendingException implements Exception {
  const V2RecoveryInvalidationPendingException();
}

abstract interface class RecoverySlotCacheLocal {
  Future<Uint8List?> readRecoverySlot(int snapshot, V2SlotRef ref);
  Future<void> saveRecoverySlot(int snapshot, V2SlotRef ref, Uint8List bytes);
}

abstract interface class RecoveryBootstrapLocal {
  Future<V2SnapshotUpload?> readRecoveryBootstrap();
  Future<void> saveRecoveryBootstrap(V2SnapshotUpload body);
  Future<void> clearRecoveryBootstrap();
}

Map<String, Object?> recoveryBootstrapJson(V2SnapshotUpload body) => {
  'common': encodeBase64Url(body.common),
  'registry': body.registry,
  'keyPackages': body.keyPackages,
  'minCommonFormat': body.minCommonFormat,
  'inviteCopy': body.inviteCopy,
};
V2SnapshotUpload? recoveryBootstrapFromJson(Object? raw) {
  if (raw == null) return null;
  final j = raw as Map;
  return V2SnapshotUpload(
    common: decodeBase64Url(j['common'] as String),
    registry: Map<String, Object?>.from(j['registry'] as Map),
    keyPackages: [
      for (final p in j['keyPackages'] as List)
        Map<String, Object?>.from(p as Map),
    ],
    minCommonFormat: j['minCommonFormat'] as int?,
    inviteCopy: j['inviteCopy'] as bool? ?? false,
  );
}

class V2TransferredException implements Exception {
  const V2TransferredException();
}

class V2RecoveryIncompleteException implements Exception {
  const V2RecoveryIncompleteException(this.code);
  final String code;
}

/// A durable registry that can be compared without verifying its signatures.
abstract interface class RegistryRevisionLocal {
  Future<Future<bool> Function()> captureRegistryRevision();
}

/// Changes before any local protected scope is changed.
abstract interface class ProtectedScopeRevisionLocal {
  Future<String?> protectedScopeRevision();
}

/// What a write of the round can do to the projection already on screen.
enum ProjectionChange {
  /// The same contents and permissions, sealed again.
  resealed,

  /// New contents. What this phone may see stays valid, so the last verified
  /// projection stays on screen, whole, until the new one replaces it.
  contents,

  /// Who may see what can change: the projection is withdrawn at once.
  access,
}

/// Withdraws the app projection before the durable revocation is saved.
abstract interface class V2RevocationObserver {
  void noteRevoked();
}

/// Lo local que necesita el ciclo.
abstract interface class SyncV2Local {
  /// La familia abierta a la que pertenece: su estado en memoria.
  FamilySession get session;

  /// Identidad v2 de este móvil.
  SyncIdentityV2 get identity;

  /// Claves persistentes de este móvil.
  DeviceKeys get keys;

  /// Nodo del reloj de este móvil (va en la cabecera del sobre común).
  String get node;

  /// La clave de la familia.
  FamilyKey get familyKey;

  /// El documento común de ahora.
  Future<FamilyDoc> common();

  /// Fusiona un documento común que llega (como `mergeRemote`).
  Future<void> mergeCommon(FamilyDoc remote, {required String fromNode});

  /// El registro guardado (con el ancla de este móvil).
  Future<DeviceRegistry> registry();

  /// Guarda el registro.
  Future<void> saveRegistry(DeviceRegistry registry);

  /// Los slots guardados.
  Future<SlotSet> slots();

  /// Guarda los slots.
  Future<void> saveSlots(SlotSet slots, {bool preservesProjection = false});

  /// Lee el llavero sin modificar el almacén.
  Future<SurpriseKeyring> readKeyring();

  /// Cambia el llavero dentro de su cola.
  Future<SurpriseKeyring> updateKeyring(
    SurpriseKeyring Function(SurpriseKeyring current) update,
  );

  /// La copia local del ámbito secreto de una persona.
  Future<FamilyDoc?> readScope(String personId);

  /// Guarda la copia local del ámbito secreto de una persona.
  Future<void> saveScope(
    String personId,
    FamilyDoc scope, {
    bool preservesProjection = false,
  });

  /// Borra la copia local del ámbito secreto de una persona.
  Future<void> deleteScope(String personId);

  /// El estado de la sincronización.
  Future<V2SyncState> readState();

  /// Guarda el estado de la sincronización.
  Future<void> saveState(V2SyncState state);

  /// Lo que guarda este móvil de la clave común (ADR 0005, B3): llavero,
  /// intención de reparto, revisión y bloqueo, o null si no hay. Lanza si
  /// está dañado.
  Future<CommonKeyState?> readCommonKeys();

  /// Lo guarda en una sola escritura atómica, en el almacén cifrado.
  Future<void> saveCommonKeys(CommonKeyState state);

  /// Si ya se ha guardado alguna vez la clave común (marca en el almacén
  /// seguro): sin ella, que falte el estado no es un primer arranque.
  Future<bool> commonKeysMarked();

  /// Pone esa marca.
  Future<void> markCommonKeys();

  /// La marca local irreversible del formato mínimo del común (ADR 0005,
  /// B4): 1 si no hay. Va aparte del documento y de [V2SyncState], así que
  /// ni una copia antigua ni un estado que se pierde la rebajan.
  Future<int> commonFormatFloor();

  /// Sube esa marca (nunca la baja).
  Future<void> raiseCommonFormatFloor(int format);

  /// Modo de clave autenticado y persistido para esta generación en RG 4
  /// (ADR 0011), o null si aún no se ha verificado.
  Future<CommonKeyMode?> commonKeyMode();

  /// El índice de los comunes remotos guardados aparte (sin fusionar). Lanza
  /// [CommonStateException] si no se puede leer.
  Future<List<RetainedCommon>> readRetainedCommons();

  /// Guarda el índice de los comunes retenidos.
  Future<void> saveRetainedCommons(List<RetainedCommon> retained);

  /// Los bytes de un común retenido (por su hash), o null.
  Future<Uint8List?> readRetainedBytes(String hash);

  /// Guarda los bytes de un común retenido, en su propio fichero.
  Future<void> saveRetainedBytes(String hash, Uint8List bytes);

  /// Borra los bytes de un común retenido.
  Future<void> deleteRetainedBytes(String hash);
}

/// Erases names only for explicit departures or verified revocations. Keep
/// even an empty tombstone: a delayed name must never revive a retired id.
Future<void> retireDeviceNames(
  SyncV2Local local,
  Iterable<String> deviceIds,
) async {
  final common = await local.common();
  // A tombstone would be stamped past what this phone's clock admits, and
  // handing it back would read as another phone running ahead. It waits.
  final newest = common.maxStamp;
  if (newest != null &&
      clock.now().millisecondsSinceEpoch < newest.eligibleAtMillis) {
    return;
  }
  var next = common;
  final nameClock = HlcClock(node: local.node, last: common.maxStamp);
  for (final id in deviceIds) {
    if (next.record(Collections.meta, 'device:$id')?.isDeleted == true) {
      continue;
    }
    next = next.delete(nameClock, Collections.meta, 'device:$id');
  }
  if (!identical(next, common)) {
    await local.mergeCommon(next, fromNode: local.node);
  }
}

/// El servidor ha servido una versión más vieja que una que este móvil ya
/// vio: o se ha vuelto atrás o alguien sirve un estado antiguo.
class V2RollbackException implements Exception {
  /// Crea el error.
  const V2RollbackException({required this.known, required this.served});

  /// La que conocía este móvil.
  final int known;

  /// La que ha servido.
  final int served;

  @override
  String toString() => 'V2RollbackException($served < $known)';
}

/// La lista ya no está en el servidor (se borró o caducó). Un `syncId` v2 no
/// se puede volver a crear.
class V2ListGoneException implements Exception {
  /// Crea el error.
  const V2ListGoneException();

  @override
  String toString() => 'V2ListGoneException';
}

class V2EpochCreationUnsupported implements Exception {
  const V2EpochCreationUnsupported();
}

/// Alguien de la familia ha revocado a este móvil (o usa su id con otras
/// claves): deja de publicar.
class V2RevokedException implements Exception {
  /// Crea el error.
  const V2RevokedException();

  @override
  String toString() => 'V2RevokedException';
}

/// Lo que ha pasado en una vuelta.
/// Lo que hay en el servidor en [V2SyncOutcome.version], byte a byte: lo
/// que se leyó (sin subir nada) o lo que se subió (ADR 0005, B7). El
/// anfitrión aprueba exactamente esto al emparejar.
class V2Published {
  /// Crea el estado.
  const V2Published({
    required this.common,
    required this.registry,
    required this.keyPackages,
    this.authenticatedLegacyCommon,
  });

  /// El común.
  final Uint8List common;

  /// The RG 1/2 document opened from [common] in the authenticated snapshot.
  final FamilyDoc? authenticatedLegacyCommon;

  /// El registro en JSON.
  final Object? registry;

  /// Los paquetes de claves.
  final List<Map<String, Object?>> keyPackages;
}

class V2SyncOutcome {
  /// Crea el resultado.
  const V2SyncOutcome({
    required this.version,
    required this.view,
    required this.hasOtherActiveCredential,
    required this.uploaded,
    required this.unbackedCredentials,
    this.departedDevices = const [],
    required this.frozenPeople,
    required this.publishedPeople,
    required this.rejectedSlots,
    this.renewSuggested = false,
    this.slotsFull = false,
    this.writerSlotsFull = false,
    this.legacySlotFull = false,
    this.morePending = false,
    this.unpublishedProtected = false,
    this.commonStatus,
    this.commonKid,
    this.commonReplaced = false,
    this.commonPackagesFull = false,
    this.commonCutover = CommonCutover.none,
    this.published,
    this.migrationStatus = SurpriseMigrationStatus.idle,
    this.remoteConfirmed = true,
    this.syncedDoc,
    this.commonCovered = false,
  });

  /// The local common this round finished with, already in the server except
  /// for what [remoteConfirmed] or [commonStatus] say. Null if the round could
  /// not compare it.
  final FamilyDoc? syncedDoc;

  /// The authenticated server snapshot covers the publishable local common,
  /// and the common is ready for departure without a pending decision.
  final bool commonCovered;

  final SurpriseMigrationStatus migrationStatus;

  /// Whether the current RG 4 projection has no visible edits by this device
  /// still awaiting confirmation from an authenticated GET. Null defers the
  /// check and preserves the previous confirmation state.
  final bool? remoteConfirmed;

  /// Lo que queda en el servidor en [version] (B7).
  final V2Published? published;

  /// Qué ha pasado con el corte al formato 2 del común en esta vuelta (B4).
  final CommonCutover commonCutover;

  /// Con la clave común por época: qué pasó con el común remoto.
  final RemoteCommonStatus? commonStatus;

  /// Con la clave común por época: `kid` del común que queda en el servidor
  /// (o del remoto, si no se ha subido), si es formato 2.
  final String? commonKid;

  /// Se ha sustituido un común remoto que no se podía abrir (falso, de un
  /// revocado o tras la espera); está guardado aparte.
  final bool commonReplaced;

  /// El reparto de la clave común no cabe en los límites del Worker: no se
  /// ha sustituido el común (contrapresión) y hay que renovar.
  final bool commonPackagesFull;

  /// Versión de la lista al terminar.
  final int version;

  /// El registro visto desde este móvil.
  final RegistryView view;

  /// Whether the merged snapshot contained another non-revoked credential.
  final bool hasOtherActiveCredential;

  /// Si se ha subido algo.
  final bool uploaded;

  /// Credenciales activas en el servidor que el registro de este móvil no
  /// respalda (ni son de la familia ni esperan aprobación): por ejemplo, una
  /// que aprobó un móvil revocado sin publicarla. La fase 3 las revoca.
  final List<String> unbackedCredentials;

  /// Móviles que el registro tiene activos pero cuya credencial ya está
  /// revocada en el servidor (salieron de la familia): la fase 3 pide
  /// revocarlos también en el registro. No se hace solo, porque `devices`
  /// lo dice el servidor.
  final List<String> departedDevices;

  /// Personas cuyas sorpresas tiene congeladas este móvil (hallazgo 2).
  final List<String> frozenPeople;

  /// Personas cuyo slot ha vuelto a sellar este móvil en esta vuelta.
  final List<String> publishedPeople;

  /// Slots que no han entrado (firma, escritor, época o revisión viejos).
  final int rejectedSlots;

  /// El servidor dice que esta generación ha cruzado un aviso
  /// (`capacity.renew`): conviene renovar antes del tope (fase 3).
  final bool renewSuggested;

  /// Algún slot propio nuevo no ha cabido porque la lista está llena: no se
  /// ha publicado y hay que renovar (revisión de seguridad, M2). También enciende
  /// [renewSuggested].
  final bool slotsFull;

  /// Algún slot propio nuevo no ha cabido porque este móvil ya tiene
  /// [kV2MaxSlotsPerWriter]. Renovar no lo arregla, así que no enciende
  /// [renewSuggested]; la interfaz lo enseñará aparte (lote 6).
  final bool writerSlotsFull;

  /// A protected legacy scope exceeded the size of its fixed-size slot.
  final bool legacySlotFull;

  /// Quedan slots o paquetes por publicar que no cupieron en este `PUT`:
  /// hay que dar otra vuelta.
  final bool morePending;
  final bool unpublishedProtected;
}

class _Restart implements Exception {
  const _Restart();
}

typedef _SlotSelection = ({
  List<V2SlotRef> missing,
  Map<String, int> versions,
  Map<String, IgnoredSlot> ignored,
  Map<String, int> webDone,
  Map<String, List<int>> webWait,
});

/// Conserva lo que este móvil puede abrir con la vista vigente. El llamante
/// mantiene el cerrojo de familia hasta guardar los slots o la revocación.
Future<void> preserveAcceptedSurprises({
  required SyncV2Local local,
  required RegistryView view,
  required SlotSet slots,
  SurpriseKeyring? keyring,
  Iterable<String>? people,
}) async {
  final entitled = (people ?? slots.people).where(view.selfEntitled).toList();
  if (entitled.isEmpty) return;
  final ring = keyring ?? await local.readKeyring();
  for (final person in entitled) {
    final opened = await openScope(
      personId: person,
      slots: slots,
      keyring: ring,
      view: view,
    );
    if (opened == null ||
        opened.doc.collections.values.every((r) => r.isEmpty)) {
      continue;
    }
    final saved = await local.readScope(person) ?? FamilyDoc.empty(view.listId);
    final merged = saved.merge(opened.doc);
    if (!saved.sameContents(merged)) await local.saveScope(person, merged);
  }
}

// La firma identifica la revisión concreta, incluso si hay dos slots con
// la misma revisión. La clave pública detecta cambios de ficha del escritor.
String? _preservationStamp(
  SealedSlot slot,
  RegistryView view,
  SurpriseKeyring keyring,
) {
  final h = slot.header;
  if (!view.selfEntitled(h.personId) ||
      h.epoch > view.epoch ||
      keyring.keyFor(h.personId, h.epoch, h.kid) == null) {
    return null;
  }
  final writer = view.entitled(h.writer, h.personId);
  if (writer == null) return null;
  return '${base64Encode(slot.signature)}${base64Encode(writer.signingKey)}';
}

Map<String, String?> _rememberVerifiedWebs(
  Map<String, String?> history,
  RegistryView view,
) => {
  for (final id in view.members)
    if (view.member(id) case final web? when web.kind == DeviceKind.web)
      id: encodeBase64Url(web.signingKey),
  ...history,
};

Future<Map<String, String?>> _snapshotWebHistory(
  Map<String, String?> history,
  RegistryView view,
  V2Snapshot snapshot,
) async {
  if (!snapshot.devices.any(
    (d) => d.role == 'web' && !history.containsKey(d.deviceId),
  )) {
    return history;
  }
  final eligibility = view.registry.withoutVouchesByDevices({
    for (final d in snapshot.devices)
      if (d.revoked && d.role == 'device') d.deviceId,
  });
  final trusted = identical(eligibility, view.registry)
      ? view
      : await eligibility.viewFor(
          me: view.me,
          mySigningKey: view.self.signingKey,
          livePeople: view.livePeople,
          rules: view.rules,
        );
  return _rememberVerifiedWebs(history, trusted);
}

/// Corta primero el acceso. Una caída deja la intención persistida y evita
/// publicar el registro hasta que otra vuelta pueda completar el corte.
Future<void> _retryPendingRevocations({
  required SyncV2Transport transport,
  required SyncV2Local local,
}) async {
  var state = await local.readState();
  // Antes de fusionar operaciones recuperadas: esa fusión también puede
  // podar la última ficha o aval de un huérfano conocido.
  final before = await (await local.registry()).viewFor(
    rules: identityRulesForCommonFormat(await local.commonFormatFloor()),
    me: local.identity.deviceId,
    mySigningKey: local.keys.publicKeys.signing,
    livePeople: livePeopleOf(await local.common()),
  );
  // Compatibilidad con las resoluciones sin respaldo guardadas antes de
  // separar las colas. Una revocación firmada conserva su carácter explícito.
  final legacyUnbacked = {
    for (final id in state.pendingRevocations)
      if (!before.revoked.contains(id) &&
          !state.revocationOperations.containsKey(id) &&
          (state.health?.unbackedCredentials.contains(id) ?? false))
        id,
  };
  state = state.copyWith(
    webRecoveryKeys:
        before.rules == IdentityRules.common4 && state.webRecoveryKeys == null
        ? _rememberVerifiedWebs(const {}, before)
        : null,
    knownMembers: {...state.knownMembers, ...before.everMembers},
    pendingRevocations: {...state.pendingRevocations}
      ..removeAll(legacyUnbacked),
    pendingUnbackedRevocations: {
      ...state.pendingUnbackedRevocations,
      ...legacyUnbacked,
    },
  );
  await local.saveState(state);
  final auth = V2Auth(
    syncId: local.identity.syncId,
    deviceId: local.identity.deviceId,
    credential: local.keys.serviceCredential,
  );
  int? expectedVersion;
  final webs = <String>{};
  if (before.rules == IdentityRules.common4 &&
      state.pendingRevocations.isNotEmpty) {
    final got = await transport.getList(auth);
    if (got is V2GetNotFound) throw const V2ListGoneException();
    if (got is! V2GetOk) {
      throw const SyncTransportException(SyncFailure.protocol, '304');
    }
    final snap = got.snapshot;
    expectedVersion = snap.version;
    if (state.version case final known? when snap.version < known) {
      throw V2RollbackException(known: known, served: snap.version);
    }
    if (snap.minCommonFormat != kCommonEnvelopeV4Version) {
      throw const EnvelopeAuthException('Common format floor moved backwards');
    }
    final remote = await DeviceRegistry.fromJsonVerified(
      snap.registry,
      anchor: before.anchor,
    );
    final registry = await (await local.registry()).merge(
      remote,
      anchor: before.anchor,
    );
    var retired = registry;
    for (final raw in state.revocationOperations.values) {
      retired = await retired.merge(
        await DeviceRegistry.fromJsonVerified(raw, anchor: before.anchor),
        anchor: before.anchor,
      );
    }
    Future<RegistryView> viewOf(DeviceRegistry registry) => registry.viewFor(
      me: auth.deviceId,
      mySigningKey: local.keys.publicKeys.signing,
      livePeople: before.livePeople,
      rules: before.rules,
    );
    final after = await viewOf(retired);
    for (final d in snap.devices) {
      if (d.role == 'web' &&
          (state.pendingRevocations.contains(d.deviceId) ||
              (!d.revoked &&
                  (state.pendingRevocations.contains(d.approvedBy) ||
                      after.explicitlyRevoked.contains(d.approvedBy))))) {
        webs.add(d.deviceId);
      }
    }
    // The local removal can already be installed after an offline attempt.
    // The verified remote registry still records the admission before the cut.
    final localRemovals = state.pendingRevocations.intersection(
      state.revocationOperations.keys.toSet(),
    );
    final admission = before.explicitlyRevoked.any(localRemovals.contains)
        ? await viewOf(
            remote.withoutVouchesByDevices(
              before.explicitlyRevoked.difference(localRemovals),
            ),
          )
        : await viewOf(registry);
    final history = await _snapshotWebHistory(
      state.webRecoveryKeys!,
      admission,
      snap,
    );
    state = state.copyWith(
      pendingRevocations: {...state.pendingRevocations, ...webs},
      webRecoveryKeys: history,
      revokedWebCredentials: {
        for (final d in snap.devices)
          if (d.role == 'web' && d.revoked) d.deviceId,
      },
    );
    await local.saveState(state);
    if (webs.isNotEmpty && snap.commonMode == CommonKeyMode.epoch.wireValue) {
      // The retiring mobile may be the only sender of this epoch key.
      // Import it while its package is verifiable. The normal RG 4 round
      // merges the common after the credential is cut.
      try {
        final header = peekCommonEnvelopeV4(
          snap.common,
          expectedMode: CommonKeyMode.epoch,
        );
        final signingKey = history[header.writer];
        if (webs.contains(header.writer) &&
            signingKey != null &&
            (await local.readCommonKeys())?.keyring.entry(header.epoch!.kid) ==
                null) {
          await CommonV2Cycle(local).openFull(
            snap.common,
            mode: CommonKeyMode.epoch,
            packages: snap.keyPackages,
            registry: admission.registry,
            view: admission,
            retiredWebSigningKey: decodeBase64Url(signingKey),
          );
        }
      } on EnvelopeException {
        // Other members can still provide the key after the withdrawal.
      }
    }
  }
  for (final id in [
    ...webs.toList()..sort(),
    ...state.pendingRevocations.difference(webs).toList()..sort(),
  ]) {
    int? version;
    for (var attempt = 0; ; attempt++) {
      try {
        version = await transport.revoke(auth, id, ifVersion: expectedVersion);
        if (state.version != null && version < state.version!) {
          throw V2RollbackException(known: state.version!, served: version);
        }
        break;
      } on V2RevokeStaleException {
        throw const _Restart();
      } on SyncTransportException catch (e) {
        // Solo una credencial desconocida confirmada por el Worker resuelve
        // el pendiente sin una revocación aceptada.
        if (e.failure == SyncFailure.protocol &&
            e.message == 'móvil desconocido') {
          break;
        }
        if (e.retryAfter != null ||
            attempt >= 2 ||
            (e.failure != SyncFailure.network &&
                e.failure != SyncFailure.server)) {
          rethrow;
        }
      }
    }
    expectedVersion = expectedVersion == null
        ? null
        : version ?? expectedVersion;
    state = state.copyWith(
      version: version,
      pendingRevocations: {...state.pendingRevocations}..remove(id),
      revokedWebCredentials: {if (version != null && webs.contains(id)) id},
    );
    await local.saveState(state);
  }
}

/// El ciclo v2. Una instancia por lista; no es reentrante (el controlador
/// pone las vueltas en fila).
/// Cómo acabó retirar un acceso sin respaldo, decidido dentro de la operación
/// con el registro verificado y la lista del servicio.
enum UnbackedRevocation {
  /// El servicio ha cortado el acceso.
  revoked,

  /// El servicio ya no lo tenía activo: no había nada que cortar.
  alreadyResolved,

  /// El acceso figura en el registro de la familia (o es de este móvil): no
  /// se corta.
  keptBecauseBacked,

  /// Nunca se corta porque este móvil ya conoció a ese móvil como miembro
  /// (puede haber salido del registro): no se corta.
  knownMember,
}

/// The first upload of a list, already on disk and not confirmed yet.
class _Creation {
  _Creation(
    this.bootstrap, {
    required this.cycle,
    required this.plan,
    required this.durable,
    required this.seen,
    required this.stamp,
    required this.replaceable,
  });

  V2SnapshotUpload bootstrap;
  final CommonV2Cycle? cycle;
  CommonPlan? plan;
  final RecoveryBootstrapLocal? durable;

  /// The latest date of another phone, and that of what is going up.
  final Hlc? seen;
  Hlc? stamp;

  /// Whether a smaller one can take its place if the server rejects its size.
  final bool replaceable;
}

class SyncV2Engine {
  /// Crea el ciclo.
  SyncV2Engine({
    required this.transport,
    this.lockedTransport,
    required this.local,
    this.maxRestarts = 3,
    this.commonV2Ready = kCommonV2Ready,
    this.readOnly = false,
    this.handoffWebCommon = false,
    this.onProjectionChange,
    this.onLegacyUpload,
    this.onConservationAfterUpload,
    this.onSnapshotPrepared,
    this.withinLock,
    this.withinRoundLock,
    this._slotBatchLimit = kV2MaxSlotsPerPut,
    this.onSlotBatchReduced,
    this.delayMigration = Future<void>.delayed,
    SurpriseMigrationConservation? migrationConservation,
  }) : _migrationConservation =
           migrationConservation ?? SurpriseMigrationConservation(),
       assert(withinLock == null || withinRoundLock == null);

  /// La API v2.
  final SyncV2Transport transport;
  final SyncV2Transport? lockedTransport;

  /// Lo local.
  final SyncV2Local local;

  /// Cuántas veces se empieza de nuevo tras un `412` en una vuelta.
  final int maxRestarts;

  /// Si este móvil anuncia el formato 2 del común y puede empezar el corte
  /// (B4). Por defecto [kCommonV2Ready]; las pruebas lo encienden. Seguir un
  /// corte que ya está hecho no depende de esto.
  final bool commonV2Ready;

  /// Recovery and retirement use the same signature/key/slot checks,
  /// stopping before revocations, rotation, reconciliation or publication.
  final bool readOnly;

  /// Publishes an authenticated mobile common before this phone leaves.
  final bool handoffWebCommon;

  /// Signals changed projection inputs before the snapshot is applied.
  final void Function(ProjectionChange change)? onProjectionChange;

  /// Signals a legacy list upload before sending the prepared write.
  final void Function()? onLegacyUpload;

  /// Publishes the confirmation before starting follow-up conservation.
  final void Function()? onConservationAfterUpload;

  /// Records the durable local revision before releasing the prepared snapshot.
  final Future<void> Function()? onSnapshotPrepared;

  /// The app validates its current generation whenever it enters this lock.
  /// Isolated callers (such as recovery) already own their local stores.
  final Future<T> Function<T>(Future<T> Function())? withinLock;

  /// Pairing and removal serialize each full attempt with the family.
  final Future<T> Function<T>(Future<T> Function())? withinRoundLock;

  /// Remembers the smaller batch for the next round in the same session.
  final void Function(int)? onSlotBatchReduced;
  int _slotBatchLimit;

  /// Wait between legacy migration rounds, outside the family lock.
  final Future<void> Function(Duration) delayMigration;
  static final _migrationJitter = Random();
  final SurpriseMigrationConservation _migrationConservation;
  bool _waitingOnOtherCapability = false;
  bool _conservationRequested = false;

  Future<T> _runLocked<T>(Future<T> Function() action) =>
      withinLock?.call(action) ?? action();

  Future<T> _betweenRounds<T>(Future<T> Function() action) =>
      withinRoundLock?.call(action) ?? _runLocked(action);

  void _noteRevoked() {
    if (local case final V2RevocationObserver observer) observer.noteRevoked();
  }

  /// Cómo acabó cada intención de retirar un acceso sin respaldo en la
  /// última vuelta que la procesó.
  final Map<String, UnbackedRevocation> unbackedOutcomes = {};

  V2Auth get _auth => V2Auth(
    syncId: local.identity.syncId,
    deviceId: local.identity.deviceId,
    credential: local.keys.serviceCredential,
  );

  /// Slots bajados en una vuelta que no terminó (por ejemplo, un `429` a
  /// mitad de una lista de 128 en frío; el Worker admite 120 peticiones por
  /// minuto y credencial): la vuelta siguiente no los vuelve a pedir. Pasan
  /// las mismas comprobaciones que uno recién bajado, y se vacía al aplicar
  /// la instantánea de esa lista. Son de la familia abierta: los comparten
  /// los motores que crea y se olvidan al cerrarla.
  Map<String, Uint8List> get _pendingSlots =>
      local.session.pendingSlotDownloads;

  RegistryAnchor get _anchor => RegistryAnchor(
    deviceId: local.identity.deviceId,
    signingKey: local.keys.publicKeys.signing,
  );

  /// Crea la lista en el servidor con lo de este móvil (solo su ficha, sin
  /// slots), si todavía no existe. Idempotente.
  ///
  /// Con el formato 2 (el interruptor o la marca irreversible, B4) la lista
  /// nace en formato 2 con `minCommonFormat: 2` y, si el servidor la acepta,
  /// se pone la marca: es el arranque seguro que comparte la renovación
  /// (lote 4, [CommonV2Bootstrap]).
  ///
  /// With [withinLock] the family is only held to prepare the upload and to
  /// write its answer: an edit does not wait for the server. The exact request
  /// is on disk before it is sent, so what happens meanwhile finds the same as
  /// after a lost answer.
  Future<void> ensureCreated({bool inviteCopy = false}) async {
    try {
      if (transport.hasServiceClock && transport.serverNow == null) {
        final state = await _runLocked(local.readState);
        if (!state.created) await transport.getList(_auth);
      }
      final creation = await _runLocked(
        () => _prepareCreation(inviteCopy: inviteCopy),
      );
      if (creation != null) await _create(creation);
    } on V2ForbiddenException catch (e) {
      if (e.code != 'credential_replaced') rethrow;
      if (local case final RecoverySyncLocal recovery) {
        await _runLocked(recovery.markSyncTransferred);
      }
      throw const V2TransferredException();
    }
  }

  /// What has to be sent for the list to exist; null if it already does.
  Future<_Creation?> _prepareCreation({required bool inviteCopy}) async {
    if (readOnly) throw StateError('read-only recovery');
    if (local case final RecoverySyncLocal recovery) {
      await recovery.assertSyncWritable();
    }
    var state = await local.readState();
    final durable = local is RecoveryBootstrapLocal
        ? local as RecoveryBootstrapLocal
        : null;
    if (state.created && state.version != null) {
      await _clearCreationIntent(durable);
      return null;
    }
    if (local case final ProtectionSyncLocal protection when !state.created) {
      await protection.reconcileProtectionBeforePublish();
      state = await local.readState();
    }
    // Older versions set created on a 412 without confirming a version.
    // Replay the saved request if that creation is still pending.
    final previous = state.createSent || state.created
        ? await durable?.readRecoveryBootstrap()
        : null;
    if (state.created && previous == null) return null;
    final floor = await local.commonFormatFloor();
    if (floor > kCommonEnvelopeV4Version) throw _laterFloor;
    if (!state.commonFormatV2 && floor == kCommonFormatLatest) {
      state = state.copyWith(commonFormatV2: true);
      await local.saveState(state);
    }
    // Until createSent is durable, the signed registry, invite and format
    // may all have changed. Once sent, replay the exact saved body.
    final full =
        floor == kCommonEnvelopeV4Version ||
        previous?.minCommonFormat == kCommonEnvelopeV4Version;
    if (full) {
      if (await local.commonKeyMode() == CommonKeyMode.epoch) {
        throw const V2EpochCreationUnsupported();
      }
      final migration = local;
      if (migration is! SurpriseMigrationLocal ||
          !SurpriseMigration.accepted(
            migration,
            await migration.readMigrationJournal(),
          )) {
        throw const SurpriseMigrationNoticeRequired();
      }
    }
    final cycle = !full && state.commonFormatV2 ? CommonV2Cycle(local) : null;
    CommonPlan? plan;
    var bootstrap = previous;
    if (bootstrap == null) {
      (bootstrap, plan) = await _prepareCreate(
        cycle,
        inviteCopy: inviteCopy,
        full: full,
      );
      await durable?.saveRecoveryBootstrap(bootstrap);
    }
    final seen = SyncUploadClockException.seenStamp(
      await local.common(),
      local.node,
    );
    final stamp = await _creationStamp(bootstrap);
    // Keep an unsent preparation replaceable if the clock prevents the PUT.
    if (!state.createSent) {
      transport.checkPhoneUploadStamp(stamp, seen: seen);
      state = state.copyWith(createSent: true);
      await local.saveState(state);
    }
    return _Creation(
      bootstrap,
      cycle: cycle,
      plan: plan,
      durable: durable,
      seen: seen,
      stamp: stamp,
      // Older versions journaled the full upload before checking its size.
      replaceable:
          !full &&
          previous != null &&
          previous.createBytes(_auth.deviceId) > kV2MaxCreateBytes,
    );
  }

  Future<void> _create(_Creation creation) async {
    Future<bool> readExisting() async {
      final got = await transport.getList(_auth);
      if (got is! V2GetOk) return false;
      await _runLocked(() async {
        if (await _alreadyCreated(creation)) return;
        await _finishCreate(null, got, creation);
      });
      return true;
    }

    try {
      transport.checkPhoneUploadStamp(creation.stamp, seen: creation.seen);
    } on SyncUploadClockException {
      // A replay can still confirm a list created before this wait.
      if (await readExisting()) return;
      rethrow;
    }
    V2WriteResult result;
    try {
      result = await transport.createList(_auth, creation.bootstrap);
    } on SyncTransportException catch (e) {
      // Replace it only after the Worker definitively rejected those bytes.
      if (!creation.replaceable ||
          e.failure != SyncFailure.tooLarge ||
          e.message != 'too_large') {
        rethrow;
      }
      final pending = await _runLocked(() async {
        if (await _alreadyCreated(creation)) return false;
        final (bootstrap, plan) = await _prepareCreate(
          creation.cycle,
          inviteCopy: creation.bootstrap.inviteCopy,
          empty: true,
        );
        await creation.durable!.saveRecoveryBootstrap(bootstrap);
        creation
          ..bootstrap = bootstrap
          ..stamp = await _creationStamp(bootstrap)
          ..plan = plan;
        return true;
      });
      if (!pending) return;
      transport.checkPhoneUploadStamp(creation.stamp, seen: creation.seen);
      result = await transport.createList(_auth, creation.bootstrap);
    }
    if (result is V2WriteNotFound) throw const V2ListGoneException();
    // A 412, and a list of format 4, are confirmed with what is there.
    final existing =
        result is V2WriteStale ||
            creation.bootstrap.minCommonFormat == kCommonEnvelopeV4Version
        ? await transport.getList(_auth)
        : null;
    await _runLocked(() async {
      if (await _alreadyCreated(creation)) return;
      await _finishCreate(result, existing, creation);
    });
  }

  /// A pairing finished the same creation while this one was on its way.
  Future<bool> _alreadyCreated(_Creation creation) async {
    final state = await local.readState();
    if (!state.created || state.version == null) return false;
    await _clearCreationIntent(creation.durable);
    return true;
  }

  Future<Hlc?> _creationStamp(V2SnapshotUpload body) async {
    final bytes = body.common;
    if (body.minCommonFormat == kCommonEnvelopeV4Version) {
      final opened = await openCommonEnvelopeV4Simple(
        bytes,
        expectedListId: local.identity.listId,
        expectedSyncId: local.identity.syncId,
        familyKey: local.familyKey,
        purpose: FamilyDocPurpose.sync,
      );
      return opened.doc.maxStamp;
    }
    if (isFamilyEnvelope(bytes)) {
      final keys = await local.readCommonKeys();
      if (keys == null) {
        throw const EnvelopeMissingKeyException('Creation key unavailable');
      }
      final opened = await openFamilyEnvelope(
        bytes,
        expectedListId: local.identity.listId,
        expectedSyncId: local.identity.syncId,
        resolveWriter: (writer, _) =>
            writer == local.identity.deviceId ? _anchor.signingKey : null,
        keyring: keys.keyring,
      );
      return opened.doc.maxStamp;
    }
    final opened = await open(
      bytes,
      key: local.familyKey,
      expectedListId: local.identity.listId,
    );
    return FamilyDoc.fromJson(opened.doc).maxStamp;
  }

  Future<(V2SnapshotUpload, CommonPlan?)> _prepareCreate(
    CommonV2Cycle? cycle, {
    required bool inviteCopy,
    bool empty = false,
    bool full = false,
  }) async {
    final registry = await local.registry();
    final localCommon = await local.common();
    if (full) {
      final bootstrap = V2SnapshotUpload(
        common: await SurpriseMigration.sealSimple(
          local,
          localCommon,
          revision: 1,
        ),
        registry: registry.toJson(),
        keyPackages: const [],
        minCommonFormat: kCommonEnvelopeV4Version,
        inviteCopy: inviteCopy,
      );
      checkFullCreateSize(
        migrationWireBytes(bootstrap, deviceId: _auth.deviceId),
      );
      return (bootstrap, null);
    }
    final createView = await registry.viewFor(
      rules: IdentityRules.legacy,
      me: local.identity.deviceId,
      mySigningKey: local.keys.publicKeys.signing,
      livePeople: livePeopleOf(localCommon),
    );
    // Con la clave común por época, el común nace sellado con una candidata
    // guardada antes (y repartida a quien ya esté en el registro).
    final registryJson = registry.toJson();
    Future<(V2SnapshotUpload, CommonPlan?)> sealCreate(FamilyDoc doc) async {
      final plan = await cycle?.prepare(
        const CommonReceived(status: RemoteCommonStatus.empty),
        serverCommon: Uint8List(0),
        serverPackages: const [],
        common: doc,
        view: createView,
        registry: registry,
      );
      final bytes = plan?.common ?? await _seal(doc);
      return (
        V2SnapshotUpload(
          common: bytes,
          registry: registryJson,
          keyPackages: plan?.mandatory ?? const [],
          minCommonFormat: isFamilyEnvelope(bytes) ? kCommonFormatLatest : null,
          inviteCopy: inviteCopy,
        ),
        plan,
      );
    }

    if (!empty) {
      // Solo el común publicable sale: sin los regalos públicos tardíos de una
      // persona protegida que este móvil aún no ha podido pasar al bloque
      // secreto (revisión de seguridad del lote 6, 1).
      final common = publishableCommon(
        common: localCommon,
        slots: await local.slots(),
        keyring: await local.readKeyring(),
        view: createView,
      );
      final full = await sealCreate(common);
      if (full.$1.createBytes(_auth.deviceId) <= kV2MaxCreateBytes) return full;
    }
    // The usual conditional sync publishes the local document and slots
    // after creation. The seed retains the registry and common format.
    final seed = await sealCreate(FamilyDoc.empty(local.identity.listId));
    if (seed.$1.createBytes(_auth.deviceId) > kV2MaxCreateBytes) {
      throw const SyncTransportException(SyncFailure.tooLarge, 'too_large');
    }
    return seed;
  }

  Future<void> _finishCreate(
    V2WriteResult? result,
    V2GetResult? existing,
    _Creation creation,
  ) async {
    final bootstrap = creation.bootstrap;
    // Read again: the family was free while the request was on its way.
    var state = await local.readState();
    if (existing != null) {
      state = await _confirmExistingCreation(existing, state, bootstrap);
    } else {
      if (bootstrap.minCommonFormat == kCommonFormatLatest) {
        await creation.cycle?.accepted(creation.plan, bootstrap.keyPackages);
        state = await CommonV2Bootstrap.finish(local);
      }
      state = state.copyWith(
        created: true,
        version: (result as V2WriteOk).version,
      );
    }
    await local.saveState(state);
    await _clearCreationIntent(creation.durable);
  }

  Future<V2SyncState> _confirmExistingCreation(
    V2GetResult got,
    V2SyncState state,
    V2SnapshotUpload bootstrap,
  ) async {
    final snap = got is V2GetOk ? got.snapshot : null;
    if (snap == null) {
      // The 412 may have come from an intermediary. Keep retrying this
      // creation even if the subsequent authenticated GET finds no list.
      throw const SyncTransportException(
        SyncFailure.server,
        'creación sin confirmar',
      );
    }
    final known = state.version;
    if (known != null && snap.version < known) {
      throw V2RollbackException(known: known, served: snap.version);
    }
    _requireSnapshotFormat(snap.minCommonFormat);
    const invalid = SyncTransportException(
      SyncFailure.protocol,
      'creación sin confirmar',
    );
    final floor = await local.commonFormatFloor();
    final full = snap.minCommonFormat == kCommonEnvelopeV4Version;
    final format2 = snap.minCommonFormat == kCommonFormatLatest;
    if (snap.version < 1 ||
        activeCredential(snap.devices, _auth.deviceId)?.role != 'device' ||
        snap.minCommonFormat < (bootstrap.minCommonFormat ?? 1) ||
        snap.minCommonFormat < floor ||
        (!full && isFamilyEnvelope(snap.common) != format2)) {
      throw invalid;
    }

    final previous = await local.registry();
    final DeviceRegistry registry;
    final RegistryView view;
    try {
      final remote = await DeviceRegistry.fromJsonVerified(
        snap.registry,
        anchor: _anchor,
      );
      if (remote.listId != local.identity.listId) throw invalid;
      final livePeople = livePeopleOf(await local.common());
      final rules = identityRulesForCommonFormat(floor);
      final remoteView = await remote.viewFor(
        rules: rules,
        me: _auth.deviceId,
        mySigningKey: _anchor.signingKey,
        livePeople: livePeople,
      );
      if (remoteView.revokedByOthers) throw const V2RevokedException();
      registry = await previous.merge(remote, anchor: _anchor);
      view = await registry.viewFor(
        rules: rules,
        me: _auth.deviceId,
        mySigningKey: _anchor.signingKey,
        livePeople: livePeople,
      );
      if (view.revokedByOthers) throw const V2RevokedException();
    } on RegistryException {
      throw invalid;
    }

    if (!previous.sameAs(registry)) {
      onProjectionChange?.call(ProjectionChange.access);
    }
    if (full) {
      final migrationLocal = local;
      if (migrationLocal is! SurpriseMigrationLocal) {
        throw invalid;
      }
      final migration = SurpriseMigration(
        local: migrationLocal,
        transport: transport,
        auth: _auth,
        snapshot: snap,
        registry: registry,
        view: view,
      );
      final opened = await migration.openConfirmed(
        expected: bootstrap.minCommonFormat == kCommonEnvelopeV4Version
            ? CommonKeyMode.simple
            : null,
      );
      HlcClock.checkDrift(
        opened.doc.maxStamp,
        nowMillis: clock.now().millisecondsSinceEpoch,
      );
      final verifiedView = floor == kCommonEnvelopeV4Version
          ? view
          : await registry.viewFor(
              rules: identityRulesForCommonFormat(
                max(floor, opened.header.version),
              ),
              me: _auth.deviceId,
              mySigningKey: _anchor.signingKey,
              livePeople: livePeopleOf(opened.doc),
            );
      if (!verifiedView.selfApproved || verifiedView.revokedByOthers) {
        throw invalid;
      }
      await migrationLocal.saveCommonKeyMode(opened.header.mode);
      await local.raiseCommonFormatFloor(kCommonEnvelopeV4Version);
      await local.mergeCommon(opened.doc, fromNode: opened.header.writer);
    } else if (format2) {
      final cycle = CommonV2Cycle(local);
      final now = clock.now().millisecondsSinceEpoch;
      final received = await cycle.receive(
        remote: snap.common,
        packages: snap.keyPackages,
        registry: registry,
        view: view,
        round: encodeBase64Url(secureRandomBytes(12)),
        nowMillis: now,
      );
      if (received.status != RemoteCommonStatus.opened) throw invalid;
      if (bootstrap.minCommonFormat == null &&
          !await cycle.importLegacyKey(view, local.familyKey)) {
        throw invalid;
      }
      await cycle.accepted(null, snap.keyPackages);
      state = await CommonV2Bootstrap.finish(local);
    } else {
      try {
        final opened = await open(
          snap.common,
          key: local.familyKey,
          expectedListId: local.identity.listId,
        );
        final doc = FamilyDoc.fromJson(opened.doc);
        if (syncProtocolOf(doc) == null) throw invalid;
        HlcClock.checkDrift(
          doc.maxStamp,
          nowMillis: clock.now().millisecondsSinceEpoch,
        );
        await local.mergeCommon(doc, fromNode: opened.header.fromNode);
      } on FormatException {
        throw invalid;
      }
    }
    await local.saveRegistry(registry);
    return state.copyWith(
      created: true,
      version: snap.version,
      knownMembers: {...state.knownMembers, ...view.everMembers},
    );
  }

  Future<void> _clearCreationIntent(RecoveryBootstrapLocal? durable) async {
    try {
      await durable?.clearRecoveryBootstrap();
    } on Object {
      // The confirmed state is durable. Try deleting again on the next call.
    }
  }

  static const _laterFloor = V2CommonUpdateRequired(
    'este móvil ya usa un formato posterior del común: hay que actualizar la '
    'app',
  );

  static void _requireSnapshotFormat(int format) {
    if (!const {
      kSimpleEnvelopeVersion,
      kCommonFormatLatest,
      kCommonEnvelopeV4Version,
    }.contains(format)) {
      throw const V2CommonUpdateRequired(
        'la familia usa un formato posterior del común: hay que actualizar '
        'la app',
      );
    }
  }

  /// Una vuelta: lee la instantánea entera, reconcilia y, si hay algo que
  /// subir, sube con `If-Match`. Con `412` empieza otra vez (como mucho
  /// [maxRestarts]).
  Future<V2SyncOutcome>? _syncInFlight;

  Future<V2SyncOutcome> sync() =>
      _syncInFlight ??= _sync().whenComplete(() => _syncInFlight = null);

  /// Authenticates and saves this snapshot before its conditional deletion.
  /// Call under the family lock. False means the manifest changed mid-merge.
  Future<bool> mergeSnapshotForRetirement(V2Snapshot snapshot) async {
    assert(readOnly);
    try {
      await _once(encodeBase64Url(secureRandomBytes(12)), snapshot: snapshot);
      return true;
    } on _Restart {
      return false;
    }
  }

  Future<V2SyncOutcome> _sync() async {
    _waitingOnOtherCapability = false;
    // Una vuelta para el bloqueo del común (B3): los reintentos tras `412`
    // no cuentan como vueltas nuevas.
    final round = encodeBase64Url(secureRandomBytes(12));
    var attempt = 0;
    var migrationProgress = 0;
    const maxConservationPasses = 2;
    var conservationPasses = 0;
    for (;;) {
      try {
        _conservationRequested = false;
        Future<V2SyncOutcome> once() =>
            _once(round, conserveWhileWaiting: conservationPasses != 0);
        final outcome = await (withinRoundLock?.call(once) ?? once());
        if (!_conservationRequested) return outcome;
        if (conservationPasses == maxConservationPasses) {
          _migrationConservation.invalidate();
          return outcome;
        }
        if (outcome.uploaded) onConservationAfterUpload?.call();
        // The legacy PUT can advance the ETag. Start with a fresh snapshot
        // before any migration request, even when the legacy round was read-only.
        conservationPasses++;
        attempt = 0;
      } on V2RevokedException {
        _noteRevoked();
        await _betweenRounds(() => _rememberServiceFailure(revoked: true));
        rethrow;
      } on V2GenerationFullException {
        await _betweenRounds(() => _rememberServiceFailure(renew: true));
        rethrow;
      } on V2ForbiddenException catch (e) {
        if (e.code == 'revoked') {
          _noteRevoked();
          await _betweenRounds(() => _rememberServiceFailure(revoked: true));
          throw const V2RevokedException();
        }
        if (e.code == 'credential_replaced' && !readOnly) {
          if (local case final RecoverySyncLocal recovery) {
            await _betweenRounds(recovery.markSyncTransferred);
          }
          throw const V2TransferredException();
        }
        rethrow;
      } on Exception catch (error) {
        if (error is! SurpriseMigrationRetry && error is! _Restart) rethrow;
        if (error is SurpriseMigrationRetry && error.pace) {
          await _delayMigrationRound();
          _migrationConservation.finishPacing();
          continue;
        }
        if (error is SurpriseMigrationRetry &&
            error.staleWrite &&
            conservationPasses != 0 &&
            _waitingOnOtherCapability &&
            _migrationConservation.pacingPending) {
          // A stale conservation write consumed its turn even if it did not
          // advance the ETag. Pace before reading the next snapshot.
          await _delayMigrationRound();
          _migrationConservation.finishPacing();
        } else if (!readOnly &&
            !_waitingOnOtherCapability &&
            await _betweenRounds(
              () async =>
                  await local.commonFormatFloor() < kCommonEnvelopeV4Version &&
                  (error is SurpriseMigrationRetry ||
                      await _migrationAccepted()),
            )) {
          // A legacy round may write once. Leave headroom under the shared
          // list budget when three phones are preparing the same cut.
          await _delayMigrationRound();
        }
        if (error is SurpriseMigrationRetry &&
            error.progress &&
            migrationProgress++ < 128) {
          attempt = 0;
          continue;
        }
        if (attempt++ >= maxRestarts) {
          throw const SyncTransportException(
            SyncFailure.server,
            'la lista cambia demasiado deprisa',
          );
        }
      }
    }
  }

  Future<void> _delayMigrationRound() => delayMigration(
    Duration(milliseconds: 4000 + _migrationJitter.nextInt(501)),
  );

  Future<bool> _migrationAccepted() async {
    final workspace = local;
    return workspace is SurpriseMigrationLocal &&
        SurpriseMigration.accepted(
          workspace,
          await workspace.readMigrationJournal(),
        );
  }

  Future<void> _rememberServiceFailure({
    bool revoked = false,
    bool renew = false,
  }) async {
    final state = await local.readState();
    final previous = state.health;
    await local.saveState(
      state.copyWith(
        health: V2Health(
          unbackedCredentials: previous?.unbackedCredentials ?? const [],
          departedDevices: previous?.departedDevices ?? const [],
          activePhones: previous?.activePhones ?? const [],
          revokedByOthers: revoked || (previous?.revokedByOthers ?? false),
          renewSuggested: renew || (previous?.renewSuggested ?? false),
          writerSlotsFull: previous?.writerSlotsFull ?? false,
          commonBlocked: previous?.commonBlocked ?? false,
          commonBlockedWriter: previous?.commonBlockedWriter,
          commonPendingWriter: previous?.commonPendingWriter,
          commonUnshared: previous?.commonUnshared ?? false,
          sharedOwnStamp: previous?.sharedOwnStamp,
          commonPackagesFull: previous?.commonPackagesFull ?? false,
          commonKeyringFull: previous?.commonKeyringFull ?? false,
          retainedCommons: previous?.retainedCommons ?? 0,
          formatPendingDevices: previous?.formatPendingDevices ?? const [],
          selfFormatPending: previous?.selfFormatPending ?? false,
        ),
      ),
    );
  }

  Future<Uint8List> _seal(FamilyDoc doc) => runTask(
    taskWith(
      (doc, local.identity.listId, local.node, local.familyKey),
      (input) => sealFamilyDoc(
        doc: input.$1,
        listId: input.$2,
        fromNode: input.$3,
        at: input.$1.maxStamp?.pack() ?? '',
        key: input.$4,
      ),
    ),
  );

  Future<void> _retryPendingUnbackedRevocations() async {
    final transport = lockedTransport ?? this.transport;
    final pending = (await local.readState()).pendingUnbackedRevocations;
    for (final id in pending.toList()..sort()) {
      var failures = 0;
      var stale = 0;
      while (true) {
        try {
          var state = await local.readState();
          final got = await transport.getList(_auth);
          if (got is V2GetNotFound) throw const V2ListGoneException();
          if (got is! V2GetOk) {
            throw const SyncTransportException(SyncFailure.protocol, '304');
          }
          final snap = got.snapshot;
          if (state.version != null && snap.version < state.version!) {
            throw V2RollbackException(
              known: state.version!,
              served: snap.version,
            );
          }
          _requireSnapshotFormat(snap.minCommonFormat);
          final floor = await local.commonFormatFloor();
          if (floor > kCommonEnvelopeV4Version) throw _laterFloor;
          if (floor == kCommonEnvelopeV4Version &&
              snap.minCommonFormat < floor) {
            throw const EnvelopeAuthException(
              'Common format floor moved backwards',
            );
          }
          // Defer this irreversible decision until the first RG 4 common
          // has been authenticated and its floor persisted by the sync round.
          if (snap.minCommonFormat == kCommonEnvelopeV4Version &&
              floor < snap.minCommonFormat) {
            return;
          }
          final livePeople = livePeopleOf(await local.common());
          final before = await local.registry();
          final beforeView = await before.viewFor(
            rules: identityRulesForCommonFormat(floor),
            me: _auth.deviceId,
            mySigningKey: local.keys.publicKeys.signing,
            livePeople: livePeople,
          );
          final DeviceRegistry remote;
          try {
            remote = await DeviceRegistry.fromJsonVerified(
              snap.registry,
              anchor: _anchor,
            );
          } on RegistryException {
            throw const SyncTransportException(
              SyncFailure.protocol,
              'registro no válido',
            );
          }
          final registry = await before.merge(remote, anchor: _anchor);
          final view = await registry.viewFor(
            rules: identityRulesForCommonFormat(floor),
            me: _auth.deviceId,
            mySigningKey: local.keys.publicKeys.signing,
            livePeople: livePeople,
          );
          if (view.revokedByOthers) _noteRevoked();
          if (!before.sameAs(registry)) {
            onProjectionChange?.call(ProjectionChange.access);
            await _preserveUncopiedSlots(
              await local.slots(),
              beforeView,
              state,
            );
          }
          await local.saveRegistry(registry);
          if (view.revokedByOthers) throw const V2RevokedException();
          state = state.copyWith(
            version: snap.version,
            knownMembers: {
              ...state.knownMembers,
              ...beforeView.everMembers,
              ...view.everMembers,
            },
          );
          await local.saveState(state);
          final registryBacked = id == view.me || view.device(id) != null;
          final known = state.knownMembers.contains(id);
          final active = snap.devices.any(
            (d) => d.deviceId == id && !d.revoked,
          );
          var outcome = UnbackedRevocation.alreadyResolved;
          if (registryBacked) {
            outcome = UnbackedRevocation.keptBecauseBacked;
          } else if (known) {
            outcome = UnbackedRevocation.knownMember;
          } else if (active) {
            // Condicional (B2): solo si la lista sigue en la versión que se
            // acaba de verificar. Con `412` se vuelve al GET y se decide de
            // nuevo: el respaldo pudo publicarse entre este GET y el POST.
            final version = await transport.revoke(
              _auth,
              id,
              ifVersion: snap.version,
            );
            if (version < snap.version) {
              throw V2RollbackException(known: snap.version, served: version);
            }
            state = state.copyWith(version: version);
            outcome = UnbackedRevocation.revoked;
          }
          await local.saveState(
            state.copyWith(
              pendingUnbackedRevocations: {...state.pendingUnbackedRevocations}
                ..remove(id),
            ),
          );
          unbackedOutcomes[id] = outcome;
          break;
        } on V2RevokeStaleException {
          // No se ha revocado nada. Si la lista no se está quieta, la
          // intención queda pendiente y la vuelta sigue (revisión de seguridad, B1): mejor
          // una credencial sin respaldo viva un rato que cortar una
          // respaldada. No hay escape incondicional.
          if (++stale > maxRestarts) break;
        } on SyncTransportException catch (e) {
          if (e.retryAfter != null ||
              failures++ >= 2 ||
              (e.failure != SyncFailure.network &&
                  e.failure != SyncFailure.server)) {
            rethrow;
          }
          // También un reintento dentro de la misma vuelta vuelve al GET.
        }
      }
    }
  }

  Future<Map<String, String>> _preserveChangedSlots({
    required SlotSet slots,
    required RegistryView view,
    required SurpriseKeyring keyring,
    required Map<String, String> previous,
    SlotSet? onlyDisplacedBy,
  }) async {
    final inspected = <String, String>{};
    final people = <String>{};
    for (final slot in slots.all) {
      final h = slot.header;
      if (onlyDisplacedBy != null &&
          identical(slot, onlyDisplacedBy.slotOf(h.personId, h.writer))) {
        continue;
      }
      final stamp = _preservationStamp(slot, view, keyring);
      if (stamp == null) continue;
      final id = '${h.personId}/${h.writer}';
      inspected[id] = stamp;
      if (stamp != previous[id]) people.add(h.personId);
    }
    await preserveAcceptedSurprises(
      local: local,
      view: view,
      slots: slots,
      keyring: keyring,
      people: people,
    );
    return inspected;
  }

  /// The registry is about to change. Copies what the slots on disk still open
  /// with [view], while their writers count: the ones that [_saveFetchedSlots]
  /// left have no other copy here, because making it then would change the
  /// inventory of the cut being prepared. After the cut slots hold nothing.
  Future<void> _preserveUncopiedSlots(
    SlotSet slots,
    RegistryView view,
    V2SyncState state,
  ) async {
    if (view.rules == IdentityRules.common4) return;
    await _preserveChangedSlots(
      slots: slots,
      view: view,
      keyring: await local.readKeyring(),
      previous: state.preservedDiskSlots ?? const {},
    );
  }

  /// Saves the slots of a round that stops while it prepares the RG 4 cut.
  Future<void> _saveFetchedSlots(
    List<SealedSlot> fetched,
    SlotSet saved,
    RegistryView view,
    V2SyncState state,
    Map<String, SealedSlot> confirmed,
    Map<String, int> versions,
  ) async {
    final (merged, _) = await saved.merge([
      for (final slot in fetched)
        if (view.device(slot.header.writer)?.kind != DeviceKind.web &&
            slot.header.revision >=
                (state.minSlotRevisions['${slot.header.personId}/'
                        '${slot.header.writer}'] ??
                    0))
          slot,
    ], view: view);
    if (!saved.sameAs(merged)) {
      // A displaced slot can hold the only copy of a gift.
      await _preserveChangedSlots(
        slots: saved,
        view: view,
        keyring: await local.readKeyring(),
        previous: state.preservedDiskSlots ?? const {},
        onlyDisplacedBy: merged,
      );
      await local.saveSlots(merged);
    }
    final savedVersions = {...state.slotVersions};
    final savedSignatures = {...state.slotSignatures};
    var changed = false;
    for (final entry in confirmed.entries) {
      final signature = base64Encode(entry.value.signature);
      final version = versions[entry.key]!;
      if (savedVersions[entry.key] == version &&
          savedSignatures[entry.key] == signature) {
        continue;
      }
      final h = entry.value.header;
      final disk = merged.slotOf(h.personId, h.writer);
      if (disk == null ||
          view.relayable(h.writer, h.personId) == null ||
          h.revision < (state.minSlotRevisions[entry.key] ?? 0) ||
          !constantTimeEquals(disk.signature, entry.value.signature)) {
        continue;
      }
      savedVersions[entry.key] = version;
      savedSignatures[entry.key] = signature;
      changed = true;
    }
    if (changed) {
      await local.saveState(
        state.copyWith(
          slotVersions: savedVersions,
          slotSignatures: savedSignatures,
        ),
      );
    }
  }

  Future<void> _finishLocalRevocations() async {
    final state = await local.readState();
    // Conserva también los slots de 1.0.9 antes de aplicar la declaración
    // local. Si falla, la intención sigue guardada y la vista aún permite
    // reintentar la copia del slot que se aceptó antes de quitar al escritor.
    await _preserveSlotsBeforeRegistryChange(state);
    for (final raw in state.revocationOperations.values) {
      final operation = await DeviceRegistry.fromJsonVerified(
        raw,
        anchor: _anchor,
      );
      final current = await local.registry();
      final merged = await current.merge(operation, anchor: _anchor);
      if (!current.sameAs(merged)) {
        onProjectionChange?.call(ProjectionChange.access);
      }
      await local.saveRegistry(merged);
    }
  }

  Future<void> _preserveSlotsBeforeRegistryChange(V2SyncState state) async {
    if (state.preservedDiskSlots != null &&
        state.pendingRevocations.isEmpty &&
        state.revocationOperations.isEmpty) {
      return;
    }
    final slots = await local.slots();
    var preserved = const <String, String>{};
    if (slots.people.isNotEmpty) {
      final view = await (await local.registry()).viewFor(
        rules: IdentityRules.legacy,
        me: local.identity.deviceId,
        mySigningKey: local.keys.publicKeys.signing,
        livePeople: livePeopleOf(await local.common()),
      );
      preserved = await _preserveChangedSlots(
        slots: slots,
        view: view,
        keyring: await local.readKeyring(),
        previous: state.preservedDiskSlots ?? const {},
      );
    }
    await local.saveState(state.copyWith(preservedDiskSlots: preserved));
  }

  Future<V2SyncOutcome> _once(
    String round, {
    V2Snapshot? snapshot,
    bool conserveWhileWaiting = false,
  }) async {
    final auth = _auth;
    final initial = await _runLocked(() async {
      if (local case final RecoverySyncLocal recovery when !readOnly) {
        await recovery.assertSyncWritable();
      }
      var state = await local.readState();
      _checkSavedRevocation(state);
      if (!readOnly) {
        try {
          await _retryPendingRevocations(
            transport: lockedTransport ?? transport,
            local: local,
          );
          await _retryPendingUnbackedRevocations();
        } on _Restart {
          rethrow;
        } catch (_) {
          if (state.revocationOperations.isNotEmpty) {
            try {
              await _finishLocalRevocations();
            } catch (_) {
              // Mantiene el error del corte. La operación se puede repetir.
            }
          }
          rethrow;
        }
        await _finishLocalRevocations();
        final view = await (await local.registry()).viewFor(
          rules: identityRulesForCommonFormat(await local.commonFormatFloor()),
          me: auth.deviceId,
          mySigningKey: local.keys.publicKeys.signing,
          livePeople: livePeopleOf(await local.common()),
        );
        await retireDeviceNames(local, {
          ...view.explicitlyRevoked,
          if (view.selfRevoked) auth.deviceId,
        });
        state = await local.readState();
      }
      // Finish a durable format cutover before opening any remote data.
      if (state.commonMigration &&
          (await local.readCommonKeys())?.lastKid != null) {
        state = await CommonV2Bootstrap.finish(local);
      }
      return (
        state,
        await local.common(),
        await local.slots(),
        await local.commonFormatFloor(),
      );
    });
    // Expresión, no `final snap;` asignado en un switch: Dart 3.14.0 se
    // cae al compilar en AOT si una clausura captura esa variable
    // (dart-lang/sdk#64917).
    final V2Snapshot snap =
        snapshot ??
        switch (await transport.getList(auth)) {
          V2GetOk(:final snapshot) => snapshot,
          // Sin If-None-Match no puede pasar.
          V2GetNotModified() => throw const SyncTransportException(
            SyncFailure.protocol,
            '304',
          ),
          V2GetNotFound() => throw const V2ListGoneException(),
        };
    _checkSnapshotVersion(initial.$1, snap);
    _requireSnapshotFormat(snap.minCommonFormat);
    final floor = initial.$4;
    final full = snap.minCommonFormat == kCommonEnvelopeV4Version;
    if ((readOnly || floor == kCommonEnvelopeV4Version) &&
        snap.minCommonFormat < floor) {
      throw const EnvelopeAuthException('Common format floor moved backwards');
    }
    final myCredential = activeCredential(snap.devices, auth.deviceId);
    if (!full &&
        !readOnly &&
        commonV2Ready &&
        myCredential != null &&
        myCredential.role == 'device' &&
        myCredential.commonFormat < kCommonFormatLatest) {
      await transport.announceCommonFormat(auth, kCommonFormatLatest);
      throw const _Restart();
    }
    // 1.0.6: este móvil lee listas de hasta kMaxSlotsPerList slots. El Worker
    // no deja pasar de 64 (lo que admite un 1.0.5) mientras falte un móvil
    // activo por anunciarlo. Una vez. Solo mueve la versión si con él cambia
    // el tope (es el último): entonces se vuelve a empezar con la instantánea
    // nueva; si no, la vuelta sigue. Si falla, se intenta en la siguiente.
    if (!full &&
        !readOnly &&
        snap.slotCapacitySupported &&
        myCredential != null &&
        myCredential.role == 'device' &&
        myCredential.slotCapacity < kV2SlotCapacity) {
      int? moved;
      try {
        moved = await transport.announceSlotCapacity(auth);
      } on SyncTransportException catch (error) {
        if (error.failure == SyncFailure.rateLimited &&
            error.retryAfter != null) {
          rethrow;
        }
        // Se repite en la vuelta siguiente.
      }
      if (moved != null && moved != snap.version) throw const _Restart();
    }
    final pendingFormats = pendingCommonFormatDevices(snap);
    _waitingOnOtherCapability =
        pendingFormats.any((d) => d.deviceId != auth.deviceId) &&
        (activeCredential(snap.devices, auth.deviceId)?.commonFormat ?? 1) >=
            kCommonEnvelopeV4Version;

    final initialSelection = _selectSlots(
      snap,
      initial.$1,
      initial.$2,
      initial.$3,
    );
    // Only caches written before slot signatures need the manifest lookup.
    final oldCache = {
      for (final ref in initialSelection.missing)
        if (initial.$1.slotVersions[ref.key] == ref.version &&
            !initial.$1.slotSignatures.containsKey(ref.key))
          if (initial.$3.slotOf(ref.personId, ref.deviceId) case final slot?)
            ref.key: (ref.version, slot),
    };
    final backfilled = oldCache.isEmpty
        ? const <String, String>{}
        : await _verifyLegacySlotCache(snap, oldCache);
    final wanted = backfilled.isEmpty
        ? initialSelection
        : _selectSlots(
            snap,
            initial.$1,
            initial.$2,
            initial.$3,
            backfilled: backfilled,
          );
    final downloads = <String, SealedSlot?>{};
    for (final ref in wanted.missing) {
      downloads[ref.key] = await _downloadSlot(snap, ref);
    }

    if (withinLock != null && downloads.isNotEmpty) {
      final current = await transport.getList(auth, ifNoneMatch: snap.version);
      if (current is V2GetNotFound) throw const V2ListGoneException();
      if (current is V2GetOk && current.snapshot.version != snap.version) {
        throw const _Restart();
      }
    }

    final finish = await _runLocked(() async {
      if (local case final RecoverySyncLocal recovery
          when withinLock != null && !readOnly) {
        await recovery.assertSyncWritable();
      }
      final (state, common, slots) = withinLock == null
          ? (initial.$1, initial.$2, initial.$3)
          : (
              await local.readState(),
              await local.common(),
              await local.slots(),
            );
      _checkSavedRevocation(state);
      if (!readOnly &&
          withinLock != null &&
          canonicalJsonOf(state.revocationOperations) !=
              canonicalJsonOf(initial.$1.revocationOperations)) {
        // Otra operación pudo guardar una declaración mientras se bajaban
        // los slots. Debe pasar por el corte y la conservación locales.
        throw const _Restart();
      }
      final floor = await local.commonFormatFloor();
      if (floor > kCommonEnvelopeV4Version) throw _laterFloor;
      final registry = await local.registry();
      final currentView = await registry.viewFor(
        rules: identityRulesForCommonFormat(floor),
        me: auth.deviceId,
        mySigningKey: local.keys.publicKeys.signing,
        livePeople: livePeopleOf(common),
        retiredWebCredentials: state.revokedWebCredentials,
      );
      if (currentView.revokedByOthers) throw const V2RevokedException();
      // Another local operation may have advanced the version during the
      // download. A fresh manifest distinguishes that from a rollback.
      final known = state.version;
      if (known != null && known > snap.version) throw const _Restart();
      final selection = withinLock == null
          ? wanted
          : _selectSlots(snap, state, common, slots, backfilled: backfilled);
      if (selection.missing.any((ref) => !downloads.containsKey(ref.key))) {
        throw const _Restart();
      }
      final finish = await _applySnapshot(
        round,
        snap,
        floor,
        state,
        common,
        slots,
        registry,
        currentView,
        selection,
        downloads,
        conserveWhileWaiting: conserveWhileWaiting,
      );
      await onSnapshotPrepared?.call();
      _pendingSlots.removeWhere((key, _) => key.startsWith('${auth.syncId}|'));
      return finish;
    });
    return finish();
  }

  void _checkSavedRevocation(V2SyncState state) {
    if (state.health?.revokedByOthers ?? false) {
      throw const V2RevokedException();
    }
  }

  void _checkSnapshotVersion(V2SyncState state, V2Snapshot snap) {
    final known = state.version;
    if (known != null && snap.version < known) {
      throw V2RollbackException(known: known, served: snap.version);
    }
  }

  _SlotSelection _selectSlots(
    V2Snapshot snap,
    V2SyncState state,
    FamilyDoc common,
    SlotSet localSlots, {
    Map<String, String> backfilled = const {},
  }) {
    final missing = <V2SlotRef>[];
    final versions = <String, int>{};
    final ignored = <String, IgnoredSlot>{};
    final webDone = <String, int>{};
    final webWait = <String, List<int>>{};
    final now = clock.now().millisecondsSinceEpoch;
    for (final ref in snap.slots) {
      if (snap.minCommonFormat == kCommonEnvelopeV4Version) break;
      if (common.record(Collections.recipients, ref.personId)?.isDeleted ==
          true) {
        continue;
      }
      final was = state.ignoredSlots[ref.key];
      if (was != null && was.version == ref.version) {
        ignored[ref.key] = was;
        continue;
      }
      if (state.webInboxDone[ref.key] == ref.version) {
        webDone[ref.key] = ref.version;
        continue;
      }
      final waited = state.webInboxWait[ref.key];
      if (waited != null &&
          waited[0] == ref.version &&
          now - waited[1] < kWebInboxRetry.inMilliseconds) {
        webWait[ref.key] = waited;
        continue;
      }
      final cached = localSlots.slotOf(ref.personId, ref.deviceId);
      if (cached != null &&
          state.slotVersions[ref.key] == ref.version &&
          (state.slotSignatures[ref.key] ?? backfilled[ref.key]) ==
              base64Encode(cached.signature)) {
        versions[ref.key] = ref.version;
        continue;
      }
      missing.add(ref);
    }
    return (
      missing: missing,
      versions: versions,
      ignored: ignored,
      webDone: webDone,
      webWait: webWait,
    );
  }

  Future<Map<String, String>> _verifyLegacySlotCache(
    V2Snapshot snap,
    Map<String, (int, SealedSlot)> candidates,
  ) async {
    if (readOnly || local is! SurpriseMigrationLocal) return const {};
    final credential = activeCredential(snap.devices, _auth.deviceId);
    if ((credential?.commonFormat ?? 0) < kCommonEnvelopeV4Version) {
      return const {};
    }
    final V2MigrationResult<V2MigrationManifest> manifest;
    try {
      manifest = await transport.getMigration(_auth, version: snap.version);
    } on V2CommonFormatException {
      return const {};
    } on V2ForbiddenException catch (error) {
      if (error.code == 'migration_not_authorized') return const {};
      rethrow;
    } on V2MigrationException {
      return const {};
    } on SyncTransportException catch (error) {
      if (error.failure == SyncFailure.protocol ||
          error.failure == SyncFailure.tooLarge) {
        return const {};
      }
      rethrow;
    }
    if (manifest is V2MigrationStale) throw const _Restart();
    if (manifest is! V2MigrationOk<V2MigrationManifest> ||
        manifest.version != snap.version) {
      return const {};
    }
    final registry = await local.registry();
    return runTask(
      taskWith((manifest.value.slots, candidates, registry, _auth.syncId), (
        input,
      ) async {
        final verified = <String, String>{};
        for (final row in input.$1) {
          final d = row.source.descriptor;
          final key = '${d['personId']}/${d['writer']}';
          final candidate = input.$2[key];
          if (candidate == null ||
              !row.available ||
              row.version != candidate.$1 ||
              d['kind'] != 'slot' ||
              d['syncId'] != input.$4 ||
              d['writerRecord'] is! String) {
            continue;
          }
          final slot = candidate.$2;
          final h = slot.header;
          final record = input.$3.recordByDigest(d['writerRecord'] as String);
          // A local reseal can have the same saved service version.
          if (record?.deviceId != h.writer ||
              d['listId'] != h.listId ||
              d['epoch'] != h.epoch ||
              d['kid'] != h.kid ||
              row.source.revision != h.revision ||
              sha256Hex(slot.bytes) != row.source.sha256 ||
              !await slot.verifySignature(record!.keys.signing)) {
            continue;
          }
          verified[key] = base64Encode(slot.signature);
        }
        return verified;
      }),
    );
  }

  Future<SealedSlot?> _downloadSlot(V2Snapshot snap, V2SlotRef ref) async {
    final auth = _auth;
    final pendingKey = '${auth.syncId}|${ref.key}|${ref.version}';
    final cache = readOnly && local is RecoverySlotCacheLocal
        ? local as RecoverySlotCacheLocal
        : null;
    final cached = readOnly
        ? await cache?.readRecoverySlot(snap.version, ref)
        : _pendingSlots[pendingKey];
    final slot = cached == null
        ? await transport.getSlot(
            auth,
            version: snap.version,
            personId: ref.personId,
            deviceId: ref.deviceId,
          )
        : V2SlotOk(
            version: snap.version,
            slotVersion: ref.version,
            data: cached,
          );
    if (slot is! V2SlotOk) throw const _Restart();
    if (slot.version != snap.version || slot.slotVersion != ref.version) {
      throw const SyncTransportException(
        SyncFailure.protocol,
        'el slot no es el del manifiesto',
      );
    }
    final SealedSlot parsed;
    try {
      parsed = await runTask(taskWith(slot.data, SealedSlot.parse));
    } on ProtectedEnvelopeException {
      _pendingSlots.remove(pendingKey);
      return null;
    }
    if (parsed.header.personId != ref.personId ||
        parsed.header.writer != ref.deviceId) {
      _pendingSlots.remove(pendingKey);
      throw const SyncTransportException(
        SyncFailure.protocol,
        'el slot no es del recurso pedido',
      );
    }
    if (cached == null && cache != null) {
      await cache.saveRecoverySlot(snap.version, ref, slot.data);
    } else if (cached == null && !readOnly) {
      if (_pendingSlots.length >= kMaxSlotsPerList) {
        _pendingSlots.clear();
      }
      _pendingSlots[pendingKey] = slot.data;
    }
    return parsed;
  }

  Future<Future<V2SyncOutcome> Function()> _applySnapshot(
    String round,
    V2Snapshot snap,
    int floor,
    V2SyncState state,
    FamilyDoc common,
    SlotSet savedSlots,
    DeviceRegistry previousRegistry,
    RegistryView previousView,
    _SlotSelection selection,
    Map<String, SealedSlot?> downloads, {
    required bool conserveWhileWaiting,
  }) async {
    final auth = _auth;
    final me = auth.deviceId;
    if (!state.commonFormatV2 && floor == kCommonFormatLatest) {
      state = state.copyWith(commonFormatV2: true);
      await local.saveState(state);
    }
    final full = snap.minCommonFormat == kCommonEnvelopeV4Version;
    if ((readOnly || floor == kCommonEnvelopeV4Version) &&
        snap.minCommonFormat < floor) {
      throw const EnvelopeAuthException('Common format floor moved backwards');
    }
    final migrationLocal = local;
    final myCredential = activeCredential(snap.devices, me);
    // Se sigue por la marca, no por el interruptor (revisión de seguridad, M2): un móvil con
    // el interruptor encendido y sin la marca también la pone.
    final follow =
        !full &&
        floor < kCommonFormatLatest &&
        snap.minCommonFormat >= kCommonFormatLatest;
    // Un mínimo 2 con un común que no es del formato 2 no es un corte: el
    // Worker no lo permite, así que es un servidor que miente (revisión de seguridad, B1).
    if (follow && !isFamilyEnvelope(snap.common)) {
      throw const SyncTransportException(
        SyncFailure.protocol,
        'el servidor pide el formato 2 con un común que no lo es',
      );
    }

    var localSlots = savedSlots;
    final fetched = <SealedSlot>[];
    final slotVersions = selection.versions;
    final confirmedSlots = {
      for (final ref in snap.slots)
        if (slotVersions.containsKey(ref.key))
          ref.key: localSlots.slotOf(ref.personId, ref.deviceId)!,
    };
    final ignored = selection.ignored;
    final webDone = selection.webDone;
    final webWait = selection.webWait;
    var unreadable = 0;
    for (final ref in selection.missing) {
      final slot = downloads[ref.key];
      if (slot == null) {
        unreadable++;
        ignored[ref.key] = IgnoredSlot(
          ref.version,
          IgnoredSlotReason.unreadable,
        );
      } else {
        fetched.add(slot);
        slotVersions[ref.key] = ref.version;
        confirmedSlots[ref.key] = slot;
      }
    }

    // Verify the registry before publishing any part of this snapshot.
    final DeviceRegistry remoteRegistry;
    try {
      remoteRegistry = await DeviceRegistry.fromJsonVerified(
        snap.registry,
        anchor: _anchor,
      );
    } on RegistryException {
      throw const SyncTransportException(
        SyncFailure.protocol,
        'registro no válido',
      );
    }
    var registry = await previousRegistry.merge(
      remoteRegistry,
      anchor: _anchor,
    );
    if (readOnly) {
      final previous = previousRegistry.toLocalStoreJson();
      final remote = remoteRegistry.toLocalStoreJson();
      final actual = registry.toLocalStoreJson();
      for (final field in [
        'records',
        'vouches',
        'revocations',
        'localTypeConflicts',
      ]) {
        final expected = {
          for (final source in [previous, remote])
            for (final value in source[field] as List? ?? [])
              canonicalJsonOf(value),
        };
        final kept = {
          for (final value in actual[field] as List? ?? [])
            canonicalJsonOf(value),
        };
        if (!kept.containsAll(expected)) {
          throw const V2RecoveryIncompleteException('registry_union_full');
        }
      }
    }
    if (!previousRegistry.sameAs(registry)) {
      onProjectionChange?.call(ProjectionChange.access);
      await _preserveUncopiedSlots(savedSlots, previousView, state);
    } else if (fetched.any((slot) {
      final header = slot.header;
      final saved = savedSlots.slotOf(header.personId, header.writer);
      return saved == null || !constantTimeEquals(saved.bytes, slot.bytes);
    })) {
      // The new common and the new slots belong together: nothing of either
      // is painted until both are saved.
      onProjectionChange?.call(ProjectionChange.contents);
    }

    // El común por época se abre después del registro y los paquetes.
    var v2 = state.commonFormatV2 || follow || state.commonMigrationPut;
    FamilyDoc? remoteCommon;
    if (!full && !v2) {
      try {
        final (fromNode, doc) = await runTask(
          taskWith((snap.common, local.familyKey, local.identity.listId), (
            input,
          ) async {
            final opened = await open(
              input.$1,
              key: input.$2,
              expectedListId: input.$3,
            );
            return (opened.header.fromNode, FamilyDoc.fromJson(opened.doc));
          }),
        );
        remoteCommon = doc;
        // keepProtocolV2 preserves the local protocol when merging a v1 doc.
        if (syncProtocolOf(remoteCommon) == null) {
          throw const EnvelopeFormatException('documento de otro protocolo');
        }
        HlcClock.checkDrift(
          remoteCommon.maxStamp,
          nowMillis: clock.now().millisecondsSinceEpoch,
        );
        await local.mergeCommon(remoteCommon, fromNode: fromNode);
        common = await local.common();
      } on FormatException {
        throw const EnvelopeFormatException('documento no válido');
      }
    }
    var rules = identityRulesForCommonFormat(floor);
    var view = await registry.viewFor(
      rules: rules,
      me: me,
      mySigningKey: local.keys.publicKeys.signing,
      livePeople: livePeopleOf(common),
    );
    final retiredWebs = {
      if (full) ...state.revokedWebCredentials,
      if (full)
        for (final d in snap.devices)
          if (d.role == 'web' && d.revoked) d.deviceId,
    };
    if (full && migrationLocal is SurpriseMigrationLocal) {
      final saved = state.webRecoveryKeys;
      var history = saved ?? _rememberVerifiedWebs(const {}, previousView);
      var closedUpload = false;
      if (state.webRecoveriesAwaitingUpload case final awaiting?) {
        final journal = await migrationLocal.readMigrationJournal();
        if (journal.attempts.values.any(
          (a) =>
              a.kind == MigrationAttemptKind.fullWrite &&
              a.version == awaiting.version &&
              a.result == MigrationAttemptResult.uploaded,
        )) {
          history = {...history, for (final id in awaiting.webs) id: null};
          closedUpload = true;
        }
      }
      final verified = await _snapshotWebHistory(history, view, snap);
      final previousRevoked = state.revokedWebCredentials;
      if (closedUpload ||
          verified.length != saved?.length ||
          previousRevoked.length != retiredWebs.length ||
          !previousRevoked.containsAll(retiredWebs)) {
        state = state.copyWith(
          webRecoveryKeys: verified,
          revokedWebCredentials: retiredWebs,
          clearWebRecoveriesAwaitingUpload: closedUpload,
        );
        await local.saveState(state);
      }
    }
    OpenedCommonEnvelopeV4? verifiedFull;
    if (full && floor < kCommonEnvelopeV4Version) {
      if (migrationLocal is! SurpriseMigrationLocal) throw _laterFloor;
      // The server minimum only selects which envelope to try to open. Use
      // the previous trust rules until the common itself proves the cut.
      try {
        verifiedFull = await _FullSyncMigration(
          verified: null,
          state: state,
          local: migrationLocal,
          transport: transport,
          auth: auth,
          snapshot: snap,
          registry: registry,
          view: view,
        ).openConfirmed();
      } on EnvelopeMissingKeyException {
        // The usual retry/retention path still uses the local identity rules.
      }
      if (verifiedFull != null) {
        HlcClock.checkDrift(
          verifiedFull.doc.maxStamp,
          nowMillis: clock.now().millisecondsSinceEpoch,
        );
        rules = identityRulesForCommonFormat(
          max(floor, verifiedFull.header.version),
        );
        view = await registry.viewFor(
          rules: rules,
          me: me,
          mySigningKey: local.keys.publicKeys.signing,
          livePeople: livePeopleOf(verifiedFull.doc),
        );
      }
    }
    if (rules == IdentityRules.legacy &&
        !readOnly &&
        (!previousView.selfApproved || !view.selfApproved)) {
      // La aprobación recibida en esta vuelta no da validez retroactiva
      // a los avales locales que quedaron guardados durante la espera.
      var filtered = previousRegistry;
      if (!previousView.selfApproved) {
        filtered = filtered.withoutVouchesBy(previousView.self.recordDigest);
      }
      if (!view.selfApproved) {
        filtered = filtered.withoutVouchesBy(view.self.recordDigest);
      }
      if (!identical(filtered, previousRegistry)) {
        registry = await filtered.merge(remoteRegistry, anchor: _anchor);
        if (!previousRegistry.sameAs(registry)) {
          onProjectionChange?.call(ProjectionChange.access);
        }
        view = await registry.viewFor(
          rules: rules,
          me: me,
          mySigningKey: local.keys.publicKeys.signing,
          livePeople: livePeopleOf(common),
        );
      }
    }
    if (rules == IdentityRules.common4 && retiredWebs.isNotEmpty) {
      view = await registry.viewFor(
        rules: rules,
        me: me,
        mySigningKey: local.keys.publicKeys.signing,
        livePeople: view.livePeople,
        retiredWebCredentials: retiredWebs,
      );
    }
    if (view.revokedByOthers) _noteRevoked();
    await local.saveRegistry(registry);
    if (!readOnly && view.selfRevoked) {
      await retireDeviceNames(local, [me]);
    }
    if (view.revokedByOthers) {
      throw const V2RevokedException();
    }
    state = state.copyWith(
      created: true,
      version: snap.version,
      knownMembers: {...state.knownMembers, ...view.everMembers},
    );
    if (!full) await local.saveState(state);

    // El servidor no decide confianza. Solo una revocación verificada (o
    // una aprobación por una credencial así revocada, sin ficha respaldada)
    // autoriza este corte automático; `devices` por sí solo no basta.
    final backed = {
      ...view.members,
      for (final p in view.pending) p.deviceId,
      for (final web in view.inactiveWebs) web.deviceId,
    };
    // Los huérfanos conocidos conservan su credencial para confirmarlos
    // individualmente. Solo las credenciales ocultas heredan el corte.
    final knownDevices = state.knownMembers;
    final tainted = {...view.revoked};
    if (rules == IdentityRules.common4) {
      for (final d in snap.devices) {
        if (d.role == 'web' && view.explicitlyRevoked.contains(d.approvedBy)) {
          backed.remove(d.deviceId);
          tainted.add(d.deviceId);
        }
      }
    }
    var more = true;
    while (more) {
      more = false;
      for (final d in snap.devices) {
        if (!knownDevices.contains(d.deviceId) &&
            tainted.contains(d.approvedBy) &&
            tainted.add(d.deviceId)) {
          more = true;
        }
      }
    }
    final revoke = {
      for (final d in snap.devices)
        if (!d.revoked && d.deviceId != me && tainted.contains(d.deviceId))
          d.deviceId,
    };
    if (!readOnly && revoke.isNotEmpty) {
      await local.saveState(
        state.copyWith(
          pendingRevocations: {...state.pendingRevocations, ...revoke},
        ),
      );
      await _retryPendingRevocations(
        transport: lockedTransport ?? transport,
        local: local,
      );
      // POST /revoke cambia la versión de la instantánea.
      throw const _Restart();
    }

    final migration = migrationLocal is SurpriseMigrationLocal
        ? _FullSyncMigration(
            verified: verifiedFull,
            state: state,
            local: migrationLocal,
            transport: full ? transport : lockedTransport ?? transport,
            auth: auth,
            snapshot: snap,
            registry: registry,
            view: view,
          )
        : null;
    if (full) {
      if (migration == null) throw _laterFloor;
      return migration.synchronizeFull(
        state,
        common,
        remoteRegistry: remoteRegistry,
        readOnly: readOnly,
        withinLock: _runLocked,
        handoffWebCommon: handoffWebCommon,
      );
    }
    var migrationStatus = SurpriseMigrationStatus.idle;

    // B4: con los permisos ya resueltos, seguir el corte o activarlo.
    var cutover = CommonCutover.none;
    FamilyKey? legacyKey;
    var legacyImported = false;
    if (follow) {
      // Otro móvil ya cortó (o este, y se cerró antes de la marca): la
      // clave de siempre queda como histórica. La marca, solo después de
      // ver en el común la firma de un miembro activo (revisión de seguridad, B1).
      legacyImported = await CommonV2Cycle(local)
          .importLegacyKey(view, local.familyKey);
    } else if (state.commonMigrationPut && !state.commonFormatV2) {
      // El `PUT` del corte ya se intentó: nunca más el formato 1. Se
      // reintenta sellando lo que hay.
      cutover = CommonCutover.activating;
    } else if (!v2) {
      final can =
          !readOnly &&
          commonV2Ready &&
          snap.minCommonFormat < kCommonFormatLatest &&
          !isFamilyEnvelope(snap.common) &&
          membersAnnouncedCommonV2(view, snap.devices);
      if (can) {
        // Lo primero, la migración pendiente; después la clave histórica.
        // En esta vuelta se abre por última vez el formato 1 y se sube el
        // común acumulado en formato 2 con el mínimo del Worker.
        if (!state.commonMigration) {
          state = state.copyWith(commonMigration: true);
          await local.saveState(state);
        }
        if (await CommonV2Cycle(local).importLegacyKey(view, local.familyKey)) {
          v2 = true;
          legacyKey = local.familyKey;
          cutover = CommonCutover.activating;
        } else {
          cutover = CommonCutover.waiting;
        }
      } else {
        // No se había publicado nada en formato 2 (el servidor seguiría en
        // el mínimo 1): la migración pendiente se deja para otra vez.
        if (state.commonMigration) {
          state = state.copyWith(commonMigration: false);
          await local.saveState(state);
        }
        if (commonV2Ready) cutover = CommonCutover.waiting;
      }
    }

    // 4-6 con la clave común por época (ADR 0005, B3): con los permisos ya
    // resueltos (el contexto de la época no depende de las personas), los
    // paquetes v4 y el común. Después, la vista con las personas del común
    // fusionado para las sorpresas.
    final cycle = v2 ? CommonV2Cycle(local) : null;
    CommonReceived? received;
    if (cycle != null) {
      received = await cycle.receive(
        remote: snap.common,
        packages: snap.keyPackages,
        registry: registry,
        view: view,
        round: round,
        nowMillis: clock.now().millisecondsSinceEpoch,
        legacyKey: legacyKey,
      );
      if (follow) {
        // Seguir el corte solo con un común firmado por un miembro activo:
        // abierto, o que espera su clave, o basura cifrada con firma válida.
        // Un mínimo 2 sin eso es un servidor que miente: no se marca ni se
        // sustituye nada.
        const signed = {
          RemoteCommonStatus.opened,
          RemoteCommonStatus.missingKey,
          RemoteCommonStatus.unreadable,
        };
        if (!signed.contains(received.status)) {
          throw const SyncTransportException(
            SyncFailure.protocol,
            'el corte del servidor no lleva un común firmado por la familia',
          );
        }
        if (legacyImported) {
          state = await CommonV2Bootstrap.finish(local);
          cutover = CommonCutover.followed;
        }
      }
      common = await local.common();
      view = await registry.viewFor(
        rules: IdentityRules.legacy,
        me: me,
        mySigningKey: local.keys.publicKeys.signing,
        livePeople: livePeopleOf(common),
      );
    }

    if (!readOnly) {
      await retireDeviceNames(local, view.explicitlyRevoked);
      common = await local.common();
    }

    // The common tombstone retires local scopes even when their slots are
    // still on the server. Discard earlier downloads before storing slots.
    final tombstoned = {
      for (final record
          in common.collections[Collections.recipients]?.values ??
              const <SyncRecord>[])
        if (record.isDeleted && kSyncIdPattern.hasMatch(record.id)) record.id,
    };
    if (tombstoned.isNotEmpty) {
      for (final person in tombstoned) {
        final own = localSlots.slotOf(person, me);
        if (local case final RecoverySyncLocal recovery when own != null) {
          await recovery.rememberSlotRevision(person, own.header.revision);
        }
        await local.deleteScope(person);
      }
      final retainedSlots = localSlots.withoutPeople(tombstoned);
      if (!identical(retainedSlots, localSlots)) {
        localSlots = retainedSlots;
        // The common merge can already have removed these slots on disk.
        savedSlots = await local.slots();
      }
      fetched.removeWhere((slot) => tombstoned.contains(slot.header.personId));
    }

    // La outbox es una intención, no un permiso permanente. Los obsoletos
    // nunca salen en el PUT; se conservan como intención de regeneración
    // hasta aceptarlo, también si se cierra antes de repartir de nuevo.
    final obsolete = state.keyPackageOutbox
        .where((p) => !_packageAllowed(p, view))
        .toList();

    // 4. Los paquetes para este móvil.
    await _openPackages(snap.keyPackages, view);

    if (readOnly) {
      if (!view.selfApproved) {
        throw const V2RecoveryIncompleteException('person_not_approved');
      }
      if (received != null && received.status != RemoteCommonStatus.opened) {
        throw const V2RecoveryIncompleteException('common_unavailable');
      }
      final fresh = <SealedSlot>[];
      for (final slot in fetched) {
        final h = slot.header;
        if (view.entitled(h.writer, h.personId) == null) continue;
        if (h.epoch > view.epoch) {
          throw const V2RecoveryIncompleteException('slot_future_epoch');
        }
        final min = state.minSlotRevisions['${h.personId}/${h.writer}'];
        if (min != null && h.revision < min) {
          throw const V2RecoveryIncompleteException('slot_rollback');
        }
        fresh.add(slot);
      }
      final (merged, refused) = await localSlots.merge(fresh, view: view);
      final unreadableAuthorized = ignored.entries.any((e) {
        final pair = e.key.split('/');
        return e.value.reason == IgnoredSlotReason.unreadable &&
            view.entitled(pair[1], pair[0]) != null;
      });
      if (refused != 0 || unreadableAuthorized) {
        throw const V2RecoveryIncompleteException('invalid_slot');
      }
      if (!savedSlots.sameAs(merged)) await local.saveSlots(merged);
      final ring = await local.readKeyring();
      final people = {
        ...ring.people,
        for (final ref in snap.slots) ref.personId,
        for (final e in publishedPolicies(common).entries)
          if (e.value.hideOwnGifts) e.key,
      };
      var missingPackage = false;
      for (final person in people) {
        if (!view.selfEntitled(person)) continue;
        final scope = await openScope(
          personId: person,
          slots: merged,
          keyring: ring,
          view: view,
        );
        if (scope != null && scope.invalidWriters.isNotEmpty) {
          throw const V2RecoveryIncompleteException('invalid_slot');
        }
        if (scope == null || scope.unreadableWriters.isNotEmpty) {
          missingPackage = true;
          continue;
        }
        final saved = await local.readScope(person);
        await local.saveScope(person, saved?.merge(scope.doc) ?? scope.doc);
      }
      if (missingPackage) {
        throw const V2RecoveryIncompleteException('missing_scope_package');
      }
      return () async {
        // A recovery workspace remains private until its manifest is checked.
        final check = await transport.getList(auth, ifNoneMatch: snap.version);
        if (check is! V2GetNotModified &&
            (check is! V2GetOk || check.snapshot.version != snap.version)) {
          throw const _Restart();
        }
        return V2SyncOutcome(
          version: snap.version,
          view: view,
          hasOtherActiveCredential: snap.devices.any(
            (d) => !d.revoked && d.deviceId != me,
          ),
          uploaded: false,
          unbackedCredentials: const [],
          frozenPeople: const [],
          publishedPeople: const [],
          rejectedSlots: 0,
          published: V2Published(
            common: snap.common,
            registry: snap.registry,
            keyPackages: snap.keyPackages,
          ),
        );
      };
    }

    // 5. Rotación en cada vuelta (es idempotente; 7 resto).
    if (migration != null &&
        !state.commonMigration &&
        !state.commonMigrationPut) {
      if (snap.minCommonFormat == kSimpleEnvelopeVersion ||
          snap.minCommonFormat == kCommonFormatLatest) {
        try {
          migrationStatus = await migration.prepare(
            common,
            legacySlots: confirmedSlots.values,
            conservation: _migrationConservation,
            deferConservation: !conserveWhileWaiting,
          );
        } on Exception catch (error) {
          if (error is! SurpriseMigrationRetry &&
              error is! SyncTransportException &&
              error is! SyncUploadClockException &&
              error is! SyncUploadTimeUnavailable) {
            rethrow;
          }
          // The common of this snapshot is already merged. Its slots stay
          // with it, instead of being downloaded again in every step.
          await _saveFetchedSlots(
            fetched,
            localSlots,
            view,
            state,
            confirmedSlots,
            slotVersions,
          );
          rethrow;
        }
      }
    }

    final keyring = await local.readKeyring();
    final rotation = await rotateSurpriseKeys(
      keyring: keyring,
      view: view,
      keys: local.keys,
      deletedPeople: tombstoned,
    );
    Future<void> enqueue(List<KeyBundle> bundles) async {
      if (bundles.isEmpty) return;
      state = state.copyWith(
        keyPackageOutbox: [
          ...state.keyPackageOutbox,
          for (final bundle in bundles) bundle.toJson(),
        ],
      );
      await local.saveState(state);
    }

    await enqueue(rotation.bundles);
    // La rotación puede crear claves sin paquetes si solo queda este móvil
    // con derecho. Se guarda también entonces, después de la outbox.
    // Se aplica sobre el llavero de ahora (otra escritura pudo entrar entre
    // medias): se quitan las purgadas y se añaden las candidatas nuevas.
    await local.updateKeyring((current) {
      var next = current;
      for (final person in rotation.purgedPeople) {
        next = next.without(person);
      }
      for (final key in rotation.keyring.keys) {
        if (next.keyFor(key.personId, key.epoch, key.kid) != null) continue;
        try {
          next = next.withKey(
            key,
            registryEpoch: view.epoch,
            allowed: view.entitledDevices(key.personId),
          );
        } on KeyringConflictException {
          // La que ya había gana; la nueva se vuelve a crear la próxima.
        }
      }
      return next;
    });
    final frozen = rotation.frozenPeople;
    // Un móvil que ha pasado a tener derecho después (se emparejó o lo han
    // aprobado) recibe la clave de la época actual de quien ya la tiene.
    final shared = await local.readKeyring();
    final newcomers = <String>{
      for (final p in obsolete)
        if (p['to'] is String) p['to'] as String,
    };
    for (final person in shared.people) {
      final key = shared.sealingKeyFor(
        person,
        view.epoch,
        allowed: view.entitledDevices(person),
      );
      if (key == null || !view.selfEntitled(person)) continue;
      for (final device in view.entitledDevices(person)) {
        if (device != me && !key.audience.contains(device)) {
          newcomers.add(device);
        }
      }
    }
    for (final device in newcomers.toList()..sort()) {
      final current = await local.readKeyring();
      final share = await shareSurpriseKeysWith(
        deviceId: device,
        keyring: current,
        view: view,
        keys: local.keys,
      );
      await enqueue(share.bundles);
      await local.updateKeyring((now) {
        var next = now;
        for (final key in share.keyring.keys) {
          try {
            next = next.withKey(
              key,
              registryEpoch: view.epoch,
              allowed: view.entitledDevices(key.personId),
            );
          } on KeyringConflictException {
            continue;
          }
        }
        return next;
      });
    }
    for (final person in rotation.purgedPeople) {
      await local.deleteScope(person);
    }

    // 5b. Las webs de la persona de este móvil (1.0.6, ADR 0009): la clave
    // de cada candidata de la época de cada persona que no es la suya, sin
    // añadir la web a la audiencia. Una por (web, candidata) y ficha.
    final ownWebs = view.ownWebs();
    {
      final ring = await local.readKeyring();
      final present = {
        for (final p in [...snap.keyPackages, ...state.keyPackageOutbox])
          if (p['from'] == me) jsonEncode(p),
      };
      final shares = <String, String>{};
      final bundles = <KeyBundle>[];
      for (final web in ownWebs) {
        for (final key in ring.keys) {
          if (key.epoch != view.epoch ||
              key.personId == web.personId ||
              !view.selfEntitled(key.personId)) {
            continue;
          }
          final id = [
            web.deviceId,
            web.recordDigest,
            view.self.recordDigest,
            key.personId,
            key.epoch,
            key.kid,
          ].join('|');
          final known = state.webShares[id];
          if (known != null && present.contains(known)) {
            shares[id] = known;
            continue;
          }
          try {
            final bundle = await KeyBundle.sealSurpriseKeyForOwnWeb(
              sender: local.keys,
              view: view,
              toDevice: web.deviceId,
              key: key,
            );
            bundles.add(bundle);
            shares[id] = jsonEncode(bundle.toJson());
          } on KeyBundleException {
            continue;
          }
        }
      }
      if (bundles.isNotEmpty ||
          shares.length != state.webShares.length ||
          shares.keys.any((k) => !state.webShares.containsKey(k))) {
        state = state.copyWith(webShares: shares);
        await enqueue(bundles);
        await local.saveState(state);
      }
    }
    final ownWebIds = {for (final w in ownWebs) w.deviceId};

    // 6. Los slots: los nuevos, verificados contra el registro ya fusionado;
    // los que son más viejos de lo que el anfitrión ya conocía no entran.
    final fresh = <SealedSlot>[];
    var rejected = unreadable;
    // Los slots de una web son buzones (1.0.6, ADR 0009): nunca entran en el
    // conjunto. Los de las webs propias se recogen al publicar; los demás se
    // ignoran mientras no cambien.
    final inboxes = <String, List<SealedSlot>>{};
    for (final slot in fetched) {
      final key = '${slot.header.personId}/${slot.header.writer}';
      if (view.device(slot.header.writer)?.kind == DeviceKind.web) {
        if (ownWebIds.contains(slot.header.writer) &&
            slot.header.personId != view.myPerson) {
          (inboxes[slot.header.personId] ??= []).add(slot);
        } else {
          ignored[key] = IgnoredSlot(
            slotVersions[key]!,
            IgnoredSlotReason.webInbox,
          );
        }
        continue;
      }
      final min = state.minSlotRevisions[key];
      if (min != null && slot.header.revision < min) {
        rejected++;
        continue;
      }
      fresh.add(slot);
    }
    final (merged, refused) = await localSlots.merge(fresh, view: view);
    rejected += refused;
    final previous = state.preservedDiskSlots ?? const {};
    // Una clave recién recibida puede abrir la única copia de un regalo en
    // un slot desplazado por esta instantánea. Rige el registro fusionado.
    final displaced = await _preserveChangedSlots(
      slots: localSlots,
      view: view,
      keyring: keyring,
      previous: previous,
      onlyDisplacedBy: merged,
    );
    localSlots = merged.pruned(view);
    // El slot de un escritor revocado de verdad (revocación firmada, sin
    // ambigüedad: `linkedSigningKey` es null para un id ambiguo) no cuenta,
    // así que no hace falta bajarlo en cada vuelta. Los que se apuntaron
    // así y ya no lo están (un id ambiguo que se aclara) se vuelven a bajar
    // en la vuelta siguiente (revisión de seguridad, B2).
    bool reallyRevoked(String writer) =>
        view.revoked.contains(writer) && view.linkedSigningKey(writer) != null;
    bool unknown(String writer) => view.device(writer) == null;
    ignored.removeWhere((key, entry) {
      final writer = key.substring(key.indexOf('/') + 1);
      return switch (entry.reason) {
        IgnoredSlotReason.revoked => !reallyRevoked(writer),
        IgnoredSlotReason.unknownWriter => !unknown(writer),
        IgnoredSlotReason.unreadable => false,
        IgnoredSlotReason.webInbox =>
          view.device(writer)?.kind != DeviceKind.web ||
              ownWebIds.contains(writer),
      };
    });
    for (final ref in snap.slots) {
      if (ignored.containsKey(ref.key) ||
          localSlots.slotOf(ref.personId, ref.deviceId) != null) {
        continue;
      }
      if (reallyRevoked(ref.deviceId)) {
        ignored[ref.key] = IgnoredSlot(ref.version, IgnoredSlotReason.revoked);
      } else if (unknown(ref.deviceId) && ref.deviceId != me) {
        // Un escritor que el registro no conoce no cuenta: no se baja en
        // cada vuelta mientras siga sin conocerse.
        ignored[ref.key] = IgnoredSlot(
          ref.version,
          IgnoredSlotReason.unknownWriter,
        );
      }
    }

    // Application migrations must see this snapshot before a policy is
    // signed or the common is sealed. Repeat this on every 412 restart.
    // Guarda también los slots cacheados que acaban de recibir una clave o
    // permiso. Si falla, siguen en disco los slots y las marcas anteriores.
    final preserved = await _preserveChangedSlots(
      slots: localSlots,
      view: view,
      keyring: keyring,
      previous: {...previous, ...displaced},
    );
    if (!savedSlots.sameAs(localSlots)) {
      await local.saveSlots(localSlots);
    }
    savedSlots = localSlots;
    if (local case final ProtectionSyncLocal protection) {
      await protection.reconcileProtectionBeforePublish();
      common = await local.common();
      localSlots = await local.slots();
      savedSlots = localSlots;
      state = await local.readState();
    }

    // 7. Un solo punto decide qué slots se vuelven a sellar (pendiente 15).
    final currentKeyring = await local.readKeyring();
    final changes = <V2SlotChange>[];
    Hlc? slotStamp;
    final uploadSlotSignatures = <String, String>{};
    final published = <String>[];
    // Con el común bloqueado no cuenta como cambio: si no, los slots se
    // volverían a sellar en cada vuelta mientras dura la espera (B1 de la revisión de seguridad).
    // Lo que sale es el común publicable: sin los regalos públicos tardíos de
    // una persona protegida que este móvil no ha podido sellar (revisión de seguridad, lote
    // 6, 1). El común local no se toca y se reconcilia cuando llegue la clave.
    final outgoing = publishableCommon(
      common: common,
      slots: localSlots,
      keyring: currentKeyring,
      view: view,
      remote: received != null ? received.doc : remoteCommon,
    );
    final commonChanged = received != null
        ? received.doc == null
              ? !commonWaits(received.status)
              : !outgoing.sameContents(received.doc!)
        : !outgoing.sameContents(remoteCommon!);
    final nowMillis = clock.now().millisecondsSinceEpoch;
    final slotNowMillis = transport.hasServiceClock
        ? min(
            nowMillis,
            transport.serviceStampTime?.millisecondsSinceEpoch ?? nowMillis,
          )
        : nowMillis;
    // Los que no cupieron la vez anterior van primero: ninguno espera más
    // de una vuelta por culpa de los demás.
    final order = currentKeyring.people.toList()
      ..sort((a, b) {
        final da = state.deferred.contains(a) ? 0 : 1;
        final db = state.deferred.contains(b) ? 0 : 1;
        return da != db ? da - db : a.compareTo(b);
      });
    final deferred = <String>{};
    // Los slots propios que sobran se retiran (el Worker lo permite): los de
    // personas borradas y, con la ficha aprobada, el de la persona de este
    // móvil (ha pasado a ser la protegida). Nunca uno ajeno.
    for (final ref in snap.slots) {
      if (ref.deviceId == me &&
          (tombstoned.contains(ref.personId) ||
              (view.selfApproved && view.myPerson == ref.personId))) {
        changes.add(
          V2SlotChange(personId: ref.personId, deviceId: me, data: null),
        );
      }
    }
    // Sitio para slots nuevos (los ajenos no se borran, B2): el tope de la
    // lista y el de cada escritor. Sustituir el propio siempre cabe.
    final onServer = {for (final ref in snap.slots) ref.key};
    final retiring = changes.length;
    // El tope que dice el Worker: 64 mientras algún móvil no haya anunciado
    // `slotCapacity` (o si el Worker es anterior y no lo dice).
    final listCap = min(
      kMaxSlotsPerList,
      snap.capacity?.slots?.max ?? kV2LegacyMaxSlots,
    );
    var room = listCap - (snap.slots.length - retiring);
    var ownRoom =
        kV2MaxSlotsPerWriter -
        (snap.slots.where((r) => r.deviceId == me).length - retiring);
    var slotsFull = false;
    var writerSlotsFull = false;
    var legacySlotFull = false;
    // Personas con algún buzón recogido en esta vuelta: siguen en `deferred`
    // hasta que su slot entre (B5), para declarar `s[web]` cuanto antes.
    final collectedPeople = <String>{};
    var republishedSlotsPreserveProjection = true;
    for (final person in order) {
      if (!view.selfEntitled(person) || frozen.contains(person)) continue;
      if (tombstoned.contains(person)) continue;
      final sealing = currentKeyring.sealingKeyFor(
        person,
        view.epoch,
        allowed: view.entitledDevices(person),
      );
      if (sealing == null) continue;
      final mine = localSlots.slotOf(person, me)?.header;
      final due =
          state.deferred.contains(person) ||
          slotPublishDue(
            mine: mine,
            epoch: view.epoch,
            sealingKid: sealing.kid,
            nowMillis: slotNowMillis,
            commonChanged: commonChanged,
          );
      // Un buzón por recoger no obliga a publicar: solo si se recoge (B2).
      if (!due && !inboxes.containsKey(person)) continue;
      if (published.length >= _slotBatchLimit) {
        // El Worker lee como mucho 5 MiB (hallazgo 10): el resto, en la
        // vuelta siguiente.
        deferred.add(person);
        continue;
      }
      // Un alta que no cabe (revisión de seguridad, M2) no se sella: el `PUT`
      // sube igualmente el común, el registro y los paquetes, y se avisa.
      final adding = !onServer.contains('$person/$me');
      if (adding && (room <= 0 || ownRoom <= 0)) {
        // El tope de la lista se arregla renovando; el del escritor no (es
        // por móvil), así que va con su propio aviso.
        if (room <= 0) slotsFull = true;
        if (ownRoom <= 0) writerSlotsFull = true;
        continue;
      }
      final opened = await openScope(
        personId: person,
        slots: localSlots,
        keyring: currentKeyring,
        view: view,
      );
      if (opened == null) continue;
      var scope =
          (await local.readScope(person) ?? FamilyDoc.empty(view.listId)).merge(
            opened.doc,
          );
      // 1.0.6 (ADR 0009): los buzones de las webs propias para esta persona.
      final collected = await _collectWebInboxes(
        person: person,
        scope: scope,
        opened: opened,
        inboxes: inboxes[person] ?? const [],
        ownWebIds: ownWebIds,
        view: view,
        keyring: currentKeyring,
        state: state,
        slotVersions: slotVersions,
        nowMillis: nowMillis,
        common: common,
      );
      if (!identical(collected.scope, scope)) {
        scope = collected.scope;
        await local.saveScope(person, scope);
      }
      webDone.addAll(collected.done);
      for (final key in collected.waiting) {
        webWait[key] = [slotVersions[key]!, nowMillis];
      }
      if (!identical(collected.state, state)) {
        state = collected.state;
        await local.saveState(state);
      }
      if (collected.collected) collectedPeople.add(person);
      if (!due && !collected.collected) continue;
      final ownRef = '$person/$me';
      final confirmedOwn = confirmedSlots[ownRef];
      // Local slots can be newer than the confirmed snapshot after a reseal.
      final canCompact =
          confirmedOwn != null &&
          confirmedOwn.header.revision >=
              (state.minSlotRevisions[ownRef] ?? 0) &&
          (migration == null || migration.observedLegacySlot(confirmedOwn)) &&
          view.entitledDevices(person).where((writer) => writer != me).every((
            writer,
          ) {
            final ref = '$person/$writer';
            final confirmed = confirmedSlots[ref];
            final cached = localSlots.slotOf(person, writer);
            return confirmed != null &&
                cached != null &&
                confirmed.header.revision >=
                    (state.minSlotRevisions[ref] ?? 0) &&
                constantTimeEquals(confirmed.signature, cached.signature);
          });
      try {
        final result = await publishScope(
          slots: localSlots,
          opened: opened,
          view: view,
          writerKeys: local.keys,
          keyring: currentKeyring,
          policy: opened.effective(publishedPolicy(common, person)),
          doc: scope,
          nowMillis: slotNowMillis,
          confirmedOwnSlot: canCompact ? confirmedOwn : null,
          revisionFloor: local is RecoverySyncLocal
              ? await (local as RecoverySyncLocal).slotRevisionFloor(person)
              : 0,
          extraSeen: {
            for (final e in state.webInboxFloors.entries)
              if (e.key.startsWith('$person/') &&
                  view.device(e.key.substring(person.length + 1))?.kind ==
                      DeviceKind.web)
                e.key.substring(person.length + 1): e.value,
          },
          extraRejected: {
            for (final e in state.webInboxRejected.entries)
              if (e.key.startsWith('$person/') &&
                  view.device(e.key.substring(person.length + 1))?.kind ==
                      DeviceKind.web)
                e.key.substring(person.length + 1): e.value,
          },
          extraPlanInboxSeen: {
            for (final e in state.webPlanInboxSeen.entries)
              if (e.key.startsWith('$person/') &&
                  view.device(e.key.substring(person.length + 1))?.kind ==
                      DeviceKind.web)
                e.key.substring(person.length + 1): e.value,
          },
        );
        legacySlotFull |= result.leftOut.isNotEmpty;
        final revision = transport.hasServiceClock
            ? Hlc(millis: result.slot.header.revision, counter: 0, node: me)
            : null;
        final fields = result.sealed.maxStamp;
        final latest = revision != null && (fields == null || revision > fields)
            ? revision
            : fields;
        try {
          SyncUploadClockException.check(
            fields,
            seen: SyncUploadClockException.seenStamp(common, local.node),
          );
          if (transport.serverNow case final reference?) {
            SyncUploadClockException.check(revision, now: reference);
          }
        } on SyncUploadClockException {
          // Waiting for the clock must not download these slots again.
          await _saveFetchedSlots(
            fetched,
            localSlots,
            view,
            state,
            confirmedSlots,
            slotVersions,
          );
          rethrow;
        }
        if (latest != null && (slotStamp == null || latest > slotStamp)) {
          slotStamp = latest;
        }
        if (local case final RecoverySyncLocal recovery) {
          await recovery.rememberSlotRevision(
            person,
            result.slot.header.revision,
          );
        }
        final (withMine, _) = await localSlots.merge([result.slot], view: view);
        localSlots = withMine;
        // With every writer readable, the local scope participates in the
        // projection. Resealing can keep it visible if both the merged scope
        // and its authenticated policy will still be the same.
        final preservesProjection =
            opened.unreadableWriters.isEmpty &&
            result.slot.header.policy == opened.authenticatedPolicy &&
            result.scope.sameContents(scope);
        republishedSlotsPreserveProjection &= preservesProjection;
        await local.saveScope(
          person,
          result.scope,
          preservesProjection: preservesProjection,
        );
        final stamp = _preservationStamp(result.slot, view, currentKeyring);
        if (stamp != null) preserved['$person/$me'] = stamp;
        changes.add(
          V2SlotChange(personId: person, deviceId: me, data: result.slot.bytes),
        );
        uploadSlotSignatures[ownRef] = base64Encode(result.slot.signature);
        published.add(person);
        if (adding) {
          room--;
          ownRoom--;
        }
      } on SlotPublishBlockedException {
        // No toca ahora (falta clave, slot propio ilegible...): no se publica.
      } on SurpriseSlotFullException {
        legacySlotFull = true;
      } on EnvelopeTooLargeException {
        legacySlotFull = true;
      }
    }

    // B6 (revisión final): un buzón propio que esta vuelta no ha resuelto
    // (persona congelada, sin clave de sellado, sin derecho o inexistente)
    // espera como los demás y no se vuelve a bajar en cada vuelta. Los de
    // personas que solo se aplazan por el tope del `PUT` se miran en la
    // siguiente.
    for (final entry in inboxes.entries) {
      if (deferred.contains(entry.key)) continue;
      for (final slot in entry.value) {
        final key = '${slot.header.personId}/${slot.header.writer}';
        if (!webDone.containsKey(key) && !webWait.containsKey(key)) {
          webWait[key] = [slotVersions[key]!, nowMillis];
        }
      }
    }

    // Los slots ajenos no se destruyen nunca en el servidor (ADR 0005, 7;
    // B2): «no cuenta para abrir o autenticar» (lo decide `openScope` con
    // la vista, y `pruned` solo lo quita de la copia local) no quiere decir
    // «se puede borrar». Solo se cambian los propios, y siempre con datos.
    // Los abandonados siguen ocupando sitio: la presión sale por
    // `renewSuggested`.
    if (!identical(savedSlots, localSlots) && !savedSlots.sameAs(localSlots)) {
      await local.saveSlots(
        localSlots,
        preservesProjection: republishedSlotsPreserveProjection,
      );
    }

    // 8. Credenciales que el registro no respalda (para la fase 3).
    final unbacked = [
      for (final d in snap.devices)
        if (!d.revoked && !backed.contains(d.deviceId)) d.deviceId,
    ]..sort();
    final departed = [
      for (final d in snap.devices)
        if (d.revoked && d.deviceId != me && view.member(d.deviceId) != null)
          d.deviceId,
    ]..sort();

    // 9. ¿Hay algo que subir?
    final registryChanged =
        state.revocationOperations.isNotEmpty ||
        jsonEncode(registry.toJson()) != jsonEncode(remoteRegistry.toJson());
    // Con la clave común por época, los paquetes v4 van aparte (el común y
    // su reparto los decide el ciclo común) y aquí solo los v3.
    final serverV3 = v2
        ? [
            for (final p in snap.keyPackages)
              if (!FamilyKeyBundle.isV4(p)) p,
          ]
        : snap.keyPackages;
    var packages = _packagesToUpload(serverV3, state.keyPackageOutbox, view);
    final requiredHistory = {
      for (final p in [...serverV3, ...state.keyPackageOutbox])
        if ((p['from'] != me || _packageAllowed(p, view)) &&
            localSlots.all.any(
              (slot) =>
                  p['s'] == KeyScope.surprise(slot.header.personId) &&
                  p['e'] == slot.header.epoch &&
                  view.entitled(slot.header.writer, slot.header.personId) !=
                      null &&
                  p['to'] is String &&
                  p['from'] is String &&
                  view.entitled(p['to'] as String, slot.header.personId) !=
                      null &&
                  view.entitled(p['from'] as String, slot.header.personId) !=
                      null,
            ))
          jsonEncode(p),
    };
    var packagesChanged =
        packages.length != serverV3.length || state.keyPackageOutbox.isNotEmpty;
    // 8 y 9 de la sección 4: candidata, reparto e intención guardados antes
    // de sellar. El reparto de la clave común va primero y nunca se recorta
    // (A1 de la revisión de seguridad): detrás, los v3 (los más nuevos) y los v4 ajenos de otras
    // candidatas, mientras quepan en número y en bytes. Solo si el reparto
    // no cabe ni solo, no se sustituye el común (contrapresión) y se pide
    // renovar.
    CommonPlan? plan;
    var familyPackages = const <Map<String, Object?>>[];
    var commonPackagesFull = false;
    if (cycle != null) {
      plan = await cycle.prepare(
        received!,
        serverCommon: snap.common,
        serverPackages: snap.keyPackages,
        common: outgoing,
        view: view,
        registry: registry,
      );
      if (!familyPackagesFit(plan.mandatory)) {
        plan = plan.held();
        commonPackagesFull = true;
      }
      final (v3, v4) = budgetPackages(
        plan.mandatory,
        packages,
        plan.optional,
        preferred: plan.preferred,
      );
      packages = v3;
      familyPackages = v4;
      packages = trimOwnPackages(packages, familyPackages, me: me);
      String set(Iterable<Map<String, Object?>> l) =>
          (l.map(jsonEncode).toList()..sort()).join('\n');
      packagesChanged =
          state.keyPackageOutbox.isNotEmpty ||
          set([...packages, ...familyPackages]) != set(snap.keyPackages);
    } else {
      // El tope por escritor del Worker vale también sin la clave común.
      final trimmed = trimOwnPackages(packages, const [], me: me);
      if (trimmed.length != packages.length) packagesChanged = true;
      packages = trimmed;
    }
    // Historical keys referenced by live slots cannot be silently evicted to
    // meet package limits: keep the old snapshot and request renewal instead.
    if (!packages.map(jsonEncode).toSet().containsAll(requiredHistory)) {
      throw const V2GenerationFullException();
    }
    // Los slots abandonados ya no se podan (B2): también piden renovar. Un
    // servidor anterior no cuenta los slots en `capacity`; el manifiesto sí
    // (con su aviso, el de 64 slots, o el que diga `capacity`).
    final renew =
        (snap.capacity?.renew ?? false) ||
        snap.slots.length >=
            (snap.capacity?.slots?.warn ?? kV2LegacyWarnSlots) ||
        slotsFull ||
        commonPackagesFull;
    final retainedCommons = cycle == null
        ? 0
        : (await local.readRetainedCommons()).length;
    final commonBlocked =
        received != null &&
        commonWaits(received.status) &&
        !(plan?.replaced ?? false);
    final slotSignatures = confirmedSlots.map(
      (key, slot) => MapEntry(key, base64Encode(slot.signature)),
    );
    final previousSlotSignatures = state.slotSignatures;
    state = state.copyWith(
      created: true,
      version: snap.version,
      slotVersions: slotVersions,
      slotSignatures: slotSignatures,
      preservedDiskSlots: preserved,
      ignoredSlots: ignored,
      deferred: {...deferred, ...collectedPeople, ...published},
      webInboxDone: {
        for (final ref in snap.slots)
          if (webDone[ref.key] == ref.version) ref.key: ref.version,
      },
      // B1: la última recogida se conserva mientras la web siga en el
      // registro (activa o pendiente), aunque hoy no sea propia.
      webInboxFloors: {
        for (final e in state.webInboxFloors.entries)
          if (view.device(e.key.substring(e.key.indexOf('/') + 1))?.kind ==
              DeviceKind.web)
            e.key: e.value,
      },
      webInboxRejected: {
        for (final e in state.webInboxRejected.entries)
          if (view.device(e.key.substring(e.key.indexOf('/') + 1))?.kind ==
              DeviceKind.web)
            e.key: e.value,
      },
      webPlanInboxSeen: {
        for (final e in state.webPlanInboxSeen.entries)
          if (view.device(e.key.substring(e.key.indexOf('/') + 1))?.kind ==
              DeviceKind.web)
            e.key: e.value,
      },
      webInboxWait: {
        for (final ref in snap.slots)
          if (webWait[ref.key] case final w? when w[0] == ref.version)
            ref.key: w,
      },
      health: V2Health(
        unbackedCredentials: unbacked,
        departedDevices: departed,
        activePhones: [
          for (final device in snap.devices)
            if (!device.revoked && device.role == 'device') device.deviceId,
        ],
        renewSuggested: renew,
        writerSlotsFull: writerSlotsFull,
        commonBlocked: commonBlocked,
        commonBlockedWriter: commonBlocked ? received.block?.writer : null,
        commonPackagesFull: commonPackagesFull,
        commonKeyringFull: plan?.keyringFull ?? false,
        retainedCommons: retainedCommons,
        formatPendingDevices: [
          for (final device in pendingCommonFormatDevices(snap))
            if (device.deviceId != me) device.deviceId,
        ],
        selfFormatPending: pendingCommonFormatDevices(snap)
            .any((device) => device.deviceId == me),
      ),
    );
    // Guardar incluso si el PUT falla: la instantánea ya se verificó y los
    // avisos del servicio no se pueden reconstruir sin conexión.
    await local.saveState(state);

    Future<bool> hasUncoveredScopes() async {
      // A late public gift can also remain local while its protected scope
      // has no usable key. The common on disk still contains that gift.
      final commonGifts = common
          .wishBoundary()
          .collections[Collections.gifts]
          ?.keys;
      if (commonGifts?.any(
            (id) => outgoing.record(Collections.gifts, id) == null,
          ) ??
          false) {
        return true;
      }
      SlotSet? remoteSlots;
      for (final person in {...view.livePeople, ...localSlots.people}) {
        if (tombstoned.contains(person)) continue;
        final scope = await local.readScope(person);
        if (scope == null || scope.collections.values.every((r) => r.isEmpty)) {
          continue;
        }
        remoteSlots ??= (await SlotSet.verified(
          confirmedSlots.values,
          view: view,
        )).$1;
        final remote = await openScope(
          personId: person,
          slots: remoteSlots,
          keyring: currentKeyring,
          view: view,
        );
        if (remote == null ||
            !remote.doc.merge(scope).sameContents(remote.doc)) {
          return true;
        }
      }
      return false;
    }

    Future<({String? check, bool pending})> protectedCoverage(
      int version,
    ) async {
      final revision = switch (local) {
        ProtectedScopeRevisionLocal revision =>
          await revision.protectedScopeRevision(),
        _ => null,
      };
      final check = revision == null ? null : '$version:$revision';
      if (check != null &&
          check == state.protectedScopeCheck &&
          !state.unpublishedProtected &&
          !registryChanged &&
          canonicalJsonOf(previousSlotSignatures) ==
              canonicalJsonOf(slotSignatures)) {
        return (check: check, pending: false);
      }
      return (check: check, pending: await hasUncoveredScopes());
    }

    Future<void> checkConservation({required bool morePending}) async {
      // Wait for the last legacy batch and leave an incomplete pass for the
      // next sync. A completed pass can have missed changes made above.
      if (!morePending &&
          (!conserveWhileWaiting || _migrationConservation.completed) &&
          migrationStatus == SurpriseMigrationStatus.waitingForCapabilities) {
        _conservationRequested = await migration!.needsConservation(
          _migrationConservation,
        );
      }
    }

    if (!(plan == null ? commonChanged : plan.resealed) &&
        !registryChanged &&
        !packagesChanged &&
        changes.isEmpty) {
      final coverage = await protectedCoverage(snap.version);
      if (state.unpublishedProtected != coverage.pending ||
          state.protectedScopeCheck != coverage.check) {
        await local.saveState(
          state.copyWith(
            unpublishedProtected: coverage.pending,
            protectedScopeCheck: coverage.check,
          ),
        );
      }
      final authenticated = received == null ? remoteCommon : received.doc;
      await checkConservation(morePending: deferred.isNotEmpty);
      return () async => V2SyncOutcome(
        version: snap.version,
        view: view,
        hasOtherActiveCredential: snap.devices.any(
          (d) => !d.revoked && d.deviceId != me,
        ),
        uploaded: false,
        unbackedCredentials: unbacked,
        departedDevices: departed,
        frozenPeople: frozen,
        publishedPeople: published,
        rejectedSlots: rejected,
        renewSuggested: renew,
        slotsFull: slotsFull,
        writerSlotsFull: writerSlotsFull,
        legacySlotFull: legacySlotFull,
        morePending: deferred.isNotEmpty,
        unpublishedProtected: coverage.pending,
        commonStatus: received?.status,
        commonKid: received?.kid,
        commonPackagesFull: commonPackagesFull,
        commonCutover: cutover,
        migrationStatus: migrationStatus,
        syncedDoc: common,
        commonCovered:
            !commonBlocked &&
            !commonPackagesFull &&
            authenticated != null &&
            (!commonChanged || authenticated.covers(outgoing)),
        published: V2Published(
          common: snap.common,
          registry: snap.registry,
          keyPackages: snap.keyPackages,
          authenticatedLegacyCommon: authenticated,
        ),
      );
    }
    // B4: el mínimo del Worker sube con el primer común en formato 2 que
    // sube quien activa el corte (o quien ya tiene la marca y ve un servidor
    // atrasado), si su credencial anunció el formato.
    final raise =
        plan != null &&
        isFamilyEnvelope(plan.common) &&
        snap.minCommonFormat < kCommonFormatLatest &&
        (myCredential?.commonFormat ?? 1) >= kCommonFormatLatest &&
        (cutover == CommonCutover.activating || floor >= kCommonFormatLatest);
    if (raise &&
        cutover == CommonCutover.activating &&
        !state.commonMigrationPut) {
      // Antes del `PUT` del corte: desde aquí, nunca el formato 1.
      state = state.copyWith(commonMigrationPut: true);
      await local.saveState(state);
    }
    final upload = V2SnapshotUpload(
      common: plan?.common ?? await _seal(outgoing),
      registry: registry.toJson(),
      keyPackages: [...packages, ...familyPackages],
      slots: changes,
      minCommonFormat: raise ? kCommonFormatLatest : null,
    );
    final commonStamp = plan == null || plan.resealed
        ? outgoing.maxStamp
        : received?.doc?.maxStamp;
    final seenStamp = SyncUploadClockException.seenStamp(outgoing, local.node);
    final registryStillCurrent = switch (local) {
      RegistryRevisionLocal revision =>
        await revision.captureRegistryRevision(),
      _ => () async => (await local.registry()).sameAs(registry),
    };
    final preparedState = canonicalJsonOf(state.toJson());
    final preparedCommonKeys = canonicalJsonOf(
      (await local.readCommonKeys())?.toJson(),
    );
    return () async {
      final V2WriteResult put;
      try {
        onLegacyUpload?.call();
        transport.checkPhoneUploadStamp(commonStamp, seen: seenStamp);
        transport.checkPhoneUploadStamp(slotStamp, seen: seenStamp);
        put = await transport.putList(
          auth,
          version: snap.version,
          body: upload,
        );
      } on V2UploadReadTimeout catch (e) {
        if (e.retryAfter != null || published.length < 2) rethrow;
        _slotBatchLimit = published.length ~/ 2;
        onSlotBatchReduced?.call(_slotBatchLimit);
        throw const _Restart();
      }
      return _runLocked(() async {
        if (local case final RecoverySyncLocal recovery) {
          await recovery.assertSyncWritable();
        }
        final current = await local.readState();
        _checkSavedRevocation(current);
        switch (put) {
          case V2WriteOk(:final version):
            if (canonicalJsonOf(current.toJson()) != preparedState ||
                !await registryStillCurrent() ||
                !(await local.slots()).sameAs(localSlots) ||
                !(await local.common()).sameContents(common) ||
                canonicalJsonOf((await local.readCommonKeys())?.toJson()) !=
                    preparedCommonKeys) {
              // The remote write may have succeeded. Reconcile it with the local
              // edits on a new round before acknowledging any queued work.
              throw const _Restart();
            }
            if (plan != null) await cycle!.accepted(plan, familyPackages);
            final versions = {...slotVersions};
            final signatures = {...slotSignatures, ...uploadSlotSignatures};
            for (final c in changes) {
              final key = '${c.personId}/${c.deviceId}';
              if (c.data == null) {
                versions.remove(key);
                signatures.remove(key);
              } else {
                versions[key] = version;
              }
            }
            final remainingPackages = state.keyPackageOutbox
                .where(
                  (p) =>
                      _packageAllowed(p, view) &&
                      !packages.any(
                        (sent) => jsonEncode(sent) == jsonEncode(p),
                      ),
                )
                .toList();
            for (final change in changes) {
              final key = '${change.personId}/${change.deviceId}';
              final slot = localSlots.slotOf(change.personId, change.deviceId);
              if (change.data == null || slot == null) {
                confirmedSlots.remove(key);
              } else {
                confirmedSlots[key] = slot;
              }
            }
            final coverage = await protectedCoverage(version);
            await local.saveState(
              state.copyWith(
                version: version,
                slotVersions: versions,
                slotSignatures: signatures,
                keyPackageOutbox: remainingPackages,
                revocationOperations: const {},
                // El slot con lo recogido ya entró (B5).
                deferred: deferred,
                unpublishedProtected: coverage.pending,
                protectedScopeCheck: coverage.check,
              ),
            );
            // La marca irreversible, al terminar: un cierre antes deja el
            // servidor en el mínimo 2 y la vuelta siguiente sigue el corte.
            if (raise && cutover == CommonCutover.activating) {
              await CommonV2Bootstrap.finish(local);
              cutover = CommonCutover.activated;
            }
            final morePending =
                deferred.isNotEmpty || remainingPackages.isNotEmpty;
            try {
              await checkConservation(morePending: morePending);
            } on Object {
              // The legacy PUT is confirmed. Recheck conservation next sync.
              _migrationConservation.invalidate();
            }
            return V2SyncOutcome(
              version: version,
              view: view,
              hasOtherActiveCredential: snap.devices.any(
                (d) => !d.revoked && d.deviceId != me,
              ),
              uploaded: true,
              unbackedCredentials: unbacked,
              departedDevices: departed,
              frozenPeople: frozen,
              publishedPeople: published,
              rejectedSlots: rejected,
              renewSuggested: renew,
              slotsFull: slotsFull,
              writerSlotsFull: writerSlotsFull,
              legacySlotFull: legacySlotFull,
              morePending: morePending,
              unpublishedProtected: coverage.pending,
              commonStatus: received?.status,
              commonKid: plan == null
                  ? null
                  : plan.uploadedKid ?? received?.kid,
              commonReplaced: plan?.replaced ?? false,
              commonPackagesFull: commonPackagesFull,
              migrationStatus: migrationStatus,
              syncedDoc: common,
              commonCutover: cutover,
              published: V2Published(
                common: upload.common,
                registry: upload.registry,
                keyPackages: upload.keyPackages,
              ),
            );
          case V2WriteStale():
            // Lo fusionado ya está guardado; la siguiente vuelta lo vuelve a subir
            // sobre la instantánea nueva.
            throw const _Restart();
          case V2WriteNotFound():
            throw const V2ListGoneException();
        }
      });
    };
  }

  Future<void> _openPackages(
    List<Map<String, Object?>> packages,
    RegistryView view,
  ) async {
    final me = view.me;
    final keys = <SurpriseKey>[];
    for (final raw in packages) {
      if (raw['to'] != me) continue;
      final KeyBundle bundle;
      try {
        bundle = KeyBundle.fromJson(raw);
      } on KeyBundleException {
        continue;
      }
      if (KeyScope.personOf(bundle.scope) == null) {
        // La rotación de la clave de la familia está pendiente (fase 2b,
        // segunda parte): un paquete de la familia aún no se aplica.
        continue;
      }
      try {
        keys.add(await bundle.openSurpriseKey(mine: local.keys, view: view));
      } on KeyBundleException {
        continue;
      }
    }
    if (keys.isEmpty) return;
    await local.updateKeyring((current) {
      var next = current;
      for (final key in keys) {
        if (view.myPerson == key.personId) continue;
        try {
          next = next.withKey(
            key,
            registryEpoch: view.epoch,
            allowed: view.entitledDevices(key.personId),
          );
        } on KeyringConflictException {
          continue;
        }
      }
      return next;
    });
  }

  /// Conserva los paquetes ajenos del servidor: la falta de derecho de un
  /// intermediario no autoriza borrarlos. Solo revalida los emitidos por
  /// este móvil, incluidos los ya publicados. Sin repetidos, hasta 512.
  List<Map<String, Object?>> _packagesToUpload(
    List<Map<String, Object?>> server,
    List<Map<String, Object?>> fresh,
    RegistryView view,
  ) {
    final seen = <String>{};
    final out = <Map<String, Object?>>[];
    for (final p in server) {
      if (p['from'] == view.me && !_packageAllowed(p, view)) continue;
      if (seen.add(jsonEncode(p))) out.add(p);
    }
    for (final p in fresh) {
      if (_packageAllowed(p, view) && seen.add(jsonEncode(p))) out.add(p);
    }
    return out.length > 512 ? out.sublist(out.length - 512) : out;
  }

  /// Recoge en [scope] los [inboxes] de las webs propias para [person]
  /// (1.0.6, ADR 0009, A.8.4). Devuelve el ámbito (el mismo si no cambia),
  /// el estado con las últimas recogidas y el contador de lápidas, y los
  /// buzones resueltos (no se vuelven a bajar mientras no cambien), los que
  /// esperan y si se recogió alguno (entonces hay que publicar).
  Future<
    ({
      FamilyDoc scope,
      V2SyncState state,
      Map<String, int> done,
      Set<String> waiting,
      bool collected,
    })
  >
  _collectWebInboxes({
    required String person,
    required FamilyDoc scope,
    required OpenedScope opened,
    required List<SealedSlot> inboxes,
    required Set<String> ownWebIds,
    required RegistryView view,
    required SurpriseKeyring keyring,
    required V2SyncState state,
    required Map<String, int> slotVersions,
    required int nowMillis,
    FamilyDoc? common,
  }) async {
    final floors = {...state.webInboxFloors};
    final rejectedInboxes = {...state.webInboxRejected};
    final planInboxSeen = {...state.webPlanInboxSeen};
    // Los planes de deseos solo entran si todos los demás móviles que leen
    // este ámbito los anuncian (un 1.0.6 rechazaría el bloque entero).
    final plansAllowed = wishPlansAllowed([
      for (final device in view.entitledDevices(person))
        if (device != view.me) opened.parts[device],
    ]);
    // Recogida transitiva: lo que otro móvil de la misma persona ya declara
    // haber recogido (`s[web]`) ya viene en su slot.
    // También el slot propio (B1): si este móvil perdió su estado, lo que ya
    // declaró sigue valiendo.
    for (final part in opened.parts.entries) {
      if (view.member(part.key)?.personId != view.myPerson) continue;
      for (final web in ownWebIds) {
        final seen = part.value.seen[web];
        final key = '$person/$web';
        if (seen == null) continue;
        final floor = floors[key];
        final planAware =
            part.value.wishPlans >= kWishPlanCapability &&
            part.value.planInboxSeen[web] == seen;
        if (floor != null &&
            seen.compareTo(floor) <= 0 &&
            !(seen == floor && planAware && planInboxSeen[key] != seen)) {
          continue;
        }
        floors[key] = seen;
        // Keep the outcome and plan support of the same declaration.
        if (planAware) {
          planInboxSeen[key] = seen;
        } else {
          planInboxSeen.remove(key);
        }
        if (part.value.rejectedInboxes[web] == seen) {
          rejectedInboxes[key] = seen;
        } else {
          rejectedInboxes.remove(key);
        }
      }
    }
    final done = <String, int>{};
    final waiting = <String>{};
    var collected = false;
    final day = nowMillis ~/ Duration.millisecondsPerDay;
    var count = state.webTombstoneDay == day ? state.webTombstoneCount : 0;
    var next = scope;
    for (final inbox in inboxes) {
      final h = inbox.header;
      final key = '$person/${h.writer}';
      final floor = floors[key];
      final web = view.member(h.writer);
      if (web == null || web.kind != DeviceKind.web) continue;
      if (floor != null &&
          (h.version.compareTo(floor) < 0 ||
              (h.version == floor && planInboxSeen[key] == floor))) {
        done[key] = slotVersions[key]!;
        continue;
      }
      // Del futuro (época que el registro no ha abierto o revisión
      // adelantada), o con algún escritor ilegible (no se sabe si el regalo
      // existe, B4): espera.
      if (h.epoch > view.epoch ||
          h.revision > nowMillis + kMaxSlotClockSkew.inMilliseconds ||
          opened.unreadableWriters.isNotEmpty) {
        waiting.add(key);
        continue;
      }
      if (!await inbox.verifySignature(web.signingKey)) {
        done[key] = slotVersions[key]!;
        continue;
      }
      final key2 = keyring.keyFor(person, h.epoch, h.kid);
      // Sin la clave con que se selló, espera a que llegue.
      if (key2 == null) {
        waiting.add(key);
        continue;
      }
      final OpenedSlot content;
      try {
        content = await inbox.open(
          expectedListId: view.listId,
          key: key2,
          signingKey: web.signingKey,
        );
      } on ProtectedEnvelopeException {
        done[key] = slotVersions[key]!;
        continue;
      }
      if (h.version == floor && content.planRecords == 0) {
        done[key] = slotVersions[key]!;
        continue;
      }
      final result = absorbWebInbox(
        scope: next,
        inbox: content,
        nowMillis: nowMillis,
        tombstoneBudget: kMaxWebTombstonesPerDay - count,
        webPersonId: web.personId,
        common: common,
        plansAllowed: plansAllowed,
      );
      if (result.waiting) {
        waiting.add(key);
        continue;
      }
      floors[key] = h.version;
      if (content.planRecords > 0) {
        planInboxSeen[key] = h.version;
      } else {
        planInboxSeen.remove(key);
      }
      done[key] = slotVersions[key]!;
      // Rechazado o recogido: hay que declarar `s[web]` para que la web lo
      // deje de reenviar.
      collected = true;
      if (result.rejected != null) {
        // La web tiene que saber que no se recogió: el slot lo declara.
        rejectedInboxes[key] = h.version;
        continue;
      }
      rejectedInboxes.remove(key);
      next = result.scope;
      count += result.tombstones;
    }
    final changedFloors =
        floors.length != state.webInboxFloors.length ||
        floors.entries.any((e) => state.webInboxFloors[e.key] != e.value) ||
        rejectedInboxes.length != state.webInboxRejected.length ||
        rejectedInboxes.entries.any(
          (e) => state.webInboxRejected[e.key] != e.value,
        ) ||
        planInboxSeen.length != state.webPlanInboxSeen.length ||
        planInboxSeen.entries.any(
          (e) => state.webPlanInboxSeen[e.key] != e.value,
        );
    final changedCount =
        count != (state.webTombstoneDay == day ? state.webTombstoneCount : 0);
    return (
      scope: next,
      state: changedFloors || changedCount
          ? state.copyWith(
              webInboxFloors: floors,
              webInboxRejected: rejectedInboxes,
              webPlanInboxSeen: planInboxSeen,
              webTombstoneDay: day,
              webTombstoneCount: count,
            )
          : state,
      done: done,
      waiting: waiting,
      collected: collected,
    );
  }

  bool _packageAllowed(Map<String, Object?> raw, RegistryView view) {
    try {
      final p = KeyBundle.fromJson(raw);
      final person = KeyScope.personOf(p.scope);
      if (p.fromDevice != view.me ||
          p.listId != view.listId ||
          person == null ||
          p.epoch > view.epoch) {
        return false;
      }
      if (!view.selfEntitled(person)) return false;
      // 1.0.6 (ADR 0009): la clave para una web propia vale mientras la web
      // siga siendo propia con la misma ficha, sea de otra persona y la
      // época no haya cambiado (después recibe las nuevas).
      for (final web in view.ownWebs()) {
        if (web.deviceId != p.toDevice) continue;
        return person != web.personId &&
            p.epoch == view.epoch &&
            web.recordDigest == p.recipientRecord &&
            view.self.recordDigest == p.senderRecord &&
            p.audience.every(
              (id) => id == web.deviceId || view.entitled(id, person) != null,
            );
      }
      final sender = view.entitled(p.fromDevice, person);
      final recipient = view.entitled(p.toDevice, person);
      return sender != null &&
          recipient != null &&
          sender.recordDigest == p.senderRecord &&
          recipient.recordDigest == p.recipientRecord &&
          (p.epoch < view.epoch ||
              p.audience.every((id) => view.entitled(id, person) != null));
    } on KeyBundleException {
      return false;
    }
  }
}

// Reuse the authenticated envelope from the first RG 4 round.
class _FullSyncMigration extends SurpriseMigration {
  _FullSyncMigration({
    required this.verified,
    required this.state,
    required super.local,
    required super.transport,
    required super.auth,
    required super.snapshot,
    required super.registry,
    required super.view,
  });

  final OpenedCommonEnvelopeV4? verified;
  final V2SyncState state;

  @override
  Future<OpenedCommonEnvelopeV4> openConfirmed({
    CommonKeyMode? expected,
  }) async {
    final opened = verified;
    if (opened != null &&
        (expected == null || opened.header.mode == expected)) {
      return opened;
    }
    var resolvedMode = expected;
    final history = state.webRecoveryKeys;
    if (history != null &&
        (history.isNotEmpty || snapshot.devices.any((d) => d.role == 'web'))) {
      final declared = snapshot.commonMode;
      if (declared != null && declared != 0 && declared != 1) {
        return super.openConfirmed(expected: expected);
      }
      final mode =
          expected ??
          await local.commonKeyMode() ??
          (await local.commonFormatFloor() == kFamilyEnvelopeVersion ||
                  (await local.readState()).commonFormatV2 ||
                  declared == CommonKeyMode.epoch.wireValue
              ? CommonKeyMode.epoch
              : CommonKeyMode.simple);
      resolvedMode = mode;
      if (declared != null && declared != mode.wireValue) {
        throw const EnvelopeAuthException(
          'Common mode conflicts with the generation',
        );
      }
      final header = peekCommonEnvelopeV4(snapshot.common, expectedMode: mode);
      if (state.retiredWebCommon case final pinned?
          when pinned.hash == sha256Hex(snapshot.common)) {
        return super.openConfirmed(expected: mode);
      }
      final knownWeb = history.containsKey(header.writer);
      final recoveryKey = history[header.writer];
      if (state.revokedWebCredentials.contains(header.writer)) {
        if (recoveryKey == null) {
          throw const EnvelopeAuthException(
            'Common writer has no live approval',
          );
        }
        return CommonV2Cycle(local).openFull(
          snapshot.common,
          mode: mode,
          packages: snapshot.keyPackages,
          registry: registry,
          view: view,
          retiredWebSigningKey: decodeBase64Url(recoveryKey),
        );
      }
      if (knownWeb &&
          !snapshot.devices.any(
            (d) => d.deviceId == header.writer && d.role == 'web',
          )) {
        throw const EnvelopeAuthException('Common writer has no live approval');
      }
      for (final d in snapshot.devices) {
        if (d.role != 'web' || d.deviceId != header.writer) continue;
        final member = view.member(d.deviceId);
        // A closed recovery can still be followed by an ordinary active
        // write. Revalidate its approval without reopening the history entry.
        final key =
            recoveryKey ??
            (await _snapshotWebHistory(const {}, view, snapshot))[d.deviceId];
        if (d.revoked ||
            key == null ||
            member?.kind != DeviceKind.web ||
            !constantTimeEquals(member!.signingKey, decodeBase64Url(key))) {
          throw const EnvelopeAuthException(
            'Common writer has no live approval',
          );
        }
        break;
      }
    }
    return super.openConfirmed(expected: resolvedMode);
  }
}
