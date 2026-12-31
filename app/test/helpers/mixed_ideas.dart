// Datos para las pruebas de «las ideas no son compras pendientes»: en una
// misma celebración, Leo con de todo, Nora solo con ideas y Aritz con lo suyo
// comprado y una idea.
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/model.dart';

import 'memory_stores.dart';
import 'screens.dart';

/// La celebración de casi todos los regalos: no es de Navidad, así que su
/// ficha enseña la barra de comprados de cada persona.
const String kPartyId = 'fiesta';

Future<void> seedMixedIdeas(WidgetTester tester, FakePhone phone) async {
  await bareFamily(tester, phone);
  await tester.runAsync(() async {
    final c = familyOf(phone);
    for (final (id, name, color) in const [
      ('leo', 'Leo', 3),
      ('nora', 'Nora', 1),
      ('aritz', 'Aritz', 0),
    ]) {
      await c.upsertRecipient(
        Recipient(id: id, name: name, colorIndex: color, archived: false),
      );
    }
    await c.upsertGiver(
      const Giver(
        id: 'us',
        name: 'Nosotros',
        colorIndex: 0,
        householdPays: true,
        archived: false,
      ),
    );
    await c.seedDefaultOccasions('ES');
    await c.upsertOccasion(
      const Occasion(
        id: kPartyId,
        kind: OccasionKind.custom,
        rawKind: 'custom',
        name: 'Fiesta',
        month: 12,
        day: 1,
        recurring: true,
        archived: false,
      ),
    );
  });
  for (final (person, occasion, title, status) in const [
    ('leo', kPartyId, 'Cometa', GiftStatus.bought),
    ('leo', kPartyId, 'Puzle', GiftStatus.decided),
    ('leo', kPartyId, 'Peonza', GiftStatus.idea),
    ('nora', kPartyId, 'Diario', GiftStatus.idea),
    ('nora', kPartyId, 'Lupa', GiftStatus.idea),
    ('aritz', kPartyId, 'Casco', GiftStatus.bought),
    ('aritz', kPartyId, 'Gorra', GiftStatus.idea),
    ('nora', 'seed-kings', 'Atlas', GiftStatus.idea),
    ('aritz', 'seed-santa', 'Bici', GiftStatus.bought),
  ]) {
    await driveAsync(
      tester,
      () => familyOf(phone).upsertGift(
        Gift(
          id: title,
          recipientId: person,
          title: title,
          giverId: 'us',
          occasionId: occasion,
          status: status,
          rawStatus: status.name,
          surprise: false,
          year: occasion == 'seed-kings' ? 2027 : 2026,
        ),
      ),
    );
  }
}

/// Un texto con cualquier clase de espacio donde [text] lleva uno (los de
/// «· 2 ideas» no parten de línea).
RegExp loose(String text) =>
    RegExp(text.split(' ').map(RegExp.escape).join(r'\s'));
