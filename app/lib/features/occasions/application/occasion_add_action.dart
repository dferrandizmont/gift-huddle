import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Cómo apunta un regalo la página de una ocasión, para que el atajo del
/// teclado haga lo mismo que su botón: solo en la celebración en la que se
/// ofrece, y con el salto al año en que queda.
class OccasionAddAction {
  Object? _owner;
  String? _occasionId;
  VoidCallback? _add;

  /// La página [owner] enseña [occasionId]. Sin [add], ahí no se apunta.
  void show(Object owner, String occasionId, VoidCallback? add) {
    _owner = owner;
    _occasionId = occasionId;
    _add = add;
  }

  /// [owner] se cierra.
  void clear(Object owner) {
    if (!identical(_owner, owner)) return;
    _owner = null;
    _occasionId = null;
    _add = null;
  }

  /// Si la página de [occasionId] está a la vista, lo que hace su botón (o
  /// nada, si no lo ofrece). Si no lo está, `false`.
  bool run(String occasionId) {
    if (_owner == null || _occasionId != occasionId) return false;
    _add?.call();
    return true;
  }
}

/// El de la página que se mira.
final occasionAddActionProvider = Provider<OccasionAddAction>(
  (ref) => OccasionAddAction(),
);
