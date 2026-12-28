// Segunda ronda de interfaz, detalles: un móvil que antes era de Leo no invita
// a otro para Leo, y un enlace nuevo se usa sin salir de «Unirme».
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/platform/link_source.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/data/family_store.dart'
    show FamilyIdentity;
import 'package:regalos/features/lock/application/lock_controller.dart';
import 'package:regalos/features/sync/application/pairing_v2_controller.dart';
import 'package:regalos/features/sync/presentation/join_invite_screen.dart';
import 'package:regalos/features/sync/presentation/pairing_v2_host_view.dart';

import '../app/invite_link_listener_test.dart' show TestLock;
import '../helpers/screens.dart';
import '../platform/link_source_test.dart' show FakeLinks;
import '../web_device/presentation/mobile_web_support.dart';

/// Este móvil es de Nora y antes fue de Leo.
class _Moved extends FakeFamily {
  _Moved() : super(null, 'nora');

  @override
  Future<FamilyState> build() async => FamilyState(
    doc: (await super.build()).doc,
    identity: const FamilyIdentity(
      listId: 'lista',
      node: 'prueba',
      deviceName: 'Pixel de prueba',
      selfRecipientId: 'nora',
      formerSelf: {'leo'},
    ),
  );
}

class _Host extends PairingV2HostController {
  _Host(this.person);

  final String person;

  @override
  PairingV2HostState build() => PairingV2HostState(
    PairingV2HostPhase.failed,
    protectFailed: true,
    guestPersonName: person,
  );

  @override
  Future<void> choose() async {}

  @override
  void dismiss() {}
}

class _Guest extends PairingV2GuestController {
  final begun = <String>[];

  @override
  PairingV2GuestState build() =>
      const PairingV2GuestState(PairingV2GuestPhase.idle);

  @override
  Future<void> begin(String inviteId, {String deviceName = ''}) async {
    begun.add(inviteId);
    state = const PairingV2GuestState(
      PairingV2GuestPhase.compare,
      code: '123456',
    );
  }

  void set(PairingV2GuestState next) => state = next;

  @override
  void reset() {}
}

void main() {
  for (final size in [phone375, const Size(780, 360)]) {
    for (final (person, former) in [('Leo', true), ('Aritz', false)]) {
      testWidgets('invitar para $person desde un móvil que antes fue de Leo '
          '(${size.width})', (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await pumpMobileWeb(
          tester,
          const Scaffold(
            body: SingleChildScrollView(child: PairingV2HostView()),
          ),
          size: size,
          overrides: [
            familyControllerProvider.overrideWith(_Moved.new),
            pairingV2HostProvider.overrideWith(() => _Host(person)),
          ],
        );
        await settleMobile(tester);
        expect(
          find.textContaining(
            'Este móvil ya se usó como Leo. Para invitar a Leo, usa otro '
            'móvil de la familia.',
          ),
          former ? findsOneWidget : findsNothing,
        );
        expect(
          find.textContaining('No se han podido poner en secreto'),
          former ? findsNothing : findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      });
    }
  }

  const first = 'AAAAAAAAAAAAAAAAAAAAAA';
  const second = 'BBBBBBBBBBBBBBBBBBBBBB';
  final links = FakeLinks('https://gifthuddle.app/i#$first');
  final guest = _Guest();
  final lock = TestLock();
  screenTest(
    'con la invitación caducada, un enlace nuevo entra en la misma pantalla; a '
    'media entrada no se toca',
    (tester, phone) async {
      addTearDown(links.controller.close);
      await tester.runAsync(
        () => familyOf(phone).createFamily(deviceName: 'M'),
      );
      await pumpRegalos(tester, phone);
      expect(find.byType(JoinInviteScreen), findsOneWidget);
      await tapText(tester, 'Pedir entrada');
      expect(guest.begun, [first]);

      // A media entrada (comparando el número), otro enlace no cambia nada.
      links.controller.add('https://gifthuddle.app/i#$second');
      await settle(tester);
      expect(find.byType(JoinInviteScreen), findsOneWidget);
      expect(find.text('Pedir entrada'), findsNothing);

      guest.set(const PairingV2GuestState(PairingV2GuestPhase.gone));
      await settle(tester);
      links.controller.add('https://gifthuddle.app/i#$second');
      await settle(tester);
      expect(find.byType(JoinInviteScreen), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField).first).controller!.text,
        second,
      );
      await tapText(tester, 'Pedir entrada');
      expect(guest.begun, [first, second]);
      expect(tester.takeException(), isNull);
    },
    size: const Size(390, 900),
    syncHost: null,
    overrides: [
      lockControllerProvider.overrideWith(() => lock),
      linkSourceProvider.overrideWithValue(links),
      pairingV2AvailableProvider.overrideWithValue(true),
      pairingV2GuestProvider.overrideWith(() => guest),
    ],
  );
}
