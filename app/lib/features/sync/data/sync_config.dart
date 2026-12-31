import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'sync_endpoint.dart';
import 'sync_routes.dart';
import 'sync_request_limits.dart';
import 'sync_transport_factory.dart';
import 'sync_transport.dart';
import 'sync_transport_common.dart';
import 'sync_transport_v2.dart';

export 'sync_endpoint.dart'
    show
        kDefaultInvitationOrigin,
        kDefaultSyncHost,
        kInvitationOrigin,
        kSyncHost,
        kSyncHosts;
export 'sync_routes.dart' show kSyncBlockedHintAfter;

/// Tiempos de la sincronización. Las pruebas los acortan.
class SyncTiming {
  /// Crea los tiempos.
  const SyncTiming({
    this.debounce = const Duration(seconds: 2),
    this.firstDebounce,
    this.firstDebounceEvery = const Duration(seconds: 10),
    this.backoff = const [
      Duration(seconds: 5),
      Duration(seconds: 15),
      Duration(seconds: 45),
      Duration(minutes: 2),
      Duration(minutes: 5),
    ],
    this.watchBackoff = const [
      Duration(seconds: 1),
      Duration(seconds: 2),
      Duration(seconds: 5),
      Duration(seconds: 15),
      Duration(seconds: 30),
    ],
    this.watchStableAfter = const Duration(seconds: 30),
    this.watchPollIntervals = const [
      Duration(seconds: 45),
      Duration(seconds: 90),
      Duration(minutes: 3),
    ],
    this.eraseRemoteTimeout = const Duration(seconds: 10),
    this.migrationPoll = const Duration(seconds: 20),
    this.capabilityWaitPoll = const Duration(minutes: 5),
    this.invitePoll = const Duration(seconds: 1),
    this.inviteHostPoll = const Duration(seconds: 1),
    this.inviteTimeout = const Duration(minutes: 10),
    this.maxConflicts = 3,
    this.peerPoll = const Duration(seconds: 12),
    this.peerPollFor = const Duration(minutes: 10),
    this.peerWait = const Duration(days: 3),
    this.removalFlush = const Duration(seconds: 20),
    this.delayMigration = Future<void>.delayed,
  });

  /// How long the last changes of a group may take to go out before it is
  /// removed: what a request is given. Past it nothing is deleted.
  final Duration removalFlush;

  /// Espera tras un cambio local para agrupar varios en una sola subida.
  final Duration debounce;

  /// A shorter wait for an edit on its own, so that it reaches the other
  /// phones sooner. A second edit within it goes back to [debounce], and so do
  /// the ones that follow for [firstDebounceEvery], to keep several quick
  /// edits in one or two uploads. Without it every edit waits [debounce].
  final Duration? firstDebounce;

  /// The least time between two uploads with [firstDebounce].
  final Duration firstDebounceEvery;

  /// Esperas crecientes entre reintentos cuando falla la red; la última se
  /// repite.
  final List<Duration> backoff;

  /// Esperas entre intentos de reabrir el WebSocket si se corta. Más cortas
  /// que [backoff]: es la vía por la que llegan los cambios del otro móvil y
  /// reconectar no cuesta nada. Se reinician con el primer aviso que llega o
  /// si la conexión ha durado [watchStableAfter].
  final List<Duration> watchBackoff;

  /// How long a WebSocket must stay open to be a good connection. One that
  /// opens and drops at once keeps the growing waits of [watchBackoff]: each
  /// new connection asks for a whole round.
  final Duration watchStableAfter;

  /// Conditional HTTP checks while a shared list has no live connection.
  final List<Duration> watchPollIntervals;

  /// Total time allowed for remote departure before erasing this phone.
  final Duration eraseRemoteTimeout;

  /// Follow a pending migration if a version event is missed.
  final Duration migrationPoll;

  /// Follow capability announcements if a version event is missed.
  final Duration capabilityWaitPoll;

  /// Cada cuánto pregunta por el código y la aprobación quien entra con una
  /// invitación v2, con la pantalla abierta: entre esto y el doble, al azar.
  /// El Worker admite 30 peticiones públicas por minuto e invitación;
  /// `InvitePollPacer` no deja pasar de 25 en 60 s y obedece los 429.
  final Duration invitePoll;

  /// Cada cuánto mira quien invita (v2) si ya le han respondido: entre esto
  /// y el doble, al azar, mientras su pantalla está abierta. Cuenta en las
  /// 120 por minuto de la credencial y de la IP en las rutas de invitación.
  final Duration inviteHostPoll;

  /// Cuánto espera quien entra a que lo aprueben.
  final Duration inviteTimeout;

  /// Reintentos seguidos tras un `409` antes de dejarlo para luego.
  final int maxConflicts;

  /// Cada cuánto mira, tras enseñar el QR de emparejar, si el otro móvil ya
  /// ha subido su primera copia (el QR no avisa de que lo han leído).
  final Duration peerPoll;

  /// Cuánto dura ese sondeo desde que se enseñó el QR. Después solo mira al
  /// arrancar, al volver a la app y tras un cambio local.
  final Duration peerPollFor;

  /// Cuánto sigue mirando desde que se enseñó el QR. Pasado ese plazo sin
  /// que nadie entre, vuelve a no hablar con el servidor.
  final Duration peerWait;

  /// Waits between two steps of the preparation of RG 4.
  final Future<void> Function(Duration) delayMigration;

  /// La espera antes de reabrir el WebSocket tras [failures] cortes seguidos
  /// (empezando en 1).
  Duration watchBackoffFor(int failures) {
    if (watchBackoff.isEmpty) {
      return Duration.zero;
    }
    final i = (failures - 1).clamp(0, watchBackoff.length - 1);
    return watchBackoff[i];
  }

  /// La espera del intento [failures] (empezando en 1).
  Duration backoffFor(int failures) {
    if (backoff.isEmpty) {
      return Duration.zero;
    }
    final i = (failures - 1).clamp(0, backoff.length - 1);
    return backoff[i];
  }
}

/// Servidor configurado (cadena vacía si no hay). Las pruebas lo sustituyen.
final syncHostProvider = Provider<String>((ref) => kSyncHost);

/// A dónde apunta la sincronización, o `null` si no está configurada o el
/// valor no vale.
final invitationOriginProvider = Provider<String>((ref) => kInvitationOrigin);

final syncEndpointProvider = Provider<SyncEndpoint?>(
  (ref) => SyncEndpoint.parse(
    ref.watch(syncHostProvider),
    invitationOrigin: ref.watch(invitationOriginProvider),
  ),
);

/// Cliente del servidor, o `null` sin servidor configurado. Las pruebas lo
/// sustituyen por el servidor falso.
final syncTransportProvider = Provider<SyncTransport?>((ref) {
  final endpoint = ref.watch(syncEndpointProvider);
  if (endpoint == null) {
    return null;
  }
  final transport = createSyncTransport(endpoint);
  ref.onDispose(transport.close);
  return transport;
});

/// Cliente de la API v2 (ADR 0004), o `null` sin servidor. Va sobre el mismo
/// transporte que v1; las pruebas lo sustituyen por el Worker falso.
final syncV2TransportProvider = Provider<SyncV2Transport?>((ref) {
  final transport = ref.watch(syncTransportProvider);
  if (transport is! BaseSyncTransport) return null;
  if (kIsWeb) return transport.v2;
  return ref.watch(syncRequestLimitsProvider).wrap(transport.v2);
});

/// Tiempos de la sincronización.
final syncTimingProvider = Provider<SyncTiming>(
  (ref) => const SyncTiming(firstDebounce: Duration(milliseconds: 600)),
);

/// Si conviene decir que quizá el operador bloquea el servicio: no se ha
/// podido conectar con ningún host [kSyncBlockedHintAfter] veces seguidas
/// (`sync_routes.dart`). Sin servidor, false.
final syncLikelyBlockedProvider = StreamProvider<bool>((ref) {
  final endpoint = ref.watch(syncEndpointProvider);
  if (endpoint == null) return Stream.value(false);
  return SyncRoutes.shared(endpoint.routes).watchBlocked();
});
