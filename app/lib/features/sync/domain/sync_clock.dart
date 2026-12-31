import 'dart:math';

import 'package:clock/clock.dart';

import '../../../core/sync/family_doc.dart';
import '../../../core/sync/hlc.dart';

/// A write is held until an uncached service response supplies a recent Date.
class SyncUploadTimeUnavailable implements Exception {
  const SyncUploadTimeUnavailable();
}

/// A saved sync candidate is waiting for the wall clock to catch up.
class SyncUploadClockException implements Exception {
  const SyncUploadClockException(
    this.eligibleAt, {
    this.localClockAhead = false,
  });

  final bool localClockAhead;

  final DateTime eligibleAt;

  /// Recheck immediately before sending, including replays from disk.
  ///
  /// [seen] is the newest stamp of another phone that this one accepted (see
  /// [seenStamp]): the others are at least there. Only what is more than
  /// [kMaxHlcDrift] past both waits, so a clock running behind here, which
  /// only followed theirs, holds nothing back.
  static void check(Hlc? stamp, {Hlc? seen, DateTime? now}) {
    final reference = max(
      (now ?? clock.now()).millisecondsSinceEpoch,
      seen?.millis ?? 0,
    );
    if (stamp != null && reference < stamp.eligibleAtMillis) {
      throw SyncUploadClockException(
        DateTime.fromMillisecondsSinceEpoch(stamp.eligibleAtMillis),
      );
    }
  }

  /// [check] for the newest stamp of [doc], on the phone [node].
  static void checkDoc(FamilyDoc doc, String node) =>
      check(doc.maxStamp, seen: seenStamp(doc, node));

  /// The newest stamp in [doc] written by another phone than [node], or null.
  static Hlc? seenStamp(FamilyDoc doc, String node) {
    Hlc? newest;
    for (final records in doc.collections.values) {
      for (final record in records.values) {
        for (final field in record.fields.values) {
          final stamp = field.stamp;
          if (stamp.node != node && (newest == null || stamp > newest)) {
            newest = stamp;
          }
        }
      }
    }
    return newest;
  }
}
