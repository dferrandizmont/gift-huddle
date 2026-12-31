// De qué celebración viene el límite que se está enseñando: solo lectura, sale
// de cuándo se escribió.
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/family/domain/occasion_edition.dart';

FieldValue _at(DateTime date, int? cents) => FieldValue(
  value: cents,
  stamp: Hlc(millis: date.millisecondsSinceEpoch, counter: 0, node: 'a'),
);

Occasion _kings(Map<String, FieldValue> fields, {bool recurring = true}) =>
    Occasion(
      id: 'kings',
      kind: OccasionKind.kings,
      rawKind: 'kings',
      name: 'Reyes',
      month: 1,
      day: 6,
      recurring: recurring,
      year: recurring ? null : 2027,
      archived: false,
      budgetFields: fields,
    );

void main() {
  const general = Occasion.budgetField;

  test('puesto para la celebración anterior: de ese año', () {
    final occasion = _kings({general: _at(DateTime(2025, 12, 1), 30000)});
    expect(occasion.inheritedBudgetYear(2027), 2026);
  });

  test('puesto en otoño para la que viene: es suyo', () {
    final occasion = _kings({general: _at(DateTime(2026, 11, 1), 30000)});
    expect(occasion.inheritedBudgetYear(2027), isNull);
  });

  test('con el límite de ese año escrito, es suyo aunque se pusiera antes', () {
    final occasion = _kings({
      general: _at(DateTime(2025, 1, 1), 30000),
      Occasion.budgetFieldFor(2027): _at(DateTime(2025, 1, 1), 20000),
    });
    expect(occasion.inheritedBudgetYear(2027), isNull);
  });

  test('una copia heredada sin fecha es del año anterior', () {
    final occasion = _kings({
      Occasion.budgetFieldFor(2027): inheritedAnnualBudget(
        _at(DateTime(2025, 12, 1), 30000),
      ),
    });
    expect(occasion.inheritedBudgetYear(2027), 2026);
  });

  test('sin límite, o en una ocasión que no se repite, no hay de dónde', () {
    expect(
      _kings({
        general: _at(DateTime(2025, 12, 1), null),
      }).inheritedBudgetYear(2027),
      isNull,
    );
    expect(
      _kings({
        general: _at(DateTime(2025, 12, 1), 30000),
      }, recurring: false).inheritedBudgetYear(2027),
      isNull,
    );
    expect(_kings(const {}).inheritedBudgetYear(2027), isNull);
  });
}
