import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/installation_container.dart';
import 'package:regalos/app/phone.dart';
import 'package:regalos/app/phone_state.dart';
import 'package:regalos/core/platform/document_exchange.dart';
import 'package:regalos/core/platform/link_source.dart';
import 'package:regalos/core/prefs/shared_preferences_provider.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/data/secure_wipe.dart';
import 'package:regalos/features/family/data/storage.dart' show SecretStore;
import 'package:regalos/features/family/data/storage_providers.dart';
import 'package:regalos/features/lock/application/lock_controller.dart';
import 'package:regalos/features/lock/application/lock_gate_state.dart';
import 'package:regalos/features/lock/data/biometrics.dart';
import 'package:regalos/features/lock/data/pin_vault.dart';
import 'package:regalos/features/sharing/application/incoming_share.dart';
import 'package:regalos/features/sync/data/sync_config.dart';
import 'package:regalos/features/sync/presentation/who_are_you_gate.dart'
    show selfPersonRequiredProvider;
import 'package:regalos/features/tour/application/tour_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../platform/link_source_test.dart' show FakeLinks;
import 'fake_document_exchange.dart';
import 'inherited_phone.dart';
import 'memory_stores.dart';
import 'pump_app.dart' show mockPrefs;

/// The PIN of the seeded phones.
const kHarnessPin = '1234';

/// Files that arrive from outside, when the test says so.
class OutsideExchange extends FakeDocumentExchange {
  Future<void> Function(Uint8List)? receive;
  int recoveryCleanups = 0;

  @override
  Future<void> clearRecoveryShares() async => recoveryCleanups++;

  @override
  Future<void> startReceiving(Future<void> Function(Uint8List) receive) async =>
      this.receive = receive;

  @override
  void stopReceiving() => receive = null;
}

/// A phone that starts like the real one (`PhoneController`), on stores that
/// survive its process.
class PhoneHarness {
  PhoneHarness({
    InheritedPhone? stores,
    this.keychain,
    this.familyOverrides = const [],
    this.painted = false,
  }) : stores = stores ?? InheritedPhone();

  /// Another store in the place of [secrets], such as the native one.
  final SecretStore? keychain;

  /// Its disk and its keychain, with their faults.
  final InheritedPhone stores;

  /// Whether the app is on screen: a group is then closed after the frame that
  /// takes it away, as on a real phone.
  final bool painted;

  /// The network of the family; without it there is none.
  final List<Override> familyOverrides;

  FaultySecrets get secrets => stores.secrets;
  FaultyFiles get files => stores.files;

  late SharedPreferences prefs;
  late FakeLinks links;
  late OutsideExchange exchange;
  late InstallationContainer installation;
  late PhoneController phone;
  bool brokenWipe = false;

  /// The link that launches the next process.
  FutureOr<String?> launchLink;
  bool _running = false;

  ProviderContainer get family => phone.families.current!;
  PhoneState get state => phone.state;
  LockGateContent get gate => installation.read(lockGateContentProvider);

  /// Prepares a process without starting it.
  Future<void> boot({
    Map<String, Object> preferences = const {},
    List<Override> installationOverrides = const [],
  }) async {
    prefs = await mockPrefs({kTourSeenKey: true, ...preferences});
    links = FakeLinks(launchLink);
    launchLink = null;
    exchange = OutsideExchange();
    installation = InstallationContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        secretStoreProvider.overrideWithValue(keychain ?? secrets),
        fileStoreProvider.overrideWithValue(files),
        secureStorageWipeProvider.overrideWithValue(() async {
          if (brokenWipe) throw StateError('keystore');
          secrets.values.clear();
        }),
        biometricAuthenticatorProvider.overrideWithValue(FakeBiometrics()),
        pinVaultProvider.overrideWithValue(
          PinVault(
            secrets: keychain ?? secrets,
            iterations: 1000,
            useIsolate: false,
          ),
        ),
        linkSourceProvider.overrideWithValue(links),
        documentExchangeProvider.overrideWithValue(exchange),
        ...installationOverrides,
      ],
    );
    final sub = installation.listen(phoneStateProvider, (before, now) {
      final family = now.family;
      if (family == null || identical(before?.family, family)) return;
      family.listen(incomingShareProvider, (_, event) {
        if (event != null) outsideEvents.add(event);
      });
    });
    addTearDown(sub.close);
    final overrides = [
      selfPersonRequiredProvider.overrideWithValue(false),
      if (familyOverrides.isEmpty) syncHostProvider.overrideWithValue(''),
      ...familyOverrides,
    ];
    phone = painted
        ? PhoneController(installation, familyOverrides: overrides)
        : PhoneController(
            installation,
            afterFrame: () async {},
            familyOverrides: overrides,
          );
    _running = true;
  }

  /// Starts the process and waits until there is something to show.
  Future<PhoneState> start({Map<String, Object> preferences = const {}}) async {
    await boot(preferences: preferences);
    await phone.start();
    return settled();
  }

  /// Until nothing is loading, and the index is up to date.
  Future<PhoneState> settled() async {
    for (var i = 0; ; i++) {
      final stage = state.stage;
      if (stage != PhoneStage.recognizing && stage != PhoneStage.opening) break;
      if (i > 500) fail('the phone does not open: $stage');
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    await phone.published;
    return state;
  }

  /// The process ends without closing anything in order.
  Future<void> kill() async {
    if (!_running) return;
    _running = false;
    await phone.families.close(drain: false);
    await phone.dispose();
    installation.dispose();
    await links.controller.close();
  }

  /// Another process on the same phone, with the preferences it had.
  Future<PhoneState> restart() async {
    await kill();
    return start(
      preferences: {for (final key in prefs.getKeys()) key: prefs.get(key)!},
    );
  }

  Future<void> createFamily({String name = 'Aritz'}) async {
    await family.read(familyControllerProvider.future);
    await family
        .read(familyControllerProvider.notifier)
        .createFamily(deviceName: name);
    await settled();
  }

  Future<void> setPin() =>
      installation.read(lockControllerProvider.notifier).setPin(kHarnessPin);

  Future<void> unlock() async {
    await installation.read(lockControllerProvider.future);
    expect(
      await installation
          .read(lockControllerProvider.notifier)
          .unlock(kHarnessPin),
      isA<PinOk>(),
    );
  }

  Future<void> lockAgain() =>
      installation.read(lockControllerProvider.notifier).lockNow();

  /// What the family told about the copies that arrived from outside.
  final List<IncomingShareEvent> outsideEvents = [];

  /// Everything stored, with its physical names.
  Map<String, String> bytes({bool Function(String name)? where}) => {
    for (final e in secrets.values.entries)
      if (where?.call(e.key) ?? true) 'secret ${e.key}': e.value,
    for (final e in files.files.entries)
      if (where?.call(e.key) ?? true) 'file ${e.key}': base64Encode(e.value),
  };
}
