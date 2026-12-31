// Lo común de las pruebas de las pantallas de grupos (ADR 0012).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:regalos/core/theme/theme.dart';
import 'package:regalos/core/widgets/screen_header.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/groups/application/groups_view_provider.dart';
import 'package:regalos/features/groups/presentation/group_add_sheet.dart';
import 'package:regalos/features/groups/presentation/group_flows.dart';
import 'package:regalos/features/groups/presentation/group_import_sheet.dart';
import 'package:regalos/features/groups/presentation/group_manage_screens.dart';
import 'package:regalos/features/groups/presentation/group_name_sheet.dart';
import 'package:regalos/features/groups/presentation/group_remove_dialogs.dart';
import 'package:regalos/features/groups/presentation/group_selector.dart';
import 'package:regalos/features/groups/presentation/group_settings_rows.dart';
import 'package:regalos/features/groups/presentation/group_switching_view.dart';
import 'package:regalos/features/groups/presentation/groups_view_data.dart';
import 'package:regalos/l10n/app_localizations.dart';
import 'package:regalos/l10n/app_localizations_es.dart';

import '../helpers/pump_app.dart';

final AppLocalizations es = AppLocalizationsEs();

const GroupSummary home = GroupSummary(
  id: 'casa',
  name: 'Casa',
  recovery: GroupRecoveryState.ready,
  otherDevices: 2,
  otherPhones: 2,
);

const GroupSummary girona = GroupSummary(
  id: 'girona',
  name: 'Familia de Girona',
  sync: GroupSyncState.pendingChanges,
  otherDevices: 4,
  otherPhones: 4,
);

const GroupSummary broken = GroupSummary(
  id: 'amigos',
  name: 'Amigos',
  sync: GroupSyncState.cannotOpen,
);

const GroupSummary alone = GroupSummary(
  id: 'trabajo',
  name: 'Trabajo',
  sync: GroupSyncState.localOnly,
  recovery: GroupRecoveryState.unchecked,
  otherDevices: 0,
);

/// Uno, dos o cuatro grupos, con «Casa» abierto.
GroupsViewData groups([int count = 2, String openId = 'casa']) =>
    GroupsViewData(
      groups: [
        home,
        if (count > 1) girona,
        if (count > 2) broken,
        if (count > 3) alone,
      ],
      openId: openId,
    );

/// Un nombre de 30 letras, más largo de lo que deja escribir la app.
const String longGroupName = 'Familia de Girona y los primos';

/// La app entera como la ve un móvil con varios grupos, abierto el de
/// [longGroupName].
final List<Override> severalGroups = [
  hasSeveralGroupsProvider.overrideWithValue(true),
  groupsViewProvider.overrideWithValue(
    GroupsViewData(
      openId: 'girona',
      groups: const [
        GroupSummary(id: 'girona', name: longGroupName),
        GroupSummary(id: 'casa', name: 'Casa'),
      ],
    ),
  ),
];

/// El contexto de la app montada, para abrir hojas y diálogos.
late BuildContext appContext;

/// Monta una pantalla vacía y guarda su contexto en [appContext].
Future<void> pumpHost(
  WidgetTester tester, {
  Widget? child,
  Locale locale = const Locale('es'),
  double textScale = 1,
  bool reduce = false,
  Size size = const Size(390, 844),
  Brightness brightness = Brightness.light,
  AccentId accent = AccentId.lavender,
}) => pumpThemed(
  tester,
  Builder(
    builder: (context) {
      appContext = context;
      return child ?? const SizedBox.expand();
    },
  ),
  locale: locale,
  textScale: textScale,
  disableAnimations: reduce,
  surfaceSize: size,
  brightness: brightness,
  accent: accent,
);

/// Cada pantalla, hoja y diálogo del grupo, abiertos desde [appContext]. Sirve
/// para las pruebas de desbordes y de accesibilidad y para las capturas.
Map<String, void Function()> groupScenes() {
  final many = groups(4);
  final two = groups();
  return {
    'personas': () => _push(
      Scaffold(
        body: SafeArea(
          child: ListView(
            children: [
              GroupSelector(data: groups(2, 'girona'), onChoice: (_) {}),
              const ScreenHeader(title: 'Personas'),
              GroupPendingNote(data: groups(2, 'girona')),
            ],
          ),
        ),
      ),
    ),
    'etiqueta': () => _push(
      Scaffold(
        body: SafeArea(
          child: ListView(
            children: [
              GroupNameLabel(data: two),
              const ScreenHeader(title: 'Reparto'),
            ],
          ),
        ),
      ),
    ),
    'ajustes': () => _push(_settings(two)),
    'ajustes-un-grupo': () => _push(_settings(groups(1))),
    'cambiando': () => _push(
      const GroupSwitchingView(
        name: 'Familia de Girona',
        leavingName: 'Casa',
        step: GroupSwitchStep.sending,
      ),
    ),
    'selector-2': () => showGroupSheet(two),
    'selector-4': () => showGroupSheet(many),
    'crear-primero': () => showGroupNamingSheet(appContext, groups(1)),
    'crear-otro': () => showGroupNamingSheet(appContext, two),
    'unirse-nombre': () => showGroupNamingSheet(
      appContext,
      groups(1),
      mode: GroupNamingMode.joined,
    ),
    'renombrar': () => showGroupRenameSheet(appContext, two, girona),
    'anadir': () => showGroupAddSheet(appContext, groups(1)),
    'limite': () => showGroupAddSheet(appContext, many),
    'quitar-pendiente-sin-codigo': () =>
        showGroupRemoveDialog(appContext, two, girona),
    'quitar-con-codigo': () => showGroupRemoveDialog(appContext, two, home),
    'quitar-solo-aqui': () => showGroupRemoveDialog(appContext, many, alone),
    'sin-red': () => showGroupRemoveOfflineDialog(appContext, girona),
    'quitar-solo-movil': () =>
        showGroupRemoveHereOnlyDialog(appContext, girona),
    'importar': () =>
        showGroupImportSheet(appContext, two, acceptingIds: {'girona'}),
    'importar-sin-destino': () =>
        showGroupImportSheet(appContext, two, acceptingIds: {}),
    'anadir-a-medias': () => showGroupMessageDialog(
      appContext,
      title: es.groupsAddBlockedTitle,
      body: es.groupsAddBlockedOperation,
      retryLabel: es.lockRetry,
      otherLabel: es.groupsAddBlockedOperationAction,
    ),
    'anadir-otros-datos': () => showGroupMessageDialog(
      appContext,
      title: es.groupsAddBlockedTitle,
      body: es.groupsAddBlockedOther,
    ),
    'quitando': () => showGroupRemovingDialog(
      appContext,
      girona,
      () => Completer<void>().future,
    ),
    'gestionar': () => _push(
      GroupsManageScreen(
        data: many,
        onBack: () {},
        onOpenDetail: (_) {},
        onAdd: () {},
      ),
    ),
    'ficha': () => _push(
      GroupDetailScreen(
        data: two,
        groupId: 'girona',
        onBack: () {},
        onRename: () {},
        onSwitch: () {},
        onStopSync: () {},
        onRemove: () {},
        onSeeProblem: () {},
      ),
    ),
  };
}

Widget _settings(GroupsViewData data) => Scaffold(
  body: SafeArea(
    child: ListView(
      children: [
        GroupSettingsOpenRow(data: data, onSwitch: (_) {}),
        GroupSettingsAddRow(data: data, onAdd: () {}),
        GroupSettingsManageRow(data: data, onManage: () {}),
      ],
    ),
  ),
);

/// Abre la escena [open] y deja que termine de entrar. La barra del cambio de
/// grupo no para nunca, así que no vale `pumpAndSettle`.
Future<void> openScene(WidgetTester tester, void Function() open) async {
  open();
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Abre el selector sin botón (en el móvil, la hoja).
void showGroupSheet(GroupsViewData data) {
  showGroupSelector(appContext, data);
}

void _push(Widget screen) {
  Navigator.of(appContext).push(
    PageRouteBuilder<void>(
      pageBuilder: (_, _, _) => screen,
      transitionDuration: Duration.zero,
    ),
  );
}
