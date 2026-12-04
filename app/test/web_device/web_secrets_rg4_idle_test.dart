// ADR 0011: en RG 4 el autobloqueo de la web (5 minutos con las sorpresas a la
// vista, 15 sin ellas) depende solo de la identidad avalada, nunca de si hay
// sorpresas ni de cuántas hay: no revela nada de Nora.
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/web_device/application/web_secrets.dart';

void main() {
  test('con la identidad avalada, el bloqueo corto no mira el contenido', () {
    final withPeople = WebSecrets()
      ..configureForCommonV4(
        phoneView: null,
        personId: 'nora',
        nextState: WebSecretsState.open,
        people: {'aritz', 'leo'},
      );
    final alone = WebSecrets()
      ..configureForCommonV4(
        phoneView: null,
        personId: 'nora',
        nextState: WebSecretsState.open,
      );
    expect(withPeople.isOpen, isTrue);
    expect(alone.isOpen, withPeople.isOpen);
  });

  for (final state in [
    WebSecretsState.off,
    WebSecretsState.noPerson,
    WebSecretsState.reconnect,
  ]) {
    test('sin aval ($state) no hay bloqueo corto, haya lo que haya', () {
      final secrets = WebSecrets()
        ..configureForCommonV4(
          phoneView: null,
          personId: 'nora',
          nextState: state,
          people: {'aritz', 'leo'},
        );
      expect(secrets.isOpen, isFalse);
    });
  }
}
