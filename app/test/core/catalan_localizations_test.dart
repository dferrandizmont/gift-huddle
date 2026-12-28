// I9: «Mòbil de Aritz» en catalán es «Mòbil d'Aritz».
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/l10n/app_localizations_delegate.dart';
import 'package:regalos/core/l10n/catalan_elision.dart';
import 'package:regalos/core/l10n/catalan_localizations.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/family/presentation/family_texts.dart';

void main() {
  test('apostrofa ante vocal y h, con y sin tilde', () {
    for (final name in [
      'Aritz', 'aritz', 'Èric', 'Òscar', 'Úrsula', 'Irene', 'Ivan', 'Ulisses',
      'Uxue', 'Iu', 'Iu Puig', 'Helena', 'Hèctor', 'Hug', 'Yvette',
      // Con la i como vocal tónica.
      'Íu',
    ]) {
      expect(catalanElides(name), isTrue, reason: name);
    }
  });

  test('no apostrofa ante consonante, ante i o u consonánticas ni ante un '
      'artículo', () {
    for (final name in [
      'Nora',
      'Leo',
      'Nosaltres',
      'Iolanda',
      'Iago',
      'Iuri',
      'Uadi',
      'Yaiza',
      'Hiena',
      'Els avis',
      'El tiet',
      'H',
      '',
      '«Aritz»',
      '3 germans',
    ]) {
      expect(catalanElides(name), isFalse, reason: name);
    }
  });

  test('solo cambia la preposición entera delante de ese nombre', () {
    expect(elideDe('Mòbil de Aritz', ['Aritz']), "Mòbil d'Aritz");
    expect(elideDe('De Aritz per a Nora', ['Aritz']), "D'Aritz per a Nora");
    expect(elideDe('Verde Aritz', ['Aritz']), 'Verde Aritz');
    expect(elideDe('Mòbil de Nora', ['Nora']), 'Mòbil de Nora');
    expect(
      elideDe('Regals de Iu per a Aritz', ['Iu', 'Aritz']),
      "Regals d'Iu per a Aritz",
    );
  });

  test(
    'el delegado da el catalán con apóstrofo y deja es y en como estaban',
    () async {
      const delegate = RegalosLocalizationsDelegate();
      final ca = await delegate.load(const Locale('ca'));
      expect(ca, isA<CatalanLocalizations>());
      expect(ca.devicesPhoneOf('Aritz'), "Mòbil d'Aritz");
      expect(ca.devicesPhoneOf('Nora'), 'Mòbil de Nora');
      expect(ca.occasionBirthdayOf('Aritz'), "Aniversari d'Aritz");
      expect(ca.repartoSheetLabel('Iu', 'Aritz'), "Regals d'Iu per a Aritz");
      final es = await delegate.load(const Locale('es'));
      expect(es.devicesPhoneOf('Aritz'), 'Móvil de Aritz');
      final en = await delegate.load(const Locale('en'));
      expect(en.devicesPhoneOf('Aritz'), "Aritz's phone");
    },
  );

  test('todo texto catalán con «de {nombre}» está en CatalanLocalizations', () {
    final arb = jsonDecode(
      File('lib/l10n/app_ca.arb').readAsStringSync(),
    ) as Map<String, dynamic>;
    final source = File('lib/core/l10n/catalan_localizations.dart')
        .readAsStringSync();
    final pattern = RegExp(r'\b[Dd]e \{(name|person|giver|current|item)\}');
    final missing = [
      for (final MapEntry(:key, :value) in arb.entries)
        if (!key.startsWith('@') &&
            pattern.hasMatch(value as String) &&
            !source.contains('String $key('))
          key,
    ];
    expect(missing, isEmpty);
  });

  test(
    'un cumpleaños de serie guardado sin apóstrofo se sigue reconociendo',
    () {
      for (final name in ['Aniversari de Aritz', "Aniversari d'Aritz"]) {
        final occasion = Occasion(
          id: 'o',
          name: name,
          kind: OccasionKind.birthday,
          rawKind: OccasionKind.birthday.name,
          month: 3,
          day: 14,
          recurring: true,
          archived: false,
          recipientId: 'aritz',
        );
        expect(hasSeedOccasionName(occasion, personName: 'Aritz'), isTrue);
        expect(
          occasionTitle(CatalanLocalizations(), occasion, personName: 'Aritz'),
          "Aniversari d'Aritz",
        );
      }
    },
  );
}
