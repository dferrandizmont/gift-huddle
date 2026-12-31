import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/family/application/deliveries.dart';

/// Las personas y ocasiones de las pruebas de entregas.
const Recipient kAritz = Recipient(
  id: 'aritz',
  name: 'Aritz',
  colorIndex: 0,
  archived: false,
);
const Recipient kNora = Recipient(
  id: 'nora',
  name: 'Nora',
  colorIndex: 4,
  archived: false,
);
const Occasion kTio = Occasion(
  id: 'seed-tio',
  kind: OccasionKind.tio,
  rawKind: 'tio',
  name: '',
  month: 12,
  day: 24,
  recurring: true,
  archived: false,
);
const Occasion kKings = Occasion(
  id: 'seed-kings',
  kind: OccasionKind.kings,
  rawKind: 'kings',
  name: '',
  month: 1,
  day: 6,
  recurring: true,
  archived: false,
);

Gift fakeGift(
  String id,
  String title, {
  String recipient = 'aritz',
  String occasion = 'seed-tio',
  GiftStatus status = GiftStatus.bought,
  String? giver = 'us',
  int? planned,
  int year = 2025,
  DateTime? noted,
}) => Gift(
  id: id,
  recipientId: recipient,
  title: title,
  giverId: giver,
  occasionId: occasion,
  status: status,
  rawStatus: status.name,
  plannedCents: planned,
  surprise: false,
  year: year,
  times: noted == null ? null : (occasionSince: noted, statusSince: noted),
);

DeliveryRow row(Gift gift, {bool selected = true, bool editable = true}) =>
    DeliveryRow(gift: gift, selected: selected, editable: editable);

/// El Tió de 2025: dos de Aritz (uno comprado y otro envuelto), uno de Nora
/// reservado por otra persona y una idea aparte.
DeliverySection tioSection() => DeliverySection(
  edition: (occasionId: 'seed-tio', year: 2025),
  occasion: kTio,
  date: DateTime(2025, 12, 24),
  people: [
    (
      person: kAritz,
      rows: [
        row(fakeGift('d1', 'Pijama de astronautas')),
        row(fakeGift('d2', 'Tren de madera', status: GiftStatus.wrapped)),
      ],
    ),
    (
      person: kNora,
      rows: [
        row(
          fakeGift('d3', 'Puzle de 48 piezas', recipient: 'nora'),
          selected: false,
          editable: false,
        ),
      ],
    ),
  ],
  notBought: [
    row(fakeGift('d4', 'Patinete', status: GiftStatus.idea), selected: false),
  ],
);

/// Guarda lo que le piden y responde como si todo hubiera salido bien.
class FakeDeliveries implements DeliveryService {
  final List<Set<String>> delivered = [];
  final List<Set<String>> carried = [];
  final List<(EditionKey, int?)> budgets = [];

  /// Lo que contesta el siguiente «Deshacer».
  ({int restored, int kept}) undoResult = (restored: 0, kept: 0);
  int undone = 0;
  bool fails = false;

  @override
  Future<DeliveryResult> deliver(
    Set<String> giftIds, {
    Map<String, DeliverySelection>? reviewed,
  }) async {
    if (reviewed == null ||
        reviewed.length != giftIds.length ||
        !giftIds.every(reviewed.containsKey)) {
      throw StateError('The sheet did not pass the reviewed selection');
    }
    if (fails) throw StateError('no');
    delivered.add(giftIds);
    return DeliveryResult(count: giftIds.length, undo: _Undo(this));
  }

  @override
  Future<DeliveryResult> carryIdeas(Set<String> giftIds) async {
    if (fails) throw StateError('no');
    carried.add(giftIds);
    return DeliveryResult(count: giftIds.length, undo: _Undo(this));
  }

  @override
  Future<void> setBudget(EditionKey edition, int? cents) async {
    if (fails) throw StateError('no');
    budgets.add((edition, cents));
  }
}

class _Undo implements DeliveryUndo {
  _Undo(this.service);

  final FakeDeliveries service;

  @override
  Future<({int restored, int kept})> call() async {
    service.undone++;
    return service.undoResult;
  }
}

/// Todos los proveedores de entregas, con lo que se le pida y, si no, vacíos.
List<Override> deliveryOverrides({
  DeliveryService? service,
  List<DeliverySection> Function()? review,
  EditionLists Function(String personId)? lists,
  Map<int, List<HistoryEntry>> Function(String personId)? history,
  List<int> Function(String occasionId)? years,
  List<Gift> Function(EditionKey edition)? editionGifts,
  BudgetTotals Function(EditionKey edition)? totals,
}) => [
  deliveryServiceProvider.overrideWithValue(service ?? FakeDeliveries()),
  deliveryReviewProvider.overrideWith((ref) => review?.call() ?? const []),
  personListsProvider.overrideWith(
    (ref, id) => lists?.call(id) ?? const EditionLists(),
  ),
  personHistoryProvider.overrideWith(
    (ref, id) => history?.call(id) ?? const {},
  ),
  occasionYearsProvider.overrideWith((ref, id) => years?.call(id) ?? const []),
  editionGiftsProvider.overrideWith(
    (ref, key) => editionGifts?.call(key) ?? const [],
  ),
  editionTotalsProvider.overrideWith(
    (ref, key) => totals?.call(key) ?? const BudgetTotals(),
  ),
];
