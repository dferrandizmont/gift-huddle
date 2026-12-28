// ADR 0012: el arranque del móvil, con su orden y lo que se ve en cada caso.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/fresh_install.dart';
import 'package:regalos/app/installation_container.dart';
import 'package:regalos/app/phone.dart';
import 'package:regalos/app/phone_app.dart';
import 'package:regalos/app/phone_repair_screen.dart';
import 'package:regalos/app/phone_state.dart';
import 'package:regalos/core/platform/document_exchange.dart';
import 'package:regalos/core/platform/link_source.dart';
import 'package:regalos/core/prefs/shared_preferences_provider.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/data/family_index.dart';
import 'package:regalos/features/family/data/generation_storage.dart'
    show confirmedEraseFile;
import 'package:regalos/features/family/data/secure_wipe.dart';
import 'package:regalos/features/family/data/storage_providers.dart';
import 'package:regalos/features/lock/application/lock_controller.dart';
import 'package:regalos/features/lock/data/biometrics.dart';
import 'package:regalos/features/lock/data/pin_vault.dart';
import 'package:regalos/features/lock/presentation/lock_gate.dart';
import 'package:regalos/features/lock/presentation/lock_screen.dart';
import 'package:regalos/features/onboarding/presentation/onboarding_screen.dart';
import 'package:regalos/features/sharing/application/incoming_share.dart';
import 'package:regalos/features/sync/data/sync_config.dart';
import 'package:regalos/features/sync/invites/incoming_invite.dart';
import 'package:regalos/features/tour/application/tour_state.dart';
import 'package:regalos/l10n/app_localizations.dart';

import '../helpers/fake_document_exchange.dart';
import '../helpers/fake_sync_server.dart';
import '../helpers/memory_stores.dart';
import '../helpers/pump_app.dart' show mockPrefs;
import '../platform/link_source_test.dart' show FakeLinks;

const _invite = 'AAAAAAAAAAAAAAAAAAAAAA';

class _LoggedSecrets extends MemorySecretStore {
  _LoggedSecrets(this.log);
  final List<String> log;

  @override
  Future<String?> read(String key) {
    log.add('secret $key');
    return super.read(key);
  }
}

class _LoggedFiles extends MemoryFileStore {
  _LoggedFiles(this.log);
  final List<String> log;

  @override
  Future<Uint8List?> read(String name) {
    log.add('file $name');
    return super.read(name);
  }

  @override
  Future<void> writeAtomic(String name, Uint8List bytes) {
    log.add('write $name');
    return super.writeAtomic(name, bytes);
  }
}

class _LoggedLinks extends FakeLinks {
  _LoggedLinks(this.log, super.initial);
  final List<String> log;

  @override
  FutureOr<String?> takeInitialLink() {
    log.add('initial link');
    return super.takeInitialLink();
  }

  @override
  Stream<String> get links {
    log.add('links');
    return super.links;
  }
}

class _LoggedExchange extends FakeDocumentExchange {
  _LoggedExchange(this.log, this.initial);
  final List<String> log;
  final Uint8List? initial;

  @override
  Future<void> startReceiving(Future<void> Function(Uint8List) receive) async {
    log.add('files');
    if (initial case final bytes?) await receive(bytes);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<String> log;
  late _LoggedSecrets secrets;
  late _LoggedFiles files;
  late _LoggedLinks links;
  late bool brokenKeystore;

  setUp(() {
    log = [];
    brokenKeystore = false;
    secrets = _LoggedSecrets(log);
    files = _LoggedFiles(log);
    links = _LoggedLinks(log, null);
  });
  tearDown(() => links.controller.close());

  late InstallationContainer opened;
  Future<void> unlock() async {
    await opened.read(lockControllerProvider.future);
    await opened.read(lockControllerProvider.notifier).unlock('1234');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }

  Future<InstallationContainer> installation({Uint8List? sharedFile}) async {
    final container = InstallationContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(
          await mockPrefs({kTourSeenKey: true}),
        ),
        secretStoreProvider.overrideWithValue(secrets),
        fileStoreProvider.overrideWithValue(files),
        secureStorageWipeProvider.overrideWithValue(() async {
          log.add('wipe');
          if (brokenKeystore) throw StateError('keystore');
          secrets.values.clear();
        }),
        biometricAuthenticatorProvider.overrideWithValue(FakeBiometrics()),
        pinVaultProvider.overrideWithValue(
          PinVault(secrets: secrets, iterations: 1000, useIsolate: false),
        ),
        linkSourceProvider.overrideWithValue(links),
        documentExchangeProvider.overrideWithValue(
          _LoggedExchange(log, sharedFile),
        ),
      ],
    );
    addTearDown(container.dispose);
    return opened = container;
  }

  /// Arranca como `main` y espera a que haya algo que enseñar.
  Future<PhoneController> start(
    InstallationContainer container, {
    required List<Override> familyOverrides,
  }) async {
    final phone = PhoneController(
      container,
      familyOverrides: familyOverrides,
      afterFrame: () async {},
    );
    await phone.start();
    for (var i = 0; i < 500; i++) {
      final stage = phone.state.stage;
      if (stage != PhoneStage.recognizing && stage != PhoneStage.opening) break;
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    await phone.published;
    return phone;
  }

  final network = [
    syncTransportProvider.overrideWithValue(FakeSyncServer().connect()),
    syncV2TransportProvider.overrideWithValue(null),
  ];

  /// Una familia guardada con PIN, como la dejó el arranque anterior.
  Future<void> seed() async {
    final phone = FakePhone(secrets: secrets, files: files);
    await phone.container.read(familyControllerProvider.future);
    await phone.container
        .read(familyControllerProvider.notifier)
        .createFamily(deviceName: 'Aritz');
    await phone.container.read(lockControllerProvider.notifier).setPin('1234');
    phone.dispose();
    await files.writeAtomic(kInstallMarkerFileName, Uint8List(0));
    log.clear();
  }

  Map<String, String> bytes() => {
    for (final e in secrets.values.entries) 'secret ${e.key}': e.value,
    for (final e in files.files.entries) 'file ${e.key}': base64Encode(e.value),
  };

  test('reconoce la instalación antes de leer una clave y escucha lo de fuera '
      'antes de pintar', () async {
    await seed();
    // La primera vez publica el índice; desde ahí, arrancar no cambia nada.
    final first = await start(await installation(), familyOverrides: network);
    await first.dispose();
    log.clear();
    final before = bytes();
    final phone = await start(await installation(), familyOverrides: network);
    addTearDown(phone.dispose);
    expect(
      log.firstWhere((e) => e.startsWith('file ')),
      isIn(['file $kInstallMarkerFileName', 'file $confirmedEraseFile']),
    );
    expect(
      log
          .takeWhile((e) => !e.startsWith('secret'))
          .where((e) => e == 'files' || e.contains('link')),
      ['files', 'links', 'initial link'],
      reason: 'ya escuchan antes de leer nada, y una sola vez',
    );
    final family = phone.families.current!;
    final state = await family.read(familyControllerProvider.future);
    expect(state.hasFamily, isTrue);
    expect(family.read(incomingShareProvider), isNull);
    // Los dos receptores siguen a la escucha con la app abierta.
    links.controller.add('https://gifthuddle.app/i#$_invite');
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(family.read(incomingInviteProvider), isNull, reason: 'bloqueado');
    await unlock();
    expect(family.read(incomingInviteProvider), _invite);
    expect(bytes(), before, reason: 'arrancar no cambia ningún dato');
  });

  test('iPhone recién instalado: vacía el llavero antes de leerlo', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    secrets.values['family.identity'] = 'de la instalación anterior';
    final phone = await start(await installation(), familyOverrides: network);
    addTearDown(phone.dispose);
    expect(log, contains('wipe'));
    expect(
      log.takeWhile((e) => e != 'wipe').where((e) => e.startsWith('secret')),
      isEmpty,
    );
    final state = await phone.families.current!.read(
      familyControllerProvider.future,
    );
    expect(state.hasFamily, isFalse);
  });

  test('un «Borrar todo» a medias acaba antes de abrir la familia', () async {
    await seed();
    await files.writeAtomic('families.$_invite.family.doc', Uint8List(1));
    await files.writeAtomic(
      confirmedEraseFile,
      Uint8List.fromList(utf8.encode('{"v":2}')),
    );
    log.clear();
    final phone = await start(await installation(), familyOverrides: network);
    addTearDown(phone.dispose);
    expect(
      log.takeWhile((e) => e != 'wipe').where((e) => e.startsWith('secret')),
      isEmpty,
    );
    final state = await phone.families.current!.read(
      familyControllerProvider.future,
    );
    expect(state.hasFamily, isFalse);
    expect(files.files.keys, [kInstallMarkerFileName]);
    expect(secrets.values, isEmpty);
  });

  test('la invitación y el fichero que abrieron la app llegan a la '
      'familia', () async {
    await seed();
    links.initial = 'https://gifthuddle.app/i#$_invite';
    final phone = await start(
      await installation(sharedFile: Uint8List.fromList([1, 2, 3])),
      familyOverrides: network,
    );
    addTearDown(phone.dispose);
    final family = phone.families.current!;
    expect(family.read(incomingInviteProvider), isNull, reason: 'bloqueado');
    await unlock();
    expect(family.read(incomingInviteProvider), _invite);
    final done = Completer<IncomingShareEvent>();
    family.listen(incomingShareProvider, (_, event) {
      if (event != null && !done.isCompleted) done.complete(event);
    }, fireImmediately: true);
    expect(await done.future, isA<IncomingFailed>());
  });

  testWidgets('monta la app con el contenedor de la familia y pide el PIN', (
    tester,
  ) async {
    tester.platformDispatcher.localesTestValue = const [Locale('es', 'ES')];
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    late PhoneController phone;
    await tester.runAsync(() async {
      await seed();
      phone = await start(await installation(), familyOverrides: network);
    });
    await tester.pumpWidget(PhoneApp(phone: phone));
    for (var i = 0; i < 50; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(LockScreen), findsOneWidget);
    // Desmontar y cerrar no deja nada vivo.
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(phone.dispose);
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('si el «Borrar todo» no puede terminar, la app se pinta con la '
      'familia bloqueada y deja reintentar', (tester) async {
    late PhoneController phone;
    await tester.runAsync(() async {
      await seed();
      await files.writeAtomic(
        confirmedEraseFile,
        Uint8List.fromList(utf8.encode('{"v":2}')),
      );
      brokenKeystore = true;
      phone = await start(await installation(), familyOverrides: network);
    });
    await tester.pumpWidget(PhoneApp(phone: phone));
    Future<void> settle() async {
      for (var i = 0; i < 80; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    await settle();
    final l10n = AppLocalizations.of(tester.element(find.byType(LockGate)));
    expect(find.text(l10n.lockRetry), findsOneWidget);
    expect(find.byType(LockScreen), findsNothing);
    expect(find.text(l10n.eraseIncomplete), findsOneWidget);
    expect(phone.families.current, isNull);
    expect(files.files, contains(confirmedEraseFile));

    brokenKeystore = false;
    await tester.tap(find.text(l10n.lockRetry));
    await settle();
    expect(find.text(l10n.lockRetry), findsNothing);
    expect(find.byType(OnboardingScreen), findsOneWidget);
    expect(files.files.keys, [kInstallMarkerFileName]);
    expect(secrets.values, isEmpty);

    await tester.pumpWidget(const SizedBox());
    var closed = false;
    unawaited(phone.dispose().then((_) => closed = true));
    await settle();
    expect(closed, isTrue);
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('sin poder abrir el índice enseña la reparación tras el PIN, y '
      'reparar abre la familia', (tester) async {
    tester.platformDispatcher.localesTestValue = const [Locale('es', 'ES')];
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    late PhoneController phone;
    await tester.runAsync(() async {
      await seed();
      final first = await start(await installation(), familyOverrides: network);
      await first.dispose();
      files.files.remove(familyIndexFile);
      phone = await start(await installation(), familyOverrides: network);
    });
    await tester.pumpWidget(PhoneApp(phone: phone));
    Future<void> settle() async {
      for (var i = 0; i < 60; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    await settle();
    expect(find.byType(LockScreen), findsOneWidget);
    expect(find.byType(PhoneRepairScreen), findsNothing);
    await tester.runAsync(unlock);
    await settle();
    expect(find.byType(LockScreen), findsNothing);
    final l10n = AppLocalizations.of(
      tester.element(find.byType(PhoneRepairScreen)),
    );
    expect(find.text(l10n.repairTitle), findsOneWidget);
    expect(tester.takeException(), isNull);

    // «Borrar todo» avisa antes, y «atrás» cierra el aviso, no la app.
    await tester.ensureVisible(find.text(l10n.eraseAllTitle));
    await tester.tap(find.text(l10n.eraseAllTitle));
    await settle();
    expect(find.text(l10n.eraseAllConfirmTitle), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle();
    expect(find.text(l10n.eraseAllConfirmTitle), findsNothing);
    expect(find.byType(PhoneRepairScreen), findsOneWidget);
    expect(files.files, contains('family.doc'));

    await tester.tap(find.text(l10n.repairRebuild));
    await settle();
    expect(find.byType(PhoneRepairScreen), findsNothing);
    expect(phone.state.stage, PhoneStage.open);
    expect(
      phone.families.current!.read(familyControllerProvider).value?.hasFamily,
      isTrue,
    );
    await tester.pumpWidget(const SizedBox());
    // Lo último se guarda en la zona de la prueba: necesita sus fotogramas.
    var closed = false;
    unawaited(phone.dispose().then((_) => closed = true));
    await settle();
    expect(closed, isTrue);
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
  });
}
