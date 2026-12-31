/// Fronteras del común RG 1/2 y RG 4 y de la copia (ADR 0010 y 0011).
///
/// Dart puro, sin Flutter.
library;

import 'envelope.dart';
import 'family_doc.dart';
import 'family_envelope.dart' show kFamilyEnvelopeVersion;
import 'model.dart';
import 'wish.dart';
import 'wish_plan.dart';

/// Campos exclusivos de los planes. En el común RG 4 solo pueden ir dentro
/// de `wishPlans`; en RG 1/2 no viajan en el común.
const Set<String> kWishPlanOnlyFields = {
  'sourceWishId',
  'claimantPersonId',
  'purchaseUrl',
  'giverNote',
  'reservedYear',
  'reservedOccasionId',
};

/// Finalidad de los datos al cruzar la frontera de un documento.
enum FamilyDocPurpose {
  sync,
  checkpoint,
  restore,
  publicCopy,
  exchange;

  bool get isPublic => this == publicCopy || this == exchange;
}

/// Identifica los regalos vivos pendientes de traslado según la política
/// efectiva de cada destinatario. [hidesGifts] consulta esa política.
Set<String> pendingGiftTransfersFor(
  FamilyDoc doc,
  bool Function(String personId) hidesGifts,
) {
  final blocked = <String, bool>{};
  final pending = <String>{};
  final gifts = doc.collections[Collections.gifts];
  if (gifts == null) return pending;
  for (final entry in gifts.entries) {
    final record = entry.value;
    final person = record['recipientId'];
    if (!record.isDeleted &&
        person is String &&
        blocked.putIfAbsent(person, () => hidesGifts(person))) {
      pending.add(entry.key);
    }
  }
  return pending;
}

/// Fronteras del documento común.
extension WishBoundary on FamilyDoc {
  /// La frontera heredada, que sanea RG 1/2 sin cambiar sus llamadas.
  FamilyDoc wishBoundary() => commonBoundary(
    format: kSimpleEnvelopeVersion,
    purpose: FamilyDocPurpose.sync,
  );

  /// Aplica la frontera para el [format] del documento y su [purpose].
  /// En RG 4 íntegro las colecciones desconocidas se conservan opacas. Una
  /// estructura privada inválida provoca [EnvelopeFormatException]. La
  /// copia pública o de intercambio solo incluye colecciones conocidas.
  /// Para esas finalidades se exige [pendingGiftTransfers], calculado por
  /// el llamador con la política efectiva de los destinatarios.
  ///
  /// El formato de origen puede ser RG 4 al proyectar una copia. El códec
  /// RG 4 solo admite sincronización, checkpoint y restauración.
  FamilyDoc commonBoundary({
    required int format,
    required FamilyDocPurpose purpose,
    Set<String>? pendingGiftTransfers,
    bool repairDerivedRecords = true,
  }) {
    final isPublic = purpose.isPublic;
    final full = format == kCommonEnvelopeV4Version && !isPublic;
    if (isPublic && pendingGiftTransfers == null) {
      throw const EnvelopeFormatException('faltan los traslados pendientes');
    }
    if (format != kSimpleEnvelopeVersion &&
        format != kFamilyEnvelopeVersion &&
        format != kCommonEnvelopeV4Version &&
        !(isPublic && format == kFileEnvelopeVersion)) {
      throw const EnvelopeFormatException(
        'formato incompatible con la finalidad',
      );
    }
    final canonical = (full && repairDerivedRecords) || isPublic
        ? reconcileGiftRelocations()
        : this;
    final normalized = (full || isPublic ? canonical.scrubbed() : canonical)
        .normalizedWishes();
    var changed = !identical(normalized, this);
    final out = <String, Map<String, SyncRecord>>{};
    for (final entry in normalized.collections.entries) {
      final name = entry.key;
      if ((!full &&
              (name == Collections.wishPlans ||
                  name == Collections.surpriseConflicts ||
                  name == Collections.giftRelocations ||
                  name == Collections.surprises)) ||
          (isPublic && !Collections.publicNames.contains(name))) {
        changed = true;
        continue;
      }
      final records = entry.value;
      Map<String, SyncRecord>? kept;
      for (final e in records.entries) {
        final record = e.value;
        final hasPlanFields = record.fields.keys.any(
          kWishPlanOnlyFields.contains,
        );
        if (full && name != Collections.wishes) {
          _validateCommonRecord(name, e.key, record, hasPlanFields);
        }
        final bad = name == Collections.wishes
            ? validateWishRecord(record) != null
            : !full && hasPlanFields;
        if (bad ||
            (isPublic &&
                name == Collections.gifts &&
                !record.isDeleted &&
                (pendingGiftTransfers!.contains(e.key) ||
                    normalized.hasGiftRecipientConflict(e.key) ||
                    normalized.record(Collections.surprises, e.key) != null))) {
          kept ??= {...records};
          kept.remove(e.key);
        }
      }
      if (kept != null) changed = true;
      out[name] = kept ?? records;
    }
    final checked = changed
        ? FamilyDoc(listId: listId, collections: out)
        : this;
    return full && repairDerivedRecords
        ? checked.tombstonePlansForDeletedRecipients()
        : checked;
  }
}

void _validateCommonRecord(
  String collection,
  String id,
  SyncRecord record,
  bool hasPlanFields,
) {
  if (collection == Collections.wishPlans) {
    if (id.isEmpty ||
        id != record.id ||
        (!record.isDeleted && !WishPlan.isCommonPlanRecord(record))) {
      throw const EnvelopeFormatException('plan no válido');
    }
    return;
  }
  if (hasPlanFields) {
    throw const EnvelopeFormatException('campos de plan fuera de wishPlans');
  }
  if (collection == Collections.surprises) {
    final gift = Gift.fromRecord(record);
    if (id.isEmpty ||
        id != record.id ||
        (!record.isDeleted && (gift == null || gift.recipientId.isEmpty))) {
      throw const EnvelopeFormatException('sorpresa no válida');
    }
  }
}
