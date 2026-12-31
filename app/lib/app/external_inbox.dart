import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/services.dart' show MissingPluginException, Rect;
import 'package:share_plus/share_plus.dart';

import '../core/platform/document_exchange.dart';
import '../core/platform/link_source.dart';

/// How long something from outside waits for the unlock.
const kExternalEntryLife = Duration(minutes: 10);

/// How much waits at most. The oldest goes first.
const kExternalEntries = 4;
const kExternalBytes = 16 * 1024 * 1024;

class _Entry {
  _Entry.link(String this.link) : bytes = null;
  _Entry.file(Uint8List this.bytes) : link = null;

  final String? link;
  final Uint8List? bytes;
  final DateTime at = clock.now();

  int get size => bytes?.length ?? link!.length;
}

/// The links and files that open the app from outside (ADR 0012): the only
/// one that listens to the platform, once per phone.
///
/// Until the phone is unlocked with a family container open they only wait
/// here, in memory: nothing is decrypted, asked to the network, written or
/// shown. Then each one is delivered exactly once, in order. A new lock closes
/// the door again; what waits too long, or does not fit, is dropped.
class ExternalInbox {
  ExternalInbox({required this._links, required this._exchange});

  final LinkSource _links;
  final DocumentExchange _exchange;
  final fileRejections = ValueNotifier<int>(0);
  final List<_Entry> _waiting = [];
  StreamSubscription<String>? _subscription;
  _Reader? _reader;
  bool _open = false;
  bool _started = false;
  bool _delivering = false;

  /// The link that launched the app can come twice, through the initial call
  /// and through the stream, in either order. Only digests are kept, and only
  /// for a moment: a later tap on the same link has to work.
  final Map<String, DateTime> _launch = {};
  bool _initialPending = false;

  /// Starts to listen. Before the first frame, so that nothing is missed.
  void start() {
    if (_started) return;
    _started = true;
    // Recovery shares left behind when the previous process ended.
    unawaited(_exchange.clearRecoveryShares());
    if (_exchange case final IncomingFileFailureSource source) {
      source.onIncomingFileRejected = recordFileRejection;
    }
    unawaited(_exchange.startReceiving(_onFile));
    try {
      _subscription = _links.links.listen(_onLink, onError: (Object _) {});
    } on MissingPluginException {
      // No link plugin (tests, desktop).
    }
    final initial = _links.takeInitialLink();
    if (initial is Future<String?>) {
      _initialPending = true;
      unawaited(
        initial
            .then(_onInitial, onError: (Object _) {})
            .whenComplete(() => _initialPending = false),
      );
    } else {
      _onInitial(initial);
    }
  }

  void _onInitial(String? link) {
    if (link != null && !_repeated(link)) _add(_Entry.link(link));
  }

  void _onLink(String link) {
    if (_initialPending) {
      _launch[_digest(link)] = clock.now();
    } else if (_launch.remove(_digest(link)) case final at?
        when clock.now().difference(at).abs() < const Duration(seconds: 10)) {
      return;
    }
    _add(_Entry.link(link));
  }

  bool _repeated(String link) {
    final digest = _digest(link);
    if (_launch.remove(digest) != null) return true;
    _launch
      ..clear()
      ..[digest] = clock.now();
    return false;
  }

  String _digest(String link) =>
      base64Encode(const DartSha256().hashSync(utf8.encode(link)).bytes);

  Future<void> _onFile(Uint8List bytes) async => _add(_Entry.file(bytes));

  void recordFileRejection([int count = 1]) => fileRejections.value += count;

  /// Asked again right before each delivery: the lock closes at once, and
  /// [isOpen] is only told a moment later.
  bool Function() mayDeliver = () => true;

  /// Open while the phone is unlocked and the family can be seen.
  set isOpen(bool open) {
    _open = open;
    if (open) unawaited(_deliver());
  }

  void _add(_Entry entry) {
    if (entry.size > kExternalBytes) {
      if (entry.bytes != null) recordFileRejection();
      return;
    }
    _waiting.add(entry);
    _trim();
    unawaited(_deliver());
  }

  /// Copies that a family had received and will not ask about: they wait for
  /// the next one, ahead of what came after them.
  void giveBack(List<Uint8List> copies) {
    _waiting.insertAll(0, copies.map(_Entry.file));
    _trim();
  }

  void _trim() {
    while (_waiting.length > kExternalEntries ||
        _waiting.fold(0, (sum, e) => sum + e.size) > kExternalBytes) {
      if (_waiting.removeAt(0).bytes != null) recordFileRejection();
    }
  }

  Future<void> _deliver() async {
    if (_delivering) return;
    _delivering = true;
    try {
      while (_open && _waiting.isNotEmpty && mayDeliver()) {
        final reader = _reader;
        if (reader == null || !reader.ready) return;
        final entry = _waiting.removeAt(0);
        if (clock.now().difference(entry.at).abs() > kExternalEntryLife) {
          if (entry.bytes != null) recordFileRejection();
          continue;
        }
        if (entry.link case final link?) {
          reader.links.add(link);
        } else {
          // One file at a time: the next one waits for its import.
          try {
            await reader.receive?.call(entry.bytes!);
          } on Object {
            // Its importer already told whatever there was to tell.
          }
        }
      }
    } finally {
      _delivering = false;
    }
  }

  /// The services that the container of a family sees instead of the platform
  /// ones. It receives nothing until [giveTo].
  FamilyInbox forFamily() {
    final reader = _Reader(this);
    return FamilyInbox._(reader, _FamilyLinks(reader), _FamilyExchange(reader));
  }

  /// From now on what arrives is for this family, and for no other.
  void giveTo(FamilyInbox family) {
    _reader = family._reader;
    unawaited(_deliver());
  }

  /// The family is closed: what arrives from now on waits for the next one.
  void release(FamilyInbox family) {
    if (identical(_reader, family._reader)) _reader = null;
  }

  void dispose() {
    _waiting.clear();
    _reader = null;
    unawaited(_subscription?.cancel());
    _exchange.stopReceiving();
    if (_exchange case final IncomingFileFailureSource source) {
      source.onIncomingFileRejected = null;
    }
    fileRejections.dispose();
  }
}

/// What a family sees of the inbox.
class FamilyInbox {
  FamilyInbox._(this._reader, this.links, this.exchange);

  final _Reader _reader;
  final LinkSource links;
  final DocumentExchange exchange;
}

class _Reader {
  _Reader(this.inbox) {
    links = StreamController<String>.broadcast(
      // At once, so that a file does not overtake the link before it.
      sync: true,
      onListen: () => unawaited(inbox._deliver()),
    );
  }

  final ExternalInbox inbox;
  late final StreamController<String> links;
  Future<void> Function(Uint8List)? receive;

  /// Both receivers are listening: a link goes to the two of them, and each
  /// one takes only what is its own.
  bool get ready => links.hasListener && receive != null;
}

class _FamilyLinks implements LinkSource {
  _FamilyLinks(this._reader);
  final _Reader _reader;

  /// The one that launched the app arrives through [links] like the others.
  @override
  FutureOr<String?> takeInitialLink() => null;

  @override
  Stream<String> get links => _reader.links.stream;
}

/// Everything that a family asks for goes to the platform; only what comes in
/// passes through the inbox.
class _FamilyExchange implements DocumentExchange {
  _FamilyExchange(this._reader);
  final _Reader _reader;
  DocumentExchange get _exchange => _reader.inbox._exchange;

  @override
  Future<void> startReceiving(Future<void> Function(Uint8List) receive) async {
    _reader.receive = receive;
    unawaited(_reader.inbox._deliver());
  }

  @override
  void stopReceiving() => _reader.receive = null;

  @override
  Future<XFile> exportBytes(Uint8List bytes, String name) =>
      _exchange.exportBytes(bytes, name);
  @override
  Future<ShareResult> shareBytes(
    Uint8List bytes,
    String name, {
    required String text,
    Rect? origin,
  }) => _exchange.shareBytes(bytes, name, text: text, origin: origin);
  @override
  Future<Uint8List?> pickBytes() => _exchange.pickBytes();
  @override
  Future<void> clearExports() => _exchange.clearExports();
  @override
  Future<Uint8List?> saveWithPicker(
    Uint8List bytes,
    String name, {
    required int maxReadBytes,
  }) => _exchange.saveWithPicker(bytes, name, maxReadBytes: maxReadBytes);
  @override
  Future<Uint8List?> openWithPicker({required int maxBytes}) =>
      _exchange.openWithPicker(maxBytes: maxBytes);
  @override
  Future<String> normalizeNfc(String text) => _exchange.normalizeNfc(text);
  @override
  Future<ShareResult> shareRecoveryFile(
    Uint8List bytes,
    String name, {
    required String text,
    Rect? origin,
  }) => _exchange.shareRecoveryFile(bytes, name, text: text, origin: origin);
  @override
  Future<void> clearRecoveryShares() => _exchange.clearRecoveryShares();
}
