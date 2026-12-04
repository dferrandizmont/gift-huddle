import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/web_bootstrap.dart';
import 'package:regalos/features/web_device/data/vault_store.dart';
import 'package:regalos/features/web_device/data/vault_transaction.dart';
import 'package:regalos/features/web_device/presentation/web_gate.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'test_support.dart';

class _Transaction implements VaultStorageTransaction {
  @override
  late void Function() onComplete;
  @override
  late void Function() onFailure;
  late void Function(String?) loaded;
  String? pending;
  String durable = jsonEncode(VaultState().toJson());
  bool putSucceeded = false;
  bool aborted = false;
  @override
  void read(void Function(String?) callback) => loaded = callback;
  @override
  void put(String value) {
    pending = value;
    putSucceeded = true;
  }

  @override
  void abort() {
    aborted = true;
    onFailure();
  }

  void complete() {
    durable = pending ?? durable;
    onComplete();
  }
}

class _StoredVault extends VaultStore {
  _StoredVault(String raw) : tx = _Transaction()..durable = raw;

  final _Transaction tx;
  var writes = 0;

  @override
  Future<VaultState> read() {
    final read = runVaultTransaction(tx, null);
    tx.loaded(tx.durable);
    if (!tx.aborted) tx.complete();
    return read;
  }

  @override
  Future<void> transaction(VaultState Function(VaultState) update) async {
    writes++;
    throw StateError('Unexpected write during startup');
  }
}

void main() {
  testWidgets('partial vault offers a retry and preserves the stored bytes', (
    tester,
  ) async {
    tester.platformDispatcher.localeTestValue = const Locale('en');
    addTearDown(tester.platformDispatcher.clearLocaleTestValue);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    const raw =
        '{"pending":null,"curent":{"entries":{"queued":{"ciphertext":"opaque"}}}}';
    final store = _StoredVault(raw);
    await tester.pumpWidget(
      WebBootstrap(
        preferences: prefs,
        vaultStoreOpener: () async => store,
        sessionPlatformFactory: () => FakeSessionPlatform(FakeLockHub()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Try again'), findsOneWidget);
    expect(find.textContaining('damaged'), findsOneWidget);
    expect(find.byType(WebGate), findsNothing);
    expect(store.writes, 0);
    expect(store.tx.putSucceeded, isFalse);
    expect(store.tx.durable, raw);
  });

  test('a malformed persisted box is different from a fresh install', () async {
    for (final raw in ['invalid JSON', '{}', '{"current":false}']) {
      final tx = _Transaction();
      final read = expectLater(
        runVaultTransaction(tx, null),
        throwsA(isA<VaultStoreFormatException>()),
      );
      tx.loaded(raw);
      await read;
      expect(tx.putSucceeded, isFalse);
    }

    final tx = _Transaction();
    final read = runVaultTransaction(tx, null);
    tx.loaded(null);
    tx.complete();
    final fresh = await read;
    expect(fresh.current, isNull);
    expect(fresh.pending, isNull);
  });

  for (final abort in [false, true]) {
    test(
      'successful put waits for transaction ${abort ? 'abort' : 'oncomplete'}',
      () async {
        final tx = _Transaction();
        var saved = false;
        final future =
            runVaultTransaction(
              tx,
              (_) => VaultState(
                pending: VaultSet(
                  header: {'format': 1},
                  box: {'ciphertext': 'opaque'},
                ),
              ),
            ).then((value) {
              saved = true;
              return value;
            });
        final rejected = abort ? expectLater(future, throwsStateError) : null;
        tx.loaded(tx.durable);
        await Future<void>.delayed(Duration.zero);
        expect(tx.putSucceeded, isTrue);
        expect(saved, isFalse);
        expect(
          VaultState.fromJson(jsonDecode(tx.durable) as Map).pending,
          isNull,
        );
        if (abort) {
          tx.abort();
          await rejected;
          expect(saved, isFalse);
          expect(
            VaultState.fromJson(jsonDecode(tx.durable) as Map).pending,
            isNull,
          );
        } else {
          tx.complete();
          expect((await future).pending, isNotNull);
          expect(saved, isTrue);
          expect(
            VaultState.fromJson(jsonDecode(tx.durable) as Map).pending,
            isNotNull,
          );
        }
      },
    );
  }
}
