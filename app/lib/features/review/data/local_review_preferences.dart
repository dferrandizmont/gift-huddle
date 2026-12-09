import 'dart:convert';

import '../../family/data/storage.dart';
import '../domain/review_policy.dart';
import '../domain/review_ports.dart';

class LocalReviewPreferences implements ReviewPreferences {
  LocalReviewPreferences(this._files);

  static const _fileName = 'review.json';
  final FileStore _files;

  @override
  Future<ReviewState> readState() async {
    final bytes = await _files.read(_fileName);
    if (bytes == null) return const ReviewState();

    final json = jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
    final count = json['count'] as int;
    final timestamp = json['lastRequestedAt'] as String?;
    final date = timestamp == null ? null : DateTime.tryParse(timestamp);
    if (count < 0 || (count > 0 && date == null)) {
      throw const FormatException('Invalid review history');
    }
    final state = ReviewState(
      count: count,
      lastRequestedAt: date?.toUtc(),
      lastRequestedVersion:
          (json.containsKey('lastRequestedVersion')
                  ? json['lastRequestedVersion']
                  : json['lastRequestVersion'])
              as String?,
    );
    if (json.containsKey('firstOpenDay') ||
        json.containsKey('lastOpenDay') ||
        json.containsKey('openDays')) {
      await writeState(state);
    }
    return state;
  }

  @override
  Future<void> writeState(ReviewState state) => _files.writeAtomic(
    _fileName,
    utf8.encode(
      jsonEncode({
        'count': state.count,
        'lastRequestedAt': state.lastRequestedAt?.toUtc().toIso8601String(),
        'lastRequestedVersion': state.lastRequestedVersion,
      }),
    ),
  );
}
