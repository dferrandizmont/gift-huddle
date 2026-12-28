import 'dart:math' show max, min;

import 'package:clock/clock.dart';

import '../../../core/sync/family_doc.dart';
import '../../../core/sync/hlc.dart';

/// Re-dates a field, strictly after its predecessor if it has one.
Hlc repairWebStamp(int editMillis, {required String node, Hlc? after}) =>
    withClock(
      Clock.fixed(DateTime.fromMillisecondsSinceEpoch(editMillis)),
      HlcClock(node: node, last: after).now,
    );

/// FamilyController starts a gift edit on its public clock. When the edit
/// belongs to a legacy inbox, assign its new fields on that scope's clock.
FamilyDoc stampLegacyPrivateGiftEdit(FamilyDoc edit, HlcClock scopeClock) {
  final stamps = {
    for (final records in edit.collections.values)
      for (final record in records.values)
        for (final field in record.fields.values)
          if (field.stamp.node == scopeClock.node) field.stamp,
  }.toList()..sort();
  if (stamps.isEmpty || stamps.first > scopeClock.last) return edit;
  return replaceWebStamps(edit, {
    for (final stamp in stamps) stamp: scopeClock.now(),
  });
}

FamilyDoc replaceWebStamps(FamilyDoc doc, Map<Hlc, Hlc> replacements) =>
    mapWebStamps(doc, (_, _, _, stamp) => replacements[stamp] ?? stamp);

FamilyDoc mapWebStamps(
  FamilyDoc doc,
  Hlc Function(String collection, String id, String name, Hlc stamp) stampFor,
) => FamilyDoc(
  listId: doc.listId,
  collections: {
    for (final collection in doc.collections.entries)
      collection.key: {
        for (final record in collection.value.values)
          record.id: SyncRecord(
            id: record.id,
            fields: {
              for (final field in record.fields.entries)
                field.key: FieldValue(
                  value: field.value.value,
                  stamp: stampFor(
                    collection.key,
                    record.id,
                    field.key,
                    field.value.stamp,
                  ),
                ),
            },
          ),
      },
  },
);

/// Confirmed fields are already visible to other devices, including our
/// own earlier uploads. Date can tighten the wall clock bound, but a Date
/// from the future cannot authorize a stamp the wall clock would reject.
int webUploadLimit(DateTime wall, DateTime? server, Hlc? basis) =>
    max(
      min(
        wall.millisecondsSinceEpoch,
        server?.millisecondsSinceEpoch ?? wall.millisecondsSinceEpoch,
      ),
      basis?.millis ?? 0,
    ) +
    kMaxHlcDrift.inMilliseconds;
