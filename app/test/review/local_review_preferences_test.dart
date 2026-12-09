import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/family/data/storage_native.dart';
import 'package:regalos/features/review/data/local_review_preferences.dart';
import 'package:regalos/features/review/domain/review_policy.dart';

void main() {
  for (final (label, count, usageDays, oldFields, version) in [
    ('counter and date', 2, false, <String, Object?>{}, null),
    (
      'usage days',
      2,
      true,
      {
        'firstOpenDay': 'ignored',
        'lastOpenDay': '2026-09-20',
        'openDays': 5,
        'lastRequestVersion': '1.0.12',
      },
      '1.0.12',
    ),
    ('usage days without a version', 2, true, {'openDays': 4}, null),
    (
      'usage days and three attempts',
      3,
      true,
      {
        'firstOpenDay': '2026-09-16',
        'lastOpenDay': '2026-09-20',
        'openDays': 5,
        'lastRequestedVersion': '1.0.12',
      },
      '1.0.12',
    ),
  ]) {
    test(
      'reads a legacy file with $label and writes only review history',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'review_preferences_',
        );
        addTearDown(() => dir.delete(recursive: true));
        final excluded = <String>[];
        final files = DirectoryFileStore(
          () async => dir,
          excludeFromBackupHook: (path) async {
            excluded.add(File(path).uri.pathSegments.last);
          },
        );
        final preferences = LocalReviewPreferences(files);
        expect((await preferences.readState()).count, 0);
        expect(await dir.list().toList(), isEmpty);

        const name = 'review.json';
        final oldFile = utf8.encode(
          jsonEncode({
            'count': count,
            'lastRequestedAt': '2026-09-20T17:23:56+02:00',
            ...oldFields,
          }),
        );
        await files.writeAtomic(name, oldFile);
        excluded.clear();

        final legacy = await preferences.readState();
        expect(legacy.count, count);
        final requestedAt = DateTime.utc(2026, 9, 20, 15, 23, 56);
        expect(legacy.lastRequestedAt, requestedAt);
        expect(legacy.lastRequestedVersion, version);
        if (usageDays) {
          expect(excluded, ['review.json.tmp', 'review.json']);
          final migrated = (await files.read(name))!;
          expect(jsonDecode(utf8.decode(migrated)), {
            'count': count,
            'lastRequestedAt': requestedAt.toIso8601String(),
            'lastRequestedVersion': version,
          });
          excluded.clear();
          await preferences.readState();
          expect(excluded, isEmpty);
          expect(await files.read(name), migrated);
        } else {
          expect(excluded, isEmpty);
          expect(await files.read(name), oldFile);
        }

        final now = DateTime(2026, 12, 20, 12);
        expect(
          ReviewPolicy.shouldAsk(state: legacy, now: now, version: '1.0.13'),
          count < 3,
        );
        if (count == 3) return;
        await preferences.writeState(legacy.requestedAt(now, '1.0.13'));
        expect(excluded, ['review.json.tmp', 'review.json']);
        expect(jsonDecode(utf8.decode((await files.read(name))!)), {
          'count': 3,
          'lastRequestedAt': now.toUtc().toIso8601String(),
          'lastRequestedVersion': '1.0.13',
        });

        final requested = await LocalReviewPreferences(files).readState();
        expect(requested.count, 3);
        expect(requested.lastRequestedAt, now.toUtc());
        expect(requested.lastRequestedVersion, '1.0.13');
      },
    );
  }
}
