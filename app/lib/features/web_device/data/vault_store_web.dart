import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'vault_store.dart';
import 'vault_transaction.dart';

Future<VaultStore> openVaultStore(String name, {int? version}) async {
  final factory = web.window.indexedDB;
  final request = version == null
      ? factory.open(name)
      : factory.open(name, version);
  final ready = Completer<VaultStore>();
  request.onupgradeneeded = ((web.Event _) {
    final db = request.result as web.IDBDatabase;
    if (!db.objectStoreNames.contains('vault')) {
      db.createObjectStore('vault');
    }
  }).toJS;
  request.onsuccess = ((web.Event _) {
    final db = request.result as web.IDBDatabase;
    final store = _IndexedVaultStore(db);
    db.onversionchange = ((web.Event _) {
      store._markClosed();
      store.onVersionChange?.call();
      db.close();
    }).toJS;
    if (ready.isCompleted) {
      store.close();
      return;
    }
    ready.complete(store);
  }).toJS;
  void failError() {
    if (ready.isCompleted) return;
    final errorName = request.error?.name;
    if (errorName == 'VersionError') {
      ready.completeError(const VaultStoreVersionException());
    } else {
      ready.completeError(StateError('IndexedDB unavailable'));
    }
  }

  void failBlocked() {
    if (!ready.isCompleted) {
      ready.completeError(StateError('IndexedDB blocked'));
    }
  }

  request.onerror = ((web.Event _) => failError()).toJS;
  request.onblocked = ((web.Event _) => failBlocked()).toJS;
  return ready.future;
}

Future<bool> requestVaultPersistence() async =>
    (await web.window.navigator.storage.persist().toDart).toDart;

class _IndexedVaultStore extends VaultStore {
  _IndexedVaultStore(this.db);
  final web.IDBDatabase db;
  bool _closed = false;

  @override
  int get schemaVersion => db.version;

  @override
  bool get isClosed => _closed;

  void _markClosed() {
    _closed = true;
  }

  @override
  void close() {
    _closed = true;
    db.close();
  }

  Future<VaultState> _run(VaultState Function(VaultState)? update) {
    if (_closed) {
      return Future<VaultState>.error(const VaultStoreClosedException());
    }
    final tx = db.transaction(
      'vault'.toJS,
      update == null ? 'readonly' : 'readwrite',
    );
    return runVaultTransaction(_BrowserTransaction(tx), update);
  }

  @override
  Future<VaultState> read() => _run(null);
  @override
  Future<void> transaction(VaultState Function(VaultState) update) async {
    await _run(update);
  }
}

class _BrowserTransaction implements VaultStorageTransaction {
  _BrowserTransaction(this.tx);
  final web.IDBTransaction tx;

  @override
  set onComplete(void Function() callback) {
    tx.oncomplete = ((web.Event _) => callback()).toJS;
  }

  @override
  set onFailure(void Function() callback) {
    tx.onabort = ((web.Event _) => callback()).toJS;
    tx.onerror = ((web.Event _) => callback()).toJS;
  }

  @override
  void read(void Function(String?) loaded) {
    final request = tx.objectStore('vault').get('state'.toJS);
    request.onsuccess = ((web.Event _) {
      final raw = request.result;
      loaded(
        raw == null || raw.isUndefinedOrNull
            ? null
            : raw.isA<JSString>()
            ? (raw as JSString).toDart
            : '',
      );
    }).toJS;
  }

  @override
  void put(String value) =>
      tx.objectStore('vault').put(value.toJS, 'state'.toJS);

  @override
  void abort() => tx.abort();
}
