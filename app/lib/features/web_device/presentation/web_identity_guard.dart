import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../web_board/application/board_metrics.dart';
import '../../web_board/application/gift_editor_panel.dart';
import '../application/web_app_provider.dart';
import '../application/web_device_providers.dart';

/// Cierra lo que esta web tenía abierto cuando cambia lo que decide quién ve
/// qué (ADR 0011): el aval de su ficha, su bloqueo o su revocación
/// ([WebViewIdentity], sacado de `PersonView`).
///
/// En ese momento ya no vale ni el editor del panel (con lo que tuviera
/// escrito, que no se pregunta si se guarda: quizá ya no puede escribir ahí),
/// ni la marca del teclado, ni el filtro por persona, ni las hojas y los
/// diálogos abiertos en las pantallas de siempre. Lo que escribió antes sigue
/// en la cola durable del navegador y el motor lo vuelve a juzgar con la vista
/// nueva.
///
/// **Una actualización de datos no cierra nada**: el resumen no mira el
/// contenido. Un regalo que cambia, llega o se compra, o una sorpresa que otra
/// persona añade, dejan el editor y el foco donde estaban.
///
/// Fuera de la web no hace nada. No pinta nada.
class WebIdentityGuard extends ConsumerWidget {
  /// Crea la guarda.
  const WebIdentityGuard({super.key});

  /// Cierra todo lo abierto. Público para las pruebas.
  static void closeEverything(BuildContext context, WidgetRef ref) {
    ref.read(giftEditorPanelProvider).close();
    ref.read(boardGiftCursorProvider).clear();
    ref.read(boardPersonFilterProvider.notifier).choose(null);
    final root = Navigator.maybeOf(context, rootNavigator: true);
    final near = Navigator.maybeOf(context);
    for (final navigator in {?near, ?root}) {
      navigator.popUntil((route) => route is! PopupRoute);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(webAppProvider)) return const SizedBox.shrink();
    ref.listen<WebViewIdentity>(
      webDeviceStateProvider.select((s) => s.identity),
      (previous, next) {
        // El primer resumen real (la vista se acaba de abrir) no es un
        // cambio: aún no había nada abierto que cerrar.
        if (previous == null ||
            previous == next ||
            previous == WebViewIdentity.none) {
          return;
        }
        closeEverything(context, ref);
      },
    );
    return const SizedBox.shrink();
  }
}
