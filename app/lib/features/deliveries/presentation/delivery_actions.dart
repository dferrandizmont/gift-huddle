import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/layout/pane_scope.dart';
import '../../../core/motion/haptics.dart';
import '../../../core/widgets/regalos_snack_bar.dart';
import '../../../l10n/app_localizations.dart';
import '../../family/application/deliveries.dart';

/// Cuánto se queda el aviso con «Deshacer» tras un cambio de varios regalos:
/// más que el de uno, que hay que leer una cifra.
const Duration kDeliveryUndoNotice = Duration(seconds: 8);

/// Lo que una lista con botón flotante deja libre al final para que el último
/// plegado se pueda subir por encima del aviso (que va sobre el botón).
double deliveryNoticeRoom(BuildContext context) =>
    SnackBarClearance.overFab +
    24 +
    MediaQuery.textScalerOf(context).scale(48);

/// Dónde enseñar los avisos de un cambio que se guarda después de que lo que lo
/// pidió (la hoja, la tarjeta de «Entregas pendientes») ya no esté: se apunta
/// antes de empezar.
class DeliveryNotices {
  DeliveryNotices._(
    this._root,
    this._messenger,
    this._container,
    this._haptics,
    this._besideRail,
    this._clearance,
  );

  /// Lo que hace falta de [context], que aún está montado.
  factory DeliveryNotices.of(BuildContext context) {
    final container = ProviderScope.containerOf(context, listen: false);
    return DeliveryNotices._(
      Navigator.of(context, rootNavigator: true).context,
      ScaffoldMessenger.of(context),
      container,
      container.read(hapticsProvider),
      PaneScope.anchorOf(context) != null,
      SnackBarClearance.of(context),
    );
  }

  final BuildContext _root;
  final ScaffoldMessengerState _messenger;
  final ProviderContainer _container;
  final Haptics _haptics;
  final bool _besideRail;
  final double _clearance;

  AppLocalizations get _l10n => AppLocalizations.of(_root);

  void _show(String text, {SnackBarAction? action}) {
    if (!_root.mounted || !_messenger.mounted) return;
    _messenger
      ..removeCurrentSnackBar()
      ..showSnackBar(
        regalosSnackBar(
          _root,
          SnackBar(
            content: Text(text),
            // Con acción, Flutter la deja fija hasta que se toca.
            persist: false,
            duration: action == null
                ? const Duration(seconds: 4)
                : kDeliveryUndoNotice,
            action: action,
          ),
          besideRail: _besideRail,
          clearance: _clearance,
        ),
        snackBarAnimationStyle: regalosSnackBarStyle(_root),
      );
  }

  /// Guarda con [write] y avisa con lo que diga [done] y un «Deshacer». Con
  /// [buzz], una sola vibración al pedirlo.
  Future<void> run(
    Future<DeliveryResult> Function(DeliveryService service) write,
    String Function(AppLocalizations l10n, int count) done, {
    bool buzz = false,
  }) async {
    if (buzz) _haptics.medium();
    final DeliveryResult result;
    try {
      result = await write(_container.read(deliveryServiceProvider));
    } on Object {
      if (_root.mounted) _show(_l10n.deliveryFailed);
      return;
    }
    // Nada que cambiar (otro móvil se adelantó): nada que contar.
    if (result.count == 0 || !_root.mounted) return;
    final undo = result.undo;
    _show(
      done(_l10n, result.count),
      action: undo == null
          ? null
          : SnackBarAction(
              label: _l10n.actionUndo,
              onPressed: () => _undo(undo),
            ),
    );
  }

  Future<void> _undo(DeliveryUndo undo) async {
    _haptics.light();
    try {
      final (:restored, :kept) = await undo();
      // Todo devuelto se ve en las listas; solo se dice lo que no.
      if (kept > 0 && _root.mounted) {
        _show(
          restored > 0
              ? _l10n.deliveryUndonePartly(restored)
              : _l10n.deliveryUndoneNone,
        );
      }
    } on Object {
      if (_root.mounted) _show(_l10n.deliveryFailed);
    }
  }
}
