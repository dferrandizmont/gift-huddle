// ADR 0012, security review of phase C: a link that brings the app back is
// handed over by the system before it says that the app is back, and the lock
// only decides then.
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/phone_state.dart';
import 'package:regalos/core/sync/envelope.dart' show kShareHost;
import 'package:regalos/core/theme/accent_palette.dart';
import 'package:regalos/core/theme/app_theme.dart';
import 'package:regalos/features/lock/application/lock_gate_state.dart';
import 'package:regalos/features/lock/presentation/lock_gate.dart';
import 'package:regalos/features/sync/data/sync_config.dart';
import 'package:regalos/features/sync/invites/incoming_invite.dart';
import 'package:regalos/l10n/app_localizations.dart';

import '../helpers/fake_sync_server.dart';
import '../helpers/inherited_phone.dart';
import '../helpers/phone_harness.dart';

const _invite = 'AAAAAAAAAAAAAAAAAAAAAA';

void main() {
  for (final (name, away, locks) in [
    ('after a long time, with the PIN', const Duration(seconds: 40), true),
    ('after a moment, without locking', const Duration(seconds: 5), false),
  ]) {
    for (final kind in ['invitation', 'shared link', 'file']) {
      testWidgets('$kind that brings the app back $name', (tester) async {
        late PhoneHarness phone;
        await tester.runAsync(() async {
          phone = PhoneHarness(
            stores: await inheritedPhone(InheritedLayout.root, v1016: true),
            familyOverrides: [
              syncTransportProvider.overrideWithValue(
                FakeSyncServer().connect(),
              ),
              syncV2TransportProvider.overrideWithValue(null),
            ],
          );
          await phone.start();
          await phone.setPin();
        });
        expect(phone.state.stage, PhoneStage.open);
        await tester.pumpWidget(
          phone.installation.scope(
            child: MaterialApp(
              theme: buildTheme(AccentId.lavender.palette, Brightness.light),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: const LockGate(child: SizedBox()),
            ),
          ),
        );
        Future<void> settle() async {
          for (var i = 0; i < 10; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 2)),
            );
            await tester.pump(const Duration(milliseconds: 10));
          }
        }

        await settle();
        expect(phone.gate, LockGateContent.none);
        String? invite() => phone.family.read(incomingInviteProvider);
        int received() =>
            phone.outsideEvents.length + (invite() == null ? 0 : 1);

        final states = tester.binding.handleAppLifecycleStateChanged;
        states(AppLifecycleState.inactive);
        states(AppLifecycleState.hidden);
        states(AppLifecycleState.paused);
        await tester.pump(away);
        switch (kind) {
          case 'invitation':
            phone.links.controller.add('https://gifthuddle.app/i#$_invite');
          case 'shared link':
            phone.links.controller.add('https://$kShareHost/s#c29icmU');
          case 'file':
            await phone.exchange.receive!(Uint8List.fromList([1, 2, 3]));
        }
        await settle();
        expect(received(), 0, reason: 'the lock has not decided yet');
        states(AppLifecycleState.hidden);
        states(AppLifecycleState.inactive);
        await settle();
        expect(received(), 0);
        states(AppLifecycleState.resumed);
        await settle();
        if (locks) {
          expect(phone.gate, LockGateContent.locked);
          expect(received(), 0, reason: 'waits for the PIN');
          // Not awaited: part of it waits for what the lock screen started.
          phone.unlock().ignore();
          for (var i = 0; i < 20 && phone.gate != LockGateContent.none; i++) {
            await settle();
          }
        }
        expect(phone.gate, LockGateContent.none);
        expect(received(), 1, reason: 'and is not lost');
        if (kind == 'invitation') expect(invite(), _invite);

        await tester.pumpWidget(const SizedBox());
        var closed = false;
        phone.kill().then((_) => closed = true).ignore();
        for (var i = 0; i < 40 && !closed; i++) {
          await settle();
        }
        expect(closed, isTrue);
        await tester.pump(const Duration(seconds: 1));
      });
    }
  }
}
