/// Input values for a synthetic family's installation. Field names are the
/// wire names from the releases, independent of the current reader's constants.
const historicalRecords = <(String, String, Map<String, Object?>)>[
  (
    'recipients',
    'aritz',
    {'name': 'Aritz', 'colorIndex': 0, 'archived': false},
  ),
  ('recipients', 'nora', {'name': 'Nora', 'colorIndex': 1, 'archived': false}),
  ('recipients', 'leo', {'name': 'Leo', 'colorIndex': 2, 'archived': true}),
  (
    'givers',
    'giver',
    {'name': 'Leo', 'colorIndex': 2, 'householdPays': true, 'archived': false},
  ),
  (
    'occasions',
    'celebration',
    {
      'kind': 'custom',
      'name': 'Fiesta',
      'month': 12,
      'day': 25,
      'recurring': true,
      'archived': false,
      'budgetCents': 8000,
    },
  ),
  (
    'gifts',
    'puzzle',
    {
      'recipientId': 'nora',
      'title': 'Puzle',
      'giverId': 'giver',
      'occasionId': 'celebration',
      'status': 'bought',
      'plannedCents': 2300,
      'actualCents': 1950,
      'surprise': false,
      'year': 2026,
    },
  ),
  (
    'gifts',
    'book',
    {
      'recipientId': 'nora',
      'title': 'Libro',
      'occasionId': 'celebration',
      'status': 'delivered',
      'actualCents': 0,
      'surprise': false,
      'year': 2026,
    },
  ),
];

const historicalSurprise = <String, Object?>{
  'recipientId': 'nora',
  'title': 'Cometa',
  'giverId': 'giver',
  'occasionId': 'celebration',
  'status': 'idea',
  'plannedCents': 1200,
  'surprise': true,
  'year': 2026,
};

const historicalWish = <String, Object?>{
  'recipientId': 'nora',
  'authorPersonId': 'nora',
  'suggested': false,
  'title': 'Patines',
  'occasionId': 'celebration',
  'year': 2026,
};

const historicalPlan = <String, Object?>{
  'planId': 'reservation',
  'recipientId': 'nora',
  'sourceWishId': 'skates',
  'claimantPersonId': 'aritz',
  'title': 'Patines',
  'status': 'decided',
  'giverId': 'giver',
  'plannedCents': 3200,
  'reservedYear': 2026,
  'reservedOccasionId': 'celebration',
};
