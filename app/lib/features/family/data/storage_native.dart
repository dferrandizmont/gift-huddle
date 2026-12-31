import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import '../../../core/platform/task_runner_native.dart' show isTaskWorker;
import 'family_scoped_storage.dart' show isFlatStorageName;
import 'storage.dart';

/// Opciones del almacén seguro.
///
/// - iOS: el Keychain solo se abre tras el primer desbloqueo y **no sale del
///   móvil** (`first_unlock_this_device`): ni copias de seguridad ni
///   migración a otro iPhone, así que la clave no viaja con ellas.
/// - Android: `resetOnError: false`. Con `true` (el valor por defecto) un
///   fallo pasajero del Keystore borraba en silencio la clave de la familia;
///   así el error sale y se puede reintentar.
const FlutterSecureStorage kSecureStorage = FlutterSecureStorage(
  iOptions: IOSOptions(
    accessibility: KeychainAccessibility.first_unlock_this_device,
  ),
  aOptions: AndroidOptions(resetOnError: false),
);

/// [SecretStore] sobre `flutter_secure_storage`.
class FlutterSecretStore
    implements ErasableSecretStore, CachedSecretStore, VerifiableSecretStore {
  /// Crea el almacén con [storage] (por defecto, [kSecureStorage]).
  FlutterSecretStore([FlutterSecureStorage? storage])
    : _storage = storage ?? kSecureStorage;

  final FlutterSecureStorage _storage;

  // The app isolate owns the secure store. The task worker receives data to
  // process and never writes to the keychain. Use full physical keys so each
  // generation has independent entries, even during activation or recovery.
  static const _cacheLimit = 64;
  static final _reads = <String, String?>{};
  static Future<void>? _pending;

  // All handles, including the full wipe, share the queue. An in-flight read
  // cannot refill the cache after a mutation, and a later read waits for it.
  static Future<T> _serial<T>(Future<T> Function() task) {
    final previous = _pending;
    final result = previous == null
        ? Future<T>.microtask(task)
        : previous.then((_) => task());
    late final Future<void> tail;
    void release() {
      if (identical(_pending, tail)) _pending = null;
    }

    tail = result.then<void>(
      (_) => release(),
      onError: (Object _) => release(),
    );
    _pending = tail;
    return result;
  }

  Future<List<String>> listPhysicalKeys() => _serial(() async {
    final all = await _storage.readAll();
    // It was remembered as absent and it is there: next time it is read again.
    _reads.removeWhere((key, value) => value == null && all.containsKey(key));
    return all.keys.where(isFlatStorageName).toList();
  });

  @override
  Future<bool> isPhysicallyEmpty() =>
      _serial(() async => (await _storage.readAll()).isEmpty);

  @override
  Future<void> eraseAllSecrets() => _serial(() async {
    _reads.clear();
    try {
      await _storage.deleteAll();
    } on Object {
      // Some entries may still be reachable through the individual operation.
    }
    final remaining = await _storage.readAll();
    if (remaining.isEmpty) return;
    for (final key in remaining.keys) {
      try {
        await _storage.delete(key: key);
      } on Object {
        // Continue clearing the remaining keys before verifying the result.
      }
    }
    if ((await _storage.readAll()).isNotEmpty) {
      throw StateError('secure storage could not be verified empty');
    }
  });

  @override
  Future<void> forgetReads() => _serial(() async => _reads.clear());

  @override
  Future<String?> read(String key) => _serial(() async {
    // Never in the task worker: its static cache would not see the app
    // isolate's writes.
    final cache =
        !isTaskWorker &&
        identical(_storage, kSecureStorage) &&
        (key.startsWith('family.') ||
            key.startsWith('device.') ||
            key.startsWith('generation.') ||
            key.startsWith('recovery.read.') ||
            key.startsWith('families.'));
    if (cache && _reads.containsKey(key)) return _reads[key];
    final value = await _storage.read(key: key);
    if (cache) {
      if (_reads.length == _cacheLimit) _reads.remove(_reads.keys.first);
      _reads[key] = value;
    }
    return value;
  });

  @override
  Future<void> write(String key, String value) => _serial(() {
    _reads.remove(key);
    return _storage.write(key: key, value: value);
  });

  @override
  Future<void> delete(String key) => _serial(() {
    _reads.remove(key);
    return _storage.delete(key: key);
  });
}

/// Canal nativo (el mismo que recibe los ficheros `.regalos`). En iOS tiene
/// `excludeFromBackup`; en Android no hace falta (`allowBackup=false`).
const MethodChannel _nativeChannel = MethodChannel(
  'com.dferrandizmont.regalos/incoming',
);

/// Marca un fichero como excluido de las copias de seguridad de iOS
/// (`NSURLIsExcludedFromBackupKey`). En otras plataformas no hace nada.
Future<void> excludeFromBackup(String path) async {
  if (!Platform.isIOS) {
    return;
  }
  await _nativeChannel.invokeMethod<void>('excludeFromBackup', path);
}

/// [FileStore] en un directorio: escribe en un temporal y después renombra.
///
/// En iOS excluye de las copias de seguridad tanto el temporal como el
/// fichero final, tras cada escritura.
class DirectoryFileStore implements ListableFileStore, FileRevisionStore {
  /// Crea el almacén en el directorio que devuelva [directory].
  ///
  /// [excludeFromBackupHook] sustituye al aviso nativo (para pruebas).
  DirectoryFileStore(
    this.directory, {
    this._excludeDirectory = false,
    Future<void> Function(String path) excludeFromBackupHook =
        excludeFromBackup,
  }) : _exclude = excludeFromBackupHook;

  /// Directorio de soporte de la app.
  factory DirectoryFileStore.appSupport() => DirectoryFileStore(
    getApplicationSupportDirectory,
    excludeDirectory: Platform.isIOS,
  );

  /// Quién da el directorio.
  final Future<Directory> Function() directory;

  final bool _excludeDirectory;
  final Future<void> Function(String path) _exclude;
  final Set<String> _excludedDirectories = {};
  final Set<String> _pendingExclusions = {};
  @override
  Future<List<String>> listNames() async {
    final dir = await directory();
    if (!await dir.exists()) return [];
    return [
      await for (final entry in dir.list(followLinks: false))
        if (entry is File) entry.uri.pathSegments.last,
    ];
  }

  // El anfitrión y la sincronización de fondo comparten este almacén. Dos
  // escrituras del mismo nombre no pueden compartir el temporal: una puede
  // renombrarlo mientras la otra aún lo escribe. También las lecturas y los
  // borrados esperan, para no abrir/borrar el destino durante el rename.
  final Map<String, Future<void>> _pending = {};

  Future<T> _serial<T>(String name, Future<T> Function() task) {
    // Windows resolves differently cased basenames to the same file.
    if (Platform.isWindows) name = name.toLowerCase();
    final result = (_pending[name] ?? Future<void>.value()).then((_) => task());
    final tail = result.then<void>((_) {}, onError: (Object _) {});
    _pending[name] = tail;
    unawaited(
      tail.then((_) {
        if (identical(_pending[name], tail)) _pending.remove(name);
      }),
    );
    return result;
  }

  Future<File> _file(String name, {bool temp = false}) async {
    final dir = await directory();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return File(
      '${dir.path}${Platform.pathSeparator}$name${temp ? '.tmp' : ''}',
    );
  }

  Future<bool> _hasCaseAlias(File file) async {
    if (!Platform.isWindows || !await file.exists()) return false;
    final name = file.uri.pathSegments.last;
    return !await file.parent
        .list(followLinks: false)
        .any((entry) => entry.uri.pathSegments.last == name);
  }

  @override
  Future<Uint8List?> read(String name) => _serial(name, () async {
    final file = await _file(name);
    if (!await file.exists() || await _hasCaseAlias(file)) {
      return null;
    }
    await _excludeCommitted(file.path);
    return file.readAsBytes();
  });

  @override
  Future<Object?> readRevision(String name, {required int headerLength}) =>
      _serial(name, () async {
        final file = await _file(name);
        if (await _hasCaseAlias(file)) return null;
        final stat = await file.stat();
        if (stat.type == FileSystemEntityType.notFound) return null;
        await _excludeCommitted(file.path);
        final RandomAccessFile handle;
        try {
          handle = await file.open();
        } on FileSystemException {
          if (!await file.exists()) return null;
          rethrow;
        }
        try {
          return (
            stat.size,
            stat.modified,
            stat.changed,
            base64Encode(await handle.read(headerLength)),
          );
        } finally {
          await handle.close();
        }
      });

  Future<void> _retryExclusion(String path) async {
    if (_pendingExclusions.contains(path)) {
      await _exclude(path);
      _pendingExclusions.remove(path);
    }
  }

  Future<void> _excludeCommitted(String path) async {
    try {
      await _retryExclusion(path);
    } on Object {
      // The rename already committed the bytes. Keep the exclusion queued
      // without turning a successful replacement into a failed save.
    }
  }

  @override
  Future<void> writeAtomic(String name, Uint8List bytes) =>
      _serial(name, () async {
        final target = await _file(name);
        final temp = await _file(name, temp: true);
        if (await _hasCaseAlias(target) || await _hasCaseAlias(temp)) {
          throw FileSystemException(
            'storage name differs only in case',
            target.path,
          );
        }
        await _excludeCommitted(target.path);
        final parent = target.parent.path;
        if (_excludeDirectory && !_excludedDirectories.contains(parent)) {
          // Also cover an interruption between rename and the final marking.
          try {
            await _exclude(parent);
            _excludedDirectories.add(parent);
          } on Object {
            // Retry on a subsequent write. Each temporary file must still
            // be excluded before it can replace the destination.
          }
        }
        await temp.writeAsBytes(bytes, flush: true);
        await _exclude(temp.path);
        await temp.rename(target.path);
        _pendingExclusions.add(target.path);
        await _excludeCommitted(target.path);
      });

  @override
  Future<void> delete(String name) => _serial(name, () async {
    for (final file in [await _file(name), await _file(name, temp: true)]) {
      if (await file.exists() && !await _hasCaseAlias(file)) {
        await file.delete();
      }
      _pendingExclusions.remove(file.path);
    }
  });
}

SecretStore createSecretStore() => FlutterSecretStore();
FileStore createFileStore() => DirectoryFileStore.appSupport();
