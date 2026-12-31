import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/l10n/app_localizations_delegate.dart';
import '../core/layout/ui_scale.dart';
import '../core/theme/app_theme.dart';
import '../core/theme/regalos_motion.dart';
import '../core/widgets/focus_ring.dart';
import '../features/family/presentation/own_gifts_notice_listener.dart';
import '../features/sync/presentation/surprise_notice.dart';
import '../features/family/presentation/reopened_gift_delete_notice.dart';
import '../features/groups/presentation/group_notice_listener.dart';
import '../features/lock/presentation/lock_gate.dart';
import '../features/recovery/presentation/recovery_file_listener.dart';
import '../features/recovery/presentation/transferred_gate.dart';
import '../features/review/application/review_providers.dart';
import '../features/review/presentation/review_on_people_return.dart';
import '../features/settings/application/appearance_provider.dart';
import '../features/settings/application/locale_provider.dart';
import '../features/sharing/presentation/share_dialogs.dart';
import '../features/sync/presentation/peer_connected_listener.dart';
import '../features/sync/presentation/who_are_you_gate.dart';
import '../features/web_device/application/web_app_provider.dart';
import '../features/web_device/application/web_version_check.dart';
import '../features/web_device/presentation/web_operation_guard.dart';
import '../features/web_device/presentation/web_update_notice.dart';
import '../l10n/app_localizations.dart';
import 'root_navigator.dart';
import 'router.dart';

/// Raíz de la app: tema «Tareas», idiomas, navegación y bloqueo.
class RegalosApp extends ConsumerWidget {
  const RegalosApp({
    super.key,
    this.webSession = false,
    this.insidePhone = false,
    this.versionCheck,
  });

  /// The outer web session owns covering, invitations and locking.
  final bool webSession;

  /// [PhoneApp] puts the lock around the family, together with its own theme:
  /// here there is no second gate.
  final bool insidePhone;

  /// El aviso flotante de versión nueva de la web (el de la página entera).
  final WebVersionCheck? versionCheck;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appearance = ref.watch(appearanceProvider);
    final locale = ref.watch(localeProvider);
    final palette = appearance.palette;
    final web = ref.watch(webAppProvider);
    final navigatorKey = ref.watch(rootNavigationProvider).key;
    // `MaterialApp` crea su `MediaQuery` más abajo y el tema animado necesita
    // saber ya si hay que reducir el movimiento.
    final reduce = MediaQueryData.fromView(View.of(context)).disableAnimations;
    return MaterialApp.router(
      debugShowCheckedModeBanner: false,
      onGenerateTitle: (context) => AppLocalizations.of(context).appTitle,
      localizationsDelegates: const [
        RegalosLocalizationsDelegate(),
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      locale: locale,
      theme: buildTheme(
        palette,
        Brightness.light,
        occasionColors: appearance.occasionThemes,
      ),
      darkTheme: buildTheme(
        palette,
        Brightness.dark,
        occasionColors: appearance.occasionThemes,
      ),
      themeMode: appearance.themeMode,
      // Cambiar de tema o de acento se funde con `soft`; con «Reducir
      // movimiento», 150 ms lineales.
      themeAnimationStyle: reduce
          ? const AnimationStyle(
              duration: RegalosMotion.fade,
              curve: Curves.linear,
            )
          : AnimationStyle(
              duration: RegalosSprings.softDuration,
              curve: RegalosCurves.theme,
            ),
      routerConfig: ref.watch(routerProvider),
      // El filete del foco con teclado se pinta aquí, encima de todo (también
      // de las hojas y los diálogos). En la web, todo va dentro de la escala
      // de interfaz (hasta 1,3 en monitores grandes): así escalan también las
      // hojas, los diálogos y los avisos.
      builder: (context, child) {
        final check = versionCheck;
        final navigator = child ?? const SizedBox();
        Widget notice(Widget content) => check == null
            ? content
            : WebUpdateNoticeLayer(
                check: check,
                routes: ref.watch(rootNavigationProvider).observer,
                child: content,
              );
        final Widget listeners = TransferredGate(
          child: IncomingShareListener(
            navigatorKey: navigatorKey,
            child: RecoveryFileListener(
              navigatorKey: navigatorKey,
              child: PeerConnectedListener(
                navigatorKey: navigatorKey,
                child: SelfPersonRequiredListener(
                  navigatorKey: navigatorKey,
                  child: SurpriseNoticeListener(
                    navigatorKey: navigatorKey,
                    child: OwnGiftsNoticeListener(
                      navigatorKey: navigatorKey,
                      child: ReopenedGiftDeleteNotice(
                        child: isStoreReviewEnabled
                            ? ReviewOnPeopleReturn(child: navigator)
                            : navigator,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        final content = notice(
          WebOperationGuard(
            child: webSession
                ? navigator
                : insidePhone
                ? LockedSnackBars(
                    child: GroupNoticeListener(
                      navigatorKey: navigatorKey,
                      child: listeners,
                    ),
                  )
                : LockGate(child: listeners),
          ),
        );
        final app = insidePhone ? content : FocusRingOverlay(child: content);
        return web ? UiScale(child: app) : app;
      },
    );
  }
}
