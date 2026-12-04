import 'dart:convert';

import 'vault_store_stub.dart'
    if (dart.library.js_interop) 'vault_store_web.dart'
    as platform;

typedef VaultJson = Map<String, Object?>;

/// Legacy IndexedDB schema version (1.0.5–1.0.10).
const int kLegacyVaultDbVersion = 1;

/// Current IndexedDB schema version after the RG 4 vault migration (ADR 0011).
const int kCurrentVaultDbVersion = 2;

/// The stored state could be read, but its serialized structure is invalid.
class VaultStoreFormatException extends FormatException {
  const VaultStoreFormatException() : super('Invalid vault state');
}

/// Opening the store at an older IndexedDB version than what is already stored
/// (for instance, an old tab trying to reopen v1 after a new tab upgraded to v2).
class VaultStoreVersionException implements Exception {
  const VaultStoreVersionException([
    this.message = 'Vault store version is newer than requested',
  ]);
  final String message;
  @override
  String toString() => 'VaultStoreVersionException($message)';
}

/// Reading or writing through a handle closed by the tab or by `versionchange`.
class VaultStoreClosedException implements Exception {
  const VaultStoreClosedException([this.message = 'Vault store closed']);
  final String message;
  @override
  String toString() => 'VaultStoreClosedException($message)';
}

VaultJson cloneVaultJson(VaultJson value) =>
    Map<String, Object?>.from(jsonDecode(jsonEncode(value)) as Map);

/// One complete encrypted generation: header, vault, queue and marks.
/// Only the header and opaque entry ids are cleartext.
class VaultSet {
  VaultSet({
    required this.header,
    required this.box,
    Map<String, VaultJson> entries = const {},
    this.marks,
  }) : entries = Map.of(entries);
  final VaultJson header, box;
  final Map<String, VaultJson> entries;
  final VaultJson? marks;
  VaultJson toJson() => {
    'header': header,
    'box': box,
    'entries': entries,
    'marks': marks,
  };
  factory VaultSet.fromJson(Map j) => VaultSet(
    header: Map<String, Object?>.from(j['header'] as Map),
    box: Map<String, Object?>.from(j['box'] as Map),
    entries: {
      for (final e in (j['entries'] as Map).entries)
        e.key as String: Map<String, Object?>.from(e.value as Map),
    },
    marks: j['marks'] == null
        ? null
        : Map<String, Object?>.from(j['marks'] as Map),
  );
  VaultSet copy({Map<String, VaultJson>? entries, VaultJson? marks}) =>
      VaultSet(
        header: header,
        box: box,
        entries: entries ?? this.entries,
        marks: marks ?? this.marks,
      );
}

class VaultState {
  VaultState({this.current, this.pending});
  final VaultSet? current, pending;
  VaultJson toJson() => {
    'current': current?.toJson(),
    'pending': pending?.toJson(),
  };
  factory VaultState.fromJson(Map j) => VaultState(
    current: j['current'] == null
        ? null
        : VaultSet.fromJson(j['current'] as Map),
    pending: j['pending'] == null
        ? null
        : VaultSet.fromJson(j['pending'] as Map),
  );
}

/// The synchronous update runs inside one transaction; completion means durable
/// transaction completion, never just the success of an individual IDB request.
abstract class VaultStore {
  /// IndexedDB schema version of this handle (1 for legacy, 2 after upgrade).
  int get schemaVersion => kLegacyVaultDbVersion;

  /// Whether this handle has been closed (explicitly or by `versionchange`).
  bool get isClosed => false;

  /// Optional callback fired when another handle requests a higher schema
  /// version (`IDBDatabase.onversionchange`).
  void Function()? onVersionChange;

  void close() {}
  Future<VaultState> read();
  Future<void> transaction(VaultState Function(VaultState state) update);
  Future<void> writePending(VaultSet set) =>
      transaction((s) => VaultState(current: s.current, pending: set));
  Future<void> promotePending() => transaction((s) {
    if (s.pending == null) throw StateError('No pending vault');
    return VaultState(current: s.pending);
  });
  Future<void> deletePending() =>
      transaction((s) => VaultState(current: s.current));
  Future<void> clear() => transaction((_) => VaultState());
}

class MemoryVaultStore extends VaultStore {
  MemoryVaultStore({this._schemaVersion = kLegacyVaultDbVersion});

  int _schemaVersion;
  bool _closed = false;
  VaultState _state = VaultState();
  Future<void> _tail = Future.value();

  /// Fault injection: called before the atomic replacement, never afterwards.
  void Function()? beforeWrite;

  @override
  int get schemaVersion => _schemaVersion;

  @override
  bool get isClosed => _closed;

  @override
  void close() {
    _closed = true;
  }

  /// Simulates an IndexedDB version upgrade on a standalone memory store.
  void upgradeSchemaVersion(int version) {
    if (version < _schemaVersion) {
      throw const VaultStoreVersionException();
    }
    _schemaVersion = version;
  }

  @override
  Future<VaultState> read() async {
    await _tail;
    if (_closed) throw const VaultStoreClosedException();
    return VaultState.fromJson(cloneVaultJson(_state.toJson()));
  }

  @override
  Future<void> transaction(VaultState Function(VaultState) update) {
    final result = _tail.then((_) {
      if (_closed) throw const VaultStoreClosedException();
      final next = update(VaultState.fromJson(cloneVaultJson(_state.toJson())));
      beforeWrite?.call();
      if (_closed) throw const VaultStoreClosedException();
      _state = VaultState.fromJson(cloneVaultJson(next.toJson()));
    });
    _tail = result.then((_) {}, onError: (Object _) {});
    return result;
  }
}

/// Multi-handle in-memory IndexedDB simulator for two-tab upgrade tests.
///
/// Opening with `version == null` opens the current version without firing
/// `versionchange` on existing handles. Opening with a higher version triggers
/// `versionchange` (closing existing handles immediately, matching 1.0.10's
/// `db.onversionchange = () => db.close()`). Opening with a lower version
/// throws [VaultStoreVersionException].
class MemoryVaultDatabase {
  MemoryVaultDatabase({int initialVersion = kLegacyVaultDbVersion})
    : _version = initialVersion;

  int _version;
  VaultState _state = VaultState();
  Future<void> _tail = Future.value();
  final List<_MemoryVaultHandle> _handles = [];

  /// Fault injection applied to every handle opened against this database.
  void Function()? beforeWrite;

  /// Current IndexedDB version of the database.
  int get version => _version;

  /// Number of times `versionchange` was delivered to an open handle.
  int versionChangeEvents = 0;

  /// Number of currently open handles.
  int get openHandleCount => _handles.where((h) => !h.isClosed).length;

  Future<VaultStore> open({int? version}) async {
    await _tail;
    if (version != null && version < _version) {
      throw const VaultStoreVersionException();
    }
    if (version != null && version > _version) {
      for (final handle in _handles.toList()) {
        if (!handle.isClosed) {
          versionChangeEvents++;
          handle._receiveVersionChange();
        }
      }
      _version = version;
    }
    final handle = _MemoryVaultHandle(this, _version);
    _handles.add(handle);
    return handle;
  }
}

class _MemoryVaultHandle extends VaultStore {
  _MemoryVaultHandle(this._db, this._version);

  final MemoryVaultDatabase _db;
  final int _version;
  bool _closed = false;

  @override
  int get schemaVersion => _version;

  @override
  bool get isClosed => _closed;

  void _receiveVersionChange() {
    _closed = true;
    onVersionChange?.call();
  }

  @override
  void close() {
    _closed = true;
    _db._handles.remove(this);
  }

  @override
  Future<VaultState> read() async {
    await _db._tail;
    if (_closed) throw const VaultStoreClosedException();
    return VaultState.fromJson(cloneVaultJson(_db._state.toJson()));
  }

  @override
  Future<void> transaction(VaultState Function(VaultState) update) {
    final result = _db._tail.then((_) {
      if (_closed) throw const VaultStoreClosedException();
      final next = update(
        VaultState.fromJson(cloneVaultJson(_db._state.toJson())),
      );
      _db.beforeWrite?.call();
      if (_closed) throw const VaultStoreClosedException();
      _db._state = VaultState.fromJson(cloneVaultJson(next.toJson()));
    });
    _db._tail = result.then((_) {}, onError: (Object _) {});
    return result;
  }
}

/// Opens the browser vault store. Passing `version == null` opens the current
/// IndexedDB version without firing `versionchange` on an open older tab
/// (ADR 0011). Upgrading to [kCurrentVaultDbVersion] must only happen after
/// acquiring the exclusive Web Lock.
Future<VaultStore> openVaultStore({
  String name = 'gift-huddle-vault',
  int? version,
}) => platform.openVaultStore(name, version: version);
Future<bool> requestVaultPersistence() => platform.requestVaultPersistence();
