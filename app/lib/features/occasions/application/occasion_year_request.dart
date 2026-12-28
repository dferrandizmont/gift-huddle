import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/sync/model.dart';
import '../../family/domain/next_occasion.dart';

/// Una tarjeta que cuenta la celebración que viene («Navidad 2027») pide que
/// su página se abra en ese año y no en el de la que acaba de pasar.
class OccasionYearRequest {
  // No es `const`: cada toque pide de nuevo, aunque sea el mismo año.
  OccasionYearRequest(this.occasionId, this.year);

  final String occasionId;
  final int year;
}

/// Lo último que se pidió y aún no ha atendido la página.
class OccasionYearRequests extends Notifier<OccasionYearRequest?> {
  @override
  OccasionYearRequest? build() => null;

  void ask(String occasionId, int year) =>
      state = OccasionYearRequest(occasionId, year);

  /// La página ya lo enseña.
  void served(OccasionYearRequest request) {
    if (identical(state, request)) state = null;
  }
}

/// El año que hay que enseñar al abrir una ocasión.
final occasionYearRequestProvider =
    NotifierProvider<OccasionYearRequests, OccasionYearRequest?>(
      OccasionYearRequests.new,
    );

/// Pide que la página de [occasion] se abra en la celebración que viene.
void askNextEdition(WidgetRef ref, Occasion occasion) {
  final year = nextDateOf(occasion, clock.now())?.year ?? occasion.year;
  if (year == null) return;
  ref.read(occasionYearRequestProvider.notifier).ask(occasion.id, year);
}
