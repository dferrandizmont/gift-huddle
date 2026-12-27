import 'package:regalos/features/family/data/storage.dart';
import 'package:regalos/features/family/data/family_store.dart';

import 'memory_stores.dart';

const kAlways = 1 << 30;

/// A key store that can answer «nothing» for a record that it holds, as some
/// phones do for a while.
class UnreadSecretStore extends MemorySecretStore
    implements ListableSecretStore {
  /// How many more times each key reads as missing.
  final unread = <String, int>{};

  /// Every key reads as missing.
  bool silent = false;
  bool failsToList = false;

  /// Every read throws an error that Riverpod does not retry on its own.
  bool breaks = false;
  int lists = 0;

  @override
  Future<String?> read(String key) async {
    if (breaks) throw const FamilyStoreException('keychain');
    if (silent) return null;
    final left = unread[key] ?? 0;
    if (left == 0) return super.read(key);
    unread[key] = left - 1;
    return null;
  }

  @override
  Future<List<String>> listKeys() async {
    lists++;
    if (failsToList) throw StateError('keychain');
    return values.keys.toList();
  }
}
