@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/device_keys.dart';
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/sync/data/sync_transport.dart' show SyncEvent;
import 'package:regalos/features/sync/data/sync_transport_v2.dart';
import 'package:regalos/features/web_device/application/pending_queue.dart';
import 'package:regalos/features/web_device/application/vault_service.dart';
import 'package:regalos/features/web_device/application/web_gate_controller.dart';
import 'package:regalos/features/web_device/application/web_session_platform.dart';
import 'package:regalos/features/web_device/application/web_sync_engine.dart';
import 'package:regalos/features/web_device/data/vault_store.dart';
import 'package:regalos/features/web_device/presentation/web_gate_model.dart';
import 'package:web/web.dart' as web;

import 'test_support.dart';

class _OfflineSnapshot implements SyncV2Transport {
  _OfflineSnapshot(this.snapshot);
  final V2Snapshot snapshot;

  @override
  Future<V2GetResult> getList(
    V2Auth auth, {
    int? ifNoneMatch,
    bool requireWorkerError = true,
  }) async => V2GetOk(snapshot);

  @override
  Stream<SyncEvent> watch(V2Auth auth) => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('two browser tabs save and release before the PIN unlock upgrades IndexedDB', () async {
    final name = 'vault-cutover-${web.window.crypto.randomUUID()}';
    final h = VaultHarness();
    await h.enroll();
    final initial = FamilyDoc.empty('vault-list');
    final snapshot = V2Snapshot(
      version: 1,
      common: await sealFamilyDoc(
        doc: initial,
        listId: initial.listId,
        fromNode: 'bbbbbbbbbb',
        at: '',
        key: FamilyKey.fromBase64Url(
          h.service.opened.data['familyKey'] as String,
        ),
      ),
      registry: null,
      keyPackages: const [],
      slots: const [],
      devices: const [],
    );
    await h.service.saveData({
      ...h.service.opened.data,
      'listId': initial.listId,
      'snapshot': snapshotJson(snapshot),
      // Every paired browser has its own keys since the first web version.
      'deviceKeys': (await DeviceKeys.generate()).toJson(),
    });
    final beforeDraft = await h.store.read();
    final draft = initial.set(
      HlcClock(node: 'bbbbbbbbbb'),
      Collections.gifts,
      'g-draft',
      {'recipientId': 'leo', 'title': 'Borrador confirmado'},
    );
    final draftId = await PendingQueue(h.service)
        .add(draft, kind: PendingKind.privateScope, inboxPerson: 'leo');
    final saved = jsonEncode((await h.store.read()).toJson());
    final original = await openVaultStore(
      name: name,
      version: kLegacyVaultDbVersion,
    );
    await original.transaction((_) => beforeDraft);
    final vault = VaultService(
      store: original,
      guard: h.client,
      crypto: FastTestCrypto(),
    );

    final events = <String>[];
    final signals = <String, Completer<void>>{};
    Future<void> waitFor(String event) =>
        (signals[event] ??= Completer<void>()).future;
    final listener = ((web.Event event) {
      final value = (event as web.MessageEvent).data;
      if (!value.isA<JSString>()) return;
      final message = (value as JSString).toDart;
      if (!message.startsWith('$name:')) return;
      final signal = message.substring(name.length + 1);
      events.add(signal);
      (signals[signal] ??= Completer<void>()).complete();
    }).toJS;
    web.window.addEventListener('message', listener);
    addTearDown(() => web.window.removeEventListener('message', listener));

    final openedTab = web.window.open('about:blank', '_blank');
    expect(openedTab, isNotNull);
    final oldTab = openedTab!;
    addTearDown(() => oldTab.close());
    final script =
        oldTab.document.createElement('script') as web.HTMLScriptElement;
    script.text =
        '''
const name = ${jsonEncode(name)};
const notify = state => opener.postMessage(name + ':' + state, '*');
const command = value => new Promise(resolve => {
  const receive = event => {
    if (event.source !== opener || event.data !== name + ':' + value) return;
    removeEventListener('message', receive);
    resolve();
  };
  addEventListener('message', receive);
});
const open = () => indexedDB.open(name, 1);
const result = request => new Promise((resolve, reject) => {
  request.onsuccess = () => resolve(request.result);
  request.onerror = () => reject(request.error);
});
navigator.locks.request(name, async () => {
  const db = await result(open());
  db.onversionchange = () => {
    notify('premature-versionchange');
    db.close();
  };
  const save = command('save');
  notify('legacy-locked');
  await save;
  const tx = db.transaction('vault', 'readwrite');
  const complete = new Promise((resolve, reject) => {
    tx.oncomplete = resolve;
    tx.onabort = reject;
  });
  tx.objectStore('vault').put(${jsonEncode(saved)}, 'state');
  await complete;
  notify('draft-committed');
  db.close();
}).then(async () => {
  const reopen = command('reopen');
  notify('legacy-released');
  await reopen;
  try {
    (await result(open())).close();
    notify('legacy-reopened');
  } catch (error) {
    notify(error.name);
  }
});
''';
    oldTab.document.head!.appendChild(script);
    await waitFor('legacy-locked');

    var opened = false;
    final gate = WebGateController(
      vault: vault,
      platform: createSessionPlatform(name: name),
      transport: () => _OfflineSnapshot(snapshot),
      openBrowserStore: ({version}) async {
        if (version == kCurrentVaultDbVersion) {
          expect(
            events,
            containsAllInOrder(['draft-committed', 'legacy-released']),
          );
          events.add('upgrade-requested');
        }
        return openVaultStore(name: name, version: version);
      },
      createContainer: (_) => opened = true,
      disposeContainer: () {},
    );
    addTearDown(() async {
      await gate.close();
      vault.store.close();
      web.window.indexedDB.deleteDatabase(name);
    });
    await gate.initialize();
    await gate.submitPin('123456');
    expect(gate.view, isA<WebGateOtherTab>());
    await gate.useHere();
    await gate.submitPin('123456');
    expect(gate.view, isA<WebGateOtherTab>());
    expect(events, ['legacy-locked']);
    expect(vault.store.schemaVersion, kLegacyVaultDbVersion);

    oldTab.postMessage('$name:save'.toJS, '*'.toJS);
    await waitFor('legacy-released');
    await gate.submitPin('123456');
    expect(opened, isTrue);
    expect(vault.store.schemaVersion, kCurrentVaultDbVersion);
    expect(vault.isMigratedVault, isTrue);
    final entries = await gate.queue.entries();
    expect(entries.single.id, draftId);
    expect(entries.single.delta.sameContents(draft), isTrue);
    expect(entries.single.inboxPerson, 'leo');
    expect(events, isNot(contains('premature-versionchange')));

    oldTab.postMessage('$name:reopen'.toJS, '*'.toJS);
    await Future.any([waitFor('VersionError'), waitFor('legacy-reopened')]);
    expect(events.last, 'VersionError');
  });
}
