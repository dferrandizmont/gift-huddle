import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'generation_storage.dart';
import 'storage.dart';
import 'storage_memory.dart'
    if (dart.library.io) 'listable_storage_native.dart'
    if (dart.library.js_interop) 'storage_memory.dart'
    as platform;

/// Physical installation stores. Family providers use the stable handles below.
final secretStoreProvider = Provider<SecretStore>(
  (ref) => platform.createSecretStore(),
);
final fileStoreProvider = Provider<FileStore>(
  (ref) => platform.createFileStore(),
);

final _legacyFamilyStorageProvider = Provider<LegacyFamilyStorage>(
  (ref) => LegacyFamilyStorage(
    ref.watch(secretStoreProvider),
    ref.watch(fileStoreProvider),
  ),
);

final familyRootSecretStoreProvider = Provider<SecretStore>(
  (ref) => kIsWeb
      ? ref.watch(secretStoreProvider)
      : ref.watch(_legacyFamilyStorageProvider).secrets,
);

final familyRootFileStoreProvider = Provider<FileStore>(
  (ref) => kIsWeb
      ? ref.watch(fileStoreProvider)
      : ref.watch(_legacyFamilyStorageProvider).files,
);

final activeGenerationSecretsProvider = Provider<GenerationSecretStore>(
  (ref) => GenerationSecretStore(ref.watch(familyRootSecretStoreProvider)),
);

final activeGenerationFilesProvider = Provider<GenerationFileStore>(
  (ref) => GenerationFileStore(
    ref.watch(familyRootFileStoreProvider),
    ref.watch(activeGenerationSecretsProvider),
  ),
);

/// Whether the index of the phone names this list as the one of the root of
/// this container. Null where there is no index (the web, a test on its own).
final installedListProvider = Provider<bool Function(String listId)?>(
  (ref) => null,
);

/// Called before the root of this container starts to hold another list. The
/// phone notes it in its index (`FamilySessions`); the web has none.
final beforeFamilyListChangeProvider = Provider<Future<void> Function()?>(
  (ref) => null,
);
