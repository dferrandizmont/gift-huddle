import 'dart:async';
import 'dart:math' show max;
import 'dart:typed_data';

import '../../../core/sync/access_policy.dart';
import '../../../core/sync/common_envelope_v4.dart';
import '../../../core/sync/device_keys.dart';
import '../../../core/sync/device_registry.dart';
import '../../../core/sync/envelope.dart';
import '../../../core/sync/envelope.dart' as envelope;
import '../../../core/sync/family_candidate.dart';
import '../../../core/sync/family_doc.dart';
import '../../../core/sync/family_envelope.dart';
import '../../../core/sync/family_key_bundle.dart';
import '../../../core/sync/hlc.dart';
import '../../../core/sync/key_bundle.dart';
import '../../../core/sync/legacy_contribution.dart';
import '../../../core/sync/model.dart';
import '../../../core/sync/pairing_v2.dart' show syncProtocolOf;
import '../../../core/sync/person_view.dart';
import '../../../core/sync/protected_doc.dart';
import '../../../core/sync/protected_envelope.dart';
import '../../../core/sync/wish.dart';
import '../../../core/sync/wish_author.dart';
import '../../../core/sync/wish_boundary.dart';
import '../../../core/sync/wish_plan.dart';
import '../../sync/application/common_v2.dart';
import '../../sync/application/common_v2_cutover.dart';
import '../../sync/application/sync_v2_engine.dart' show V2RollbackException;
import '../../sync/data/sync_transport.dart';
import '../../sync/data/sync_transport_v2.dart';
import '../data/vault_store.dart';
import 'legacy_queue_migration.dart';
import 'pending_queue.dart';
import 'vault_service.dart';
import 'web_common.dart';
import 'web_gift_move.dart';
import 'web_secrets.dart';

/// The web's inbox history in the vault (1.0.6, ADR 0009): per person, the
/// inbox slots it sealed (epoch, revision and the queue entries inside).
const String kWebInboxField = 'webInbox';

/// Whether the user explicitly accepted the RG 4 privacy notice on this web
/// before announcing `commonFormat: 4` (ADR 0011). Independent of surprises.
const String kWebRg4PrivacyAcceptedField = 'rg4PrivacyNoticeAccepted';

const String _retiredWebsField = 'retiredWebs';

/// Monotonic revision of the signed pre-cutover [LegacyInventory] uploaded by
/// this web.
const String kWebMigrationInventoryRevisionField = 'migrationInventoryRev';
const String _webMigrationContributionField = 'migrationContribution';

/// The people of all the records of each phone that vouched [screen]'s own
/// record (the web's current one) while that phone was of the web's person
/// (final review, M1). If the phone that connected the web later changes
/// person, its screen layer hides the old and the new person while the change
/// waits; the web cannot change person, so it hides them too. A phone of
/// another person that vouched the web (an older flow) adds nothing.
Set<String> webPhonePeople(DeviceRegistry registry, RegistryView screen) {
  final phones = <String>{
    for (final record in _webVoucherRecords(registry, screen.self))
      record.deviceId,
  };
  return {
    for (final r in registry.records)
      if (phones.contains(r.deviceId) && r.personId != null) r.personId!,
  };
}

Iterable<DeviceRecord> _webVoucherRecords(
  DeviceRegistry registry,
  KnownDevice web,
) sync* {
  if (web.kind != DeviceKind.web || web.personId == null) return;
  for (final vouch in registry.vouches) {
    if (vouch.recordDigest != web.recordDigest) continue;
    if (registry.recordByDigest(vouch.byRecord) case final phone?
        when phone.kind == DeviceKind.mobile &&
            phone.personId == web.personId &&
            phone.deviceId != web.deviceId) {
      yield phone;
    }
  }
}

bool _webVoucherIsPending(
  V2Snapshot snap,
  DeviceRegistry registry,
  RegistryView root,
  KnownDevice web,
) => _webVoucherRecords(registry, web).any((phone) {
  final current = root.device(phone.deviceId);
  return current != null &&
      activeCredential(snap.devices, phone.deviceId)?.role == 'device' &&
      constantTimeEquals(current.signingKey, phone.keys.signing) &&
      (current.deviceId == root.me
          ? !root.selfApproved
          : root.member(current.deviceId) == null);
});

/// Inbox slots one web may hold at once (`V2_MAX_WEB_SLOTS`).
const int kMaxWebInboxSlots = 8;

/// The last inbox revision the web sealed per person, kept after the
/// history empties (security review, B7): a clock going back never seals
/// below a phone's mark.
const String kWebInboxRevisionField = 'webInboxRevision';

/// How long an inbox the Worker refused (cap, size, renewal, an old Worker)
/// waits before the web tries it again (security review, M3).
const Duration kWebInboxHold = Duration(minutes: 10);

/// Product operations unavailable to a restricted web identity.
class WebOperationException implements Exception {
  const WebOperationException(this.operation);
  final String operation;
  @override
  String toString() => 'WebOperationException($operation)';
}

Map<String, Object?> snapshotJson(V2Snapshot s) => {
  'version': s.version,
  'common': encodeBase64Url(s.common),
  'registry': s.registry,
  'keyPackages': s.keyPackages,
  'slots': [
    for (final r in s.slots)
      {'personId': r.personId, 'deviceId': r.deviceId, 'version': r.version},
  ],
  'devices': [
    for (final d in s.devices)
      {'deviceId': d.deviceId, 'revoked': d.revoked, 'role': d.role},
  ],
};

Map<String, Object?> rootJson(RegistryAnchor r) => {
  'deviceId': r.deviceId,
  'signingKey': encodeBase64Url(r.signingKey),
};

List<RegistryAnchor> pinnedRoots(Object? value) => [
  for (final r in value as List)
    RegistryAnchor(
      deviceId: (r as Map)['deviceId'] as String,
      signingKey: decodeBase64Url(r['signingKey'] as String),
    ),
];

/// Exactly the fields written by one action; preserves their original HLCs.
FamilyDoc webDelta(FamilyDoc before, FamilyDoc after) {
  if (before.listId != after.listId) {
    throw const WebOperationException('replaceFamily');
  }
  return FamilyDoc(
    listId: before.listId,
    collections: {
      for (final c in after.collections.entries)
        c.key: {
          for (final r in c.value.values)
            if (r.fields.entries.any(
              (f) => !_same(before.record(c.key, r.id)?.field(f.key), f.value),
            ))
              r.id: SyncRecord(
                id: r.id,
                fields: {
                  for (final f in r.fields.entries)
                    if (!_same(
                      before.record(c.key, r.id)?.field(f.key),
                      f.value,
                    ))
                      f.key: f.value,
                },
              ),
        },
    },
  );
}

bool _same(FieldValue? a, FieldValue b) =>
    a != null &&
    a.stamp == b.stamp &&
    canonicalJsonOf(a.value) == canonicalJsonOf(b.value);

/// The single ADR 0003 §4 publication predicate. Checks historical, proposed
/// and merged recipients even when an unrelated field is the only edit.
bool webEntryAllowed(
  FamilyDoc before,
  PendingEntry entry,
  Set<String> blocked,
) {
  // A private scope change (wish plans, ADR 0010) is never a public write.
  if (entry.kind == PendingKind.privateScope) return false;
  final result = before.merge(entry.delta);
  for (final r
      in entry.delta.collections[Collections.gifts]?.values ?? <SyncRecord>[]) {
    final people = <Object?>{
      ...?entry.giftPeople[r.id],
      before.record(Collections.gifts, r.id)?['recipientId'],
      r['recipientId'],
      result.record(Collections.gifts, r.id)?['recipientId'],
    };
    for (final person in people.whereType<String>().where(blocked.contains)) {
      // A recipient cascade can scrub that person's public gift in place.
      if (!r.isDeleted ||
          r.hasTombstoneContent ||
          entry.delta.record(Collections.recipients, person)?.isDeleted !=
              true) {
        return false;
      }
    }
  }
  return true;
}

enum WebSyncStatus { pending, confirmed, disconnected }

/// Family access after the PIN has opened the vault.
enum WebFamilyAccess { legacy, checking, open, noPerson, revoked, rePair }

/// What a confirmed engine is doing with the network right now. Read-only
/// hint for the status line; it never feeds publication decisions.
enum WebSyncActivity {
  /// Nothing waits to be published and the connection looks fine.
  idle,

  /// A publication is running or admitted entries are not confirmed yet.
  uploading,

  /// A network failure or a dropped socket is being retried.
  offline,
}

/// Restricted v2 engine. Its only publication call is PUT S/common. All
/// Network operations share a queue; undo registration uses the vault lock.
/// Session cancellation invalidates every awaited callback.
class WebSyncEngine {
  WebSyncEngine({
    required this.transport,
    required this.vault,
    required this.queue,
    this.onChanged,
    this.onDisconnected,
    this.onError,
    DateTime Function()? now,
    this.commonV2Ready = kCommonV2Ready,
    this.rg4Ready = true,
    this.refreshInterval = const Duration(seconds: 60),
    bool Function()? isVisible,
  }) : now = now ?? DateTime.now,
       isVisible = isVisible ?? (() => true);
  final DateTime Function() now;
  final bool Function() isVisible;

  /// Backup check after a successful sync, only while the tab is visible.
  final Duration refreshInterval;

  /// ADR 0005, B4/B5: with it this web announces that it reads and writes
  /// the common format 2. Following a cut never depends on it (the mark in
  /// the vault does).
  final bool commonV2Ready;

  /// ADR 0011: when true and [rg4PrivacyNoticeAccepted] is true, this web
  /// announces `commonFormat: 4` before the cutover. Following a cut to RG 4
  /// never depends on it.
  final bool rg4Ready;

  /// What happened to the remote common in format 2 or RG 4 on the last read;
  /// null before the cut in format 1. Read-only hint: anything but
  /// [RemoteCommonStatus.opened] retains the queue.
  RemoteCommonStatus? commonStatus;

  /// Whether this web is currently operating in RG 4 (cutover completed or
  /// installed directly in RG 4).
  bool _isCommonV4 = false;
  bool get isCommonV4 =>
      _isCommonV4 ||
      (vault.status == VaultStatus.open &&
          webCommonFloor(vault.opened.data) == kCommonEnvelopeV4Version);

  WebFamilyAccess _rg4Access = WebFamilyAccess.checking;
  WebFamilyAccess get familyAccess {
    if (!isCommonV4) return WebFamilyAccess.legacy;
    if (_rg4Access == WebFamilyAccess.open &&
        (personView?.canWrite != true ||
            personView?.personId != _rg4Identity?.personId)) {
      return WebFamilyAccess.checking;
    }
    return _rg4Access;
  }

  bool _ownChangesUnconfirmed = false;
  bool get ownChangesUnconfirmed => isCommonV4 && _ownChangesUnconfirmed;

  /// Fixed key mode once in RG 4 (`simple` or `epoch`), null before RG 4.
  CommonKeyMode? _commonMode;
  CommonKeyMode? get commonMode => _commonMode;

  /// Authoritative [PersonView] for the current RG 4 session (ADR 0011). Null
  /// before RG 4 or before the first candidate is constructed.
  PersonView? personView;

  /// Latest verified [PersonViewIdentity] computed from the own-phone root in
  /// RG 4.
  PersonViewIdentity? _rg4Identity;

  /// Whether the user has accepted the RG 4 privacy notice on this web
  /// (required before announcing capability 4, independent of surprises).
  bool get rg4PrivacyNoticeAccepted =>
      vault.status == VaultStatus.open &&
      vault.opened.data[kWebRg4PrivacyAcceptedField] == true;

  /// Whether the RG 4 privacy notice still needs acceptance before this web
  /// can announce capability 4.
  bool get rg4PrivacyNoticeRequired =>
      (rg4Ready || isCommonV4) && !rg4PrivacyNoticeAccepted;

  /// Persists explicit acceptance of the RG 4 privacy notice in the encrypted
  /// vault so the next sync announces `commonFormat: 4` (ADR 0011).
  Future<void> acceptRg4PrivacyNotice() => _serial((g) async {
    final data = vault.opened.data;
    if (data[kWebRg4PrivacyAcceptedField] == true) return;
    await vault.saveData({...data, kWebRg4PrivacyAcceptedField: true});
    _check(g);
    onChanged?.call();
  });

  /// A v4 package did not fit in the keyring (hard limit).
  bool commonKeyringFull = false;

  /// The candidate this web may seal with (see [webSealingCandidate]).
  FamilyCandidate? _sealing;

  /// After a format 2 or RG 4 epoch cut, changes wait encrypted in the queue
  /// until the key, confirmation and distribution are present. In RG 4 simple
  /// mode, sealing only requires the opened common.
  bool get commonHeld =>
      commonStatus != null &&
      !(_isCommonV4 &&
          _commonMode == CommonKeyMode.simple &&
          commonStatus == RemoteCommonStatus.opened) &&
      _sealing == null;
  final SyncV2Transport transport;
  final VaultService vault;
  final PendingQueue queue;
  final void Function()? onChanged, onDisconnected;
  final void Function(Object)? onError;
  FamilyDoc? candidate;
  FamilyDoc? _publicationCandidate;
  bool _needsWishRepair = false;
  RegistryView? view;

  /// The registry seen as this web (its own id and person), for the screen
  /// layer only: [view] is anchored at the phone that verifies signatures,
  /// so its `accompanied` and `myPerson` are the phone's, not the web's.
  /// Null while it cannot be read (then the web hides its own person).
  RegistryView? screenView;

  /// The people of every record of the phone that vouched this web's current
  /// record while it was of the web's person (final review, M1): if that
  /// phone changes person, the web follows the screen layer of the phone and
  /// hides both. See [webPhonePeople].
  Set<String> phonePeople = const {};

  /// The people whose gifts this web never paints: its own (screen layer,
  /// [screenView]) and [phonePeople].
  Set<String> get screenHiddenPeople => isCommonV4
      ? personView?.ownPeople ?? phonePeople
      : {
          ...ownHiddenPeople(
            view: screenView,
            selfRecipientId: vault.opened.data['personId'] as String?,
            paired: true,
          ),
          ...webPairingHistory(vault.opened.data),
          ...phonePeople,
        };

  /// Session-only surprise keys, slots and opened scopes (1.0.6, ADR 0009).
  final WebSecrets secrets = WebSecrets();

  /// Whether surprises are open in this session (idle lock at 5 minutes).
  bool get secretsOpen => secrets.isOpen;

  /// Gifts with changes waiting in an inbox for the owner's phone
  /// («Pendiente de tu móvil»).
  Set<String> pendingSecretGiftIds = const {};

  /// Inbox changes that wait because the surprises are not open now (no
  /// keys, or the web's phone is not there).
  int heldSecretCount = 0;

  /// Inbox changes dropped because their gift no longer exists, or because
  /// the phone rejected the whole inbox they were in.
  int discardedSecretCount = 0;

  /// Wish plans that wait in the queue because another phone of the family
  /// does not understand them yet (ADR 0010, A1): «update the other phones».
  int get heldPlanCount => _heldPlans.values.fold(0, (n, c) => n + c);

  /// People whose wish plans wait for the other phones to update.
  Set<String> get heldPlanPeople => {
    for (final e in _heldPlans.entries)
      if (e.value > 0) e.key,
  };

  final Map<String, int> _heldPlans = {};

  Map<String, List<PendingEntry>> _inbox = const {};

  /// Wish plans with changes waiting in an inbox for the owner's phone
  /// (ADR 0010).
  Set<String> pendingPlanIds = const {};

  /// The public common as this web sees it: the saved one with the public
  /// actions waiting in the queue. Never holds opened secrets, wish plans or
  /// inbox changes; its newest stamp is the public clock ([publicStamp]).
  FamilyDoc? _commonDoc;

  /// Inboxes the Worker refused, until when they wait (M3). The common
  /// keeps publishing meanwhile.
  final Map<String, DateTime> _inboxHeld = {};

  /// People whose inbox the Worker refused in this session.
  Set<String> get heldInboxPeople => {
    for (final e in _inboxHeld.entries)
      if (now().isBefore(e.value)) e.key,
  };
  WebSyncStatus status = WebSyncStatus.pending;
  int setAsideCount = 0;
  int rejectedSecretRecipientDeletes = 0;
  List<String> rejectedDevicePersonNames = const [];
  bool get hasRoots => (vault.opened.data['roots'] as List).isNotEmpty;
  int version = 0;
  int _generation = 0;
  ({
    int generation,
    String syncId,
    String deviceId,
    String credential,
    String record,
    int version,
    String entries,
  })?
  _confirmedMigrationInventory;
  int _watchGeneration = 0;
  bool _stopped = false;
  bool _started = false;
  Future<void> _tail = Future.value();
  StreamSubscription<SyncEvent>? _socket;
  Timer? _retry;
  Timer? _syncRetry;
  DateTime? _notBefore;
  DateTime? _serverNotBefore;
  bool _networkBackoff = false;
  bool _handlingOnline = false;
  Timer? _refresh;
  int _syncRequests = 0;
  int _syncing = 0;
  Timer? _undoDeadline;
  int _failures = 0;
  int _socketFailures = 0;

  /// When the current socket opened, and how long it must last to be a good
  /// one. One that drops sooner keeps the growing waits: every new connection
  /// asks for a read.
  DateTime? _socketOpenAt;
  static const _socketStableAfter = Duration(seconds: 30);
  int _undoRevision = 0;
  bool _uploading = false, _syncOffline = false, _socketDown = false;

  /// Network activity for the status line; [onChanged] fires when it changes.
  WebSyncActivity get activity => _syncOffline || _socketDown
      ? WebSyncActivity.offline
      : _uploading
      ? WebSyncActivity.uploading
      : WebSyncActivity.idle;

  void _flag({bool? uploading, bool? syncOffline, bool? socketDown}) {
    final before = activity;
    _uploading = uploading ?? _uploading;
    _syncOffline = syncOffline ?? _syncOffline;
    _socketDown = socketDown ?? _socketDown;
    if (!_stopped && before != activity) onChanged?.call();
  }

  V2Auth get auth => V2Auth(
    syncId: vault.opened.header.syncId,
    deviceId: vault.opened.header.deviceId,
    credential: decodeBase64Url(vault.opened.data['credential'] as String),
  );
  String get listId => vault.opened.data['listId'] as String;
  void _check(int generation) {
    if (_stopped || generation != _generation) {
      throw StateError('Web session invalidated');
    }
    vault.opened;
  }

  Future<T> _serial<T>(Future<T> Function(int) action) {
    final g = _generation;
    final result = _tail.then((_) {
      _check(g);
      return action(g);
    });
    _tail = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  Future<void> start() async {
    if (_started || _stopped) return;
    _started = true;
    try {
      await requestSync();
    } finally {
      if (!_stopped) _watch();
    }
  }

  /// A suspended browser can lose notifications without a close event. Read
  /// on return (respecting backoff) and replace the potentially stale connection.
  Future<void> resume() async {
    if (!_started || _stopped || !isVisible()) return;
    final watchGeneration = ++_watchGeneration;
    _retry?.cancel();
    _retry = null;
    // Somebody is looking: the longest wait is not for them.
    _socketFailures = 0;
    final socket = _socket;
    _socket = null;
    await socket?.cancel();
    if (_stopped || !isVisible() || watchGeneration != _watchGeneration) return;
    _watch(syncOnOpen: false);
    await requestSync();
  }

  /// A browser network recovery invalidates only local network backoff.
  void online() {
    if (!_started || _stopped || !isVisible() || _handlingOnline) return;
    _handlingOnline = true;
    _clearNetworkBackoff();
    _socketFailures = 0;
    if (_retry != null) {
      _retry!.cancel();
      _retry = null;
      _watch(syncOnOpen: false);
    }
    unawaited(
      requestSync()
          .catchError((Object _) {})
          .whenComplete(() => _handlingOnline = false),
    );
  }

  bool _clearNetworkBackoff() {
    if (!_networkBackoff) return false;
    _failures = 0;
    _notBefore = null;
    _networkBackoff = false;
    _syncRetry?.cancel();
    _syncRetry = null;
    return true;
  }

  /// Closing the subscription also cancels transport pings and their deadline.
  /// Keep the session open: its existing five-minute hidden lock still applies.
  void suspend() {
    _watchGeneration++;
    _retry?.cancel();
    _retry = null;
    _syncRetry?.cancel();
    _syncRetry = null;
    _refresh?.cancel();
    _refresh = null;
    final socket = _socket;
    _socket = null;
    unawaited(socket?.cancel());
  }

  /// Used by edits/socket notifications. A network cut retains the encrypted
  /// action and retries with bounded backoff; Retry-After is a lower bound.
  Future<void> requestSync() async {
    if (_stopped || !isVisible() || _deferSync()) return;
    _refresh?.cancel();
    _refresh = null;
    _syncRetry?.cancel();
    _syncRetry = null;
    _syncRequests++;
    var refreshed = false;
    try {
      await sync();
      refreshed = true;
    } catch (e) {
      if (_stopped) return;
      onError?.call(e);
    } finally {
      _syncRequests--;
      if (refreshed) _scheduleRefresh();
    }
  }

  bool _deferSync() {
    final deadline = _deadline;
    if (deadline == null || !now().isBefore(deadline)) return false;
    _armSyncRetry();
    return true;
  }

  DateTime? get _deadline {
    final local = _notBefore;
    final server = _serverNotBefore;
    if (local == null) return server;
    if (server == null || local.isAfter(server)) return local;
    return server;
  }

  void _armSyncRetry() {
    if (_stopped || !isVisible() || _syncRetry != null) return;
    final delay = _deadline!.difference(now());
    _syncRetry = Timer(delay.isNegative ? Duration.zero : delay, () {
      _syncRetry = null;
      unawaited(requestSync());
    });
  }

  void _scheduleSyncRetry(Object e) {
    if (_stopped) return;
    if (e is SyncTransportException && e.failure == SyncFailure.network) {
      _flag(syncOffline: true);
    }
    if (e is! SyncTransportException ||
        !{
          SyncFailure.network,
          SyncFailure.server,
          SyncFailure.rateLimited,
        }.contains(e.failure)) {
      return;
    }
    var delay = Duration(
      seconds: [5, 15, 45, 120, 300][(_failures++).clamp(0, 4)],
    );
    _notBefore = now().add(delay);
    _networkBackoff = e.failure == SyncFailure.network;
    if (e.retryAfter != null) {
      final deadline = now().add(e.retryAfter!);
      if (_serverNotBefore == null || deadline.isAfter(_serverNotBefore!)) {
        _serverNotBefore = deadline;
      }
    }
    _syncRetry?.cancel();
    _syncRetry = null;
    _armSyncRetry();
  }

  void _scheduleRefresh() {
    if (!_started ||
        _stopped ||
        !isVisible() ||
        _syncRequests != 0 ||
        _syncing != 0 ||
        _syncRetry != null) {
      return;
    }
    _refresh?.cancel();
    _refresh = Timer(refreshInterval, () {
      _refresh = null;
      // A direct/manual sync also uses the serial queue. Never add a backup
      // read behind it, or perform background reads while the tab is hidden.
      if (_syncing == 0) unawaited(requestSync());
    });
  }

  void stop() {
    _stopped = true;
    _generation++;
    _confirmedMigrationInventory = null;
    _watchGeneration++;
    _retry?.cancel();
    _syncRetry?.cancel();
    _refresh?.cancel();
    _undoDeadline?.cancel();
    unawaited(_socket?.cancel());
    _socket = null;
    candidate = null;
    _commonDoc = null;
    _publicationCandidate = null;
    personView = null;
    _rg4Identity = null;
    _rg4Access = WebFamilyAccess.checking;
    _isCommonV4 = false;
    _commonMode = null;
    view = null;
    screenView = null;
    phonePeople = const {};
    secrets.clear();
    _inbox = const {};
    _heldPlans.clear();
    pendingSecretGiftIds = const {};
    pendingPlanIds = const {};
  }

  void _disconnect() {
    if (_stopped) return;
    final commonV4 = isCommonV4;
    status = WebSyncStatus.disconnected;
    stop();
    if (commonV4) {
      _isCommonV4 = true;
      _rg4Access = WebFamilyAccess.revoked;
    }
    vault.disconnect();
    onDisconnected?.call();
  }

  void _watch({bool syncOnOpen = true}) {
    if (_stopped || !isVisible() || _socket != null) return;
    final g = _generation;
    final watchGeneration = ++_watchGeneration;
    _socketOpenAt = null;
    bool current() =>
        !_stopped &&
        isVisible() &&
        g == _generation &&
        watchGeneration == _watchGeneration;
    _socket = transport
        .watch(auth)
        .listen(
          (event) {
            if (!current()) return;
            if (event is SyncRevokedEvent || event is SyncGoneEvent) {
              _disconnect();
              return;
            }
            var clearedNetworkBackoff = false;
            if (event is SyncVersionEvent) _socketFailures = 0;
            if (event is SyncOpenEvent) {
              _socketOpenAt = now();
              clearedNetworkBackoff = _clearNetworkBackoff();
              _flag(socketDown: false);
            }
            if (event is SyncOpenEvent &&
                    (syncOnOpen || clearedNetworkBackoff) ||
                event is SyncVersionEvent && event.version > version) {
              unawaited(requestSync());
            }
          },
          onError: (Object e) {
            if (!current()) return;
            if (e is SyncTransportException &&
                e.failure == SyncFailure.unauthorized) {
              _disconnect();
            } else {
              _flag(socketDown: true);
              onError?.call(e);
            }
          },
          onDone: () {
            if (!current()) return;
            _socket = null;
            _flag(socketDown: true);
            final openAt = _socketOpenAt;
            if (openAt != null &&
                now().difference(openAt) >= _socketStableAfter) {
              _socketFailures = 0;
            }
            final delay = [1, 2, 5, 15, 30][(_socketFailures++).clamp(0, 4)];
            _retry = Timer(Duration(seconds: delay), _watch);
          },
        );
  }

  /// Durable one-action delta, then a candidate reconstructed from the remote
  /// snapshot. Network publication is independent of reporting local durability.
  Future<void> save(
    FamilyDoc before,
    FamilyDoc after, {
    String? undoGiftId,
    DateTime? publishAfter,
  }) => _serial(
    (g) => _save(
      g,
      before,
      after,
      undoGiftId: undoGiftId,
      publishAfter: publishAfter,
    ),
  );

  /// Saves a controller cascade, including the wish tombstones of any
  /// recipient removed in the same action.
  Future<void> saveCascade(FamilyDoc before, FamilyDoc after) =>
      _serial((g) => _save(g, before, after, cascade: true));

  Future<void> _save(
    int g,
    FamilyDoc before,
    FamilyDoc after, {
    String? undoGiftId,
    DateTime? publishAfter,
    bool ownWishes = false,
    bool cascade = false,
  }) async {
    final delta = webDelta(before, after);
    const allowed = {
      Collections.recipients,
      Collections.givers,
      Collections.occasions,
      Collections.gifts,
      Collections.meta,
    };
    for (final c in delta.collections.entries) {
      if (c.value.isEmpty) continue;
      if (ownWishes) {
        if (c.key != Collections.wishes) {
          throw const WebOperationException('restrictedDocument');
        }
      } else if (cascade && c.key == Collections.wishes) {
        for (final wish in c.value.values) {
          final old = before.record(Collections.wishes, wish.id);
          final recipient = old?['recipientId'];
          if (old == null ||
              old.isDeleted ||
              recipient is! String ||
              delta.record(Collections.recipients, recipient)?.isDeleted !=
                  true ||
              !wish.isDeleted ||
              validateWishRecord(after.record(Collections.wishes, wish.id)!) !=
                  null) {
            throw const WebOperationException('wishInvalid');
          }
        }
      } else if (_isCommonV4 && cascade && c.key == Collections.wishPlans) {
        final deletedGivers = {
          for (final g
              in (delta.collections[Collections.givers] ?? const {}).values)
            if (g.isDeleted) g.id,
        };
        for (final plan in c.value.values) {
          final old = before.record(Collections.wishPlans, plan.id);
          final recipient = old?['recipientId'];
          final isRecipientDelete =
              recipient is String &&
              delta.record(Collections.recipients, recipient)?.isDeleted ==
                  true &&
              plan.isDeleted;
          final isGiverClear =
              plan.fields.length == 1 &&
              plan.fields.containsKey('giverId') &&
              plan['giverId'] == null &&
              deletedGivers.contains(old?['giverId']);
          if (old == null ||
              old.isDeleted ||
              (!isRecipientDelete && !isGiverClear)) {
            throw const WebOperationException('restrictedDocument');
          }
        }
      } else if (!allowed.contains(c.key) ||
          c.key == Collections.meta && c.value.containsKey('protocol')) {
        throw const WebOperationException('restrictedDocument');
      }
    }
    if (delta.collections.values.every((v) => v.isEmpty)) return;
    _check(g);
    final giftPeople = {
      for (final id in delta.collections[Collections.gifts]?.keys ?? <String>[])
        id: {
          before.record(Collections.gifts, id)?['recipientId'],
          after.record(Collections.gifts, id)?['recipientId'],
        }.whereType<String>().toList(),
    };
    final entry = PendingEntry('', delta, giftPeople: giftPeople);
    final deletedPeople = _deletedPeople(entry);
    if (isCommonV4) {
      final pv = personView;
      if (pv == null || familyAccess != WebFamilyAccess.open) {
        throw const WebOperationException('restrictedDocument');
      }
      if (deletedPeople.isNotEmpty &&
          (!_canDeletePeople(deletedPeople) ||
              deletedPeople.any(pv.ownPeople.contains))) {
        throw const WebOperationException('deleteProtectedReferences');
      }
      final confirmed = await savedCommon();
      _check(g);
      final rg4Gifts = <String, SyncRecord>{};
      final rg4Surprises = <String, SyncRecord>{};
      final moved = <String, SyncRecord>{};
      final rawGifts = delta.collections[Collections.gifts];
      if (rawGifts != null) {
        for (final r in rawGifts.values) {
          final beforeRec = before.record(Collections.gifts, r.id);
          final afterRec = after.record(Collections.gifts, r.id);
          final knownRec = pv.giftRecord(r.id);
          if (knownRec == null &&
              (confirmed.record(Collections.gifts, r.id) != null ||
                  confirmed.record(Collections.surprises, r.id) != null ||
                  beforeRec != null)) {
            throw const WebOperationException('restrictedDocument');
          }
          final recipients = {
            ...?giftPeople[r.id],
            if (knownRec?['recipientId'] case final String id) id,
          };
          if (recipients.any(pv.ownPeople.contains)) {
            throw const WebOperationException('restrictedDocument');
          }
          final existingCollection = pv.giftCollection(r.id);
          final target = r['recipientId'];
          if (existingCollection != null &&
              !r.isDeleted &&
              target is String &&
              target != knownRec!['recipientId'] &&
              (existingCollection == Collections.surprises ||
                  publishedPolicy(confirmed, target)?.hideOwnGifts != false)) {
            // Only a person who shows their gifts can take one in its record.
            // Any other move ends the record and creates another (ADR 0011).
            if (beforeRec?['recipientId'] != knownRec['recipientId']) {
              throw const WebOperationException('giftMoveUnavailable');
            }
            moved[r.id] = r;
          } else if (existingCollection == Collections.surprises) {
            if (!r.isDeleted &&
                afterRec?['recipientId'] != knownRec?['recipientId']) {
              throw const WebOperationException('restrictedDocument');
            }
            rg4Surprises[r.id] = r;
          } else if (existingCollection == Collections.gifts) {
            rg4Gifts[r.id] = r;
          } else {
            final target = afterRec?['recipientId'];
            if (target is! String || pv.ownPeople.contains(target)) {
              throw const WebOperationException('restrictedDocument');
            }
            if (publishedPolicy(confirmed, target)?.hideOwnGifts == false) {
              rg4Gifts[r.id] = r;
            } else {
              rg4Surprises[r.id] = r;
            }
          }
        }
      }
      rg4Gifts.addAll(moved);
      var action = PendingEntry(
        '',
        FamilyDoc(
          listId: delta.listId,
          collections: {
            for (final c in delta.collections.entries)
              if (c.key != Collections.gifts && c.value.isNotEmpty)
                c.key: c.value,
            if (rg4Gifts.isNotEmpty) Collections.gifts: rg4Gifts,
            if (rg4Surprises.isNotEmpty) Collections.surprises: rg4Surprises,
          },
        ),
        giftPeople: giftPeople,
        newGifts: {
          for (final id
              in delta.collections[Collections.gifts]?.keys ?? <String>[])
            if (pv.giftRecord(id) == null) id,
        },
        commonV4: true,
      );
      if (moved.isNotEmpty) action = _movedAction(action);
      await queue.add(
        action.delta,
        undoGiftId: undoGiftId,
        publishAfter: publishAfter,
        giftPeople: action.giftPeople,
        newGifts: action.newGifts,
        moves: action.moves,
        commonV4: true,
      );
      _check(g);
      await _candidate(g);
      return;
    }
    if (cascade &&
        deletedPeople.isNotEmpty &&
        (!_canDeletePeople(deletedPeople) ||
            !webEntryAllowed(before, entry, await queue.blockedPeople()))) {
      // A mixed cascade cannot go to an inbox. Reject it before recording
      // any part of the action as saved.
      throw const WebOperationException('deleteProtectedReferences');
    }
    // An inbox belongs to one person, so before RG 4 no phone can collect both
    // halves of a move together. Say so now: queued, it would never leave.
    if (delta.collections[Collections.gifts]?.values.any(
              (r) => !r.isDeleted && giftPeople[r.id]!.length > 1,
            ) ==
            true) {
      final blocked = await queue.blockedPeople();
      _check(g);
      if (!webEntryAllowed(before, entry, blocked)) {
        throw ProtectedPersonException(
          giftPeople.values.expand((p) => p).firstWhere(blocked.contains),
          reason: ProtectedPersonReason.webUseMobile,
        );
      }
    }
    // 1.0.6 (ADR 0009): with surprises open, an action on the gifts of one
    // protected person the web can write for goes to that person's inbox.
    final inboxPerson = _inboxPerson(entry, await savedCommon());
    _check(g);
    await queue.add(
      delta,
      inboxPerson: secrets.writablePeople.contains(inboxPerson)
          ? inboxPerson
          : null,
      undoGiftId: undoGiftId,
      publishAfter: publishAfter,
      giftPeople: giftPeople,
      newGifts: {
        for (final id
            in delta.collections[Collections.gifts]?.keys ?? <String>[])
          if (before.record(Collections.gifts, id) == null) id,
      },
    );
    _check(g);
    await _candidate(g);
  }

  /// [action] with its gift moves as they will be published. It throws, before
  /// anything is saved, when one of them could not be: the editor stays open.
  PendingEntry _movedAction(PendingEntry action) {
    final base = _publicationCandidate!;
    final view = PersonView.fromDoc(base, _rg4Identity!);
    final plan = planGiftMoves(action, base, view, node: auth.deviceId);
    final planned = plan?.entry;
    if (planned == null ||
        plan!.lost ||
        planned.moves.isEmpty ||
        !_allowsRg4Entry(planned, base, base.merge(planned.delta), view)) {
      throw const WebOperationException('giftMoveUnavailable');
    }
    return planned;
  }

  Future<bool> undoGiftDelete(String id) async {
    final g = _generation;
    _check(g);
    if (isCommonV4 && familyAccess != WebFamilyAccess.open) return false;
    _undoRevision++;
    // Register durably under the vault lock, without waiting for network I/O.
    final undone = await queue.undoGiftDelete(id, now());
    _check(g);
    if (undone) {
      await _serial((g) async {
        await _candidate(g);
      });
    }
    return undone;
  }

  Future<void> sync() async {
    if (_stopped || !isVisible() || _deferSync()) return;
    _refresh?.cancel();
    _refresh = null;
    _syncRetry?.cancel();
    _syncRetry = null;
    _syncing++;
    try {
      await _sync();
    } finally {
      _syncing--;
      _scheduleRefresh();
    }
  }

  Future<void> _sync() => _serial((g) async {
    // A preceding queued request may have failed since this one was admitted.
    if (!isVisible() || _deferSync()) return;
    try {
      await _syncOnce(g);
      _notBefore = null;
      _serverNotBefore = null;
      _networkBackoff = false;
      _failures = 0;
      _syncRetry?.cancel();
      _syncRetry = null;
      _flag(syncOffline: false);
    } catch (e) {
      // Record the deadline before releasing the serial queue to other reads.
      _scheduleSyncRetry(e);
      rethrow;
    }
  });

  Future<void> _syncOnce(int g) async {
    try {
      await acknowledgeWebCheckpoint(vault, transport);
      _check(g);
      var inboxWrites = 0;
      var migrationWrites = 0;
      for (var attempt = 0; attempt < 4; attempt++) {
        final previousUiState = _observableUiState();
        final snap = await _read(g);
        if (snap == null) return;
        // A previous PUT may have committed even if its response was lost.
        var admitted = await _candidate(
          g,
          acknowledgeCommonAt: snap.version,
          previousUiState: previousUiState,
        );
        if (status != WebSyncStatus.confirmed) {
          _confirmedMigrationInventory = null;
          return;
        }
        // Before cutover (RG 1/2): keep legacy inbox and fulfill pre-cutover
        // migration inventory / contribution requests if capability 4 is active.
        if (!_isCommonV4) {
          if (await _syncInbox(g, snap)) {
            if (++inboxWrites <= 2 * kMaxWebInboxSlots) attempt--;
            continue;
          }
          if (_stopped) return;
          if (await _syncLegacyMigration(g, snap)) {
            if (++migrationWrites <= 8) attempt--;
            continue;
          }
        }
        if (_stopped) return;
        if (!_isCommonV4 &&
            (commonStatus == null ||
                commonStatus == RemoteCommonStatus.opened)) {
          final beforeRepair = _publicationCandidate!;
          final repaired = reconcileGiverCopies(
            beforeRepair,
            HlcClock(node: auth.deviceId, last: beforeRepair.maxStamp),
          );
          if (!identical(repaired, beforeRepair)) {
            _check(g);
            await queue.add(webDelta(beforeRepair, repaired));
            admitted = await _candidate(g);
          }
        } else if (_isCommonV4 &&
            commonStatus == RemoteCommonStatus.opened &&
            personView != null &&
            personView!.canWrite) {
          final visible = personView!.doc;
          final repaired = reconcileGiverCopies(
            visible,
            HlcClock(node: auth.deviceId, last: visible.maxStamp),
          );
          if (!identical(repaired, visible)) {
            _check(g);
            await queue.add(webDelta(visible, repaired), commonV4: true);
            admitted = await _candidate(g);
          }
        }
        // Old phones can leave live wishes behind a recipient tombstone.
        // Publish their repair through the same version check as queued edits.
        if (admitted.isEmpty && !_needsWishRepair) return;
        if (_isCommonV4 &&
            (!rg4PrivacyNoticeAccepted || personView?.canWrite != true)) {
          return;
        }
        _check(g);
        final data = vault.opened.data;
        final sealedCandidate = _publicationCandidate!.canonicalJson();
        final Uint8List bytes;
        if (_isCommonV4) {
          if (_commonMode == CommonKeyMode.epoch) {
            final sealing = _sealing;
            final writer = view?.member(auth.deviceId);
            if (sealing == null || writer == null) return;
            final ks = webCommonKeys(data);
            final revision = ks.revision + 1;
            await vault.saveData({
              ...data,
              kWebCommonKeysField: CommonKeyState(
                keyring: ks.keyring,
                revision: revision,
                lastKid: ks.lastKid,
              ).toJson(),
            });
            _check(g);
            bytes = await sealCommonEnvelopeV4Epoch(
              doc: _publicationCandidate!,
              candidate: sealing,
              writer: writer,
              revision: revision,
              signer: await DeviceKeys.fromJson(
                Map<String, Object?>.from(data['deviceKeys'] as Map),
              ),
              purpose: FamilyDocPurpose.sync,
            );
          } else {
            final revision = webCommonV4Revision(data) + 1;
            await vault.saveData({...data, kWebCommonRevisionField: revision});
            _check(g);
            final key = FamilyKey.fromBase64Url(data['familyKey'] as String);
            bytes = await sealCommonEnvelopeV4Simple(
              doc: _publicationCandidate!,
              syncId: auth.syncId,
              writer: auth.deviceId,
              revision: revision,
              familyKey: key,
              purpose: FamilyDocPurpose.sync,
            );
          }
        } else if (commonStatus != null) {
          // Format 2: never without a distributed candidate (B6 of the security review).
          // The queue is retained, encrypted, until a mobile fixes it.
          final sealing = _sealing;
          final writer = view?.member(auth.deviceId);
          if (sealing == null || writer == null) return;
          // The revision is saved before sealing, with the keyring.
          final ks = webCommonKeys(data);
          final revision = ks.revision + 1;
          await vault.saveData({
            ...data,
            kWebCommonKeysField: CommonKeyState(
              keyring: ks.keyring,
              revision: revision,
              lastKid: ks.lastKid,
            ).toJson(),
          });
          _check(g);
          bytes = await sealFamilyEnvelope(
            doc: _publicationCandidate!,
            candidate: sealing,
            writer: writer,
            revision: revision,
            signer: await DeviceKeys.fromJson(
              Map<String, Object?>.from(data['deviceKeys'] as Map),
            ),
          );
        } else {
          final key = FamilyKey.fromBase64Url(data['familyKey'] as String);
          bytes = await seal(
            doc: _publicationCandidate!.toJson(),
            listId: listId,
            fromNode: auth.deviceId,
            at: DateTime.now().toUtc().toIso8601String(),
            key: key,
          );
        }
        _check(g);
        // Undo can change the queue while sealing or reconstructing. Observe
        // its registration before expiry and reject a concurrently stale view.
        final undoRevision = _undoRevision;
        final revalidated = await _candidate(g);
        _check(g);
        if (undoRevision != _undoRevision ||
            _publicationCandidate!.canonicalJson() != sealedCandidate ||
            canonicalJsonOf(revalidated) != canonicalJsonOf(admitted)) {
          continue;
        }
        if (!isVisible()) return;
        final put = await transport.putCommon(
          auth,
          version: snap.version,
          common: bytes,
        );
        _check(g);
        if (put is V2WriteStale) continue;
        if (put is V2WriteNotFound) {
          _disconnect();
          return;
        }
        final accepted = (put as V2WriteOk).version;
        // Persist a coherent server snapshot before removing any accepted delta.
        final previousUiStateAfterPut = _observableUiState();
        final confirmed = await _read(g);
        if (confirmed == null) return;
        if (confirmed.version < accepted) {
          throw V2RollbackException(known: accepted, served: confirmed.version);
        }
        // Security review, M1: an entry is confirmed only when the common this web
        // could open after the PUT already contains it. A common it cannot
        // open (format 2) or one without the delta keeps the queue.
        await _candidate(
          g,
          acknowledgeCommonAt: accepted,
          sentCommon: admitted.toSet(),
          previousUiState: previousUiStateAfterPut,
        );
        return;
      }
      throw const SyncTransportException(
        SyncFailure.server,
        'too many conflicts',
      );
    } on SyncTransportException catch (e) {
      if (e.failure == SyncFailure.unauthorized) {
        _disconnect();
        return;
      }
      if (isCommonV4 &&
          _rg4Access != WebFamilyAccess.revoked &&
          e.failure == SyncFailure.protocol) {
        _closeRg4Identity(WebFamilyAccess.rePair);
      }
      rethrow;
    } on EnvelopeException {
      if (isCommonV4 && _rg4Access != WebFamilyAccess.revoked) {
        _closeRg4Identity(WebFamilyAccess.rePair);
      }
      rethrow;
    }
  }

  /// The common document of the saved snapshot (format 1 before the cut,
  /// format 2 opened by `kid` afterwards, or full RG 4 after the RG 4 cut).
  ///
  /// In RG 1/2 it enters through the legacy wish boundary (ADR 0010); in RG 4
  /// it enters through the full RG 4 boundary preserving `surprises` and
  /// `wishPlans` (ADR 0011).
  Future<FamilyDoc> savedCommon() async {
    final doc = await _openSavedCommon();
    final data = vault.opened.data;
    final snapshot = data['snapshot'] as Map;
    final bytes = decodeBase64Url(snapshot['common'] as String);
    if (isCommonEnvelopeV4(bytes) ||
        webCommonFloor(data) == kCommonEnvelopeV4Version) {
      return doc.commonBoundary(
        format: kCommonEnvelopeV4Version,
        purpose: FamilyDocPurpose.sync,
      );
    }
    return doc.wishBoundary();
  }

  Future<FamilyDoc> _openSavedCommon() => openSavedCommon(
    vault.opened.data,
    listId: listId,
    syncId: vault.opened.header.syncId,
  );

  Future<V2Snapshot?> _read(int g, {bool announced = false}) async {
    if (!isVisible()) return null;
    // Recover observations from enrollment (including an interrupted commit)
    // before a new GET can replace the only snapshot which contains them.
    final initial = vault.opened.data['snapshot'] as Map;
    final initialDoc = await savedCommon();
    _check(g);
    await queue.blockedPeople(
      remember: {
        ...?initialDoc.collections[Collections.policies]?.keys,
        for (final ref in initial['slots'] as List)
          (ref as Map)['personId'] as String,
      },
    );
    _check(g);
    if (!isVisible()) return null;
    final got = await transport.getList(auth);
    _check(g);
    if (!isVisible()) return null;
    if (got is V2GetNotFound) {
      _disconnect();
      return null;
    }
    if (got is! V2GetOk) {
      throw const SyncTransportException(
        SyncFailure.protocol,
        'snapshot required',
      );
    }
    final s = got.snapshot;
    var data = vault.opened.data;
    final previous = data['snapshot'] as Map?;
    final seen = data[kWebSeenVersionField];
    final floor = [
      previous?['version'] as int? ?? 0,
      if (seen is int) seen,
    ].reduce((a, b) => a > b ? a : b);
    if (s.version < floor) {
      throw V2RollbackException(known: floor, served: s.version);
    }
    // ADR 0005 / ADR 0011: format cut-over. Unsupported minimums (e.g. 3 or
    // > 4) require an update. Before the RG 4 cutover, announce capability 4
    // once the user accepted the privacy notice (independent of surprises),
    // or fall back to capability 2 if commonV2Ready.
    final formatFloor = webCommonFloor(data);
    final wasCommon4 = isCommonV4;
    final format4 = wasCommon4 || s.minCommonFormat == kCommonEnvelopeV4Version;
    if (format4) {
      _isCommonV4 = true;
      if (!wasCommon4) {
        _clearRg4Projection();
        onChanged?.call();
        _check(g);
      }
    }
    if (!isSupportedCommonFormat(s.minCommonFormat) ||
        !isSupportedCommonFormat(formatFloor) ||
        laterCommonFormat(s.common)) {
      throw const EnvelopeFormatException(
        'la familia usa un formato posterior del común: hay que actualizar',
      );
    }
    // Followed by the mark, not by the switch: once set, an older format is
    // never opened from the network again.
    if (format4 && !isCommonEnvelopeV4(s.common)) {
      throw const SyncTransportException(
        SyncFailure.protocol,
        'el servidor pide el formato 4 con un común que no lo es',
      );
    }
    final format2 =
        !format4 &&
        (formatFloor >= kCommonFormatLatest ||
            s.minCommonFormat >= kCommonFormatLatest);
    if (format2 && !isFamilyEnvelope(s.common)) {
      // The Worker never allows it: a lying server.
      throw const SyncTransportException(
        SyncFailure.protocol,
        'el servidor pide el formato 2 con un común que no lo es',
      );
    }
    final retiredWebCredentials = <String>{};
    if (format4) {
      if (data[_retiredWebsField] case final List stored) {
        retiredWebCredentials.addAll(stored.whereType<String>());
      }
      final before = retiredWebCredentials.length;
      // Older vaults can still have a retirement in their saved snapshot.
      if (previous?['devices'] case final List devices) {
        for (final device in devices.whereType<Map>()) {
          if (device case {
            'role': 'web',
            'revoked': true,
            'deviceId': final String id,
          }) {
            retiredWebCredentials.add(id);
          }
        }
      }
      retiredWebCredentials.addAll(
        s.devices
            .where((d) => d.role == 'web' && d.revoked)
            .map((d) => d.deviceId),
      );
      if (retiredWebCredentials.length != before) {
        data = {
          ...data,
          _retiredWebsField: retiredWebCredentials.toList()..sort(),
        };
        // The capability announcement can trigger a read without this mark.
        await vault.saveData(data);
        _check(g);
      }
    }
    final mine = activeCredential(s.devices, auth.deviceId);
    final desiredFormat = rg4Ready && rg4PrivacyNoticeAccepted
        ? kCommonEnvelopeV4Version
        : commonV2Ready
        ? kCommonFormatLatest
        : kSimpleEnvelopeVersion;
    if (!announced &&
        mine != null &&
        mine.role == 'web' &&
        mine.commonFormat < desiredFormat) {
      // Best effort (security review, B3): only a lost credential stops the read; on
      // any other failure this snapshot is read as is and it retries later.
      var sent = false;
      try {
        await transport.announceCommonFormat(auth, desiredFormat);
        sent = true;
      } on Exception catch (e) {
        if (e is SyncTransportException &&
            e.failure == SyncFailure.unauthorized) {
          rethrow;
        }
        if (desiredFormat == kCommonEnvelopeV4Version &&
            commonV2Ready &&
            mine.commonFormat < kCommonFormatLatest) {
          try {
            await transport.announceCommonFormat(auth, kCommonFormatLatest);
            sent = true;
          } on Exception catch (fallbackError) {
            if (fallbackError is SyncTransportException &&
                fallbackError.failure == SyncFailure.unauthorized) {
              rethrow;
            }
          }
        }
      }
      _check(g);
      if (sent) return _read(g, announced: true);
    }
    final roots = pinnedRoots(data['roots']);
    final rules = identityRulesForCommonFormat(
      format4 ? kCommonEnvelopeV4Version : formatFloor,
    );
    RegistryView? selected;
    DeviceRegistry? registry;
    RegistryView? revokedRootView;
    for (final root in roots) {
      if (revokedRootView != null) {
        final next = revokedRootView.member(root.deviceId);
        if (next == null ||
            next.kind != DeviceKind.mobile ||
            !constantTimeEquals(next.signingKey, root.signingKey)) {
          continue;
        }
      }
      try {
        var reg = await DeviceRegistry.fromJsonVerified(
          s.registry,
          anchor: root,
        );
        // Only authenticated local conflict memory is carried over; never
        // interpret network JSON as local-store JSON.
        if (data['registryLocal'] != null) {
          final old = await DeviceRegistry.fromLocalStoreJson(
            data['registryLocal'],
            anchor: root,
          );
          reg = await old.merge(reg, anchor: root);
        }
        _check(g);
        if (reg.listId != listId && format4) continue;
        final v = await reg.viewFor(
          me: root.deviceId,
          mySigningKey: root.signingKey,
          livePeople: const {},
          rules: rules,
          retiredWebCredentials: retiredWebCredentials,
        );
        if (v.self.kind != DeviceKind.mobile) continue;
        if (v.revokedByOthers) {
          revokedRootView = v;
          continue;
        }
        selected = v;
        registry = reg;
        break;
      } on RegistryException {
        continue;
      }
    }
    _check(g);
    if (format4
        ? s.devices.any((d) => d.deviceId == auth.deviceId && d.revoked) ||
              (selected ?? revokedRootView)?.explicitlyRevoked.contains(
                    auth.deviceId,
                  ) ==
                  true ||
              retiredWebCredentials.contains(auth.deviceId)
        : selected != null &&
              webStatusIn(selected, auth.deviceId) == WebDeviceStatus.revoked) {
      _disconnect();
      return null;
    }
    var key = FamilyKey.fromBase64Url(data['familyKey'] as String);
    final keys = await DeviceKeys.fromJson(
      Map<String, Object?>.from(data['deviceKeys'] as Map),
    );
    if (!data.containsKey(kWebPairingMobileField) &&
        registry != null &&
        mine?.role == 'web') {
      final recovered = _recoverPairingMobile(
        registry,
        keys,
        approvedBy: mine?.approvedBy,
      );
      if (recovered != null) {
        data = {...data, kWebPairingMobileField: rootJson(recovered)};
      }
    }
    final recipient = selected?.member(auth.deviceId);
    status =
        selected != null &&
            (!format4 || mine?.role == 'web') &&
            webStatusIn(selected, auth.deviceId) == WebDeviceStatus.confirmed &&
            recipient != null &&
            constantTimeEquals(recipient.signingKey, keys.publicKeys.signing) &&
            constantTimeEquals(
              recipient.agreementKey,
              keys.publicKeys.agreement,
            )
        ? WebSyncStatus.confirmed
        : WebSyncStatus.pending;
    // A verified, revoked pin without a trusted successor cannot confirm
    // the web again. Keep its saved common closed to private content.
    final sponsorRemoved = selected == null && revokedRootView != null;
    if (format4) {
      final pin = _pairingMobile(data);
      if (pin != null &&
          _pairingMobileRevoked(s, selected ?? revokedRootView, pin)) {
        _closeRg4Identity(WebFamilyAccess.revoked);
        _check(g);
      }
      return _readFormat4(
        g,
        s,
        data: data,
        keys: keys,
        selected: selected,
        registry: registry,
        formatFloor: formatFloor,
        revokedRootView: revokedRootView,
        retiredWebCredentials: retiredWebCredentials,
      );
    }
    if (format2) {
      _isCommonV4 = false;
      _commonMode = null;
      personView = null;
      _rg4Identity = null;
      final result = await _readFormat2(
        g,
        s,
        data: data,
        keys: keys,
        selected: selected,
        registry: registry,
        formatFloor: formatFloor,
      );
      if (sponsorRemoved) secrets.state = WebSecretsState.reconnect;
      return result;
    }
    _isCommonV4 = false;
    _commonMode = null;
    personView = null;
    _rg4Identity = null;
    commonStatus = null;
    _sealing = null;
    if (status == WebSyncStatus.confirmed) {
      final bundles = <KeyBundle>[];
      for (final raw in s.keyPackages) {
        try {
          final b = KeyBundle.fromJson(raw);
          if (b.scope == KeyScope.family && b.toDevice == auth.deviceId) {
            bundles.add(b);
          }
        } on KeyBundleException {
          /* Untrusted package. */
        }
      }
      bundles.sort((a, b) => a.epoch.compareTo(b.epoch));
      for (final b in bundles) {
        try {
          key = await b.openFamilyKey(mine: keys, view: selected!);
        } on KeyBundleException {
          /* Never open surprise packages. */
        }
      }
    }
    final opened = await envelope.open(
      s.common,
      key: key,
      expectedListId: listId,
    );
    final remote = FamilyDoc.fromJson(opened.doc);
    _check(g);
    if (selected != null) {
      selected = await registry!.viewFor(
        me: selected.me,
        mySigningKey: selected.self.signingKey,
        livePeople: livePeopleOf(remote),
        rules: IdentityRules.legacy,
      );
    }
    final newRoots = selected == null
        ? <RegistryAnchor>[]
        : [
            for (final id in selected.members)
              if (selected.member(id)!.kind == DeviceKind.mobile)
                RegistryAnchor(
                  deviceId: id,
                  signingKey: selected.member(id)!.signingKey,
                ),
          ];
    await queue.blockedPeople(
      remember: {
        ...?remote.collections[Collections.policies]?.keys,
        for (final ref in s.slots) ref.personId,
      },
    );
    _check(g);
    await vault.saveData({
      ...data,
      'familyKey': key.toBase64Url(),
      if (selected != null) 'roots': newRoots.map(rootJson).toList(),
      'snapshot': snapshotJson(s),
      if (selected != null && registry != null)
        'registryLocal': registry.toLocalStoreJson(),
    });
    _check(g);
    await _refreshSecrets(g, s, registry, selected, keys);
    if (sponsorRemoved) secrets.state = WebSecretsState.reconnect;
    version = s.version;
    view = selected;
    return s;
  }

  /// [_read] once the family uses the common format 2 (ADR 0005, B5): opens
  /// the v4 packages for this web into the keyring of the vault, opens the
  /// remote common by `kid` with [commonWriterResolver] and saves keyring,
  /// registry, roots and the snapshot reference in one vault write. A remote
  /// common it cannot open is never merged nor replaced: the saved snapshot
  /// stays, the queue is retained and nothing is published.
  Future<V2Snapshot?> _readFormat2(
    int g,
    V2Snapshot s, {
    required VaultJson data,
    required DeviceKeys keys,
    required RegistryView? selected,
    required DeviceRegistry? registry,
    required int formatFloor,
  }) async {
    final syncId = auth.syncId;
    var ks = webCommonKeys(data);
    FamilyEnvelopeHeader? peeked;
    try {
      peeked = peekFamilyEnvelope(s.common);
    } on EnvelopeException {
      peeked = null;
    }
    final wanted = <String>{?peeked?.kid, ?ks.lastKid};
    var keyring = ks.keyring;
    var keyringFull = false;
    if (selected != null && registry != null) {
      // Only v4 packages addressed to this web; surprises are never opened.
      if (status == WebSyncStatus.confirmed) {
        final view = selected;
        for (final raw in s.keyPackages) {
          if (!FamilyKeyBundle.isV4(raw) || raw['to'] != auth.deviceId) {
            continue;
          }
          final kid = raw['kid'];
          final known = kid is String ? keyring.entry(kid) : null;
          if (known != null &&
              (known.own ||
                  known.senders.length >= kMaxCandidateSenders ||
                  known.senders.any((m) => m.deviceId == raw['from']))) {
            continue;
          }
          try {
            final bundle = FamilyKeyBundle.fromJson(raw);
            final candidate = await bundle.open(
              mine: keys,
              view: view,
              registry: registry,
              syncId: syncId,
            );
            keyring = keyring.withReceivedCandidate(
              candidate,
              from: bundle.fromDevice,
              fromRecord: bundle.senderRecord,
              sealable: (c) => c.sealableIn(view, syncId: syncId),
              wanted: wanted,
            );
          } on FamilyKeyringFullException {
            keyringFull = true;
          } on KeyBundleException {
            continue;
          } on FamilyKeyException {
            continue;
          }
          _check(g);
        }
      }
      keyring = trimCommonKeyring(
        keyring.pruneRevoked(selected, wanted: wanted),
        selected,
        syncId: syncId,
        wanted: wanted,
      );
    }

    // The remote common: only a verified active member's signature counts.
    var remoteStatus = RemoteCommonStatus.forged;
    var verified = false;
    FamilyDoc? remote;
    List<int>? writerKey;
    if (peeked != null && selected != null && registry != null) {
      final resolve = commonWriterResolver(selected, registry);
      if (reallyRevoked(selected, peeked.writer)) {
        remoteStatus = RemoteCommonStatus.revokedWriter;
      } else {
        try {
          await verifyFamilyEnvelope(
            s.common,
            expectedListId: listId,
            expectedSyncId: syncId,
            resolveWriter: resolve,
          );
          verified = true;
        } on EnvelopeUnknownWriterException {
          remoteStatus = RemoteCommonStatus.unknownWriter;
        } on EnvelopeException {
          remoteStatus = RemoteCommonStatus.forged;
        }
        if (verified) {
          try {
            final opened = await openFamilyEnvelope(
              s.common,
              expectedListId: listId,
              expectedSyncId: syncId,
              resolveWriter: resolve,
              keyring: keyring,
            );
            writerKey = await resolve(peeked.writer, peeked.writerRecord);
            remote = opened.doc;
            remoteStatus = RemoteCommonStatus.opened;
          } on EnvelopeMissingKeyException {
            remoteStatus = RemoteCommonStatus.missingKey;
          } on EnvelopeException {
            remoteStatus = RemoteCommonStatus.unreadable;
          }
        }
      }
    } else if (peeked != null) {
      // No pinned root verifies the registry: nobody can be authenticated.
      remoteStatus = RemoteCommonStatus.unknownWriter;
    }
    _check(g);
    // Following the cut: the irreversible mark only after a verified active
    // member's signature on a format 2 common (the minimum is not signed).
    final raise = formatFloor < kCommonFormatLatest;
    if (raise && !verified) {
      throw const SyncTransportException(
        SyncFailure.protocol,
        'el común del formato 2 no lo firma un miembro activo',
      );
    }
    if (remote != null && syncProtocolOf(remote) == null) {
      throw const EnvelopeFormatException('documento de otro protocolo');
    }
    final opened = remote != null;
    final lastKid = opened ? peeked!.kid : ks.lastKid;
    ks = CommonKeyState(
      keyring: withCommonReferences(
        keyring,
        lastKid: lastKid,
        outbox: const [],
        retained: const [],
      ),
      revision: ks.revision,
      lastKid: lastKid,
    );
    var current = selected;
    if (current != null) {
      // People of the opened common or, while it waits, of the saved one.
      current = await registry!.viewFor(
        me: current.me,
        mySigningKey: current.self.signingKey,
        livePeople: livePeopleOf(
          remote ?? await openSavedCommon(data, listId: listId, syncId: syncId),
        ),
        rules: IdentityRules.legacy,
      );
      _check(g);
    }
    final newRoots = current == null
        ? <RegistryAnchor>[]
        : [
            for (final id in current.members)
              if (current.member(id)!.kind == DeviceKind.mobile)
                RegistryAnchor(
                  deviceId: id,
                  signingKey: current.member(id)!.signingKey,
                ),
          ];
    await queue.blockedPeople(
      remember: {
        ...?remote?.collections[Collections.policies]?.keys,
        for (final ref in s.slots) ref.personId,
      },
    );
    _check(g);
    await vault.saveData({
      ...data,
      kWebCommonKeysField: ks.toJson(),
      if (raise) kWebCommonFloorField: kCommonFormatLatest,
      // Security review, B2: only after a member's verified signature. The version
      // is not signed: this only keeps the number from going down.
      if (verified) kWebSeenVersionField: s.version,
      if (current != null) 'roots': newRoots.map(rootJson).toList(),
      if (opened)
        'snapshot': {
          ...snapshotJson(s),
          kWebWriterKeyField: encodeBase64Url(writerKey!),
        },
      if (current != null && registry != null)
        'registryLocal': registry.toLocalStoreJson(),
    });
    _check(g);
    commonStatus = remoteStatus;
    commonKeyringFull = keyringFull;
    _sealing = opened && status == WebSyncStatus.confirmed && current != null
        ? await webSealingCandidate(
            keyring: ks.keyring,
            remoteKid: peeked!.kid,
            writer: peeked.writer,
            view: current,
            registry: registry!,
            syncId: syncId,
            me: auth.deviceId,
            packages: s.keyPackages,
          )
        : null;
    _check(g);
    await _refreshSecrets(g, s, registry, current, keys);
    version = s.version;
    view = current;
    return s;
  }

  /// [_read] once the family uses RG 4 (ADR 0011). Supports both
  /// [CommonKeyMode.simple] (families from RG 1) and [CommonKeyMode.epoch]
  /// (families from RG 2), preserving the fixed key mode derived locally.
  Future<V2Snapshot?> _readFormat4(
    int g,
    V2Snapshot s, {
    required VaultJson data,
    required DeviceKeys keys,
    required RegistryView? selected,
    required DeviceRegistry? registry,
    required int formatFloor,
    required RegistryView? revokedRootView,
    required Set<String> retiredWebCredentials,
  }) async {
    final syncId = auth.syncId;
    final expectedMode = webCommonMode(data);
    // Snapshot any authenticated s/ps/x marks observed before cutover while
    // legacy secrets were still open in this session.
    final preCutOutcomes = !secrets.isCommonV4 && secrets.opened.isNotEmpty
        ? mergeInboxOutcomesFromSecrets(
            existing: parseWebInboxOutcomes(data[kWebInboxOutcomesField]),
            secrets: secrets,
            webDeviceId: auth.deviceId,
          )
        : parseWebInboxOutcomes(data[kWebInboxOutcomesField]);
    final encodedOutcomes = encodeWebInboxOutcomes(preCutOutcomes);

    if (expectedMode == CommonKeyMode.simple) {
      var key = FamilyKey.fromBase64Url(data['familyKey'] as String);
      if (status == WebSyncStatus.confirmed && selected != null) {
        final bundles = <KeyBundle>[];
        for (final raw in s.keyPackages) {
          try {
            final b = KeyBundle.fromJson(raw);
            if (b.scope == KeyScope.family && b.toDevice == auth.deviceId) {
              bundles.add(b);
            }
          } on KeyBundleException {
            // Untrusted package.
          }
        }
        bundles.sort((a, b) => a.epoch.compareTo(b.epoch));
        for (final b in bundles) {
          try {
            key = await b.openFamilyKey(mine: keys, view: selected);
          } on KeyBundleException {
            // Never open surprise packages.
          }
        }
      }
      final opened = await openCommonEnvelopeV4Simple(
        s.common,
        expectedListId: listId,
        expectedSyncId: syncId,
        familyKey: key,
        purpose: FamilyDocPurpose.sync,
      );
      _check(g);
      final remote = opened.doc;
      if (syncProtocolOf(remote) == null) {
        throw const EnvelopeFormatException('documento de otro protocolo');
      }
      var current = selected;
      if (current != null && registry != null) {
        current = await registry.viewFor(
          me: current.me,
          mySigningKey: current.self.signingKey,
          livePeople: livePeopleOf(remote),
          rules: IdentityRules.common4,
          retiredWebCredentials: retiredWebCredentials,
        );
        _check(g);
      }
      final pairingPeople = await _refreshRg4Identity(
        g,
        s,
        data,
        current ?? revokedRootView,
        keys,
        remote,
        retiredWebCredentials: retiredWebCredentials,
      );
      _check(g);
      final newRoots = current == null
          ? <RegistryAnchor>[]
          : [
              for (final id in current.members)
                if (current.member(id)!.kind == DeviceKind.mobile)
                  RegistryAnchor(
                    deviceId: id,
                    signingKey: current.member(id)!.signingKey,
                  ),
            ];
      await vault.saveData({
        ...data,
        'familyKey': key.toBase64Url(),
        kWebCommonFloorField: kCommonEnvelopeV4Version,
        kWebCommonModeField: CommonKeyMode.simple.wireValue,
        kWebSeenVersionField: s.version,
        kWebPairingPeopleField: ?pairingPeople,
        if (encodedOutcomes.isNotEmpty) kWebInboxOutcomesField: encodedOutcomes,
        if (current != null) 'roots': newRoots.map(rootJson).toList(),
        'snapshot': snapshotJson(s),
        if (current != null && registry != null)
          'registryLocal': registry.toLocalStoreJson(),
      });
      _check(g);
      _isCommonV4 = true;
      _commonMode = CommonKeyMode.simple;
      commonStatus = RemoteCommonStatus.opened;
      commonKeyringFull = false;
      _sealing = null;
      version = s.version;
      view = current;
      if (_rg4Access == WebFamilyAccess.open) {
        await _reconcileLegacyQueueIfNeeded(g, remote);
      }
      return s;
    }

    // CommonKeyMode.epoch
    var ks = webCommonKeys(data);
    CommonEnvelopeV4Header? peeked;
    try {
      peeked = peekCommonEnvelopeV4(s.common, expectedMode: CommonKeyMode.epoch);
    } on EnvelopeException {
      peeked = null;
    }
    final remoteKid = peeked?.epoch?.kid;
    final wanted = <String>{?remoteKid, ?ks.lastKid};
    var keyring = ks.keyring;
    var keyringFull = false;
    if (selected != null && registry != null) {
      if (status == WebSyncStatus.confirmed) {
        final v = selected;
        for (final raw in s.keyPackages) {
          if (!FamilyKeyBundle.isV4(raw) || raw['to'] != auth.deviceId) {
            continue;
          }
          final kid = raw['kid'];
          final known = kid is String ? keyring.entry(kid) : null;
          if (known != null &&
              (known.own ||
                  known.senders.length >= kMaxCandidateSenders ||
                  known.senders.any((m) => m.deviceId == raw['from']))) {
            continue;
          }
          try {
            final bundle = FamilyKeyBundle.fromJson(raw);
            final cand = await bundle.open(
              mine: keys,
              view: v,
              registry: registry,
              syncId: syncId,
            );
            keyring = keyring.withReceivedCandidate(
              cand,
              from: bundle.fromDevice,
              fromRecord: bundle.senderRecord,
              sealable: (c) => c.sealableIn(v, syncId: syncId),
              wanted: wanted,
            );
          } on FamilyKeyringFullException {
            keyringFull = true;
          } on KeyBundleException {
            continue;
          } on FamilyKeyException {
            continue;
          }
          _check(g);
        }
      }
      keyring = trimCommonKeyring(
        keyring.pruneRevoked(selected, wanted: wanted),
        selected,
        syncId: syncId,
        wanted: wanted,
      );
    }

    var remoteStatus = RemoteCommonStatus.forged;
    var verified = false;
    FamilyDoc? remote;
    List<int>? writerKey;
    if (peeked != null &&
        peeked.epoch != null &&
        selected != null &&
        registry != null) {
      final resolve = commonWriterResolver(selected, registry);
      if (reallyRevoked(selected, peeked.writer)) {
        remoteStatus = RemoteCommonStatus.revokedWriter;
      } else {
        try {
          final opened = await openCommonEnvelopeV4Epoch(
            s.common,
            expectedListId: listId,
            expectedSyncId: syncId,
            resolveWriter: resolve,
            keyring: keyring,
            purpose: FamilyDocPurpose.sync,
          );
          verified = true;
          writerKey = await resolve(peeked.writer, peeked.epoch!.writerRecord);
          remote = opened.doc;
          remoteStatus = RemoteCommonStatus.opened;
        } on EnvelopeUnknownWriterException {
          remoteStatus = RemoteCommonStatus.unknownWriter;
        } on EnvelopeMissingKeyException {
          // openCommonEnvelopeV4Epoch verifies the active member signature
          // before resolving the candidate in the keyring.
          verified = true;
          remoteStatus = RemoteCommonStatus.missingKey;
        } on EnvelopeAuthException {
          remoteStatus = RemoteCommonStatus.forged;
        } on EnvelopeException {
          remoteStatus = RemoteCommonStatus.unreadable;
        }
      }
    } else if (peeked != null) {
      remoteStatus = RemoteCommonStatus.unknownWriter;
    }
    _check(g);
    final raise = formatFloor < kCommonEnvelopeV4Version;
    if (remote != null && syncProtocolOf(remote) == null) {
      throw const EnvelopeFormatException('documento de otro protocolo');
    }
    final opened = remote != null;
    final lastKid = opened ? remoteKid : ks.lastKid;
    ks = CommonKeyState(
      keyring: withCommonReferences(
        keyring,
        lastKid: lastKid,
        outbox: const [],
        retained: const [],
      ),
      revision: ks.revision,
      lastKid: lastKid,
    );
    var current = selected;
    final basisDoc =
        remote ?? await openSavedCommon(data, listId: listId, syncId: syncId);
    if (current != null && registry != null) {
      current = await registry.viewFor(
        me: current.me,
        mySigningKey: current.self.signingKey,
        livePeople: livePeopleOf(basisDoc),
        rules: IdentityRules.common4,
        retiredWebCredentials: retiredWebCredentials,
      );
      _check(g);
    }
    final pairingPeople = await _refreshRg4Identity(
      g,
      s,
      data,
      current ?? revokedRootView,
      keys,
      basisDoc,
      retiredWebCredentials: retiredWebCredentials,
      hasCommon:
          opened ||
          (!raise &&
              isCommonEnvelopeV4(
                decodeBase64Url((data['snapshot'] as Map)['common'] as String),
              )),
    );
    _check(g);
    if (raise && !verified) {
      throw const SyncTransportException(
        SyncFailure.protocol,
        'el común del formato 4 no lo firma un miembro activo',
      );
    }
    final newRoots = current == null
        ? <RegistryAnchor>[]
        : [
            for (final id in current.members)
              if (current.member(id)!.kind == DeviceKind.mobile)
                RegistryAnchor(
                  deviceId: id,
                  signingKey: current.member(id)!.signingKey,
                ),
          ];
    await vault.saveData({
      ...data,
      kWebCommonKeysField: ks.toJson(),
      if (raise) kWebCommonFloorField: kCommonEnvelopeV4Version,
      kWebCommonModeField: CommonKeyMode.epoch.wireValue,
      if (verified) kWebSeenVersionField: s.version,
      kWebPairingPeopleField: ?pairingPeople,
      if (encodedOutcomes.isNotEmpty) kWebInboxOutcomesField: encodedOutcomes,
      if (current != null) 'roots': newRoots.map(rootJson).toList(),
      if (opened)
        'snapshot': {
          ...snapshotJson(s),
          kWebWriterKeyField: encodeBase64Url(writerKey!),
        },
      if (current != null && registry != null)
        'registryLocal': registry.toLocalStoreJson(),
    });
    _check(g);
    _isCommonV4 = true;
    _commonMode = CommonKeyMode.epoch;
    commonStatus = remoteStatus;
    commonKeyringFull = keyringFull;
    _sealing = opened && status == WebSyncStatus.confirmed && current != null
        ? await webSealingCandidate(
            keyring: ks.keyring,
            remoteKid: remoteKid,
            writer: peeked!.writer,
            view: current,
            registry: registry!,
            syncId: syncId,
            me: auth.deviceId,
            packages: s.keyPackages,
          )
        : null;
    _check(g);
    version = s.version;
    view = current;
    if (remote != null && _rg4Access == WebFamilyAccess.open) {
      await _reconcileLegacyQueueIfNeeded(g, remote);
    }
    return s;
  }

  Future<RegistryView?> _verifiedScreenView(
    DeviceRegistry registry,
    RegistryView root,
    DeviceKeys keys, {
    Set<String> retiredWebCredentials = const {},
  }) async {
    try {
      return await registry.viewFor(
        me: auth.deviceId,
        mySigningKey: keys.publicKeys.signing,
        livePeople: root.livePeople,
        rules: root.rules,
        retiredWebCredentials: retiredWebCredentials,
      );
    } on RegistryException {
      return null;
    }
  }

  /// Older boxes can recover the QR host using the service's enrollment
  /// pointer and a matching signed approval of this web's first record.
  /// A later approval from another mobile cannot replace that host.
  RegistryAnchor? _recoverPairingMobile(
    DeviceRegistry registry,
    DeviceKeys keys, {
    required String? approvedBy,
  }) {
    if (approvedBy == null) return null;
    final hosts = _signedPairingMobiles(registry, keys, approvedBy);
    final unique = {
      for (final host in hosts) encodeBase64Url(host.signingKey): host,
    };
    return unique.length == 1 ? unique.values.single : null;
  }

  Iterable<RegistryAnchor> _signedPairingMobiles(
    DeviceRegistry registry,
    DeviceKeys keys,
    String hostId,
  ) sync* {
    if (registry.listId != listId) return;
    // The verified registry has already authenticated both records and the
    // vouch. Match the first web record against both installed public keys.
    final webId = vault.opened.header.deviceId;
    for (final approval in registry.vouches) {
      if (approval.deviceId != webId || approval.by != hostId) continue;
      final web = registry.recordByDigest(approval.recordDigest);
      final host = registry.recordByDigest(approval.byRecord);
      if (web != null &&
          web.kind == DeviceKind.web &&
          web.seq == 1 &&
          constantTimeEquals(web.keys.signing, keys.publicKeys.signing) &&
          constantTimeEquals(web.keys.agreement, keys.publicKeys.agreement) &&
          host?.kind == DeviceKind.mobile) {
        yield RegistryAnchor(deviceId: hostId, signingKey: host!.keys.signing);
      }
    }
  }

  RegistryAnchor? _pairingMobile(VaultJson data) {
    final raw = data[kWebPairingMobileField];
    if (raw is! Map ||
        raw['deviceId'] is! String ||
        raw['signingKey'] is! String) {
      return null;
    }
    try {
      return pinnedRoots([raw]).single;
    } on FormatException {
      return null;
    } on RegistryException {
      return null;
    }
  }

  bool _pairingMobileRevoked(
    V2Snapshot snap,
    RegistryView? verified,
    RegistryAnchor pin,
  ) =>
      snap.devices.any((d) => d.deviceId == pin.deviceId && d.revoked) ||
      verified?.explicitlyRevoked.contains(pin.deviceId) == true ||
      (verified?.me == pin.deviceId && verified!.selfRevoked);

  void _closeRg4Identity(WebFamilyAccess reason) {
    final changed =
        _rg4Access != reason || personView != null || candidate != null;
    _rg4Access = reason;
    _rg4Identity = null;
    _clearRg4Projection();
    screenView = null;
    phonePeople = const {};
    _ownChangesUnconfirmed = false;
    _undoDeadline?.cancel();
    secrets.configureForCommonV4(
      phoneView: null,
      personId: null,
      nextState: reason == WebFamilyAccess.noPerson
          ? WebSecretsState.noPerson
          : WebSecretsState.off,
    );
    if (changed) onChanged?.call();
  }

  void _clearRg4Projection() {
    candidate = null;
    _commonDoc = null;
    _publicationCandidate = null;
    _needsWishRepair = false;
    personView = null;
  }

  /// Resolves the access identity independently of the root used to open
  /// the common. Returns the verified history to persist with the snapshot.
  Future<Map<String, Object?>?> _refreshRg4Identity(
    int g,
    V2Snapshot snap,
    VaultJson data,
    RegistryView? verified,
    DeviceKeys keys,
    FamilyDoc doc, {
    required Set<String> retiredWebCredentials,
    bool hasCommon = true,
  }) async {
    final pin = _pairingMobile(data);
    final webId = auth.deviceId;
    final webCredential = activeCredential(snap.devices, webId);
    final registry = verified?.registry;
    final phoneCredential = pin == null
        ? null
        : activeCredential(snap.devices, pin.deviceId);
    if (pin != null && _pairingMobileRevoked(snap, verified, pin)) {
      _closeRg4Identity(WebFamilyAccess.revoked);
      return null;
    }
    if (pin == null ||
        pin.deviceId == webId ||
        registry == null ||
        phoneCredential?.role != 'device' ||
        webCredential?.role != 'web' ||
        (webCredential?.approvedBy != null &&
            webCredential!.approvedBy != pin.deviceId) ||
        !_signedPairingMobiles(
          registry,
          keys,
          pin.deviceId,
        ).any((host) => constantTimeEquals(host.signingKey, pin.signingKey))) {
      _closeRg4Identity(WebFamilyAccess.rePair);
      return null;
    }

    final live = livePeopleOf(doc);
    final RegistryView root;
    try {
      root =
          verified!.me == pin.deviceId &&
              constantTimeEquals(verified.self.signingKey, pin.signingKey)
          ? verified
          : await registry.viewFor(
              me: pin.deviceId,
              mySigningKey: pin.signingKey,
              livePeople: live,
              rules: IdentityRules.common4,
              retiredWebCredentials: retiredWebCredentials,
            );
    } on RegistryException {
      _closeRg4Identity(WebFamilyAccess.rePair);
      return null;
    }
    _check(g);
    if (root.selfRevoked || root.explicitlyRevoked.contains(webId)) {
      _closeRg4Identity(WebFamilyAccess.revoked);
      return null;
    }
    final web = root.member(webId);
    if (!root.selfApproved ||
        root.revokedByOthers ||
        root.self.kind != DeviceKind.mobile ||
        web == null ||
        web.kind != DeviceKind.web ||
        !constantTimeEquals(web.signingKey, keys.publicKeys.signing) ||
        !constantTimeEquals(web.agreementKey, keys.publicKeys.agreement)) {
      _closeRg4Identity(WebFamilyAccess.rePair);
      return null;
    }

    final mine = root.myPerson;
    final previous = data[kWebPairingPeopleField];
    final previousPerson = previous is Map ? previous['personId'] : null;
    final former = {
      ...webPairingHistory(data),
      if (previousPerson case final String id when id != mine) id,
      if (data['personId'] case final String id when id != mine) id,
      if (web.personId case final String id when id != mine) id,
      for (final record in registry.records)
        if (record.deviceId == root.me &&
            record.kind == DeviceKind.mobile &&
            record.digest != root.self.recordDigest &&
            constantTimeEquals(record.keys.signing, pin.signingKey))
          ?record.personId,
    };
    final remembered = <String, Object?>{
      'personId': mine,
      'history': former.toList()..sort(),
    };

    if (!hasCommon) {
      _closeRg4Identity(WebFamilyAccess.checking);
      return remembered;
    }
    if (mine == null || !live.contains(mine)) {
      _closeRg4Identity(WebFamilyAccess.noPerson);
      return remembered;
    }
    final identity = PersonViewIdentity.web(
      root: root,
      webDeviceId: webId,
      localPersonId: data['personId'] as String?,
      rootHistory: former,
    );
    if (identity.state != PersonIdentityState.webApproved) {
      _closeRg4Identity(WebFamilyAccess.rePair);
      return null;
    }
    final screen = await _verifiedScreenView(
      registry,
      root,
      keys,
      retiredWebCredentials: retiredWebCredentials,
    );
    _check(g);
    if (screen == null || screen.revokedByOthers) {
      _closeRg4Identity(WebFamilyAccess.rePair);
      return null;
    }
    status = WebSyncStatus.confirmed;
    _rg4Access = WebFamilyAccess.open;
    screenView = screen;
    phonePeople = former;
    _rg4Identity = identity;
    secrets.configureForCommonV4(
      phoneView: root,
      personId: mine,
      nextState: WebSecretsState.open,
      people: live.difference(identity.ownHiddenPeople),
    );
    final previousView = personView;
    if (previousView != null &&
        (previousView.personId != mine ||
            !previousView.ownPeople.containsAll(identity.ownHiddenPeople))) {
      _clearRg4Projection();
      onChanged?.call();
    }
    return remembered;
  }

  /// Reconciles legacy queue entries and authenticated inbox outcomes (`s`,
  /// `ps`, `x`) once against a confirmed RG 4 common, committing updates,
  /// receipts and legacy inbox history cleanup in a single atomic transaction.
  Future<void> _reconcileLegacyQueueIfNeeded(
    int g,
    FamilyDoc confirmedRg4,
  ) async {
    final blocked = await queue.blockedPeople();
    _check(g);
    final pv = PersonView.fromDoc(confirmedRg4, _rg4Identity!);
    var discarded = 0;
    await queue.rewriteAtomic(
      plan: (current, data) {
        final history = parseWebInboxHistory(data[kWebInboxField]);
        final reconciliation = reconcileLegacyWebQueue(
          entries: current,
          confirmedRg4: confirmedRg4,
          personView: pv,
          inboxHistory: history,
          inboxOutcomes: parseWebInboxOutcomes(data[kWebInboxOutcomesField]),
          blockedPeople: blocked,
          ownPeople: pv.ownPeople,
          registryView: view,
          syncId: auth.syncId,
          owner: auth.deviceId,
          ownerRecord: view?.member(auth.deviceId)?.recordDigest,
          confirmedVersion: version,
        );
        discarded = reconciliation.discardedCount;
        return (
          entries: reconciliation.entryUpdates,
          acknowledgements: reconciliation.acknowledgements,
          data: reconciliation.clearLegacyInboxHistory
              ? (Map<String, Object?>.of(data)
                  ..remove(kWebInboxField)
                  ..[kWebLegacyReconciledField] = true)
              : null,
        );
      },
    );
    _check(g);
    discardedSecretCount += discarded;
  }

  /// Pre-cutover migration bridge (ADR 0011): once this web has accepted the
  /// privacy notice and announced `commonFormat: 4`, publishes its signed
  /// [LegacyInventory] (including `webQueue` entries or empty) and answers
  /// finalizer contribution requests assigned to this web.
  Future<bool> _syncLegacyMigration(int g, V2Snapshot snap) async {
    if (_isCommonV4 ||
        !rg4Ready ||
        !rg4PrivacyNoticeAccepted ||
        status != WebSyncStatus.confirmed) {
      _confirmedMigrationInventory = null;
      return false;
    }
    final identity = auth;
    final mine = activeCredential(snap.devices, identity.deviceId);
    if (mine == null || mine.commonFormat < kCommonEnvelopeV4Version) {
      _confirmedMigrationInventory = null;
      return false;
    }
    final v = view;
    final data = vault.opened.data;
    final selfMember = v?.member(identity.deviceId);
    if (v == null || selfMember == null || data['registryLocal'] == null) {
      _confirmedMigrationInventory = null;
      return false;
    }

    final entries = await queue.entries();
    _check(g);
    final queueSources = <String, PendingEntry>{};
    final inventoryEntries = <LegacyInventoryEntry>[];
    for (final entry in entries) {
      // What was set aside is no source: nothing sends it, it stays in this
      // queue after the cut, and whatever an inbox already carried is a source
      // of its own. Listed here, the phones would wait for it for ever.
      if (entry.commonV4 || entry.setAside) continue;
      final person = entry.inboxPerson;
      final hasPerson = person != null && kSyncIdPattern.hasMatch(person);
      final inventoryEntry = webQueueInventoryEntry(entry);
      inventoryEntries.add(inventoryEntry);
      // Keep ambiguous or undoable sources in the signed inventory and wait
      // until their provenance and intent can be verified before sending data.
      if (hasPerson && entry.publishAfter == null) {
        queueSources[inventoryEntry.id] = entry;
      }
    }
    inventoryEntries.sort((a, b) => a.id.compareTo(b.id));
    final desiredEntriesJson = canonicalJsonOf(
      inventoryEntries.map((e) => e.toJson()).toList(),
    );
    final confirmation = (
      generation: g,
      syncId: identity.syncId,
      deviceId: identity.deviceId,
      credential: sha256Hex(identity.credential),
      record: selfMember.recordDigest,
      version: snap.version,
      entries: desiredEntriesJson,
    );
    if (_confirmedMigrationInventory == confirmation) return false;
    // A changed snapshot can carry a new request or invalidate the old
    // inventory. Only a verified manifest can establish a new confirmation.
    _confirmedMigrationInventory = null;
    final registry = await DeviceRegistry.fromLocalStoreJson(
      data['registryLocal'],
    );
    _check(g);
    final myRecord = registry.recordByDigest(selfMember.recordDigest);
    if (myRecord == null) return false;
    final V2MigrationResult<V2MigrationManifest> got;
    try {
      got = await transport.getMigration(auth, version: snap.version);
    } on V2MigrationException {
      return false;
    } on SyncTransportException catch (e) {
      if (e.failure == SyncFailure.unauthorized) rethrow;
      return false;
    }
    _check(g);
    if (got is V2MigrationStale<V2MigrationManifest>) return true;
    if (got is! V2MigrationOk<V2MigrationManifest>) return false;
    final manifest = got.value;
    if (manifest.closed || got.version != snap.version) return false;

    V2MigrationInventoryStatus? existingInv;
    for (final inv in manifest.inventories) {
      if (inv.signed.inventory.owner == auth.deviceId) {
        existingInv = inv;
        break;
      }
    }
    final existingEntriesJson = existingInv == null
        ? null
        : canonicalJsonOf(
            existingInv.signed.inventory.entries
                .map((e) => e.toJson())
                .toList(),
          );
    final savedInvRev = data[kWebMigrationInventoryRevisionField];
    final lastLocalRev = savedInvRev is int ? savedInvRev : 0;
    if (existingInv == null ||
        existingInv.stale ||
        existingInv.signed.inventory.syncId != auth.syncId ||
        desiredEntriesJson != existingEntriesJson ||
        !await existingInv.signed.verify(myRecord)) {
      final keys = await DeviceKeys.fromJson(
        Map<String, Object?>.from(data['deviceKeys'] as Map),
      );
      _check(g);
      final nextRev =
          max(lastLocalRev, existingInv?.signed.inventory.revision ?? 0) + 1;
      await vault.saveData({
        ...vault.opened.data,
        kWebMigrationInventoryRevisionField: nextRev,
      });
      _check(g);
      final inventory = LegacyInventory(
        listId: listId,
        syncId: auth.syncId,
        owner: auth.deviceId,
        ownerRecord: myRecord.digest,
        revision: nextRev,
        entries: inventoryEntries,
      );
      final signed = await SignedLegacyInventory.sign(
        inventory,
        record: myRecord,
        signer: keys,
      );
      _check(g);
      try {
        final put = await transport.putMigrationInventory(
          auth,
          version: snap.version,
          inventory: signed,
        );
        _check(g);
        if (put is V2MigrationOk || put is V2MigrationStale) return true;
      } on V2MigrationResponseLost {
        return true;
      } on V2MigrationException {
        return false;
      }
      return false;
    }

    _check(g);
    final assigned = manifest.requests.where(
      (req) =>
          req.assignedTo == auth.deviceId &&
          req.assignedRecord == myRecord.digest &&
          req.contributionSha256 == null,
    );
    if (assigned.isEmpty) {
      _confirmedMigrationInventory = confirmation;
      return false;
    }
    final keys = await DeviceKeys.fromJson(
      Map<String, Object?>.from(data['deviceKeys'] as Map),
    );
    _check(g);
    // Fulfill contribution requests assigned to this web by the finalizer.
    final List<int>? commonSecret;
    final CommonKeyMode mode;
    final String? kid;
    if (commonStatus != null) {
      final sealing = _sealing;
      if (sealing == null) return false;
      mode = CommonKeyMode.epoch;
      kid = sealing.kid;
      commonSecret = sealing.secret;
    } else {
      mode = CommonKeyMode.simple;
      kid = null;
      commonSecret = FamilyKey.fromBase64Url(data['familyKey'] as String).bytes;
    }
    final currentInv = existingInv.signed.inventory;
    for (final req in assigned) {
      final requester = v.member(req.requestedBy);
      final requesterCredential = activeCredential(
        snap.devices,
        req.requestedBy,
      );
      if (requester?.kind != DeviceKind.mobile ||
          requester?.recordDigest != req.requestedByRecord ||
          requesterCredential == null ||
          requesterCredential.role == 'web' ||
          requesterCredential.commonFormat < kCommonEnvelopeV4Version) {
        continue;
      }
      final desc = req.source.descriptor;
      if (desc['listId'] != listId || desc['syncId'] != auth.syncId) continue;
      final request = <String, Object?>{
        'requestId': req.requestId,
        'requestedBy': req.requestedBy,
        'requestedByRecord': req.requestedByRecord,
        'assignedTo': req.assignedTo,
        'assignedRecord': req.assignedRecord,
        'sourceId': req.source.sourceId,
        'descriptor': desc,
        'mode': mode.wireValue,
        'kid': kid,
      };
      final journal = vault.opened.data[_webMigrationContributionField];
      final canResume =
          journal is Map &&
          canonicalJsonOf(journal['request']) == canonicalJsonOf(request) &&
          (desc['kind'] != 'webQueue' || queueSources.containsKey(desc['id']));
      if (canResume) {
        final sealed = LegacyContributionEnvelope.fromJson(journal['envelope']);
        if (await _putLegacyContribution(g, snap, req, sealed)) return true;
        continue;
      }
      LegacyContributionPayload? payload;
      if (desc['kind'] == 'webQueue' && desc['id'] is String) {
        final match = queueSources[desc['id'] as String];
        if (match != null) {
          LegacyInventoryEntry? invEntry;
          for (final e in currentInv.entries) {
            if (e.id == desc['id']) {
              invEntry = e;
              break;
            }
          }
          if (invEntry != null &&
              legacyMigrationDigest(currentInv.descriptor(invEntry)) ==
                  req.source.sourceId) {
            payload = LegacyContributionPayload(
              descriptor: desc,
              records: webQueueRecords(match),
              provenance: [
                {
                  'kind': 'webQueue',
                  'entryId': match.id,
                  'personId': match.inboxPerson,
                },
              ],
              seen: const {},
            );
          }
        }
      } else if (desc['kind'] == 'inbox' &&
          desc['writer'] == auth.deviceId &&
          desc['writerRecord'] == myRecord.digest &&
          desc['personId'] is String) {
        final person = desc['personId'] as String;
        final gotSlot = await transport.getSlot(
          auth,
          version: snap.version,
          personId: person,
          deviceId: auth.deviceId,
        );
        _check(g);
        if (gotSlot is V2SlotStale) return true;
        if (gotSlot is V2SlotOk) {
          try {
            final slot = SealedSlot.parse(gotSlot.data);
            final surpriseKey = secrets.keyring.keyFor(
              person,
              slot.header.epoch,
              slot.header.kid,
            );
            if (surpriseKey != null &&
                slot.header.personId == person &&
                slot.header.writer == auth.deviceId &&
                slot.header.epoch == desc['epoch'] &&
                slot.header.kid == desc['kid'] &&
                slot.header.revision == req.source.revision &&
                sha256Hex(slot.bytes) == req.source.sha256) {
              final openedSlot = await slot.open(
                key: surpriseKey,
                signingKey: keys.publicKeys.signing,
                expectedListId: listId,
              );
              _check(g);
              payload = LegacyContributionPayload(
                descriptor: desc,
                records: openedSlot.doc.toJson(),
                provenance: [
                  {
                    'kind': 'inbox',
                    'personId': person,
                    'epoch': slot.header.epoch,
                    'revision': slot.header.revision,
                  },
                ],
                seen: const {},
              );
            }
          } on ProtectedEnvelopeException {
            // Unreadable inbox slot; cannot contribute it.
          }
        }
      }
      if (payload == null) continue;
      final header = LegacyContributionHeader(
        listId: listId,
        syncId: auth.syncId,
        requestId: req.requestId,
        sourceId: req.source.sourceId,
        sourceRevision: req.source.revision,
        sourceSha256: req.source.sha256,
        from: auth.deviceId,
        fromRecord: myRecord.digest,
        mode: mode,
        kid: kid,
      );
      final sealed = await LegacyContributionEnvelope.seal(
        header: header,
        payload: payload,
        commonSecret: commonSecret,
        record: myRecord,
        signer: keys,
      );
      _check(g);
      await vault.saveData({
        ...vault.opened.data,
        _webMigrationContributionField: {
          'request': request,
          'envelope': sealed.toJson(),
        },
      });
      _check(g);
      if (await _putLegacyContribution(g, snap, req, sealed)) return true;
    }
    return false;
  }

  Future<bool> _putLegacyContribution(
    int g,
    V2Snapshot snap,
    V2MigrationRequest request,
    LegacyContributionEnvelope envelope,
  ) async {
    try {
      final result = await transport.putMigrationSource(
        auth,
        version: snap.version,
        request: request,
        envelope: envelope,
      );
      _check(g);
      return result is V2MigrationOk || result is V2MigrationStale;
    } on V2MigrationResponseLost {
      return true;
    } on V2MigrationException {
      return false;
    }
  }

  /// Rebuilds the screen view and the session surprises from snapshot [s]
  /// (1.0.6, ADR 0009). [root] is the verified phone view of this read.
  Future<void> _refreshSecrets(
    int g,
    V2Snapshot s,
    DeviceRegistry? registry,
    RegistryView? root,
    DeviceKeys keys,
  ) async {
    final inherited = webPairingHistory(vault.opened.data);
    if (registry == null || root == null) {
      screenView = null;
      phonePeople = inherited.toSet();
      secrets.clear();
      return;
    }
    final screen = await _verifiedScreenView(registry, root, keys);
    _check(g);
    final history = {
      ...inherited,
      if (screen != null) ...webPhonePeople(registry, screen),
    };
    if (status != WebSyncStatus.confirmed) {
      secrets.clear();
      if (screen != null &&
          root.everMembers.contains(screen.me) &&
          !_webVoucherIsPending(s, registry, root, screen.self)) {
        secrets.state = WebSecretsState.reconnect;
      }
    } else {
      await secrets.refresh(
        snap: s,
        root: root,
        webDeviceId: auth.deviceId,
        keys: keys,
        transport: transport,
        auth: auth,
        check: () => _check(g),
      );
      _check(g);
      if (secrets.opened.isNotEmpty) {
        final data = vault.opened.data;
        final existing = parseWebInboxOutcomes(data[kWebInboxOutcomesField]);
        final merged = mergeInboxOutcomesFromSecrets(
          existing: existing,
          secrets: secrets,
          webDeviceId: auth.deviceId,
        );
        final encoded = encodeWebInboxOutcomes(merged);
        if (encoded.isNotEmpty &&
            canonicalJsonOf(encoded) !=
                canonicalJsonOf(data[kWebInboxOutcomesField])) {
          await vault.saveData({...data, kWebInboxOutcomesField: encoded});
          _check(g);
        }
      }
    }
    screenView = screen;
    phonePeople = history;
  }

  // ----------------------------------------------------------------------
  // ADR 0010 (1.0.7): own wishes and wish plans from the web.

  /// The fixed enrollment person in RG 1/2 or the QR mobile's person in RG 4.
  String? get ownPersonId => isCommonV4
      ? familyAccess == WebFamilyAccess.open
            ? _rg4Identity!.personId
            : null
      : vault.opened.data['personId'] as String?;

  /// Whether the screen must show the fixed «Sorpresas» block of this web's
  /// own person (see [ownPersonId]).
  bool get showsOwnSurprisesBlock => ownPersonId != null;

  /// The public common (see [_commonDoc]); null before the first candidate.
  FamilyDoc? get publicDoc => _commonDoc;

  /// The newest stamp the public clock must follow: only the saved common and
  /// the public actions in the queue. Opened secrets, inbox changes and plans
  /// never enter it, so a private edit cannot move the next public stamp.
  Hlc? get publicStamp => _commonDoc?.maxStamp;

  /// A clock for public actions of this web (wishes, gifts...).
  HlcClock newPublicClock() =>
      HlcClock(node: auth.deviceId, last: publicStamp);

  /// The newest stamp of the private scope of [personId]: what the phones
  /// wrote in it plus the changes of this web waiting for its inbox. Kept
  /// apart from [publicStamp].
  Hlc? scopeStamp(String personId) {
    Hlc? newest = secrets.opened[personId]?.doc.maxStamp;
    for (final entry in _inbox[personId] ?? const <PendingEntry>[]) {
      final stamp = entry.delta.maxStamp;
      if (stamp != null && (newest == null || stamp > newest)) newest = stamp;
    }
    return newest;
  }

  /// A clock for private changes of the scope of [personId].
  HlcClock newScopeClock(String personId) =>
      HlcClock(node: auth.deviceId, last: scopeStamp(personId));

  /// Ids of the gifts that only exist in opened scopes or the inbox: they are
  /// never part of the public clock.
  Set<String> get secretGiftIds => {
    for (final scope in secrets.opened.values)
      ...?scope.doc.collections[Collections.gifts]?.keys,
    for (final list in _inbox.values)
      for (final e in list)
        ...?e.delta.collections[Collections.gifts]?.keys,
  };

  /// [doc] without the gifts that only exist in opened scopes or the inbox:
  /// what a public clock may follow.
  FamilyDoc withoutSecrets(FamilyDoc doc) {
    final secret = secretGiftIds;
    final gifts = doc.collections[Collections.gifts];
    if (secret.isEmpty || gifts == null) return doc;
    return FamilyDoc(
      listId: doc.listId,
      collections: {
        ...doc.collections,
        Collections.gifts: {
          for (final e in gifts.entries)
            if (!secret.contains(e.key)) e.key: e.value,
        },
      },
    );
  }

  /// The private scope of [personId] as the web sees it: what its phones
  /// wrote plus the web's own changes waiting for its inbox (gifts and wish
  /// plans). In RG 4, returns the [PersonView] document when [personId] is a
  /// visible non-own person. Null unless that person's surprises are open.
  /// Never exists for people hidden by the web's pairing identity.
  FamilyDoc? scopeDocFor(String personId) {
    if (_isCommonV4) {
      final pv = personView;
      if (pv == null ||
          !pv.hasApprovedIdentity ||
          pv.ownPeople.contains(personId) ||
          pv.doc.record(Collections.recipients, personId)?.isDeleted != false) {
        return null;
      }
      return pv.doc;
    }
    final recipient = _commonDoc?.record(Collections.recipients, personId);
    if (phonePeople.contains(personId) || recipient?.isDeleted == true) {
      return null;
    }
    final opened = secrets.opened[personId];
    if (opened == null) return null;
    var scope = opened.doc;
    for (final entry in _inbox[personId] ?? const <PendingEntry>[]) {
      scope = scope.merge(_scopeBits(entry.delta, scope.listId));
    }
    return scope;
  }

  /// The wish rows of [personId] with their plans (claimed, in conflict,
  /// removed from the list). Empty unless that person's surprises are open.
  List<WishPlanRow> wishPlanRows(String personId) {
    if (_isCommonV4) {
      return personView?.wishPlanRows(personId) ?? const [];
    }
    final scope = scopeDocFor(personId);
    final common = _commonDoc;
    if (scope == null || common == null) return const [];
    return deriveWishPlanRows(
      common: common,
      scope: scope,
      recipientId: personId,
    );
  }

  /// The web signs for its current person using its own device keys.
  Future<WishContext?> wishContext() async {
    final commonV4 = isCommonV4;
    if (commonV4 && familyAccess != WebFamilyAccess.open) return null;
    final root = secrets.view ?? view;
    if (root == null) return null;
    final keys = await DeviceKeys.fromJson(
      Map<String, Object?>.from(vault.opened.data['deviceKeys'] as Map),
    );
    return WishContext.web(
      rootView: () => secrets.view ?? view ?? root,
      webDeviceId: auth.deviceId,
      webKeys: keys,
      canWrite: () =>
          !(commonV4 || isCommonV4) || familyAccess == WebFamilyAccess.open,
    );
  }

  /// Creates an own wish of this web's person, queued as a public change.
  /// Works without any surprise key (the web of P never opens P's).
  Future<WishWrite> createOwnWish(VisibleWishPatch patch, {String? id}) =>
      _ownWishAction((doc, clock, ctx) => doc.createOwnWish(clock, ctx, patch, id: id));

  /// Edits an own wish, queued as a public change.
  Future<WishWrite> editOwnWish(String wishId, VisibleWishPatch patch) =>
      _ownWishAction((doc, clock, ctx) => doc.editVisibleWish(clock, ctx, wishId, patch));

  /// Removes an own wish (a tombstone), queued as a public change.
  Future<WishWrite> removeOwnWish(String wishId) =>
      _ownWishAction((doc, clock, ctx) => doc.removeWish(clock, ctx, wishId));

  Future<WishWrite> _ownWishAction(
    WishWrite Function(FamilyDoc doc, HlcClock clock, WishContext ctx) act,
  ) => _serial((g) async {
    final ctx = await wishContext();
    final before = _commonDoc;
    if (ctx == null || before == null) {
      throw const WebOperationException('wishUnavailable');
    }
    _check(g);
    final write = act(before, newPublicClock(), ctx);
    if (!write.ok) return write;
    _validateOwnWishes(before, write.doc, ctx);
    await _save(g, before, write.doc, ownWishes: true);
    return write;
  });

  /// The web writes only wishes of its own person, as it resolves from its
  /// record: new ones are not suggestions, nothing changes recipient or
  /// author, and a dead wish stays dead.
  void _validateOwnWishes(FamilyDoc before, FamilyDoc after, WishContext ctx) {
    final author = ctx.resolve(listId);
    if (!author.ok) throw const WebOperationException('wishAuthor');
    final person = author.author!.personId;
    final delta = webDelta(before, after);
    for (final r in delta.collections[Collections.wishes]?.values ??
        const <SyncRecord>[]) {
      final result = after.record(Collections.wishes, r.id)!;
      final old = before.record(Collections.wishes, r.id);
      var ok = validateWishRecord(result) == null;
      if (old == null) {
        ok =
            ok &&
            !result.isDeleted &&
            result['recipientId'] == person &&
            result['authorPersonId'] == person &&
            result['suggested'] == false;
      } else {
        ok = ok && !old.isDeleted && old['recipientId'] == person;
        if (ok && !result.isDeleted) {
          for (final name in const [
            'recipientId',
            'authorPersonId',
            'suggested',
          ]) {
            ok = ok && result[name] == old[name];
          }
        }
      }
      if (!ok) throw const WebOperationException('wishInvalid');
    }
  }

  /// Takes a wish of someone else for this web's person: in RG 4 writes
  /// directly to `Collections.wishPlans` in the common; before cutover writes
  /// a private plan for that person's inbox (W5).
  Future<WishPlanWrite> claimWish(
    String wishId, {
    String? giverId,
    String? planId,
  }) {
    final recipient = _commonDoc?.record(Collections.wishes, wishId)?[
      'recipientId'
    ];
    return _planAction(
      recipient is String ? recipient : null,
      (scope, clock, view, common, commonFormat) => scope.claimWish(
        clock,
        view,
        common,
        wishId,
        planId: planId,
        giverId: giverId,
        commonFormat: commonFormat,
      ),
    );
  }

  /// Edits a plan of this web's person.
  Future<WishPlanWrite> editPlan(
    String personId,
    String planId,
    PrivatePlanPatch patch,
  ) => _planAction(
    personId,
    (scope, clock, view, _, commonFormat) => scope.editPlan(
      clock,
      view,
      planId,
      patch,
      commonFormat: commonFormat,
    ),
  );

  /// Releases a plan of this web's person (the wish becomes available).
  Future<WishPlanWrite> releasePlan(String personId, String planId) =>
      _planAction(
        personId,
        (scope, clock, view, _, commonFormat) => scope.releasePlan(
          clock,
          view,
          planId,
          commonFormat: commonFormat,
        ),
      );

  /// Whether every phone entitled to read [personId]'s surprises announces it
  /// understands wish plans (a 1.0.6 would reject the whole scope, gifts
  /// included). In RG 4 wish plans are native for all approved non-own people.
  bool wishPlansAllowedFor(String personId) {
    if (isCommonV4) {
      final pv = personView;
      return pv != null &&
          pv.hasApprovedIdentity &&
          !pv.ownPeople.contains(personId) &&
          secrets.writablePeople.contains(personId);
    }
    final v = secrets.view;
    final opened = secrets.opened[personId];
    if (v == null || opened == null) return false;
    return wishPlansAllowed([
      for (final device in v.entitledDevices(personId)) opened.parts[device],
    ]);
  }

  Future<WishPlanWrite> _planAction(
    String? personId,
    WishPlanWrite Function(
      FamilyDoc scope,
      HlcClock clock,
      RegistryView view,
      FamilyDoc common,
      bool commonFormat,
    )
    act,
  ) => _serial((g) async {
    if (_isCommonV4) {
      final pv = personView;
      final phoneView = secrets.view;
      if (personId == null ||
          pv == null ||
          familyAccess != WebFamilyAccess.open ||
          pv.ownPeople.contains(personId) ||
          phoneView == null ||
          !secrets.writablePeople.contains(personId)) {
        return WishPlanWrite.failed(
          pv?.doc ?? FamilyDoc.empty(listId),
          WishPlanError.unavailable,
        );
      }
      final scope = pv.doc;
      final write = act(scope, newPublicClock(), phoneView, scope, true);
      if (!write.ok) return write;
      final delta = webDelta(scope, write.scope);
      for (final c in delta.collections.entries) {
        if (c.value.isNotEmpty && c.key != Collections.wishPlans) {
          throw const WebOperationException('restrictedDocument');
        }
      }
      final plans = delta.collections[Collections.wishPlans];
      if (plans == null || plans.isEmpty) return write;
      _check(g);
      await queue.add(
        delta,
        commonV4: true,
        newPlans: {
          for (final id in plans.keys)
            if (scope.record(Collections.wishPlans, id) == null) id,
        },
      );
      _check(g);
      await _candidate(g);
      return write;
    }
    final view = secrets.view;
    final common = _commonDoc;
    final scope = personId == null ? null : scopeDocFor(personId);
    if (personId == null ||
        view == null ||
        common == null ||
        scope == null ||
        !secrets.writablePeople.contains(personId)) {
      return WishPlanWrite.failed(
        scope ?? FamilyDoc.empty(listId),
        WishPlanError.unavailable,
      );
    }
    if (!wishPlansAllowedFor(personId)) {
      return WishPlanWrite.failed(scope, WishPlanError.devicesNeedUpdate);
    }
    final write = act(scope, newScopeClock(personId), view, common, false);
    if (!write.ok) return write;
    final delta = webDelta(scope, write.scope);
    for (final c in delta.collections.entries) {
      if (c.value.isNotEmpty && c.key != ScopeCollections.wishPlans) {
        throw const WebOperationException('restrictedDocument');
      }
    }
    final plans = delta.collections[ScopeCollections.wishPlans];
    if (plans == null || plans.isEmpty) return write;
    _check(g);
    await queue.add(
      delta,
      kind: PendingKind.privateScope,
      inboxPerson: personId,
      newPlans: {
        for (final id in plans.keys)
          if (scope.record(ScopeCollections.wishPlans, id) == null) id,
      },
    );
    _check(g);
    await _candidate(g);
    return write;
  });

  /// The scope collections of [delta] (gifts and wish plans) as a document.
  FamilyDoc _scopeBits(FamilyDoc delta, String listId) => FamilyDoc(
    listId: listId,
    collections: {
      Collections.gifts: delta.collections[Collections.gifts] ?? const {},
      if ((delta.collections[ScopeCollections.wishPlans] ?? const {})
          .isNotEmpty)
        ScopeCollections.wishPlans:
            delta.collections[ScopeCollections.wishPlans]!,
    },
  );

  /// The only person whose protected gifts [entry] touches, if it touches
  /// nothing but gifts of exactly one person who is not this web's: then it
  /// goes to that person's inbox. Null otherwise (set aside).
  String? _inboxPerson(PendingEntry entry, FamilyDoc common) {
    for (final c in entry.delta.collections.entries) {
      if (c.value.isNotEmpty && c.key != Collections.gifts) return null;
    }
    final gifts = entry.delta.collections[Collections.gifts];
    if (gifts == null || gifts.isEmpty) return null;
    final people = <String>{};
    for (final r in gifts.values) {
      people.addAll(entry.giftPeople[r.id] ?? const []);
      for (final id in [
        r['recipientId'],
        common.record(Collections.gifts, r.id)?['recipientId'],
      ]) {
        if (id is String) people.add(id);
      }
    }
    if (people.length != 1) return null;
    final person = people.single;
    final mine = vault.opened.data['personId'];
    if (person == mine || person == secrets.person) return null;
    return person;
  }

  /// What the web shows and edits with surprises open: the common lane, the
  /// opened scopes with the inbox entries on top, without the gifts of a
  /// protected person it cannot open and without its own person's.
  FamilyDoc _secretCandidate(
    FamilyDoc common,
    Map<String, List<PendingEntry>> inbox,
  ) {
    final gifts = <String, SyncRecord>{
      ...?common.collections[Collections.gifts],
    };
    final secretIds = <String>{};
    for (final e in secrets.opened.entries) {
      if (common.record(Collections.recipients, e.key)?.isDeleted == true) {
        continue;
      }
      var scope = e.value.doc;
      for (final entry in inbox[e.key] ?? const <PendingEntry>[]) {
        scope = scope.merge(
          FamilyDoc(
            listId: scope.listId,
            collections: {
              Collections.gifts:
                  entry.delta.collections[Collections.gifts] ?? const {},
            },
          ),
        );
      }
      for (final record
          in scope.collections[Collections.gifts]?.values ??
              const <SyncRecord>[]) {
        gifts[record.id] = record;
        if (!record.isDeleted) secretIds.add(record.id);
      }
    }
    final v = secrets.view;
    final protected = <String>{
      for (final e in publishedPolicies(common).entries)
        if (e.value.hideOwnGifts) e.key,
      if (v != null)
        for (final p in secrets.slots.people)
          if (secrets.slots.authenticatedPolicy(p, v)?.hideOwnGifts == true) p,
      ...secrets.opened.keys,
    };
    final own = screenHiddenPeople;
    gifts.removeWhere(
      (id, record) =>
          (protected.contains(record['recipientId']) &&
              !secretIds.contains(id)) ||
          own.contains(record['recipientId']),
    );
    return FamilyDoc(
      listId: common.listId,
      collections: {...common.collections, Collections.gifts: gifts},
    );
  }

  Map<String, List<WebInboxRecord>> _inboxHistory() =>
      parseWebInboxHistory(vault.opened.data[kWebInboxField]);

  Future<void> _saveInboxHistory(
    int g,
    Map<String, List<WebInboxRecord>> history,
  ) async {
    await vault.saveData({
      ...vault.opened.data,
      kWebInboxField: encodeWebInboxHistory(history),
    });
    _check(g);
  }

  int _inboxRevision(String person) {
    final raw = vault.opened.data[kWebInboxRevisionField];
    final r = raw is Map ? raw[person] : null;
    return r is int ? r : 0;
  }

  Future<void> _saveInboxRevision(int g, String person, int revision) async {
    final raw = vault.opened.data[kWebInboxRevisionField];
    await vault.saveData({
      ...vault.opened.data,
      kWebInboxRevisionField: {
        if (raw is Map)
          for (final e in raw.entries)
            if (e.key is String && e.value is int) e.key as String: e.value,
        person: max(revision, _inboxRevision(person)),
      },
    });
    _check(g);
  }

  /// One inbox write. A refusal the web cannot fix by retrying soon (cap,
  /// size, renewal freeze, an old Worker without the route...) holds that
  /// inbox for [kWebInboxHold] and returns null, so the common still
  /// publishes (security review, M3). Network, server, rate and credential
  /// failures go up as always.
  Future<V2WriteResult?> _putInbox(
    int g,
    V2Snapshot snap,
    String person,
    Uint8List? data,
  ) async {
    try {
      final put = await transport.putWebSlot(
        auth,
        version: snap.version,
        personId: person,
        commonFormat: isFamilyEnvelope(snap.common)
            ? kFamilyEnvelopeVersion
            : kSimpleEnvelopeVersion,
        data: data,
      );
      _check(g);
      if (put is V2WriteOk) _inboxHeld.remove(person);
      return put;
    } on SyncTransportException catch (e) {
      _check(g);
      if (const {
        SyncFailure.network,
        SyncFailure.server,
        SyncFailure.rateLimited,
        SyncFailure.unauthorized,
      }.contains(e.failure)) {
        rethrow;
      }
      _inboxHeld[person] = now().add(kWebInboxHold);
      onError?.call(e);
      return null;
    }
  }

  /// Confirms, seals or removes this web's inbox slots (1.0.6, ADR 0009,
  /// A.8.5). An entry is confirmed when a slot of a phone of the web's
  /// person already holds it, or declares (`s[web]`) an inbox that held it.
  /// Returns true after a write (the version moved).
  bool _entryHasPlans(PendingEntry e) =>
      (e.delta.collections[ScopeCollections.wishPlans] ?? const {}).isNotEmpty;

  Future<bool> _syncInbox(int g, V2Snapshot snap) async {
    final v = secrets.view;
    final me = auth.deviceId;
    final history = _inboxHistory();
    final ownSlots = {
      for (final ref in snap.slots)
        if (ref.deviceId == me) ref.personId,
    };
    FamilyDoc? confirmed;
    var acked = false;
    final people = {
      ..._inbox.keys,
      ...history.keys,
      ...ownSlots,
    }.toList()..sort();
    for (final person in people) {
      final held = _inboxHeld[person];
      final waitHeld = held != null && now().isBefore(held);
      if (_commonDoc?.record(Collections.recipients, person)?.isDeleted ==
          true) {
        final common = confirmed ??= await savedCommon();
        _check(g);
        if (common.record(Collections.recipients, person)?.isDeleted != true) {
          continue;
        }
        _heldPlans.remove(person);
        if (history.remove(person) != null) await _saveInboxHistory(g, history);
        if (ownSlots.contains(person) && !waitHeld) {
          final put = await _putInbox(g, snap, person, null);
          if (put is V2WriteNotFound) {
            _disconnect();
            return false;
          }
          if (put != null) return true;
        }
        continue;
      }
      if (v == null || secrets.person == null) continue;
      final opened = secrets.opened[person];
      if (opened == null) continue;
      final all = _inbox[person] ?? const <PendingEntry>[];
      final phones = [
        for (final part in opened.parts.entries)
          if (part.key != me && secrets.ownPhone(part.key)) part.value,
      ];
      final past = history[person] ?? const [];
      final remaining = <PendingEntry>[];
      final receipts = <String, Object>{};
      var discarded = 0;
      for (final entry in all) {
        if (entry.publishAfter != null) continue;
        final gifts = _scopeBits(entry.delta, opened.doc.listId);
        final inSlot = phones.any((part) => part.doc.covers(gifts));
        // Match the exact revision declared in `s[web]`. An inbox recorded
        // before a failed PUT may never have reached the server. Entries in
        // a replaced inbox stay pending until a phone declares a revision
        // that included them (A-1). A rejection (`x[web]`) drops them with a
        // notice (B3). Plan declarations also carry proof that the reader of
        // that revision understood plans, even after relay or upgrade (B-1).
        final withPlans = _entryHasPlans(entry);
        var declared = false;
        var rejected = true;
        for (final part in phones) {
          final seen = part.seen[me];
          if (seen == null) continue;
          if (withPlans &&
              (part.wishPlans < kWishPlanCapability ||
                  part.planInboxSeen[me] != seen)) {
            continue;
          }
          WebInboxRecord? read;
          for (final h in past) {
            if (h.epoch == seen.epoch && h.revision == seen.revision) {
              read = h;
              break;
            }
          }
          if (read == null || !read.ids.contains(entry.id)) continue;
          declared = true;
          if (part.rejectedInboxes[me] != seen) {
            rejected = false;
          }
        }
        if (inSlot || (declared && !rejected)) {
          receipts[entry.id] = {'inbox': person};
        } else if (declared) {
          receipts[entry.id] = {
            'inbox': person,
            'dropped': true,
            'rejected': true,
          };
          discarded++;
        } else {
          remaining.add(entry);
        }
      }
      final waiting = all.any((e) => e.publishAfter != null);
      final writable = secrets.writablePeople.contains(person) && !waitHeld;
      // Gifts and wish plans never share an inbox (security review, A1/B3):
      // a phone that cannot read plans rejects the whole inbox, so a plan
      // can never take gift edits with it. Gift changes go first; plans
      // follow once none is left waiting.
      final plansAllowed = wishPlansAllowedFor(person);
      WebInboxBuild? build;
      var heldNow = 0;
      var deferredAny = false;
      for (final group
          in writable
              ? [
                  [
                    for (final e in remaining)
                      if (!_entryHasPlans(e)) e,
                  ],
                  [
                    for (final e in remaining)
                      if (_entryHasPlans(e)) e,
                  ],
                ]
              : const <List<PendingEntry>>[]) {
        if (group.isEmpty) continue;
        final next = buildWebInbox(
          personId: person,
          scope: opened.doc,
          webPersonId: secrets.person,
          plansAllowed: plansAllowed,
          entries: [
            for (final e in group)
              WebInboxEntry(
                id: e.id,
                delta: e.delta,
                newGifts: e.newGifts,
                newPlans: e.newPlans,
              ),
          ],
        );
        for (final id in [...next.moot, ...next.discarded]) {
          receipts[id] = {'inbox': person, 'dropped': true};
        }
        discarded += next.discarded.length;
        heldNow += next.held.length;
        deferredAny = deferredAny || next.deferred.isNotEmpty;
        build = next;
        if (!next.isEmpty) break;
      }
      if (receipts.isNotEmpty) {
        _check(g);
        await queue.ackAll(receipts);
        _check(g);
        discardedSecretCount += discarded;
        acked = true;
      }
      if (!writable) continue;
      if (heldNow > 0) {
        _heldPlans[person] = heldNow;
      } else {
        _heldPlans.remove(person);
      }
      build ??= buildWebInbox(
        personId: person,
        scope: opened.doc,
        entries: const [],
      );
      final onServer = secrets.ownInbox.containsKey(person);
      if (build.isEmpty) {
        if (!waiting && !deferredAny) {
          if (history.remove(person) != null) {
            await _saveInboxHistory(g, history);
          }
          if (onServer) {
            final put = await _putInbox(g, snap, person, null);
            if (put == null) continue;
            if (put is V2WriteNotFound) {
              _disconnect();
              return false;
            }
            return true;
          }
        }
        continue;
      }
      final matching = [
        for (final h in past)
          if (h.ids.length == build.included.length &&
              h.ids.containsAll(build.included))
            SlotVersion(h.epoch, h.revision),
      ];
      if (onServer && matching.isNotEmpty) {
        // A restart may remember an attempted replacement alongside the
        // old published inbox. Only the server's actual revision can match.
        final published = await transport.getSlot(
          auth,
          version: snap.version,
          personId: person,
          deviceId: me,
        );
        _check(g);
        if (published is V2SlotStale) return true;
        if (published is V2SlotOk) {
          try {
            final slot = SealedSlot.parse(published.data);
            final writer = v.member(me);
            if (writer != null &&
                slot.header.listId == listId &&
                slot.header.personId == person &&
                slot.header.writer == me &&
                matching.contains(slot.header.version)) {
              final signed = await slot.verifySignature(writer.signingKey);
              _check(g);
              if (signed) continue;
            }
          } on ProtectedEnvelopeException {
            // Replace a slot whose revision cannot be read.
          }
        }
      }
      if (!onServer && secrets.ownInbox.length >= kMaxWebInboxSlots) continue;
      final key = secrets.sealingKeyFor(person);
      final policy = opened.authenticatedPolicy;
      if (key == null || policy == null) continue;
      final SealedSlot slot;
      try {
        slot = await SealedSlot.seal(
          writerKeys: await DeviceKeys.fromJson(
            Map<String, Object?>.from(vault.opened.data['deviceKeys'] as Map),
          ),
          writer: me,
          revision: max(
            now().millisecondsSinceEpoch,
            max(
                  past.isEmpty ? 0 : past.map((h) => h.revision).reduce(max),
                  _inboxRevision(person),
                ) +
                1,
          ),
          key: key,
          policy: policy,
          doc: build.doc,
        );
      } on ProtectedEnvelopeException {
        continue;
      } on ArgumentError {
        continue;
      }
      _check(g);
      // The history goes first: an inbox may enter without an answer.
      final kept = [
        ...past,
        WebInboxRecord(
          epoch: slot.header.epoch,
          revision: slot.header.revision,
          ids: build.included.toSet(),
          kid: slot.header.kid,
          sha256: sha256Hex(slot.bytes),
        ),
      ];
      history[person] = kept.length > 16
          ? kept.sublist(kept.length - 16)
          : kept;
      await _saveInboxHistory(g, history);
      await _saveInboxRevision(g, person, slot.header.revision);
      _flag(uploading: true);
      final put = await _putInbox(g, snap, person, slot.bytes);
      if (put == null) continue;
      if (put is V2WriteStale) {
        // This replacement definitely failed. Keep the earlier history,
        // including the revision the server may still be serving.
        history[person] = past;
        await _saveInboxHistory(g, history);
        return true;
      }
      if (put is V2WriteNotFound) {
        _disconnect();
        return false;
      }
      return true;
    }
    if (acked) await _candidate(g);
    return false;
  }

  Iterable<String> _deletedPeople(PendingEntry entry) =>
      (entry.delta.collections[Collections.recipients] ?? const {}).values
          .where((record) => record.isDeleted)
          .map((record) => record.id);

  bool _canDeletePeople(Iterable<String> people) {
    final registry = view;
    return registry != null &&
        !people.any((id) => _hasConnectedDevice(registry, id));
  }

  bool _hasConnectedDevice(RegistryView registry, String personId) =>
      personId == ownPersonId ||
      registry.members.any((id) {
        final device = registry.member(id)!;
        return device.personId == personId &&
            (!isCommonV4 || device.kind == DeviceKind.mobile);
      });

  Future<List<String>> _candidate(
    int g, {
    int? acknowledgeCommonAt,
    Set<String>? sentCommon,
    Object? previousUiState,
  }) async {
    final data = vault.opened.data;
    final snapshot = data['snapshot'] as Map;
    final savedBytes = decodeBase64Url(snapshot['common'] as String);
    if (_isCommonV4 ||
        webCommonFloor(data) == kCommonEnvelopeV4Version ||
        isCommonEnvelopeV4(savedBytes)) {
      _isCommonV4 = true;
      _commonMode ??= webCommonMode(data);
      return _candidateRg4(
        g,
        acknowledgeCommonAt: acknowledgeCommonAt,
        sentCommon: sentCommon,
        previousUiState: previousUiState,
      );
    }
    final raw = await _openSavedCommon();
    _needsWishRepair = !identical(
      raw.tombstoneWishesForDeletedRecipients(),
      raw,
    );
    final confirmed = raw.wishBoundary();
    var doc = confirmed;
    var publication = doc;
    final blocked = await queue.blockedPeople(
      remember: {
        ...?doc.collections[Collections.policies]?.keys,
        for (final r in snapshot['slots'] as List)
          (r as Map)['personId'] as String,
      },
    );
    final entries = await queue.entries(expireUndoAt: now());
    final canAcknowledgeCommon =
        acknowledgeCommonAt != null &&
        status == WebSyncStatus.confirmed &&
        (commonStatus == null || commonStatus == RemoteCommonStatus.opened);
    final receipts = <String, Object>{};
    final admitted = <String>[];
    final inbox = <String, List<PendingEntry>>{};
    var held = 0;
    DateTime? deadline;
    _undoDeadline?.cancel();
    setAsideCount = 0;
    rejectedSecretRecipientDeletes = 0;
    final rejectedDeviceNames = <String>[];
    final droppedInboxes = <String, String>{};
    for (final entry in entries) {
      _check(g);
      final target = entry.inboxPerson;
      if (target != null &&
          confirmed.record(Collections.recipients, target)?.isDeleted == true) {
        droppedInboxes[entry.id] = target;
        continue;
      }
      if (canAcknowledgeCommon &&
          entry.kind == PendingKind.publicChange &&
          !entry.setAside &&
          entry.publishAfter == null &&
          (sentCommon == null || sentCommon.contains(entry.id)) &&
          confirmed.covers(entry.delta)) {
        receipts[entry.id] = {'version': acknowledgeCommonAt};
        continue;
      }
      final due = entry.publishAfter;
      final waiting = due != null;
      if (waiting) {
        if (deadline == null || due.isBefore(deadline)) deadline = due;
      }
      final deletedPeople = _deletedPeople(entry);
      if (deletedPeople.isNotEmpty) {
        final registry = view;
        final connectedPeople = [
          if (registry != null)
            for (final id in deletedPeople)
              if (_hasConnectedDevice(registry, id)) id,
        ];
        if (entry.setAside ||
            connectedPeople.isNotEmpty ||
            !webEntryAllowed(doc, entry, blocked)) {
          final names =
              entry.blockingDevicePersonNames ??
              connectedPeople
                  .map(
                    (id) => confirmed.record(Collections.recipients, id)?['name'],
                  )
                  .whereType<String>()
                  .toList();
          if (!entry.setAside) {
            await queue.setAside(entry.id, blockingDevicePersonNames: names);
          }
          if (names.isEmpty) {
            rejectedSecretRecipientDeletes++;
          } else {
            rejectedDeviceNames.addAll(names);
          }
          continue;
        }
        // Wait for verified membership before projecting or publishing a delete.
        if (registry == null) continue;
      }
      if (entry.setAside) {
        setAsideCount++;
      } else if (entry.kind == PendingKind.privateScope) {
        // ADR 0010: a private scope change (wish plans) only ever goes to
        // the inbox of its person. Without the key it waits, encrypted in
        // the queue; it never turns into a public write.
        final person = entry.inboxPerson;
        if (person == null) {
          await queue.setAside(entry.id);
          setAsideCount++;
        } else {
          (inbox[person] ??= []).add(entry);
          if (!secrets.openedPeople.contains(person)) held++;
        }
      } else if (!webEntryAllowed(doc, entry, blocked)) {
        // 1.0.6 (ADR 0009): an action on the gifts of one protected person
        // (not this web's) goes to that person's inbox; anything else that
        // touches a protected person is still set aside («hazlo desde el
        // móvil»).
        final person = entry.inboxPerson != null &&
                _inboxPerson(entry, doc) == entry.inboxPerson
            ? entry.inboxPerson
            : null;
        if (person == null) {
          await queue.setAside(entry.id);
          setAsideCount++;
        } else {
          (inbox[person] ??= []).add(entry);
          if (!secrets.openedPeople.contains(person)) held++;
        }
      } else {
        doc = doc.merge(entry.delta);
        if (!waiting) {
          admitted.add(entry.id);
          publication = publication.merge(entry.delta);
        }
      }
    }
    _check(g);
    if (receipts.isNotEmpty || droppedInboxes.isNotEmpty) {
      await queue.ackAll({
        ...receipts,
        for (final entry in droppedInboxes.entries)
          entry.key: {'inbox': entry.value, 'dropped': true},
      });
      _check(g);
    }
    if (droppedInboxes.isNotEmpty) {
      for (final person in droppedInboxes.values) {
        _heldPlans.remove(person);
      }
      discardedSecretCount += droppedInboxes.length;
    }
    _inbox = inbox;
    rejectedDevicePersonNames = List.unmodifiable(rejectedDeviceNames);
    doc = doc.normalizedWishes();
    _commonDoc = doc;
    heldSecretCount = held;
    pendingSecretGiftIds = {
      for (final list in inbox.values)
        for (final e in list)
          ...?e.delta.collections[Collections.gifts]?.keys,
    };
    pendingPlanIds = {
      for (final list in inbox.values)
        for (final e in list)
          ...?e.delta.collections[ScopeCollections.wishPlans]?.keys,
    };
    candidate = secrets.isOpen ? _secretCandidate(doc, inbox) : doc;
    _publicationCandidate = publication.wishBoundary();
    _uploading = (admitted.isNotEmpty || _needsWishRepair) && !commonHeld;
    if (deadline != null) {
      _undoDeadline = Timer(
        deadline.difference(now()),
        () => unawaited(requestSync()),
      );
    }
    onChanged?.call();
    return admitted;
  }

  /// RG 4 candidate builder (ADR 0011): preserves the full common document
  /// (including hidden foreign surprises, wish plans and tombstones) in
  /// [_publicationCandidate], derives [personView] from [PersonViewIdentity.web],
  /// projects [candidate] strictly from [personView], acknowledges queued
  /// deltas only when the reopened confirmed RG 4 common covers them, and
  /// emits [onChanged] only when visible contents or observable UI status
  /// actually changed.
  Future<List<String>> _candidateRg4(
    int g, {
    int? acknowledgeCommonAt,
    Set<String>? sentCommon,
    Object? previousUiState,
  }) async {
    if (_rg4Access != WebFamilyAccess.open) return const [];
    final previousPersonView = personView;
    previousUiState ??= _observableUiState();

    final raw = await _openSavedCommon();
    _needsWishRepair = !identical(
      raw.tombstoneWishesForDeletedRecipients(),
      raw,
    );
    final confirmed = raw.commonBoundary(
      format: kCommonEnvelopeV4Version,
      purpose: FamilyDocPurpose.sync,
    );
    var fullDoc = confirmed;
    var publication = confirmed;
    final identity = _rg4Identity!;
    final confirmedView = PersonView.web(
      confirmed,
      pairingMobile: secrets.view!,
      webDeviceId: auth.deviceId,
      localPersonId: identity.localPersonId,
      rootHistory: phonePeople,
    );
    final entries = await queue.entries(expireUndoAt: now());
    final canAcknowledgeCommon =
        acknowledgeCommonAt != null &&
        status == WebSyncStatus.confirmed &&
        commonStatus == RemoteCommonStatus.opened;
    final receipts = <String, Object>{};
    final admitted = <String>[];
    final undoHiddenGiftIds = <String>{};
    var held = 0;
    DateTime? deadline;
    _undoDeadline?.cancel();
    setAsideCount = 0;
    rejectedSecretRecipientDeletes = 0;
    final rejectedDeviceNames = <String>[];
    // Gift moves are fitted to the common they are about to join (see
    // `web_gift_move.dart`); what changes in the queue is written at the end.
    final movedIds = <String, String?>{};
    final rewritten = <String, PendingEntry?>{};
    var discarded = 0;

    for (final queued in entries) {
      _check(g);
      var entry = queued;
      if (entry.isLegacyPrivate &&
          confirmedView.ownPeople.contains(entry.inboxPerson)) {
        continue;
      }
      if (canAcknowledgeCommon &&
          entry.commonV4 &&
          !entry.setAside &&
          entry.publishAfter == null &&
          (sentCommon == null || sentCommon.contains(entry.id)) &&
          isEntryCoveredByConfirmedRg4(entry, confirmed)) {
        receipts[entry.id] = webQueueReceipt(
          entry,
          syncId: auth.syncId,
          confirmedVersion: version,
        );
        continue;
      }
      if (movedIds.isNotEmpty && entry.commonV4 && !entry.setAside) {
        final followed = followMovedGifts(
          entry,
          movedIds,
          PersonView.fromDoc(publication, identity),
        );
        if (followed == null) {
          rewritten[entry.id] = null;
          if (_changesLiveGift(entry)) discarded++;
          continue;
        }
        if (!identical(followed, entry)) rewritten[entry.id] = followed;
        entry = followed;
      }
      final due = entry.publishAfter;
      final waiting = due != null;
      if (waiting) {
        if (deadline == null || due.isBefore(deadline)) deadline = due;
        if (entry.undoGiftId != null) {
          undoHiddenGiftIds
            ..add(entry.undoGiftId!)
            ..addAll(entry.giftPeople.keys);
        }
      }
      final deletedPeople = _deletedPeople(entry);
      if (deletedPeople.isNotEmpty) {
        final registry = view;
        final connectedPeople = [
          if (registry != null)
            for (final id in deletedPeople)
              if (_hasConnectedDevice(registry, id)) id,
        ];
        if (entry.setAside || connectedPeople.isNotEmpty) {
          final names =
              entry.blockingDevicePersonNames ??
              connectedPeople
                  .map(
                    (id) => confirmed.record(Collections.recipients, id)?['name'],
                  )
                  .whereType<String>()
                  .toList();
          if (!entry.setAside) {
            await queue.setAside(entry.id, blockingDevicePersonNames: names);
          }
          if (names.isEmpty) {
            rejectedSecretRecipientDeletes++;
          } else {
            rejectedDeviceNames.addAll(names);
          }
          continue;
        }
        if (registry == null) continue;
      }
      // Up to 1.0.17 a move ended up here for ever. It can go out now.
      final wasAside = entry.setAside;
      if (wasAside && !isSetAsideGiftMove(entry)) {
        setAsideCount++;
        continue;
      }
      if (!entry.commonV4 && !wasAside) {
        if (entry.isLegacyPrivate) held++;
        continue;
      }
      if (!waiting) {
        final current = PersonView.fromDoc(publication, identity);
        if (!current.canWrite || commonHeld) {
          if (wasAside) setAsideCount++;
          continue;
        }
        var merged = publication.merge(
          wasAside
              ? FamilyDoc.empty(publication.listId)
              : rg4DeltaOn(entry, publication),
        );
        final sent = entry.moves.isNotEmpty && publication.covers(entry.delta);
        if (!sent &&
            (wasAside ||
                entry.moves.isNotEmpty ||
                !_allowsRg4Entry(entry, publication, merged, current))) {
          final plan = planGiftMoves(
            entry,
            publication,
            current,
            node: auth.deviceId,
            moved: movedIds,
          );
          if (plan != null) {
            final planned = plan.entry;
            if (planned == null) {
              movedIds.addAll(plan.ids);
              if (plan.lost) discarded++;
              rewritten[entry.id] = null;
              continue;
            }
            entry = planned;
            merged = publication.merge(rg4DeltaOn(entry, publication));
          }
          if (plan == null ||
              !_allowsRg4Entry(entry, publication, merged, current)) {
            rewritten.remove(entry.id);
            if (!wasAside) await queue.setAside(entry.id);
            setAsideCount++;
            continue;
          }
          movedIds.addAll(plan.ids);
          if (plan.lost) discarded++;
          if (!sameGiftMoveEntry(entry, queued)) rewritten[entry.id] = entry;
        }
        admitted.add(entry.id);
        publication = merged;
        fullDoc = merged;
      }
    }
    _check(g);
    if (receipts.isNotEmpty) {
      await queue.ackAll(receipts);
      _check(g);
    }
    if (rewritten.isNotEmpty) {
      await queue.rewriteAtomic(
        plan: (current, _) {
          // Undo does not wait for this queue and may have removed an entry.
          final kept = {for (final entry in current) entry.id};
          final changes = {
            for (final change in rewritten.entries)
              if (kept.contains(change.key)) change.key: change.value,
          };
          return (
            entries: changes,
            acknowledgements: {
              for (final change in changes.entries)
                if (change.value == null)
                  change.key: {'rg4': true, 'dropped': true},
            },
            data: null,
          );
        },
      );
      _check(g);
      discardedSecretCount += discarded;
    }

    final publicationView = identical(fullDoc, confirmed)
        ? confirmedView
        : PersonView.fromDoc(fullDoc, identity);
    final nextPersonView = undoHiddenGiftIds.isEmpty
        ? publicationView
        : PersonView.fromDoc(
            fullDoc,
            identity,
            hiddenGiftIds: undoHiddenGiftIds,
          );
    _ownChangesUnconfirmed =
        admitted.isNotEmpty &&
        !confirmedView.sameVisibleContents(publicationView);
    _inbox = const {};
    _heldPlans.clear();
    rejectedDevicePersonNames = List.unmodifiable(rejectedDeviceNames);
    personView = nextPersonView;
    _commonDoc = nextPersonView.doc;
    heldSecretCount = held;
    pendingSecretGiftIds = const {};
    pendingPlanIds = const {};
    candidate = _candidateFromPersonView(nextPersonView, confirmed);
    _publicationCandidate = publication.commonBoundary(
      format: kCommonEnvelopeV4Version,
      purpose: FamilyDocPurpose.sync,
    );
    _uploading = ownChangesUnconfirmed;
    if (deadline != null) {
      _undoDeadline = Timer(
        deadline.difference(now()),
        () => unawaited(requestSync()),
      );
    }
    final nextUiState = _observableUiState();
    final visibleChanged =
        previousPersonView == null ||
        !previousPersonView.sameVisibleContents(nextPersonView) ||
        previousUiState != nextUiState;
    if (visibleChanged) {
      onChanged?.call();
    }
    return admitted;
  }

  bool _changesLiveGift(PendingEntry entry) =>
      [Collections.gifts, Collections.surprises].any(
        (collection) =>
            entry.delta.collections[collection]?.values.any(
              (record) => !record.isDeleted,
            ) ==
            true,
      );

  bool _allowsRg4Entry(
    PendingEntry entry,
    FamilyDoc base,
    FamilyDoc merged,
    PersonView current,
  ) {
    final live = livePeopleOf(base);
    final deletedPeople = _deletedPeople(entry);
    for (final collection in [Collections.gifts, Collections.surprises]) {
      for (final record
          in (entry.delta.collections[collection] ??
                  const <String, SyncRecord>{})
              .values) {
        final prior = base.record(collection, record.id);
        final result = merged.record(collection, record.id);
        if (result == null) return false;
        final recipient = result['recipientId'] ?? prior?['recipientId'];
        final people = {
          ...?entry.giftPeople[record.id],
          if (prior?['recipientId'] case final String id) id,
          if (recipient case final String id) id,
        };
        if (people.any(current.ownPeople.contains) ||
            (collection == Collections.surprises && people.length > 1)) {
          return false;
        }
        if (prior == null) {
          final other = collection == Collections.gifts
              ? Collections.surprises
              : Collections.gifts;
          final policy = recipient is String
              ? publishedPolicy(base, recipient)?.hideOwnGifts
              : null;
          final canCreatePublic = policy == false ||
              (policy == null && entry.migrationSource != null);
          if (!entry.newGifts.contains(record.id) ||
              base.record(other, record.id)?.isDeleted == false ||
              record.isDeleted ||
              (collection == Collections.gifts && !canCreatePublic)) {
            return false;
          }
        } else if (current.giftCollection(record.id) != collection) {
          return false;
        }
        if (record.isDeleted) continue;
        if (recipient is! String ||
            !live.contains(recipient) ||
            Gift.fromRecord(result) == null ||
            merged.hasGiftRecipientConflict(record.id) ||
            (collection == Collections.surprises &&
                prior != null &&
                recipient != prior['recipientId']) ||
            (collection == Collections.gifts &&
                prior != null &&
                recipient != prior['recipientId'] &&
                publishedPolicy(base, recipient)?.hideOwnGifts != false)) {
          return false;
        }
      }
    }

    final me = current.personId;
    for (final record
        in (entry.delta.collections[Collections.wishes] ??
                const <String, SyncRecord>{})
            .values) {
      final prior = base.record(Collections.wishes, record.id);
      final result = merged.record(Collections.wishes, record.id)!;
      final recipient = prior?['recipientId'] ?? result['recipientId'];
      if (record.isDeleted && deletedPeople.contains(recipient)) continue;
      if (me == null || recipient != me || validateWishRecord(result) != null) {
        return false;
      }
      if (prior == null) {
        if (result.isDeleted ||
            result['authorPersonId'] != me ||
            result['suggested'] != false) {
          return false;
        }
      } else if (current.doc.record(Collections.wishes, record.id) == null ||
          (!result.isDeleted &&
              (result['recipientId'] != recipient ||
                  result['authorPersonId'] != prior['authorPersonId'] ||
                  result['suggested'] != prior['suggested']))) {
        return false;
      }
    }

    for (final record
        in (entry.delta.collections[Collections.wishPlans] ??
                const <String, SyncRecord>{})
            .values) {
      final prior = base.record(Collections.wishPlans, record.id);
      final result = merged.record(Collections.wishPlans, record.id)!;
      final recipient = prior?['recipientId'] ?? result['recipientId'];
      if (me == null ||
          recipient is! String ||
          current.ownPeople.contains(recipient) ||
          !live.contains(recipient)) {
        return false;
      }
      if (prior == null) {
        if (!entry.newPlans.contains(record.id) || record.isDeleted) {
          return false;
        }
      } else {
        if (current.doc.record(Collections.wishPlans, record.id) == null) {
          return false;
        }
        if (record.isDeleted && deletedPeople.contains(recipient)) continue;
        final giver = prior['giverId'];
        if (record.fields.length == 1 &&
            record.fields.containsKey('giverId') &&
            result['giverId'] == null &&
            giver is String &&
            entry.delta.record(Collections.givers, giver)?.isDeleted == true) {
          continue;
        }
      }
      if ((prior?['claimantPersonId'] ?? result['claimantPersonId']) != me) {
        return false;
      }
      if (!result.isDeleted &&
          (result['recipientId'] != recipient ||
              result['claimantPersonId'] != me ||
              (prior != null &&
                  result['sourceWishId'] != prior['sourceWishId']) ||
              WishPlan.fromCommonRecord(result, common: merged) == null)) {
        return false;
      }
    }
    return true;
  }

  /// Projects a [FamilyDoc] for [WebFamilyStore] / [FamilyController] strictly
  /// from [view]: merges visible gifts and visible surprises into
  /// [Collections.gifts] while never including hidden foreign records or
  /// `ownPeople`'s gifts/surprises/plans.
  FamilyDoc _candidateFromPersonView(PersonView view, FamilyDoc confirmed) {
    final visibleGifts = <String, SyncRecord>{
      ...?view.doc.collections[Collections.gifts],
      ...?view.doc.collections[Collections.surprises],
    };
    final policies = confirmed.collections[Collections.policies];
    return FamilyDoc(
      listId: view.doc.listId,
      collections: {
        Collections.recipients:
            view.doc.collections[Collections.recipients] ?? const {},
        Collections.givers:
            view.doc.collections[Collections.givers] ?? const {},
        Collections.occasions:
            view.doc.collections[Collections.occasions] ?? const {},
        Collections.gifts: visibleGifts,
        Collections.wishes:
            view.doc.collections[Collections.wishes] ?? const {},
        if (policies != null && policies.isNotEmpty)
          Collections.policies: {
            for (final e in policies.entries) e.key: e.value.scrubbed(),
          },
      },
    );
  }

  /// Builds the RG 4 cascade base document strictly through [PersonView]
  /// (never exposing `ownPeople`'s hidden surprises or wish plans), keeping
  /// undoable visible gifts present so cascades still update their references.
  Future<FamilyDoc> cascadeDocRg4() async {
    if (familyAccess != WebFamilyAccess.open) {
      throw const WebOperationException('restrictedDocument');
    }
    final entries = await queue.entries();
    final confirmed = await savedCommon();
    var doc = confirmed;
    for (final entry in entries) {
      if (entry.undoGiftId == null && !entry.setAside && entry.commonV4) {
        doc = doc.merge(rg4DeltaOn(entry, doc));
      }
    }
    if (familyAccess != WebFamilyAccess.open) {
      throw const WebOperationException('restrictedDocument');
    }
    final pv = PersonView.fromDoc(doc, _rg4Identity!);
    final base = _candidateFromPersonView(pv, confirmed);
    final plans = pv.doc.collections[Collections.wishPlans];
    if (plans == null || plans.isEmpty) return base;
    return FamilyDoc(
      listId: base.listId,
      collections: {...base.collections, Collections.wishPlans: plans},
    );
  }

  /// Non-secret observable UI status tuple used alongside
  /// [PersonView.sameVisibleContents] so hidden foreign RG 4 changes emit zero
  /// signal while real status changes still notify listeners.
  Object _observableUiState() => (
    status,
    familyAccess,
    activity,
    ownChangesUnconfirmed,
    commonStatus,
    commonHeld,
    commonKeyringFull,
    secrets.state,
    setAsideCount,
    heldSecretCount,
    discardedSecretCount,
    rejectedSecretRecipientDeletes,
    rejectedDevicePersonNames.join(','),
    rg4PrivacyNoticeAccepted,
  );
}
