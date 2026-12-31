import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/dart.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/common_envelope_v4.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/legacy_contribution.dart';
import 'package:regalos/core/sync/renewal_protocol.dart';
import 'package:regalos/features/sync/data/sync_transport.dart';
import 'package:regalos/features/sync/data/sync_transport_common.dart';
import 'package:regalos/features/sync/data/sync_transport_v2.dart';

import '../helpers/fake_worker_v2.dart';

const _sync = 'AAAAAAAAAAAAAAAAAAAAAA';

Uint8List _cred(int seed) => Uint8List.fromList(List.filled(32, seed));

V2Auth _auth(String device, int seed) =>
    V2Auth(syncId: _sync, deviceId: device, credential: _cred(seed));

/// Unos bytes con la cabecera de un slot (`GHS`, formato 2) que nombra a
/// [person] y [writer], y el tamaño exacto: el servidor solo lee eso.
/// [fill] cambia el resto.
Uint8List _slot(String person, String writer, {int fill = 0}) {
  final out = BytesBuilder()
    ..add([0x47, 0x48, 0x53, 0x02])
    ..add(List.filled(29, 0));
  for (final id in ['list', person, writer]) {
    out
      ..addByte(id.length)
      ..add(ascii.encode(id));
  }
  out.add(List.filled(kSlotBodyBytesForTesting, fill));
  return out.takeBytes();
}

V2SnapshotUpload _body({
  List<V2SlotChange> slots = const [],
  String common = 'AAAA',
}) => V2SnapshotUpload(
  common: decodeBase64Url(common),
  registry: const {
    'v': 2,
    'records': <Object?>[],
    'vouches': <Object?>[],
    'revocations': <Object?>[],
  },
  keyPackages: const [],
  slots: slots,
);

SyncResponse _withBody(
  SyncResponse r,
  Map<String, Object?> Function(Map<String, Object?>) edit,
) => SyncResponse(
  r.status,
  r.headers,
  Uint8List.fromList(utf8.encode(jsonEncode(edit(r.json())))),
);

Map<String, Object?> _renewalCommand(
  V2Auth auth,
  int version,
  String action, [
  Map<String, Object?> extra = const {},
]) => {
  'v': 1,
  'action': action,
  'operationId': encodeBase64Url(Uint8List.fromList(List.filled(16, 3))),
  'sourceSyncId': auth.syncId,
  'targetSyncId': encodeBase64Url(Uint8List.fromList(List.filled(16, 4))),
  'revision': 1,
  'sourceVersion': version,
  'signerDeviceId': auth.deviceId,
  'signature': encodeBase64Url(Uint8List(64)),
  'prev': null,
  ...extra,
};

Map<String, Object?> _reservation(V2Auth auth, {List<String>? participants}) =>
    _renewalCommand(auth, 1, 'reserve', {
      'participants': participants ?? [auth.deviceId],
      'newDeviceId': '${auth.deviceId}-new',
      'newSigningKey': encodeBase64Url(_cred(7)),
      'targetCommitment': encodeBase64Url(_cred(8)),
      'inventoryCommitment': encodeBase64Url(_cred(9)),
    });

// The published 1.0.16–1.0.19 reader, retained for wire compatibility.
SyncEvent? _parsePublishedV2Event(String message) {
  try {
    final json = jsonDecode(message);
    if (json is Map && json['type'] == 'version') {
      final v = json['version'];
      return v is int && v >= 0 ? SyncVersionEvent(v) : null;
    }
  } on FormatException {
    return null;
  }
  return null;
}

void main() {
  test(
    'v2 hello is distinct from a change and is ignored by published readers',
    () {
      const greeting = '{"type":"hello","version":11}';
      const notification = '{"type":"version","version":12}';
      expect(
        parseSyncEventV2(greeting),
        isA<SyncHelloEvent>().having((event) => event.version, 'version', 11),
      );
      expect(_parsePublishedV2Event(greeting), isNull);
      expect(
        _parsePublishedV2Event(notification),
        isA<SyncVersionEvent>().having((event) => event.version, 'version', 12),
      );
      expect(
        parseSyncEventV2(notification),
        isA<SyncVersionEvent>().having((event) => event.version, 'version', 12),
      );

      for (final message in [
        '{"type":"hello","version":-1}',
        '{"type":"hello","version":11.5}',
        '{"type":"hello","version":"11"}',
        '{"type":"hello"}',
        '{"type":"future","version":11}',
        '[',
      ]) {
        expect(parseSyncEventV2(message), isNull, reason: message);
      }
    },
  );

  late FakeWorkerV2 worker;
  late SyncV2Client client;
  final aritz = _auth('aritz-phone', 1);
  final nora = _auth('nora-phone', 2);

  setUp(() {
    worker = FakeWorkerV2();
    client = worker.client();
  });

  group('legacy migration transport', () {
    test('only manifest reads allow a response of up to 8 MiB', () {
      final path = '/v2/lists/$_sync/migration';
      expect(syncResponseByteLimit('GET', Uri.parse(path)), 8 * 1024 * 1024);
      expect(
        syncResponseByteLimit('PUT', Uri.parse(path)),
        maxSyncResponseBytes,
      );
      expect(
        syncResponseByteLimit('GET', Uri.parse('$path/sources/abc')),
        maxSyncResponseBytes,
      );
    });

    SyncResponse reply(int status, Map<String, Object?> body, {int? version}) =>
        SyncResponse(status, {
          if (version != null) 'etag': '"$version"',
        }, Uint8List.fromList(utf8.encode(jsonEncode(body))));

    final record = encodeBase64Url(_cred(3));
    final signed = SignedLegacyInventory.fromJson({
      'inventory': {
        'v': 1,
        'listId': 'family',
        'syncId': _sync,
        'owner': nora.deviceId,
        'ownerRecord': record,
        'revision': 7,
        'entries': [],
      },
      'sig': encodeBase64Url(List.filled(64, 4)),
    });
    final source = V2MigrationSourceRef.fromDescriptor({
      'listId': 'family',
      'syncId': _sync,
      'kind': 'slot',
      'revision': 5,
      'sha256': 'ab' * 32,
    });
    final common = V2MigrationSourceRef.fromDescriptor({
      'listId': 'family',
      'syncId': _sync,
      'kind': 'common',
      'format': 1,
      'revision': 0,
      'sha256': 'cd' * 32,
    });
    final requestId = encodeBase64Url(List.filled(16, 1));
    final header = LegacyContributionHeader(
      listId: 'family',
      syncId: _sync,
      requestId: requestId,
      sourceId: source.sourceId,
      sourceRevision: source.revision,
      sourceSha256: source.sha256,
      from: nora.deviceId,
      fromRecord: record,
      mode: CommonKeyMode.simple,
    );
    final envelope = LegacyContributionEnvelope.fromJson({
      'aad': encodeBase64Url(utf8.encode(canonicalJsonOf(header.toJson()))),
      'nonce': encodeBase64Url(List.filled(12, 1)),
      'ct': encodeBase64Url(List.filled(17, 2)),
      'sig': encodeBase64Url(List.filled(64, 3)),
    });

    test('pins inventory, manifest, assignment, contribution and deletion to the ETag', () async {
      final path = '/v2/lists/$_sync/migration';
      final sourcePath = '/sources/${source.sourceId}';
      final requestPath = '/requests/${source.sourceId}';
      var calls = 0;
      final migration = SyncV2Client(
        base: Uri.parse('https://sync.test'),
        sendRequest: (method, uri, {body, headers = const {}}) async {
          expect(headers['Authorization'], nora.bearer);
          final call = calls++;
          final version = [7, 8, 8, 9, 9, 9, 10][call];
          expect(headers['If-Match'], '"$version"');
          switch (call) {
            case 0:
              expect((method, uri.path), ('PUT', '$path/inventory'));
              expect(body, signed.toJson());
              return reply(200, {'version': 8}, version: 8);
            case 1:
              expect((method, uri.path), ('PUT', '$path$requestPath'));
              expect(body, {
                'sourceRevision': 5,
                'sourceSha256': source.sha256,
                'assignedTo': nora.deviceId,
                'assignedRecord': record,
              });
              return reply(200, {
                'version': 9,
                'requestId': requestId,
              }, version: 9);
            case 2:
              expect(method, 'GET');
              return reply(412, {'error': 'precondition_failed'}, version: 9);
            case 3:
              expect((method, uri.path), ('GET', path));
              return reply(200, {
                'version': 9,
                'closed': false,
                'common': {
                  'descriptor': common.descriptor,
                  'sourceId': common.sourceId,
                  'available': true,
                },
                'slots': [],
                'cancelledInboxes': [],
                'inventories': [
                  {...signed.toJson(), 'stale': false},
                ],
                'requests': [
                  {
                    'descriptor': source.descriptor,
                    'sourceId': source.sourceId,
                    'requestId': requestId,
                    'requestedBy': aritz.deviceId,
                    'requestedByRecord': record,
                    'assignedTo': nora.deviceId,
                    'assignedRecord': record,
                    'contributionSha256': envelope.sha256,
                  },
                ],
              }, version: 9);
            case 4:
              expect((method, uri.path), ('GET', '$path$sourcePath'));
              return reply(200, {
                'version': 9,
                'requestId': requestId,
                'envelope': envelope.toJson(),
              }, version: 9);
            case 5:
              expect((method, uri.path), ('PUT', '$path$sourcePath'));
              expect(body, envelope.toJson());
              return reply(200, {
                'version': 9,
                'requestId': requestId,
                'contributionSha256': envelope.sha256,
              }, version: 9);
            default:
              expect((method, uri.path), ('DELETE', '$path$requestPath'));
              return reply(200, {'version': 11}, version: 11);
          }
        },
      );
      expect(
        await migration.putMigrationInventory(
          nora,
          version: 7,
          inventory: signed,
        ),
        isA<V2MigrationOk<V2MigrationReceipt>>().having(
          (r) => r.version,
          'version',
          8,
        ),
      );
      final assigned = await migration.putMigrationRequest(
        nora,
        version: 8,
        source: source,
        assignedTo: nora.deviceId,
        assignedRecord: record,
      ) as V2MigrationOk<V2MigrationReceipt>;
      expect(assigned.value.requestId, requestId);
      expect(
        await migration.getMigration(nora, version: 8),
        isA<V2MigrationStale<V2MigrationManifest>>().having(
          (r) => r.current,
          'version',
          9,
        ),
      );
      final manifest = (await migration.getMigration(
        nora,
        version: 9,
      ) as V2MigrationOk<V2MigrationManifest>).value;
      expect(manifest.inventories.single.signed.toJson(), signed.toJson());
      final request = manifest.requests.single;
      final downloaded = await migration.getMigrationSource(
        nora,
        version: 9,
        request: request,
      ) as V2MigrationOk<LegacyContributionEnvelope>;
      expect(downloaded.value.toJson(), envelope.toJson());
      expect(
        await migration.putMigrationSource(
          nora,
          version: 9,
          request: request,
          envelope: envelope,
        ),
        isA<V2MigrationOk<V2MigrationReceipt>>()
            .having((r) => r.version, 'same ETag on replay', 9)
            .having(
              (r) => r.value.contributionSha256,
              'receipt hash',
              envelope.sha256,
            ),
      );
      expect(
        await migration.deleteMigrationRequest(
          nora,
          version: 10,
          sourceId: source.sourceId,
        ),
        isA<V2MigrationOk<V2MigrationReceipt>>().having(
          (r) => r.version,
          'version',
          11,
        ),
      );
    });

    test('distinguishes old format, revocation, capacity and uncertain cut responses', () async {
      final replies = [
        reply(409, {'error': 'common_format_too_old'}),
        reply(403, {'error': 'revoked'}),
        reply(413, {'error': 'too_large'}),
        reply(409, {'error': 'migration_coverage_pending'}),
      ];
      final migration = SyncV2Client(
        base: Uri.parse('https://sync.test'),
        sendRequest: (method, uri, {body, headers = const {}}) async {
          if (uri.path.endsWith('/capability')) {
            expect(body, {'commonFormat': 4});
          }
          if (uri.path.endsWith(_sync)) {
            expect(method, 'PUT');
            expect(body, containsPair('migrationCoverage', '"7"'));
            expect(headers['If-Match'], '"7"');
          }
          if (replies.isNotEmpty) return replies.removeAt(0);
          throw const SyncTransportException(
            SyncFailure.network,
            'connection lost',
          );
        },
      );
      await expectLater(
        migration.announceCommonFormat(nora, 4),
        throwsA(
          isA<V2CommonFormatException>().having(
            (e) => e.code,
            'code',
            'common_format_too_old',
          ),
        ),
      );
      await expectLater(
        migration.getMigration(nora, version: 7),
        throwsA(
          isA<V2ForbiddenException>().having((e) => e.code, 'code', 'revoked'),
        ),
      );
      await expectLater(
        migration.putMigrationInventory(nora, version: 7, inventory: signed),
        throwsA(
          isA<V2MigrationException>().having((e) => e.status, 'status', 413),
        ),
      );
      final cut = V2SnapshotUpload(
        common: Uint8List(0),
        registry: const {},
        keyPackages: const [],
        minCommonFormat: 4,
        migrationCoverageVersion: 7,
      );
      await expectLater(
        migration.putList(nora, version: 7, body: cut),
        throwsA(
          isA<V2MigrationException>().having(
            (e) => e.code,
            'code',
            'migration_coverage_pending',
          ),
        ),
      );
      await expectLater(
        migration.putList(nora, version: 7, body: cut),
        throwsA(
          isA<V2MigrationResponseLost>().having(
            (e) => e.version,
            'base version',
            7,
          ),
        ),
      );
      await expectLater(
        migration.putMigrationInventory(nora, version: 7, inventory: signed),
        throwsA(isA<V2MigrationResponseLost>()),
      );
    });
  });

  group('renewal control', () {
    Future<V2WriteResult> step(
      V2Auth auth,
      String action,
      Map<String, Object?> extra,
    ) async {
      final current = await client.getRenewal(auth);
      return client.putRenewal(
        auth,
        version: current.version,
        command: _renewalCommand(auth, current.version, action, {
          'revision': current.renewal?['revision'] ?? 1,
          'prev': current.renewal?['head'],
          ...extra,
        }),
      );
    }

    Future<void> readyAndAck(V2Auth auth) async {
      await step(auth, 'ready', {'destinationVersion': 1});
      await step(auth, 'ack', {
        'newDeviceId': '${auth.deviceId}-new',
        'newSigningKey': encodeBase64Url(_cred(7)),
        'receipt': encodeBase64Url(_cred(10)),
        'destinationVersion': 2,
      });
    }

    test(
      'full generation: durable reservation, lost response and exact retry',
      () async {
        await client.createList(aritz, _body());
        worker.fillGenerationForTesting(_sync, credentials: 64, records: 512);
        worker.plantSlotsForTesting(_sync, 64);
        final full = await client.getList(aritz) as V2GetOk;
        expect(full.snapshot.capacity!.slots!.used, 64);
        expect((await client.getRenewal(aritz)).renewal, isNull);
        final c = _reservation(aritz);
        var dropped = false;
        worker.tamper = (method, uri, response) {
          if (!dropped && method == 'PUT' && uri.path.endsWith('/renewal')) {
            dropped = true;
            throw const SyncTransportException(
              SyncFailure.network,
              'lost response',
            );
          }
          return response;
        };
        await expectLater(
          client.putRenewal(aritz, version: 1, command: c),
          throwsA(isA<SyncTransportException>()),
        );
        expect(worker.versionOf(_sync), 2);
        expect(
          await client.putRenewal(aritz, version: 1, command: c),
          isA<V2WriteOk>().having((r) => r.version, 'version', 2),
        );
        expect(
          (await client.getRenewal(aritz)).renewal!['reservation'],
          renewalCommandHash(c),
        );
      },
    );

    test('CAS conflict returns latest ETag; 429 preserves retry time and signed command', () async {
      await client.createList(aritz, _body());
      final c = _reservation(aritz);
      final recording = SyncV2Client(
        base: Uri.parse('https://sync.test'),
        sendRequest: (method, uri, {body, headers = const {}}) {
          expect(method, 'PUT');
          expect(uri.path, '/v2/lists/$_sync/renewal');
          expect(headers['Authorization'], aritz.bearer);
          expect(headers['If-Match'], '"1"');
          expect(body, c);
          return worker.send(method, uri, body: body, headers: headers);
        },
      );
      worker.rateLimitNext = 7200;
      await expectLater(
        recording.putRenewal(aritz, version: 1, command: c),
        throwsA(
          isA<SyncTransportException>()
              .having((e) => e.failure, 'failure', SyncFailure.rateLimited)
              .having(
                (e) => e.retryAfter,
                'retryAfter',
                const Duration(hours: 2),
              ),
        ),
      );
      expect(worker.versionOf(_sync), 1);
      await recording.putRenewal(aritz, version: 1, command: c);
      final second = {
        ...c,
        'operationId': encodeBase64Url(Uint8List.fromList(List.filled(16, 5))),
      };
      expect(
        await client.putRenewal(aritz, version: 1, command: second),
        isA<V2WriteStale>().having((r) => r.current, 'current', 2),
      );
    });

    test('rejects malformed or wrong-generation control, signatures, revision, map bindings and ETag', () async {
      await client.createList(aritz, _body());
      await client.putRenewal(aritz, version: 1, command: _reservation(aritz));
      await readyAndAck(aritz);
      final mutations = <void Function(Map<String, Object?>)>[
        (s) => s['sourceSyncId'] = 'BBBBBBBBBBBBBBBBBBBBBA',
        (s) => s['revision'] = 0,
        (s) => s['plan'] = 'AAAA',
        (s) => (s['acknowledgements'] as Map)['nora-phone'] =
            (s['acknowledgements'] as Map).values.first,
        (s) => s['branches'] = List.filled(9, 'BBBBBBBBBBBBBBBBBBBBBA'),
        (s) => s.remove('reservation'),
        (s) => s['barrierVersion'] = 1000,
      ];
      for (final change in mutations) {
        worker.tamper = (_, uri, response) => uri.path.endsWith('/renewal')
            ? _withBody(response, (j) {
                change(j['renewal'] as Map<String, Object?>);
                return j;
              })
            : response;
        await expectLater(
          client.getRenewal(aritz),
          throwsA(
            isA<SyncTransportException>().having(
              (e) => e.failure,
              'failure',
              SyncFailure.protocol,
            ),
          ),
        );
      }
      worker.tamper = (_, _, response) =>
          _withBody(response, (j) => {...j, 'version': 123});
      await expectLater(
        client.getRenewal(aritz),
        throwsA(isA<SyncTransportException>()),
      );
    });

    test(
      'write responses cannot substitute a different valid operation',
      () async {
        await client.createList(aritz, _body());
        worker.tamper = (method, uri, response) {
          if (method != 'PUT' || !uri.path.endsWith('/renewal')) {
            return response;
          }
          return _withBody(response, (j) {
            final state = j['renewal'] as Map;
            final other = encodeBase64Url(
              Uint8List.fromList(List.filled(16, 17)),
            );
            state['operationId'] = other;
            return j;
          });
        };
        await expectLater(
          client.putRenewal(aritz, version: 1, command: _reservation(aritz)),
          throwsA(
            isA<SyncTransportException>().having(
              (e) => e.failure,
              'failure',
              SyncFailure.protocol,
            ),
          ),
        );
      },
    );

    test('a forged 201 cannot bypass control response validation', () async {
      await client.createList(aritz, _body());
      worker.tamper = (_, _, response) => SyncResponse(
        201,
        response.headers,
        Uint8List.fromList(utf8.encode(jsonEncode({'version': 2}))),
      );
      await expectLater(
        client.putRenewal(aritz, version: 1, command: _reservation(aritz)),
        throwsA(
          isA<SyncTransportException>().having(
            (e) => e.failure,
            'failure',
            SyncFailure.protocol,
          ),
        ),
      );
    });

    test('invalid outgoing context never sends; missing and retired sources have distinct recovery', () async {
      final c = _reservation(aritz);
      for (final change in <Map<String, Object?>>[
        {'signerDeviceId': nora.deviceId},
        {'sourceVersion': 3},
        {'signature': 'AAAA'},
        {'participants': List.filled(65, aritz.deviceId)},
        {'extra': true},
      ]) {
        await expectLater(
          client.putRenewal(aritz, version: 1, command: {...c, ...change}),
          throwsA(isA<SyncTransportException>()),
        );
      }
      expect(worker.calls['PUT renewal'], isNull);
      await expectLater(
        client.getRenewal(aritz),
        throwsA(
          isA<V2RenewalGoneException>().having(
            (e) => e.retired,
            'retired',
            false,
          ),
        ),
      );
      await client.createList(aritz, _body());
      await client.deleteList(aritz, version: 1);
      await expectLater(
        client.getRenewal(aritz),
        throwsA(
          isA<V2RenewalGoneException>().having(
            (e) => e.retired,
            'retired',
            true,
          ),
        ),
      );
      expect(
        await client.putRenewal(aritz, version: 1, command: c),
        isA<V2WriteNotFound>(),
      );
    });

    test('web ack, participant barrier, pending DELETE, final snapshot and retirement', () async {
      final web = _auth('nora-web', 3);
      await client.createList(aritz, _body());
      worker.addCredentialForTesting(
        _sync,
        web.deviceId,
        web.credential,
        role: 'web',
      );
      await expectLater(
        client.putRenewal(
          web,
          version: 1,
          command: _reservation(
            web,
            participants: [aritz.deviceId, web.deviceId],
          ),
        ),
        throwsA(isA<V2ForbiddenException>()),
      );
      await client.putRenewal(
        aritz,
        version: 1,
        command: _reservation(
          aritz,
          participants: [aritz.deviceId, web.deviceId],
        ),
      );
      await readyAndAck(aritz);
      await expectLater(
        step(aritz, 'prepare', {
          'pendingResources': 0,
          'coverageCommitment': encodeBase64Url(_cred(11)),
        }),
        throwsA(
          isA<V2RenewalConflictException>().having(
            (e) => e.code,
            'code',
            'renewal_participants_pending',
          ),
        ),
      );
      await step(web, 'ack', {
        'newDeviceId': 'web-new',
        'newSigningKey': encodeBase64Url(_cred(12)),
        'receipt': encodeBase64Url(_cred(13)),
        'destinationVersion': 3,
      });
      final prep = await step(aritz, 'prepare', {
        'pendingResources': 0,
        'coverageCommitment': encodeBase64Url(_cred(11)),
      }) as V2WriteOk;
      await expectLater(
        client.putCommon(
          web,
          version: prep.version,
          common: decodeBase64Url('BBBB'),
        ),
        throwsA(
          isA<V2RenewalConflictException>().having(
            (e) => e.code,
            'code',
            'renewal_frozen',
          ),
        ),
      );
      await expectLater(
        client.putList(aritz, version: prep.version, body: _body()),
        throwsA(isA<V2RenewalConflictException>()),
      );
      expect(await client.getList(web), isA<V2GetOk>());
      await expectLater(
        client.deleteList(aritz, version: prep.version),
        throwsA(isA<V2RenewalConflictException>()),
      );
      final confirmed = await step(aritz, 'confirm', {
        'snapshotVersion': prep.version,
        'pendingResources': 0,
        'coverageCommitment': encodeBase64Url(_cred(14)),
      }) as V2WriteOk;
      expect(
        await client.deleteList(aritz, version: prep.version),
        isA<V2WriteStale>(),
      );
      expect(
        await client.deleteList(aritz, version: confirmed.version),
        isA<V2WriteOk>(),
      );
      await expectLater(
        client.getRenewal(aritz),
        throwsA(isA<V2RenewalGoneException>()),
      );
    });

    test('revocation preserves barrier and requires signed revalidation, retaining identity commitment', () async {
      await client.createList(aritz, _body());
      worker.addCredentialForTesting(_sync, nora.deviceId, nora.credential);
      final plan = _reservation(
        aritz,
        participants: [aritz.deviceId, nora.deviceId],
      );
      await client.putRenewal(aritz, version: 1, command: plan);
      await readyAndAck(aritz);
      await step(nora, 'ack', {
        'newDeviceId': 'nora-new',
        'newSigningKey': encodeBase64Url(_cred(12)),
        'receipt': encodeBase64Url(_cred(13)),
        'destinationVersion': 3,
      });
      final prep = await step(aritz, 'prepare', {
        'pendingResources': 0,
        'coverageCommitment': encodeBase64Url(_cred(11)),
      }) as V2WriteOk;
      await step(aritz, 'revoke', {'participantDeviceId': nora.deviceId});
      final invalid = await client.getRenewal(aritz);
      expect(invalid.renewal!['needsRevalidation'], isTrue);
      expect(invalid.renewal!['barrierVersion'], prep.version);
      await expectLater(
        step(aritz, 'confirm', {
          'snapshotVersion': prep.version,
          'pendingResources': 0,
          'coverageCommitment': encodeBase64Url(_cred(14)),
        }),
        throwsA(isA<V2RenewalConflictException>()),
      );
      await step(aritz, 'revise', {
        'revision': 2,
        'participants': [aritz.deviceId, nora.deviceId],
        'inventoryCommitment': encodeBase64Url(_cred(15)),
      });
      final revised = await client.getRenewal(aritz);
      expect(revised.renewal!['reservation'], renewalCommandHash(plan));
      expect(revised.renewal!['acknowledgements'], isEmpty);
      await expectLater(
        client.putCommon(
          aritz,
          version: revised.version,
          common: decodeBase64Url('BBBB'),
        ),
        throwsA(isA<V2RenewalConflictException>()),
      );
      await readyAndAck(aritz);
      await step(aritz, 'exclude', {
        'participantDeviceId': nora.deviceId,
        'loss': true,
        'receipt': encodeBase64Url(_cred(16)),
      });
      await step(aritz, 'prepare', {
        'pendingResources': 0,
        'coverageCommitment': encodeBase64Url(_cred(11)),
      });
    });
  });

  group('lista', () {
    test('an unknown 403 leaves automatic retirement retryable', () async {
      await client.createList(aritz, _body());
      worker.tamper = (_, _, _) => SyncResponse(403, {
        'content-type': 'application/json',
        'retry-after': '7',
      }, Uint8List.fromList(utf8.encode('{"error":"edge_denied"}')));
      await expectLater(
        client.deleteList(aritz, version: 1, automaticRetirement: true),
        throwsA(
          isA<SyncTransportException>()
              .having((error) => error.failure, 'failure', SyncFailure.server)
              .having(
                (error) => error.retryAfter,
                'retry after',
                const Duration(seconds: 7),
              ),
        ),
      );
    });

    test('an unconfirmed 403 on a phone read is recoverable', () async {
      await client.createList(aritz, _body());
      Future<V2GetResult> read403(String contentType, String body) {
        worker.tamper = (_, _, _) => SyncResponse(403, {
          'content-type': contentType,
          'retry-after': '7',
        }, Uint8List.fromList(utf8.encode(body)));
        return client.getList(aritz);
      }

      final retry = throwsA(
        isA<SyncTransportException>()
            .having((error) => error.failure, 'failure', SyncFailure.server)
            .having(
              (error) => error.retryAfter,
              'retry after',
              const Duration(seconds: 7),
            ),
      );
      await expectLater(read403('text/html', '<html>Blocked</html>'), retry);
      await expectLater(
        read403('application/json', '{"error":"edge_denied"}'),
        retry,
      );
      await expectLater(
        read403('application/json', '{"error":"revoked","extra":true}'),
        retry,
      );
      await expectLater(
        read403('application/json', '{"error":"revoked"}'),
        throwsA(
          isA<V2ForbiddenException>().having(
            (error) => error.code,
            'code',
            'revoked',
          ),
        ),
      );
    });

    test('upload deadline scales with bytes up to the Worker limit', () {
      const responseTimeout = Duration(seconds: 20);
      expect(syncUploadTimeout(64 * 1024, responseTimeout), responseTimeout);
      expect(
        syncUploadTimeout(256 * 1024, responseTimeout),
        const Duration(seconds: 30),
      );
      expect(
        syncUploadTimeout(1024 * 1024, responseTimeout),
        const Duration(milliseconds: 30923),
      );
      final largestList = syncUploadTimeout(5085594, responseTimeout);
      expect(largestList, greaterThan(const Duration(seconds: 41)));
      expect(largestList, lessThan(const Duration(seconds: 80)));
      expect(
        syncUploadTimeout(6 * 1024 * 1024, responseTimeout),
        const Duration(seconds: 80),
      );
    });

    for (final commonOnly in [true, false]) {
      test(
        'checks the remote version after a lost large PUT response ($commonOnly)',
        () async {
          await client.createList(aritz, _body());
          final common = Uint8List(96 * 1024);
          var puts = 0;
          var versionChecks = 0;
          worker.tamper = (method, uri, response) {
            if (method == 'PUT') {
              puts++;
              throw const SyncTransportException(
                SyncFailure.network,
                'lost response',
              );
            }
            if (method == 'GET') versionChecks++;
            return response;
          };
          final result = commonOnly
              ? await client.putCommon(aritz, version: 1, common: common)
              : await client.putList(
                  aritz,
                  version: 1,
                  body: _body(common: encodeBase64Url(common)),
                );
          expect(
            result,
            isA<V2WriteStale>().having((r) => r.current, 'version', 2),
          );
          expect(puts, 1);
          expect(versionChecks, 1);
        },
      );
    }

    test(
      'a lost PUT preserves Retry-After from the verification GET',
      () async {
        await client.createList(aritz, _body());
        var checks = 0;
        worker.tamper = (method, uri, response) {
          if (method == 'PUT') {
            throw const SyncTransportException(
              SyncFailure.network,
              'lost response',
            );
          }
          checks++;
          return SyncResponse(429, const {
            'retry-after': '47',
          }, Uint8List.fromList(utf8.encode('{"error":"rate_limited"}')));
        };
        await expectLater(
          client.putCommon(aritz, version: 1, common: Uint8List(96 * 1024)),
          throwsA(
            isA<SyncTransportException>()
                .having((e) => e.failure, 'failure', SyncFailure.rateLimited)
                .having(
                  (e) => e.retryAfter,
                  'retryAfter',
                  const Duration(seconds: 47),
                ),
          ),
        );
        expect(checks, 1);
      },
    );

    test(
      '4: approvedBy es opcional para pre.22 y llega cuando se conoce',
      () async {
        await client.createList(aritz, _body());
        expect(
          (await client.getList(
            aritz,
          ) as V2GetOk).snapshot.devices.single.approvedBy,
          isNull,
        );
        worker.addCredentialForTesting(
          _sync,
          nora.deviceId,
          nora.credential,
          approvedBy: aritz.deviceId,
        );
        final got = await client.getList(aritz) as V2GetOk;
        expect(got.snapshot.devices.last.approvedBy, aritz.deviceId);
      },
    );
    test('crear con If-Match "0", leer con ETag y 304', () async {
      expect(await client.createList(aritz, _body()), isA<V2WriteOk>());
      final got = await client.getList(aritz);
      expect(got, isA<V2GetOk>());
      final snap = (got as V2GetOk).snapshot;
      expect(snap.version, 1);
      expect(snap.devices.single.deviceId, 'aritz-phone');
      expect(snap.devices.single.revoked, isFalse);
      expect(
        await client.getList(aritz, ifNoneMatch: 1),
        isA<V2GetNotModified>(),
      );
    });

    test('crear otra vez: 412 si ya estoy dentro, 401 si no', () async {
      await client.createList(aritz, _body());
      final again = await client.createList(aritz, _body());
      expect(again, isA<V2WriteStale>());
      expect((again as V2WriteStale).current, 1);
      await expectLater(
        client.createList(nora, _body()),
        throwsA(
          isA<SyncTransportException>().having(
            (e) => e.failure,
            'failure',
            SyncFailure.unauthorized,
          ),
        ),
      );
    });

    test('PUT con versión vieja da 412 con la actual y no escribe', () async {
      await client.createList(aritz, _body());
      expect(
        await client.putList(aritz, version: 1, body: _body(common: 'BBBB')),
        isA<V2WriteOk>(),
      );
      final stale = await client.putList(aritz, version: 1, body: _body());
      expect((stale as V2WriteStale).current, 2);
      expect(worker.versionOf(_sync), 2);
    });

    test('un slot de otro móvil es 403 y más de 64 slots es 413', () async {
      await client.createList(aritz, _body());
      await expectLater(
        client.putList(
          aritz,
          version: 1,
          body: _body(
            slots: [
              V2SlotChange(
                personId: 'nora',
                deviceId: 'nora-phone',
                data: _slot('nora', 'nora-phone'),
              ),
            ],
          ),
        ),
        throwsA(isA<V2ForbiddenException>()),
      );
      await expectLater(
        client.putList(
          aritz,
          version: 1,
          body: _body(
            slots: [
              for (var i = 0; i < 65; i++)
                V2SlotChange(
                  personId: 'p$i',
                  deviceId: 'aritz-phone',
                  data: _slot('p$i', 'aritz-phone'),
                ),
            ],
          ),
        ),
        throwsA(
          isA<SyncTransportException>().having(
            (e) => e.failure,
            'failure',
            SyncFailure.tooLarge,
          ),
        ),
      );
    });

    test('slots: delta, manifiesto con versión, GET con If-Match', () async {
      await client.createList(
        aritz,
        _body(
          slots: [
            V2SlotChange(
              personId: 'leo',
              deviceId: 'aritz-phone',
              data: _slot('leo', 'aritz-phone'),
            ),
          ],
        ),
      );
      // Una subida sin slots ([]) los conserva.
      await client.putList(aritz, version: 1, body: _body(common: 'BBBB'));
      final snap = ((await client.getList(aritz)) as V2GetOk).snapshot;
      expect(snap.version, 2);
      expect(snap.slots.single.key, 'leo/aritz-phone');
      expect(snap.slots.single.version, 1);
      final slot = await client.getSlot(
        aritz,
        version: 2,
        personId: 'leo',
        deviceId: 'aritz-phone',
      );
      expect((slot as V2SlotOk).slotVersion, 1);
      expect(
        await client.getSlot(
          aritz,
          version: 1,
          personId: 'leo',
          deviceId: 'aritz-phone',
        ),
        isA<V2SlotStale>(),
      );
      expect(
        await client.getSlot(
          aritz,
          version: 2,
          personId: 'nora',
          deviceId: 'aritz-phone',
        ),
        isA<V2SlotMissing>(),
      );
    });

    test('DELETE condicional: 412 con otra versión y 404 después', () async {
      await client.createList(aritz, _body());
      await client.putList(aritz, version: 1, body: _body());
      expect(await client.deleteList(aritz, version: 1), isA<V2WriteStale>());
      expect(await client.deleteList(aritz, version: 2), isA<V2WriteOk>());
      expect(await client.getList(aritz), isA<V2GetNotFound>());
      // Un syncId borrado no se puede volver a crear.
      expect(worker.hasList(_sync), isFalse);
    });

    test('a slot 404 without the Worker body is a transient failure', () async {
      await client.createList(aritz, _body());
      worker.tamper = (method, uri, r) => uri.path.contains('/slots/')
          ? SyncResponse(
              404,
              const {},
              Uint8List.fromList(utf8.encode('<html>Not found</html>')),
            )
          : r;
      await expectLater(
        client.getSlot(
          aritz,
          version: 1,
          personId: 'nora',
          deviceId: 'aritz-phone',
        ),
        throwsA(
          isA<SyncTransportException>().having(
            (e) => e.failure,
            'failure',
            SyncFailure.server,
          ),
        ),
      );
    });

    test('hallazgo 18: crear un syncId borrado es 410 retired para siempre y '
        'el cliente lo toma por lista que ya no está', () async {
      await client.createList(aritz, _body());
      expect(await client.deleteList(aritz, version: 1), isA<V2WriteOk>());
      final raw = await worker.send(
        'PUT',
        Uri.parse('https://sync.test/v2/lists/$_sync'),
        body: {
          'deviceId': 'leo-phone',
          'common': 'AAAA',
          'registry': {
            'v': 2,
            'records': <Object?>[],
            'vouches': <Object?>[],
            'revocations': <Object?>[],
          },
          'keyPackages': <Object?>[],
          'slots': <Object?>[],
        },
        headers: {
          'Authorization': _auth('leo-phone', 9).bearer,
          'If-Match': '"0"',
        },
      );
      expect(raw.status, 410);
      expect(raw.json()['error'], 'retired');
      for (final who in [aritz, nora, _auth('leo-phone', 9)]) {
        expect(await client.createList(who, _body()), isA<V2WriteNotFound>());
      }
      expect(await client.getList(aritz), isA<V2GetNotFound>());
    });

    test('hallazgo 18: capacity se lee del GET y 409 generation_full es un '
        'error propio y permanente', () async {
      await client.createList(aritz, _body());
      var snap = ((await client.getList(aritz)) as V2GetOk).snapshot;
      expect(snap.capacity!.credentials.used, 1);
      expect(snap.capacity!.credentials.warn, 48);
      expect(snap.capacity!.records.max, 512);
      expect(snap.capacity!.renew, isFalse);
      worker.fillGenerationForTesting(_sync, credentials: 48, records: 512);
      snap = ((await client.getList(aritz)) as V2GetOk).snapshot;
      expect(snap.capacity!.renew, isTrue);
      final full = V2SnapshotUpload(
        common: decodeBase64Url('AAAA'),
        registry: const {
          'v': 2,
          'records': [
            {'d': 'otro'},
          ],
          'vouches': <Object?>[],
          'revocations': <Object?>[],
        },
        keyPackages: const [],
      );
      await expectLater(
        client.putList(aritz, version: 1, body: full),
        throwsA(isA<V2GenerationFullException>()),
      );
      // Un capacity mal formado no se acepta.
      worker.tamper = (method, uri, r) => method == 'GET'
          ? _withBody(
              r,
              (j) => {
                ...j,
                'capacity': {'renew': 'sí'},
              },
            )
          : r;
      await expectLater(
        client.getList(aritz),
        throwsA(
          isA<SyncTransportException>().having(
            (e) => e.failure,
            'failure',
            SyncFailure.protocol,
          ),
        ),
      );
    });

    test('429 con Retry-After y 428 como error de protocolo', () async {
      await client.createList(aritz, _body());
      worker.rateLimitNext = 30;
      await expectLater(
        client.getList(aritz),
        throwsA(
          isA<SyncTransportException>()
              .having((e) => e.failure, 'failure', SyncFailure.rateLimited)
              .having(
                (e) => e.retryAfter,
                'retryAfter',
                const Duration(seconds: 30),
              ),
        ),
      );
      final raw = await worker.send(
        'PUT',
        Uri.parse('https://sync.test/v2/lists/$_sync'),
        body: {'common': 'AAAA'},
        headers: {'Authorization': aritz.bearer},
      );
      expect(raw.status, 428);
      worker.tamper = (method, uri, r) => raw;
      await expectLater(
        client.putList(aritz, version: 1, body: _body()),
        throwsA(
          isA<SyncTransportException>().having(
            (e) => e.failure,
            'failure',
            SyncFailure.protocol,
          ),
        ),
      );
    });
  });

  group('servidor que manipula', () {
    setUp(() async {
      await client.createList(
        aritz,
        _body(
          slots: [
            V2SlotChange(
              personId: 'leo',
              deviceId: 'aritz-phone',
              data: _slot('leo', 'aritz-phone'),
            ),
          ],
        ),
      );
    });

    test('una versión que no casa con el ETag no se acepta', () async {
      worker.tamper = (method, uri, r) =>
          method == 'GET' ? _withBody(r, (j) => {...j, 'version': 7}) : r;
      await expectLater(
        client.getList(aritz),
        throwsA(isA<SyncTransportException>()),
      );
    });

    // Cloudflare comprime las instantáneas grandes y pasa el ETag a W/"N"
    // (las primeras versiones de prueba no podían emparejar detrás del proxy).
    SyncResponse weakEtag(SyncResponse r, {int? version}) => SyncResponse(
      r.status,
      {
        ...r.headers,
        'etag': 'W/"${version ?? SyncV2Client.etagVersion(r.headers['etag'])}"',
      },
      r.body,
    );

    test('un ETag débil (W/"N") con la misma versión se acepta', () async {
      worker.tamper = (method, uri, r) =>
          method == 'GET' && r.status == 200 ? weakEtag(r) : r;
      final got = await client.getList(aritz);
      expect(got, isA<V2GetOk>());
    });

    test('un ETag débil con otra versión tampoco se acepta', () async {
      worker.tamper = (method, uri, r) =>
          method == 'GET' && r.status == 200 ? weakEtag(r, version: 7) : r;
      await expectLater(
        client.getList(aritz),
        throwsA(isA<SyncTransportException>()),
      );
    });

    test('un slot de otra versión que la pedida no se acepta', () async {
      worker.tamper = (method, uri, r) => uri.path.contains('/slots/')
          ? SyncResponse(
              200,
              {'etag': '"9"'},
              Uint8List.fromList(
                utf8.encode(
                  jsonEncode({'version': 9, 'slotVersion': 1, 'data': 'AAAA'}),
                ),
              ),
            )
          : r;
      await expectLater(
        client.getSlot(
          aritz,
          version: 1,
          personId: 'leo',
          deviceId: 'aritz-phone',
        ),
        throwsA(isA<SyncTransportException>()),
      );
    });

    test('un manifiesto con un slot más nuevo que la lista no vale', () async {
      worker.tamper = (method, uri, r) => method == 'GET'
          ? _withBody(r, (j) {
              final slots = [
                for (final s in j['slots'] as List)
                  {...(s as Map).cast<String, Object?>(), 'version': 5},
              ];
              return {...j, 'slots': slots};
            })
          : r;
      await expectLater(
        client.getList(aritz),
        throwsA(isA<SyncTransportException>()),
      );
    });

    test('una escritura que no sube la versión no vale', () async {
      worker.tamper = (method, uri, r) => method == 'PUT'
          ? SyncResponse(200, {
              'etag': '"1"',
            }, Uint8List.fromList(utf8.encode('{"version":1}')))
          : r;
      await expectLater(
        client.putList(aritz, version: 1, body: _body()),
        throwsA(isA<SyncTransportException>()),
      );
    });
  });

  group('revocar', () {
    test('la credencial revocada queda fuera de todo y su WS se cierra '
        'con 4401', () async {
      await client.createList(aritz, _body());
      worker.addCredentialForTesting(_sync, 'nora-phone', nora.credential);
      final events = <SyncEvent>[];
      final done = Completer<void>();
      client
          .watch(nora)
          .listen(events.add, onDone: done.complete, onError: (_) {});
      await Future<void>.delayed(Duration.zero);
      expect(worker.watchers(_sync), 1);
      expect(await client.revoke(aritz, 'nora-phone'), 2);
      await done.future;
      expect(events.first, isA<SyncOpenEvent>());
      expect(events.last, isA<SyncRevokedEvent>());
      for (final call in [
        () => client.getList(nora),
        () => client.putList(nora, version: 2, body: _body()),
        () => client.deleteList(nora, version: 2),
      ]) {
        await expectLater(
          call(),
          throwsA(
            isA<SyncTransportException>().having(
              (e) => e.failure,
              'failure',
              SyncFailure.unauthorized,
            ),
          ),
        );
      }
      // Idempotente y visible en devices.
      expect(await client.revoke(aritz, 'nora-phone'), 2);
      final snap = ((await client.getList(aritz)) as V2GetOk).snapshot;
      expect(
        snap.devices.firstWhere((d) => d.deviceId == 'nora-phone').revoked,
        isTrue,
      );
    });

    test('B2: condicional con ifVersion (If-Match); 412 no revoca; sin '
        'ifVersion no lleva precondición', () async {
      final leo = _auth('leo-phone', 3);
      final sent = <String?>[];
      final watching = SyncV2Client(
        base: Uri.parse('https://sync.test'),
        sendRequest: (method, uri, {body, headers = const {}}) {
          if (method == 'POST' && uri.path.endsWith('/revoke')) {
            sent.add(headers['If-Match']);
          }
          return worker.send(method, uri, body: body, headers: headers);
        },
        openSocket: worker.socket,
      );
      await client.createList(aritz, _body());
      worker.addCredentialForTesting(_sync, 'nora-phone', nora.credential);
      worker.addCredentialForTesting(_sync, 'leo-phone', leo.credential);
      await expectLater(
        watching.revoke(aritz, 'nora-phone', ifVersion: 0),
        throwsA(isA<V2RevokeStaleException>()),
      );
      expect(worker.devicesOf(_sync)['nora-phone'], isFalse);
      expect(await watching.revoke(aritz, 'nora-phone', ifVersion: 1), 2);
      expect(worker.devicesOf(_sync)['nora-phone'], isTrue);
      expect(await watching.revoke(aritz, 'leo-phone'), 3);
      expect(sent, ['"0"', '"1"', null]);
    });
  });

  group('invitaciones v2', () {
    test('classifies genuine reveal and approval Worker errors', () async {
      late (int, String) error;
      final transport = SyncV2Client(
        base: Uri.parse('https://sync.test'),
        sendRequest: (_, _, {body, headers = const {}}) async => SyncResponse(
          error.$1,
          {},
          utf8.encode(jsonEncode({'error': error.$2})),
        ),
      );
      final auth = _auth('aritz', 1);
      error = (400, 'bad_reveal');
      await expectLater(
        transport.revealInvite(auth, _sync, {}),
        throwsA(
          isA<SyncTransportException>()
              .having((e) => e.failure, 'failure', SyncFailure.protocol)
              .having((e) => e.message, 'error', 'bad_reveal'),
        ),
      );
      error = (409, 'generation_full');
      await expectLater(
        transport.approveInvite(auth, _sync, version: 1, package: {}),
        throwsA(
          isA<V2InviteConflictException>().having(
            (e) => e.code,
            'code',
            'generation_full',
          ),
        ),
      );
    });

    Map<String, Object?> offer(String device) => {
      'v': 2,
      'host': {'d': device},
      'c': encodeBase64Url(List.filled(32, 3)),
    };
    final guestCredential = _cred(9);
    final guestVerifier = Uint8List.fromList(
      const DartSha256().hashSync(guestCredential).bytes,
    );
    Map<String, Object?> answer(String device) => {
      'v': 2,
      'guest': {'d': device},
      'vouch': <String, Object?>{},
      'gn': encodeBase64Url(List.filled(32, 4)),
    };

    for (final status in [204, 404]) {
      test('offer $status means wait only when allowNotYet is true', () async {
        var pending = false;
        worker.tamper = (method, uri, response) {
          expect(method, 'GET');
          expect(uri.path, '/v2/invites/$_sync/offer');
          expect(uri.queryParameters, pending ? {'pending': '204'} : isEmpty);
          return SyncResponse(
            status,
            const {},
            status == 404 ? utf8.encode('{"error":"not_found"}') : Uint8List(0),
          );
        };
        await expectLater(
          client.getOffer(_sync),
          throwsA(
            status == 404
                ? isA<InviteGoneException>()
                : isA<SyncTransportException>(),
          ),
        );
        pending = true;
        await expectLater(
          client.getOffer(_sync, allowNotYet: true),
          throwsA(isA<V2OfferNotYetException>()),
        );
      });
    }

    test('only Worker errors confirm invitation state changes', () async {
      late SyncResponse response;
      final transport = SyncV2Client(
        base: Uri.parse('https://sync.test'),
        sendRequest: (_, _, {body, headers = const {}}) async => response,
      );
      final auth = _auth('aritz', 1);
      Future<Object?> result() =>
          transport.pollInviteResult(_sync, credential: guestCredential);
      Future<Object?> checkpoint() =>
          transport.getInviteCheckpoint(_sync, credential: guestCredential);
      Future<Object?> withdraw() =>
          transport.withdrawInvite(_sync, credential: guestCredential);
      Future<void> answerInvite() => transport.answerInvite(
        _sync,
        answer: answer('nora'),
        verifier: guestVerifier,
      );
      for (final code in [401, 403, 404, 409, 410]) {
        response = SyncResponse(code, {}, utf8.encode('<html>'));
        for (final request in [
          result,
          checkpoint,
          withdraw,
          answerInvite,
          () => transport.deleteInvite(auth, _sync),
          () => transport.releaseInviteCheckpoint(
            _sync,
            credential: guestCredential,
          ),
        ]) {
          await expectLater(request(), throwsA(isA<UnconfirmedWorkerError>()));
        }
      }

      response = SyncResponse(404, {}, utf8.encode('{"error":"not_found"}'));
      expect(await result(), isA<V2InviteGone>());
      expect(await checkpoint(), isNull);
      expect(await withdraw(), V2InviteWithdrawal.gone);
      await expectLater(answerInvite(), throwsA(isA<InviteGoneException>()));
      await transport.deleteInvite(auth, _sync);
      await transport.releaseInviteCheckpoint(
        _sync,
        credential: guestCredential,
      );

      response = SyncResponse(401, {}, utf8.encode('{"error":"unauthorized"}'));
      for (final request in [result, checkpoint]) {
        await expectLater(
          request(),
          throwsA(
            isA<SyncTransportException>().having(
              (error) => error.failure,
              'failure',
              SyncFailure.unauthorized,
            ),
          ),
        );
      }
      response = SyncResponse(
        409,
        {},
        utf8.encode('{"error":"already_approved"}'),
      );
      expect(await withdraw(), V2InviteWithdrawal.alreadyApproved);
      response = SyncResponse(
        409,
        {},
        utf8.encode('{"error":"already_answered"}'),
      );
      await expectLater(answerInvite(), throwsA(isA<InviteTakenException>()));

      response = SyncResponse(200, {}, utf8.encode('{"login":true}'));
      await expectLater(answerInvite(), throwsA(isA<UnconfirmedWorkerError>()));
    });

    test(
      'offer 200 has the same content with and without pending=204',
      () async {
        await client.createList(aritz, _body());
        final expected = offer('aritz-phone');
        final ticket = await client.createInvite(
          aritz,
          expected,
          guestPerson: 'leo',
        );
        for (final pending in [false, true]) {
          worker.tamper = (method, uri, response) {
            expect(uri.queryParameters, pending ? {'pending': '204'} : isEmpty);
            expect(response.status, 200);
            return response;
          };
          final got = await client.getOffer(
            ticket.inviteId,
            allowNotYet: pending,
          );
          expect(got.offer, expected);
          expect(got.guestPerson, 'leo');
          expect(got.expiresAt.isAfter(DateTime.now()), isTrue);
        }
      },
    );

    test('oferta, respuesta única, revelación, aprobación y resultado '
        'repetible', () async {
      await client.createList(aritz, _body());
      final ticket = await client.createInvite(aritz, offer('aritz-phone'));
      final id = ticket.inviteId;
      expect((await client.getOffer(id)).offer, isA<Map>());
      expect(
        await client.pollInviteResult(id, credential: guestCredential),
        isA<V2InviteGone>(),
        reason: 'sin respuesta, la credencial no es de nadie',
      );
      await expectLater(
        client.revealInvite(aritz, id, {'v': 2, 'n': 'x'}),
        throwsA(
          isA<V2InviteConflictException>().having(
            (e) => e.code,
            'code',
            'invalid_state',
          ),
        ),
      );
      await client.answerInvite(
        id,
        answer: answer('leo-phone'),
        verifier: guestVerifier,
      );
      await expectLater(
        client.answerInvite(
          id,
          answer: answer('intruso'),
          verifier: Uint8List(32),
        ),
        throwsA(isA<InviteTakenException>()),
      );
      expect((await client.getInvite(aritz, id)).answer, isA<Map>());
      final pending = await client.pollInviteResult(
        id,
        credential: guestCredential,
      );
      expect((pending as V2InvitePending).reveal, isNull);
      await client.revealInvite(aritz, id, {
        'v': 2,
        'n': encodeBase64Url(List.filled(32, 5)),
      });
      final revealed = await client.pollInviteResult(
        id,
        credential: guestCredential,
      );
      expect((revealed as V2InvitePending).reveal, isA<Map>());
      expect(
        await client.approveInvite(aritz, id, version: 0, package: {}),
        isA<V2WriteStale>(),
      );
      final ok = await client.approveInvite(
        aritz,
        id,
        version: 1,
        package: {'k': 'cifrado'},
      );
      expect((ok as V2WriteOk).version, 2);
      for (var i = 0; i < 2; i++) {
        final result = await client.pollInviteResult(
          id,
          credential: guestCredential,
        );
        expect((result as V2InviteApproved).minVersion, 2);
        expect(result.syncId, _sync);
        expect(result.package['k'], 'cifrado');
      }
      // La credencial del invitado ya vale para la lista.
      final guest = V2Auth(
        syncId: _sync,
        deviceId: 'leo-phone',
        credential: guestCredential,
      );
      expect(await client.getList(guest), isA<V2GetOk>());
    });

    test('la invitación de otro dueño es 403 y una borrada, 404', () async {
      await client.createList(aritz, _body());
      worker.addCredentialForTesting(_sync, 'nora-phone', nora.credential);
      final id = (await client.createInvite(
        aritz,
        offer('aritz-phone'),
      )).inviteId;
      await expectLater(
        client.getInvite(nora, id),
        throwsA(isA<V2ForbiddenException>()),
      );
      await client.deleteInvite(aritz, id);
      await expectLater(
        client.getOffer(id),
        throwsA(isA<InviteGoneException>()),
      );
    });
  });
}
