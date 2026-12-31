/// Lo que las pantallas de grupos (ADR 0012) necesitan saber, y nada más: la
/// capa de datos lo rellena y los widgets solo lo pintan. Ni proveedores, ni
/// almacén, ni datos de personas o regalos.
library;

import 'package:flutter/foundation.dart';

/// Cuántos grupos caben en un móvil.
const int kMaxGroups = 4;

/// Lo que puede medir el nombre privado de un grupo.
const int kGroupNameMaxLength = 24;

/// Cómo está la sincronización de un grupo.
enum GroupSyncState {
  /// Todo enviado. Solo se dice del grupo abierto: los demás no sincronizan.
  upToDate,

  /// Tiene cambios sin enviar.
  pendingChanges,

  /// Nunca se ha conectado: solo está en este móvil.
  localOnly,

  /// Se dejó de sincronizar: queda una copia.
  syncStopped,

  /// No se puede abrir (falta su clave, está dañado…).
  cannotOpen,

  /// Se empezó a quitar y no ha terminado (sin red, respuesta incierta).
  removalUnfinished,
}

/// Cómo está el código de recuperación de un grupo en este móvil.
enum GroupRecoveryState {
  /// Falta.
  missing,

  /// Preparado.
  ready,

  /// Pendiente de confirmar o de actualizar.
  unchecked,

  /// Requiere atención.
  needsAttention,

  /// La identidad pasó a otro móvil: la copia es de solo lectura.
  transferred,
}

/// Un grupo tal como se enseña en el selector y en la gestión.
@immutable
class GroupSummary {
  /// Crea el resumen de un grupo.
  const GroupSummary({
    required this.id,
    required this.name,
    this.sync = GroupSyncState.upToDate,
    this.recovery = GroupRecoveryState.missing,
    this.otherDevices,
    int? otherPhones,
  }) : otherPhones = otherPhones ?? (otherDevices == 0 ? 0 : null);

  /// El `localFamilyId`.
  final String id;

  /// El nombre privado, que solo se ve en este móvil.
  final String name;

  /// Cómo está su sincronización.
  final GroupSyncState sync;

  /// Cómo está su código de recuperación.
  final GroupRecoveryState recovery;

  /// Cuántos otros móviles y navegadores tienen acceso; 0 si solo está en
  /// este móvil y `null` si no se sabe.
  final int? otherDevices;

  /// Cuántos de ellos son móviles, o `null` si no se sabe. Decide qué avisa
  /// «Quitar»: desde un navegador no se puede volver a invitar a este móvil.
  final int? otherPhones;

  /// Si la copia de este móvil es de solo lectura.
  bool get isTransferred => recovery == GroupRecoveryState.transferred;

  /// Si tiene cambios sin enviar.
  bool get hasPendingChanges => sync == GroupSyncState.pendingChanges;

  @override
  bool operator ==(Object other) =>
      other is GroupSummary &&
      other.id == id &&
      other.name == name &&
      other.sync == sync &&
      other.recovery == recovery &&
      other.otherDevices == otherDevices &&
      other.otherPhones == otherPhones;

  @override
  int get hashCode =>
      Object.hash(id, name, sync, recovery, otherDevices, otherPhones);
}

/// Los grupos de este móvil y cuál está abierto.
@immutable
class GroupsViewData {
  /// Crea la vista. [groups] va en orden de alta y [openId] es uno de ellos.
  GroupsViewData({
    required List<GroupSummary> groups,
    required this.openId,
    this.reservedSlots = 0,
  }) : assert(groups.any((g) => g.id == openId), 'openId no está en groups'),
       groups = List<GroupSummary>.unmodifiable(groups);

  /// Los grupos, en orden de alta (el orden no cambia al cambiar de grupo).
  final List<GroupSummary> groups;

  /// El grupo abierto.
  final String openId;

  /// Plazas reservadas por altas a medias, que aún no están en [groups].
  final int reservedSlots;

  /// El grupo abierto.
  GroupSummary get open => groups.firstWhere((g) => g.id == openId);

  /// Con un solo grupo no hay nombre ni selector.
  bool get hasSeveral => groups.length > 1;

  /// Si no cabe ninguno más.
  bool get isFull => groups.length + reservedSlots >= kMaxGroups;

  /// Los nombres de los demás, para no repetirlos.
  List<String> namesExcept(String? id) => [
    for (final g in groups)
      if (g.id != id) g.name,
  ];

  @override
  bool operator ==(Object other) =>
      other is GroupsViewData &&
      other.openId == openId &&
      other.reservedSlots == reservedSlots &&
      listEquals(other.groups, groups);

  @override
  int get hashCode =>
      Object.hash(openId, reservedSlots, Object.hashAll(groups));
}

/// Por qué no vale un nombre.
enum GroupNameProblem {
  /// Está en blanco.
  empty,

  /// Ya lo tiene otro grupo.
  taken,
}

/// El nombre como se guarda: sin espacios en los extremos ni seguidos.
String normalizeGroupName(String name) =>
    name.trim().replaceAll(RegExp(r'\s+'), ' ');

/// Lo que le pasa a [name] frente a los nombres de los demás, o `null` si vale.
/// Dos nombres que solo cambian en mayúsculas o espacios son el mismo.
GroupNameProblem? groupNameProblem(String name, Iterable<String> others) {
  final value = normalizeGroupName(name).toLowerCase();
  if (value.isEmpty) return GroupNameProblem.empty;
  if (others.any((o) => normalizeGroupName(o).toLowerCase() == value)) {
    return GroupNameProblem.taken;
  }
  return null;
}
