import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb, kReleaseMode;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/prefs/shared_preferences_provider.dart';
import '../core/theme/app_theme.dart';
import '../core/theme/accent_palette.dart';
import '../core/sync/envelope.dart';
import '../features/family/application/family_controller.dart';
import '../features/family/application/protection_providers.dart'
    show screenRegistryViewProvider;
import '../features/family/data/device_keys_store.dart';
import '../features/family/data/family_store.dart';
import '../features/sync/application/sync_controller.dart';
import '../features/sync/data/sync_config.dart';
import '../features/sync/data/sync_endpoint.dart';
import '../features/sync/data/sync_transport_common.dart';
import '../features/sync/data/sync_transport_factory.dart';
import '../features/sync/data/sync_transport_v2.dart';
import '../features/web_device/application/vault_service.dart';
import '../features/web_device/application/web_gate_controller.dart';
import '../features/web_device/application/web_build_info.dart';
import '../features/web_device/application/web_pending_work.dart';
import '../features/web_device/application/web_session_platform.dart';
import '../features/web_device/application/web_version_check.dart';
import '../features/web_device/application/web_version_provider.dart';
import '../features/web_device/application/web_sync_engine.dart';
import '../features/web_device/application/web_sync_controller.dart';
import '../features/web_device/application/web_device_providers.dart';
import '../features/web_device/data/guard_client.dart';
import '../features/web_device/data/vault_store.dart';
import '../features/web_device/data/web_device_keys_store.dart';
import '../features/web_device/data/web_family_store.dart';
import '../features/web_device/presentation/web_gate.dart';
import '../features/web_device/presentation/web_gate_model.dart';
import '../features/web_device/presentation/web_update_notice.dart';
import '../features/web_device/presentation/web_secrets_notice.dart'
    show kWebSecretsSharedNoticeSeenKey;
import '../l10n/app_localizations.dart';
import 'app.dart';
import 'root_navigator.dart';
import 'web_location.dart';

/// Allows offline lifecycle tests to use the actual bootstrap container.
typedef WebGateFactory = WebGateController Function(
  void Function(WebSyncEngine) create,
  void Function() dispose,
  void Function() changed,
);

/// Application composition only: the already implemented gate supplies all UI.
class WebBootstrap extends StatefulWidget {
  const WebBootstrap({
    super.key,
    required this.preferences,
    this.gateFactory,
    this.versionCheck,
  });
  final WebGateFactory? gateFactory;

  /// El avisador de versión nueva. Sin él, la web de producción crea el suyo;
  /// en depuración y en las pruebas no hay ninguno salvo que se inyecte.
  final WebVersionCheck? versionCheck;
  final SharedPreferences preferences;
  @override
  State<WebBootstrap> createState() => _WebBootstrapState();
}

class _WebBootstrapState extends State<WebBootstrap> {
  WebGateController? _gate;
  ProviderContainer? _sessionContainer;
  BaseSyncTransport? _transport;
  WebVersionCheck? _version;
  final WebPendingWork _pendingWork = WebPendingWork();
  @override
  void initState() {
    super.initState();
    clearWebPairingLocation();
    _version = widget.versionCheck ?? _createVersionCheck();
    _version?.start();
    unawaited(_initialize());
  }

  /// Una sola vez por página: sirve en la pantalla de bloqueo y dentro de la
  /// app, y no se reinicia al bloquear o desbloquear.
  WebVersionCheck? _createVersionCheck() {
    if (!kIsWeb || !kReleaseMode) return null;
    final platform = createWebVersionPlatform();
    if (platform == null) return null;
    return WebVersionCheck(
      platform: platform,
      compiledBuildId: kWebBuildId,
      compiledLabel: webBuildLabel(kWebVersion, kWebBuildNumber),
      prepareReload: _prepareReload,
      reloadBlocked: _reloadBlocked,
    );
  }

  /// Antes de recargar: escribe ya las lápidas de los borrados con «Deshacer»
  /// que esperan y deja acabar los guardados de los editores (hasta 3 s). Si
  /// algo no acaba, la última comprobación ([_reloadBlocked]) lo ve.
  Future<void> _prepareReload() async {
    final container = _sessionContainer;
    if (container != null) {
      await container
          .read(familyControllerProvider.notifier)
          .flushPendingDeletes()
          .timeout(const Duration(seconds: 3));
    }
    await _pendingWork.settle(const Duration(seconds: 3));
  }

  /// La última comprobación, síncrona: con la sesión abierta, un editor o una
  /// hoja o un diálogo abiertos, o un guardado en curso, impiden recargar. En
  /// la pantalla de bloqueo no hay nada que proteger.
  bool _reloadBlocked() => webReloadBlocked(
    sessionOpen: _gate?.view is WebGateOpen && _sessionContainer != null,
    work: _pendingWork,
    popupOpen: rootNavigatorHasPopup,
    pairingPending: _gate?.enrollmentPending ?? false,
  );

  BaseSyncTransport _network() =>
      _transport ??= createSyncTransport(SyncEndpoint.parse(kSyncHost)!);
  void _cancelNetwork() {
    _transport?.close();
    _transport = null;
  }

  Future<WebGateController> _createGate() async {
    final store = await openVaultStore();
    final vault = VaultService(
      store: store,
      // Forgetting this computer also forgets the dismissed notice.
      onForgotten: () => unawaited(
        widget.preferences
            .remove(kWebSecretsSharedNoticeSeenKey)
            .catchError((Object _) => false),
      ),
      guard: GuardClient(
        base: Uri.parse(kSyncHost),
        send: (method, uri, {body, headers = const {}}) =>
            _network().send(method, uri, body: body, headers: headers),
      ),
      revokeSelf: (v) async {
        final auth = V2Auth(
          syncId: v.header.syncId,
          deviceId: v.header.deviceId,
          credential: decodeBase64Url(v.data['credential'] as String),
        );
        await _network().v2.revoke(auth, auth.deviceId);
      },
    );
    return WebGateController(
      vault: vault,
      platform: createSessionPlatform(),
      transport: () => _network().v2,
      cancelTransport: _cancelNetwork,
      withdrawInvite:
          (inviteId, {required credential, required onAlreadyApproved}) async {
            // Cancellation closes the polling client immediately. Withdrawal gets
            // its own short-lived client, so restart/close cannot abort it.
            final client = createSyncTransport(SyncEndpoint.parse(kSyncHost)!);
            try {
              final result = await client.v2
                  .withdrawInvite(inviteId, credential: credential)
                  .timeout(const Duration(seconds: 2));
              if (result == V2InviteWithdrawal.alreadyApproved) {
                await onAlreadyApproved(client.v2);
              }
              return result;
            } finally {
              client.close();
            }
          },
      createContainer: _createContainer,
      disposeContainer: _disposeContainer,
      candidateChanged: _candidateChanged,
    );
  }

  void _candidateChanged() {
    final c = _sessionContainer;
    if (c != null) {
      unawaited(
        c
            .read(familyControllerProvider.notifier)
            .reloadStoredCandidate()
            .catchError((Object _) {}),
      );
    }
  }

  Future<void> _initialize() async {
    final gate =
        widget.gateFactory?.call(
          _createContainer,
          _disposeContainer,
          _candidateChanged,
        ) ??
        await _createGate();
    if (!mounted) {
      await gate.close();
      return;
    }
    _gate = gate;
    gate.addListener(_changed);
    await gate.initialize();
    if (mounted) setState(() {});
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _disposeContainer() {
    final container = _sessionContainer;
    _sessionContainer = null;
    container?.dispose();
  }

  void _createContainer(WebSyncEngine engine) {
    final gate = _gate!;
    final store = WebFamilyStore(
      gate.vault,
      engine,
      onSaved: () {
        unawaited(engine.requestSync());
      },
    );
    _sessionContainer = ProviderContainer(
      retry: familyRetry,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(widget.preferences),
        deviceKeysStoreProvider.overrideWithValue(
          WebDeviceKeysStore(gate.vault),
        ),
        familyStoreProvider.overrideWithValue(store),
        // A read of the normal controller cannot start a mobile v1/v2 engine.
        syncTransportProvider.overrideWithValue(null),
        syncV2TransportProvider.overrideWithValue(null),
        syncControllerProvider.overrideWith(() => WebSyncController(engine)),
        localRegistryViewProvider.overrideWith((ref) async {
          await ref.watch(familyControllerProvider.future);
          return engine.view;
        }),
        // La capa de pantalla, con la identidad de la web (1.0.6): su id y
        // su persona, no las del móvil que verifica las firmas.
        screenRegistryViewProvider.overrideWith(
          (ref) => ref
              .watch(familyControllerProvider)
              .whenData((_) => engine.screenView),
        ),
        webGateActionsProvider.overrideWithValue(gate),
        webPendingWorkProvider.overrideWithValue(_pendingWork),
        webVersionCheckProvider.overrideWithValue(_version),
        webSyncEngineProvider.overrideWithValue(engine),
      ],
    );
  }

  @override
  void dispose() {
    _gate?.removeListener(_changed);
    unawaited(_gate?.close());
    _disposeContainer();
    _cancelNetwork();
    if (widget.versionCheck == null) _version?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final gate = _gate;
    final session = _sessionContainer;
    // No family ProviderContainer exists outside an unlocked session.
    if (gate?.view is WebGateOpen && session != null) {
      return UncontrolledProviderScope(
        container: session,
        child: RegalosApp(webSession: true, versionCheck: _version),
      );
    }
    return MaterialApp(
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      theme: buildTheme(AccentId.rose.palette, Brightness.light),
      // El teclado del PIN va abajo: el aviso de versión nueva, arriba.
      builder: _version == null
          ? null
          : (context, child) => WebUpdateNoticeLayer(
              check: _version!,
              placement: WebUpdatePlacement.top,
              versionLabel: true,
              child: child ?? const SizedBox.shrink(),
            ),
      home: gate == null
          ? const SizedBox.shrink()
          : WebGate(
              view: gate.view,
              actions: gate,
              onConfirmCode: gate.confirmCode,
              onRejectCode: gate.rejectCode,
              child: const SizedBox.shrink(),
            ),
    );
  }
}
