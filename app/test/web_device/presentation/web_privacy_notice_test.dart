// El aviso de privacidad de RG 4 en la web (ADR 0011): un diálogo modal y
// accesible con «Más información» y «Aceptar y continuar», con el mismo texto
// y en el mismo momento para toda persona, que no se cierra sin aceptar y que
// se retira con la sesión.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/app_info.dart';
import 'package:regalos/core/platform/external_link.dart';
import 'package:regalos/core/widgets/confirm_dialog.dart';
import 'package:regalos/features/web_device/application/web_app_provider.dart';
import 'package:regalos/features/web_device/application/web_device_providers.dart';
import 'package:regalos/features/web_device/application/web_secrets.dart'
    show WebSecretsState;
import 'package:regalos/features/web_device/application/web_sync_engine.dart'
    show WebSyncStatus;
import 'package:regalos/features/web_device/presentation/web_privacy_notice.dart';

import '../../helpers/fonts.dart';
import 'gate_test_support.dart';

WebDeviceState _state({
  bool required = true,
  WebViewIdentity identity = WebViewIdentity.none,
  WebSecretsState secrets = WebSecretsState.off,
  bool unconfirmed = false,
}) => WebDeviceState(
  status: WebSyncStatus.confirmed,
  hasRoots: true,
  setAsideChanges: 0,
  persistenceDenied: false,
  commonV4: true,
  secrets: secrets,
  identity: identity,
  privacyNoticeRequired: required,
  ownChangesUnconfirmed: unconfirmed,
);

class _Holder extends Notifier<WebDeviceState> {
  @override
  WebDeviceState build() => _state();

  void set(WebDeviceState next) => state = next;
}

final _holder = NotifierProvider<_Holder, WebDeviceState>(_Holder.new);

class _Opener implements ExternalLinkOpener {
  final List<String> opened = [];
  bool works = true;

  @override
  Future<bool> open(String url) async {
    opened.add(url);
    return works;
  }

  @override
  Future<bool> openUserLink(String url) async => false;
}

late _Opener _opener;
late List<String> _accepted;
Object? _acceptError;

/// Lo que tarda el estado de la web en reflejar la aceptación ya guardada.
Duration? _stateLag;
ProviderContainer? _container;

List<Override> _overrides() => [
  webAppProvider.overrideWithValue(true),
  webDeviceStateProvider.overrideWith((ref) => ref.watch(_holder)),
  externalLinkOpenerProvider.overrideWithValue(_opener),
  webPrivacyNoticeAcceptProvider.overrideWithValue(() async {
    _accepted.add('accept');
    if (_acceptError case final error?) throw error;
    // Lo que hace el motor al persistir la aceptación: el aviso deja de hacer
    // falta y el estado de la web lo refleja.
    void refresh() =>
        _container!.read(_holder.notifier).set(_state(required: false));
    if (_stateLag case final lag?) {
      Timer(lag, refresh);
    } else {
      refresh();
    }
  }),
];

Future<void> _pump(
  WidgetTester tester, {
  Size size = desktopSize,
  double textScale = 1,
  bool reduce = false,
  Locale locale = const Locale('es'),
}) async {
  await pumpWeb(
    tester,
    ProviderScope(
      overrides: _overrides(),
      child: Consumer(
        builder: (context, ref, _) {
          _container = ProviderScope.containerOf(context);
          return MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: const Scaffold(body: WebPrivacyNoticeHost()),
          );
        },
      ),
    ),
    size: size,
    reduce: reduce,
    locale: locale,
  );
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}

Finder get _dialog => find.byType(WebPrivacyNoticeDialog);

void main() {
  setUpAll(loadInter);
  setUp(() {
    _opener = _Opener();
    _accepted = [];
    _acceptError = null;
    _stateLag = null;
    _container = null;
  });

  testWidgets('sin aviso pendiente no se enseña nada', (tester) async {
    await _pump(tester);
    _container!.read(_holder.notifier).set(_state(required: false));
    await _settle(tester);
    expect(_dialog, findsNothing);
  });

  testWidgets('con el aviso pendiente sale un diálogo con el texto del ARB', (
    tester,
  ) async {
    await _pump(tester);
    final l10n = l10nOf(tester);
    expect(_dialog, findsOneWidget);
    expect(find.text(l10n.surprisesV4NoticeTitle), findsOneWidget);
    expect(find.text(l10n.surprisesV4NoticeBody), findsOneWidget);
    expect(find.text(l10n.surprisesV4NoticeLearnMore), findsOneWidget);
    expect(find.text(l10n.surprisesV4NoticeAccept), findsOneWidget);
    // Sin emojis ni nombres: es un texto fijo.
    expect(l10n.surprisesV4NoticeBody, isNot(contains('Nora')));
  });

  testWidgets('es el mismo texto y el mismo momento para toda persona', (
    tester,
  ) async {
    final texts = <List<String>>[];
    for (final identity in [
      WebViewIdentity.none,
      const WebViewIdentity(approved: true, canWrite: true, personId: 'nora'),
      const WebViewIdentity(
        approved: true,
        canWrite: true,
        personId: 'aritz',
        ownPeople: 'aritz,nora',
      ),
    ]) {
      await _pump(tester);
      _container!
          .read(_holder.notifier)
          .set(_state(required: false, identity: identity));
      await _settle(tester);
      expect(_dialog, findsNothing, reason: 'aún no hace falta');
      _container!
          .read(_holder.notifier)
          .set(_state(identity: identity, secrets: WebSecretsState.open));
      await _settle(tester);
      expect(_dialog, findsOneWidget, reason: 'sale en cuanto hace falta');
      texts.add([
        for (final t in tester.widgetList<Text>(
          find.descendant(of: _dialog, matching: find.byType(Text)),
        ))
          t.data ?? '',
      ]);
      await unmount(tester);
    }
    expect(texts[1], texts[0]);
    expect(texts[2], texts[0]);
    expect(texts[0], hasLength(4));
  });

  testWidgets('no se cierra con Esc, atrás ni tocando fuera', (tester) async {
    await _pump(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    expect(_dialog, findsOneWidget);
    await tester.tapAt(const Offset(8, 8));
    await _settle(tester);
    expect(_dialog, findsOneWidget);
    // El botón «atrás» del navegador.
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    await navigator.maybePop();
    await _settle(tester);
    expect(_dialog, findsOneWidget);
    expect(_accepted, isEmpty);
  });

  testWidgets('«Más información» abre la política en el idioma de la app', (
    tester,
  ) async {
    await _pump(tester, locale: const Locale('en'));
    await tester.tap(find.text(l10nOf(tester).surprisesV4NoticeLearnMore));
    await _settle(tester);
    expect(_opener.opened, [privacyPolicyUrl('en').toString()]);
    // Sigue el aviso: leer no es aceptar.
    expect(_dialog, findsOneWidget);
    expect(_accepted, isEmpty);
  });

  testWidgets('sin navegador copia el enlace y lo dice', (tester) async {
    _opener = _Opener()..works = false;
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await _pump(tester);
    await tester.tap(find.text(l10nOf(tester).surprisesV4NoticeLearnMore));
    await _settle(tester);
    expect(copied, [privacyPolicyUrl('es').toString()]);
    expect(find.text(l10nOf(tester).aboutPrivacyPolicyCopied), findsOneWidget);
  });

  testWidgets('aceptar guarda la aceptación una vez y cierra el aviso', (
    tester,
  ) async {
    await _pump(tester);
    await tester.tap(find.text(l10nOf(tester).surprisesV4NoticeAccept));
    await _settle(tester);
    expect(_accepted, ['accept']);
    expect(_dialog, findsNothing);
    // No vuelve a salir.
    await tester.pump(const Duration(seconds: 2));
    expect(_dialog, findsNothing);
  });

  // En la web real el estado se recarga aparte, después de guardar.
  for (final lag in const [1, 50, 150, 400]) {
    testWidgets(
      'aceptado, no vuelve a salir si el estado llega $lag ms tarde',
      (tester) async {
        _stateLag = Duration(milliseconds: lag);
        await _pump(tester);
        await tester.tap(find.text(l10nOf(tester).surprisesV4NoticeAccept));
        await tester.pump();
        final first = tester.state(_dialog);
        for (var i = 0; i < 60; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          for (final e in _dialog.evaluate()) {
            expect((e as StatefulElement).state, same(first));
          }
        }
        expect(_dialog, findsNothing);
        expect(_accepted, ['accept']);
      },
    );
  }

  testWidgets('si guardar falla, el aviso sigue y se puede intentar otra vez', (
    tester,
  ) async {
    _acceptError = StateError('vault');
    await _pump(tester);
    await tester.tap(find.text(l10nOf(tester).surprisesV4NoticeAccept));
    await _settle(tester);
    expect(_dialog, findsOneWidget);
    _acceptError = null;
    await tester.tap(find.text(l10nOf(tester).surprisesV4NoticeAccept));
    await _settle(tester);
    expect(_accepted, hasLength(2));
    expect(_dialog, findsNothing);
  });

  testWidgets('se retira con la sesión: al desmontarse no queda encima', (
    tester,
  ) async {
    await _pump(tester);
    expect(_dialog, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(_dialog, findsNothing);
  });

  testWidgets('es accesible: título de cabecera, ruta con nombre y botones', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await _pump(tester);
    final l10n = l10nOf(tester);
    expect(
      tester.getSemantics(find.text(l10n.surprisesV4NoticeTitle)),
      matchesSemantics(
        label: l10n.surprisesV4NoticeTitle,
        isHeader: true,
        textDirection: TextDirection.ltr,
      ),
    );
    for (final label in [
      l10n.surprisesV4NoticeLearnMore,
      l10n.surprisesV4NoticeAccept,
    ]) {
      final size = tester.getSize(
        find.ancestor(
          of: find.text(label),
          matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
        ),
      );
      expect(size.height, greaterThanOrEqualTo(44));
      expect(size.width, greaterThanOrEqualTo(44));
    }
    // El foco empieza dentro del diálogo y el tabulador no sale de él.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    final focus = FocusManager.instance.primaryFocus!;
    expect(
      focus.context!.findAncestorWidgetOfExactType<WebPrivacyNoticeDialog>(),
      isNotNull,
    );
    handle.dispose();
  });

  for (final (name, size, scale) in [
    ('móvil', phoneSize, 1.0),
    ('móvil con letra grande', phoneSize, 2.0),
    ('escritorio ancho', const Size(3440, 1300), 1.0),
  ]) {
    testWidgets('cabe sin desbordar: $name', (tester) async {
      await _pump(tester, size: size, textScale: scale);
      expect(_dialog, findsOneWidget);
      expect(tester.takeException(), isNull);
      final box = tester.getRect(find.byType(RegalosDialogSurface));
      expect(box.left, greaterThanOrEqualTo(0));
      expect(box.right, lessThanOrEqualTo(size.width));
      expect(box.bottom, lessThanOrEqualTo(size.height));
    });
  }

  testWidgets('con «Reducir movimiento» entra y sale solo con un fundido', (
    tester,
  ) async {
    await _pump(tester, reduce: true);
    expect(_dialog, findsOneWidget);
    await tester.tap(find.text(l10nOf(tester).surprisesV4NoticeAccept));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(_dialog, findsNothing);
  });
}
