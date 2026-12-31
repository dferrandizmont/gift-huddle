import 'dart:convert';
import 'dart:typed_data';

import '../../family/data/family_scoped_storage.dart' show isFlatStorageName;
import '../../family/data/generation_storage.dart' show confirmedEraseFile;
import '../../family/data/storage.dart';

/// A confirmed erase that could not be finished. Until it is, no family may be
/// opened or created: the next sweep would take it too.
class ConfirmedEraseIncomplete implements Exception {
  const ConfirmedEraseIncomplete([this.cause]);

  final Object? cause;

  @override
  String toString() => 'ConfirmedEraseIncomplete: $cause';
}

/// What an erase leaves to be said: the phone may still be listed in its
/// groups or, with [web], a browser paired from it may keep access. [several]
/// words it for more than one group. No names, no keys, no identifiers.
typedef EraseNotice = ({bool web, bool several});

const pendingEraseNoticeFile = 'install.eraseNotice';

/// Physical sweep for a confirmed installation-wide reset. The on-disk marker
/// survives both a keychain wipe and an interruption during local cleanup.
class InstallationErase {
  InstallationErase({
    required this.secrets,
    required this.files,
    required this.wipeSecrets,
    required this.finishLocalReset,
  });

  final SecretStore secrets;
  final FileStore files;
  final Future<void> Function() wipeSecrets;
  final Future<void> Function() finishLocalReset;

  Future<void> _tail = Future<void>.value();

  /// A completed sweep can leave a warning on disk until it has been shown.
  Future<EraseNotice?> readNotice() => _serial(_readNotice);

  Future<EraseNotice?> _readNotice() async {
    final bytes = await files.read(pendingEraseNoticeFile);
    if (bytes == null) return null;
    try {
      final json = jsonDecode(utf8.decode(bytes));
      if (json is Map && json['web'] is bool && json['several'] is bool) {
        return (web: json['web'] as bool, several: json['several'] as bool);
      }
    } on FormatException {
      // The warning is independent of consent to erase.
    }
    return null;
  }

  Future<void> acknowledgeNotice(EraseNotice notice) => _serial(() async {
    if (await _readNotice() == notice && !await isPending) {
      await files.delete(pendingEraseNoticeFile);
    }
  });

  /// The current process needs the existing keys to leave its groups.
  bool get departing => _departing;
  bool _departing = false;

  /// Save consent before any departure can reach the server. Family loads
  /// during departures can still read their keys. A fresh process resumes the
  /// same marker before opening any family.
  ///
  /// The marker also notes what to say if the process ends before the sweep
  /// does: [ifCut] while the departure has no answer, then [after] of it.
  Future<T> leaveBeforeSweep<T>(
    Future<T> Function() leave, {
    EraseNotice? ifCut,
    EraseNotice? Function(T result)? after,
  }) async {
    if (_departing) throw const ConfirmedEraseIncomplete();
    _departing = true;
    try {
      final recorded = await _serial(() => _recordConsent(ifCut)) == null;
      final result = await leave();
      if (recorded && after != null) {
        await _serial(() => _noteDeparture(after(result)));
      }
      return result;
    } finally {
      _departing = false;
    }
  }

  /// Rewrites the consent with what is now known of the departure. It never
  /// stops the erase: at worst the marker stays as it was, a notice too many.
  Future<void> _noteDeparture(EraseNotice? notice) async {
    var gone = false;
    try {
      // A marker that is no longer there is not brought back: that would be a
      // new erase.
      gone = await files.read(confirmedEraseFile) == null;
    } on Object {
      // Unknown: it was there a moment ago.
    }
    if (gone) return;
    try {
      await files.writeAtomic(confirmedEraseFile, _consent(notice));
    } on Object {
      // The consent stays as it was.
    }
  }

  /// One sweep at a time: a family that reloads during a reset waits for it.
  Future<T> _serial<T>(Future<T> Function() task) {
    final result = _tail.then((_) => task());
    _tail = result.then((_) {}, onError: (_, _) {});
    return result;
  }

  /// Whether a confirmed erase is still unfinished.
  Future<bool> get isPending async =>
      await files.read(confirmedEraseFile) != null;

  /// Finishes an interrupted erase; false if there was none. Throws
  /// [ConfirmedEraseIncomplete] while any family data is left.
  Future<bool> resume() => _serial(() async {
    if (_departing) return false;
    final marker = await files.read(confirmedEraseFile);
    if (marker == null || _departing) return false;
    try {
      await _sweep(marker);
    } on Object catch (error, stack) {
      Error.throwWithStackTrace(ConfirmedEraseIncomplete(error), stack);
    }
    return true;
  });

  Future<void> confirm() => _serial(() async {
    if (_departing) throw const ConfirmedEraseIncomplete();
    final marker = await _recordConsent();
    if (await _sweep(marker) case (final error, final stack)) {
      Error.throwWithStackTrace(error, stack);
    }
  });

  Future<Uint8List?> _recordConsent([EraseNotice? notice]) async {
    final marker = await files.read(confirmedEraseFile);
    // Record consent before enumeration or keychain access can fail.
    if (marker == null) {
      await files.writeAtomic(confirmedEraseFile, _consent(notice));
    }
    return marker;
  }

  /// Throws, keeping the marker, while family data or its keys remain. What
  /// decides is what is left, not which step failed: once they are gone the
  /// marker goes too, and the first failure of the rest is returned.
  Future<(Object, StackTrace)?> _sweep(Uint8List? marker) async {
    final store = files;
    if (store is! ListableFileStore) {
      throw StateError('confirmed erase requires a physical file inventory');
    }
    Object? failure;
    StackTrace? stackTrace;
    Future<void> step(Future<void> Function() action) async {
      try {
        await action();
      } on Object catch (error, stack) {
        failure ??= error;
        stackTrace ??= stack;
      }
    }

    final inventory = _savedFiles(marker).toSet();
    await step(() async {
      inventory.addAll((await store.listNames()).where(_isFamilyFile));
      if (marker == null) {
        await files.writeAtomic(
          confirmedEraseFile,
          _encode({'v': 1, 'files': inventory.toList()..sort(), 'secrets': []}),
        );
      }
    });
    await step(wipeSecrets);
    for (final name in inventory) {
      await step(() => files.delete(name));
    }
    await step(finishLocalReset);
    var gone = false;
    await step(() async {
      if ((await store.listNames()).any(_isFamilyFile)) {
        throw StateError('confirmed erase left family files');
      }
      await requireEmptySecretStore(secrets);
      gone = true;
    });
    if (!gone) Error.throwWithStackTrace(failure!, stackTrace!);
    if (_noticeIn(marker) case final notice?) {
      final earlier = await _readNotice();
      await files.writeAtomic(
        pendingEraseNoticeFile,
        _encode({
          'web': notice.web || (earlier?.web ?? false),
          'several': notice.several || (earlier?.several ?? false),
        }),
      );
    }
    await files.delete(confirmedEraseFile);
    return failure == null ? null : (failure!, stackTrace!);
  }
}

bool _isFamilyFile(String name) =>
    isFlatStorageName(name) &&
    name != confirmedEraseFile &&
    const [
      'family.',
      'families.',
      'device.',
      'generation.',
      'recovery.read.',
    ].any(name.startsWith);

List<String> _savedFiles(Uint8List? marker) {
  if (marker == null) return [];
  try {
    final json = jsonDecode(utf8.decode(marker));
    if (json is Map && json['v'] == 1 && json['files'] is List) {
      final names = (json['files'] as List).cast<String>().toList();
      if (names.every(_isFamilyFile)) return names;
    }
  } on FormatException {
    // The marker still records consent. Enumerate the physical files.
  } on TypeError {
    // A damaged inventory can be reconstructed by enumeration.
  }
  return [];
}

Uint8List _consent(EraseNotice? notice) => _encode({
  'v': 3,
  if (notice != null) 'left': notice.web ? 'web' : 'server',
  if (notice != null && notice.several) 'several': true,
});

/// The notice noted in the marker. A marker that cannot be read has none: it
/// never gets in the way of the sweep.
EraseNotice? _noticeIn(Uint8List? marker) {
  if (marker == null) return null;
  try {
    final json = jsonDecode(utf8.decode(marker));
    if (json is! Map) return null;
    final left = json['left'];
    if (left != 'server' && left != 'web') return null;
    // In 1.1.0, a generic warning could mean only the open group was checked.
    return (
      web: left == 'web' || json['v'] == 2,
      several: json['several'] == true,
    );
  } on FormatException {
    return null;
  }
}

Uint8List _encode(Object json) =>
    Uint8List.fromList(utf8.encode(jsonEncode(json)));
