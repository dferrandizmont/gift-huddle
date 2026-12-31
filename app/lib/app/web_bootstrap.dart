import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb, kReleaseMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/l10n/app_localizations_delegate.dart';
import '../core/prefs/shared_preferences_provider.dart';
import '../core/motion/pop_in.dart';
import '../core/theme/app_theme.dart';
import '../core/theme/accent_palette.dart';
import '../core/theme/regalos_tokens.dart';
import '../core/theme/vispera.dart';
import '../core/sync/envelope.dart';
import '../features/family/application/family_controller.dart';
import '../features/family/application/protection_providers.dart'
    show screenRegistryViewProvider;
import '../features/family/data/device_keys_store.dart';
import '../features/family/data/family_store.dart';
import '../features/settings/application/appearance_provider.dart';
import '../features/sync/application/sync_controller.dart';
import '../features/sync/data/sync_config.dart';
import '../features/sync/data/sync_endpoint.dart';
import '../features/sync/data/sync_routes.dart';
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
import '../features/web_device/presentation/web_gate_parts.dart';
import '../features/web_device/presentation/web_unload_warning.dart';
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

enum _StartupProblem { storageUnavailable, vaultDamaged }

class WebBootstrap extends StatefulWidget {
  const WebBootstrap({
    super.key,
    this.preferences,
    this.gateFactory,
    this.vaultStoreOpener = openVaultStore,
    this.sessionPlatformFactory = createSessionPlatform,
    this.versionCheck,
    this.unloadWarning = warnBeforeUnload,
  });

  /// El aviso del navegador al cerrar la pestaña (en las pruebas, uno falso).
  final WebUnloadWarning unloadWarning;
  final WebGateFactory? gateFactory;
  final Future<VaultStore> Function() vaultStoreOpener;
  final SessionPlatform Function() sessionPlatformFactory;

  /// El avisador de versión nueva. Sin él, la web de producción crea el suyo;
  /// en depuración y en las pruebas no hay ninguno salvo que se inyecte.
  final WebVersionCheck? versionCheck;
  final SharedPreferences? preferences;
  @override
  State<WebBootstrap> createState() => _WebBootstrapState();
}

class _WebBootstrapState extends State<WebBootstrap> {
  SharedPreferences? _loaded;
  SharedPreferences get _preferences => _loaded!;
  WebGateController? _gate;
  _StartupProblem? _startupProblem;
  bool _initializing = false;
  ProviderContainer? _sessionContainer;
  BaseSyncTransport? _transport;
  WebVersionCheck? _version;
  final WebPendingWork _pendingWork = WebPendingWork();
  late final void Function() _stopUnloadWarning;
  @override
  void initState() {
    super.initState();
    // Cerrar la pestaña con un guardado a medias o fallido lo perdería.
    _stopUnloadWarning = widget.unloadWarning(() {
      final engine = _gate?.engine;
      return engine != null &&
          (engine.hasUnstoredChanges || engine.hasFailedLocalSave);
    });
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
    popupOpen: () =>
        _sessionContainer?.read(rootNavigationProvider).hasPopup ?? false,
    pairingPending: _gate?.enrollmentPending ?? false,
  );

  BaseSyncTransport _network() =>
      _transport ??= createSyncTransport(SyncEndpoint.parse(kSyncHost)!);
  void _cancelNetwork() {
    _transport?.close();
    _transport = null;
  }

  Future<WebGateController?> _createGate() async {
    final store = await widget.vaultStoreOpener();
    var handedOff = false;
    try {
      if (!mounted) return null;
      final gate = _buildGate(store);
      handedOff = true;
      return gate;
    } finally {
      if (!handedOff) store.close();
    }
  }

  WebGateController _buildGate(VaultStore store) {
    final vault = VaultService(
      store: store,
      // Forgetting this computer also forgets the dismissed notice.
      onForgotten: () {
        unawaited(
          _preferences
              .remove(kWebSecretsSharedNoticeSeenKey)
              .catchError((Object _) => false),
        );
        unawaited(hideVispera(_preferences).catchError((Object _) {}));
      },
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
      openBrowserStore: kIsWeb && widget.vaultStoreOpener == openVaultStore
          ? openVaultStore
          : null,
      platform: widget.sessionPlatformFactory(),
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
      engineStateChanged: () =>
          _sessionContainer?.invalidate(webDeviceStateProvider),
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
    if (_initializing) return;
    setState(() => _initializing = true);
    _StartupProblem? problem;
    try {
      final preferences =
          widget.preferences ?? await SharedPreferences.getInstance();
      if (!mounted) return;
      _loaded = preferences;
      SyncRoutes.useStore(PrefsSyncRouteStore(preferences));
      final gate =
          widget.gateFactory?.call(
            _createContainer,
            _disposeContainer,
            _candidateChanged,
          ) ??
          await _createGate();
      if (gate == null) return;
      if (!mounted) {
        await _closeGate(gate);
        return;
      }
      _gate = gate;
      gate.addListener(_changed);
      await gate.initialize();
    } on Object catch (error) {
      // Avoid recording the box, queue or any browser-provided error text.
      final gate = _gate;
      final operation = gate == null ? 'opening' : 'reading';
      debugPrint(
        'Web vault startup failed while $operation (${error.runtimeType}).',
      );
      problem = error is VaultStoreFormatException
          ? _StartupProblem.vaultDamaged
          : _StartupProblem.storageUnavailable;
      _gate = null;
      if (gate != null) unawaited(_closeGate(gate));
    } finally {
      _initializing = false;
      if (mounted) setState(() => _startupProblem = problem);
    }
  }

  Future<void> _closeGate(WebGateController gate) async {
    gate.removeListener(_changed);
    try {
      final closing = gate.close();
      // Release IndexedDB before the next attempt can open it.
      final store = gate.vault.store;
      store.close();
      try {
        await closing;
      } finally {
        if (!identical(store, gate.vault.store)) gate.vault.store.close();
      }
    } on Object catch (error) {
      debugPrint('Web vault startup cleanup failed (${error.runtimeType}).');
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// Releases a container whose disposal is waiting for a frame.
  VoidCallback? _releasePending;

  /// The session is already covered and its vault closed when this runs, and
  /// the container goes at once, except when a press or a key set the lock off:
  /// that click may still reach the old widgets, and an old `onTap` reading a
  /// disposed container leaves Flutter web deaf to clicks while accessibility
  /// is on. Then it goes when the next frame has unmounted them, or after half
  /// a second without one. Any later call releases it first.
  void _disposeContainer({bool now = false}) {
    _releasePending?.call();
    final container = _sessionContainer;
    _sessionContainer = null;
    if (container == null) return;
    // This also discards dormant web forms from editors that already closed.
    FocusManager.instance.primaryFocus?.unfocus();
    TextInput.finishAutofillContext(shouldSave: false);
    final binding = WidgetsBinding.instance;
    if (now ||
        !binding.framesEnabled ||
        !(_gate?.session.lockingOnInput ?? false)) {
      container.dispose();
      return;
    }
    Timer? fallback;
    late final VoidCallback release;
    release = () {
      if (!identical(_releasePending, release)) return;
      _releasePending = null;
      fallback?.cancel();
      container.dispose();
    };
    _releasePending = release;
    fallback = Timer(const Duration(milliseconds: 500), release);
    binding.addPostFrameCallback((_) => release());
    binding.ensureVisualUpdate();
  }

  void _createContainer(WebSyncEngine engine) {
    _releasePending?.call();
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
        sharedPreferencesProvider.overrideWithValue(_preferences),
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
    _stopUnloadWarning();
    final gate = _gate;
    _gate = null;
    if (gate != null) unawaited(_closeGate(gate));
    _disposeContainer(now: true);
    _cancelNetwork();
    if (widget.versionCheck == null) _version?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final gate = _gate;
    final problem = _startupProblem;
    final session = _sessionContainer;
    // No family ProviderContainer exists outside an unlocked session.
    if (gate?.view is WebGateOpen && session != null) {
      return UncontrolledProviderScope(
        key: ObjectKey(session),
        container: session,
        child: RegalosApp(webSession: true, versionCheck: _version),
      );
    }
    // Antes de abrir la sesión no se conoce la apariencia elegida en la
    // familia: la puerta va en su color y sigue al sistema, como la app recién
    // instalada. Solo «Víspera», que es de este navegador, se respeta aquí.
    final stored = switch (_loaded) {
      final prefs? => readAppearance(prefs),
      null => null,
    };
    final vispera = stored?.vispera ?? false;
    final accent = vispera ? kVisperaAccent : AccentId.rose.palette;
    return MaterialApp(
      // El nombre de la marca no se traduce: así `document.title` lo lleva
      // desde el primer fotograma, antes de que carguen los textos.
      title: 'Gift Huddle',
      localizationsDelegates: const [
        RegalosLocalizationsDelegate(),
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      theme: buildTheme(accent, Brightness.light),
      darkTheme: buildTheme(accent, Brightness.dark),
      themeMode: vispera ? stored!.themeMode : ThemeMode.system,
      // El teclado del PIN va abajo: el aviso de versión nueva, arriba.
      builder: _version == null
          ? null
          : (context, child) => WebUpdateNoticeLayer(
              check: _version!,
              placement: WebUpdatePlacement.top,
              versionLabel: true,
              child: child ?? const SizedBox.shrink(),
            ),
      home: problem != null
          ? _StartupProblemPane(
              problem: problem,
              retrying: _initializing,
              onRetry: _initialize,
            )
          : gate == null
          ? const SizedBox.shrink()
          : WebGate(
              view: gate.view,
              actions: gate,
              onConfirmCode: gate.confirmCode,
              onRejectCode: gate.rejectCode,
              familyAccess: gate.familyAccess,
              child: const SizedBox.shrink(),
            ),
    );
  }
}

/// La pantalla de cuando el almacén del navegador no se abre o no se lee: el
/// mismo hueco que la puerta, con un título, lo que pasa con los datos y el
/// botón para reintentar. Entra con un rebote pequeño (solo un fundido con
/// «Reducir movimiento»).
class _StartupProblemPane extends StatelessWidget {
  const _StartupProblemPane({
    required this.problem,
    required this.retrying,
    required this.onRetry,
  });

  final _StartupProblem problem;
  final bool retrying;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final t = RegalosTokens.of(context);
    final damaged = problem == _StartupProblem.vaultDamaged;
    return Material(
      type: MaterialType.transparency,
      child: WebGatePane(
        children: [
          PopIn(
            from: 0.97,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  liveRegion: true,
                  child: WebGateHeading(
                    title: damaged
                        ? l10n.webGateDamagedTitle
                        : l10n.webGateStorageUnavailable,
                    body: damaged
                        ? l10n.webGateStartupDamagedBody
                        : l10n.webGateStorageUnavailableBody,
                  ),
                ),
                const SizedBox(height: 24),
                FilledButton(
                  onPressed: retrying ? null : onRetry,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (retrying) ...[
                        SizedBox.square(
                          dimension: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.9,
                            color: DefaultTextStyle.of(context).style.color,
                            backgroundColor: t.track,
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Flexible(
                        child: Text(
                          l10n.webGateRetry,
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
