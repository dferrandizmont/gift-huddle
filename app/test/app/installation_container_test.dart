// ADR 0012, fase B: el contenedor de instalación deniega por defecto.
import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/installation_container.dart';
import 'package:regalos/core/motion/animated_rows.dart';
import 'package:regalos/core/platform/document_exchange.dart';
import 'package:regalos/core/platform/link_source.dart';
import 'package:regalos/core/prefs/shared_preferences_provider.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/family_providers.dart';
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/family/data/family_session_provider.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/data/generation_store.dart';
import 'package:regalos/features/family/data/recovery_store.dart';
import 'package:regalos/features/family/data/storage_providers.dart';
import 'package:regalos/features/lock/data/pin_vault.dart';
import 'package:regalos/features/settings/application/erase_all.dart';
import 'package:regalos/features/settings/application/installation_erase.dart';
import 'package:regalos/features/sync/application/app_sync_v2_local.dart';
import 'package:regalos/features/sync/application/recovery_providers.dart';
import 'package:regalos/features/sync/application/sync_controller.dart';
import 'package:regalos/features/sync/data/sync_config.dart';

import '../helpers/memory_stores.dart';
import '../helpers/pump_app.dart';

/// Un proveedor nuevo, sin dependencias, que nadie ha clasificado.
final _forgottenProvider = Provider<int>((ref) => 7);

final _throwsNotInstallation = throwsA(isA<NotAnInstallationProviderError>());

void main() {
  late MemorySecretStore secrets;
  late MemoryFileStore files;
  late InstallationContainer installation;

  setUp(() async {
    secrets = MemorySecretStore();
    files = MemoryFileStore();
    installation = InstallationContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(await mockPrefs()),
        secretStoreProvider.overrideWithValue(secrets),
        fileStoreProvider.overrideWithValue(files),
      ],
    );
  });
  tearDown(() => installation.dispose());

  test('reads what belongs to the installation', () {
    expect(installation.read(secretStoreProvider), same(secrets));
    expect(installation.read(fileStoreProvider), same(files));
    expect(installation.read(pinVaultProvider), isA<PinVault>());
    expect(installation.read(linkSourceProvider), isA<LinkSource>());
    expect(
      installation.read(installationEraseProvider),
      isA<InstallationErase>(),
    );
    expect(
      installation.read(documentExchangeProvider),
      isA<DocumentExchange>(),
    );
  });

  final foreign = <String, ProviderListenable<Object?>>{
    'the family session': familySessionProvider,
    'the family controller': familyControllerProvider,
    'its notifier': familyControllerProvider.notifier,
    'its future': familyControllerProvider.future,
    'the root of the family': familyRootSecretStoreProvider,
    'its files': familyRootFileStoreProvider,
    'the active generation': activeGenerationSecretsProvider,
    'the family store': familyStoreProvider,
    'the device keys': deviceKeysStoreProvider,
    'the generations': generationStoreProvider,
    'the recovery journal': recoveryStoreProvider,
    'the recovery application': recoveryApplicationProvider,
    'the lock of the family': v2FamilyLockProvider,
    'the sync controller': syncControllerProvider,
    'the transport': syncV2TransportProvider,
    'the unconfirmed changes': changesUnconfirmedProvider,
    'the migration status': surpriseMigrationStatusProvider,
    'the projected document': projectedFamilyDocProvider,
    'a provider with an argument': giftsForProvider('nora'),
    'the year filter': yearFilterProvider,
    'interface state without dependencies': recentlyDeletedProvider,
    'the failed deletions': giftDeleteFailureProvider,
    '«Erase everything»': eraseAllProvider,
    'a provider that nobody classified': _forgottenProvider,
  };
  for (final MapEntry(key: name, value: provider) in foreign.entries) {
    test('refuses $name, and nothing is read', () {
      expect(() => installation.read(provider), _throwsNotInstallation);
      expect(secrets.values, isEmpty);
      expect(files.files, isEmpty);
    });
  }

  test('refuses a service that depends on a family provider', () async {
    for (final provider in <ProviderListenable<Object?>>[
      _forgottenProvider,
      familyStoreProvider,
      familySessionProvider,
    ]) {
      final wrong = InstallationContainer(
        overrides: [
          tempDirectoryProvider.overrideWith((ref) {
            ref.watch(provider);
            return () async => Directory('unused');
          }),
        ],
      );
      addTearDown(wrong.dispose);
      for (var i = 0; i < 2; i++) {
        expect(() => wrong.read(tempDirectoryProvider), throwsA(anything));
      }
    }
  });

  test('reports a service that reaches a family provider later', () async {
    final errors = <Object>[];
    await runZonedGuarded(() async {
      late Ref kept;
      final wrong = InstallationContainer(
        overrides: [
          tempDirectoryProvider.overrideWith((ref) {
            kept = ref;
            return () async => Directory('unused');
          }),
        ],
      );
      wrong.read(tempDirectoryProvider);
      expect(errors, isEmpty);
      kept.read(_forgottenProvider);
      wrong.dispose();
    }, (error, _) => errors.add(error));
    expect(errors, [isA<NotAnInstallationProviderError>()]);
  });

  test('the error says where to read it from', () {
    expect(
      NotAnInstallationProviderError(familyControllerProvider).toString(),
      contains('FamilySessions'),
    );
  });
}
