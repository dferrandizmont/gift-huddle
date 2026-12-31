import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/protected_doc.dart';
import 'package:regalos/core/sync/protected_envelope.dart'
    show kMovedInField, kWebNewField;

import 'v1_1_0_family_doc.dart';

/// The gift writes in v1.1.0's _transitionCommonV4 and
/// _publishCommonV4Gift. The caller supplies the published policy separately.
FamilyDoc transitionVisibilityV110(
  FamilyDoc doc,
  HlcClock clock,
  String person, {
  required bool activate,
}) {
  final source = activate ? Collections.gifts : Collections.surprises;
  final target = activate ? Collections.surprises : Collections.gifts;
  var next = doc;
  for (final record in doc.recordsIn(source)) {
    if (record.isDeleted ||
        record['recipientId'] != person ||
        doc.hasGiftRecipientConflict(record.id)) {
      continue;
    }
    final id = activate
        ? record.id
        : publishedGiftId(
            listId: doc.listId,
            personId: person,
            giftId: record.id,
            salt: switch (record[kPublishSaltField]) {
              final String salt => salt,
              _ => '',
            },
            rev: 0,
          );
    if (!activate && next.hasGiftRecipientConflict(id)) continue;
    final existing = next.record(target, id);
    if (existing != null &&
        (activate || !existing.isDeleted) &&
        existing['recipientId'] != person) {
      continue;
    }
    final copy = activate
        ? record
        : SyncRecord(
            id: id,
            fields: {
              for (final field in record.fields.entries)
                if (field.key != kPublishSaltField &&
                    field.key != kMovedInField &&
                    field.key != kWebNewField)
                  field.key: field.value,
            },
          );
    next = next
        .merge(
          FamilyDoc(
            listId: doc.listId,
            collections: {
              target: {id: copy},
            },
          ),
        )
        .delete(clock, source, record.id);
  }
  return next;
}
