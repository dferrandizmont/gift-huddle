import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'shared_preferences_provider.dart';

/// The preferences that belong to one family (ADR 0012), over the shared ones.
///
/// Every other family adds its root to the names, `families.<id>.`; the
/// inherited one keeps the names it always had. [closed] refuses the writes of
/// whoever kept this object after its family was closed.
class FamilyPreferences {
  /// Creates the view over [_prefs]. [prefix] is the root of the family.
  const FamilyPreferences(this._prefs, {this.prefix = '', this._closed});

  /// Preferences of the family without variable part. Anything else in the
  /// preferences belongs to the installation or to another family.
  static const names = {
    'sync.offLists',
    'sync.peerWait',
    'sync.sharedQr',
    'sync.activeInvite',
    'sync.inviteCopy',
    'sync.v2InviteCopy',
    'sync.unsent',
    'reparto.view',
    'ownGiftsHiddenNoticeSeen',
    'ownGiftsWasHidden',
  };

  /// Followed by the list id.
  static const rateLimitPrefix = 'sync.rateLimit.';

  final SharedPreferences _prefs;
  final bool Function()? _closed;

  /// Empty for the inherited family.
  final String prefix;

  String? getString(String key) => _prefs.getString('$prefix$key');
  bool? getBool(String key) => _prefs.getBool('$prefix$key');
  List<String>? getStringList(String key) =>
      _prefs.getStringList('$prefix$key');

  Future<bool> setString(String key, String value) =>
      _write(() => _prefs.setString('$prefix$key', value));
  Future<bool> setBool(String key, bool value) =>
      _write(() => _prefs.setBool('$prefix$key', value));
  Future<bool> setStringList(String key, List<String> value) =>
      _write(() => _prefs.setStringList('$prefix$key', value));
  Future<bool> remove(String key) => _write(() => _prefs.remove('$prefix$key'));

  Future<bool> _write(Future<bool> Function() write) async =>
      _closed?.call() == true ? false : await write();

  /// Removes everything of this family, and only that. Throws if a name is
  /// left: the caller keeps its intent and repeats.
  Future<void> clear() async {
    for (final key in _prefs.getKeys().toList()) {
      if (!key.startsWith(prefix)) continue;
      final name = key.substring(prefix.length);
      final mine =
          prefix.isNotEmpty ||
          names.contains(name) ||
          name.startsWith(rateLimitPrefix);
      if (mine && !await _prefs.remove(key)) {
        throw StateError('could not remove the preferences of the family');
      }
    }
  }
}

/// The preferences of the family of this container.
final familyPreferencesProvider = Provider<FamilyPreferences>(
  (ref) => FamilyPreferences(ref.watch(sharedPreferencesProvider)),
  retry: (_, _) => null,
);
