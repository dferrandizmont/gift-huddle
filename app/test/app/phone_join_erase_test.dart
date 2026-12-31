// A join that is halfway when it has to end: «Erase everything», a
// cancellation that cannot delete, a journal that cannot be followed, and a
// key store that does not answer (ADR 0012, phase E).
@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/phone_state.dart';
import 'package:regalos/core/sync/pairing_v2.dart' show kWishProtocolField;
import 'package:regalos/features/family/data/family_index.dart';
import 'package:regalos/features/family/data/generation_storage.dart'
    show confirmedEraseFile;
import 'package:regalos/features/groups/application/group_join.dart';
import 'package:regalos/features/groups/application/phone_groups.dart';
import 'package:regalos/features/settings/application/erase_all.dart';

import '../helpers/groups_harness.dart';
import '../helpers/joining_harness.dart';
import '../helpers/phone_harness.dart';
import '../sync/sync_harness.dart' show eventually;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late GroupsWorker worker;
  setUp(() => worker = GroupsWorker());

  Future<PhoneHarness> one() async {
    final phone = PhoneHarness(familyOverrides: joiningOverrides(worker));
    addTearDown(phone.kill);
    await phone.start();
    await phone.createFamily();
    await phone.addPerson('Leo');
    await phone.phone.published;
    return phone;
  }

  /// Waiting for the code to be compared, or with it [confirmed].
  Future<HostPhone> halfway(PhoneHarness phone, {bool confirmed = true}) async {
    final host = await HostPhone.start(worker);
    await phone.ask(await host.invite());
    await phone.joinReaches(GroupJoinPhase.compare);
    if (confirmed) {
      phone.join.confirmCode();
      await phone.phone.published;
    }
    await host.compares();
    return host;
  }

  Iterable<SeenRequest> asked() =>
      worker.requests.where((r) => r.path.startsWith('/v2/invites/'));

  String journalOf(PhoneHarness phone) => phone.secrets.values.keys.singleWhere(
    (name) => name.endsWith(kJoinJournal),
  );

  Set<String> newRoots(PhoneHarness phone) => {
    for (final name in phone.bytes().keys)
      if (name.contains('families.')) name,
  };

  group('«Erase everything» with a join halfway', () {
    for (final confirmed in [false, true]) {
      test('reports remote uncertainty when the joining code was '
          '${confirmed ? 'confirmed' : 'still being compared'}', () async {
        final phone = await one();
        final host = await halfway(phone, confirmed: confirmed);
        final result = await phone.family.read(eraseAllProvider).erase();
        expect(
          result,
          confirmed
              ? EraseAllResult.serverUnconfirmed
              : EraseAllResult.complete,
        );
        await phone.settled();
        expect(phone.opened.hasFamily, isFalse);
        expect(newRoots(phone), isEmpty);
        if (confirmed) await host.approve();
      });
    }

    for (final confirmed in [false, true]) {
      for (final queued in [false, true]) {
        test('${confirmed ? 'waiting for the approval' : 'comparing'}'
            '${queued ? ', with a publication in the queue' : ''}: nothing is '
            'left, in memory or on disk', () async {
          final phone = await one();
          await phone.connect();
          final host = await halfway(phone, confirmed: confirmed);
          final eraser = phone.family.read(eraseAllProvider);
          await eraser.eraseServerCopy();
          if (queued) unawaited(phone.phone.publishIndex());
          await eraser.eraseLocal();
          await phone.settled();
          expect(phone.joining.phase, GroupJoinPhase.idle);
          worker.requests.clear();
          // The other person knows nothing, and lets it in.
          await host.pairing.confirm();
          phone.join.confirmCode();
          await Future<void>.delayed(const Duration(milliseconds: 300));
          await phone.phone.published;
          expect(asked(), isEmpty);
          expect(phone.joining.phase, GroupJoinPhase.idle);
          expect(newRoots(phone), isEmpty);
          expect(
            phone.stores.files.files,
            isNot(contains(familyOperationsFile)),
          );

          // The phone is as new, in this process too.
          await phone.createFamily();
          await phone.phone.published;
          expect(phone.told.reserved, 0);
          expect(
            await phone.actions.create(
              name: 'Primos',
              currentName: 'Casa',
              deviceName: '',
            ),
            GroupResult.done,
          );
          await phone.nothingHalfway();
          await phone.restart();
          await phone.nothingHalfway();
          expect(phone.told.groups, hasLength(2));
          expect(asked(), isEmpty);
          // And another group can be joined.
          await phone.joinFrom(await HostPhone.start(worker));
          expect(phone.told.groups, hasLength(3));
        });
      }
    }

    test(
      'asked for just while the journal is being read: it is not followed',
      () async {
        final phone = await one();
        await halfway(phone);
        await phone.kill();
        await phone.boot();
        var read = 0;
        phone.secrets.fault = (op, name) {
          if (op == 'read' && name.endsWith(kJoinJournal) && read++ == 0) {
            phone.join.stop();
          }
        };
        worker.requests.clear();
        await phone.phone.start();
        await eventually(() => read > 0, reason: 'the journal');
        await Future<void>.delayed(const Duration(milliseconds: 200));
        expect(phone.joining.phase, GroupJoinPhase.idle);
        expect(asked(), isEmpty);
      },
    );

    test('if it cannot begin, the join goes on', () async {
      final phone = await one();
      final host = await halfway(phone);
      phone.files.fault = (op, name) {
        if (op == 'before' && name == confirmedEraseFile) {
          throw StateError('disk');
        }
      };
      await expectLater(
        phone.family.read(eraseAllProvider).eraseLocal(),
        throwsStateError,
      );
      phone.files.fault = null;
      expect(phone.state.stage, PhoneStage.open);
      expect(phone.people, {'Leo'});
      await phone.joinReaches(GroupJoinPhase.waitingApproval);
      await host.approve();
      await phone.joinReaches(GroupJoinPhase.done);
      await phone.nothingHalfway();
      expect(phone.told.groups, hasLength(2));
    });

    test('cut in the middle, the join does not come back while it is not '
        'finished, nor after', () async {
      final phone = await one();
      final host = await halfway(phone);
      phone.brokenWipe = true;
      try {
        await phone.family.read(eraseAllProvider).eraseLocal();
      } on Object {
        // It says that it could not.
      }
      await eventually(
        () => phone.state.stage == PhoneStage.eraseIncomplete,
        reason: '${phone.state.stage}',
      );
      worker.requests.clear();
      await host.pairing.confirm();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(asked(), isEmpty);
      phone.brokenWipe = false;
      await phone.phone.retry();
      await phone.settled();
      expect(newRoots(phone), isEmpty);
      await phone.createFamily();
      await phone.phone.published;
      await phone.nothingHalfway();
      await phone.joinFrom(await HostPhone.start(worker));
      expect(phone.told.groups, hasLength(2));
    });
  });

  test(
    'cancelled with a journal that cannot be deleted, it is final',
    () async {
      final phone = await one();
      final host = await halfway(phone);
      phone.secrets.fault = (op, name) {
        if (op == 'delete' && name.endsWith(kJoinJournal)) {
          throw StateError('keychain');
        }
      };
      // The cancellation survives even if neither withdrawal nor deletion works.
      worker.unreachable.add('/withdraw');
      await phone.join.cancel();
      phone.join.unwatch();
      await phone.quiet();
      expect(journalOf(phone), isNotEmpty);
      await host.approve();
      await phone.kill();
      phone.secrets.fault = null;
      worker.requests.clear();
      await phone.start();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await phone.nothingHalfway();
      expect(phone.told.groups, hasLength(1));
      expect(asked(), isEmpty);
    },
  );

  group('a journal that cannot be followed is said, once', () {
    for (final (what, change) in <(String, String Function(String raw))>[
      ('damaged', (raw) => raw.substring(0, raw.length ~/ 2)),
      (
        'of another protocol',
        (raw) {
          final json = jsonDecode(raw) as Map<String, Object?>;
          final offer = json['offer']! as Map<String, Object?>;
          expect(offer, contains(kWishProtocolField));
          offer[kWishProtocolField] = (offer[kWishProtocolField]! as int) + 1;
          return jsonEncode(json);
        },
      ),
    ]) {
      test(what, () async {
        final phone = await one();
        await halfway(phone);
        await phone.kill();
        final journal = journalOf(phone);
        phone.secrets.values[journal] = change(phone.secrets.values[journal]!);
        await phone.start();
        await phone.quiet();
        expect(phone.told.notice, isA<GroupJoinLostNotice>());
        await phone.nothingHalfway();
        await phone.restart();
        await phone.quiet();
        expect(phone.told.notice, isNull);
      });
    }
  });

  group(
    'a cut around the installation, and a key store that says «nothing»',
    () {
      /// Until [stops] says that the power goes.
      Future<PhoneHarness> cutAt(
        bool Function(String op, String name) stops,
      ) async {
        final phone = await one();
        final host = await halfway(phone);
        var cut = false;
        void fault(String op, String name) {
          if (op == 'read' || op == 'list') return;
          if (cut || stops(op, name)) {
            cut = true;
            throw StateError('cut');
          }
        }

        phone.secrets.fault = fault;
        phone.files.fault = fault;
        await host.approve();
        await eventually(() => cut, reason: 'the cut');
        await phone.kill();
        phone.secrets.fault = null;
        phone.files.fault = null;
        return phone;
      }

      for (final silent in ['family.identity', 'family.syncV2']) {
        test('$silent: a whole group is not deleted', () async {
          final phone = await cutAt(
            (op, name) => op == 'before' && name.startsWith('family.index'),
          );
          // Nothing can be asked for again.
          worker.expireInvites();
          final before = newRoots(phone);
          phone.secrets.silent.add(
            phone.secrets.values.keys.singleWhere(
              (name) => name.startsWith('families.') && name.endsWith(silent),
            ),
          );
          await phone.start();
          await Future<void>.delayed(const Duration(milliseconds: 300));
          await phone.phone.published;
          expect(newRoots(phone), containsAll(before));
          expect(phone.told.reserved, 1);
          await phone.kill();
          phone.secrets.silent.clear();
          await phone.start();
          await eventually(
            () => phone.told.groups.length == 2,
            reason: 'joined',
          );
          expect((await phone.look(phone.told.groups.last.id)).people, {
            'Aritz',
            'Nora',
          });
          await phone.nothingHalfway();
        });
      }

      test(
        'the note of a half installation: it is not taken for whole',
        () async {
          final phone = await cutAt(
            (op, name) => op == 'after' && name.endsWith('family.syncV2'),
          );
          final note = phone.secrets.values.keys.singleWhere(
            (name) =>
                name.startsWith('families.') && name.endsWith('pendingV2'),
          );
          phone.secrets.silent.add(note);
          await phone.start();
          await Future<void>.delayed(const Duration(milliseconds: 300));
          expect(phone.told.groups, hasLength(1));
          await phone.kill();
          phone.secrets.silent.clear();
          await phone.start();
          await eventually(
            () => phone.told.groups.length == 2,
            reason: 'joined',
          );
          await phone.nothingHalfway();
          expect(phone.secrets.values, isNot(contains(note)));
        },
      );
    },
  );

  group('whether the other phone may show this one', () {
    Future<GroupJoinState> gone(PhoneHarness phone) async {
      worker.expireInvites();
      await phone.joinReaches(GroupJoinPhase.gone);
      return phone.joining;
    }

    test('approved while the app was closed, and gone: it may', () async {
      final phone = await one();
      final host = await halfway(phone);
      await phone.kill();
      await host.approve();
      worker.expireInvites();
      await phone.boot();
      phone.join.watch();
      await phone.phone.start();
      await phone.joinReaches(GroupJoinPhase.gone);
      expect(phone.joining.leftoverDevice, isTrue);
    });

    for (final (offset, leftover) in [
      (const Duration(minutes: 2, milliseconds: -1), false),
      (const Duration(minutes: 2), false),
      (const Duration(minutes: 2, milliseconds: 1), true),
    ]) {
      test(
        'gone $offset after it was still waiting: leftover $leftover',
        () async {
          var now = DateTime.now();
          await withClock(Clock(() => now), () async {
            final phone = await one();
            await halfway(phone);
            await eventually(
              () =>
                  asked().where((r) => r.path.endsWith('/result')).length >= 2,
              reason: 'a confirmed guest has had a pending response',
            );
            now = now.add(offset);
            expect((await gone(phone)).leftoverDevice, leftover);
          });
        },
      );
    }

    test('nobody confirmed here: only if the server said so', () async {
      for (final approved in [false, true]) {
        worker = GroupsWorker();
        final phone = await one();
        final host = await halfway(phone, confirmed: false);
        // Without the screen the code is looked after from time to time.
        if (approved) {
          await host.approve();
          await phone.restart();
          phone.join.watch();
          await phone.joinReaches(GroupJoinPhase.compare);
        }
        await phone.join.cancel();
        expect(phone.joining.phase, GroupJoinPhase.cancelled);
        expect(phone.joining.leftoverDevice, approved);
        await phone.kill();
      }
    });

    test(
      'cancelled once confirmed: the other phone can still say yes',
      () async {
        final phone = await one();
        await halfway(phone);
        await phone.join.cancel();
        expect(phone.joining.leftoverDevice, isTrue);
      },
    );
  });
}
