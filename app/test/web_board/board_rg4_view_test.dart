// La web de escritorio en RG 4 (ADR 0011): el tablero sale de la vista de la
// persona (`PersonView`) y no de otra cosa.
//
// - El panel del editor, la marca del teclado y el filtro se cierran cuando
//   cambia el aval, el bloqueo o la revocación de la web, y se quedan cuando
//   solo se actualizan los datos.
// - La vista de Nora es la misma antes y después de que Aritz añada una
//   sorpresa para ella y compre un regalo suyo: mismo contenido, mismo foco y
//   misma marca del teclado.
// - El aviso previo sale sobre el tablero con su texto fijo y los avisos del
//   buzón protegido callan.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/app.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/person_view.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/gifts/presentation/gift_editor_screen.dart';
import 'package:regalos/features/family/data/family_store.dart'
    show familyStoreProvider;
import 'package:regalos/features/web_board/application/board_lanes.dart'
    show boardCountProvider;
import 'package:regalos/features/web_board/application/board_metrics.dart';
import 'package:regalos/features/web_board/application/gift_editor_panel.dart';
import 'package:regalos/features/web_device/application/web_app_provider.dart';
import 'package:regalos/features/web_device/application/web_device_providers.dart';
import 'package:regalos/features/web_device/application/web_secrets.dart'
    show WebSecretsState;
import 'package:regalos/features/web_device/application/web_sync_engine.dart'
    show WebSyncStatus;
import 'package:regalos/features/web_device/presentation/web_privacy_notice.dart';

import '../helpers/fonts.dart';
import '../helpers/memory_stores.dart';
import '../helpers/screens.dart';
import '../web_device/presentation/gate_test_support.dart';

const _approved = WebViewIdentity(
  approved: true,
  canWrite: true,
  personId: 'aritz',
  ownPeople: 'aritz',
);

WebDeviceState _state({
  WebViewIdentity identity = _approved,
  bool commonV4 = true,
  bool required = false,
  bool unconfirmed = false,
  int setAside = 0,
  WebSecretsState secrets = WebSecretsState.open,
  List<String> heldNames = const [],
  int heldPlans = 0,
}) => WebDeviceState(
  status: identity.connected
      ? WebSyncStatus.confirmed
      : WebSyncStatus.disconnected,
  hasRoots: true,
  setAsideChanges: setAside,
  persistenceDenied: false,
  commonV4: commonV4,
  identity: identity,
  privacyNoticeRequired: required,
  ownChangesUnconfirmed: unconfirmed,
  secrets: secrets,
  heldInboxNames: heldNames,
  heldPlanChanges: heldPlans,
);

class _Holder extends Notifier<WebDeviceState> {
  @override
  WebDeviceState build() => _state();

  void set(WebDeviceState next) => state = next;
}

final _holder = NotifierProvider<_Holder, WebDeviceState>(_Holder.new);

List<Override> _web() => [
  webAppProvider.overrideWithValue(true),
  webGateActionsProvider.overrideWithValue(FakeGateActions()),
  webDeviceStateProvider.overrideWith((ref) => ref.watch(_holder)),
  webPrivacyNoticeAcceptProvider.overrideWith((ref) {
    return () async {
      ref.read(_holder.notifier).set(_state());
    };
  }),
];

Future<void> _mount(WidgetTester tester, FakePhone phone) async {
  await seedSample(tester, phone);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: phone.container,
      child: const RegalosApp(webSession: true),
    ),
  );
  await settle(tester);
}

void _set(FakePhone phone, WebDeviceState next) =>
    phone.container.read(_holder.notifier).set(next);

Future<void> _openEditor(WidgetTester tester, FakePhone phone) async {
  await tester.tap(find.byKey(const ValueKey<String>('board-add-gift')));
  await settle(tester);
  expect(find.byType(GiftEditorScreen), findsOneWidget);
  expect(phone.container.read(giftEditorPanelProvider).isOpen, isTrue);
}

List<String> _texts(WidgetTester tester) => [
  for (final text in tester.widgetList<Text>(find.byType(Text)))
    text.data ?? text.textSpan?.toPlainText() ?? '',
];

void main() {
  setUpAll(loadInter);

  group('cierre por cambio de identidad', () {
    for (final (name, next) in [
      (
        'la revocación',
        _state(identity: const WebViewIdentity(connected: false)),
      ),
      (
        'la pérdida del aval',
        _state(
          identity: const WebViewIdentity(
            canWrite: false,
            personId: 'aritz',
            ownPeople: 'aritz',
          ),
        ),
      ),
      (
        'un cambio de persona',
        _state(
          identity: const WebViewIdentity(
            approved: true,
            canWrite: true,
            personId: 'leo',
            ownPeople: 'aritz,leo',
          ),
        ),
      ),
    ]) {
      screenTest(
        '$name cierra el editor, la marca del teclado y el filtro',
        (tester, phone) async {
          await _mount(tester, phone);
          await _openEditor(tester, phone);
          final panel = phone.container.read(giftEditorPanelProvider);
          // Una marca del teclado de verdad (la de un regalo que se ve).
          final marked = phone.container.read(boardGiftCursorProvider).step(1);
          expect(marked, isNotNull);
          phone.container
              .read(boardPersonFilterProvider.notifier)
              .choose('nora');

          _set(phone, next);
          await settle(tester);

          expect(panel.isOpen, isFalse);
          expect(find.byType(GiftEditorScreen), findsNothing);
          expect(phone.container.read(boardGiftCursorProvider).current, isNull);
          expect(phone.container.read(boardPersonFilterProvider), isNull);
          expect(tester.takeException(), isNull);
        },
        size: const Size(1280, 800),
        overrides: _web(),
      );
    }

    screenTest(
      'una actualización de datos deja el editor, lo escrito y la marca',
      (tester, phone) async {
        await _mount(tester, phone);
        await _openEditor(tester, phone);
        final field = find
            .descendant(
              of: find.byType(GiftEditorScreen),
              matching: find.byType(TextField),
            )
            .first;
        await tester.enterText(field, 'Patines');
        final marked = phone.container.read(boardGiftCursorProvider).step(1);
        expect(marked, isNotNull);

        // Cambia lo que cuenta la web (apartados, cambios sin confirmar, otra
        // sorpresa de otra persona…) y se recarga la familia: ninguna cierra.
        _set(phone, _state(unconfirmed: true, setAside: 1));
        await tester.pump(const Duration(seconds: 1));
        await tester.runAsync(
          () => phone.container
              .read(familyControllerProvider.notifier)
              .reloadStoredCandidate(),
        );
        await settle(tester);
        _set(phone, _state());
        await settle(tester);

        expect(phone.container.read(giftEditorPanelProvider).isOpen, isTrue);
        expect(find.byType(GiftEditorScreen), findsOneWidget);
        expect(tester.widget<TextField>(field).controller!.text, 'Patines');
        expect(phone.container.read(boardGiftCursorProvider).current, marked);
        expect(tester.takeException(), isNull);
      },
      size: const Size(1280, 800),
      overrides: _web(),
    );

    screenTest(
      'el primer resumen real de la vista no cierra lo que se acaba de abrir',
      (tester, phone) async {
        // La web arranca sin vista (todo por defecto) y el editor ya está
        // abierto cuando llega la identidad: no es un cambio.
        await _mount(tester, phone);
        _set(phone, _state(identity: WebViewIdentity.none));
        await settle(tester);
        await _openEditor(tester, phone);
        _set(phone, _state());
        await settle(tester);
        expect(phone.container.read(giftEditorPanelProvider).isOpen, isTrue);
      },
      size: const Size(1280, 800),
      overrides: _web(),
    );
  });

  group('aviso previo', () {
    for (final size in const [
      Size(1280, 800),
      Size(3440, 1300),
      Size(390, 844),
    ]) {
      screenTest(
        'sale sobre la web de ${size.width.toInt()} de ancho, con su texto, y '
        'aceptarlo lo quita',
        (tester, phone) async {
          await _mount(tester, phone);
          _set(phone, _state(required: true));
          await settle(tester);
          final l10n = l10nOf(tester);
          expect(find.byType(WebPrivacyNoticeDialog), findsOneWidget);
          expect(find.text(l10n.surprisesV4NoticeTitle), findsOneWidget);
          expect(find.text(l10n.surprisesV4NoticeBody), findsOneWidget);
          // No se puede seguir por debajo sin aceptar.
          await tester.tapAt(const Offset(4, 4));
          await settle(tester);
          expect(find.byType(WebPrivacyNoticeDialog), findsOneWidget);

          await tester.tap(find.text(l10n.surprisesV4NoticeAccept));
          await settle(tester);
          expect(find.byType(WebPrivacyNoticeDialog), findsNothing);
          expect(tester.takeException(), isNull);
        },
        size: size,
        overrides: _web(),
      );
    }

    screenTest(
      'sale igual con una identidad distinta y con cambios propios sin confirmar',
      (tester, phone) async {
        await _mount(tester, phone);
        final texts = <List<String>>[];
        for (final next in [
          _state(required: true),
          _state(
            required: true,
            identity: const WebViewIdentity(
              approved: true,
              canWrite: true,
              personId: 'nora',
              ownPeople: 'nora',
            ),
            unconfirmed: true,
          ),
        ]) {
          _set(phone, _state());
          await settle(tester);
          _set(phone, next);
          await settle(tester);
          texts.add([
            for (final t in tester.widgetList<Text>(
              find.descendant(
                of: find.byType(WebPrivacyNoticeDialog),
                matching: find.byType(Text),
              ),
            ))
              t.data ?? '',
          ]);
          _set(phone, _state());
          await settle(tester);
        }
        expect(texts[0], isNotEmpty);
        expect(texts[1], texts[0]);
      },
      size: const Size(1280, 800),
      overrides: _web(),
    );
  });

  group('avisos de RG 4', () {
    screenTest(
      'el estado neutro de cambios sin confirmar solo sale para quien los '
      'tiene, pasado un rato',
      (tester, phone) async {
        await _mount(tester, phone);
        final text = l10nOf(tester).surprisesV4ChangesUnconfirmed;
        expect(find.text(text), findsNothing);

        // Un guardado normal no lo hace parpadear.
        _set(phone, _state(unconfirmed: true));
        await tester.pump(const Duration(seconds: 2));
        expect(find.text(text), findsNothing);
        _set(phone, _state());
        await tester.pump(const Duration(seconds: 3));
        await settle(tester);
        expect(find.text(text), findsNothing);

        // Sin confirmar durante mucho rato: sale, y callado de qué o cuántos.
        _set(phone, _state(unconfirmed: true));
        await tester.pump(const Duration(seconds: 5));
        await tester.pump(const Duration(milliseconds: 600));
        expect(find.text(text), findsOneWidget);
        _set(phone, _state());
        await settle(tester);
        expect(find.text(text), findsNothing);
      },
      size: const Size(1280, 800),
      overrides: _web(),
    );

    screenTest(
      'en RG 4 callan el buzón protegido, los planes retenidos y las claves '
      'pendientes; en el formato anterior siguen',
      (tester, phone) async {
        await _mount(tester, phone);
        final l10n = l10nOf(tester);
        final held = l10n.webSecretsHeld('Nora');
        final plans = l10n.webPlansHeld(2);

        _set(
          phone,
          _state(
            heldNames: const ['Nora'],
            heldPlans: 2,
            secrets: WebSecretsState.waitingKeys,
          ),
        );
        await settle(tester);
        expect(find.text(held), findsNothing);
        expect(find.text(plans), findsNothing);
        expect(find.text(l10n.webSecretsWaitingPhone), findsNothing);

        _set(
          phone,
          _state(
            commonV4: false,
            heldNames: const ['Nora'],
            heldPlans: 2,
            secrets: WebSecretsState.waitingKeys,
          ),
        );
        await settle(tester);
        expect(find.text(held), findsOneWidget);
        expect(find.text(plans), findsOneWidget);
        expect(find.text(l10n.webSecretsWaitingPhone), findsOneWidget);
      },
      size: const Size(1280, 800),
      overrides: _web(),
    );
  });

  group('la vista de Nora', () {
    screenTest(
      'es idéntica antes y después de que Aritz añada una sorpresa para ella '
      'y compre un regalo suyo, con el mismo foco y la misma marca del teclado',
      (tester, phone) async {
        await seedSample(tester, phone);
        final store = phone.container.read(familyStoreProvider);
        late FamilyDoc full;
        late PersonView before;
        late PersonView after;
        late PersonViewIdentity nora;
        await tester.runAsync(() async {
          final stored = (await store.load())!;
          full = stored.doc;
          nora = PersonViewIdentity(
            state: PersonIdentityState.webApproved,
            listId: full.listId,
            personId: 'nora',
            localPersonId: 'nora',
          );
          before = PersonView.fromDoc(full, nora);
        });

        // Aritz, desde su móvil: una sorpresa para Nora y un regalo de Nora
        // comprado.
        final clock = HlcClock(node: 'aritz-phone', last: full.maxStamp);
        final changed = full
            .set(clock, Collections.surprises, 's-new', {
              'recipientId': 'nora',
              'title': 'Cometa',
              'year': 2026,
              'status': 'idea',
              'archived': false,
              'surprise': true,
            })
            .set(clock, Collections.gifts, 'g-bought', {
              'recipientId': 'nora',
              'title': 'Bicicleta',
              'year': 2026,
              'status': 'bought',
              'archived': false,
              'surprise': false,
            });
        after = PersonView.fromDoc(changed, nora);

        // La vista de Nora no cambia (ni su identidad resumida).
        expect(after.sameVisibleContents(before), isTrue);
        expect(
          WebViewIdentity.of(WebSyncStatus.confirmed, after),
          WebViewIdentity.of(WebSyncStatus.confirmed, before),
        );
        expect(
          after.doc.toJson().toString(),
          before.doc.toJson().toString(),
          reason: 'ni un registro, ni una lápida, ni un reloj de más',
        );
        // La vista de Aritz, en cambio, sí ve la sorpresa: el control de que
        // la prueba puede distinguir.
        final aritz = PersonViewIdentity(
          state: PersonIdentityState.webApproved,
          listId: full.listId,
          personId: 'aritz',
          localPersonId: 'aritz',
        );
        expect(
          PersonView.fromDoc(
            changed,
            aritz,
          ).sameVisibleContents(PersonView.fromDoc(full, aritz)),
          isFalse,
        );

        // La pantalla, con la vista de Nora, antes y después.
        await tester.runAsync(() => store.saveDoc(before.doc));
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: phone.container,
            child: const RegalosApp(webSession: true),
          ),
        );
        await tester.runAsync(
          () => phone.container
              .read(familyControllerProvider.notifier)
              .reloadStoredCandidate(),
        );
        await settle(tester);
        final cursor = phone.container.read(boardGiftCursorProvider);
        cursor.step(1);
        await tester.pump();
        final textsBefore = _texts(tester);
        final markBefore = cursor.current;
        final focusBefore = FocusManager.instance.primaryFocus?.debugLabel;
        final countBefore = phone.container.read(boardCountProvider);

        await tester.runAsync(() => store.saveDoc(after.doc));
        await tester.runAsync(
          () => phone.container
              .read(familyControllerProvider.notifier)
              .reloadStoredCandidate(),
        );
        await settle(tester);

        expect(_texts(tester), textsBefore);
        expect(cursor.current, markBefore);
        expect(FocusManager.instance.primaryFocus?.debugLabel, focusBefore);
        final countAfter = phone.container.read(boardCountProvider);
        expect(countAfter.total, countBefore.total);
        expect(countAfter.bought, countBefore.bought);
        expect(find.text('Cometa'), findsNothing);
        expect(find.text('Bicicleta'), findsNothing);
        expect(tester.takeException(), isNull);
      },
      size: const Size(1280, 800),
      overrides: _web(),
    );
  });
}
