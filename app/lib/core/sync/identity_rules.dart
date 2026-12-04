import 'envelope.dart' show V2CommonUpdateRequired;

enum IdentityRules { legacy, common4 }

IdentityRules identityRulesForCommonFormat(int commonFormatFloor) =>
    switch (commonFormatFloor) {
      1 || 2 => IdentityRules.legacy,
      4 => IdentityRules.common4,
      _ => throw V2CommonUpdateRequired(
        'Unsupported common format: $commonFormatFloor',
      ),
    };
