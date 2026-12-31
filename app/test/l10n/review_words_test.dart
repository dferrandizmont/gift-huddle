// Frases de la revisión de textos: el plural de «comprado», las ideas de más de
// un año y el aviso de un regalo borrado, que vale para cualquier nombre.
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/l10n/app_localizations_ca.dart';
import 'package:regalos/l10n/app_localizations_es.dart';

void main() {
  final es = AppLocalizationsEs();
  final ca = AppLocalizationsCa();

  test('con un solo regalo, «comprado» va en singular', () {
    expect(es.personCompletionProgress('Reyes', 0, 1), 'Reyes · 0 de 1 comprado');
    expect(es.personCompletionProgress('Reyes', 1, 2), 'Reyes · 1 de 2 comprados');
    expect(ca.personCompletionProgress('Reis', 0, 1), 'Reis · 0 de 1 comprat');
  });

  test('las ideas pendientes pueden ser de varios años', () {
    expect(es.oldIdeasTitle, 'Ideas de años anteriores');
    expect(es.personOldIdeasCount(1), '1 idea anterior');
    expect(es.personOldIdeasCount(3), '3 ideas de años anteriores');
    expect(ca.oldIdeasTitle, "Idees d'anys anteriors");
  });

  test('el aviso de borrado no depende del género del nombre', () {
    expect(es.giftDeletedNotice('Bici'), 'Se ha eliminado el regalo «Bici»');
    expect(ca.giftDeletedNotice('Bici'), "S'ha eliminat el regal «Bici»");
  });
}
