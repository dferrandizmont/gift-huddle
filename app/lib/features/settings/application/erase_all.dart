import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../app/fresh_install.dart' show kFamilyDocFileName;
import '../../../core/platform/document_exchange.dart';
import '../../../core/prefs/shared_preferences_provider.dart';
import '../../family/application/family_controller.dart';
import '../../family/application/family_providers.dart';
import '../../family/application/reparto_view_provider.dart';
import '../../family/data/secure_wipe.dart';
import '../../family/data/family_index.dart'
    show FamilyRemoteExit, familyListQueueName;
import '../../family/data/generation_storage.dart';
import '../../family/data/generation_store.dart';
import '../../family/data/recovery_store.dart';
import '../../family/data/device_keys_store.dart';
import '../../family/data/family_store.dart';
import '../../sync/application/recovery_providers.dart';
import '../../sync/application/pairing_v2_controller.dart';
import '../../sync/application/app_sync_v2_local.dart'
    show v2FamilyLockProvider;
import '../../family/data/storage_providers.dart';
import '../../groups/application/group_join.dart';
import '../../groups/application/phone_groups.dart';
import '../../lock/application/lock_controller.dart';
import '../../sync/application/sync_controller.dart';
import '../../sync/data/sync_config.dart';
import '../../sync/data/sync_transport.dart';
import 'appearance_provider.dart';
import 'locale_provider.dart';
import 'installation_erase.dart';

/// Outcome of a confirmed erase after local storage has been cleared.
enum EraseAllResult {
  complete,
  serverUnconfirmed,

  /// A web paired by this phone may still have access to the list.
  webUnconfirmed;

  /// What to say of it, or null if nothing is left to do.
  EraseNotice? notice({required bool several}) =>
      this == complete ? null : (web: this == webUnconfirmed, several: several);

  /// What is left to say after leaving every group. [joinUnconfirmed]: a join
  /// that was on its way may have been approved.
  factory EraseAllResult.of(
    Iterable<EraseRemoteDeparture> departures, {
    required bool joinUnconfirmed,
  }) {
    if (departures.contains(EraseRemoteDeparture.webUnconfirmed)) {
      return webUnconfirmed;
    }
    return joinUnconfirmed ||
            departures.contains(EraseRemoteDeparture.unconfirmed)
        ? serverUnconfirmed
        : complete;
  }
}

/// Local lookup of browsers connected to groups outside the current session.
final otherGroupsHaveKnownWebBeforeEraseProvider =
    Provider<Future<bool> Function()?>((_) => null);

/// «Borrar todo» de Ajustes: deja este móvil como recién instalado.
///
/// [erase] saca antes el móvil de la sincronización de cada grupo, unos
/// segundos como mucho, y borra aunque el servidor no conteste: entonces lo
/// dice en su respuesta.
///
/// Los demás móviles de la familia conservan su copia y siguen sincronizando
/// entre ellos (en v1, el siguiente vuelve a subir la lista).
class EraseAll {
  /// Crea el borrado sobre los providers de la app.
  EraseAll(this._ref);

  final Ref _ref;
  Future<EraseAllResult>? _erasing;

  /// Attempt to leave remotely, then erase this phone even if it cannot leave.
  Future<EraseAllResult> erase() =>
      _erasing ??= _erase().whenComplete(() => _erasing = null);

  Future<EraseAllResult> _erase() async {
    final attemptRemote = hasServerCopy;
    final erase = kIsWeb ? null : _ref.read(installationEraseProvider);
    final several = _ref.read(phoneGroupsProvider)?.hasSeveral ?? false;
    // Record what is known before contacting the service with any group's
    // credentials. A local check without an answer leaves a possible web.
    final web = erase != null && attemptRemote && await _mayHaveWeb(several);
    Future<EraseAllResult> leave() => _leave(attemptRemote);
    final result = erase == null
        ? await leave()
        : await erase.leaveBeforeSweep(
            leave,
            ifCut: attemptRemote ? (web: web, several: several) : null,
            after: (result) => result.notice(several: several),
          );
    await _eraseLocal(
      syncAlreadyPaused: attemptRemote,
      consentRecorded: !kIsWeb,
      notice: result.notice(several: several),
    );
    return result;
  }

  /// For what to say if the app closes while leaving. Not knowing in time must
  /// not hold up the erase.
  Future<bool> _mayHaveWeb(bool several) async {
    try {
      final family = _ref.read(familyStateProvider);
      if (family == null) return true;
      final current = _ref.read(syncControllerProvider.notifier);
      final others = _ref.read(otherGroupsHaveKnownWebBeforeEraseProvider);
      Future<bool> lookup() async =>
          (family.hasFamily &&
              await current.hasKnownWebBeforeErase(family.doc)) ||
          (await others?.call() ?? several);
      return await lookup().timeout(
        const Duration(seconds: 1),
        onTimeout: () => true,
      );
    } on Object {
      return true;
    }
  }

  Future<EraseAllResult> _leave(bool attemptRemote) async {
    // Capture the possibility of approval before stopping the pending join.
    final join = _ref.read(groupJoinActionsProvider)?.stopForErase();
    var departures = const <EraseRemoteDeparture>[];
    if (attemptRemote) {
      // Each group with its own credentials, and all of them within the same
      // few seconds: one that does not answer does not take the others' time.
      final several = _ref.read(phoneGroupsProvider)?.hasSeveral ?? false;
      departures = await Future.wait([
        _departure(
          _ref.read(syncControllerProvider.notifier).stopSyncingForErase,
        ),
        if (several)
          switch (_ref.read(groupActionsProvider)) {
            final groups? => _departure(groups.leaveOthersForErase),
            null => Future.value(EraseRemoteDeparture.webUnconfirmed),
          },
      ]);
    }
    return EraseAllResult.of(departures, joinUnconfirmed: await join ?? false);
  }

  static Future<EraseRemoteDeparture> _departure(
    Future<EraseRemoteDeparture> Function() leave,
  ) async {
    try {
      return await leave();
    } on Object {
      return EraseRemoteDeparture.webUnconfirmed;
    }
  }

  /// Si puede haber una copia de la lista en el servidor: la app tiene
  /// servidor de sincronización y hay una familia en este móvil.
  ///
  /// El controlador omite el borrado remoto si sabe que la lista es local.
  /// En v2, una respuesta de lista ausente o sin acceso basta para continuar.
  bool get hasServerCopy =>
      _ref.read(syncTransportProvider) != null &&
      ((_ref.read(familyStateProvider)?.hasFamily ?? false) ||
          (_ref.read(phoneGroupsProvider)?.hasSeveral ?? false));

  /// Saca este móvil de la sincronización del grupo abierto (y, si es el último,
  /// borra del servidor la copia cifrada, sus identificadores y sus
  /// invitaciones) y apaga la sincronización. No hace nada si
  /// [hasServerCopy] es `false`.
  ///
  /// Lanza `SyncTransportException` si queda una operación remota por
  /// confirmar, también si no se llegó a preguntar al servidor. Los datos y
  /// las claves locales se conservan para reintentar.
  Future<void> eraseServerCopy() async {
    if (!hasServerCopy) {
      return;
    }
    final exit = await _ref.read(syncControllerProvider.notifier).stopSyncing();
    if (exit == FamilyRemoteExit.pending) {
      throw const SyncTransportException(
        SyncFailure.server,
        'departure not confirmed',
      );
    }
  }

  /// Borra todo lo que hay en este móvil: la lista cifrada, la identidad y
  /// las claves de la familia, las claves del móvil y de sorpresas, el PIN y
  /// la configuración del bloqueo, las preferencias y los ficheros `.regalos`
  /// exportados. Al acabar no hay familia y la app vuelve al primer uso.
  /// El historial de peticiones de valoración se conserva en el dispositivo.
  ///
  /// Tras registrar el consentimiento, intenta el barrido del llavero y del
  /// disco aunque uno falle. La instalación reintenta los pasos pendientes
  /// al arrancar.
  Future<void> eraseLocal() => _eraseLocal();

  Future<void> _eraseLocal({
    bool syncAlreadyPaused = false,
    bool consentRecorded = false,
    EraseNotice? notice,
  }) async {
    Object? failure;
    StackTrace? failureStack;
    Future<bool> step(Future<void> Function() action) async {
      try {
        await action();
        return true;
      } on Object catch (error, stack) {
        failure ??= error;
        failureStack ??= stack;
        return false;
      }
    }

    final erase = kIsWeb ? null : _ref.read(installationEraseProvider);
    if (erase?.departing ?? false) throw const ConfirmedEraseIncomplete();
    // Nobody else may write once the sweep starts.
    final join = _ref.read(groupJoinActionsProvider)?..stop();
    try {
      await _ref.read(groupActionsProvider)?.closeOthers();
    } on Object catch (error) {
      if (consentRecorded) await _reportIncomplete(error);
      join?.goOn();
      rethrow;
    }
    final sync = _ref.read(syncControllerProvider.notifier);
    var interrupted = false;
    // Whether an erase may be left halfway on disk.
    var erasing = consentRecorded;
    if (!syncAlreadyPaused) await step(sync.suspendForRecovery);
    await step(
      () => _ref.read(v2FamilyLockProvider).runSoon(() async {
        if (kIsWeb) {
          await step(
            _ref.read(familyControllerProvider.notifier).resetLocalData,
          );
          await step(_ref.read(lockControllerProvider.notifier).reset);
          await step(_ref.read(secureStorageWipeProvider));
          await step(
            () => _ref.read(fileStoreProvider).delete(kFamilyDocFileName),
          );
          await step(
            () => _resetInstallationPreferences(
              _ref.read(sharedPreferencesProvider),
            ),
          );
          await step(_ref.read(documentExchangeProvider).clearExports);
          return;
        }
        final root = _ref.read(familyRootSecretStoreProvider);
        await GenerationStorageQueue.on(root, generationDirectoryQueueName).run(
          () => GenerationStorageQueue.on(root, familyListQueueName).run(
            () => GenerationStorageQueue.on(root, 'family.doc').run(() async {
              erasing = true;
              try {
                await erase!.confirm();
                erasing = false;
              } on Object {
                erasing = interrupted = await erase!.isPending;
                rethrow;
              }
            }),
          ),
        );
      }),
    );
    if (consentRecorded && erasing) await _reportIncomplete(failure);
    if (!kIsWeb) {
      // The erased family stays blocked until the sweep ends: a reload that
      // fails would otherwise keep showing it from memory.
      if (interrupted) {
        _ref.read(familyControllerProvider.notifier).forgetErasedFamily();
      }
      _ref
        ..invalidate(generationStoreProvider)
        ..invalidate(familyStoreProvider)
        ..invalidate(deviceKeysStoreProvider)
        ..invalidate(recoveryStoreProvider)
        ..invalidate(recoveryApplicationProvider)
        ..invalidate(familyControllerProvider);
      _ref.read(reloadInstallationStateProvider)();

      // Invalidating an AsyncNotifier keeps its previous value during reload.
      // Settle both controllers before another first-use action can read it.
      final settled = await step(() async {
        await Future.wait([
          _ref.read(familyControllerProvider.future),
          _ref.read(lockControllerProvider.future),
        ]);
      });
      // Loading the family finishes the erase first (resumeConfirmedErase).
      if (interrupted && settled) failure = null;
    }
    sync
      ..setV2Pairing(false)
      ..finishRecoveryClaim();

    if (kIsWeb) {
      _ref
        ..invalidate(appearanceProvider)
        ..invalidate(localeProvider);
    }
    _rereadPreferences(_ref);
    _ref
      ..invalidate(pairingV2HostProvider)
      ..invalidate(pairingV2GuestProvider);

    final error = failure;
    if (error != null) {
      if (!erasing) join?.goOn();
      Error.throwWithStackTrace(error, failureStack ?? StackTrace.current);
    }
    await _ref.read(installationErasedProvider)?.call(notice);
  }

  Future<Never> _reportIncomplete(Object? cause) async {
    _ref.read(familyControllerProvider.notifier).forgetErasedFamily();
    await _ref.read(installationEraseInterruptedProvider)?.call();
    throw ConfirmedEraseIncomplete(cause);
  }
}

/// Vuelve a leer lo que es de la instalación y no de la familia: el bloqueo, el
/// tema y el idioma. En el móvil viven fuera de este contenedor.
final reloadInstallationStateProvider = Provider<void Function()>(
  (ref) =>
      () => ref
        ..invalidate(lockControllerProvider)
        ..invalidate(appearanceProvider)
        ..invalidate(localeProvider),
);

/// After «Erase everything»: a group with its own root has nowhere to start
/// again, so the phone opens what a new one would. Null outside the phone.
final installationErasedProvider =
    Provider<Future<void> Function(EraseNotice?)?>((ref) => null);

/// Shows the existing end-of-erase recovery screen on the phone.
final installationEraseInterruptedProvider = Provider<Future<void> Function()?>(
  (ref) => null,
);

/// Lo que estaba en memoria se vuelve a leer de las preferencias, ya vacías:
/// la vista de Reparto.
void _rereadPreferences(Ref ref) => ref
  ..invalidate(repartoViewProvider)
  ..invalidate(yearFilterProvider);

/// Termina un «Borrar todo» confirmado que se cortó, antes de cargar la
/// familia. Lanza [ConfirmedEraseIncomplete] si todavía no se puede.
Future<void> resumeConfirmedErase(Ref ref) async {
  if (!await ref.read(installationEraseProvider).resume() || !ref.mounted) {
    return;
  }
  // El bloqueo y las preferencias pudieron leerse antes del barrido.
  ref.read(reloadInstallationStateProvider)();
  _rereadPreferences(ref);
}

/// Ninguna familia nueva mientras quede un borrado sin terminar: el siguiente
/// barrido se la llevaría. Con el candado de la familia cogido.
Future<void> requireNoConfirmedErase(Ref ref) async {
  if (await ref.read(installationEraseProvider).isPending) {
    throw const ConfirmedEraseIncomplete();
  }
}

/// Quita las preferencias. Se conserva el fichero de instalación.
Future<void> _resetInstallationPreferences(SharedPreferences prefs) async {
  await prefs.reload();
  for (final key in prefs.getKeys().toList()) {
    if (!await prefs.remove(key)) {
      throw StateError('could not reset installation preferences');
    }
  }
}

final installationEraseProvider = Provider<InstallationErase>((ref) {
  return InstallationErase(
    secrets: ref.watch(secretStoreProvider),
    files: ref.watch(fileStoreProvider),
    wipeSecrets: ref.watch(secureStorageWipeProvider),
    finishLocalReset: () async {
      await _resetInstallationPreferences(ref.read(sharedPreferencesProvider));
      await ref.read(documentExchangeProvider).clearExports();
    },
  );
});

/// «Borrar todo». Las pruebas lo sustituyen si hace falta.
final eraseAllProvider = Provider<EraseAll>(EraseAll.new);
