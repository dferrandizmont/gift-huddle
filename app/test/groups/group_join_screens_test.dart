// Las pantallas de unirse a otro grupo (ADR 0012, fase E), estado a estado, con
// el motor sustituido: qué se lee, qué se puede tocar y que caben en móvil,
// apaisado y tableta, con la letra al máximo y en los tres idiomas.
//
// Las capturas se piden aparte:
//   flutter test test/groups/group_join_screens_test.dart \
//     --dart-define=CAPTURE_DIR=<carpeta>
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/root_navigator.dart';
import 'package:regalos/core/motion/haptics.dart';
import 'package:regalos/core/prefs/shared_preferences_provider.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/theme/theme.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/family_providers.dart';
import 'package:regalos/features/family/data/family_index_migration.dart'
    show FamilyIndexPublication;
import 'package:regalos/features/family/data/family_store.dart'
    show FamilyIdentity;
import 'package:regalos/core/widgets/unsaved_forms.dart';
import 'package:regalos/features/groups/application/group_join.dart';
import 'package:regalos/features/groups/application/groups_view_provider.dart';
import 'package:regalos/features/groups/application/phone_groups.dart';
import 'package:regalos/features/groups/presentation/group_add_sheet.dart';
import 'package:regalos/features/groups/presentation/group_join_view.dart';
import 'package:regalos/features/groups/presentation/group_notice_listener.dart';
import 'package:regalos/features/groups/presentation/group_plate.dart';
import 'package:regalos/features/groups/presentation/groups_view_data.dart';
import 'package:regalos/features/lock/application/lock_gate_state.dart';
import 'package:regalos/features/sharing/presentation/connect_sheet.dart';
import 'package:regalos/features/sharing/presentation/join_qr_screen.dart';
import 'package:regalos/features/sync/application/family_device_rows.dart';
import 'package:regalos/features/sync/application/family_devices.dart'
    show FamilyDeviceRow;
import 'package:regalos/features/sync/application/pairing_v2_controller.dart';
import 'package:regalos/features/sync/presentation/invite_screen.dart';
import 'package:regalos/features/sync/presentation/join_invite_screen.dart';
import 'package:regalos/features/web_device/presentation/connect_web_flow.dart';
import 'package:regalos/l10n/app_localizations.dart';
import 'package:regalos/l10n/app_localizations_es.dart';

import '../helpers/fake_haptics.dart';
import '../helpers/fonts.dart';
import '../helpers/pump_app.dart';
import '../web_device/presentation/mobile_web_support.dart';

const _captureDir = String.fromEnvironment('CAPTURE_DIR');
final AppLocalizations es = AppLocalizationsEs();

const _invite = 'https://gifthuddle.app/i#abcdefabcdefabcdefabcd';

/// Lo que se avisa al volver a conectar.
const _allHereIsLost = {
  'es':
      'Lo que hayas añadido o cambiado aquí y no esté en el otro móvil '
      'se perderá.',
  'ca':
      'El que hagis afegit o canviat aquí i no sigui a l\'altre mòbil es '
      'perdrà.',
  'en':
      'Anything you have added or changed here that is not on the other phone '
      'will be lost.',
};

/// Lo que se dice antes de dejar una copia en la que puede haber otros. No da
/// por hecho que aún se comparta: este móvil puede no saber que le han quitado.
const _leavesShared = {
  'es':
      'Esta invitación es de otra copia de este grupo. Si te conectas a '
      'ella, este móvil dejará la que tiene ahora: quien siga en esa no verá '
      'lo que cambies aquí.',
  'ca':
      'Aquesta invitació és d\'una altra còpia d\'aquest grup. '
      'Si t\'hi connectes, aquest mòbil deixarà la que té ara: qui continuï en '
      'aquella no veurà el que canviïs aquí.',
  'en':
      'This invitation is for another copy of this group. If you connect to '
      'it, this phone will leave the one it has now: anyone still in that one '
      'won\'t see what you change here.',
};

class _Join implements GroupJoinActions {
  final calls = <String>[];
  bool unnamed = false;
  GroupReturn? back;
  GroupWaiting? room;

  @override
  GroupWaiting? waiting({bool take = false}) {
    final kept = room;
    if (take) room = null;
    return kept;
  }

  @override
  void nameWaiting(String deviceName) => calls.add('device $deviceName');

  @override
  bool nameAgain(String id) {
    calls.add('name $id');
    return unnamed;
  }

  @override
  void returnTo(
    String id,
    String inviteId, {
    String deviceName = '',
    bool reconnect = false,
  }) => calls.add('return $id $inviteId $deviceName $reconnect');

  @override
  GroupReturn? returning(String id, {bool take = false}) {
    final kept = back;
    if (take) back = null;
    return kept;
  }

  @override
  Future<void> begin(
    String inviteId, {
    required String name,
    String deviceName = '',
    bool asked = true,
  }) async => calls.add('begin');

  @override
  void confirmCode() => calls.add('confirm');

  @override
  Future<void> cancel() async => calls.add('cancel');

  @override
  Future<GroupResult> open({required String name, String? currentName}) async =>
      GroupResult.done;

  @override
  void watch() {}

  @override
  void unwatch() {}

  @override
  void stop() {}

  @override
  Future<bool> stopForErase() async => false;

  @override
  void goOn() {}
}

/// Un móvil emparejado cuya lista sigue en la primera versión.
class _LeftBehind extends FakeFamily {
  @override
  Future<FamilyState> build() async => FamilyState(
    doc: (await super.build()).doc,
    identity: FamilyIdentity(
      listId: 'lista',
      node: 'prueba',
      deviceName: 'Pixel',
      paired: true,
    ),
  );
}

class _Actions implements GroupActions {
  final switched = <String>[];

  @override
  Future<GroupResult> switchTo(String id) async {
    switched.add(id);
    return GroupResult.done;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Quien entra, parado donde diga la escena.
class _Guest extends PairingV2GuestController {
  _Guest(this.next);

  final PairingV2GuestState next;

  @override
  Future<void> begin(String inviteId, {String deviceName = ''}) async =>
      state = next;

  @override
  void reset() {}
}

class _State extends GroupJoinNotifier {
  _State(this.first);

  final GroupJoinState first;

  @override
  GroupJoinState build() => first;
}

/// Si la app está bloqueada.
class _Locked extends Notifier<bool> {
  @override
  bool build() => true;

  void open() => state = false;
}

class _Phone extends PhoneGroupsNotifier {
  _Phone(this.first);

  final PhoneGroups first;

  @override
  PhoneGroups build() => first;
}

const _casa = GroupSummary(id: 'casa', name: 'Casa', otherDevices: 1);
const _primos = GroupSummary(id: 'primos', name: 'Los primos', otherDevices: 3);
const _primosAlone = GroupSummary(
  id: 'primos',
  name: 'Los primos',
  otherDevices: 0,
);
const _primosUncounted = GroupSummary(id: 'primos', name: 'Los primos');
const _primosStopped = GroupSummary(
  id: 'primos',
  name: 'Los primos',
  sync: GroupSyncState.syncStopped,
);

/// Con [several] ya hay dos grupos y «Casa» está abierto; si no, uno sin
/// nombre.
List<Override> _phone({
  bool several = true,
  bool outOfOpen = false,
  bool stopped = false,
  GroupSummary primos = _primos,
  List<FamilyDeviceRow>? devices,
  bool full = false,
  GroupJoinState state = const GroupJoinState(GroupJoinPhase.opening),
  _Join? join,
  FakeHost? host,
  GroupsViewData Function(Ref ref)? view,
  FamilyController Function()? family,
}) {
  final groups = stopped
      ? const [_casa, _primosStopped]
      : full
      ? const [
          _casa,
          _primos,
          GroupSummary(id: 'trabajo', name: 'Trabajo', otherDevices: 0),
          GroupSummary(id: 'amigos', name: 'Amigos', otherDevices: 0),
        ]
      : several
      ? [_casa, primos]
      : const [GroupSummary(id: 'casa', name: '')];
  return [
    groupJoinActionsProvider.overrideWithValue(join ?? _Join()),
    groupJoinProvider.overrideWith(() => _State(state)),
    groupsViewProvider.overrideWith(
      view ?? (ref) => GroupsViewData(groups: groups, openId: 'casa'),
    ),
    hasSeveralGroupsProvider.overrideWithValue(several),
    phoneGroupsProvider.overrideWith(
      () => _Phone(
        PhoneGroups(
          openId: 'casa',
          groups: [for (final g in groups) PhoneGroup(id: g.id, name: g.name)],
        ),
      ),
    ),
    outOfOpenGroupProvider.overrideWithValue(outOfOpen),
    familyControllerProvider.overrideWith(
      family ?? () => FakeFamily(null, 'nora'),
    ),
    recipientsProvider.overrideWithValue(const [
      Recipient(id: 'aritz', name: 'Aritz', colorIndex: 0, archived: false),
      Recipient(id: 'nora', name: 'Nora', colorIndex: 2, archived: false),
      Recipient(id: 'leo', name: 'Leo', colorIndex: 4, archived: false),
    ]),
    familyDeviceRowsProvider.overrideWith((ref) async => devices),
    pairingV2AvailableProvider.overrideWithValue(true),
    if (host != null) pairingV2HostProvider.overrideWith(() => host),
    hapticsProvider.overrideWithValue(FakeHaptics()),
    scannerBuilderProvider.overrideWithValue(
      (context, onCode) => const ColoredBox(color: Color(0xFF222226)),
    ),
  ];
}

GroupJoinState _at(
  GroupJoinPhase phase, {
  String? code,
  String name = '',
  String? groupId,
  bool notReady = false,
  bool other = false,
  bool leftover = false,
  bool version = false,
  FamilyIndexPublication? blocked,
  InvitedCopy copy = InvitedCopy.same,
}) => GroupJoinState(
  phase,
  code: code,
  name: name,
  groupId: groupId,
  notReady: notReady,
  otherInvitation: other,
  leftoverDevice: leftover,
  versionMismatch: version,
  blocked: blocked,
  copy: copy,
);

typedef _Scene = ({
  Widget Function() home,
  GroupJoinState state,
  bool several,
  bool outOfOpen,
  GroupSummary primos,
  List<FamilyDeviceRow>? devices,
  bool full,
  PairingV2GuestState? guest,
  PairingV2HostState? host,
  Future<void> Function(WidgetTester tester)? after,
});

_Scene _scene({
  Widget Function()? home,
  GroupJoinState state = const GroupJoinState(GroupJoinPhase.opening),
  bool several = true,
  bool outOfOpen = false,
  GroupSummary primos = _primos,
  List<FamilyDeviceRow>? devices,
  bool full = false,
  PairingV2GuestState? guest,
  PairingV2HostState? host,
  Future<void> Function(WidgetTester tester)? after,
}) => (
  home:
      home ??
      () => const JoinInviteScreen(initialInvite: _invite, deviceName: 'Pixel'),
  state: state,
  several: several,
  outOfOpen: outOfOpen,
  primos: primos,
  devices: devices,
  full: full,
  guest: guest,
  host: host,
  after: after,
);

Future<void> _frames(WidgetTester tester, [int count = 12]) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Abre la hoja o el diálogo desde una pantalla vacía.
Widget _opener(void Function(BuildContext context) open) => Builder(
  builder: (context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => open(context));
    return const Scaffold(body: SizedBox.expand());
  },
);

/// La confirmación de «Volver a conectar» el grupo abierto.
_Scene _confirming({bool otherCopy = true, bool alone = false}) => _scene(
  home: () => const JoinInviteScreen(
    initialInvite: _invite,
    deviceName: 'Pixel',
    reconnect: true,
  ),
  devices: [
    const FamilyDeviceRow(deviceId: 'a', isSelf: true),
    if (!alone) const FamilyDeviceRow(deviceId: 'b', isSelf: false),
  ],
  guest: PairingV2GuestState(
    PairingV2GuestPhase.confirmReplace,
    otherCopy: otherCopy,
  ),
);

final Map<String, _Scene> _scenes = {
  'anadir': _scene(
    home: () => _opener(
      (context) => showGroupAddSheet(
        context,
        GroupsViewData(groups: const [_casa], openId: 'casa'),
        onWay: (_) {},
      ),
    ),
    several: false,
  ),
  'unirme': _scene(home: () => _opener(showGroupJoinSheet)),
  'invitada-un-grupo': _scene(
    home: () => const JoinInviteScreen(initialInvite: _invite),
    state: _at(GroupJoinPhase.idle),
    several: false,
  ),
  'invitada': _scene(
    home: () => const JoinInviteScreen(initialInvite: _invite),
    state: _at(GroupJoinPhase.idle),
  ),
  'pegar': _scene(
    home: () => const JoinInviteScreen(),
    state: _at(GroupJoinPhase.idle),
  ),
  'qr': _scene(home: () => const JoinQrScreen()),
  'leyendo': _scene(state: _at(GroupJoinPhase.opening)),
  'falta-codigo': _scene(state: _at(GroupJoinPhase.waitingCode)),
  'comparar': _scene(state: _at(GroupJoinPhase.compare, code: '482915')),
  'comparar-sin-red': _scene(
    state: _at(GroupJoinPhase.compare, code: '482915', notReady: true),
  ),
  'otra-invitacion': _scene(
    state: _at(GroupJoinPhase.compare, code: '482915', other: true),
  ),
  'esperando': _scene(
    state: _at(GroupJoinPhase.waitingApproval, code: '482915'),
  ),
  'guardando': _scene(state: _at(GroupJoinPhase.installing)),
  'ya-dentro': _scene(
    state: _at(GroupJoinPhase.done, groupId: 'nuevo', name: 'Grupo nuevo'),
    several: false,
  ),
  'conocido': _scene(
    state: _at(GroupJoinPhase.known, groupId: 'primos', name: 'Los primos'),
  ),
  'conocido-otra-copia': _scene(
    state: _at(
      GroupJoinPhase.known,
      groupId: 'primos',
      name: 'Los primos',
      copy: InvitedCopy.other,
    ),
  ),
  'conocido-otra-copia-sola': _scene(
    primos: _primosAlone,
    state: _at(
      GroupJoinPhase.known,
      groupId: 'primos',
      name: 'Los primos',
      copy: InvitedCopy.other,
    ),
  ),
  'conocido-otra-copia-sin-contar': _scene(
    primos: _primosUncounted,
    state: _at(
      GroupJoinPhase.known,
      groupId: 'primos',
      name: 'Los primos',
      copy: InvitedCopy.other,
    ),
  ),
  'conocido-dudoso': _scene(
    state: _at(
      GroupJoinPhase.known,
      groupId: 'primos',
      name: 'Los primos',
      copy: InvitedCopy.unknown,
    ),
  ),
  'reconectar-confirmar': _confirming(),
  'conocido-fuera': _scene(
    state: _at(GroupJoinPhase.known, groupId: 'casa', name: 'Casa'),
    outOfOpen: true,
  ),
  'conocido-dejado': _scene(
    primos: _primosStopped,
    state: _at(GroupJoinPhase.known, groupId: 'primos', name: 'Los primos'),
  ),
  'lleno': _scene(state: _at(GroupJoinPhase.full)),
  'invitada-llena': _scene(
    home: () => const JoinInviteScreen(initialInvite: _invite),
    state: _at(GroupJoinPhase.full),
    full: true,
  ),
  'bloqueado': _scene(
    state: _at(
      GroupJoinPhase.blocked,
      blocked: FamilyIndexPublication.operation,
    ),
  ),
  'cancelada': _scene(state: _at(GroupJoinPhase.cancelled)),
  'caducada': _scene(state: _at(GroupJoinPhase.gone, leftover: true)),
  'actualizar': _scene(state: _at(GroupJoinPhase.failed, version: true)),
  'sin-conexion': _scene(state: _at(GroupJoinPhase.failed, notReady: true)),
  'no-completado': _scene(state: _at(GroupJoinPhase.failed)),
  'reconectar': _scene(
    home: () => const JoinInviteScreen(reconnect: true),
    state: _at(GroupJoinPhase.idle),
  ),
  'reconectar-qr': _scene(home: () => const JoinQrScreen(reconnect: true)),
  'conectar-otro': _scene(
    home: () => _opener(showConnectSheet),
    host: const PairingV2HostState(PairingV2HostPhase.idle),
  ),
  'enlace-antes': _scene(
    home: () => const InviteScreen(),
    host: const PairingV2HostState(PairingV2HostPhase.idle),
  ),
  'invitar-comparar': _scene(
    home: () => const InviteScreen(),
    host: const PairingV2HostState(PairingV2HostPhase.compare, code: '482915'),
  ),
  'invitar-hecho': _scene(
    home: () => const InviteScreen(),
    host: const PairingV2HostState(PairingV2HostPhase.done),
  ),
  'web-grupo': _scene(
    home: () => const ConnectWebScreen(),
    host: const PairingV2HostState(PairingV2HostPhase.idle),
  ),
};

/// Monta la escena desde cero.
Future<FakeHost?> _pump(
  WidgetTester tester,
  _Scene scene, {
  Size size = const Size(390, 844),
  Locale locale = const Locale('es'),
  Brightness brightness = Brightness.light,
  double textScale = 1,
  bool reduce = false,
  _Join? join,
}) async {
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final host = scene.host == null ? null : FakeHost();
  final prefs = await mockPrefs();
  await tester.pumpWidget(const SizedBox());
  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        ..._phone(
          several: scene.several,
          outOfOpen: scene.outOfOpen,
          primos: scene.primos,
          devices: scene.devices,
          full: scene.full,
          state: scene.state,
          join: join,
          host: host,
        ),
        if (scene.guest case final guest?)
          pairingV2GuestProvider.overrideWith(() => _Guest(guest)),
        sharedPreferencesProvider.overrideWithValue(prefs),
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: locale,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        theme: buildTheme(AccentId.lavender.palette, brightness),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            disableAnimations: reduce,
          ),
          child: child!,
        ),
        home: scene.home(),
      ),
    ),
  );
  await _frames(tester, 2);
  if (host != null && scene.host!.phase != PairingV2HostPhase.idle) {
    host.push(scene.host!);
  }
  await _frames(tester);
  await scene.after?.call(tester);
  return host;
}

Future<void> _shot(WidgetTester tester, String name) async {
  final view = tester.binding.renderViews.first;
  final layer = view.debugLayer! as OffsetLayer;
  await tester.runAsync(() async {
    final image = await layer.toImage(view.paintBounds, pixelRatio: 1.5);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    File('$_captureDir/$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(bytes!.buffer.asUint8List());
  });
}

void main() {
  setUpAll(() async {
    await loadInter();
  });

  testWidgets('antes de pedir nada se dice que se añade aparte y no sale el '
      'enlace', (tester) async {
    final join = _Join();
    await _pump(tester, _scenes['invitada']!, join: join);
    expect(find.text(es.groupJoinInvitedTitle), findsOneWidget);
    expect(find.text(es.groupJoinSheetHint), findsOneWidget);
    expect(find.text('Casa'), findsOneWidget);
    expect(find.text('Los primos'), findsOneWidget);
    expect(find.text(es.groupJoinNoChange), findsNWidgets(2));
    expect(find.text(es.groupJoinAdded), findsOneWidget);
    expect(find.text(es.joinInviteFieldLabel), findsNothing);
    expect(find.text(es.joinInviteAsk), findsOneWidget);
    expect(find.text(es.groupJoinNotNow), findsOneWidget);
    expect(join.calls, isEmpty);

    await _pump(tester, _scenes['invitada-un-grupo']!);
    expect(find.text(es.groupJoinInvitedBody), findsOneWidget);
    expect(find.text(es.groupsCurrentNameField), findsOneWidget);
  });

  testWidgets('a medias siempre hay un título, qué hacer, que lo de ahora no '
      'cambia y cómo dejarlo', (tester) async {
    for (final (name, title, todo, cancel) in [
      ('leyendo', es.groupJoinReading, null, es.actionCancel),
      (
        'falta-codigo',
        es.groupJoinWaitingTitle,
        es.groupJoinKeepOpen,
        es.actionCancel,
      ),
      (
        'comparar',
        es.pairingV2CompareTitle,
        es.pairingV2GuestCompareBody,
        es.pairingV2NoMatch,
      ),
      (
        'esperando',
        es.groupJoinApprovalTitle,
        es.pairingV2GuestWaitingApproval,
        es.actionCancel,
      ),
      (
        'guardando',
        es.groupJoinInstallingTitle,
        es.groupJoinInstallingBody,
        null,
      ),
    ]) {
      final join = _Join();
      await _pump(tester, _scenes[name]!, join: join);
      expect(find.text(title), findsOneWidget, reason: name);
      if (todo != null) expect(find.text(todo), findsOneWidget, reason: name);
      expect(
        find.text(es.groupJoinAddedBeside('Casa')),
        findsOneWidget,
        reason: name,
      );
      if (cancel == null) {
        expect(find.byType(TextButton), findsNothing, reason: name);
      } else {
        await tester.ensureVisible(find.text(cancel));
        await tester.tap(find.text(cancel));
        await _frames(tester, 2);
        expect(join.calls, contains('cancel'), reason: name);
      }
    }
  });

  testWidgets('las seis cifras son lo más grande y «Coinciden» las confirma', (
    tester,
  ) async {
    final join = _Join();
    await _pump(tester, _scenes['comparar']!, join: join);
    final digits = find.bySemanticsLabel(RegExp('4 8 2 9 1 5'));
    expect(digits, findsOneWidget);
    await tester.tap(find.text(es.pairingV2Match));
    expect(join.calls, contains('confirm'));
  });

  testWidgets('sin conexión y con otra invitación se dice encima del paso', (
    tester,
  ) async {
    await _pump(tester, _scenes['comparar-sin-red']!);
    expect(find.text(es.groupJoinRetrying), findsOneWidget);
    await _pump(tester, _scenes['otra-invitacion']!);
    expect(find.text(es.groupJoinOneAtATime), findsOneWidget);
  });

  testWidgets('ya dentro: se le pone nombre, también al que ya había, sin '
      'que el teclado tape la noticia', (tester) async {
    await _pump(tester, _scenes['ya-dentro']!);
    expect(find.text(es.groupsJoinedTitle), findsOneWidget);
    expect(find.text(es.groupsJoinedHint), findsOneWidget);
    expect(find.text(es.groupsCurrentNameField), findsOneWidget);
    expect(find.text(es.groupsSaveAndOpen), findsOneWidget);
    expect(tester.testTextInput.isVisible, isFalse);
  });

  testWidgets('un grupo que ya se tiene se nombra y se abre, o se vuelve a '
      'conectar', (tester) async {
    await _pump(tester, _scenes['conocido']!);
    expect(find.text(es.groupJoinKnown), findsOneWidget);
    expect(find.text(es.groupsOpenNamed('Los primos')), findsOneWidget);
    expect(find.text(es.groupReconnectTitle), findsNothing);
    await _pump(tester, _scenes['conocido-otra-copia-sola']!);
    expect(find.text(es.groupReconnectTitle), findsOneWidget);
    expect(find.text(es.groupsOpenNamed('Los primos')), findsNothing);
    expect(find.textContaining(es.groupJoinKnownOut), findsOneWidget);
    expect(find.textContaining(_leavesShared['es']!), findsNothing);
    // Si no se puede saber, las dos salidas, y abrirlo primero.
    await _pump(tester, _scenes['conocido-dudoso']!);
    expect(
      tester.getTopLeft(find.text(es.groupsOpenNamed('Los primos'))).dy,
      lessThan(tester.getTopLeft(find.text(es.groupReconnectTitle)).dy),
    );
    expect(find.textContaining(es.groupJoinKnownOut), findsNothing);
    // Si ya sabe que está fuera, abierto o no: qué pasa con lo que tiene, y no
    // que comparta con nadie.
    for (final scene in const ['conocido-fuera', 'conocido-dejado']) {
      for (final language in const ['es', 'ca', 'en']) {
        await _pump(tester, _scenes[scene]!, locale: Locale(language));
        final l10n = lookupAppLocalizations(Locale(language));
        final reason = '$scene $language';
        expect(
          find.text(l10n.groupJoinKnownDisconnected),
          findsOneWidget,
          reason: reason,
        );
        expect(find.text(l10n.groupReconnectTitle), findsOneWidget);
        expect(find.textContaining(l10n.groupJoinKnownOut), findsNothing);
        expect(find.textContaining(_leavesShared[language]!), findsNothing);
      }
    }
  });

  /// [home] con el motor [join], y lo que haga falta cambiar de [_phone].
  Future<ProviderContainer> alone(
    WidgetTester tester,
    Widget home, {
    required _Join join,
    List<Override> phone = const [],
    List<Override> also = const [],
    LockGateContent Function(Ref ref)? gate,
    bool listener = false,
  }) async {
    final navigation = RootNavigation();
    final navigator = navigation.key;
    final prefs = await mockPrefs();
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [
          ...phone,
          sharedPreferencesProvider.overrideWithValue(prefs),
          lockGateContentProvider.overrideWith(
            gate ?? (ref) => LockGateContent.none,
          ),
          rootNavigationProvider.overrideWithValue(navigation),
          ...also,
        ],
        child: MaterialApp(
          navigatorKey: navigator,
          navigatorObservers: [navigation.observer],
          locale: const Locale('es'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: buildTheme(AccentId.lavender.palette, Brightness.light),
          builder: listener
              ? (context, child) =>
                    GroupNoticeListener(navigatorKey: navigator, child: child!)
              : null,
          home: home,
        ),
      ),
    );
    await _frames(tester);
    return ProviderScope.containerOf(navigator.currentContext!);
  }

  testWidgets(
    'un grupo que se quedó en la versión de antes se mezcla al volver: '
    'no se dice que se pierda nada',
    (tester) async {
      await alone(
        tester,
        const JoinInviteScreen(initialInvite: _invite, deviceName: 'Pixel'),
        join: _Join(),
        phone: _phone(
          outOfOpen: true,
          family: _LeftBehind.new,
          state: _at(GroupJoinPhase.known, groupId: 'casa', name: 'Casa'),
        ),
      );
      expect(find.textContaining(es.groupJoinKnownOut), findsOneWidget);
      expect(find.text(es.groupJoinKnownDisconnected), findsNothing);
    },
  );

  testWidgets('de otra copia de un grupo en el que hay más móviles se ofrece '
      'abrir primero, y se dice lo que se deja', (tester) async {
    for (final language in const ['es', 'ca', 'en']) {
      for (final scene in const [
        'conocido-otra-copia',
        'conocido-otra-copia-sin-contar',
      ]) {
        await _pump(tester, _scenes[scene]!, locale: Locale(language));
        final l10n = lookupAppLocalizations(Locale(language));
        final open = find.text(l10n.groupsOpenNamed('Los primos'));
        final again = find.text(l10n.groupReconnectTitle);
        final reason = '$scene $language';
        expect(
          tester.getTopLeft(open).dy,
          lessThan(tester.getTopLeft(again).dy),
          reason: reason,
        );
        expect(
          find.text('${l10n.groupJoinKnown} ${_leavesShared[language]}'),
          findsOneWidget,
          reason: reason,
        );
        expect(
          find.textContaining(l10n.groupJoinKnownOut),
          findsNothing,
          reason: reason,
        );
      }
    }
    // Si no se sabe de qué copia es, no se dice que sea de otra.
    await _pump(tester, _scenes['conocido-dudoso']!);
    expect(find.textContaining(_leavesShared['es']!), findsNothing);
  });

  testWidgets('del grupo abierto, con un solo grupo: solo «Volver a conectar» '
      'si está solo en su copia; un navegador no cuenta', (tester) async {
    const self = FamilyDeviceRow(deviceId: 'a', isSelf: true);
    const web = FamilyDeviceRow(deviceId: 'w', isSelf: false, isWeb: true);
    const phone = FamilyDeviceRow(deviceId: 'b', isSelf: false);
    for (final (devices, out, alone) in [
      (const [self], false, true),
      (const [self, web], false, true),
      (const [self, phone], false, false),
      (const [self, phone], true, true),
      (null, false, false),
    ]) {
      await _pump(
        tester,
        _scene(
          several: false,
          outOfOpen: out,
          devices: devices,
          state: _at(
            GroupJoinPhase.known,
            groupId: 'casa',
            name: 'Casa',
            copy: InvitedCopy.other,
          ),
        ),
      );
      final reason = '${devices?.map((d) => d.deviceId)} fuera: $out';
      expect(find.text(es.groupReconnectTitle), findsOneWidget);
      expect(
        find.text(es.groupsOpenNamed('Casa')),
        alone ? findsNothing : findsOneWidget,
        reason: reason,
      );
      expect(
        find.textContaining(_leavesShared['es']!),
        alone ? findsNothing : findsOneWidget,
        reason: reason,
      );
    }
  });

  testWidgets('la confirmación dice que se pierde lo que no esté en el otro '
      'móvil, y lo que se deja si en esta copia hay más', (tester) async {
    for (final language in const ['es', 'ca', 'en']) {
      for (final (otherCopy, alone, warns) in const [
        (true, false, true),
        (true, true, false),
        (false, false, false),
      ]) {
        await _pump(
          tester,
          _confirming(otherCopy: otherCopy, alone: alone),
          locale: Locale(language),
        );
        final l10n = lookupAppLocalizations(Locale(language));
        final reason = '$language otra: $otherCopy solo: $alone';
        expect(find.text(l10n.joinConflictTitle), findsOneWidget);
        expect(
          find.textContaining(_leavesShared[language]!),
          warns ? findsOneWidget : findsNothing,
          reason: reason,
        );
        expect(
          find.textContaining(_allHereIsLost[language]!),
          findsOneWidget,
          reason: reason,
        );
      }
    }
  });

  testWidgets('en un móvil de 320 y apaisado, con la letra al doble, se '
      'llega a los botones y no se corta nada', (tester) async {
    for (final size in const [Size(320, 640), Size(640, 320)]) {
      for (final language in const ['es', 'ca', 'en']) {
        final l10n = lookupAppLocalizations(Locale(language));
        for (final (scene, actions) in [
          (
            'conocido-otra-copia',
            [l10n.groupsOpenNamed('Los primos'), l10n.groupReconnectTitle],
          ),
          ('reconectar-confirmar', [l10n.actionCancel, l10n.joinReplace]),
        ]) {
          await _pump(
            tester,
            _scenes[scene]!,
            size: size,
            textScale: 2,
            locale: Locale(language),
          );
          final reason = '$scene $language $size';
          expect(tester.takeException(), isNull, reason: reason);
          for (final action in actions) {
            await tester.ensureVisible(find.text(action));
            await _frames(tester, 3);
            expect(
              find.text(action).hitTestable(),
              findsOneWidget,
              reason: reason,
            );
          }
        }
      }
    }
  });

  testWidgets('de un grupo sin abrir que se dejó de sincronizar se ofrece '
      'volver, y la invitación se guarda al abrirlo', (tester) async {
    for (final stopped in [true, false]) {
      final join = _Join();
      final actions = _Actions();
      await alone(
        tester,
        const JoinInviteScreen(initialInvite: _invite, deviceName: 'Pixel'),
        join: join,
        phone: _phone(
          stopped: stopped,
          join: join,
          state: _at(
            GroupJoinPhase.known,
            groupId: 'primos',
            name: 'Los primos',
          ),
        ),
        also: [groupActionsProvider.overrideWithValue(actions)],
      );
      expect(
        find.text(es.groupJoinKnownDisconnected),
        stopped ? findsOneWidget : findsNothing,
      );
      await tester.tap(
        find.text(
          stopped ? es.groupReconnectTitle : es.groupsOpenNamed('Los primos'),
        ),
      );
      await _frames(tester);
      expect(actions.switched, ['primos']);
      expect(join.calls.last, startsWith('return primos '));
      expect(join.calls.last, endsWith(' Pixel $stopped'));
    }
  });

  testWidgets('si el grupo que abrió una invitación está fuera, se abre '
      'volver a conectar con ella; si no, nada', (tester) async {
    for (final (out, asked) in [(true, false), (false, true), (false, false)]) {
      final comes = out || asked;
      final join = _Join()
        ..back = (
          inviteId: 'abcdefabcdefabcdefabcd',
          deviceName: '',
          reconnect: asked,
        );
      await alone(
        tester,
        const Scaffold(body: SizedBox.expand()),
        join: join,
        phone: _phone(outOfOpen: out, join: join),
        listener: true,
      );
      expect(
        find.byType(JoinInviteScreen),
        comes ? findsOneWidget : findsNothing,
      );
      expect(join.back, comes ? isNull : isNotNull);
      if (comes) {
        expect(
          tester
              .widget<JoinInviteScreen>(find.byType(JoinInviteScreen))
              .reconnect,
          isTrue,
        );
        expect(find.text(es.groupReconnectTitle), findsOneWidget);
      }
    }
  });

  testWidgets('la invitación que no cabía sale delante cuando hay sitio, tras '
      'el bloqueo y lo que haya abierto, y una sola vez', (tester) async {
    final join = _Join()
      ..room = (
        inviteId: 'abcdefabcdefabcdefabcd',
        deviceName: '',
        asked: true,
      );
    final locked = NotifierProvider<_Locked, bool>(_Locked.new);
    final container = await alone(
      tester,
      _opener(
        (context) => showDialog<void>(
          context: context,
          builder: (_) => const Text('algo abierto'),
        ),
      ),
      join: join,
      phone: _phone(join: join),
      gate: (ref) =>
          ref.watch(locked) ? LockGateContent.locked : LockGateContent.none,
      listener: true,
    );
    expect(find.byType(JoinInviteScreen), findsNothing);
    container.read(locked.notifier).open();
    await _frames(tester);
    expect(find.text('algo abierto'), findsOneWidget);
    expect(find.byType(JoinInviteScreen), findsNothing);
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.pop();
    await _frames(tester);
    // Aunque no se hubiera puesto nombre al móvil: ya se pidió.
    expect(find.text(es.groupJoinReading).hitTestable(), findsOneWidget);
    expect(join.calls, ['begin']);
    navigator.pop();
    await _frames(tester);
    expect(find.byType(JoinInviteScreen), findsNothing);
    expect(join.calls, ['begin']);
  });

  testWidgets('traer delante la invitación que no cabía no cierra una pantalla '
      'que no se deja: espera a que se cierre', (tester) async {
    final join = _Join();
    final container = await alone(
      tester,
      const Scaffold(body: SizedBox.expand()),
      join: join,
      phone: _phone(join: join),
      listener: true,
    );
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    Future<void> push(Widget screen) async {
      unawaited(
        navigator.push(MaterialPageRoute<void>(builder: (_) => screen)),
      );
      await _frames(tester);
    }

    await push(const JoinInviteScreen());
    join.room = (
      inviteId: 'abcdefabcdefabcdefabcd',
      deviceName: '',
      asked: true,
    );
    await push(
      const PopScope(canPop: false, child: Scaffold(body: Text('a medias'))),
    );
    // Aunque lo de encima del todo sí se deje.
    await push(const Scaffold(body: Text('encima')));
    for (final left in ['encima', 'a medias']) {
      expect(find.text(left), findsOneWidget);
      expect(join.room, isNotNull, reason: left);
      expect(join.calls, isEmpty, reason: left);
      navigator.pop();
      await _frames(tester);
    }
    expect(join.room, isNull);
    expect(join.calls, ['begin']);
    expect(find.byType(JoinInviteScreen), findsOneWidget);
    expect(container.read(joinInvitePresenceProvider).isActive, isTrue);
  });

  testWidgets('la invitación que esperaba sitio no quita una reconexión en '
      'marcha', (tester) async {
    for (final asked in [false, true]) {
      final join = _Join();
      await alone(
        tester,
        const Scaffold(body: SizedBox.expand()),
        join: join,
        phone: [
          ..._phone(join: join, outOfOpen: true),
          pairingV2GuestProvider.overrideWith(
            () => _Guest(
              const PairingV2GuestState(
                PairingV2GuestPhase.compare,
                code: '123456',
              ),
            ),
          ),
        ],
        listener: true,
      );
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(
            builder: (_) => const JoinInviteScreen(
              initialInvite: 'bbbbbbbbbbbbbbbbbbbbbb',
              deviceName: 'Pixel',
              reconnect: true,
            ),
          ),
        ),
      );
      await _frames(tester);
      expect(find.text(es.pairingV2Match), findsOneWidget);
      join.room = (
        inviteId: 'abcdefabcdefabcdefabcd',
        deviceName: '',
        asked: asked,
      );
      final above = MaterialPageRoute<void>(builder: (_) => const Scaffold());
      unawaited(navigator.push(above));
      await _frames(tester);
      // La que esperaba tiene su propia pantalla, delante; la reconexión sigue
      // donde estaba, con su código.
      expect(join.room, isNull);
      expect(find.byType(JoinInviteScreen), findsOneWidget);
      expect(
        tester
            .widget<JoinInviteScreen>(find.byType(JoinInviteScreen))
            .reconnect,
        isFalse,
      );
      navigator.pop();
      await _frames(tester);
      if (above.isActive) navigator.removeRoute(above);
      await _frames(tester);
      expect(find.text(es.pairingV2Match), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('vuelve a pedir los nombres del grupo que ya entró', (
    tester,
  ) async {
    await _pump(
      tester,
      _scene(
        home: () => const JoinInviteScreen(),
        state: _at(GroupJoinPhase.done, groupId: 'nuevo', name: 'Grupo nuevo'),
        several: false,
      ),
    );
    expect(find.text(es.groupsJoinedHint), findsOneWidget);
    expect(find.text(es.groupsCurrentNameField), findsOneWidget);
  });

  testWidgets('al no entrar se dice por qué, que lo de ahora sigue igual y '
      'cómo seguir', (tester) async {
    for (final (name, title, body) in [
      ('cancelada', es.groupJoinCancelledTitle, es.pairingV2GuestCancelled),
      ('caducada', es.groupJoinGoneTitle, es.groupJoinGoneBody),
      ('actualizar', es.groupJoinUpdateTitle, es.pairingV2VersionMismatch),
      ('sin-conexion', es.groupJoinOfflineTitle, es.joinInviteNetwork),
      ('no-completado', es.groupJoinFailedTitle, es.joinInviteUnknown),
      ('lleno', es.groupsLimitTitle(4), es.groupsLimitHint(4)),
      ('bloqueado', es.groupsAddBlockedTitle, es.groupsAddBlockedOperation),
    ]) {
      await _pump(tester, _scenes[name]!);
      expect(find.text(title), findsOneWidget, reason: name);
      expect(find.text(body), findsOneWidget, reason: name);
      expect(find.text(es.groupJoinUntouched(2)), findsOneWidget, reason: name);
      expect(find.byType(FilledButton), findsOneWidget, reason: name);
      expect(
        find.text(es.groupJoinLeftover(es.settingsShare)),
        name == 'caducada' ? findsOneWidget : findsNothing,
        reason: name,
      );
      expect(
        find.text(es.connectionHelpAction),
        name == 'sin-conexion' ? findsOneWidget : findsNothing,
        reason: name,
      );
    }
  });

  testWidgets('con cuatro grupos, una invitación dice el límite de entrada y '
      'pide el nombre de este móvil', (tester) async {
    for (final language in const ['es', 'ca', 'en']) {
      final l10n = lookupAppLocalizations(Locale(language));
      final join = _Join();
      await _pump(
        tester,
        _scenes['invitada-llena']!,
        locale: Locale(language),
        join: join,
      );
      for (final shown in [
        l10n.groupJoinInvitedTitle,
        l10n.groupsLimitTitle(4),
        l10n.groupsLimitHint(4),
        l10n.obDeviceNameLabel,
        l10n.groupsManage,
      ]) {
        expect(find.text(shown), findsOneWidget, reason: '$language $shown');
      }
      expect(find.text(l10n.joinInviteAsk), findsNothing, reason: language);
      expect(find.text(l10n.groupJoinAdded), findsNothing, reason: language);
      await tester.enterText(find.byType(TextField), ' Móvil de Leo ');
      // Ya guardado, sin tocar nada más.
      expect(join.calls, contains('device Móvil de Leo'), reason: language);
      join.calls.clear();
      await tester.ensureVisible(find.text(l10n.groupsManage));
      await _frames(tester);
      await tester.tap(find.text(l10n.groupsManage));
      await _frames(tester);
      expect(join.calls, contains('device Móvil de Leo'), reason: language);
    }
    // Ya pedida con su nombre, no se vuelve a preguntar.
    await _pump(tester, _scenes['lleno']!);
    expect(find.text(es.obDeviceNameLabel), findsNothing);
  });

  testWidgets('si el otro móvil pudo quedarse con este como conectado, se dice '
      'dónde quitarlo, acabe como acabe', (tester) async {
    for (final state in [
      _at(GroupJoinPhase.cancelled, leftover: true),
      _at(GroupJoinPhase.gone, leftover: true),
      _at(GroupJoinPhase.failed, leftover: true),
      _at(GroupJoinPhase.failed, leftover: true, notReady: true),
      _at(GroupJoinPhase.failed, leftover: true, version: true),
      _at(
        GroupJoinPhase.known,
        groupId: 'primos',
        name: 'Los primos',
        leftover: true,
      ),
    ]) {
      await _pump(tester, _scene(state: state));
      expect(
        find.text(es.groupJoinLeftover(es.settingsShare)),
        findsOneWidget,
        reason: '${state.phase}',
      );
    }
  });

  testWidgets('tras un intento, «Volver a empezar» deja pegar otro enlace y no '
      'propone el que no valía', (tester) async {
    await _pump(tester, _scenes['caducada']!);
    await tester.tap(find.text(es.joinInviteRestart));
    await _frames(tester);
    expect(find.text(es.joinInviteFieldLabel), findsOneWidget);
    expect(find.text(_invite), findsNothing);
    expect(find.byType(GroupJoinView), findsNothing);
  });

  testWidgets('invitar dice el grupo en grande, quién hay dentro y lo repite '
      'en el botón', (tester) async {
    await _pump(tester, _scenes['enlace-antes']!);
    expect(find.text(es.groupsAccessGiving), findsOneWidget);
    expect(find.text('Aritz, Nora, Leo'), findsOneWidget);
    expect(find.text(es.groupsNotThisGroup), findsOneWidget);
    expect(find.text(es.groupsNameNotSent('Casa')), findsOneWidget);
    expect(find.text(es.groupsCreateLink('Casa')), findsOneWidget);

    await _pump(tester, _scenes['invitar-comparar']!);
    expect(find.text(es.groupsAccessMatch), findsOneWidget);
    expect(find.text(es.groupsMatchGive('Casa')), findsOneWidget);
    expect(find.text(es.groupsNotThisGroup), findsNothing);

    await _pump(tester, _scenes['invitar-hecho']!);
    expect(find.text(es.groupsAccessSent('Casa')), findsOneWidget);
    expect(find.byType(GroupPlate), findsNothing);
    expect(find.text(es.groupsAccessGiving), findsNothing);

    await _pump(tester, _scenes['conectar-otro']!);
    expect(find.text(es.groupsAccessGiving), findsOneWidget);
  });

  testWidgets('el enlace no se crea hasta pedirlo, con el nombre delante', (
    tester,
  ) async {
    final host = await _pump(tester, _scenes['enlace-antes']!);
    expect(host!.calls, isEmpty);
    await tester.ensureVisible(find.text(es.groupsCreateLink('Casa')));
    await tester.tap(find.text(es.groupsCreateLink('Casa')));
    await _frames(tester);
    expect(find.text(es.groupsCreateLink('Casa')), findsNothing);
  });

  testWidgets('la web dice qué grupo verá antes de abrir la cámara', (
    tester,
  ) async {
    await _pump(tester, _scenes['web-grupo']!);
    expect(find.text(es.groupsAccessWeb), findsOneWidget);
    expect(find.text(es.groupsWebOneGroup), findsOneWidget);
    await tester.ensureVisible(find.text(es.groupsScanConnect('Casa')));
    await tester.tap(find.text(es.groupsScanConnect('Casa')));
    await _frames(tester);
    expect(find.text(es.groupsAccessWeb), findsNothing);
  });

  testWidgets('«Unirme a un grupo» se elige dentro de «Añadir otro grupo», con '
      'vuelta atrás', (tester) async {
    await _pump(tester, _scenes['anadir']!);
    await tester.tap(find.text(es.groupsJoin));
    await _frames(tester);
    expect(find.text(es.devicesScanTitle), findsOneWidget);
    await tester.tap(find.bySemanticsLabel(es.backTo(es.groupsAddTitle)));
    await _frames(tester);
    expect(find.text(es.groupsCreateEmpty), findsOneWidget);
  });

  testWidgets('quitadas las animaciones, pasar de paso desplazado no falla', (
    tester,
  ) async {
    await _pump(
      tester,
      _scenes['comparar']!,
      size: const Size(640, 320),
      textScale: 2,
      reduce: true,
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(GroupJoinView)),
    );
    await tester.drag(
      find.byType(SingleChildScrollView),
      const Offset(0, -400),
    );
    await _frames(tester, 3);
    container
        .read(groupJoinProvider.notifier)
        .set(_at(GroupJoinPhase.cancelled));
    await _frames(tester);
    expect(tester.takeException(), isNull);
    expect(
      tester.getTopLeft(find.text(es.groupJoinCancelledTitle)).dy,
      greaterThan(0),
    );
  });

  testWidgets('el aviso de que ya está dentro ofrece abrirlo, y el de una '
      'entrada a medias, seguir', (tester) async {
    for (final (notice, text, action) in [
      (
        const GroupJoinedNotice('Los primos', id: 'primos') as GroupNotice,
        es.groupJoinedNotice('Los primos'),
        es.groupJoinNoticeOpen,
      ),
      (
        const GroupJoinHalfwayNotice(),
        es.groupJoinHalfwayNotice,
        es.groupJoinContinue,
      ),
    ]) {
      final actions = _Actions();
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            ..._phone(),
            groupActionsProvider.overrideWithValue(actions),
            lockGateContentProvider.overrideWithValue(LockGateContent.none),
          ],
          child: MaterialApp(
            navigatorKey: navigator,
            locale: const Locale('es'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: buildTheme(AccentId.lavender.palette, Brightness.light),
            builder: (context, child) =>
                GroupNoticeListener(navigatorKey: navigator, child: child!),
            home: const Scaffold(body: SizedBox.expand()),
          ),
        ),
      );
      final container = ProviderScope.containerOf(navigator.currentContext!);
      container
          .read(phoneGroupsProvider.notifier)
          .set(
            const PhoneGroups(
              openId: 'casa',
              groups: [PhoneGroup(id: 'primos', name: 'Otro nombre')],
            ).withNotice(notice),
          );
      await _frames(tester);
      expect(find.text(text), findsOneWidget);
      expect(find.text(action), findsOneWidget);
      if (notice is GroupJoinedNotice) {
        await tester.tap(find.text(action));
        await _frames(tester);
        expect(actions.switched, ['primos']);
      }
    }
  });

  testWidgets('con algo a medias, el aviso pregunta antes de ir a otro grupo', (
    tester,
  ) async {
    final actions = _Actions();
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ..._phone(),
          groupActionsProvider.overrideWithValue(actions),
          lockGateContentProvider.overrideWithValue(LockGateContent.none),
        ],
        child: MaterialApp(
          navigatorKey: navigator,
          locale: const Locale('es'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: buildTheme(AccentId.lavender.palette, Brightness.light),
          builder: (context, child) =>
              GroupNoticeListener(navigatorKey: navigator, child: child!),
          home: const Scaffold(body: SizedBox.expand()),
        ),
      ),
    );
    final container = ProviderScope.containerOf(navigator.currentContext!);
    var written = true;
    container
        .read(unsavedFormsProvider)
        .add(
          UnsavedForm(
            hasChanges: () => written,
            busy: () => false,
            save: () async => true,
            discard: () => written = false,
          ),
        );
    container
        .read(phoneGroupsProvider.notifier)
        .set(
          const PhoneGroups(
            openId: 'casa',
            groups: [PhoneGroup(id: 'primos', name: 'Los primos')],
          ).withNotice(
            const GroupJoinedNotice('Los primos', id: 'primos', again: true),
          ),
        );
    await _frames(tester);

    await tester.tap(find.text(es.groupJoinNoticeOpen));
    await _frames(tester);
    expect(find.text(es.groupUnsavedBody), findsOneWidget);
    await tester.tap(find.text(es.giftKeepEditing));
    await _frames(tester);
    expect(actions.switched, isEmpty);

    await tester.tap(find.text(es.groupJoinNoticeOpen));
    await _frames(tester);
    await tester.tap(find.text(es.actionDiscard));
    await _frames(tester);
    expect(actions.switched, ['primos']);
  });

  testWidgets('lo que falta por hacer se queda encima de la app, entero y sin '
      'taparla, tambi\u00e9n con la letra al doble', (tester) async {
    for (final size in const [
      Size(320, 640),
      Size(390, 844),
      Size(640, 360),
      Size(844, 390),
    ]) {
      for (final language in const ['es', 'ca', 'en']) {
        final l10n = lookupAppLocalizations(Locale(language));
        for (final (notice, text, action) in [
          (
            const GroupJoinHalfwayNotice() as GroupNotice,
            l10n.groupJoinHalfwayNotice,
            l10n.groupJoinContinue,
          ),
          (
            const GroupJoinedNotice('Los primos', id: 'primos', again: true),
            l10n.groupJoinedNotice('Los primos'),
            l10n.groupJoinNoticeOpen,
          ),
        ]) {
          tester.view
            ..physicalSize = size
            ..devicePixelRatio = 1
            ..padding = const FakeViewPadding(top: 24)
            ..viewInsets = FakeViewPadding.zero;
          addTearDown(tester.view.reset);
          final navigator = GlobalKey<NavigatorState>();
          await tester.pumpWidget(const SizedBox());
          await tester.pumpWidget(
            ProviderScope(
              key: UniqueKey(),
              overrides: [
                ..._phone(),
                lockGateContentProvider.overrideWithValue(LockGateContent.none),
              ],
              child: MaterialApp(
                navigatorKey: navigator,
                locale: Locale(language),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                theme: buildTheme(AccentId.lavender.palette, Brightness.light),
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: const TextScaler.linear(2)),
                  child: GroupNoticeListener(
                    navigatorKey: navigator,
                    child: child!,
                  ),
                ),
                // Un bot\u00f3n abajo del todo, como el \u00faltimo de Ajustes.
                home: Scaffold(
                  body: Align(
                    alignment: Alignment.bottomCenter,
                    child: TextButton(
                      onPressed: () {},
                      child: Text(l10n.eraseAllTitle),
                    ),
                  ),
                ),
              ),
            ),
          );
          ProviderScope.containerOf(navigator.currentContext!)
              .read(phoneGroupsProvider.notifier)
              .set(const PhoneGroups(openId: 'casa').withNotice(notice));
          await _frames(tester);
          final reason = '$language $size $text';
          expect(tester.takeException(), isNull, reason: reason);
          // Entero: el texto no se desplaza dentro de la franja.
          final scroll = tester.state<ScrollableState>(
            find.ancestor(
              of: find.text(text),
              matching: find.byType(Scrollable),
            ),
          );
          expect(scroll.position.maxScrollExtent, 0, reason: reason);
          final app = tester.getRect(find.byType(Scaffold));
          for (final shown in [text, action]) {
            expect(
              tester.getRect(find.text(shown)).bottom,
              lessThanOrEqualTo(app.top),
              reason: reason,
            );
          }
          expect(find.text(action).hitTestable(), findsOneWidget);
          expect(
            find.text(l10n.eraseAllTitle).hitTestable(),
            findsOneWidget,
            reason: reason,
          );
          // La barra de estado ya está descontada: no se deja su hueco dos veces.
          expect(
            MediaQuery.paddingOf(tester.element(find.byType(Scaffold))).top,
            0,
          );
          if (_captureDir.isNotEmpty &&
              language == 'es' &&
              size == const Size(390, 844) &&
              notice is GroupJoinHalfwayNotice) {
            await _shot(tester, 'aviso-falta-comparar-2x');
          }
          // Con el teclado en poco alto, todo es para lo que se escribe.
          tester.view.viewInsets = const FakeViewPadding(bottom: 200);
          await _frames(tester);
          expect(
            find.text(text),
            size.height - 200 >= 480 ? findsOneWidget : findsNothing,
            reason: reason,
          );
          expect(tester.takeException(), isNull, reason: reason);
        }
      }
    }
  });

  testWidgets('el «ya está» que se quedó se va al abrir el grupo, al '
      'cambiarle el nombre o al quitarlo', (tester) async {
    const casa = PhoneGroup(id: 'casa', name: 'Casa');
    const primos = PhoneGroup(id: 'primos', name: 'Los primos');
    for (final (label, after) in const [
      ('abierto', PhoneGroups(openId: 'primos', groups: [casa, primos])),
      (
        'renombrado',
        PhoneGroups(
          openId: 'casa',
          groups: [
            casa,
            PhoneGroup(id: 'primos', name: 'Primos de Leo'),
          ],
        ),
      ),
      ('quitado', PhoneGroups(openId: 'casa', groups: [casa])),
    ]) {
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            ..._phone(),
            lockGateContentProvider.overrideWithValue(LockGateContent.none),
          ],
          child: MaterialApp(
            navigatorKey: navigator,
            locale: const Locale('es'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: buildTheme(AccentId.lavender.palette, Brightness.light),
            builder: (context, child) =>
                GroupNoticeListener(navigatorKey: navigator, child: child!),
            home: const Scaffold(body: SizedBox.expand()),
          ),
        ),
      );
      final phone = ProviderScope.containerOf(navigator.currentContext!)
          .read(phoneGroupsProvider.notifier);
      phone.set(
        const PhoneGroups(openId: 'casa', groups: [casa, primos]).withNotice(
          const GroupJoinedNotice('Los primos', id: 'primos', again: true),
        ),
      );
      await _frames(tester);
      final reminder = find.text(es.groupJoinedNotice('Los primos'));
      expect(reminder, findsOneWidget, reason: label);
      phone.set(after);
      await _frames(tester);
      expect(reminder, findsNothing, reason: label);
    }
  });

  testWidgets('abrir desde el aviso uno sin nombre pide antes el nombre', (
    tester,
  ) async {
    final join = _Join()..unnamed = true;
    final actions = _Actions();
    final container = await alone(
      tester,
      const Scaffold(body: SizedBox.expand()),
      join: join,
      phone: _phone(join: join),
      also: [groupActionsProvider.overrideWithValue(actions)],
      listener: true,
    );
    container
        .read(phoneGroupsProvider.notifier)
        .set(
          const PhoneGroups(openId: 'casa').withNotice(
            const GroupJoinedNotice('Otro nombre', id: 'primos', again: true),
          ),
        );
    await _frames(tester);
    // Se queda hasta que se decide.
    await _frames(tester, 100);
    expect(find.text(es.groupJoinNoticeOpen), findsOneWidget);
    await tester.tap(find.text(es.groupJoinNoticeOpen));
    await _frames(tester);
    expect(join.calls, contains('name primos'));
    expect(actions.switched, isEmpty);
    expect(find.byType(JoinInviteScreen), findsOneWidget);
  });

  for (final (label, size) in const [
    ('móvil pequeño', Size(360, 640)),
    ('apaisado', Size(844, 390)),
    ('tableta', Size(800, 1280)),
  ]) {
    for (final scale in const [1.0, 2.0, 3.2]) {
      testWidgets('nada se desborda: $label con la letra a $scale', (
        tester,
      ) async {
        final broken = <String>[];
        for (final language in const ['es', 'ca', 'en']) {
          for (final entry in _scenes.entries) {
            await _pump(
              tester,
              entry.value,
              size: size,
              textScale: scale,
              locale: Locale(language),
            );
            final error = tester.takeException();
            if (error != null) {
              broken.add(
                '${entry.key} $language: ${'$error'.split('\n').first}',
              );
            }
          }
        }
        expect(broken, isEmpty);
      });
    }
  }

  testWidgets('capturas', (tester) async {
    WidgetsApp.debugAllowBannerOverride = false;
    debugDisableShadows = false;
    addTearDown(() => debugDisableShadows = true);
    await tester.runAsync(() async {
      final root = Platform.environment['FLUTTER_ROOT'];
      if (root == null) return;
      final icons = FontLoader('MaterialIcons')
        ..addFont(
          Future.value(
            ByteData.sublistView(
              File(
                '$root/bin/cache/artifacts/material_fonts/'
                'materialicons-regular.otf',
              ).readAsBytesSync(),
            ),
          ),
        );
      await icons.load();
    });
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTouch;
    Future<void> take(
      String scene,
      String suffix, {
      Size size = const Size(390, 844),
      Locale locale = const Locale('es'),
      Brightness brightness = Brightness.light,
      double textScale = 1,
    }) async {
      await _pump(
        tester,
        _scenes[scene]!,
        size: size,
        locale: locale,
        brightness: brightness,
        textScale: textScale,
      );
      await _shot(tester, '$scene-$suffix');
    }

    for (final scene in _scenes.keys) {
      await take(scene, 'es');
    }
    for (final scene in [
      'invitada',
      'falta-codigo',
      'comparar',
      'ya-dentro',
      'caducada',
      'invitar-comparar',
      'web-grupo',
      'conocido',
      'conocido-otra-copia',
      'conocido-fuera',
      'reconectar-confirmar',
    ]) {
      await take(scene, 'oscuro', brightness: Brightness.dark);
      await take(scene, '2x', textScale: 2);
      await take(scene, '32x', textScale: 3.2);
      await take(scene, 'apaisado', size: const Size(844, 390));
      await take(scene, 'tableta', size: const Size(800, 1280));
      await take(scene, 'ca', locale: const Locale('ca'));
      await take(scene, 'en', locale: const Locale('en'));
    }
    debugDisableShadows = true;
  }, skip: _captureDir.isEmpty);
}
