import 'dart:typed_data';

import 'storage.dart';

final _flatName = RegExp(r'^[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)*$');

bool isFlatStorageName(String name) =>
    name.length <= 255 && _flatName.stringMatch(name) == name;

String checkedStorageName(String name) {
  if (!isFlatStorageName(name)) {
    throw const FormatException('invalid storage name');
  }
  return name;
}

String _familyPrefix(String id) {
  if (id.length != 22 || !isFlatStorageName(id) || id.contains('.')) {
    throw const FormatException('invalid local family id');
  }
  return 'families.$id.';
}

String _physicalName(String prefix, String name) {
  checkedStorageName(name);
  if (name == 'families' || name.startsWith('families.')) {
    throw const FormatException('expected a relative family name');
  }
  return checkedStorageName('$prefix$name');
}

Iterable<String> _relativeNames(String prefix, Iterable<String> names) sync* {
  for (final name in names) {
    if (!name.startsWith(prefix) || !isFlatStorageName(name)) continue;
    final relative = name.substring(prefix.length);
    if (isFlatStorageName(relative) &&
        relative != 'families' &&
        !relative.startsWith('families.')) {
      yield relative;
    }
  }
}

class FamilyScopedSecretStore implements ListableSecretStore {
  FamilyScopedSecretStore(this._store, String localFamilyId)
    : _prefix = _familyPrefix(localFamilyId);

  final ListableSecretStore _store;
  final String _prefix;

  @override
  Future<String?> read(String key) async =>
      _store.read(_physicalName(_prefix, key));

  @override
  Future<void> write(String key, String value) async =>
      _store.write(_physicalName(_prefix, key), value);

  @override
  Future<void> delete(String key) async =>
      _store.delete(_physicalName(_prefix, key));

  @override
  Future<List<String>> listKeys() async =>
      _relativeNames(_prefix, await _store.listKeys()).toList();
}

class FamilyScopedFileStore implements ListableFileStore, FileRevisionStore {
  FamilyScopedFileStore(this._store, String localFamilyId)
    : _prefix = _familyPrefix(localFamilyId);

  final ListableFileStore _store;
  final String _prefix;

  @override
  Future<Uint8List?> read(String name) async =>
      _store.read(_physicalName(_prefix, name));

  @override
  Future<void> writeAtomic(String name, Uint8List bytes) async =>
      _store.writeAtomic(_physicalName(_prefix, name), bytes);

  @override
  Future<void> delete(String name) async =>
      _store.delete(_physicalName(_prefix, name));

  @override
  Future<Object?> readRevision(String name, {required int headerLength}) =>
      readStorageRevision(
        _store,
        _physicalName(_prefix, name),
        headerLength: headerLength,
      );

  @override
  Future<List<String>> listNames() async =>
      _relativeNames(_prefix, await _store.listNames()).toList();
}
