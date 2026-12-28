import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/prefs/shared_preferences_provider.dart';
import 'invite_paces.dart';

/// One per phone, shared by its groups.
final invitePacesProvider = Provider<InvitePaces>(
  (ref) => InvitePaces(_PrefsPaceStore(ref.watch(sharedPreferencesProvider))),
);

class _PrefsPaceStore implements InvitePaceStore {
  _PrefsPaceStore(this._prefs);

  static const _key = 'invites.pace';
  final SharedPreferences _prefs;

  @override
  String? read() => _prefs.get(_key) as String?;

  @override
  void write(String? value) => unawaited(
    value == null ? _prefs.remove(_key) : _prefs.setString(_key, value),
  );
}
