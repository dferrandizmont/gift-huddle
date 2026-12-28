// What the pairings of this phone ask the server, all together. Pure Dart.
//
// The Worker counts the invitation routes by address as well as by invitation,
// and answers a 429 that does not say which of the two it was. So a pause is of
// the whole phone: it is respected by the next pairing, in whichever group, and
// after the app is closed. Changing group or starting again buys nothing.
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:cryptography/dart.dart' show DartSha256;

import 'invite_poll_pacer.dart' show kInvitePollMaxWait, kInvitePollWindow;

/// Requests of every pairing of this phone in any 60 s: half of the 120 that
/// the Worker admits by address, that other phones of the house share. The
/// phone that invites (30) and the one that joins (25) fit at the same time.
const int kInviteSharedBudget = 60;

/// Where [InvitePaces] is kept.
abstract interface class InvitePaceStore {
  String? read();
  void write(String? value);
}

class InvitePaces {
  /// Without a [store] it lasts as long as the process.
  InvitePaces([this._store]) {
    try {
      final saved = _store?.read();
      if (saved == null) return;
      final json = jsonDecode(saved) as Map;
      final now = clock.now().millisecondsSinceEpoch;
      final until = json['until'];
      // A clock that was moved cannot stop anybody for longer than a 429 does.
      if (until is int &&
          until > now &&
          until - now <= kInvitePollMaxWait.inMilliseconds) {
        _until = until;
      }
      for (final raw in json['sent'] as List? ?? const []) {
        final [String invite, int at] = raw as List;
        if (at <= now && now - at < kInvitePollWindow.inMilliseconds) {
          _sent.add((invite: invite, at: at, lasting: true));
        }
      }
    } on Object {
      // Nothing that can be read: as if it had just been installed.
      _sent.clear();
    }
  }

  final InvitePaceStore? _store;
  final List<({String invite, int at, bool lasting})> _sent = [];
  int? _until;

  /// The identifier of an invitation is not written anywhere in the clear.
  static String _digest(String invite) => base64UrlEncode(
    const DartSha256().hashSync(utf8.encode(invite)).bytes.sublist(0, 9),
  );

  /// Notes a request for [invite]. With [lasting] it is also remembered after
  /// the app is closed: for a pairing that goes on then.
  void sent(String invite, {bool lasting = false}) {
    final now = clock.now().millisecondsSinceEpoch;
    _sent
      ..removeWhere(
        (s) => now - s.at >= kInvitePollWindow.inMilliseconds || s.at > now,
      )
      ..add((invite: _digest(invite), at: now, lasting: lasting));
    if (lasting) _save();
  }

  /// How long ago each request for [invite] was, the oldest first.
  List<Duration> ages(String invite, Duration window) {
    if (_sent.isEmpty) return const [];
    final digest = _digest(invite);
    return _within(window, (s) => s.invite == digest);
  }

  List<Duration> _within(
    Duration window,
    bool Function(({String invite, int at, bool lasting}) s) where,
  ) {
    final now = clock.now().millisecondsSinceEpoch;
    return [
      for (final s in _sent)
        if (where(s) && s.at <= now && now - s.at < window.inMilliseconds)
          Duration(milliseconds: now - s.at),
    ];
  }

  /// Nobody asks anything for [wait]. A shorter pause does not cut a longer.
  void pause(Duration wait) {
    final until =
        clock.now().millisecondsSinceEpoch +
        (wait > kInvitePollMaxWait ? kInvitePollMaxWait : wait).inMilliseconds;
    if (until <= (_until ?? 0) && paused > Duration.zero) return;
    _until = until;
    _save();
  }

  /// What is left of the pause.
  Duration get paused {
    final until = _until;
    if (until == null) return Duration.zero;
    final left = until - clock.now().millisecondsSinceEpoch;
    if (left <= 0 || left > kInvitePollMaxWait.inMilliseconds) {
      _until = null;
      return Duration.zero;
    }
    return Duration(milliseconds: left);
  }

  /// How long until [requests] more fit in [kInviteSharedBudget].
  Duration roomFor(int requests, Duration window) {
    final ages = _within(window, (_) => true);
    final room = kInviteSharedBudget - requests;
    if (ages.length <= room) return Duration.zero;
    return window -
        ages[ages.length - room - 1] +
        const Duration(milliseconds: 1);
  }

  void _save() {
    final store = _store;
    if (store == null) return;
    final until = _until;
    final lasting = [
      for (final s in _sent)
        if (s.lasting) [s.invite, s.at],
    ];
    store.write(
      until == null && lasting.isEmpty
          ? null
          : jsonEncode({
              'until': ?until,
              if (lasting.isNotEmpty) 'sent': lasting,
            }),
    );
  }
}
