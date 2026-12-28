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
  const RegalosApp({super.key, this.webSession = false, this.versionCheck});

  /// The outer web session owns covering, invitations and locking.
  final bool webSession;

  /// El aviso flotante de versión nueva de la web (el de la página entera).
  final WebVersionCheck? versionCheck;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appearance = ref.watch(appearanceProvider);
    final locale = ref.watch(localeProvider);
    final palette = appearance.accent.palette;
    final web = ref.watch(webAppProvider);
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
      theme: buildTheme(palette, Brightness.light),
      darkTheme: buildTheme(palette, Brightness.dark),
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
              curve: const _NoOvershoot(),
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
            : WebUpdateNoticeLayer(check: check, child: content);
        final app = FocusRingOverlay(
          child: notice(
            WebOperationGuard(
              child: webSession
                  ? navigator
                  : LockGate(
                      child: TransferredGate(
                        child: IncomingShareListener(
                          navigatorKey: rootNavigatorKey,
                          child: RecoveryFileListener(
                            navigatorKey: rootNavigatorKey,
                            child: PeerConnectedListener(
                              navigatorKey: rootNavigatorKey,
                              child: SelfPersonRequiredListener(
                                navigatorKey: rootNavigatorKey,
                                child: SurpriseNoticeListener(
                                  navigatorKey: rootNavigatorKey,
                                  child: OwnGiftsNoticeListener(
                                    navigatorKey: rootNavigatorKey,
                                    child: ReopenedGiftDeleteNotice(
                                      child: isStoreReviewEnabled
                                          ? ReviewOnPeopleReturn(
                                              child: navigator,
                                            )
                                          : navigator,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
            ),
          ),
        );
        return web ? UiScale(child: app) : app;
      },
    );
  }
}

/// El muelle `soft` sin pasarse de largo: al fundir un tema con otro, el exceso
/// dejaba en negativo la sombra del botón de añadir (aserción de Material).
class _NoOvershoot extends Curve {
  const _NoOvershoot();

  @override
  double transformInternal(double t) =>
      RegalosCurves.soft.transform(t).clamp(0.0, 1.0);
}
